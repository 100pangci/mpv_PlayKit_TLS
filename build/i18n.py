"""Compile static menu identities and independent English fallback tables."""
import re
from pathlib import Path

from .common import fail, read_json, write_json

MODULES = ("history", "local", "menu", "helper", "update", "installer")
BASE = "portable_config/playkit"
REQUIRED = [
    *(f"{BASE}/{name}.lua" for name in ("locale", "i18n", "menu", "history")),
    f"{BASE}/menu-index.json",
    "portable_config/scripts/playkit_language.lua",
    *(f"{BASE}/{prefix}{module}.json" for prefix in ("", "en/") for module in MODULES),
    *(f"portable_config/scripts/uosc/intl/{lang}.json" for lang in ("ja", "zh-HK", "zh-hans")),
]
TOUCH = [f"{BASE}/{prefix}touch.json" for prefix in ("", "en/")]
FORMAT = re.compile(r"%(?:%|[-+ #0]*\d*(?:\.\d+)?[cdiouxXeEfgGqs])")
# Keep autonyms, shader names and numeric presets verbatim.
INVARIANT = {"简体中文", "繁體中文", "English", "日本語", "---"}


def english(path: Path) -> dict:
    rows = read_json(path)
    if not isinstance(rows, dict) or not rows:
        fail(f"missing translations in {path}")
    for key, row in rows.items():
        if (not isinstance(row, list) or len(row) != 4
                or any(not isinstance(text, str) or not text.strip() for text in row)):
            fail(f"{path}: missing translation for {key}")
        for text in row:
            if (FORMAT.findall(text) != FORMAT.findall(row[0]) or "%" in FORMAT.sub("", text)
                    or sorted(re.findall(r"\{\d+\}", text)) != sorted(re.findall(r"\{\d+\}", row[0]))
                    or re.findall(r"\$\{[^}]+\}", text) != re.findall(r"\$\{[^}]+\}", row[0])):
                fail(f"{path}: format mismatch for {key}")
    return {key: row[0] for key, row in rows.items()}


def menu_index(config: Path) -> dict:
    rows = read_json(config / "playkit/menu.json")
    index = {"uosc": {}, "native": {}, "controls": {}}

    def check(title: str, cmd: str) -> None:
        key = re.sub(r" \(&\w\)$", "", title)
        if (key in INVARIANT or re.fullmatch(r"\d+%", key)
                or (cmd.startswith("change-list glsl-shaders toggle ") and key.isascii())):
            return
        if key not in rows or rows[key][1] != key:
            fail(f"missing menu label: {key}")

    def add(kind: str, parts: list[str], cmd: str) -> None:
        level = index[kind]
        for title in parts[:-1]:
            check(title, "")
            level = level.setdefault(title, {})
        check(parts[-1], cmd)
        if parts[-1] != "---":
            level[parts[-1]] = cmd

    for line in (config / "input.conf").read_text(encoding="utf-8").splitlines():
        binding, sep, title = line.partition("#!")
        if sep:
            add("uosc", re.split(r"\s*>\s*", title.strip()), binding.split(None, 1)[1].strip())

    native = (config / "menu.conf").read_text(encoding="utf-8")
    if not native.endswith("\n") or any(line.lstrip().startswith("#") for line in native.splitlines()):
        fail("select.lua requires a final newline and treats comments as menu entries")
    parents = []
    for line in native.splitlines():
        if not line.strip():
            continue
        depth = len(line) - len(line.lstrip("\t"))
        fields = re.split(r"\t+", line.strip())
        parents = parents[:depth]
        if len(fields) == 1:
            parents.append(fields[0])
        else:
            add("native", parents + [fields[0]], fields[1])

    for line in (config / "script-opts/uosc.conf").read_text(encoding="utf-8").splitlines():
        if line.startswith("controls="):
            for control in line.removeprefix("controls=").split(","):
                if "?" in control:
                    tooltip = control.split("?", 1)[1]
                    check(tooltip, "")
                    index["controls"][control] = tooltip
    return index


def prepare(stage: Path, *, verify: bool = False) -> None:
    config = stage / "portable_config"
    root = config / "playkit"
    generated = {root / "menu-index.json": menu_index(config)}
    for path in root.glob("*.json"):
        if path.name != "menu-index.json":
            generated[root / "en" / path.name] = english(path)
    for path, data in generated.items():
        if verify:
            if read_json(path) != data:
                fail(f"outdated language resource {path}")
        else:
            write_json(path, data)
