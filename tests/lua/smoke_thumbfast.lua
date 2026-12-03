local mp = require "mp"
local utils = require "mp.utils"
local cache = mp.get_opt("thumbfast-cache_dir")
local function send(action, ...)
	mp.commandv("script-message-to", "thumbfast", action, ...)
end

local phase = "seek"
mp.enable_messages("debug")
mp.register_event("log-message", function(event)
	if event.prefix ~= "cplayer" then return end
	local text = event.text
	if text:find("Run command: overlay-add", 1, true) then
		if text:find('x="10"', 1, true) or text:find('x="20"', 1, true)
			or (text:find('x="40"', 1, true) and not text:find("-00000004.bgra", 1, true)) then
			mp.msg.error("thumbfast drew a cleared or superseded preview")
			mp.commandv("quit", 1)
		elseif phase == "seek" and text:find('x="30"', 1, true) then
			phase = "replace"
			send("thumb", 4, 40, 0)
		elseif phase == "replace" and text:find('x="40"', 1, true) then
			phase = "move"
			-- No explicit clear: the provider must notice motion on its own.
			mp.commandv("mouse", 100, 100)
		end
	elseif phase == "move" and text:find("Run command: overlay-remove", 1, true) then
		mp.commandv("quit", 0)
	end
end)

mp.register_event("file-loaded", function()
	mp.add_timeout(0.1, function()
		send("thumb", 0, 10, 0)
		send("clear")
		local poll
		poll = mp.add_periodic_timer(0.05, function()
			for _, name in ipairs(utils.readdir(cache, "files") or {}) do
				if name:match("%-00000000%.bgra%.json$") then
					poll:kill()
					send("thumb", 2, 20, 0)
					send("thumb", 2, 30, 0)
					return
				end
			end
		end)
	end)
end)

mp.add_timeout(18, function()
	mp.msg.error("thumbfast did not display the latest preview")
	mp.commandv("quit", 1)
end)
