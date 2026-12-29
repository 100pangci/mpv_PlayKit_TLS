# 播放历史与书签的语言适配

两平台都使用 [Eisa01/mpv-scripts 的锁定提交](https://github.com/Eisa01/mpv-scripts/tree/b9e63743a858766c9cc7a801d77313b0cecdb049/scripts)。
`SimpleHistory.lua` 为 1.1.7，`SimpleBookmark.lua` 为 1.3.1。
脚本保留 Eisa AlAwadhi 的版权声明和 BSD-2-Clause 文件头，原始许可证随包附在
`licenses/eisa01-mpv-scripts/LICENSE`。下载的第三方源码不纳入本仓库。

## 2026-12-29 构建记录

| 文件 | 上游 SHA-256 | 打补丁后的 SHA-256 |
| --- | --- | --- |
| `SimpleHistory.lua` | `1cbaf6dc3855ebb4b7f92a69c48ba6b704b19585eaa3ee180e84dfa66f2d0520` | `d89922eae32faf2ba092c5bd83e3bd9c5ecfe3bd5a524a197df84c78e68c6618` |
| `SimpleBookmark.lua` | `5bfd416814b7a85e8c6dd5d461a28f93d29379acf3b47fb97f80e52a0e7157b8` | `1dfde4a6cef910689ebcac910da5a7ec041ddf11984be9dca8d240e00756c3d1` |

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

上游书签日志以 `group=1` 记录第一个分组、以 `slot=1` 记录第一个快捷键。
`groups_list_and_keybind` 的第一个名字 `收藏` 仍供搜索和 `/:group%收藏%`
筛选使用，`Ctrl+Alt+1` 不变。显示时才把该项映射为对应语言的名称。
因此切换语言无需重写 `user/data/mpvBookmark.log` 或 `user/data/mpvHistory.log`。

## 维护与验证

1. 按[上游更新流程](upstreams.md) 刷新锁定文件。检查脚本版权、分组存储、
   过滤规则、列表变量及所有 `mp.osd_message` 调用。保留原始来源校验和锚点计数。
2. 复核新来源后同步 `COMMIT`、`ORIGINAL` 和补丁。检查新生成的差异，
   将实际审核通过的成品摘要写回 `PATCHED` 与本页。保留上游换行格式。
3. 运行 `python -m unittest discover -s tests -p test_player_languages.py -v`。
   如本地已存在上游缓存，还会测试真实来源的重复打补丁与元数据验证。
4. 在两平台组装后运行 `build.smoke`。`tests/lua/smoke_eisa.lua` 从含有
   `group=1`、`slot=1` 和百分号文件名的真实格式记录生成 ASS，核对四语标签、
   分组筛选、隐私提示和日志原始字节。`tests/lua/smoke_history.lua` 另用
   实际媒体及隔离日志，依次通过 `Ctrl+Shift+I`、`Ctrl+Alt+I` 和菜单同名脚本
   绑定检查历史记录的移除、恢复与再次移除。
