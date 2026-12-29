# 基线 Lua 处置清单

基线为 `mpv-lazy-20260510.exe`（SHA-256
`f03e288d5c41b00604a64d30bb81e5f76e7f125c0447926ff39561b32d44fef4`）。
许可证审计结论见 [LICENSE_PROVENANCE.md](../LICENSE_PROVENANCE.md)。

目标：保留基线的用户可见功能，同时不复制任何许可证不明或无法逐文件确认的 Lua
代码。能重写的功能使用本项目的原创实现；能由官方上游提供的功能使用上游原版；
VapourSynth 与 AI 滤镜不进入本发行版；少量许可证、来源明确的 GLSL shader 在
构建时从上游获取。

## 9 个未解决文件

| 基线文件 | 处置 | 当前实现 |
| --- | --- | --- |
| `uosc/elements/Logo.lua` | 重写 | `scripts/local/idle-brand.lua`：原创绘图代码，复现 mpv OSC 空闲徽标造型（设计来自 mpv 的 `player/lua/osc.lua`，GPL-2.0-or-later / LGPL-2.1-or-later）；不使用基线的 `Logo.lua` 代码 |
| `uosc/lib/lang.lua` | 由上游替代 | 在 uosc 5.13.0 上游 `lib/intl.lua`（LGPL-2.1-or-later）初始化时接入 [PlayKit 界面语言](i18n.md)。`languages=slang,zh-hans,zh,en` 继续用于在线字幕检索 |
| `input_plus.lua` | 重写 | `scripts/local/input_plus.lua`：原创实现按键名检测、信息面板、导入、设备/轨道/章节工具、播放列表与 AB 并轨等 P0–P2 功能；不包含基线代码，也不调用 PowerShell |
| `save_global_props.lua` | 重写 | `scripts/local/save_global_props.lua`：原创属性保存/恢复，默认 `volume,mute` |
| `thumb_engine/batch.lua` | 合并重写 | 统一由 `scripts/local/thumbfast.lua` 实现，不再存在 `thumb_engine/` 目录 |
| `thumb_engine/helper.lua` | 合并重写 | 同上 |
| `thumb_engine/main.lua` | 合并重写 | 同上；uosc 5.13 通过脚本名 `thumbfast` 调用 |
| `thumb_engine/process.lua` | 合并重写 | 同上；使用随包的 mpv 子进程解码单帧 |
| `thumb_engine/winapi.lua` | 合并重写 | 同上；不依赖 Win32 API，Windows/Linux 共用 |

## 当前本地脚本

| 脚本 | 功能 | 来源 |
| --- | --- | --- |
| `idle-brand.lua` | 空闲画面文字标签 | 本项目原创 |
| `save_global_props.lua` | 保存/恢复音量与静音 | 本项目原创 |
| `input_plus.lua` | 按键名检测、信息面板、导入、设备/轨道/章节工具、播放列表、速度与 AB 并轨 | 本项目原创 |
| `thumbfast.lua` | uosc 时间轴缩略图 | 本项目原创，干净实现 |
| `screenshot_tools.lua` | 截图模式、区域裁剪、连拍与拼接 | 本项目原创 |
| `pip.lua` | 画中画窗口控制 | 本项目原创 |
| `dynamic_crop.lua`（构建时下载，不在 `scripts/local/`） | 动态黑边检测与裁切 | [Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts) 上游（MIT），dyphire/mpv-config 同名脚本的原始上游；PlayKit 只覆盖选项 |
| `update-check.lua` | GitHub Release 更新提示 | 本项目原创 |
| `playkit_language.lua` | 原生菜单翻译与界面语言选择 | 本项目原创。公共模块放在 `portable_config/playkit/`，由各个 Lua 环境独立载入 |

播放历史与书签不复制任何基线代码，而是使用上游
[Eisa01/mpv-scripts](https://github.com/Eisa01/mpv-scripts) 的
`SimpleHistory.lua` / `SimpleBookmark.lua`（BSD-2-Clause）。两者由
`manifests/scripts.yml` 固定到完整 commit，构建时下载并由 `sources.lock.json`
校验 SHA-256，包内同时提供上游许可证文本。`build/patch_eisa.py` 校验原件后
接入列表和 OSD 翻译，并再次验证成品哈希。详见[历史与书签适配](history-i18n.md)。
PlayKit 通过
[SimpleHistory.conf](../config/common/script-opts/SimpleHistory.conf) 和 [SimpleBookmark.conf](../config/common/script-opts/SimpleBookmark.conf) 调整日志路径、快捷键和列表样式。历史与书签分别使用 `portable_config/user/data/mpvHistory.log` 和 `portable_config/user/data/mpvBookmark.log`，由更新器保留。

历史隐私模式有两条按键路径。`Ctrl+Shift+I` 在 [input.conf](../config/common/input.conf) 中调用 `SimpleHistory/history-incognito-mode`，`Ctrl+Alt+I` 由脚本选项绑定。更新上游后，[冒烟测试](../tests/lua/smoke_history.lua) 会在隔离目录中播放样本，依次触发两个按键和脚本绑定，检查记录是否移除、恢复、再移除。通过标记为 `HISTORY_PRIVACY_OK`，仅看到屏幕提示不足以判断日志是否写入。

动态裁切同样不复制基线代码，而是使用上游
[Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts) 的
`dynamic-crop.lua`（MIT）。dyphire/mpv-config 分发的同名脚本是它的下游副本；
本仓库直接固定 Ashyni 的提交，构建时下载并校验 SHA-256。PlayKit 只提供
`script-opts/dynamic_crop.conf` 覆盖默认值，`build.script_update` 每月刷新
commit 与文件哈希，并在许可证文本或脚本头标记变化时要求人工复核。

`thumbfast.lua` 不包含历史 `thumb_engine` 或第三方 thumbfast 的代码。它按 uosc
5.13 的公开消息协议工作：

- 启动/换文件时向 uosc 发送 `thumbfast-info`；
- 收到 `thumb` 时复用当前视频的 mpv 子进程定位并解码，缩放到最大 270×270，
  以 BGRA 原始帧缓存；
- 用 `overlay-add` 显示最新请求，收到 `clear` 时移除；仍在解码的帧只写缓存，
  不会重新显示已清除的预览；
- 默认对短于 `min_duration` 的文件、静态图片和专辑封面禁用；
- 子进程超时会终止，连续失败后短暂暂停而不是永久禁用；
- 按 `max_cache_files` / `max_cache_age_days` 清理磁盘缓存；
- 选项位于 `script-opts/thumbfast.conf`，并提供 `thumbfast/toggle` 与
  `thumbfast/rerun` 绑定。

`input_plus.lua` 的导入功能使用 mpv 0.39+ 的 `mp.input` 模块（通过
`require "mp.input"` 加载，再调用 `get`）或 uosc `open-file`，从未调用
PowerShell、Python 或其他外部解释器；AB 并轨只使用 mpv 的
`lavfi-complex` 属性。

## uosc

- 基线包含 25 个 uosc Lua 文件，其中 16 个与上游逐字节一致，9 个被修改；这 9 个
  修改版的许可证状态无法逐文件确认。
- 本仓库不导入这些修改版，而是从 `tomasklaen/uosc` 的官方 Release 下载
  `uosc.zip`。uosc 自带的 `lib/fzy.lua`（MIT）和
  `lib/utils.lua` 中的 MPL-2.0 片段保留原文件头，完整许可证文本随包提供。
- 构建阶段由 `build/patch_uosc.py` 对 `main.lua` 应用一处 PlayKit 补丁：新增
  `scale=0` 自动 UI 缩放，并在窗口移动到不同显示器时重新计算。修改文件带有
  明确的修改说明（含日期）；若上游锚点变化，构建会失败而不是静默跳过。
- 两个平台都在 `main.lua`、`lib/intl.lua`、`lib/menus.lua`、`lib/buttons.lua`、
  `lib/utils.lua` 和 `elements/Controls.lua` 接入界面语言。
  `build/uosc_languages.py` 补全简繁中文词典并加入日语，核对实际 `t()` 调用。
- Windows 构建随后由 `build/patch_uosc_touch.py` 应用带独立版本标记的
  `playkit-touch v1` 补丁，涉及 `main.lua`、`lib/cursor.lua`、`elements/Element.lua`、
  `elements/Elements.lua` 和 `elements/Timeline.lua`。同时安装本项目原创的
  `lib/playkit_touch/{gestures,adapter,hud}.lua`。Linux 产物不含这些触控模块、标记或配置。补丁
  锚点缺失、重复或部分应用时同样明确失败，详见
  [windows-touch.md](windows-touch.md)。
- 除这些补丁外，本项目只通过 `input.conf` 的 `#!` 菜单注释、
  `script-opts/uosc.conf`、`script-opts/playkit_touch.conf`（仅 Windows）和
  `thumbfast.lua` 做配置层/协议层定制。

## 其他基线内容

- 基线 429 个 GLSL shader 中只导入 7 个许可证和上游来源明确的文件（构建期从
  上游下载）；Ani4Kv2/AniSD 与 QCOM 不导入。
- VapourSynth、AI 超分/补帧、CUDA、TensorRT、DirectML、模型：全部不导入。
- 基线二进制、脚本包、字体（除另行按许可证获取的 LXGW 字体外）：不导入。
- 基线 `mpv.conf` 的选项值只作为功能参考；本仓库配置重新编写。

## 构建期保护

`build/verify.py` 拒绝：

- `baseline/`、`vs/`、`thumb_engine/`、`mpv-lazy/` 路径；
- `.vpy`、`.onnx`，以及 `manifests/shaders.yml` 未声明的 `.glsl`；
- `self-updater`、`get-yt-dlp` 两类 AppImage hook；
- `_cache/`、`saved-props.json`、`update-check-state.json` 等运行时状态。

`input_plus.lua`、`thumbfast.lua`、`idle-brand.lua`、`save_global_props.lua`、
`screenshot_tools.lua`、`pip.lua`、构建时获取的 `dynamic_crop.lua` 以及
`SimpleHistory.lua` / `SimpleBookmark.lua` 是本项目允许的本地脚本，不属于禁用路径。

## 新增本地脚本的规则

1. 新脚本放 `scripts/local/`，文件名即 mpv 脚本名。
2. 不使用基线中许可证不明的代码；如需参考，只参考公开 API 用法并重写。
3. 构建时脚本被复制到包内 `portable_config/scripts/` 根目录，由 mpv 自动加载。
4. 不要手工添加或修改 `scripts/uosc/`。构建系统从上游获取 uosc 并依次应用上述补丁。
5. 新增脚本后运行 `python -m build.verify`，确认没有落入禁用路径。
