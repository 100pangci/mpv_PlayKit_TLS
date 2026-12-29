-- Real key dispatch in a fresh HOME. Only the explicit save and assignment
-- may change the bookmark. Neither privacy toggle should affect watch later.
local mp = require "mp"
local utils = require "mp.utils"
local ui = dofile(mp.command_native({"expand-path", "~~/playkit/i18n.lua"}))
local t = ui.module("history")
local home = assert(os.getenv("HOME"))
local watch = home .. "/resume"
local step, osd, ass = 1
local saved, grouped, resume, position
local function read(path)
    local file = io.open(path, "rb")
    if not file then return end
    local contents = file:read("*a")
    file:close()
    return contents
end

mp.register_script_message("observed-osd", function(text) osd = text end)
mp.register_script_message("observed-ass", function(text) ass = text end)
local function key(name)
    step, ass, osd = step + 1, nil, nil
    mp.commandv("keypress", name)
end

mp.add_timeout(12, function()
    mp.msg.error("History/bookmark timeout", step, osd, ass)
    mp.commandv("quit", "1")
end)

local function tick()
    local history = read(home .. "/privacy.log")
    local bookmark = read(home .. "/manual.log")
    local logged = history and history:find("privacy.y4m", 1, true)
    if step == 1 and logged and (mp.get_property_number("time-pos") or 0) > 0 then
        mp.commandv("write-watch-later-config")
        local files = assert(utils.readdir(watch, "files"))
        -- mpv may also write empty redirect markers for parent directories.
        for _, name in ipairs(files) do
            local path = utils.join_path(watch, name)
            local contents = assert(read(path))
            if contents:find("start=", 1, true) then
                assert(not resume)
                resume, position = path, contents
            end
        end
        assert(resume, "no resume point")
        key("Ctrl+Shift+i")
    elseif step == 2 and history == "" and osd == t("privacy_on") then
        key("Ctrl+b")
    elseif step == 3 and bookmark and bookmark:find("privacy.y4m", 1, true) then
        assert(history == "" and not bookmark:find("group=", 1, true))
        saved = bookmark
        key("B")
    elseif step == 4 and ass and ass:find("[1/1]", 1, true) then
        assert(bookmark == saved and ass:find("privacy", 1, true), ass)
        assert(not ass:find(t("favorites"), 1, true))
        key("Ctrl+Alt+1")
    elseif step == 5 and ass and ass:find(t("favorites"), 1, true) then
        assert(bookmark ~= saved and bookmark:find(" | group=1", 1, true), bookmark)
        assert(bookmark:gsub(" | group=1", "") == saved, bookmark)
        grouped = bookmark
        key("ESC")
    elseif step == 6 and ass == "" then
        key("B")
    elseif step == 7 and ass and ass:find(t("favorites"), 1, true) then
        assert(ass:find("[1/1]", 1, true) and bookmark == grouped)
        key("RIGHT")
    elseif step == 8 and ass and ass:find(t("filter.groups"), 1, true) then
        assert(ass:find(t("favorites"), 1, true) and bookmark == grouped)
        key("ESC")
    elseif step == 9 and ass == "" then
        key("K")
    elseif step == 10 and osd == t("no_bookmarks_for", t("filter.keybinds")) then
        assert(history == "" and bookmark == grouped)
        key("Ctrl+Alt+i")
    elseif step == 11 and logged and osd == t("privacy_off") then
        step = 12
        mp.commandv("script-binding", "SimpleHistory/history-incognito-mode")
    elseif step == 12 and history == "" and osd == t("privacy_on") then
        assert(bookmark == grouped and read(resume) == position)
        mp.msg.info("HISTORY_PRIVACY_OK " .. ui.language)
        mp.commandv("quit", "0")
    end
end

mp.add_periodic_timer(0.05, function()
    local ok, err = xpcall(tick, debug.traceback)
    if not ok then
        mp.msg.error(err)
        mp.commandv("quit", "1")
    end
end)
