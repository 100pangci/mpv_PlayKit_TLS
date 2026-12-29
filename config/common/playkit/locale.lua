-- Pure selection rules shared by the player scripts and the runtime tests.
local M = {}
M.names = {en = 'English', ['zh-Hans'] = '简体中文', ['zh-Hant'] = '繁體中文', ja = '日本語'}
M.index = {en = 1, ['zh-Hans'] = 2, ['zh-Hant'] = 3, ja = 4}
M.uosc = {['zh-Hans'] = 'zh-hans', ['zh-Hant'] = 'zh-HK', ja = 'ja'}

local function clean(value)
    if type(value) ~= 'string' then return '' end
    return value:match('^%s*(.-)%s*$'):lower():gsub('_', '-')
end

function M.normalize(value)
    local input = clean(value)
    if input:find('[^a-z0-9%.@%-]') then return end
    local tag = input:match('^[^%.@]*')
    if not tag:match('^[a-z]+[%w%-]*$') or tag:find('%-%-') or tag:sub(-1) == '-' then return end
    local language = tag:match('^[^-]+')
    if language == 'en' or language == 'ja' then return language end
    if language ~= 'zh' then return end
    local traditional = false
    for part in tag:gmatch('%-([a-z0-9]+)') do
        if #part == 1 then break end -- private-use and extension subtags
        if part == 'hans' then return 'zh-Hans' end
        if part == 'hant' then return 'zh-Hant' end
        if part == 'tw' or part == 'hk' or part == 'mo' then traditional = true end
    end
    return traditional and 'zh-Hant' or 'zh-Hans'
end

function M.first(candidates)
    for _, value in ipairs(candidates or {}) do
        local language = M.normalize(value)
        if language then return language end
    end
    return 'en'
end

function M.linux(env)
    -- AppRun needs C.UTF-8. Our launcher captures the original effective
    -- locale before it sets LC_ALL. Direct mpv launches use the raw variables.
    local locale = env('PLAYKIT_LC_MESSAGES')
    if locale == nil then
        for _, name in ipairs({'LC_ALL', 'LC_MESSAGES', 'LANG'}) do
            locale = env(name)
            if clean(locale) ~= '' then break end
        end
    end
    local base = clean(locale):match('^[^%.@]*')
    if base == 'c' or base == 'posix' then return 'en' end
    for lang in (env('LANGUAGE') or ''):gmatch('[^:]+') do
        local choice = M.normalize(lang)
        if choice then return choice end
    end
    return M.normalize(locale) or 'en'
end

-- Windows returns UTF-16 code units, including two terminating NULs.
-- BCP 47 tags are ASCII. Reject a non-ASCII entry without truncating it
-- or losing following entries. Offsets are zero-based like the FFI array.
function M.multisz(buffer, length, count)
    if length < 2 or buffer[length-1] ~= 0 or buffer[length-2] ~= 0 then return {} end
    local entries, start, valid = {}, 0, true
    for i = 0, length - 1 do
        local unit = buffer[i]
        if unit == 0 then
            if i == start or count <= 0 then break end
            if valid then
                local chars = {}
                for j = start, i-1 do chars[#chars+1] = string.char(buffer[j]) end
                entries[#entries+1] = table.concat(chars)
            end
            start, valid, count = i + 1, true, count - 1
        elseif unit > 127 then valid = false end
    end
    return entries
end

function M.windows(require_module)
    local ok, entries = pcall(function()
        local ffi = require_module('ffi')
        ffi.cdef[[
            int __stdcall GetUserPreferredUILanguages(unsigned long, unsigned long *,
                                                      unsigned short *, unsigned long *);
        ]]
        local get = ffi.C.GetUserPreferredUILanguages
        local n, size = ffi.new('unsigned long[1]'), ffi.new('unsigned long[1]')
        local MUI_LANGUAGE_NAME = 8
        if get(MUI_LANGUAGE_NAME, n, nil, size) == 0 then return end
        local capacity = tonumber(size[0])
        if capacity < 2 or capacity > 65536 then return end
        local data = ffi.new('unsigned short[?]', capacity)
        if get(MUI_LANGUAGE_NAME, n, data, size) == 0 or size[0] > capacity then return end
        return M.multisz(data, tonumber(size[0]), tonumber(n[0]))
    end)
    return M.first(ok and entries or nil)
end

local function preference(value)
    if clean(value) == 'auto' then return 'auto' end
    return M.normalize(value)
end

function M.resolve(override, saved, system)
    local mode = preference(override) or preference(saved) or 'auto'
    if mode ~= 'auto' then return mode, mode end
    return system(), mode
end

return M
