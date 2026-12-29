from __future__ import annotations

import argparse
import os
import re
import stat
from pathlib import Path
from typing import Any

from .common import (
    DEFAULT_LOCK,
    MANIFEST_DIR,
    PLATFORM_OS,
    ROOT,
    SHADER_MANIFEST,
    copy_file,
    copy_tree,
    fail,
    human_size,
    is_platform_selected,
    load_manifests,
    log,
    make_executable,
    manifest_license_fields,
    now_iso,
    package_filename,
    read_json,
    remove_tree,
    run_cli,
    sha256_file,
    shader_manifest_fields,
    validate_raw_target,
    write_json,
)
from .extract import DEFAULT_REMOVED_HOOKS, extract_component, hook_is_removed
from .helper import (
    MIN_HELPER_VERSION,
    default_output,
    default_umpv_output,
    helper_filename,
    helper_version,
    umpv_filename,
)
from . import i18n
from .inputs import compute_inputs_hash
from .patch_eisa import COMPONENT as EISA, check_source, patch_eisa
from .patch_uosc import patch_uosc
from .patch_uosc_i18n import patch_uosc_i18n
from .uosc_languages import install_uosc_languages
from .patch_uosc_touch import TOUCH_FILES, install_touch_modules, patch_uosc_touch
from .shaders import shader_targets
from .userstate import write_inventory, write_package_state

LAUNCHER = """#!/bin/sh
# mpv PlayKit launcher for Linux.
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# A child relaunched by the updater inherits our internal LC_ALL.
if [ "${PLAYKIT_LC_MESSAGES+x}" != x ]; then
    export PLAYKIT_LC_MESSAGES="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
fi
export LC_ALL=C.UTF-8
export DISABLE_AUTO_UPDATES=1
export PATH="$HERE:$HERE/mpv/bin:$PATH"
exec "$HERE/mpv/AppRun" --config-dir="$HERE/portable_config" "$@"
"""

README_TEMPLATE = """mpv PlayKit {version} ({platform})

启动
====
Windows: 双击 mpv.exe
Linux:   在终端运行 ./mpv-playkit

界面语言默认跟随系统。右键 → 工具 → 界面语言 / Language，选择后重启。
Right-click → Tools → Language. Choose Auto or a language and restart mpv.

Windows 可选安装
================
双击 installer\\windows\\install.cmd 可将播放器安装到当前用户目录，并创建
开始菜单/桌面快捷方式、右键菜单与“打开方式”注册。安装不需要管理员权限。
静默安装：install.cmd -Silent
卸载：installer\\windows\\uninstall.cmd（或开始菜单中的卸载项）。
Linux 安装器接口已预留但尚未实现，详见 installer/README.md。

portable_config/ 内是完整配置。本项目原创部分按 GPL-3.0-or-later 分发，
见 LICENSE 与 NOTICE；第三方组件保留各自许可证，见 THIRD_PARTY.md 与 licenses/。

更新检查与自动安装
==================
播放器默认会在启动后检查 PlayKit 的新版本，但不会在后台自动安装。
菜单“更新”中可以检查、下载并安装、保存当前配置修改或回滚到上一版本。
安装由 updater/playkit-updater 独立完成：先下载并校验完整安装包，等播放器
退出后再交换目录。任何校验失败都会中止更新，当前安装保持不变。

用户配置放在 portable_config/user/。直接编辑官方配置也可以：更新器会把你
的修改捕获成 user/patches/auto/ 下的语义 patch，再应用到新版本的干净官方
配置上。详细说明见 portable_config/user/README.md。

永久关闭：把 portable_config/script-opts/update-check.conf 里的 enabled 改为 no，
或删除 portable_config/update-check-state.json 后使用“关闭更新检查”菜单项。
关闭后不会发起任何联网请求，也不会启动更新器。

本发行包包含少量在构建时从上游下载并校验的 GLSL 着色器，位于
portable_config/shaders/。VapourSynth、AI 模型与 CUDA/TensorRT 组件不随包提供。
"""


def component_source(
    component: dict[str, Any],
    locked: dict[str, Any],
    fetched: dict[str, Any],
    work: Path,
    platform: str,
) -> tuple[Path, str]:
    asset_path = work / fetched["asset_path"]
    if not asset_path.is_file():
        fail(f"missing fetched asset: {asset_path}")
    extract_config = component.get("extract")
    if not extract_config:
        return asset_path.parent, asset_path.name

    destination = work / "extract" / component["id"]
    marker = work / "extract" / f"{component['id']}.sha256"
    expected = fetched.get("sha256") or locked.get("sha256")
    if marker.is_file() and marker.read_text(encoding="utf-8").strip() == expected and destination.is_dir():
        log(f"reusing extracted {component['id']}")
        return destination, "."
    remove_tree(destination)
    extract_component(asset_path, destination, extract_config, platform=platform)
    marker.parent.mkdir(parents=True, exist_ok=True)
    marker.write_text(str(expected) + "\n", encoding="utf-8")
    return destination, "."


def install_component(
    stage: Path,
    component: dict[str, Any],
    source_root: Path,
    work: Path,
    platform: str,
) -> None:
    for entry in component.get("install", []):
        source = source_root / entry["source"]
        target = stage / entry["target"]
        if entry.get("tree"):
            copy_tree(source, target)
        else:
            copy_file(source, target, executable=bool(entry.get("executable")))
        log(f"installed {component['id']}: {entry['source']} -> {entry['target']}")

    platform_binaries = component.get("platform_binaries")
    if platform_binaries:
        allowed = set(platform_binaries.get(platform, []))
        if not allowed:
            fail(f"{component['id']}: no platform_binaries entry for {platform}")
        bin_dir = stage / "portable_config" / "scripts" / "uosc" / "bin"
        if not bin_dir.is_dir():
            fail(f"{component['id']}: expected {bin_dir} after install")
        for path in sorted(bin_dir.iterdir()):
            relative = f"scripts/uosc/bin/{path.name}"
            if relative not in allowed:
                log(f"pruning unused uosc helper: {relative}")
                if path.is_dir():
                    remove_tree(path)
                else:
                    path.unlink()
        for relative in allowed:
            if not (stage / "portable_config" / relative).is_file():
                fail(f"{component['id']}: expected platform helper missing: {relative}")


def install_raw_component(
    stage: Path,
    component: dict[str, Any],
    fetched: dict[str, Any],
    work: Path,
) -> None:
    """Install manifest-declared raw files into their declared targets."""
    identifier = component["id"]
    declared = {
        str(item.get("target")): str(item.get("sha256"))
        for item in component.get("files", [])
    }
    fetched_files = {
        str(item.get("target")): str(item.get("sha256"))
        for item in fetched.get("files", [])
    }
    if fetched_files != declared:
        fail(f"{identifier}: fetched raw files differ from manifest")
    shader_only = component.get("_manifest") == SHADER_MANIFEST
    for item in fetched.get("files", []):
        target_name = str(item.get("target") or "")
        # Re-run the same policy the manifest loader applied.  The fetched
        # record must name its source as well, so a tampered work directory
        # cannot turn a data file into a script.
        policy = validate_raw_target(
            str(item.get("source") or ""),
            target_name,
            identifier,
            shader_only=shader_only,
        )
        if policy is None:
            fail(f"{identifier}: unsupported raw file target: {target_name}")
        target = (stage / target_name).resolve()
        stage_root = stage.resolve()
        if target == stage_root or not str(target).startswith(str(stage_root) + os.sep):
            fail(f"{identifier}: raw target escapes the package: {target_name}")
        local_path = Path(str(item.get("local_path") or ""))
        if not str(item.get("local_path")) or local_path.is_absolute() or ".." in local_path.parts:
            fail(f"{identifier}: unsafe fetched raw path: {item.get('local_path')!r}")
        source = (work / local_path).resolve()
        work_root = work.resolve()
        if not str(source).startswith(str(work_root) + os.sep) or not source.is_file():
            fail(f"{identifier}: fetched raw file is missing or unsafe: {local_path}")
        digest = str(item.get("sha256") or "")
        if not re.fullmatch(r"[0-9a-f]{64}", digest):
            fail(f"{identifier}: raw file has no lowercase sha256: {target_name}")
        if sha256_file(source) != digest:
            fail(f"{identifier}: fetched raw file hash changed: {target_name}")
        copy_file(source, target)
        if sha256_file(target) != digest:
            fail(f"{identifier}: installed raw file hash changed: {target_name}")
        log(f"installed {identifier}: {target_name}")


def copy_configuration(stage: Path, platform: str) -> None:
    os_name = PLATFORM_OS.get(platform)
    if not os_name:
        fail(f"unknown platform: {platform}")
    portable = stage / "portable_config"
    copy_tree(ROOT / "config" / "common", portable)
    copy_tree(ROOT / "config" / os_name, portable)
    if not (portable / "mpv.conf").is_file():
        fail("portable_config/mpv.conf missing")
    if not (portable / "platform.conf").is_file():
        fail(f"portable_config/platform.conf missing for {platform}")

    # umpv.conf belongs next to the launcher binary, not inside
    # portable_config: it describes the IPC endpoint used before mpv starts.
    copy_file(ROOT / "config" / "umpv" / f"{os_name}.conf", stage / "umpv.conf")

    # mpv auto-loads every script below portable_config/scripts/.  Keep local
    # scripts as direct children so they are loaded exactly once, and let
    # uosc/ load as a directory script (it relies on its own require() paths).
    package_scripts = portable / "scripts"
    package_scripts.mkdir(parents=True, exist_ok=True)
    for script in sorted((ROOT / "scripts" / "local").glob("*.lua")):
        copy_file(script, package_scripts / script.name)
    copy_file(ROOT / "updater" / "update-check.lua", package_scripts / "update-check.lua")


def copy_licenses(stage: Path, work: Path, fetched: dict[str, Any], lock: dict[str, Any]) -> None:
    index: list[dict[str, Any]] = []
    for identifier, entry in sorted(fetched.items()):
        component = lock["components"].get(identifier, {})
        license_info = component.get("license") or {}
        parts = license_info.get("parts") or []
        for item in entry.get("license_files", []):
            source = work / item["local_path"]
            target = stage / "licenses" / identifier / item["path"]
            copy_file(source, target)
            record = {
                "component": identifier,
                "version": component.get("version"),
                "upstream": component.get("upstream"),
                "license": item.get("license") or license_info.get("spdx"),
                "file": f"licenses/{identifier}/{item['path']}",
                "source_url": item.get("url"),
                "sha256": item.get("sha256"),
            }
            # Pinned provenance: repository, full commit and the path inside
            # that repository.  Never a branch name.
            for key in ("repository", "commit", "source_path"):
                if item.get(key):
                    record[key] = item[key]
            scope = item.get("scope") or next(
                (
                    part.get("scope")
                    for part in parts
                    if part.get("license") == item.get("license")
                ),
                None,
            )
            if scope:
                record["scope"] = scope
            index.append(record)
    write_json(stage / "licenses" / "INDEX.json", {"schema": 1, "files": index})
    for name in ("THIRD_PARTY.md", "LICENSE_PROVENANCE.md", "LICENSE", "NOTICE"):
        path = ROOT / name
        if path.is_file():
            copy_file(path, stage / name)


def copy_helper(stage: Path, platform: str, source: Path) -> Path:
    """Place the Rust updater inside the package.

    The helper must live outside portable_config: it replaces the install
    directory while it runs, and the detached worker is a copy in the system
    temp directory.
    """
    if not source.is_file():
        fail(
            f"missing updater helper: {source}; run "
            f"`python -m build.helper --platform {platform}` first"
        )
    target = stage / "updater" / helper_filename(platform)
    copy_file(source, target, executable=platform == "linux-x64")
    log(f"installed updater helper: {target.relative_to(stage)}")
    return target


def copy_umpv(stage: Path, platform: str, source: Path) -> Path:
    """Place umpv next to mpv.exe / mpv-playkit so it finds portable_config."""
    if not source.is_file():
        fail(
            f"missing umpv binary: {source}; run "
            f"`python -m build.helper --platform {platform}` first"
        )
    target = stage / umpv_filename(platform)
    copy_file(source, target, executable=platform == "linux-x64")
    log(f"installed umpv: {target.relative_to(stage)}")
    return target


def write_metadata(
    stage: Path,
    *,
    version: str,
    platform: str,
    repository: str,
    built_at: str,
    source_sha: str,
    inputs_hash: str,
    fetched: dict[str, Any],
    lock: dict[str, Any],
    helper: Path,
    umpv: Path | None = None,
) -> None:
    components: dict[str, Any] = {}
    for identifier, entry in sorted(fetched.items()):
        locked = lock["components"][identifier]
        if locked.get("kind") == "raw-files":
            expected_files = {
                str(item.get("target")): str(item.get("sha256"))
                for item in locked.get("files", [])
            }
            fetched_files = {
                str(item.get("target")): str(item.get("sha256"))
                for item in entry.get("files", [])
            }
            if fetched_files != expected_files:
                fail(f"{identifier}: fetched raw files differ from lock")
            components[identifier] = {
                "version": locked.get("version"),
                "commit": locked.get("commit"),
                "upstream": locked.get("upstream"),
                "kind": "raw-files",
                "files": [
                    {
                        "path": item.get("target"),
                        "sha256": item.get("sha256"),
                        "size": item.get("size"),
                        "license": item.get("license"),
                        "source_url": item.get("url"),
                        **({
                            "shipped_sha256": sha256_file(stage / item["target"]),
                            "shipped_size": (stage / item["target"]).stat().st_size,
                        } if identifier == EISA else {}),
                    }
                    for item in entry.get("files", [])
                ],
                **manifest_license_fields(locked.get("license")),
                **shader_manifest_fields(locked),
            }
            continue
        if locked.get("sha256") and entry.get("sha256") != locked.get("sha256"):
            fail(f"{identifier}: fetched hash differs from lock")
        components[identifier] = {
            "version": locked.get("version"),
            "commit": locked.get("commit"),
            "upstream": locked.get("upstream"),
            "release_tag": locked.get("release_tag"),
            "release_url": locked.get("release_url"),
            "asset_name": locked.get("asset_name"),
            "sha256": entry.get("sha256"),
            **manifest_license_fields(locked.get("license")),
            **shader_manifest_fields(locked),
        }

    # Record the exact mpv build used by this platform.  Windows and Linux may
    # legitimately use different mpv commits, so the package never publishes a
    # single ambiguous "mpv version".
    mpv_components = [
        (identifier, lock["components"][identifier])
        for identifier in fetched
        if lock["components"][identifier].get("provides") == "mpv"
    ]
    if len(mpv_components) != 1:
        fail(
            f"{platform}: expected exactly one component with provides=mpv, "
            f"found {len(mpv_components)}"
        )
    mpv_identifier, mpv_locked = mpv_components[0]
    mpv_info = {
        "id": mpv_identifier,
        "version": mpv_locked.get("version"),
        "commit": mpv_locked.get("commit"),
    }
    if not mpv_info["version"] or not mpv_info["commit"]:
        fail(f"{platform}: mpv component {mpv_identifier} has no version/commit")

    updater = {
        "protocol": 1,
        "min_helper_version": MIN_HELPER_VERSION,
        "patch_schema": 1,
        "user_layer": "portable_config/user",
        "state_dir": "portable_config/.playkit",
    }
    helper_info = {
        "version": helper_version(),
        "asset": helper_filename(platform),
        "size": helper.stat().st_size,
        "sha256": sha256_file(helper),
    }
    umpv_info = None
    if umpv is not None and umpv.is_file():
        umpv_info = {
            "version": helper_version(),
            "asset": umpv_filename(platform),
            "size": umpv.stat().st_size,
            "sha256": sha256_file(umpv),
        }
    version_info = {
        "schema": 1,
        "playkit_version": version,
        "platform": platform,
        "repository": repository,
        "built_at": built_at,
        "source_commit": source_sha,
        "inputs_hash": inputs_hash,
        "mpv": mpv_info,
        "components": components,
        "updater": updater,
        "helper": helper_info,
    }
    if umpv_info is not None:
        version_info["umpv"] = umpv_info
    write_json(stage / "playkit-version.json", version_info)

    package_manifest = {
        **version_info,
        "package": {
            "asset": package_filename(version, platform),
            "platform": platform,
            "format": "zip" if platform.startswith("windows") else "tar.gz",
            "root": f"mpv-PlayKit-{version}-{platform}",
        },
    }
    write_json(stage / "manifest.json", package_manifest)
    (stage / "README.txt").write_text(
        README_TEMPLATE.format(version=version, platform=platform), encoding="utf-8", newline="\n"
    )


def verify_stage_minimum(stage: Path, platform: str) -> None:
    portable = stage / "portable_config"
    required = [
        portable / "mpv.conf",
        portable / "input.conf",
        portable / "profiles.conf",
        portable / "menu.conf",
        portable / "platform.conf",
        portable / "scripts" / "uosc" / "main.lua",
        portable / "scripts" / "update-check.lua",
        portable / "scripts" / "save_global_props.lua",
        portable / "scripts" / "idle-brand.lua",
        portable / "scripts" / "input_plus.lua",
        portable / "scripts" / "thumbfast.lua",
        stage / "manifest.json",
        stage / "playkit-version.json",
        stage / "playkit-inventory.json",
        stage / "umpv.conf",
        portable / ".playkit" / "state.json",
        portable / ".playkit" / "official" / "mpv.conf",
        portable / ".playkit" / "official" / "input.conf",
        portable / ".playkit" / "official" / "profiles.conf",
        portable / ".playkit" / "official" / "platform.conf",
        portable / ".playkit" / "generated" / "mpv.conf",
        portable / "user" / "README.md",
        portable / "user" / "data" / "README.md",
        stage / "updater" / helper_filename(platform),
        stage / "LICENSE",
        stage / "NOTICE",
        stage / "installer" / "README.md",
    ]
    if platform == "windows-x64":
        required.extend(
            [
                stage / "mpv.exe",
                stage / "umpv.exe",
                stage / "yt-dlp.exe",
                stage / "installer" / "windows" / "install.ps1",
                stage / "installer" / "windows" / "uninstall.ps1",
                stage / "installer" / "windows" / "install.cmd",
                stage / "installer" / "windows" / "uninstall.cmd",
                stage / "installer" / "windows" / "umpv-register.ps1",
                stage / "installer" / "windows" / "umpv-unregister.ps1",
                stage / "installer" / "windows" / "umpv-register.cmd",
                stage / "installer" / "windows" / "umpv-unregister.cmd",
                stage / "installer" / "windows" / "mpv-playkit.ico",
                *(stage / target for target in TOUCH_FILES),
            ]
        )
    elif platform == "linux-x64":
        required.extend(
            [
                stage / "mpv" / "AppRun",
                stage / "mpv-playkit",
                stage / "umpv",
                stage / "yt-dlp",
                stage / "installer" / "linux" / "install.sh",
                stage / "installer" / "linux" / "mpv-playkit.desktop.in",
                stage / "installer" / "linux" / "mpv-playkit.svg",
            ]
        )
    else:
        fail(f"unknown platform: {platform}")
    required.extend(stage / target for target in shader_targets())
    for path in required:
        if not path.exists():
            fail(f"missing required path in stage: {path}")
    if platform == "linux-x64":
        for hook in (stage / "mpv" / "bin").glob("*.hook"):
            if hook_is_removed(hook.name, DEFAULT_REMOVED_HOOKS):
                fail(f"unexpected AppImage self-update/download hook in package: {hook}")
        make_executable(stage / "mpv-playkit")
        make_executable(stage / "mpv" / "AppRun")
        make_executable(stage / "mpv" / "AppRun.sh")
        make_executable(stage / "yt-dlp")
        make_executable(stage / "updater" / helper_filename(platform))
        make_executable(stage / umpv_filename(platform))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Assemble one platform package from locked upstream assets")
    parser.add_argument("--platform", required=True, choices=sorted(PLATFORM_OS))
    parser.add_argument("--version", required=True)
    parser.add_argument("--lock", type=Path, default=DEFAULT_LOCK)
    parser.add_argument("--work", type=Path, default=Path(".work"))
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--manifests", type=Path, default=MANIFEST_DIR)
    parser.add_argument("--repository", default=None)
    parser.add_argument("--built-at", default=None)
    parser.add_argument("--source-sha", default=os.environ.get("GITHUB_SHA", "local"))
    parser.add_argument(
        "--helper",
        type=Path,
        default=None,
        help="prebuilt playkit-updater binary (default: dist/updater/<platform>/)",
    )
    parser.add_argument(
        "--umpv",
        type=Path,
        default=None,
        help="prebuilt umpv binary (default: dist/updater/<platform>/)",
    )
    args = parser.parse_args(argv)

    project, components = load_manifests(args.manifests)
    repository = args.repository or project.get("repository")
    if not repository:
        fail("no repository configured")
    lock = read_json(args.lock)
    work = args.work.resolve()
    fetched_path = work / "fetched.json"
    if not fetched_path.is_file():
        fail(f"missing {fetched_path}; run build.fetch first")
    fetched_all = read_json(fetched_path).get("components", {})
    fetched = {
        identifier: entry
        for identifier, entry in fetched_all.items()
        if identifier in lock.get("components", {})
        and is_platform_selected(lock["components"][identifier], args.platform)
    }
    if not fetched:
        fail(f"no fetched components for {args.platform}")

    stage = args.out.resolve()
    remove_tree(stage)
    stage.mkdir(parents=True, exist_ok=True)

    copy_configuration(stage, args.platform)

    installer = ROOT / "installer"
    if not installer.is_dir():
        fail("installer directory is missing")
    copy_tree(installer, stage / "installer")
    # Git on Windows does not preserve an executable bit for untracked shell
    # helpers, so set it on the staged copies regardless of the checkout mode.
    for script in (stage / "installer" / "modes").glob("*.sh"):
        make_executable(script)
    log("installed installer scripts")

    for identifier, component in sorted(components.items()):
        if identifier not in lock.get("components", {}):
            fail(f"{identifier}: manifest component has no lock entry")
        if not is_platform_selected(component, args.platform):
            continue
        if identifier not in fetched:
            fail(f"{identifier}: not fetched for {args.platform}")
        if component.get("kind") == "raw-files":
            if identifier == EISA:
                check_source(component, lock["components"][identifier], fetched[identifier])
            install_raw_component(stage, component, fetched[identifier], work)
            continue
        source_root, _ = component_source(
            component, lock["components"][identifier], fetched[identifier], work, args.platform
        )
        install_component(stage, component, source_root, work, args.platform)

    # Apply local changes only after the original locked assets pass verification.
    i18n.prepare(stage)
    patch_eisa(stage)
    patch_uosc(stage)
    patch_uosc_i18n(stage)
    install_uosc_languages(stage)

    # Windows-only native touch integration: install the original modules
    # inside uosc/lib and patch uosc's touch/mouse bridge.  Linux products do
    # not receive these files, listeners, markers or configuration.
    if args.platform == "windows-x64":
        install_touch_modules(stage)
        patch_uosc_touch(stage)

    if args.platform == "linux-x64":
        launcher = stage / "mpv-playkit"
        launcher.write_text(LAUNCHER, encoding="utf-8", newline="\n")
        make_executable(launcher)

    copy_licenses(stage, work, fetched, lock)
    helper_path = copy_helper(
        stage,
        args.platform,
        (args.helper or default_output(args.platform)).resolve(),
    )
    umpv_path = copy_umpv(
        stage,
        args.platform,
        (args.umpv or default_umpv_output(args.platform)).resolve(),
    )
    built_at = args.built_at or now_iso()
    write_metadata(
        stage,
        version=args.version,
        platform=args.platform,
        repository=repository,
        built_at=built_at,
        source_sha=args.source_sha,
        inputs_hash=compute_inputs_hash(),
        fetched=fetched,
        lock=lock,
        helper=helper_path,
        umpv=umpv_path,
    )
    write_package_state(stage, args.version, args.platform, built_at)
    write_inventory(stage)
    verify_stage_minimum(stage, args.platform)
    log(f"assembled {args.platform} at {stage} ({human_size(sum(p.stat().st_size for p in stage.rglob('*') if p.is_file()))})")
    return 0


if __name__ == "__main__":
    run_cli(main)
