-- Run the packaged checker in mpv's Lua runtime with no real file writes,
-- network or helper processes. Drive timers explicitly to reproduce races.
local player = require "mp"
local utils = require "mp.utils"
local checker = player.command_native({ "expand-path", "~~/scripts/update-check.lua" })
local status_path = "~~/.playkit/update-status.json"

local function setup()
	local state = { bindings = {}, timers = {}, properties = {}, launches = {} }
	local files = {
		["~~/../playkit-version.json"] = '{"playkit_version":"ci"}',
		["~~/update-check-state.json"] = '{"last_repaired_version":"ci"}',
		["~~/../updater/playkit-updater"] = "",
	}
	state.files = files
	io.open = function(path, mode)
		assert(mode == "rb")
		if not files[path] then return nil end
		return { read = function() return files[path] end, close = function() end }
	end
	os.remove = function(path) files[path] = nil end
	package.loaded["mp.options"] = {
		read_options = function(opts)
			opts.install_enabled = false
			opts.wait_timeout = 3
		end,
	}
	package.loaded.mp = {
		msg = player.msg,
		osd_message = function() end,
		get_property = function(name) return state.properties[name] end,
		add_key_binding = function(_, name, fn) state.bindings[name] = fn end,
		add_timeout = function(delay, fn) state.timers[delay] = fn end,
		add_periodic_timer = function(_, fn)
			state.poll = fn
			return { kill = function() state.poll = nil end }
		end,
		commandv = function(cmd) assert(cmd == "quit"); state.quit = true end,
		command_native = function(cmd)
			if cmd[1] == "expand-path" then return cmd[2] end
			table.insert(state.launches, cmd)
			return { status = state.spawn_error and -3 or 0 }
		end,
		command_native_async = function(cmd, done)
			if cmd.args[2] ~= "repair-auto" then table.insert(state.launches, cmd) end
			done(true, { status = 0 })
		end,
	}
	dofile(checker)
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
	local rollback = setup()
	rollback.bindings.rollback()
	local flags = check_worker(rollback, "rollback")
	assert(flags["--detach"] and flags["--request-id"])
	for _, id in ipairs({ "unrelated", false, flags["--request-id"] }) do
		rollback.files[status_path] = utils.format_json({ state = "waiting", request_id = id or nil })
		rollback.poll()
		assert((rollback.quit == true) == (id == flags["--request-id"]))
	end
	assert(not rollback.poll)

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
