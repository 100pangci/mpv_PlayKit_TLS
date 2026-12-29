"""Coverage for the native tools and the UI messages they return to mpv."""
from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from build.common import ROOT, read_json
from build.i18n import english


CATALOG = ROOT / "config/common/playkit"
WINDOWS = ROOT / "installer/windows"


class NativeLanguageTests(unittest.TestCase):
    def test_helper_ids_and_formatting(self) -> None:
        catalog = english(CATALOG / "helper.json")
        source = "\n".join(
            file.read_text(encoding="utf-8")
            for file in (ROOT / "updater/helper/src").rglob("*.rs")
        )
        keys = set(re.findall(r'"((?:error|status|umpv|cli|warning)\.[a-z_]+)"', source))
        keys.difference_update({"umpv.conf", "umpv.sock"})  # configuration and socket names
        self.assertEqual(keys, catalog.keys())
        for key, text in catalog.items():
            # The Rust formatter accepts only literal %% and string %s.
            self.assertNotIn("%", re.sub(r"%(?:s|%)", "", text), key)
            if key.startswith("error."):
                self.assertNotIn("%s", text, key)
        checker = (ROOT / "updater/update-check.lua").read_text(encoding="utf-8")
        calls = set(re.findall(r'\bt\("([a-z_]+)"', checker))
        self.assertEqual(calls | {"notice_manual", "notice"}, english(CATALOG / "update.json").keys())

    def test_installer_coverage(self) -> None:
        rows = read_json(CATALOG / "installer.json")
        keys = {"benchmark"}
        for file in WINDOWS.glob("*.ps1"):
            source = file.read_text(encoding="utf-8-sig")
            keys.update(re.findall(r"Get-PlayKitText '([a-z_]+)'", source))
            if not source.isascii():
                self.assertTrue(file.read_bytes().startswith(b"\xef\xbb\xbf"), file.name)
        self.assertEqual(keys, rows.keys())
        for key, row in rows.items():
            for text in row:
                self.assertEqual(sorted(re.findall(r"\{\d+\}", row[0])),
                                 sorted(re.findall(r"\{\d+\}", text)), key)
        for text in rows["benchmark"]:
            self.assertIn("${filename}", text)

    @unittest.skipUnless(sys.platform == "win32", "requires Windows PowerShell 5.1")
    def test_windows_installer_language_and_output(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "安装 [日本語] & media"
            lang = root / "installer/windows/language.ps1"
            lang.parent.mkdir(parents=True)
            shutil.copyfile(WINDOWS / lang.name, lang)
            cfg = root / "portable_config"
            (cfg / "user/data").mkdir(parents=True)
            (cfg / "playkit/en").mkdir(parents=True)
            shutil.copyfile(CATALOG / "installer.json", cfg / "playkit/installer.json")
            (cfg / "playkit/en/installer.json").write_text(
                json.dumps(english(CATALOG / "installer.json")), encoding="utf-8"
            )
            # Load only the translation module. No installer entry points, real
            # shortcuts, registration or system language settings are changed.
            probe = root / "probe.ps1"
            probe.write_text(
                r"""
param([string]$Language)
$ErrorActionPreference = 'Stop'
. $Language
$path = Join-Path $PSScriptRoot 'portable_config\user\data\language.txt'
function Get-PlayKitUserLanguages { return @('fr-FR', 'ja-JP', 'en-US') }
foreach ($sample in @(
    @('auto', 'ja'), @('bad', 'ja'), @('', 'ja'), @('ja_JP.UTF-8', 'ja'),
    @('zh_HK@../ja', 'ja'), @('en.utf 8', 'ja'), @('zh.UTF-8/foo', 'ja'),
    @('zh-Hant-CN', 'zh-Hant'), @('zh-Hans-HK', 'zh-Hans'), @('zh_TW.UTF-8', 'zh-Hant'),
    @('zh_MO', 'zh-Hant'), @('zh_SG', 'zh-Hans'), @('en_GB', 'en')
)) {
    [IO.File]::WriteAllText($path, $sample[0])
    if ((Resolve-PlayKitLanguage $path) -ne $sample[1]) { throw "Mapping $sample failed" }
}
function Get-PlayKitUserLanguages { return @('fr', 'de') }
[IO.File]::WriteAllText($path, 'auto')
if ((Resolve-PlayKitLanguage $path) -ne 'en') { throw 'No English fallback' }
foreach ($script:PlayKitColumn in 0..3) {
    Get-PlayKitText 'title'
    Get-PlayKitText 'updater_exit' 70 'C:\media\{0} %s'
    if (((Get-PlayKitText 'remove_title') + '.lnk') -ne $script:UninstallLinks[$script:PlayKitColumn]) {
        throw 'Uninstall shortcut mismatch'
    }
}
$script:InstallerText = @{}
Get-PlayKitText 'title'
""",
                encoding="ascii",
            )
            result = subprocess.run(
                ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                 "-File", str(probe), str(lang)],
                capture_output=True, timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            lines = result.stdout.decode("utf-8").splitlines()
            self.assertEqual(lines[::2], ["mpv PlayKit Setup", "mpv PlayKit 安装程序",
                                          "mpv PlayKit 安裝程式", "mpv PlayKit セットアップ",
                                          "mpv PlayKit Setup"])
            for line in lines[1::2]:
                self.assertIn(r"C:\media\{0} %s", line)
                self.assertIn("70", line)
