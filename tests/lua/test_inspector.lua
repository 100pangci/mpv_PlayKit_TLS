-- Run from the repository root with Lua 5.3/5.4, or in a packaged mpv Lua VM.
local player = package.loaded.mp
local root = os.getenv("PLAYKIT_TEST_ROOT") or "."
local cfg = os.getenv("PLAYKIT_TEST_CONFIG")
local source = cfg and cfg .. "/scripts/" or root .. "/scripts/local/"
local fixture = root .. "/tests/lua/ui_fixture.lua"
local ui = dofile(fixture)
local function ignore() end

local function exercise(language, w, h, dpi, sections)
    ui.language = language
    local t = ui.module("local")
    local props = {
        ["input-bindings"] = {{key="F2", cmd="script-binding input_plus/input_test_toggle"},
                              {key="F5", cmd="show-text original"}},
        ["osd-dimensions"] = {w=w, h=h}, ["display-hidpi-scale"] = dpi,
    }
    local keys, forced, overlay, section, active, message = {}, {}
    local function get(key, default) return props[key] or default end
    local mock = {
        get_script_name = function() return "input_plus" end,
        get_property = get, get_property_native = get, get_property_number = get,
        command_native = function(cmd)
            assert(cmd[1] == "expand-path" and cmd[2] == "~~/playkit/i18n.lua")
            return fixture
        end,
        add_key_binding = function(_, id, fn) keys[id] = fn end,
        add_forced_key_binding = function(key, id, fn) forced[id] = {key=key, fn=fn} end,
        remove_key_binding = function(id) forced[id] = nil end,
        register_script_message = ignore, register_event = ignore, observe_property = ignore,
        osd_message = function(text) message = text end,
        create_osd_overlay = function(kind)
            assert(kind == "ass-events")
            local item = {
                update = function(self) self.visible = true end,
                remove = function(self) self.visible = false end,
            }
            overlay = overlay or item
            return item
        end,
        add_timeout = function(_, fn) return {kill=ignore} end,
    }
    if sections then
        mock.input_define_section = function(_, value) section = value end
        mock.input_enable_section = function(_, mode) active = mode end
        mock.input_disable_section = function() active = nil end
    end
    package.loaded.mp, package.loaded["mp.msg"], package.loaded["mp.utils"] = mock, {}, {}
    package.loaded["mp.options"] = {read_options=ignore}
    dofile(source .. "input_plus.lua")
    -- mpv scales the fixed logical overlay to the display. Exercise odd logical sizes too.
    assert(overlay.res_x == 1280 and overlay.res_y == 720)
    overlay.res_x, overlay.res_y = w, h
    for _ = 1, 2 do
        keys.input_test_toggle()
        assert(overlay.visible and overlay.data:find(t("inspect_hint", "F2 / ESC"), 1, true))
        if sections then
            assert(active == "exclusive" and section:find("ESC script-binding input_plus/input-inspector-handler", 1, true))
        else
            assert(forced["input-inspector-unmapped"].key == "unmapped")
        end
        local handler = sections and keys["input-inspector-handler"] or forced["input-inspector-unmapped"].fn
        for _, key in ipairs({"F5", "Ctrl+Alt+F5", "Shift+GAMEPAD_RIGHT_SHOULDER", "a"}) do
            handler({key_name=key, event="press"})
            local data = overlay.data
            assert(data:find(key:match("[^+]+$"), 1, true))
            if key:find("+", 1, true) then assert(data:find(key:match("^.*%+"), 1, true)) end
            local pos = ("\\pos(%d,%d)"):format(math.floor(w/2+0.5), math.floor(h/2+0.5))
            local first = assert(data:find(pos, 1, true))
            assert(data:find(pos, first+1, true))
            local path = assert(data:match("\\p1[^}]*}([^\n]+)"))
            assert(path:match("^m 16 0 l %d+ 0 b ") and not path:find("[^mlb %d]"), path)
            local _, curves = path:gsub(" b ", "")
            assert(curves == 4 and path:match(" 16 0$"), path)
            local cmd = key == "F5" and "show-text original" or t("unbound")
            assert(data:find(t("binding", cmd), 1, true))
        end
        if sections then handler({key_name="ESC", event="down"})
        else forced["input-inspector-esc"].fn() end
        assert(not overlay.visible and message:find(t("inspect_off"), 1, true))
        assert(not active and (section or "") == "" and not next(forced))
        assert(props["input-bindings"][2].cmd == "show-text original")
    end
end

local function run()
    for _, language in ipairs({"en", "zh-Hans", "zh-Hant", "ja"}) do
        exercise(language, 1280, 720, 1, true)
        exercise(language, 2561, 1441, 2, false)
    end
end
if player then
    local ok, err = xpcall(run, debug.traceback)
    if ok then player.msg.info("INSPECTOR_OK", _VERSION) else player.msg.error(err) end
    player.commandv("quit", ok and 0 or 1)
else
    run()
    print("INSPECTOR_OK", _VERSION)
end
