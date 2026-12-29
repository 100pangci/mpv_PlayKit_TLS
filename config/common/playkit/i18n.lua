-- mpv uses one Lua VM per script. Load once per VM, before UI initialization.
if package.loaded['playkit.i18n'] then return package.loaded['playkit.i18n'] end
local dir = (...) or mp.command_native({'expand-path', '~~/playkit/'})
local utils = require('mp.utils')
local select = select -- SimpleHistory and SimpleBookmark define a global select()
local locale = dofile(dir .. 'locale.lua')
local windows = mp.get_property('platform') == 'windows'
local path = dir .. '../user/data/language.txt'
local ui = {names = locale.names}
local cached, system = {}, nil

local function read(file, limit)
    local stream = io.open(file, 'rb')
    if not stream then return end
    local data = stream:read(limit or '*a')
    stream:close()
    return data
end

function ui.system()
    if not system then
        system = windows and locale.windows(require) or locale.linux(os.getenv)
    end
    return system
end

local options = mp.get_property_native('options/script-opts') or {}
local saved = read(path, 129)
ui.language, ui.mode = locale.resolve(options['playkit-language'],
    saved and #saved <= 128 and saved or nil, ui.system)
ui.uosc = locale.uosc[ui.language]
mp.msg.verbose('PlayKit UI', ui.language, ui.mode)

local function json(name)
    local value = read(dir .. name .. '.json')
    if value then
        local ok, obj = pcall(utils.parse_json, value)
        if ok and type(obj) == 'table' then return obj end
    end
    mp.msg.warn('Missing or damaged PlayKit resource', name)
    return {}
end
ui.menu_index = function() return json('menu-index') end

-- Module names are static call-site constants. No locale or menu input is
-- ever interpolated into a file name. Prime the generated English fallback
-- now so even a missing key cannot cause disk I/O while rendering.
function ui.rows(name)
    if not cached[name] then
        local rows = json(name)
        for key, text in pairs(json('en/' .. name)) do
            if type(rows[key]) ~= 'table' then rows[key] = {} end
            rows[key][1] = text
        end
        cached[name] = rows
    end
    return cached[name]
end

function ui.module(name, language)
    local rows = ui.rows(name)
    local index = locale.index[language or ui.language] or 1
    return function(key, ...)
        local row = rows[key]
        if type(row) ~= 'table' then return key end
        local fallback = type(row[1]) == 'string' and row[1] or key
        local text = type(row[index]) == 'string' and row[index] ~= '' and row[index] or fallback
        if select('#', ...) == 0 then return text end
        local ok, result = pcall(string.format, text, ...)
        if not ok then ok, result = pcall(string.format, fallback, ...) end
        return ok and result or fallback
    end
end

local function replace(source)
    if not windows then return os.rename(source, path) end
    local ffi = require('ffi')
    ffi.cdef[[
        int __stdcall MultiByteToWideChar(unsigned int, unsigned long, const char *,
                                          int, unsigned short *, int);
        int __stdcall MoveFileExW(const unsigned short *, const unsigned short *, unsigned long);
    ]]
    local function wide(s)
        local data = ffi.new('unsigned short[?]', #s+1)
        assert(ffi.C.MultiByteToWideChar(65001, 8, s, -1, data, #s+1) > 0)
        return data
    end
    return ffi.C.MoveFileExW(wide(source), wide(path), 1) ~= 0
end

-- Only the explicit menu action writes a preference. Never unlink the old
-- value before a successful atomic replacement, including on Windows.
function ui.save(code)
    if code ~= 'auto' and not locale.names[code] then return false end
    local temp = path .. '.' .. utils.getpid() .. '.tmp'
    local stream = io.open(temp, 'wb')
    if not stream then return false end
    local wrote = stream:write(code .. '\n')
    local closed = stream:close()
    if wrote and closed then
        local ok, moved = pcall(replace, temp)
        if ok and moved then return true end
    end
    os.remove(temp)
    return false
end

package.loaded['playkit.i18n'] = ui
return ui
