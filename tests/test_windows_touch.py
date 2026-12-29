from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from build import userstate, verify
from build.assemble import copy_configuration
from build.common import BuildError, ROOT
from build.inputs import compute_inputs_hash, input_files
from build.patch_uosc import (
    MARKER as SCALE_MARKER,
    OBSERVER_ANCHOR,
    SCALE_ANCHOR,
    patch_uosc,
)
from build.patch_uosc_touch import (
    CURSOR_ALLOW_AUTOHIDE_ANCHOR,
    CURSOR_AUTOHIDE_ANCHOR,
    CURSOR_CREATE_ANCHOR,
    CURSOR_FORWARD_ANCHOR,
    CURSOR_MOUSE_ANCHOR,
    CURSOR_TOUCH_ANCHOR,
    CURSOR_TRIGGER_ANCHOR,
    ELEMENT_VISIBILITY_ANCHOR,
    ELEMENTS_PROXIMITY_ANCHOR,
    MAIN_LOADER_ANCHOR,
    MODULE_DIR,
    TIMELINE_THUMB_ANCHOR,
    TOUCH_FILES,
    TOUCH_MARKER,
    TOUCH_MODULES,
    TOUCH_TAG,
    UOSC_CURSOR,
    UOSC_ELEMENT,
    UOSC_ELEMENTS,
    UOSC_MAIN,
    UOSC_TIMELINE,
    UOSC_TOUCH_PATCHED_FILES,
    install_touch_modules,
    patch_uosc_touch,
)

CONFIG = ROOT / "config" / "windows" / "script-opts" / "playkit_touch.conf"
COMMON_CONFIG = ROOT / "config" / "common" / "script-opts" / "playkit_touch.conf"
TOUCH_SOURCE = ROOT / "scripts" / "windows" / "touch"


def parse_options(path: Path) -> dict[str, str]:
    options: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            continue
        key, value = stripped.split("=", 1)
        options[key.strip()] = value.strip()
    return options


def fixture_texts() -> dict[str, str]:
    main = (
        "--[[ uosc | https://github.com/tomasklaen/uosc ]]\n"
        "local uosc_version = '5.13.0'\n\n"
        "function update_display_dimensions()\n"
        + SCALE_ANCHOR
        + "\nend\n"
        + OBSERVER_ANCHOR
        + "\n"
        + MAIN_LOADER_ANCHOR
    )
    cursor = (
        CURSOR_TRIGGER_ANCHOR
        + "\nend\n\n"
        + CURSOR_FORWARD_ANCHOR
        + "\nend\n\n"
        + CURSOR_AUTOHIDE_ANCHOR
        + "\n\n"
        + CURSOR_CREATE_ANCHOR
        + "\n\n"
        + CURSOR_MOUSE_ANCHOR
        + "\n\n"
        + CURSOR_TOUCH_ANCHOR
        + "\n\n"
        + CURSOR_ALLOW_AUTOHIDE_ANCHOR
        + "\n"
    )
    element = (
        "function Element:get_visibility()\n"
        + "\tif false then return 0 end\n"
        + ELEMENT_VISIBILITY_ANCHOR
        + "\n"
    )
    elements = (
        "function Elements:update_proximities()\n"
        + "\tfor _, element in self:ipairs() do\n"
        + ELEMENTS_PROXIMITY_ANCHOR
        + "\n"
        + "\tend\nend\n"
    )
    return {
        UOSC_MAIN: main,
        UOSC_CURSOR: cursor,
        UOSC_ELEMENT: element,
        UOSC_ELEMENTS: elements,
        UOSC_TIMELINE: TIMELINE_THUMB_ANCHOR + " then return true end\n",
    }


def make_uosc_fixture(stage: Path) -> dict[str, Path]:
    files: dict[str, Path] = {}
    for relative, text in fixture_texts().items():
        path = stage / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8", newline="\n")
        files[relative] = path
    portable = stage / "portable_config"
    config = portable / "script-opts" / "playkit_touch.conf"
    config.parent.mkdir(parents=True, exist_ok=True)
    config.write_bytes(CONFIG.read_bytes())
    return files


class TouchConfigAndSourceTests(unittest.TestCase):
    def test_config_lives_only_in_windows_tree_with_documented_defaults(self) -> None:
        self.assertTrue(CONFIG.is_file(), CONFIG)
        self.assertFalse(COMMON_CONFIG.exists(), COMMON_CONFIG)
        options = parse_options(CONFIG)
        expected = {
            "enabled": "yes",
            "touch_scale": "1.4",
            "auto_hide_ms": "3000",
            "gesture_deadzone": "12",
            "axis_ratio": "1.25",
            "mouse_threshold": "6",
            "mouse_echo_ms": "120",
            "double_tap_ms": "280",
            "double_tap_seek": "10",
            "hold_ms": "450",
            "hold_speed": "2.0",
            "seek_ratio": "0.10",
            "seek_min_seconds": "30",
            "seek_max_seconds": "600",
            "preview": "yes",
            "pinch": "yes",
            "debug": "no",
        }
        self.assertEqual(options, expected)
        text = CONFIG.read_text(encoding="utf-8")
        self.assertIn("enabled=no", text)
        self.assertIn("重启", text)
        self.assertIn("user/patches", text)

    def test_three_modules_are_present_original_and_self_contained(self) -> None:
        self.assertEqual(
            sorted(path.name for path in TOUCH_SOURCE.glob("*.lua")),
            ["adapter.lua", "gestures.lua", "hud.lua"],
        )
        for name in TOUCH_MODULES:
            text = (TOUCH_SOURCE / name).read_text(encoding="utf-8")
            self.assertIn("Newly authored for mpv_PlayKit", text, name)
            for forbidden in ("os.execute", "io.popen", "io.open", "os.remove", "os.rename"):
                self.assertNotIn(forbidden, text, f"{name}: {forbidden}")
            self.assertNotIn('name%s*=%s*["\']subprocess["\']', text, name)
        gestures = (TOUCH_SOURCE / "gestures.lua").read_text(encoding="utf-8")
        self.assertNotIn('require "mp"', gestures)
        self.assertNotIn("require('mp')", gestures)
        self.assertNotIn("mp.command", gestures)
        adapter = (TOUCH_SOURCE / "adapter.lua").read_text(encoding="utf-8")
        self.assertIn('read_options', adapter)
        self.assertIn('"playkit_touch"', adapter)
        self.assertIn('"lib.playkit_touch.gestures"', adapter)
        self.assertIn('"lib.playkit_touch.hud"', adapter)
        self.assertIn("native-touch", adapter)
        self.assertIn("input-touch-emulate-mouse", adapter)
        self.assertIn('playkit-touch-status', adapter)

    def test_no_startup_override_of_native_touch_in_config(self) -> None:
        for path in (
            ROOT / "config" / "common" / "mpv.conf",
            ROOT / "config" / "windows" / "platform.conf",
            ROOT / "config" / "linux" / "platform.conf",
        ):
            text = path.read_text(encoding="utf-8")
            self.assertNotRegex(text, r"(?m)^\s*(native-touch|input-touch-emulate-mouse)\s*=", str(path))

    def test_input_hash_includes_windows_touch_sources(self) -> None:
        names = {
            str(path.relative_to(ROOT)).replace("\\", "/")
            for path in input_files()
        }
        for relative in (
            "scripts/windows/touch/gestures.lua",
            "scripts/windows/touch/adapter.lua",
            "scripts/windows/touch/hud.lua",
            "config/windows/script-opts/playkit_touch.conf",
            "build/patch_uosc_touch.py",
        ):
            self.assertIn(relative, names)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "scripts" / "windows" / "touch").mkdir(parents=True)
            lua = root / "scripts" / "windows" / "touch" / "adapter.lua"
            lua.write_text("return 1\n", encoding="utf-8")
            first = compute_inputs_hash(root)
            lua.write_text("return 2\n", encoding="utf-8")
            second = compute_inputs_hash(root)
            self.assertNotEqual(first, second)


class TouchPatchTests(unittest.TestCase):
    def _stage(self, temporary: str) -> tuple[Path, dict[str, Path]]:
        stage = Path(temporary)
        files = make_uosc_fixture(stage)
        patch_uosc(stage)
        return stage, files

    def test_windows_patch_is_applied_after_scale_and_is_idempotent(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage, files = self._stage(temporary)
            main_before = files[UOSC_MAIN].read_text(encoding="utf-8")
            self.assertIn(SCALE_MARKER, main_before)
            self.assertNotIn(TOUCH_MARKER, main_before)
            install_touch_modules(stage)
            patch_uosc_touch(stage)
            for relative in UOSC_TOUCH_PATCHED_FILES:
                text = (stage / relative).read_text(encoding="utf-8")
                self.assertIn(TOUCH_TAG, text, relative)
            main = (stage / UOSC_MAIN).read_text(encoding="utf-8")
            self.assertIn("state.base_scale", main)
            self.assertIn("playkit_touch_runtime", main)
            self.assertIn("lib/playkit_touch.adapter", main)
            self.assertIn("state.platform == 'windows'", main)
            self.assertIn("pcall(require", main)
            for name in TOUCH_MODULES:
                self.assertTrue((stage / MODULE_DIR / name).is_file(), name)
            self.assertEqual(
                sorted(path.name for path in (stage / MODULE_DIR).iterdir()),
                sorted(TOUCH_MODULES),
            )
            snapshot = {
                relative: (stage / relative).read_bytes()
                for relative in UOSC_TOUCH_PATCHED_FILES
            }
            patch_uosc_touch(stage)
            for relative, data in snapshot.items():
                self.assertEqual((stage / relative).read_bytes(), data, relative)

    def test_timeline_thumbnail_anchor_is_checked_before_writing(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage, files = self._stage(temporary)
            path = files[UOSC_TIMELINE]
            path.write_text("upstream changed", encoding="utf-8")
            before = {k: v.read_bytes() for k, v in files.items()}
            with self.assertRaisesRegex(BuildError, "timeline-touch-thumbnail"):
                patch_uosc_touch(stage)
            self.assertEqual(before, {k: v.read_bytes() for k, v in files.items()})

    def test_scale_marker_does_not_skip_touch_patch(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage, _ = self._stage(temporary)
            main = (stage / UOSC_MAIN).read_text(encoding="utf-8")
            # The existing generic marker is present but must not short-circuit.
            self.assertIn("-- Modified by mpv PlayKit", main)
            self.assertNotIn("-- Modified by mpv PlayKit touch integration", main)
            patch_uosc_touch(stage)
            patched = (stage / UOSC_MAIN).read_text(encoding="utf-8")
            self.assertEqual(patched.count(TOUCH_TAG), 2)

    def test_missing_anchor_names_file_version_site_and_writes_nothing(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage, files = self._stage(temporary)
            main_unpatched = files[UOSC_MAIN].read_text(encoding="utf-8")
            cursor = files[UOSC_CURSOR].read_text(encoding="utf-8")
            cursor = cursor.replace(CURSOR_TOUCH_ANCHOR, "-- upstream moved this block\n")
            files[UOSC_CURSOR].write_text(cursor, encoding="utf-8")
            with self.assertRaises(BuildError) as context:
                patch_uosc_touch(stage)
            message = str(context.exception)
            self.assertIn("5.13.0", message)
            self.assertIn(UOSC_CURSOR, message)
            self.assertIn("touch-pos-hook", message)
            self.assertEqual(files[UOSC_MAIN].read_text(encoding="utf-8"), main_unpatched)
            self.assertNotIn(TOUCH_MARKER, files[UOSC_CURSOR].read_text(encoding="utf-8"))

    def test_duplicate_anchor_fails_before_write(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage, files = self._stage(temporary)
            elements = files[UOSC_ELEMENTS].read_text(encoding="utf-8")
            elements = elements.replace(
                ELEMENTS_PROXIMITY_ANCHOR,
                ELEMENTS_PROXIMITY_ANCHOR + "\n" + ELEMENTS_PROXIMITY_ANCHOR,
            )
            files[UOSC_ELEMENTS].write_text(elements, encoding="utf-8")
            main_before = files[UOSC_MAIN].read_text(encoding="utf-8")
            with self.assertRaises(BuildError) as context:
                patch_uosc_touch(stage)
            message = str(context.exception)
            self.assertIn("5.13.0", message)
            self.assertIn(UOSC_ELEMENTS, message)
            self.assertIn("elements-proximity", message)
            self.assertIn("appears 2 times", message)
            self.assertEqual(files[UOSC_MAIN].read_text(encoding="utf-8"), main_before)

    def test_partial_same_file_application_fails_loudly(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage, files = self._stage(temporary)
            patch_uosc_touch(stage)
            cursor = files[UOSC_CURSOR].read_text(encoding="utf-8")
            from build.patch_uosc_touch import CURSOR_FORWARD_REPLACEMENT

            patched_cursor = cursor.replace(CURSOR_FORWARD_REPLACEMENT, "")
            self.assertNotEqual(patched_cursor, cursor)
            files[UOSC_CURSOR].write_text(patched_cursor, encoding="utf-8")
            with self.assertRaises(BuildError) as context:
                patch_uosc_touch(stage)
            message = str(context.exception)
            self.assertIn("5.13.0", message)
            self.assertIn(UOSC_CURSOR, message)
            self.assertIn("trigger-no-mouse-forward", message)

    def test_partial_cross_file_application_fails_loudly(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage, files = self._stage(temporary)
            main_scale_only = files[UOSC_MAIN].read_text(encoding="utf-8")
            patch_uosc_touch(stage)
            files[UOSC_MAIN].write_text(main_scale_only, encoding="utf-8")
            with self.assertRaises(BuildError) as context:
                patch_uosc_touch(stage)
            message = str(context.exception)
            self.assertIn("5.13.0", message)
            self.assertIn("partially applied", message)
            self.assertIn(UOSC_MAIN, message)

    def test_patch_requires_scale_patch_first(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary)
            make_uosc_fixture(stage)
            with self.assertRaises(BuildError) as context:
                patch_uosc_touch(stage)
            self.assertIn("5.13.0", str(context.exception))
            self.assertIn("patch_uosc", str(context.exception))


class PlatformIsolationTests(unittest.TestCase):
    def _assemble_fixture(self, stage: Path, platform: str) -> None:
        # Real repository configs plus minimal anchor fixtures for uosc.
        copy_configuration(stage, platform)
        portable = stage / "portable_config"
        for relative, text in fixture_texts().items():
            path = stage / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8", newline="\n")
        patch_uosc(stage)
        if platform == "windows-x64":
            install_touch_modules(stage)
            patch_uosc_touch(stage)
        # Windows config is copied by copy_configuration; Linux never gets it.
        if platform == "windows-x64":
            self.assertTrue((portable / "script-opts" / "playkit_touch.conf").is_file())
        else:
            self.assertFalse((portable / "script-opts" / "playkit_touch.conf").exists())

    def test_windows_assembly_contains_exit_entry_modules_and_config_once(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary) / "stage"
            self._assemble_fixture(stage, "windows-x64")
            portable = stage / "portable_config"
            module_dir = portable / "scripts" / "uosc" / "lib" / "playkit_touch"
            self.assertEqual(
                sorted(path.name for path in module_dir.iterdir()),
                sorted(TOUCH_MODULES),
            )
            config = portable / "script-opts" / "playkit_touch.conf"
            self.assertEqual(
                len(list(portable.rglob("playkit_touch.conf"))),
                1,
                "config must appear exactly once",
            )
            self.assertEqual(
                len(list(portable.rglob("adapter.lua"))),
                1,
                "adapter entry must appear exactly once",
            )
            for relative in UOSC_TOUCH_PATCHED_FILES:
                text = (stage / relative).read_text(encoding="utf-8")
                self.assertIn(TOUCH_TAG, text, relative)
            main = (stage / UOSC_MAIN).read_text(encoding="utf-8")
            self.assertIn(SCALE_MARKER, main)
            self.assertIn("state.base_scale", main)
            for target in TOUCH_FILES:
                self.assertIn(target, verify.WINDOWS_REQUIRED)
                self.assertTrue((stage / target).is_file(), target)

    def test_linux_assembly_has_no_touch_modules_listeners_markers_or_config(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary) / "stage"
            self._assemble_fixture(stage, "linux-x64")
            portable = stage / "portable_config"
            self.assertFalse(
                (portable / "scripts" / "uosc" / "lib" / "playkit_touch").exists()
            )
            self.assertFalse((portable / "script-opts" / "playkit_touch.conf").exists())
            for relative in UOSC_TOUCH_PATCHED_FILES:
                text = (stage / relative).read_text(encoding="utf-8")
                self.assertNotIn(TOUCH_MARKER, text, relative)
                self.assertNotIn("playkit_touch", text, relative)
            main = (stage / UOSC_MAIN).read_text(encoding="utf-8")
            self.assertIn(SCALE_MARKER, main)
            self.assertIn("local user_scale = options.scale", main)
            self.assertNotIn("state.base_scale", main)
            for target in TOUCH_FILES:
                self.assertIn(target, verify.LINUX_FORBIDDEN_TOUCH)
                self.assertFalse((stage / target).exists(), target)


class UserPatchAndVerificationContractTests(unittest.TestCase):
    def test_touch_config_is_a_managed_user_patchable_official_file(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary)
            portable = stage / "portable_config"
            portable.mkdir(parents=True)
            for name in ("mpv.conf", "input.conf", "profiles.conf", "platform.conf"):
                (portable / name).write_text("test=1\n", encoding="utf-8")
            (portable / "script-opts").mkdir()
            (portable / "script-opts" / "playkit_touch.conf").write_bytes(CONFIG.read_bytes())
            self.assertIn(
                "script-opts/playkit_touch.conf",
                userstate.managed_configs(portable),
            )
            userstate.write_package_state(stage, "2026.11", "windows-x64", "2026-01-01T00:00:00Z")
            userstate.write_inventory(stage)
            state = userstate.read_state(stage)
            self.assertIn("script-opts/playkit_touch.conf", state["official"])
            self.assertEqual(state["official"], state["generated"])
            self.assertTrue(
                (portable / ".playkit" / "official" / "script-opts" / "playkit_touch.conf").is_file()
            )
            self.assertEqual(
                (portable / ".playkit" / "official" / "script-opts" / "playkit_touch.conf").read_bytes(),
                CONFIG.read_bytes(),
            )
            userstate.verify_package_state(stage, "2026.11", "windows-x64")

    def test_windows_verify_gates_require_touch_files(self) -> None:
        self.assertIn("portable_config/script-opts/playkit_touch.conf", verify.WINDOWS_REQUIRED)
        for target in TOUCH_FILES:
            self.assertIn(target, verify.WINDOWS_REQUIRED)
        self.assertNotIn("portable_config/script-opts/playkit_touch.conf", verify.LINUX_REQUIRED)
        self.assertNotIn(MODULE_DIR, verify.LINUX_REQUIRED)

    def test_docs_describe_windows_only_touch_and_no_longer_claim_main_only_patch(self) -> None:
        docs = (ROOT / "docs" / "windows-touch.md").read_text(encoding="utf-8")
        for marker in (
            "5 分钟", "100%", "125%", "150%", "200%", "触控锁", "回退", "enabled=no",
            "debug=yes", "Windows", "Linux",
        ):
            self.assertIn(marker, docs)
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        self.assertIn("触控", readme)
        third_party = (ROOT / "THIRD_PARTY.md").read_text(encoding="utf-8")
        self.assertIn("playkit_touch", third_party)
        self.assertNotIn("其他文件保持上游", third_party)
        architecture = (ROOT / "docs" / "architecture.md").read_text(encoding="utf-8")
        self.assertIn("Windows 触控", architecture)
        upstreams = (ROOT / "docs" / "upstreams.md").read_text(encoding="utf-8")
        self.assertNotIn("只修改\n  `portable_config/scripts/uosc/main.lua`", upstreams)


class LuaReplayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        mpv = os.environ.get("MPV_TEST_BINARY")
        if not mpv:
            mpv = shutil.which("mpv") or shutil.which("mpv.com") or shutil.which("luajit") or shutil.which("lua")
        if not mpv and os.name == "nt":
            candidates = sorted((ROOT / ".work").glob("review-mpv*/mpv.exe")) if (ROOT / ".work").is_dir() else []
            if candidates:
                mpv = str(candidates[-1])
        cls.runner = mpv
        cls.lua = mpv if mpv and Path(mpv).name.lower().removesuffix(".exe") in {"luajit", "lua"} else None

    def test_production_lua_replay_suite_passes(self) -> None:
        if not self.runner:
            self.skipTest("mpv/lua runtime is not available for the production Lua replay suite")
        env = {
            **os.environ,
            "PLAYKIT_TEST_ROOT": str(ROOT),
            "PLAYKIT_TOUCH_MODULE_DIR": str(TOUCH_SOURCE),
        }
        if self.lua:
            command = [self.runner, str(ROOT / "tests" / "lua" / "test_touch.lua")]
        else:
            command = [
                self.runner, "--no-config", "--vo=null", "--no-audio", "--force-window=no",
                "--load-scripts=no", "--idle=yes", f"--script={ROOT / 'tests' / 'lua' / 'test_touch.lua'}",
                "--msg-level=all=info",
            ]
        result = subprocess.run(
            command,
            cwd=str(ROOT),
            env=env,
            text=True,
            encoding="utf-8",
            errors="replace",
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=120,
        )
        output = (result.stdout or "") + (result.stderr or "")
        self.assertEqual(
            result.returncode,
            0,
            f"Lua touch tests failed ({result.returncode}):\n{output[-6000:]}",
        )
        self.assertIn("touch Lua tests passed", output)


if __name__ == "__main__":
    unittest.main()
