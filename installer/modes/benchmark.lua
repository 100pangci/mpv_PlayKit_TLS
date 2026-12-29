-- Benchmark uses --config=no. Resolve just the UI module relative to this
-- script, without loading the player's configuration or changing media options.
local utils = require('mp.utils')
-- Both launchers pass the absolute script path and run from the package root.
local file = debug.getinfo(1, 'S').source:match('^@(.+)$')
local base = file and utils.join_path(utils.split_path(file), '../../portable_config/playkit/')
    or 'portable_config/playkit/'
local load_ui = loadfile(base .. 'i18n.lua')
if load_ui and mp.get_property('osd-msg1', '') == '' then
    local ui = load_ui(base)
    mp.set_property('osd-msg1', ui.module('installer')('benchmark'))
end
