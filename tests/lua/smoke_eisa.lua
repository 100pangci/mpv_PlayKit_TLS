-- Run inside mpv with --load-scripts=no, an isolated HOME and the staged
-- config. Render the packaged scripts' actual lists from existing log lines.
local utils = require('mp.utils')
local options = require('mp.options')
local function expand(path) return mp.command_native({'expand-path', path}) end
local function noop() end

-- Use the same ASS conventions as mpv: escape opening braces and interrupt
-- escapes such as \N in data, while leaving the template's own tags alone.
local function literal(value)
    return (value:gsub('\\', '\\\239\187\191'):gsub('{', '\\{'))
end

local function check_items(script, o, labels)
    local item = script.read_log_table()[1]
    local props = {index = 0, item = item, quickselect = 9}
    local function check(template, expected)
        local actual = script.parse_list_item(template, props)
        assert(actual == expected, ('expected [%s], got [%s]'):format(expected, actual))
    end
    local group = '  ' .. labels[5] .. ' ' .. labels[6]
    local key = '  ' .. labels[4] .. ' alt+1'
    local extra = [[播放_日本語 %path% %title% %duration% %dt_%Y% %1 %s 50% %%%% {\b1}\N.mkv]]
    for _, name in ipairs({'Movie %group%.mkv', 'Movie %number%.mkv', 'Movie %%.mkv', extra}) do
        item.found_name, item.found_title, item.found_path = name, 'Title ' .. name, '/a/' .. name
        for _, grouped in ipairs({true, false}) do
            item.found_group = grouped and '1' or nil
            local suffix = grouped and group or ''
            check(o.list_content_text, '1. ' .. literal(name) .. '  ｜00:01:02' .. key .. suffix .. [[\h\N\N]])
            check('%%%name%|%path%|%title%|%name%%0_group%%group%%1_group%|%number%%%|%%group%%',
                '%' .. literal(name) .. '|/a/' .. literal(name) .. '|Title ' .. literal(name)
                    .. '|' .. literal(name) .. suffix .. '|1%|%group%')
        end
    end
    table.insert(o.list_content_variables, {'0_dt', '['})
    table.insert(o.list_content_variables, {'1_dt', ']'})
    check('%dt% %0_dt%%dt_%Y%-%dt_%m%%1_dt% %duration%/%length%/%remaining% %quickselect%',
        '2025-06-21T12:00:00 [2025-06] 00:01:02/00:02:03/00:01:01 9')
    check('%dt_%a% %dt_%m%%dt_%d% %%dt_%%Y%% %unknown%',
        os.date('%a', script.parse_8601(item.found_datetime)) .. ' 0621 %dt_%Y% %unknown%')
    item.found_datetime, item.found_time, item.found_slot = 'old', '0', nil
    check('%0_dt%%dt_%Y%%1_dt%%0_duration%%duration%%0_keybind%%keybind%', '')
    o.slice_name, o.slice_name_amount, item.found_name = true, 4, 'Long title'
    check('%name%', 'Long...')
    o.slice_name, item.found_group = false, '2'
    local custom = [[%duration% %1 %% {日本語}\N]]
    o.groups_list_and_keybind[2] = {custom}
    table.insert(o.list_content_variables, {'1_group', '(%number% %%)'})
    check('%group%%1_group%', literal(custom) .. '(%number% %%)')
end

local function exercise(name, language, labels)
    local history = name == 'SimpleHistory'
    local home = assert(os.getenv('HOME'))
    local replay = os.getenv('PLAYKIT_EISA_REPLAY') == 'yes'
    local file = 'eisa-' .. name .. '-' .. (replay and 'replay' or utils.getpid()) .. '.log'
    local path = utils.join_path(home, file)
    local media = '播放 50% 日本語 %group% %number% %% %duration% %path% %title% %1 %s %%%% {x}'
    local media_path = [[C:\old\N\]] .. media .. '.mkv'
    local record = '[2025-06-21T12:00:00] "' .. media .. [[\N" | ]] .. media_path .. ' | length=123 | time=62'
    if not history then record = record .. ' | slot=1 | group=1' end
    record = record .. '\n'
    if not utils.file_info(path) then
        local log = assert(io.open(path, 'wb'))
        assert(log:write(record))
        log:close()
    else
        assert(replay, path)
    end

    local opts
    local ass, osd, bindings = '', '', {}
    local script = setmetatable({
        mp = setmetatable({
            set_osd_ass = function(_, _, text) ass = text end,
            osd_message = function(text) osd = text end,
            add_forced_key_binding = function(_, id, fn) bindings[id] = fn end,
            remove_key_binding = noop, register_event = noop, add_hook = noop,
            observe_property = noop, commandv = noop, set_property = noop,
        }, {__index = mp}),
        require = function(mod)
            if mod ~= 'mp.options' then return require(mod) end
            return {read_options = function(o)
                options.read_options(o, name)
                o.log_path, o.log_file = home, file
                opts = o
            end}
        end,
    }, {__index = _G})
    local source = expand('~~/scripts/' .. name .. '.lua')
    if setfenv then
        setfenv(assert(loadfile(source)), script)()
    else
        assert(loadfile(source, 't', script))()
    end
    local function contains(value)
        assert(ass:find(value, 1, true), ('%s %s lacks %s: %s'):format(language, name, value, ass))
    end
    bindings['open-list']()
    contains([[\3c&H151311&\4c&H000000&\4a&H66&\shad0.8]])
    contains(literal(media .. (history and [[\N]] or '')))
    contains('[1/1]')
    contains('01:02')
    contains([[\h\N\N]])
    if history then
        contains(labels[1])
        contains(labels[2])
        opts.show_paths = true
        script.draw_list()
        contains(literal(media_path))
        opts.show_paths = false
        bindings['history-incognito-mode']()
        assert(osd == labels[7], osd)
        bindings['history-incognito-mode']()
        assert(osd == labels[8], osd)
    else
        contains(labels[3])
        contains(labels[4] .. ' alt+1')
        contains(labels[5] .. ' ' .. labels[6])
        assert(script.get_group_properties(1).name == '收藏')
        script.display_list('/:group%收藏%')
        contains('[1/1]')
        contains(labels[6] .. ']')
        script.display_list('keybinds')
        contains('alt+1')
        assert(not ass:find('keybind-asc', 1, true))
        assert(not ass:find('Filter: keybinds', 1, true))
        check_items(script, opts, labels)
    end
    assert(script.parse_header('%cursor%/%total% %% %%cursor%%') == '1/1 % %cursor%')
    script.list_search_activate()
    local query = [[%aftersearch% %1_search% %% %%%% {日}\N]]
    script.update_search_results(query)
    contains(literal(query))
    local check = assert(io.open(path, 'rb'))
    assert(check:read('*a') == record, 'display modified ' .. file)
    check:close()
    if not replay then assert(os.remove(path)) end
end

local function run()
    local ui = dofile(expand('~~/playkit/i18n.lua'))
    local labels = ({
        en = {'Playback history', 'Total', 'Bookmarks', 'Key', 'Group', 'Favorites',
            'History privacy mode on', 'History privacy mode off'},
        ['zh-Hans'] = {'播放历史', '总时长', '书签', '按键', '分组', '收藏',
            '已开启历史隐私模式', '已关闭历史隐私模式'},
        ['zh-Hant'] = {'播放記錄', '總時長', '書籤', '按鍵', '群組', '我的最愛',
            '已開啟播放記錄隱私模式', '已關閉播放記錄隱私模式'},
        ja = {'再生履歴', '合計時間', 'ブックマーク', 'キー', 'グループ', 'お気に入り',
            '履歴のプライバシーモードをオンにしました', '履歴のプライバシーモードをオフにしました'},
    })[ui.language]
    exercise('SimpleHistory', ui.language, labels)
    exercise('SimpleBookmark', ui.language, labels)
    mp.msg.info('EISA_LANGUAGE_OK ' .. ui.language)
end

local ok, err = xpcall(run, debug.traceback)
if not ok then mp.msg.error(err) end
mp.commandv('quit', ok and '0' or '1')
