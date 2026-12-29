from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any

from .common import fail, log, read_json, sha256_file, write_json

MANAGED_ROOT_FILES = ("mpv.conf", "input.conf", "profiles.conf", "platform.conf")
STATE_SCHEMA = 1
INVENTORY_SCHEMA = 1
USER_DATA_DIR = "user/data"
USER_DATA_README = f"{USER_DATA_DIR}/README.md"
USER_DATA_LOGS = ("mpvHistory.log", "mpvBookmark.log")

USER_README = """mpv PlayKit 用户层
===================

这个目录里的内容在自动更新时会被保留，并重新应用到新版本的官方配置上。
不要直接修改 portable_config 根目录里的 mpv.conf、input.conf、profiles.conf
或 script-opts/*.conf：更新时它们会被新版本的官方文件整体替换。

配置修改
--------
把修改写进 user/patches/v2/ 下以 .patch 结尾的文本文件。patch 只描述
“和官方配置的差异”，不是旧配置文件的副本。示例：

    schema=2
    target=mpv.conf

    [global]
    volume=70
    -osc
    +keep-open=yes

支持的操作：
    key=value      设置（未提到的键继续跟随新官方配置）
    -key           删除该键
    !key           同上，删除
    +key=value     追加一行（同名键最后一行生效）
    [section]      仅用于 profiles.conf
    [global]       文件顶部的全局作用域

schema=2 还支持行操作，用来插入/删除/替换注释、uosc 菜单项等任意文本：

    @after command:script-binding update_check/check-now
    |# script-binding my-ui/refresh #! 更新 > 刷新订阅
    @end

    @replace menu:工具 > 按键绑定列表
    |Ctrl+i script-binding uosc/keybinds #! 工具 > 我的按键
    @end

    @delete menu:更新 > 稍后提醒
    @append
    |# 用户自定义
    |Ctrl+Alt+x script-binding my-ui/x #! 工具 > 我的工具
    @end

行操作选择器：menu:菜单路径、command:绑定命令、key:键、section:段名、
line:整行文本。同一选择器有多处匹配时加 [n]，例如 command[2]:cycle pause。
插入菜单项时优先用 command:，菜单文本以后做 i18n 时不会影响锚点。
@splice remove=N insert=M 用于替换一段精确文本；@optional 把缺失目标降级为
警告。schema=1 的旧 patch 仍可放在 user/patches/ 根目录。

target 必须是下列之一：
    mpv.conf
    input.conf
    profiles.conf
    platform.conf
    script-opts/<name>.conf

input.conf 的写法与官方文件一致：
    MBTN_LEFT=cycle mute #! 自定义标签

删除一个官方按键绑定：
    -MBTN_BACK

修改 patch 后重启播放器即可自动生效，不需要在菜单里手动应用。每次启动时
更新器都会比较 patch、用户脚本、字体和 script-opts 是否变化；有变化就重新
生成配置。启动时还没有加载媒体的话，播放器会自动重启一次以加载新配置。

直接编辑官方配置也可以。下次检查更新或安装时，更新器会把你的改动捕获到
user/patches/auto/v2/ 下，并在应用新官方配置后重新应用。同一处同时修改
配置键和注释的改动无法安全自动表达，会中止更新，请写成手动 patch。

用户脚本、字体和脚本选项
------------------------
    user/scripts/       复制到 scripts/（不覆盖官方脚本）
    user/fonts/         复制到 fonts/
    user/script-opts/   复制到 script-opts/（不覆盖官方选项）

同一个文件名如果和官方文件冲突，更新会中止。请换一个名字。

历史、书签与运行时数据
----------------------
界面语言默认跟随系统。菜单选择后，偏好保存在 user/data/language.txt。
删除这个文件并重启即可恢复自动识别。它和以下日志都不参与配置 patch。
    portable_config/user/data/mpvHistory.log     播放历史
    portable_config/user/data/mpvBookmark.log    播放书签

user/data/ 整个子树会在更新和回滚时保留：安装会把当前数据迁移到新版本，
回滚前也会把当前数据合并回上一个版本，因此更新或回滚不会丢失历史与书签。
这些日志不属于官方配置，更新器不会用新包覆盖或删除它们。发行包只包含
portable_config/user/data/README.md 作为目录占位和说明，不会包含上述日志或
其他运行时状态；不要把日志手动放进发行包。需要清空数据时，删除对应的日志
文件即可。

截图和拼接图片默认保存到桌面（~~desktop/），连拍记录保存在用户层：
    portable_config/user/screenshot-tools/queue.jsonl  连拍记录
安装更新和回滚会保留连拍记录及原有的 portable_config/user/screenshots/ 目录。

更新与回滚
----------
播放器菜单“更新”中提供检查、下载安装、保存当前修改和回滚。安装由独立的
updater 进程完成：它先下载并校验完整安装包，等待播放器退出，再把新版本
放到当前目录、把旧版本保留为 <安装目录>.previous。回滚会交换这两个目录，
并在交换前把当前 user/data/ 中的历史与书签数据合并回上一个版本。

日志和状态
----------
    .playkit/update-status.json   播放器菜单读取的更新进度
    .playkit/updater.log          更新器日志（最多 1 MiB，自动轮转）
    .playkit/state.json           安装版本、官方配置哈希和 patch 清单

关闭自动更新
------------
把 script-opts/update-check.conf 的 enabled 改为 no。此时脚本不联网、不启动
更新器进程，也不会下载或安装任何内容。
"""

PATCHES_README = """用户配置 patch
==============

手动 patch 放在本目录（user/patches/），文件名约定为：

    mpv.conf.patch                  schema 1（旧格式，仍支持）
    input.conf.patch
    profiles.conf.patch
    platform.conf.patch
    script-opts/<name>.conf.patch
    v2/mpv.conf.patch               schema 2（推荐，支持行操作）
    v2/input.conf.patch
    v2/script-opts/<name>.conf.patch

更新器按文件名把 patch 应用到对应的官方配置。schema 2 文件放在 v2/ 子目录，
这样只认识 schema 1 的旧 helper 会忽略它们而不是中止更新。
user/patches/auto/v2/ 是更新器捕获直接编辑后自动生成并合并的 patch；不要
手动编辑它，也不要把它当作长期配置备份。格式说明见上一级 user/README.md。
"""

SCRIPTS_README = """用户脚本
========

放在这里的 .lua/.js 文件会在安装更新时复制到 portable_config/scripts/。
不会覆盖同名的官方脚本；重名会导致更新中止。更新器永远不会删除这里的文件。
"""

FONTS_README = """用户字体
========

放在这里的字体文件会在安装更新时复制到 portable_config/fonts/。
"""

SCRIPT_OPTS_README = """用户 script-opts
================

放在这里的 .conf 文件会在安装更新时复制到 portable_config/script-opts/。
不会覆盖同名的官方配置文件；重名会导致更新中止。需要修改官方选项时，请使用
user/patches/script-opts/<name>.conf.patch。
"""

DATA_README = """用户运行时数据
==============

这个目录保存播放器在运行时产生的历史与书签数据：
    user/data/mpvHistory.log     播放历史
    user/data/mpvBookmark.log    播放书签

更新器会保留整个 user/data/ 子树：安装更新时把现有数据迁移到新版本，回滚前
再把当前数据合并回上一个版本。发行包只包含本说明文件作为目录占位，不会包含
上述日志或其他运行时状态。删除对应日志文件即可清空该部分数据。
"""


def managed_configs(portable: Path) -> list[str]:
    result = [name for name in MANAGED_ROOT_FILES if (portable / name).is_file()]
    script_opts = portable / "script-opts"
    if script_opts.is_dir():
        for path in sorted(script_opts.glob("*.conf")):
            if path.is_file():
                result.append(f"script-opts/{path.name}")
    return result


def _write_user_docs(portable: Path) -> None:
    files = {
        "README.md": USER_README,
        "patches/README.md": PATCHES_README,
        "scripts/README.md": SCRIPTS_README,
        "fonts/README.md": FONTS_README,
        "script-opts/README.md": SCRIPT_OPTS_README,
        "data/README.md": DATA_README,
    }
    for relative, text in files.items():
        path = portable / "user" / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8", newline="\n")


def write_package_state(stage: Path, version: str, platform: str, installed_at: str) -> None:
    """Create the official baseline and the empty user layer shipped in a package.

    A fresh archive contains the unmodified official configuration, so the
    baseline and generated copies are byte-identical.  Every installed copy
    starts from this state; user patches are only applied by the updater.
    """
    portable = stage / "portable_config"
    targets = managed_configs(portable)
    if not targets:
        fail("no managed configuration files in portable_config")
    official: dict[str, str] = {}
    generated: dict[str, str] = {}
    for relative in targets:
        source = portable / relative
        baseline = portable / ".playkit" / "official" / relative
        snapshot = portable / ".playkit" / "generated" / relative
        for destination in (baseline, snapshot):
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(source.read_bytes())
        digest = sha256_file(source)
        official[relative] = digest
        generated[relative] = digest
        log(f"baseline {relative}")
    state = {
        "schema": STATE_SCHEMA,
        "installed_version": version,
        "platform": platform,
        "installed_at": installed_at,
        "previous_version": None,
        "updated_by": None,
        "official": dict(sorted(official.items())),
        "generated": dict(sorted(generated.items())),
        "patches": [],
        "patch_warnings": [],
        "user_scripts": [],
        "user_fonts": [],
        "user_script_opts": [],
    }
    write_json(portable / ".playkit" / "state.json", state)
    _write_user_docs(portable)


def _inventory_skip(relative: str) -> bool:
    parts = relative.split("/")
    if not parts:
        return True
    if parts[0] in {"user", ".playkit", "_cache"}:
        return True
    if relative in {"saved-props.json", "update-check-state.json"}:
        return True
    return False


def write_inventory(stage: Path) -> None:
    """Record every packaged file below portable_config.

    Paths are relative to portable_config because the updater compares the
    inventory against a walk of the installed portable_config directory.  User
    and state directories are deliberately excluded: they are preserved and
    regenerated independently of the official package.
    """
    portable = stage / "portable_config"
    files: dict[str, str] = {}
    for path in sorted(portable.rglob("*")):
        if not path.is_file():
            continue
        relative = str(path.relative_to(portable)).replace("\\", "/")
        if _inventory_skip(relative):
            continue
        files[relative] = sha256_file(path)
    if not files:
        fail("portable_config inventory is empty")
    write_json(
        stage / "playkit-inventory.json",
        {"schema": INVENTORY_SCHEMA, "files": dict(sorted(files.items()))},
    )
    log(f"inventory {len(files)} files")


def read_state(stage: Path) -> dict[str, Any]:
    path = stage / "portable_config" / ".playkit" / "state.json"
    try:
        return read_json(path)
    except (OSError, json.JSONDecodeError) as error:
        fail(f"cannot read {path}: {error}")
    raise AssertionError("unreachable")


def package_inventory_hashes(stage: Path) -> dict[str, str]:
    """Map package-root-relative path -> sha256 for helper/verification."""
    result: dict[str, str] = {}
    for path in sorted(stage.rglob("*")):
        if not path.is_file():
            continue
        relative = str(path.relative_to(stage)).replace("\\", "/")
        if relative == "playkit-inventory.json":
            continue
        result[relative] = sha256_file(path)
    return result


def verify_package_state(stage: Path, version: str, platform: str) -> None:
    state = read_state(stage)
    if state.get("schema") != STATE_SCHEMA:
        fail(f"state.json schema is not {STATE_SCHEMA}")
    if state.get("installed_version") != version:
        fail("state.json installed_version does not match the package version")
    if state.get("platform") != platform:
        fail("state.json platform does not match the package platform")
    official = state.get("official") or {}
    generated = state.get("generated") or {}
    if official != generated:
        fail("fresh package state must have identical official/generated maps")
    if not official:
        fail("state.json has no official configuration baseline")
    for relative, digest in official.items():
        if Path(relative).is_absolute() or ".." in Path(relative).parts:
            fail(f"unsafe path in state.json: {relative}")
        for directory in ("official", "generated"):
            path = stage / "portable_config" / ".playkit" / directory / relative
            if not path.is_file():
                fail(f"missing {directory} snapshot: {relative}")
            if sha256_file(path) != digest:
                fail(f"{directory} snapshot hash mismatch: {relative}")
    inventory_path = stage / "playkit-inventory.json"
    inventory = read_json(inventory_path)
    if inventory.get("schema") != INVENTORY_SCHEMA:
        fail("playkit-inventory.json schema is not 1")
    files = inventory.get("files") or {}
    portable = stage / "portable_config"
    for relative, digest in files.items():
        if Path(relative).is_absolute() or ".." in Path(relative).parts:
            fail(f"unsafe path in inventory: {relative}")
        path = portable / relative
        if not path.is_file():
            fail(f"inventory lists a missing file: {relative}")
        if sha256_file(path) != digest:
            fail(f"inventory hash mismatch: {relative}")
    for path in portable.rglob("*"):
        if not path.is_file():
            continue
        relative = str(path.relative_to(portable)).replace("\\", "/")
        if _inventory_skip(relative):
            continue
        if relative not in files:
            fail(f"packaged file is missing from playkit-inventory.json: {relative}")


def checksum_tree(root: Path) -> dict[str, str]:
    """Internal helper used by tests; stable relative-path hashes."""
    result: dict[str, str] = {}
    for path in sorted(root.rglob("*")):
        if path.is_file():
            result[str(path.relative_to(root)).replace("\\", "/")] = sha256_file(path)
    return result


def content_hash(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()
