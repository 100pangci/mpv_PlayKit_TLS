-- tests/lua/smoke_touch_window.lua - run inside the packaged Windows mpv with
-- a real window and a seekable video.  Verifies window/OSD initialization, real
-- uosc + playkit_touch adapter status, readable native-touch options and that
-- a real seek works.  Success marker: TOUCH_WINDOW_SMOKE_OK.

local mp = require "mp"
local msg = require "mp.msg"
local utils = require "mp.utils"
-- This test loads the production HUD in a separate VM from uosc.
playkit_ui = dofile(mp.command_native({ "expand-path", "~~/playkit/i18n.lua" }))
local t = playkit_ui.module("touch")

local failures = {}
local reply = nil
local started = false

local function fail(text)
	failures[#failures + 1] = tostring(text)
end

mp.register_script_message("playkit-touch-status-reply", function(json)
	local data = utils.parse_json(json)
	if type(data) == "table" then reply = data end
end)

mp.register_event("log-message", function(event)
	if event.prefix == "smoke_touch_window" then return end
	if event.level == "error" then
		fail("log error [" .. tostring(event.prefix) .. "] " .. tostring(event.text))
	elseif event.prefix == "uosc" then
		local lower = tostring(event.text):lower()
		if lower:find("lua error", 1, true) or lower:find("traceback", 1, true) then
			fail("uosc error: " .. tostring(event.text))
		end
	end
end)

local function finish(code)
	if code == 0 and #failures == 0 then
		msg.error("TOUCH_WINDOW_SMOKE_OK")
	else
		for _, item in ipairs(failures) do
			msg.error("TOUCH_WINDOW_SMOKE_FAIL " .. item)
		end
		if #failures == 0 then msg.error("TOUCH_WINDOW_SMOKE_FAIL requested failure") end
		code = 1
	end
	mp.commandv("quit", tostring(code))
end

-- Exercise the native commands used by the adapter on a paused 30 fps clip.
-- Capture the same frame twice with different OSD text for each mode.
local function check_gesture_commands()
	local start = mp.get_property_number("time-pos")
	if not start then fail("missing frame timestamp"); finish(1); return end
	if not mp.get_property_native("sid") then fail("test subtitle track is missing") end
	local hud_path = mp.command_native({ "expand-path", "~~/scripts/uosc/lib/playkit_touch/hud.lua" })
	local hud = dofile(hud_path).new(mp)
	local function capture(label)
		mp.osd_message(label, 1)
		mp.commandv("no-osd", "screenshot", "video")
		mp.commandv("no-osd", "screenshot", "subtitles")
	end
	capture("OSD A")
	mp.add_timeout(0.25, function()
		capture("DIFFERENT OSD")
		local function check_step(command, expected, next_step)
			mp.commandv("no-osd", command)
			hud:show_frame_step(command == "frame-step")
			local deadline = mp.get_time() + 3
			local function poll()
				local pos = mp.get_property_number("time-pos", -1)
				if mp.get_property_native("pause") and not mp.get_property_native("seeking")
					and math.abs(pos - expected) < 0.012 then
					local stamp = string.format("%02d.%03d", math.floor(pos), math.floor(pos * 1000 + 0.5) % 1000)
					local data = hud.overlay.data or ""
					if not data:find(stamp, 1, true) and mp.get_time() < deadline then
						mp.add_timeout(0.05, poll)
						return
					end
					if not data:find(stamp, 1, true) then fail("touch HUD missing decoded time " .. stamp) end
					local label = t(command == "frame-step" and "next_frame" or "prev_frame", "")
					if not data:find(label, 1, true) then fail("touch HUD missing localized frame label") end
					msg.info(string.format("%s paused at %.4f", command, pos))
					next_step()
				elseif mp.get_time() > deadline then
					fail(string.format("%s expected pause at %.4f, got %.4f", command, expected, pos))
					finish(1)
				else
					mp.add_timeout(0.05, poll)
				end
			end
			mp.add_timeout(0.1, poll)
		end
		check_step("frame-step", start + 1 / 30, function()
			check_step("frame-back-step", start, function() hud:destroy(); finish(0) end)
		end)
	end)
end

mp.register_event("file-loaded", function()
	if started then return end
	started = true
	mp.add_timeout(1.2, function()
		local osd_w = mp.get_property_number("osd-width", 0) or 0
		local osd_h = mp.get_property_number("osd-height", 0) or 0
		local duration = mp.get_property_number("duration", 0) or 0
		local seekable = mp.get_property_native("seekable")
		msg.error(string.format("window osd=%sx%s duration=%s seekable=%s",
			tostring(osd_w), tostring(osd_h), tostring(duration), tostring(seekable)))
		if osd_w <= 0 or osd_h <= 0 then fail("real window has no OSD dimensions") end
		if duration <= 0 then fail("test video has no finite duration") end
		if seekable == false then fail("test video is not seekable") end
		if mp.get_property_native("focused") == false then
			msg.error("note: window reports unfocused (headless session?)")
		end
		local native = mp.get_property_native("native-touch")
		local emulate = mp.get_property_native("input-touch-emulate-mouse")
		if native ~= true then fail("windowed native-touch readback not true") end
		if emulate ~= false then fail("windowed emulate-mouse readback not false") end
		mp.commandv("seek", "1.0", "absolute+exact")
		mp.add_timeout(0.4, function()
			local position = mp.get_property_number("time-pos", -1) or -1
			msg.error(string.format("after window seek time-pos=%.3f", position))
			if position < 0.5 then fail("real seek did not move playback position") end
			reply = nil
			mp.commandv("script-message-to", "uosc", "playkit-touch-status")
			mp.add_timeout(0.25, function()
				if not reply then
					fail("no status reply from adapter in windowed run")
				else
					if reply.attached ~= true then fail("windowed adapter attached ~= true") end
					if reply.mode ~= "mouse" then fail("windowed initial mode ~= mouse") end
					if reply.native_touch ~= true then fail("windowed status native_touch ~= true") end
					if reply.touch_emulate_mouse ~= false then
						fail("windowed status touch_emulate_mouse ~= false")
					end
				end
				if #failures == 0 then check_gesture_commands() else finish(1) end
			end)
		end)
	end)
end)

mp.add_timeout(15, function()
	if not started then fail("test video never loaded in real window") end
	finish(1)
end)
