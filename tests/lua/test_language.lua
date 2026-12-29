-- Run in the packaged Lua runtime with an isolated copy of portable_config.
local dir = mp.command_native({'expand-path', '~~/playkit/'})
local locale = dofile(dir .. 'locale.lua')
local ui = dofile(dir .. 'i18n.lua')

local function test()
    for code, inputs in pairs({
        ['zh-Hans'] = {'zh', 'zh-CN', ' zh_SG.UTF-8 ', 'zh-Hans', 'ZH_hans-HK', 'zh-hans-tw@x'},
        ['zh-Hant'] = {'zh-TW', 'zh-HK', 'zh_MO.UTF-8', 'zh-Hant', 'zh-Hant-CN'},
        en = {'en-US', 'en_GB.UTF-8'}, ja = {'ja', 'ja_JP.utf8@modifier'},
    }) do
        for _, input in ipairs(inputs) do assert(locale.normalize(input) == code, input) end
    end
    for _, bad in ipairs({'', '  ', '../ja', 'en--GB', 'ja/evil', 'fr-FR', 'zh..\\evil/../en.lua'}) do
        assert(not locale.normalize(bad))
    end
    assert(locale.first({'fr-FR', 'ja-JP', 'en-US'}) == 'ja')
    assert(locale.first({'de', '', 'fr'}) == 'en' and locale.first() == 'en')
    local function mock(tags, failure)
        local buf = {}
        for i = 1, #tags do buf[i-1] = tags:byte(i) end
        local ffi = {cdef = function() end, new = function() return {} end, C = {}}
        function ffi.C.GetUserPreferredUILanguages(flags, n, data, size)
            assert(flags == 8)
            if failure == (data and 2 or 1) then return 0 end
            if data then for k, v in pairs(buf) do data[k] = v end end
            size[0], n[0] = #tags, 3
            return 1
        end
        return function() return ffi end
    end
    local langs = 'fr-FR\0ja-JP\0en-US\0\0'
    assert(locale.windows(mock(langs)) == 'ja')
    assert(locale.windows(mock('zh-Hant-CN\0zh-Hans\0\0')) == 'zh-Hant')
    assert(locale.windows(mock('\0\0')) == 'en')
    assert(locale.windows(mock('ja\0')) == 'en')
    assert(locale.windows(mock(langs, 1)) == 'en' and locale.windows(mock(langs, 2)) == 'en')
    assert(locale.windows(function() error('no ffi') end) == 'en')
    local env = {LANGUAGE = 'fr:ja:en', LC_ALL = 'zh-HK', LC_MESSAGES = 'zh-CN', LANG = 'ja'}
    local function linux() return locale.linux(function(k) return env[k] end) end
    assert(linux() == 'ja')
    env.LANGUAGE = 'fr:de'
    assert(linux() == 'zh-Hant')
    env.LC_ALL = 'de_DE'
    assert(linux() == 'en')
    env.LC_ALL = ''
    assert(linux() == 'zh-Hans')
    env.LC_MESSAGES = ''
    assert(linux() == 'ja')
    env.LANGUAGE = 'ja'
    for _, name in ipairs({'C', 'POSIX', 'C.UTF-8', 'c.utf8'}) do
        env.LC_ALL = name
        assert(linux() == 'en')
    end
    env.PLAYKIT_LC_MESSAGES, env.LANGUAGE = 'zh-HK', ''
    assert(linux() == 'zh-Hant')
    env = {}
    assert(linux() == 'en')
    local function system() return 'ja' end
    assert(locale.resolve('auto', 'en', system) == 'ja')
    assert(locale.resolve('zh', 'ja', system) == 'zh-Hans')
    assert(locale.resolve('xx', 'zh-TW', system) == 'zh-Hant')
    assert(locale.resolve('', '', system) == 'ja')
    assert(locale.resolve('xx', '../foo', system) == 'ja')
    assert(not ui.save('../ja'))
    local rows = ui.rows('local')
    local tr = ui.module('local', 'ja')
    rows.info_file[4] = nil
    assert(tr('info_file', '100% \\{影片}') == 'File: 100% \\{影片}')
    rows.info_file[4] = '%d'
    assert(tr('info_file', '100%') == 'File: 100%')
    -- Damaged primary dictionary, valid independent backup. Rendering must
    -- never hit the file system, even when a localized key was missing.
    local open = io.open
    io.open = function(path, mode)
        if path == dir .. 'menu.json' then
            return {read = function() return '{broken' end, close = function() end}
        end
        return open(path, mode)
    end
    local menu = ui.module('menu', 'ja')
    io.open = function() error('unexpected disk access during render') end
    assert(menu('工具') == 'Tools' and menu('播放') == 'Playback')
    io.open = open
    -- Simulate a read-only file system on every CI host, including root.
    assert(ui.save('zh-Hant'))
    io.open = function() return nil, 'permission denied' end
    assert(not ui.save('ja'))
    io.open = open
    local path = dir .. '../user/data/language.txt'
    local f = assert(open(path))
    assert(f:read('*l') == 'zh-Hant')
    f:close()
    -- Start fresh interpreters' worth of module state against the same
    -- preference file. Fake only the Windows API boundary, never a user's OS.
    local original_mp, original_ffi = mp, package.loaded.ffi
    local function boot(tags, override, expected, mode)
        package.loaded['playkit.i18n'] = nil
        package.loaded.ffi = mock(tags)()
        mp = setmetatable({
            get_property = function(k) assert(k == 'platform') return 'windows' end,
            get_property_native = function(k)
                assert(k == 'options/script-opts')
                return {['playkit-language'] = override}
            end,
        }, {__index = original_mp})
        local loaded, session = pcall(function()
            return assert(loadfile(dir .. 'i18n.lua'))(dir)
        end)
        mp, package.loaded.ffi = original_mp, original_ffi
        package.loaded['playkit.i18n'] = ui
        assert(loaded, session)
        assert(session.language == expected and session.mode == mode)
    end
    boot(langs, nil, 'zh-Hant', 'zh-Hant')
    boot(langs, 'auto', 'ja', 'auto')
    boot(langs, 'en', 'en', 'en')
    boot(langs, nil, 'zh-Hant', 'zh-Hant')
    assert(ui.save('auto'))
    boot('zh-Hans-HK\0\0', nil, 'zh-Hans', 'auto')
    boot('zh-TW\0\0', nil, 'zh-Hant', 'auto')
    boot(langs, nil, 'ja', 'auto')
    boot('de-DE\0\0', nil, 'en', 'auto')
    f = assert(open(path))
    assert(f:read('*l') == 'auto')
    f:close()
    assert(os.remove(path))
    if mp.get_property('platform') == 'windows' then
        assert(jit and require('ffi'))
        mp.msg.info('Windows FFI', jit.version, ui.system())
    end
end

local ok, err = xpcall(test, debug.traceback)
if ok then mp.msg.info('LOCALE_OK') else mp.msg.error(err) end
mp.commandv('quit', ok and 0 or 1)
