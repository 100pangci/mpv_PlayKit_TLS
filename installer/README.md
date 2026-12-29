# mpv PlayKit 安装器

本目录包含可选安装脚本。播放器本身是便携的：解压后直接运行 `mpv.exe`
（Windows）或 `./mpv-playkit`（Linux）即可，不安装也能使用。

所有安装器代码均为本项目原创，按 GPL-3.0-or-later 分发。

## 模式启动器

`modes/` 提供纯净、测试、跑分三种启动方式，用于隔离配置问题或做基准测试：

- Windows：`modes\pure.cmd`、`modes\test.cmd`、`modes\benchmark.cmd`
- Linux：`modes/pure.sh`、`modes/test.sh`、`modes/benchmark.sh`

它们都以 `--config=no` 启动，跳过播放器配置，日志写在包根目录。
跑分模式单独读取界面语言偏好和内置词典，用于显示文件名旁的提示。
跑分模式提供 `bench_api_1/2/3` 与 `bench_render_1/2` profile，详见
[modes/README.md](modes/README.md)。

## Windows

双击 `windows\install.cmd` 打开图形界面。安装程序只写入当前用户
（`HKCU`），不需要管理员权限，也不会修改系统级 `HKLM` 或文件默认关联。

就地安装使用当前目录的语言偏好。复制升级和指定目录注册 umpv 时，系统入口使用
目标目录的偏好，词典取自本次启动的包。新目录、自动模式和无效偏好均按当前用户的
Windows 显示语言列表选择，默认英语。主词典和英语备份均不可用时，启动错误仍有
内置英文提示。切换界面语言后重新运行安装或相应注册脚本，
即可刷新资源管理器中已注册的显示名称。注册标识保持不变，可跨语言卸载。

**先把整个解压文件夹放到准备长期使用的位置，再运行安装脚本。** 图形界面
直接显示 `mpv.exe` 所在目录。安装和静默安装默认都在此目录就地注册，无需选择路径，
不会复制播放器、重写配置或清理播放记录。重复安装可刷新注册。移动文件夹前请先卸载
系统集成，移动后在新位置重新运行安装脚本。

图形界面可选项：

- 创建桌面快捷方式
- 创建开始菜单快捷方式（含“卸载 mpv PlayKit”）
- 添加“用 mpv PlayKit 播放”右键菜单（文件与文件夹）
- 在“打开方式”中注册常见音视频格式，但不更改现有默认播放器

如需让双击视频时使用 mpv PlayKit，请在安装完成后点 **设为默认播放器…**，
为所需的扩展名确认新的默认应用。如果只打开了默认应用列表，请在列表里选择
**mpv PlayKit**。也可以右键单个视频，选择 **打开方式 → 选择其他应用**。

安装任务在后台执行，窗口仍可移动。为避免留下未完成的安装，安装期间不能取消或
关闭窗口；若安装失败，窗口会显示错误并允许重试。

静默安装：

```bat
installer\windows\install.cmd -Silent
installer\windows\install.cmd -Silent -NoDesktopShortcut
installer\windows\install.cmd -Silent -NoContextMenu -NoFileAssociations
```

常用参数包括 `-Silent`、`-NoDesktopShortcut`、
`-NoStartMenuShortcut`、`-NoContextMenu`、`-NoFileAssociations`、`-Launch`。

卸载：开始菜单中的“卸载 mpv PlayKit”，或

```bat
installer\windows\uninstall.cmd
installer\windows\uninstall.cmd -Silent [-KeepUserData]
```

就地安装的卸载只移除快捷方式、当前用户的注册项和卸载入口，保留解压文件夹与
全部内容。旧安装缺少安装方式记录时同样保留文件。需要完全移除时，可在卸载后自行
确认文件夹中的个人数据并手动删除。更新播放器请使用播放器内更新功能。

### 兼容已有部署脚本

只有显式传入 `-Silent -InstallDir <其他目录>` 时才执行复制安装。请使用独立目录。
此模式下，卸载会删除该安装目录，`-KeepUserData` 只保留 `portable_config`。
若目标与当前解压目录相同，仍按就地安装处理。

以下复制和覆盖规则仅适用于复制安装。

- 安装时跳过源目录 `portable_config` 中的 `_cache`、`watch_later`、
  `saved-props.json`、`update-check-state.json`、`.playkit\update-status.json`
  和 `.playkit\updater.log`。覆盖安装时保留目标的播放状态，并清理旧的更新结果和日志。
- 全新安装和覆盖安装都只在 `portable_config\user` 中创建缺失的目录和随包说明文件。
  如果源目录是用过的便携包，它的个人补丁、脚本、历史、书签和截图不会复制到目标用户层。
- 覆盖安装前，如果目标已有 `playkit-version.json`，安装器会先调用旧安装目录中的
  `updater\playkit-updater.exe capture`，把用户对生成配置的直接
  编辑保存为 `portable_config\user\patches\auto\` 下的 patch；捕获失败会中止
  安装，不会静默覆盖配置。旧版本没有 helper 时，安装器会先把现有的
  `mpv.conf`、`input.conf`、`profiles.conf`、`platform.conf` 和
  `script-opts\*.conf` 备份到 `portable_config\user\backup\pre-update-<版本>\`，
  再覆盖安装。
- 复制完成后调用新包的 `repair`，以新官方配置重建 `.playkit\official` 与
  `.playkit\generated`，重新应用手动/自动 patch 和用户脚本、字体、script-opts。
  因此安装器覆盖安装与播放器内自动更新的结果一致。
- 升级时使用相同的静默复制参数即可覆盖程序文件；`portable_config\user` 与用户数据
  不会被删除。安装目录中额外的用户文件不会被删除。

### 当前用户注册项

- 注册内容对应原版 `mpv.com --register` / `umpv-install.bat` 的用户级部分：
  ProgID（默认动词 `play`）、`Applications\mpv.exe`、逐扩展名
  `OpenWithProgids`、`SupportedTypes`、`SystemFileAssociations\video/audio`
  的“打开方式”列表、App Paths（`mpv.exe` / `mpv.com`）、Default Programs
  的 Capabilities 与 `RegisteredApplications`、开始菜单快捷方式，以及
  “应用和功能”中的卸载项。
- 与原版安装脚本的**有意差异**：只写当前用户 `HKCU`，不需要管理员权限，
  不写 `HKLM`；不注册 `mpv://` URL 协议、DVD/蓝光/CD 自动播放处理程序，
  也不修改系统的 `LongPathsEnabled`。这些系统级改动容易影响其他播放器，
  需要时请自行用原版 `mpv.com --register` 注册。
- “打开方式”注册使用逐扩展名的 `OpenWithProgids`，不抢占系统默认程序；
  Windows 10/11 的默认关联由用户在系统设置中选择。Default Programs 项会
  让 mpv PlayKit 出现在“默认应用”列表中，便于手动选择。
- 与原版 `mpv.com --register` 共用同名的 `Applications\mpv.exe` 和
  `App Paths\mpv.exe`（可执行文件都叫 `mpv.exe`）：后安装者会覆盖先安装者
  的用户级注册，卸载会移除本安装写入的这些项。ProgID 使用独立的
  `mpv-playkit`，不会覆盖原版的 `io.mpv.*` ProgID。
- 文件关联的扩展名列表从 `portable_config\script-opts\uosc.conf` 的
  `video_types` / `audio_types` / `image_types` / `subtitle_types` 读取。
- `windows\umpv-register.ps1` / `umpv-unregister.ps1` 是独立的 umpv（单实例
  播放器）注册脚本，只写 `HKCU`。它们使用独立的 ProgID `mpv-playkit.umpv`，
  不会覆盖主安装器的 `mpv-playkit` 关联。

## umpv 单实例启动

包根的 `umpv.exe` 把文件交给同一个 mpv 窗口，适合设置成“打开方式”：

```bat
umpv.exe "D:\video\a.mkv" "D:\video\b.mkv"
installer\windows\umpv-register.cmd
```

注册脚本只写当前用户，扩展名范围读取 `portable_config\script-opts\uosc.conf`；
取消注册使用 `umpv-unregister.cmd`。端口、管道和 `replace/append` 行为由包根
`umpv.conf` 控制，详见 [docs/umpv.md](../docs/umpv.md)。卸载主安装器时也会
清理这些 umpv 专属注册项。

## Linux（预留接口）

Linux 安装器尚未实现。`linux\install.sh` 只定义了参数与默认值，运行时会说明
接口并退出，不会修改系统。当前请直接使用包根目录的 `./mpv-playkit`。

预留文件：

- `linux/install.sh`：参数骨架（`--prefix`、`--no-desktop`、`--uninstall`）
- `linux/mpv-playkit.desktop.in`：桌面菜单项模板（`@EXEC@`、`@ICON@` 占位符）
- `linux/mpv-playkit.svg`：图标

TODO（未来实现时）：

1. 将包复制到 `$XDG_DATA_HOME/mpv-playkit`（或 `--prefix` 指定目录）。
2. 由 `mpv-playkit.desktop.in` 生成
   `$XDG_DATA_HOME/applications/mpv-playkit.desktop`，替换 `@EXEC@`、`@ICON@`。
3. 安装图标到 `$XDG_DATA_HOME/icons/hicolor/scalable/apps/`。
4. `--uninstall` 删除上述文件，不触碰用户自己的 `portable_config` 修改。
