# Windows 原生触控（mpv PlayKit TLS）

本文档只描述 **Windows x64** 包内的原生触控功能。Linux 产物不包含本功能的
模块、监听器、uosc 补丁标记或配置，继续使用原有鼠标/触控路径与自动缩放补丁。

## 1. 功能范围与入口

功能默认启用，不需要安装驱动、注册服务或手动切换模式。它覆盖 mpv 播放窗口与
包内 uosc 界面；系统文件对话框、Windows 原生菜单和其他独立程序的输入机制不变。

模块在构建时安装进 uosc 的库目录，由 uosc 的 Lua 环境统一加载，触摸判定与 uosc
控件命中共享同一套区域与分发逻辑：

| 路径 | 职责 |
| --- | --- |
| `portable_config/scripts/uosc/lib/playkit_touch/gestures.lua` | 纯 Lua 手势状态机：模式、接触 ID、方向锁、点击/双击/长按/双指/锁、注入时钟，不依赖 mpv |
| `portable_config/scripts/uosc/lib/playkit_touch/adapter.lua` | mpv 属性与输入选项初始化、uosc 控件命中与分发、布局缩放、显隐计时、模式切换、取消与故障恢复 |
| `portable_config/scripts/uosc/lib/playkit_touch/hud.lua` | 独立 ASS overlay 时间/进度反馈、音量亮度/缩放提示、锁定按钮与提示、thumbfast 请求节流与清理 |
| `portable_config/script-opts/playkit_touch.conf` | 默认配置，通过 `mp.options.read_options(options, "playkit_touch")` 读取 |
| `build/patch_uosc_touch.py` | Windows 专用补丁：安装模块并修改 `main.lua`、`lib/cursor.lua`、`elements/Element.lua`、`elements/Elements.lua`、`elements/Timeline.lua` |

原有的通用 UI 缩放补丁 `build/patch_uosc.py` 保持不变，两个平台都会应用。
Windows 触控补丁在它之后执行，版本标记为
`playkit-touch v1, 2026-12-26`，与原有 `-- Modified by mpv PlayKit` 缩放标记
独立；补丁锚点缺失、重复、部分应用时构建直接失败并报告文件、uosc 版本和失效
位置。

### 输入选项与退路

- 启动配置（`mpv.conf` / `platform.conf`）不写 `native-touch` 或
  `input-touch-emulate-mouse`，因此纯模式（`installer/modes/pure.cmd`，`--config=no`）
  和禁用状态保持 mpv 原始默认值。
- 适配层成功建立后保存原值，先关闭 `input-touch-emulate-mouse`，再开启
  `native-touch`，并读回校验；确认生效后才接管 `touch-pos`。已在锁定的 Windows
  mpv `bcde6b93cc` 上验证两个选项可运行时读写、窗口创建前后都生效并回读正确。
- 选项缺失、写入失败、回读不一致、uosc 桥接不存在或 Lua 初始化异常时，撤回已做
  的修改、恢复原输入选项、注销监听并输出一次明确日志；uosc 原生的
  `touch-pos` → 光标路径继续工作。运行期间不再反复写入输入选项，也不会在每次
  抬指时开关 `WM_TOUCH`。
- `enabled=no` 是单一总开关：不安装钩子/布局表，不写输入选项，不创建 HUD，
  不注册监听，uosc 与原 mpv 触摸模拟路径保持原样。配置在启动时读取一次，
  **修改后需重启 mpv**。
- 运行时可用脚本消息临时关闭/重新启用（用于脚本与集成冒烟）：
  `script-message-to uosc playkit-touch-disable`、
  `script-message-to uosc playkit-touch-enable`、
  `script-message-to uosc playkit-touch-status`（回复广播为
  `playkit-touch-status-reply`）。禁用时同样恢复原输入选项并移除触控专用绑定。

## 2. 配置与用户 Patch

`portable_config/script-opts/playkit_touch.conf` 默认值：

| 选项 | 默认值 | 含义 / 校验范围 |
| --- | --- | --- |
| `enabled` | `yes` | 总开关（`yes/no`） |
| `touch_scale` | `1.4` | 触控布局倍率，乘在 uosc 基础缩放上（0.8–3.0）；每次从基础值重算 |
| `auto_hide_ms` | `3000` | 触控打开的控制栏自动隐藏时间（200–60000 ms） |
| `gesture_deadzone` | `12` | 起手/点击死区与长按保护（4–60 逻辑像素） |
| `axis_ratio` | `1.25` | 横纵方向锁定比例（1.0–3.0） |
| `mouse_threshold` | `6` | 鼠标净位移接管阈值（1–40 逻辑像素） |
| `mouse_echo_ms` | `120` | 抬指后同位置回声过滤窗口（0–500 ms） |
| `double_tap_ms` | `280` | 点击/双击/双指双击间隔（100–800 ms） |
| `double_tap_seek` | `10` | 左/右连续点按每次步长与累计基数（1–120 秒） |
| `hold_ms` | `450` | 单指长按临时倍速与锁屏长按解锁时间（150–2000 ms） |
| `hold_speed` | `2.0` | 长按临时倍速（1.01–8.0；原速已更快时不强制降速） |
| `seek_ratio` | `0.10` | 横滑一屏对应的媒体时长比例（0.01–1.0） |
| `seek_min_seconds` | `30` | 一屏横滑跨度下限（1–3600 秒） |
| `seek_max_seconds` | `600` | 一屏横滑跨度上限（1–3600 秒） |
| `preview` | `yes` | 是否显示时间/进度/缩略图预览；`no` 时仍可横滑提交 seek |
| `pinch` | `yes` | 是否启用双指缩放/平移 |
| `debug` | `no` | 调试日志（默认关闭） |

非法类型、非有限数或越界值回退默认值，并在启动时只输出一次汇总告警。

### 可直接复制的用户 Patch 示例

不要直接改官方配置来长期保存偏好；放进用户层后，自动更新和回滚会重新应用。
把下面内容保存为
`portable_config/user/patches/v2/script-opts/playkit_touch.conf.patch`，重启 mpv：

```text
schema=2
target=script-opts/playkit_touch.conf

[global]
touch_scale=1.5
auto_hide_ms=4000
preview=no
```

`script-opts/playkit_touch.conf` 已包含在官方快照与状态清单中，属于受管理的
官方配置文件；用户 patch 的 `target=script-opts/playkit_touch.conf` 由更新器通用
`script-opts/*.conf` 逻辑重放，升级后仍有效。直接编辑官方文件时，下次更新前会
被捕获成 `auto/v2/script-opts/playkit_touch.conf.patch`。

## 3. 默认触控交互

- 第一指按下即进入 touch 模式（只记录本次按下与起点，不把第一次触摸浪费在
  “唤醒控制栏”）。控制栏隐藏时，在画面任意位置（中央、上/下、黑边）直接横滑
  就显示进度预览；滑过音量条或时间轴区域不会中断或转交；松手只提交一次
  `no-osd seek <target> absolute+exact`。回到死区松手则取消且不 seek。
- 横滑映射：`span = min(D, clamp(D * seek_ratio, seek_min, seek_max))`，
  `target = clamp(t0 + fraction * span, 0, max(0, D - 0.001))`；时间用按下时
  `time-pos`，整个手势从起点位移计算，不累加、不追随播放时钟。`W=1012、
  deadzone=12、D=1800、t0=600` 时右移 262 得 645 秒，左移 262 得 555 秒。
- 普通可跳转视频按完整时长定位。仅当 mpv 标记 `partially-seekable` 时，横滑和左右
  双击才受当前播放位置所在的连续缓存区间限制。没有可用区间时不跳转；若松手时
  预览位置已失效，取消本次横滑并恢复原播放状态。
- 预览 HUD 使用独立 ASS overlay（`z=2500`，不覆盖其他脚本 OSD 消息），显示
  方向、目标/总时长、带符号差值与进度条；缩略图复用项目 `thumbfast.lua`
  （`thumb` / `clear`、`thumbfast-info` 尺寸），同桶移动也按约 25 Hz 同步指针，
  请求间隔低于 `thumbfast` 的 75 ms 清理窗口；缩略图不可用或空间不足时只隐藏
  图片并保留文字。移动 HUD 更新约 60 Hz，停止移动后不轮询。
- 画面单击（等待双击窗口后）切换控制栏显隐，显示后 3 秒无操作自动隐藏；按住、
  拖动、菜单打开期间暂停隐藏计时。可见控件点击无延迟且不触发背后画面手势。
- 中间三分之一双击切换播放/暂停一次；左/右三分之一双击快退/快进 10 秒，连续
  同侧第 3、4 次各再累加 10 秒并显示累计总量（-30s）。不可跳转、时长未知、
  纯音频、图片或空闲时，左右双击不跳转，也不显示快进或快退提示。
- 单指长按约 450 ms 临时 2.0× 倍速，松开恢复原速；原速已达到或超过 2.0× 时
  不修改倍速；外部改变倍速/暂停时不会被结束时覆盖。
- 左半屏竖滑调 mpv `brightness`（-100–100），右半屏竖滑调 `volume`
  （0–`volume-max`），一屏变化 100；保留 `mute` 静音语义，不改系统音量/背光，
  正常抬起后保留用户调整。
- **双指单击画面**切换暂停和继续播放。两指在 150 ms 内落下，轻点后全部抬起。
  等待 `double_tap_ms`（默认 280 ms）以区分双击。双击只复位缩放和平移。
  等待期间切换文件、打开菜单、失焦、鼠标接管或发起拖动会取消待执行的单击。
- **双指同向横滑**：向右走下一帧，向左退回上一帧。两指在 150 ms 内落下，两根
  手指都滑过死区后开始。继续滑动可逐帧移动，反向滑可退回，停手或抬起一指即停止
  追加步进。使用 mpv 原生 `frame-step` / `frame-back-step`，每步结束保持暂停。
  复用单指横滑的触控进度面板，显示上一帧或下一帧、实际解码时间（含毫秒）与进度条。
  松手后仍可接收最后一帧的时间更新，最后一次步进约 1.2 秒后隐藏面板并停止监听。
  为避免积压命令，间隔至少 75 ms，解码或回退尚未完成时忽略过快的移动。
- **相机按钮**随触控控件显示在左侧锁的上方。点按截取原画，长按达到 `hold_ms`
  （默认 450 ms）时截取带当前字幕的画面，松手不会再截。滑出按钮、第二指加入、
  切换文件或失焦会取消待执行的截图。锁定、菜单打开或小窗上方空间不足时隐藏。
  保存后由 mpv 显示文件名，默认保存在桌面。提示不会写进图片。
- **三指或四指同时轻按画面**：三指截原画（`screenshot video`），四指带当前字幕
  （`screenshot subtitles`）。均使用现有截图路径和命名规则，不包含播放器 OSD。
  在 240 ms 内落指，允许 24 像素的轻微抖动，手指全部抬起时按同时按下的最大指数量截取一张。滑动、重新落指、
  五指及以上、锁定、菜单操作、切换文件或失焦都会取消截图。画面中已压制的字幕仍属于视频内容。
  Windows 11 的[系统多指手势](https://learn.microsoft.com/troubleshoot/windows/win32/finger3or4-touch-interaction-no-longer-works)可能拦截这些触点。
  可直接用相机按钮。需要把多指手势交给应用时，按 Win+R 运行 `ms-settings:devices-touch`，
  关闭“三指和四指触控手势”，该设置会影响其他应用。调试日志中的 `touch count` 表示播放器收到的触点数。
- 双指捏合 `video-zoom = zoom0 + log2(distance / distance0)`；先捏合再共同移动可平移
  `video-pan-x/y`，按实际视频区域、缩放、留黑与宽高比换算并限幅；优先保持
  手指中心内容稳定，只调整 `video-zoom` / `video-pan-x` / `video-pan-y`。
  两轮双指短点重置这三项，不动旋转、字幕、滤镜、`panscan` 等其他属性。
- 触控锁：控制栏出现时，锁按钮显示在画面左侧中间。720p 到 1080p 下按钮与热区
  均为 80×80 像素，更高分辨率下最大为 160×160，小窗口中自动缩小。锁定后轻触显示
  “触控已锁定 · 长按解锁”，长按约 450 ms 解锁。鼠标接管、运行时禁用、退出
  播放器都会解除锁定；键盘与鼠标在锁定时仍正常工作。
- 触控模式持久保留：抬指、OSD 超时、暂停、换集、鼠标指针静止都不会自动切回
  mouse；只有真实鼠标位移超过阈值或真实鼠标键/滚轮才切换。触控期间忽略可疑
  鼠标回调，明确鼠标按键/滚轮立即撤销未提交手势并只分发一次原事件，旧触点
  全部离开前不会重新起手。抬指后 120 ms 内只过滤同位置回声；微抖、仅 hover
  变化、布局/DPI 变化回调、脚本模拟事件都不会误切。
- 鼠标恢复时从基础值重算 UI 缩放（不做乘除累积）；保留原有 `MBTN_LEFT ignore`、
  双击全屏、右键菜单、滚轮、Alt+鼠标定位/拖窗、悬停缩略图、键盘和手柄行为。
  首个鼠标点击先按用户看到的触控布局命中并完成，再恢复鼠标布局，避免缩放后
  误点邻居。
- 控件/菜单复用 uosc 真实区域裁剪与层级：菜单打开时点外部只关闭菜单；按钮
  按下滑离后松手不点击也不改判横滑；滑块捕获到抬起，移出矩形仍继续拖动；
  菜单滚动/拖动/惯性复用原有逻辑，滑动结束不误选；第二指在控件捕获期间不会
  启动缩放。取消路径不伪造点击，会释放 pressed/dragging/一次性回调与临时属性。

### 手势竞争速览

- 第二指在待判定阶段加入：取消单击/长按，进入双指模式；横滑中第二指加入：
  取消未提交 seek 并恢复临时暂停，再进入双指；长按中第二指加入：先恢复原倍速。
- 双指减至一指时等待全部抬起，不变成横滑或单击。已开始拖动后再加到三指会取消本轮，不执行
  残留动作（双指缩放会回滚到基线）；纵向滑动已锁定时忽略多余手指直到全部
  抬起。
- 失焦、最小化、全屏/OSD/DPI 变化、`start-file`/`end-file`、Esc（手势期间）、
  鼠标抢占、禁用、退出：`cancel(reason)` 幂等清理临时暂停/倍速、预览/缩略图、
  定时器、一次性回调与捕获状态；旧触点 ID 隔离至全部离开。切集前在旧文件
  生命周期内恢复 `pause`/`speed`，新文件不会收到旧回调。

### 触控布局

- 基础缩放沿用 `scale=0` 自动缩放（较短边 / 1080、全屏 `scale_fullscreen`、
  显式非零 `scale` 的 DPI 规则），触控模式在基础倍率上乘 `touch_scale`（默认
  1.4），回到 mouse 重新按基础值计算；走真实
  `update_display_dimensions()` → 元素重新布局 → 重绘流程。
- 控件 `controls_size=32` 等保持 uosc 可配置顺序，不写死用户控件列表；小窗口
  uosc 自动折叠溢出按钮；缩略图在小窗/空间不够时先隐藏图片。

## 4. 调试日志与运行

调试默认关闭；开启后按相对时间记录模式变化、触点数与匿名 `T<n>` ID、捕获目标、
手势类型、取消原因、预览请求次数、主播放器 seek 次数与临时属性恢复，高频更新
按 100 ms 采样，不输出媒体路径、URL、令牌或完整配置。以下命令只对本次运行生效：

```powershell
.\mpv.exe --config-dir=.\portable_config `
  --script-opts=playkit_touch-debug=yes `
  --msg-level=uosc=info --log-file=touch-debug.log `
  "D:\Video\samples\sample-10min.mkv"
```

日志查看：

```powershell
Select-String -Path .\touch-debug.log -Pattern 'playkit_touch'
Select-String -Path .\touch-debug.log -Pattern 'seek commit|summary|mode mouse->touch'
```

常用日志证据（示例）：

```text
[uosc] [playkit_touch +1.234s] mode mouse->touch deferred=false
[uosc] [playkit_touch +1.345s] horizontal start valid=true reason=nil
[uosc] [playkit_touch +1.412s] seek commit target=645.000 t0=600.000 delta=45.000 count=1
[uosc] [playkit_touch +1.420s] summary mode=touch seeks=1 preview_requests=3 preview_updates=2 ... temp_restores=2 lua_errors=0
```

## 5. 自动化测试与构建

```powershell
python -m unittest discover -s tests -v
python -m compileall -q build tests

# 纯 Lua 回放（也可由测试自动调用 mpv）
$env:PLAYKIT_TEST_ROOT = (Get-Location).Path
$env:PLAYKIT_TOUCH_MODULE_DIR = (Join-Path (Get-Location).Path 'scripts/windows/touch')
.\.work\review-mpv-bcde6b93cc\mpv.exe --no-config --vo=null --no-audio `
  --force-window=no --load-scripts=no --idle=yes `
  --script=tests/lua/test_touch.lua --msg-level=all=info

# 隔离构建/打包/校验（示例版本按当前工作区规则替换）
python -m build.helper --platform windows-x64
python -m build.fetch --lock sources.lock.json --work .work --platform windows-x64
$out = Join-Path 'dist' ('touch-test-' + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $out 'stage/windows-x64'
python -m build.assemble --platform windows-x64 --version 2026.11 `
  --lock sources.lock.json --work .work --out $stage `
  --helper dist/updater/windows-x64/playkit-updater.exe `
  --repository 100pangci/mpv_PlayKit_TLS
python -m build.smoke --stage $stage --platform windows-x64
python -m build.verify --stage $stage --platform windows-x64 --version 2026.11
python -m build.package --stage $stage --platform windows-x64 --version 2026.11 --out-dir $out
python -m build.verify --asset (Join-Path $out 'mpv-PlayKit-2026.11-windows-x64.zip') `
  --platform windows-x64 --version 2026.11
Get-FileHash -Algorithm SHA256 (Join-Path $out 'mpv-PlayKit-2026.11-windows-x64.zip')
```

`build/smoke.py` 在 Windows 上还会在打包后的 `mpv.exe` 中加载真实 uosc 与触控
适配层，校验选项回读、运行时禁用/启用、无 Lua 报错，并运行带动画与真实可
seek 测试视频的窗口检查；`tests/lua/test_touch.lua` 只用假时钟与可记录命令的
假 mpv/uosc 驱动生产 Lua 模块（回放 A–L），不依赖 Python 重写算法。

Linux 组装测试会验证产物中没有 `lib/playkit_touch/`、`playkit_touch.conf`、
触控标记或监听代码，且原缩放补丁仍存在。

## 6. 联想拯救者掌机真机验收清单

准备：可跳转的本地短片（约 2 分钟、带音轨/字幕）、长片（≥ 30 分钟、多音轨多
字幕）、可生成/准备的网络直播或不可 seek 流（可选）、带黑边视频、竖屏/横屏
样本。以下每项失败时记录日志中的 `[playkit_touch ...]` 行与媒体类型。

### 6.1 先做的 5 分钟流程（按顺序）

1. **无鼠标启动，控制栏隐藏，第一笔直接横滑**：关闭/移开鼠标，启动包内 `mpv.exe`
   打开长片，等控制栏完全隐藏。从画面中央按住向右滑约四分之一屏宽，保持
   越过时间轴上沿区域，观察时间预览/缩略图，松手。
   - 预期：第一下就出现 `>> 00:xx:xx / 总时长 +xx:xx` 与缩略图；窗口不移动；
     松手后只跳一次到目标；播放恢复；控制栏仍隐藏或仅按手势逻辑显示。
   - 日志：`mode mouse->touch deferred=false`、`horizontal start valid=true`、
     仅一条 `seek commit target=... count=1`，无 `lua_errors`。
2. **从靠下、靠上和黑边分别向左滑**：从画面靠下（接近底部黑边/控制栏上方）、
   靠上、以及左右黑边内按住向左滑至少四分之一屏宽，松手。
   - 预期：都只认第一笔横滑；越过音量条/时间轴不中断；向左为负差值；每次
     主播放器 `seek` 计数只增加 1；窗口不动。
3. **横滑回起点取消**：播放中开始横滑，拖到明显预览后再拖回起点附近松手；
   暂停状态重复一次。
   - 预期：预览归零/取消，无 seek，临时暂停恢复；暂停开始的视频保持暂停。
4. **点亮控制栏后第一笔直接拖时间轴**：轻点画面中央，等控件出现（约 3 秒后
   自动隐藏前），从时间轴任意位置按住拖动再松手；再点一下画面让控件出现，
   直接点暂停/播放、字幕、音轨、播放列表和菜单按钮；打开菜单滚动列表后松手，
   以及点菜单外区域。
   - 预期：第一下拖时间轴立刻按绝对位置 seek，滑动超过 5 像素后仍显示时间和可用缩略图，松手恢复
     原暂停状态；按钮/菜单无延迟，不触发背后画面手势；列表滑动结束不误选；
     点菜单外只关闭菜单；触控控件尺寸约为鼠标模式 1.4 倍。
5. **锁定与鼠标恢复**：点画面左侧中间的锁按钮；轻触画面应只有
   “触控已锁定 · 长按解锁”提示；长按约 0.5 秒解锁；再让控件出现并锁定后，
   移动真实鼠标或原地右键/滚轮解除锁定。抬指等 10 秒确认仍是触控模式（控件
   应自动隐藏），然后移动鼠标超过几像素，确认恢复鼠标布局；用鼠标原地右键
   打开菜单、滚轮操作、双击全屏、Alt+拖动窗口，再用手指立即横滑一次。
   - 预期：锁定后轻触不 seek/不点控件；长按解锁；鼠标接管解锁并恢复原比例；
     右键/滚轮/双击全屏/Alt 拖动各执行一次；再次摸屏立即进入触控。

### 6.2 完整矩阵（实测状态先留空，真机逐项填写）

| # | 操作 | 预期 | 如何从日志判断 | 实测状态 |
| --- | --- | --- | --- | --- |
| A1 | 隐藏控制栏时从中央/上/下/黑边横滑 | 首次即预览，松手一次精确 seek，窗口不移动，无点击/拖窗 | `horizontal start valid=true`；`seek commit ... count=1`；无其它 `seek commit` | 待实机验收 |
| A2 | 横滑前滑/后滑/折返/回死区/滑出边缘/重复空快照 | 目标符合公式；回死区零提交；只提交一次 | 预览目标变化；取消时无 `seek commit`；`seek cancel` | 待实机验收 |
| A3 | 横滑期间越过音量条/时间轴 | 手势不中断、不转交控件 | 只有一条 `horizontal start`；无 `capture down` | 待实机验收 |
| B1 | 暂停视频横滑/取消；播放中横滑 | 暂停保持；播放中临时暂停并在提交后恢复 | `property pause -> true (horizontal)` 与结束后恢复；暂停视频无暂停写入 | 待实机验收 |
| B2 | 1.25× 播放长按 0.5 秒后松手；2.5× 播放长按 | 1.25×→2×→1.25×；2.5× 不变 | `temporary property write name=speed value=2` / `temporary ... value=1.25`；无多余恢复 | 待实机验收 |
| B3 | 画面单击/中央双击/左右双击/左右连续四击 | 单击延迟切换控件并 3 秒隐藏；中央双击暂停一次；左/右双击 ±10s，四击累计 30s 并显示总量 | 无重复 `cycle pause`；连续 3 条 `double tap seek seconds=-10`；最后 feedback 总量 | 待实机验收 |
| B4 | 左半屏/右半屏一屏竖滑上下 | 亮度/音量一屏约 100，限幅正确，静音标志不变，松手保留 | 仅对应 `brightness`/`volume` 写入；`mute` 未变 | 待实机验收 |
| B5 | 长按期间外部脚本/按键改速；横滑期间外部改暂停 | 结束时不被覆盖 | `summary` 中恢复计数与属性写日志无覆盖 | 待实机验收 |
| C1 | 双指捏合、共同移动，再抬一指移动后全抬 | 缩放/平移按比例且限幅，剩余一指不横滑/不点击 | 只有 `video-zoom`/`video-pan-x`/`video-pan-y` 写入；无 seek/cycle | 待实机验收 |
| C1a | 播放及暂停时分别双指单击，随后尝试双击 | 单击各切换一次播放状态，双击只复位画面 | 单击各一条 `two-finger tap -> cycle pause`，双击无播放切换 | 待实机验收 |
| C2 | 双指两轮短点（可先后落指/抬指） | 重置缩放/平移，不改旋转/字幕/滤镜/panscan | 三次属性写 0；无其它属性写入 | 待实机验收 |
| C3 | 长按/横滑/双指时加第二/第三指；控件按住时加第二指 | 第二指按规则取消/进双指/恢复倍速；拖动中加第三指取消本轮；控件保持捕获 | `gesture canceled reason=second-finger/three-fingers`；`control cancel` 不伪造点击 | 待实机验收 |
| C4 | 播放或暂停时双指同向右滑再左滑，松开一指 | 每步走一帧，触控面板显示方向、毫秒时间及进度条，停止后保持暂停，无画面缩放 | `frame gesture frame-step` 或 `frame-back-step` | 待实机验收 |
| C5 | 有字幕和 OSD 时先三指轻按，再四指分批落下后抬手 | 各一张，仅第二张含字幕，两张均无 OSD | `screenshot mode=video` 和 `screenshot mode=subtitles` | 待实机验收 |
| C6 | 点按、长按相机，滑出按钮，再锁定 | 分别截一张原画和带字幕图，滑出不截，锁定后隐藏 | 对应两次 `screenshot mode`，无额外播放操作 | 待实机验收 |
| D1 | 可见按钮与隐藏同位置分别轻触/横滑 | 可见按钮只点一次；隐藏时只触发画面手势 | `capture down surface=control` vs 无捕获；`seek commit` 或按钮日志二选一 | 待实机验收 |
| D2 | 时间轴第一笔直接拖；按住后滑离按钮；滑块拖出矩形；取消 | 时间轴首拖有效并恢复暂停；滑离按钮不点击；滑块持续捕获；取消清理 pressed/once | `capture down` surface；`control cancel` 后无残留 | 待实机验收 |
| D3 | 打开播放列表/字幕/音轨/多级菜单，滚动长列表、松手、点外部、退出全屏 | 点按项一次；滚动不误选；外部只关菜单；控件不穿透；退出全屏有效 | `menu opened/closed`；无视频 `seek commit`；菜单项动作一次 | 待实机验收 |
| D4 | 点画面左侧中间的锁按钮；滑离锁按钮；锁定后轻触/横滑/长按；鼠标接管 | 锁生效/滑离取消；锁定轻触只显示解锁提示；长按解锁不补点击；鼠标接管解锁 | `touch lock engaged`/`touch lock released`；锁定时无 seek/pause | 待实机验收 |
| E1 | 抬指等 10 秒；鼠标微抖 <6px；仅 hover 变化；抬指后 120ms 同位置回声；真实移动 | 前四者绝不切 mouse；真实移动恢复 mouse 且首个移动准确到达 | 无 `mode touch->mouse`；真实移动后出现一次 `mode touch->mouse` | 待实机验收 |
| E2 | 触控后真实左击/右击/滚轮/触控板/拖动；点击可见触控按钮 | 各执行一次原绑定，不吞首个事件，不误点缩放后的邻居；恢复后拖窗/双击全屏/右键/悬停缩略图正常 | `mouse takeover via ...`；`seek`/菜单命令一次；无重复事件 | 待实机验收 |
| E3 | 触控进行中移动鼠标；明确鼠标按键抢占 | 可疑位移被忽略；按键取消未提交手势并恢复暂停，只分发一次；旧触点全抬前不复起手 | `gesture canceled reason=mouse-takeover`；无 `seek commit`；旧触点忽略 | 待实机验收 |
| F1 | 失焦/最小化/OSD 尺寸/DPI/全屏/切集/关窗/脚本异常/嵌套取消 | 全部零提交、恢复临时属性、HUD/缩略图清空、无旧回调/残留定时器 | `cancel requested`、`cleanup`、`summary ... lua_errors=0`；切集前有速度/暂停恢复 | 待实机验收 |
| F2 | 禁用 `enabled=no` 重启、运行时 disable/enable、纯模式退回 | 原鼠标与系统触摸模拟路径正常，无触控监听/选项修改 | 无 `[playkit_touch` 附加日志；`playkit-touch-status-reply` `attached=false` | 待实机验收 |
| G1 | 缩略图关闭、短片、网络禁用、慢解码、同时间桶持续移动 >75ms、失败、休眠、旧帧晚到 | 时间/方向/进度文字持续可见；同桶移动缩略图不因 75ms 清理消失；旧帧不复现；随后鼠标悬停正常 | 无 thumb 时仍有文字 overlay；连续 `thumb` 间隔 <75ms；松手后仅一条 `clear` | 待实机验收 |
| G2 | 时长未知/直播/音频/图片/空闲 | 不产生无效 seek/暂停/亮度音量缩放/倍速；首次横滑轻提示一次；原交互可用 | `horizontal start valid=false`；无属性写入/`seek commit`；一次 `seek_unavailable` | 待实机验收 |
| H1 | 100%、125%、150%、200% 缩放；窗口/最大化/全屏/画中画/横竖屏/跨屏；掌机原生分辨率与小窗 | 控件、时间轴、锁按钮/菜单热区随缩放稳定，无漂移/重叠；小窗先隐藏缩略图保留文字；跨屏后基础缩放重算 | 切换前后基础倍率一致；无布局/锚点报错；触控倍率始终 1.4×基础值 | 待实机验收 |
| H2 | 鼠标/触控板回到桌面交互；键盘/手柄快捷键 | 鼠标拖窗、双击全屏、右键菜单、滚轮、Alt+定位/悬停缩略图恢复；键盘/手柄不改变 touch/mouse 模式 | 无 `mode` 切换日志；快捷键命令按原绑定执行 | 待实机验收 |
| H3 | 交替触摸/鼠标 20 轮并记录漏触/误切 | 每轮只切换一次，无漏触与误切，无重复绑定/定时器 | 每轮恰好一对 `mode mouse->touch` / `touch->mouse`；结束时 `summary` | 待实机验收 |

## 7. 回退步骤

1. **只关闭新触控（推荐）**：在
   `portable_config/user/patches/v2/script-opts/playkit_touch.conf.patch` 写
   `enabled=no`（或在 `portable_config/script-opts/playkit_touch.conf` 临时改
   `enabled=no`），重启 mpv。适配层不会安装钩子、不会改 `native-touch` /
   `input-touch-emulate-mouse`，uosc 继续走原有单指光标与系统触摸模拟鼠标路径。
2. **回到鼠标/系统输入**：在触控模式下移动真实鼠标、按鼠标键/滚轮即可立即
   切回，无需重启；`script-message-to uosc playkit-touch-disable` 可临时恢复
   原始输入选项并移除监听。
3. **纯模式隔离**：使用 `installer/modes/pure.cmd`（`--config=no`）完全不加载
   `portable_config/` 与触控模块。
4. **整包回退**：使用播放器菜单“更新 > 回滚到上一版本”，或手动用更新器
   `.previous` 目录换回；也可直接解压上一版便携 ZIP。回退前关闭正在播放的
   mpv；不要手动删除/覆盖 `.playkit/official` 等更新基线。
5. **移除用户配置**：如果曾创建触控用户 patch，删除
   `portable_config/user/patches/v2/script-opts/playkit_touch.conf.patch` 并重启
   即可回到官方默认；不要修改/删除 `.playkit/state.json` 以外的其他用户数据。

## 8. 实测状态说明

- 自动化：纯 Lua 回放（假时钟/假 mpv/uosc 驱动生产模块）、补丁/锚点/平台隔离
  测试、真实打包 mpv 加载 uosc 与触控适配层的无窗口冒烟和真实窗口/可 seek 视频
  检查由 `python -m unittest` 与 `python -m build.smoke` 执行。
- 系统触摸注入（若本机 Windows 支持）与物理联想拯救者掌机触屏均需单独执行并
  记录；鼠标模拟不能替代原生触摸证据。没有条件执行的项目必须在上表“实测状态”
  标为“未测试/待实机验收”，不要把无窗口结果写成窗口输入验证。
