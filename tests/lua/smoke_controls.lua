-- Real bindings and real video on Windows. The harness redirects *both*
-- screenshot destinations and the burst queue into a disposable directory.
local utils = require('mp.utils')
local home = assert(os.getenv('HOME'))
local queue = mp.command_native({'expand-path', '~~/user/control-queue.jsonl'})
local function captures()
    local f = io.open(queue, 'rb')
    if not f then return 0 end
    local data = f:read('*a')
    f:close()
    local _, count = data:gsub('\n', '')
    return count
end

local phase, shots, start = 1, 0, 0
local function key(name) mp.commandv('keypress', name) end
-- uosc publishes menu/type before it measures the translated labels and
-- installs the menu bindings. An early ESC would only leave fullscreen.
local function menu_owns_escape()
    for _, binding in ipairs(mp.get_property_native('input-bindings', {})) do
        if binding.key == 'ESC' and binding.owner == 'uosc'
            and binding.cmd:find('script-binding uosc/menu-esc', 1, true) then return true end
    end
    return false
end

local function check()
    local menu = mp.get_property_native('user-data/uosc/menu/type')
    local top = mp.get_property_native('ontop')
    local border = mp.get_property_native('border')
    if phase == 1 then
        if not mp.get_property_native('vo-configured') or not mp.get_property_number('time-pos') then return end
        mp.set_property_number('video-zoom', 0.5)
        mp.commandv('mouse', '450', '240')
        key('BS')
    elseif phase == 2 then
        if mp.get_property_number('video-zoom') ~= 0 then return end
        mp.commandv('keydown', 'MBTN_RIGHT')
        mp.commandv('keyup', 'MBTN_RIGHT')
    elseif phase == 3 then
        if menu ~= 'menu' or not menu_owns_escape() then return end
        key('ESC')
    elseif phase == 4 then
        if menu == 'menu' or menu_owns_escape() then return end
        assert(border and not top)
        key('Alt+p')
    elseif phase == 5 then
        if border or not top then return end
        key('Alt+p')
    elseif phase == 6 then
        if not border or top then return end
        start = mp.get_property_number('time-pos')
        key('Ctrl+Alt+s')
    elseif phase == 7 then
        if captures() < 1 then return end
        key('Ctrl+Alt+c')
    elseif phase == 8 then
        if mp.get_property_native('seeking') then return end
        if math.abs(mp.get_property_number('time-pos') - start) > 0.04 then return end
        shots = captures()
        assert(shots >= 1 and shots < 12)
    elseif phase == 9 then
        assert(shots == captures(), 'burst continued after cancellation')
        assert(mp.get_property_native('pause'))
        assert(#utils.readdir(home .. '/controls', 'files') >= shots)
        mp.msg.info('CONTROLS_OK', shots)
        mp.commandv('quit', 0)
    end
    phase = phase + 1
end

mp.add_periodic_timer(0.15, function()
    local ok, err = xpcall(check, debug.traceback)
    if not ok then mp.msg.error(err) mp.commandv('quit', 1) end
end)
mp.add_timeout(16, function()
    mp.msg.error('Controls timed out at step ' .. phase)
    mp.commandv('quit', 1)
end)
