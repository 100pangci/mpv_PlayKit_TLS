# mpv PlayKit TLS

<a name="project-top"></a>

[简体中文](README.md) · **繁體中文** · [English](README.en.md) · [日本語](README.ja.md)

<p align="center"><img src=".github/readme-banner.svg" width="100%" alt="Windows 與 Linux 影音播放器 — 隨身電影院"></p>

<p align="center"><a href="#guide-1">來源聲明</a> &nbsp; · &nbsp; <a href="#guide-2">下載與使用</a> &nbsp; · &nbsp; <a href="#guide-3">播放增強功能</a> &nbsp; · &nbsp; <a href="#guide-4">更新策略</a></p>

mpv PlayKit TLS 是適用於 Windows x64 與 Linux x64 的可攜式 mpv 發行版。
本儲存庫只收錄設定檔、原創 Lua 程式碼、各平台的相容性調整、建置指令碼與上游來源定義。
mpv、yt-dlp、uosc、字型等第三方檔案會在建置時從上游下載並驗證，不會長期存放在儲存庫。

除了 VapourSynth 與 AI 濾鏡，本專案的目標是提供與基準版本 `mpv-lazy-20260510.exe`
一致的使用體驗，包括 uosc 介面與選單、完整的快速鍵、時間軸縮圖、屬性儲存、統計資訊與主控台、
設定組合（profiles）、截圖、透過 yt-dlp 線上播放，以及在播放器內檢查更新。
舊版 PlayKit 的 Lua 指令碼均已改用本專案原創或上游官方的實作，未複製來源不明的程式碼。

發行版包含下列元件與功能。

- mpv（Windows 採用 shinchiro 建置的版本，Linux 採用 pkgforge-dev AppImage）
- yt-dlp
- uosc 與 LXGW WenKai Mono Lite 字型。兩個平台都套用自動縮放與[介面語言修補檔](docs/i18n.md)，
  Windows 另有觸控模組與觸控修補檔
- 播放器設定、設定組合、按鍵選單與本專案原創的本機指令碼
- Windows 原生觸控。在掌上型遊戲機或觸控螢幕上，第一次單指橫向滑動就能預覽播放位置。
  支援觸控操作播放控制項與選單、點兩下、長按暫時加速、雙指縮放與平移，以及觸控鎖。
  使用滑鼠或觸控板時，會自動恢復桌面操作方式。Linux 版本不含觸控功能，詳見 [docs/windows-touch.md](docs/windows-touch.md)
- 建置時直接從原始上游下載並驗證的 GLSL 著色器，包括 Anime4K v4/GAN、ACNet/ARNet、
  ArtCNN、CuNNy、AiUpscale、NNEDI3/RAVU、CfL、JointBilateral、PixelClipper、
  AN3223 nlmeans/guided/hdeband、Adaptive sharpen、FSRCNNX。
  程式碼與模型或資料的授權條款分別記錄，各檔案的資訊請參閱 `docs/shader-license-audit.md`
- 以 Rust 撰寫的 `umpv` 單一執行個體啟動器，可將多個檔案交給同一個 mpv 視窗播放，Windows 與 Linux 共用原始碼
- 播放記錄與書籤。建置時採用固定上游提交版本的 SimpleHistory 和 SimpleBookmark，資料存放在使用者目錄，更新或還原版本後仍會保留
- 截圖增強功能，包括本專案原創的截圖模式、區域裁切、連拍與圖片拼接
- 子母畫面，可將視窗縮小並移至螢幕角落，結束後完整還原視窗狀態
- 動態裁切。建置時採用 [Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts)
  指定提交版本的 `dynamic-crop.lua`（MIT），預設為視需要啟用
- 純淨、測試與效能測試模式啟動器（`installer/modes/`），可用來排查設定問題及進行效能評測
- 播放器內自動更新。Rust 更新程式負責下載、驗證、套用修補檔與交易式替換
- 使用者設定修補檔（`portable_config/user/`），更新時會自動重新套用
- GitHub Actions 每月自動檢查、建置與發行

本專案不含 VapourSynth、CUDA、TensorRT、DirectML 或內容不透明的模型檔案，
也不收錄授權條款禁止再散布的著色器。Ani4Kv2/AniSD 的模型採用 CC BY-NC 4.0，
AnimeJaNai 採用 CC BY-NC-SA 4.0，k7/QCOM/ESPCN/LUT/Shadertoy 等項目的來源或授權不明。
這些檔案都不會納入儲存庫或建置成品。隨附的 AI 著色器將權重嵌入 GLSL/.hook 中，
模型來源與授權條款另行記錄。

<a name="guide-1"></a>

## 來源聲明

本專案源自 [hooke007/mpv_PlayKit](https://github.com/hooke007/mpv_PlayKit)，以其
`mpv-lazy-20260510` 版本為基準重新建置。感謝原作者 hooke007 的投入與開源分享。

本專案僅參考原版的功能與設定結構，未將舊版 PlayKit 的 Lua 指令碼複製到儲存庫。
採用的功能均由本專案自行實作，或改用官方上游的實作。各項細節請參閱
`docs/lua-disposition.md` 與 `LICENSE_PROVENANCE.md`。

播放記錄與書籤直接採用 [Eisa01/mpv-scripts](https://github.com/Eisa01/mpv-scripts)
的 SimpleHistory 和 SimpleBookmark，著作權歸 Eisa AlAwadhi 所有，採用 BSD-2-Clause 授權。
完整授權條款隨附於 `licenses/eisa01-mpv-scripts/LICENSE`。建置時會先驗證原始檔案，
再套用[清單與提示訊息翻譯修補檔](docs/history-i18n.md)，保留原有的記錄檔格式與群組。

動態裁切直接採用 [Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts) 的
`dynamic-crop.lua`（MIT）。這是 dyphire/mpv-config 中同名指令碼的原始上游。
建置時會下載指定提交版本的檔案並驗證 SHA-256。完整授權條款隨附於
`licenses/ashyni-dynamic-crop/LICENSE`。截圖增強功能與子母畫面均由本專案自行實作。

功能規劃也參考了 [dyphire/mpv-config](https://github.com/dyphire/mpv-config) 等社群提供的設定，
其中已確認動態裁切的原始上游為 Ashyni/mpv-scripts。感謝這些專案及其作者的開源分享。

<a name="guide-2"></a>

## 下載與使用

發行頁面：<https://github.com/100pangci/mpv_PlayKit_TLS/releases>

- Windows：解壓縮 `mpv-PlayKit-<version>-windows-x64.zip`，按兩下 `mpv.exe` 即可播放。
  如需安裝，請先將解壓縮後的資料夾移到日後要使用的位置，再按兩下 `installer\windows\install.cmd`。
  安裝程式會直接使用目前資料夾內的播放器，並可為目前使用者建立開始功能表與桌面捷徑、
  新增右鍵選單及註冊「開啟檔案」選項。無須系統管理員權限，詳見 [installer/README.md](installer/README.md)。
  若要以單一執行個體啟動，請將媒體檔案交給套件根目錄的 `umpv.exe`，或執行
  `installer\windows\umpv-register.cmd`，將 `umpv.exe` 加入「開啟檔案」選項。
  詳見 [docs/umpv.md](docs/umpv.md)。
- Linux：解壓縮 `mpv-PlayKit-<version>-linux-x64.tar.gz`，在終端機執行下列指令。

  ```sh
  ./mpv-PlayKit-<version>-linux-x64/mpv-playkit
  ```

  Linux 已預留安裝程式介面（`installer/linux/`），目前尚未實作。

完整設定存放於 `portable_config/`。第三方元件的授權條款原文隨附於 `licenses/`，
`licenses/INDEX.json` 記錄每個檔案的來源與 SHA-256。

### 介面語言 / Language

兩個平台的可攜版都支援简体中文、繁體中文、English 和日本語。
預設每次啟動都會跟隨目前使用者的顯示語言，找不到相符的語言時使用英文。
按滑鼠右鍵或以觸控開啟選單，選取 **工具 → 介面語言 / Language**。
按 `Ctrl+滑鼠右鍵` 開啟的原生選單也有相同的選項。勾選記號表示目前工作階段使用的設定，
Auto 旁會顯示偵測結果。選好語言後，請在方便時重新啟動播放器。
切換語言不會中斷播放，也不會變更音軌、字幕或線上字幕搜尋偏好。

播放器優先採用本次啟動參數，其次是已儲存的選擇，再來是系統語言，最後使用英文。
例如，`--script-opts-append=playkit-language=ja` 會讓播放器僅在這次啟動時使用日文。
可用值為 `auto`、`zh-Hans`、`zh-Hant`、`en`、`ja`。指定 `auto` 可暫時忽略已儲存的選擇。
若要恢復自動偵測，請選取「跟隨系統 / Auto」或刪除 `portable_config/user/data/language.txt` 後重新啟動。

**English quick start** — Right-click → **Tools → Language**. Look for **Language** even
in another locale. Choose **English** or **Auto**, then restart mpv. To start in English
once, run `mpv.exe --script-opts-append=playkit-language=en` (Linux uses `./mpv-playkit`).
Auto checks the current user's display language on every launch and falls back to English.

<a name="guide-3"></a>

## 播放增強功能

### Windows 原生觸控

Windows x64 版預設啟用原生觸控。Linux 版不含觸控模組、事件接聽程式或相關設定。
模組位於 `portable_config/scripts/uosc/lib/playkit_touch/`，會在 uosc 的 Lua 環境中
依照實際控制項的範圍處理同一筆觸控事件。

- 控制列隱藏時，從畫面中央、上方、下方或黑邊開始滑動，第一次滑動就能預覽並精確跳轉。
  輕點畫面可叫出適合手指操作的 uosc 控制項，直接拖曳時間軸、點選按鈕或瀏覽選單。
  約 3 秒未操作時，控制項會自動隱藏。拖曳底部時間軸時仍可預覽可用的縮圖。
- 在畫面左側或右側三分之一的區域點兩下，可分別倒轉或快轉 10 秒。
  連點三下或四下則累計 20 或 30 秒。在畫面中央點兩下可暫停，單指長按可暫時以 2 倍速播放。
  在左半部上下滑動可調整亮度，右半部則調整音量。
- 支援雙指捏合縮放與平移。雙指輕點一下可暫停或繼續播放，雙指點兩下可重設。也可使用觸控鎖。
- 雙指同時向右滑可逐格前進，向左滑可逐格後退。觸控進度面板會顯示方向與精確到毫秒的時間，
  放開手指後仍維持暫停。
- 三指同時輕點可擷取不含字幕的原始影像，四指同時輕點則會保留目前的字幕。
  兩種截圖都不含播放器控制項與螢幕顯示資訊（OSD）。Windows 11 可能會優先處理系統的三指與四指手勢。
  輕點畫面叫出控制項後，**點一下左側鎖頭上方的相機可擷取原始影像，長按相機可擷取含字幕的畫面**，
  無須修改系統設定。

移動滑鼠、操作觸控板、按下滑鼠按鈕或捲動滾輪，會自動恢復原本的滑鼠介面配置與按鍵綁定。
原有的 `osc=no`、`MBTN_LEFT ignore`、按兩下切換全螢幕、右鍵選單、Alt 搭配滑鼠定位或拖曳視窗、
游標停留時顯示縮圖，以及鍵盤與遊戲控制器的操作方式維持不變。

設定檔位於 `portable_config/script-opts/playkit_touch.conf`。總開關為 `enabled=yes/no`，
修改後請重新啟動，設為 `enabled=no` 即可恢復原本的輸入方式。個人偏好可寫入
`portable_config/user/patches/v2/script-opts/playkit_touch.conf.patch`。偵錯模式
`debug=yes` 僅在本次執行期間生效，不會記錄媒體路徑或網址。完整設定、偵錯指令、測試方式，
以及 Lenovo Legion Go 掌上型遊戲機的實機驗收與還原清單，請參閱 [docs/windows-touch.md](docs/windows-touch.md)。

### 播放記錄與書籤

播放記錄與書籤採用上游 [Eisa01/mpv-scripts](https://github.com/Eisa01/mpv-scripts)
的 `SimpleHistory` 與 `SimpleBookmark`（BSD-2-Clause）。建置時會依 `sources.lock.json` 中指定的
提交版本下載兩個指令碼，並驗證 SHA-256。PlayKit 提供自訂選項與[介面翻譯修補檔](docs/history-i18n.md)，
這兩個指令碼須經人工審查才會升級。資料寫入 `portable_config/user/data/`，
自動更新與還原版本都會保留這些資料。

| 按鍵 | 功能 |
| --- | --- |
| `Ctrl+Alt+H` | 開啟播放記錄清單 |
| `Ctrl+Alt+R` | 從播放記錄接續上次的進度 |
| `Alt+R` | 開啟上次播放的檔案 |
| `Ctrl+Shift+I` 或 `Ctrl+Alt+I` | 切換播放記錄隱私模式，開啟期間暫停寫入播放記錄 |
| `Ctrl+B` | 將目前位置加入書籤 |
| `Alt+B` | 將檔案加入書籤，不記錄時間點 |
| `B` | 開啟書籤清單 |
| `K` | 開啟已指派快速鍵的書籤清單 |
| `Ctrl+Alt+1` | 在書籤清單中將目前選取的項目加入「我的最愛」 |

按 `B` 開啟書籤清單，使用上下方向鍵選取項目，再按 `Ctrl+Alt+1`。加入後，項目旁會顯示群組名稱。
若要查看，可按左右方向鍵切換至「已加入群組」篩選條件。沒有符合項目的篩選條件會自動略過。
預設只有「我的最愛」一個群組。`K` 仍只會列出已指派快速鍵的書籤，`Ctrl+1` 至 `Ctrl+9` 仍用來控制著色器。

若快速鍵已被其他程式占用，可在 uosc 選單選取「導覽 → 切換播放記錄隱私模式」，
或在原生選單選取「記錄與書籤 → 切換播放記錄隱私模式」。
開啟時會移除目前自動建立的播放記錄，關閉時會還原該筆記錄。手動新增的書籤與 mpv 的續播進度會分開儲存。

| 介面 | 開啟提示 | 關閉提示 |
| --- | --- | --- |
| 简体中文 | 已开启历史隐私模式 | 已关闭历史隐私模式 |
| 繁體中文 | 已開啟播放記錄隱私模式 | 已關閉播放記錄隱私模式 |
| English | History privacy mode on | History privacy mode off |
| 日本語 | 履歴のプライバシーモードをオンにしました | 履歴のプライバシーモードをオフにしました |

移轉或備份前請先結束播放器，再複製 `portable_config/user/data/` 內的 `mpvHistory.log`（播放記錄）
與 `mpvBookmark.log`（書籤）。排查按鍵衝突時，`Ctrl+Shift+I` 的綁定請參閱
[input.conf](config/common/input.conf)，`Ctrl+Alt+I` 則請參閱 [SimpleHistory.conf](config/common/script-opts/SimpleHistory.conf)。

播放記錄的自動續播功能已關閉（`resume_option=none`），預設仍由 mpv 的 `watch_later`
還原進度，以免重複還原。如需從播放記錄續播，請使用上表的手動指令。
載入書籤也不會寫入 watch-later（`preserve_video_settings=no`），因此不會與 `watch_later` 或
`save_global_props` 儲存的進度或屬性互相覆寫。播放記錄清單支援搜尋、刪除項目與跳轉。
路徑失效的項目仍會保留在記錄檔中，開啟時 mpv 會顯示錯誤，您可以在清單中刪除這些項目。
上游指令碼沒有 `enabled` 選項。若要完全停用，請刪除或重新命名
`portable_config/scripts/SimpleHistory.lua`（或 `SimpleBookmark.lua`）。
清單、篩選及隱私選項請參閱對應的 `script-opts` 檔案與上游文件。

### 截圖增強功能

截圖增強功能由本專案的 `scripts/local/screenshot_tools.lua` 實作。原生右鍵選單的
「螢幕截圖」也提供視窗截圖，可選擇是否包含 OSD。

| 按鍵 | 功能 |
| --- | --- |
| `Ctrl+s` | 擷取含字幕的畫面 |
| `s` | 擷取原始影像，不含字幕與 OSD |
| `Alt+s` | 區域截圖，以 `region=x:y:w:h` 指定範圍，可涵蓋字幕區域 |
| `Ctrl+Alt+s` | 連續截圖，預設擷取 5 張，每張間隔 1 秒 |
| `Ctrl+Alt+t` | 將最近一次連拍的圖片拼接成一張長圖 |
| `Ctrl+Alt+c` | 取消目前的截圖、連拍或拼接作業 |

截圖模式包括 `video`（不含字幕與 OSD）、`subtitles`（含字幕，不含 OSD）和
`window`（含字幕與 OSD）。原生截圖、區域截圖、連拍與拼接圖片預設都儲存到桌面
（`~~desktop/`）。截圖增強功能支援 png/jpg/webp，畫質沿用 mpv 目前的
`screenshot-*` 屬性。區域截圖會暫時套用 `video-crop`，完成後便還原先前的設定值。
連拍記錄寫入 `portable_config/user/screenshot-tools/queue.jsonl`。拼接時會優先使用隨附的 mpv
子行程，若執行失敗或找不到 mpv，則改用 PATH 中的 `ffmpeg`。兩者都無法使用時只會顯示失敗提示，
不會留下未完成的檔案。自動更新與還原版本都會保留連拍記錄與原有的 `user/screenshots/` 目錄。
截圖增強功能的選項請參閱 `script-opts/screenshot_tools.conf`。

### 子母畫面

`scripts/local/pip.lua` 由本專案自行開發，只使用 mpv 本身的視窗屬性，不呼叫作業系統的視窗
API。Windows 與 Linux 共用相同的程式碼。按 `Alt+p` 或在原生選單選取
「視訊 → 子母畫面」即可進入或離開子母畫面模式。

進入時，預設會將視窗縮小到螢幕寬度的 25%，移至右下角，與螢幕邊緣保持 16 像素的距離，
暫時置頂並隱藏邊框。離開時會以相反順序還原原本的 `geometry`、`autofit`、
`autofit-larger`、`autofit-smaller`、`window-scale`、`window-maximized`、
`keepaspect-window`、`border`、`ontop` 與 `fullscreen`。如果原本是全螢幕，
預設會先離開全螢幕，結束子母畫面後再恢復全螢幕。

設定檔位於 `script-opts/pip.conf`。可調整的選項包括 `position`（四個角落）、`width_percent`、
`height_percent`（0 表示依影片長寬比計算）、`margin`、`min_width`、`ontop`、
`border`、`exit_fullscreen`、`follow_display`（顯示器或 DPI 變更時重新定位）、
`keep_on_new_file`（切換影片時重新計算大小）與 `toggle_keybind`（預設為 `Alt+p`，
留空時仍可透過選單切換）。若屬性寫入失敗，或使用的視訊輸出驅動程式（VO）不支援定位，
程式會略過該屬性，避免視窗停留在設定未完成的狀態。Wayland 合成器可能會忽略視窗的絕對位置。
此時仍會套用大小與置頂設定，實際顯示位置則由合成器決定。

### 動態裁切

動態裁切採用上游 [Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts) 的
`dynamic-crop.lua`（MIT）。建置時會依 `sources.lock.json` 指定的提交版本下載至
`portable_config/scripts/` 並驗證 SHA-256，不會將指令碼複製到本儲存庫。
PlayKit 僅透過 `script-opts/dynamic_crop.conf` 自訂選項，預設為 `mode=1`（視需要啟用）。
載入後不會插入濾鏡或修改 `video-crop`。

按 `Alt+c`（上游原有的 `Shift+C` 也會保留），或在原生選單選取「視訊 → 動態裁切」。
第一次切換會啟用 cropdetect，待偵測結果穩定後套用裁切。第二次會移除裁切，
第三次則會恢復上次的裁切範圍並繼續偵測。`crop_method=1` 使用 mpv 的 `video-crop` 屬性，
不會在使用者的 `vf` 濾鏡鏈中插入濾鏡，GLSL 著色器、字幕與手動設定的濾鏡都會維持原狀。
切換過程中也不會刪除使用者的 `vf`。偵測需要 `hwdec=no` 或 `*-copy`，
本發行版預設的 `auto-copy` 符合這項需求。`detect_limit`、`fast_change_timer`、
`ratio_timer`、`prevent_change_*` 等參數請參閱 `dynamic_crop.conf` 與上游檔案開頭的說明。

<a name="guide-4"></a>

## 更新策略

GitHub Actions 會在每月 1 日 05:17 UTC 檢查上游，並採用下列交易式流程。

1. **Resolve**　解析上游版本，產生候選的 `sources.lock.json`，並上傳為本次工作流程的成品（artifact）。
2. **Build candidate**　Windows 與 Linux 下載同一份候選鎖定檔，核對 SHA-256 後覆寫工作區中的
   `sources.lock.json`，再分別建置、執行冒煙測試、封裝與驗證。
3. **Verify**　單元測試、兩個平台的冒煙測試、暫存目錄（stage）驗證與壓縮檔驗證都必須通過。
4. **Promote**　候選鎖定檔會先提交至暫時分支。全部驗證通過後，才會以快轉（fast-forward）
   方式將 main 更新至該提交。驗證失敗時 main 維持原狀。
5. **Release**　發行版本會綁定至最終提交。標籤、發行清單中的 `source_commit` 與套件內的
   `playkit-version.json` 都指向同一筆提交。

因此，main 中的 `sources.lock.json` 始終代表**最近一次通過雙平台完整建置驗證的上游組合**。
自動解析的結果必須經過驗證，任何環節失敗都會停止發行。

- 上游與儲存庫的建置輸入都沒有變更時，不會建立空白發行版本。手動執行並勾選 `force` 仍可強制發行。
- 手動執行每月工作流程時，可勾選 `draft` 將這次的發行版本儲存為草稿，
  先檢查兩個平台的附件與版本說明，再到 Releases 頁面手動發行。排程工作仍會直接發行。
- 版本號採用 `年.月`，同月多次發行時會依序加上 `.1`、`.2`。
- `sources.lock.json` 固定每個上游檔案的版本、網址與 SHA-256。授權條款原文也會鎖定上游儲存庫的完整
  提交識別碼與 SHA-256，下載網址不使用 `main`、`master` 或 `latest`。
- `manifest.json` 的 `platforms.<platform>` 分別記錄各平台的 `mpv_version` 與 `mpv_commit`。
  Windows（shinchiro）與 Linux（pkgforge-dev）可能採用不同的 mpv 提交，因此版本說明會分平台列出確切版本。

播放器內的更新程式會檢查新版本。經使用者確認後，程式會下載完整安裝套件、驗證 SHA-256、
解壓縮到同一層的暫存目錄（staging），並重新套用 `user/` 下的設定修補檔。
待 mpv 結束後，再以交易方式交換目錄。舊版會保留在名稱加上 `.previous` 的目錄中，
可從選單還原。更新時會安裝完整的新版 PlayKit，不會在舊安裝目錄上套用差異更新。

設為 `enabled=no` 時，指令碼不會發出任何網路要求，也不會啟動更新程式。
`install_enabled=no` 可單獨停用安裝功能，保留更新檢查。
使用者設定會以語意修補檔的形式儲存在 `portable_config/user/patches/`
（schema 2 的逐行操作放在 `v2/`）。整套官方設定替換完成後，程式會自動重新套用修補檔，
正常更新時無須手動操作。修改修補檔後重新啟動播放器，也會自動偵測並重新套用變更。
啟動時若尚未載入媒體，播放器會自動重新啟動一次以載入新設定。若已載入媒體，
則只會提示您手動重新啟動，避免中斷播放。
`auto_repair=no` 可停用自動修復，`auto_repair_relaunch=no` 可停用自動重新啟動。
只有在修改修補檔後想讓設定立即生效，或需要手動移轉設定時，才需要使用選單中的「重新套用設定修補檔」。
詳見[自動更新文件](docs/updater.md)與[使用者設定修補檔](docs/user-patches.md)。

更新檢查程式會透過 GitHub 公開 API 讀取最新發行版本。若日後儲存庫改為私人，
匿名檢查將會失敗，程式只會寫入記錄檔。此時仍可從選單選取「開啟發行頁面」，前往最新發行頁面。

## 儲存庫結構

```text
config/
  common/            兩個平台共用的 mpv 設定、按鍵、原生選單、profiles、script-opts
  windows/           Windows 平台設定
  linux/             Linux 平台設定
  umpv/              umpv 單一執行個體啟動器設定（Windows 具名管道 / Linux 通訊端）
scripts/local/       本專案原創或改寫的 Lua 指令碼（建置時複製到 scripts/ 根目錄）
installer/           選用的 Windows 安裝、解除安裝和 umpv 註冊指令碼，以及預留的 Linux 安裝介面
installer/modes/     純淨、測試與效能測試模式啟動器
updater/             播放器內檢查更新的 Lua 指令碼與 Rust 更新程式、umpv（updater/helper/）
manifests/           上游來源、檔案比對規則與安裝規則
sources.lock.json    目前鎖定的上游版本與雜湊值
build/               解析、下載、解壓縮、組裝、封裝、驗證與發行工具
tests/               單元測試與冒煙測試素材
docs/                架構、上游、更新檢查程式與授權處理說明
.github/workflows/   每月檢查、雙平台建置與發行
```

## 在本機建置

需要 Python 3.11 以上版本、7-Zip、Rust 1.85 以上版本（含 Cargo）。Linux 另需
`squashfs-tools` 用來解開 AppImage。在 Windows 上，可使用 `SEVEN_ZIP_PATH` 指定
`7z.exe` 的位置。Linux 發行套件採用 `x86_64-unknown-linux-musl` 靜態建置，
請先執行 `rustup target add x86_64-unknown-linux-musl` 並安裝 `musl-tools`。

```sh
python -m pip install -r requirements.txt

# 0. 建置 Rust 更新程式與 umpv（Windows 會產生 playkit-updater.exe / umpv.exe）
python -m build.helper --platform windows-x64

# 1. 解析上游並寫入鎖定檔（也可先使用儲存庫現有的 sources.lock.json）
python -m build.resolve --output sources.lock.json

# 2. 下載並驗證
python -m build.fetch --lock sources.lock.json --work .work --platform windows-x64

# 3. 組裝
python -m build.assemble \
  --platform windows-x64 \
  --version 2026.11 \
  --lock sources.lock.json \
  --work .work \
  --out dist/stage/windows-x64 \
  --repository 100pangci/mpv_PlayKit_TLS

# 4. 執行冒煙測試、封裝與驗證
python -m build.smoke --stage dist/stage/windows-x64 --platform windows-x64
python -m build.package --stage dist/stage/windows-x64 --platform windows-x64 --version 2026.11 --out-dir dist
python -m build.verify --stage dist/stage/windows-x64 --platform windows-x64 --version 2026.11
python -m build.verify --asset dist/mpv-PlayKit-2026.11-windows-x64.zip --platform windows-x64 --version 2026.11
```

`build.assemble` 預設從 `dist/updater/<平台>/` 取得更新程式與 `umpv`。
若已自訂輸出目錄，請使用 `--helper` 和 `--umpv` 指定這兩個檔案的實際位置。
建置 Linux 版時，請將 `windows-x64` 換成 `linux-x64`，並將最後一行指令中的 `.zip` 換成 `.tar.gz`。
在 PowerShell 中，請將用來接續下一行的 `\` 換成反引號，並視需要設定下列環境變數。

```powershell
$env:SEVEN_ZIP_PATH = "D:\Software\7-Zip\7z.exe"
```

在 Linux 上解開 AppImage 需要 `unsquashfs`。若找不到此工具，建置指令碼會嘗試使用 AppImage
本身的 `--appimage-extract`。若環境中沒有 FUSE，仍建議使用 GitHub Actions 的 Ubuntu 執行器。

## 發行與維護

- 自動發行由 `Monthly update` 工作流程依 cron 排程執行。
- 若要手動強制發行，請前往 `Actions` → `Monthly update` → `Run workflow`，勾選 `force`。
- 若只要建置，請執行 [Build](.github/workflows/build.yml)，並在記錄中查看雙平台建置與驗證結果。
  工作流程會將 `dist/out` 存入 Actions 快取，供發行流程使用。執行結果頁面沒有可直接下載的播放器附件。
- 若要鎖定新的上游版本，請執行 `build.resolve` 產生新的 `sources.lock.json` 並提交。
  下次檢查時，鎖定檔或建置輸入的變更會觸發建置。

發行前會檢查必要檔案、禁止納入的路徑（基準檔案、未宣告的著色器、VapourSynth、模型、
自動更新或 yt-dlp 下載掛鉤）、`update-check` 的連網條件檢查順序、壓縮檔的頂層目錄與 SHA-256，
以及更新程式與 umpv 的清單資訊（`playkit-inventory.json`、`.playkit/state.json`、
helper 與 umpv 的版本、大小、SHA-256，以及 Linux 執行權限）。任何一項未通過就不會發行。

## 授權條款

- 本儲存庫的原創程式碼採用 **GPL-3.0-or-later**，詳見 [LICENSE](LICENSE)。
  著作權、第三方元件的授權範圍與 GPL 原始碼提供方式請參閱 [NOTICE](NOTICE)。
- 第三方元件各自保留上游授權條款。建置時會將條款下載到套件內的 `licenses/`。
  彙整資訊請參閱 [THIRD_PARTY.md](THIRD_PARTY.md)。本專案不變更這些元件的授權條款。
- 基準版本的稽核與舊版 PlayKit 素材的處理方式詳見 [LICENSE_PROVENANCE.md](LICENSE_PROVENANCE.md)。
- 本儲存庫不包含任何授權問題尚未釐清的舊版 PlayKit Lua 檔案，也不提供這些檔案的授權。
  採用的 GLSL 著色器只會從作者或專案的上游儲存庫下載指定提交版本，並逐一記錄檔案的 SHA-256 與授權條款。
  若模型權重採用 CC BY-NC 授權或來源不明，該著色器便不會納入。

## 文件

- [架構與建置流程](docs/architecture.md)
- [上游來源與更新規則](docs/upstreams.md)
- [播放器內的更新檢查程式](docs/update-checker.md)
- [自動更新與交易式安裝](docs/updater.md)
- [使用者設定修補檔](docs/user-patches.md)
- [umpv 單一執行個體啟動器](docs/umpv.md)
- [Lua 處理清單](docs/lua-disposition.md)
- [基準版本稽核摘要](docs/baseline-audit.md)

---

<p align="center"><a href="https://github.com/100pangci">100pangci</a> &nbsp; · &nbsp; <a href="#project-top">↑ mpv_PlayKit_TLS</a></p>
