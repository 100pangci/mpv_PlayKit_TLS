"""Display-only adaptation of the pinned BSD-2-Clause Eisa01 scripts.

install_raw_component checks every unmodified file first. Require both
preimages before changing anything, then verify deterministic postimages.
"""

from __future__ import annotations

import hashlib
import re
from pathlib import Path

from .common import fail, read_json, sha256_file

COMMIT = "b9e63743a858766c9cc7a801d77313b0cecdb049"
ORIGINAL = {
    "SimpleHistory.lua": "1cbaf6dc3855ebb4b7f92a69c48ba6b704b19585eaa3ee180e84dfa66f2d0520",
    "SimpleBookmark.lua": "5bfd416814b7a85e8c6dd5d461a28f93d29379acf3b47fb97f80e52a0e7157b8",
}
PATCHED = {
    "SimpleHistory.lua": "d89922eae32faf2ba092c5bd83e3bd9c5ecfe3bd5a524a197df84c78e68c6618",
    "SimpleBookmark.lua": "1dfde4a6cef910689ebcac910da5a7ec041ddf11984be9dca8d240e00756c3d1",
}
SCRIPTS = Path("portable_config/scripts")
MARKER = "-- Modified by mpv PlayKit on 2026-12-29: localize list labels and OSD only."


def _replace(text: str, anchor: str, replacement: str, count: int = 1) -> str:
    if text.count(anchor) != count:
        fail(f"Eisa01: expected {count} occurrence(s) of {anchor!r}")
    return text.replace(anchor, replacement)


def _messages(text: str, history: bool) -> str:
    # Keep all data (paths, key names, time formatting, etc.) as arguments.
    # Only adapt mp.osd_message; diagnostic msg.info calls stay upstream.
    def message(old: str, key: str, args: str = "", count: int = 1) -> None:
        nonlocal text
        text = _replace(text, f"mp.osd_message({old})",
                        f"mp.osd_message(pk.t('{key}'{args}))", count)

    def with_detail(label: str, key: str, count: int = 1, prefix: str = "") -> None:
        nonlocal text
        pattern = r"mp\.osd_message\('" + re.escape(label) + r"'\s*\.\.\s*(.+)\)(?=\s*(?:--|$))"
        text, n = re.subn(pattern, lambda m: f"mp.osd_message(pk.t('{key}', {prefix}{m[1]}))",
                          text, flags=re.MULTILINE)
        if n != count:
            fail(f"Eisa01: expected {count} OSD call(s) for {label!r}")

    with_detail(r"Loaded:\n", "loaded")
    with_detail(r"Added into Playlist:\n", "added")
    with_detail(r"File Doesn\'t Exist:\n", "missing", 1 if history else 2)
    added = "#list_highlight_cursor - file_ignored_total"
    message(f"'Added into Playlist '..{added}..' Item/s'", "added_count", f", {added}")
    message(f"'Added into Playlist '..{added}..' Item/s\\nIgnored '..file_ignored_total.."
            ' " Item/s That Do Not Exist"', "added_skipped", f", {added}, file_ignored_total")
    if history:
        message("'🕵 Incognito Mode Enabled'", "privacy_on")
        message("'Incognito Mode Disabled'", "privacy_off")
        message("'No Resume Position Found For This Video'", "no_resume")
        with_detail(r"Resumed To Last Played Position\n", "resumed", 2)
        text = _replace(text, "mp.osd_message('⌨ [' .. string.upper(o.history_resume_keybind[1])"
                        " .. '] Resumes To' .. o.time_seperator",
                        "mp.osd_message(pk.t('resume_key', string.upper(o.history_resume_keybind[1]),"
                        " o.time_seperator")
        text = _replace(text, "o.osd_time_format[1]),3)", "o.osd_time_format[1])),3)")
    else:
        with_detail(r"Bookmarked:\n", "saved")
        with_detail(r"Bookmarked File Only:\n", "file_saved")
        with_detail(r"Bookmarked & Added Keybind:\n", "slot_saved", 2)
        with_detail(r"Bookmarked Fileonly & Added Keybind:\n", "file_slot_saved")
        message(r"'Failed to Bookmark\nNo Video Found'", "failed", count=2)
        message(r"'Failed to Bookmark & Auto Create Keybind\nNo Video Found'", "slot_failed", count=2)
        message("'No Bookmark Slot For' .. ' ⌨ ' .. get_slot_keybind(key_index) .. ' Yet'",
                "slot_empty", ", get_slot_keybind(key_index)", 2)
        text = _replace(text, r"mp.osd_message('Loaded slot:' .. ' ⌨ ' .. get_slot_keybind(key_index) .. '\n'",
                        "mp.osd_message('Loaded slot:'", 2)
        with_detail("Loaded slot:", "slot_loaded", 2, "get_slot_keybind(key_index), ")

    if re.search(r"mp\.osd_message\((?!pk\.t\(|msg_text\))", text):
        fail("Eisa01: unhandled OSD call")
    return text


def _adapt(name: str, source: bytes) -> bytes:
    text = source.decode("utf-8").replace("\r\n", "\n")
    history = name == "SimpleHistory.lua"
    kind = "history" if history else "bookmarks"
    title = "History" if history else "Bookmark"
    anchor = "o.list_ignored_keybind = utils.parse_json(o.list_ignored_keybind)"
    text = _replace(text, anchor, anchor + "\n" + MARKER +
                    "\nlocal pk = dofile(mp.command_native({'expand-path', "
                    f"'~~/playkit/history.lua'}}))(o, '{kind}')")
    text = _replace(text, "'No search results found'", "pk.t('no_results')")
    text = _replace(text, f'msg_text = filterName .. " filter in {title} Empty"',
                    f"msg_text = pk.t('no_{kind}_for', pk.filter(filterName))")
    text = _replace(text, f'msg_text = "{title} Empty"', f"msg_text = pk.t('empty_{kind}')")
    text = _replace(text, 'gsub("%%sort%%", sortName)', '''gsub("%%sort%%", pk.t('sort.' .. sortName))''')
    filter_value = "filterName" if history else "filter_osd"
    text = _replace(text, f'gsub("%%filter%%", {filter_value})',
                    'gsub("%%filter%%", function() return pk.filter(filterName) end)')
    if not history:
        # Group names are data when searching/filtering, display labels only
        # here. Keep get_group_properties(), numeric IDs and file writes intact.
        text = _replace(text,
                        'gsub("%%group%%", get_group_properties(tonumber(properties["item"].found_group)).name)',
                        'gsub("%%group%%", function() local i = tonumber(properties["item"].found_group); '
                        'return pk.group(get_group_properties(i).name, i) end)')
        # A percent in a title/path must not be interpreted as a capture.
        for field, value in (("name", "list_filename"), ("path", "list_filepath"), ("title", "list_filetitle")):
            text = _replace(text, f'gsub("%%{field}%%", {value})',
                            f'gsub("%%{field}%%", function() return {value} end)')
    result = _messages(text, history)
    if b"\r\n" in source:
        result = result.replace("\n", "\r\n")
    return result.encode("utf-8")


def _digests(stage: Path) -> dict[str, str]:
    result = {}
    for name in ORIGINAL:
        path = stage / SCRIPTS / name
        if not path.is_file():
            fail(f"missing Eisa01 script: {name}")
        result[name] = sha256_file(path)
    return result


def patch_eisa(stage: Path) -> None:
    digests = _digests(stage)
    if digests == PATCHED:
        return
    if digests != ORIGINAL:
        fail(f"Eisa01: partial patch or changed upstream SHA-256: {digests}")
    files = {name: _adapt(name, (stage / SCRIPTS / name).read_bytes()) for name in ORIGINAL}
    actual = {name: hashlib.sha256(data).hexdigest() for name, data in files.items()}
    if actual != PATCHED:
        fail(f"Eisa01: unexpected localized SHA-256: {actual}")
    for name, data in files.items():
        (stage / SCRIPTS / name).write_bytes(data)


def verify_eisa(stage: Path) -> None:
    if _digests(stage) != PATCHED:
        fail("Eisa01: localized file hashes differ from reviewed patch")
    manifest = read_json(stage / "manifest.json")
    component = manifest["components"].get("eisa01-mpv-scripts", {})
    if component.get("commit") != COMMIT or component.get("upstream") != "Eisa01/mpv-scripts":
        fail("Eisa01: manifest must match the reviewed upstream commit")
    items = {item["path"]: item for item in component.get("files", [])}
    for name, digest in ORIGINAL.items():
        relative = SCRIPTS / name
        item = items.get(relative.as_posix(), {})
        expected_url = f"https://raw.githubusercontent.com/Eisa01/mpv-scripts/{COMMIT}/scripts/{name}"
        if (item.get("license") != "BSD-2-Clause" or item.get("source_url") != expected_url
                or item.get("sha256") != digest or item.get("shipped_sha256") != PATCHED[name]
                or item.get("shipped_size") != (stage / relative).stat().st_size):
            fail(f"Eisa01: source or localized metadata mismatch: {name}")
