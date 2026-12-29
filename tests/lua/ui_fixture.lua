-- Freeze the UI language for deterministic replay. In packaged smoke tests
-- use the actual module and its generated English fallback from the stage.
if package.loaded["playkit.test_ui"] then return package.loaded["playkit.test_ui"] end
local config = os.getenv("PLAYKIT_TEST_CONFIG")
local root = os.getenv("PLAYKIT_TEST_ROOT") or "."
local module
if config then
	local dir = config .. "/playkit/"
	module = assert(loadfile(dir .. "i18n.lua"))(dir).module
else
	-- The standalone Lua tests have neither a stage nor a JSON dependency.
	-- The two source fixtures use plain unescaped strings for each field.
	local has_utils, utils = pcall(require, "mp.utils")
	local function read(name, platform)
		local path = root .. "/config/" .. platform .. "/playkit/" .. name .. ".json"
		local file = assert(io.open(path, "rb"))
		local text = file:read("*a")
		file:close()
		if has_utils then return assert(utils.parse_json(text)) end
		local rows = {}
		for key, values in text:gmatch('"([%w_]+)"%s*:%s*(%b[])') do
			local row = {}
			for value in values:gmatch('"([^"]*)"') do row[#row + 1] = value end
			assert(#row == 4, key)
			rows[key] = row
		end
		return rows
	end
	local data = { ["local"] = read("local", "common"), touch = read("touch", "windows") }
	local codes = dofile(root .. "/config/common/playkit/locale.lua").index
	module = function(name, lang)
		return function(key, ...)
			local row = assert(data[name][key], key)
			return string.format(row[codes[lang]], ...)
		end
	end
end
local fixture = { language = "zh-Hans" }
function fixture.module(name)
	return module(name, fixture.language)
end
package.loaded["playkit.test_ui"] = fixture
return fixture
