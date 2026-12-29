-- playkit_touch/adapter.lua - mpv/uosc bridge for Windows native touch.
--
-- Newly authored for mpv_PlayKit (TLS).  Loaded by the Windows-only uosc patch
-- inside uosc's Lua environment.  The adapter owns the touch-pos / mouse-pos
-- observers, uosc control hit testing and dispatch, touch layout scale,
-- visibility timer, thumbnail/HUD bridge, Windows touch lock and cleanup.
-- It never modifies user files and never installs a service or global hook.

local mp = require "mp"
local msg = require "mp.msg"
local mp_options = require "mp.options"
local utils = require "mp.utils"
local unpack = unpack or table.unpack

local Adapter = {}
local current = nil
local messages_registered = false
local warn_once_flags = {}
local warn_once_order = {}
local warning_count = 0

local DEFAULTS = {
	enabled = true,
	touch_scale = 1.4,
	auto_hide_ms = 3000,
	gesture_deadzone = 12,
	axis_ratio = 1.25,
	mouse_threshold = 6,
	mouse_echo_ms = 120,
	double_tap_ms = 280,
	double_tap_seek = 10,
	hold_ms = 450,
	hold_speed = 2.0,
	seek_ratio = 0.10,
	seek_min_seconds = 30,
	seek_max_seconds = 600,
	preview = true,
	pinch = true,
	debug = false,
}

local BOOLEAN_OPTIONS = {
	"enabled", "preview", "pinch", "debug",
}
local NUMBER_BOUNDS = {
	touch_scale = { 0.8, 3.0 },
	auto_hide_ms = { 200, 60000 },
	gesture_deadzone = { 4, 60 },
	axis_ratio = { 1.0, 3.0 },
	mouse_threshold = { 1, 40 },
	mouse_echo_ms = { 0, 500 },
	double_tap_ms = { 100, 800 },
	double_tap_seek = { 1, 120 },
	hold_ms = { 150, 2000 },
	hold_speed = { 1.01, 8.0 },
	seek_ratio = { 0.01, 1.0 },
	seek_min_seconds = { 1, 3600 },
	seek_max_seconds = { 1, 3600 },
}

local function trim(text)
	return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function finite(value)
	return type(value) == "number" and value == value
		and value ~= math.huge and value ~= -math.huge
end

local function to_bool(value)
	local kind = type(value)
	if kind == "boolean" then return value, true end
	if kind == "number" then return value ~= 0, true end
	if kind == "string" then
		local text = trim(value):lower()
		if text == "yes" or text == "true" or text == "1" or text == "on" then return true, true end
		if text == "no" or text == "false" or text == "0" or text == "off" then return false, true end
	end
	return nil, false
end

local function clamp(minimum, value, maximum)
	if value < minimum then return minimum end
	if value > maximum then return maximum end
	return value
end

local function copy_table(value)
	local result = {}
	if type(value) == "table" then
		for key, item in pairs(value) do result[key] = item end
	end
	return result
end

local function normalized_options(raw, warn)
	local source = copy_table(raw)
	local result = {}
	local invalid = {}
	for _, name in ipairs(BOOLEAN_OPTIONS) do
		local value, valid = to_bool(source[name])
		if not valid then
			value = DEFAULTS[name]
			invalid[#invalid + 1] = name .. "=" .. tostring(source[name])
		end
		result[name] = value
	end
	for name, bounds in pairs(NUMBER_BOUNDS) do
		local value = tonumber(source[name])
		if not finite(value) or value < bounds[1] or value > bounds[2] then
			invalid[#invalid + 1] = name .. "=" .. tostring(source[name])
			value = DEFAULTS[name]
		end
		result[name] = value
	end
	if result.seek_max_seconds < result.seek_min_seconds then
		invalid[#invalid + 1] = "seek_max_seconds<seek_min_seconds"
		result.seek_min_seconds = DEFAULTS.seek_min_seconds
		result.seek_max_seconds = DEFAULTS.seek_max_seconds
	end
	if #invalid > 0 and warn then
		warn("playkit_touch: 以下配置值无效，已回退默认值: " .. table.concat(invalid, ", "))
	end
	return result
end

local function warn_once(key, text)
	if warn_once_flags[key] then return end
	warn_once_flags[key] = true
	warn_once_order[#warn_once_order + 1] = text
	warning_count = warning_count + 1
	msg.warn(text)
end

local function reset_warnings()
	warn_once_flags = {}
	warn_once_order = {}
	warning_count = 0
end

local function value_equal(left, right)
	if type(left) == "number" and type(right) == "number" then
		return math.abs(left - right) <= 1e-6
	end
	return left == right
end

local function safe_pcall(fn, ...)
	local ok, result = pcall(fn, ...)
	if ok then return true, result end
	return false, result
end

local function contains_point(rect, x, y)
	return rect and x >= rect.ax and x <= rect.bx and y >= rect.ay and y <= rect.by
end

local function list_contains(list, target)
	for _, item in ipairs(list or {}) do
		if item == target then return true end
	end
	return false
end

local function array_copy(list)
	local result = {}
	for index, value in ipairs(list or {}) do result[index] = value end
	return result
end

local function format_number(value)
	if type(value) ~= "number" then return tostring(value) end
	return string.format("%.4f", value)
end

-- ---------------------------------------------------------------------------
-- Mouse interception key table.  These bindings exist only while touch mode
-- is active, so real mouse events can be detected and replayed exactly once.
-- ---------------------------------------------------------------------------
local MODIFIERS = { "", "Ctrl+", "Alt+", "Shift+", "Alt+Ctrl+", "Alt+Shift+", "Ctrl+Shift+", "Alt+Ctrl+Shift+" }
local MOUSE_BUTTONS = {
	"MBTN_LEFT", "MBTN_RIGHT", "MBTN_MIDDLE", "MBTN_BACK", "MBTN_FORWARD",
	"MBTN_LEFT_DBL", "MBTN_RIGHT_DBL", "MBTN_MIDDLE_DBL",
}
local MOUSE_WHEELS = { "WHEEL_UP", "WHEEL_DOWN", "WHEEL_LEFT", "WHEEL_RIGHT" }

local function key_is_wheel(chord)
	return tostring(chord):upper():find("WHEEL_", 1, true) ~= nil
end

-- ---------------------------------------------------------------------------
-- Instance
-- ---------------------------------------------------------------------------
local Instance = {}
Instance.__index = Instance

local function debug_enabled(instance)
	return instance.ready and instance.opts and instance.opts.debug == true
end

function Instance:debug(fmt, ...)
	if not debug_enabled(self) then return end
	local extra = {...}
	for index, value in ipairs(extra) do extra[index] = tostring(value) end
	local text = fmt
	if #extra > 0 then
		local ok, formatted = pcall(string.format, fmt, unpack(extra))
		if ok then text = formatted end
	end
	local elapsed = (tonumber(mp.get_time()) or 0) - (self.start_time or 0)
	msg.info(string.format("[playkit_touch +%.3fs] %s", elapsed, text))
end

function Instance:debug_summary()
	if not debug_enabled(self) then return end
	local counters = self.hud and self.hud.counters or {}
	self:debug("summary mode=%s seeks=%d preview_requests=%d preview_updates=%d overlays=%d thumb_clears=%d temp_restores=%d lua_errors=%d",
		tostring(self.mode), self.seek_commits or 0,
		tonumber(counters.thumb_requests) or 0, tonumber(counters.preview_updates_received) or 0,
		tonumber(counters.overlay_updates) or 0, tonumber(counters.thumb_clears) or 0,
		self.temp_restores or 0, self.lua_errors or 0)
end

function Instance:get_uosc()
	return nil
end

function Instance:safe_render()
	local render_fn = rawget(_G, "render")
	if type(render_fn) == "function" then
		local ok, err = pcall(render_fn)
		if not ok then
			warn_once("render-error", "playkit_touch: uosc render failed: " .. tostring(err))
		end
	end
end

function Instance:update_display_dimensions()
	local update = rawget(_G, "update_display_dimensions")
	if type(update) == "function" then
		local ok, err = pcall(update)
		if not ok then
			warn_once("display-error", "playkit_touch: update_display_dimensions failed: " .. tostring(err))
		end
	end
end

function Instance:request_render()
	local request = rawget(_G, "request_render")
	if type(request) == "function" then
		local ok, err = pcall(request)
		if not ok then
			warn_once("render-request-error", "playkit_touch: request_render failed: " .. tostring(err))
		end
	end
end

function Instance:apply_layout(force)
	local runtime = rawget(_G, "playkit_touch_runtime")
	if type(runtime) ~= "table" then return end
	local touch_layout = self.mode == "touch" and not self.layout_deferred
	local target = touch_layout and self.opts.touch_scale or 1
	if runtime.layout_scale ~= target or force then
		runtime.layout_scale = target
		self:update_display_dimensions()
		self:safe_render()
	end
	if self.hud then self:update_lock_hud() end
end

function Instance:update_lock_hud()
	if not self.hud or not self.gestures then return end
	local locked = self.gestures.locked == true
	local visible = self.ready and self.mode == "touch" and self.touch_show == true
		and not self.menu_open and not locked
	local state = rawget(_G, "state") or {}
	local camera = state.is_video and not state.is_image and not state.is_audio and not state.is_idle
	self.hud:set_lock(locked, visible, camera)
end

function Instance:clear_hover()
	local cursor = rawget(_G, "cursor")
	if type(cursor) ~= "table" then return end
	cursor.hidden = true
	cursor.x, cursor.y = math.huge, math.huge
	if cursor.history and cursor.history.clear then cursor.history:clear() end
	if cursor.distance_reset_timer and cursor.distance_reset_timer.kill then
		-- Avoid a late reset timer touching state during touch layout changes.
		pcall(cursor.distance_reset_timer.kill, cursor.distance_reset_timer)
	end
	cursor.distance = 0
	local elements = rawget(_G, "Elements")
	if type(elements) == "table" and elements.update_proximities then
		pcall(elements.update_proximities, elements)
	end
end

function Instance:mouse_pos_snapshot()
	local pos = mp.get_property_native("mouse-pos")
	if type(pos) == "table" and finite(pos.x) and finite(pos.y) then
		return { x = pos.x, y = pos.y, hover = pos.hover ~= false }
	end
	return nil
end

function Instance:sync_cursor_to_mouse()
	local mouse = self:mouse_pos_snapshot()
	local cursor = rawget(_G, "cursor")
	if type(cursor) ~= "table" then return mouse end
	if mouse and mouse.hover then
		cursor.last_hover = true
		cursor:move(mouse.x, mouse.y)
	else
		self:clear_hover()
		cursor.last_hover = false
	end
	return mouse
end

function Instance:cancel_auto_hide()
	self.auto_hide_token = self.auto_hide_token + 1
	if self.auto_hide_timer then
		self.auto_hide_timer:kill()
		self.auto_hide_timer = nil
	end
end

function Instance:schedule_auto_hide(now)
	self:cancel_auto_hide()
	if not self.ready or self.mode ~= "touch" or not self.touch_show then return end
	if self.menu_open or self.gestures.locked or self.gestures.round ~= nil then return end
	local delay = self.opts.auto_hide_ms / 1000
	self.auto_hide_token = self.auto_hide_token + 1
	local token = self.auto_hide_token
	self.auto_hide_timer = mp.add_timeout(delay, function()
		if token ~= self.auto_hide_token or not self.ready then return end
		self.auto_hide_timer = nil
		local ok, err = safe_pcall(function()
			if self.mode ~= "touch" or not self.touch_show or self.menu_open
				or self.gestures.locked or self.gestures.round ~= nil then return end
			self.touch_show = false
			self:update_lock_hud()
			self:safe_render()
			self:debug("controls hidden by autohide")
		end)
		if not ok then self:lua_failure("auto-hide", err) end
	end)
end

function Instance:schedule_gesture_timer(now)
	local deadline = self.gestures and self.gestures:next_deadline()
	if not deadline then
		self:kill_gesture_timer()
		return
	end
	if self.gesture_timer and self.gesture_timer_deadline == deadline then return end
	self:kill_gesture_timer()
	local delay = math.max(0, deadline - now)
	self.gesture_timer_token = self.gesture_timer_token + 1
	local token = self.gesture_timer_token
	self.gesture_timer_deadline = deadline
	self.gesture_timer = mp.add_timeout(delay, function()
		if token ~= self.gesture_timer_token or not self.ready then return end
		self.gesture_timer = nil
		self.gesture_timer_deadline = nil
		local ok, err = safe_pcall(function()
			local now2 = mp.get_time()
			local actions = self.gestures:tick(now2)
			self:process_actions(actions, now2)
			self:schedule_gesture_timer(mp.get_time())
		end)
		if not ok then self:lua_failure("gesture-timer", err) end
	end)
end

function Instance:kill_gesture_timer()
	self.gesture_timer_token = self.gesture_timer_token + 1
	if self.gesture_timer then
		self.gesture_timer:kill()
		self.gesture_timer = nil
	end
	self.gesture_timer_deadline = nil
end

-- ESC cancels only while a touch round is active; afterwards the user's
-- original ESC binding is untouched.
function Instance:install_esc_binding()
	if self.esc_binding then return end
	local ok = safe_pcall(mp.add_forced_key_binding, "ESC", "playkit-touch-cancel", function()
		if not self.ready then return end
		local ok_call, err = safe_pcall(function()
			self:cancel_touch("esc-key", mp.get_time())
		end)
		if not ok_call then self:lua_failure("esc-key", err) end
	end, {})
	if ok then
		self.esc_binding = true
	end
end

function Instance:remove_esc_binding()
	if not self.esc_binding then return end
	self.esc_binding = false
	safe_pcall(mp.remove_key_binding, "playkit-touch-cancel")
end

function Instance:install_mouse_bindings()
	if self.mouse_bindings then return end
	self.mouse_bindings = {}
	local index = 0
	local function add_chord(chord)
		if self.mouse_bindings[chord] then return end
		index = index + 1
		local name = "playkit-touch-mouse-" .. tostring(index)
		local function callback(info)
			self:on_forced_mouse_event(chord, info)
		end
		local ok = safe_pcall(mp.add_forced_key_binding, chord, name, callback, { complex = true })
		if ok then
			self.mouse_bindings[chord] = name
		end
	end
	for _, modifier in ipairs(MODIFIERS) do
		for _, button in ipairs(MOUSE_BUTTONS) do
			add_chord(modifier .. button)
		end
		for _, wheel in ipairs(MOUSE_WHEELS) do
			add_chord(modifier .. wheel)
		end
	end
	self:debug("installed touch-mode mouse watchers")
end

function Instance:remove_mouse_bindings()
	if not self.mouse_bindings then return end
	for _, name in pairs(self.mouse_bindings) do
		safe_pcall(mp.remove_key_binding, name)
	end
	self.mouse_bindings = nil
end

function Instance:on_forced_mouse_event(chord, info)
	if not self.ready then return end
	info = info or {}
		local ok_call, call_err = safe_pcall(function()
		local now = mp.get_time()
		local is_wheel = key_is_wheel(chord)
		local event = info.event or "press"
		if is_wheel and event ~= "up" then event = "press" end
		local payload = {
			event = event,
			button = not is_wheel,
			chord = chord,
			scale = tonumber(info.scale) or 1,
		}
		if self.mode == "touch" then
			self:remove_mouse_bindings()
			local actions, allow = self.gestures:observed_mouse_event(payload, now)
			self:process_actions(actions, now)
			self:sync_cursor_to_mouse()
			self:safe_render()
			self:debug("mouse takeover via %s (%s)", tostring(chord), tostring(event))
			if allow ~= false then
				if event == "down" then
					mp.commandv("keydown", chord)
				elseif event == "up" then
					mp.commandv("keyup", chord)
				elseif is_wheel then
					mp.commandv("keypress", chord, tostring(payload.scale))
				else
					mp.commandv("keydown", chord)
				end
				-- The physical button release reaches mpv directly after our
				-- watchers are gone; do not leave a sticky drag lock behind.
				if payload.button then self.gestures:clear_mouse_button() end
			end
			self:debug_summary()
		else
			-- A late watcher callback in mouse mode only updates tracking.
			self.gestures:observed_mouse_event(payload, now)
		end
	end)
	if not ok_call then
		msg.error("playkit_touch: Lua error in mouse watcher: " .. tostring(call_err))
		self:fail_safe("mouse-watcher-error")
	end
end

-- ---------------------------------------------------------------------------
-- Hit testing and context
-- ---------------------------------------------------------------------------
function Instance:element_visible(id)
	if not id then return true end
	local elements = rawget(_G, "Elements")
	if type(elements) ~= "table" then return true end
	local element = elements[id]
	if not element then return false end
	if type(element.get_visibility) == "function" then
		local ok, visibility = pcall(element.get_visibility, element)
		if ok and type(visibility) == "number" then return visibility > 0 end
	end
	return true
end

function Instance:hit_test(x, y)
	local cursor = rawget(_G, "cursor")
	if type(cursor) ~= "table" or cursor.disabled then return nil end
	if self.gestures.locked then return nil end
	local Menu = rawget(_G, "Menu")
	if type(Menu) == "table" and Menu.is_open and Menu:is_open() then
		return { kind = "menu" }
	end
	if self.hud and self.hud:in_lock_button(x, y) then
		return { kind = "control", touch_button = "lock" }
	end
	local camera = self.hud and self.hud:camera_rect()
	if contains_point(camera, x, y) then
		return { kind = "control", touch_button = "camera", rect = camera }
	end
	local point_collides = rawget(_G, "point_collides_with")
	if type(point_collides) ~= "function" then return nil end
	local zones = cursor.zones or {}
	local point = { x = x, y = y }
	for index = #zones, 1, -1 do
		local zone = zones[index]
		if (zone.event == "primary_down" or zone.event == "primary_click")
			and point_collides(point, zone.hitbox) then
			local hitbox = zone.hitbox
			local element_id = type(hitbox) == "table" and hitbox.id or nil
			if self:element_visible(element_id) then
				return {
					kind = "control",
					zone_event = zone.event,
					element_id = element_id,
				}
			end
		end
	end
	return nil
end

-- Only cache-dependent sources need these bounds. mpv may report unsorted,
-- overlapping ranges. Never bridge a gap or snap to an unrelated range.
local function cached_seek_bounds(time)
	if not finite(time) then return end
	local cache = mp.get_property_native("demuxer-cache-state")
	local ranges = type(cache) == "table" and cache["seekable-ranges"]
	if type(ranges) ~= "table" then return end
	local sorted = {}
	for _, range in ipairs(ranges) do
		if type(range) == "table" then
			local low, high = tonumber(range.start), tonumber(range["end"])
			if finite(low) and finite(high) and high > low then
				sorted[#sorted + 1] = { low = low, high = high }
			end
		end
	end
	table.sort(sorted, function(a, b) return a.low < b.low end)
	local low, high
	for _, range in ipairs(sorted) do
		if not high or range.low > high then
			if range.low > time then break end
			low, high = range.low, range.high
		else
			high = math.max(high, range.high)
		end
	end
	if high and time <= high then return low, high end
end

function Instance:capture_context(now)
	local display = rawget(_G, "display") or {}
	local state = rawget(_G, "state") or {}
	local width = tonumber(display.width) or 0
	local height = tonumber(display.height) or 0
	if width <= 0 then width = mp.get_property_number("osd-width", 0) or 0 end
	if height <= 0 then height = mp.get_property_number("osd-height", 0) or 0 end
	local duration = mp.get_property_number("duration", 0) or 0
	local ctx = {
		epoch = self.epoch,
		time = mp.get_property_number("time-pos"),
		duration = duration,
		seekable = mp.get_property_native("seekable") == true,
		partial = mp.get_property_native("partially-seekable") == true,
		is_idle = state.is_idle == true or mp.get_property_native("idle-active") == true,
		is_video = state.is_video == true,
		is_image = state.is_image == true,
		is_audio = state.is_audio == true,
		osd_width = width,
		osd_height = height,
		paused = mp.get_property_native("pause") == true,
		speed = mp.get_property_number("speed", 1) or 1,
		brightness = mp.get_property_number("brightness", 0) or 0,
		volume = mp.get_property_number("volume", 100) or 100,
		volume_max = mp.get_property_number("volume-max", 130) or 130,
		zoom = mp.get_property_number("video-zoom", 0) or 0,
		pan_x = mp.get_property_number("video-pan-x", 0) or 0,
		pan_y = mp.get_property_number("video-pan-y", 0) or 0,
		video_aspect = mp.get_property_number("video-params/aspect", 0) or 0,
		panscan = mp.get_property_number("panscan", 0) or 0,
		video_align_x = mp.get_property_number("video-align-x", 0) or 0,
		video_align_y = mp.get_property_number("video-align-y", 0) or 0,
		mouse_pos = self:mouse_pos_snapshot(),
		hit_test = function(x, y) return self:hit_test(x, y) end,
	}
	if ctx.time == nil then ctx.time = mp.get_property_number("playback-time") end
	if ctx.seekable and ctx.partial then
		ctx.seek_low, ctx.seek_high = cached_seek_bounds(ctx.time)
	end
	if not ctx.is_video then
		local tracks = mp.get_property_native("track-list") or {}
		for _, track in ipairs(tracks) do
			if type(track) == "table" and track.type == "video" and not track.image and not track.albumart then
				ctx.is_video = true
				break
			end
		end
	end
	return ctx
end

-- ---------------------------------------------------------------------------
-- Property writes and observations
-- ---------------------------------------------------------------------------
function Instance:write_property(name, value, temporary, reason)
	self.expected_property[name] = { value = value }
	local ok, result, err = pcall(mp.set_property_native, name, value)
	if not ok or result == false then
		self.expected_property[name] = nil
		self:debug("property write failed name=%s value=%s err=%s", tostring(name), format_number(value), tostring(err or result))
		warn_once("write-" .. name, "playkit_touch: 无法写入属性 '" .. tostring(name) .. "': " .. tostring(err or result))
		self.property_failure = true
		return false
	end
	self.last_written[name] = value
	if temporary then
		self:debug("temporary property write name=%s value=%s reason=%s", tostring(name), format_number(value), tostring(reason))
	end
	return true
end

function Instance:on_property(name, value)
	local expected = self.expected_property[name]
	local is_self = false
	if expected ~= nil and value_equal(expected.value, value) then
		is_self = true
		self.expected_property[name] = nil
		self.last_written[name] = value
	end
	if self.gestures then
		local key = name
		if name == "video-zoom" then key = "zoom"
		elseif name == "video-pan-x" then key = "pan_x"
		elseif name == "video-pan-y" then key = "pan_y"
		end
		self.gestures:property_observed(key, value, not is_self, mp.get_time())
	end
end

-- ---------------------------------------------------------------------------
-- Action dispatch
-- ---------------------------------------------------------------------------
function Instance:snapshot_primary_up()
	local before = {}
	local cursor = rawget(_G, "cursor")
	local handlers = cursor and cursor.handlers and cursor.handlers.primary_up or {}
	for _, callback in ipairs(handlers) do before[callback] = true end
	return before
end

function Instance:collect_new_primary_up(before)
	local result = {}
	local cursor = rawget(_G, "cursor")
	local handlers = cursor and cursor.handlers and cursor.handlers.primary_up or {}
	for _, callback in ipairs(handlers) do
		if not before[callback] and not list_contains(result, callback) then
			result[#result + 1] = callback
		end
	end
	self.captured_once = result
end

function Instance:release_captured_once()
	local list = self.captured_once or {}
	self.captured_once = {}
	local cursor = rawget(_G, "cursor")
	local handlers = cursor and cursor.handlers and cursor.handlers.primary_up or {}
	for _, callback in ipairs(list) do
		if list_contains(handlers, callback) then
			pcall(callback)
		end
	end
end

function Instance:reset_menu_capture()
	local Menu = rawget(_G, "Menu")
	if type(Menu) ~= "table" then return end
	local menu = Menu:is_open()
	if menu then
		menu.is_dragging = false
		menu.drag_last_y = nil
		if menu.current then menu.current.fling = nil end
	end
end

function Instance:shortcut(key)
	local create = rawget(_G, "create_shortcut")
	if type(create) == "function" then
		return create(key)
	end
	return {
		id = tostring(key):lower(), key = tostring(key):lower(),
		alt = false, ctrl = false, shift = false,
	}
end

function Instance:trigger_touch(event, x, y)
	local cursor = rawget(_G, "cursor")
	if type(cursor) ~= "table" then return end
	if not cursor.disabled then
		cursor:move(x, y)
	end
	if event == "primary_down" then
		-- Capture this after moving the cursor so mouse-like positions inside
		-- the control agree with the finger.
		self.captured_before = self:snapshot_primary_up()
		cursor:trigger(event, self:shortcut(event), { touch = true })
		self:collect_new_primary_up(self.captured_before)
		self.captured_before = nil
	else
		cursor:trigger(event, self:shortcut(event), { touch = true })
	end
end

function Instance:handle_control_down(action)
	local cursor = rawget(_G, "cursor")
	if type(cursor) ~= "table" then return end
	local capture = action.capture or {}
	local x, y = tonumber(action.x) or 0, tonumber(action.y) or 0
	if capture.touch_button == "lock" then
		self.captured_surface = "lock"
		self.captured_lock_rect = self.hud and self.hud:lock_rect() or nil
		self.captured_lock_start = { x = x, y = y }
		return
	end
	self.touch_show = true
	self:cancel_auto_hide()
	self:update_lock_hud()
	local Menu = rawget(_G, "Menu")
	local menu_open = type(Menu) == "table" and Menu.is_open and Menu:is_open()
	if capture.kind == "menu" or menu_open then
		self.captured_surface = "menu"
		local menu = menu_open and Menu:is_open() or nil
		if menu then menu.mouse_nav = true end
		self:trigger_touch("primary_down", x, y)
	else
		self.captured_surface = "control"
		self:trigger_touch("primary_down", x, y)
	end
	self:debug("capture down surface=%s x=%.1f y=%.1f element=%s",
		tostring(self.captured_surface), x, y, tostring(capture.element_id))
end

function Instance:handle_control_move(action)
	local surface = self.captured_surface
	if not surface or surface == "lock" then return end
	local cursor = rawget(_G, "cursor")
	if type(cursor) ~= "table" or cursor.disabled then return end
	local x, y = tonumber(action.x) or 0, tonumber(action.y) or 0
	cursor:move(x, y)
end

function Instance:handle_control_up(action)
	local surface = self.captured_surface
	local cursor = rawget(_G, "cursor")
	local x, y = tonumber(action.x) or 0, tonumber(action.y) or 0
	if surface == "lock" then
		local rect = self.captured_lock_rect
		if contains_point(rect, x, y) and not self.gestures.locked then
			self.pending_lock_toggle = true
		end
		self.captured_lock_rect = nil
		self.captured_surface = nil
		return
	end
	if type(cursor) == "table" and not cursor.disabled then
		if surface == "menu" then
			local Menu = rawget(_G, "Menu")
			if type(Menu) == "table" and Menu.is_open and Menu:is_open() then
				cursor:move(x, y)
				self:safe_render()
				cursor:trigger("primary_up", self:shortcut("primary_up"), { touch = true })
			end
		else
			cursor:move(x, y)
			cursor:trigger("primary_up", self:shortcut("primary_up"), { touch = true })
			self:release_captured_once()
		end
	end
	if surface ~= "menu" then self:release_captured_once() end
	self.captured_surface = nil
	self.captured_lock_rect = nil
end

function Instance:handle_control_cancel(action)
	local surface = self.captured_surface
	if not surface then
		self:debug("control cancel (nothing captured) reason=%s", tostring(action.reason))
		return
	end
	if surface == "menu" then
		self:reset_menu_capture()
	else
		self:release_captured_once()
	end
	self:safe_render()
	self:debug("control cancel surface=%s reason=%s", tostring(surface), tostring(action.reason))
	self.captured_surface = nil
	self.captured_lock_rect = nil
end

function Instance:toggle_lock(now)
	if self.gestures.locked then return end
	local actions = self.gestures:set_lock(true, now)
	self:process_actions(actions, now)
	self:debug("touch lock engaged")
end

function Instance:run_zoompan(action)
	for _, name in ipairs({ "video-zoom", "video-pan-x", "video-pan-y" }) do
		local field = name == "video-zoom" and "zoom" or (name == "video-pan-x" and "pan_x" or "pan_y")
		if action[field] ~= nil then
			self:write_property(name, action[field], false, action.type)
			self.gestures.current[field] = action[field]
		end
	end
end

function Instance:process_actions(actions, now, parent_mouse_deferred)
	if type(actions) ~= "table" then return end
	for index = 1, #actions do
		local action = actions[index]
		local kind = action.type
		if kind == "mode" then
			local target = action.mode
			local previous = self.mode
			self.mode = target
			if target == "touch" then
				self.touch_show = false
				-- The caller decides if initial touch layout must wait for a
				-- captured visible control to finish.
				local capture_down = false
				for look = index + 1, #actions do
					local candidate = actions[look]
					if candidate.type == "mode" then break end
					if candidate.type == "control_down" and candidate.capture then
						capture_down = true
						break
					end
				end
				self.layout_deferred = capture_down
				if capture_down then
					self.touch_show = true
				end
				self:cancel_auto_hide()
				self:clear_hover()
				if not self.layout_deferred then
					self:apply_layout(true)
				end
				self:install_mouse_bindings()
				self:install_esc_binding()
				self:debug("mode mouse->touch deferred=%s", tostring(self.layout_deferred))
			elseif target == "mouse" then
				local deferred = self.defer_mouse_layout or parent_mouse_deferred
				if not deferred then self.touch_show = false end
				self.layout_deferred = false
				self.layout_mode_touch_pending = false
				self:cancel_auto_hide()
				self:remove_esc_binding()
				self:remove_mouse_bindings()
				if self.hud then self.hud:hide_feedback() end
				self:update_lock_hud()
				if not deferred then
					self.pending_mouse_up = nil
					self:clear_hover()
					self:apply_layout(true)
				else
					self:debug("mode touch->mouse deferred for first mouse event")
				end
				self:debug("mode touch->mouse reason=%s", tostring(action.reason))
			end
		elseif kind == "round_start" then
			if self.hud and self.hud.frame_observer then self.hud:hide_feedback() end
			self:cancel_auto_hide()
			self:install_esc_binding()
			self:update_lock_hud()
			self:debug("round start touches=%d", self.gestures:touch_count())
		elseif kind == "round_end" then
			self:remove_esc_binding()
			self.captured_surface = nil
			self.captured_lock_rect = nil
			if self.mode == "touch" and self.layout_deferred then
				self.layout_deferred = false
				self:apply_layout(true)
			end
			self:clear_hover()
			self:safe_render()
			self:debug("round end reason=%s", tostring(action.reason))
			if self.pending_lock_toggle then
				self.pending_lock_toggle = false
				self:toggle_lock(now)
			elseif self.mode == "touch" and self.touch_show and not self.menu_open then
				self:schedule_auto_hide(now)
			end
			self:update_lock_hud()
		elseif kind == "control_down" then
			self:handle_control_down(action)
		elseif kind == "control_move" then
			self:handle_control_move(action)
		elseif kind == "control_up" then
			self:handle_control_up(action)
		elseif kind == "control_cancel" then
			self:handle_control_cancel(action)
		elseif kind == "set_property" then
			local ok_write = self:write_property(action.name, action.value, action.temporary, action.reason)
			if action.temporary and action.reason then
				if tostring(action.reason):find("end", 1, true)
					or tostring(action.reason):find("cancel", 1, true) then
					self.temp_restores = (self.temp_restores or 0) + 1
				end
				self:debug("property %s -> %s (%s)", tostring(action.name), format_number(action.value), tostring(action.reason))
			end
			if not ok_write then
				-- Failure handling below cancels the active gesture cleanly.
			end
		elseif kind == "seek_commit" then
			if finite(action.target) then
				self.seek_commits = self.seek_commits + 1
				mp.commandv("no-osd", "seek", string.format("%.3f", action.target), "absolute+exact")
				self:debug("seek commit target=%.3f t0=%.3f delta=%.3f count=%d",
					action.target, tonumber(action.t0) or 0, tonumber(action.delta) or 0,
					self.seek_commits)
			end
		elseif kind == "screenshot" then
			-- Never capture the window/OSD or toggle subtitle visibility.
			local _, err = mp.commandv("no-osd", "screenshot", action.mode)
			if err then msg.warn("playkit_touch: screenshot: " .. tostring(err)) end
			if self.hud then
				self.hud:show_feedback(err and "shot_failed"
					or (action.mode == "video" and "shot_video" or "shot_subtitles"))
			end
			self:debug("screenshot mode=%s", action.mode)
		elseif kind == "frame_step" then
			-- Native forward stepping briefly resumes decoding and auto-pauses.
			-- Do not queue more steps while decoding or seeking backwards.
			if mp.get_property_native("seekable") ~= false and not mp.get_property_native("seeking")
				and (action.first or mp.get_property_native("pause")) then
				if action.first then self:write_property("pause", true, false, "frame-step") end
				local command = action.forward and "frame-step" or "frame-back-step"
				local _, err = mp.commandv("no-osd", command)
				if not err and self.hud then self.hud:show_frame_step(action.forward) end
				self:debug("frame gesture %s", command)
			end
		elseif kind == "two_tap" then
			-- Do not undo a pause/resume requested elsewhere during the tap window.
			if self.mode == "touch" and self.epoch == action.epoch and not self.menu_open
				and not self.gestures.locked and mp.get_property_native("focused") ~= false
				and mp.get_property_native("pause") == action.paused then
				local _, err = mp.commandv("cycle", "pause")
				if not err and self.hud then
					self.hud:show_feedback(action.paused and "resumed" or "paused")
				end
				self:debug("two-finger tap -> cycle pause")
			end
		elseif kind == "tap_center" then
			local _, err = mp.commandv("cycle", "pause")
			if not err and self.hud then
				self.hud:show_feedback(mp.get_property_native("pause") and "paused" or "resumed")
			end
			self:debug("double tap center -> cycle pause")
		elseif kind == "tap_seek" then
			local seconds = tonumber(action.seconds) or 0
			if finite(action.target) then
				mp.commandv("no-osd", "seek", string.format("%.3f", action.target), "absolute+exact")
			elseif seconds ~= 0 then
				mp.commandv("no-osd", "seek", tostring(seconds), "relative+exact")
				self:debug("double tap seek seconds=%s total=%s", tostring(seconds), tostring(action.total))
			end
		elseif kind == "horizontal_start" then
			self:debug("horizontal start valid=%s reason=%s", tostring(action.valid), tostring(action.reason))
		elseif kind == "horizontal_update" then
			if self.hud and action.valid then
				self.hud:show_preview_update(action)
			end
		elseif kind == "hud_preview_hide" then
			if self.hud then self.hud:hide_preview("hide") end
			self:debug_summary()
		elseif kind == "single_tap" then
			if self.mode == "touch" then
				self.touch_show = not self.touch_show
				if self.touch_show then
					self:schedule_auto_hide(now)
				else
					self:cancel_auto_hide()
				end
				self:update_lock_hud()
				self:safe_render()
				self:debug("single tap -> controls visible=%s", tostring(self.touch_show))
			end
		elseif kind == "feedback" then
			if self.hud then
				self.hud:show_feedback(action.kind, action)
			end
			self:debug("feedback kind=%s value=%s", tostring(action.kind), format_number(action.value))
		elseif kind == "hud_feedback_hide" then
			if self.hud then self.hud:hide_feedback() end
		elseif kind == "zoompan" then
			self:run_zoompan(action)
			self:debug("zoompan zoom=%.4f pan_x=%.4f pan_y=%.4f",
				tonumber(action.zoom) or 0, tonumber(action.pan_x) or 0, tonumber(action.pan_y) or 0)
		elseif kind == "zoompan_restore" then
			local restore = {
				type = "zoompan_restore",
				zoom = action.zoom, pan_x = action.pan_x, pan_y = action.pan_y,
			}
			self:run_zoompan(restore)
			self:debug("zoompan restore zoom=%s pan_x=%s pan_y=%s",
				tostring(action.zoom), tostring(action.pan_x), tostring(action.pan_y))
		elseif kind == "reset_zoompan" then
			self:write_property("video-zoom", 0, false, "reset")
			self:write_property("video-pan-x", 0, false, "reset")
			self:write_property("video-pan-y", 0, false, "reset")
			self.gestures.current.zoom, self.gestures.current.pan_x, self.gestures.current.pan_y = 0, 0, 0
			self:debug("two-finger double tap -> reset zoom/pan")
		elseif kind == "lock_hint" then
			if self.hud then self.hud:show_lock_hint(now) end
			self:debug("locked tap -> show unlock hint")
		elseif kind == "unlock" then
			if self.hud then self.hud:hide_feedback() end
			self:debug("touch lock released")
		elseif kind == "hud_lock" then
			if action.locked then
				self.touch_show = false
				self:cancel_auto_hide()
			end
			self:update_lock_hud()
			self:safe_render()
			self:debug("lock state locked=%s", tostring(action.locked))
		elseif kind == "canceled" then
			self:remove_esc_binding()
			self:debug("gesture canceled reason=%s", tostring(action.reason))
		elseif kind == "gesture_blocked" then
			self:debug("gesture blocked reason=%s", tostring(action.reason))
		elseif kind == "seek_cancel" then
			self:debug("seek cancel reason=%s", tostring(action.reason))
		elseif kind == "cancel_cleanup" then
			self:debug("cleanup reason=%s", tostring(action.reason))
		elseif kind == "vertical_start" or kind == "vertical_end" or kind == "zoompan_end" then
			-- Informational; HUD feedback already reflects the value updates.
		end
	end
	if self.property_failure and self.ready and self.gestures
		and not self.handling_property_failure then
		self.property_failure = false
		self.handling_property_failure = true
		self:cancel_touch("property-error", now)
		self.property_failure = false
		self.handling_property_failure = false
	end
end

-- ---------------------------------------------------------------------------
-- Hooks called by the patched uosc files
-- ---------------------------------------------------------------------------
function Instance:on_touch_pos(touches)
	local ok, err = safe_pcall(function()
		if not self.ready then return end
		local now = mp.get_time()
		local focused = mp.get_property_native("focused")
		local cursor = rawget(_G, "cursor")
		if focused == false then
			self:run_cancel("unfocused", now)
			return
		end
		if type(cursor) == "table" and cursor.disabled then
			self:run_cancel("cursor-disabled", now)
			return
		end
		local ctx = self:capture_context(now)
		local before = self.gestures:touch_count()
		local actions = self.gestures:feed_touch(touches, now, ctx)
		if debug_enabled(self) and before ~= self.gestures:touch_count() then
			self:debug("touch count=%d phase=%s", self.gestures:touch_count(),
				self.gestures.round and self.gestures.round.phase or "idle")
		end
		self:process_actions(actions, now)
		self:schedule_gesture_timer(mp.get_time())
	end)
	if not ok then
		self:lua_failure("touch-pos", err)
	end
	-- Always claim touch-pos while attached, including during cancellation, so
	-- uosc's stock single-finger cursor path cannot run in parallel.
	return true
end

function Instance:on_mouse_pos(mouse)
	local allow = true
	local ok, err = safe_pcall(function()
		if not self.ready then return end
		local now = mp.get_time()
		local previous_mode = self.gestures.mode
		local actions, allow_stock = self.gestures:observed_mouse_pos(mouse, now)
		if previous_mode == "touch" and self.gestures.mode == "mouse" then
			self:process_actions(actions, now)
			self:safe_render()
			if type(mouse) == "table" and mouse.hover == false then
				self:clear_hover()
				local cursor = rawget(_G, "cursor")
				if type(cursor) == "table" then cursor.last_hover = false end
				allow = false
			else
				local cursor = rawget(_G, "cursor")
				if type(cursor) == "table" then cursor.last_hover = true end
				allow = allow_stock ~= false
			end
			self:debug("mouse move takeover")
		elseif previous_mode == "mouse" and self.gestures.mode == "touch" then
			-- Entering touch from a real touch-pos snapshot: mouse-pos was
			-- supplied before or during this callback; no stock action.
			allow = false
		else
			allow = self.gestures.mode == "mouse" and (allow_stock ~= false)
			if actions and #actions > 0 then
				self:process_actions(actions, now)
			end
		end
		self:schedule_gesture_timer(mp.get_time())
	end)
	if not ok then
		self:lua_failure("mouse-pos", err)
		return false
	end
	if not self.ready then return true end
	return allow
end

function Instance:before_mouse_event(event, shortcut)
	local ok, allow_or_err = safe_pcall(function()
		if not self.ready then return true end
		local now = mp.get_time()
		local info = { event = "press", button = true, chord = tostring(event) }
		if event == "wheel_up" or event == "wheel_down" then
			info.button = false
			info.event = "press"
		elseif event == "primary_down" or event == "secondary_down" then
			info.event = "down"
		elseif event == "primary_up" or event == "secondary_up" then
			info.event = "up"
		end
		if shortcut and shortcut.modifiers then
			info.chord = tostring(shortcut.modifiers) .. "+" .. info.chord
		end
		local was_touch = self.gestures.mode == "touch"
		local actions_list, allow_event = self.gestures:observed_mouse_event(info, now)
		local allow = allow_event ~= false
		if was_touch and self.gestures.mode == "mouse" then
			self.defer_mouse_layout = true
			if info.button and info.event == "down" then
				if event == "primary_down" then
					self.pending_mouse_up = "primary_up"
				elseif event == "secondary_down" then
					self.pending_mouse_up = "secondary_up"
				else
					self.pending_mouse_up = nil
				end
			else
				self.pending_mouse_up = nil
			end
			self:process_actions(actions_list or {}, now)
			self:sync_cursor_to_mouse()
			self:debug("mouse event takeover (%s)", tostring(event))
		end
		return allow
	end)
	if not ok then
		self:lua_failure("mouse-event", allow_or_err)
		return true
	end
	return allow_or_err ~= false
end

function Instance:after_mouse_event(event, shortcut)
	if not self.ready then return end
	if not self.defer_mouse_layout then return end
	-- For a real click/drag started on visible touch controls, keep the
	-- visible layout and hitboxes until the matching button-up event has been
	-- dispatched once; only then restore the mouse layout.
	if self.pending_mouse_up and event ~= self.pending_mouse_up then return end
	self.pending_mouse_up = nil
	self.defer_mouse_layout = false
	self.touch_show = false
	self:update_lock_hud()
	local ok, err = safe_pcall(function()
		self:apply_layout(true)
	end)
	if not ok then self:lua_failure("after-mouse-event", err) end
end

function Instance:is_autohide_suppressed()
	return self.ready and self.gestures and self.gestures.mode == "touch"
end

function Instance:ignore_proximity(element)
	if not self.ready or not self.gestures or self.gestures.mode ~= "touch" then
		return false
	end
	local Menu = rawget(_G, "Menu")
	local menu_obj = (type(Menu) == "table" and Menu.is_open and Menu:is_open()) or nil
	if element == menu_obj or (element and element.id == "menu") then
		return false
	end
	return true
end

function Instance:element_visibility(element)
	if not self.ready then return nil end
	local preserve = (self.mode == "touch"
		or (self.mode == "mouse" and self.defer_mouse_layout and self.pending_mouse_up ~= nil))
		and self.touch_show
	if not preserve then
		if self.mode ~= "touch" then return nil end
		return 0
	end
	if not element then return 0 end
	local id = element.id
	if id == "controls" or id == "timeline" or id == "volume" or id == "top_bar" then
		return 1
	end
	return 0
end

-- ---------------------------------------------------------------------------
-- Cancellation / focus / media / observers
-- ---------------------------------------------------------------------------
function Instance:run_actions_cancelled(actions, now)
	if not actions or #actions == 0 then return end
	self:process_actions(actions, now)
end

function Instance:run_cancel(reason, now)
	if not self.ready or not self.gestures then return end
	local actions = self.gestures:cancel(now, reason)
	self:run_actions_cancelled(actions, now)
	if self.hud then
		self.hud:clear_all()
	end
	self:cancel_auto_hide()
	self:remove_esc_binding()
	if self.defer_mouse_layout then
		self.defer_mouse_layout = false
		self.pending_mouse_up = nil
		self.touch_show = false
		self:apply_layout(true)
	end
	self:update_lock_hud()
	self:debug("cancel requested reason=%s round=%s", tostring(reason), tostring(self.gestures.round and self.gestures.round.phase))
	self:schedule_gesture_timer(mp.get_time())
end

function Instance:cancel_touch(reason, now)
	self:run_cancel(reason, now)
end

function Instance:lua_failure(where, err)
	self.lua_errors = (self.lua_errors or 0) + 1
	msg.error("playkit_touch: Lua error in " .. tostring(where) .. ": " .. tostring(err))
	self:debug_summary()
	self:fail_safe("lua-error")
end

function Instance:fail_safe(reason)
	if self.failed_safe or not self.ready then return end
	self.failed_safe = true
	local ok, err = pcall(function()
		self:disable(reason, true)
	end)
	if not ok then
		msg.error("playkit_touch: failed to recover: " .. tostring(err))
	end
end

function Instance:on_focused(name, value)
	local ok, err = safe_pcall(function()
		if not self.ready then return end
		self.focused = value == true
		if value == false then
			self:run_cancel("unfocused", mp.get_time())
		end
	end)
	if not ok then self:lua_failure("focused", err) end
end

function Instance:on_media_event(reason)
	local ok, err = safe_pcall(function()
		if not self.ready then return end
		local now = mp.get_time()
		self.epoch = self.epoch + 1
		if self.gestures then
			local actions = self.gestures:cancel(now, reason)
			self:process_actions(actions, now)
			self.gestures:clear_pending_taps()
		end
		if self.hud then self.hud:clear_all() end
		self:cancel_auto_hide()
		self:remove_esc_binding()
		self:update_lock_hud()
		self:debug("media epoch=%d reason=%s", self.epoch, tostring(reason))
		if self.mode == "touch" and self.touch_show and not self.menu_open then
			self:schedule_auto_hide(now)
		end
	end)
	if not ok then self:lua_failure("media-event", err) end
end

function Instance:on_layout_or_state_change(reason)
	local ok, err = safe_pcall(function()
		if not self.ready then return end
		local now = mp.get_time()
		self.gestures:note_layout_change(now)
		local needs_cancel = self.gestures.round ~= nil
			or self.gestures.pending_single ~= nil or self.gestures.chain ~= nil or self.gestures.two_tap ~= nil
		if needs_cancel then
			self:run_cancel(reason or "layout-change", now)
		end
		self.focused = mp.get_property_native("focused") ~= false
		if not self.focused then
			self:run_cancel("unfocused", now)
		end
		if self.defer_mouse_layout then
			self.defer_mouse_layout = false
			self.pending_mouse_up = nil
			self.touch_show = false
			self:apply_layout(true)
		end
		self:update_lock_hud()
		self:debug("layout/state change reason=%s", tostring(reason))
	end)
	if not ok then self:lua_failure("layout-observer", err) end
end

function Instance:on_menu_type(name, kind)
	local ok, err = safe_pcall(function()
		if not self.ready then return end
		local now = mp.get_time()
		local open = kind ~= nil and kind ~= ""
		if open and not self.menu_open then
			self.menu_open = true
			if self.hud then self.hud:hide_feedback() end
			self:cancel_auto_hide()
			if self.gestures.round or self.gestures.pending_single or self.gestures.chain then
				local actions = self.gestures:cancel(now, "menu-open")
				self:process_actions(actions, now)
				if self.hud then self.hud:hide_preview("menu-open") end
			end
			self.gestures:clear_pending_taps()
			self:update_lock_hud()
			self:safe_render()
			self:debug("menu opened")
		elseif not open and self.menu_open then
			self.menu_open = false
			self:update_lock_hud()
			self:safe_render()
			if self.mode == "touch" and self.touch_show then
				self:schedule_auto_hide(now)
			end
			self:debug("menu closed")
		end
	end)
	if not ok then self:lua_failure("menu-observer", err) end
end

function Instance:on_disabler_change()
	-- cursor.disabled is checked when the next touch arrives; if it turns on
	-- during a gesture the observer of the mpv UI property triggers a cancel.
	local ok, err = safe_pcall(function()
		if not self.ready then return end
		local cursor = rawget(_G, "cursor")
		if type(cursor) == "table" and cursor.disabled then
			self:run_cancel("cursor-disabled", mp.get_time())
		end
	end)
	if not ok then self:lua_failure("disabler-observer", err) end
end

-- ---------------------------------------------------------------------------
-- Status and lifecycle
-- ---------------------------------------------------------------------------
function Instance:emit_status()
	local runtime = rawget(_G, "playkit_touch_runtime") or {}
	local status = {
		attached = self.ready == true,
		mode = self.mode,
		locked = self.gestures and self.gestures.locked == true,
		touch_show = self.touch_show == true,
		layout_scale = tonumber(runtime.layout_scale) or 1,
		layout_deferred = self.layout_deferred == true,
		menu_open = self.menu_open == true,
		touch_count = self.gestures and self.gestures:touch_count() or 0,
		capture = self.captured_surface,
		seek_commits = self.seek_commits or 0,
		temp_restores = self.temp_restores or 0,
		lua_errors = self.lua_errors or 0,
		preview_requests = self.hud and self.hud.counters.thumb_requests or 0,
		overlay_updates = self.hud and self.hud.counters.overlay_updates or 0,
		native_touch = mp.get_property_native("native-touch"),
		touch_emulate_mouse = mp.get_property_native("input-touch-emulate-mouse"),
	}
	local json = utils.format_json(status)
	-- Use a separate broadcast name so this status handler does not receive
	-- its own reply (script-message is delivered to every registered script).
	mp.commandv("script-message", "playkit-touch-status-reply", json)
	if self.opts and self.opts.debug then
		self:debug("status mode=%s locked=%s layout_scale=%s", tostring(status.mode),
			tostring(status.locked), tostring(status.layout_scale))
	end
end

function Instance:disable(reason, no_log)
	if not self.ready and not self.hud then return end
	local was_ready = self.ready
	local now = mp.get_time()
	self:debug_summary()
	if self.hud then
		local ok = safe_pcall(function()
			if self.gestures then
				local actions = {}
				if self.gestures then
					self.gestures:reset_all(now, actions)
				end
				self.ready = true
				self:process_actions(actions, now)
			end
		end)
	end
	self.ready = false
	self:cancel_auto_hide()
	self:kill_gesture_timer()
	self:remove_esc_binding()
	self:remove_mouse_bindings()
	self.captured_surface = nil
	self.captured_lock_rect = nil
	self.captured_once = {}
	if rawget(_G, "playkit_touch_hooks") == self.hooks then
		_G["playkit_touch_hooks"] = nil
	end
	local runtime = rawget(_G, "playkit_touch_runtime")
	if type(runtime) == "table" then
		runtime.layout_scale = 1
		self:update_display_dimensions()
		self:safe_render()
	end
	if rawget(_G, "playkit_touch_runtime") == runtime then
		_G["playkit_touch_runtime"] = nil
	end
	for index = #self.disposers, 1, -1 do
		pcall(self.disposers[index])
	end
	self.disposers = {}
	if self.hud then
		pcall(self.hud.clear_all, self.hud)
		pcall(self.hud.destroy, self.hud)
		self.hud = nil
	end
	-- Restore input options only if our own write is still in effect.
	if self.original_input then
		if self.applied_input then
			local function restore(name, applied, original)
				if applied == nil or original == nil then return end
				local value = mp.get_property_native(name)
				if value_equal(value, applied) then
					pcall(mp.set_property_native, name, original)
				else
					self:debug("option %s changed externally; not restoring", name)
				end
			end
			restore("native-touch", self.applied_input.native_touch,
				self.original_input.native_touch)
			restore("input-touch-emulate-mouse", self.applied_input.touch_emulate_mouse,
				self.original_input.touch_emulate_mouse)
		end
	end
	if self.gestures then
		self.gestures.locked = false
	end
	self.touch_show = false
	self.mode = "mouse"
	self.layout_deferred = false
	self.defer_mouse_layout = false
	self.pending_mouse_up = nil
	self.menu_open = false
	if was_ready then self:clear_hover() end
	if current == self then current = nil end
	if not no_log then
		msg.info("playkit_touch: 已恢复原始输入路径（原因: " .. tostring(reason) .. "）")
	end
end

-- ---------------------------------------------------------------------------
-- Attach
-- ---------------------------------------------------------------------------
function Instance:register_hooks()
	local hooks = {
		touch_pos = function(touches) return self:on_touch_pos(touches) end,
		mouse_pos = function(mouse) return self:on_mouse_pos(mouse) end,
		before_mouse_event = function(event, shortcut) return self:before_mouse_event(event, shortcut) end,
		after_mouse_event = function(event, shortcut) return self:after_mouse_event(event, shortcut) end,
		is_touch_mode = function() return self:is_autohide_suppressed() end,
		timeline_preview = function()
			if not self.ready or self.gestures.mode ~= "touch" then return nil end
			return self.opts.preview ~= false and self.captured_surface == "control"
		end,
		ignore_proximity = function(element) return self:ignore_proximity(element) end,
		element_visibility = function(element) return self:element_visibility(element) end,
	}
	self.hooks = hooks
	_G["playkit_touch_hooks"] = hooks
end

function Instance:observe(name, kind, callback)
	mp.observe_property(name, kind, callback)
	self.disposers[#self.disposers + 1] = function()
		mp.unobserve_property(callback)
	end
end

function Instance:register_event(name, callback)
	mp.register_event(name, callback)
	self.disposers[#self.disposers + 1] = function()
		mp.unregister_event(callback)
	end
end

function Instance:init_runtime_observers()
	local properties = {
		{ "pause", "native" }, { "speed", "native" }, { "brightness", "native" },
		{ "volume", "native" }, { "volume-max", "native" }, { "video-zoom", "native" },
		{ "video-pan-x", "native" }, { "video-pan-y", "native" },
	}
	for _, entry in ipairs(properties) do
		local name = entry[1]
		local callback = function(_, value)
			local ok, err = safe_pcall(function()
				if self.ready then self:on_property(name, value) end
			end)
			if not ok then self:lua_failure("property-" .. name, err) end
		end
		self:observe(name, entry[2], callback)
	end
	self:observe("focused", "native", function(_, value)
		self:on_focused("focused", value)
	end)
	self:observe("user-data/uosc/menu/type", "native", function(_, value)
		self:on_menu_type("menu", value)
	end)
	self:observe("osd-dimensions", "native", function(_, value)
		if self.ready then self:on_layout_or_state_change("osd-dimensions") end
	end)
	self:observe("display-hidpi-scale", "native", function(_, value)
		if self.ready then self:on_layout_or_state_change("hidpi-scale") end
	end)
	self:observe("display-width", "native", function(_, value)
		if self.ready then self:on_layout_or_state_change("display-width") end
	end)
	self:observe("display-height", "native", function(_, value)
		if self.ready then self:on_layout_or_state_change("display-height") end
	end)
	self:observe("fullscreen", "native", function(_, value)
		if self.ready then self:on_layout_or_state_change("fullscreen") end
	end)
	self:observe("window-maximized", "native", function(_, value)
		if self.ready then self:on_layout_or_state_change("maximized") end
	end)
	self:observe("window-minimized", "native", function(_, value)
		if value == true and self.ready then
			self:on_layout_or_state_change("minimized")
		end
	end)
	self:observe("user-data/mpv/context-menu/open", "native", function(_, value)
		if value == true then self:on_disabler_change() end
	end)
	self:observe("user-data/mpv/console/open", "native", function(_, value)
		if value == true then self:on_disabler_change() end
	end)
	self:register_event("start-file", function()
		self:on_media_event("media-change")
	end)
	self:register_event("end-file", function()
		self:on_media_event("media-change")
	end)
	self:register_event("shutdown", function()
		if self.ready then self:disable("shutdown", false) end
	end)
end

local function ensure_messages()
	if messages_registered then return end
	messages_registered = true
	mp.register_script_message("playkit-touch-status", function()
		if current and current.ready then
			current:emit_status()
		else
			local json = utils.format_json({ attached = false })
			mp.commandv("script-message", "playkit-touch-status-reply", json)
		end
	end)
	mp.register_script_message("playkit-touch-disable", function()
		if current and current.ready then
			current:disable("script-message", false)
		end
	end)
	mp.register_script_message("playkit-touch-enable", function()
		if not current then
			Adapter.attach()
		end
		local target = current
		if target and target.ready then target:emit_status() end
	end)
end

function Adapter.attach()
	if current and current.ready then return true end
	reset_warnings()
	local platform = mp.get_property_native("platform")
	if platform == nil then
		if os.getenv("windir") ~= nil then platform = "windows" else platform = "other" end
	end
	if platform ~= "windows" then
		return true
	end
	-- Ensure the uosc bridge exists before touching any input option.
	local required_functions = {
		"update_display_dimensions", "request_render", "render",
		"create_shortcut", "point_collides_with",
	}
	for _, name in ipairs(required_functions) do
		if type(rawget(_G, name)) ~= "function" then
			warn_once("bridge-" .. name, "playkit_touch: uosc 桥接缺少 " .. name .. "，保持原始输入路径")
			return false
		end
	end
	local cursor = rawget(_G, "cursor")
	local elements = rawget(_G, "Elements")
	local Menu = rawget(_G, "Menu")
	local state = rawget(_G, "state")
	local display = rawget(_G, "display")
	if type(cursor) ~= "table" or type(cursor.trigger) ~= "function"
		or type(cursor.move) ~= "function" or type(cursor.once) ~= "function"
		or type(elements) ~= "table" or type(Menu) ~= "table"
		or type(state) ~= "table" or type(display) ~= "table" then
		warn_once("bridge-structure", "playkit_touch: uosc 内部结构不可用，保持原始输入路径")
		return false
	end
	local raw_options = {}
	for key, value in pairs(DEFAULTS) do raw_options[key] = value end
	local read_ok, read_err = safe_pcall(mp_options.read_options, raw_options, "playkit_touch")
	if not read_ok then
		warn_once("option-read", "playkit_touch: 读取 playkit_touch.conf 失败，保持原始输入路径: " .. tostring(read_err))
		return false
	end
	local options = normalized_options(raw_options, function(text)
		warn_once("options-invalid", text)
	end)
	if options.enabled ~= true then
		msg.info("playkit_touch: disabled by configuration (enabled=no)")
		return true
	end

	local Gestures = require "lib.playkit_touch.gestures"
	local Hud = require "lib.playkit_touch.hud"

	local self = setmetatable({}, Instance)
	self.opts = options
	self.start_time = mp.get_time()
	self.mode = "mouse"
	self.touch_show = false
	self.layout_deferred = false
	self.menu_open = false
	self.focused = mp.get_property_native("focused") ~= false
	self.captured_surface = nil
	self.captured_once = {}
	self.disposers = {}
	self.expected_property = {}
	self.last_written = {}
	self.epoch = 0
	self.seek_commits = 0
	self.temp_restores = 0
	self.lua_errors = 0
	self.auto_hide_token = 0
	self.gesture_timer_token = 0
	self.pending_lock_toggle = false
	self.defer_mouse_layout = false
	self.pending_mouse_up = nil
	self.ready = false

	local original_input = {
		native_touch = mp.get_property_native("native-touch"),
		touch_emulate_mouse = mp.get_property_native("input-touch-emulate-mouse"),
	}
	if type(original_input.native_touch) ~= "boolean"
		or type(original_input.touch_emulate_mouse) ~= "boolean" then
		warn_once("input-options-missing", "playkit_touch: 当前 mpv 缺少 native-touch 或 input-touch-emulate-mouse 选项，保持原始输入路径")
		return false
	end

	-- Create the HUD early; on any later failure it is destroyed and the
	-- original input path remains untouched.
	local hud_ok, hud_or_err = pcall(function()
		return Hud.new(mp, { preview = options.preview ~= false }, {
			get_display = function()
				local d = rawget(_G, "display") or {}
				return { width = tonumber(d.width) or 0, height = tonumber(d.height) or 0 }
			end,
			get_thumbnail = function()
				local thumbnail = rawget(_G, "thumbnail")
				if type(thumbnail) == "table" then return thumbnail end
			end,
			get_thumb_time = function(target)
				local st = rawget(_G, "state") or {}
				local start = (st.rebase_start_time == false and tonumber(st.start_time)) or 0
				return target - start
			end,
			on_error = function(err)
				self:lua_failure("hud-timer", err)
			end,
		})
	end)
	if not hud_ok then
		warn_once("hud-init", "playkit_touch: HUD 初始化失败，保持原始输入路径: " .. tostring(hud_or_err))
		return false
	end
	self.hud = hud_or_err

	local gestures_ok, gestures_or_err = pcall(function()
		return Gestures.new({
			gesture_deadzone = options.gesture_deadzone,
			axis_ratio = options.axis_ratio,
			double_tap_ms = options.double_tap_ms,
			double_tap_seek = options.double_tap_seek,
			hold_ms = options.hold_ms,
			hold_speed = options.hold_speed,
			seek_ratio = options.seek_ratio,
			seek_min_seconds = options.seek_min_seconds,
			seek_max_seconds = options.seek_max_seconds,
			mouse_threshold = options.mouse_threshold,
			mouse_echo_ms = options.mouse_echo_ms,
			pinch = options.pinch ~= false,
		})
	end)
	if not gestures_ok then
		pcall(self.hud.destroy, self.hud)
		warn_once("gestures-init", "playkit_touch: 手势状态机初始化失败，保持原始输入路径: " .. tostring(gestures_or_err))
		return false
	end
	self.gestures = gestures_or_err
	-- Seed current property values before observers fire.
	local function read_number(name, fallback)
		local value = mp.get_property_number(name, fallback)
		if finite(value) then return value end
		return fallback
	end
	self.gestures.current.pause = mp.get_property_native("pause") == true
	self.gestures.current.speed = read_number("speed", 1)
	self.gestures.current.brightness = read_number("brightness", 0)
	self.gestures.current.volume = read_number("volume", 100)
	self.gestures.current.volume_max = read_number("volume-max", 130)
	self.gestures.current.zoom = read_number("video-zoom", 0)
	self.gestures.current.pan_x = read_number("video-pan-x", 0)
	self.gestures.current.pan_y = read_number("video-pan-y", 0)
	local mouse = self:mouse_pos_snapshot()
	if mouse then self.gestures.mouse.last_pos = mouse end

	-- Runtime input options: first disable emulated mouse, then enable native
	-- touch and verify both readbacks.  Roll back on any failure.
	local applied = {
		touch_emulate_mouse = false,
		native_touch = true,
	}
	local function restore_initial()
		pcall(mp.set_property_native, "native-touch", original_input.native_touch)
		pcall(mp.set_property_native, "input-touch-emulate-mouse", original_input.touch_emulate_mouse)
	end
	local function write_and_verify(name, value)
		local ok, err = pcall(mp.set_property_native, name, value)
		if not ok then return false, err end
		local now_value = mp.get_property_native(name)
		if not value_equal(now_value, value) then
			return false, "readback " .. tostring(now_value) .. " != " .. tostring(value)
		end
		return true
	end
	local emulate_ok, emulate_err = write_and_verify("input-touch-emulate-mouse", false)
	if not emulate_ok then
		restore_initial()
		pcall(self.hud.destroy, self.hud)
		warn_once("emulate-write", "playkit_touch: 无法关闭 input-touch-emulate-mouse，保持原始输入路径: " .. tostring(emulate_err))
		return false
	end
	local native_ok, native_err = write_and_verify("native-touch", true)
	if not native_ok then
		restore_initial()
		pcall(self.hud.destroy, self.hud)
		warn_once("native-write", "playkit_touch: 无法开启 native-touch，保持原始输入路径: " .. tostring(native_err))
		return false
	end
	local final_native = mp.get_property_native("native-touch")
	local final_emulate = mp.get_property_native("input-touch-emulate-mouse")
	if final_native ~= true or final_emulate ~= false then
		restore_initial()
		pcall(self.hud.destroy, self.hud)
		warn_once("option-verify", "playkit_touch: 输入选项回读不一致，保持原始输入路径")
		return false
	end
	self.original_input = original_input
	self.applied_input = applied

	-- Runtime layout table read by the patched scale code in uosc main.lua.
	local runtime = { layout_scale = 1, playkit_touch = true }
	_G["playkit_touch_runtime"] = runtime
	self.runtime = runtime
	self:update_lock_hud()

	local setup_ok, setup_err = pcall(function()
		self:init_runtime_observers()
		self:register_hooks()
	end)
	if not setup_ok then
		for index = #self.disposers, 1, -1 do pcall(self.disposers[index]) end
		self.disposers = {}
		if rawget(_G, "playkit_touch_hooks") == self.hooks then _G["playkit_touch_hooks"] = nil end
		if rawget(_G, "playkit_touch_runtime") == runtime then _G["playkit_touch_runtime"] = nil end
		restore_initial()
		pcall(self.hud.destroy, self.hud)
		warn_once("setup", "playkit_touch: 监听力注册失败，保持原始输入路径: " .. tostring(setup_err))
		return false
	end
	self.ready = true
	current = self
	ensure_messages()
	self:debug("attached touch_scale=%.2f auto_hide_ms=%d preview=%s pinch=%s",
		options.touch_scale, options.auto_hide_ms, tostring(options.preview), tostring(options.pinch))
	return true
end

function Adapter.status()
	if current and current.ready then
		current:emit_status()
		return current:get_uosc(), current
	end
	return nil, nil
end

Adapter._test = {
	normalized_options = normalized_options,
	DEFAULTS = DEFAULTS,
	Instance = Instance,
	MODIFIERS = MODIFIERS,
	MOUSE_BUTTONS = MOUSE_BUTTONS,
	MOUSE_WHEELS = MOUSE_WHEELS,
}

return Adapter
