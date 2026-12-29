import re
import shutil
import tempfile
import unittest
from pathlib import Path

from build import i18n
from build.assemble import LAUNCHER, copy_configuration
from build.common import BuildError, ROOT, read_json, write_json
from build.inputs import input_files
from build.patch_uosc_i18n import SITES, VERSION, patch_uosc_i18n
from build.userstate import write_inventory
from build.verify import LINUX_FORBIDDEN_TOUCH, REQUIRED, WINDOWS_REQUIRED, check_forbidden


class CatalogTests(unittest.TestCase):
    def test_modules_and_installation(self):
        inputs = set(input_files())
        for platform in ("linux-x64", "windows-x64"):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as tmp:
                stage = Path(tmp)
                copy_configuration(stage, platform)
                i18n.prepare(stage)
                i18n.prepare(stage, verify=True)
                write_inventory(stage)
                files = read_json(stage / "playkit-inventory.json")["files"]
                modules = set(i18n.MODULES)
                if platform == "windows-x64":
                    modules.add("touch")
                self.assertEqual(modules | {"menu-index"}, {p.stem for p in (stage / i18n.BASE).glob("*.json")})
                for module in modules:
                    name = module + ".json"
                    system = "windows" if module == "touch" else "common"
                    source = ROOT / "config" / system / "playkit" / name
                    self.assertIn(source, inputs)
                    self.assertEqual(read_json(stage / i18n.BASE / "en" / name), i18n.english(source))
                    self.assertIn("playkit/" + name, files)
                    self.assertIn("playkit/en/" + name, files)
                self.assertNotIn("user/data/language.txt", files)
                self.assertIn("scripts/playkit_language.lua", files)
                self.assertNotIn("scripts/i18n.lua", files)
                self.assertLessEqual(set(i18n.REQUIRED), set(REQUIRED))
                self.assertLessEqual(set(i18n.TOUCH), set(WINDOWS_REQUIRED))
                self.assertLessEqual(set(i18n.TOUCH), set(LINUX_FORBIDDEN_TOUCH))
                for path in ("user/data/language.txt", "user/data/language.txt.123.tmp"):
                    with self.assertRaises(BuildError):
                        check_forbidden("portable_config/" + path)
                write_json(stage / i18n.BASE / "en/menu.json", {})
                with self.assertRaises(BuildError):
                    i18n.prepare(stage, verify=True)

    def test_invalid_catalogs(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "test.json"
            source = "Opening %s (%d%%) ${filename} {0}"
            for wrong in ("", "%d %s %% ${filename} {0}", "%s %d% ${filename} {0}",
                          "%s %d%% ${path} {0}", "%s %d%% ${filename}", None):
                write_json(path, {"open": [source, source, source, wrong]})
                with self.assertRaises(BuildError):
                    i18n.english(path)
            write_json(path, {"open": [source] * 3})
            with self.assertRaises(BuildError):
                i18n.english(path)

    def test_all_menu_paths_and_tools(self):
        common = ROOT / "config/common"
        index = i18n.menu_index(common)
        self.assertEqual(len(index["controls"]), 3)
        for key, title in (("uosc", "工具"), ("native", "工具 (&T)")):
            sub = index[key][title]["界面语言 / Language"]
            self.assertEqual(list(sub), ["跟随系统 / Auto", "简体中文", "繁體中文", "English", "日本語"])
            self.assertEqual(list(sub.values()), ["script-message-to playkit_language choose " + code
                                                  for code in ("auto", "zh-Hans", "zh-Hant", "en", "ja")])
        self.assertEqual(index["native"]["导航 (&N)"]["播放列表 (&P)"], "$playlist")
        self.assertEqual(index["native"]["退出mpv (&Q)"], "quit")
        self.assertIn("script-message-to playkit_language reset-view",
                      (common / "input.conf").read_text(encoding="utf-8"))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(common, root, dirs_exist_ok=True)
            rows = read_json(root / "playkit/menu.json")
            rows.pop("播放")
            write_json(root / "playkit/menu.json", rows)
            with self.assertRaisesRegex(BuildError, "missing menu label"):
                i18n.menu_index(root)

    def test_lua_call_sites_and_media_preferences(self):
        for file, module in (("scripts/local/input_plus.lua", "local"),
                             ("scripts/local/screenshot_tools.lua", "local"),
                             ("scripts/local/pip.lua", "local"),
                             ("scripts/local/thumbfast.lua", "local"),
                             ("scripts/local/save_global_props.lua", "local"),
                             ("updater/update-check.lua", "update")):
            keys = re.findall(r"""\bt\(\s*["']([^"']+)["']""", (ROOT / file).read_text(encoding="utf-8"))
            self.assertTrue(keys, file)
            self.assertLessEqual(set(keys), read_json(ROOT / "config/common/playkit" / (module + ".json")).keys())
        self.assertIn('PLAYKIT_LC_MESSAGES="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"',
                      LAUNCHER.split("export LC_ALL=")[0])
        config = (ROOT / "config/common/mpv.conf").read_text(encoding="utf-8")
        for name in ("alang", "slang"):
            self.assertIn(name + "=chs,sc,zh-cn,chi,zh,zh-tw,cht,zho,ze,eng\n", config)
        self.assertIn("languages=slang,zh-hans,zh,en\n",
                      (ROOT / "config/common/script-opts/uosc.conf").read_text(encoding="utf-8"))


class UoscHookTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.stage = Path(tmp.name)
        self.root = self.stage / "portable_config/scripts/uosc"
        self.sources = {}
        for name, pairs in SITES.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            version = f"local uosc_version = '{VERSION}'\n" if name == "main.lua" else ""
            self.sources[name] = version + "\n".join(old for old, _ in pairs)
            path.write_text(self.sources[name], encoding="utf-8")

    def test_repeated_and_partial(self):
        patch_uosc_i18n(self.stage)
        original = {name: (self.root / name).read_bytes() for name in SITES}
        patch_uosc_i18n(self.stage)
        patch_uosc_i18n(self.stage, verify=True)
        self.assertEqual(original, {name: (self.root / name).read_bytes() for name in SITES})
        for name in SITES:
            path = self.root / name
            path.write_text(self.sources[name], encoding="utf-8")
            with self.assertRaisesRegex(BuildError, "partial"):
                patch_uosc_i18n(self.stage)
            path.write_bytes(original[name] + SITES[name][0][0].encode())
            with self.assertRaises(BuildError):
                patch_uosc_i18n(self.stage)
            path.write_bytes(original[name])

    def test_no_writes_on_missing_or_duplicate_anchors(self):
        for name, pairs in SITES.items():
            path = self.root / name
            for old, _ in pairs:
                for replacement in ("", old + old):
                    path.write_text(self.sources[name].replace(old, replacement), encoding="utf-8")
                    with self.subTest(file=name, anchor=old), self.assertRaises(BuildError):
                        patch_uosc_i18n(self.stage)
                    path.write_text(self.sources[name], encoding="utf-8")
                    self.assertEqual(self.sources["main.lua"], (self.root / "main.lua").read_text("utf-8"))
