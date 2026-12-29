# Third-party components

本仓库不提交下列二进制或未修改的上游文件。构建时由
`manifests/*.yml` + `sources.lock.json` 下载、校验并安装；包内保留许可证原文。

| 组件 | 上游 | 用途 | 许可证 | 包内位置 |
| --- | --- | --- | --- | --- |
| mpv (Windows) | [shinchiro/mpv-winbuild-cmake](https://github.com/shinchiro/mpv-winbuild-cmake) | 播放器 | GPL-2.0-or-later / LGPL-2.1-or-later（按组件） | `mpv.exe`, `mpv.com`, `d3dcompiler_43.dll` |
| mpv (Linux) | [pkgforge-dev/mpv-AppImage](https://github.com/pkgforge-dev/mpv-AppImage) | 播放器运行时 | 按对象分别适用：GPL-3.0-or-later（AppImage 打包/运行时）；GPL-2.0-or-later / LGPL-2.1-or-later（其中 mpv 本体） | `mpv/` |
| yt-dlp | [yt-dlp/yt-dlp](https://github.com/yt-dlp/yt-dlp) | 在线视频解析 | Unlicense | `yt-dlp.exe` / `yt-dlp` |
| uosc | [tomasklaen/uosc](https://github.com/tomasklaen/uosc) | UI 与菜单 | LGPL-2.1-or-later（主体）、MIT（`lib/fzy.lua`）、MPL-2.0（`lib/utils.lua` 的 thumbfast FFI 片段）、Apache-2.0（图标字体）。两平台均应用缩放和界面语言补丁，Windows 另含触控补丁与原创模块，范围见下文 | `portable_config/scripts/uosc/` |
| uosc / Material Icons | [google/material-design-icons](https://github.com/google/material-design-icons) | uosc 图标字体 | Apache-2.0 | `portable_config/fonts/uosc_icons.otf` |
| fzy (Lua) | [swarn/fzy-lua](https://github.com/swarn/fzy-lua) | uosc 菜单模糊匹配 | MIT | `portable_config/scripts/uosc/lib/fzy.lua` |
| thumbfast FFI 片段 | [po5/thumbfast](https://github.com/po5/thumbfast) | uosc 缩略图 FFI 声明 | MPL-2.0 | `portable_config/scripts/uosc/lib/utils.lua` |
| LXGW WenKai Mono Lite | [lxgw/LxgwWenKai-Lite](https://github.com/lxgw/LxgwWenKai-Lite) | 中文字幕字体 | OFL-1.1 | `portable_config/fonts/LXGWWenKaiMonoLite-Regular.ttf` |
| Anime4K v4 + GAN | [bloc97/Anime4K](https://github.com/bloc97/Anime4K) | GLSL 重建、降噪、放大与 GAN 放大（49 文件） | MIT（代码与内嵌权重） | `portable_config/shaders/Anime4K/` |
| ACNet / ARNet | [TianZerL/ACNetGLSL](https://github.com/TianZerL/ACNetGLSL) | GLSL CNN 放大（33 文件） | MIT（代码与内嵌权重） | `portable_config/shaders/ACNet/` |
| ArtCNN | [Artoriuz/ArtCNN](https://github.com/Artoriuz/ArtCNN) | GLSL CNN 放大（6 文件） | MIT（代码与 ONNX 权重同仓库） | `portable_config/shaders/ArtCNN/` |
| CuNNy | [funnyplanter/CuNNy](https://github.com/funnyplanter/CuNNy) | GLSL CNN 放大/降噪（18 文件，非 dp4a） | LGPL-3.0-or-later（代码与预训练权重同仓库） | `portable_config/shaders/CuNNy/` |
| AiUpscale | [Alexkral/AviSynthAiUpscale](https://github.com/Alexkral/AviSynthAiUpscale) | GLSL 动漫/照片/线稿放大（36 文件） | GPL-3.0-only | `portable_config/shaders/AiUpscale/` |
| NNEDI3 + RAVU | [bjin/mpv-prescalers](https://github.com/bjin/mpv-prescalers) | GLSL 边缘方向插值与 RAVU 放大（26 文件） | LGPL-3.0-or-later（生成器与 .hook 数据） | `portable_config/shaders/EDI/`, `RAISR/` |
| CfL Prediction | [Artoriuz/glsl-chroma-from-luma-prediction](https://github.com/Artoriuz/glsl-chroma-from-luma-prediction) | GLSL 色度重建 | MIT | `portable_config/shaders/CfL/CfL_Prediction*.glsl` |
| Joint/Fast Bilateral | [Artoriuz/glsl-joint-bilateral](https://github.com/Artoriuz/glsl-joint-bilateral) | GLSL 色度重建 | MIT | `portable_config/shaders/CfL/JointBilateral.glsl`, `FastBilateral.glsl` |
| PixelClipper | [Artoriuz/glsl-pixel-clipper](https://github.com/Artoriuz/glsl-pixel-clipper) | GLSL 高光裁剪 | MIT | `portable_config/shaders/ETC/PixelClipper.glsl` |
| AN3223 denoise/deband/guided | [AN3223/dotfiles](https://github.com/AN3223/dotfiles) | GLSL nlmeans、hdeband、guided（14 文件） | LGPL-2.1-or-later（逐文件头） | `portable_config/shaders/nlmeans/`, `Deband/`, `guided/` |
| Adaptive sharpen lite | [hooke007/mpv_PlayKit](https://github.com/hooke007/mpv_PlayKit) | GLSL 自适应锐化（3 文件） | BSD-2-Clause（派生自 bacondither HLSL） | `portable_config/shaders/Adaptive_sharpen/` |
| SimpleHistory / SimpleBookmark | [Eisa01/mpv-scripts](https://github.com/Eisa01/mpv-scripts) | 播放历史与书签 | BSD-2-Clause | `portable_config/scripts/SimpleHistory.lua`, `portable_config/scripts/SimpleBookmark.lua` |
| dynamic-crop | [Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts) | 动态黑边检测与裁切 | MIT | `portable_config/scripts/dynamic_crop.lua` |
| FSRCNNX | [igv/FSRCNN-TensorFlow](https://github.com/igv/FSRCNN-TensorFlow) | GLSL 亮度放大（1 文件） | LGPL-3.0-or-later（文件内声明；源码仓库 MIT） | `portable_config/shaders/FSRCNNX/FSRCNNX_x2_16_0_4_1.glsl` |

`SimpleHistory.lua` 和 `SimpleBookmark.lua` 不提交到本仓库，而是由
`manifests/scripts.yml` 固定到 `Eisa01/mpv-scripts` 的完整 commit，经
`build.resolve` / `build.fetch` 下载并校验 SHA-256。两份脚本保留上游版权和
BSD-2-Clause 声明，许可证原文随包放在 `licenses/eisa01-mpv-scripts/LICENSE`。
`build/patch_eisa.py` 在原件验证通过后添加列表和 OSD 显示适配（2026-12-29），
原始和成品 SHA-256 分别记录在包内 `manifest.json` 的 `sha256` 和 `shipped_sha256`。
详见[历史与书签校验记录](docs/history-i18n.md)。日志路径、快捷键和列表样式由
`config/common/script-opts/` 设置。

`dynamic_crop.lua` 同样不提交到本仓库。它是 `Ashyni/mpv-scripts` 的原始上游
实现（`dyphire/mpv-config` 中的同名文件只是副本），由 `manifests/scripts.yml`
固定到完整 commit 并按 SHA-256 校验。MIT 许可证原文随包放在
`licenses/ashyni-dynamic-crop/LICENSE`；PlayKit 的
`config/common/script-opts/dynamic_crop.conf` 只覆盖默认值（默认按需启用），
不修改上游脚本。

`d3dcompiler_43.dll` 是 Microsoft DirectX 的可再分发组件，不是 mpv 或本项目的
GPL 代码；它由 shinchiro 的 Windows 构建附带，按 Microsoft 的 DirectX
可再分发条款随包提供。

本项目自己的 Lua（`idle-brand`、`save_global_props`、`input_plus`、`thumbfast`、
`screenshot_tools`、`pip`、`update-check`、`playkit_language`、`portable_config/playkit/` 下的语言与菜单模块，以及 Windows 包内安装到
`portable_config/scripts/uosc/lib/playkit_touch/` 的 `gestures.lua`/`adapter.lua`/
`hud.lua`）为原创实现，按仓库 **GPL-3.0-or-later** 分发，不属于第三方组件。
Windows 触控模块的 `lib/playkit_touch/` 文件名和目录属于本项目，不来自上游
uosc；Linux 包不安装这些文件。
缩略图功能不包含历史 `thumb_engine` 或第三方 thumbfast 的代码。

空闲画面的 mpv 徽标造型与配色来自 mpv 的 `player/lua/osc.lua`（mpv 项目，
GPL-2.0-or-later / LGPL-2.1-or-later）；`scripts/local/idle-brand.lua` 用原创
绘图代码重新生成该造型，未复制基线 `Logo.lua` 的代码。mpv 的许可证原文随包
提供。

## 包内许可证文件

构建系统下载每个组件声明的许可证，写入：

```text
licenses/
  INDEX.json                              # 组件、版本、来源 URL、SPDX、SHA-256
  lxgw-wenkai-mono-lite/OFL.txt
  mpv-windows/LICENSE.GPL                 # Windows 包
  mpv-windows/LICENSE.LGPL
  mpv-linux/LICENSE                       # Linux 包
  mpv-linux/LICENSE.GPL
  mpv-linux/LICENSE.LGPL
  uosc/LICENSE.LGPL
  uosc/Material-Icons-Apache-2.0.txt
  uosc/MIT-fzy.txt
  uosc/MPL-2.0.txt
  yt-dlp-windows/LICENSE                  # Windows 包
  yt-dlp-windows/THIRD_PARTY_LICENSES.txt
  yt-dlp-linux/LICENSE                    # Linux 包
  yt-dlp-linux/THIRD_PARTY_LICENSES.txt
  acnet/LICENSE
  adaptive-sharpen-lite/BSD-2-Clause.txt
  aiupscale/LICENSE
  eisa01-mpv-scripts/LICENSE                # SimpleHistory / SimpleBookmark
  ashyni-dynamic-crop/LICENSE               # dynamic-crop
  an3223-denoise/LGPL-2.1-or-later.txt
  anime4k-gan/LICENSE
  anime4k-v4/LICENSE
  artcnn/LICENSE
  chroma_from_luma_prediction/LICENSE
  cunny/LICENSE
  fsrcnnx/LGPL-3.0-or-later.txt
  fsrcnnx/MIT.txt
  joint_bilateral/LICENSE
  mpv-prescalers/LICENSE
  pixel_clipper/LICENSE
```

着色器不进入仓库：`manifests/shaders.yml` 只记录真正上游仓库、完整 commit、
文件路径、SHA-256、代码许可证和（AI shader 的）模型来源/许可证；
`build.resolve` 解析许可证，`build.fetch` 在 CI 下载，`build.assemble` 安装到
`portable_config/shaders/`。Ani4Kv2/AniSD 的模型权重为 CC BY-NC 4.0，
AnimeJaNai 为 CC BY-NC-SA 4.0，k7/QCOM/ESPCN/LUT/Shadertoy 等无法证明完整
许可证链，因此都没有列入组件表。逐文件处置见
[docs/shader-license-audit.md](docs/shader-license-audit.md) 和
`manifests/shader-audit.json`。

具体文件名以 `licenses/INDEX.json` 为准。`INDEX.json` 的 `license` 字段是**逐文件
SPDX**（例如 `LICENSE.LGPL` 标为 `LGPL-2.1-or-later`，`LICENSE.GPL` 标为
`GPL-2.0-or-later`）；当组件声明了按对象区分的范围时，对应条目还会带有
`scope`，说明该许可证文本覆盖的文件或片段。每个条目还记录 `repository`、
完整 `commit`、仓库内 `source_path`、`source_url` 与 `sha256`；`source_url`
固定为 `raw.githubusercontent.com/<repository>/<commit>/<source_path>`，不会使用
`main`、`master` 或 `latest`。`sources.lock.json` 保存同一组固定信息，构建时
逐一下载并校验哈希。

`manifest.json` 中的 `components.*.license` 是组件级聚合：
当同一组件内的不同文件/资源分别适用不同许可证时，该字段为 `NOASSERTION`，并用
`license_scope: component-aggregate` 与 `license_parts` 按对象列出各自适用的
许可证和作用域；这样不会把多个许可证误读为对同一作品共同生效。
`components.*.license_files` 记录每个随包许可证文本的 SHA-256；
`platforms.<platform>.mpv_version` / `mpv_commit` 记录该平台实际使用的 mpv
构建（Windows 与 Linux 可以不同）。`SHA256SUMS` 覆盖发布资产，`manifest.json`
同时记录上游资产哈希和 `sources.lock.json` 的内容哈希。

## 分发注意

- mpv 的 GPL/LGPL 义务由对应上游构建与许可证原文承担；再分发时不要删除
  `licenses/` 或修改二进制。
- uosc 以 LGPL-2.1-or-later 发布。构建时先解压上游 `uosc.zip`，再由
  `build/patch_uosc.py` 对 `scripts/uosc/main.lua` 打一个小补丁：新增
  `scale=0` 自动缩放模式，按当前显示器较短边计算 UI 倍率（1080p 为 100%），
  并在窗口移到另一块显示器时重新计算。补丁位置带有本项目名称和日期
  （2026-10-31）的显著修改说明。
  两个平台还应用 `build/patch_uosc_i18n.py`（uosc 5.13.0，2026-12-29），
  在 `main.lua`、`lib/intl.lua` 初始化显示语言，在 `lib/menus.lua`、
  `elements/Controls.lua`、`lib/buttons.lua` 和 `lib/utils.lua` 接入菜单、
  按钮及剪贴板提示。`build/uosc_languages.py` 合并上游简繁中文词典与项目补译，
  新增日语词典。`intl/zh-hans.json`、`intl/zh-HK.json` 和 `intl/ja.json`
  随 uosc 按 LGPL-2.1-or-later 分发，维护步骤见[界面语言说明](docs/i18n.md)。
  Windows 包随后由 `build/patch_uosc_touch.py` 应用 Windows 原生触控
  补丁（版本标记 `playkit-touch v1, 2026-12-26`）：向 uosc 的
  `lib/playkit_touch/` 安装本项目原创的 `gestures.lua`、`adapter.lua`、`hud.lua`
  （按 GPL-3.0-or-later 分发，仍属于本项目自有代码），并修改
  `main.lua`（base scale + 触控倍率、加载适配层）、`lib/cursor.lua`（触摸/鼠标
  分流钩子）、`elements/Element.lua`（触控显隐）、 `elements/Elements.lua`
  （触控无悬停 proximity）与 `elements/Timeline.lua`（触屏拖动时保留缩略图）；这些修改文件带有本项目名称与日期说明。Linux 产物
  不含触控补丁标记、模块或 `playkit_touch.conf`，`build.verify` 会强制区分。
  完整源码即包内的 Lua 文件，符合 LGPL-2.1 对修改与源码的要求。上游发布若改动
  补丁锚点，构建会明确失败而不是静默发布未打补丁的 UI。
  uosc 的 `lib/fzy.lua`（MIT）和 `lib/utils.lua` 内的 MPL-2.0 片段保留原文件头；
  对应的完整许可证文本也放在 `licenses/uosc/`。uosc 附带的 `ziggy-*` 辅助程序
  源码位于上游仓库的同一 Release 标签，包内保留其许可证与来源记录。
- 字体按 OFL-1.1 分发；不要单独售卖字体。
- `yt-dlp` 的 Unlicense 不覆盖其运行时下载的第三方内容；`THIRD_PARTY_LICENSES.txt`
  随包提供。
- `d3dcompiler_43.dll` 按 Microsoft DirectX 可再分发条款提供，不适用本项目的
  GPL 许可证。

历史 mpv_PlayKit 基线中许可证不明的 Lua/GLSL 文件没有被复制进本仓库或构建产物。
详见 [LICENSE_PROVENANCE.md](LICENSE_PROVENANCE.md) 与
[docs/lua-disposition.md](docs/lua-disposition.md)。
