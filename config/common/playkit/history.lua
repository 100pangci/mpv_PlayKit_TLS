-- Display adapter shared by the two Eisa01 scripts. Never change the group
-- table: SimpleBookmark also uses its original names for filtering/search.
local ui = dofile(mp.command_native({'expand-path', '~~/playkit/i18n.lua'}))
local t = ui.module('history')

-- Match SimpleBookmark's esc_ass for names in history and filter headers.
local function literal(text)
    return (text:gsub('\\', '\\\239\187\191'):gsub('{', '\\{'))
end

-- The upstream code populates values with complete tokens, e.g. "%0_group%".
-- Scan only the template. Neither ASS data nor a variable's value can be a
-- second template. Preserve unknown tokens, and recognize %dt_%Y% as a unit.
local function render(template, values)
    local result, pos = {}, 1
    values['%%'] = '%'
    while true do
        local start = template:find('%', pos, true)
        if not start then
            result[#result+1] = template:sub(pos)
            return table.concat(result)
        end
        result[#result+1] = template:sub(pos, start-1)
        local token = template:match('^%%dt_%%.%%', start)
            or template:match('^%%[%w_]*%%', start) or '%'
        result[#result+1] = values[token] or token
        pos = start + #token
    end
end

return function(o, kind)
    local function group(name, index)
        if index == 1 and name == '收藏' then return t('favorites') end
        return name
    end

    local function filter(name)
        local group_name = name:match('^/:group%%(.*)%%$')
        if group_name then
            local first = o.groups_list_and_keybind and o.groups_list_and_keybind[1]
            return group(group_name, first and first[1] == group_name and 1)
        end
        if name == 'keybinds%+%groups' then return t('filter.assigned') end
        if name == 'all%-%groups%-%keybinds' then return t('filter.unassigned') end
        local key = 'filter.' .. name
        local value = t(key)
        return value ~= key and value or name
    end

    -- Match only the shipped labels. Preserve the original ASS tags, template
    -- variables, custom labels and user-defined spacing around the header.
    local source = kind == 'history' and '播放历史' or '书签'
    o.header_text = o.header_text:gsub('}' .. source .. '  %[',
        function() return '}' .. t(kind) .. '  [' end, 1)
    local function prefix(value)
        if value == ' [Filter: ' then return ' [' .. t('filter') .. ': ' end
        if value == '\\h\\N\\N[Search=' then return '\\h\\N\\N[' .. t('search') .. '=' end
        return value
    end
    if kind == 'history' then
        o.header_list_duration_pre_text = o.header_list_duration_pre_text:gsub(
            '^(%s*)总时长｜$', function(space) return space .. t('total') .. '｜' end)
        o.header_filter_pre_text = prefix(o.header_filter_pre_text)
        o.header_search_pre_text = prefix(o.header_search_pre_text)
    else
        for _, v in ipairs(o.header_variables) do v[2] = prefix(v[2]) end
        for _, v in ipairs(o.list_content_variables) do
            if v[1] == '0_keybind' and v[2] == '  按键 ' then v[2] = '  ' .. t('key') .. ' ' end
            if v[1] == '0_group' and v[2] == '  分组 ' then v[2] = '  ' .. t('group') .. ' ' end
        end
    end
    return {t = t, filter = filter, group = group, literal = literal, render = render}
end
