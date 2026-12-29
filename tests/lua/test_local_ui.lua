-- Runs in a separate mpv Lua VM with --load-scripts=no. Load the packaged
-- dictionaries once and replay local script bindings without touching a
-- user's playback, window state, screenshot folders or property store.
local player = require "mp"
local utils = require "mp.utils"
local root = assert(os.getenv("PLAYKIT_TEST_ROOT"))
local config = os.getenv("PLAYKIT_TEST_CONFIG")
local scripts = config and config .. "/scripts/" or root .. "/scripts/local/"
local tests = root .. "/tests/lua/"
local ui = dofile(tests .. "ui_fixture.lua")

-- Force a select.lua update between the first read and a potential write.
-- This race is intermittent with real, back-to-back track and chapter seeks.
local function check_menu_refresh()
	local real_ui = package.loaded["playkit.i18n"]
	local old_language, old_mode = real_ui.language, real_ui.mode
	real_ui.language, real_ui.mode = "en", "en"
	local observers, idle, writes = {}, nil, 0
	local function tree(index)
		local chapters = {}
		for i, title in ipairs({"工具", "播放"}) do
			chapters[i] = {title=title, cmd="set chapter " .. (i-1), state=i==index and {"checked"} or {}}
		end
		return {{title="导航 (&N)", submenu={{title="章节列表 (&C)", submenu=chapters}}}}
	end
	local latest, race = tree(1), false
	mp = {
		command_native = function(cmd) return config .. "/" .. cmd[2]:sub(4) end,
		register_script_message = function() end,
		observe_property = function(name, _, fn) observers[name] = fn end,
		register_idle = function(fn) idle = fn end,
		get_property = function() return utils.format_json(latest) end,
		get_property_native = function()
			local copy = utils.parse_json(utils.format_json(latest))
			if race then
				race = false
				latest = tree(2)
				observers["menu-data"]()
			end
			return copy
		end,
		set_property_native = function(name, data)
			assert(name == "menu-data")
			writes, latest = writes + 1, data
			observers["menu-data"]()
		end,
	}
	dofile(scripts .. "playkit_language.lua")
	observers.seeking("seeking", true)
	for _ = 1, 20 do observers["menu-data"]() end
	idle()
	assert(writes == 0, "menu was replaced during a seek")
	observers.seeking("seeking", false)
	race = true
	idle()
	assert(writes == 0, "overwrote a newer select.lua tree")
	idle()
	idle()
	assert(writes == 1, "menu did not settle after one write")
	assert(latest[1].title == "Navigate (&N)")
	local children = latest[1].submenu[1].submenu
	assert(children[1].title == "工具" and children[2].title == "播放")
	assert(children[2].state[1] == "checked")
	real_ui.language, real_ui.mode = old_language, old_mode
	mp = player
end

local function check_osd(title, disabled)
	local t = ui.module("local")
	local bindings, messages, text, panel, prompt = {}, {}, nil, nil, nil
	local filename = "100%{TEST}%s 工具.mkv"
	local props = {
		["media-title"] = filename, ["time-pos"] = 12, duration = 123,
		["track-list"] = { {type="audio"}, {type="sub"}, {type="audio"} },
		["osd-dimensions"] = { w=1280, h=720 }, ["input-bindings"] = {
			{key="F2",cmd="script-binding input_plus/input_test_toggle"},
		},
	}
	local function property(name, default)
		if props[name] ~= nil then return props[name] end
		return default
	end
	local function ignore() end
	local function timer() return {kill=ignore, resume=ignore} end
	local stub = {
		msg = player.msg, get_script_name = function() return "input_plus" end,
		get_property = property, get_property_number = property,
		get_property_native = property, get_property_bool = property,
		command_native = function(cmd)
			assert(cmd[1] == "expand-path")
			if cmd[2] == "~~/playkit/i18n.lua" then return tests .. "ui_fixture.lua" end
			return "/test"
		end,
		commandv = ignore, add_key_binding = function(_, name, fn) bindings[name] = fn end,
		register_script_message = function(name, fn) messages[name] = fn end,
		register_event = ignore, observe_property = ignore, input_define_section = ignore,
		input_enable_section = ignore, input_disable_section = ignore,
		add_periodic_timer = timer, add_timeout = timer, set_property_number = ignore,
		osd_message = function(value) text = value end,
		create_osd_overlay = function()
			return { update = function(self) panel = self.data end, remove = ignore }
		end,
	}
	package.loaded["mp"], package.loaded["mp.msg"] = stub, player.msg
	package.loaded["mp.options"] = {read_options = ignore}
	package.loaded["mp.input"] = {get = function(opts) prompt = opts.prompt end}
	package.loaded["mp.utils"] = {file_info = ignore, format_json = utils.format_json}
	local function expect(value, needle)
		assert(value and value:find(needle, 1, true), tostring(value) .. " missing " .. needle)
	end
	dofile(scripts .. "input_plus.lua")
	bindings.info_toggle()
	expect(panel, title)
	expect(panel, "100%\\{TEST\\}%s 工具.mkv")
	expect(panel, t("info_tracks", 0, 2, 1))
	expect(panel, t("info_time", "00:12", "02:03"))
	bindings.info_toggle()
	expect(text, t("info_off"))
	bindings.input_test_toggle()
	expect(panel, t("inspect_hint", "F2 / ESC"))
	bindings["input-inspector-handler"]({key_name="F5", event="press"})
	expect(panel, t("binding", t("unbound")))
	messages["stop-inspector"]()
	bindings.import_url()
	assert(prompt == t("input_url"))
	bindings.quit_wait()
	expect(text, t("quit_pending"))
	bindings.quit_wait()
	expect(text, t("quit_cancel"))
	bindings.trackS_next()
	expect(text, t("no_sub"))
	bindings.playlist_tmp_save()
	expect(text, t("playlist_empty"))
	bindings.speed_recover()
	expect(text, t("speed_restored", 1))
	dofile(scripts .. "thumbfast.lua")
	bindings.toggle()
	assert(text == disabled, text)
	bindings.toggle()
	assert(text == t("thumb_on"))
end

local function run()
	if config then check_menu_refresh() end
	for _, case in ipairs({
		{"en", "Media information", "Thumbnail previews off"},
		{"zh-Hans", "信息面板", "缩略图预览已关闭"},
		{"zh-Hant", "資訊面板", "已關閉縮圖預覽"},
		{"ja", "メディア情報", "サムネイルプレビューを無効にしました"},
	}) do
		ui.language = case[1]
		check_osd(case[2], case[3])
		for _, name in ipairs({"pip", "screenshot_tools"}) do
			arg = { scripts .. name .. ".lua" }
			dofile(tests .. "test_" .. name .. ".lua")
		end
		player.msg.info("Local OSD replay passed", ui.language)
	end
end

local ok, err = xpcall(run, debug.traceback)
if ok then player.msg.info("LOCAL_UI_SMOKE_OK") else player.msg.error(err) end
player.commandv("quit", ok and 0 or 1)
