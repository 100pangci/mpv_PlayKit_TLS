-- Run with an isolated HOME. Check the actual log, not just a key name or OSD.
local mp = require "mp"
local path = assert(os.getenv("HOME")) .. "/privacy.log"
local step = 1

mp.add_timeout(10, function()
    mp.msg.error("History privacy timeout at step " .. step)
    mp.commandv("quit", "1")
end)

mp.add_periodic_timer(0.05, function()
    local file = io.open(path, "r")
    if not file then return end
    local contents = file:read("*a")
    file:close()
    local logged = contents:find("1x1.png", 1, true)
    if step == 1 and logged then
        step = 2
        mp.commandv("keypress", "Ctrl+Shift+i")
    elseif step == 2 and contents == "" then
        step = 3
        mp.commandv("keypress", "Ctrl+Alt+i")
    elseif step == 3 and logged then
        step = 4
        mp.commandv("script-binding", "SimpleHistory/history-incognito-mode")
    elseif step == 4 and contents == "" then
        step = 5
        mp.msg.info("HISTORY_PRIVACY_OK")
        mp.commandv("quit", "0")
    end
end)
