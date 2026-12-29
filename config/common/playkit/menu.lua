-- Only relabel known entries in the actual menu trees. Command identity and
-- parentage distinguish project labels from extra items added by patches.
local ui = dofile(mp.command_native({'expand-path', '~~/playkit/i18n.lua'}))
local tr = ui.module('menu')
local index = ui.menu_index()
local M = {}

function M.tooltip(config, original)
    local key = (index.controls or {})[config]
    return key and tr(key) or original
end

local function translate(items, official, native)
    local changed, matched = false, false
    if type(items) ~= 'table' or not official then return false, false end
    for _, item in ipairs(items) do
        local expected = official[item.title]
        local cmd = native and item.cmd or item.value
        local children = native and item.submenu or item.items
        local ours = false
        if type(expected) == 'table' and children and not cmd then
            local modified, known = translate(children, expected, native)
            changed, ours = changed or modified, known
        elseif type(expected) == 'string' then
            if native and expected:sub(1, 1) == '$' then
                -- Built-in select.lua owns the entire subtree. Some very long
                -- playlists are represented by a select command instead.
                ours = children ~= nil or cmd == 'script-binding select/select-playlist'
            else
                ours = cmd == expected
            end
        end
        if ours then
            matched = true
            local suffix = item.title:match(' %(&%w%)$') or ''
            local name = item.title:sub(1, #item.title - #suffix)
            local label = tr(name) .. suffix
            local code = cmd and cmd:match('^script%-message%-to playkit_language choose (%S+)$')
            if code == 'auto' and ui.mode == 'auto' then
                label = label .. ' · ' .. ui.names[ui.language]
            end
            if code == ui.mode then
                if native then
                    local checked = false
                    for _, flag in ipairs(item.state or {}) do
                        if flag == 'checked' then checked = true end
                    end
                    if not checked then
                        item.state = item.state or {}
                        table.insert(item.state, 'checked')
                        changed = true
                    end
                else
                    item.active = true
                    item.hint = '✓'
                end
            end
            if item.title ~= label then
                item.title, changed = label, true
            end
        end
    end
    return changed, matched
end

function M.uosc(items)
    translate(items, index.uosc, false)
end

function M.native(items)
    return translate(items, index.native, true)
end

return M
