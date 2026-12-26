-- playkit_touch/gestures.lua - pure touch gesture state machine for Windows.
--
-- Newly authored for mpv_PlayKit (TLS).  This module has no mpv dependency: the
-- clock is passed in by the caller and every effect is returned as an action
-- table so tests can replay traces with a fake clock and a recording adapter.
--
-- Coordinate space: the caller passes touch positions and geometry in the
-- same space (mpv OSD pixels).  The state machine only uses ratios and the
-- configured logical-pixel thresholds; it never multiplies by DPI.

local Gestures = {}

local EPS = 0.01
local TAP_RADIUS = 40
local TWO_TAP_RADIUS = 40
local TWO_ARRIVAL_MS = 150
local SHOT_ARRIVAL = 0.24
local SHOT_DRIFT = 24
local FRAME_INTERVAL = 0.075

local function clamp(minimum, value, maximum)
	if value < minimum then return minimum end
	if value > maximum then return maximum end
	return value
end

local function finite(value)
	return type(value) == "number" and value == value
		and value ~= math.huge and value ~= -math.huge
end

local function round_to(value, digits)
	local scale = 10 ^ (digits or 3)
	if value >= 0 then
		return math.floor(value * scale + 0.5) / scale
	end
	return -math.floor(-value * scale + 0.5) / scale
end

local function copy_point(point)
	return { x = point.x, y = point.y, id = point.id }
end

local function sort_ids(ids)
	table.sort(ids, function(a, b) return tostring(a) < tostring(b) end)
end

local function zone_for_x(x, width)
	if x < width / 3 then return "left" end
	if x > width * 2 / 3 then return "right" end
	return "center"
end

local function point_distance(ax, ay, bx, by)
	local dx, dy = ax - bx, ay - by
	return math.sqrt(dx * dx + dy * dy)
end

-- Keep the timestamp in milliseconds inside the action for readable logs.
local function ms(seconds)
	return math.floor(seconds * 1000 + 0.5)
end

local function normalize_touches(input)
	if type(input) ~= "table" then return nil, "touch-pos is not a table" end
	local map, list = {}, {}
	for index = 1, #input do
		local item = input[index]
		if type(item) ~= "table" or not finite(item.x) or not finite(item.y)
			or item.id == nil then
			return nil, "invalid touch point at index " .. tostring(index)
		end
		local id = tostring(item.id)
		if map[id] then return nil, "duplicate touch id " .. id end
		local point = { id = id, raw_id = item.id, x = item.x, y = item.y }
		map[id] = point
		list[#list + 1] = point
	end
	return map, list
end

local function each_point(map, fn)
	local ids = {}
	for id in pairs(map) do ids[#ids + 1] = id end
	sort_ids(ids)
	for _, id in ipairs(ids) do fn(map[id]) end
end

function Gestures.new(options)
	options = options or {}
	local self = setmetatable({}, { __index = Gestures })
	self.options = {
		deadzone = tonumber(options.gesture_deadzone) or 12,
		axis_ratio = tonumber(options.axis_ratio) or 1.25,
		double_tap_ms = tonumber(options.double_tap_ms) or 280,
		double_tap_seek = tonumber(options.double_tap_seek) or 10,
		hold_ms = tonumber(options.hold_ms) or 450,
		hold_speed = tonumber(options.hold_speed) or 2.0,
		seek_ratio = tonumber(options.seek_ratio) or 0.10,
		seek_min = tonumber(options.seek_min_seconds) or 30,
		seek_max = tonumber(options.seek_max_seconds) or 600,
		mouse_threshold = tonumber(options.mouse_threshold) or 6,
		mouse_echo_ms = tonumber(options.mouse_echo_ms) or 120,
		pinch = options.pinch ~= false,
	}
	self.mode = "mouse"
	self.locked = false
	self.touches = {}
	self.last_points = {}
	self.round = nil
	self.pending_single = nil
	self.chain = nil
	self.two_tap = nil
	self.timer_seq = 0
	self.hint_epoch = nil
	self.current = {
		pause = false, speed = 1, brightness = 0, volume = 100,
		zoom = 0, pan_x = 0, pan_y = 0,
	}
	self.mouse = {
		anchor = nil,
		last_pos = nil,
		last_hover = nil,
		button_down = false,
		suppress_until = 0,
		echo_until = 0,
		last_touch_pos = nil,
		blocked = {},
	}
	return self
end

function Gestures:action(actions, value)
	actions[#actions + 1] = value
	return value
end

function Gestures:new_timer(kind, deadline)
	self.timer_seq = self.timer_seq + 1
	return { kind = kind, deadline = deadline, token = self.timer_seq }
end

function Gestures:option_seconds(ms_value)
	return (tonumber(ms_value) or 0) / 1000
end

function Gestures:is_touch_mode()
	return self.mode == "touch"
end

function Gestures:touch_count()
	local count = 0
	for _ in pairs(self.touches) do count = count + 1 end
	return count
end

function Gestures:active_ids()
	local ids = {}
	for id in pairs(self.touches) do ids[#ids + 1] = id end
	sort_ids(ids)
	return ids
end

function Gestures:add_cancel_cleanup(actions, round, now)
	if not round then return end
	round.timer = nil
	if round.phase == "control" then
		if not round.control_cleaned then
			round.control_cleaned = true
			self:action(actions, { type = "control_cancel", reason = round.cancel_reason or "cancel" })
		end
	elseif round.phase == "horizontal" then
		local h = round.horizontal
		if h and not h.cleaned then
			h.cleaned = true
			self:action(actions, { type = "hud_preview_hide" })
			if h.pause_owned and not h.pause_overridden then
				self:action(actions, {
					type = "set_property", name = "pause", value = h.pause_original,
					temporary = true, reason = "horizontal-cancel",
				})
			end
			h.pause_owned = false
			h.target = nil
			self:action(actions, { type = "cancel_cleanup", reason = round.cancel_reason or "cancel" })
		end
	elseif round.phase == "vertical" then
		local v = round.vertical
		if v and not v.cleaned then
			v.cleaned = true
			self:action(actions, { type = "hud_feedback_hide" })
		end
	elseif round.phase == "long_press" then
		local lp = round.long_press
		if lp and not lp.cleaned then
			lp.cleaned = true
			if lp.applied and not lp.overridden and not lp.restored then
				self:action(actions, {
					type = "set_property", name = "speed", value = lp.original_speed,
					temporary = true, reason = "long-press-cancel",
				})
				lp.restored = true
			end
			self:action(actions, { type = "hud_feedback_hide" })
		end
	elseif round.phase == "two_active" or round.phase == "two_consumed" then
		local two = round.two
		if two and not two.cleaned then
			two.cleaned = true
			if two.zoomed and two.active then
				local restore = {
					type = "zoompan_restore",
					zoom = (not two.overridden.zoom) and two.baseline.zoom0 or nil,
					pan_x = (not two.overridden.pan_x) and two.baseline.pan_x0 or nil,
					pan_y = (not two.overridden.pan_y) and two.baseline.pan_y0 or nil,
					reason = "cancel",
				}
				if restore.zoom ~= nil or restore.pan_x ~= nil or restore.pan_y ~= nil then
					self:action(actions, restore)
				end
				self:action(actions, { type = "hud_feedback_hide" })
			end
		end
	end
end

function Gestures:end_round(now, actions, reason)
	local round = self.round
	if round then
		self:add_cancel_cleanup(actions, round, now)
	end
	self.round = nil
	self:action(actions, { type = "round_end", reason = reason or "lift" })
	if self.mode == "touch" then
		local last = round and round.last_x and round.last_y
			and { x = round.last_x, y = round.last_y } or self.mouse.last_touch_pos
		if last then
			self.mouse.last_touch_pos = copy_point(last)
			self.mouse.echo_until = now + self:option_seconds(self.options.mouse_echo_ms)
			self.mouse.last_touch_time = now
		end
	end
end

-- Public: cancel any in-flight gesture.  Idempotent.  Existing touch ids are
-- quarantined until every finger lifts so restored focus cannot create a
-- ghost gesture.
function Gestures:cancel(now, reason, actions_external)
	local actions = actions_external or {}
	local had_pending = self.pending_single ~= nil or self.chain ~= nil or self.two_tap ~= nil
	self.two_tap = nil
	self:run_timers(now, actions)
	local round = self.round
	if round then
		if round.phase == "wait_all" or round.phase == "blocked" then
			-- Already canceled; keep the quarantine until all fingers lift.
		else
			round.cancel_reason = reason or "cancel"
			self:add_cancel_cleanup(actions, round, now)
			round.timer = nil
			round.phase = "wait_all"
			if reason then
				self:action(actions, { type = "canceled", reason = reason })
			end
		end
		if self:touch_count() == 0 then
			self:end_round(now, actions, reason or "cancel")
		end
	end
	if self.pending_single then
		self.pending_single = nil
		self.timer_seq = self.timer_seq + 1
	end
	if self.chain then
		self.chain = nil
	end
	if not round and had_pending then
		self:action(actions, { type = "canceled", reason = reason or "cancel" })
	end
	return actions
end

function Gestures:clear_pending_taps()
	self.pending_single = nil
	self.chain = nil
	self.two_tap = nil
	self.timer_seq = self.timer_seq + 1
end

function Gestures:run_timers(now, actions)
	local round = self.round
	if self.pending_single and self.pending_single.deadline <= now then
		local pending = self.pending_single
		self.pending_single = nil
		if not self.pending_single or pending.token == self.timer_seq then
			self:action(actions, {
				type = "single_tap",
				x = pending.x, y = pending.y, zone = pending.zone,
			})
		end
		if self.chain and self.chain.taps == 1 and self.chain.deadline <= now then
			self.chain = nil
		end
	end
	if round and round.timer and round.timer.deadline <= now then
		local timer = round.timer
		round.timer = nil
		if round.phase == "press" or round.phase == "undecided" then
			self:fire_hold(round, now, actions)
		elseif round.phase == "locked" and timer.kind == "unlock" then
			self:fire_unlock(round, now, actions)
		elseif round.phase == "camera" and timer.kind == "camera" then
			round.phase = "wait_all"
			self:action(actions, { type = "screenshot", mode = "subtitles" })
		elseif round.phase == "two_pending" then
			local two = round.two
			if two and timer.kind == "two_tap" then
				two.tap_eligible = false
			end
		end
	end
	if self.chain and self.chain.deadline <= now then
		self.chain = nil
	end
	if self.two_tap and self.two_tap.deadline <= now then
		local tap = self.two_tap
		self.two_tap = nil
		if not round and self.mode == "touch" and not self.locked then
			self:action(actions, { type = "two_tap", epoch = tap.epoch, paused = tap.paused })
		end
	end
end

function Gestures:next_deadline()
	local best = nil
	local function consider(value)
		if finite(value) and (best == nil or value < best) then best = value end
	end
	if self.pending_single then consider(self.pending_single.deadline) end
	if self.round and self.round.timer then consider(self.round.timer.deadline) end
	if self.chain then consider(self.chain.deadline) end
	if self.two_tap then consider(self.two_tap.deadline) end
	return best
end

function Gestures:tick(now)
	local actions = {}
	self:run_timers(now, actions)
	return actions
end

function Gestures:begin_touch_mode(ctx, now, actions)
	self.mode = "touch"
	local mouse = ctx and ctx.mouse_pos
	if mouse and finite(mouse.x) and finite(mouse.y) then
		self.mouse.anchor = { x = mouse.x, y = mouse.y }
	elseif self.mouse.last_pos then
		self.mouse.anchor = { x = self.mouse.last_pos.x, y = self.mouse.last_pos.y }
	end
	self.mouse.echo_until = 0
	self.mouse.gridlock = nil
	self:action(actions, { type = "mode", mode = "touch" })
end

local function video_ready(ctx)
	return ctx.is_video and not ctx.is_idle and not ctx.is_image and not ctx.is_audio
end

-- A three-finger chord may still grow into four. Track the maximum number
-- actually down together and fire once, only when the last finger lifts.
function Gestures:update_shot(round, cur, count, now, actions)
	local shot = round.shot
	if not shot then
		self:clear_pending_taps()
		round.timer = nil
		round.phase = "shot"
		shot = { origins = round.origins, peak = 0 }
		round.shot = shot
	end
	if count == 0 then
		self:action(actions, { type = "screenshot", mode = shot.peak == 4 and "subtitles" or "video" })
		self:end_round(now, actions, "screenshot")
		return
	end
	if count < shot.peak then shot.releasing = true end
	for id, point in pairs(cur) do
		local origin = shot.origins[id]
		if not origin then
			if shot.releasing or now - round.start_time > SHOT_ARRIVAL then
				round.phase = "blocked"
				return
			end
			shot.origins[id] = point
		elseif point_distance(point.x, point.y, origin.x, origin.y) > SHOT_DRIFT then
			round.phase = "blocked"
			return
		end
	end
	if count > 4 then round.phase = "blocked" end
	shot.peak = math.max(shot.peak, count)
end

-- Start a new touch round from the first point(s) of a snapshot.
function Gestures:start_round(cur, added_ids, ctx, now, actions)
	ctx = ctx or {}
	ctx.osd_width = tonumber(ctx.osd_width) or 1
	ctx.osd_height = tonumber(ctx.osd_height) or 1
	local round = {
		start_time = now,
		ctx = ctx,
		phase = "press",
		capture = ctx.hit,
		ignored = {},
		last_x = nil, last_y = nil,
		origins = {},
		-- Claim the first tap on the next DOWN, so its deadline cannot
		-- toggle playback while a second tap or a drag is in progress.
		previous_two_tap = self.two_tap,
	}
	self.two_tap = nil
	self.round = round
	self:action(actions, { type = "round_start" })

	local ids = {}
	for _, id in ipairs(added_ids) do ids[#ids + 1] = id end
	sort_ids(ids)
	if ctx.hit_test then
		local first_point = cur[ids[1]]
		ctx.hit = ctx.hit_test(first_point.x, first_point.y, first_point.id)
		round.capture = ctx.hit
	end
	if round.capture then
		ctx.hit = round.capture
	end

	if ctx.hit and ctx.hit.touch_button == "camera" then
		self:clear_pending_taps()
		self.touches = cur
		if self.locked or #ids ~= 1 or not video_ready(ctx) then
			round.phase = "blocked"
			return
		end
		round.phase, round.primary = "camera", ids[1]
		round.last_x, round.last_y = cur[ids[1]].x, cur[ids[1]].y
		round.timer = self:new_timer("camera", now + self:option_seconds(self.options.hold_ms))
		return
	end

	if ctx.hit and (ctx.hit.kind == "control" or ctx.hit.kind == "menu") then
		-- A control interaction cancels any pending video tap/double-tap.
		self.pending_single = nil
		self.chain = nil
		self.timer_seq = self.timer_seq + 1
		local id = ids[1]
		local point = cur[id]
		round.phase = "control"
		round.primary = id
		round.last_x, round.last_y = point.x, point.y
		round.capture = ctx.hit
		self.touches = cur
		self:action(actions, {
			type = "control_down", x = point.x, y = point.y, capture = ctx.hit,
		})
		return
	end

	if self.locked then
		-- Locked: every touch only offers the long-press unlock path.
		local id = ids[1]
		local point = cur[id]
		round.phase = "locked"
		round.primary = id
		round.lock = {
			id = id, x = point.x, y = point.y,
			start_time = now, moved = false,
		}
		round.last_x, round.last_y = point.x, point.y
		round.timer = self:new_timer("unlock", now + self:option_seconds(self.options.hold_ms))
		self.touches = cur
		return
	end

	if #ids >= 3 then
		self.touches = cur
		if video_ready(ctx) then
			self:update_shot(round, cur, #ids, now, actions)
		else
			round.phase = "blocked"
		end
		return
	end
	for id, point in pairs(cur) do round.origins[id] = point end

	if #ids == 2 then
		self.pending_single = nil
		self.chain = nil
		self.timer_seq = self.timer_seq + 1
		self.touches = cur
		self:begin_two_finger(round, cur, { ids[1], ids[2] }, now,
			{ id1_time = now, id2_time = now, tap_eligible = true })
		return
	end

	-- Single finger in the video area: decide whether this is the second tap of
	-- a double/chain gesture before creating timers.
	local id = ids[1]
	local point = cur[id]
	round.primary = id
	round.press = {
		id = id,
		x0 = point.x, y0 = point.y,
		x = point.x, y = point.y,
		down_time = now,
		zone = zone_for_x(point.x, ctx.osd_width),
		moved = false,
		consumed = false,
		pair = nil,
	}
	round.last_x, round.last_y = point.x, point.y
	self.touches = cur

	local zone = round.press.zone
	local chain = self.chain
	if chain and chain.zone == zone and now <= chain.deadline
		and point_distance(point.x, point.y, chain.last_x, chain.last_y) <= TAP_RADIUS then
		round.press.pair = {
			zone = zone,
			prior_taps = chain.taps,
			prior_total = chain.total,
		}
		-- The previous pending single tap is superseded by this second press.
		if self.pending_single then
			self.pending_single = nil
			self.timer_seq = self.timer_seq + 1
		end
	else
		-- A second press outside the double-tap window/region flushes the
		-- previous single tap immediately; a completed double chain just ends.
		if chain and now > chain.deadline then self.chain = nil end
		if self.pending_single then
			local pending = self.pending_single
			self.pending_single = nil
			self.timer_seq = self.timer_seq + 1
			self:action(actions, {
				type = "single_tap", x = pending.x, y = pending.y, zone = pending.zone,
			})
		end
		if self.chain and self.chain.taps == 1 then
			self.chain = nil
		end
	end

	round.timer = self:new_timer("hold", now + self:option_seconds(self.options.hold_ms))
end

function Gestures:fire_hold(round, now, actions)
	if not round.press then return end
	round.press.consumed = true
	round.timer = nil
	-- Moving past the deadzone would already have cancelled this timer.
	local ctx = round.ctx
	local speed = tonumber(self.current.speed) or tonumber(ctx.speed) or 1
	local paused = (self.current.pause == true) or (ctx.paused == true)
	-- Long press is allowed for a first touch or a second tap; both cancel any
	-- pending click/double action.  It requires normal video playback.
	local eligible = not ctx.is_idle and ctx.is_video and not ctx.is_image and not paused
	round.phase = "long_press"
	round.long_press = {
		applied = false,
		original_speed = speed,
		applied_speed = self.options.hold_speed,
		overridden = false,
	}
	-- A long press cancels any tap chain and pending double candidate.
	self.chain = nil
	self.pending_single = nil
	self.timer_seq = self.timer_seq + 1
	if eligible and speed < self.options.hold_speed then
		round.long_press.applied = true
		self.current.speed = self.options.hold_speed
		self:action(actions, {
			type = "set_property", name = "speed", value = self.options.hold_speed,
			temporary = true, reason = "long-press",
		})
		self:action(actions, {
			type = "feedback", kind = "speed", value = self.options.hold_speed,
			original = speed, applied = true,
		})
	else
		self:action(actions, {
			type = "feedback", kind = "speed", value = speed,
			original = speed, applied = false,
		})
	end
end

function Gestures:lock_round_cleanup(round, actions)
	if round.phase == "horizontal" then
		local h = round.horizontal
		if h and h.pause_owned and not h.pause_actually_restored then
			if not h.pause_overridden then
				self:action(actions, {
					type = "set_property", name = "pause", value = h.pause_original,
					temporary = true, reason = "horizontal-cancel",
				})
			end
			h.pause_owned = false
			h.pause_actually_restored = true
		end
	elseif round.phase == "long_press" then
		local lp = round.long_press
		if lp and lp.applied and not lp.overridden and not lp.restored then
			self:action(actions, {
				type = "set_property", name = "speed", value = lp.original_speed,
				temporary = true, reason = "long-press-end",
			})
			lp.restored = true
		end
	end
end

function Gestures:finish_horizontal(round, now, actions, reason, commit)
	local h = round.horizontal
	if not h or h.cleaned then return end
	h.cleaned = true
	round.timer = nil
	if h.valid then
		self:action(actions, { type = "hud_preview_hide" })
		if commit == false then
			self:action(actions, { type = "seek_cancel", reason = reason or "cancel" })
		else
			local target = h.target or h.t0
			if math.abs(target - h.t0) >= EPS then
				self:action(actions, {
					type = "seek_commit", target = target, t0 = h.t0, delta = target - h.t0,
				})
			else
				self:action(actions, { type = "seek_cancel", reason = "delta-zero" })
			end
		end
	else
		self:action(actions, { type = "hud_preview_hide" })
	end
	if h.pause_owned then
		if not h.pause_overridden then
			self:action(actions, {
				type = "set_property", name = "pause", value = h.pause_original,
				temporary = true, reason = commit == false and "horizontal-cancel" or "horizontal-end",
			})
		end
		h.pause_owned = false
	end
end

function Gestures:begin_two_finger(round, cur, ids, now, opts)
	opts = opts or {}
	local p1, p2 = copy_point(cur[ids[1]]), copy_point(cur[ids[2]])
	local ctx = round.ctx
	for id, point in pairs(cur) do round.origins[id] = round.origins[id] or point end
	round.phase = "two_pending"
	round.primary = ids[1]
	round.last_x, round.last_y = p1.x, p1.y
	local two = {
		ids = { ids[1], ids[2] },
		points = { [ids[1]] = p1, [ids[2]] = p2 },
		baseline = {
			x1 = p1.x, y1 = p1.y, x2 = p2.x, y2 = p2.y,
			mid_x0 = (p1.x + p2.x) / 2,
			mid_y0 = (p1.y + p2.y) / 2,
			distance0 = point_distance(p1.x, p1.y, p2.x, p2.y),
			zoom0 = tonumber(self.current.zoom) or tonumber(ctx.zoom) or 0,
			pan_x0 = tonumber(self.current.pan_x) or tonumber(ctx.pan_x) or 0,
			pan_y0 = tonumber(self.current.pan_y) or tonumber(ctx.pan_y) or 0,
		},
		down_times = {
			[ids[1]] = opts.id1_time or now,
			[ids[2]] = opts.id2_time or now,
		},
		last_points = { [ids[1]] = p1, [ids[2]] = p2 },
		lift_times = {},
		max_move = { [ids[1]] = 0, [ids[2]] = 0 },
		last_written = {
			zoom = tonumber(self.current.zoom) or tonumber(ctx.zoom) or 0,
			pan_x = tonumber(self.current.pan_x) or tonumber(ctx.pan_x) or 0,
			pan_y = tonumber(self.current.pan_y) or tonumber(ctx.pan_y) or 0,
		},
		overridden = {},
		active = false,
		zoomed = false,
		tap_eligible = opts.tap_eligible == true,
		frame_eligible = opts.tap_eligible == true,
		shot_eligible = not round.press or not round.press.consumed,
		tap_canceled = false,
		removed_id = nil,
		remaining_id = nil,
		activated = false,
	}
	if two.baseline.distance0 < 1e-3 then two.baseline.distance0 = 1e-3 end
	round.two = two
	-- A two-finger tap must finish quickly; if one finger lingers past this
	-- deadline it is not a tap.
	round.timer = self:new_timer("two_tap", now + self:option_seconds(self.options.double_tap_ms))
end

local function video_aspect(ctx)
	local aspect = tonumber(ctx.video_aspect)
	if aspect and aspect > 0 then return aspect end
	local w = tonumber(ctx.osd_width) or 1
	local h = tonumber(ctx.osd_height) or 1
	if h > 0 then return w / h end
	return 1
end

local function base_video_size(ctx, zoom)
	local W = tonumber(ctx.osd_width) or 1
	local H = tonumber(ctx.osd_height) or 1
	local aspect = video_aspect(ctx)
	local fit_w, fit_h, cover_w, cover_h
	if aspect > W / H then
		fit_w, fit_h = W, W / aspect
		cover_h, cover_w = H, H * aspect
	else
		fit_h, fit_w = H, H * aspect
		cover_w, cover_h = W, W / aspect
	end
	local panscan = clamp(0, tonumber(ctx.panscan) or 0, 1)
	local w = fit_w * (1 - panscan) + cover_w * panscan
	local h = fit_h * (1 - panscan) + cover_h * panscan
	local scale = 2 ^ (tonumber(zoom) or 0)
	return w * scale, h * scale
end

local function compute_zoompan(two, ctx, x1, y1, x2, y2)
	local bx = two.baseline
	local distance = point_distance(x1, y1, x2, y2)
	if distance < 1e-3 then distance = 1e-3 end
	local ratio = clamp(0.05, distance / math.max(1e-3, bx.distance0), 20)
	local zoom_delta = math.log(ratio) / math.log(2)
	local zoom = clamp(-5, bx.zoom0 + zoom_delta, 5)
	local mid_x = (x1 + x2) / 2
	local mid_y = (y1 + y2) / 2
	local W = tonumber(ctx.osd_width) or 1
	local H = tonumber(ctx.osd_height) or 1
	local zoom0 = bx.zoom0
	local sw0, sh0 = base_video_size(ctx, zoom0)
	local sw1, sh1 = base_video_size(ctx, zoom)
	local align_x = clamp(-1, tonumber(ctx.video_align_x) or 0, 1)
	local align_y = clamp(-1, tonumber(ctx.video_align_y) or 0, 1)
	-- Content point under the initial midpoint, relative to the video centre.
	local center_x0 = W / 2 + bx.pan_x0 * sw0 + align_x * (W - sw0) / 2
	local center_y0 = H / 2 + bx.pan_y0 * sh0 + align_y * (H - sh0) / 2
	local qx = (bx.mid_x0 - center_x0) / math.max(1e-3, sw0)
	local qy = (bx.mid_y0 - center_y0) / math.max(1e-3, sh0)
	local pan_x = (mid_x - W / 2 - align_x * (W - sw1) / 2) / math.max(1e-3, sw1) - qx
	local pan_y = (mid_y - H / 2 - align_y * (H - sh1) / 2) / math.max(1e-3, sh1) - qy
	local max_pan_x = math.abs(sw1 - W) / (2 * math.max(1e-3, sw1))
	local max_pan_y = math.abs(sh1 - H) / (2 * math.max(1e-3, sh1))
	-- Keep the initial pan available if the caller already had a larger one.
	max_pan_x = math.max(max_pan_x, math.abs(bx.pan_x0))
	max_pan_y = math.max(max_pan_y, math.abs(bx.pan_y0))
	pan_x = clamp(-max_pan_x, pan_x, max_pan_x)
	pan_y = clamp(-max_pan_y, pan_y, max_pan_y)
	return round_to(zoom, 4), round_to(pan_x, 4), round_to(pan_y, 4)
end

function Gestures:update_two_finger(round, cur, moved_ids, now, actions)
	local two = round.two
	if not two then return end
	local ctx = round.ctx
	local id1, id2 = two.ids[1], two.ids[2]
	local p1, p2 = cur[id1], cur[id2]
	if not p1 or not p2 then return end
	if two.removed_id then
		-- One finger is already lifted; a still-touching finger may only cancel
		-- the pending two-finger tap.  It never turns into a new gesture.
		for _, id in ipairs({ id1, id2 }) do
			local p = cur[id]
			if p then
				local last = two.last_points[id] or p
				two.max_move[id] = math.max(two.max_move[id] or 0,
					point_distance(p.x, p.y, last.x, last.y))
				two.last_points[id] = copy_point(p)
				if two.max_move[id] > self.options.deadzone then
					two.tap_eligible = false
				end
			end
		end
		return
	end
	local moved = false
	for _, id in ipairs({ id1, id2 }) do
		if moved_ids[id] then moved = true end
	end
	if not moved then return end
	local last1, last2 = two.last_points[id1], two.last_points[id2]
	two.max_move[id1] = math.max(two.max_move[id1] or 0,
		point_distance(p1.x, p1.y, last1.x, last1.y))
	two.max_move[id2] = math.max(two.max_move[id2] or 0,
		point_distance(p2.x, p2.y, last2.x, last2.y))
	two.last_points[id1] = copy_point(p1)
	two.last_points[id2] = copy_point(p2)

	local bx = two.baseline
	local mid_dx = (p1.x + p2.x) / 2 - bx.mid_x0
	local mid_dy = (p1.y + p2.y) / 2 - bx.mid_y0
	local mid_move = math.sqrt(mid_dx * mid_dx + mid_dy * mid_dy)
	local dist_change = math.abs(point_distance(p1.x, p1.y, p2.x, p2.y) - bx.distance0)
	local deadzone = self.options.deadzone
	-- Once either finger leaves the tap area, returning must not toggle pause.
	if point_distance(p1.x, p1.y, bx.x1, bx.y1) > deadzone
		or point_distance(p2.x, p2.y, bx.x2, bx.y2) > deadzone then
		two.tap_eligible = false
	end
	local over_threshold = two.max_move[id1] > deadzone or two.max_move[id2] > deadzone
		or mid_move > deadzone or dist_change > deadzone
	-- Decide once. A pinch can pan horizontally after it starts, whereas a
	-- parallel horizontal stroke stays in frame mode even when reversed.
	if not two.activated and over_threshold and two.frame_eligible and video_ready(ctx) then
		local dx1, dx2 = p1.x - bx.x1, p2.x - bx.x2
		local dy1, dy2 = p1.y - bx.y1, p2.y - bx.y2
		local parallel = dx1 * dx2 > 0 and math.min(math.abs(dx1), math.abs(dx2)) > deadzone
			and math.abs(dx1) >= math.abs(dy1) * self.options.axis_ratio
			and math.abs(dx2) >= math.abs(dy2) * self.options.axis_ratio
			and dist_change <= math.max(deadzone, math.abs(mid_dx) * 0.5)
		if parallel then
			self:clear_pending_taps()
			round.timer, round.phase = nil, "two_consumed"
			two.activated, two.tap_eligible = true, false
			two.stepping = ctx.seekable and { x1 = bx.x1, x2 = bx.x2 } or nil
			if not two.stepping then
				self:action(actions, { type = "feedback", kind = "seek_unavailable" })
			end
		elseif dx1 * dx2 >= 0 and math.abs(mid_dx) > math.abs(mid_dy) * self.options.axis_ratio
			and math.min(math.abs(dx1), math.abs(dx2)) <= deadzone
			and math.max(math.abs(dx1), math.abs(dx2)) < deadzone * 3 then
			-- Windows can deliver the two moves in adjacent snapshots.
			return
		end
	end
	local step = two.stepping
	if step then
		local dx1, dx2 = p1.x - step.x1, p2.x - step.x2
		local stride = step.time and math.max(2 * deadzone, ctx.osd_width / 32) or deadzone
		if dx1 * dx2 > 0 and math.min(math.abs(dx1), math.abs(dx2)) >= stride
			and (not step.time or now - step.time >= FRAME_INTERVAL) then
			self:action(actions, { type = "frame_step", forward = dx1 > 0, first = not step.time })
			step.x1, step.x2, step.time = p1.x, p2.x, now
		end
		return
	end
	if not two.activated then
		-- Two contacts can settle at slightly different speeds before the
		-- third lands. A clear parallel stroke above already took priority.
		if two.shot_eligible and now - round.start_time <= SHOT_ARRIVAL
			and point_distance(p1.x, p1.y, bx.x1, bx.y1) <= SHOT_DRIFT
			and point_distance(p2.x, p2.y, bx.x2, bx.y2) <= SHOT_DRIFT then
			return
		end
		if not over_threshold then return end
		two.activated = true
		two.tap_eligible = false
		round.timer = nil
		if not self.options.pinch or not ctx.is_video or ctx.is_image or ctx.is_idle then
			round.phase = "two_consumed"
			return
		end
		round.phase = "two_active"
		two.active = true
		round.last_x, round.last_y = (p1.x + p2.x) / 2, (p1.y + p2.y) / 2
	else
		if round.phase ~= "two_active" then return end
	end
	-- Pinch/pan is active (or just became active).
	if not two.active then return end
	local zoom, pan_x, pan_y = compute_zoompan(two, ctx, p1.x, p1.y, p2.x, p2.y)
	if zoom ~= two.last_written.zoom or pan_x ~= two.last_written.pan_x
		or pan_y ~= two.last_written.pan_y then
		two.last_written.zoom, two.last_written.pan_x, two.last_written.pan_y = zoom, pan_x, pan_y
		two.zoomed = true
		self.current.zoom = zoom
		self.current.pan_x = pan_x
		self.current.pan_y = pan_y
		self:action(actions, {
			type = "zoompan", zoom = zoom, pan_x = pan_x, pan_y = pan_y,
		})
		if zoom ~= (self.current.zoom or bx.zoom0) then
			self:action(actions, {
				type = "feedback", kind = "zoom", value = zoom, baseline = bx.zoom0,
			})
		end
	end
end

function Gestures:finish_two_finger(round, now, actions, reason)
	local two = round.two
	if not two or two.cleaned then return end
	two.cleaned = true
	-- Only stationary pairs on the video surface can toggle playback.
	if reason == "lift" and two.tap_eligible and not two.tap_canceled and not two.activated then
		local ctx = round.ctx
		local t1 = two.lift_times[two.ids[1]] or now
		local t2 = two.lift_times[two.ids[2]] or now
		local d1 = two.down_times[two.ids[1]] or round.start_time
		local d2 = two.down_times[two.ids[2]] or round.start_time
		local tap_limit = self:option_seconds(self.options.double_tap_ms)
		local arrival_gap = math.abs(d1 - d2)
		local eligible = arrival_gap <= TWO_ARRIVAL_MS / 1000
			and (t1 - d1) <= tap_limit and (t2 - d2) <= tap_limit
		local bx = two.baseline
		local last_pair = two.last_points
		local function moved_ok(id)
			local lp = two.lift_points and two.lift_points[id] or last_pair[id]
			if not lp then return true end
			return point_distance(lp.x, lp.y, id == two.ids[1] and bx.x1 or bx.x2,
				id == two.ids[1] and bx.y1 or bx.y2) <= self.options.deadzone
		end
		if not moved_ok(two.ids[1]) or not moved_ok(two.ids[2]) then eligible = false end
		if video_ready(ctx) then
			-- Two-finger double tap reset remains useful even when pinch is off.
			if eligible then
				local mid_x = (bx.x1 + bx.x2) / 2
				local mid_y = (bx.y1 + bx.y2) / 2
				local release_time = math.max(t1, t2)
				local prev = round.previous_two_tap
				if prev and prev.epoch == ctx.epoch and round.start_time <= prev.deadline
					and point_distance(mid_x, mid_y, prev.x, prev.y) <= TWO_TAP_RADIUS then
					self.two_tap = nil
					self.current.zoom, self.current.pan_x, self.current.pan_y = 0, 0, 0
					self:action(actions, {
						type = "reset_zoompan",
						zoom = 0, pan_x = 0, pan_y = 0,
					})
					self:action(actions, {
						type = "feedback", kind = "zoom_reset", value = 0,
					})
				else
					self.two_tap = {
						x = mid_x, y = mid_y, epoch = ctx.epoch, paused = ctx.paused,
						deadline = release_time + tap_limit,
					}
				end
			else
				self.two_tap = nil
			end
		else
			self.two_tap = nil
		end
	end
	if round.phase == "two_active" and two.active then
		-- Normal lift keeps zoom/pan adjustments.
		self:action(actions, { type = "zoompan_end" })
	end
	if reason == "cancel" and two.active and two.zoomed then
		-- cleanup handled in cancel helper
	end
end

function Gestures:process_press_move(round, cur, id, now, actions)
	local press = round.press
	local point = cur[id]
	round.last_x, round.last_y = point.x, point.y
	press.x, press.y = point.x, point.y
	local ctx = round.ctx
	local dx, dy = point.x - press.x0, point.y - press.y0
	local adx, ady = math.abs(dx), math.abs(dy)
	local distance = math.sqrt(dx * dx + dy * dy)
	local deadzone = self.options.deadzone
	if distance <= deadzone then
		-- Micro jitter inside the deadzone does not cancel a tap or long press.
		return
	end
	if not press.moved then
		press.moved = true
		press.consumed = true
		round.timer = nil
		self.chain = nil
		self.pending_single = nil
		self.timer_seq = self.timer_seq + 1
	end
	if round.phase == "press" then
		round.phase = "undecided"
	end
	if round.phase ~= "undecided" then return end
	local ratio = self.options.axis_ratio
	local locked = nil
	if adx >= ratio * ady then
		locked = "horizontal"
	elseif ady >= ratio * adx then
		locked = "vertical"
	elseif distance >= deadzone * 2 then
		if adx >= ady then locked = "horizontal" else locked = "vertical" end
	end
	if not locked then return end
	if locked == "horizontal" then
		self:lock_horizontal(round, point, now, actions)
	else
		self:lock_vertical(round, point, now, actions)
	end
end

function Gestures:seek_bounds(ctx)
	local duration = tonumber(ctx.duration)
	if not finite(duration) or duration <= 0 then return nil end
	if ctx.partial and not (finite(ctx.seek_low) and finite(ctx.seek_high)) then return nil end
	local low = 0
	local high = math.max(0, duration - 0.001)
	if finite(ctx.seek_low) and ctx.seek_low > low then low = ctx.seek_low end
	if finite(ctx.seek_high) and ctx.seek_high < high then high = ctx.seek_high end
	if high <= low then return nil end
	return low, high, duration
end

function Gestures:seek_valid(ctx)
	if not video_ready(ctx) then return false, "not-video" end
	if not ctx.seekable then return false, "not-seekable" end
	if not finite(ctx.time) then return false, "no-time" end
	local low, high, duration = self:seek_bounds(ctx)
	if not low then return false, "unknown-duration" end
	return true, nil, low, high, duration
end

function Gestures:lock_horizontal(round, point, now, actions)
	local ctx = round.ctx
	local valid, reason, low, high, duration = self:seek_valid(ctx)
	local W = tonumber(ctx.osd_width) or 1
	local t0 = ctx.time
	local span = 0
	if valid then
		local D = duration
		span = math.min(D, clamp(self.options.seek_min,
			D * self.options.seek_ratio, self.options.seek_max))
	end
	local h = {
		valid = valid,
		reason = reason,
		t0 = t0,
		duration = duration or 0,
		span = span,
		width = W,
		deadzone = self.options.deadzone,
		low = low,
		high = high,
		x0 = round.press.x0,
		target = t0,
		pause_owned = false,
		pause_overridden = false,
		pause_original = false,
		hinted = false,
	}
	round.phase = "horizontal"
	round.horizontal = h
	self:action(actions, {
		type = "horizontal_start", valid = valid, reason = reason,
		x0 = round.press.x0, y0 = round.press.y0,
	})
	if not valid then
		if self.hint_epoch ~= ctx.epoch then
			self.hint_epoch = ctx.epoch
			self:action(actions, {
				type = "feedback", kind = "seek_unavailable",
				text = "当前媒体不可跳转",
			})
		end
		return
	end
	local paused = (self.current.pause == true) or (ctx.paused == true)
	if not paused then
		h.pause_owned = true
		h.pause_original = false
		self.current.pause = true
		self:action(actions, {
			type = "set_property", name = "pause", value = true,
			temporary = true, reason = "horizontal",
		})
	end
	self:emit_horizontal_update(round, point, actions)
end

function Gestures:compute_horizontal_target(h, x)
	local dx = x - h.x0
	local sign = dx < 0 and -1 or 1
	local effective = sign * math.max(0, math.abs(dx) - h.deadzone)
	local fraction = clamp(-1, effective / math.max(1, h.width - h.deadzone), 1)
	local target = clamp(h.low, h.t0 + fraction * h.span, h.high)
	return target, fraction, dx, effective
end

function Gestures:emit_horizontal_update(round, point, actions)
	local h = round.horizontal
	if not h or not h.valid then return end
	h.target, h.fraction, h.dx, h.effective = self:compute_horizontal_target(h, point.x)
	round.last_x, round.last_y = point.x, point.y
	h.last_x, h.last_y = point.x, point.y
	self:action(actions, {
		type = "horizontal_update",
		valid = true,
		target = h.target,
		t0 = h.t0,
		duration = h.duration,
		delta = h.target - h.t0,
		fraction = h.fraction,
		span = h.span,
		x = point.x, y = point.y,
		dx = h.dx,
		width = h.width,
	})
end

function Gestures:lock_vertical(round, point, now, actions)
	local ctx = round.ctx
	local W = tonumber(ctx.osd_width) or 1
	local H = tonumber(ctx.osd_height) or 1
	local start = round.press
	local side = start.x0 < W / 2 and "left" or "right"
	local v = {
		side = side,
		name = side == "left" and "brightness" or "volume",
		x0 = start.x0,
		y0 = start.y0,
		height = math.max(1, H),
		initial = 0,
		min = 0,
		max = 100,
		invalid = false,
		value = nil,
	}
	if v.name == "brightness" then
		if ctx.is_idle or not ctx.is_video or ctx.is_image then
			v.invalid = true
		end
		v.initial = tonumber(self.current.brightness) or tonumber(ctx.brightness) or 0
		v.min, v.max = -100, 100
	else
		if ctx.is_idle or (not ctx.is_video and not ctx.is_audio) then
			v.invalid = true
		end
		v.initial = tonumber(self.current.volume) or tonumber(ctx.volume) or 100
		v.max = tonumber(self.current.volume_max) or tonumber(ctx.volume_max) or 130
		if v.max < 0 then v.max = 130 end
	end
	v.value = v.initial
	round.phase = "vertical"
	round.vertical = v
	self:action(actions, {
		type = "vertical_start", name = v.name, side = side,
		initial = v.initial, min = v.min, max = v.max, invalid = v.invalid,
	})
	self:update_vertical(round, point, actions)
end

function Gestures:update_vertical(round, point, actions)
	local v = round.vertical
	if not v or v.invalid then return end
	round.last_x, round.last_y = point.x, point.y
	local dy = point.y - v.y0
	local value = v.initial + (-dy / v.height) * 100
	v.value = round_to(clamp(v.min, value, v.max), 2)
	self.current[v.name] = v.value
	self:action(actions, {
		type = "set_property", name = v.name, value = v.value,
		adjustment = true, source = "vertical",
	})
	self:action(actions, {
		type = "feedback", kind = v.name, value = v.value,
		initial = v.initial, min = v.min, max = v.max,
	})
end

function Gestures:finish_vertical(round, actions)
	local v = round.vertical
	if v and not v.invalid and not v.cleaned then
		v.cleaned = true
		self:action(actions, {
			type = "vertical_end", name = v.name, value = v.value,
		})
	end
end

function Gestures:complete_short_tap(round, now, actions, ctx)
	local press = round.press
	local zone = press.zone
	local x, y = press.x, press.y
	local pair = press.pair
	if pair then
		local taps = pair.prior_taps + 1
		if pair.zone == "center" then
			if pair.prior_taps == 1 then
				self:action(actions, {
					type = "tap_center", x = x, y = y, zone = zone,
				})
			end
			-- Additional center taps in the same burst are swallowed.
			self.chain = {
				zone = zone, taps = taps, last_x = x, last_y = y,
				deadline = now + self:option_seconds(self.options.double_tap_ms),
			}
			return
		end
		local valid, _, low, high = self:seek_valid(ctx)
		if not valid or not self:seek_valid(round.ctx) or round.ctx.epoch ~= ctx.epoch then
			self:clear_pending_taps()
			return
		end
		local sign = zone == "left" and -1 or 1
		local seconds = sign * self.options.double_tap_seek
		local target
		if ctx.partial then
			-- Relative seeks can drift into a gap as playback continues.
			target = clamp(low, ctx.time + seconds, high)
			seconds = target - ctx.time
			if sign * seconds < EPS then
				self:clear_pending_taps()
				return
			end
		end
		local total = (pair.prior_total or 0) + seconds
		self:action(actions, {
			type = "tap_seek", seconds = seconds, total = total, target = target,
			x = x, y = y, zone = zone, taps = taps,
		})
		self:action(actions, {
			type = "feedback", kind = "seek_total", value = total, zone = zone,
		})
		self.chain = {
			zone = zone, taps = taps, total = total, last_x = x, last_y = y,
			deadline = now + self:option_seconds(self.options.double_tap_ms),
		}
		return
	end
	local deadline = now + self:option_seconds(self.options.double_tap_ms)
	self.pending_single = {
		deadline = deadline, token = self.timer_seq,
		x = x, y = y, zone = zone,
	}
	self.chain = {
		zone = zone, taps = 1, last_x = x, last_y = y,
		deadline = deadline,
	}
end

function Gestures:handle_single_lift(round, now, actions, ctx)
	local press = round.press
	if not press then return end
	round.last_x, round.last_y = press.x, press.y
	if round.phase == "long_press" then
		local lp = round.long_press
		if lp then lp.cleaned = true end
		if lp and lp.applied then
			if not lp.overridden then
				self:action(actions, {
					type = "set_property", name = "speed", value = lp.original_speed,
					temporary = true, reason = "long-press-end",
				})
			end
			lp.restored = true
			self:action(actions, { type = "feedback", kind = "speed_end", value = lp.original_speed })
		elseif lp then
			self:action(actions, { type = "feedback", kind = "speed_end", value = lp.original_speed })
		end
		return
	end
	if press.consumed or press.moved then
		-- Diagonal/undecided movement never turns into a click.
		return
	end
	if round.phase ~= "press" and round.phase ~= "undecided" then return end
	self:complete_short_tap(round, now, actions, ctx)
end

function Gestures:fire_unlock(round, now, actions)
	local lock = round.lock
	if not lock then return end
	if lock.moved then return end
	round.phase = "locked_consumed"
	self.locked = false
	self:action(actions, { type = "unlock" })
	self:action(actions, { type = "hud_lock", locked = false })
end

function Gestures:handle_locked(round, cur, added_ids, removed_ids, moved_ids, now, actions)
	local lock = round.lock
	if not lock then return end
	local point = cur[lock.id]
	if point then
		if moved_ids[lock.id] then
			local dx, dy = point.x - lock.x, point.y - lock.y
			if math.sqrt(dx * dx + dy * dy) > self.options.deadzone then
				lock.moved = true
				round.timer = nil
			end
		end
		round.last_x, round.last_y = point.x, point.y
	else
		-- Primary finger lifted.
		local was_unlocked = round.phase == "locked_consumed"
		round.timer = nil
		if not was_unlocked and not lock.moved then
			self:action(actions, { type = "lock_hint" })
		end
		-- Extra fingers are ignored until every finger lifts.
		if self:touch_count() == 0 then
			self:end_round(now, actions, "locked-lift")
		else
			round.phase = "wait_all"
		end
	end
end

function Gestures:handle_control(round, cur, added_ids, moved_ids, removed_ids, now, actions)
	local id = round.primary
	local point = cur[id]
	if removed_ids[id] and not point then
		local last = self.last_points[id] or { x = round.last_x, y = round.last_y }
		round.last_x, round.last_y = last.x, last.y
		self:action(actions, {
			type = "control_up", x = last.x, y = last.y,
			capture = round.capture,
		})
		if self:touch_count() == 0 then
			self:end_round(now, actions, "control-up")
		else
			round.phase = "wait_all"
			round.capture = nil
		end
		return
	end
	if point and moved_ids[id] then
		round.last_x, round.last_y = point.x, point.y
		self:action(actions, {
			type = "control_move", x = point.x, y = point.y,
			capture = round.capture,
		})
	end
end

function Gestures:feed_touch(input, now, ctx)
	local actions = {}
	self:run_timers(now, actions)
	local cur, err = normalize_touches(input)
	if not cur then
		self:cancel(now, "invalid-touch", actions)
		return actions
	end
	local prev = self.touches
	local added, removed, moved = {}, {}, {}
	for id, point in pairs(cur) do
		self.last_points[id] = copy_point(point)
		local old = prev[id]
		if not old then
			added[#added + 1] = id
		elseif old.x ~= point.x or old.y ~= point.y then
			moved[id] = true
		end
	end
	local removed_ids = {}
	for id in pairs(prev) do
		if not cur[id] then
			removed[#removed + 1] = id
			removed_ids[id] = true
		end
	end
	sort_ids(added)
	-- Declared for readability; removed order is not significant.
	sort_ids(removed)
	local moved_ids = moved

	local count = 0
	for _ in pairs(cur) do count = count + 1 end

	if self.mode == "mouse" then
		local blocked = self.mouse.blocked
		local blocked_count = 0
		for _ in pairs(blocked) do blocked_count = blocked_count + 1 end
		if self.mouse.button_down then
			-- Never steal an active mouse drag; quarantine these ids until lift.
			for id in pairs(cur) do blocked[id] = true end
			if count == 0 then
				for id in pairs(blocked) do blocked[id] = nil end
			end
			self.touches = cur
			return actions
		end
		if blocked_count > 0 then
			if count == 0 then
				for id in pairs(blocked) do blocked[id] = nil end
				self.touches = {}
				return actions
			end
			self.touches = cur
			return actions
		end
		if count == 0 then
			self.touches = cur
			return actions
		end
		self:begin_touch_mode(ctx, now, actions)
		self:start_round(cur, added, ctx, now, actions)
		return actions
	end

	-- Touch mode.
	self.touches = cur
	local round = self.round
	if count == 0 then
		if round then
			local phase = round.phase
			if phase == "wait_all" or phase == "blocked" or phase == "locked_consumed" then
				self:end_round(now, actions, "lift")
				return actions
			end
			-- Finish regular lift for the tracked primary/pair below.
		else
			return actions
		end
	end
	if not round then
		if count > 0 then
			self:start_round(cur, added, ctx, now, actions)
		end
		return actions
	end

	if round.phase == "wait_all" or round.phase == "blocked" then
		if count == 0 then
			self:end_round(now, actions, "wait-all-end")
		end
		return actions
	end

	if round.phase == "locked" or round.phase == "locked_consumed" then
		-- Note: self.touches was assigned cur above, so touch_count() reflects
		-- the current snapshot in helpers.
		if count == 0 and round.phase == "locked_consumed" then
			self:end_round(now, actions, "locked-end")
		else
			self:handle_locked(round, cur, added, removed_ids, moved_ids, now, actions)
		end
		return actions
	end

	if round.phase == "camera" then
		local point, rect = cur[round.primary], round.capture.rect
		if count == 0 then
			if video_ready(ctx) and round.ctx.epoch == ctx.epoch then
				self:action(actions, { type = "screenshot", mode = "video" })
			end
			self:end_round(now, actions, "camera")
		elseif not point or count ~= 1 or not video_ready(ctx) or ctx.epoch ~= round.ctx.epoch
			or point.x < rect.ax or point.x > rect.bx or point.y < rect.ay or point.y > rect.by then
			round.timer, round.phase = nil, "blocked"
		else
			round.last_x, round.last_y = point.x, point.y
		end
		return actions
	end

	if round.phase == "shot" then
		if (#added > 0 and (#removed > 0 or round.shot.releasing)) or not video_ready(ctx) then
			round.phase = "blocked"
		else
			self:update_shot(round, cur, count, now, actions)
		end
		return actions
	end
	-- Only a stationary, unclaimed video touch can become a screenshot.
	-- Never repurpose a pinch, a frame step, or fingers left after a lift.
	if count >= 3 and #removed == 0 and now - round.start_time <= SHOT_ARRIVAL
		and (round.phase == "press" or (round.phase == "two_pending"
			and round.two.shot_eligible and not round.two.removed_id))
		and video_ready(round.ctx) and video_ready(ctx) then
		self:update_shot(round, cur, count, now, actions)
		return actions
	end

	-- Detect in-place ID replacement or a new finger while two are active.
	local tracked = {}
	if round.phase == "control" or round.phase == "press" or round.phase == "undecided"
		or round.phase == "horizontal" or round.phase == "vertical"
		or round.phase == "long_press" then
		if round.primary then tracked[#tracked + 1] = round.primary end
	elseif round.two then
		tracked[#tracked + 1] = round.two.ids[1]
		tracked[#tracked + 1] = round.two.ids[2]
	end
	local tracked_missing = false
	for _, id in ipairs(tracked) do
		if not cur[id] then tracked_missing = true end
	end
	local new_unexpected = false
	for _, id in ipairs(added) do
		local known = false
		for _, tid in ipairs(tracked) do if tid == id then known = true end end
		if not known then new_unexpected = true end
	end

	if tracked_missing and new_unexpected then
		-- Same-frame ID replacement: cancel and quarantined until all lift.
		round.cancel_reason = "id-replaced"
		self:add_cancel_cleanup(actions, round, now)
		round.timer = nil
		round.phase = "blocked"
		self:action(actions, { type = "canceled", reason = "id-replaced" })
		return actions
	end

	-- Phase-specific addition handling (second/third fingers).
	for _, new_id in ipairs(added) do
		if not tracked_missing then
			local active_count = count
			if round.phase == "control" then
				round.ignored[new_id] = true
			elseif round.phase == "vertical" or round.phase == "long_press" then
				if active_count >= 3 then
					-- Third finger aborts a two-finger-ish/long-press round; vertical
					-- already locked ignores extra fingers instead.
					if round.phase == "vertical" then
						round.ignored[new_id] = true
					else
						self:add_cancel_cleanup(actions, round, now)
						round.timer = nil
						round.phase = "blocked"
						self:action(actions, { type = "canceled", reason = "three-fingers" })
					end
				elseif round.phase == "long_press" then
					local lp = round.long_press
					if lp and lp.applied and not lp.overridden and not lp.restored then
						self:action(actions, {
							type = "set_property", name = "speed", value = lp.original_speed,
							temporary = true, reason = "long-press-end",
						})
						lp.restored = true
						self:action(actions, { type = "feedback", kind = "speed_end", value = lp.original_speed })
					end
					round.timer = nil
					local ids = self:active_ids()
					self:begin_two_finger(round, cur, { ids[1], ids[2] }, now,
						{ id1_time = round.start_time, id2_time = now, tap_eligible = false })
				else
					round.ignored[new_id] = true
				end
			elseif round.phase == "horizontal" then
				if active_count >= 3 then
					round.cancel_reason = "three-fingers"
					self:add_cancel_cleanup(actions, round, now)
					round.timer = nil
					round.phase = "blocked"
					self:action(actions, { type = "canceled", reason = "three-fingers" })
				else
					-- Second finger cancels the uncommitted seek and rolls back
					-- the temporary pause before entering two-finger mode.
					self:finish_horizontal(round, now, actions, "second-finger", false)
					local ids = self:active_ids()
					self:begin_two_finger(round, cur, { ids[1], ids[2] }, now,
						{ id1_time = round.start_time, id2_time = now, tap_eligible = false })
				end
			elseif round.phase == "press" or round.phase == "undecided" then
				if active_count >= 3 then
					self.chain = nil
					self.pending_single = nil
					self.timer_seq = self.timer_seq + 1
					round.timer = nil
					round.phase = "blocked"
					self:action(actions, { type = "canceled", reason = "three-fingers" })
				else
					self.chain = nil
					self.pending_single = nil
					self.timer_seq = self.timer_seq + 1
					round.timer = nil
					local ids = self:active_ids()
					local eligible = not round.press.moved and (now - round.start_time)
						<= TWO_ARRIVAL_MS / 1000
					self:begin_two_finger(round, cur, { ids[1], ids[2] }, now,
						{ id1_time = round.start_time, id2_time = now, tap_eligible = eligible })
				end
			elseif round.phase == "two_pending" or round.phase == "two_active"
				or round.phase == "two_consumed" then
				-- Third finger aborts pinch/pan and rolls back to baseline.
				round.cancel_reason = "three-fingers"
				self:add_cancel_cleanup(actions, round, now)
				round.timer = nil
				round.phase = "blocked"
				self:action(actions, { type = "canceled", reason = "three-fingers" })
			end
		end
	end

	round = self.round
	if not round then return actions end
	if round.phase == "wait_all" or round.phase == "blocked" then
		if count == 0 then self:end_round(now, actions, "aborted-end") end
		return actions
	end

	-- Primary/pair lift handling.
	if round.phase == "control" then
		self:handle_control(round, cur, added, moved_ids, removed_ids, now, actions)
		if count == 0 and self.round == round then
			self:end_round(now, actions, "control-up")
		end
		return actions
	elseif round.phase == "press" or round.phase == "undecided" or round.phase == "long_press" then
		local id = round.primary
		if not cur[id] then
			self:handle_single_lift(round, now, actions, ctx)
			if count == 0 then
				self:end_round(now, actions, "single-lift")
			else
				round.phase = "wait_all"
				round.timer = nil
			end
			return actions
		elseif moved_ids[id] and (round.phase == "press" or round.phase == "undecided") then
			self:process_press_move(round, cur, id, now, actions)
			return actions
		end
		return actions
	elseif round.phase == "horizontal" then
		local id = round.primary
		if not cur[id] then
			-- Keep the preview anchored to the original press, but recheck
			-- availability at lift in case the cache window has moved.
			local valid, _, low, high = self:seek_valid(ctx)
			local h = round.horizontal
			local commit = h.valid and valid and round.ctx.epoch == ctx.epoch
				and h.target >= low and h.target <= high
			self:finish_horizontal(round, now, actions, commit and "lift" or "unavailable", commit)
			if count == 0 then
				self:end_round(now, actions, "horizontal-lift")
			else
				round.phase = "wait_all"
				round.timer = nil
			end
			return actions
		elseif moved_ids[id] then
			self:emit_horizontal_update(round, cur[id], actions)
			return actions
		end
		return actions
	elseif round.phase == "vertical" then
		local id = round.primary
		if not cur[id] then
			self:finish_vertical(round, actions)
			if count == 0 then
				self:end_round(now, actions, "vertical-lift")
			else
				round.phase = "wait_all"
				round.timer = nil
			end
			return actions
		elseif moved_ids[id] then
			self:update_vertical(round, cur[id], actions)
		end
		return actions
	elseif round.phase == "two_pending" or round.phase == "two_active"
		or round.phase == "two_consumed" then
		local two = round.two
		if two.removed_id then
			-- One finger lifted; wait for the last one and possibly evaluate tap.
			if moved_ids then
				local remaining = two.remaining_id
				if remaining and cur[remaining] and moved_ids[remaining] then
					local p = cur[remaining]
					local last = two.last_points[remaining] or p
					two.max_move[remaining] = math.max(two.max_move[remaining] or 0,
						point_distance(p.x, p.y, last.x, last.y))
					two.last_points[remaining] = copy_point(p)
					local origin = two.points[remaining]
					if two.max_move[remaining] > self.options.deadzone
						or point_distance(p.x, p.y, origin.x, origin.y) > self.options.deadzone then
						two.tap_eligible = false
					end
				end
			end
			if count == 0 then
				if round.phase == "two_pending" or round.phase == "two_consumed" then
					self:finish_two_finger(round, now, actions, "lift")
				elseif round.phase == "two_active" then
					if two and not two.cleaned then
						two.cleaned = true
						self:action(actions, { type = "zoompan_end" })
					end
				end
				self:end_round(now, actions, "two-lift")
			end
			return actions
		end
		-- Check which tracked pair fingers are still present.
		local present = 0
		for _, id in ipairs(two.ids) do
			if cur[id] then present = present + 1 end
		end
		if present < 2 then
			if present == 1 then
				for _, id in ipairs(two.ids) do
					if not cur[id] then
						two.lift_times[id] = now
						local lp = self.last_points[id] or two.last_points[id]
						if lp then
							if not two.lift_points then two.lift_points = {} end
							two.lift_points[id] = copy_point(lp)
						end
					else
						two.remaining_id = id
						local point, start = cur[id], two.points[id]
						if point_distance(point.x, point.y, start.x, start.y) > self.options.deadzone then
							two.tap_eligible = false
						end
						two.last_points[id] = copy_point(point)
					end
				end
				two.removed_id = true
				if round.phase == "two_active" and two.active then
					-- Pinch/pan ends when the first finger lifts; the remaining
					-- finger must not become a new gesture.
					if not two.cleaned then
						two.cleaned = true
						self:action(actions, { type = "zoompan_end" })
					end
					round.phase = "two_active"
				end
				return actions
			else
				-- Both lifted in the same snapshot.
				two.lift_times[two.ids[1]] = now
				two.lift_times[two.ids[2]] = now
				if not two.lift_points then two.lift_points = {} end
				for _, id in ipairs(two.ids) do
					local lp = self.last_points[id] or two.last_points[id]
					if lp then two.lift_points[id] = copy_point(lp) end
				end
				if round.phase == "two_pending" or round.phase == "two_consumed" then
					self:finish_two_finger(round, now, actions, "lift")
				elseif round.phase == "two_active" then
					if not two.cleaned then
						two.cleaned = true
						self:action(actions, { type = "zoompan_end" })
					end
				end
				self:end_round(now, actions, "two-lift")
				return actions
			end
		end
		self:update_two_finger(round, cur, moved_ids, now, actions)
		return actions
	end
	return actions
end

function Gestures:observed_mouse_pos(mouse, now)
	local actions = {}
	self:run_timers(now, actions)
	if type(mouse) ~= "table" or not finite(mouse.x) or not finite(mouse.y) then
		self.mouse.last_pos = nil
		return actions, self.mode == "mouse"
	end
	local hover = mouse.hover ~= false
	local prev = self.mouse.last_pos
	self.mouse.last_pos = { x = mouse.x, y = mouse.y, hover = hover }
	if self.mode == "mouse" then
		self.mouse.last_hover = hover
		return actions, true
	end
	local active = self:touch_count() > 0
	if active then
		-- Suspicious movement while touching is ignored; keep the baseline at
		-- the current position so stale deltas cannot trigger later.
		self.mouse.anchor = { x = mouse.x, y = mouse.y }
		return actions, false
	end
	if now < self.mouse.suppress_until then
		self.mouse.anchor = { x = mouse.x, y = mouse.y }
		return actions, false
	end
	if prev and prev.x == mouse.x and prev.y == mouse.y then
		-- Hover-only transition: never a takeover.
		self.mouse.last_hover = hover
		return actions, false
	end
	if self.mouse.echo_until > 0 and now <= self.mouse.echo_until and self.mouse.last_touch_pos then
		local lp = self.mouse.last_touch_pos
		if math.abs(mouse.x - lp.x) <= 2 and math.abs(mouse.y - lp.y) <= 2 then
			-- Same-position echo shortly after touch lift: ignore without
			-- moving the anchor or forwarding a hover update.
			return actions, false
		end
	end
	if not self.mouse.anchor then
		self.mouse.anchor = { x = mouse.x, y = mouse.y }
		return actions, false
	end
	local dx, dy = mouse.x - self.mouse.anchor.x, mouse.y - self.mouse.anchor.y
	if math.sqrt(dx * dx + dy * dy) >= self.options.mouse_threshold - 1e-9 then
		self:mouse_takeover(now, actions, "mouse-move")
		self.mouse.last_hover = hover
		return actions, true
	end
	return actions, false
end

-- Called for real explicit mouse buttons/wheels before they are dispatched.
-- info = {event='down'|'up'|'press', button=boolean, chord=string, scale=number}
function Gestures:observed_mouse_event(info, now)
	info = info or {}
	local actions = {}
	self:run_timers(now, actions)
	if self.mode == "touch" then
		self:mouse_takeover(now, actions, "mouse-button")
		if info.button and (info.event == "down" or info.event == "press") then
			self.mouse.button_down = true
		end
		return actions, true
	end
	if info.button then
		local event = info.event
		if event == "down" or event == "press" then
			self.mouse.button_down = true
		elseif event == "up" then
			self.mouse.button_down = false
		end
	end
	return actions, true
end

function Gestures:mouse_takeover(now, actions, reason)
	local round = self.round
	if round then
		round.cancel_reason = "mouse-takeover"
		self:add_cancel_cleanup(actions, round, now)
		round.timer = nil
	end
	self.pending_single = nil
	self.chain = nil
	self.two_tap = nil
	self.timer_seq = self.timer_seq + 1
	-- Quarantine every currently down finger until all lift.
	for id in pairs(self.touches) do
		self.mouse.blocked[id] = true
	end
	self.round = nil
	local was_locked = self.locked
	self.locked = false
	if was_locked then
		self:action(actions, { type = "unlock" })
		self:action(actions, { type = "hud_lock", locked = false })
	end
	self.mode = "mouse"
	self.mouse.button_down = false
	if self.mouse.last_pos then
		self.mouse.anchor = { x = self.mouse.last_pos.x, y = self.mouse.last_pos.y }
	end
	self.mouse.echo_until = 0
	self:action(actions, { type = "mode", mode = "mouse", reason = reason })
	return actions
end

function Gestures:note_layout_change(now)
	self.mouse.suppress_until = now + 0.12
	self.mouse.anchor = nil
end

function Gestures:property_observed(name, value, is_external, now)
	self.current[name] = value
	local round = self.round
	if not round then return end
	if name == "pause" and round.phase == "horizontal" and round.horizontal then
		local h = round.horizontal
		if h.pause_owned and is_external and value ~= true then
			h.pause_overridden = true
		end
	elseif name == "speed" and round.phase == "long_press" and round.long_press then
		local lp = round.long_press
		if lp.applied and is_external and math.abs((tonumber(value) or 0) - lp.applied_speed) > 1e-6 then
			lp.overridden = true
		end
	elseif (name == "zoom" or name == "pan_x" or name == "pan_y") and round.two then
		local two = round.two
		if two.active and is_external and value ~= two.last_written[name] then
			two.overridden[name] = true
		end
	end
end

function Gestures:set_lock(locked, now)
	local actions = {}
	self:run_timers(now, actions)
	if locked and not self.locked then
		if self.round then
			self.round.cancel_reason = "lock"
			self:add_cancel_cleanup(actions, self.round, now)
			self.round.timer = nil
			if self:touch_count() == 0 then
				self:end_round(now, actions, "lock")
			else
				self.round.phase = "wait_all"
			end
		end
		self.pending_single = nil
		self.chain = nil
		self.two_tap = nil
		self.timer_seq = self.timer_seq + 1
		self.locked = true
	elseif not locked and self.locked then
		self.locked = false
	end
	self:action(actions, { type = "hud_lock", locked = self.locked })
	return actions
end

function Gestures:clear_mouse_button()
	self.mouse.button_down = false
end

function Gestures:reset_all(now, actions)
	-- Used by adapter shutdown/disable; restores state without emitting seek.
	self:cancel(now, "shutdown", actions)
	if self.locked then
		self.locked = false
		self:action(actions, { type = "unlock" })
		self:action(actions, { type = "hud_lock", locked = false })
	end
	self.mode = "mouse"
	self.mouse.button_down = false
	self.mouse.blocked = {}
	self.mouse.anchor = self.mouse.last_pos and { x = self.mouse.last_pos.x, y = self.mouse.last_pos.y } or nil
	self:action(actions, { type = "mode", mode = "mouse", reason = "reset" })
end

Gestures._test = {
	zone_for_x = zone_for_x,
	normalize_touches = normalize_touches,
	compute_zoompan = compute_zoompan,
	base_video_size = base_video_size,
	clamp = clamp,
}

return Gestures
