"""Complete the uosc 5.13.0 catalogs from the exact files in the verified release."""

from __future__ import annotations

import re
from pathlib import Path

from .common import fail, read_json, write_json

TRANSLATIONS = Path(__file__).with_name("uosc")
LOCALES = ("zh-hans", "zh-HK", "ja")


def translation_keys(uosc: Path) -> set[str]:
    """Check the live call sites, including tooltips and parameterized messages."""
    keys = set()
    for path in uosc.rglob("*.lua"):
        if "playkit_touch" in path.relative_to(uosc).parts:
            continue  # Project module with its own t() and keys.
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if line.lstrip().startswith("--") or re.search(r"\bfunction\s+t\(", line):
                continue
            for call in re.finditer(r"\bt\s*\(\s*", line):
                literal = re.match(r"""(['"])(.*?)\1\s*[,)]""", line[call.end():])
                if not literal or "\\" in literal[2]:
                    fail(f"review new dynamic uosc t() at {path}:{number}")
                keys.add(literal[2])
    if not keys:
        fail("no uosc translation calls found")
    return keys


def validate_catalog(locale: str, catalog: dict, keys: set[str]) -> None:
    missing = keys - catalog.keys()
    if missing:
        fail(f"uosc {locale} missing translations: {sorted(missing)}")
    for key, value in catalog.items():
        # Upstream intl.lua always passes through string.format, even without
        # arguments. Only %s and escaped literal percentages are used.
        if (not isinstance(value, str) or not value.strip()
                or "%" in value.replace("%%", "").replace("%s", "")
                or re.findall("%[%s]", key) != re.findall("%[%s]", value)):
            fail(f"invalid uosc {locale} translation or placeholders: {key}")


def install_uosc_languages(stage: Path) -> None:
    uosc = stage / "portable_config" / "scripts" / "uosc"
    keys = translation_keys(uosc)
    catalogs = {}
    for locale in LOCALES:
        path = uosc / "intl" / f"{locale}.json"
        catalog = {} if locale == "ja" else read_json(path)
        catalog.update(read_json(TRANSLATIONS / path.name))
        validate_catalog(locale, catalog, keys)
        catalogs[path] = catalog
    for path, catalog in catalogs.items():
        write_json(path, catalog)
