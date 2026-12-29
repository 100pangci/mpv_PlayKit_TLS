"""Display-only adaptation of the pinned BSD-2-Clause Eisa01 scripts.

install_raw_component checks every unmodified file first. Require both
preimages before changing anything, then verify deterministic postimages.
"""

from __future__ import annotations

import hashlib
import re
from contextlib import ExitStack
from pathlib import Path
from uuid import uuid4

from .common import fail, read_json, sha256_file

COMPONENT = "eisa01-mpv-scripts"
UPSTREAM = "Eisa01/mpv-scripts"
COMMIT = "b9e63743a858766c9cc7a801d77313b0cecdb049"
RAW = f"https://raw.githubusercontent.com/{UPSTREAM}/{COMMIT}"
ORIGINAL_SIZE = {"SimpleHistory.lua": 97973, "SimpleBookmark.lua": 136280}
LICENSE_SHA256 = "eff4ec16f71637311aa59a69874db9160369dd4e7677d41741640e49ee904b39"
ORIGINAL = {
    "SimpleHistory.lua": "1cbaf6dc3855ebb4b7f92a69c48ba6b704b19585eaa3ee180e84dfa66f2d0520",
    "SimpleBookmark.lua": "5bfd416814b7a85e8c6dd5d461a28f93d29379acf3b47fb97f80e52a0e7157b8",
}
PATCHED = {
    "SimpleHistory.lua": "e7c581d0eec4e8010ba297d70ef51fb99e9cd66343e1210dc51955e1c787a1d8",
    "SimpleBookmark.lua": "09e39d46485128b3a718b1f4d03982a93da3b56aee6f73531186ac0c71064eef",
}
SCRIPTS = Path("portable_config/scripts")
MARKER = "-- Modified by mpv PlayKit on 2026-12-29: localize OSD and render lists without expanding user data."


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


def _templates(text: str, history: bool) -> str:
    # Retain upstream's conditionals, date/time calculations and option lookups.
    # Collect their outputs by token instead of running each gsub on the result
    # of the previous one. Only pk.render inserts data into the display string.
    var = "string" if history else "str"
    anchor = f"function parse_header({var})"
    text = _replace(text, anchor, anchor + "\n\tlocal values = {}")
    if history:
        text = _replace(text, " .. osd_key .. osd_index .. p\n", " .. osd_key .. osd_index .. pk.literal(p)\n")
    else:
        anchor = ('\tstr = str:gsub("%%name%%", list_filename)\n'
                  '\t\t:gsub("%%path%%", list_filepath)\n'
                  '\t\t:gsub("%%title%%", list_filetitle)')
        text = _replace(text, anchor, "\tlocal values = {}\n" + anchor)
        # Preserve numeric IDs and original group names for filtering and writes.
        text = _replace(text,
                        'str = str:gsub("%%group%%", get_group_properties(tonumber(properties["item"].found_group)).name)',
                        'local i = tonumber(properties["item"].found_group)\n'
                        '\t\tstr = str:gsub("%%group%%", esc_ass(pk.group(get_group_properties(i).name, i)))')
    text = _replace(text, 'gsub("%%sort%%", sortName)', '''gsub("%%sort%%", pk.t('sort.' .. sortName))''')
    filter_value = "filterName" if history else "filter_osd"
    text = _replace(text, f'gsub("%%filter%%", {filter_value})',
                    'gsub("%%filter%%", pk.literal(pk.filter(filterName)))')
    # Both scripts previously escaped search text for two subsequent gsubs.
    search = "search_string:gsub('%%', '%%%%%%%%')"
    escaped = search + ":gsub('\\\\', '\\\\\u200b'):gsub('{', '\\\\{')" if history else f"esc_ass({search})"
    text = _replace(text, escaped, "pk.literal(search_string)")
    text = _replace(text, f'{var} = {var}:gsub("%%%%", "%%")',
                    f"{var} = pk.render({var}, values)", 1 if history else 2)

    def assign(m: re.Match) -> str:
        indent, statement, token, dynamic, value, comment = m.groups()
        if ":gsub(" in value:
            fail("Eisa01: unexpected chained template assignment")
        if not statement and (not history or token == '"%%cursor%%"'):
            indent = indent[:-1]
        # Dynamic date and conditional fields already include their delimiters.
        key = dynamic or token.replace("%%", "%")
        return f"{indent}values[{key}] = {value}{comment}"

    pattern = (rf"^(\t+)({var} = {var})?:gsub\("
               r"""(["']%%[a-z_]+%%["']|esc_string\(([xs])\)), (.*?)\)([ \t]*(?:--.*)?)$""")
    text, count = re.subn(pattern, assign, text, flags=re.MULTILINE)
    expected = 44 if history else 61
    if count != expected or f"{var} = {var}:gsub(" in text:
        fail(f"Eisa01: expected exactly {expected} template assignments")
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
    result = _messages(_templates(text, history), history)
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


def check_source(declared: dict, locked: dict, fetched: dict | None = None) -> None:
    """Reject even a README-only ref change until both scripts are reviewed."""
    if (declared.get("update", {}).get("mode") != "pinned" or declared.get("upstream") != UPSTREAM
            or locked.get("upstream") != UPSTREAM or locked.get("commit") != COMMIT):
        fail("Eisa01: expected pinned, reviewed upstream commit")
    for component in (declared, locked):
        license_info = component["license"]
        licenses = license_info["files"]
        if (component.get("ref") != COMMIT or license_info["spdx"] != "BSD-2-Clause"
                or len(licenses) != 1 or licenses[0].get("repository") != UPSTREAM
                or licenses[0].get("ref", licenses[0].get("commit")) != COMMIT
                or licenses[0].get("path") != "LICENSE" or licenses[0].get("license") != "BSD-2-Clause"):
            fail("Eisa01: wrong source or license")
    license_file = locked["license"]["files"][0]
    if license_file.get("sha256") != LICENSE_SHA256 or license_file.get("url") != f"{RAW}/LICENSE":
        fail("Eisa01: unreviewed license")
    if fetched is not None:
        licenses = fetched.get("license_files", [])
        if fetched.get("commit") != COMMIT or len(licenses) != 1 or any(
            licenses[0].get(key) != value for key, value in license_file.items()
        ):
            fail("Eisa01: wrong fetched commit or license")
    for component in [declared, locked] + ([fetched] if fetched is not None else []):
        files = component["files"]
        if len(files) != len(ORIGINAL) or {f["target"] for f in files} != {
            (SCRIPTS / name).as_posix() for name in ORIGINAL
        }:
            fail("Eisa01: expected exactly the reviewed script pair")
        for item in files:
            name = Path(item["target"]).name
            if (item.get("source") != f"scripts/{name}" or item.get("sha256") != ORIGINAL[name]
                    or item.get("license") != "BSD-2-Clause"):
                fail(f"Eisa01: unreviewed source: {name}")
            if component is not declared and (item.get("url") != f"{RAW}/scripts/{name}"
                                              or item.get("size") != ORIGINAL_SIZE[name]):
                fail(f"Eisa01: wrong source URL or size: {name}")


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
    # Prepare both replacements and backups before touching either target.
    directory = stage / SCRIPTS
    # Write alongside the originals so replacements inherit the same Windows
    # directory permissions, even if another account runs the packaging step.
    prefix = "." + uuid4().hex
    with ExitStack() as cleanup:
        for name, data in files.items():
            for suffix, content in (("", data), (".orig", (directory / name).read_bytes())):
                path = directory / (prefix + name + suffix)
                with path.open("xb") as handle:
                    cleanup.callback(path.unlink, missing_ok=True)
                    handle.write(content)
        replaced = []
        try:
            for name in files:
                (directory / (prefix + name)).replace(directory / name)
                replaced.append(name)
        except OSError:
            for name in replaced:
                (directory / (prefix + name + ".orig")).replace(directory / name)
            raise


def verify_eisa(stage: Path) -> None:
    if _digests(stage) != PATCHED:
        fail("Eisa01: localized file hashes differ from reviewed patch")
    component = read_json(stage / "manifest.json")["components"].get(COMPONENT, {})
    if read_json(stage / "playkit-version.json")["components"].get(COMPONENT) != component:
        fail("Eisa01: metadata mismatch between package manifests")
    if component.get("commit") != COMMIT or component.get("upstream") != UPSTREAM:
        fail("Eisa01: manifest must match the reviewed upstream commit")
    if (component.get("license") != "BSD-2-Clause" or component.get("license_files") != [
        {"path": "LICENSE", "license": "BSD-2-Clause", "sha256": LICENSE_SHA256}
    ] or len(component.get("files", [])) != len(ORIGINAL)):
        fail("Eisa01: invalid license or script count")
    items = {item["path"]: item for item in component.get("files", [])}
    for name, digest in ORIGINAL.items():
        relative = SCRIPTS / name
        item = items.get(relative.as_posix(), {})
        expected_url = f"{RAW}/scripts/{name}"
        if (item.get("license") != "BSD-2-Clause" or item.get("source_url") != expected_url
                or item.get("sha256") != digest or item.get("size") != ORIGINAL_SIZE[name]
                or item.get("shipped_sha256") != PATCHED[name]
                or item.get("shipped_size") != (stage / relative).stat().st_size):
            fail(f"Eisa01: source or localized metadata mismatch: {name}")
