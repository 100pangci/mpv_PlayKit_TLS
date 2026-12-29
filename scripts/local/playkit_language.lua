local ui = dofile(mp.command_native({'expand-path', '~~/playkit/i18n.lua'}))
local menu = dofile(mp.command_native({'expand-path', '~~/playkit/menu.lua'}))
local tr = ui.module('menu')

mp.register_script_message('reset-view', function()
    mp.osd_message(tr('reset'))
end)

mp.register_script_message('choose', function(code)
    if code ~= 'auto' and not ui.names[code] then return end
    local target = ui.module('menu', code == 'auto' and ui.system() or code)
    mp.osd_message(target(ui.save(code) and 'saved' or 'error'), 4)
end)

-- select.lua may publish several menus for a single change. Batch notifications
-- and never send a snapshot from before a seek or another select.lua update.
local dirty, seeking = false, false
mp.observe_property('menu-data', 'none', function() dirty = true end)
mp.observe_property('seeking', 'bool', function(_, value) seeking = value end)
mp.register_idle(function()
    if not dirty or seeking then return end
    dirty = false
    local before = mp.get_property('menu-data')
    local items = mp.get_property_native('menu-data')
    if menu.native(items) and before == mp.get_property('menu-data') then
        mp.set_property_native('menu-data', items)
    end
end)
