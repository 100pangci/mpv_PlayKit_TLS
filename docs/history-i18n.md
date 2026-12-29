# 播放历史与书签的语言适配

两平台都使用 [Eisa01/mpv-scripts 的锁定提交](https://github.com/Eisa01/mpv-scripts/tree/b9e63743a858766c9cc7a801d77313b0cecdb049/scripts)。
`SimpleHistory.lua` 为 1.1.7，`SimpleBookmark.lua` 为 1.3.1。
脚本保留 Eisa AlAwadhi 的版权声明和 BSD-2-Clause 文件头，原始许可证随包附在
`licenses/eisa01-mpv-scripts/LICENSE`。下载的第三方源码不纳入本仓库。

## 2026-12-29 构建记录

| 文件 | 上游 SHA-256 | 打补丁后的 SHA-256 |
| --- | --- | --- |
| `SimpleHistory.lua` | `1cbaf6dc3855ebb4b7f92a69c48ba6b704b19585eaa3ee180e84dfa66f2d0520` | `e7c581d0eec4e8010ba297d70ef51fb99e9cd66343e1210dc51955e1c787a1d8` |
| `SimpleBookmark.lua` | `5bfd416814b7a85e8c6dd5d461a28f93d29379acf3b47fb97f80e52a0e7157b8` | `09e39d46485128b3a718b1f4d03982a93da3b56aee6f73531186ac0c71064eef` |

`build.assemble.install_raw_component` 按清单核对来源、目标路径、下载文件和复制件。
随后 [patch_eisa.py](../build/patch_eisa.py) 先验证两份原件，检查约定的锚点出现次数，
在内存中生成候选结果，确认两份成品摘要后再写入。再次处理两份已校验的成品时跳过。
不完整的补丁、来源变化或结果漂移均会中止构建。包内 `manifest.json` 和
`playkit-version.json` 的 `components.eisa01-mpv-scripts.files` 记录上游
`sha256`、`size`、`source_url` 和成品 `shipped_sha256`、`shipped_size`。
`build.verify` 会再核对实际文件、来源和这两组摘要。

## 保留旧日志与设置

[history.lua](../config/common/playkit/history.lua) 在脚本读完选项后载入，
通过[共用语言接口](i18n.md) 读取 [history.json](../config/common/playkit/history.json)。
它替换预设标题和显示前缀，保留 ASS 描边、阴影、换行、时间格式与用户自定义标签。
列表的筛选与排序值只在生成标题时翻译。路径、标题、时间和绑定名称作为消息参数传入。

两份脚本沿用上游的时间、快捷键和条件前后缀计算。构建补丁将历史标题的 44 处、
书签条目与标题的 61 处替换改为按变量收集显示值。随后 `render` 只展开原模板中的
`%name%`、`%0_group%`、`%dt_%Y%` 等变量，也只在原模板中将 `%%` 解释为一个百分号。
因此文件名、路径、标题、分组和搜索词中的 `%group%`、`%1`、`%%` 都会原样显示。
显示媒体文本时会转义 ASS 的花括号和反斜杠，模板里的样式和换行继续生效。

上游书签日志以 `group=1` 记录第一个分组、以 `slot=1` 记录第一个快捷键。
`groups_list_and_keybind` 的第一个名字 `收藏` 仍供搜索和 `/:group%收藏%`
筛选使用。在 `B` 打开的列表中，`Ctrl+Alt+1` 将当前条目加入该组。左右方向键
切换到 `groups` 可查看已分组条目，`K` 查看分配了快捷键的条目。显示时才翻译分组名。
因此切换语言无需重写 `user/data/mpvBookmark.log` 或 `user/data/mpvHistory.log`。

## 维护与验证

1. 保持 `update.mode: pinned`，按[上游更新流程](upstreams.md) 人工审核新提交。
   检查脚本版权、许可证、分组存储、
   过滤规则、列表变量及所有 `mp.osd_message` 调用。保留原始来源校验和锚点计数。
2. 同步 `COMMIT`、`ORIGINAL`、`ORIGINAL_SIZE`、经审核的 `LICENSE_SHA256` 和补丁。
   用 `build.resolve --only eisa01-mpv-scripts` 生成锁定记录后运行 `build.fetch`。
   在临时目录调用 `_adapt`，检查新生成的差异，
   将实际审核通过的成品摘要写回 `PATCHED` 与本页。保留上游换行格式。
3. 运行 `python -m unittest discover -s tests -p test_player_languages.py -v`。
   如本地已存在上游缓存，还会测试真实来源的重复打补丁与元数据验证。
   组装至 `dist/stage/<平台>` 后再执行一次，使用随包 mpv 在临时目录重启切换四种语言，
   检查默认和自定义模板、日期、截断、分组前后缀及搜索内容，并逐字节比对同一对旧日志。
4. 在两平台组装后运行 `build.smoke`。`tests/lua/smoke_eisa.lua` 从含有
   `group=1`、`slot=1` 和百分号文件名的真实格式记录生成 ASS，核对四语标签、
   分组筛选、隐私提示和日志原始字节。`tests/lua/smoke_history.lua` 另用
   实际媒体及隔离日志，依次通过 `Ctrl+Shift+I`、`Ctrl+Alt+I` 和菜单同名脚本
   绑定检查历史记录的移除、恢复与再次移除，核对 `privacy_on`、`privacy_off`
   的[四语提示](../README.md#播放历史与书签)。隐私模式下通过真实按键添加和分组书签，
   关闭再打开检查筛选，核对纯浏览期间的日志字节和 mpv 断点文件。
