import hashlib
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from build import patch_eisa as eisa
from build import uosc_languages as uosc
from build.common import BuildError, ROOT, read_json, sha256_file, write_json
from build.i18n import english
from build.patch_uosc import patch_uosc
from build.patch_uosc_i18n import patch_uosc_i18n


class EisaTests(unittest.TestCase):
    def test_hashes_follow_pinned_sources(self):
        component = read_json(ROOT / "sources.lock.json")["components"]["eisa01-mpv-scripts"]
        self.assertEqual(component["commit"], eisa.COMMIT)
        self.assertEqual({Path(f["target"]).name: f["sha256"] for f in component["files"]}, eisa.ORIGINAL)
        self.assertEqual(eisa.ORIGINAL.keys(), eisa.PATCHED.keys())
        for name, digest in eisa.PATCHED.items():
            self.assertNotEqual(digest, eisa.ORIGINAL[name])
            self.assertRegex(digest, r"^[0-9a-f]{64}$")
        labels = english(ROOT / "config/common/playkit/history.json")
        self.assertEqual(labels["privacy_on"], "History privacy mode on")
        self.assertEqual(labels["added_skipped"].count("%d"), 2)

    def test_exact_anchors(self):
        for text in ("", "anchor anchor"):
            with self.assertRaises(BuildError):
                eisa._replace(text, "anchor", "replacement")

    def test_pair_is_atomic_against_drift(self):
        # No third-party fixture is required on fresh CI checkouts.
        content = {name: name.encode() for name in eisa.ORIGINAL}
        original = {k: hashlib.sha256(v).hexdigest() for k, v in content.items()}
        localized = {k: hashlib.sha256(v + b"!").hexdigest() for k, v in content.items()}
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(eisa, "ORIGINAL", original), \
                patch.object(eisa, "PATCHED", localized), \
                patch.object(eisa, "_adapt", side_effect=lambda name, data: data + b"!") as adapt:
            stage = Path(tmp)
            path = stage / eisa.SCRIPTS
            path.mkdir(parents=True)
            for name, data in content.items():
                (path / name).write_bytes(data)
            eisa.patch_eisa(stage)
            eisa.patch_eisa(stage)
            self.assertEqual(adapt.call_count, 2)
            self.assertEqual(eisa._digests(stage), localized)
            name = "SimpleHistory.lua"
            for bad in (content[name], b"unexpected bytes"):
                (path / name).write_bytes(bad)
                with self.assertRaisesRegex(BuildError, "partial patch"):
                    eisa.patch_eisa(stage)
                self.assertEqual((path / name).read_bytes(), bad)
            for name, data in content.items():
                (path / name).write_bytes(data)
            adapt.side_effect = lambda name, data: b"bad patch"
            with self.assertRaisesRegex(BuildError, "unexpected localized"):
                eisa.patch_eisa(stage)
            self.assertEqual(eisa._digests(stage), original)

    def test_cached_scripts_when_available(self):
        cache = ROOT / ".work/downloads/eisa01-mpv-scripts" / eisa.SCRIPTS
        if not all((cache / name).is_file() for name in eisa.ORIGINAL):
            self.skipTest("No local Eisa01 cache. A full build checks the actual scripts.")
        with tempfile.TemporaryDirectory() as tmp:
            stage = Path(tmp)
            target = stage / eisa.SCRIPTS
            target.mkdir(parents=True)
            for name in eisa.ORIGINAL:
                shutil.copyfile(cache / name, target / name)
            eisa.patch_eisa(stage)
            eisa.patch_eisa(stage)
            component = read_json(ROOT / "sources.lock.json")["components"]["eisa01-mpv-scripts"]
            for item in component["files"]:
                path = stage / item["target"]
                item.update(path=item["target"], source_url=item["url"],
                            shipped_size=path.stat().st_size, shipped_sha256=sha256_file(path))
                text = path.read_text(encoding="utf-8")
                self.assertEqual(text.count(eisa.MARKER), 1)
                self.assertNotIn("mp.osd_message('", text)
            manifest = {"components": {"eisa01-mpv-scripts": component}}
            write_json(stage / "manifest.json", manifest)
            eisa.verify_eisa(stage)
            component["files"][0]["shipped_sha256"] = "0" * 64
            write_json(stage / "manifest.json", manifest)
            with self.assertRaisesRegex(BuildError, "metadata mismatch"):
                eisa.verify_eisa(stage)


class UoscCatalogTests(unittest.TestCase):
    def test_scanner_and_format_checks(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "main.lua"
            source.write_text(
                """function t(text, a)\n-- t('comment')\nt('Track %s', id) .. t("Menu")\n""",
                encoding="utf-8",
            )
            self.assertEqual(uosc.translation_keys(root), {"Track %s", "Menu"})
            source.write_text("t(track.title)", encoding="utf-8")
            with self.assertRaisesRegex(BuildError, "dynamic uosc"):
                uosc.translation_keys(root)
        for catalog in ({}, {"Track %s": ""}, {"Track %s": "トラック"},
                        {"Track %s": "%d"}, {"Track %s": "%s%"}):
            with self.assertRaises(BuildError):
                uosc.validate_catalog("ja", catalog, {"Track %s"})

    def test_complete_japanese_and_missing_upstream_terms(self):
        ja = read_json(uosc.TRANSLATIONS / "ja.json")
        self.assertEqual(len(ja), 112)
        self.assertEqual(ja["Chapters"], "チャプター")
        self.assertIn("%s", ja['Uninitialized button "%s"'])
        for language in uosc.LOCALES:
            catalog = read_json(uosc.TRANSLATIONS / (language + ".json"))
            uosc.validate_catalog(language, catalog, {"Shuffle ON", "Shuffle OFF"})
            self.assertLessEqual(catalog.keys(), ja.keys())

    def test_cached_uosc_when_available(self):
        cache = ROOT / ".work/extract/uosc/scripts/uosc"
        if not (cache / "main.lua").is_file():
            self.skipTest("No local uosc cache. A full build scans actual Lua call sites.")
        with tempfile.TemporaryDirectory() as tmp:
            stage = Path(tmp)
            root = stage / "portable_config/scripts/uosc"
            shutil.copytree(cache, root, ignore=shutil.ignore_patterns("bin", "char-conv"))
            self.assertEqual(len(uosc.translation_keys(root)), 107)
            patch_uosc(stage)
            patch_uosc_i18n(stage)
            keys = uosc.translation_keys(root)
            uosc.install_uosc_languages(stage)
            initial = {p: sha256_file(p) for p in (root / "intl").glob("*.json")}
            uosc.install_uosc_languages(stage)
            self.assertEqual(initial, {p: sha256_file(p) for p in initial})
            for language in uosc.LOCALES:
                catalog = read_json(root / "intl" / (language + ".json"))
                self.assertEqual(catalog.keys(), keys)
            with (root / "main.lua").open("a", encoding="utf-8") as f:
                f.write("\nt('New English title')\n")
            with self.assertRaisesRegex(BuildError, "New English title"):
                uosc.install_uosc_languages(stage)
