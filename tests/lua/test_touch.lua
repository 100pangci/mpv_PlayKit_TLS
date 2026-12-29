-- tests/lua/test_touch.lua - replay/integration tests for the Windows touch
-- modules.  Run inside mpv's Lua runtime via tests/test_windows_touch.py or
-- build/smoke.py:
--   PLAYKIT_TEST_ROOT=<repo> PLAYKIT_TOUCH_MODULE_DIR=<module dir> \
--   mpv --no-config --vo=null --no-audio --force-window=no --load-scripts=no \
--       --idle=yes --script=tests/lua/test_touch.lua
-- The production modules (gestures.lua, hud.lua, adapter.lua) are loaded
-- unchanged against a fake mpv + uosc bridge with an injected clock.

local ok_real_mp, real_mp = pcall(require, "mp")
if not ok_real_mp or type(real_mp) ~= "table" then
	real_mp = {
		msg = {
			info = function(text) io.write(tostring(text) .. "\n") end,
			error = function(text) io.stderr:write(tostring(text) .. "\n") end,
		},
		commandv = function(_, code) os.exit(tonumber(code) or 0) end,
	}
end
local real_msg = real_mp.msg

local ROOT = os.getenv("PLAYKIT_TEST_ROOT") or "."
local MODULE_DIR = os.getenv("PLAYKIT_TOUCH_MODULE_DIR") or (ROOT .. "/scripts/windows/touch")
local Harness = dofile(ROOT .. "/tests/lua/touch_harness.lua")
playkit_ui = dofile(ROOT .. "/tests/lua/ui_fixture.lua")

local failures = 0
local checks = 0
local current_test = nil
local unpack = unpack or table.unpack

local function fail(message)
	failures = failures + 1
	real_msg.error(string.format("FAIL [%s]: %s", tostring(current_test), tostring(message)))
end

local function ok(condition, message)
	checks = checks + 1
	if not condition then fail(message) end
end

local function eq(actual, expected, message)
	checks = checks + 1
	if actual ~= expected then
		fail(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)))
	end
end

local function near(actual, expected, message, tolerance)
	checks = checks + 1
	tolerance = tolerance or 0.01
	if type(actual) ~= "number" or math.abs(actual - expected) > tolerance then
		fail(string.format("%s: expected %.4f (±%.4f), got %s", message, expected, tolerance, tostring(actual)))
	end
end

local function contains_text(haystack, needle, message)
	checks = checks + 1
	if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
		fail(string.format("%s: %q not found in %q", message, tostring(needle), tostring(haystack)))
	end
end

local function boot(overrides, prepare)
	local world = Harness.new_world(MODULE_DIR, overrides)
	if prepare then prepare(world) end
	local adapter_path = MODULE_DIR .. "/adapter.lua"
	local Adapter = dofile(adapter_path)
	local ok_attach, result = pcall(Adapter.attach)
	world.adapter_module = Adapter
	world.adapter_ok = ok_attach
	world.adapter_result = result
	return world, Adapter, ok_attach, result
end

local function shutdown(world)
	if world.cleaned_up then return end
	world.cleaned_up = true
	if world.script_messages["playkit-touch-disable"] then
		pcall(world.send_uosc_message, world, "playkit-touch-disable")
	end
	world:cleanup()
end

local function boot_ready(overrides, prepare)
	local world = boot(overrides, prepare)
	ok(world.adapter_ok, "adapter.attach should not throw: " .. tostring(world.adapter_result))
	eq(world.adapter_result, true, "adapter.attach returns true")
	ok(rawget(_G, "playkit_touch_hooks") ~= nil, "touch hooks installed")
	ok(rawget(_G, "playkit_touch_runtime") ~= nil, "touch runtime layout table installed")
	eq(world.props["native-touch"], true, "native-touch enabled")
	eq(world.props["input-touch-emulate-mouse"], false, "emulated touch mouse disabled")
	return world
end

local function latest_overlay(world)
	local latest = nil
	for _, overlay in pairs(world.overlays) do
		if overlay.visible and (latest == nil or overlay.z >= latest.z) then latest = overlay end
	end
	return latest
end

local function last_prop(world, name)
	for index = #world.prop_writes, 1, -1 do
		if world.prop_writes[index].name == name then return world.prop_writes[index].value end
	end
	return nil
end

local function count_prop(world, name, value)
	local count = 0
	for _, entry in ipairs(world.prop_writes) do
		if entry.name == name and (value == nil or entry.value == value) then count = count + 1 end
	end
	return count
end

local function count_commands(world, predicate)
	local count = 0
	for _, entry in ipairs(world.commands) do
		if predicate(entry) then count = count + 1 end
	end
	return count
end

local function tap(world, start_ms, x, y, id, down_ms, up_ms)
	down_ms = down_ms or 40
	up_ms = up_ms or 45
	world:touch(start_ms, { { id = id or 1, x = x, y = y } })
	world:touch(start_ms + down_ms, {})
	return up_ms
end

local function show_controls(world, start_ms)
	world:touch(start_ms or 10, { { id = 1, x = 500, y = 300 } })
	world:touch((start_ms or 10) + 40, {})
	world:advance((start_ms or 10) + 40 + 300)
end

local function active_forced(world, prefix)
	local count = 0
	for name, _ in pairs(world.forced_bindings) do
		if not prefix or name:sub(1, #prefix) == prefix then count = count + 1 end
	end
	return count
end

local function active_observers(world, name)
	return #(world.observers[name] or {})
end

local function active_timers(world)
	return #world.timers
end

local function run_test(name, fn)
	current_test = name
	local before = failures
	local ok_run, err = xpcall(fn, debug.traceback)
	if not ok_run then
		fail("Lua error: " .. tostring(err))
	end
	if failures == before then
		real_msg.info("PASS " .. name)
	end
end

-- ---------------------------------------------------------------------------
-- A/B: horizontal preview, commit and cancel (sample trace from the spec)
-- ---------------------------------------------------------------------------
run_test("sample trace A: hidden controls, first swipe previews and commits once", function()
	local w = boot_ready()
	w:render()
	w:touch(10, { { id = 7, x = 400, y = 300 } })
	eq(w.layout_history[#w.layout_history], 1.4, "entering touch applies touch layout once")
	near(w.state.scale, 1.4, "uosc scale is base * touch_scale")
	w:touch(35, { { id = 7, x = 407, y = 301 } })
	eq(#w.seek_commands, 0, "no seek inside deadzone")
	w:touch(75, { { id = 7, x = 662, y = 303 } })
	eq(#w.seek_commands, 0, "no main-player seek while moving")
	local overlay = latest_overlay(w)
	ok(overlay ~= nil, "preview overlay is visible")
	contains_text(overlay and overlay.data, "00:10:45 / 00:30:00", "preview target/duration")
	contains_text(overlay and overlay.data, "+00:45", "preview signed delta")
	local thumb = nil
	for _, entry in ipairs(w.thumb_commands) do
		if entry.action == "thumb" then thumb = entry end
	end
	ok(thumb ~= nil, "thumbfast preview requested")
	if thumb then
		near(tonumber(thumb.args[4]), 645, "thumbfast target time", 0.01)
		eq(tonumber(thumb.args[5]), 527, "thumbfast preview x")
		eq(tonumber(thumb.args[6]), 133, "thumbfast preview y")
	end
	eq(last_prop(w, "pause"), true, "playing video temporarily paused after horizontal lock")
	w:touch(115, {})
	eq(#w.seek_commands, 1, "release commits exactly one seek")
	near(w.seek_commands[1].target, 645, "seek target is exact", 0.001)
	eq(w.seek_commands[1].flags, "absolute+exact", "seek is absolute+exact")
	eq(last_prop(w, "pause"), false, "temporary pause restored after commit")
	eq(w.state.scale, 1.4, "touch mode remains after fingers lift")
	w:touch(145, {})
	eq(#w.seek_commands, 1, "repeated empty snapshots do not seek again")
	w:mouse_pos(400, { x = 20, y = 10, hover = true })
	eq(w.state.scale, 1, "real mouse movement restores mouse scale")
	ok(w.stock_mouse_moves > 0, "first real mouse move reaches uosc stock cursor")
	eq(#w.seek_commands, 1, "mouse takeover did not add a seek")
	shutdown(w)
end)

run_test("sample trace B: return to deadzone cancels with restored pause and zero seeks", function()
	local w = boot_ready()
	w:touch(10, { { id = 7, x = 400, y = 300 } })
	w:touch(75, { { id = 7, x = 662, y = 303 } })
	w:touch(95, { { id = 7, x = 402, y = 301 } })
	w:touch(105, {})
	eq(#w.seek_commands, 0, "no seek after returning to deadzone")
	eq(last_prop(w, "pause"), false, "temporary pause released on cancel")
	local overlay = latest_overlay(w)
	ok(overlay == nil, "preview overlay hidden")
	local clear_seen = false
	for _, entry in ipairs(w.thumb_commands) do
		if entry.action == "clear" then clear_seen = true end
	end
	ok(clear_seen, "thumbfast clear sent")
	shutdown(w)
end)

run_test("sample trace B2: focus loss then empty snapshot commits zero seeks", function()
	local w = boot_ready()
	w:touch(10, { { id = 7, x = 400, y = 300 } })
	w:touch(75, { { id = 7, x = 662, y = 303 } })
	w:external_property(95, "focused", false)
	w:touch(105, {})
	eq(#w.seek_commands, 0, "unfocus cancels uncommitted seek")
	eq(last_prop(w, "pause"), false, "unfocus restores temporary pause")
	ok(latest_overlay(w) == nil, "unfocus hides preview")
	shutdown(w)
end)

-- ---------------------------------------------------------------------------
-- Group A: first swipe from any screen area (controls hidden)
-- ---------------------------------------------------------------------------
run_test("A: first swipe works from top, bottom and across hidden bars", function()
	for _, start in ipairs({
		{ x = 400, y = 80 },
		{ x = 400, y = 700 },
		{ x = 300, y = 20 },
		{ x = 900, y = 300 },
	}) do
		local w = boot_ready()
		w:touch(10, { { id = 11, x = start.x, y = start.y } })
		-- Move horizontally across the volume bar / timeline area while the
		-- axis lock stays horizontal.
		local target_x = start.x + 400
		if target_x > 1000 then target_x = 600 end
		w:touch(80, { { id = 11, x = target_x, y = start.y + 6 } })
		eq(#w.seek_commands, 0, "no seek while moving")
		eq(w.button_clicks, 0, "hidden control does not receive a click")
		eq(#w.replayed_events, 0, "touch swipe did not replay a mouse binding")
		eq(w.timeline_seeks, 0, "hidden timeline did not receive the touch")
		w:touch(130, {})
		eq(#w.seek_commands, 1, "first swipe commits once")
		eq(w.button_clicks, 0, "no button click after swipe")
		ok((tonumber(w.seek_commands[1].target) or -1) ~= 600, "target actually changed")
		shutdown(w)
	end
end)

run_test("A2: hidden controls stay hidden during swipe and no windows are dragged", function()
	local w = boot_ready()
	eq(w.elements.controls:get_visibility(), 0, "controls hidden before touch")
	w:touch(10, { { id = 3, x = 500, y = 300 } })
	w:touch(80, { { id = 3, x = 760, y = 302 } })
	eq(w.elements.controls:get_visibility(), 0, "horizontal swipe does not show controls")
	eq(w.timeline_seeks, 0, "hidden timeline untouched")
	eq(#w.mouse_forwarded, 0, "no mouse/window drag forwarding")
	w:touch(120, {})
	eq(#w.seek_commands, 1, "swipe commits once")
	eq(w.elements.controls:get_visibility(), 0, "controls remain hidden after swipe")
	shutdown(w)
end)

-- ---------------------------------------------------------------------------
-- Group B: mapping, reversal, clamping, repeated empty snapshots
-- ---------------------------------------------------------------------------
run_test("B: mapping formula and clamping", function()
	local function swipe(start_t0, duration, start_x, move_to_x, y)
		local w = boot_ready()
		w.props["time-pos"] = start_t0
		w.props.duration = duration
		w:touch(10, { { id = 2, x = start_x, y = y or 300 } })
		w:touch(80, { { id = 2, x = move_to_x, y = y or 300 } })
		w:touch(120, {})
		local target = w.seek_commands[1] and tonumber(w.seek_commands[1].target)
		shutdown(w)
		return target
	end
	near(swipe(600, 1800, 400, 662), 645, "W=1012,D=1800,t0=600 dx=262 right", 0.01)
	near(swipe(600, 1800, 600, 338), 555, "same trace left", 0.01)
	near(swipe(5, 20, 400, 700), 10.76, "D=20 span=20 dx=288 -> fraction .288 -> +5.76", 0.01)
	near(swipe(600, 7200, 400, 662), 750, "D=7200 span clamps to seek_max=600 -> +150", 0.01)
	local w = boot_ready()
	w.props["time-pos"] = 600
	w.props.duration = 7200
	w:touch(10, { { id = 2, x = 400, y = 300 } })
	w:touch(80, { { id = 2, x = 1412, y = 300 } })
	w:touch(120, {})
	near(tonumber(w.seek_commands[1].target), 1200, "full-width at D=7200 uses span=600", 0.01)
	shutdown(w)
	-- Very short clip below seek_min also uses full duration as span.
	shutdown(w)
	-- edges: start at 10s left swipe clamps to 0; start near end right clamps to D-0.001
	local edge0 = swipe(10, 1800, 500, 0)
	near(edge0, 0, "left clamp at beginning of file", 0.001)
	local edge1 = swipe(1795, 1800, 500, 600)
	near(edge1, 1799.999, "right clamp at end of file", 0.001)
end)

run_test("B2: reverse move uses raw displacement from start and no accumulation", function()
	local w = boot_ready()
	w:touch(10, { { id = 2, x = 400, y = 300 } })
	w:touch(70, { { id = 2, x = 662, y = 303 } })
	w:touch(90, { { id = 2, x = 500, y = 303 } })
	w:touch(110, { { id = 2, x = 138, y = 303 } })
	w:touch(140, {})
	near(tonumber(w.seek_commands[1].target), 555, "left target 555 after reversal", 0.01)
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 2, x = 400, y = 300 } })
	w2:touch(70, { { id = 2, x = 662, y = 303 } })
	w2:touch(90, { { id = 2, x = 401, y = 302 } })
	w2:touch(110, {})
	eq(#w2.seek_commands, 0, "returning near start zeroes the delta")
	eq(last_prop(w2, "pause"), false, "pause restored")
	shutdown(w2)
end)

run_test("B3: out-of-bounds reverse returns to effective range without losing start", function()
	local w = boot_ready()
	w:touch(10, { { id = 2, x = 400, y = 300 } })
	w:touch(60, { { id = 2, x = 1600, y = 300 } })
	w:touch(90, { { id = 2, x = 662, y = 300 } })
	w:touch(130, {})
	near(tonumber(w.seek_commands[1].target), 645, "returns to target from raw dx 262", 0.01)
	shutdown(w)
end)

-- ---------------------------------------------------------------------------
-- Group C: sampling independence and last displacement before lift
-- ---------------------------------------------------------------------------
run_test("C: same path at different sampling rates gives same target", function()
	local function replay(step_ms, with_duplicates, skip_middle)
		local w = boot_ready()
		w:touch(10, { { id = 4, x = 400, y = 300 } })
		local t = 10 + step_ms
		while t < 100 do
			local frac = (t - 10) / 90
			if not (skip_middle and t > 30 and t < 80) then
				local x = 400 + (662 - 400) * frac
				local y = 300 + 3 * frac
				w:touch(t, { { id = 4, x = x, y = y } })
				if with_duplicates then
					w:touch(t + 0.1, { { id = 4, x = x, y = y } })
				end
			end
			t = t + step_ms
		end
		w:touch(100, { { id = 4, x = 662, y = 303 } })
		w:touch(120, {})
		local target = w.seek_commands[1] and tonumber(w.seek_commands[1].target)
		local seeks = #w.seek_commands
		shutdown(w)
		return target, seeks
	end
	for _, config in ipairs({
		{ 1, false, false },
		{ 2, true, false },
		{ 7, false, false },
		{ 13, true, true },
		{ 25, false, true },
	}) do
		local target, seeks = replay(config[1], config[2], config[3])
		near(target, 645, "path target at step " .. config[1], 0.01)
		eq(seeks, 1, "one commit at step " .. config[1])
	end
end)

run_test("C2: last displacement right before lift is committed, not throttled", function()
	local w = boot_ready()
	w:touch(10, { { id = 4, x = 400, y = 300 } })
	w:touch(50, { { id = 4, x = 500, y = 300 } })
	w:touch(90, { { id = 4, x = 662, y = 300 } })
	w:touch(91, {})
	near(tonumber(w.seek_commands[1].target), 645, "final position before immediate lift wins", 0.01)
	local overlay = latest_overlay(w)
	ok(overlay == nil, "overlay hidden on lift")
	shutdown(w)
end)

-- ---------------------------------------------------------------------------
-- Group D: temporary property ownership and external changes
-- ---------------------------------------------------------------------------
run_test("D: paused video swipe does not pause/restore and keeps pause state", function()
	local w = boot_ready()
	w.props.pause = true
	w.state.pause = true
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(70, { { id = 1, x = 662, y = 300 } })
	w:touch(100, {})
	eq(count_prop(w, "pause"), 0, "no pause writes for already paused video")
	eq(w.props.pause, true, "remains paused")
	eq(#w.seek_commands, 1, "still seeks")
	near(tonumber(w.seek_commands[1].target), 645, "target", 0.01)
	shutdown(w)
end)

run_test("D2: long press speed restore 1.25 -> 2.0 -> 1.25 and no click", function()
	local w = boot_ready()
	w:external_property(0, "speed", 1.25)
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(460, { { id = 1, x = 500, y = 300 } })
	eq(last_prop(w, "speed"), 2.0, "speed applied at hold_ms")
	local overlay = latest_overlay(w)
	contains_text(overlay and overlay.data, "长按加速", "speed feedback visible")
	w:touch(520, {})
	eq(last_prop(w, "speed"), 1.25, "original speed restored on release")
	eq(count_prop(w, "speed"), 2, "one apply + one restore")
	w:advance(1500)
	eq(w.elements.controls:get_visibility(), 0, "long press lift did not toggle controls")
	shutdown(w)
end)

run_test("D3: long press at faster than 2x does not force slowdown and no click", function()
	local w = boot_ready()
	w:external_property(0, "speed", 2.5)
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(460, { { id = 1, x = 500, y = 300 } })
	eq(count_prop(w, "speed"), 0, "already faster than hold speed: no write")
	w:touch(520, {})
	eq(count_prop(w, "speed"), 0, "no restore write")
	eq(w.props.speed, 2.5, "speed left untouched")
	w:advance(1000)
	eq(w.elements.controls:get_visibility(), 0, "no click after holding")
	shutdown(w)
end)

run_test("D4: external speed change during long press is not overwritten", function()
	local w = boot_ready()
	w:external_property(0, "speed", 1.25)
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(460, { { id = 1, x = 500, y = 300 } })
	eq(last_prop(w, "speed"), 2.0, "hold speed applied")
	w:external_property(480, "speed", 1.7)
	w:touch(520, {})
	eq(w.props.speed, 1.7, "external speed preserved")
	eq(count_prop(w, "speed"), 1, "only the initial temp write; no restore overwrite")
	shutdown(w)
end)

run_test("D5: external pause change during horizontal slide is not overwritten", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(70, { { id = 1, x = 662, y = 300 } })
	eq(last_prop(w, "pause"), true, "temporary pause applied")
	w:external_property(80, "pause", false)
	w:touch(120, {})
	eq(w.props.pause, false, "external pause preserved")
	eq(count_prop(w, "pause"), 1, "no restore write after external pause")
	eq(#w.seek_commands, 1, "commit still happens")
	shutdown(w)
end)

run_test("D6: long press does not trigger while paused and consumes the press", function()
	local w = boot_ready()
	w.props.pause = true
	w.state.pause = true
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(520, { { id = 1, x = 500, y = 300 } })
	eq(count_prop(w, "speed"), 0, "no speed write while paused")
	w:touch(560, {})
	w:advance(1200)
	eq(w.elements.controls:get_visibility(), 0, "holding in paused video is not a single tap")
	shutdown(w)
end)

run_test("D7: property write failure cancels the gesture and restores temp state", function()
	local w = boot_ready()
	w.disabled_property["speed"] = true
	w.props.speed = 1.25
	w.state.speed = 1.25
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(460, { { id = 1, x = 500, y = 300 } })
	eq(w.props.speed, 1.25, "failed speed write leaves original")
	ok(#w.logs.warn > 0, "warning logged once")
	shutdown(w)
end)

-- ---------------------------------------------------------------------------
-- Group E: taps, double taps, long press, diagonal and micro jitter
-- ---------------------------------------------------------------------------
run_test("E: center double tap toggles pause once and does not toggle controls", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(45, {})
	w:touch(130, { { id = 2, x = 504, y = 303 } })
	w:touch(165, {})
	eq(#w.cycles, 1, "center double tap cycles pause exactly once")
	eq(#w.seek_commands, 0, "no seek")
	eq(w.elements.controls:get_visibility(), 0, "no single tap controls toggle")
	-- A third quick center tap is swallowed (no extra pause toggle / click).
	w:touch(260, { { id = 3, x = 502, y = 301 } })
	w:touch(290, {})
	w:advance(1200)
	eq(#w.cycles, 1, "third center tap does not toggle pause again")
	eq(w.elements.controls:get_visibility(), 0, "no single click from burst")
	shutdown(w)
end)

run_test("E2: left four-tap chain accumulates 10/20/30 seconds and shows total", function()
	local w = boot_ready()
	local function tap_at(start)
		w:touch(start, { { id = start, x = 100, y = 300 } })
		w:touch(start + 30, {})
	end
	tap_at(10)
	tap_at(130)
	tap_at(250)
	tap_at(370)
	eq(#w.seek_commands, 3, "second, third, fourth tap each seek once")
	for index, entry in ipairs(w.seek_commands) do
		near(tonumber(entry.target), -10, "tap " .. (index + 1) .. " seeks -10 seconds")
		eq(entry.flags, "relative+exact", "double tap seek is relative+exact")
	end
	local overlay = latest_overlay(w)
	contains_text(overlay and overlay.data, "快退 +30s", "four-tap feedback shows 30 seconds total")
	eq(#w.cycles, 0, "left taps never toggle pause")
	eq(w.elements.controls:get_visibility(), 0, "burst did not trigger a single click")
	shutdown(w)
end)

run_test("E3: right double tap seeks +10 and cross-region/radius/timeout do not pair", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 900, y = 300 } })
	w:touch(40, {})
	w:touch(130, { { id = 2, x = 904, y = 302 } })
	w:touch(160, {})
	eq(#w.seek_commands, 1, "right double tap seeks once")
	near(tonumber(w.seek_commands[1].target), 10, "right double tap is +10")
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 1, x = 100, y = 300 } })
	w2:touch(40, {})
	w2:touch(130, { { id = 2, x = 500, y = 300 } }) -- center, different region
	w2:touch(160, {})
	w2:advance(500)
	eq(#w2.seek_commands, 0, "cross-region taps never trigger a double-tap seek")
	eq(#w2.cycles, 0, "cross-region second tap did not become center double without pair")
	shutdown(w2)

	local w3 = boot_ready()
	w3:touch(10, { { id = 1, x = 50, y = 300 } })
	w3:touch(40, {})
	w3:touch(130, { { id = 2, x = 220, y = 300 } }) -- same left third, >40px away
	w3:touch(160, {})
	w3:advance(500)
	eq(#w3.seek_commands, 0, "distance >40 logical px does not pair")
	shutdown(w3)

	local w4 = boot_ready()
	w4:touch(10, { { id = 1, x = 100, y = 300 } })
	w4:touch(40, {})
	w4:advance(500) -- first single tap fires at 320ms
	w4:touch(560, { { id = 2, x = 100, y = 300 } })
	w4:touch(590, {})
	w4:advance(1000)
	eq(#w4.seek_commands, 0, "taps beyond 280ms do not pair")
	shutdown(w4)
end)

run_test("E4: diagonal/undecided movement, axis lock and micro jitter", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(40, { { id = 1, x = 515, y = 315 } }) -- 21px, ambiguous diagonal
	w:touch(70, {})
	w:advance(800)
	ok(#w.seek_commands == 0 and #w.cycles == 0, "ambiguous diagonal is not a swipe or click")
	eq(w.elements.controls:get_visibility(), 0, "diagonal lift is not a single tap")
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 1, x = 500, y = 300 } })
	w2:touch(50, { { id = 1, x = 540, y = 318 } }) -- horizontal lock (40 >= 1.25*18)
	w2:touch(70, { { id = 1, x = 540, y = 400 } }) -- steeper later; lock must not drift
	eq(count_prop(w2, "brightness"), 0, "locked horizontal never changes to brightness")
	eq(count_prop(w2, "volume"), 0, "locked horizontal never changes to volume")
	w2:touch(100, {})
	eq(#w2.seek_commands, 1, "horizontal lock commits")
	near(tonumber(w2.seek_commands[1].target), 600 + (40 - 12) / 1000 * 180, "target based on dx=40", 0.02)
	shutdown(w2)

	local w3 = boot_ready()
	w3:touch(10, { { id = 1, x = 500, y = 300 } })
	w3:touch(30, { { id = 1, x = 503, y = 302 } }) -- micro jitter inside deadzone
	w3:touch(40, { { id = 1, x = 501, y = 299 } })
	w3:touch(60, {})
	w3:advance(500)
	eq(#w3.seek_commands, 0, "micro jitter is not a swipe")
	ok(w3.elements.controls:get_visibility() > 0, "micro jitter still resolves as single tap")
	shutdown(w3)
end)

run_test("E5: tap followed by drag is consumed as swipe and never toggles controls", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(50, { { id = 1, x = 505, y = 300 } })
	w:touch(280, { { id = 1, x = 560, y = 300 } })
	w:touch(320, { { id = 1, x = 700, y = 301 } })
	w:touch(360, {})
	ok(#w.seek_commands == 1, "drag commits a horizontal seek")
	eq(w.elements.controls:get_visibility(), 0, "no single tap after drag")
	shutdown(w)
end)

run_test("E6: vertical brightness (left) and volume (right) gestures", function()
	local w = boot_ready()
	w:external_property(0, "brightness", 20)
	w:touch(10, { { id = 1, x = 200, y = 400 } })
	w:touch(60, { { id = 1, x = 202, y = 328 } }) -- dy -72 -> +10
	near(w.props.brightness, 30, "brightness +10 for one tenth screen up", 0.01)
	contains_text((latest_overlay(w) or {}).data, "亮度", "brightness feedback visible")
	w:touch(100, {})
	near(w.props.brightness, 30, "brightness persists after lift")
	eq(count_prop(w, "volume"), 0, "left half never touches volume")
	shutdown(w)

	local w2 = boot_ready()
	w2:external_property(0, "mute", true)
	w2:external_property(0, "volume", 50)
	w2:touch(10, { { id = 2, x = 800, y = 400 } })
	w2:touch(60, { { id = 2, x = 800, y = 328 } }) -- +10
	near(w2.props.volume, 60, "volume +10 for dy -72", 0.01)
	eq(w2.props.mute, true, "mute semantics preserved during volume gesture")
	w2:touch(90, { { id = 2, x = 800, y = -8000 } }) -- huge up clamps to volume-max
	near(w2.props.volume, 130, "volume clamped to volume-max", 0.01)
	w2:touch(110, { { id = 2, x = 800, y = 8000 } }) -- huge down clamps to 0
	near(w2.props.volume, 0, "volume clamped to 0", 0.01)
	w2:touch(140, {})
	eq(w2.props.mute, true, "mute stays true")
	eq(count_prop(w2, "brightness"), 0, "right half never touches brightness")
	shutdown(w2)

	local w3 = boot_ready()
	w3:external_property(0, "brightness", 0)
	w3:touch(10, { { id = 3, x = 200, y = 400 } })
	w3:touch(60, { { id = 3, x = 200, y = -5000 } })
	near(w3.props.brightness, 100, "brightness clamps at +100", 0.01)
	w3:touch(90, { { id = 3, x = 200, y = 9000 } })
	near(w3.props.brightness, -100, "brightness clamps at -100", 0.01)
	w3:touch(120, {})
	shutdown(w3)
end)

-- ---------------------------------------------------------------------------
-- Group F: multi-touch ownership, pinch/pan, double two-finger tap, edge cases
-- ---------------------------------------------------------------------------
run_test("F: two-finger double tap resets only zoom/pan and preserves other props", function()
	local w = boot_ready()
	w:external_property(0, "video-zoom", 1.5)
	w:external_property(0, "video-pan-x", 0.2)
	w:external_property(0, "video-pan-y", -0.1)
	w.props.panscan = 0.25
	w.props["video-rotate"] = 90
	local function two_tap(start)
		w:touch(start, { { id = 21, x = 450, y = 300 }, { id = 22, x = 550, y = 300 } })
		w:touch(start + 35, {})
	end
	two_tap(10)
	two_tap(140)
	eq(last_prop(w, "video-zoom"), 0, "video-zoom reset")
	eq(w.props["video-pan-x"], 0, "video-pan-x reset")
	eq(w.props["video-pan-y"], 0, "video-pan-y reset")
	eq(w.props.panscan, 0.25, "panscan untouched")
	eq(w.props["video-rotate"], 90, "video-rotate untouched")
	ek = count_commands(w, function(entry) return entry.str:find("video-rotate", 1, true) end)
	eq(ek, 0, "no command touched rotation")
	shutdown(w)
end)

run_test("F2: pinch zoom, pan, array reversal and one-finger remainder", function()
	local w = boot_ready()
	w:touch(10, { { id = 31, x = 450, y = 300 }, { id = 32, x = 550, y = 300 } })
	eq(#w.seek_commands, 0, "two fingers never start horizontal seek")
	w:touch(60, { { id = 31, x = 400, y = 300 }, { id = 32, x = 600, y = 300 } })
	near(w.props["video-zoom"], 1, "distance doubled -> log2(2)=1 zoom", 0.01)
	ok(w.props["video-pan-x"] ~= nil and math.abs(w.props["video-pan-x"]) < 0.05,
		"centre pinch keeps midpoint content stable")
	-- Reversed array order must not change the baseline or jump.
	local writes_before = #w.prop_writes
	w:touch(70, { { id = 32, x = 600, y = 300 }, { id = 31, x = 400, y = 300 } })
	eq(#w.prop_writes, writes_before, "duplicate/reordered snapshot writes nothing")
	-- Move midpoint right/up while keeping distance 200: panning.
	w:touch(100, { { id = 32, x = 700, y = 350 }, { id = 31, x = 500, y = 350 } })
	ok(w.props["video-pan-x"] > 0, "pan-x increases moving right")
	ok(w.props["video-pan-y"] > 0, "pan-y increases moving up")
	-- Clamp huge midpoint movement so the picture can't leave the window.
	w:touch(120, { { id = 32, x = 9000, y = 9000 }, { id = 31, x = 8800, y = 9000 } })
	ok(math.abs(w.props["video-pan-x"]) <= 0.26, "pan-x clamped")
	ok(math.abs(w.props["video-pan-y"]) <= 0.20, "pan-y clamped")
	local zoom_after = w.props["video-zoom"]
	-- Lift one finger first; the remaining finger must not become a swipe/click.
	w:touch(150, { { id = 31, x = 500, y = 350 } })
	w:touch(190, { { id = 31, x = 800, y = 350 } })
	w:touch(230, {})
	eq(#w.seek_commands, 0, "remaining finger cannot start a horizontal swipe")
	eq(#w.cycles, 0, "remaining finger cannot click")
	eq(w.props["video-zoom"], zoom_after, "single remainder does not alter zoom")
	eq(w.elements.controls:get_visibility(), 0, "remaining finger cannot toggle controls")
	shutdown(w)
end)

run_test("F3: second finger cancels horizontal preview/pause and enters pinch", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(60, { { id = 1, x = 500, y = 300 } })
	eq(#w.seek_commands, 0, "moving swipe preview only")
	eq(last_prop(w, "pause"), true, "temporary pause active")
	w:touch(80, { { id = 1, x = 500, y = 300 }, { id = 2, x = 600, y = 300 } })
	eq(last_prop(w, "pause"), false, "second finger restores temporary pause")
	ok(latest_overlay(w) == nil, "preview HUD hidden when second finger joins")
	w:touch(140, { { id = 1, x = 450, y = 300 }, { id = 2, x = 650, y = 300 } })
	near(w.props["video-zoom"], 1, "enters pinch from current baseline", 0.01)
	w:touch(180, {})
	eq(#w.seek_commands, 0, "second finger cancels uncommitted seek")
	near(w.props["video-zoom"], 1, "pinch adjustment preserved after lift", 0.01)
	shutdown(w)
end)

run_test("F4: second finger during long press restores speed and starts pinch", function()
	local w = boot_ready()
	w:external_property(0, "speed", 1.25)
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(460, { { id = 1, x = 500, y = 300 } })
	eq(last_prop(w, "speed"), 2.0, "long press applied")
	w:touch(480, { { id = 1, x = 500, y = 300 }, { id = 2, x = 600, y = 300 } })
	eq(last_prop(w, "speed"), 1.25, "second finger restores original speed")
	w:touch(530, { { id = 1, x = 450, y = 300 }, { id = 2, x = 650, y = 300 } })
	near(w.props["video-zoom"], 1, "pinch continues in two-finger mode", 0.01)
	w:touch(570, {})
	eq(w.props.speed, 1.25, "no lingering speed change")
	eq(#w.seek_commands, 0, "no seek")
	shutdown(w)
end)

run_test("F5: third finger cancels and blocks round; isolated old IDs", function()
	local w = boot_ready()
	-- Three fingers moving together cancel the screenshot candidate.
	w:touch(10, { { id = 1, x = 300, y = 300 }, { id = 2, x = 400, y = 300 }, { id = 3, x = 500, y = 300 } })
	w:touch(50, { { id = 1, x = 340, y = 300 }, { id = 2, x = 440, y = 300 }, { id = 3, x = 540, y = 300 } })
	eq(#w.seek_commands + #w.cycles, 0, "three-finger round does nothing")
	eq(count_prop(w, "speed"), 0, "no temporary speed")
	w:touch(70, {})
	-- New round works after all lift.
	w:touch(200, { { id = 9, x = 400, y = 300 } })
	w:touch(260, { { id = 9, x = 662, y = 300 } })
	w:touch(290, {})
	eq(#w.seek_commands, 1, "next round after all lift works")
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 1, x = 400, y = 300 } })
	w2:touch(60, { { id = 1, x = 662, y = 300 } })
	eq(last_prop(w2, "pause"), true, "horizontal pause active")
	w2:touch(80, { { id = 1, x = 662, y = 300 }, { id = 2, x = 600, y = 300 }, { id = 3, x = 700, y = 300 } })
	eq(#w2.seek_commands, 0, "third finger cancels uncommitted seek")
	eq(last_prop(w2, "pause"), false, "pause restored on third finger cancel")
	w2:touch(110, {})
	-- Old IDs still down after cancel must not start a gesture.
	w2:touch(130, { { id = 1, x = 500, y = 300 } })
	w2:touch(160, {})
	eq(#w2.seek_commands, 0, "quarantined old id ignored")
	shutdown(w2)

	local w3 = boot_ready()
	w3:external_property(0, "video-zoom", 0.5)
	w3:external_property(0, "video-pan-x", 0.1)
	w3:touch(10, { { id = 1, x = 450, y = 300 }, { id = 2, x = 550, y = 300 } })
	w3:touch(50, { { id = 1, x = 400, y = 300 }, { id = 2, x = 600, y = 300 } })
	ok(w3.props["video-zoom"] > 0.5, "zoom changed before abort")
	w3:touch(80, { { id = 1, x = 400, y = 300 }, { id = 2, x = 600, y = 300 }, { id = 3, x = 700, y = 300 } })
	near(w3.props["video-zoom"], 0.5, "third finger rolls zoom back to baseline", 0.01)
	near(w3.props["video-pan-x"], 0.1, "third finger rolls pan-x back to baseline", 0.01)
	w3:touch(110, {})
	shutdown(w3)
end)

run_test("F6: same-frame ID replacement cancels and quarantines new finger", function()
	local w = boot_ready()
	w:touch(10, { { id = 7, x = 400, y = 300 } })
	w:touch(60, { { id = 7, x = 500, y = 300 } })
	eq(last_prop(w, "pause"), true, "horizontal active")
	w:touch(80, { { id = 8, x = 500, y = 300 } }) -- id replaced while moving
	eq(#w.seek_commands, 0, "id replacement does not commit")
	eq(last_prop(w, "pause"), false, "id replacement restores pause")
	w:touch(110, { { id = 8, x = 650, y = 300 } })
	w:touch(130, {})
	eq(#w.seek_commands, 0, "replacement finger is ignored until all lift")
	w:touch(200, { { id = 9, x = 400, y = 300 } })
	w:touch(260, { { id = 9, x = 550, y = 300 } })
	w:touch(290, {})
	near(tonumber(w.seek_commands[1].target), 600 + (150 - 12) / 1000 * 180,
		"a clean new touch after all lift works normally", 0.02)
	shutdown(w)
end)

run_test("F7: vertical locked ignores extra fingers and ends on primary lift", function()
	local w = boot_ready()
	w:external_property(0, "brightness", 0)
	w:touch(10, { { id = 1, x = 200, y = 400 } })
	w:touch(50, { { id = 1, x = 200, y = 328 } }) -- vertical lock -> +10
	near(w.props.brightness, 10, "brightness changed", 0.01)
	-- Extra finger joins; primary continues adjusting, no pinch/no zoom.
	w:touch(80, { { id = 1, x = 200, y = 256 }, { id = 2, x = 600, y = 300 }, { id = 3, x = 700, y = 300 } })
	near(w.props.brightness, 20, "primary finger continues brightness gesture", 0.01)
	eq(count_prop(w, "video-zoom"), 0, "vertical locked ignores extra fingers for pinch")
	-- Primary lifts, extra fingers remain: gesture finished and no new gesture.
	w:touch(110, { { id = 2, x = 600, y = 300 }, { id = 3, x = 700, y = 300 } })
	w:touch(150, { { id = 2, x = 650, y = 600 } })
	near(w.props.brightness, 20, "extra finger cannot continue brightness")
	eq(count_prop(w, "video-zoom"), 0, "extra finger cannot start pinch")
	w:touch(170, {})
	shutdown(w)
end)

run_test("F8: controls keep ownership when second finger arrives", function()
	local w = boot_ready()
	w.elements.controls.base_visible = 1
	w:render()
	w:touch(10, { { id = 1, x = 926, y = 600 } })
	-- Second finger lands while the first holds the pause button.
	w:touch(40, { { id = 1, x = 926, y = 600 }, { id = 2, x = 400, y = 300 } })
	w:touch(70, { { id = 1, x = 926, y = 600 }, { id = 2, x = 800, y = 300 } })
	w:touch(90, { { id = 1, x = 926, y = 600 } })
	w:touch(100, {})
	eq(w.button_clicks, 1, "captured control completes its own click once")
	eq(#w.seek_commands, 0, "second finger cannot start video gesture during control capture")
	eq(count_prop(w, "speed"), 0, "second finger cannot long-press during capture")
	eq(count_prop(w, "video-zoom") + count_prop(w, "video-pan-x") + count_prop(w, "video-pan-y"), 0,
		"second finger cannot start pinch during control capture")
	shutdown(w)
end)

run_test("F9: sequential two-finger tap still resets zoom after staggered arrival/lift", function()
	local w = boot_ready()
	w:external_property(0, "video-zoom", 1.0)
	w:external_property(0, "video-pan-x", 0.15)
	-- Round 1: ids arrive 20ms apart, lift one then the other.
	w:touch(10, { { id = 41, x = 450, y = 300 } })
	w:touch(30, { { id = 41, x = 450, y = 300 }, { id = 42, x = 550, y = 300 } })
	w:touch(210, { { id = 42, x = 550, y = 300 } })
	w:touch(240, {})
	eq(count_prop(w, "video-zoom"), 0, "first two-finger tap does not reset yet")
	-- Round 2: both arrive together within double_tap_ms, lift together.
	w:touch(380, { { id = 43, x = 450, y = 300 }, { id = 44, x = 550, y = 300 } })
	w:touch(410, {})
	eq(last_prop(w, "video-zoom"), 0, "second two-finger tap resets zoom")
	eq(w.props["video-pan-x"], 0, "second two-finger tap resets pan")
	w:touch(500, { { id = 45, x = 450, y = 300 } })
	w:touch(550, { { id = 45, x = 450, y = 300 } })
	eq(count_prop(w, "video-zoom"), 1, "double reset runs once")
	shutdown(w)
end)

local function fingers(n, dx)
	local points = {}
	for i = 1, n do points[i] = { id = i, x = 200 + 95 * i + (dx or 0), y = 300 } end
	return points
end

local function commands(w, command)
	return count_commands(w, function(e) return e.str == command end)
end

run_test("F9a: two-finger single tap toggles playback once after the double-tap window", function()
	local w = boot_ready()
	w:touch(10, fingers(1))
	w:touch(40, fingers(2))
	w:touch(70, fingers(1))
	w:touch(90, {})
	w:advance(360)
	eq(#w.cycles, 0, "no premature pause")
	w:advance(380)
	eq(#w.cycles, 1, "one single tap")
	eq(w.props.pause, true, "tap pauses playing video")
	contains_text((latest_overlay(w) or {}).data, "已暂停", "touch pause feedback")
	w:touch(600, fingers(2))
	w:touch(650, {})
	w:touch(655, {})
	w:advance(950)
	eq(#w.cycles, 2, "duplicate empty snapshot does not repeat the toggle")
	eq(w.props.pause, false, "tap resumes paused video")
	contains_text((latest_overlay(w) or {}).data, "继续播放", "touch resume feedback")
	eq(w.elements.controls:get_visibility(), 0, "not a controls toggle")
	eq(#w.seek_commands + count_prop(w, "video-zoom"), 0, "tap does not seek or zoom")
	shutdown(w)
end)

run_test("F9b: a second press claims the first tap before its timer can fire", function()
	local w = boot_ready()
	w:touch(10, fingers(2))
	w:touch(50, {})
	w:touch(300, fingers(1))
	w:touch(340, fingers(2))
	w:touch(400, {})
	w:advance(800)
	eq(count_prop(w, "video-zoom"), 1, "double tap resets once, even across the original deadline")
	eq(#w.cycles, 0, "no transient pause during a double tap")
	w:touch(900, fingers(2))
	w:touch(960, {})
	w:touch(1080, fingers(2))
	w:touch(1130, fingers(2, 45))
	w:touch(1200, {})
	w:advance(1600)
	eq(#w.cycles, 0, "frame drag supersedes pending tap")
	eq(w.props.pause, true, "delayed tap cannot resume playback after stepping")
	w:fire_event(1620, "end-file")
	eq(active_observers(w, "time-pos"), 0, "media change stops frame tracking")
	shutdown(w)
end)

run_test("F9c: no late pause on cancellation, external pause or movement back to origin", function()
	for _, reason in ipairs({ "focus", "file", "menu", "pause", "move", "remaining", "mouse" }) do
		local w = boot_ready()
		w:touch(10, fingers(2))
		if reason == "move" then
			local points = fingers(2)
			points[1].y = points[1].y + 18
			w:touch(40, points)
			w:touch(60, fingers(2))
		elseif reason == "remaining" then
			w:touch(40, fingers(1, 28))
			w:touch(60, fingers(1))
		end
		w:touch(80, {})
		if reason == "focus" then w:external_property(100, "focused", false)
		elseif reason == "file" then w:fire_event(100, "end-file")
		elseif reason == "menu" then w:open_menu({ items = 6, keep_open = true })
		elseif reason == "pause" then w:external_property(100, "pause", true)
		elseif reason == "mouse" then w:mouse_pos(200, {x=80, y=200, hover=true})
			w:mouse_pos(220, {x=300, y=200, hover=true}) end
		w:advance(800)
		eq(#w.cycles, 0, reason .. " cannot cause delayed playback changes")
		shutdown(w)
	end
end)

run_test("F10: three/four finger capture fires only once, after release", function()
	local w = boot_ready()
	w:touch(10, fingers(3))
	w:touch(55, fingers(2))
	w:touch(90, {})
	w:touch(92, {})
	eq(commands(w, "no-osd screenshot video"), 1, "clean frame only")
	w:touch(200, fingers(1))
	w:touch(230, fingers(2))
	w:touch(270, fingers(3))
	w:touch(310, fingers(4))
	w:touch(330, fingers(3))
	eq(commands(w, "no-osd screenshot video"), 1, "no premature capture")
	eq(commands(w, "no-osd screenshot subtitles"), 0, "wait for all lifts")
	w:touch(355, fingers(1))
	w:touch(390, {})
	w:advance(1200)
	eq(commands(w, "no-osd screenshot subtitles"), 1, "one subtitled frame")
	eq(commands(w, "no-osd screenshot video"), 1, "four fingers do not also capture video")
	eq(#w.cycles + #w.seek_commands + count_prop(w, "speed") + count_prop(w, "pause"), 0,
		"captures preserve playback")
	shutdown(w)
end)

run_test("F10b: staggered landings and minor contact drift still capture once", function()
	local w = boot_ready()
	w:touch(10, fingers(1))
	w:touch(170, fingers(2)) -- outside the two-finger tap window
	local drift = fingers(2)
	drift[1].y = drift[1].y + 16
	w:touch(190, drift)
	w:touch(220, fingers(3))
	w:touch(260, fingers(3, 17))
	w:touch(290, {})
	eq(commands(w, "no-osd screenshot video"), 1, "three fingers with drift")
	eq(count_prop(w, "video-zoom"), 0, "contact drift did not start a pinch")
	w:touch(400, fingers(3))
	w:touch(610, fingers(4))
	w:touch(670, {})
	eq(commands(w, "no-osd screenshot subtitles"), 1, "fourth finger joins within shot window")
	eq(commands(w, "no-osd screenshot video"), 1, "no extra clean capture")
	shutdown(w)
end)

run_test("F11: no screenshots on drags, five fingers, re-contact, loss of focus or late joins", function()
	local w = boot_ready()
	w:touch(10, fingers(3))
	w:touch(30, fingers(3, 50))
	w:touch(60, {})
	w:touch(100, fingers(4))
	w:touch(130, fingers(5))
	w:touch(160, {})
	w:touch(200, fingers(3))
	w:touch(240, fingers(2))
	w:touch(260, fingers(3))
	w:touch(300, {})
	w:touch(400, fingers(2))
	w:touch(650, fingers(3))
	w:touch(700, {})
	w:touch(800, fingers(4))
	w:external_property(820, "focused", false)
	w:external_property(840, "focused", true)
	w:touch(860, {})
	w:touch(900, fingers(3))
	w:fire_event(910, "end-file")
	w:touch(960, {})
	eq(count_commands(w, function(e) return e.str:find("screenshot", 1, true) end), 0,
		"cancelled chords cannot take screenshots")
	shutdown(w)
end)

run_test("F12: parallel motion steps, reverses and stays paused without panning", function()
	local w = boot_ready()
	w:touch(10, fingers(2))
	local staggered = fingers(2)
	staggered[1].x = staggered[1].x + 20
	w:touch(40, staggered)
	eq(commands(w, "no-osd frame-step"), 0, "wait until both fingers move")
	w:touch(70, fingers(2, 29))
	eq(commands(w, "no-osd frame-step"), 1, "right advances one frame")
	eq(w.props.pause, true, "frame gesture enters pause")
	eq(commands(w, "osd-msg show-progress"), 0, "no desktop progress OSD")
	eq(active_observers(w, "time-pos"), 1, "watch the decoded position during touch feedback")
	w:external_property(80, "time-pos", 600.03333)
	w:advance(89)
	contains_text((latest_overlay(w) or {}).data, "下一帧  00:10:00.033 / 00:30:00", "touch frame panel")
	w:touch(90, fingers(2, 32))
	w:touch(130, fingers(2, 32))
	eq(commands(w, "no-osd frame-step"), 1, "jitter does not run ahead")
	w:touch(180, fingers(2, 80))
	eq(commands(w, "no-osd frame-step"), 2, "continued stroke advances again")
	w:touch(280, fingers(2, 30))
	eq(commands(w, "no-osd frame-back-step"), 1, "reversing steps back")
	w:touch(380, fingers(1, 130))
	w:touch(470, fingers(1, 240))
	w:touch(520, {})
	w:advance(1200)
	eq(commands(w, "no-osd frame-step"), 2, "no stray steps after first lift")
	eq(w.props.pause, true, "lift never resumes playback")
	eq(commands(w, "osd-msg show-progress"), 0, "reverse also avoids native OSD")
	eq(active_observers(w, "time-pos"), 1, "consecutive steps reuse the observer")
	w:external_property(1210, "time-pos", 599.9987)
	w:advance(1240)
	contains_text((latest_overlay(w) or {}).data, "上一帧  00:09:59.999", "late reverse result after lift")
	eq(#w.thumb_commands, 0, "stepping never launches a thumbnail request")
	eq(#w.seek_commands + #w.cycles + count_prop(w, "video-zoom"), 0, "no pan/seek/tap")
	w:touch(1400, fingers(2))
	w:touch(1800, fingers(2, -60))
	w:touch(1900, {})
	eq(commands(w, "no-osd frame-back-step"), 2, "stationary hold then left starts backstep")
	w:advance(3100)
	eq(active_observers(w, "time-pos"), 0, "observer removed after the last step")
	eq(latest_overlay(w), nil, "frame panel disappears")
	eq(#w.cycles, 0, "no delayed tap after frame steps")
	shutdown(w)
end)

run_test("F13: no frame stepping during pinch, nonseekable media, lock or menu", function()
	local w = boot_ready()
	local pinch = fingers(2)
	pinch[1].x, pinch[2].x = 210, 475
	w:touch(10, fingers(2))
	w:touch(60, pinch)
	pinch[1].x, pinch[2].x = 275, 540
	w:touch(160, pinch)
	w:touch(200, {})
	ok(w.props["video-zoom"] > 0, "pinch remains a zoom")
	w.props.seekable = false
	w:touch(300, fingers(2))
	w:touch(340, fingers(2, 65))
	w:touch(360, {})
	w.props.seekable = true
	w:open_menu({ items = 12, keep_open = true })
	w:touch(420, fingers(4))
	w:touch(460, {})
	if w.fake_menu then w.Menu.close(w.fake_menu) end
	eq(commands(w, "no-osd frame-step") + commands(w, "no-osd screenshot subtitles"), 0, "no stray action")
	eq(commands(w, "osd-msg show-progress"), 0, "no time display when stepping is rejected")
	shutdown(w)

	local locked = boot_ready()
	show_controls(locked, 10)
	tap(locked, 500, 60, 360)
	locked:touch(620, fingers(3))
	locked:touch(680, {})
	locked:touch(720, fingers(2))
	locked:touch(780, fingers(2, -60))
	locked:touch(830, {})
	eq(commands(locked, "no-osd screenshot video") + commands(locked, "no-osd frame-back-step"), 0,
		"lock blocks screenshot and frame stepping")
	shutdown(locked)
end)

run_test("G7: focus loss during menu drag releases dragging without activation", function()
	local w = boot_ready()
	w:open_menu({ items = 12, keep_open = true })
	w:touch(50, { { id = 1, x = 400, y = 300 } })
	w:touch(80, { { id = 1, x = 400, y = 200 } })
	eq(w.fake_menu.is_dragging, true, "menu drag active")
	w:external_property(100, "focused", false)
	eq(w.fake_menu.is_dragging, false, "focus loss clears menu dragging")
	eq(w.fake_menu.drag_last_y, nil, "focus loss clears drag anchor")
	eq(#w.menu_activated, 0, "focus loss never activates item")
	w:external_property(120, "focused", true)
	w:touch(150, {})
	eq(#w.menu_activated, 0, "release after focus regain does not activate")
	if w.fake_menu then w.Menu.close(w.fake_menu) end
	shutdown(w)
end)

-- ---------------------------------------------------------------------------
-- Group G: visible controls, timeline/sliders, menus and visibility timer
-- ---------------------------------------------------------------------------
run_test("G: visible button click vs hidden same-position swipe and auto hide", function()
	local w = boot_ready()
	w:render()
	-- Hidden controls at the same screen position: horizontal swipe wins.
	w:touch(10, { { id = 1, x = 926, y = 600 } })
	w:touch(60, { { id = 1, x = 700, y = 600 } })
	w:touch(90, {})
	eq(w.button_clicks, 0, "hidden button is not clickable")
	eq(#w.seek_commands, 1, "hidden-control position starts video swipe")
	eq(w.elements.controls:get_visibility(), 0, "controls remain hidden")
	-- Show controls with a single tap, then tap the visible button.
	w:touch(500, { { id = 2, x = 500, y = 300 } })
	w:touch(530, {})
	w:advance(900)
	ok(w.elements.controls:get_visibility() > 0, "single tap shows touch controls")
	ok(w.forced_bindings["playkit-touch-cancel"] == nil, "ESC cancel binding not left between rounds")
	w:touch(1000, { { id = 3, x = 926, y = 600 } })
	ok(w.forced_bindings["playkit-touch-cancel"] ~= nil, "active touch round installs ESC cancel binding")
	w:touch(1040, {})
	eq(w.button_clicks, 1, "visible button receives exactly one click")
	eq(#w.seek_commands, 1, "button click does not trigger video gesture")
	eq(#w.cycles, 0, "button click does not toggle pause")
	-- Controls are touch-scaled and times/limits are preserved.
	w:advance(4200)
	eq(w.elements.controls:get_visibility(), 0, "controls auto-hide after 3s")
	-- Same position with controls hidden is a video tap, not a button click.
	w:touch(4300, { { id = 4, x = 926, y = 600 } })
	w:touch(4330, {})
	w:advance(4700)
	eq(w.button_clicks, 1, "tap on hidden control position does not click button")
	ok(w.elements.controls:get_visibility() > 0, "that tap toggles controls instead")
	-- ESC binding is only installed during an active round, not permanently.
	ok(w.forced_bindings["playkit-touch-cancel"] == nil, "ESC cancel binding removed after round")
	shutdown(w)
end)

run_test("G2: button press moving off cancels click and cleans up", function()
	local w = boot_ready()
	w.elements.controls.base_visible = 1
	w:render()
	local initial_up = #w.cursor.handlers.primary_up
	w:touch(10, { { id = 1, x = 926, y = 600 } })
	w:touch(40, { { id = 1, x = 300, y = 300 } })
	w:touch(70, {})
	eq(w.button_clicks, 0, "sliding off button before lift does not click")
	eq(#w.seek_commands, 0, "button capture never turns into horizontal swipe")
	eq(#w.cursor.handlers.primary_up, initial_up, "one-time up callback cleaned")
	eq(w.timeline_pressed, false, "no timeline pressed state leaked")
	eq(w.speed_pressed, false, "no slider pressed state leaked")
	eq(w.state.scale, 1.4, "deferred touch layout applied at round end")
	shutdown(w)
end)

run_test("G3: timeline first drag seeks immediately, restores pause, handles cancel", function()
	local w = boot_ready()
	w.elements.controls.base_visible = 1
	w:render()
	local initial_up = #w.cursor.handlers.primary_up
	eq(playkit_touch_hooks.timeline_preview(), nil, "desktop keeps upstream distance gate")
	w:touch(10, { { id = 1, x = 500, y = 680 } })
	eq(w.timeline_pressed, true, "timeline captured on down")
	eq(w.timeline_seeks, 1, "first timeline drag performs its initial absolute seek")
	eq(w.props.pause, true, "timeline drag pauses while dragging")
	eq(w.state.scale, 1, "layout stays at mouse scale during first captured control gesture")
	w:touch(50, { { id = 1, x = 700, y = 680 } })
	ok(w.timeline_moves >= 1, "timeline follows drag moves")
	eq(playkit_touch_hooks.timeline_preview(), true, "keep thumbnail after 200px finger drag")
	eq(#w.seek_commands, 0, "no extra horizontal preview seek command")
	w:touch(80, {})
	eq(w.timeline_pressed, false, "timeline released")
	eq(playkit_touch_hooks.timeline_preview(), false, "lift releases thumbnail override")
	eq(w.props.pause, false, "timeline restored original pause")
	eq(#w.cursor.handlers.primary_up, initial_up, "timeline once callback removed")
	eq(w.state.scale, 1.4, "touch layout applied after first captured control lifts")
	shutdown(w)

	local w2 = boot_ready()
	w2.elements.controls.base_visible = 1
	w2:render()
	local initial_up2 = #w2.cursor.handlers.primary_up
	w2:touch(10, { { id = 1, x = 500, y = 680 } })
	eq(w2.timeline_pressed, true, "timeline captured")
	w2:external_property(30, "focused", false)
	eq(w2.timeline_pressed, false, "focus loss releases timeline pressed")
	eq(playkit_touch_hooks.timeline_preview(), false, "focus loss releases thumbnail override")
	eq(w2.props.pause, false, "focus loss restores timeline pause")
	eq(#w2.cursor.handlers.primary_up, initial_up2, "focus loss removes once callbacks")
	w2:external_property(60, "focused", true)
	w2:touch(90, {})
	eq(w2.state.scale, 1.4, "round cleanup after focus regain applies layout cleanly")
	w2:touch(200, { { id = 9, x = 400, y = 300 } })
	w2:touch(260, { { id = 9, x = 662, y = 300 } })
	w2:touch(290, {})
	eq(#w2.seek_commands, 1, "new gesture works after focus recovery")
	shutdown(w2)
end)

run_test("G4: slider capture continues outside rectangle and releases cleanly", function()
	local w = boot_ready()
	w.elements.controls.base_visible = 1
	w.elements.volume.base_visible = 1
	w:render()
	local initial_up = #w.cursor.handlers.primary_up
	w:touch(10, { { id = 1, x = 700, y = 600 } }) -- speed slider
	eq(w.speed_pressed, true, "speed slider captured")
	w:touch(50, { { id = 1, x = 200, y = 300 } }) -- far outside original rect
	eq(w.speed_pressed, true, "speed slider stays captured outside rect")
	ok(w.speed_pressed_value ~= nil, "slider received move outside rect")
	w:touch(80, {})
	eq(w.speed_pressed, false, "slider released on up")
	eq(#w.seek_commands, 0, "slider gesture is not a video swipe")
	eq(#w.cursor.handlers.primary_up, initial_up, "slider once callback removed")
	w:touch(120, { { id = 2, x = 974, y = 400 } }) -- volume slider
	eq(w.slider_pressed, true, "volume slider captured")
	w:touch(150, { { id = 2, x = 300, y = 100 } })
	eq(w.slider_pressed, true, "volume slider captured outside rect")
	w:touch(180, {})
	eq(w.slider_pressed, false, "volume slider released")
	eq(#w.seek_commands, 0, "volume slider did not trigger video swipe")
	shutdown(w)
end)

run_test("G5: menu open, tap item, scroll drag without accidental activation, outside tap", function()
	local w = boot_ready()
	show_controls(w, 10) -- advance to ~350ms; controls visible
	local t = 400
	w.button_opens_menu = true
	w:touch(t, { { id = 1, x = 926, y = 600 } })
	w:touch(t + 30, {})
	w:advance(t + 80)
	ok(w.fake_menu ~= nil, "menu button opened menu after click tick")
	eq(w.button_clicks, 1, "menu button clicked once")
	eq(#w.seek_commands, 0, "opening menu did not trigger video gesture")
	w:advance(t + 4080)
	ok(w.elements.controls:get_visibility() > 0, "autohide paused while menu is open")
	-- Tap outside the menu (even over the visible controls bar) closes it only.
	local outside_t = t + 4100
	w:touch(outside_t, { { id = 2, x = 926, y = 600 } })
	w:touch(outside_t + 30, {})
	ok(w.fake_menu == nil, "tap outside menu closes it")
	eq(w.button_clicks, 1, "outside tap does not activate the control behind the menu")
	eq(#w.seek_commands, 0, "outside tap does not start a video gesture")
	eq(w.elements.controls:get_visibility() > 0, true, "controls remain visible after menu close")
	-- Open a keep-open menu directly and tap item 3.
	local menu_t = w.now * 1000 + 100
	w:open_menu({ items = 20, keep_open = true, type = "playlist" })
	ok(w.fake_menu ~= nil, "menu open")
	local down_t = menu_t + 50
	w:touch(down_t, { { id = 3, x = 400, y = 240 } })
	w:touch(down_t + 30, {})
	eq(#w.menu_activated, 1, "tap activates one menu item")
	eq(w.menu_activated[1], 3, "activated the item under the finger")
	ok(w.fake_menu ~= nil, "keep_open menu stays open")
	eq(#w.seek_commands, 0, "menu tap does not trigger video seek")
	-- Scroll drag: press, move up >10, lift; must not activate any item.
	local drag_t = down_t + 100
	w:touch(drag_t, { { id = 4, x = 400, y = 300 } })
	w:touch(drag_t + 40, { { id = 4, x = 400, y = 220 } })
	w:touch(drag_t + 80, {})
	eq(#w.menu_activated, 1, "scroll drag release does not activate item")
	ok(#w.menu_scrolled > 0, "menu scrolled during drag")
	eq(w.fake_menu.is_dragging, false, "menu drag state cleared on lift")
	eq(w.fake_menu.drag_last_y, nil, "menu drag_last_y cleared on lift")
	ok(w.fake_menu.current.scroll_y > 0, "scroll position retained")
	eq(w.timeline_pressed, false, "menu scroll did not press timeline")
	eq(#w.seek_commands, 0, "menu scroll did not trigger video seek")
	-- Close menu and confirm autohide resumes.
	w:advance(drag_t + 200)
	local close_t = w.now * 1000 + 50
	w.fake_menu.keep_open = false
	-- Tap an item to close
	w:touch(close_t, { { id = 5, x = 400, y = 240 } })
	w:touch(close_t + 30, {})
	ok(w.fake_menu == nil, "menu closed after item activation")
	eq(#w.menu_activated, 2, "second menu item activation")
	ok(w.elements.controls:get_visibility() > 0, "controls still visible right after menu closes")
	w:advance(close_t + 3200)
	eq(w.elements.controls:get_visibility(), 0, "autohide resumes after menu closes")
	shutdown(w)
end)

run_test("G6: autohide timer pauses while finger held/dragging and restarts on lift", function()
	local w = boot_ready()
	show_controls(w, 10) -- visible at ~350ms
	ok(w.elements.controls:get_visibility() > 0, "controls visible")
	local t = 500
	w:touch(t, { { id = 1, x = 500, y = 300 } }) -- hold finger on video
	w:advance(t + 4000)
	ok(w.elements.controls:get_visibility() > 0, "controls do not hide while finger is down")
	w:touch(t + 4050, {})
	w:advance(t + 7040)
	ok(w.elements.controls:get_visibility() > 0, "controls still visible before 3s after lift")
	w:advance(t + 7060)
	eq(w.elements.controls:get_visibility(), 0, "controls hide 3s after lift")
	shutdown(w)
end)
-- ---------------------------------------------------------------------------
-- Group H: mouse takeover rules and real input preservation
-- ---------------------------------------------------------------------------
run_test("H: staying in touch after lift, micro jitter, hover-only and true movement", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(50, {})
	w:advance(10000) -- single tap fires at 330, autohide at ~3.3s, no mode switch
	eq(w.state.scale, 1.4, "touch mode persists after 10s with no mouse input")
	eq(active_forced(w, "playkit-touch-mouse") > 0, true, "touch-mode mouse watchers active")
	-- Micro jitter (<6px net) does not switch.
	w:mouse_pos(10100, { x = 14, y = 12, hover = true })
	w:mouse_pos(10150, { x = 13, y = 11, hover = true })
	eq(w.state.scale, 1.4, "micro jitter stays in touch mode")
	eq(w.stock_mouse_moves, 0, "jitter not forwarded to stock cursor")
	-- True move >6px switches and the same event reaches uosc's cursor once.
	w:mouse_pos(10200, { x = 17, y = 10, hover = true })
	eq(w.state.scale, 1, "true movement restores mouse scale")
	ok(w.stock_mouse_moves > 0, "first real move is not swallowed")
	eq(active_forced(w, "playkit-touch-mouse"), 0, "mouse watchers removed on takeover")
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 1, x = 500, y = 300 } })
	w2:touch(50, {})
	w2:mouse_pos(500, { x = 10, y = 10, hover = false })
	w2:mouse_pos(550, { x = 10, y = 10, hover = true })
	w2:mouse_pos(600, { x = 10, y = 10, hover = false })
	eq(w2.state.scale, 1.4, "hover-only changes never take over")
	eq(w2.stock_mouse_moves, 0, "hover-only changes do not move cursor")
	shutdown(w2)
end)

run_test("H2: suspicious same-position echo after lift is filtered, true move works", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(40, {})
	w:mouse_pos(100, { x = 400, y = 300, hover = true }) -- echo within 120ms
	eq(w.state.scale, 1.4, "same-position echo within 120ms ignored")
	eq(w.stock_mouse_moves, 0, "echo did not reach stock cursor")
	w:mouse_pos(150, { x = 402, y = 302, hover = true })
	eq(w.state.scale, 1.4, "echo tolerance stays ignored")
	w:mouse_pos(300, { x = 420, y = 302, hover = true })
	eq(w.state.scale, 1, "after echo window movement switches")
	ok(w.stock_mouse_moves > 0, "subsequent real move forwarded once")
	shutdown(w)
end)

run_test("H3: real right click within echo window takes over immediately and dispatches once", function()
	local w = boot_ready()
	w.right_click_events = 0
	w.input_bindings["MBTN_RIGHT"] = function(kind)
		w.right_click_events = w.right_click_events + 1
		w:open_menu({ items = 6 })
	end
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(40, {})
	w:trigger_forced(80, "MBTN_RIGHT", { event = "down", scale = 1 })
	eq(w.right_click_events, 1, "right click dispatched once")
	eq(#w.replayed_events, 1, "original event replayed once")
	eq(w.replayed_events[1].chord, "MBTN_RIGHT", "right-click chord preserved")
	eq(w.state.scale, 1, "right click restores mouse layout")
	ok(w.fake_menu ~= nil, "right click opened the uosc menu")
	eq(active_forced(w, "playkit-touch-mouse"), 0, "forced watchers removed after takeover")
	shutdown(w)
end)

run_test("H4: wheel and modified chords preserve modifiers/amplitude and dispatch once", function()
	local w = boot_ready()
	w.wheel_events = {}
	w.input_bindings["WHEEL_UP"] = function(kind, scale)
		w.wheel_events[#w.wheel_events + 1] = { kind = kind, scale = scale }
	end
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(40, {})
	w:trigger_forced(70, "WHEEL_UP", { event = "press", scale = 2 })
	eq(#w.wheel_events, 1, "wheel replay dispatched once")
	eq(w.wheel_events[1].scale, 2, "wheel amplitude preserved")
	eq(w.state.scale, 1, "wheel takes over")
	eq(w.replayed_events[1].event, "keypress", "wheel replays keypress")
	shutdown(w)

	local w2 = boot_ready()
	w2.mod_events = 0
	w2.input_bindings["Ctrl+MBTN_RIGHT"] = function(kind)
		w2.mod_events = w2.mod_events + 1
	end
	w2:touch(10, { { id = 2, x = 500, y = 300 } })
	w2:touch(40, {})
	w2:trigger_forced(70, "Ctrl+MBTN_RIGHT", { event = "down", scale = 1 })
	eq(w2.mod_events, 1, "Ctrl+right click dispatched once")
	eq(w2.replayed_events[1].chord, "Ctrl+MBTN_RIGHT", "modifier chord preserved")
	eq(w2.state.scale, 1, "modified right click restores mouse layout")
	shutdown(w2)
end)

run_test("H5: active mouse drag blocks touch start; touch in progress ignores mouse-pos", function()
	local w = boot_ready()
	w:cursor_mouse_event(10, "primary_down", { id = "primary_down", key = "primary_down" })
	w:touch(20, { { id = 1, x = 400, y = 300 } })
	eq(w.state.scale, 1, "touch does not enter while mouse button is held")
	eq(active_forced(w, "playkit-touch-mouse"), 0, "no touch watchers while mouse drag")
	w:touch(40, { { id = 1, x = 600, y = 300 } })
	eq(w.state.scale, 1, "touch move during mouse drag ignored")
	w:touch(60, {})
	w:cursor_mouse_event(80, "primary_up", { id = "primary_up", key = "primary_up" })
	w:touch(120, { { id = 2, x = 400, y = 300 } })
	w:touch(170, {})
	eq(w.state.scale, 1.4, "fresh touch after mouse up enters touch")
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 2, x = 400, y = 300 } })
	w2:touch(60, { { id = 2, x = 600, y = 300 } })
	eq(last_prop(w2, "pause"), true, "horizontal temp pause active")
	w2:mouse_pos(70, { x = 900, y = 300, hover = true })
	eq(w2.state.scale, 1.4, "mouse-pos ignored during active touch")
	eq(w2.stock_mouse_moves, 0, "ignored mouse-pos not forwarded")
	w2:touch(100, {})
	eq(#w2.seek_commands, 1, "touch gesture still commits after ignored mouse movement")
	eq(w2.state.scale, 1.4, "still touch after committing")
	w2:mouse_pos(150, { x = 950, y = 300, hover = true })
	eq(w2.state.scale, 1, "subsequent intentional movement switches to mouse")
	shutdown(w2)
end)

run_test("H6: explicit mouse button cancels uncommitted swipe and old ids stay blocked", function()
	local w = boot_ready()
	w.right_click_events = 0
	w.input_bindings["MBTN_RIGHT"] = function() w.right_click_events = w.right_click_events + 1 end
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(60, { { id = 1, x = 600, y = 300 } })
	eq(last_prop(w, "pause"), true, "swipe paused video")
	local clear_before = 0
	for _, entry in ipairs(w.thumb_commands) do if entry.action == "clear" then clear_before = clear_before + 1 end end
	w:trigger_forced(80, "MBTN_RIGHT", { event = "down", scale = 1 })
	eq(#w.seek_commands, 0, "mouse takeover cancels uncommitted seek")
	eq(last_prop(w, "pause"), false, "mouse takeover restores temporary pause")
	eq(w.right_click_events, 1, "right click dispatched once")
	eq(w.state.scale, 1, "mouse layout restored")
	ok(latest_overlay(w) == nil, "preview HUD hidden on mouse takeover")
	local clear_after = 0
	for _, entry in ipairs(w.thumb_commands) do if entry.action == "clear" then clear_after = clear_after + 1 end end
	ok(clear_after > clear_before, "thumbfast clear sent on mouse takeover")
	w:touch(110, { { id = 1, x = 650, y = 300 } })
	w:touch(130, {})
	eq(w.state.scale, 1, "old touch id remains quarantined")
	eq(#w.seek_commands, 0, "quarantined finger never commits")
	w:touch(200, { { id = 2, x = 400, y = 300 } })
	w:touch(260, { { id = 2, x = 662, y = 300 } })
	w:touch(290, {})
	eq(w.state.scale, 1.4, "new touch enters touch mode after all old ids lift")
	eq(#w.seek_commands, 1, "new touch swipe commits normally")
	shutdown(w)
end)

run_test("H7: first mouse click on visible control uses visible touch layout then reflows", function()
	local w = boot_ready()
	show_controls(w, 10)
	ok(w.elements.controls:get_visibility() > 0, "touch controls shown")
	eq(w.state.scale, 1.4, "touch layout active")
	w.props["mouse-pos"] = { x = 926, y = 600, hover = true }
	w:cursor_mouse_event(500, "primary_down", { id = "primary_down", key = "primary_down" })
	eq(w.button_clicks, 0, "button click waits for matching up")
	eq(w.state.scale, 1.4, "visible touch layout kept until button up")
	w:cursor_mouse_event(530, "primary_up", { id = "primary_up", key = "primary_up" })
	eq(w.button_clicks, 1, "mouse click hit control under visible touch layout")
	eq(w.state.scale, 1, "mouse layout restored after first mouse click")
	eq(w.elements.controls:get_visibility(), 0, "touch-only visibility cleared after takeover")
	shutdown(w)
end)

run_test("H8: mouse mode has no adapter overrides and forwards original bindings", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(40, {})
	w:mouse_pos(400, { x = 30, y = 10, hover = true })
	eq(w.state.scale, 1, "back in mouse mode")
	eq(active_forced(w, "playkit-touch-mouse"), 0, "no adapter mouse overrides remain")
	eq(active_forced(w, "playkit-touch-cancel"), 0, "no adapter ESC override remains")
	w.clicks = 0
	w.input_bindings["MBTN_LEFT"] = function(kind) w.clicks = w.clicks + 1 end
	w:cursor_mouse_event(450, "primary_down", { id = "primary_down", key = "primary_down" })
	w:cursor_mouse_event(470, "primary_up", { id = "primary_up", key = "primary_up" })
	ok(w.clicks >= 1 and #w.mouse_forwarded >= 1, "mouse event forwarded in mouse mode")
	-- No adapter key bindings intercept double-click fullscreen / wheel / Alt drag.
	eq(active_forced(w, ""), 0, "no forced bindings at all in mouse mode")
	shutdown(w)
end)

-- ---------------------------------------------------------------------------
-- Group I: focus loss, minimize, layout, media change, disable, script error
-- ---------------------------------------------------------------------------
run_test("I: focus loss cancels, restores pause, quarantines old ids", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(60, { { id = 1, x = 600, y = 300 } })
	eq(last_prop(w, "pause"), true, "swipe active")
	w:external_property(80, "focused", false)
	eq(#w.seek_commands, 0, "focus loss zero commit")
	eq(last_prop(w, "pause"), false, "focus loss restores temporary pause")
	ok(latest_overlay(w) == nil, "preview hidden on focus loss")
	eq(active_forced(w, "playkit-touch-cancel"), 0, "ESC cancel binding removed")
	-- Empty snapshot during unfocus is ignored by the hook, old id stays ignored.
	w:touch(90, {})
	w:external_property(100, "focused", true)
	w:touch(110, { { id = 1, x = 650, y = 300 } })
	w:touch(130, {})
	eq(#w.seek_commands, 0, "old id cannot commit after focus regain")
	eq(count_prop(w, "pause"), 2, "only one pause/restore pair")
	w:touch(200, { { id = 2, x = 400, y = 300 } })
	w:touch(260, { { id = 2, x = 662, y = 300 } })
	w:touch(290, {})
	eq(#w.seek_commands, 1, "fresh gesture after focus regain works")
	shutdown(w)
end)

run_test("I2: minimize and fullscreen/OSD changes cancel; layout change does not take over mouse", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(60, { { id = 1, x = 600, y = 300 } })
	w:external_property(80, "window-minimized", true)
	eq(#w.seek_commands, 0, "minimize zero commit")
	eq(last_prop(w, "pause"), false, "minimize restores pause")
	ok(latest_overlay(w) == nil, "minimize hides preview")
	w:touch(100, {})
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 1, x = 400, y = 300 } })
	w2:touch(60, { { id = 1, x = 600, y = 300 } })
	w2:external_property(80, "fullscreen", true)
	eq(#w2.seek_commands, 0, "fullscreen switch zero commit")
	eq(last_prop(w2, "pause"), false, "fullscreen switch restores pause")
	ok(latest_overlay(w2) == nil, "fullscreen switch hides preview")
	-- OSD size change resets mouse anchor and suppresses suspicious jump.
	w2.display.width, w2.display.height = 800, 600
	w2.display.bx, w2.display.by = 800, 600
	w2:external_property(90, "osd-dimensions", { w = 800, h = 600 })
	w2:touch(110, {})
	w2:mouse_pos(150, { x = 500, y = 300, hover = true }) -- within suppress window
	eq(w2.state.scale, 1.4, "layout change mouse callback does not switch mode")
	eq(w2.stock_mouse_moves, 0, "suppressed layout callback not forwarded")
	w2:mouse_pos(320, { x = 520, y = 300, hover = true })
	eq(w2.state.scale, 1, "real move after suppress window switches")
	shutdown(w2)
end)

run_test("I3: media change cancels and clears old pending taps/callbacks; new file works", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 500, y = 300 } })
	w:touch(40, {})
	-- Pending single tap from the old file is cleared by start-file.
	w:fire_event(100, "start-file", {})
	w:advance(600)
	eq(w.elements.controls:get_visibility(), 0, "old pending single tap never fires on new file")
	w.props["time-pos"] = 5
	w.props.duration = 100
	w:touch(200, { { id = 2, x = 400, y = 300 } })
	w:touch(260, { { id = 2, x = 662, y = 300 } })
	w:touch(290, {})
	eq(#w.seek_commands, 1, "new file swipe commits once")
	near(tonumber(w.seek_commands[1].target), 12.5, "new file duration/time baseline used", 0.01)
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 1, x = 400, y = 300 } })
	w2:touch(60, { { id = 1, x = 600, y = 300 } })
	eq(last_prop(w2, "pause"), true, "active swipe paused")
	w2:fire_event(80, "end-file", { reason = "quit" })
	eq(#w2.seek_commands, 0, "end-file zero commit")
	eq(last_prop(w2, "pause"), false, "end-file restores pause")
	ok(latest_overlay(w2) == nil, "end-file hides preview")
	local clear_seen = false
	for _, entry in ipairs(w2.thumb_commands) do
		if entry.action == "clear" then clear_seen = true end
	end
	ok(clear_seen, "end-file clears thumbfast preview")
	w2:touch(120, {})
	shutdown(w2)
end)

run_test("I4: runtime disable restores original options and enable reattaches cleanly", function()
	local w = boot_ready()
	local pause_observers = active_observers(w, "pause")
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(60, { { id = 1, x = 600, y = 300 } })
	eq(last_prop(w, "pause"), true, "swipe active")
	local t0 = w.now * 1000
	w:send_uosc_message("playkit-touch-disable")
	eq(w.props["native-touch"], false, "disable restores native-touch original")
	eq(w.props["input-touch-emulate-mouse"], true, "disable restores emulate-mouse original")
	eq(rawget(_G, "playkit_touch_hooks"), nil, "hooks cleared on disable")
	eq(rawget(_G, "playkit_touch_runtime"), nil, "runtime layout cleared")
	eq(w.props.pause, false, "disable restores temporary pause")
	eq(#w.seek_commands, 0, "disable zero commit")
	eq(active_forced(w, "playkit-touch-mouse"), 0, "no mouse watchers left")
	eq(active_forced(w, "playkit-touch-cancel"), 0, "no ESC watcher left")
	eq(latest_overlay(w), nil, "HUD overlay removed")
	eq(active_observers(w, "pause"), 0, "observers unregistered on disable")
	w:advance(t0 + 2000)
	eq(active_timers(w), 0, "all adapter/hud timers released")
	-- Disabled path returns to uosc's stock touch cursor path.
	w:touch(t0 + 2100, { { id = 1, x = 500, y = 300 } })
	eq(w.stock_touch_moves, 1, "stock cursor touch handler resumes")
	w:touch(t0 + 2150, {})
	-- Re-enable through the single runtime message.
	w:send_uosc_message("playkit-touch-enable")
	eq(w.props["native-touch"], true, "re-enable native touch")
	eq(w.props["input-touch-emulate-mouse"], false, "re-enable emulate off")
	ok(rawget(_G, "playkit_touch_hooks") ~= nil, "hooks installed again")
	eq(active_observers(w, "pause"), pause_observers, "observer count not duplicated")
	w:touch(t0 + 2300, { { id = 2, x = 400, y = 300 } })
	w:touch(t0 + 2360, { { id = 2, x = 662, y = 300 } })
	w:touch(t0 + 2390, {})
	eq(#w.seek_commands, 1, "re-enabled swipe works")
	shutdown(w)
end)

run_test("I5: nested cancel is idempotent and does not double-restore", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(60, { { id = 1, x = 600, y = 300 } })
	w:external_property(80, "focused", false)
	w:external_property(90, "focused", false)
	w:external_property(100, "fullscreen", true)
	eq(count_prop(w, "pause"), 2, "only one pause write and one restore write")
	eq(#w.seek_commands, 0, "nested cancel zero seek")
	eq(latest_overlay(w), nil, "no residual overlay after nested cancel")
	w:touch(120, {})
	w:advance(300)
	eq(#w.seek_commands, 0, "no delayed commit")
	shutdown(w)
end)

run_test("I6: Lua exception fails safe, restores options/temp props and releases resources", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w.fail_command = function(args)
		return args[1] == "script-message-to" and args[2] == "thumbfast" and args[3] == "thumb"
	end
	w:touch(60, { { id = 1, x = 600, y = 300 } })
	eq(#w.seek_commands, 0, "exception cancels uncommitted seek")
	eq(w.props.pause, false, "exception restores temporary pause")
	eq(w.props["native-touch"], false, "exception restores native-touch")
	eq(w.props["input-touch-emulate-mouse"], true, "exception restores emulate-mouse")
	eq(rawget(_G, "playkit_touch_hooks"), nil, "hooks cleared after fail-safe")
	eq(active_forced(w, "playkit-touch-mouse"), 0, "forced mouse bindings removed")
	eq(latest_overlay(w), nil, "HUD overlay removed after fail-safe")
	ok(#w.logs.error > 0, "Lua error logged")
	w.fail_command = nil
	w:advance(1000)
	eq(#w.seek_commands, 0, "no delayed seek after exception")
	ok(active_timers(w) == 0, "no timers left after fail-safe")
	w:touch(1100, { { id = 2, x = 500, y = 300 } })
	eq(w.stock_touch_moves, 1, "original touch path active after fail-safe")
	shutdown(w)
end)

-- ---------------------------------------------------------------------------
-- Group J: HUD / thumbfast throttling, unavailable thumbnails, cleanup
-- ---------------------------------------------------------------------------
run_test("J: preview disabled option skips HUD/thumbnail but still seeks", function()
	local w = boot_ready({ preview = "no" })
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(70, { { id = 1, x = 662, y = 303 } })
	w:touch(110, {})
	eq(#w.seek_commands, 1, "seek still commits with preview=no")
	near(tonumber(w.seek_commands[1].target), 645, "target correct", 0.01)
	eq(#w.thumb_commands, 0, "no thumbnail requests when preview=no")
	eq(latest_overlay(w), nil, "no preview overlay when preview=no")
	shutdown(w)
end)

run_test("J2: thumbfast disabled or no room shows text feedback, clears image, no thumb", function()
	local w = boot_ready()
	w.thumbnail.width, w.thumbnail.height, w.thumbnail.disabled = 0, 0, true
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(70, { { id = 1, x = 662, y = 303 } })
	local overlay = latest_overlay(w)
	ok(overlay ~= nil, "time text overlay still visible")
	contains_text(overlay and overlay.data, "00:10:45 / 00:30:00", "time preview readable without thumbnail")
	local thumbs, clears = 0, 0
	for _, entry in ipairs(w.thumb_commands) do
		if entry.action == "thumb" then thumbs = thumbs + 1 end
		if entry.action == "clear" then clears = clears + 1 end
	end
	eq(thumbs, 0, "no thumb request when provider disabled")
	ok(clears >= 1, "stale thumbnail cleared once feedback starts")
	w:touch(110, { { id = 1, x = 550, y = 303 } })
	contains_text((latest_overlay(w) or {}).data, "00:10:", "text target updates while moving")
	w:touch(140, {})
	eq(latest_overlay(w), nil, "overlay hidden on release")
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 1, x = 400, y = 100 } })
	w2:touch(70, { { id = 1, x = 662, y = 100 } })
	contains_text((latest_overlay(w2) or {}).data, "00:10:45 / 00:30:00", "text visible when finger near top")
	local thumb2 = 0
	for _, entry in ipairs(w2.thumb_commands) do
		if entry.action == "thumb" then thumb2 = thumb2 + 1 end
	end
	eq(thumb2, 0, "thumbnail hidden when not enough room above finger")
	w2:touch(100, {})
	shutdown(w2)

	local w3 = boot_ready()
	w3.display.width, w3.display.height = 200, 150
	w3.display.bx, w3.display.by = 200, 150
	w3.props["osd-width"], w3.props["osd-height"] = 200, 150
	w3:touch(10, { { id = 1, x = 80, y = 70 } })
	w3:touch(70, { { id = 1, x = 180, y = 72 } })
	local overlay3 = latest_overlay(w3)
	ok(overlay3 ~= nil, "small window still shows time overlay")
	contains_text(overlay3 and overlay3.data, " / 00:30:00", "small window target readable")
	local thumb3 = 0
	for _, entry in ipairs(w3.thumb_commands) do
		if entry.action == "thumb" then thumb3 = thumb3 + 1 end
	end
	eq(thumb3, 0, "small window hides picture first")
	w3:touch(100, {})
	eq(#w3.seek_commands, 1, "small window still seeks")
	shutdown(w3)
end)

run_test("J3: same-bucket continuous movement keeps thumb requests below 75ms, stops polling", function()
	local w = boot_ready()
	w.thumbnail.width, w.thumbnail.height, w.thumbnail.disabled = 270, 152, false
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(50, { { id = 1, x = 413, y = 300 } }) -- lock horizontal, target ~600.18
	for index = 0, 13 do
		local t = 60 + index * 10
		w:touch(t, { { id = 1, x = 415 + index * 0.2, y = 300 } })
	end
	w:advance(300) -- settle the final coalesced 25Hz thumbnail flush
	local thumb_times, bucket_values = {}, {}
	for _, entry in ipairs(w.thumb_commands) do
		if entry.action == "thumb" then
			thumb_times[#thumb_times + 1] = entry.time
			bucket_values[#bucket_values + 1] = tonumber(entry.args[4])
		end
	end
	ok(#thumb_times >= 3, "same-bucket movement sends multiple thumbnail requests")
	for index = 2, #thumb_times do
		local gap = thumb_times[index] - thumb_times[index - 1]
		ok(gap <= 0.075 + 1e-9, "thumbnail request gap stays under 75ms clear_after_motion: " .. gap)
	end
	for _, value in ipairs(bucket_values) do
		eq(math.floor((value or -1) / 2) * 2, 600, "requests stay in the same 2s bucket")
	end
	local count_after_move = #w.thumb_commands
	w:touch(350, { { id = 1, x = 417.6, y = 300 } }) -- duplicate last coordinates (no motion)
	w:advance(1000)
	eq(#w.thumb_commands, count_after_move, "stationary finger does not poll thumbfast")
	contains_text((latest_overlay(w) or {}).data, "00:10:", "text remains visible while stationary")
	w:touch(1100, {})
	eq(latest_overlay(w), nil, "stationary preview hides on lift")
	local count_after_lift = #w.thumb_commands
	local last_action = w.thumb_commands[count_after_lift].action
	eq(last_action, "clear", "lift sends final thumbfast clear")
	w:advance(2000)
	eq(#w.thumb_commands, count_after_lift, "no late thumb request or clear after lift")
	shutdown(w)
end)

run_test("J4: HUD uses independent overlay, not OSD messages, and keeps z order", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(70, { { id = 1, x = 662, y = 303 } })
	local overlay = latest_overlay(w)
	ok(overlay ~= nil, "overlay active")
	eq(overlay.z, 2500, "HUD overlay z=2500 above uosc overlay 2000")
	eq(overlay.res_x, 1012, "overlay uses OSD width")
	eq(overlay.res_y, 720, "overlay uses OSD height")
	eq(#(w.osd_messages or {}), 0, "no global OSD messages used")
	contains_text(overlay.data, ">>", "direction indicator present")
	contains_text(overlay.data, "00:10:45 / 00:30:00", "target and total time")
	contains_text(overlay.data, "+00:45", "signed delta")
	w:touch(100, {})
	shutdown(w)
end)

run_test("J5: hide sends clear before a new preview owner and late timers cannot revive", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(70, { { id = 1, x = 662, y = 300 } })
	w:touch(90, {})
	local clear_index = 0
	for index, entry in ipairs(w.thumb_commands) do
		if entry.action == "clear" then clear_index = index end
	end
	ok(clear_index > 0, "first preview cleared on lift")
	-- A new gesture immediately starts its own preview; its thumb request must
	-- come after the previous clear (ordered ownership).
	w:touch(120, { { id = 2, x = 400, y = 300 } })
	w:touch(180, { { id = 2, x = 662, y = 300 } })
	local new_thumb_index = 0
	for index = clear_index + 1, #w.thumb_commands do
		if w.thumb_commands[index].action == "thumb" then new_thumb_index = index end
	end
	ok(new_thumb_index > clear_index, "new preview thumb request follows old clear")
	w:touch(200, {})
	local final_clear_count, final_thumb_count = 0, 0
	for _, entry in ipairs(w.thumb_commands) do
		if entry.action == "clear" then final_clear_count = final_clear_count + 1 end
		if entry.action == "thumb" then final_thumb_count = final_thumb_count + 1 end
	end
	w:advance(1000)
	local later_clear, later_thumb = 0, 0
	for _, entry in ipairs(w.thumb_commands) do
		if entry.action == "clear" then later_clear = later_clear + 1 end
		if entry.action == "thumb" then later_thumb = later_thumb + 1 end
	end
	eq(later_clear, final_clear_count, "no late clear emitted by old timers")
	eq(later_thumb, final_thumb_count, "no late thumb emitted by old timers")
	eq(latest_overlay(w), nil, "no late overlay after lift")
	shutdown(w)
end)

-- ---------------------------------------------------------------------------
-- Group K: invalid media, live/partial, audio/image/idle, disabled/Linux,
-- option validation and initialization failure fallbacks
-- ---------------------------------------------------------------------------
run_test("K: unknown/zero duration and non-seekable media never seek or pause", function()
	for _, case in ipairs({
		{ duration = nil, seekable = true },
		{ duration = 0, seekable = true },
		{ duration = -5, seekable = true },
		{ duration = 1800, seekable = false },
	}) do
		local w = boot_ready()
		w.props.duration = case.duration
		w.props.seekable = case.seekable
		w:touch(10, { { id = 1, x = 400, y = 300 } })
		w:touch(70, { { id = 1, x = 700, y = 303 } })
		eq(#w.seek_commands, 0, "invalid media produces no seek")
		eq(count_prop(w, "pause"), 0, "invalid media never pauses")
		eq(count_prop(w, "brightness") + count_prop(w, "volume") + count_prop(w, "speed"), 0,
			"invalid horizontal swipe changes no other property")
		eq(#w.cycles, 0, "no pause cycle")
		local overlay = latest_overlay(w)
		contains_text(overlay and overlay.data, "当前媒体不可跳转", "light hint shown")
		w:touch(110, {})
		eq(#w.seek_commands, 0, "release does nothing")
		w:advance(2500)
		-- Second invalid swipe in the same media epoch does not repeat the hint.
		w:touch(3000, { { id = 2, x = 400, y = 300 } })
		w:touch(3060, { { id = 2, x = 700, y = 303 } })
		w:touch(3100, {})
		eq(latest_overlay(w), nil, "hint is only shown once per media epoch")
		shutdown(w)
	end
end)

run_test("K2: partial seekable ranges clamp the target to the usable range", function()
	local w = boot_ready()
	w.props["partially-seekable"] = true
	w.props["demuxer-cache-state"] = { ["seekable-ranges"] = { { start = 100, ["end"] = 500 } } }
	w.props["time-pos"] = 200
	w.props.duration = 1800
	w:touch(10, { { id = 1, x = 900, y = 300 } })
	w:touch(60, { { id = 1, x = 0, y = 300 } }) -- raw target far below 100
	w:touch(90, {})
	near(tonumber(w.seek_commands[1].target), 100, "left target clamped to seekable start", 0.01)
	shutdown(w)

	local w2 = boot_ready()
	w2.props["partially-seekable"] = true
	w2.props["demuxer-cache-state"] = { ["seekable-ranges"] = { { start = 100, ["end"] = 500 } } }
	w2.props["time-pos"] = 450
	w2.props.duration = 1800
	w2:touch(10, { { id = 1, x = 400, y = 300 } })
	w2:touch(60, { { id = 1, x = 1000, y = 300 } })
	w2:touch(90, {})
	near(tonumber(w2.seek_commands[1].target), 500, "right target clamped to seekable end", 0.01)
	shutdown(w2)
end)

run_test("K2a: fully seekable video ignores cache limits in either direction", function()
	for _, case in ipairs({ { 662, 645 }, { 138, 555 } }) do
		local w = boot_ready()
		w.props["partially-seekable"] = false
		w.props["demuxer-cache-state"] = { ["seekable-ranges"] = { { start = 590, ["end"] = 615 } } }
		w:touch(10, { { id = 1, x = 400, y = 300 } })
		w:touch(60, { { id = 1, x = case[1], y = 300 } })
		w:touch(90, {})
		eq(#w.seek_commands, 1, "one seek on lift")
		near(w.seek_commands[1].target, case[2], "full duration used despite narrow cache")
		shutdown(w)
	end
end)

run_test("K2b: cached seeks use only the contiguous range around the playhead", function()
	local w = boot_ready()
	w.props["partially-seekable"] = true
	w.props["demuxer-cache-state"] = { ["seekable-ranges"] = {
		{ start = 690, ["end"] = 730 }, { start = 609, ["end"] = 615 },
		{ start = 550, ["end"] = 570 }, { start = 590, ["end"] = 610 },
		{ start = 615, ["end"] = 620 }, { start = 700, ["end"] = 100 },
	} }
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(60, { { id = 1, x = 662, y = 300 } })
	w:touch(90, {})
	near(w.seek_commands[1].target, 620, "merge overlaps and touching ranges, stop before gap")
	w:touch(200, { { id = 2, x = 400, y = 300 } })
	w:touch(260, { { id = 2, x = 138, y = 300 } })
	w:touch(290, {})
	near(w.seek_commands[2].target, 590, "do not jump across earlier gap")
	shutdown(w)
end)

run_test("K2c: missing or unrelated cache ranges never move the playhead", function()
	for _, ranges in ipairs({ {}, { { start = 700, ["end"] = 730 } }, { { start = 599 } } }) do
		local w = boot_ready()
		w.props["partially-seekable"] = true
		w.props["demuxer-cache-state"] = { ["seekable-ranges"] = ranges }
		w:touch(10, { { id = 1, x = 400, y = 300 } })
		w:touch(60, { { id = 1, x = 662, y = 300 } })
		w:touch(80, { { id = 1, x = 400, y = 300 } })
		w:touch(90, {})
		eq(#w.seek_commands, 0, "no jump on return to origin")
		eq(count_prop(w, "pause"), 0, "no temporary pause without a usable range")
		shutdown(w)
	end
end)

run_test("K2d: a stale preview is canceled at lift and temporary pause restored", function()
	for _, partial in ipairs({ false, true }) do
		local w = boot_ready()
		w.props["partially-seekable"] = partial
		w.props["demuxer-cache-state"] = { ["seekable-ranges"] = { { start = 590, ["end"] = 680 } } }
		w:touch(10, { { id = 1, x = 400, y = 300 } })
		w:touch(60, { { id = 1, x = 662, y = 300 } })
		eq(w.props.pause, true, "preview owns pause")
		if partial then
			w.props["demuxer-cache-state"] = { ["seekable-ranges"] = { { start = 590, ["end"] = 615 } } }
		else
			w.props.seekable = false
		end
		w:touch(90, {})
		eq(#w.seek_commands, 0, "discard preview when target becomes unavailable")
		eq(w.props.pause, false, "restore playback after cancellation")
		shutdown(w)
	end
end)

run_test("K2e: side taps reject invalid media without false seek feedback", function()
	for _, kind in ipairs({ "live", "unknown", "image", "idle", "audio", "lost-on-lift" }) do
		local w = boot_ready()
		if kind == "live" then w.props.seekable = false
		elseif kind == "unknown" then w.props.duration = 0
		elseif kind ~= "lost-on-lift" then w.state["is_" .. kind] = true end
		for _, x in ipairs({ 175, 825 }) do
			local start = x == 175 and 10 or 710
			if kind == "lost-on-lift" then w.props.seekable = true end
			tap(w, start, x, 300)
			w:touch(start + 100, { { id = 2, x = x, y = 300 } })
			if kind == "lost-on-lift" then w.props.seekable = false end
			w:touch(start + 140, {})
			eq(#w.seek_commands, 0, kind .. " side taps never seek")
			local overlay = latest_overlay(w)
			ok(not overlay or (not overlay.data:find("快进") and not overlay.data:find("快退")), kind .. " has no seek total")
		end
		eq(#w.cycles, 0, "side taps never toggle pause")
		shutdown(w)
	end
end)

run_test("K2f: partial double tap stops at a gap", function()
	local w = boot_ready()
	w.props["partially-seekable"] = true
	w.props["demuxer-cache-state"] = { ["seekable-ranges"] = {
		{ start = 590, ["end"] = 604 }, { start = 608, ["end"] = 640 },
	} }
	tap(w, 10, 825, 300)
	tap(w, 110, 825, 300)
	eq(#w.seek_commands, 1, "one cached seek")
	eq(w.seek_commands[1].flags, "absolute+exact", "use checked target")
	near(w.seek_commands[1].target, 604, "stop before gap")
	local overlay = latest_overlay(w)
	contains_text(overlay and overlay.data, "快进 +4s", "show the clamped increment")
	w.props["time-pos"] = 604
	tap(w, 210, 825, 300)
	eq(#w.seek_commands, 1, "no further forward seek at upper boundary")
	shutdown(w)
end)

run_test("K3: audio/image/idle media keep gestures safe and valid ones working", function()
	local w = boot_ready()
	w.state.is_video = false
	w.state.is_audio = true
	w.props["track-list"] = { { type = "audio" } }
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(60, { { id = 1, x = 700, y = 300 } })
	w:touch(90, {})
	eq(#w.seek_commands, 0, "audio-only horizontal swipe does not seek")
	eq(count_prop(w, "pause"), 0, "audio-only swipe does not pause")
	-- Right-side vertical volume is still useful for audio.
	w:touch(200, { { id = 2, x = 800, y = 400 } })
	w:touch(250, { { id = 2, x = 800, y = 328 } })
	near(w.props.volume, 60, "audio volume gesture works", 0.01)
	w:touch(280, {})
	-- Left-side brightness is invalid without video.
	w:touch(400, { { id = 3, x = 200, y = 400 } })
	w:touch(450, { { id = 3, x = 200, y = 328 } })
	eq(count_prop(w, "brightness"), 0, "audio-only brightness gesture ignored")
	w:touch(470, {})
	-- Long press does not apply speed without video.
	w:touch(600, { { id = 4, x = 500, y = 300 } })
	w:touch(1060, { { id = 4, x = 500, y = 300 } })
	eq(count_prop(w, "speed"), 0, "audio long press does not apply speed")
	w:touch(1100, {})
	shutdown(w)

	local w2 = boot_ready()
	w2.state.is_video = true
	w2.state.is_image = true
	w2.props["track-list"] = { { type = "video", image = true, albumart = false } }
	w2:touch(10, { { id = 1, x = 400, y = 300 } })
	w2:touch(60, { { id = 1, x = 700, y = 300 } })
	w2:touch(90, {})
	eq(#w2.seek_commands, 0, "image horizontal swipe does not seek")
	w2:touch(150, { { id = 2, x = 500, y = 300 } })
	w2:touch(600, { { id = 2, x = 500, y = 300 } })
	eq(count_prop(w2, "speed"), 0, "image long press does not apply speed")
	w2:touch(650, {})
	w2:touch(750, { { id = 3, x = 450, y = 300 }, { id = 4, x = 550, y = 300 } })
	w2:touch(800, { { id = 3, x = 400, y = 300 }, { id = 4, x = 600, y = 300 } })
	eq(count_prop(w2, "video-zoom") + count_prop(w2, "video-pan-x"), 0, "image pinch does not zoom")
	w2:touch(850, {})
	shutdown(w2)

	local w3 = boot_ready()
	w3.state.is_idle = true
	w3.props["idle-active"] = true
	w3.props.duration = nil
	w3:touch(10, { { id = 1, x = 400, y = 300 } })
	w3:touch(60, { { id = 1, x = 700, y = 300 } })
	w3:touch(90, {})
	w3:touch(150, { { id = 2, x = 200, y = 400 } })
	w3:touch(200, { { id = 2, x = 200, y = 328 } })
	w3:touch(230, {})
	w3:touch(300, { { id = 3, x = 800, y = 400 } })
	w3:touch(350, { { id = 3, x = 800, y = 328 } })
	w3:touch(380, {})
	w3:touch(450, { { id = 4, x = 450, y = 300 }, { id = 5, x = 550, y = 300 } })
	w3:touch(500, { { id = 4, x = 400, y = 300 }, { id = 5, x = 600, y = 300 } })
	w3:touch(550, {})
	eq(#w3.seek_commands + count_prop(w3, "pause") + count_prop(w3, "brightness")
		+ count_prop(w3, "volume") + count_prop(w3, "speed") + count_prop(w3, "video-zoom"), 0,
		"idle gestures change no player state")
	eq(#w3.logs.error, 0, "idle gestures log no errors")
	shutdown(w3)
end)

run_test("K4: no touch hardware startup and disabled configuration keep original path", function()
	local w = boot_ready()
	w:advance(1500)
	w:mouse_pos(1600, { x = 100, y = 100, hover = true })
	eq(w.state.scale, 1, "mouse-only use stays at base scale")
	ok(w.stock_mouse_moves > 0, "ordinary mouse cursor works")
	eq(active_forced(w, ""), 0, "no forced bindings in mouse mode")
	eq(latest_overlay(w), nil, "no HUD overlay without touch")
	eq(#w.thumb_commands, 0, "no thumbfast requests without touch")
	eq(#w.logs.error, 0, "no initialization errors")
	shutdown(w)

	local w2 = boot({ enabled = "no" })
	eq(w2.adapter_ok, true, "disabled attach does not throw")
	ok(rawget(_G, "playkit_touch_hooks") == nil, "disabled feature installs no hooks")
	ok(rawget(_G, "playkit_touch_runtime") == nil, "disabled feature installs no layout")
	eq(w2.props["native-touch"], false, "disabled leaves native-touch untouched")
	eq(w2.props["input-touch-emulate-mouse"], true, "disabled leaves emulate option untouched")
	eq(#w2.prop_writes, 0, "disabled writes no property")
	w2:touch(10, { { id = 1, x = 500, y = 300 } })
	eq(w2.stock_touch_moves, 1, "disabled returns to stock touch cursor path")
	w2:touch(40, {})
	eq(latest_overlay(w2), nil, "disabled shows no HUD")
	ok(#w2.logs.info > 0, "disabled logs informational message once")
	shutdown(w2)

	-- Non-Windows guard: adapter does nothing on Linux even if loaded.
	local w3 = Harness.new_world(MODULE_DIR, {})
	w3.props.platform = "linux"
	local Adapter3 = dofile(MODULE_DIR .. "/adapter.lua")
	local ok3, res3 = pcall(Adapter3.attach)
	eq(ok3, true, "linux guard does not throw")
	eq(res3, true, "linux guard returns without error")
	ok(rawget(_G, "playkit_touch_hooks") == nil, "linux guard installs no hooks")
	eq(w3.props["native-touch"], false, "linux guard touches no input option")
	w3:cleanup()
end)

run_test("K5: invalid option values fall back to defaults with one warning", function()
	local w = boot({ touch_scale = 99, gesture_deadzone = "oops", hold_ms = 10,
		axis_ratio = 0.5, mouse_threshold = 0, seek_min_seconds = 500,
		seek_max_seconds = 100, debug = "maybe", enabled = "maybe" })
	eq(w.adapter_ok, true, "invalid option values do not throw")
	eq(w.adapter_result, true, "adapter attaches with defaults")
	eq(#w.logs.warn, 1, "invalid options emit exactly one aggregated warning")
	contains_text(w.logs.warn[1], "配置值无效", "warning explains fallback")
	contains_text(w.logs.warn[1], "touch_scale", "warning lists invalid key")
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	eq(w.layout_history[#w.layout_history], 1.4, "invalid touch_scale fell back to 1.4")
	shutdown(w)
end)

run_test("K6: option read/write/readback/missing-option failures fall back cleanly", function()
	local function expect_failure(name, prepare, warning_part, native_missing)
		local w = boot({}, prepare)
		eq(w.adapter_ok, true, name .. ": attach does not throw")
		eq(w.adapter_result, false, name .. ": attach reports failure")
		ok(rawget(_G, "playkit_touch_hooks") == nil, name .. ": no hooks installed")
		ok(rawget(_G, "playkit_touch_runtime") == nil, name .. ": no runtime table")
		if native_missing then
			eq(w.props["native-touch"], nil, name .. ": missing native-touch stays missing")
		else
			eq(w.props["native-touch"], false, name .. ": native-touch remains original")
		end
		eq(w.props["input-touch-emulate-mouse"], true, name .. ": emulate remains original")
		eq(#w.logs.warn, 1, name .. ": warns once")
		if warning_part then contains_text(w.logs.warn[1], warning_part, name .. ": useful warning") end
		eq(latest_overlay(w), nil, name .. ": no leftover overlay")
		eq(active_timers(w), 0, name .. ": no leftover timers")
		shutdown(w)
	end
	expect_failure("option read error", function(w) w.option_read_error = true end, "读取")
	expect_failure("emulate write failure", function(w)
		w.disabled_property["input-touch-emulate-mouse"] = true
	end, "input-touch-emulate-mouse")
	expect_failure("native write failure", function(w)
		w.disabled_property["native-touch"] = true
	end, "native-touch")
	expect_failure("readback mismatch", function(w)
		w.readback_override["native-touch"] = false
	end, "readback")
	expect_failure("missing option", function(w)
		w.props["native-touch"] = nil
		w.read_failure["native-touch"] = nil
	end, "缺少", true)
end)

run_test("K7: debug logging is sampled, useful and contains no paths/URLs/config dump", function()
	local w = boot_ready({ debug = "yes" })
	w.props.path = "C:/secret/library/movie.mkv"
	w.props["stream-url"] = "https://example.invalid/token=secret"
	w:touch(10, { { id = 7, x = 400, y = 300 } })
	w:touch(75, { { id = 7, x = 662, y = 303 } })
	w:touch(115, {})
	local joined = table.concat(w.logs.info, "\n")
	contains_text(joined, "[playkit_touch +", "relative time prefix")
	contains_text(joined, "mode mouse->touch", "mode transition logged")
	contains_text(joined, "seek commit", "seek commit logged")
	contains_text(joined, "summary", "summary logged")
	eq(joined:find("movie.mkv", 1, true), nil, "media path not logged")
	eq(joined:find("example.invalid", 1, true), nil, "URL not logged")
	eq(joined:find("token=secret", 1, true), nil, "token not logged")
	shutdown(w)

	local w2 = boot_ready()
	w2:touch(10, { { id = 1, x = 400, y = 300 } })
	w2:touch(70, { { id = 1, x = 600, y = 300 } })
	w2:touch(100, {})
	local quiet = table.concat(w2.logs.info, "\n")
	eq(quiet:find("[playkit_touch", 1, true), nil, "debug off emits no touch debug logs")
	shutdown(w2)
end)

-- ---------------------------------------------------------------------------
-- Group L: scaling stability, cancel stress, touch lock and ESC
-- ---------------------------------------------------------------------------
run_test("L: 100 touch/mouse switches keep scale, hitboxes and bindings stable", function()
	local w = boot_ready()
	w:render()
	local pause_observers = active_observers(w, "pause")
	local mouse_pos = 10
	for index = 1, 100 do
		local base_ms = (index - 1) * 100
		w:touch(base_ms + 10, { { id = (index % 5) + 1, x = 500, y = 300 } })
		near(w.state.scale, 1.4, "touch scale after switch " .. index, 1e-9)
		near(w.state.base_scale, 1, "base scale never multiplied", 1e-9)
		w:touch(base_ms + 20, {})
		mouse_pos = index % 2 == 1 and 100 or 10
		w:mouse_pos(base_ms + 30, { x = mouse_pos, y = 10, hover = true })
		near(w.state.scale, 1, "mouse scale after switch " .. index, 1e-9)
		near(w.state.base_scale, 1, "base scale restored", 1e-9)
	end
	w:advance(20000)
	eq(#w.seek_commands, 0, "switch stress produced no seeks")
	eq(#w.cycles, 0, "switch stress produced no pauses")
	ok(w.state.scale == 1, "final mouse scale exact")
	eq(active_observers(w, "pause"), pause_observers, "no duplicate property observers")
	eq(active_forced(w, "playkit-touch-mouse"), 0, "mouse watchers removed")
	eq(active_forced(w, "playkit-touch-cancel"), 0, "no ESC binding left")
	eq(active_timers(w), 0, "no hanging timers after stress")
	-- Hitboxes still agree with touch layout after the stress.
	w:touch(21000, { { id = 1, x = 500, y = 300 } })
	w:touch(21040, {})
	w:advance(21400)
	ok(w.elements.controls:get_visibility() > 0, "single tap shows controls after stress")
	eq(w.state.scale, 1.4, "touch scale after showing controls")
	w:touch(22000, { { id = 2, x = 926, y = 600 } })
	w:touch(22040, {})
	eq(w.button_clicks, 1, "hitbox still matches visible touch button after 100 switches")
	shutdown(w)
end)

run_test("L2: 100 gesture cancellations leave no seeks, temp pause, preview or timers", function()
	local w = boot_ready()
	local pause_observers = active_observers(w, "pause")
	for index = 1, 100 do
		local base_ms = (index - 1) * 120
		w:touch(base_ms + 10, { { id = 1, x = 400, y = 300 } })
		w:touch(base_ms + 55, { { id = 1, x = 600, y = 300 } })
		eq(last_prop(w, "pause"), true, "temp pause applied in cancel loop " .. index)
		w:trigger_forced(base_ms + 65, "ESC", { event = "press" })
		eq(last_prop(w, "pause"), false, "ESC cancel restores pause " .. index)
		w:touch(base_ms + 75, {})
	end
	eq(#w.seek_commands, 0, "all 100 cancels committed zero seeks")
	eq(count_prop(w, "pause"), 200, "exactly one pause+restore pair per cancel")
	eq(#w.cycles, 0, "cancels produced no pause cycles")
	eq(latest_overlay(w), nil, "no preview overlay remains")
	eq(active_observers(w, "pause"), pause_observers, "observer count stable")
	eq(active_forced(w, "playkit-touch-mouse") > 0, true, "still in touch mode with watchers")
	eq(active_forced(w, "playkit-touch-cancel"), 0, "ESC binding removed after cancel")
	local thumb_after = #w.thumb_commands
	w:advance(20000)
	eq(#w.thumb_commands, thumb_after, "no late thumbnail requests after cancels")
	eq(active_timers(w), 0, "no timers left after cancel stress")
	near(w.state.scale, 1.4, "touch mode and scale stable after cancels")
	shutdown(w)
end)

run_test("L3: visible lock button, locked touch only shows unlock, long press unlocks", function()
	local w = boot_ready()
	show_controls(w, 10)
	local overlay = latest_overlay(w)
	ok(overlay ~= nil, "lock button overlay visible with controls")
	contains_text(overlay and overlay.data, "lock_open", "unlocked lock button icon drawn")
	-- The harness starts at 1012x720. Check the rendered position and
	-- size, then exercise both center and edge hits through the adapter.
	contains_text(overlay.data, "\\pos(60,360)\\fs48", "large left-center lock icon")
	contains_text(overlay.data, "m 20 320 l 100 320 l 100 400", "80px lock background")
	-- Slide off the lock button cancels the tap.
	w:touch(500, { { id = 1, x = 60, y = 360 } })
	w:touch(530, { { id = 1, x = 200, y = 300 } })
	w:touch(560, {})
	eq(#w.seek_commands, 0, "lock button slide-off does not swipe video")
	contains_text((latest_overlay(w) or {}).data, "lock_open", "still unlocked after slide off")
	-- Tap the lock button.
	w:touch(700, { { id = 2, x = 98, y = 398 } })
	w:touch(740, {})
	local locked_overlay = latest_overlay(w)
	contains_text(locked_overlay and locked_overlay.data, "}lock", "locked icon shown")
	eq((locked_overlay and locked_overlay.data or ""):find("lock_open", 1, true), nil,
		"unlocked icon replaced by locked icon")
	eq(w.elements.controls:get_visibility(), 0, "touch lock hides controls")
	-- Light touch while locked only shows unlock prompt and no gesture.
	local before_pause = count_prop(w, "pause")
	w:touch(1000, { { id = 3, x = 400, y = 300 } })
	w:touch(1040, {})
	contains_text((latest_overlay(w) or {}).data, "触控已锁定", "tap shows locked/unlock hint")
	eq(#w.seek_commands, 0, "locked tap does not seek")
	eq(count_prop(w, "pause"), before_pause, "locked tap does not pause")
	w:touch(1200, { { id = 4, x = 400, y = 300 } })
	w:touch(1260, { { id = 4, x = 700, y = 300 } })
	w:touch(1300, {})
	eq(#w.seek_commands, 0, "locked horizontal slide is ignored")
	contains_text((latest_overlay(w) or {}).data, "长按解锁", "locked slide also reminds unlock")
	-- Long press anywhere unlocks, consumes the press and leaves controls hidden.
	w:advance(4200) -- clear lock hint
	w:touch(4300, { { id = 5, x = 500, y = 300 } })
	w:touch(4760, { { id = 5, x = 500, y = 300 } })
	w:touch(4800, {})
	eq(w.elements.controls:get_visibility(), 0, "unlock long press does not toggle controls")
	eq(#w.seek_commands, 0, "unlock does not seek")
	local after_unlock = latest_overlay(w)
	if after_unlock then
		eq(after_unlock.data:find("触控已锁定", 1, true), nil, "unlock hides locked hint")
		eq(after_unlock.data:find("lock_open", 1, true), nil, "lock button hidden while controls hidden")
	end
	-- A fresh single tap now shows controls normally (lock released).
	w:touch(5100, { { id = 6, x = 500, y = 300 } })
	w:touch(5140, {})
	w:advance(5500)
	ok(w.elements.controls:get_visibility() > 0, "controls can be shown again after unlock")
	shutdown(w)
end)

run_test("L3 camera: visible button captures once on tap or hold without touching playback", function()
	local w = boot_ready()
	show_controls(w, 10)
	contains_text((latest_overlay(w) or {}).data, "photo_camera", "camera above lock")
	tap(w, 500, 60, 268)
	eq(commands(w, "no-osd screenshot video"), 1, "tap takes one clean shot")
	contains_text((latest_overlay(w) or {}).data, "已截取原始画面", "camera tap confirmation")
	w:touch(800, { { id = 1, x = 60, y = 268 } })
	w:advance(1240)
	eq(commands(w, "no-osd screenshot subtitles"), 0, "wait for hold threshold")
	w:advance(1300)
	eq(commands(w, "no-osd screenshot subtitles"), 1, "hold captures with subtitles")
	contains_text((latest_overlay(w) or {}).data, "已截取带字幕画面", "camera hold confirmation")
	w:touch(1800, {})
	eq(commands(w, "no-osd screenshot video"), 1, "hold release does not also tap")
	eq(commands(w, "no-osd screenshot subtitles"), 1, "hold never repeats")
	eq(#w.cycles + #w.seek_commands + count_prop(w, "speed") + count_prop(w, "pause"), 0,
		"camera does not seek, pause or change speed")
	shutdown(w)
end)

run_test("L3 camera: slide-off, additional fingers, hidden controls, lock and focus loss", function()
	local w = boot_ready()
	local camera = { id = 1, x = 60, y = 268 }
	tap(w, 10, 60, 268)
	w:advance(400)
	w:touch(500, { camera })
	w:touch(540, { { id = 1, x = 60, y = 360 } })
	w:touch(590, { camera })
	w:touch(1100, {})
	w:touch(1200, { camera })
	w:touch(1230, { camera, { id = 2, x = 410, y = 330 } })
	w:touch(1800, {})
	w:touch(2000, { camera })
	w:external_property(2100, "focused", false)
	w:external_property(2700, "focused", true)
	w:touch(2800, {})
	eq(count_commands(w, function(e) return e.str:find("screenshot", 1, true) end), 0, "no accidental shot")
	shutdown(w)
	local locked = boot_ready()
	show_controls(locked, 10)
	tap(locked, 500, 60, 360)
	ok(not (latest_overlay(locked).data):find("photo_camera"), "hide camera when locked")
	tap(locked, 700, 60, 268)
	eq(commands(locked, "no-osd screenshot video"), 0, "locked camera zone does nothing")
	shutdown(locked)
end)

run_test("L3b: left swipes remain available outside the visible lock", function()
	local w = boot_ready()
	-- A hidden lock cannot intercept the first horizontal swipe.
	w:touch(10, { { id = 1, x = 60, y = 360 } })
	w:touch(50, { { id = 1, x = 300, y = 360 } })
	w:touch(90, {})
	eq(#w.seek_commands, 1, "hidden lock does not consume a seek")
	show_controls(w, 200)
	-- Start above the camera and cross both visible buttons.
	w:touch(650, { { id = 2, x = 60, y = 200 } })
	w:touch(700, { { id = 2, x = 60, y = 360 } })
	w:touch(740, {})
	ok(last_prop(w, "brightness") ~= nil, "brightness swipe crosses visible lock")
	contains_text((latest_overlay(w) or {}).data, "lock_open", "swipe does not lock")
	shutdown(w)
end)

run_test("L3c: lock follows the left edge and window height after resize", function()
	local w = boot_ready()
	show_controls(w, 10)
	for index, size in ipairs({ {3840, 2160, 160}, {720, 1280, 80}, {320, 180, 44} }) do
		local width, height, side = size[1], size[2], size[3]
		w.display.width, w.display.height = width, height
		w:external_property(500 + index * 100, "osd-dimensions", { w = width, h = height })
		local x, y = 3 * side / 4, height / 2
		contains_text((latest_overlay(w) or {}).data, string.format("\\pos(%d,%d)\\fs%d",
			x, y, math.floor(side * 0.6)), "resized icon " .. width .. "x" .. height)
	end
	tap(w, 900, 33, 90)
	contains_text((latest_overlay(w) or {}).data, "}lock", "small-window hot zone follows icon")
	shutdown(w)
end)

run_test("L4: mouse takeover releases touch lock; disable releases lock", function()
	local w = boot_ready()
	show_controls(w, 10)
	w:touch(500, { { id = 1, x = 60, y = 360 } })
	w:touch(540, {})
	contains_text((latest_overlay(w) or {}).data, "}lock", "locked")
	w:mouse_pos(600, { x = 100, y = 100, hover = true })
	eq(w.state.scale, 1, "mouse takeover from locked restores mouse layout")
	eq(latest_overlay(w), nil, "locked icon hidden in mouse mode")
	w:touch(700, { { id = 2, x = 500, y = 300 } })
	w:touch(740, {})
	near(w.state.scale, 1.4, "new touch after mouse unlock enters touch mode")
	w:advance(1200)
	ok(w.elements.controls:get_visibility() > 0, "fresh touch is not locked")
	shutdown(w)

	local w2 = boot_ready()
	show_controls(w2, 10)
	w2:touch(500, { { id = 1, x = 60, y = 360 } })
	w2:touch(540, {})
	contains_text((latest_overlay(w2) or {}).data, "}lock", "locked before disable")
	w2:send_uosc_message("playkit-touch-disable")
	eq(latest_overlay(w2), nil, "disable removes lock overlay")
	eq(w2.props["native-touch"], false, "disable still restores options while locked")
	w2:send_uosc_message("playkit-touch-enable")
	w2:touch(700, { { id = 2, x = 500, y = 300 } })
	w2:touch(740, {})
	w2:advance(1200)
	ok(w2.elements.controls:get_visibility() > 0, "re-enabled adapter starts unlocked")
	shutdown(w2)
end)

run_test("L5: ESC cancels an active gesture without changing mode; ordinary keys untouched", function()
	local w = boot_ready()
	w:touch(10, { { id = 1, x = 400, y = 300 } })
	w:touch(60, { { id = 1, x = 600, y = 300 } })
	eq(last_prop(w, "pause"), true, "gesture active")
	eq(active_forced(w, "playkit-touch-cancel"), 1, "ESC binding active during gesture")
	w:trigger_forced(70, "ESC", { event = "press" })
	eq(#w.seek_commands, 0, "ESC cancels with zero commit")
	eq(last_prop(w, "pause"), false, "ESC restores pause")
	eq(active_forced(w, "playkit-touch-cancel"), 0, "ESC binding removed after cancel")
	w:touch(90, {})
	w:advance(1000)
	eq(w.state.scale, 1.4, "ESC keeps touch mode")
	eq(#w.seek_commands, 0, "no delayed commit after ESC")
	-- No keyboard bindings are installed outside active rounds.
	eq(active_forced(w, ""), active_forced(w, "playkit-touch-mouse"), "only mouse watchers exist in touch mode")
	shutdown(w)
end)

local function check_bounds(overlay, hud, width, height)
	-- Let the packaged mpv/libass measure the rendered text, not the
	-- background rectangle. Standalone Lua can only test the geometry.
	if not overlay then return end
	overlay.res_x, overlay.res_y = width, height
	for _, kind in ipairs({
		"volume", "brightness", "zoom", "zoom_reset", "speed", "seek_total",
		"seek_unavailable", "shot_video", "shot_subtitles", "shot_failed",
		"resumed", "paused", "lock_hint", "frame_step", "preview",
	}) do
		local parts = {}
		local preview = kind == "frame_step" or kind == "preview"
		local bar = preview or kind == "volume" or kind == "brightness"
		hud:set_lock(kind == "lock_hint", true, true)
		if preview then
			hud:draw_preview(parts, width, height, {
				kind=kind, target=3671.328, duration=7873.25, delta=-948.31, dx=61,
			})
		else
			hud.feedback = {kind=kind, value=(kind == "zoom" or kind == "speed") and 2 or 125}
			hud:draw_feedback(parts, width, height)
		end
		overlay.data = parts[2]
		local bounds = overlay:update()
		local x, y, w, h = hud:panel_geometry(width, height, not bar)
		-- libass includes a few pixels of transparent padding in its bounds.
		ok(bounds and bounds.x0 >= x-3 and bounds.x1 <= x+w+3 and bounds.y0 >= y-3
			and bounds.y1 <= y+h+3-(bar and 20 or 0),
			string.format("HUD bounds %s %s %dx%d", playkit_ui.language, kind, width, height))
	end
end

run_test("M: four-language HUD on handheld, portrait and 4K displays", function()
	local bounds_overlay
	if real_mp.create_osd_overlay and os.getenv("PLAYKIT_TEST_CONFIG") then
		bounds_overlay = real_mp.create_osd_overlay("ass-events")
		bounds_overlay.compute_bounds = true
	end
	for _, case in ipairs({
		{"zh-Hans", "下一帧", "长按解锁", "已截取原始画面"},
		{"zh-Hant", "下一影格", "長按解鎖", "已擷取原始畫面"},
		{"en", "Next frame", "Hold to unlock", "Frame captured"},
		{"ja", "コマ送り", "長押しで解除", "映像を保存しました"},
	}) do
		playkit_ui.language = case[1]
		local w = boot_ready()
		local Hud = require "lib.playkit_touch.hud"
		local hud = Hud.new(require "mp", {}, {
			get_display = function() return w.display end,
			get_thumbnail = function() return {width=160, height=90} end,
		})
		for _, dims in ipairs({ {320,180}, {360,300}, {720,1280}, {1280,800}, {1920,1080}, {3840,2160} }) do
			local width, height = dims[1], dims[2]
			w.display.width, w.display.height = width, height
			local function layout(small)
				local x, y, pw, ph = hud:panel_geometry(width, height, small)
				ok(x >= 0 and y >= 0 and x+pw <= width and y+ph <= height, "panel within display")
				local first = hud:camera_rect() or hud:lock_rect()
				ok(x > first.bx or y+ph < first.ay, "panel clear of camera and lock")
				local tx, ty, tw, th = hud:thumb_position({x=20, y=height})
				if tx then
					ok(ty >= y+ph, "thumbnail below panel")
					ok(tx > first.bx or ty+th <= first.ay or ty >= hud:lock_rect().by,
						"thumbnail clear of lock and camera")
				end
			end
			hud:set_lock(false, true, true)
			hud:show_frame_step(true)
			contains_text(hud.overlay.data, case[2], "localized frame step")
			contains_text(hud.overlay.data, "00:10:00.000", "frame timestamp preserved")
			layout(false)
			hud:show_feedback("volume", {value=125, max=130})
			contains_text(hud.overlay.data, "125%", "escaped percent")
			hud:show_feedback("shot_video")
			contains_text(hud.overlay.data, case[4], "localized camera feedback")
			layout(true)
			hud:set_lock(true, false, false)
			hud:show_lock_hint()
			contains_text(hud.overlay.data, case[3], "localized lock hint")
			layout(true)
			check_bounds(bounds_overlay, hud, width, height)
		end
		hud:destroy()
		shutdown(w)
	end
	if bounds_overlay then bounds_overlay:remove() end
end)

if failures == 0 then
	real_msg.info(string.format("touch Lua tests passed (%d checks)", checks))
	real_mp.commandv("quit", 0)
else
	real_msg.error(string.format("touch Lua tests FAILED: %d failures (%d checks)", failures, checks))
	real_mp.commandv("quit", 1)
end
