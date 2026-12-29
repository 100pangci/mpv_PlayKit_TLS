-- thumbfast.lua - clean-room thumbnail engine for mpv_PlayKit
--
-- uosc 5.13 asks a script named "thumbfast" for timeline thumbnails.  This
-- implementation is written for this project and does not contain code from
-- the historical mpv_PlayKit thumb_engine fork. A paused mpv worker seeks
-- within the current file and returns BGRA frames via a local file mailbox.
-- Frames are cached per file and time bucket, then shown with overlay-add.

local mp = require "mp"
local ui = dofile(mp.command_native({ "expand-path", "~~/playkit/i18n.lua" }))
local t = ui.module("local")
local msg = require "mp.msg"
local utils = require "mp.utils"
local mp_options = require "mp.options"

local options = {
	enabled = true,
	mpv_path = "",
	max_width = 270,
	max_height = 270,
	min_duration = 30,
	precise = 2,
	network = true,
	cache_dir = "~~/_cache/thumbfast",
	timeout_seconds = 15,
	-- Keep the old option name working for existing user configs.
	hwdec = "",
	thumbnail_hwdec = "no",
	max_cache_files = 400,
	max_cache_age_days = 30,
	cache_cleanup_interval = 300,
	failure_limit = 3,
	retry_seconds = 60,
}
mp_options.read_options(options, "thumbfast")

local function disabled(value)
	return value == false or value == 0 or value == "no" or value == "false" or value == "0"
end

if disabled(options.enabled) then
	msg.info("thumbfast is disabled by configuration")
	return
end

local platform = mp.get_property("platform") or "linux"
local overlay_id = 42
-- Keep existing opaque BGRA frames; the worker protocol has its own version.
local cache_version = 2
local worker_idle_seconds = 20
local worker_poll_seconds = 0.025
local worker_sequence = 0
local state = {
	loaded = false,
	enabled_by_user = true,
	path = nil,
	duration = 0,
	width = 0,
	height = 0,
	worker = nil,
	job = nil,
	request = nil,
	visible = nil,
	failures = 0,
	suspended_until = 0,
	last_cleanup = 0,
}

local IMAGE_EXTENSIONS = {
	apng = true, avif = true, bmp = true, gif = true, jfif = true,
	jpeg = true, jpg = true, jxl = true, png = true, svg = true,
	tif = true, tiff = true, webp = true,
}

local function available()
	if not state.loaded or not state.enabled_by_user then return false end
	if state.suspended_until and mp.get_time() < state.suspended_until then return false end
	return true
end

local function hwdec_mode()
	local configured = tostring(options.thumbnail_hwdec or "")
	if configured == "" then configured = tostring(options.hwdec or "") end
	if configured == "" then return "no" end
	return configured
end

local function expand(path)
	return mp.command_native({ "expand-path", path })
end

local function absolute(path)
	if path:match("^%a:[/\\]") or path:sub(1, 1) == "/" then return path end
	return utils.join_path(utils.getcwd(), path)
end

local function file_exists(path)
	local info = utils.file_info(path)
	return info and info.is_file
end

local function ensure_dir(path)
	local info = utils.file_info(path)
	if info and info.is_dir then return true end
	local command
	if platform == "windows" then
		command = 'mkdir "' .. path:gsub("/", "\\") .. '" >NUL 2>NUL'
	else
		command = 'mkdir -p "' .. path .. '" >/dev/null 2>&1'
	end
	os.execute(command)
	info = utils.file_info(path)
	if info and info.is_dir then return true end
	msg.warn("could not create cache directory " .. path)
	return false
end

local function auto_mpv_path()
	local candidates = {}
	if platform == "windows" then
		candidates = { "~~/../mpv.exe", "mpv.exe" }
	else
		candidates = { "~~/../mpv/bin/mpv", "mpv" }
	end
	for _, candidate in ipairs(candidates) do
		if candidate:find("~~", 1, true) then
			local expanded = expand(candidate)
			if file_exists(expanded) then return absolute(expanded) end
		else
			return candidate
		end
	end
	return candidates[#candidates]
end

local mpv_path = options.mpv_path ~= "" and options.mpv_path or auto_mpv_path()
local cache_root = absolute(expand(options.cache_dir))

local WORKER_SCRIPT = [==[
local mp = require "mp"
local utils = require "mp.utils"
local mailbox = mp.get_opt("thumbfast-mailbox")
local ready, seeking = false, false

local function reply(meta)
	local file = io.open(mailbox .. ".reply-tmp", "wb")
	if not file then return end
	local written = file:write(utils.format_json(meta))
	if file:close() and written then
		os.rename(mailbox .. ".reply-tmp", mailbox .. ".reply")
	end
end

local function capture()
	-- The default bgr0 padding cannot be used as overlay alpha.
	local image = mp.command_native({ "screenshot-raw", "video", "bgra" })
	if image and image.format == "bgra" and #image.data > 0 then
		local file = io.open(mailbox .. ".frame", "wb")
		if file then
			local written = file:write(image.data)
			if file:close() and written then
				reply({ w = image.w, h = image.h, stride = image.stride })
				return
			end
		end
	end
	reply({})
end

local function read_request(initial)
	if not ready or seeking then return end
	local path = mailbox .. ".request"
	local file = io.open(path, "rb")
	if not file then return end
	local target = tonumber(file:read("*a"))
	file:close()
	if not os.remove(path) then return end
	if initial then
		capture() -- The first request was already passed as --start.
	elseif target and mp.commandv("seek", target, "absolute+exact") then
		seeking = true
	else
		reply({})
	end
end

mp.register_event("playback-restart", function()
	if not ready then
		ready = true
		read_request(true)
	elseif seeking then
		seeking = false
		capture()
	end
end)
mp.add_periodic_timer(0.025, read_request)
]==]

local worker_script = cache_root .. "/thumbfast-worker-v1.lua"

local function cache_key()
	local path = state.path or ""
	local size = mp.get_property_number("file-size", 0) or 0
	local info = utils.file_info(state.path or "")
	local mtime = info and tonumber(info.mtime) or 0
	local raw = string.format("v%d|%s|%.0f|%.3f|%.0f", cache_version, path, size, state.duration, mtime)
	local hash = 5381
	for index = 1, #raw do
		hash = (hash * 33 + raw:byte(index)) % 4294967296
	end
	return string.format("%08x", hash)
end

local function cache_entries()
	local files = utils.readdir(cache_root, "files")
	if not files then return {} end
	local entries = {}
	for _, name in ipairs(files) do
		local base = string.match(name, "^(%x%x%x%x%x%x%x%x)%-%d+%.bgra$")
		if base then
			local entry = entries[base]
			if not entry then
				entry = { base = base, files = {} }
				entries[base] = entry
			end
			entry.files[#entry.files + 1] = name
		end
	end
	return entries
end

local function remove_entry(entry)
	for _, name in ipairs(entry.files) do
		pcall(os.remove, utils.join_path(cache_root, name))
		pcall(os.remove, utils.join_path(cache_root, name .. ".json"))
	end
end

local function cleanup_cache()
	if state.job then return end
	local now = os.time()
	local max_age = math.max(0, tonumber(options.max_cache_age_days) or 0) * 86400
	local max_files = math.max(1, math.floor(tonumber(options.max_cache_files) or 400))

	local entries = {}
	for _, entry in pairs(cache_entries()) do
		local newest = 0
		for _, name in ipairs(entry.files) do
			local info = utils.file_info(utils.join_path(cache_root, name))
			local mtime = info and tonumber(info.mtime) or 0
			if mtime > newest then newest = mtime end
		end
		entry.mtime = newest
		if max_age > 0 and newest > 0 and now - newest > max_age then
			remove_entry(entry)
		else
			entries[#entries + 1] = entry
		end
	end

	if #entries > max_files then
		table.sort(entries, function(left, right) return left.mtime < right.mtime end)
		for index = 1, #entries - max_files do
			remove_entry(entries[index])
		end
	end
	state.last_cleanup = mp.get_time()
end

local function maybe_cleanup()
	local interval = math.max(30, tonumber(options.cache_cleanup_interval) or 300)
	if state.last_cleanup > 0 and mp.get_time() - state.last_cleanup < interval then return end
	local info = utils.file_info(cache_root)
	if not info or not info.is_dir then return end
	local ok, err = pcall(cleanup_cache)
	if not ok then
		msg.warn("thumbnail cache cleanup failed: " .. tostring(err))
		state.last_cleanup = mp.get_time()
	end
end

local function send_info(width, height)
	local payload = utils.format_json({ width = width, height = height })
	mp.commandv("script-message-to", "uosc", "thumbfast-info", payload)
end

local function hide_overlay()
	if state.visible then
		mp.commandv("overlay-remove", overlay_id)
		state.visible = nil
	end
end

local function pointer_position()
	local touches = platform == "windows" and mp.get_property_native("touch-pos")
	local touch = touches and touches[1]
	if touch then return { x = touch.x, y = touch.y, hover = true } end
	return mp.get_property_native("mouse-pos")
end

local function matches_pointer(request, pointer)
	local previous = request.pointer
	return not previous or (pointer and previous.x == pointer.x and previous.y == pointer.y
		and previous.hover == pointer.hover)
end

local function clear_preview()
	state.request = nil
	hide_overlay()
end

-- uosc may stop rendering the timeline without sending clear. Give it time
-- to send a new thumb after a move, but don't time out a stationary hover.
local clear_after_motion = mp.add_timeout(0.075, function()
	if state.request and not matches_pointer(state.request, pointer_position()) then clear_preview() end
end)
clear_after_motion:kill()

local function on_pointer_change()
	local request = state.request
	if not request then return end
	local pointer = pointer_position()
	if request.pointer and request.pointer.hover and not (pointer and pointer.hover) then
		clear_preview()
	elseif not matches_pointer(request, pointer) and not clear_after_motion:is_enabled() then
		clear_after_motion:resume()
	end
end

local function display(frame, request)
	if not matches_pointer(request, pointer_position()) then return end
	local visible = state.visible
	if visible and visible.frame.base == frame.base and visible.x == request.x and visible.y == request.y then
		return
	end
	-- A successful command without a result can return nil, nil.
	local _, err = mp.command_native({
		"overlay-add", overlay_id, request.x, request.y, frame.base .. ".bgra", 0,
		"bgra", frame.w, frame.h, frame.stride, frame.w, frame.h,
	})
	if err then
		msg.warn("overlay-add failed: " .. tostring(err))
		return
	end
	state.visible = { frame = frame, x = request.x, y = request.y }
	if frame.w ~= state.width or frame.h ~= state.height then
		state.width, state.height = frame.w, frame.h
		send_info(frame.w, frame.h)
	end
end

local function read_frame(meta_path, frame_path)
	local file = io.open(meta_path, "rb")
	if not file then return nil end
	local contents = file:read("*a")
	file:close()
	local data = contents and utils.parse_json(contents)
	if type(data) ~= "table" then return nil end
	local w, h, stride = tonumber(data.w), tonumber(data.h), tonumber(data.stride)
	if not w or not h or not stride or w < 1 or h < 1 or stride < w * 4
		or w % 1 ~= 0 or h % 1 ~= 0 or stride % 1 ~= 0 then return nil end
	local info = utils.file_info(frame_path)
	if not info or not info.is_file or info.size ~= stride * h then return nil end
	return { w = w, h = h, stride = stride }
end

local function cached_frame(base)
	local frame = read_frame(base .. ".bgra.json", base .. ".bgra")
	if frame then frame.base = base end
	return frame
end

local function cleanup_mailbox(worker)
	for _, suffix in ipairs({ ".request-tmp", ".request", ".frame", ".reply-tmp", ".reply" }) do
		os.remove(worker.mailbox .. suffix)
	end
end

local function stop_worker()
	local worker = state.worker
	if not worker then return end
	state.worker, state.job = nil, nil
	if worker.poll then worker.poll:kill() end
	if worker.idle then worker.idle:kill() end
	if worker.handle then mp.abort_async_command(worker.handle) end
	cleanup_mailbox(worker)
end

local function suspend_for_retry()
	local retry = math.max(5, tonumber(options.retry_seconds) or 60)
	local suspended_until = mp.get_time() + retry
	state.suspended_until = suspended_until
	clear_preview()
	send_info(0, 0)
	msg.warn(string.format("pausing thumbnail generation for %d seconds after repeated failures", retry))
	mp.add_timeout(retry, function()
		if state.suspended_until ~= suspended_until then return end
		state.suspended_until = 0
		state.failures = 0
		if available() then send_info(state.width, state.height) end
	end)
end

local request_next

local function fail_job(request, reason)
	stop_worker()
	msg.warn("thumbnail worker failed: " .. reason)
	state.failures = state.failures + 1
	if state.request and state.request.base == request.base then state.request = nil end
	if state.failures >= math.max(1, tonumber(options.failure_limit) or 3) then
		suspend_for_retry()
	else
		request_next()
	end
end

local function prepare_worker()
	if not ensure_dir(cache_root) then return nil end
	worker_sequence = worker_sequence + 1
	local mailbox = string.format("%s/.worker-%d-%d", cache_root, utils.getpid(), worker_sequence)
	if not file_exists(worker_script) then
		local temporary = mailbox .. ".script-tmp"
		local file = io.open(temporary, "wb")
		if not file then return nil end
		local written = file:write(WORKER_SCRIPT)
		if not file:close() or not written or not os.rename(temporary, worker_script) then
			os.remove(temporary)
			if not file_exists(worker_script) then return nil end
		end
	end
	return { mailbox = mailbox }
end

local function launch_worker(worker, time)
	local args = {
		mpv_path, "--no-config", "--no-terminal", "--no-audio", "--no-sub", "--no-osc",
		"--vo=null", "--hwdec=" .. hwdec_mode(), "--pause", "--keep-open=yes",
		"--start=" .. string.format("%.3f", time), "--hr-seek=yes",
		"--vf=scale=w=" .. tostring(options.max_width) .. ":h=" .. tostring(options.max_height)
			.. ":force_original_aspect_ratio=decrease",
		"--script=" .. worker_script,
		"--script-opts=thumbfast-mailbox=%" .. #worker.mailbox .. "%" .. worker.mailbox,
		"--", state.path,
	}
	msg.verbose("starting thumbnail worker")
	worker.handle = mp.command_native_async({
		name = "subprocess", args = args, playback_only = false,
	}, function(_, result, err)
		cleanup_mailbox(worker)
		if state.worker ~= worker then return end
		worker.handle = nil
		if state.job then
			fail_job(state.job, "process exited (" .. tostring(err or (result and result.status)) .. ")")
		else
			stop_worker()
		end
	end)
end

local function publish_frame(worker, base)
	local reply, raw = worker.mailbox .. ".reply", worker.mailbox .. ".frame"
	local frame = cached_frame(base)
	if not frame and read_frame(reply, raw) then
		-- Publish the metadata last so an interrupted write is never a cache hit.
		os.remove(base .. ".bgra.json")
		os.remove(base .. ".bgra")
		if os.rename(raw, base .. ".bgra") and os.rename(reply, base .. ".bgra.json") then
			frame = cached_frame(base)
		end
	end
	os.remove(raw)
	os.remove(reply)
	return frame
end

request_next = function()
	local request = state.request
	if state.job or not request or request.frame or not available()
		or not matches_pointer(request, pointer_position()) then return end
	local worker, starting = state.worker, not state.worker
	if starting then
		worker = prepare_worker()
		if not worker then
			state.request = nil
			msg.warn("thumbnail cache is unavailable")
			return
		end
		state.worker = worker
	end
	if worker.idle then worker.idle:kill() end
	local temporary = worker.mailbox .. ".request-tmp"
	local file = io.open(temporary, "wb")
	local written = file and file:write(string.format("%.3f", request.time))
	if not file or not file:close() or not written or not os.rename(temporary, worker.mailbox .. ".request") then
		fail_job(request, "cannot send seek request")
		return
	end
	state.job = request
	local deadline = mp.get_time() + math.max(3, tonumber(options.timeout_seconds) or 15)
	worker.poll = mp.add_periodic_timer(worker_poll_seconds, function()
		if file_exists(worker.mailbox .. ".reply") then
			worker.poll:kill()
			worker.poll = nil
			state.job = nil
			local frame = publish_frame(worker, request.base)
			if not frame then
				fail_job(request, "no usable BGRA frame")
				return
			end
			state.failures = 0
			local latest = state.request
			-- A completed seek must never revive a preview after clear, or draw at old coordinates.
			if available() and latest and latest.base == frame.base then
				latest.frame = frame
				display(frame, latest)
			end
			if not worker.idle then worker.idle = mp.add_timeout(worker_idle_seconds, stop_worker)
			else worker.idle:resume() end
			request_next()
		elseif mp.get_time() >= deadline then
			fail_job(request, "seek timed out")
		end
	end)
	if starting then launch_worker(worker, request.time) end
end

local function is_still_image()
	if mp.get_property_native("current-tracks/video/albumart") then return true end
	if mp.get_property_native("current-tracks/video/image") then return true end
	if mp.get_property_native("image") then return true end
	local extension = tostring(state.path or ""):match("%.(%w+)$")
	return extension ~= nil and IMAGE_EXTENSIONS[extension:lower()] == true
end

local function on_file_loaded()
	clear_preview()
	stop_worker()
	state.loaded = false
	state.path = mp.get_property("path")
	state.duration = mp.get_property_number("duration", 0) or 0
	state.width, state.height = 0, 0
	state.failures = 0
	state.suspended_until = 0

	if not state.path or state.path == "" then
		send_info(0, 0)
		return
	end
	if is_still_image() then
		send_info(0, 0)
		return
	end
	if state.duration < math.max(0, tonumber(options.min_duration) or 0) then
		send_info(0, 0)
		return
	end
	local is_network = state.path:match("^%a[%w+.-]*://") ~= nil
	if is_network and disabled(options.network) then
		send_info(0, 0)
		return
	end

	local aspect = mp.get_property_number("video-params/aspect", 0) or 0
	if aspect <= 0 then
		local width = mp.get_property_number("width", 0) or 0
		local height = mp.get_property_number("height", 0) or 0
		if width > 0 and height > 0 then aspect = width / height end
	end
	if aspect <= 0 then
		send_info(0, 0)
		return
	end

	local max_width = math.max(16, tonumber(options.max_width) or 270)
	local max_height = math.max(16, tonumber(options.max_height) or 270)
	local width = math.floor(math.min(max_width, max_height * aspect) + 0.5)
	local height = math.floor(math.min(max_height, max_width / aspect) + 0.5)
	state.width, state.height = math.max(1, width), math.max(1, height)
	state.key = cache_key()
	state.loaded = true
	if available() then send_info(state.width, state.height) else send_info(0, 0) end
	mp.add_timeout(0, maybe_cleanup)
end

local function on_thumb(time, x, y)
	if not available() or not state.path or state.menu_open then return end
	local target = tonumber(time)
	local pos_x = tonumber(x)
	local pos_y = tonumber(y)
	if not target or not pos_x or not pos_y then return end
	local pointer = pointer_position()
	if pointer and pointer.hover == false and mp.get_property_number("osd-width", 0) > 0 then
		clear_preview()
		return
	end
	target = math.max(0, target)
	if state.duration > 0 then target = math.min(target, state.duration - 0.001) end
	local step = math.max(1, tonumber(options.precise) or 2)
	local bucket = math.floor(math.max(0, target) / step) * step
	local base = string.format("%s/%s-%08d", cache_root, state.key, math.floor(bucket))
	local request = state.request
	if not request or request.base ~= base then
		request = { time = bucket, base = base, frame = cached_frame(base) }
		state.request = request
	end
	request.x, request.y = math.floor(pos_x), math.floor(pos_y)
	request.pointer = pointer
	clear_after_motion:kill()
	if request.frame then
		display(request.frame, request)
	else
		-- Don't attach a frame from the previous time bucket to a new timestamp.
		hide_overlay()
	end
	request_next()
end

mp.observe_property("mouse-pos", "native", on_pointer_change)
if platform == "windows" then
	mp.observe_property("touch-pos", "native", on_pointer_change)
end
mp.observe_property("focused", "bool", function(_, focused)
	if focused == false then clear_preview() end
end)
mp.observe_property("user-data/uosc/menu/type", "string", function(_, kind)
	state.menu_open = kind ~= nil
	if state.menu_open then clear_preview() end
end)
mp.register_script_message("thumb", on_thumb)
mp.register_script_message("uosc-version", function()
	if available() then send_info(state.width, state.height) end
end)
mp.register_script_message("clear", clear_preview)
mp.register_event("file-loaded", on_file_loaded)
mp.register_event("end-file", function()
	state.loaded = false
	state.suspended_until = 0
	clear_preview()
	stop_worker()
	send_info(0, 0)
end)
mp.register_event("shutdown", function()
	clear_preview()
	stop_worker()
end)

mp.add_key_binding(nil, "rerun", function()
	clear_preview()
	stop_worker()
	state.failures = 0
	state.suspended_until = 0
	if available() then send_info(state.width, state.height) end
end)

mp.add_key_binding(nil, "toggle", function()
	state.enabled_by_user = not state.enabled_by_user
	state.failures = 0
	state.suspended_until = 0
	clear_preview()
	if state.enabled_by_user then
		if available() then send_info(state.width, state.height) end
		mp.osd_message(t("thumb_on"), 2)
	else
		stop_worker()
		send_info(0, 0)
		mp.osd_message(t("thumb_off"), 2)
	end
end)
