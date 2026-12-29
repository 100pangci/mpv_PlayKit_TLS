"""Run the actual PS 5.1 entry points in disposable packages and a mock hive."""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from build.common import ROOT, read_json
from build.i18n import english


CATALOG = ROOT / "config/common/playkit/installer.json"
ROWS = read_json(CATALOG)
PS = ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass"]
PREFERENCE = Path("portable_config/user/data/language.txt")
PROGID = r"Software\Classes\mpv-playkit"
UNINSTALL = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\mpv-playkit"


@unittest.skipUnless(sys.platform == "win32", "requires Windows PowerShell 5.1")
class InstallerLanguageTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name).resolve()
        self.source = self.work / "新包 [日本語] & {0} 50%"
        self.target = self.work / "安装 先 [アプリ] & {0} 75% 🎬"
        self.windows = self.source / "installer/windows"
        self.windows.mkdir(parents=True)
        self.env = dict(os.environ, PLAYKIT_TEST_ROOT=str(self.work), PLAYKIT_TEST_LANGUAGE="en-US",
                        TEST_INSTALLER=str(self.windows))
        self.registry = self.work / "registry.jsonl"
        self.programs = self.work / "Programs/mpv PlayKit"
        self.desktop = self.work / "Desktop"
        self.desktop.mkdir()
        self.main = self.source / "portable_config/playkit/installer.json"
        self.backup = self.main.parent / "en/installer.json"
        self.backup.parent.mkdir(parents=True)
        shutil.copyfile(CATALOG, self.main)
        self.backup.write_text(json.dumps(english(CATALOG)), encoding="utf-8")
        self.save(self.source, "zh-Hans")
        for name in ("mpv.exe", "umpv.exe", "updater/playkit-updater.exe"):
            file = self.source / name
            file.parent.mkdir(exist_ok=True)
            file.touch()

        # Replace only external interfaces in the temporary copies. Redirect
        # paths in addition to mocking the commands, so tests fail closed.
        shutil.copyfile(Path(__file__).with_name("installer_sandbox.ps1"), self.windows / "sandbox.ps1")
        for file in (ROOT / "installer/windows").glob("*.ps1"):
            body = file.read_text(encoding="utf-8-sig")
            body = body.replace("HKCU:", "Fixture:").replace("[Microsoft.Win32.Registry]::CurrentUser", "$null")
            for folder in ("Programs", "Desktop"):
                body = body.replace(f"[Environment]::GetFolderPath('{folder}')",
                                    f"(Join-Path $env:PLAYKIT_TEST_ROOT '{folder}')")
            self.assertNotIn("GetFolderPath", body)
            body = re.sub(r"function (Get-RunningMpv|Invoke-Updater|Send-ShellAssociationChange|"
                          r"Set-RegNone|Set-RegString|Remove-ValueIfPresent) ", r"function Unused-\1 ", body)
            if file.name == "language.ps1":
                body = body.replace("$script:InstallerRoot =", ". (Join-Path $PSScriptRoot 'sandbox.ps1')\n"
                                    "$script:InstallerRoot =")
            (self.windows / file.name).write_text(body, encoding="utf-8-sig")
        shutil.copyfile(ROOT / "installer/windows/install.cmd", self.windows / "install.cmd")

    @staticmethod
    def save(root: Path, value: str | None) -> None:
        path = root / PREFERENCE
        path.parent.mkdir(parents=True, exist_ok=True)
        if value is None:
            path.unlink(missing_ok=True)
        else:
            path.write_text(value, encoding="utf-8")

    def invoke(self, *args: str | Path, error: bool = False, cwd: Path | None = None) -> str:
        result = subprocess.run(args, cwd=cwd or self.windows, env=self.env, timeout=30,
                                capture_output=True, encoding="utf-8", errors="replace")
        if error:
            self.assertNotEqual(result.returncode, 0, result)
            self.assertFalse(self.registry.exists(), "registered despite failed preflight")
            self.assertFalse(self.programs.exists())
            self.assertFalse(list(self.desktop.iterdir()))
            return result.stderr
        self.assertEqual(result.returncode, 0, result)
        return result.stdout

    def entries(self) -> dict[tuple[str, str], str]:
        records = map(json.loads, self.registry.read_text(encoding="utf-8").splitlines())
        values = {(r["path"], r["name"]): r["value"] for r in records}
        self.registry.unlink()
        return values

    def install(self, root: Path, column: int) -> None:
        copy = root != self.source
        dest = ["-InstallDir", root] if copy else []
        self.invoke("cmd.exe", "/d", "/c", "install.cmd", "-Silent", *dest)
        values = self.entries()
        self.assertEqual(values[PROGID, "FriendlyTypeName"], ROWS["media"][column])
        self.assertEqual(values[PROGID + r"\shell\play", "(default)"], ROWS["play"][column])
        self.assertEqual(values[r"Software\Clients\Media\mpv-playkit\Capabilities", "ApplicationDescription"],
                         ROWS["player"][column])
        for kind, key, name in (("*", "play_with", ""), ("Directory", "play_folder", "(default)")):
            verb = fr"Software\Classes\{kind}\shell\mpv-playkit"
            self.assertEqual(values[verb, name], ROWS[key][column])
            self.assertEqual(values[verb + r"\command", name], f'"{root / "mpv.exe"}" "%1"')
        self.assertEqual(values[UNINSTALL, "InstallLocation"], str(root))
        self.assertEqual(values[UNINSTALL, "InstallMode"], "Copy" if copy else "InPlace")
        command = f'-NoProfile -ExecutionPolicy Bypass -File "{root / "installer/windows/uninstall.ps1"}"'
        self.assertEqual(values[UNINSTALL, "UninstallString"], f"powershell.exe {command}")
        link = self.programs / (ROWS["remove_title"][column] + ".lnk")
        self.assertTrue(link.is_file(), list(self.programs.iterdir()))
        self.env["TEST_LINK"] = str(link)
        self.env["TEST_DESKTOP"] = str(self.desktop)
        data = self.invoke(*PS, "-Command", """
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$shell = New-Object -ComObject Shell.Application
$link = $shell.NameSpace([IO.Path]::GetDirectoryName($env:TEST_LINK)).ParseName([IO.Path]::GetFileName($env:TEST_LINK)).GetLink
$player = $shell.NameSpace($env:TEST_DESKTOP).ParseName('mpv PlayKit.lnk').GetLink
@{Arguments=$link.Arguments; Description=$link.Description; WorkingDirectory=$link.WorkingDirectory;
  Player=$player.Path; Directory=$player.WorkingDirectory; Target=[IO.Path]::GetFileName($link.Path)} | ConvertTo-Json -Compress
""")
        self.assertEqual(json.loads(data), {"Arguments": command, "Description": ROWS["remove_title"][column],
                                            "WorkingDirectory": str(root), "Target": "powershell.exe",
                                            "Player": str(root / "mpv.exe"), "Directory": str(root)})

    def test_copy_upgrade_uses_target_preference_and_package_catalog(self) -> None:
        self.save(self.source, "en")
        old = self.target / "portable_config/playkit/installer.json"
        old.parent.mkdir(parents=True)
        old.write_text(json.dumps({key: ["old"] * 4 for key in ROWS}), encoding="utf-8")
        for preference, column in (("ja", 3), ("zh-Hans", 1), ("zh-Hant", 2), ("en", 0)):
            with self.subTest(preference=preference):
                self.save(self.target, preference)
                self.install(self.target, column)
                self.assertEqual((self.target / PREFERENCE).read_text(), preference)
                self.assertEqual(len(list(self.programs.glob("*.lnk"))), 2)

    def test_fresh_copy_and_automatic_or_invalid_target_ignore_source(self) -> None:
        self.install(self.target, 0)
        self.assertFalse((self.target / PREFERENCE).exists())
        self.env["PLAYKIT_TEST_LANGUAGE"] = "ja-JP"
        for preference in ("auto", "", "zh invalid", None):
            with self.subTest(preference=preference):
                self.save(self.target, preference)
                self.install(self.target, 3)
                path = self.target / PREFERENCE
                self.assertEqual(path.read_text() if path.exists() else None, preference)

    def test_in_place_registration_and_uninstall_keep_foreign_links(self) -> None:
        self.programs.mkdir(parents=True)
        foreign = self.programs / "Uninstall mpv PlayKit.lnk"
        foreign.write_bytes(b"private shortcut")
        self.install(self.source, 1)
        self.save(self.source, "ja")
        self.install(self.source, 3)
        self.assertEqual(foreign.read_bytes(), b"private shortcut")
        self.assertFalse((self.programs / (ROWS["remove_title"][1] + ".lnk")).exists())
        self.invoke(*PS, "-File", "uninstall.ps1", "-Silent")
        self.assertEqual(list(self.programs.iterdir()), [foreign])
        self.assertFalse(list(self.desktop.iterdir()))
        self.assertEqual((self.source / PREFERENCE).read_text(), "ja")

    def test_explicit_umpv_directory_controls_registration_and_removal_language(self) -> None:
        self.save(self.target, "ja")
        (self.target / "umpv.exe").touch()
        self.invoke(*PS, "-File", "umpv-register.ps1", "-InstallDir", self.target, "-Silent")
        values = self.entries()
        key = PROGID + ".umpv"
        self.assertEqual(values[key, "(default)"], ROWS["single"][3])
        self.assertEqual(values[key, "FriendlyTypeName"], ROWS["media"][3])
        self.assertEqual(values[key + r"\shell\open\command", "(default)"], f'"{self.target / "umpv.exe"}" "%1"')
        self.assertEqual(values[r"Software\Clients\Media\mpv-playkit-umpv\Capabilities", "ApplicationDescription"],
                         ROWS["single_desc"][3])
        log = self.invoke(*PS, "-File", "umpv-unregister.ps1", "-InstallDir", self.target)
        self.assertIn(ROWS["umpv_removed"][3], log)

    def test_absent_config_in_worker_silent_install_and_launchers(self) -> None:
        shutil.rmtree(self.source / "portable_config")
        worker = ("try { & (Join-Path $env:TEST_INSTALLER 'install.ps1') -GuiWorker } "
                  "catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }")
        for command in ((*PS, "-Command", worker), ("cmd.exe", "/d", "/c", "install.cmd", "-Silent")):
            message = self.invoke(*command, error=True)
            self.assertIn(ROWS["missing_config"][0].format(self.source), message)
            self.assertNotIn("missing_config", message)
        modes = self.source / "installer/modes"
        modes.mkdir()
        for name in ("pure.cmd", "test.cmd", "benchmark.cmd"):
            shutil.copyfile(ROOT / "installer/modes" / name, modes / name)
            message = self.invoke("cmd.exe", "/d", "/c", name, error=True, cwd=modes)
            self.assertIn(ROWS["missing_console"][0].format(self.source), message)
        (self.source / "mpv.exe").unlink()
        self.assertIn(ROWS["missing_mpv"][0].format(self.source),
                      self.invoke(*PS, "-File", "install.ps1", "-Silent", error=True))
        (self.source / "umpv.exe").unlink()
        self.assertIn(ROWS["umpv_missing"][0].format(self.source / "umpv.exe"),
                      self.invoke(*PS, "-File", "umpv-register.ps1", "-Silent", error=True))

    def test_primary_backup_and_independent_startup_errors(self) -> None:
        (self.source / "mpv.exe").unlink()
        key = "missing_mpv"
        backup = "Backup: missing mpv.exe in {0}. Extract the complete package."
        for primary, secondary, expected in (
            (ROWS, None, ROWS[key][1]), (None, {key: backup}, backup), ({}, {key: backup}, backup),
            ({key: ["bad {1}"] * 4}, {key: backup}, backup),
            ({key: ["no path"] * 4}, {key: "{broken"}, ROWS[key][0]),
            ({}, {}, ROWS[key][0]), ("broken", "broken", ROWS[key][0]),
        ):
            with self.subTest(expected=expected):
                for path, data in ((self.main, primary), (self.backup, secondary)):
                    if data is None:
                        path.unlink(missing_ok=True)
                    else:
                        path.write_text("{" if data == "broken" else json.dumps(data), encoding="utf-8")
                message = self.invoke(*PS, "-File", "install.ps1", "-Silent", error=True)
                self.assertIn(expected.format(self.source), message)

    def test_incomplete_registration_resources_stop_before_writes(self) -> None:
        (self.source / "updater/playkit-updater.exe").unlink()
        message = self.invoke(*PS, "-File", "install.ps1", "-Silent", "-InstallDir", self.target, error=True)
        self.assertIn(ROWS["missing_helper"][0].format(self.source), message)
        self.assertFalse(self.target.exists())
        for path in (self.main, self.backup):
            path.write_text("bad", encoding="utf-8")
        for script in ("install.ps1", "umpv-register.ps1"):
            message = self.invoke(*PS, "-File", script, "-Silent", error=True)
            self.assertIn(str(self.main), message)
            self.assertIn("Extract", message)
