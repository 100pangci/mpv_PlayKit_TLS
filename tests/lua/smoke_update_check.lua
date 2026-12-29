-- Run the packaged checker in mpv's Lua runtime with no real file writes,
-- network or helper processes. Drive timers explicitly to reproduce races.
local player = require "mp"
local utils = require "mp.utils"
local checker = player.command_native({ "expand-path", "~~/scripts/update-check.lua" })
local resource_dir = player.command_native({ "expand-path", "~~/playkit/" })
local real_open = io.open
local status_path = "~~/.playkit/update-status.json"
local ack_path = "~~/.playkit/update-exit-ack"

local function setup(language, disabled)
	local state = { bindings = {}, timers = {}, properties = {}, launches = {}, now = 0 }
	local files = {
		["~~/../playkit-version.json"] = '{"playkit_version":"ci"}',
		["~~/update-check-state.json"] = '{"last_repaired_version":"ci"}',
		["~~/../updater/playkit-updater"] = "",
	}
	state.files = files
	io.open = function(path, mode)
		if path:sub(1, #resource_dir) == resource_dir and path:match("%.json$") and mode == "rb" then
			return real_open(path, mode)
		end
		if mode == "wb" then
			assert(path == ack_path)
			if state.ack_error then return nil end
			return {
				write = function(_, value) files[path] = value; return true end,
				close = function() return true end,
			}
		end
		assert(mode == "rb")
		if not files[path] then return nil end
		return { read = function() return files[path] end, close = function() end }
	end
	os.remove = function(path) files[path] = nil end
	package.loaded["mp.options"] = {
		read_options = function(opts)
			opts.enabled = not disabled
			opts.install_enabled = false
			opts.wait_timeout = 3
		end,
	}
	package.loaded.mp = {
		msg = player.msg,
		osd_message = function(message) state.osd = message end,
		get_time = function() return state.now end,
		get_property = function(name) return state.properties[name] end,
		add_key_binding = function(_, name, fn) state.bindings[name] = fn end,
		add_timeout = function(delay, fn) state.timers[delay] = fn end,
		add_periodic_timer = function(_, fn)
			state.poll = fn
			return { kill = function() state.poll = nil end }
		end,
		commandv = function(cmd) assert(cmd == "quit"); state.quit = true end,
		command_native = function(cmd)
			if cmd[1] == "expand-path" and cmd[2]:match("^~~/playkit/") then
				return player.command_native(cmd)
			end
			if cmd[1] == "expand-path" then return cmd[2] end
			table.insert(state.launches, cmd)
			return { status = state.spawn_error and -3 or 0 }
		end,
		command_native_async = function(cmd, done)
			if cmd.args[2] ~= "repair-auto" then table.insert(state.launches, cmd) end
			done(true, { status = 0 })
		end,
	}
	-- Each simulated launch gets a fresh locale, even in this one Lua VM.
	local get_native = player.get_property_native
	player.get_property_native = function(name, ...)
		if name == "options/script-opts" then return { ["playkit-language"] = language or "en" } end
		return get_native(name, ...)
	end
	package.loaded["playkit.i18n"] = nil
	dofile(checker)
	player.get_property_native = get_native
	return state
end

local function check_worker(state, action)
	local cmd = state.launches[1]
	assert(#state.launches == 1 and cmd.args[2] == action)
	assert(cmd.detach and not cmd.capture_stdout and not cmd.capture_stderr)
	local flags = {}
	for i, arg in ipairs(cmd.args) do flags[arg] = cmd.args[i + 1] or true end
	assert(flags["--wait-pid"] == tostring(utils.getpid()))
	assert(flags["--wait-timeout"] == "3")
	return flags
end

local function test()
	local off = setup("ja", true)
	assert(not next(off.timers) and not next(off.launches) and not next(off.bindings))
	for _, sample in ipairs({
		{"en", "Starting rollback", "Updated to", "Download verification failed"},
		{"zh-Hans", "正在启动回滚", "已更新到", "下载文件校验失败"},
		{"zh-Hant", "正在準備還原", "已更新至", "下載檔案驗證失敗"},
		{"ja", "復元を開始", "に更新しました", "ダウンロードの検証に失敗"},
	}) do
		local session = setup(sample[1])
		session.bindings.rollback()
		assert(session.osd:find(sample[2], 1, true), session.osd)
		local function receive(status)
			session.files[status_path] = utils.format_json(status)
			session.poll()
			assert(not session.quit)
		end
		receive({state="downloading", message="正在下载更新 50%（2 / 4）", progress=50})
		local _, count = session.osd:gsub("50%%", "")
		assert(count == 1, session.osd)
		receive({state="ready", message="已更新到 2026.12。"})
		assert(session.osd:find(sample[3], 1, true) and session.osd:find("2026.12",1,true), session.osd)
		receive({state="ready", message="fallback", message_id="status.installed", message_args={"%s.mkv"}})
		assert(session.osd:find(sample[3], 1, true) and session.osd:find("%s.mkv",1,true), session.osd)
		receive({state="ready", message_id="future", message="detail 100%"})
		assert(session.osd=="detail 100%")
		receive({state="failed", message_id="error.download_hash", message="waiting"})
		assert(not session.poll and session.osd:find(sample[4], 1, true), session.osd)
	end
	local rollback = setup()
	rollback.bindings.rollback()
	local flags = check_worker(rollback, "rollback")
	assert(flags["--detach"] and flags["--request-id"] and flags["--require-exit-ack"])
	for _, id in ipairs({ "unrelated", false, flags["--request-id"] }) do
		rollback.files[status_path] = utils.format_json({ state = "waiting", request_id = id or nil })
		rollback.poll()
		assert((rollback.quit == true) == (id == flags["--request-id"]))
	end
	assert(not rollback.poll and rollback.files[ack_path] == flags["--request-id"])

	local stuck = setup()
	stuck.bindings.rollback()
	local stuck_id = check_worker(stuck, "rollback")["--request-id"]
	stuck.files[status_path] = utils.format_json({ state = "rolling-back", request_id = stuck_id, updated_at = "1" })
	stuck.poll()
	stuck.now = 179
	stuck.files[status_path] = utils.format_json({ state = "rolling-back", request_id = stuck_id, updated_at = "2" })
	stuck.poll()
	stuck.now = 180
	stuck.files[status_path] = utils.format_json({ state = "waiting", request_id = "other" })
	stuck.poll()
	assert(stuck.poll and not stuck.quit)
	stuck.now = 360
	stuck.poll()
	assert(not stuck.poll and not stuck.quit and not stuck.files[ack_path])
	stuck.bindings.rollback()
	assert(#stuck.launches == 2 and stuck.poll)
	stuck.files[status_path] = utils.format_json({ state = "waiting", request_id = stuck_id })
	stuck.poll()
	assert(not stuck.quit and not stuck.files[ack_path])

	local cannot_ack = setup()
	cannot_ack.bindings.rollback()
	local cannot_ack_id = check_worker(cannot_ack, "rollback")["--request-id"]
	cannot_ack.ack_error = true
	cannot_ack.files[status_path] = utils.format_json({ state = "waiting", request_id = cannot_ack_id })
	cannot_ack.poll()
	assert(not cannot_ack.quit and not cannot_ack.poll)
	cannot_ack.bindings.rollback()
	assert(#cannot_ack.launches == 2)

	for _, scenario in ipairs({ "idle", "playing", "queued", "failed" }) do
		local repair = setup()
		repair.timers[6]()
		assert(#repair.launches == 0)
		if scenario == "playing" then repair.properties.path = "movie.mkv" end
		if scenario == "queued" then repair.properties["playlist-count"] = "1" end
		repair.spawn_error = scenario == "failed"
		repair.timers[0.8]()
		if scenario == "idle" or scenario == "failed" then
			check_worker(repair, "relaunch")
		else
			assert(#repair.launches == 0)
		end
		assert((repair.quit == true) == (scenario == "idle"))
	end
end

local ok, err = pcall(test)
if not ok then
	player.msg.error(tostring(err))
	player.commandv("quit", 1)
end
