-- tests/lua/touch_harness.lua - deterministic fake mpv + uosc environment for
-- replaying the production Windows touch modules (gestures/hud/adapter).
--
-- The harness is a test helper only; nothing here is installed in a package.

local Harness = {}
local unpack = unpack or table.unpack

local function copy(value)
	if type(value) ~= "table" then return value end
	local out = {}
	for k, v in pairs(value) do out[k] = v end
	return out
end

local function deep_copy(value)
	if type(value) ~= "table" then return value end
	local out = {}
	for k, v in pairs(value) do out[k] = deep_copy(v) end
	return out
end

local function json_escape(text)
	text = tostring(text)
	text = text:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r")
	return text
end

local function encode_json(value)
	local kind = type(value)
	if kind == "nil" then return "null" end
	if kind == "boolean" then return value and "true" or "false" end
	if kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then return "null" end
		return tostring(value)
	end
	if kind == "string" then return '"' .. json_escape(value) .. '"' end
	if kind == "table" then
		local is_array = true
		local max_index = 0
		local count = 0
		for key in pairs(value) do
			count = count + 1
			if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then
				is_array = false
				break
			end
			if key > max_index then max_index = key end
		end
		if is_array and count == max_index then
			local parts = {}
			for index = 1, max_index do parts[index] = encode_json(value[index]) end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		local keys = {}
		for key in pairs(value) do keys[#keys + 1] = tostring(key) end
		table.sort(keys)
		local parts = {}
		for _, key in ipairs(keys) do
			parts[#parts + 1] = '"' .. json_escape(key) .. '":' .. encode_json(value[key])
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return "null"
end

local function make_timer(world, delay, fn)
	local timer = { deadline = world.now + (tonumber(delay) or 0), fn = fn, enabled = true }
	function timer:kill()
		self.enabled = false
	end
	function timer:resume()
		self.enabled = true
	end
	function timer:is_enabled()
		return self.enabled
	end
	world.timers[#world.timers + 1] = timer
	return timer
end

local function make_element(world, id, visibility_fn)
	local element = { id = id, enabled = true, base_visible = 0 }
	function element:get_visibility()
		if not self.enabled then return 0 end
		return visibility_fn(self)
	end
	element._visibility = visibility_fn
	return element
end

local function point_collides(point, hitbox)
	if not hitbox then return false end
	if hitbox.r and hitbox.point then
		local dx = point.x - hitbox.point.x
		local dy = point.y - hitbox.point.y
		return dx * dx + dy * dy <= hitbox.r * hitbox.r
	end
	local ax, ay, bx, by = hitbox.ax, hitbox.ay, hitbox.bx, hitbox.by
	if ax == nil or ay == nil or bx == nil or by == nil then return false end
	return point.x >= ax and point.x <= bx and point.y >= ay and point.y <= by
end

local function new_world(module_dir, overrides)
	overrides = overrides or {}
	local world = {
		now = 0,
		module_dir = module_dir,
		overrides = overrides,
		timers = {},
		commands = {},
		prop_writes = {},
		external_writes = {},
		observers = {},
		events = {},
		script_messages = {},
		forced_bindings = {},
		forced_order = {},
		overlays = {},
		next_overlay_id = 0,
		thumb_commands = {},
		seek_commands = {},
		cycles = {},
		logs = { info = {}, warn = {}, error = {} },
		stock_mouse_moves = 0,
		stock_touch_moves = 0,
		mouse_forwarded = {},
		replayed_events = {},
		input_bindings = {},
		scale_history = {},
		layout_history = {},
		timeline_pressed = false,
		timeline_seeks = 0,
		timeline_moves = 0,
		speed_pressed = false,
		slider_pressed = false,
		button_clicks = 0,
		menu_activated = {},
		menu_scrolled = {},
		disabled_property = {},
		readback_override = {},
		read_failure = {},
		props = {
			platform = "windows",
			["native-touch"] = false,
			["input-touch-emulate-mouse"] = true,
			focused = true,
			pause = false,
			speed = 1,
			brightness = 0,
			volume = 50,
			["volume-max"] = 130,
			["video-zoom"] = 0,
			["video-pan-x"] = 0,
			["video-pan-y"] = 0,
			duration = 1800,
			["time-pos"] = 600,
			seekable = true,
			["idle-active"] = false,
			["osd-width"] = 1012,
			["osd-height"] = 720,
			["display-width"] = 1920,
			["display-height"] = 1080,
			["video-params/aspect"] = 16 / 9,
			panscan = 0,
			["video-align-x"] = 0,
			["video-align-y"] = 0,
			["window-minimized"] = false,
			fullscreen = false,
			["window-maximized"] = false,
			["mouse-pos"] = { x = 10, y = 10, hover = true },
			["track-list"] = {
				{ type = "video", image = false, albumart = false },
				{ type = "audio" },
			},
			["user-data/uosc/menu/type"] = nil,
			["user-data/mpv/context-menu/open"] = false,
			["user-data/mpv/console/open"] = false,
		},
	}

	-- uosc globals
	world.display = { ax = 0, ay = 0, ax = 0, bx = 1012, by = 720, width = 1012, height = 720, initialized = true }
	world.state = {
		platform = "windows",
		is_video = true,
		is_image = false,
		is_audio = false,
		is_idle = false,
		time = 600,
		duration = 1800,
		pause = false,
		speed = 1,
		volume = 50,
		volume_max = 130,
		rebase_start_time = true,
		start_time = 0,
		scale = 1,
		base_scale = 1,
		radius = 4,
		fullscreen = false,
		maximized = false,
		fullormaxed = false,
	}
	world.thumbnail = { width = 270, height = 152, disabled = false }
	world.uosc_options = { autohide = false }

	local world_timeline, world_controls, world_button, world_speed, world_volume, world_volume_slider, world_top_bar

	local function element_visibility_hook(element)
		local hooks = rawget(_G, "playkit_touch_hooks")
		if hooks and hooks.element_visibility then
			return hooks.element_visibility(element) or 0
		end
		return 0
	end

	local function controls_visibility(el)
		return math.max(el.base_visible or 0, element_visibility_hook(el))
	end

	local function timeline_visibility(el)
		return math.max(el.base_visible or 0, element_visibility_hook(el),
			world_controls:get_visibility())
	end

	local function anchored_visibility(el)
		local anchor = el.anchor
		local anchor_vis = anchor and anchor:get_visibility() or 0
		return math.max(el.base_visible or 0, anchor_vis)
	end

	world_controls = make_element(world, "controls", controls_visibility)
	world_controls.ax, world_controls.ay, world_controls.bx, world_controls.by = 0, 576, 1012, 640

	world_timeline = make_element(world, "timeline", timeline_visibility)
	world_timeline.ax, world_timeline.ay, world_timeline.bx, world_timeline.by = 0, 640, 1012, 720

	world_button = make_element(world, "control_pause", function(el)
		return math.max(el.base_visible or 0, world_controls:get_visibility())
	end)
	world_button.ax, world_button.ay, world_button.bx, world_button.by = 900, 576, 952, 628

	world_speed = make_element(world, "speed", function(el)
		return math.max(el.base_visible or 0, world_controls:get_visibility())
	end)
	world_speed.ax, world_speed.ay, world_speed.bx, world_speed.by = 650, 576, 840, 632

	world_volume = make_element(world, "volume", function(el)
		local own = math.max(el.base_visible or 0, element_visibility_hook(el))
		if not world.state.is_idle and not world.state.is_audio and world.state.volume == nil then
			return 0
		end
		return own
	end)
	world_volume.ax, world_volume.ay, world_volume.bx, world_volume.by = 952, 200, 1000, 560

	world_volume_slider = make_element(world, "volume_slider", function(el)
		return math.max(el.base_visible or 0, world_volume:get_visibility())
	end)
	world_volume_slider.ax, world_volume_slider.ay, world_volume_slider.bx, world_volume_slider.by = 952, 200, 1000, 560

	world_top_bar = make_element(world, "top_bar", function(el)
		return math.max(el.base_visible or 0, element_visibility_hook(el))
	end)
	world_top_bar.ax, world_top_bar.ay, world_top_bar.bx, world_top_bar.by = 0, 0, 1012, 48

	local elements = {
		controls = world_controls,
		timeline = world_timeline,
		control_pause = world_button,
		speed = world_speed,
		volume = world_volume,
		volume_slider = world_volume_slider,
		top_bar = world_top_bar,
		_all = { world_top_bar, world_timeline, world_controls, world_button, world_speed, world_volume, world_volume_slider },
	}
	function elements:update_proximities()
		-- Touch mode resets non-menu proximity and has no hover; fake elements
		-- use explicit base_visible instead of a hover position.
		return true
	end
	world.elements = elements

	-- Fake cursor ----------------------------------------------------------
	local cursor = {
		x = math.huge, y = math.huge, hidden = true, disabled = false,
		last_hover = false,
		zones = {},
		handlers = { primary_down = {}, primary_up = {}, secondary_down = {}, secondary_up = {}, wheel_down = {}, wheel_up = {}, move = {} },
		event_forward_map = {
			primary_down = "MBTN_LEFT", primary_up = "MBTN_LEFT",
			secondary_down = "MBTN_RIGHT", secondary_up = "MBTN_RIGHT",
			wheel_down = "WHEEL_DOWN", wheel_up = "WHEEL_UP",
		},
		event_propagation_blockers = {
			primary_down = "primary_click", primary_click = "primary_down",
			secondary_down = "secondary_click", secondary_click = "secondary_down",
		},
		event_meta = {
			primary_down = { is_start = true, trigger_event = "primary_click" },
			primary_up = { is_end = true, start_event = "primary_down", trigger_event = "primary_click" },
			secondary_down = { is_start = true, trigger_event = "secondary_click" },
			secondary_up = { is_end = true, start_event = "secondary_down", trigger_event = "secondary_click" },
		},
		last_events = {},
		distance = 0,
		history = { clear = function() end, insert = function() end, head = function() return { time = world.now } end },
		distance_reset_timer = { kill = function() end, resume = function() end },
	}

	function cursor:clear_zones()
		for i = #self.zones, 1, -1 do self.zones[i] = nil end
	end

	function cursor:collides_with(hitbox)
		return point_collides({ x = self.x, y = self.y }, hitbox)
	end

	function cursor:find_zone(event)
		if event == "move" then return nil end
		for index = #self.zones, 1, -1 do
			local zone = self.zones[index]
			local is_blocking = zone.event == self.event_propagation_blockers[event]
			if (zone.event == event or is_blocking) and self:collides_with(zone.hitbox) then
				if is_blocking then return nil end
				return zone
			end
		end
		return nil
	end

	function cursor:zone(event, hitbox, handler)
		self.zones[#self.zones + 1] = { event = event, hitbox = hitbox, handler = handler }
	end

	function cursor:on(event, callback)
		local list = self.handlers[event]
		if list then
			for _, item in ipairs(list) do if item == callback then return function() end end end
			list[#list + 1] = callback
		end
		return function() self:off(event, callback) end
	end

	function cursor:off(event, callback)
		local list = self.handlers[event]
		if not list then return end
		for index = #list, 1, -1 do
			if list[index] == callback then table.remove(list, index) end
		end
	end

	function cursor:once(event, callback)
		local function wrapper(...)
			callback(...)
			self:off(event, wrapper)
		end
		return self:on(event, wrapper)
	end

	function cursor:trigger(event, shortcut, opts)
		local touch_mode = opts and opts.touch == true
		local forward, zone_handled = true, false
		local zone = self:find_zone(event)
		local callbacks = self.handlers[event] or {}
		if zone or #callbacks > 0 then
			forward = false
			if zone and shortcut then
				zone.handler(shortcut)
				zone_handled = true
			end
			for _, callback in ipairs(callbacks) do callback(shortcut, opts) end
		end
		if event ~= "move" then
			local meta = self.event_meta[event]
			if meta then
				local parent_zone = self:find_zone(meta.trigger_event)
				if parent_zone then
					forward = false
					if meta.is_end then
						local start_event = self.last_events[meta.start_event]
						if start_event and point_collides(start_event, parent_zone.hitbox) and shortcut then
							parent_zone.handler(world:make_shortcut("primary_click", shortcut.modifiers))
						end
					end
				end
			end
			if forward and not touch_mode then
				local forward_name = self.event_forward_map[event]
				local last_down = meta and meta.is_end and self.last_events[meta.start_event]
				if forward_name and not (last_down and last_down.zone_handled) then
					world.mouse_forwarded[#world.mouse_forwarded + 1] = { event = event, name = forward_name }
					if world.input_bindings[forward_name] then
						world.input_bindings[forward_name]("forward")
					end
				end
			end
		end
		local last = self.last_events[event] or {}
		last.x, last.y, last.time, last.zone_handled = self.x, self.y, world.now, zone_handled
		self.last_events[event] = last
	end

	function cursor:move(x, y)
		self.x, self.y = (tonumber(x) or 0) + 0.5, (tonumber(y) or 0) + 0.5
		self.hidden = false
		self.last_hover = true
		world.stock_mouse_moves = world.stock_mouse_moves + 1
		if world.timeline_pressed then
			world.timeline_moves = world.timeline_moves + 1
		end
		if world.speed_pressed then
			world.speed_pressed_value = self.x
		end
		if world.slider_pressed then
			world.slider_pressed_value = self.y
		end
		if world.fake_menu and world.fake_menu.alive then
			world.fake_menu:on_global_mouse_move()
		end
		world:render()
	end

	function cursor:leave()
		self.x, self.y = math.huge, math.huge
		self.hidden = true
		world:render()
	end

	function cursor:decide_keybinds() end

	world.cursor = cursor
	world.fake_menu = nil

	-- Fake Menu ------------------------------------------------------------
	local Menu = {}
	function Menu:is_open()
		local menu = world.fake_menu
		if menu and menu.alive then return menu end
		return nil
	end
	function Menu:close()
		local menu = world.fake_menu
		if not menu or not menu.alive then return end
		menu.alive = false
		world.fake_menu = nil
		world:set_external("user-data/uosc/menu/type", nil)
		world:render()
	end
	local menu_methods = {}
	function menu_methods:contains(x, y)
		return x >= self.rect.ax and x <= self.rect.bx and y >= self.rect.ay and y <= self.rect.by
	end
	function menu_methods:update_hover()
		local current = self.current
		local x, y = cursor.x, cursor.y
		if self.mouse_nav and self:contains(x, y) then
			local row = math.floor((y - self.rect.ay + current.scroll_y) / self.row_height) + 1
			if row < 1 then row = 1 end
			if row > #current.items then row = #current.items end
			self.mouse_hovered_index = row
			current.selected_index = row
		end
	end
	function menu_methods:handle_cursor_down()
		if self:contains(cursor.x, cursor.y) then
			self.drag_last_y = cursor.y
			self.current.fling = nil
		else
			Menu.close(self)
		end
	end
	function menu_methods:handle_cursor_up(shortcut)
		if self:contains(cursor.x, cursor.y) and self.drag_last_y and not self.is_dragging
			and self.mouse_hovered_index == self.current.selected_index then
			world.menu_activated[#world.menu_activated + 1] = self.current.selected_index
			if not self.keep_open then Menu.close(self) end
		end
		self.is_dragging = false
		self.drag_last_y = nil
	end
	function menu_methods:on_global_mouse_move()
		self.mouse_nav = true
		if self.drag_last_y then
			if math.abs(cursor.y - self.drag_last_y) >= 10 then self.is_dragging = true end
			if self.is_dragging then
				local distance = self.drag_last_y - cursor.y
				if distance ~= 0 then
					local current = self.current
					local max_scroll = math.max(0, #current.items * self.row_height - (self.rect.by - self.rect.ay))
					current.scroll_y = math.max(0, math.min(max_scroll, current.scroll_y + distance))
					world.menu_scrolled[#world.menu_scrolled + 1] = distance
				end
				self.drag_last_y = cursor.y
			end
		end
		world:render()
	end
	function menu_methods:render()
		world.cursor:zone("primary_down", world.display, function() self:handle_cursor_down() end)
		world.cursor:zone("primary_up", world.display, function(shortcut) self:handle_cursor_up(shortcut) end)
		if self.mouse_nav then self:update_hover() end
	end
	world.Menu = Menu
	world.make_menu = function(self, opts)
		opts = opts or {}
		local items = {}
		for index = 1, (opts.items or 12) do items[index] = { title = "item " .. index } end
		local menu = {
			alive = true,
			items = items,
			row_height = opts.row_height or 36,
			rect = opts.rect or { ax = 250, ay = 150, bx = 750, by = 550 },
			current = { items = items, selected_index = opts.selected or 1, scroll_y = 0, fling = nil },
			mouse_nav = opts.mouse_nav or false,
			mouse_hovered_index = opts.selected or 1,
			drag_last_y = nil,
			is_dragging = false,
			keep_open = opts.keep_open or false,
		}
		for name, fn in pairs(menu_methods) do menu[name] = fn end
		return menu
	end
	world.open_menu = function(self, opts)
		local menu = self:make_menu(opts)
		self.fake_menu = menu
		self:set_external("user-data/uosc/menu/type", (opts and opts.type) or "playlist")
		self:render()
		return menu
	end

	-- Element handlers -----------------------------------------------------
	local function make_shortcut(key, modifiers)
		key = tostring(key or ""):lower()
		local mods = modifiers and tostring(modifiers):lower() or nil
		local alt, ctrl, shift = false, false, false
		if mods then
			alt = mods:find("alt", 1, true) ~= nil
			ctrl = mods:find("ctrl", 1, true) ~= nil
			shift = mods:find("shift", 1, true) ~= nil
		end
		return { id = (mods and mods .. "+" or "") .. key, key = key, modifiers = mods,
			alt = alt, ctrl = ctrl, shift = shift }
	end
	world.make_shortcut = make_shortcut

	local function timeline_down()
		world.timeline_pressed = true
		world.timeline_seeks = world.timeline_seeks + 1
		world.timeline_pause_original = world.props.pause
		-- Timeline.lua sets pause immediately through mp.set_property_native.
		world.props.pause = true
		for _, callback in ipairs(world.observers.pause or {}) do callback("pause", true) end
		cursor:once("primary_up", function()
			world.timeline_pressed = false
			world.props.pause = world.timeline_pause_original
			for _, callback in ipairs(world.observers.pause or {}) do
				callback("pause", world.timeline_pause_original)
			end
		end)
	end

	local function button_click()
		world.button_clicks = world.button_clicks + 1
		if world.button_opens_menu then
			world.button_opens_menu = false
			make_timer(world, 0.01, function()
				if world.menu_after_click ~= false then world:open_menu({ items = 10 }) end
			end)
		end
	end

	local function speed_down()
		world.speed_pressed = true
		cursor:once("primary_up", function() world.speed_pressed = false end)
	end

	local function slider_down()
		world.slider_pressed = true
		cursor:once("primary_up", function() world.slider_pressed = false end)
	end

	-- Fake render ----------------------------------------------------------
	local function render_zones()
		cursor:clear_zones()
		if world_timeline:get_visibility() > 0 then
			cursor:zone("primary_down", world_timeline, timeline_down)
		end
		if world_button:get_visibility() > 0 then
			cursor:zone("primary_click", world_button, button_click)
		end
		if world_speed:get_visibility() > 0 then
			cursor:zone("primary_down", world_speed, speed_down)
		end
		if world_volume_slider:get_visibility() > 0 then
			cursor:zone("primary_down", world_volume_slider, slider_down)
		end
		if world_volume:get_visibility() > 0 then
			cursor:zone("primary_down", { ax = world_volume.ax, ay = world_volume.ay,
				bx = world_volume.bx, by = world_volume.ay + 40 }, function() world.mute_clicks = (world.mute_clicks or 0) + 1 end)
		end
		if world.fake_menu and world.fake_menu.alive then
			world.fake_menu:render()
		end
	end

	world.render = function()
		render_zones()
	end

	-- Fake mp implementation ------------------------------------------------
	local fake_mp = {}
	local fake_msg = {}
	local fake_options = {}
	local fake_utils = {}

	function fake_mp.get_time() return world.now end

	function fake_mp.get_property_native(name, default)
		if world.read_failure[name] then error("simulated property failure: " .. name) end
		local value = world.props[name]
		local override = world.readback_override[name]
		if override ~= nil then return override end
		if value == nil then return default end
		return value
	end

	function fake_mp.get_property_number(name, default)
		local value = world.props[name]
		if type(value) == "number" then return value end
		if type(value) == "string" then return tonumber(value) or default end
		return default
	end

	function fake_mp.get_property_bool(name, default)
		local value = world.props[name]
		if type(value) == "boolean" then return value end
		if value == nil and default ~= nil then return default end
		if value == nil then return nil end
		return value ~= nil and value ~= false and value ~= 0 and value ~= "no"
	end

	function fake_mp.get_property(name, default)
		local value = world.props[name]
		if value == nil then return default end
		if type(value) == "boolean" then return value and "yes" or "no" end
		return tostring(value)
	end

	function fake_mp.set_property_native(name, value)
		if world.disabled_property[name] then
			error("simulated set failure: " .. name)
		end
		world.props[name] = value
		world.prop_writes[#world.prop_writes + 1] = { name = name, value = value, time = world.now }
		for _, callback in ipairs(world.observers[name] or {}) do
			callback(name, value)
		end
		return true
	end

	function fake_mp.observe_property(name, kind, callback)
		world.observers[name] = world.observers[name] or {}
		world.observers[name][#world.observers[name] + 1] = callback
	end

	function fake_mp.unobserve_property(callback)
		for _, list in pairs(world.observers) do
			for index = #list, 1, -1 do
				if list[index] == callback then table.remove(list, index) end
			end
		end
	end

	function fake_mp.register_event(name, callback)
		world.events[name] = world.events[name] or {}
		world.events[name][#world.events[name] + 1] = callback
	end

	function fake_mp.unregister_event(callback)
		for _, list in pairs(world.events) do
			for index = #list, 1, -1 do
				if list[index] == callback then table.remove(list, index) end
			end
		end
	end

	function fake_mp.register_script_message(name, callback)
		world.script_messages[name] = callback
	end

	function fake_mp.add_timeout(delay, fn)
		return make_timer(world, delay, fn)
	end

	function fake_mp.add_periodic_timer(delay, fn)
		return make_timer(world, delay, fn)
	end

	function fake_mp.add_key_binding(key, name, fn, flags)
		world.forced_bindings[name] = { key = key, fn = fn, flags = flags }
		world.forced_order[#world.forced_order + 1] = name
		return name
	end

	function fake_mp.add_forced_key_binding(key, name, fn, flags)
		if world.reject_forced_binding and world.reject_forced_binding(key) then
			error("simulated binding rejection: " .. tostring(key))
		end
		world.forced_bindings[name] = { key = key, fn = fn, flags = flags }
		world.forced_order[#world.forced_order + 1] = name
		return name
	end

	function fake_mp.remove_key_binding(name)
		world.forced_bindings[name] = nil
	end

	function fake_mp.commandv(...)
		local args = { ... }
		if world.fail_command and world.fail_command(args) then
			error("simulated command failure")
		end
		local strings = {}
		for index, value in ipairs(args) do strings[index] = tostring(value) end
		local record = { args = args, str = table.concat(strings, " "), strings = strings, time = world.now }
		world.commands[#world.commands + 1] = record
		local head = strings[1]
		if head == "no-osd" then
			if strings[2] == "seek" then
				world.seek_commands[#world.seek_commands + 1] = {
					target = tonumber(strings[3]) or strings[3],
					flags = strings[4], time = world.now, raw = strings,
				}
			elseif strings[2] == "set" then
				world.props[strings[3]] = strings[4]
			end
		elseif head == "seek" then
			world.seek_commands[#world.seek_commands + 1] = {
				target = tonumber(strings[2]) or strings[2], flags = strings[3], time = world.now, raw = strings,
			}
		elseif head == "cycle" and strings[2] == "pause" then
			world.cycles[#world.cycles + 1] = record
			local new_value = not (world.props.pause == true)
			world.props.pause = new_value
			for _, callback in ipairs(world.observers.pause or {}) do callback("pause", new_value) end
		elseif head == "script-message-to" then
			if strings[2] == "thumbfast" then
				world.thumb_commands[#world.thumb_commands + 1] = { action = strings[3], args = strings, time = world.now }
			elseif strings[2] == "uosc" then
				local handler = world.script_messages[strings[3]]
				if handler then handler(unpack(args, 4)) end
			end
		elseif head == "script-message" then
			local handler = world.broadcast_messages[strings[2]]
			if handler then handler(unpack(args, 3)) end
		elseif head == "keydown" or head == "keyup" or head == "keypress" then
			local chord = strings[2]
			world.replayed_events[#world.replayed_events + 1] = { event = head, chord = chord, scale = strings[3], time = world.now }
			local binding = world.input_bindings[chord]
			if binding then binding(head, tonumber(strings[3]) or 1) end
		elseif head == "quit" then
			world.quit = strings[2] or "0"
		end
	end

	function fake_mp.command_native(cmd)
		world.commands[#world.commands + 1] = { args = cmd, str = table.concat(cmd, " "), time = world.now }
		if type(cmd) == "table" and cmd[1] then
			fake_mp.commandv(unpack(cmd))
		end
		return nil
	end

	function fake_mp.create_osd_overlay(format)
		world.next_overlay_id = world.next_overlay_id + 1
		local overlay = {
			id = world.next_overlay_id,
			format = format or "ass-events",
			res_x = 0, res_y = 0, data = "", z = 0, visible = false,
		}
		function overlay:update()
			self.visible = true
			world.overlays[self.id] = {
				res_x = self.res_x, res_y = self.res_y, data = self.data,
				z = self.z, visible = true,
			}
			world.overlay_updates = (world.overlay_updates or 0) + 1
		end
		function overlay:remove()
			self.visible = false
			if world.overlays[self.id] then
				world.overlays[self.id].visible = false
				world.overlays[self.id].data = ""
			end
		end
		return overlay
	end

	function fake_mp.osd_message(text, duration)
		world.osd_messages = world.osd_messages or {}
		world.osd_messages[#world.osd_messages + 1] = { text = text, duration = duration }
	end

	function fake_mp.get_opt(name)
		return world.overrides[name]
	end

	world.broadcast_messages = {}

	function fake_msg.info(text) world.logs.info[#world.logs.info + 1] = tostring(text) end
	function fake_msg.warn(text) world.logs.warn[#world.logs.warn + 1] = tostring(text) end
	function fake_msg.error(text) world.logs.error[#world.logs.error + 1] = tostring(text) end
	function fake_msg.verbose() end
	function fake_msg.debug() end

	function fake_options.read_options(options, identifier)
		if identifier ~= "playkit_touch" and identifier ~= nil then
			error("unexpected options identifier: " .. tostring(identifier))
		end
		if world.option_read_error then error("simulated options error") end
		world.option_identifier = identifier
		for key, raw in pairs(overrides) do
			local default = options[key]
			if default ~= nil then
				if type(default) == "boolean" then
					if type(raw) == "boolean" then options[key] = raw
					elseif type(raw) == "number" then options[key] = raw ~= 0
					elseif type(raw) == "string" then
						local text = raw:lower()
						if text == "yes" or text == "true" or text == "1" or text == "on" then options[key] = true
						elseif text == "no" or text == "false" or text == "0" or text == "off" then options[key] = false
						else options[key] = raw end
					else options[key] = raw end
				elseif type(default) == "number" then
					local number = tonumber(raw)
					options[key] = number ~= nil and number or raw
				else
					options[key] = raw
				end
			end
		end
		return options
	end

	function fake_utils.format_json(value)
		return encode_json(value)
	end

	function fake_utils.join_path(a, b)
		return tostring(a) .. "/" .. tostring(b)
	end

	function fake_utils.parse_json(text)
		-- Minimal support is enough for tests that inspect our own flat JSON.
		local result = {}
		for key, raw in tostring(text):gmatch('"([^"]+)"%s*:%s*("?[^",}]+"?)') do
			local value = raw
			if value:sub(1, 1) == '"' then value = value:sub(2, -2) end
			if value == "true" then result[key] = true
			elseif value == "false" then result[key] = false
			else result[key] = tonumber(value) or value end
		end
		return result
	end

	-- Install fake modules and uosc globals -------------------------------
	package.loaded["mp"] = fake_mp
	package.loaded["mp.msg"] = fake_msg
	package.loaded["mp.options"] = fake_options
	package.loaded["mp.utils"] = fake_utils
	package.loaded["lib.playkit_touch.gestures"] = nil
	package.loaded["lib.playkit_touch.hud"] = nil
	package.loaded["lib.playkit_touch.adapter"] = nil
	package.preload["lib.playkit_touch.gestures"] = function()
		return dofile(module_dir .. "/gestures.lua")
	end
	package.preload["lib.playkit_touch.hud"] = function()
		return dofile(module_dir .. "/hud.lua")
	end
	package.preload["lib.playkit_touch.adapter"] = function()
		return dofile(module_dir .. "/adapter.lua")
	end

	local old_globals = {}
	local globals = {
		state = world.state,
		display = world.display,
		cursor = cursor,
		Elements = elements,
		Menu = Menu,
		options = world.uosc_options,
		thumbnail = world.thumbnail,
		create_shortcut = make_shortcut,
		point_collides_with = point_collides,
		request_render = world.render,
		render = world.render,
		update_display_dimensions = function()
			local runtime = rawget(_G, "playkit_touch_runtime")
			local factor = (runtime and runtime.layout_scale) or 1
			local base = world.base_scale or 1
			world.state.base_scale = base
			world.state.scale = base * factor
			world.state.radius = 4 * world.state.scale
			world.scale_history[#world.scale_history + 1] = world.state.scale
			world.layout_history[#world.layout_history + 1] = factor
			if world.on_scale then world.on_scale(world.state.scale) end
			world.render()
		end,
	}
	for key, value in pairs(globals) do
		old_globals[key] = rawget(_G, key)
		_G[key] = value
	end
	world.old_globals = old_globals

	world.cleanup = function(self)
		if rawget(_G, "playkit_touch_runtime") then
			local hooks = rawget(_G, "playkit_touch_hooks")
			if hooks and self.adapter_instance then
				-- will be disabled before cleanup in normal tests
			end
		end
		for key, value in pairs(self.old_globals or {}) do
			_G[key] = value
		end
		_G["playkit_touch_runtime"] = nil
		_G["playkit_touch_hooks"] = nil
		self.old_globals = nil
	end

	-- Helpers --------------------------------------------------------------
	function world:advance(ms)
		local target = (tonumber(ms) or 0) / 1000
		if target < self.now then target = self.now end
		local guard = 0
		while true do
			local best = nil
			for _, timer in ipairs(self.timers) do
				if timer.enabled and timer.deadline <= target + 1e-9 then
					if not best or timer.deadline < best.deadline then best = timer end
				end
			end
			if not best then break end
			best.enabled = false
			if best.deadline > self.now then self.now = best.deadline end
			best.fn()
			guard = guard + 1
			if guard > 5000 then error("timer chain did not settle") end
		end
		self.now = target
		local active = {}
		for _, timer in ipairs(self.timers) do
			if timer.enabled then active[#active + 1] = timer end
		end
		self.timers = active
	end

	function world:set_external(name, value)
		self.props[name] = value
		self.external_writes[#self.external_writes + 1] = { name = name, value = value, time = self.now }
		for _, callback in ipairs(self.observers[name] or {}) do
			callback(name, value)
		end
	end

	function world:external_property(ms, name, value)
		self:advance(ms)
		self:set_external(name, value)
	end

	function world:event(name, arg)
		for _, callback in ipairs(self.events[name] or {}) do callback(arg or {}) end
	end

	function world:fire_event(ms, name, arg)
		self:advance(ms)
		self:event(name, arg)
	end

	function world:touch(ms, list)
		self:advance(ms)
		self.touches = list
		local hooks = rawget(_G, "playkit_touch_hooks")
		if hooks and hooks.touch_pos then
			hooks.touch_pos(list)
		else
			-- stock cursor.lua handle_touch_pos when the adapter is inactive
			if type(list) == "table" and list[1] then
				self.stock_touch_moves = self.stock_touch_moves + 1
				self.cursor:move(list[1].x, list[1].y)
			end
		end
	end

	function world:mouse_pos(ms, pos)
		self:advance(ms)
		self.props["mouse-pos"] = pos
		local hooks = rawget(_G, "playkit_touch_hooks")
		local allow = true
		if hooks and hooks.mouse_pos then allow = hooks.mouse_pos(pos) end
		if allow then
			-- stock uosc cursor handle_mouse_pos
			if self.cursor.last_hover and not pos.hover then
				self.cursor:leave()
			elseif not (self.cursor.last_hover == false and pos.hover == false) then
				self.cursor:move(pos.x, pos.y)
			end
			self.cursor.last_hover = pos.hover
		end
	end

	function world:cursor_mouse_event(ms, event, shortcut)
		self:advance(ms)
		local hooks = rawget(_G, "playkit_touch_hooks")
		if hooks and hooks.before_mouse_event then
			if hooks.before_mouse_event(event, shortcut) == false then return end
		end
		-- primary_down in uosc first syncs cursor to mouse-pos via handle_mouse_pos
		if event == "primary_down" and self.props["mouse-pos"] then
			self:apply_mouse_pos_stock(self.props["mouse-pos"])
		end
		self.cursor:trigger(event, shortcut)
		if hooks and hooks.after_mouse_event then hooks.after_mouse_event(event, shortcut) end
	end

	function world:apply_mouse_pos_stock(pos)
		local hooks = rawget(_G, "playkit_touch_hooks")
		local allow = true
		if hooks and hooks.mouse_pos then allow = hooks.mouse_pos(pos) end
		if allow then
			if self.cursor.last_hover and not pos.hover then
				self.cursor:leave()
			elseif not (self.cursor.last_hover == false and pos.hover == false) then
				self.cursor:move(pos.x, pos.y)
			end
			self.cursor.last_hover = pos.hover
		end
		return allow
	end

	function world:trigger_forced(ms, chord, info)
		self:advance(ms)
		local found_name, found = nil, nil
		for _, name in ipairs(self.forced_order) do
			local entry = self.forced_bindings[name]
			if entry and entry.key == chord then found_name, found = name, entry; break end
		end
		if not found then error("no forced binding for chord " .. tostring(chord)) end
		found.fn(info or { event = "press", scale = 1 })
	end

	function world:send_uosc_message(name, ...)
		local handler = self.script_messages[name]
		if not handler then error("no script message handler: " .. tostring(name)) end
		return handler(...)
	end

	function world:prop_log()
		local names = {}
		for _, entry in ipairs(self.prop_writes) do
			names[#names + 1] = { name = entry.name, value = entry.value, time = entry.time }
		end
		return names
	end

	function world:clear_logs()
		self.commands = {}
		self.prop_writes = {}
		self.external_writes = {}
		self.seek_commands = {}
		self.cycles = {}
		self.thumb_commands = {}
		self.replayed_events = {}
		self.mouse_forwarded = {}
		self.logs = { info = {}, warn = {}, error = {} }
		self.stock_mouse_moves = 0
		self.stock_touch_moves = 0
	end

	world:render()
	return world
end

return { new_world = new_world, copy = copy, deep_copy = deep_copy, encode_json = encode_json, point_collides = point_collides }
