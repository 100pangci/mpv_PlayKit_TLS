import hashlib
import os
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from build import patch_eisa as eisa, script_update, shader_update, resolve, upstream
from build import uosc_languages as uosc
from build.common import (BuildError, ROOT, load_manifests, manifest_license_fields,
                          read_json, sha256_file, write_json)
from build.i18n import english
from build.patch_uosc import patch_uosc
from build.patch_uosc_i18n import patch_uosc_i18n
from build.smoke import run_test


class EisaTests(unittest.TestCase):
    def test_monthly_refresh_keeps_reviewed_pair_and_updates_other_scripts(self):
        manifests = ROOT / "manifests"
        _, components = load_manifests(manifests)
        reviewed = components["eisa01-mpv-scripts"]
        other = components["ashyni-dynamic-crop"]
        new = "a" * 40
        marker = other["update"]["license_marker"].encode()
        for change in ("readme", "script", "license"):
            def download(url, **kwargs):
                if reviewed["upstream"] in url:
                    if url.endswith("/LICENSE"):
                        return b"changed" if change == "license" and new in url else b"license"
                    return b"BSD 2-Clause License" + (b" edit" if change == "script" else b"")
                self.assertIn(other["upstream"], url)
                return b"license" if url.endswith("/LICENSE") else marker + b" new revision"

            with self.subTest(change=change), tempfile.TemporaryDirectory() as tmp, \
                    patch.object(shader_update, "latest_commit", return_value=(new, "2026-12-29")) as latest, \
                    patch.object(shader_update, "download_raw", side_effect=download):
                scratch = Path(tmp) / "manifests"
                shutil.copytree(manifests, scratch)
                summary = script_update.refresh(scratch)
                self.assertEqual(summary["changed_components"], [other["id"]])
                latest.assert_called_once_with(other["upstream"])
                _, refreshed = load_manifests(scratch)
                self.assertEqual(refreshed[reviewed["id"]], reviewed)
                self.assertEqual(refreshed[other["id"]]["ref"], new)
                self.assertEqual(refreshed[other["id"]]["files"][0]["sha256"],
                                 hashlib.sha256(marker + b" new revision").hexdigest())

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
            adapt.side_effect = lambda name, data: data + b"!"
            replace = Path.replace

            def fail_second(source, target):
                if source.name.endswith("SimpleBookmark.lua"):
                    raise PermissionError("destination busy")
                return replace(source, target)

            with patch.object(Path, "replace", fail_second), self.assertRaises(PermissionError):
                eisa.patch_eisa(stage)
            self.assertEqual(eisa._digests(stage), original)
            self.assertEqual({f.name for f in path.iterdir()}, original.keys())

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
            # Resolve against immutable, fetched bytes, including the actual license.
            lock = stage / "sources.lock.json"
            shutil.copyfile(ROOT / lock.name, lock)
            license_path = ROOT / ".work/licenses" / eisa.COMPONENT / component["version"] / "LICENSE"
            raw = {item["url"]: (cache / Path(item["target"]).name).read_bytes()
                   for item in component["files"]}
            raw[component["license"]["files"][0]["url"]] = license_path.read_bytes()
            with patch.object(upstream, "download_raw", side_effect=lambda url, **kw: raw[url]):
                resolve.main(["--output", str(lock), "--only", eisa.COMPONENT])
            self.assertEqual(read_json(lock)["components"][eisa.COMPONENT], component)
            _, declarations = load_manifests()
            declared = declarations[eisa.COMPONENT]
            fetched = read_json(ROOT / ".work/fetched.json")["components"][eisa.COMPONENT]
            eisa.check_source(declared, component, fetched)
            for entry, field in ((declared, "ref"), (component, "upstream"), (fetched, "commit"),
                                 (fetched["files"][0], "source"), (component["files"][0], "url"),
                                 (component["license"]["files"][0], "sha256"),
                                 (fetched["license_files"][0], "url")):
                with patch.dict(entry, {field: "a" * 40}), self.assertRaises(BuildError):
                    eisa.check_source(declared, component, fetched)
            component.update(manifest_license_fields(component["license"]))
            for item in component["files"]:
                path = stage / item["target"]
                item.update(path=item["target"], source_url=item["url"],
                            shipped_size=path.stat().st_size, shipped_sha256=sha256_file(path))
                text = path.read_text(encoding="utf-8")
                self.assertEqual(text.count(eisa.MARKER), 1)
                self.assertNotIn("mp.osd_message('", text)
            manifest = {"components": {"eisa01-mpv-scripts": component}}
            metadata = [stage / "manifest.json", stage / "playkit-version.json"]
            for path in metadata:
                write_json(path, manifest)
            eisa.verify_eisa(stage)
            for item in component["files"]:
                for key in ("source_url", "sha256", "size", "shipped_size", "shipped_sha256"):
                    with self.subTest(key=key, script=item["path"]), patch.dict(item, {key: 0}):
                        for path in metadata:
                            write_json(path, manifest)
                        with self.assertRaisesRegex(BuildError, "metadata mismatch"):
                            eisa.verify_eisa(stage)
            for path in metadata:
                write_json(path, manifest)
            write_json(metadata[1], {"components": {}})
            with self.assertRaisesRegex(BuildError, "between package manifests"):
                eisa.verify_eisa(stage)
            write_json(metadata[1], manifest)
            (target / "SimpleBookmark.lua").write_bytes(b"tampered")
            with self.assertRaisesRegex(BuildError, "localized file hashes"):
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


class EisaTemplateTests(unittest.TestCase):
    def test_cached_templates_in_packaged_mpv(self):
        cache = ROOT / ".work/downloads/eisa01-mpv-scripts" / eisa.SCRIPTS
        player = ROOT / "dist/stage" / ("windows-x64/mpv.exe" if os.name == "nt" else "linux-x64/mpv-playkit")
        if not player.is_file() or not all((cache / name).is_file() for name in eisa.ORIGINAL):
            self.skipTest("Requires build.fetch and build.assemble for this platform.")
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            cfg = home / "portable_config"
            for directory in ("playkit", "script-opts"):
                shutil.copytree(ROOT / "config/common" / directory, cfg / directory)
            write_json(cfg / "playkit/en/history.json", english(cfg / "playkit/history.json"))
            (home / eisa.SCRIPTS).mkdir()
            for name in eisa.ORIGINAL:
                shutil.copyfile(cache / name, home / eisa.SCRIPTS / name)
                source = (cache / name).read_bytes()
                for changed in (b"", b':gsub("%%cursor%%", list_cursor)' * 2):
                    with self.assertRaises(BuildError):
                        eisa._adapt(name, source.replace(b':gsub("%%cursor%%", list_cursor)', changed))
            eisa.patch_eisa(home)
            self.assertEqual(eisa._digests(home), eisa.PATCHED)
            env = {**os.environ, "HOME": tmp, "XDG_CONFIG_HOME": tmp, "XDG_CACHE_HOME": tmp,
                   "XDG_DATA_HOME": tmp, "PLAYKIT_EISA_REPLAY": "yes"}
            # Run the actual list and search handlers on the same log files
            # across restarts. The Lua fixture checks the rendered ASS text.
            previous = None
            for code in ("en", "zh-Hans", "zh-Hant", "ja"):
                run_test([player, f"--config-dir={cfg}", "--idle=yes", "--vo=null", "--ao=null",
                          "--load-scripts=no", "--save-position-on-quit=no",
                          f"--script-opts-append=playkit-language={code}",
                          f"--script={ROOT / 'tests/lua/smoke_eisa.lua'}"],
                         cwd=home, env=env, timeout=30, required_output=f"EISA_LANGUAGE_OK {code}")
                logs = {p.name: (p.read_bytes(), p.stat().st_mtime_ns) for p in home.glob("eisa-*-replay.log")}
                self.assertEqual(len(logs), 2)
                if previous is not None:
                    self.assertEqual(logs, previous)
                previous = logs
