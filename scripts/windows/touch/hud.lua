-- playkit_touch/hud.lua - touch feedback, progress preview and thumbfast bridge.
--
-- Newly authored for mpv_PlayKit (TLS).  The HUD is drawn on its own OSD
-- overlay (never through global OSD messages), coalesces updates to ~60 Hz and
-- sends thumbfast requests at ~25 Hz while a preview is active.  It owns the
-- lifecycle of its own thumbnail requests so a late decode result or a late
-- clear can never remove another owner's preview.

local Hud = {}
local t = playkit_ui.module("touch")

local OVERLAY_INTERVAL = 1 / 60
local THUMB_INTERVAL = 1 / 25
local FEEDBACK_DURATION = 1.2
local TOAST_DURATION = 1.8
local LOCK_HINT_DURATION = 2.4
local LOCK_SIZE = 80 -- OSD pixels at 720p to 1080p
local PANEL_HEIGHT = 92
local PANEL_HEIGHT_SMALL = 66
local PANEL_TOP = 18

local function clamp(minimum, value, maximum)
	if value < minimum then return minimum end
	if value > maximum then return maximum end
	return value
end

local function finite(value)
	return type(value) == "number" and value == value
		and value ~= math.huge and value ~= -math.huge
end

local function floor(value) return math.floor(value + 0.000001) end

local function format_clock(seconds, always_hours)
	seconds = tonumber(seconds) or 0
	if seconds < 0 then seconds = 0 end
	seconds = floor(seconds)
	local hours = floor(seconds / 3600)
	local minutes = floor((seconds % 3600) / 60)
	local secs = floor(seconds % 60)
	if always_hours or hours > 0 then
		return string.format("%02d:%02d:%02d", hours, minutes, secs)
	end
	return string.format("%02d:%02d", minutes, secs)
end

local function format_delta(delta)
	delta = tonumber(delta) or 0
	local sign = delta < 0 and "-" or "+"
	local absolute = math.abs(delta)
	if absolute >= 3600 then
		return sign .. format_clock(absolute, true)
	end
	return sign .. format_clock(absolute, false)
end

local function format_seconds_total(total)
	local value = tonumber(total) or 0
	local sign = value < 0 and "-" or "+"
	local absolute = math.abs(value)
	if absolute >= 60 then
		local minutes = floor(absolute / 60)
		local seconds = floor(absolute % 60)
		return string.format("%s%02d:%02d", sign, minutes, seconds)
	end
	return string.format("%s%ds", sign, floor(absolute))
end

local function escape_ass(text)
	text = tostring(text or "")
	text = text:gsub("\\", "\\\\")
	text = text:gsub("{", "\\{")
	text = text:gsub("}", "\\}")
	return text
end

-- Approximate glyph advances without allocating a second overlay or calling
-- mpv on each movement. Reserve a full em for CJK, and allow for bold digits.
local function panel_font(text, width, short_side)
	local units = 0
	for i = 1, #text do
		local byte = text:byte(i)
		if byte >= 192 then units = units + 1
		elseif byte == 32 or byte == 58 or byte == 46 then units = units + 0.4
		elseif byte < 128 then units = units + 0.68 end
	end
	-- Match panel_geometry's short-side scaling even in portrait mode.
	local limit = 36 * clamp(1, short_side / 1080, 2)
	return math.max(1, floor(math.min(math.max(22, short_side * 0.052), limit,
		(width - 24) / math.max(units, 1))))
end

local function text_event(x, y, align, size, text, opts)
	opts = opts or {}
	local color = opts.color or "FFFFFF"
	local outline = opts.outline or 3
	local alpha = opts.alpha or "00"
	local font = opts.font and ("\\fn" .. opts.font) or ""
	return string.format(
		"{\\an%d\\pos(%d,%d)\\fs%d%s\\b%d\\bord%.1f\\shad0\\1c&H%s&\\3c&H000000&\\1a&H%s&}%s",
		align, floor(x), floor(y), floor(size), font, opts.bold == false and 0 or 1,
		outline, color, alpha, escape_ass(text)
	)
end

local function rect_event(ax, ay, bx, by, color, alpha)
	ax, ay, bx, by = floor(ax), floor(ay), floor(bx), floor(by)
	if bx <= ax or by <= ay then return "" end
	return string.format(
		"{\\an7\\pos(0,0)\\p1\\bord0\\shad0\\blur0\\1c&H%s&\\1a&H%s&}m %d %d l %d %d l %d %d l %d %d l %d %d{\\p0}",
		color or "FFFFFF", alpha or "40", ax, ay, bx, ay, bx, by, ax, by, ax, ay
	)
end

function Hud.new(mp, options, deps)
	options = options or {}
	deps = deps or {}
	local self = setmetatable({}, { __index = Hud })
	self.mp = mp
	self.options = options
	self.deps = deps
	self.overlay = mp.create_osd_overlay("ass-events")
	self.overlay.z = 2500
	self.overlay_id = self.overlay.id
	self.overlay_visible = false
	self.last_overlay_data = nil

	self.preview = nil
	self.preview_active = false
	self.preview_started = false
	self.last_overlay_time = -math.huge
	self.last_thumb_time = -math.huge
	self.thumb_owner = false
	self.thumb_cleared = false
	self.thumb_available_seen = false
	self.overlay_timer = nil
	self.overlay_timer_token = 0
	self.thumb_timer = nil
	self.thumb_timer_token = 0
	self.feedback = nil
	self.feedback_timer = nil
	self.feedback_token = 0
	self.lock = { locked = false, button_visible = false }
	self.lock_hint = false
	self.lock_hint_until = 0
	self.generation = 0
	self.counters = {
		overlay_updates = 0,
		thumb_requests = 0,
		thumb_clears = 0,
		preview_updates_received = 0,
	}
	return self
end

function Hud:destroy()
	self:stop_frame_tracking()
	self.generation = self.generation + 1
	if self.overlay_timer then
		self.overlay_timer:kill()
		self.overlay_timer = nil
	end
	if self.thumb_timer then
		self.thumb_timer:kill()
		self.thumb_timer = nil
	end
	if self.feedback_timer then
		self.feedback_timer:kill()
		self.feedback_timer = nil
	end
	if self.thumb_owner then
		self:send_thumb_clear()
	end
	self.preview_active = false
	self.preview = nil
	self.feedback = nil
	self.overlay:remove()
	self.overlay_visible = false
	self.last_overlay_data = nil
end

function Hud:display_size()
	local width, height = 0, 0
	if self.deps.get_display then
		local size = self.deps.get_display()
		if type(size) == "table" then
			width, height = tonumber(size.width) or 0, tonumber(size.height) or 0
		end
	end
	if (width <= 0 or height <= 0) and self.preview then
		width = tonumber(self.preview.width) or width
		height = tonumber(self.preview.height) or height
	end
	if width <= 0 then width = 1280 end
	if height <= 0 then height = 720 end
	return width, height
end

function Hud:lock_rect()
	local width, height = self:display_size()
	-- Use the same left-center rectangle for drawing and hit testing.
	-- Grow on high-resolution screens and leave room for controls in PiP.
	local short = math.min(width, height)
	local preferred = LOCK_SIZE * clamp(1, short / 1080, 2)
	local size = floor(math.min(preferred, math.max(44, short / 8), short))
	local ax = floor(math.min(size / 4, (width - size) / 2))
	local ay = floor((height - size) / 2)
	return { ax = ax, ay = ay, bx = ax + size, by = ay + size, size = size }
end

function Hud:camera_rect()
	if not self.lock.camera_visible or self.lock.locked then return nil end
	local lock = self:lock_rect()
	local bottom = lock.ay - floor(lock.size * 0.15)
	-- Keep clear of the title bar in small picture-in-picture windows.
	if bottom - lock.size < 48 then return nil end
	return { ax = lock.ax, bx = lock.bx, ay = bottom - lock.size, by = bottom, size = lock.size }
end

function Hud:in_lock_button(x, y)
	if not self.lock.button_visible or self.lock.locked then return false end
	local rect = self:lock_rect()
	return x >= rect.ax and x <= rect.bx and y >= rect.ay and y <= rect.by
end

function Hud:panel_geometry(width, height, small)
	local scale = clamp(1, math.min(width, height) / 1080, 2)
	local panel_height = (small and PANEL_HEIGHT_SMALL or PANEL_HEIGHT) * scale
	if height < panel_height + PANEL_TOP + 8 then
		panel_height = math.max(48, height - 8)
	end
	local panel_y = PANEL_TOP
	if panel_y + panel_height > height - 4 then panel_y = math.max(4, height - 4 - panel_height) end
	local left = 8
	if self.lock.locked or self.lock.button_visible then
		local button = self:camera_rect() or self:lock_rect()
		if panel_y + panel_height >= button.ay then left = button.bx + 8 end
	end
	local panel_width = math.max(1, math.min(width - left - 8, math.max(500, width * 0.54)))
	local panel_x = math.max(left, floor((width - panel_width) / 2))
	return panel_x, panel_y, panel_width, panel_height
end

function Hud:draw_panel(parts, width, height, small)
	local px, py, pw, ph = self:panel_geometry(width, height, small)
	parts[#parts + 1] = rect_event(px, py, px + pw, py + ph, "000000", "38")
	return px, py, pw, ph
end

local function draw_button(parts, rect, icon, locked)
	local accent = locked and "6861FF" or "682167"
	parts[#parts + 1] = rect_event(rect.ax, rect.ay, rect.bx, rect.by, "000000", "50")
	parts[#parts + 1] = rect_event(rect.ax + 2, rect.ay + 2, rect.bx - 2, rect.by - 2, accent, locked and "20" or "60")
	local cx = (rect.ax + rect.bx) / 2
	local cy = (rect.ay + rect.by) / 2
	parts[#parts + 1] = text_event(cx, cy, 5, floor(rect.size * 0.6), icon, {
		font = "MaterialIconsRound-Regular", color = "FFFFFF", outline = 1.5,
	})
end

function Hud:draw_lock(parts, width, height)
	if not self.lock.locked and not self.lock.button_visible then return end
	local camera = self:camera_rect()
	if camera then draw_button(parts, camera, "photo_camera", false) end
	draw_button(parts, self:lock_rect(), self.lock.locked and "lock" or "lock_open", self.lock.locked)
end

function Hud:preview_text(data)
	local direction = ""
	if (tonumber(data.dx) or 0) < 0 then
		direction = "<<  "
	elseif (tonumber(data.dx) or 0) > 0 then
		direction = ">>  "
	end
	return direction .. format_clock(data.target, true) .. " / "
		.. format_clock(data.duration, true) .. "   " .. format_delta(data.delta)
end

function Hud:draw_preview(parts, width, height, data)
	data = data or self.preview
	if not data then return end
	local px, py, pw, ph = self:draw_panel(parts, width, height, false)
	local line_y = py + math.floor(ph * 0.34)
	local text
	if data.kind == "frame_step" then
		local ms = finite(data.target) and floor(math.max(0, data.target) * 1000 + 0.5)
		local clock = ms and (format_clock(ms / 1000, true) .. string.format(".%03d", ms % 1000)) or "--:--:--.---"
		text = t(data.forward and "next_frame" or "prev_frame", clock)
		if finite(data.duration) and data.duration > 0 and pw >= 420 then
			text = text .. " / " .. format_clock(data.duration, true)
		end
	else
		text = self:preview_text(data)
	end
	local size = panel_font(text, pw, math.min(width, height))
	parts[#parts + 1] = text_event(px + pw / 2, line_y, 5, size, text, {
		color = "FFFFFF", outline = 3,
	})
	local bar_ax = px + 24
	local bar_bx = px + pw - 24
	local bar_y = py + ph - 24
	local bar_h = 6
	parts[#parts + 1] = rect_event(bar_ax, bar_y, bar_bx, bar_y + bar_h, "FFFFFF", "80")
	local duration = tonumber(data.duration) or 0
	local target = tonumber(data.target) or 0
	local fraction = duration > 0 and clamp(0, target / duration, 1) or 0
	local fill_bx = bar_ax + (bar_bx - bar_ax) * fraction
	if fill_bx > bar_ax then
		parts[#parts + 1] = rect_event(bar_ax, bar_y, fill_bx, bar_y + bar_h, "682167", "10")
	end
end

function Hud:feedback_text(fb)
	local kind = fb.kind
	if kind == "volume" then
		return t("volume", tonumber(fb.value) or 0)
	elseif kind == "brightness" then
		local value = tonumber(fb.value) or 0
		return t("brightness", math.floor(value + 0.5))
	elseif kind == "zoom" then
		local zoom = tonumber(fb.value) or 0
		return t("zoom", 2 ^ zoom)
	elseif kind == "speed" then
		if fb.applied == false then return nil end
		return t("speed", tonumber(fb.value) or 2)
	elseif kind == "seek_total" then
		local total = tonumber(fb.value) or 0
		return t(total < 0 and "rewind" or "forward", format_seconds_total(math.abs(total)))
	elseif kind == "speed_end" then
		return nil
	end
	return t(kind)
end

function Hud:draw_feedback(parts, width, height)
	local fb = self.feedback
	if not fb then return end
	local text = self:feedback_text(fb)
	if not text then return end
	local has_bar = fb.kind == "volume" or fb.kind == "brightness"
	local px, py, pw, ph = self:draw_panel(parts, width, height, not has_bar)
	local text_y = has_bar and (py + math.floor(ph * 0.34)) or (py + math.floor(ph / 2))
	local size = panel_font(text, pw, math.min(width, height))
	parts[#parts + 1] = text_event(px + pw / 2, text_y, 5, size, text, {
		color = "FFFFFF", outline = 3,
	})
	if has_bar then
		local fraction = 0
		if fb.kind == "volume" then
			local max_value = tonumber(fb.max) or 130
			fraction = max_value > 0 and clamp(0, (tonumber(fb.value) or 0) / max_value, 1) or 0
		else
			fraction = clamp(0, ((tonumber(fb.value) or 0) + 100) / 200, 1)
		end
		local bar_ax, bar_bx, bar_y, bar_h = px + 24, px + pw - 24, py + ph - 24, 6
		parts[#parts + 1] = rect_event(bar_ax, bar_y, bar_bx, bar_y + bar_h, "FFFFFF", "80")
		local fill_bx = bar_ax + (bar_bx - bar_ax) * fraction
		if fill_bx > bar_ax then
			parts[#parts + 1] = rect_event(bar_ax, bar_y, fill_bx, bar_y + bar_h, "682167", "10")
		end
	end
end

function Hud:build_overlay()
	local width, height = self:display_size()
	local parts = {}
	if self.preview_active and self.options.preview ~= false then
		self:draw_preview(parts, width, height)
	elseif self.feedback and self.feedback.kind == "frame_step" then
		self:draw_preview(parts, width, height, self.feedback)
	elseif self.feedback then
		self:draw_feedback(parts, width, height)
	end
	self:draw_lock(parts, width, height)
	return table.concat(parts, "\n"), width, height
end

function Hud:sync_overlay(force)
	local data, width, height = self:build_overlay()
	if data == "" then
		if self.overlay_visible then
			self.overlay:remove()
			self.overlay_visible = false
			self.last_overlay_data = nil
		end
		return
	end
	if not force and self.overlay_visible and self.last_overlay_data == data
		and self.overlay.res_x == width and self.overlay.res_y == height then
		return
	end
	self.overlay.res_x = width
	self.overlay.res_y = height
	self.overlay.data = data
	self.overlay.z = 2500
	self.overlay:update()
	self.overlay_visible = true
	self.last_overlay_data = data
	self.counters.overlay_updates = self.counters.overlay_updates + 1
end

function Hud:schedule_overlay_flush(now)
	if self.overlay_timer then return end
	local deps = self.deps
	local wait = math.max(0, OVERLAY_INTERVAL - (now - self.last_overlay_time))
	self.overlay_timer_token = self.overlay_timer_token + 1
	local token = self.overlay_timer_token
	local generation = self.generation
	self.overlay_timer = self.mp.add_timeout(wait, function()
		if token ~= self.overlay_timer_token then return end
		self.overlay_timer = nil
		local ok, err = pcall(function()
			local time_now = self.mp.get_time()
			self:sync_overlay(true)
			self.last_overlay_time = time_now
		end)
		if not ok then self:report_error(err) end
	end)
end

function Hud:report_error(err)
	if self.deps.on_error then
		pcall(self.deps.on_error, err)
	end
end

function Hud:request_overlay_update(force)
	local now = self.mp.get_time()
	local interval_elapsed = now - self.last_overlay_time >= OVERLAY_INTERVAL - 1e-9
	if force or interval_elapsed then
		self.pending_visual = false
		self:sync_overlay(force)
		self.last_overlay_time = now
	else
		self.pending_visual = true
		self:schedule_overlay_flush(now)
	end
end

function Hud:thumb_info()
	if self.deps.get_thumbnail then
		local info = self.deps.get_thumbnail()
		if type(info) == "table" then return info end
	end
	return nil
end

function Hud:send_thumb_clear()
	local mp = self.mp
	mp.commandv("script-message-to", "thumbfast", "clear")
	self.counters.thumb_clears = self.counters.thumb_clears + 1
	self.thumb_owner = false
	self.thumb_cleared = true
end

function Hud:thumb_position(data)
	local info = self:thumb_info()
	if not info or info.disabled then return nil end
	local thumb_w, thumb_h = tonumber(info.width) or 0, tonumber(info.height) or 0
	if thumb_w <= 0 or thumb_h <= 0 then return nil end
	local width, height = self:display_size()
	local margin = 16
	if width < thumb_w + margin * 2 or height < thumb_h + margin * 2 then return nil end
	local _, top, _, panel_height = self:panel_geometry(width, height, false)
	local hud_bottom = top + panel_height + 8
	local finger_x = tonumber(data.x) or width / 2
	local finger_y = tonumber(data.y) or height / 2
	local gap = 18
	local above_y = finger_y - gap - thumb_h
	if above_y < hud_bottom then
		-- Not enough room above the finger below the time panel: hide the
		-- picture; the text/time preview remains readable.
		return nil
	end
	local y = clamp(hud_bottom, above_y, height - thumb_h - margin)
	local left = margin
	if self.lock.button_visible or self.lock.locked then
		local lock = self:lock_rect()
		local first = self:camera_rect() or lock
		if y + thumb_h >= first.ay and y <= lock.by then left = lock.bx + margin end
	end
	if left + thumb_w + margin > width then return nil end
	local x = clamp(left, finger_x - thumb_w / 2, width - thumb_w - margin)
	return floor(x), floor(y), thumb_w, thumb_h
end

function Hud:sync_thumbnail(force)
	if not self.preview_active or self.options.preview == false then return end
	local now = self.mp.get_time()
	if not force and now - self.last_thumb_time < THUMB_INTERVAL - 1e-9 then
		self.pending_thumb = true
		self:schedule_thumb_flush(now)
		return
	end
	self.pending_thumb = false
	self.last_thumb_time = now
	local data = self.preview
	if not data then return end
	local x, y = self:thumb_position(data)
	if not x or not y then
		if self.thumb_owner or not self.thumb_cleared then
			self:send_thumb_clear()
		end
		return
	end
	local target = tonumber(data.target) or 0
	local thumb_time = target
	if self.deps.get_thumb_time then
		local adjusted = self.deps.get_thumb_time(target)
		if finite(adjusted) then thumb_time = adjusted end
	end
	self.mp.commandv("script-message-to", "thumbfast", "thumb",
		string.format("%.3f", thumb_time), tostring(x), tostring(y))
	self.thumb_owner = true
	self.thumb_cleared = false
	self.counters.thumb_requests = self.counters.thumb_requests + 1
	self.thumb_available_seen = true
end

function Hud:schedule_thumb_flush(now)
	if self.thumb_timer then return end
	local wait = math.max(0, THUMB_INTERVAL - (now - self.last_thumb_time))
	self.thumb_timer_token = self.thumb_timer_token + 1
	local token = self.thumb_timer_token
	local generation = self.generation
	self.thumb_timer = self.mp.add_timeout(wait, function()
		if token ~= self.thumb_timer_token then return end
		self.thumb_timer = nil
		local ok, err = pcall(function()
			if self.pending_thumb and self.preview_active then
				self.pending_thumb = false
				self:sync_thumbnail(true)
			end
		end)
		if not ok then self:report_error(err) end
	end)
end

function Hud:show_preview_update(data)
	if self.options.preview == false then return end
	self.counters.preview_updates_received = self.counters.preview_updates_received + 1
	local first = not self.preview_active
	if first then
		self.preview_started = true
		self.preview_active = true
		self.thumb_cleared = false
		self.thumb_available_seen = false
		self.last_overlay_time = -math.huge
		self.last_thumb_time = -math.huge
	end
	self.preview = data
	local now = self.mp.get_time()
	if first then
		self:sync_overlay(true)
		self.last_overlay_time = now
		self:sync_thumbnail(true)
	else
		self:request_overlay_update(false)
		self:sync_thumbnail(false)
	end
end

function Hud:hide_preview(reason)
	local had_preview = self.preview_active or self.thumb_owner
	self.preview_active = false
	self.preview_started = false
	self.preview = nil
	self.pending_thumb = false
	self.pending_visual = false
	self.thumb_timer_token = self.thumb_timer_token + 1
	if self.thumb_timer then
		self.thumb_timer:kill()
		self.thumb_timer = nil
	end
	self.overlay_timer_token = self.overlay_timer_token + 1
	if self.overlay_timer then
		self.overlay_timer:kill()
		self.overlay_timer = nil
	end
	if had_preview then
		self:send_thumb_clear()
	end
	self:sync_overlay(true)
end

function Hud:set_lock(locked, button_visible, camera_visible)
	self.lock.camera_visible = button_visible and camera_visible
	self.lock.locked = locked == true
	self.lock.button_visible = button_visible == true
	if self.lock.locked then self.lock_hint = false end
	self:request_overlay_update(true)
end

function Hud:show_lock_hint(now)
	self:stop_frame_tracking()
	self.feedback = {
		kind = "lock_hint",
		expires = (tonumber(now) or self.mp.get_time()) + LOCK_HINT_DURATION,
	}
	self:schedule_feedback_expiry(LOCK_HINT_DURATION)
	self:request_overlay_update(true)
end

function Hud:lock_hint_visible()
	return self.feedback ~= nil and self.feedback.kind == "lock_hint"
end

function Hud:schedule_feedback_expiry(duration)
	if self.feedback_timer then self.feedback_timer:kill() end
	self.feedback_token = self.feedback_token + 1
	local token = self.feedback_token
	local generation = self.generation
	self.feedback_timer = self.mp.add_timeout(duration, function()
		if token ~= self.feedback_token then return end
		self.feedback_timer = nil
		local ok, err = pcall(function()
			self:hide_feedback()
		end)
		if not ok then self:report_error(err) end
	end)
end

-- A native step can finish after the fingers lift. Follow mpv's actual
-- decoded timestamp while the touch panel is visible, including VFR clips.
function Hud:stop_frame_tracking()
	if self.frame_observer then
		self.mp.unobserve_property(self.frame_observer)
		self.frame_observer = nil
	end
end

function Hud:show_frame_step(forward)
	self.feedback = {
		kind = "frame_step", forward = forward,
		target = self.mp.get_property_number("time-pos"),
		duration = self.mp.get_property_number("duration"),
	}
	if not self.frame_observer then
		local function on_time(_, value)
			if self.frame_observer ~= on_time or not finite(value) then return end
			local fb = self.feedback
			if fb and fb.kind == "frame_step" and fb.target ~= value then
				fb.target = value
				self:request_overlay_update(false)
			end
		end
		self.frame_observer = on_time
		self.mp.observe_property("time-pos", "number", on_time)
	end
	self:schedule_feedback_expiry(FEEDBACK_DURATION)
	self:request_overlay_update(true)
end

function Hud:show_feedback(kind, payload)
	payload = payload or {}
	if kind == "speed_end" then
		if self.feedback and self.feedback.kind == "speed" then
			self.feedback = nil
			if self.feedback_timer then
				self.feedback_timer:kill()
				self.feedback_timer = nil
			end
			self:request_overlay_update(true)
		end
		return
	end
	if kind == "speed" and payload.applied == false then
		return
	end
	self:stop_frame_tracking()
	local fb = {
		kind = kind,
		value = payload.value,
		initial = payload.initial,
		min = payload.min,
		max = payload.max,
		applied = payload.applied,
	}
	if kind == "seek_total" then
		-- payload.value is the cumulative signed total in seconds.
		fb.value = payload.value
		if self.feedback and self.feedback.kind == "seek_total"
			and tonumber(self.feedback.value) == tonumber(payload.value) then
			-- Keep the same toast readable.
		end
	end
	self.feedback = fb
	local duration = FEEDBACK_DURATION
	if kind == "seek_unavailable" or kind == "zoom_reset" or kind == "seek_total"
		or kind == "speed" then
		duration = TOAST_DURATION
	end
	self:schedule_feedback_expiry(duration)
	self:request_overlay_update(true)
end

function Hud:show_lock_prompt()
	self:show_lock_hint(self.mp.get_time())
end

function Hud:hide_feedback()
	self:stop_frame_tracking()
	if self.feedback_timer then
		self.feedback_timer:kill()
		self.feedback_timer = nil
	end
	self.feedback_token = self.feedback_token + 1
	self.feedback = nil
	self:request_overlay_update(true)
end

function Hud:clear_all()
	self:stop_frame_tracking()
	self.generation = self.generation + 1
	self.preview_active = false
	self.preview = nil
	self.feedback = nil
	self.pending_thumb = false
	self.pending_visual = false
	if self.overlay_timer then self.overlay_timer:kill(); self.overlay_timer = nil end
	if self.thumb_timer then self.thumb_timer:kill(); self.thumb_timer = nil end
	if self.feedback_timer then self.feedback_timer:kill(); self.feedback_timer = nil end
	if self.thumb_owner then self:send_thumb_clear() end
	self.overlay:remove()
	self.overlay_visible = false
end

Hud._test = {
	format_clock = format_clock,
	format_delta = format_delta,
	format_seconds_total = format_seconds_total,
	escape_ass = escape_ass,
	OVERLAY_INTERVAL = OVERLAY_INTERVAL,
	THUMB_INTERVAL = THUMB_INTERVAL,
}

return Hud
