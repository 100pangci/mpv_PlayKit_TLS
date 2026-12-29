-- Loaded *only in a temporary copy* at the end of uosc/main.lua to inspect
-- the real, private menu cache and controls without a production test API.
local ui = playkit_ui
local labels = {
    ['zh-Hans'] = {'工具', '界面语言 / Language', '菜单', '统计信息', '缩略图', '退出mpv', '导航', '播放列表'},
    ['zh-Hant'] = {'工具', '介面語言 / Language', '選單', '統計資訊', '縮圖', '結束 mpv', '導覽', '播放清單'},
    en = {'Tools', 'Language', 'Menu', 'Statistics', 'Thumbnails', 'Quit mpv', 'Navigate', 'Playlist'},
    ja = {'ツール', '表示言語 / Language', 'メニュー', '統計情報', 'サムネイル', 'mpv を終了', 'ナビゲーション', 'プレイリスト'},
}
local expected = os.getenv('PLAYKIT_EXPECT')
if expected == 'system' then expected = ui.system() end
local label = labels[expected]
local choice = os.getenv('PLAYKIT_CHOOSE')
local function find(items, title)
    for _, item in ipairs(items or {}) do
        if item.title == title then return item end
    end
end

local function checked(item)
    for _, flag in ipairs(item.state or {}) do if flag == 'checked' then return true end end
    return false
end

local function languages(items, native)
    assert(#items == 5)
    for i, code in ipairs({'auto', 'zh-Hans', 'zh-Hant', 'en', 'ja'}) do
        local item = items[i]
        assert((item.cmd or item.value) == 'script-message-to playkit_language choose ' .. code)
        if code ~= 'auto' then assert(item.title == ui.names[code])
        elseif ui.mode == 'auto' then assert(item.title:find(ui.names[expected], 1, true)) end
        assert((checked(item) or item.active or false) == (ui.mode == code))
    end
end

local function inspect_uosc()
    assert(ui.language == expected, tostring(ui.language) .. ' vs ' .. tostring(expected))
    assert(ui.mode == os.getenv('PLAYKIT_MODE'), ui.mode)
    assert(t('Menu') == label[3], t('Menu'))
    assert(Elements.control_2.tooltip == label[4], Elements.control_2.tooltip)
    assert(Elements.control_3.tooltip == label[5], Elements.control_3.tooltip)
    local items = get_menu_items()
    local tools = assert(find(items, label[1])).items
    assert(find(tools, '播放').value == 'show-text "custom"')
    assert(find(items, label[6]).hint == 'Ctrl+q')
    languages(find(tools, label[2]).items)
    local search = table.concat(get_languages(), ',')
    assert(search == 'chs,sc,zh-cn,chi,zh,zh-tw,cht,zho,ze,eng,zh-hans,zh,en', search)
    assert(mp.get_property('alang') == 'chs,sc,zh-cn,chi,zh,zh-tw,cht,zho,ze,eng')
    assert(mp.get_property('slang') == 'chs,sc,zh-cn,chi,zh,zh-tw,cht,zho,ze,eng')
    assert(mp.get_property('sub-codepage') == 'GB18030')
    assert(mp.get_property('sub-font') == 'LXGW WenKai Mono Lite')
end

local phase, changes = 1, 0
mp.observe_property('menu-data', 'none', function() changes = changes + 1 end)
local function step()
    if phase == 1 then
        inspect_uosc()
        phase = 2
    end
    -- Wait for select.lua to publish, and our observer to finish relabeling.
    local native = mp.get_property_native('menu-data')
    local tools = find(native, label[1] .. ' (&T)')
    if not tools or not mp.get_property_native('vo-configured') then return end
    local choices = find(tools.submenu, label[2])
    if not choices then return end
    local active = find(choices.submenu, ui.names[ui.mode])
    if ui.mode == 'auto' then active = choices.submenu[1] end
    if not active or not checked(active) then return end
    languages(choices.submenu, true)
    assert(native[1].cmd == 'script-binding uosc/menu')
    assert(native[#native].title == label[6] .. ' (&Q)' and native[#native].cmd == 'quit')
    assert(find(native, '工具').cmd == 'show-text "custom"')
    local nav = assert(find(native, label[7] .. ' (&N)'))
    local list = assert(find(nav.submenu, label[8] .. ' (&P)')).submenu
    if #list < 2 then return end
    assert(list[1].title:find('工具', 1, true) and list[2].title:find('播放', 1, true))
    if phase == 2 then
        phase = 3
        mp.commandv('playlist-next', 'force')
        mp.set_property_native('ontop', true)
        return
    end
    if not checked(list[2]) or mp.get_property_number('playlist-pos') ~= 1 then return end
    for _, item in ipairs(tools.submenu) do
        if item.cmd == 'cycle ontop' and not checked(item) then return end
    end
    assert(changes < 100, 'menu-data observer loop')
    if phase == 3 and choice then
        mp.commandv('script-message-to', 'playkit_language', 'choose', choice)
        phase = 4
        return
    end
    if choice then
        local f = io.open(mp.command_native({'expand-path','~~/user/data/language.txt'}))
        if not f then return end
        local value = f:read('*l')
        f:close()
        if value ~= choice then return end
        inspect_uosc() -- pending choice must not change the running UI
    end
    mp.msg.info('MENU_LANGUAGE_OK', ui.language, ui.mode, 'updates', changes)
    mp.commandv('quit', 0)
end
mp.add_periodic_timer(0.05, function()
    local ok, err = xpcall(step, debug.traceback)
    if not ok then mp.msg.error(err) mp.commandv('quit', 1) end
end)
mp.add_timeout(10, function()
    mp.msg.error('Language smoke timeout', phase, changes, utils.to_string(mp.get_property_native('menu-data')))
    mp.commandv('quit', 1)
end)
