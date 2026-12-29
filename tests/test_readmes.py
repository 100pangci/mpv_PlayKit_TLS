"""Check the four repository entry points against the same commands and bindings."""
import re
import unittest

from build.common import ROOT, read_json


EDITIONS = {
    "简体中文": "README.md",
    "繁體中文": "README.zh-Hant.md",
    "English": "README.en.md",
    "日本語": "README.ja.md",
}


class ReadmeTests(unittest.TestCase):
    def test_language_switch_and_links(self):
        for language, filename in EDITIONS.items():
            with self.subTest(filename=filename):
                text = (ROOT / filename).read_text(encoding="utf-8")
                header = text.split("<img", 1)[0]
                for label, path in EDITIONS.items():
                    expected = f"**{label}**" if label == language else f"[{label}]({path})"
                    self.assertIn(expected, header)
                for anchor in ("project-top", "guide-1", "guide-2", "guide-3", "guide-4"):
                    self.assertEqual(text.count(f'name="{anchor}"'), 1)
                    self.assertIn(f'href="#{anchor}"', text)
                for path in re.findall(r'(?:\]\(|src=")([^)"]+)', text):
                    target = path.split("#")[0]
                    if target and "://" not in target:
                        self.assertTrue((ROOT / target).is_file(), target)

    def test_commands_shortcuts_and_privacy_prompts(self):
        def commands(text):
            return [line.strip() for line in text.splitlines()
                    if re.match(r"\s*(?:python -m |--[a-z]|\./mpv-PlayKit-|\$env:)", line)]

        def shortcuts(text):
            return re.findall(r"`((?:Ctrl\+|Alt\+)[A-Za-z0-9+]+|[BK])`", text)

        reference = (ROOT / "README.md").read_text(encoding="utf-8")
        messages = read_json(ROOT / "config/common/playkit/history.json")
        for name in EDITIONS.values():
            with self.subTest(filename=name):
                text = (ROOT / name).read_text(encoding="utf-8")
                self.assertEqual(commands(text), commands(reference))
                self.assertEqual(set(shortcuts(text)), set(shortcuts(reference)))
                for message in messages["privacy_on"] + messages["privacy_off"]:
                    self.assertIn(message, text)
