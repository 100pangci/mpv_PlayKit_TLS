from __future__ import annotations

import hashlib
import io
import json
import re
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

from build.common import ROOT, load_manifests, package_filename, read_json, sha256_file
from build.decide import compact_components, release_components
from build.extract import DEFAULT_REMOVED_HOOKS, find_squashfs_offset, hook_is_removed
from build.inputs import compute_inputs_hash, input_files
from build.release import checksum_lines
from build.upstream import StrictFormat, lock_hash, render
from build.version import compare_versions, next_release_version, parse_release_version


class ManifestTests(unittest.TestCase):
    def test_manifests_load(self) -> None:
        project, components = load_manifests()
        self.assertEqual(project["repository"], "100pangci/mpv_PlayKit_TLS")
        self.assertIn("mpv-windows", components)
        self.assertIn("mpv-linux", components)
        self.assertIn("uosc", components)
        self.assertIn("lxgw-wenkai-mono-lite", components)
        for identifier in (
            "anime4k-v4",
            "anime4k-gan",
            "acnet",
            "artcnn",
            "cunny",
            "aiupscale",
            "mpv-prescalers",
            "chroma_from_luma_prediction",
            "joint_bilateral",
            "pixel_clipper",
            "an3223-denoise",
            "adaptive-sharpen-lite",
            "fsrcnnx",
        ):
            self.assertIn(identifier, components)
        self.assertNotIn("k7-modernanime", components)

    def test_raw_files_allow_scripts_and_options_only(self) -> None:
        from build.common import BuildError, validate_raw_target

        self.assertEqual(
            validate_raw_target(
                "scripts/SimpleHistory.lua",
                "portable_config/scripts/SimpleHistory.lua",
                "demo",
            ),
            "script",
        )
        self.assertEqual(
            validate_raw_target(
                "config/example.conf",
                "portable_config/script-opts/example.conf",
                "demo",
            ),
            "script-opt",
        )
        self.assertEqual(
            validate_raw_target(
                "shaders/demo.glsl",
                "portable_config/shaders/Demo/demo.glsl",
                "demo",
                shader_only=True,
            ),
            "shader",
        )
        # A raw component may not escape into assets, subdirectories owned by
        # another component, or a mismatched extension.
        for source, target in (
            ("scripts/demo.lua", "portable_config/scripts/uosc/demo.lua"),
            ("scripts/demo.lua", "portable_config/scripts/demo.conf"),
            ("scripts/demo.lua", "portable_config/fonts/demo.lua"),
            ("scripts/demo.lua", "../demo.lua"),
            ("scripts/demo.lua", "portable_config/scripts/./demo.lua"),
            ("scripts/demo.glsl", "portable_config/scripts/demo.lua"),
            ("config/demo.conf", "portable_config/scripts/demo.conf"),
        ):
            with self.assertRaises(BuildError, msg=f"{source} -> {target}"):
                validate_raw_target(source, target, "demo")
        # Shader sources are exclusive to shaders.yml: other manifests may
        # only declare Lua scripts and script-opts, even when the target
        # looks like a valid shader destination.
        for shader_only, source, target in (
            (False, "shaders/demo.glsl", "portable_config/shaders/Demo/demo.glsl"),
            (False, "shaders/demo.hook", "portable_config/shaders/demo.glsl"),
            (True, "scripts/demo.lua", "portable_config/scripts/demo.lua"),
            (True, "config/demo.conf", "portable_config/script-opts/demo.conf"),
        ):
            with self.assertRaises(BuildError, msg=f"{source} -> {target}"):
                validate_raw_target(source, target, "demo", shader_only=shader_only)
        # Unknown source types are rejected by load_manifests with a message
        # that names the supported extensions.
        self.assertIsNone(
            validate_raw_target(
                "scripts/demo.txt", "portable_config/scripts/demo.lua", "demo"
            )
        )

        _, components = load_manifests()
        history = components["eisa01-mpv-scripts"]
        self.assertEqual(history["kind"], "raw-files")
        self.assertEqual(history["license"]["spdx"], "BSD-2-Clause")
        self.assertEqual(
            {item["target"] for item in history["files"]},
            {
                "portable_config/scripts/SimpleHistory.lua",
                "portable_config/scripts/SimpleBookmark.lua",
            },
        )

    def test_license_files_have_spdx(self) -> None:
        _, components = load_manifests()
        labels = {}
        for identifier, component in components.items():
            for item in component["license"]["files"]:
                self.assertTrue(item.get("license"), f"{identifier}/{item.get('path')}")
                labels[(identifier, item["path"])] = item["license"]
        self.assertEqual(labels[("mpv-windows", "LICENSE.GPL")], "GPL-2.0-or-later")
        self.assertEqual(labels[("mpv-windows", "LICENSE.LGPL")], "LGPL-2.1-or-later")
        self.assertEqual(labels[("uosc", "LICENSE.LGPL")], "LGPL-2.1-or-later")
        self.assertEqual(labels[("uosc", "Material-Icons-Apache-2.0.txt")], "Apache-2.0")
        self.assertEqual(labels[("uosc", "MIT-fzy.txt")], "MIT")
        self.assertEqual(labels[("uosc", "MPL-2.0.txt")], "MPL-2.0")
        self.assertEqual(labels[("mpv-linux", "LICENSE.GPL")], "GPL-2.0-or-later")
        self.assertEqual(labels[("mpv-linux", "LICENSE.LGPL")], "LGPL-2.1-or-later")
        self.assertEqual(labels[("yt-dlp-windows", "THIRD_PARTY_LICENSES.txt")], "NOASSERTION")
        for identifier in (
            "anime4k-v4",
            "anime4k-gan",
            "acnet",
            "artcnn",
            "chroma_from_luma_prediction",
            "joint_bilateral",
            "pixel_clipper",
        ):
            self.assertEqual(labels[(identifier, "LICENSE")], "MIT", identifier)
        self.assertEqual(labels[("cunny", "LICENSE")], "LGPL-3.0-or-later")
        self.assertEqual(labels[("aiupscale", "LICENSE")], "GPL-3.0-only")
        self.assertEqual(labels[("mpv-prescalers", "LICENSE")], "LGPL-3.0-or-later")
        self.assertEqual(labels[("adaptive-sharpen-lite", "BSD-2-Clause.txt")], "BSD-2-Clause")
        self.assertEqual(labels[("an3223-denoise", "LGPL-2.1-or-later.txt")], "LGPL-2.1-or-later")
        self.assertEqual(labels[("fsrcnnx", "LGPL-3.0-or-later.txt")], "LGPL-3.0-or-later")
        self.assertEqual(labels[("fsrcnnx", "MIT.txt")], "MIT")

    def test_multi_license_components_use_scoped_parts(self) -> None:
        _, components = load_manifests()
        expected = {
            "uosc": "NOASSERTION",
            "mpv-linux": "NOASSERTION",
            "mpv-windows": "GPL-2.0-or-later",
        }
        for identifier, spdx in expected.items():
            license_info = components[identifier]["license"]
            self.assertEqual(license_info["spdx"], spdx, identifier)
            self.assertEqual(license_info.get("scope"), "component-aggregate", identifier)
            parts = license_info.get("parts")
            self.assertTrue(parts, identifier)
            part_licenses = {part["license"] for part in parts}
            file_licenses = {item["license"] for item in license_info["files"]}
            self.assertEqual(part_licenses, file_licenses, identifier)
            for part in parts:
                self.assertTrue(part["scope"].strip(), identifier)
                self.assertNotIn(" AND ", part["license"], identifier)

        uosc_parts = {
            part["license"]: part["scope"]
            for part in components["uosc"]["license"]["parts"]
        }
        self.assertEqual(
            set(uosc_parts),
            {"LGPL-2.1-or-later", "Apache-2.0", "MIT", "MPL-2.0"},
        )
        self.assertIn("uosc_icons.otf", uosc_parts["Apache-2.0"])
        self.assertIn("fzy.lua", uosc_parts["MIT"])
        self.assertIn("utils.lua", uosc_parts["MPL-2.0"])

    def test_verify_license_coverage(self) -> None:
        from build.verify import REQUIRED_LICENSES

        _, components = load_manifests()
        for platform, paths in REQUIRED_LICENSES.items():
            for path in paths:
                parts = Path(path).parts
                self.assertEqual(parts[0], "licenses", platform)
                identifier = parts[1]
                relative = "/".join(parts[2:])
                self.assertIn(identifier, components, f"{platform}: {path}")
                declared = {
                    item["path"] for item in components[identifier]["license"]["files"]
                }
                self.assertIn(relative, declared, f"{platform}: {path}")

    def test_asset_patterns(self) -> None:
        _, components = load_manifests()
        samples = {
            "mpv-windows": "mpv-x86_64-20261021-git-e471496c56.7z",
            "mpv-linux": "mpv-v0.42.0-anylinux-x86_64.AppImage",
            "yt-dlp-windows": "yt-dlp.exe",
            "yt-dlp-linux": "yt-dlp_linux",
            "uosc": "uosc.zip",
            "lxgw-wenkai-mono-lite": "LXGWWenKaiMonoLite-Regular.ttf",
        }
        for identifier, sample in samples.items():
            component = components[identifier]
            pattern = re.compile(component["asset"]["pattern"])
            match = pattern.match(sample)
            self.assertIsNotNone(match, identifier)
            context = {"release_tag": "2026.10.26", "asset_name": sample, **{
                key: value for key, value in match.groupdict().items() if value is not None
            }}
            rendered = render(component["asset"]["version"], context)
            self.assertTrue(rendered, identifier)

    def test_shader_manifest_is_pinned_and_declares_targets(self) -> None:
        from build.shaders import shader_targets

        _, components = load_manifests()
        targets = shader_targets()
        self.assertGreaterEqual(len(targets), 150)
        self.assertTrue(all(target.startswith("portable_config/shaders/") for target in targets))
        self.assertTrue(all(target.endswith(".glsl") for target in targets))
        shader_components = {
            identifier: component
            for identifier, component in components.items()
            if component.get("_manifest") == "shaders.yml"
        }
        self.assertGreaterEqual(len(shader_components), 12)
        allowed_licenses = {
            "MIT",
            "BSD-2-Clause",
            "GPL-3.0-only",
            "LGPL-2.1-or-later",
            "LGPL-3.0-or-later",
        }
        for identifier, component in shader_components.items():
            self.assertIn(component["status"], {"SAFE", "SAFE_WITH_NOTICE"}, identifier)
            self.assertTrue(component.get("family"), identifier)
            self.assertIn(component["license"]["spdx"], allowed_licenses, identifier)
            if component["kind"] == "raw-files":
                self.assertRegex(component["ref"], r"^[0-9a-f]{40}$", identifier)
                for item in component["files"]:
                    self.assertRegex(item["sha256"], r"^[0-9a-f]{64}$", identifier)
                    self.assertIn(item["target"], targets, identifier)
                    self.assertIn(item["license"], allowed_licenses, identifier)
            model = component.get("model")
            if model:
                self.assertTrue(model.get("required"), identifier)
                self.assertRegex(model["source_ref"], r"^[0-9a-f]{40}$", identifier)
                self.assertIn(model["license_spdx"], allowed_licenses, identifier)
                declared = {
                    item["path"] for item in component["license"]["files"]
                }
                self.assertIn(model["license_path"], declared, identifier)
        self.assertEqual(components["fsrcnnx"]["kind"], "file")
        self.assertIn(
            "portable_config/shaders/FSRCNNX/FSRCNNX_x2_16_0_4_1.glsl",
            targets,
        )
        # The hooke007-only model conversions are not in the distributable
        # manifest; only audited safe upstreams are.
        self.assertNotIn("k7-modernanime", components)

    def test_mpv_linux_pins_a_dated_stable_asset(self) -> None:
        _, components = load_manifests()
        component = components["mpv-linux"]
        locked = read_json(ROOT / "sources.lock.json")["components"]["mpv-linux"]
        pattern = re.compile(component["asset"]["pattern"])

        self.assertEqual(component["release"], {"mode": "latest"})
        self.assertEqual(locked["release_mode"], "latest")
        self.assertRegex(locked["release_tag"], r"^v\d+\.\d+\.\d+@\d{4}-\d{2}-\d{2}_\d+$")
        self.assertEqual(locked["release_tag"].split("@", 1)[0], locked["version"])
        self.assertRegex(locked["asset_name"], pattern)
        self.assertNotRegex("mpv-v0.42.0-169-gb7339522c-anylinux-x86_64.AppImage", pattern)

    def test_strict_template(self) -> None:
        with self.assertRaises(Exception):
            render("{missing}", {})


class ShaderAuditTests(unittest.TestCase):
    def test_audit_covers_every_declared_target(self) -> None:
        from build.shaders import load_shader_audit, shader_targets

        audit = load_shader_audit()
        self.assertEqual(audit["schema"], 1)
        self.assertEqual(audit["baseline"]["repository"], "hooke007/mpv_PlayKit")
        self.assertRegex(audit["baseline"]["commit"], r"^[0-9a-f]{40}$")
        self.assertGreaterEqual(audit["baseline"]["file_count"], 400)
        targets = set(shader_targets())
        included = {
            entry["tls_target"]
            for entry in audit["entries"]
            if entry.get("included_in_tls")
        }
        self.assertEqual(included, targets)
        self.assertTrue(all(entry.get("reason") for entry in audit["entries"]))
        statuses = {entry["status"] for entry in audit["entries"]}
        self.assertTrue(
            {"SAFE", "SAFE_WITH_NOTICE", "NONCOMMERCIAL", "UNKNOWN",
             "CLEAN_ROOM_REIMPLEMENT_CANDIDATE"} <= statuses
        )

    def test_audit_model_licenses_match_manifest(self) -> None:
        from build.shaders import load_shader_audit

        _, components = load_manifests()
        audit = load_shader_audit()
        by_target: dict[str, list[dict]] = {}
        for entry in audit["entries"]:
            if entry.get("included_in_tls"):
                by_target.setdefault(entry["tls_target"], []).append(entry)
        for identifier, component in components.items():
            if component.get("_manifest") != "shaders.yml" or not component.get("model"):
                continue
            model = component["model"]
            for target in (
                [item["target"] for item in component.get("files", [])]
                + [item["target"] for item in component.get("install", [])]
            ):
                entries = by_target.get(target)
                self.assertTrue(entries, target)
                self.assertTrue(
                    all(entry["model_license"] == model["license_spdx"] for entry in entries),
                    target,
                )

    def test_audit_rejects_unsafe_included_entry(self) -> None:
        import copy

        from build.common import BuildError
        from build.shaders import load_shader_audit, validate_shader_audit

        audit = copy.deepcopy(load_shader_audit())
        included = next(entry for entry in audit["entries"] if entry["included_in_tls"])
        included["status"] = "NONCOMMERCIAL"
        with self.assertRaises(BuildError):
            validate_shader_audit(audit)

    def test_audit_rejects_upstream_path_mismatch(self) -> None:
        import copy

        from build.common import BuildError
        from build.shaders import load_shader_audit, validate_shader_audit

        audit = copy.deepcopy(load_shader_audit())
        included = next(entry for entry in audit["entries"] if entry["included_in_tls"])
        included["upstream_path"] = "wrong/path.glsl"
        with self.assertRaisesRegex(BuildError, "upstream_path disagrees"):
            validate_shader_audit(audit)

    def test_audit_rejects_missing_target(self) -> None:
        import copy

        from build.common import BuildError
        from build.shaders import load_shader_audit, validate_shader_audit

        audit = copy.deepcopy(load_shader_audit())
        audit["entries"] = [
            entry for entry in audit["entries"] if not entry["included_in_tls"]
        ]
        with self.assertRaises(BuildError):
            validate_shader_audit(audit)


class ShaderManifestValidationTests(unittest.TestCase):
    def _component(self) -> dict:
        return {
            "id": "demo-shader",
            "kind": "raw-files",
            "family": "demo",
            "status": "SAFE",
            "upstream": "owner/repo",
            "ref": "a" * 40,
            "files": [
                {
                    "source": "shaders/demo.glsl",
                    "target": "portable_config/shaders/Demo/demo.glsl",
                    "sha256": "b" * 64,
                    "license": "MIT",
                }
            ],
            "license": {
                "spdx": "MIT",
                "files": [
                    {
                        "path": "LICENSE",
                        "license": "MIT",
                        "repository": "owner/repo",
                        "ref": "a" * 40,
                    }
                ],
            },
        }

    def test_rejects_non_distributable_status(self) -> None:
        from build.common import BuildError, validate_shader_component

        component = self._component()
        component["status"] = "NONCOMMERCIAL"
        with self.assertRaises(BuildError):
            validate_shader_component("demo", component)

    def test_rejects_floating_raw_ref(self) -> None:
        from build.common import BuildError, validate_shader_component

        component = self._component()
        component["ref"] = "main"
        with self.assertRaises(BuildError):
            validate_shader_component("demo", component)

    def test_rejects_model_without_license_file(self) -> None:
        from build.common import BuildError, validate_shader_component

        component = self._component()
        component["model"] = {
            "required": True,
            "name": "demo weights",
            "author": "author",
            "source_repository": "owner/repo",
            "source_ref": "c" * 40,
            "source_paths": ["weights"],
            "license_spdx": "MIT",
            "license_path": "MODEL-LICENSE.txt",
        }
        with self.assertRaises(BuildError):
            validate_shader_component("demo", component)

    def test_rejects_short_derived_commit(self) -> None:
        from build.common import BuildError, validate_shader_component

        component = self._component()
        component["derived_from"] = [
            {
                "repository": "owner/upstream",
                "commit": "abc123",
                "path": "shader.hlsl",
                "license": "MIT",
            }
        ]
        with self.assertRaises(BuildError):
            validate_shader_component("demo", component)

    def test_safe_license_expression(self) -> None:
        from build.common import is_safe_license

        for value in ("MIT", "BSD-2-Clause", "LGPL-2.1-or-later", "GPL-3.0-only"):
            self.assertTrue(is_safe_license(value), value)
        for value in ("CC-BY-NC-4.0", "NOASSERTION", "", None, "UNKNOWN"):
            self.assertFalse(is_safe_license(value), value)


class ShaderUpdateTests(unittest.TestCase):
    OLD = "a" * 40
    NEW = "b" * 40
    LICENSE = "https://raw.githubusercontent.com/owner/repo/{}/LICENSE"
    SHADER = "https://raw.githubusercontent.com/owner/repo/{}/shaders/demo.glsl"

    def _fixture(self, *, marker: str = "") -> tuple[tempfile.TemporaryDirectory, Path]:
        root = tempfile.TemporaryDirectory()
        path = Path(root.name)
        (path / "project.yml").write_text("repository: owner/repo\n", encoding="utf-8")
        for name in ("binaries.yml", "scripts.yml", "resources.yml"):
            (path / name).write_text("components: []\n", encoding="utf-8")
        update = {"mode": "latest-commit"}
        if marker:
            update["license_marker"] = marker
        manifest = {
            "schema": 2,
            "components": [
                {
                    "id": "demo",
                    "kind": "raw-files",
                    "family": "demo",
                    "status": "SAFE",
                    "platforms": "all",
                    "upstream": "owner/repo",
                    "ref": self.OLD,
                    "version": "2026-01-01",
                    "update": update,
                    "files": [
                        {
                            "source": "shaders/demo.glsl",
                            "target": "portable_config/shaders/Demo/demo.glsl",
                            "sha256": "c" * 64,
                            "license": "MIT",
                        }
                    ],
                    "license": {
                        "spdx": "MIT",
                        "files": [
                            {
                                "path": "LICENSE",
                                "license": "MIT",
                                "repository": "owner/repo",
                                "ref": self.OLD,
                                "source_path": "LICENSE",
                            }
                        ],
                    },
                    "notes": "demo",
                }
            ],
        }
        import yaml

        (path / "shaders.yml").write_text(
            "# header must survive updates\n"
            + yaml.safe_dump(manifest, sort_keys=False, allow_unicode=True),
            encoding="utf-8",
        )
        audit = {
            "schema": 1,
            "baseline": {
                "repository": "hooke007/mpv_PlayKit",
                "tag": "20260510",
                "commit": "d" * 40,
                "file_count": 0,
            },
            "entries": [
                {
                    "hooke_path": None,
                    "family": "demo",
                    "original_upstream": "owner/repo",
                    "upstream_path": "shaders/demo.glsl",
                    "same_or_modified": "upstream_only",
                    "code_license": "MIT",
                    "model_license": None,
                    "status": "SAFE",
                    "reason": f"Included from owner/repo@{self.OLD}.",
                    "replacement_source": f"owner/repo@{self.OLD}",
                    "included_in_tls": True,
                    "upstream_commit": self.OLD,
                    "tls_target": "portable_config/shaders/Demo/demo.glsl",
                    "tls_sha256": "c" * 64,
                }
            ],
        }
        (path / "shader-audit.json").write_text(
            json.dumps(audit, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )
        return root, path

    def _downloads(self, shader: bytes, new_license: bytes = b"MIT license"):
        table = {
            self.LICENSE.format(self.OLD): b"MIT license",
            self.LICENSE.format(self.NEW): new_license,
            self.SHADER.format(self.NEW): shader,
        }

        def fake(url: str, **_: object) -> bytes:
            if url not in table:
                raise AssertionError(f"unexpected download: {url}")
            return table[url]

        return fake

    def _refresh(self, path: Path, download, *, check: bool):
        from build import shader_update

        with mock.patch.object(shader_update, "latest_commit", return_value=(self.NEW, "2026-11-01")), \
                mock.patch.object(shader_update, "download_raw", side_effect=download):
            return shader_update.refresh(path, check=check)

    def test_check_mode_reports_without_writing(self) -> None:
        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        before = (path / "shaders.yml").read_bytes()
        before_audit = (path / "shader-audit.json").read_bytes()
        summary = self._refresh(path, self._downloads(b"//! demo\n"), check=True)
        self.assertEqual(summary["changed_components"], ["demo"])
        self.assertEqual(summary["changed_files"], 1)
        self.assertEqual((path / "shaders.yml").read_bytes(), before)
        self.assertEqual((path / "shader-audit.json").read_bytes(), before_audit)

    def test_refresh_updates_manifest_and_audit(self) -> None:
        import hashlib

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        summary = self._refresh(path, self._downloads(b"//! demo\n"), check=False)
        self.assertEqual(summary["changed_components"], ["demo"])
        digest = hashlib.sha256(b"//! demo\n").hexdigest()
        text = (path / "shaders.yml").read_text(encoding="utf-8")
        self.assertIn("# header must survive updates", text)
        manifest = __import__("yaml").safe_load(text)
        component = manifest["components"][0]
        self.assertEqual(component["ref"], self.NEW)
        self.assertEqual(component["version"], "2026-11-01")
        self.assertEqual(component["files"][0]["sha256"], digest)
        self.assertEqual(component["license"]["files"][0]["ref"], self.NEW)
        audit = json.loads((path / "shader-audit.json").read_text(encoding="utf-8"))
        entry = audit["entries"][0]
        self.assertEqual(entry["upstream_commit"], self.NEW)
        self.assertEqual(entry["tls_sha256"], digest)
        self.assertNotIn(self.OLD, entry["reason"])
        self.assertNotIn(self.OLD, audit["entries"][0]["replacement_source"])

    def test_latest_tag_uses_the_release_tag_as_version(self) -> None:
        import yaml
        from build import shader_update

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        manifest = yaml.safe_load((path / "shaders.yml").read_text(encoding="utf-8"))
        manifest["components"][0]["update"] = {"mode": "latest-tag"}
        (path / "shaders.yml").write_text(
            "# header\n" + yaml.safe_dump(manifest, sort_keys=False), encoding="utf-8"
        )
        with mock.patch.object(
            shader_update, "latest_tag_commit", return_value=(self.NEW, "v4.1.0")
        ), mock.patch.object(
            shader_update, "download_raw", side_effect=self._downloads(b"//! demo\n")
        ):
            shader_update.refresh(path, check=False)
        updated = yaml.safe_load((path / "shaders.yml").read_text(encoding="utf-8"))
        self.assertEqual(updated["components"][0]["version"], "v4.1.0")
        self.assertEqual(updated["components"][0]["ref"], self.NEW)

    def test_license_change_stops_the_update(self) -> None:
        from build.common import BuildError

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        before = (path / "shaders.yml").read_bytes()
        with self.assertRaisesRegex(BuildError, "license text changed"):
            self._refresh(
                path,
                self._downloads(b"//! demo\n", new_license=b"MIT license, revised"),
                check=False,
            )
        self.assertEqual((path / "shaders.yml").read_bytes(), before)

    def test_missing_license_marker_stops_the_update(self) -> None:
        from build.common import BuildError

        root, path = self._fixture(marker="GNU Lesser General Public License")
        self.addCleanup(root.cleanup)
        with self.assertRaisesRegex(BuildError, "license marker"):
            self._refresh(path, self._downloads(b"//! no marker\n"), check=False)

    def test_missing_declared_file_stops_the_update(self) -> None:
        from build.common import BuildError

        root, path = self._fixture()
        self.addCleanup(root.cleanup)

        def download(url: str, **_: object) -> bytes:
            if url == self.LICENSE.format(self.NEW):
                return b"MIT license"
            raise BuildError("404")

        with self.assertRaises(BuildError):
            self._refresh(path, download, check=False)


class ScriptUpdateTests(unittest.TestCase):
    OLD = "a" * 40
    NEW = "b" * 40

    def _fixture(self) -> tuple[tempfile.TemporaryDirectory, Path]:
        root = tempfile.TemporaryDirectory()
        path = Path(root.name)
        (path / "project.yml").write_text("repository: owner/repo\n", encoding="utf-8")
        for name in ("binaries.yml", "resources.yml"):
            (path / name).write_text("components: []\n", encoding="utf-8")
        (path / "shaders.yml").write_text("schema: 2\ncomponents: []\n", encoding="utf-8")
        component = {
            "id": "demo-script",
            "kind": "raw-files",
            "platforms": "all",
            "upstream": "owner/repo",
            "ref": self.OLD,
            "version": "2026-01-01",
            "update": {"mode": "latest-commit", "license_marker": "MIT License"},
            "files": [
                {
                    "source": "scripts/demo.lua",
                    "target": "portable_config/scripts/demo.lua",
                    "sha256": "c" * 64,
                    "license": "MIT",
                }
            ],
            "license": {
                "spdx": "MIT",
                "files": [
                    {
                        "path": "LICENSE",
                        "license": "MIT",
                        "repository": "owner/repo",
                        "ref": self.OLD,
                    }
                ],
            },
        }
        (path / "scripts.yml").write_text(
            "# header must survive updates\n"
            "components:\n"
            "  - id: demo-script\n"
            "    kind: raw-files\n"
            "    platforms: all\n"
            "    upstream: owner/repo\n"
            f"    ref: {self.OLD}\n"
            "    version: \"2026-01-01\"\n"
            "    update:\n"
            "      mode: latest-commit\n"
            "      license_marker: MIT License\n"
            "    files:\n"
            "      - source: scripts/demo.lua\n"
            "        target: portable_config/scripts/demo.lua\n"
            f"        sha256: {'c' * 64}\n"
            "        license: MIT\n"
            "    license:\n"
            "      spdx: MIT\n"
            "      files:\n"
            "        - path: LICENSE\n"
            "          license: MIT\n"
            "          repository: owner/repo\n"
            f"          ref: {self.OLD}\n",
            encoding="utf-8",
        )
        return root, path

    def _fake_refresh(self):
        new_commit = self.NEW
        digest = "d" * 64
        new_version = "2026-11-12"

        def fake(component: dict, validate=None):
            component["ref"] = new_commit
            component["version"] = new_version
            component["files"][0]["sha256"] = digest
            return {component["files"][0]["target"]: digest}

        return fake

    def test_check_mode_reports_without_writing(self) -> None:
        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        before = (path / "scripts.yml").read_bytes()
        from build import script_update

        with mock.patch.object(script_update, "refresh_component", side_effect=self._fake_refresh()):
            summary = script_update.refresh(path, check=True)
        self.assertEqual(summary["changed_components"], ["demo-script"])
        self.assertEqual(summary["changed_files"], 1)
        self.assertEqual((path / "scripts.yml").read_bytes(), before)

    def test_refresh_updates_only_the_scripts_manifest(self) -> None:
        import yaml

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        shader_before = (path / "shaders.yml").read_bytes()
        from build import script_update

        with mock.patch.object(script_update, "refresh_component", side_effect=self._fake_refresh()):
            summary = script_update.refresh(path, check=False)
        self.assertEqual(summary["changed_components"], ["demo-script"])
        text = (path / "scripts.yml").read_text(encoding="utf-8")
        self.assertIn("# header must survive updates", text)
        updated = yaml.safe_load(text)
        component = updated["components"][0]
        self.assertEqual(component["ref"], self.NEW)
        self.assertEqual(component["version"], "2026-11-12")
        self.assertEqual(component["files"][0]["sha256"], "d" * 64)
        self.assertEqual((path / "shaders.yml").read_bytes(), shader_before)

    def test_invalid_candidate_is_never_written(self) -> None:
        from build.common import BuildError
        from build import script_update

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        before = (path / "scripts.yml").read_bytes()

        def fake(component: dict, validate=None):
            component["ref"] = self.NEW
            component["files"][0]["target"] = "portable_config/fonts/demo.lua"
            return {"portable_config/fonts/demo.lua": "d" * 64}

        with mock.patch.object(script_update, "refresh_component", side_effect=fake):
            with self.assertRaises(BuildError):
                script_update.refresh(path, check=False)
        self.assertEqual((path / "scripts.yml").read_bytes(), before)

    def test_pinned_components_do_not_move(self) -> None:
        from build import script_update

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        text = path / "scripts.yml"
        text.write_text(
            text.read_text(encoding="utf-8").replace(
                "      mode: latest-commit\n", "      mode: pinned\n"
            ),
            encoding="utf-8",
        )
        before = text.read_bytes()
        # Pinned and non-raw components never reach the network refresh helper.
        with mock.patch.object(
            script_update,
            "refresh_component",
            wraps=script_update.refresh_component,
        ) as wrapped:
            summary = script_update.refresh(path, check=False)
        self.assertEqual(summary["changed_components"], [])
        wrapped.assert_not_called()
        self.assertEqual(text.read_bytes(), before)

    def _downloads(self):
        """Download table for a real refresh through shader_update."""
        license_text = b"MIT License\n"
        payload = b"-- demo script\n-- MIT License\nreturn {}\n"
        table = {
            f"https://raw.githubusercontent.com/owner/repo/{self.OLD}/LICENSE": license_text,
            f"https://raw.githubusercontent.com/owner/repo/{self.NEW}/LICENSE": license_text,
            f"https://raw.githubusercontent.com/owner/repo/{self.NEW}/scripts/demo.lua": payload,
        }

        def fake(url: str, **_: object) -> bytes:
            if url not in table:
                raise AssertionError(f"unexpected download: {url}")
            return table[url]

        return fake, payload

    def test_real_refresh_pins_the_new_commit_and_files(self) -> None:
        import yaml

        from build import script_update, shader_update

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        download, payload = self._downloads()
        with mock.patch.object(
            shader_update, "latest_commit", return_value=(self.NEW, "2026-11-12")
        ) as latest, mock.patch.object(
            shader_update, "download_raw", side_effect=download
        ):
            summary = script_update.refresh(path, check=False)

        latest.assert_called_once_with("owner/repo")
        self.assertEqual(summary["changed_components"], ["demo-script"])
        self.assertEqual(summary["changed_files"], 1)
        text = (path / "scripts.yml").read_text(encoding="utf-8")
        self.assertIn("# header must survive updates", text)
        updated = yaml.safe_load(text)
        component = updated["components"][0]
        self.assertEqual(component["ref"], self.NEW)
        self.assertEqual(component["version"], "2026-11-12")
        self.assertEqual(
            component["files"][0]["sha256"], hashlib.sha256(payload).hexdigest()
        )
        self.assertEqual(component["license"]["files"][0]["ref"], self.NEW)
        # No floating URL may ever be written: resolve derives raw URLs from
        # the pinned commit only.
        self.assertNotIn("raw.githubusercontent.com", text)
        self.assertNotIn("url:", text)
        self.assertRegex(component["ref"], r"^[0-9a-f]{40}$")

    def test_real_refresh_stops_on_license_change(self) -> None:
        from build import script_update, shader_update
        from build.common import BuildError

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        before = (path / "scripts.yml").read_bytes()
        license_text = b"MIT License\n"
        table = {
            f"https://raw.githubusercontent.com/owner/repo/{self.OLD}/LICENSE": license_text,
            f"https://raw.githubusercontent.com/owner/repo/{self.NEW}/LICENSE": b"MIT License, revised\n",
        }

        def fake(url: str, **_: object) -> bytes:
            return table[url]

        with mock.patch.object(
            shader_update, "latest_commit", return_value=(self.NEW, "2026-11-12")
        ), mock.patch.object(shader_update, "download_raw", side_effect=fake):
            with self.assertRaisesRegex(BuildError, "license text changed"):
                script_update.refresh(path, check=False)
        self.assertEqual((path / "scripts.yml").read_bytes(), before)

    def test_real_refresh_stops_when_marker_disappears(self) -> None:
        from build import script_update, shader_update
        from build.common import BuildError

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        before = (path / "scripts.yml").read_bytes()
        license_text = b"MIT License\n"

        def fake(url: str, **_: object) -> bytes:
            if url.endswith("/LICENSE"):
                return license_text
            return b"-- rewritten upstream file without a marker\n"

        with mock.patch.object(
            shader_update, "latest_commit", return_value=(self.NEW, "2026-11-12")
        ), mock.patch.object(shader_update, "download_raw", side_effect=fake):
            with self.assertRaisesRegex(BuildError, "license marker"):
                script_update.refresh(path, check=False)
        self.assertEqual((path / "scripts.yml").read_bytes(), before)

    def test_unsafe_target_stops_refresh_before_any_network_call(self) -> None:
        from build import script_update, shader_update
        from build.common import BuildError

        root, path = self._fixture()
        self.addCleanup(root.cleanup)
        text = path / "scripts.yml"
        text.write_text(
            text.read_text(encoding="utf-8").replace(
                "target: portable_config/scripts/demo.lua",
                "target: portable_config/fonts/demo.lua",
            ),
            encoding="utf-8",
        )
        before = text.read_bytes()
        with mock.patch.object(shader_update, "latest_commit") as latest:
            with self.assertRaisesRegex(BuildError, "direct \\.lua child"):
                script_update.refresh(path, check=False)
            latest.assert_not_called()
            self.assertEqual(text.read_bytes(), before)

    def test_main_exit_codes(self) -> None:
        from build import script_update
        from build.common import BuildError

        with mock.patch.object(
            script_update,
            "refresh",
            return_value={"changed_components": [], "changed_files": 0},
        ):
            self.assertEqual(script_update.main(["--check"]), 0)
        with mock.patch.object(
            script_update,
            "refresh",
            return_value={"changed_components": ["demo-script"], "changed_files": 1},
        ), mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            self.assertEqual(script_update.main(["--json"]), 1)
            self.assertIn('"changed_components"', stdout.getvalue())
        with mock.patch.object(
            script_update, "refresh", side_effect=BuildError("boom")
        ), mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            self.assertEqual(script_update.main([]), 2)
            self.assertIn("boom", stderr.getvalue())


class RawInstallTests(unittest.TestCase):
    """Defense-in-depth checks for build.assemble.install_raw_component."""

    def _fixture(self) -> tuple[tempfile.TemporaryDirectory, Path, Path]:
        root = tempfile.TemporaryDirectory()
        base = Path(root.name)
        stage = base / "stage"
        stage.mkdir()
        work = base / "work"
        work.mkdir()
        return root, stage, work

    def _payloads(self, work: Path, entries) -> tuple[dict, dict]:
        component = {"id": "demo", "kind": "raw-files", "files": []}
        fetched = {"kind": "raw-files", "files": []}
        for source, target, payload in entries:
            digest = hashlib.sha256(payload).hexdigest()
            local = work / "raw" / Path(source).name
            local.parent.mkdir(parents=True, exist_ok=True)
            local.write_bytes(payload)
            component["files"].append(
                {"source": source, "target": target, "sha256": digest}
            )
            fetched["files"].append(
                {
                    "source": source,
                    "target": target,
                    "sha256": digest,
                    "local_path": str(local.relative_to(work)),
                }
            )
        return component, fetched

    def test_installs_lua_and_conf_targets(self) -> None:
        from build.assemble import install_raw_component

        root, stage, work = self._fixture()
        self.addCleanup(root.cleanup)
        lua = b"-- demo\n"
        conf = b"demo_option=yes\n"
        component, fetched = self._payloads(
            work,
            [
                ("scripts/demo.lua", "portable_config/scripts/demo.lua", lua),
                ("config/demo.conf", "portable_config/script-opts/demo.conf", conf),
            ],
        )
        component["_manifest"] = "scripts.yml"
        install_raw_component(stage, component, fetched, work)
        self.assertEqual(
            (stage / "portable_config/scripts/demo.lua").read_bytes(), lua
        )
        self.assertEqual(
            (stage / "portable_config/script-opts/demo.conf").read_bytes(), conf
        )

    def test_rejects_shader_file_in_a_script_manifest(self) -> None:
        from build.assemble import install_raw_component
        from build.common import BuildError

        root, stage, work = self._fixture()
        self.addCleanup(root.cleanup)
        payload = b"//! shader\n"
        component, fetched = self._payloads(
            work,
            [("shaders/demo.glsl", "portable_config/shaders/demo.glsl", payload)],
        )
        component["_manifest"] = "scripts.yml"
        with self.assertRaisesRegex(BuildError, "only allowed in shaders.yml"):
            install_raw_component(stage, component, fetched, work)
        self.assertFalse((stage / "portable_config/shaders/demo.glsl").exists())

    def test_shader_manifest_still_rejects_lua_targets(self) -> None:
        from build.assemble import install_raw_component
        from build.common import BuildError

        root, stage, work = self._fixture()
        self.addCleanup(root.cleanup)
        payload = b"-- demo\n"
        component, fetched = self._payloads(
            work,
            [("scripts/demo.lua", "portable_config/scripts/demo.lua", payload)],
        )
        component["_manifest"] = "shaders.yml"
        with self.assertRaisesRegex(BuildError, "shader raw file source"):
            install_raw_component(stage, component, fetched, work)

    def test_rejects_target_traversal(self) -> None:
        from build.assemble import install_raw_component
        from build.common import BuildError

        root, stage, work = self._fixture()
        self.addCleanup(root.cleanup)
        component, fetched = self._payloads(
            work, [("scripts/demo.lua", "../evil.lua", b"-- demo\n")]
        )
        component["_manifest"] = "scripts.yml"
        with self.assertRaises(BuildError):
            install_raw_component(stage, component, fetched, work)
        self.assertFalse((stage.parent / "evil.lua").exists())

    def test_rejects_tampered_fetched_hash(self) -> None:
        from build.assemble import install_raw_component
        from build.common import BuildError

        root, stage, work = self._fixture()
        self.addCleanup(root.cleanup)
        component, fetched = self._payloads(
            work, [("scripts/demo.lua", "portable_config/scripts/demo.lua", b"-- demo\n")]
        )
        component["_manifest"] = "scripts.yml"
        (work / fetched["files"][0]["local_path"]).write_bytes(b"-- tampered\n")
        with self.assertRaisesRegex(BuildError, "hash changed"):
            install_raw_component(stage, component, fetched, work)

    def test_rejects_local_path_escape_and_missing_files(self) -> None:
        from build.assemble import install_raw_component
        from build.common import BuildError

        root, stage, work = self._fixture()
        self.addCleanup(root.cleanup)
        (work.parent / "outside.lua").write_bytes(b"-- outside\n")
        component, fetched = self._payloads(
            work, [("scripts/demo.lua", "portable_config/scripts/demo.lua", b"-- demo\n")]
        )
        component["_manifest"] = "scripts.yml"
        fetched["files"][0]["local_path"] = "../outside.lua"
        with self.assertRaisesRegex(BuildError, "unsafe fetched raw path"):
            install_raw_component(stage, component, fetched, work)

        fetched["files"][0]["local_path"] = "raw/missing.lua"
        with self.assertRaisesRegex(BuildError, "missing or unsafe"):
            install_raw_component(stage, component, fetched, work)

    def test_rejects_fetched_manifest_mismatch(self) -> None:
        from build.assemble import install_raw_component
        from build.common import BuildError

        root, stage, work = self._fixture()
        self.addCleanup(root.cleanup)
        component, fetched = self._payloads(
            work, [("scripts/demo.lua", "portable_config/scripts/demo.lua", b"-- demo\n")]
        )
        component["_manifest"] = "scripts.yml"
        fetched["files"][0]["sha256"] = "e" * 64
        with self.assertRaisesRegex(BuildError, "differ from manifest"):
            install_raw_component(stage, component, fetched, work)


class VersionTests(unittest.TestCase):
    def test_parse(self) -> None:
        self.assertEqual(parse_release_version("v2026.11"), (2026, 11))
        self.assertEqual(parse_release_version("2026.11.2"), (2026, 11, 2))
        self.assertIsNone(parse_release_version("ci-abc"))
        self.assertIsNone(parse_release_version("2026.11-beta"))

    def test_compare(self) -> None:
        self.assertGreater(compare_versions("2026.11", "2026.10"), 0)
        self.assertGreater(compare_versions("2026.11.1", "2026.11"), 0)
        self.assertEqual(compare_versions("2026.11", "2026.11.0"), 0)

    def test_next_version(self) -> None:
        now = datetime(2026, 11, 1, tzinfo=timezone.utc)
        self.assertEqual(next_release_version([], now), "2026.11")
        self.assertEqual(next_release_version(["v2026.10"], now), "2026.11")
        self.assertEqual(next_release_version(["v2026.11"], now), "2026.11.1")
        self.assertEqual(next_release_version(["v2026.11", "v2026.11.1"], now), "2026.11.2")


class LockTests(unittest.TestCase):
    def test_lock_hash_ignores_timestamp(self) -> None:
        first = {"generated_at": "a", "components": {"x": {"version": "1"}}}
        second = {"generated_at": "b", "components": {"x": {"version": "1"}}}
        self.assertEqual(lock_hash(first), lock_hash(second))
        third = {"generated_at": "b", "components": {"x": {"version": "2"}}}
        self.assertNotEqual(lock_hash(first), lock_hash(third))

    def test_release_components_ignore_extra_fields(self) -> None:
        lock = {
            "components": {
                "mpv": {
                    "version": "1",
                    "upstream": "owner/repo",
                    "release_tag": "v1",
                    "release_url": "https://example.invalid/tag/v1",
                    "asset_name": "a.7z",
                    "sha256": "abc",
                    "license": {
                        "spdx": "GPL-2.0-or-later",
                        "scope": "component-aggregate",
                        "parts": [
                            {"license": "GPL-2.0-or-later", "scope": "mpv"},
                        ],
                        "files": [],
                    },
                    "published_at": "2026-01-01T00:00:00Z",
                    "size": 1,
                    "asset_id": 2,
                }
            }
        }
        published = {
            "components": {
                "mpv": {
                    "version": "1",
                    "upstream": "owner/repo",
                    "release_tag": "v1",
                    "release_url": "https://example.invalid/tag/v1",
                    "asset_name": "a.7z",
                    "sha256": "abc",
                    "license": "GPL-2.0-or-later",
                    "license_scope": "component-aggregate",
                    "license_parts": [
                        {"license": "GPL-2.0-or-later", "scope": "mpv"},
                    ],
                    "published_at": "2026-01-02T00:00:00Z",
                    "size": 999,
                }
            }
        }
        self.assertEqual(release_components(published), compact_components(lock))

    def test_manifest_metadata_changes_are_detected(self) -> None:
        lock = {
            "components": {
                "mpv": {
                    "version": "1",
                    "upstream": "owner/repo",
                    "release_tag": "v1",
                    "release_url": "https://example.invalid/tag/v1",
                    "asset_name": "a.7z",
                    "sha256": "abc",
                    "license": {
                        "spdx": "NOASSERTION",
                        "scope": "component-aggregate",
                        "parts": [{"license": "MIT", "scope": "a.lua"}],
                        "files": [],
                    },
                }
            }
        }
        published = {
            "components": {
                "mpv": {
                    "version": "1",
                    "upstream": "owner/repo",
                    "release_tag": "v1",
                    "release_url": "https://example.invalid/other",
                    "asset_name": "a.7z",
                    "sha256": "abc",
                    "license": "NOASSERTION",
                    "license_scope": "component-aggregate",
                    "license_parts": [{"license": "MIT", "scope": "a.lua"}],
                }
            }
        }
        self.assertNotEqual(release_components(published), compact_components(lock))

        changed_parts = json.loads(json.dumps(published))
        changed_parts["components"]["mpv"]["license_parts"] = [
            {"license": "Apache-2.0", "scope": "a.lua"}
        ]
        self.assertNotEqual(release_components(changed_parts), compact_components(lock))

        changed_scope = json.loads(json.dumps(published))
        changed_scope["components"]["mpv"]["license_scope"] = "file"
        self.assertNotEqual(release_components(changed_scope), compact_components(lock))

    def test_package_name(self) -> None:
        self.assertEqual(package_filename("2026.11", "windows-x64"), "mpv-PlayKit-2026.11-windows-x64.zip")
        self.assertEqual(package_filename("2026.11", "linux-x64"), "mpv-PlayKit-2026.11-linux-x64.tar.gz")


class InputsTests(unittest.TestCase):
    def _make_root(self, temporary: str) -> Path:
        root = Path(temporary)
        (root / "config").mkdir()
        (root / "config" / "mpv.conf").write_text("a=1\n", encoding="utf-8")
        build = root / "build"
        build.mkdir()
        (build / "__init__.py").write_text("", encoding="utf-8")
        (build / "assemble.py").write_text("VALUE = 1\n", encoding="utf-8")
        (build / "patch_uosc.py").write_text("MARKER = 'a'\n", encoding="utf-8")
        return root

    def test_inputs_hash_changes_with_config(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = self._make_root(temporary)
            first = compute_inputs_hash(root)
            (root / "config" / "mpv.conf").write_text("a=2\n", encoding="utf-8")
            second = compute_inputs_hash(root)
            self.assertNotEqual(first, second)

    def test_inputs_hash_changes_with_build_sources(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = self._make_root(temporary)
            first = compute_inputs_hash(root)
            (root / "build" / "patch_uosc.py").write_text("MARKER = 'b'\n", encoding="utf-8")
            second = compute_inputs_hash(root)
            self.assertNotEqual(first, second)
            (root / "build" / "assemble.py").write_text("VALUE = 2\n", encoding="utf-8")
            third = compute_inputs_hash(root)
            self.assertNotEqual(second, third)

    def test_generated_python_files_do_not_change_hash(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = self._make_root(temporary)
            first = compute_inputs_hash(root)
            cache = root / "build" / "__pycache__"
            cache.mkdir()
            (cache / "assemble.cpython-312.pyc").write_bytes(b"bytecode")
            (root / "build" / "assemble.pyc").write_bytes(b"bytecode")
            (root / "build" / "notes.tmp").write_text("scratch\n", encoding="utf-8")
            (root / "build" / "notes.swp").write_bytes(b"scratch")
            self.assertEqual(first, compute_inputs_hash(root))

    def test_tests_are_not_package_inputs(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = self._make_root(temporary)
            first = compute_inputs_hash(root)
            tests = root / "tests"
            tests.mkdir()
            (tests / "test_new.py").write_text("def test(): pass\n", encoding="utf-8")
            self.assertEqual(first, compute_inputs_hash(root))
            names = {
                str(path.relative_to(root)).replace("\\", "/")
                for path in input_files(root)
            }
            self.assertNotIn("tests/test_new.py", names)

    def test_repository_build_sources_are_inputs(self) -> None:
        names = {
            str(path.relative_to(ROOT)).replace("\\", "/")
            for path in input_files()
        }
        for relative in (
            "build/inputs.py",
            "build/assemble.py",
            "build/patch_uosc.py",
            "build/package.py",
            "build/verify.py",
            ".github/workflows/build.yml",
        ):
            self.assertIn(relative, names)
        self.assertFalse(any(name.startswith("tests/") for name in names))
        self.assertFalse(
            any("__pycache__" in name or name.endswith((".pyc", ".pyo")) for name in names)
        )


class LicenseScopeTests(unittest.TestCase):
    def test_manifest_fields_keep_scope(self) -> None:
        from build.common import manifest_license_fields

        fields = manifest_license_fields(
            {
                "spdx": "NOASSERTION",
                "scope": "component-aggregate",
                "parts": [{"license": "MIT", "scope": "lib/fzy.lua"}],
            }
        )
        self.assertEqual(fields["license"], "NOASSERTION")
        self.assertEqual(fields["license_scope"], "component-aggregate")
        self.assertEqual(
            fields["license_parts"], [{"license": "MIT", "scope": "lib/fzy.lua"}]
        )
        # Components with a single aggregate license keep the existing shape;
        # license file content hashes are always recorded.
        self.assertEqual(
            manifest_license_fields({"spdx": "MIT"}),
            {"license": "MIT", "license_files": []},
        )

    def test_embedded_manifest_keeps_scoped_licenses(self) -> None:
        from build.assemble import write_metadata

        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary)
            helper = stage / "playkit-updater.exe"
            helper.write_bytes(b"fake updater binary" * 4096)
            lock = {
                "components": {
                    "mpv-windows": {
                        "version": "20261021-git-abc",
                        "commit": "a" * 40,
                        "upstream": "shinchiro/mpv-winbuild-cmake",
                        "platforms": ["windows-x64"],
                        "provides": "mpv",
                        "sha256": "abc",
                        "license": {"spdx": "GPL-2.0-or-later", "files": []},
                    },
                    "uosc": {
                        "version": "1",
                        "upstream": "tomasklaen/uosc",
                        "release_tag": "1",
                        "release_url": "https://example.invalid",
                        "asset_name": "uosc.zip",
                        "sha256": "abc",
                        "license": {
                            "spdx": "NOASSERTION",
                            "scope": "component-aggregate",
                            "parts": [{"license": "MIT", "scope": "lib/fzy.lua"}],
                            "files": [],
                        },
                    },
                }
            }
            write_metadata(
                stage,
                version="2026.11",
                platform="windows-x64",
                repository="owner/repo",
                built_at="2026-10-31T00:00:00Z",
                source_sha="abc",
                inputs_hash="def",
                fetched={
                    "uosc": {"sha256": "abc"},
                    "mpv-windows": {"sha256": "abc"},
                },
                lock=lock,
                helper=helper,
            )
            manifest = read_json(stage / "manifest.json")
            component = manifest["components"]["uosc"]
            self.assertEqual(component["license"], "NOASSERTION")
            self.assertEqual(component["license_scope"], "component-aggregate")
            self.assertEqual(
                component["license_parts"], [{"license": "MIT", "scope": "lib/fzy.lua"}]
            )
            self.assertEqual(
                manifest["mpv"],
                {
                    "id": "mpv-windows",
                    "version": "20261021-git-abc",
                    "commit": "a" * 40,
                },
            )
            self.assertEqual(manifest["components"]["mpv-windows"]["commit"], "a" * 40)


class LicenseIndexTests(unittest.TestCase):
    def test_index_carries_per_file_scope(self) -> None:
        from build.assemble import copy_licenses

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            stage = root / "stage"
            work = root / "work"
            license_file = work / "licenses" / "uosc" / "MIT-fzy.txt"
            license_file.parent.mkdir(parents=True)
            license_file.write_text("MIT\n", encoding="utf-8")
            fetched = {
                "uosc": {
                    "license_files": [
                        {
                            "path": "MIT-fzy.txt",
                            "local_path": "licenses/uosc/MIT-fzy.txt",
                            "license": "MIT",
                            "repository": "swarn/fzy-lua",
                            "commit": "a" * 40,
                            "source_path": "LICENSE",
                            "scope": "lib/fzy.lua",
                            "url": "https://raw.githubusercontent.com/swarn/fzy-lua/"
                            + "a" * 40
                            + "/LICENSE",
                            "sha256": "abc",
                        }
                    ]
                }
            }
            lock = {
                "components": {
                    "uosc": {
                        "version": "1",
                        "upstream": "tomasklaen/uosc",
                        "license": {
                            "spdx": "NOASSERTION",
                            "scope": "component-aggregate",
                            "parts": [{"license": "MIT", "scope": "lib/fzy.lua"}],
                            "files": [],
                        },
                    }
                }
            }
            copy_licenses(stage, work, fetched, lock)
            entry = read_json(stage / "licenses" / "INDEX.json")["files"][0]
            self.assertEqual(entry["license"], "MIT")
            self.assertEqual(entry["scope"], "lib/fzy.lua")
            self.assertEqual(entry["repository"], "swarn/fzy-lua")
            self.assertEqual(entry["commit"], "a" * 40)
            self.assertEqual(entry["source_path"], "LICENSE")
            self.assertIn(f"/{'a' * 40}/", entry["source_url"])
            self.assertTrue((stage / "licenses" / "uosc" / "MIT-fzy.txt").is_file())


class UoscPatchTests(unittest.TestCase):
    def test_input_header_does_not_create_uosc_menu_items(self) -> None:
        bindings = (ROOT / "config" / "common" / "input.conf").read_text(encoding="utf-8")
        header, section, _ = bindings.partition("# ---- uosc menu:")
        self.assertTrue(section)
        self.assertNotRegex(header, r"#(?:!|menu:)")

    def test_patch_is_applied_and_idempotent(self) -> None:
        from build.patch_uosc import MARKER, OBSERVER_ANCHOR, SCALE_ANCHOR, patch_uosc

        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary)
            main = stage / "portable_config" / "scripts" / "uosc" / "main.lua"
            main.parent.mkdir(parents=True)
            main.write_text(
                "function update_display_dimensions()\n"
                + SCALE_ANCHOR
                + "\nend\n"
                + OBSERVER_ANCHOR
                + "\n",
                encoding="utf-8",
            )
            patch_uosc(stage)
            patched = main.read_text(encoding="utf-8")
            self.assertIn(MARKER, patched)
            self.assertIn("local user_scale = options.scale", patched)
            self.assertIn("mp.observe_property('display-width'", patched)
            patch_uosc(stage)
            self.assertEqual(main.read_text(encoding="utf-8"), patched)

    def test_patch_fails_when_upstream_moves_anchor(self) -> None:
        from build.common import BuildError
        from build.patch_uosc import patch_uosc

        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary)
            main = stage / "portable_config" / "scripts" / "uosc" / "main.lua"
            main.parent.mkdir(parents=True)
            main.write_text("function update_display_dimensions()\nend\n", encoding="utf-8")
            with self.assertRaises(BuildError):
                patch_uosc(stage)


class InstallerTests(unittest.TestCase):
    def test_windows_installer_files(self) -> None:
        windows = ROOT / "installer" / "windows"
        for name in (
            "install.ps1",
            "uninstall.ps1",
            "install.cmd",
            "uninstall.cmd",
            "mpv-playkit.ico",
        ):
            self.assertTrue((windows / name).is_file(), name)
        install = (windows / "install.ps1").read_text(encoding="utf-8-sig")
        self.assertIn("HKCU", install)
        self.assertNotIn("HKLM", install)
        self.assertIn("Uninstall\\mpv-playkit", install)
        for marker in ("App Paths", "RegisteredApplications", "SystemFileAssociations", "Capabilities"):
            self.assertIn(marker, install)
        # SupportedTypes is a list of value names, not subkeys.
        self.assertIn("Applications\\mpv.exe\\SupportedTypes", install)
        self.assertNotIn("SupportedTypes\\.$ext", install)
        # These shared registry keys can contain other applications' entries.
        self.assertNotRegex(install, r"New-Item[^\n]+(?:OpenWithProgids|RegisteredApplications)")
        self.assertNotIn("UserChoice", install)
        self.assertIn(r"Software\Classes\*\shell\mpv-playkit", install)
        self.assertIn('Set-RegString -KeyPath "$fileVerb\\command"', install)
        uninstall = (windows / "uninstall.ps1").read_text(encoding="utf-8-sig")
        self.assertIn("KeepUserData", uninstall)
        # The Capabilities key lives under Software\Clients\Media\mpv-playkit,
        # so removing that parent key covers it.
        for marker in (
            "App Paths",
            "RegisteredApplications",
            "SystemFileAssociations",
            "Software\\Clients\\Media\\mpv-playkit",
        ):
            self.assertIn(marker, uninstall)

    @unittest.skipUnless(sys.platform == "win32", "requires Windows PowerShell 5.1")
    def test_windows_installer_worker_reports_failure_without_showing_gui(self) -> None:
        source = ROOT / "installer" / "windows" / "install.ps1"
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory) / "安装 [test]"
            installer = package / "installer" / "windows" / "install.ps1"
            installer.parent.mkdir(parents=True)
            installer.write_bytes(source.read_bytes())
            language = source.with_name("language.ps1")
            installer.with_name(language.name).write_bytes(language.read_bytes())
            resources = package / "portable_config" / "playkit"
            resources.mkdir(parents=True)
            (resources / "installer.json").write_bytes(
                (ROOT / "config" / "common" / "playkit" / "installer.json").read_bytes()
            )
            target = Path(directory) / "安装目标"
            probe = Path(directory) / "probe.ps1"
            probe.write_text(
                r"""
param([string]$Installer, [string]$Target)
$ErrorActionPreference = 'Stop'
$runspace = [RunspaceFactory]::CreateRunspace($Host)
$runspace.ApartmentState = 'STA'
$ps = [PowerShell]::Create()
try {
    $runspace.Open()
    $ps.Runspace = $runspace
    [void]$ps.AddCommand($Installer).AddParameters(@{
        GuiWorker = $true
        InstallDir = $Target
        NoDesktopShortcut = $true
        NoStartMenuShortcut = $true
        NoContextMenu = $true
        NoFileAssociations = $true
    })
    try {
        $ps.EndInvoke($ps.BeginInvoke()) | Out-Null
        throw 'The worker unexpectedly completed successfully'
    } catch {
        if ($_.Exception.GetBaseException().Message -notlike '*mpv.exe*') { throw }
    }
} finally {
    $ps.Dispose()
    $runspace.Dispose()
}
""",
                encoding="ascii",
            )
            result = subprocess.run(
                [
                    "powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                    "-File", str(probe), str(installer), str(target),
                ],
                capture_output=True,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(target.exists())

    @unittest.skipUnless(sys.platform == "win32", "requires Windows PowerShell 5.1")
    def test_windows_installer_registers_progid_in_existing_key(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            probe = Path(directory) / "probe.ps1"
            probe.write_text(
                r"""
param([string]$Installer)
$ErrorActionPreference = 'Stop'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Installer, [ref]$tokens, [ref]$errors)
if ($errors) { throw ($errors | Out-String) }
$function = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] `
    -and $node.Name -eq 'Set-RegNone' }, $false)
. ([scriptblock]::Create($function.Extent.Text))

# Never touch real file associations. Model a writable OpenWithProgids key
# under a parent where the current user is not allowed to create subkeys.
$hive = [Microsoft.Win32.Registry]::CurrentUser
$parentPath = 'Software\PlayKitInstallerTest-' + [guid]::NewGuid().ToString('N')
$keyPath = "$parentPath\OpenWithProgids"
$parent = $hive.CreateSubKey($parentPath)
$deny = $null
try {
    $key = $hive.CreateSubKey($keyPath)
    $key.SetValue('Other.Player', 'keep')
    $key.Dispose()
    $section = [Security.AccessControl.AccessControlSections]::Access
    $acl = $parent.GetAccessControl($section)
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $deny = [Security.AccessControl.RegistryAccessRule]::new($sid, 'CreateSubKey', 'Deny')
    $acl.AddAccessRule($deny)
    $parent.SetAccessControl($acl)

    Set-RegNone -KeyPath $keyPath -Name 'mpv-playkit'
    $key = $hive.OpenSubKey($keyPath)
    try {
        if ($key.GetValueKind('mpv-playkit') -ne [Microsoft.Win32.RegistryValueKind]::None -or
            $key.GetValue('Other.Player') -ne 'keep') { throw 'Unexpected OpenWithProgids values' }
    } finally { $key.Dispose() }
} finally {
    if ($deny) {
        $acl.RemoveAccessRuleSpecific($deny)
        $parent.SetAccessControl($acl)
    }
    $parent.Dispose()
    $hive.DeleteSubKeyTree($parentPath)
}
""",
                encoding="ascii",
            )
            result = subprocess.run(
                [
                    "powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                    "-File", str(probe), str(ROOT / "installer" / "windows" / "install.ps1"),
                ],
                capture_output=True,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stderr)

    @unittest.skipUnless(sys.platform == "win32", "requires Windows PowerShell 5.1")
    def test_windows_installer_preserves_target_runtime_state(self) -> None:
        installer = ROOT / "installer" / "windows" / "install.ps1"
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            source = work / "source [package]"
            target = work / "target [install]"
            fresh = work / "fresh"
            portable = Path("portable_config")
            runtime = [
                portable / "_cache" / "watch_later" / "movie.state",
                portable / "watch_later" / "legacy.state",
                portable / "saved-props.json",
                portable / "update-check-state.json",
                portable / "user" / "data" / "mpvHistory.log",
                portable / "user" / "data" / "mpvBookmark.log",
                portable / "user" / "data" / "language.txt",
                portable / "user" / "screenshots" / "shot.png",
                portable / "user" / "screenshot-tools" / "queue.jsonl",
                portable / "user" / "patches" / "auto" / "v2" / "input.conf.patch",
                portable / "user" / "scripts" / "mine.lua",
            ]
            transient = [portable / ".playkit" / name for name in ("update-status.json", "updater.log")]
            package_files = [Path("mpv.exe"), portable / "mpv.conf", portable / ".playkit" / "state.json"]
            user_docs = [
                portable / "user" / subdir / "README.md"
                for subdir in ("", "patches", "scripts", "fonts", "script-opts", "data")
            ]
            source_only = portable / "user" / "data" / "private.log"
            for root, paths, contents in (
                (source, runtime + transient + package_files + user_docs + [source_only], "source"),
                (target, runtime + transient + [user_docs[0]], "target"),
            ):
                for path in paths:
                    file = root / path
                    file.parent.mkdir(parents=True, exist_ok=True)
                    file.write_text(contents, encoding="ascii")

            probe = work / "probe.ps1"
            probe.write_text(
                r"""
param([string]$Installer, [string]$Source, [string]$Target, [string]$Fresh)
$ErrorActionPreference = 'Stop'
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Installer, [ref]$null, [ref]$null)
$copy = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] `
    -and $node.Name -eq 'Copy-Package' }, $false)
. ([scriptblock]::Create($copy.Extent.Text))
Copy-Package -Source $Source -Target $Target
Copy-Package -Source $Source -Target $Fresh
""",
                encoding="ascii",
            )
            result = subprocess.run(
                [
                    "powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                    "-File", str(probe), str(installer), str(source), str(target), str(fresh),
                ],
                capture_output=True,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            for path in runtime:
                self.assertEqual((target / path).read_text(encoding="ascii"), "target", path)
                self.assertFalse((fresh / path).exists(), path)
            for path in transient:
                self.assertFalse((target / path).exists(), path)
                self.assertFalse((fresh / path).exists(), path)
            for path in package_files:
                self.assertEqual((target / path).read_text(encoding="ascii"), "source", path)
                self.assertEqual((fresh / path).read_text(encoding="ascii"), "source", path)
            for path in user_docs:
                expected = "target" if path == user_docs[0] else "source"
                self.assertEqual((target / path).read_text(encoding="ascii"), expected, path)
                self.assertEqual((fresh / path).read_text(encoding="ascii"), "source", path)
            for root in (target, fresh):
                self.assertFalse((root / source_only).exists())

    def test_linux_installer_is_a_placeholder(self) -> None:
        linux = ROOT / "installer" / "linux"
        script = (linux / "install.sh").read_text(encoding="utf-8")
        self.assertIn("尚未实现", script)
        self.assertIn("--prefix", script)
        desktop = (linux / "mpv-playkit.desktop.in").read_text(encoding="utf-8")
        self.assertIn("@EXEC@", desktop)
        self.assertIn("@ICON@", desktop)

    def test_installer_is_part_of_inputs(self) -> None:
        from build.inputs import input_files

        names = {str(path.relative_to(ROOT)).replace("\\", "/") for path in input_files()}
        self.assertIn("installer/README.md", names)
        self.assertIn("installer/windows/install.ps1", names)
        self.assertIn("installer/linux/install.sh", names)


class UmpvTests(unittest.TestCase):
    def test_helper_names_and_config(self) -> None:
        from build.helper import default_umpv_output, umpv_filename

        self.assertEqual(umpv_filename("windows-x64"), "umpv.exe")
        self.assertEqual(umpv_filename("linux-x64"), "umpv")
        self.assertEqual(default_umpv_output("windows-x64").name, "umpv.exe")
        windows = (ROOT / "config" / "umpv" / "windows.conf").read_text(encoding="utf-8")
        self.assertIn(r"\\.\pipe\umpv", windows)
        self.assertIn("Loadfile_Flag=replace", windows)
        linux = (ROOT / "config" / "umpv" / "linux.conf").read_text(encoding="utf-8")
        self.assertIn("Socket_Path=", linux)
        self.assertIn("Loadfile_Flag=replace", linux)

    def test_metadata_requires_matching_hash_and_size(self) -> None:
        from build.common import BuildError
        from build.verify import check_umpv_metadata

        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary)
            binary = stage / "umpv.exe"
            binary.write_bytes(b"x" * 40960)
            manifest = {
                "umpv": {
                    "asset": "umpv.exe",
                    "version": "1.1.0",
                    "size": binary.stat().st_size,
                    "sha256": sha256_file(binary),
                }
            }
            check_umpv_metadata(stage, manifest, "windows-x64")
            manifest["umpv"]["sha256"] = "0" * 64
            with self.assertRaises(BuildError):
                check_umpv_metadata(stage, manifest, "windows-x64")
            manifest["umpv"]["sha256"] = sha256_file(binary)
            manifest["umpv"]["size"] = 1
            with self.assertRaises(BuildError):
                check_umpv_metadata(stage, manifest, "windows-x64")

    def test_registration_scripts_are_per_user_and_dedicated(self) -> None:
        windows = ROOT / "installer" / "windows"
        for name in ("umpv-register.ps1", "umpv-unregister.ps1"):
            text = (windows / name).read_text(encoding="utf-8-sig")
            self.assertNotIn("HKLM", text, name)
            self.assertIn("mpv-playkit.umpv", text, name)
        register = (windows / "umpv-register.ps1").read_text(encoding="utf-8-sig")
        for marker in (
            "Applications\\umpv.exe",
            "App Paths",
            "RegisteredApplications",
            "Software\\Clients\\Media\\mpv-playkit-umpv\\Capabilities",
            "OpenWithProgids",
            "SupportedTypes",
        ):
            self.assertIn(marker, register)
        unregister = (windows / "umpv-unregister.ps1").read_text(encoding="utf-8-sig")
        for marker in (
            "Applications\\umpv.exe",
            "App Paths",
            "RegisteredApplications",
            "Software\\Clients\\Media\\mpv-playkit-umpv",
            "OpenWithProgids",
            "SupportedTypes",
        ):
            self.assertIn(marker, unregister)
        for name in ("umpv-register.cmd", "umpv-unregister.cmd"):
            text = (windows / name).read_text(encoding="utf-8")
            self.assertIn("powershell.exe", text)
            self.assertIn(".ps1", text)

    def test_required_package_files(self) -> None:
        from build import verify

        self.assertIn("umpv.conf", verify.REQUIRED)
        for name in (
            "umpv.exe",
            "installer/windows/umpv-register.ps1",
            "installer/windows/umpv-unregister.ps1",
            "installer/windows/umpv-register.cmd",
            "installer/windows/umpv-unregister.cmd",
        ):
            self.assertIn(name, verify.WINDOWS_REQUIRED)
        self.assertIn("umpv", verify.LINUX_REQUIRED)


class ModeLauncherTests(unittest.TestCase):
    def test_modes_are_shipped(self) -> None:
        modes = ROOT / "installer" / "modes"
        for name in (
            "pure.cmd",
            "pure.sh",
            "test.cmd",
            "test.sh",
            "benchmark.cmd",
            "benchmark.sh",
            "test.conf",
            "benchmark.conf",
            "README.md",
        ):
            self.assertTrue((modes / name).is_file(), name)

    def test_modes_ignore_portable_configuration(self) -> None:
        modes = ROOT / "installer" / "modes"
        for name in ("pure.cmd", "pure.sh", "test.cmd", "test.sh", "benchmark.cmd", "benchmark.sh"):
            text = (modes / name).read_text(encoding="utf-8")
            self.assertIn("--config=no", text, name)
        for name in ("test.cmd", "test.sh", "benchmark.cmd", "benchmark.sh"):
            text = (modes / name).read_text(encoding="utf-8")
            self.assertIn("--include", text, name)
        benchmark = (modes / "benchmark.conf").read_text(encoding="utf-8")
        for profile in ("bench_api_1", "bench_api_2", "bench_api_3", "bench_render_1", "bench_render_2"):
            self.assertIn(f"[{profile}]", benchmark)
        test = (modes / "test.conf").read_text(encoding="utf-8")
        self.assertIn("idle=once", test)
        self.assertIn("vo=gpu-next", test)


class ScriptContentTests(unittest.TestCase):
    def _options(self, name: str) -> dict[str, str]:
        text = (ROOT / "config" / "common" / "script-opts" / name).read_text(encoding="utf-8")
        result = {}
        for line in text.splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            result[key.strip()] = value.strip()
        return result

    def test_input_plus_bindings_match_the_menu(self) -> None:
        script = (ROOT / "scripts" / "local" / "input_plus.lua").read_text(encoding="utf-8")
        menu = (ROOT / "config" / "common" / "menu.conf").read_text(encoding="utf-8")
        referenced = set(re.findall(r"script-binding input_plus/([\w-]+)", menu))
        referenced.update(re.findall(r"script-message-to input_plus ([\w-]+)", menu))
        for name in referenced:
            if name == "lazy-helper":
                self.assertIn('register_script_message("lazy-helper"', script)
            else:
                self.assertIn(f'add_key_binding(nil, "{name}"', script, name)
        self.assertNotIn("powershell.exe", script.casefold())
        self.assertNotIn("-NoProfile", script)
        self.assertIn('pcall(require, "mp.input")', script)
        self.assertNotIn("type(mp.input)", script)
        options = self._options("input_plus.conf")
        self.assertEqual(options.get("load"), "yes")
        self.assertIn("chapter_keywords", options)
        self.assertEqual(options.get("speed_target"), "3")

    def test_shader_menu_and_bindings_cover_declared_targets(self) -> None:
        from build.shaders import shader_targets

        menu = (ROOT / "config" / "common" / "menu.conf").read_text(encoding="utf-8")
        bindings = (ROOT / "config" / "common" / "input.conf").read_text(encoding="utf-8")
        targets = set(shader_targets())
        self.assertTrue(targets)
        for text, label in ((menu, "menu"), (bindings, "input")):
            referenced = {
                "portable_config/" + match
                for match in re.findall(r"~~/(shaders/[^\"']+\.glsl)", text)
            }
            self.assertTrue(referenced, label)
            self.assertLessEqual(referenced, targets, label)
        # The curated shortcuts must point at real, declared targets.
        curated = {
            "portable_config/shaders/FSRCNNX/FSRCNNX_x2_16_0_4_1.glsl",
            "portable_config/shaders/EDI/nnedi3_nns64_win8x4.glsl",
            "portable_config/shaders/RAISR/ravu_lite_r3.glsl",
            "portable_config/shaders/ArtCNN/ArtCNN_C4F16.glsl",
            "portable_config/shaders/ACNet/acnet_f8b8.glsl",
            "portable_config/shaders/ACNet/arnet_f8b8.glsl",
            "portable_config/shaders/CuNNy/CuNNy-2x12-SOFT.glsl",
            "portable_config/shaders/CuNNy/CuNNy-4x32-SOFT.glsl",
            "portable_config/shaders/AiUpscale/Photo/2x/AiUpscale_Medium_2x_Photo.glsl",
            "portable_config/shaders/Anime4K/Anime4K_Restore_CNN_L.glsl",
            "portable_config/shaders/Anime4K/Anime4K_Upscale_GAN_x2_M.glsl",
            "portable_config/shaders/CfL/CfL_Prediction_Lite.glsl",
            "portable_config/shaders/CfL/JointBilateral.glsl",
            "portable_config/shaders/nlmeans/nlmeans.glsl",
            "portable_config/shaders/Deband/hdeband.glsl",
            "portable_config/shaders/ETC/PixelClipper.glsl",
            "portable_config/shaders/Adaptive_sharpen/Adaptive_sharpen_lite_RT.glsl",
        }
        self.assertLessEqual(curated, targets)
        for target in curated:
            quoted = f'"~~/{target.removeprefix("portable_config/")}"'
            self.assertIn(quoted, menu, target)
            self.assertIn(quoted, bindings, target)
        self.assertIn('change-list glsl-shaders clr ""', menu)
        self.assertIn("Ctrl+`", bindings)
        shader_keys = set(re.findall(r"^(\S+)\s+change-list glsl-shaders toggle", bindings, re.M))
        self.assertEqual(
            shader_keys,
            {f"Ctrl+{key}" for key in (*"1234567890", "!", "@", "SHARP", "$", "%", "^", "&")},
        )
        for excluded in ("QCOM", "Ani4Kv2", "AniSD", "k7", "AnimeJaNai", "ESRGAN"):
            self.assertNotIn(excluded, menu)
            self.assertNotIn(excluded, bindings)

    def test_thumbfast_options_and_cache_guards(self) -> None:
        options = self._options("thumbfast.conf")
        self.assertEqual(options.get("thumbnail_hwdec"), "no")
        self.assertEqual(options.get("max_cache_files"), "400")
        self.assertEqual(options.get("max_cache_age_days"), "30")
        self.assertEqual(options.get("failure_limit"), "3")
        self.assertEqual(options.get("retry_seconds"), "60")
        script = (ROOT / "scripts" / "local" / "thumbfast.lua").read_text(encoding="utf-8")
        for marker in ("thumbnail_hwdec", "abort_async_command", "overlay-add", "cleanup_cache", "is_still_image"):
            self.assertIn(marker, script)

    def test_native_context_menu_is_loaded(self) -> None:
        mpv_conf = (ROOT / "config" / "common" / "mpv.conf").read_text(encoding="utf-8")
        self.assertIn("load-context-menu=yes", mpv_conf)
        self.assertTrue((ROOT / "config" / "common" / "menu.conf").is_file())
        input_conf = (ROOT / "config" / "common" / "input.conf").read_text(encoding="utf-8")
        self.assertIn("Ctrl+MBTN_RIGHT context-menu", input_conf)

    def test_uosc_options_keep_the_documented_enhancements(self) -> None:
        options = self._options("uosc.conf")
        self.assertEqual(options.get("scale"), "0")
        self.assertEqual(options.get("autoload"), "yes")
        self.assertIn("en", options.get("languages", "").split(","))
        for name in ("video_types", "audio_types", "image_types", "subtitle_types"):
            self.assertTrue(options.get(name), name)


class ReleaseChecksumTests(unittest.TestCase):
    def test_checksums_only_list_published_assets(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "manifest.json").write_text("{}\n", encoding="utf-8")
            (root / "mpv-PlayKit-2026.11-windows-x64.zip").write_bytes(b"zip")
            (root / "release-notes.md").write_text("notes\n", encoding="utf-8")
            (root / "SHA256SUMS").write_text("stale\n", encoding="utf-8")
            names = [line.split("  ", 1)[1] for line in checksum_lines(root)]
            self.assertEqual(
                names,
                ["manifest.json", "mpv-PlayKit-2026.11-windows-x64.zip"],
            )


class SmokePatternTests(unittest.TestCase):
    def test_script_load_failures_are_fatal(self) -> None:
        from build.smoke import FATAL_PATTERNS

        for text in (
            "Error loading script update-check.lua",
            "Error loading Lua script: thumbfast.lua",
            "Lua error: bad argument",
        ):
            self.assertIsNotNone(FATAL_PATTERNS.search(text), text)
        self.assertIsNone(FATAL_PATTERNS.search("playing 1x1.png normally"))


class ForbiddenContentTests(unittest.TestCase):
    def test_forbidden_paths_are_case_insensitive(self) -> None:
        from build.common import BuildError
        from build.verify import check_forbidden

        for path in (
            "portable_config/SHADERS/x.txt",
            "portable_config/VS/x.txt",
            "BASELINE/file.conf",
            "portable_config/SAVED-PROPS.JSON",
            "portable_config/UPDATE-CHECK-STATE.JSON",
            "a/b.GLSL",
            "a/b.VPY",
            "a/b.ONNX",
            "portable_config/shaders/undeclared.glsl",
        ):
            with self.assertRaises(BuildError, msg=path):
                check_forbidden(path)
        check_forbidden("portable_config/scripts/uosc/main.lua")
        check_forbidden("portable_config/shaders", is_dir=True)
        check_forbidden("portable_config/shaders/Anime4K", is_dir=True)
        with self.assertRaises(BuildError):
            check_forbidden("portable_config/shaders/x.txt")

    def test_declared_shaders_are_allowed(self) -> None:
        from build.common import BuildError
        from build.shaders import shader_targets
        from build.verify import check_forbidden

        targets = shader_targets()
        self.assertTrue(targets)
        for target in targets:
            check_forbidden(target)
            check_forbidden(f"mpv-PlayKit-2026.11-windows-x64/{target}")
        with self.assertRaises(BuildError):
            check_forbidden("portable_config/shaders/not-in-manifest.glsl")


class ZipSafetyTests(unittest.TestCase):
    def test_rejects_traversal(self) -> None:
        from build.common import safe_extract_zip

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            archive = root / "bad.zip"
            with zipfile.ZipFile(archive, "w") as handle:
                handle.writestr("../escape.txt", "bad")
            with self.assertRaises(Exception):
                safe_extract_zip(archive, root / "out")


class ArchiveLinkTests(unittest.TestCase):
    def _tar_with_link(self, root: Path, linkname: str) -> Path:
        asset = root / "links.tar.gz"
        with tarfile.open(asset, "w:gz") as archive:
            info = tarfile.TarInfo("top/bin/link")
            info.type = tarfile.SYMTYPE
            info.linkname = linkname
            archive.addfile(info)
        return asset

    def test_symlink_escape_rejected(self) -> None:
        from build.verify import list_archive

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for linkname in ("../../etc/passwd", "/etc/passwd", "C:\\Windows\\win.ini"):
                asset = self._tar_with_link(root, linkname)
                with self.assertRaises(Exception, msg=linkname):
                    list_archive(asset, "top")
                asset.unlink()

    def test_symlink_inside_package_allowed(self) -> None:
        from build.verify import list_archive

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            asset = self._tar_with_link(root, "../lib/x")
            self.assertEqual(list_archive(asset, "top"), ["top/bin/link"])

    def test_tar_directories_get_a_trailing_slash(self) -> None:
        from build.verify import list_archive

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            asset = root / "dirs.tar.gz"
            with tarfile.open(asset, "w:gz") as archive:
                for name in ("top", "top/portable_config/shaders"):
                    info = tarfile.TarInfo(name)
                    info.type = tarfile.DIRTYPE
                    info.mode = 0o755
                    archive.addfile(info)
                info = tarfile.TarInfo("top/portable_config/shaders/demo.glsl")
                info.size = 1
                archive.addfile(info, io.BytesIO(b"x"))
            self.assertEqual(
                list_archive(asset, "top"),
                [
                    "top/",
                    "top/portable_config/shaders/",
                    "top/portable_config/shaders/demo.glsl",
                ],
            )

    def test_package_link_target(self) -> None:
        from build.package import safe_link_target

        self.assertEqual(safe_link_target("mpv/bin/link", "../lib/x"), "../lib/x")
        # Two levels up stays inside the package root (mpv/bin -> mpv -> root).
        self.assertEqual(
            safe_link_target("mpv/bin/link", "../../etc/passwd"), "../../etc/passwd"
        )
        for linkname in ("../../../etc/passwd", "/etc/passwd", "C:\\Windows\\win.ini"):
            with self.assertRaises(Exception, msg=linkname):
                safe_link_target("mpv/bin/link", linkname)


class SquashfsTests(unittest.TestCase):
    def test_find_offset(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "fake.AppImage"
            path.write_bytes(b"x" * 1234 + b"hsqs" + b"y" * 10)
            self.assertEqual(find_squashfs_offset(path), 1234)

    def test_hook_selection(self) -> None:
        for name in (
            "05-self-updater.hook",
            "05-self-update.hook",
            "05-get-yt-dlp.hook",
            "05-download-yt-dlp.hook",
            "05-Self-Updater.hook",
            "05-GET-YT-DLP.hook",
        ):
            self.assertTrue(hook_is_removed(name, DEFAULT_REMOVED_HOOKS), name)
        for name in (
            "01-check-ca-certs.hook",
            "01-path-mapping-hardcoded.hook",
            "05-fix-namespaces.hook",
        ):
            self.assertFalse(hook_is_removed(name, DEFAULT_REMOVED_HOOKS), name)


class UpdateCheckerTests(unittest.TestCase):
    def test_gate_precedes_network(self) -> None:
        text = (ROOT / "updater" / "update-check.lua").read_text(encoding="utf-8")
        gate = text.find("truthy_disabled(opts.enabled)")
        subprocess_call = text.find('name = "subprocess"')
        self.assertNotEqual(gate, -1)
        self.assertNotEqual(subprocess_call, -1)
        self.assertLess(gate, subprocess_call)
        self.assertIn("100pangci/mpv_PlayKit_TLS", (ROOT / "config" / "common" / "script-opts" / "update-check.conf").read_text(encoding="utf-8"))
        self.assertNotIn("os.execute", text)
        self.assertNotIn("io.popen", text)

    def test_gate_check_rejects_spacing_variants(self) -> None:
        from build.verify import update_check_gate_ok

        gate = "if truthy_disabled(opts.enabled) then return end\n"
        self.assertTrue(update_check_gate_ok(gate + 'name = "subprocess"'))
        self.assertTrue(update_check_gate_ok(gate + 'name="subprocess"'))
        self.assertFalse(update_check_gate_ok('name="subprocess"\n' + gate))
        self.assertFalse(update_check_gate_ok(gate))

    def test_saved_disable_keeps_menu_reset(self) -> None:
        text = (ROOT / "updater" / "update-check.lua").read_text(encoding="utf-8")
        # A saved disabled state must not return before the bindings are
        # registered, otherwise the in-player "reset" action disappears.
        self.assertIn(
            "if state.disabled == true then\n"
            "\t\tauto_check_allowed = false\n"
            "\t\tmp.msg.info",
            text,
        )
        self.assertIn("if auto_check_allowed then", text)
        guards = text.split("local function run_check(force)", 1)[1].split("local now = os.time()", 1)[0]
        for guard in ("state.disabled", "not local_version or not parse_version(local_version)"):
            self.assertRegex(guards, rf"(?m)^\tif {re.escape(guard)} then\n[^\n]*\n\t\treturn\n\tend")

    def test_disabled_config_returns_before_state_or_network(self) -> None:
        text = (ROOT / "updater" / "update-check.lua").read_text(encoding="utf-8")
        gate = text.find("truthy_disabled(opts.enabled)")
        state_path = text.find("local state_path")
        subprocess_call = text.find('name = "subprocess"')
        self.assertNotEqual(gate, -1)
        self.assertNotEqual(state_path, -1)
        self.assertNotEqual(subprocess_call, -1)
        self.assertLess(gate, state_path)
        self.assertLess(state_path, subprocess_call)

    def test_in_flight_disable_stops_the_next_http_client(self) -> None:
        text = (ROOT / "updater" / "update-check.lua").read_text(encoding="utf-8")
        marker = text.find(
            "The user may have disabled the checker while curl/wget was in"
        )
        self.assertNotEqual(marker, -1)
        self.assertLess(marker, text.find("try(index + 1)"))
        self.assertIn(
            "if state.disabled then\n"
            "\t\t\t\tchecking = false\n"
            "\t\t\t\treturn\n"
            "\t\t\tend",
            text,
        )

    def test_reset_clears_persistent_disable(self) -> None:
        text = (ROOT / "updater" / "update-check.lua").read_text(encoding="utf-8")
        reset = text.find('mp.add_key_binding(nil, "reset"')
        self.assertNotEqual(reset, -1)
        tail = text[reset:]
        self.assertIn("state.disabled = false", tail)
        self.assertIn("state.snoozed_until = 0", tail)
        self.assertIn("run_check(true)", tail)
        # The disable/reset bindings must exist regardless of saved state.
        self.assertIn('mp.add_key_binding(nil, "disable"', text)
        self.assertIn('mp.add_key_binding(nil, "check-now"', text)
        self.assertIn('mp.add_key_binding(nil, "open-release"', text)
        self.assertIn('mp.add_key_binding(nil, "snooze"', text)

    def test_state_write_failures_warn_instead_of_aborting(self) -> None:
        text = (ROOT / "updater" / "update-check.lua").read_text(encoding="utf-8")
        self.assertIn("could not write state file", text)
        self.assertIn("could not replace state file", text)
        # Temporary file + rename keeps a half-written state from replacing a
        # good one, and a failed write only warns.
        self.assertIn("local temp_path = state_path .. \".tmp\"", text)
        self.assertIn("os.remove(temp_path)", text)
        start = text.find("local function write_state()")
        end = text.find("local auto_check_allowed", start)
        self.assertNotEqual(start, -1)
        self.assertNotEqual(end, -1)
        # Only log via mp.msg.error; a failed state write must not call Lua's
        # error() and abort the script.
        body = text[start:end].replace("mp.msg.error(", "")
        self.assertNotIn("error(", body)


class LicensePinningTests(unittest.TestCase):
    def test_license_sources_use_repository_and_ref(self) -> None:
        _, components = load_manifests()
        for identifier, component in components.items():
            for item in component["license"]["files"]:
                self.assertNotIn("url", item, f"{identifier}/{item['path']}")
                self.assertTrue(item.get("repository"), f"{identifier}/{item['path']}")
                self.assertTrue(item.get("ref"), f"{identifier}/{item['path']}")

    def test_raw_url_uses_the_pinned_commit(self) -> None:
        from build.upstream import raw_url

        commit = "a" * 40
        url = raw_url("google/material-design-icons", commit, "LICENSE")
        self.assertEqual(
            url,
            f"https://raw.githubusercontent.com/google/material-design-icons/{commit}/LICENSE",
        )
        self.assertNotIn("/main/", url)
        self.assertNotIn("/master/", url)

    def _raw_component(self, shader: bytes) -> dict:
        return {
            "id": "demo-shader",
            "kind": "raw-files",
            "platforms": "all",
            "upstream": "owner/repo",
            "ref": "v1",
            "version": "v1",
            "files": [
                {
                    "source": "shaders/demo.glsl",
                    "target": "portable_config/shaders/Demo/demo.glsl",
                    "sha256": hashlib.sha256(shader).hexdigest(),
                    "license": "MIT",
                }
            ],
            "license": {
                "spdx": "MIT",
                "files": [
                    {
                        "path": "MIT.txt",
                        "license": "MIT",
                        "repository": "spdx/license-list-data",
                        "ref": "v1",
                        "source_path": "text/MIT.txt",
                    }
                ],
            },
        }

    def test_raw_component_resolver_pins_files(self) -> None:
        from unittest import mock

        from build.upstream import resolve_component

        shader = b"//!HOOK MAIN\n//!BIND HOOKED\n"
        license_text = b"MIT license text\n"

        def fake_download(url: str, **kwargs) -> bytes:
            return license_text if url.endswith("MIT.txt") else shader

        with mock.patch("build.upstream.resolve_commit", return_value="c" * 40), \
                mock.patch("build.upstream.download_raw", side_effect=fake_download):
            locked = resolve_component(self._raw_component(shader))

        self.assertEqual(locked["kind"], "raw-files")
        self.assertEqual(locked["commit"], "c" * 40)
        self.assertEqual(locked["files"][0]["target"], "portable_config/shaders/Demo/demo.glsl")
        self.assertEqual(locked["files"][0]["sha256"], hashlib.sha256(shader).hexdigest())
        self.assertIn(f"/{'c' * 40}/shaders/demo.glsl", locked["files"][0]["url"])
        self.assertEqual(
            locked["license"]["files"][0]["sha256"],
            hashlib.sha256(license_text).hexdigest(),
        )

    def test_raw_component_hash_mismatch_fails_closed(self) -> None:
        from unittest import mock

        from build.common import BuildError
        from build.upstream import resolve_component

        component = self._raw_component(b"expected shader\n")

        def fake_download(url: str, **kwargs) -> bytes:
            return b"MIT license text\n" if url.endswith("MIT.txt") else b"changed shader\n"

        with mock.patch("build.upstream.resolve_commit", return_value="c" * 40), \
                mock.patch("build.upstream.download_raw", side_effect=fake_download):
            with self.assertRaises(BuildError):
                resolve_component(component)

    def test_raw_fetch_verifies_and_records_paths(self) -> None:
        from unittest import mock

        from build.fetch import fetch_component

        shader = b"//!HOOK MAIN\n"
        license_text = b"MIT license text\n"
        commit = "c" * 40
        component = {
            "id": "demo-shader",
            "kind": "raw-files",
            "version": "v1",
            "commit": commit,
            "files": [
                {
                    "source": "shaders/demo.glsl",
                    "target": "portable_config/shaders/Demo/demo.glsl",
                    "url": f"https://raw.githubusercontent.com/owner/repo/{commit}/shaders/demo.glsl",
                    "sha256": hashlib.sha256(shader).hexdigest(),
                }
            ],
            "license": {
                "files": [
                    {
                        "path": "MIT.txt",
                        "commit": commit,
                        "url": f"https://raw.githubusercontent.com/spdx/license-list-data/{commit}/text/MIT.txt",
                        "sha256": hashlib.sha256(license_text).hexdigest(),
                    }
                ]
            },
        }

        def fake_download(url: str, destination: Path, **kwargs) -> tuple[str, int]:
            payload = shader if url.endswith(".glsl") else license_text
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(payload)
            return hashlib.sha256(payload).hexdigest(), len(payload)

        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary)
            with mock.patch("build.fetch.download", side_effect=fake_download):
                entry = fetch_component(component, work)
            self.assertEqual(entry["kind"], "raw-files")
            self.assertEqual(entry["files"][0]["sha256"], hashlib.sha256(shader).hexdigest())
            self.assertTrue((work / entry["files"][0]["local_path"]).is_file())
            self.assertTrue((work / entry["license_files"][0]["local_path"]).is_file())

    def test_committed_lock_licenses_are_pinned(self) -> None:
        lock = read_json(ROOT / "sources.lock.json")
        for identifier, component in lock["components"].items():
            for item in component["license"]["files"]:
                self.assertRegex(item["commit"], r"^[0-9a-f]{40}$", identifier)
                self.assertRegex(item["sha256"], r"^[0-9a-f]{64}$", identifier)
                self.assertIn(f"/{item['commit']}/", item["url"], identifier)
                self.assertNotRegex(item["url"], r"/(main|master|latest)/", identifier)
                self.assertTrue(item.get("repository"), identifier)

    def _component(self) -> dict:
        return {
            "id": "demo",
            "kind": "binary",
            "platforms": ["windows-x64"],
            "upstream": "owner/repo",
            "release": {"mode": "latest"},
            "asset": {
                "pattern": r"^demo-(?P<commit>[0-9a-f]+)\.bin$",
                "version": "{commit}",
                "commit": "{commit}",
                "commit_repository": "player/mpv",
            },
            "license": {
                "spdx": "MIT",
                "files": [
                    {
                        "path": "LICENSE",
                        "license": "MIT",
                        "repository": "player/mpv",
                        "ref": "{commit}",
                    }
                ],
            },
        }

    def _release(self) -> dict:
        return {
            "tag_name": "v1",
            "html_url": "https://example.invalid/v1",
            "published_at": "2026-01-01T00:00:00Z",
            "assets": [
                {
                    "name": "demo-abc123.bin",
                    "id": 1,
                    "url": "https://api.example.invalid/assets/1",
                    "browser_download_url": "https://example.invalid/demo.bin",
                    "size": 10,
                    "digest": "sha256:" + "b" * 64,
                }
            ],
        }

    def test_resolver_records_pinned_license_provenance(self) -> None:
        from unittest import mock

        from build.upstream import resolve_component

        with mock.patch("build.upstream.get_release", return_value=self._release()), \
                mock.patch("build.upstream.resolve_commit", return_value="c" * 40), \
                mock.patch("build.upstream.download_raw", return_value=b"MIT text\n"):
            locked = resolve_component(self._component())

        self.assertEqual(locked["commit"], "c" * 40)
        entry = locked["license"]["files"][0]
        self.assertEqual(entry["repository"], "player/mpv")
        self.assertEqual(entry["commit"], "c" * 40)
        self.assertEqual(entry["source_path"], "LICENSE")
        self.assertEqual(
            entry["url"],
            f"https://raw.githubusercontent.com/player/mpv/{'c' * 40}/LICENSE",
        )
        self.assertEqual(entry["sha256"], hashlib.sha256(b"MIT text\n").hexdigest())

    def test_unavailable_license_fails_closed(self) -> None:
        from unittest import mock

        from build.common import BuildError
        from build.upstream import resolve_component

        with mock.patch("build.upstream.get_release", return_value=self._release()), \
                mock.patch("build.upstream.resolve_commit", return_value="c" * 40), \
                mock.patch(
                    "build.upstream.download_raw",
                    side_effect=BuildError("license unavailable"),
                ):
            with self.assertRaises(BuildError):
                resolve_component(self._component())


class RobustnessTests(unittest.TestCase):
    """The build must fail loudly but survive transient upstream problems."""

    def test_stable_appimage_pins_player_and_packaging_licenses(self) -> None:
        from build.upstream import resolve_component

        _, components = load_manifests()
        release = {
            "tag_name": "v0.42.0@2026-11-07_1794059289",
            "html_url": "https://example.invalid/r",
            "published_at": "2026-11-07T00:00:00Z",
            "assets": [
                {
                    "name": "mpv-v0.42.0-anylinux-x86_64.AppImage",
                    "id": 1,
                    "url": "https://api.example.invalid/assets/1",
                    "browser_download_url": "https://example.invalid/mpv.AppImage",
                    "size": 10,
                    "digest": "sha256:" + "b" * 64,
                }
            ],
        }
        player_commit = "d" * 40
        packaging_commit = "e" * 40
        with (
            mock.patch("build.upstream.get_release", return_value=release) as get_release,
            mock.patch(
                "build.upstream.github_json",
                side_effect=[{"sha": player_commit}, {"sha": packaging_commit}],
            ) as github_json,
            mock.patch("build.upstream.download_raw", return_value=b"license\n"),
        ):
            locked = resolve_component(components["mpv-linux"])
        get_release.assert_called_once_with("pkgforge-dev/mpv-AppImage", "latest", None)
        self.assertEqual(
            github_json.call_args_list,
            [
                mock.call("https://api.github.com/repos/mpv-player/mpv/commits/v0.42.0"),
                mock.call(
                    "https://api.github.com/repos/pkgforge-dev/mpv-AppImage/commits/"
                    "v0.42.0%402026-11-07_1794059289"
                ),
            ],
        )
        self.assertEqual(locked["version"], "v0.42.0")
        self.assertEqual(locked["commit"], player_commit)
        self.assertEqual(
            {item["path"]: item["commit"] for item in locked["license"]["files"]},
            {"LICENSE": packaging_commit, "LICENSE.GPL": player_commit, "LICENSE.LGPL": player_commit},
        )

    def _http_error(self, code: int):
        import io
        import urllib.error

        return urllib.error.HTTPError(
            "https://example.invalid/x", code, "boom", {}, io.BytesIO(b"body")
        )

    def test_missing_asset_is_not_retried(self) -> None:
        from unittest import mock

        from build.common import BuildError
        from build.fetch import download

        with tempfile.TemporaryDirectory() as temporary:
            destination = Path(temporary) / "asset.bin"
            with mock.patch(
                "build.fetch.urllib.request.urlopen", side_effect=self._http_error(404)
            ) as opener, mock.patch("build.fetch.time.sleep") as sleep:
                with self.assertRaises(BuildError) as context:
                    download("https://example.invalid/asset.bin", destination)
            self.assertEqual(opener.call_count, 1)
            sleep.assert_not_called()
            # The message must tell the operator what to do next.
            self.assertIn("build.resolve", str(context.exception))
            self.assertFalse(destination.exists())

    def test_transient_http_error_is_retried(self) -> None:
        from unittest import mock

        from build.fetch import download

        payload = b"x" * 64

        class Response:
            def __init__(self, data: bytes) -> None:
                self._data = data

            def read(self, size: int = -1) -> bytes:
                block, self._data = self._data, b""
                return block

            def __enter__(self) -> "Response":
                return self

            def __exit__(self, *exc) -> None:
                return None

        with tempfile.TemporaryDirectory() as temporary:
            destination = Path(temporary) / "asset.bin"
            with mock.patch(
                "build.fetch.urllib.request.urlopen",
                side_effect=[self._http_error(503), Response(payload)],
            ) as opener, mock.patch("build.fetch.time.sleep"):
                digest, size = download("https://example.invalid/asset.bin", destination)
            self.assertEqual(opener.call_count, 2)
            self.assertEqual(size, len(payload))
            self.assertEqual(digest, hashlib.sha256(payload).hexdigest())
            self.assertEqual(destination.read_bytes(), payload)

    def test_github_request_retries_gateway_errors(self) -> None:
        from unittest import mock

        from build.common import BuildError
        from build.upstream import github_request

        with mock.patch(
            "build.upstream.urllib.request.urlopen", side_effect=self._http_error(502)
        ) as opener, mock.patch("build.upstream.time.sleep"):
            with self.assertRaises(BuildError):
                github_request("https://api.github.com/x", retries=3)
        self.assertEqual(opener.call_count, 3)

    def test_github_request_does_not_retry_client_errors(self) -> None:
        from unittest import mock

        from build.common import BuildError
        from build.upstream import github_request

        with mock.patch(
            "build.upstream.urllib.request.urlopen", side_effect=self._http_error(403)
        ) as opener, mock.patch("build.upstream.time.sleep") as sleep:
            with self.assertRaises(BuildError):
                github_request("https://api.github.com/x")
        self.assertEqual(opener.call_count, 1)
        sleep.assert_not_called()

    def test_cli_reports_build_error_without_traceback(self) -> None:
        import contextlib
        import io

        from build.common import BuildError, run_cli

        def broken() -> int:
            raise BuildError("upstream asset no longer exists")

        stderr = io.StringIO()
        with self.assertRaises(SystemExit) as context:
            with contextlib.redirect_stderr(stderr):
                run_cli(broken)
        self.assertEqual(context.exception.code, 2)
        self.assertIn("upstream asset no longer exists", stderr.getvalue())
        self.assertNotIn("Traceback", stderr.getvalue())

    def test_cli_passes_through_result_codes(self) -> None:
        from build.common import run_cli

        with self.assertRaises(SystemExit) as context:
            run_cli(lambda: 1)
        self.assertEqual(context.exception.code, 1)

    def test_workflow_cache_key_ignores_lock_timestamp(self) -> None:
        from build.common import load_yaml

        workflow = load_yaml(ROOT / ".github" / "workflows" / "build.yml")
        for platform in ("windows-x64", "linux-x64"):
            steps = workflow["jobs"][platform]["steps"]
            restore = next(
                step for step in steps if step.get("name") == "Restore download cache"
            )
            key = restore["with"]["key"]
            self.assertIn("steps.lock.outputs.key", key, platform)
            # Both the lock file bytes and the candidate lock's hash change on
            # every resolve, so neither may appear in the cache key.
            self.assertNotIn("hashFiles('sources.lock.json')", key, platform)
            self.assertNotIn("inputs.lock_sha256", key, platform)
            # The key must be computed after the candidate lock is installed.
            names = [step.get("name") for step in steps]
            self.assertLess(
                names.index("Install verified candidate lock"),
                names.index("Compute download cache key"),
                platform,
            )
            compute = next(
                step for step in steps if step.get("name") == "Compute download cache key"
            )
            self.assertIn("--content-hash", compute["run"], platform)


class LockfileTests(unittest.TestCase):
    def test_content_hash_ignores_generated_at(self) -> None:
        from build.lockfile import content_hash, verify_lock_file

        with tempfile.TemporaryDirectory() as temporary:
            first = Path(temporary) / "a.json"
            second = Path(temporary) / "b.json"
            first.write_text(
                json.dumps({"generated_at": "2026-01-01T00:00:00Z", "components": {"x": {"a": 1}}}),
                encoding="utf-8",
            )
            second.write_text(
                json.dumps({"generated_at": "2026-02-02T00:00:00Z", "components": {"x": {"a": 1}}}),
                encoding="utf-8",
            )
            # The file bytes differ, so the exact-byte gate still distinguishes
            # them; the cache key must not, or every resolve would miss.
            self.assertNotEqual(sha256_file(first), sha256_file(second))
            self.assertEqual(content_hash(first), content_hash(second))
            third = Path(temporary) / "c.json"
            third.write_text(
                json.dumps({"generated_at": "2026-01-01T00:00:00Z", "components": {"x": {"a": 2}}}),
                encoding="utf-8",
            )
            self.assertNotEqual(content_hash(first), content_hash(third))

    def test_content_hash_cli_prints_key(self) -> None:
        import contextlib
        import io

        from build.lockfile import content_hash, main

        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "sources.lock.json"
            path.write_text('{"components": {}}\n', encoding="utf-8")
            buffer = io.StringIO()
            with contextlib.redirect_stdout(buffer):
                self.assertEqual(main(["--lock", str(path), "--content-hash"]), 0)
            self.assertEqual(buffer.getvalue().strip(), content_hash(path))

    def test_sha256_flag_is_required_without_content_hash(self) -> None:
        import contextlib
        import io

        from build.lockfile import main

        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "sources.lock.json"
            path.write_text('{"components": {}}\n', encoding="utf-8")
            with self.assertRaises(SystemExit):
                with contextlib.redirect_stderr(io.StringIO()):
                    main(["--lock", str(path)])

    def test_verified_bytes_match(self) -> None:
        from build.lockfile import verify_lock_file

        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "sources.lock.json"
            path.write_text('{"components": {}}\n', encoding="utf-8")
            digest = sha256_file(path)
            self.assertEqual(verify_lock_file(path, digest), digest)

    def test_changed_bytes_are_rejected(self) -> None:
        from build.common import BuildError
        from build.lockfile import verify_lock_file

        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "sources.lock.json"
            path.write_text('{"components": {}}\n', encoding="utf-8")
            with self.assertRaises(BuildError):
                verify_lock_file(path, "0" * 64)
            with self.assertRaises(BuildError):
                verify_lock_file(path, "not-a-sha256")


class DecideTests(unittest.TestCase):
    def _lock(self, version: str = "1", sha: str = "a" * 64, inputs: str = "inputs") -> dict:
        return {
            "inputs_hash": inputs,
            "components": {
                "mpv-windows": {
                    "version": version,
                    "commit": "c" * 40,
                    "upstream": "owner/repo",
                    "release_tag": "1",
                    "release_url": "https://example.invalid/1",
                    "asset_name": "a.7z",
                    "sha256": sha,
                    "license": {"spdx": "MIT", "files": []},
                }
            },
        }

    def _manifest(self, lock: dict) -> dict:
        return {
            "components": compact_components(lock),
            "inputs_hash": lock["inputs_hash"],
        }

    def test_no_changes_does_not_release(self) -> None:
        from build.decide import decide_release

        lock = self._lock()
        decision = decide_release(
            force=False,
            release={"tag_name": "v2026.10"},
            manifest=self._manifest(lock),
            old_lock=lock,
            new_lock=lock,
            local_inputs_hash=lock["inputs_hash"],
        )
        self.assertFalse(decision["release_needed"])
        self.assertFalse(decision["upstream_changed"])
        self.assertFalse(decision["inputs_changed"])
        self.assertFalse(decision["lock_changed"])
        self.assertEqual(decision["reason"], "no changes")

    def test_force_always_releases(self) -> None:
        from build.decide import decide_release

        lock = self._lock()
        decision = decide_release(
            force=True,
            release={"tag_name": "v2026.10"},
            manifest=self._manifest(lock),
            old_lock=lock,
            new_lock=lock,
            local_inputs_hash=lock["inputs_hash"],
        )
        self.assertTrue(decision["release_needed"])
        self.assertIn("forced", decision["reason"])

    def test_upstream_change_releases(self) -> None:
        from build.decide import decide_release

        old = self._lock()
        new = self._lock(version="2", sha="d" * 64)
        decision = decide_release(
            force=False,
            release={"tag_name": "v2026.10"},
            manifest=self._manifest(old),
            old_lock=old,
            new_lock=new,
            local_inputs_hash=new["inputs_hash"],
        )
        self.assertTrue(decision["release_needed"])
        self.assertTrue(decision["upstream_changed"])
        self.assertTrue(decision["lock_changed"])

    def test_inputs_change_releases(self) -> None:
        from build.decide import decide_release

        lock = self._lock()
        manifest = self._manifest(lock)
        manifest["inputs_hash"] = "older-inputs"
        decision = decide_release(
            force=False,
            release={"tag_name": "v2026.10"},
            manifest=manifest,
            old_lock=lock,
            new_lock=lock,
            local_inputs_hash=lock["inputs_hash"],
        )
        self.assertTrue(decision["release_needed"])
        self.assertTrue(decision["inputs_changed"])
        self.assertFalse(decision["upstream_changed"])

    def test_missing_manifest_releases(self) -> None:
        from build.decide import decide_release

        lock = self._lock()
        decision = decide_release(
            force=False,
            release={"tag_name": "v2026.10"},
            manifest=None,
            old_lock=lock,
            new_lock=lock,
            local_inputs_hash=lock["inputs_hash"],
        )
        self.assertTrue(decision["release_needed"])
        self.assertIn("no readable latest manifest", decision["reason"])

    def test_lock_only_repair_does_not_release(self) -> None:
        from build.decide import decide_release

        old = self._lock(version="0", sha="0" * 64)
        new = self._lock()
        decision = decide_release(
            force=False,
            release={"tag_name": "v2026.10"},
            manifest=self._manifest(new),
            old_lock=old,
            new_lock=new,
            local_inputs_hash=new["inputs_hash"],
        )
        self.assertFalse(decision["release_needed"])
        self.assertTrue(decision["lock_changed"])


class PlatformMpvTests(unittest.TestCase):
    def _lock(self) -> dict:
        return {
            "components": {
                "mpv-windows": {
                    "version": "20261021-git-e471496c56",
                    "commit": "a" * 40,
                    "provides": "mpv",
                    "platforms": ["windows-x64"],
                },
                "mpv-linux": {
                    "version": "v0.42.0",
                    "commit": "b" * 40,
                    "provides": "mpv",
                    "platforms": ["linux-x64"],
                },
            }
        }

    def test_each_platform_keeps_its_own_mpv(self) -> None:
        from build.release import mpv_for_platform

        windows = mpv_for_platform(self._lock(), "windows-x64")
        linux = mpv_for_platform(self._lock(), "linux-x64")
        self.assertEqual(windows["id"], "mpv-windows")
        self.assertEqual(windows["commit"], "a" * 40)
        self.assertEqual(linux["id"], "mpv-linux")
        self.assertEqual(linux["commit"], "b" * 40)
        self.assertNotEqual(windows["commit"], linux["commit"])

    def test_missing_mpv_is_fatal(self) -> None:
        from build.common import BuildError
        from build.release import mpv_for_platform

        with self.assertRaises(BuildError):
            mpv_for_platform({"components": {}}, "windows-x64")


class ScriptOptsTests(unittest.TestCase):
    def test_console_history_persists_under_cache(self) -> None:
        text = (
            ROOT / "config" / "common" / "script-opts" / "commands.conf"
        ).read_text(encoding="utf-8")
        options = {}
        for line in text.splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            options[key.strip()] = value.strip()
        # commands.lua ignores history_path unless persist_history is enabled.
        self.assertEqual(options.get("persist_history"), "yes")
        self.assertEqual(options.get("history_path"), "~~/_cache/command_history.txt")
        # The updater must preserve the same runtime file across updates.
        updater = (
            ROOT / "updater" / "helper" / "src" / "update.rs"
        ).read_text(encoding="utf-8")
        self.assertIn('"_cache/command_history.txt"', updater)


class LicenseVerifyTests(unittest.TestCase):
    def _entry(self, **overrides) -> dict:
        entry = {
            "license": "MIT",
            "commit": "a" * 40,
            "source_url": "https://raw.githubusercontent.com/owner/repo/"
            + "a" * 40
            + "/LICENSE",
            "sha256": "b" * 64,
        }
        entry.update(overrides)
        return entry

    def test_pinned_entry_passes(self) -> None:
        from build.verify import check_license_entry

        check_license_entry("licenses/demo/LICENSE", self._entry())

    def test_branch_urls_are_rejected(self) -> None:
        from build.common import BuildError
        from build.verify import check_license_entry

        for branch in ("main", "master", "latest"):
            url = f"https://raw.githubusercontent.com/owner/repo/{branch}/LICENSE"
            with self.assertRaises(BuildError, msg=branch):
                check_license_entry("licenses/demo/LICENSE", self._entry(source_url=url))

    def test_missing_commit_or_hash_is_rejected(self) -> None:
        from build.common import BuildError
        from build.verify import check_license_entry

        with self.assertRaises(BuildError):
            check_license_entry("licenses/demo/LICENSE", self._entry(commit=None))
        with self.assertRaises(BuildError):
            check_license_entry("licenses/demo/LICENSE", self._entry(sha256=None))

    def test_manifest_license_hashes_must_match_index(self) -> None:
        from build.common import BuildError
        from build.verify import check_manifest_license_files

        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary)
            (stage / "licenses" / "demo").mkdir(parents=True)
            (stage / "licenses" / "demo" / "LICENSE").write_text("MIT\n", encoding="utf-8")
            (stage / "licenses" / "INDEX.json").write_text(
                json.dumps(
                    {
                        "schema": 1,
                        "files": [
                            {
                                "component": "demo",
                                "file": "licenses/demo/LICENSE",
                                "license": "MIT",
                                "sha256": "b" * 64,
                                "commit": "a" * 40,
                                "source_url": "https://raw.githubusercontent.com/o/r/"
                                + "a" * 40
                                + "/LICENSE",
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            good = {
                "components": {
                    "demo": {
                        "license_files": [
                            {"path": "LICENSE", "license": "MIT", "sha256": "b" * 64}
                        ]
                    }
                }
            }
            check_manifest_license_files(stage, good)
            bad_hash = {
                "components": {
                    "demo": {
                        "license_files": [
                            {"path": "LICENSE", "license": "MIT", "sha256": "c" * 64}
                        ]
                    }
                }
            }
            with self.assertRaises(BuildError):
                check_manifest_license_files(stage, bad_hash)
            missing = {
                "components": {
                    "demo": {
                        "license_files": [
                            {"path": "OTHER", "license": "MIT", "sha256": "b" * 64}
                        ]
                    }
                }
            }
            with self.assertRaises(BuildError):
                check_manifest_license_files(stage, missing)


class ReleaseManifestTests(unittest.TestCase):
    VERSION = "2026.11"
    SOURCE_SHA = "c" * 40

    def _lock(self) -> dict:
        return {
            "schema": 1,
            "components": {
                "mpv-windows": {
                    "version": "20261021-git-e471496c56",
                    "commit": "a" * 40,
                    "upstream": "shinchiro/mpv-winbuild-cmake",
                    "release_tag": "20261021",
                    "release_url": "https://example.invalid/windows",
                    "asset_name": "mpv.7z",
                    "sha256": "1" * 64,
                    "provides": "mpv",
                    "platforms": ["windows-x64"],
                    "license": {"spdx": "GPL-2.0-or-later", "files": []},
                },
                "mpv-linux": {
                    "version": "v0.42.0",
                    "commit": "b" * 40,
                    "upstream": "pkgforge-dev/mpv-AppImage",
                    "release_tag": "v0.42.0@2026-11-07_1794059289",
                    "release_url": "https://example.invalid/linux",
                    "asset_name": "mpv.AppImage",
                    "sha256": "2" * 64,
                    "provides": "mpv",
                    "platforms": ["linux-x64"],
                    "license": {"spdx": "NOASSERTION", "files": []},
                },
            },
        }

    def _embedded(self, platform: str, identifier: str, version: str, commit: str, sha: str) -> dict:
        return {
            "schema": 1,
            "playkit_version": self.VERSION,
            "platform": platform,
            "source_commit": self.SOURCE_SHA,
            "inputs_hash": "i" * 64,
            "mpv": {"id": identifier, "version": version, "commit": commit},
            "components": {
                identifier: {"version": version, "commit": commit, "sha256": sha}
            },
        }

    def _dist(self, root: Path) -> Path:
        dist = root / "dist"
        dist.mkdir()
        windows_top = f"mpv-PlayKit-{self.VERSION}-windows-x64"
        linux_top = f"mpv-PlayKit-{self.VERSION}-linux-x64"
        windows_manifest = self._embedded(
            "windows-x64", "mpv-windows", "20261021-git-e471496c56", "a" * 40, "1" * 64
        )
        linux_manifest = self._embedded(
            "linux-x64", "mpv-linux", "v0.42.0", "b" * 40, "2" * 64
        )
        with zipfile.ZipFile(dist / f"{windows_top}.zip", "w") as archive:
            archive.writestr(f"{windows_top}/manifest.json", json.dumps(windows_manifest))
        payload = json.dumps(linux_manifest).encode("utf-8")
        with tarfile.open(dist / f"{linux_top}.tar.gz", "w:gz") as archive:
            info = tarfile.TarInfo(f"{linux_top}/manifest.json")
            info.size = len(payload)
            archive.addfile(info, io.BytesIO(payload))
        return dist

    def _args(self, root: Path, dist: Path, **extra) -> list[str]:
        lock = root / "sources.lock.json"
        lock.write_text(json.dumps(self._lock()), encoding="utf-8")
        args = [
            "--version", self.VERSION,
            "--tag", "v" + self.VERSION,
            "--dist", str(dist),
            "--lock", str(lock),
            "--repository", "owner/repo",
            "--out-dir", str(root / "release"),
            "--source-sha", self.SOURCE_SHA,
        ]
        for key, value in extra.items():
            args.extend([key, value])
        return args

    def test_release_manifest_names_each_platform_mpv(self) -> None:
        from build.release import main as release_main

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            dist = self._dist(root)
            self.assertEqual(release_main(self._args(root, dist)), 0)
            manifest = read_json(root / "release" / "manifest.json")
            windows = manifest["platforms"]["windows-x64"]
            linux = manifest["platforms"]["linux-x64"]
            self.assertEqual(windows["mpv_version"], "20261021-git-e471496c56")
            self.assertEqual(windows["mpv_commit"], "a" * 40)
            self.assertEqual(linux["mpv_version"], "v0.42.0")
            self.assertEqual(linux["mpv_commit"], "b" * 40)
            self.assertNotEqual(windows["mpv_commit"], linux["mpv_commit"])
            notes = (root / "release" / "release-notes.md").read_text(encoding="utf-8")
            self.assertIn("20261021-git-e471496c56", notes)
            self.assertIn("v0.42.0", notes)

    def test_release_rejects_a_package_from_another_commit(self) -> None:
        from build.common import BuildError
        from build.release import main as release_main

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            dist = self._dist(root)
            args = self._args(root, dist)
            args[args.index("--source-sha") + 1] = "d" * 40
            with self.assertRaises(BuildError):
                release_main(args)

    def test_release_rejects_a_different_lock(self) -> None:
        from build.common import BuildError
        from build.release import main as release_main

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            dist = self._dist(root)
            args = self._args(root, dist, **{"--expected-lock-sha256": "0" * 64})
            with self.assertRaises(BuildError):
                release_main(args)

    def test_packaged_shader_entries_compare_by_identity(self) -> None:
        from build.release import _raw_files

        locked = {
            "files": [
                {
                    "source": "shaders/demo.glsl",
                    "target": "portable_config/shaders/Demo/demo.glsl",
                    "license": "MIT",
                    "url": "https://example.invalid/demo.glsl",
                    "sha256": "3" * 64,
                    "size": 123,
                }
            ]
        }
        packaged = {
            "files": [
                {
                    "path": "portable_config/shaders/Demo/demo.glsl",
                    "license": "MIT",
                    "sha256": "3" * 64,
                    "size": 456,
                    "source_url": "https://example.invalid/demo.glsl",
                }
            ]
        }
        self.assertEqual(_raw_files(packaged), _raw_files(locked))


class WorkflowTests(unittest.TestCase):
    WORKFLOW_DIR = ROOT / ".github" / "workflows"

    def _workflow(self, name: str) -> dict:
        from build.common import load_yaml

        return load_yaml(self.WORKFLOW_DIR / name)

    def _triggers(self, name: str) -> dict:
        data = self._workflow(name)
        triggers = data.get("on")
        if triggers is None:
            # PyYAML follows YAML 1.1 and resolves the bare key `on` to True.
            triggers = data.get(True)
        return triggers or {}

    def _uses(self, data: dict):
        for job in (data.get("jobs") or {}).values():
            if job.get("uses"):
                yield job["uses"]
            for step in job.get("steps") or []:
                if step.get("uses"):
                    yield step["uses"]

    def _runs(self, job: dict) -> str:
        return "\n".join(str(step.get("run", "")) for step in job.get("steps") or [])

    def test_platform_language_regressions_are_required(self) -> None:
        jobs = self._workflow("build.yml")["jobs"]
        for version in ("5.3", "5.4"):
            self.assertIn(f"lua{version} tests/lua/test_inspector.lua", self._runs(jobs["tests"]))
        windows = self._runs(jobs["windows-x64"])
        for suite in ("test_build.InstallerTests", "test_update_languages.NativeLanguageTests",
                      "test_installer_languages.InstallerLanguageTests"):
            self.assertIn(suite, windows)
        for platform in ("windows-x64", "linux-x64"):
            commands = self._runs(jobs[platform])
            required = commands.index("python tests/run_required.py test_player_languages")
            self.assertLess(commands.index("python -m build.assemble"), required)
            self.assertLess(required, commands.index("python -m build.smoke"))

    def test_every_remote_action_is_pinned_to_a_full_commit(self) -> None:
        pattern = re.compile(
            r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*@[0-9a-f]{40}$"
        )
        for path in sorted(self.WORKFLOW_DIR.glob("*.yml")):
            data = self._workflow(path.name)
            for uses in self._uses(data):
                if uses.startswith("./"):
                    continue
                self.assertRegex(uses, pattern, f"{path.name}: {uses}")

    def test_candidate_lock_inputs_are_declared(self) -> None:
        for name in ("build.yml", "release.yml"):
            inputs = (self._triggers(name).get("workflow_call") or {}).get("inputs") or {}
            self.assertIn("lock_artifact", inputs, name)
            self.assertIn("lock_sha256", inputs, name)

    def test_monthly_builds_the_candidate_before_promoting_it(self) -> None:
        jobs = self._workflow("monthly-update.yml")["jobs"]
        build = jobs["build"]
        self.assertEqual(build["needs"], "resolve")
        self.assertEqual(build["uses"], "./.github/workflows/build.yml")
        self.assertEqual(
            build["with"]["lock_artifact"], "${{ needs.resolve.outputs.lock_artifact }}"
        )
        self.assertEqual(
            build["with"]["lock_sha256"], "${{ needs.resolve.outputs.lock_sha256 }}"
        )
        self.assertEqual(
            build["with"]["source_sha"], "${{ needs.resolve.outputs.candidate_sha }}"
        )

        commit = jobs["commit-lock"]
        self.assertEqual(commit["needs"], ["resolve", "build"])
        self.assertIn("always()", commit["if"])
        self.assertIn("needs.build.result == 'success'", commit["if"])
        self.assertIn("needs.resolve.outputs.release_needed != 'true'", commit["if"])

        release = jobs["release"]
        self.assertIn("build", release["needs"])
        self.assertIn("commit-lock", release["needs"])
        self.assertEqual(
            release["with"]["source_sha"], "${{ needs.commit-lock.outputs.final_sha }}"
        )
        self.assertEqual(
            release["with"]["lock_sha256"], "${{ needs.resolve.outputs.lock_sha256 }}"
        )

    def test_monthly_refreshes_shader_pins_before_resolving(self) -> None:
        jobs = self._workflow("monthly-update.yml")["jobs"]
        resolve = jobs["resolve"]
        runs = self._runs(resolve)
        self.assertIn("python -m build.shader_update", runs)
        self.assertLess(
            runs.index("python -m build.shader_update"),
            runs.index("python -m build.resolve"),
        )
        self.assertIn("shaders_changed", resolve["outputs"])
        candidate = next(
            step
            for step in resolve["steps"]
            if step.get("name") == "Prepare candidate commit"
        )
        self.assertIn("manifests/shaders.yml", candidate["run"])
        self.assertIn("manifests/shader-audit.json", candidate["run"])
        self.assertIn("SHADERS_CHANGED", candidate["run"])
        commit = jobs["commit-lock"]
        self.assertIn("shaders_changed", commit["if"])
        upload = next(
            step
            for step in resolve["steps"]
            if step.get("name") == "Upload candidate lock"
        )
        self.assertIn("shaders_changed", upload["if"])

    def test_monthly_refreshes_script_pins_before_resolving(self) -> None:
        jobs = self._workflow("monthly-update.yml")["jobs"]
        resolve = jobs["resolve"]
        runs = self._runs(resolve)
        self.assertIn("python -m build.script_update", runs)
        self.assertLess(
            runs.index("python -m build.script_update"),
            runs.index("python -m build.resolve"),
        )
        self.assertIn("scripts_changed", resolve["outputs"])
        candidate = next(
            step
            for step in resolve["steps"]
            if step.get("name") == "Prepare candidate commit"
        )
        self.assertIn("manifests/scripts.yml", candidate["run"])
        self.assertIn("SCRIPTS_CHANGED", candidate["run"])
        self.assertIn("scripts_changed", jobs["commit-lock"]["if"])
        upload = next(
            step
            for step in resolve["steps"]
            if step.get("name") == "Upload candidate lock"
        )
        self.assertIn("scripts_changed", upload["if"])

    def test_candidate_artifact_always_matches_the_repository_lock(self) -> None:
        jobs = self._workflow("monthly-update.yml")["jobs"]
        runs = self._runs(jobs["resolve"])
        self.assertIn("cp .work/candidate/sources.lock.json sources.lock.json", runs)
        # When only generated_at would differ, the repository lock is used
        # verbatim so every consumer sees identical bytes.
        self.assertIn("cp sources.lock.json .work/candidate/sources.lock.json", runs)
        self.assertLess(
            runs.index("cp sources.lock.json .work/candidate/sources.lock.json"),
            runs.index('lock_sha="$(python'),
        )

    def test_only_the_commit_job_updates_main(self) -> None:
        jobs = self._workflow("monthly-update.yml")["jobs"]
        for name, job in jobs.items():
            runs = self._runs(job)
            if name == "commit-lock":
                self.assertIn("refs/heads/${TARGET_BRANCH}", runs)
            else:
                self.assertNotIn("refs/heads/${TARGET_BRANCH}", runs)
                self.assertNotIn(":refs/heads/main", runs)
        resolve_runs = self._runs(jobs["resolve"])
        self.assertIn("refs/heads/${branch}", resolve_runs)
        self.assertNotIn("TARGET_BRANCH", resolve_runs)

    def test_both_platforms_install_the_same_candidate_lock(self) -> None:
        jobs = self._workflow("build.yml")["jobs"]
        for name in ("windows-x64", "linux-x64"):
            steps = jobs[name]["steps"]
            by_name = {step.get("name"): step for step in steps}
            download = by_name["Download candidate lock"]
            install = by_name["Install verified candidate lock"]
            self.assertEqual(download["with"]["name"], "${{ inputs.lock_artifact }}")
            self.assertIn("inputs.lock_sha256", install["run"])
            self.assertIn(
                "cp .work/candidate-lock/sources.lock.json sources.lock.json",
                install["run"],
            )
            names = [step.get("name") for step in steps]
            self.assertLess(
                names.index("Install verified candidate lock"),
                names.index("Fetch upstream assets"),
            )

    def test_build_workflow_never_commits(self) -> None:
        text = (self.WORKFLOW_DIR / "build.yml").read_text(encoding="utf-8")
        self.assertNotIn("git commit", text)
        self.assertNotIn("git push", text)

    def test_release_verifies_the_candidate_lock_and_target(self) -> None:
        job = self._workflow("release.yml")["jobs"]["release"]
        runs = self._runs(job)
        self.assertIn("build.lockfile", runs)
        self.assertIn(
            "cmp .work/candidate-lock/sources.lock.json sources.lock.json", runs
        )
        self.assertIn("--expected-lock-sha256", runs)
        self.assertIn('--target "$SOURCE_SHA"', runs)
        self.assertIn("refs/tags/$TAG", runs)
        self.assertIn("release $TAG already exists", runs)

    def test_release_supports_optional_draft(self) -> None:
        triggers = self._triggers("release.yml")
        inputs = (triggers.get("workflow_call") or {}).get("inputs") or {}
        self.assertEqual(inputs["draft"]["type"], "boolean")
        self.assertEqual(inputs["draft"]["default"], False)

        job = self._workflow("release.yml")["jobs"]["release"]
        publish = next(
            step
            for step in job["steps"]
            if step.get("name") == "Publish GitHub Release"
        )
        self.assertEqual(publish["env"]["DRAFT"], "${{ inputs.draft }}")
        runs = publish["run"]
        self.assertIn('if [ "$DRAFT" = "true" ]', runs)
        self.assertIn("args+=(--draft)", runs)
        self.assertIn("args+=(--latest)", runs)

    def test_monthly_can_request_a_draft_release(self) -> None:
        triggers = self._triggers("monthly-update.yml")
        dispatch = (triggers.get("workflow_dispatch") or {}).get("inputs") or {}
        self.assertEqual(dispatch["draft"]["type"], "boolean")
        self.assertEqual(dispatch["draft"]["default"], False)

        release = self._workflow("monthly-update.yml")["jobs"]["release"]
        self.assertEqual(release["with"]["draft"], "${{ inputs.draft || false }}")

    def test_force_input_is_forwarded_to_decide(self) -> None:
        job = self._workflow("monthly-update.yml")["jobs"]["resolve"]
        decide = next(step for step in job["steps"] if step.get("id") == "decide")
        self.assertEqual(decide["env"]["FORCE"], "${{ inputs.force }}")
        self.assertIn("--force", decide["run"])

    def test_fork_pull_requests_do_not_run_build_jobs(self) -> None:
        jobs = self._workflow("build.yml")["jobs"]
        for name in ("tests", "windows-x64", "linux-x64"):
            self.assertIn(
                "pull_request.head.repo.full_name == github.repository",
                jobs[name]["if"],
            )


    def test_installs_include_verified_updater_and_user_state(self) -> None:
        from build.userstate import (
            read_state,
            verify_package_state,
            write_inventory,
            write_package_state,
        )

        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary)
            portable = stage / "portable_config"
            portable.mkdir(parents=True)
            (portable / "mpv.conf").write_text("volume=100\n", encoding="utf-8")
            (portable / "input.conf").write_text(
                "MBTN_LEFT cycle pause\n", encoding="utf-8"
            )
            (portable / "profiles.conf").write_text("[gpu-hq]\n", encoding="utf-8")
            (portable / "platform.conf").write_text("hwdec=auto\n", encoding="utf-8")
            (portable / "script-opts").mkdir()
            (portable / "script-opts" / "update-check.conf").write_text(
                "enabled=yes\n", encoding="utf-8"
            )
            write_package_state(stage, "2026.11", "windows-x64", "2026-01-01T00:00:00Z")
            write_inventory(stage)

            state = read_state(stage)
            self.assertEqual(state["installed_version"], "2026.11")
            self.assertEqual(state["official"], state["generated"])
            self.assertIn("mpv.conf", state["official"])
            self.assertIn("script-opts/update-check.conf", state["official"])
            self.assertTrue((portable / "user" / "README.md").is_file())
            self.assertTrue(
                (portable / ".playkit" / "official" / "mpv.conf").is_file()
            )
            verify_package_state(stage, "2026.11", "windows-x64")

            (portable / "mpv.conf").write_text("volume=100\nchanged=yes\n", encoding="utf-8")
            with self.assertRaises(Exception):
                verify_package_state(stage, "2026.11", "windows-x64")

    def test_updater_version_matches_crate(self) -> None:
        from build.helper import MIN_HELPER_VERSION, helper_version

        self.assertEqual(helper_version(), "1.1.0")
        self.assertEqual(MIN_HELPER_VERSION, "1.0.0")

    def test_install_binding_requires_the_enabled_gate(self) -> None:
        text = (ROOT / "updater" / "update-check.lua").read_text(encoding="utf-8")
        start = text.find("local function updater_available")
        install = text.find("local function install_now")
        capture = text.find("local function capture_now")
        rollback = text.find("local function rollback_now")
        repair = text.find("local function repair_now")
        end = text.find("mp.add_key_binding(nil, \"check-now\"")
        self.assertTrue(0 < start < install < capture < rollback < repair < end)
        gate = text[start:install]
        self.assertNotIn("opts.install_enabled", gate)
        self.assertIn("truthy_disabled(opts.install_enabled)", text[install:capture])
        self.assertIn("state.disabled", gate)
        self.assertIn("file_exists(helper_path)", gate)
        for name, begin, finish in (
            ("install", install, capture),
            ("capture", capture, rollback),
            ("rollback", rollback, repair),
            ("repair", repair, end),
        ):
            body = text[begin:finish]
            self.assertIn("updater_available()", body, name)
        self.assertIn('run_swap_helper("install"', text[install:capture])
        self.assertIn('run_swap_helper("rollback"', text[rollback:repair])
        swap = text[text.index("local function run_swap_helper"):install]
        for flag in ("--wait-pid", "--wait-timeout", "--request-id", "--detach"):
            self.assertIn(f'"{flag}"', swap)
        self.assertIn("run_helper(args, nil, true)", swap)
        bindings = (ROOT / "config" / "common" / "input.conf").read_text(encoding="utf-8")
        self.assertNotIn("script-binding update-check/", bindings)
        for name in ("check-now", "install-now", "capture-now", "rollback", "repair-now",
                     "open-release", "snooze", "disable", "reset"):
            self.assertIn(f'mp.add_key_binding(nil, "{name}"', text)
            self.assertIn(f"script-binding update_check/{name}", bindings)

    def test_auto_repair_is_gated_by_the_enabled_switch(self) -> None:
        text = (ROOT / "updater" / "update-check.lua").read_text(encoding="utf-8")
        gate = text.find("truthy_disabled(opts.enabled)")
        auto_repair = text.find("local function auto_repair_allowed")
        self.assertNotEqual(gate, -1)
        self.assertNotEqual(auto_repair, -1)
        self.assertLess(gate, auto_repair)
        auto_repair_gate = text[auto_repair:text.find("\nif auto_repair_allowed()", auto_repair)]
        self.assertIn("truthy_disabled(opts.auto_repair)", auto_repair_gate)
        self.assertNotIn("opts.install_enabled", auto_repair_gate)
        self.assertIn('"repair-auto"', text)
        self.assertIn("auto_repair_relaunch", text)
        self.assertIn("last_repaired_version = \"\"", text)
        config = (
            ROOT / "config" / "common" / "script-opts" / "update-check.conf"
        ).read_text(encoding="utf-8")
        self.assertIn("auto_repair=yes", config)
        self.assertIn("auto_repair_relaunch=auto", config)

    def test_commit_lock_installs_python_dependencies(self) -> None:
        steps = self._workflow("monthly-update.yml")["jobs"]["commit-lock"]["steps"]
        commands = " ".join(str(step.get("run", "")) for step in steps)
        self.assertIn("pip install -r requirements.txt", commands)

    def test_rust_updater_tests_run_on_both_platforms(self) -> None:
        jobs = self._workflow("build.yml")["jobs"]
        self.assertIn("rust-tests", jobs)
        matrix = jobs["rust-tests"]["strategy"]["matrix"]["os"]
        self.assertIn("ubuntu-24.04", matrix)
        self.assertIn("windows-latest", matrix)
        self.assertIn("cargo test", self._runs(jobs["rust-tests"]))
        self.assertIn("cargo clippy", self._runs(jobs["rust-tests"]))
        for platform in ("windows-x64", "linux-x64"):
            self.assertIn("build.helper", self._runs(jobs[platform]))


if __name__ == "__main__":
    unittest.main()
