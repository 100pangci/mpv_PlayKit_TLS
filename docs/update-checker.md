# 播放器内更新检测器

`updater/update-check.lua` 检测 GitHub 上是否存在更新的 mpv PlayKit Release，
通过 OSD 和 uosc 菜单提示用户，并在用户确认后启动随包的 Rust 更新器
（安装目录根部的 `updater/playkit-updater`）。Lua 脚本本身不下载、不解压、
不覆盖播放器文件；实际替换由 helper 完成。helper 的事务、校验链和回滚见
[自动更新文档](updater.md)。

构建时安装为：

```text
portable_config/scripts/update-check.lua
portable_config/script-opts/update-check.conf
updater/playkit-updater[.exe]          （与 mpv.exe 同级）
```

mpv 自动加载 `portable_config/scripts/` 下的脚本；不要为它添加显式 `script=`
配置，否则会重复加载并可能导致 uosc 的相对 `require()` 失败。

## 配置

`config/common/script-opts/update-check.conf`：

```ini
enabled=yes
repository=100pangci/mpv_PlayKit_TLS
check_interval_hours=24
timeout_seconds=12
snooze_hours=24
install_enabled=yes
auto_repair=yes
auto_repair_relaunch=auto
unmanaged=capture
relaunch=auto
wait_timeout=600
```

| 键 | 默认 | 说明 |
| --- | --- | --- |
| `enabled` | `yes` | `no`/`false`/`0` 时脚本在读取配置后立即返回 |
| `repository` | `100pangci/mpv_PlayKit_TLS` | 必须是 `owner/name` |
| `check_interval_hours` | `24` | 两次自动检查的最小间隔 |
| `timeout_seconds` | `12` | curl/wget 超时 |
| `snooze_hours` | `24` | “稍后提醒”的默认时长 |
| `install_enabled` | `yes` | `no` 时关闭播放器内安装。检查、配置 patch 操作和回滚仍可用 |
| `auto_repair` | `yes` | 启动时检测用户层变化并重新应用 patch；`no` 关闭 |
| `auto_repair_relaunch` | `auto` | 自动修复改变配置后重启：`auto`（仅在未加载媒体时）、`yes` 或 `no` |
| `unmanaged` | `capture` | 直接编辑生成配置时的处理：`capture`、`discard` 或 `abort` |
| `relaunch` | `auto` | 更新后重启：`auto`、`yes` 或 `no` |
| `wait_timeout` | `600` | 等待 mpv 退出的最长秒数（1–3600） |

`relaunch=auto` 会在从播放器内发起安装或回滚后重启播放器。`yes` 强制重启，
`no` 则让播放器保持关闭。`wait_timeout` 限制 helper 等待进程退出的最长时间。

## 联网门禁

脚本按以下顺序执行：

1. `mp.options.read_options()` 读取本地配置。
2. 若 `enabled` 为 `no`/`false`/`0`，打印
   `update-check is disabled by configuration; no network request will be made`
   并 `return`。
3. 只有通过门禁后才展开路径、读取 `playkit-version.json` 与
   `update-check-state.json`。
4. 若状态文件中 `disabled=true`，不注册启动定时器，自动检查不会发生；脚本仍
   保持加载，菜单中的“恢复更新检查”可用。`run_check()` 自身也会在
   `state.disabled` 为真时立即返回。
5. 若 `playkit-version.json` 缺失或版本号不是发布版本，同样只跳过自动检查。
   自动修复不受此限制：`ci`、`0.0.0-dev` 等开发版仍会在启动时执行
   `repair-auto`。
6. 只有以上条件都满足，才在启动 4 秒后或用户手动触发时调用 curl/wget。

因此 `enabled=no` 时检测器不会读取语言资源、版本或状态文件，也不会创建状态文件、
启动更新器或发起网络请求。`install_enabled=no` 在执行“下载并安装更新”时检查，
关闭时该菜单项只显示提示。`build/verify.py` 会静态检查
门禁字符串出现在 `name = "subprocess"` 之前。

检查本身不强制后台安装：只有自动检查和用户层自动修复是定时的，安装、捕获和
回滚都必须由用户在菜单中选择。

## 启动时自动修复用户层

`auto_repair=yes` 时，脚本在启动 6 秒后调用：

```text
updater/playkit-updater repair-auto --root <安装目录> --quiet
```

`repair-auto` 是 `repair --if-needed` 的内部别名；旧 helper 不认识这个命令，
会返回 usage 错误（退出码 64），脚本据此静默跳过，避免反复全量 repair。
helper 比较 patch、用户脚本、字体和 script-opts 的指纹与 `state.json`；
没有变化时退出码为 3，不重写配置。有变化时重新应用 patch，并通过退出码
0（配置或用户资源变化）或 4（没有变化）报告结果。退出码 0 且启动时没有加载媒体时，
`auto_repair_relaunch=auto` 会先显示重启提示，再检查一次媒体和播放列表。
如果此时已打开文件或加入播放队列，播放器会继续运行，只提示手动重启。
仍然空闲时，mpv 会以分离模式启动 `relaunch`，进程创建成功后正常退出。
helper 等待当前 mpv 退出后再启动一次，让新配置生效。`auto_repair=no`、`state.disabled=true`
都会关闭这条路径；`enabled=no` 在脚本开头直接返回，不会启动 helper。

## 状态文件

`portable_config/update-check-state.json` 由脚本在需要时写入：

```json
{
  "schema": 1,
  "last_check": 0,
  "latest_version": "",
  "latest_tag": "",
  "latest_url": "",
  "snoozed_until": 0,
  "dismissed_version": "",
  "disabled": false,
  "last_repaired_version": ""
}
```

- 写入采用临时文件 + 替换；先尝试原子重命名，Windows 上目标已存在时再删除
  目标并重试。
- 删除该文件会清除“已关闭/已推迟”状态；菜单中的“恢复更新检查”也会重置
  `disabled`、清除推迟并立即检查一次（即使当前会话处于关闭状态）。
- `latest_tag` 是 Release 的 tag，安装时传给 helper；不在客户端拼接下载 URL。

## 用户操作

`input.conf` 中的绑定（uosc 菜单项；直接按键仍为 `Ctrl+u` 检查）：

| 操作 | 绑定 |
| --- | --- |
| 立即检查 | `Ctrl+u` |
| 下载并安装更新 | uosc 菜单“更新 > 下载并安装更新” |
| 保存当前配置修改 | uosc 菜单“更新 > 保存当前配置修改” |
| 立即重新应用配置 patch | uosc 菜单“更新 > 立即重新应用配置 patch” |
| 回滚到上一版本 | uosc 菜单“更新 > 回滚到上一版本” |
| 打开 Release 页面 | uosc 菜单“更新 > 打开 Release 页面” |
| 稍后提醒 | uosc 菜单“更新 > 稍后提醒” |
| 关闭更新检查 | uosc 菜单“更新 > 关闭更新检查” |
| 恢复更新检查 | uosc 菜单“更新 > 恢复更新检查” |

安装前会再次检查：helper 存在、当前版本可解析、已知的新版本比当前版本严格
更新、tag 合法。任一条件不满足只显示 OSD，不启动子进程。

打开链接时 Windows 使用 `explorer.exe`，Linux 使用 `xdg-open`。只接受
`https://github.com/` 开头的 URL。尚未成功检测到新版本时，“打开 Release 页面”
会回退到 `https://github.com/<repository>/releases/latest`。

## 安装、进度与失败

选择安装或回滚后，Lua 轮询 `update-status.json`，用 `request_id` 识别本次操作。
安装会先下载、校验安装包并准备用户配置，回滚会先检查上一版本的备份。
只有收到标识匹配的 `waiting` 状态，Lua 才会写入本次退出确认并正常退出 mpv；写入失败则保持播放器打开。
连续 180 秒没有本次状态更新时，菜单允许重试，不退出播放器。当前 helper
没有收到匹配的退出确认时，即使播放器随后被手动关闭，也不会交换目录。
旧 helper 缺少标识时，仍可查看进度，需要手动退出。正常退出后，helper
迁移最新的播放状态，再替换安装目录。
操作成功后按 `relaunch` 设置决定是否重启。`installed`、`rolled-back`、
`repaired`、`captured` 为终态并停止轮询。

界面用 `portable_config/playkit/update.json` 中的提示。Rust 编译时内嵌
`config/common/playkit/helper.json`，确保脱离播放器运行和替换目录期间仍能输出
完整的 `message`。状态文件还可包含稳定的 `message_id` 与字符串数组
`message_args`。例如 `status.installed` 传入一个版本号，Lua 用当前会话的
界面语言重新显示该句，临时指定语言也有效。新增消息须同时维护四语词条，
Rust 与 Lua 共用的词条只使用 `%s` 和 `%%`。

对没有消息标识的旧 helper，显示层适配已知的旧文案，无法识别时保留原文。
消息标识、译文和诊断信息均不参与成功、失败或退出决策。

失败时 OSD 只显示简短原因，并提示：

```text
详情见 portable_config/.playkit/updater.log
```

完整错误、校验失败的字段和路径只写入日志与状态文件的 `detail`，不会把 Rust
错误直接弹给用户。helper 无法启动时同样只给出一行提示和日志位置。

`state` 的取值包括 `starting`、`downloading`、`verifying`、`ready`、`waiting`、
`staging`、`installing`、`installed`、`capturing`、`captured`、`repairing`、
`up-to-date`、`repaired`、`rolling-back`、`rolled-back`、`blocked`、`failed`。

## 仓库可见性

GitHub 的 Release API 对匿名请求只返回公开仓库的数据。本仓库公开时，检测器可
直接读取最新 Release。若以后改为私有仓库，匿名检测会得到 404，脚本只在日志中
记录 `update-check: no working HTTP client (curl or wget) or request failed`，
不会弹出错误提示，也不影响播放；每 24 小时会按间隔重试。菜单中的“打开 Release
页面”仍会打开 `releases/latest`，由浏览器使用用户自己的登录状态访问。脚本不会
内置任何访问令牌，避免把凭据分发到每个安装包。

## 手动验证

1. 完全关闭联网检查：

   ```sh
   mpv --config-dir=portable_config \
       --script-opts-append=update-check-enabled=no \
       --msg-level=all=info
   ```

   应看到 `update-check is disabled by configuration; no network request will be
   made`，并且没有 curl/wget 子进程，也没有 updater helper 进程。

2. 启用检查（会访问 GitHub API）：

   ```sh
   mpv --config-dir=portable_config --msg-level=all=info
   ```

   首次启动 4 秒后检查一次。若本地版本是 `0.0.0-dev` 或没有
   `playkit-version.json`，脚本会跳过比较。

3. 模拟新版本：把 `portable_config/playkit-version.json` 的
   `playkit_version` 改成旧版本（如 `2026.01`），启动后应出现 OSD 提示。
   选择“下载并安装更新”后观察 `update-status.json` 和 `updater.log`。

4. 只关闭安装：

   ```sh
   mpv --config-dir=portable_config \
       --script-opts-append=update-check-install_enabled=no
   ```

   安装菜单项只显示“已关闭”提示。检查、配置 patch 操作和回滚仍可用。

## 安全边界

- `enabled=no` 时完全不联网、不启动子进程。
- 不执行下载到的任何内容；检测阶段只解析 GitHub Release JSON。
- 安装只把结构化参数（安装目录、仓库、tag、PID）传给 helper，不拼接 shell。
- 不把 Release 页面 URL 之外的地址传给浏览器。
- 输出长度限制为 256 KiB，避免异常响应占用内存。
- 检测失败只记录警告，不影响播放；安装失败不影响当前安装。
