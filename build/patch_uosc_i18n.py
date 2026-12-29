"""Small, version-checked localization hooks for uosc 5.13.0 (LGPL-2.1+)."""

from pathlib import Path

from .common import fail, log

VERSION = "5.13.0"
NOTICE = f"-- PlayKit i18n: uosc {VERSION}, modified 2026-12-29 for display language and menus.\n"

LOAD = """-- Load locales
local languages = get_languages()

for i = #languages, 1, -1 do
	lang = languages[i]
	if (lang:match('.json$')) then
		table_assign(locale, get_locale_from_json(lang))
	elseif (lang == 'en') then
		locale = {}
	else
		table_assign(locale, get_locale_from_json(intl_dir .. lang:lower() .. '.json'))
	end
end"""

SITES = {
    "main.lua": [
        ("local intl = require('lib/intl')", """playkit_ui = dofile(mp.command_native({'expand-path', '~~/playkit/i18n.lua'}))
playkit_menu = dofile(mp.command_native({'expand-path', '~~/playkit/menu.lua'}))
local intl = require('lib/intl')"""),
    ],
    "lib/intl.lua": [
        (LOAD, """-- get_languages() remains the user's online subtitle search order.
if playkit_ui.uosc then
	local ok, dictionary = pcall(get_locale_from_json, intl_dir .. playkit_ui.uosc .. '.json')
	if ok and type(dictionary) == 'table' then locale = dictionary end
end"""),
        ("cache[key] = string.format(locale[text] or text, a or '')",
         """local ok, value = pcall(string.format, locale[text] or text, a or '')
	cache[key] = ok and value or string.format(text, a or '')"""),
    ],
    "lib/menus.lua": [
        ("menu_items = #main_menu.items > 0 and main_menu.items or create_default_menu_items()",
         """playkit_menu.uosc(main_menu.items)
		menu_items = #main_menu.items > 0 and main_menu.items or create_default_menu_items()"""),
        ("title = 'Something went wrong. See console for errors.'",
         "title = t('Something went wrong.') .. ' ' .. t('See console for details.')"),
        ("title = 'Drives'", "title = t('Drives')"),
    ],
    "elements/Controls.lua": [
        ("local tooltip = config_tooltip[2]", "local tooltip = playkit_menu.tooltip(config, config_tooltip[2])"),
    ],
    "lib/buttons.lua": [
        ("""tooltip = 'Uninitialized button "' .. name .. '"'""",
         """tooltip = t('Uninitialized button "%s"', name)"""),
    ],
    "lib/utils.lua": [
        pair for action in ("Get", "Set") for pair in (
            (f"'{action} clipboard error: ' .. err", f"t('{action} clipboard error: %s', err)"),
            (f"'show-text', '{action} clipboard error. See console for details.'",
             f"'show-text', t('{action} clipboard error. See console for details.')"),
        )
    ],
}


def patch_uosc_i18n(stage: Path, *, verify: bool = False) -> None:
    directory = stage / "portable_config/scripts/uosc"
    pending = {}
    for name, pairs in SITES.items():
        path = directory / name
        if not path.is_file():
            fail(f"missing uosc {VERSION} patch target {path}")
        text = path.read_text(encoding="utf-8")
        if name == "main.lua" and text.count(f"local uosc_version = '{VERSION}'") != 1:
            fail(f"expected uosc {VERSION}, review the i18n patch")
        applied = text.startswith(NOTICE)
        if text.count("-- PlayKit i18n:") != int(applied):
            fail(f"invalid uosc i18n patch marker in {name}")
        for before, after in pairs:
            # Some replacements retain the original line inside the new block.
            if (text.count(after) != int(applied)
                    or text.replace(after, "").count(before) != int(not applied)):
                fail(f"uosc {VERSION} i18n anchor drift or partial patch in {name}: {before[:48]}")
            if not applied:
                text = text.replace(before, after)
        if not applied:
            pending[path] = NOTICE + text
    if pending and (verify or len(pending) != len(SITES)):
        fail("missing or partial uosc i18n patch")
    for path, content in pending.items():
        path.write_text(content, encoding="utf-8", newline="\n")
    if pending:
        log(f"patched uosc {VERSION} display language and menu hooks")
