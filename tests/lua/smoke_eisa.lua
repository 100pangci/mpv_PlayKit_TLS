-- Run inside mpv with --load-scripts=no, an isolated HOME and the staged
-- config. Render the packaged scripts' actual lists from existing log lines.
local utils = require('mp.utils')
local options = require('mp.options')
local function expand(path) return mp.command_native({'expand-path', path}) end
local function noop() end

local function exercise(name, language, labels)
    local history = name == 'SimpleHistory'
    local home = assert(os.getenv('HOME'))
    local file = 'eisa-' .. name .. '-' .. utils.getpid() .. '.log'
    local path = utils.join_path(home, file)
    local record = '[2025-06-21T12:00:00] "播放 50%" | /old/播放 50%.mkv | length=123 | time=62'
    if not history then record = record .. ' | slot=1 | group=1' end
    record = record .. '\n'
    assert(not utils.file_info(path), path)
    local log = assert(io.open(path, 'wb'))
    assert(log:write(record))
    log:close()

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
    contains('播放 50%')
    contains('[1/1]')
    contains('01:02')
    contains([[\h\N\N]])
    if history then
        contains(labels[1])
        contains(labels[2])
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
    end
    local check = assert(io.open(path, 'rb'))
    assert(check:read('*a') == record, 'display modified ' .. file)
    check:close()
    assert(os.remove(path))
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
