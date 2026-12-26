-- tests/lua/smoke_touch_runtime.lua - run inside the packaged Windows mpv with
-- real uosc + playkit_touch adapter loaded from portable_config.  Verifies
-- runtime input-option initialization, readbacks, disable/enable fallback and
-- absence of Lua errors.  Success marker: TOUCH_RUNTIME_SMOKE_OK.

local mp = require "mp"
local msg = require "mp.msg"
local utils = require "mp.utils"

local failures = {}
local reply = nil

local function fail(text)
	failures[#failures + 1] = tostring(text)
end

mp.register_script_message("playkit-touch-status-reply", function(json)
	local data = utils.parse_json(json)
	if type(data) == "table" then reply = data end
end)

mp.register_event("log-message", function(event)
	if event.prefix == "smoke_touch_runtime" then return end
	if event.level == "error" then
		fail("log error [" .. tostring(event.prefix) .. "] " .. tostring(event.text))
	elseif event.prefix == "uosc" then
		local lower = tostring(event.text):lower()
		if lower:find("lua error", 1, true) or lower:find("traceback", 1, true)
			or lower:find("script error", 1, true) then
			fail("uosc error: " .. tostring(event.text))
		end
	end
end)

mp.enable_messages("info")

local function props(tag)
	local native = mp.get_property_native("native-touch")
	local emulate = mp.get_property_native("input-touch-emulate-mouse")
	msg.error(string.format("[%s] native-touch=%s input-touch-emulate-mouse=%s",
		tag, tostring(native), tostring(emulate)))
	return native, emulate
end

local phase = 0
local function send_status()
	reply = nil
	mp.commandv("script-message-to", "uosc", "playkit-touch-status")
end

local function check_reply(expect_attached, tag)
	if not reply then
		fail(tag .. ": no playkit-touch-status-reply from uosc adapter")
		return
	end
	if reply.attached ~= expect_attached then
		fail(tag .. ": attached=" .. tostring(reply.attached) .. " expected " .. tostring(expect_attached))
	end
	if expect_attached then
		if reply.mode ~= "mouse" then fail(tag .. ": expected initial mouse mode") end
		if reply.native_touch ~= true then fail(tag .. ": status native_touch not true") end
		if not (reply.touch_emulate_mouse == false) then
			fail(tag .. ": status touch_emulate_mouse not false")
		end
	end
end

local function run_phase()
	phase = phase + 1
	if phase == 1 then
		local native, emulate = props("attached")
		if native ~= true then fail("native-touch readback expected true") end
		if emulate ~= false then fail("input-touch-emulate-mouse readback expected false") end
		send_status()
		mp.add_timeout(0.2, run_phase)
	elseif phase == 2 then
		check_reply(true, "phase2")
		mp.commandv("script-message-to", "uosc", "playkit-touch-disable")
		mp.add_timeout(0.25, run_phase)
	elseif phase == 3 then
		local native, emulate = props("disabled")
		if native ~= false then fail("disabled: native-touch was not restored to false") end
		if emulate ~= true then fail("disabled: emulate-mouse was not restored to true") end
		send_status()
		mp.add_timeout(0.2, run_phase)
	elseif phase == 4 then
		check_reply(false, "phase4")
		mp.commandv("script-message-to", "uosc", "playkit-touch-enable")
		mp.add_timeout(0.3, run_phase)
	elseif phase == 5 then
		local native, emulate = props("reenabled")
		if native ~= true then fail("reenabled: native-touch not true") end
		if emulate ~= false then fail("reenabled: emulate-mouse not false") end
		send_status()
		mp.add_timeout(0.2, run_phase)
	elseif phase == 6 then
		check_reply(true, "phase6")
		if #failures == 0 then
			msg.error("TOUCH_RUNTIME_SMOKE_OK")
			mp.commandv("quit", 0)
		else
			for _, item in ipairs(failures) do
				msg.error("TOUCH_RUNTIME_SMOKE_FAIL " .. item)
			end
			mp.commandv("quit", 1)
		end
	else
		fail("internal phase error")
		mp.commandv("quit", 1)
	end
end

-- Wait for uosc and the adapter to finish loading at startup.
mp.add_timeout(1.0, run_phase)
mp.add_timeout(12, function()
	for _, item in ipairs(failures) do
		msg.error("TOUCH_RUNTIME_SMOKE_FAIL " .. item)
	end
	msg.error("TOUCH_RUNTIME_SMOKE_FAIL timeout")
	mp.commandv("quit", 1)
end)
