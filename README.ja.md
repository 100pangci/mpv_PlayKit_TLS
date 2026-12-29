# mpv PlayKit TLS

<a name="project-top"></a>

[简体中文](README.md) · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · **日本語**

<p align="center"><img src=".github/readme-banner.svg" width="100%" alt="メディア / Windows + Linux — 持ち運べる映画館"></p>

<p align="center"><a href="#guide-1">プロジェクトの由来と謝辞</a> &nbsp; · &nbsp; <a href="#guide-2">ダウンロードと使い方</a> &nbsp; · &nbsp; <a href="#guide-3">再生を便利にする機能</a> &nbsp; · &nbsp; <a href="#guide-4">更新の仕組み</a></p>

mpv PlayKit TLS は Windows x64 と Linux x64 向けのポータブル版 mpv です。
このリポジトリでは、設定ファイル、独自の Lua スクリプト、各 OS 向けの実装、
ビルドスクリプト、配布元の定義を管理しています。mpv、yt-dlp、uosc、フォントなどの
サードパーティ製ファイルはビルド時に配布元からダウンロードして検証し、リポジトリには保存しません。

VapourSynth と AI フィルターを除き、ベースとなった `mpv-lazy-20260510.exe` と
同じ操作感を目指しています。uosc の画面とメニュー、一通りのショートカット、
シークバーのサムネイル、プロパティの保存、統計情報、コンソール、プロファイル、
スクリーンショット、yt-dlp によるオンライン再生、プレーヤー内での更新チェックに対応しています。
旧 PlayKit の Lua スクリプトはすべて独自の実装または上流プロジェクトの公式実装に置き換え、
出所の分からないコードは取り込んでいません。

主な構成と機能は次のとおりです。

- mpv（Windows は shinchiro ビルド、Linux は pkgforge-dev の AppImage）
- yt-dlp
- uosc と LXGW WenKai Mono Lite フォント。両 OS で自動スケーリングと
  [表示言語の切り替え](docs/i18n.md)に対応するパッチを適用し、Windows 版には
  タッチ操作用のモジュールとパッチも追加しています。
- プレーヤーの設定、プロファイル、キー割り当て、メニュー、独自のローカルスクリプト
- Windows のネイティブタッチ操作。携帯型ゲーミング PC やタッチスクリーンでは、
  最初の横スワイプから再生位置をプレビューできます。タッチ用の操作パネルとメニュー、
  ダブルタップ、長押し中の倍速再生、2 本指での拡大・縮小と移動、タッチロックに対応します。
  マウスやタッチパッドを使うとデスクトップ用の操作に自動で戻ります。
  Linux 版にはタッチ機能を含めていません。詳しくは [docs/windows-touch.md](docs/windows-touch.md) をご覧ください。
- ビルド時に各開発元からダウンロードして検証する GLSL シェーダー。
  Anime4K v4/GAN、ACNet/ARNet、ArtCNN、CuNNy、AiUpscale、NNEDI3/RAVU、CfL、
  JointBilateral、PixelClipper、AN3223 nlmeans/guided/hdeband、Adaptive sharpen、
  FSRCNNX を収録しています。コードとモデル・データのライセンスは区別して記録しています。
  ファイルごとの詳細は `docs/shader-license-audit.md` をご覧ください。
- Rust 製の単一起動ランチャー `umpv`。複数のファイルを同じ mpv ウィンドウで開けます。
  Windows 版と Linux 版でソースコードを共有しています。
- 再生履歴とブックマーク。ビルド時に上流の特定のコミットから SimpleHistory と SimpleBookmark を取得します。
  データはユーザー用フォルダーに保存され、更新後やロールバック後も残ります。
- スクリーンショットの拡張機能。撮影モード、範囲指定、連続撮影、画像の結合を独自に実装しています。
- ピクチャーインピクチャー。ウィンドウを縮小して画面の隅に配置し、終了時に元の状態へ戻す機能を独自に実装しています。
- 自動クロップ。[Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts) の
  `dynamic-crop.lua`（MIT）を特定のコミットに固定して使用します。初期設定では必要なときだけ有効にします。
- クリーンモード、テストモード、ベンチマークモードのランチャー（`installer/modes/`）。
  設定に起因する問題の切り分けや性能測定に使えます。
- プレーヤー内での自動更新。Rust 製の更新ツールがダウンロード、検証、パッチの適用、
  トランザクション方式での入れ替えを行います。
- ユーザー設定のパッチ（`portable_config/user/`）。更新時に自動で再適用します。
- GitHub Actions による毎月の自動チェック、ビルド、リリース

VapourSynth、CUDA、TensorRT、DirectML、内容を確認できないモデルファイルや、
ライセンス上の理由で再配布できないシェーダーは含めていません。Ani4Kv2/AniSD の
モデルは CC BY-NC 4.0、AnimeJaNai は CC BY-NC-SA 4.0 で提供されており、
k7、QCOM、ESPCN、LUT、Shadertoy などは配布元または利用許諾が不明です。
これらのファイルはリポジトリにも配布パッケージにも含まれません。同梱の AI シェーダーの
重みは GLSL または .hook ファイルに埋め込み、モデルの出所とライセンスを別途記録しています。

<a name="guide-1"></a>

## プロジェクトの由来と謝辞

本プロジェクトは [hooke007/mpv_PlayKit](https://github.com/hooke007/mpv_PlayKit) に由来し、
同プロジェクトの `mpv-lazy-20260510` をベースに再構築しました。
開発にご尽力くださり、成果をオープンソースとして公開してくださった原作者の hooke007 氏に感謝します。

参考にしたのは機能と設定の構成です。旧 PlayKit の Lua スクリプトはリポジトリにコピーしていません。
採用した機能は本プロジェクトで独自に実装するか、上流プロジェクトの公式実装に置き換えました。
各機能の扱いについては `docs/lua-disposition.md` と `LICENSE_PROVENANCE.md` をご覧ください。

再生履歴とブックマークには [Eisa01/mpv-scripts](https://github.com/Eisa01/mpv-scripts) の
SimpleHistory と SimpleBookmark を利用しています。著作権者は Eisa AlAwadhi 氏、
ライセンスは BSD-2-Clause です。ライセンス全文はパッケージ内の
`licenses/eisa01-mpv-scripts/LICENSE` に収録しています。
ビルド時に原本を検証してから[一覧と通知の翻訳パッチ](docs/history-i18n.md)を適用します。
従来のログ形式とグループはそのまま使えます。

自動クロップには [Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts) の
`dynamic-crop.lua`（MIT）を利用しています。これが dyphire/mpv-config にある
同名スクリプトの本来の配布元です。ビルド時に所定のコミットからダウンロードし、
SHA-256 を検証します。ライセンス全文はパッケージ内の
`licenses/ashyni-dynamic-crop/LICENSE` に収録しています。
スクリーンショットの拡張機能とピクチャーインピクチャーは本プロジェクト独自の実装です。

機能の選定にあたっては [dyphire/mpv-config](https://github.com/dyphire/mpv-config) など、
コミュニティで公開されている設定も参考にしました。自動クロップの開発元については
Ashyni/mpv-scripts であることを確認しています。各プロジェクトと、成果を公開してくださった皆様に感謝します。

<a name="guide-2"></a>

## ダウンロードと使い方

[リリースページ](https://github.com/100pangci/mpv_PlayKit_TLS/releases)から、お使いの OS に合うパッケージをダウンロードしてください。

- **Windows** では `mpv-PlayKit-<version>-windows-x64.zip` を展開し、`mpv.exe` をダブルクリックします。
  インストールする場合は、展開したフォルダーを今後使う場所に移し、
  `installer\windows\install.cmd` をダブルクリックします。インストーラーはそのフォルダー内の
  プレーヤーを使い、現在のユーザーのスタートメニューとデスクトップにショートカットを作成したり、
  右クリックメニューや「プログラムから開く」にプレーヤーを登録したりできます。
  管理者権限は不要です。詳しくは [installer/README.md](installer/README.md) をご覧ください。
  1 つのウィンドウで複数のファイルを開くには、パッケージ直下の `umpv.exe` に
  メディアファイルを渡すか、`installer\windows\umpv-register.cmd` を実行して
  `umpv.exe` を「プログラムから開く」に登録します。詳しくは [docs/umpv.md](docs/umpv.md) をご覧ください。
- **Linux** では `mpv-PlayKit-<version>-linux-x64.tar.gz` を展開し、端末で次のコマンドを実行します。

  ```sh
  ./mpv-PlayKit-<version>-linux-x64/mpv-playkit
  ```

  Linux 用インストーラーは `installer/linux/` にインターフェースを用意していますが、まだ実装されていません。

設定ファイルはすべて `portable_config/` にあります。サードパーティ製コンポーネントの
ライセンス原文はパッケージ内の `licenses/` に収録し、各ファイルの配布元と SHA-256 を
`licenses/INDEX.json` に記録しています。

### 表示言語 / Language

どちらの OS 向けパッケージにも、简体中文、繁體中文、English、日本語の 4 言語が含まれています。
初期設定では起動のたびに現在のユーザーの表示言語を調べ、該当する言語がなければ英語で表示します。
右クリックまたはタッチ操作でメニューを開き、**ツール → 表示言語 / Language** を選んでください。
`Ctrl+右クリック` で開く標準メニューにも同じ項目があります。今回の起動時の設定にはチェックマークが付き、
「Auto」の横には自動判定の結果が表示されます。言語を選んだら、都合のよいときにプレーヤーを再起動してください。
再生は中断されず、音声トラック、字幕、オンライン字幕検索の設定も変わりません。

言語は、今回の起動オプション、保存済みの設定、システムの表示言語、英語の順で決まります。
今回だけ日本語で起動するには `--script-opts-append=playkit-language=ja` を指定します。
指定できる値は `auto`、`zh-Hans`、`zh-Hant`、`en`、`ja` です。
起動時に `auto` を指定すると、今回だけ保存済みの設定を無視します。
自動判定に戻すには、「システムに従う / Auto」を選ぶか
`portable_config/user/data/language.txt` を削除し、プレーヤーを再起動してください。

**英語で使うには**、右クリックして **Tools → Language** を開きます。
ほかの言語で表示されていても **Language** が目印です。**English** または **Auto** を選び、mpv を再起動してください。
今回だけ英語で起動するには `mpv.exe --script-opts-append=playkit-language=en` を実行します
（Linux では `./mpv-playkit` を使用します）。Auto では毎回、現在のユーザーの表示言語を調べ、
該当する言語がなければ英語を使用します。

<a name="guide-3"></a>

## 再生を便利にする機能

### Windows のネイティブタッチ操作

Windows x64 版では、初期設定でネイティブタッチ操作が有効です。Linux 版には
タッチ用のモジュール、イベントリスナー、設定のいずれも含まれていません。
モジュールは `portable_config/scripts/uosc/lib/playkit_touch/` にあり、
uosc の Lua 環境内で、実際の操作パネルと同じタッチイベントを処理します。

操作バーが隠れていても、画面の中央、上下、黒帯のどこからでも、最初のスワイプで
再生位置をプレビューし、狙った位置に移動できます。画面をタップすると、指で操作しやすい
uosc の操作パネルが表示されます。シークバーをドラッグしたり、ボタンを押したり、
メニューを開いたりできます。約 3 秒間操作しないと、パネルは自動的に隠れます。

- 画面を横に 3 等分したうち、左側をダブルタップすると 10 秒戻り、右側では 10 秒進みます。
  続けて 3 回タップすると 20 秒、4 回タップすると 30 秒移動します。中央のダブルタップで一時停止します。
- 1 本指で長押ししている間は 2 倍速で再生します。画面の左半分を上下にスワイプすると明るさを、
  右半分では音量を調整できます。
- 2 本指でピンチすると拡大・縮小、ドラッグすると表示位置の移動ができます。
  2 本指のタップで一時停止と再生を切り替え、ダブルタップで表示をリセットします。
  タッチロックも利用できます。
- 2 本指で同時に右へスワイプするとコマ送り、左へスワイプするとコマ戻しができます。
  再生位置のパネルには方向とミリ秒単位の時刻が表示され、指を離しても一時停止したままになります。
- 3 本指で同時にタップすると元の映像を字幕なしで、4 本指では現在の字幕付きで撮影します。
  どちらにも操作パネルや OSD は写りません。

Windows 11 では 3 本指や 4 本指のジェスチャーを OS が優先して認識することがあります。
その場合は画面をタップして操作パネルを表示し、**左側の鍵の上にあるカメラをタップすると元の映像を、
長押しすると字幕付きの映像を撮影できます**。システム設定を変える必要はありません。
下部のシークバーをドラッグしている間も、利用可能なサムネイルは表示されます。

マウスやタッチパッドでポインターを動かしたり、ボタンやホイールを操作したりすると、
元のマウス用レイアウトとキー割り当てに自動で戻ります。`osc=no`、`MBTN_LEFT ignore`、
ダブルクリックでの全画面表示、右クリックメニュー、Alt とマウスの併用による位置指定や
ウィンドウの移動、ポインターを合わせたときのサムネイル表示、キーボードとゲームパッドの操作は従来どおりです。

設定ファイルは `portable_config/script-opts/playkit_touch.conf` です。
`enabled=yes/no` で機能全体を切り替えます。変更後は再起動してください。
`enabled=no` にすると従来の入力処理に戻ります。個人用の設定は
`portable_config/user/patches/v2/script-opts/playkit_touch.conf.patch` に保存できます。
デバッグモード `debug=yes` は今回の実行中だけ有効で、メディアのパスや URL は記録しません。
設定一覧、デバッグ用コマンド、テスト、Lenovo Legion シリーズの携帯型ゲーミング PC での
実機確認と切り戻しのチェックリストは [docs/windows-touch.md](docs/windows-touch.md) をご覧ください。

### 再生履歴とブックマーク

再生履歴とブックマークには [Eisa01/mpv-scripts](https://github.com/Eisa01/mpv-scripts) の
`SimpleHistory` と `SimpleBookmark`（BSD-2-Clause）を使用しています。
ビルド時に `sources.lock.json` で指定したコミットから両スクリプトをダウンロードし、SHA-256 を検証します。
PlayKit では設定を一部上書きし、[表示の翻訳パッチ](docs/history-i18n.md)を適用しています。
この 2 つのスクリプトは手動でレビューした後にのみ更新します。
データは `portable_config/user/data/` に保存され、自動更新後もロールバック後も残ります。

| キー | 操作 |
| --- | --- |
| `Ctrl+Alt+H` | 再生履歴を開く |
| `Ctrl+Alt+R` | 履歴に記録された前回の位置から再生する |
| `Alt+R` | 前回再生したファイルを開く |
| `Ctrl+Shift+I` または `Ctrl+Alt+I` | 履歴のプライバシーモードを切り替える。オンの間は履歴の記録を一時停止する |
| `Ctrl+B` | 現在の再生位置をブックマークする |
| `Alt+B` | 再生位置を含めずにファイルをブックマークする |
| `B` | ブックマーク一覧を開く |
| `K` | キーを割り当てたブックマークの一覧を開く |
| `Ctrl+Alt+1` | ブックマーク一覧で選択中の項目を「お気に入り」に追加する |

`B` でブックマーク一覧を開き、上下の矢印キーで項目を選んでから `Ctrl+Alt+1` を押します。
追加した項目の横にグループ名が表示されます。後で確認するには、左右の矢印キーで
「グループ登録済み」フィルターに切り替えます。該当する項目のないフィルターはスキップされます。
初期設定のグループは「お気に入り」のみです。従来どおり、`K` はキーを割り当てた
ブックマークだけを表示し、`Ctrl+1` から `Ctrl+9` はシェーダーを操作します。

ほかのプログラムがショートカットを使用している場合は、uosc の
「ナビゲーション → 履歴のプライバシーモードを切り替え」または標準メニューの
「履歴とブックマーク → 履歴のプライバシーモードを切り替え」を選びます。
オンにすると再生中のファイルについて自動記録した項目が削除され、オフにすると復元されます。
手動で作成したブックマークと mpv の再生再開位置は、履歴とは別に保存されます。

| 表示言語 | オンにしたときの通知 | オフにしたときの通知 |
| --- | --- | --- |
| 简体中文 | 已开启历史隐私模式 | 已关闭历史隐私模式 |
| 繁體中文 | 已開啟播放記錄隱私模式 | 已關閉播放記錄隱私模式 |
| English | History privacy mode on | History privacy mode off |
| 日本語 | 履歴のプライバシーモードをオンにしました | 履歴のプライバシーモードをオフにしました |

移行やバックアップの際は、先にプレーヤーを終了し、`portable_config/user/data/` 内の
`mpvHistory.log`（履歴）と `mpvBookmark.log`（ブックマーク）をコピーしてください。
キーの競合を調べる場合、`Ctrl+Shift+I` の割り当ては [input.conf](config/common/input.conf)、
`Ctrl+Alt+I` の割り当ては [SimpleHistory.conf](config/common/script-opts/SimpleHistory.conf) にあります。

再生位置を二重に復元しないよう、履歴からの自動再開は無効にしています（`resume_option=none`）。
通常は mpv の `watch_later` が再生位置を復元します。履歴から再開したい場合は上表のコマンドを使ってください。
ブックマークの読み込み時にも watch-later への書き込みを無効にしているため
（`preserve_video_settings=no`）、`watch_later` や `save_global_props` が復元した
再生位置やプロパティを上書きしません。

履歴一覧では検索、項目の削除、指定位置への移動ができます。参照先が存在しなくなった項目も
ログには残ります。開こうとすると mpv がエラーを表示しますが、項目は一覧から削除できます。
上流のスクリプトには `enabled` オプションがありません。完全に無効にするには、
`portable_config/scripts/SimpleHistory.lua`（または `SimpleBookmark.lua`）を削除するか、
ファイル名を変更してください。履歴とブックマークの一覧、フィルター、プライバシーの設定は、
対応する `script-opts` ファイルと上流のドキュメントをご覧ください。

### スクリーンショットの拡張機能

本プロジェクトの `scripts/local/screenshot_tools.lua` で実装しています。
標準の右クリックメニューの「スクリーンショット」では、ウィンドウ全体を撮影する際に
OSD を含めるかどうかも選べます。

| キー | 操作 |
| --- | --- |
| `Ctrl+s` | 字幕付きで撮影する |
| `s` | 元の映像を撮影する（字幕・OSD なし） |
| `Alt+s` | 範囲を指定して撮影する（`region=x:y:w:h` で字幕部分などを指定） |
| `Ctrl+Alt+s` | 連続撮影する（初期設定では 1 秒間隔で 5 枚） |
| `Ctrl+Alt+t` | 直近の連続撮影で得た画像を 1 枚の長い画像に結合する |
| `Ctrl+Alt+c` | 実行中の撮影、連続撮影、画像結合をキャンセルする |

撮影モードは `video`（字幕・OSD なし）、`subtitles`（字幕あり、OSD なし）、
`window`（字幕・OSD あり）の 3 種類です。標準のスクリーンショット、範囲指定の画像、
連続撮影した画像、結合画像は、初期設定ではすべてデスクトップ（`~~desktop/`）に保存されます。
拡張機能は png、jpg、webp に対応し、画質には mpv の現在の `screenshot-*` プロパティを使用します。

範囲指定の撮影では `video-crop` を一時的に変更し、撮影後に元の値に戻します。
連続撮影の記録は `portable_config/user/screenshot-tools/queue.jsonl` に保存します。
画像の結合には、まず同梱の mpv を子プロセスとして起動します。mpv が見つからない場合や
処理が失敗した場合は、PATH 上の `ffmpeg` を使います。どちらも使えないときは失敗を通知し、
不完全なファイルは残しません。自動更新やロールバックの際にも、連続撮影の記録と既存の
`user/screenshots/` フォルダーは保持されます。設定は `script-opts/screenshot_tools.conf` をご覧ください。

### ピクチャーインピクチャー

本プロジェクトで開発した `scripts/local/pip.lua` は、mpv のウィンドウプロパティだけを使用します。
OS 固有のウィンドウ API を呼び出さず、Windows と Linux で同じ処理を行います。
`Alt+p` を押すか、標準メニューの「映像 → ピクチャーインピクチャー」を選ぶと、表示を切り替えられます。

初期設定では、ウィンドウを画面幅の 25% に縮小し、画面の右下隅に端から 16 ピクセル離して配置します。
一時的にウィンドウを最前面に固定し、枠を非表示にします。終了時には変更した順序と逆の順で
`geometry`、`autofit`、`autofit-larger`、`autofit-smaller`、`window-scale`、
`window-maximized`、`keepaspect-window`、`border`、`ontop`、`fullscreen` を元の値に戻します。
全画面表示から切り替えた場合は、初期設定ではいったん全画面表示を解除し、
ピクチャーインピクチャーの終了後に再び全画面表示に戻ります。

`script-opts/pip.conf` で、`position`（画面の四隅）、`width_percent`、
`height_percent`（0 で映像の縦横比から計算）、`margin`、`min_width`、`ontop`、
`border`、`exit_fullscreen`、`follow_display`（モニターや DPI が変わったときに再配置）、
`keep_on_new_file`（映像を切り替えたときにサイズを再計算）、`toggle_keybind`
（既定値は `Alt+p`、空欄でもメニューから切り替え可能）を設定できます。
書き込みに失敗した場合や映像出力（VO）が位置指定に対応していない場合も、
該当するプロパティだけをスキップして残りのウィンドウ設定を適用します。
Wayland のコンポジターによっては、ウィンドウの絶対位置の指定が無視されることがあります。
その場合もサイズと最前面表示の設定は適用されますが、配置はコンポジターが決めます。

### 自動クロップ

[Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts) の `dynamic-crop.lua`（MIT）を使用します。
ビルド時に `sources.lock.json` で指定したコミットから `portable_config/scripts/` に
ダウンロードし、SHA-256 を検証します。スクリプト本体は本リポジトリにはコピーしていません。
PlayKit は `script-opts/dynamic_crop.conf` で設定を一部上書きします。
初期設定は `mode=1`（必要時に有効化）で、読み込んだだけではフィルターを追加せず、`video-crop` も変更しません。

`Alt+c` を押すか、標準メニューの「映像 → 自動クロップ」を選びます。
上流で設定されている `Shift+C` も使えます。1 回目の操作で cropdetect を有効にし、
検出結果が安定したらクロップを適用します。2 回目でクロップを解除し、
3 回目で前回のクロップを復元して検出を再開します。

`crop_method=1` では mpv の `video-crop` プロパティを使用し、ユーザーの `vf` チェーンに
フィルターを挿入しません。GLSL シェーダー、字幕、手動で指定したフィルターはそのまま維持され、
切り替え中にユーザーの `vf` が削除されることもありません。
検出には `hwdec=no` または `*-copy` が必要です。本パッケージの既定値 `auto-copy` は
この条件を満たしています。`detect_limit`、`fast_change_timer`、`ratio_timer`、
`prevent_change_*` などの設定については、`dynamic_crop.conf` と上流スクリプトの冒頭の説明をご覧ください。

<a name="guide-4"></a>

## 更新の仕組み

GitHub Actions が毎月 1 日の 05:17 UTC に上流の更新を確認します。
ビルドからリリースまでは、次の手順をトランザクション方式で進めます。

1. **Resolve** で上流のバージョンを解決し、候補となる `sources.lock.json` を生成します。
   このファイルを今回のワークフロー実行のアーティファクトとしてアップロードします。
2. **Build candidate** では Windows と Linux の両方で同じ候補ファイルをダウンロードします。
   SHA-256 を検証してから作業ディレクトリ内の `sources.lock.json` を上書きし、
   それぞれでビルド、スモークテスト、パッケージ作成、検証を行います。
3. **Verify** では単体テスト、両 OS でのスモークテスト、ステージングディレクトリの検証、
   アーカイブの検証がすべて成功していることを確認します。
4. **Promote** ではすべての検証に成功した場合に限り、候補のロックファイルを main に反映します。
   候補コミットはまず一時ブランチに置き、検証後に main を fast-forward で進めます。
   検証に失敗した場合、main は変更されません。
5. **Release** ではこの確定したコミットをリリース対象とします。タグ、リリースマニフェストの
   `source_commit`、パッケージ内の `playkit-version.json` は、すべて同じコミットを指します。

このため、main の `sources.lock.json` には常に、**両 OS でビルドとすべての検証に
合格した最新の上流コンポーネントの組み合わせ**が記録されます。
自動で解決しただけの未検証の結果は反映しません。途中で失敗するとリリースを中止します。

- 上流にもリポジトリ内のビルド対象にも変更がない場合は、リリースを作成しません。
  手動実行時に `force` を指定すると、変更がなくてもリリースできます。
- 月次ワークフローを手動で実行するときに `draft` にチェックを入れると、今回のリリースを下書きとして作成します。
  両 OS 向けの配布物とリリースノートを確認してから、Releases ページで手動公開できます。
  定期実行時には従来どおりそのまま公開します。
- バージョン番号は `年.月` の形式です。同じ月に複数回リリースする場合は `.1`、`.2` と付けていきます。
- `sources.lock.json` には各配布物のバージョン、URL、SHA-256 を固定します。
  ライセンス文書も上流リポジトリの完全なコミット ID と SHA-256 で固定し、
  ダウンロード URL には `main`、`master`、`latest` を使いません。
- `manifest.json` の `platforms.<platform>` に、各 OS の `mpv_version` と `mpv_commit` を記録します。
  Windows（shinchiro）と Linux（pkgforge-dev）では mpv のコミットが異なる場合があるため、
  リリースノートでも OS ごとにバージョンとコミットを明記します。

プレーヤー内の更新ツールは新しいバージョンを検出し、ユーザーの確認後にパッケージ全体を
ダウンロードします。SHA-256 を検証し、現在のインストール先と同じ階層にある作業用フォルダーに展開してから、
`user/` の設定パッチを再適用します。mpv の終了を待ち、トランザクション方式でフォルダーを入れ替えます。
以前のバージョンには `.previous` が付き、メニューから元に戻せます。
更新の際は毎回、新しい PlayKit を丸ごとインストールします。古いインストール先に差分パッチは適用しません。

`enabled=no` にすると、スクリプトはネットワーク通信を行わず、更新ツールも起動しません。
更新チェックを残したままインストールだけを無効にする場合は `install_enabled=no` を指定します。
ユーザー設定は、設定項目ごとの操作を表すパッチとして `portable_config/user/patches/` に保存されます
（スキーマ 2 の行単位の操作は `v2/` 内）。公式設定が新しいものに入れ替わると、
パッチは自動で再適用されます。通常の更新では手動で適用する必要はありません。

パッチを編集した場合も、プレーヤーを再起動すると変更を自動検出して再適用します。
起動時にメディアをまだ読み込んでいない場合は、新しい設定を読み込むために 1 度だけ自動で再起動します。
すでにメディアを読み込んでいる場合は、再生を中断しないように手動での再起動を促す通知だけを表示します。
`auto_repair=no` で自動修復を、`auto_repair_relaunch=no` で自動再起動を無効にできます。
メニューの「設定パッチを再適用」は、編集したパッチをすぐに反映したい場合や手動で設定を移行する場合に使います。
詳しくは[自動更新](docs/updater.md)と[ユーザー設定パッチ](docs/user-patches.md)をご覧ください。

更新チェックには GitHub の公開 API を使い、最新のリリース情報を取得します。
今後リポジトリが非公開になった場合、認証なしでのチェックは失敗し、ログだけが記録されます。
その場合も、メニューの「リリースページを開く」から最新リリースのページに移動できます。

## リポジトリの構成

```text
config/
  common/            両 OS 共通の mpv 設定、キー割り当て、標準メニュー、プロファイル、script-opts
  windows/           Windows 用の設定
  linux/             Linux 用の設定
  umpv/              単一起動ランチャー umpv の設定（Windows は名前付きパイプ、Linux はソケット）
scripts/local/       独自に作成または書き直した Lua スクリプト（ビルド時に scripts/ 直下へコピー）
installer/           Windows 用のインストール、アンインストール、umpv 登録スクリプト（任意）と Linux 用の予約領域
installer/modes/     クリーン、テスト、ベンチマークの各モード用ランチャー
updater/             更新チェック用 Lua スクリプトと Rust 製の更新ツール・umpv（updater/helper/）
manifests/           上流の配布元、配布物の選択ルール、インストールルール
sources.lock.json    現在固定している上流のバージョンとハッシュ
build/               バージョン解決、ダウンロード、展開、組み立て、パッケージ作成、検証、リリース用ツール
tests/               単体テストとスモークテスト用の素材
docs/                アーキテクチャ、上流、更新チェック、ライセンスの扱いに関する資料
.github/workflows/   月次チェック、両 OS 向けビルド、リリース
```

## ローカルビルド

Python 3.11 以上、7-Zip、Rust 1.85 以上（Cargo を含む）が必要です。
Linux では AppImage の展開に `squashfs-tools` も必要です。
Windows では `SEVEN_ZIP_PATH` で `7z.exe` のパスを指定できます。
Linux の配布版は `x86_64-unknown-linux-musl` 向けに静的リンクするため、
事前に `rustup target add x86_64-unknown-linux-musl` を実行し、`musl-tools` をインストールしてください。

```sh
python -m pip install -r requirements.txt

# 0. Rust 製の更新ツールと umpv をビルドする（Windows では playkit-updater.exe と umpv.exe を生成）
python -m build.helper --platform windows-x64

# 1. 上流のバージョンを解決してロックファイルを書き出す（リポジトリの既存の sources.lock.json も使用可能）
python -m build.resolve --output sources.lock.json

# 2. ダウンロードして検証する
python -m build.fetch --lock sources.lock.json --work .work --platform windows-x64

# 3. パッケージの構成ファイルを組み立てる
python -m build.assemble \
  --platform windows-x64 \
  --version 2026.11 \
  --lock sources.lock.json \
  --work .work \
  --out dist/stage/windows-x64 \
  --repository 100pangci/mpv_PlayKit_TLS

# 4. スモークテスト、パッケージ作成、検証を行う
python -m build.smoke --stage dist/stage/windows-x64 --platform windows-x64
python -m build.package --stage dist/stage/windows-x64 --platform windows-x64 --version 2026.11 --out-dir dist
python -m build.verify --stage dist/stage/windows-x64 --platform windows-x64 --version 2026.11
python -m build.verify --asset dist/mpv-PlayKit-2026.11-windows-x64.zip --platform windows-x64 --version 2026.11
```

`build.assemble` は既定で `dist/updater/<プラットフォーム>/` から更新ツールと `umpv` を取得します。
出力先を変更した場合は、`--helper` と `--umpv` でそれぞれのファイルを指定してください。
Linux 向けにビルドする場合は `windows-x64` を `linux-x64` に置き換え、
最後のコマンドの `.zip` を `.tar.gz` に変更します。
PowerShell では行末の `\` をバッククォートに置き換え、必要に応じて次の環境変数を設定してください。

```powershell
$env:SEVEN_ZIP_PATH = "D:\Software\7-Zip\7z.exe"
```

Linux の AppImage の展開には `unsquashfs` を使用します。
見つからない場合は、ビルドスクリプトが AppImage 自体の `--appimage-extract` を試します。
FUSE がない環境では GitHub Actions の Ubuntu ランナーの利用をお勧めします。

## リリースとメンテナンス

- 自動実行では、`Monthly update` ワークフローが cron のスケジュールに従って動作します。
- 手動で強制リリースするには、`Actions` → `Monthly update` → `Run workflow` で `force` にチェックを入れます。
- 公開せずビルドだけを行う場合は [Build](.github/workflows/build.yml) を実行します。
  両 OS 向けのビルドと検証の結果はログで確認できます。
  ワークフローはリリース工程で使うために `dist/out` を Actions のキャッシュに保存します。
  実行ページからプレーヤーを直接ダウンロードすることはできません。
- 新しい上流バージョンに固定する場合は、`build.resolve` を実行して新しい `sources.lock.json` を生成し、
  コミットしてください。次回のチェックでロックファイルやビルドの入力内容の変更が検出され、ビルドが始まります。

リリース前には、必須ファイルの有無、禁止パス（ベース版のファイル、未宣言のシェーダー、
VapourSynth、モデル、自己更新用または yt-dlp ダウンロード用のフック）、
`update-check` が通信の許可を確認する順序、アーカイブの最上位フォルダーと SHA-256 を検査します。
更新ツールと umpv についても、`playkit-inventory.json`、`.playkit/state.json`、
helper と umpv のバージョン・サイズ・SHA-256、Linux での実行権限を検証します。
1 項目でも検証に失敗した場合は公開を中止します。

## ライセンス

- 本リポジトリ独自のコードには **GPL-3.0-or-later** を適用します。
  [LICENSE](LICENSE) をご覧ください。著作権、サードパーティ製コンポーネントとの区分、
  GPL に基づくソースコードの提供については [NOTICE](NOTICE) に記載しています。
- サードパーティ製コンポーネントには各配布元のライセンスがそのまま適用されます。
  ビルド時にライセンス文書をパッケージ内の `licenses/` にダウンロードします。
  一覧は [THIRD_PARTY.md](THIRD_PARTY.md) をご覧ください。本プロジェクトが各ライセンスを変更することはありません。
- ベース版の監査と旧 PlayKit の資料の扱いについては [LICENSE_PROVENANCE.md](LICENSE_PROVENANCE.md) をご覧ください。
- ライセンス上の問題が解決していない旧 PlayKit の Lua ファイルは本リポジトリに含めておらず、
  本プロジェクトがその利用を許諾することもありません。採用した GLSL シェーダーは、
  作者または開発元の特定のコミットからのみダウンロードし、ファイルごとに SHA-256 とライセンスを記録します。
  モデルの重みが CC BY-NC のものや、出所が不明なシェーダーは取り込みません。

## ドキュメント

- [アーキテクチャとビルドの流れ](docs/architecture.md)
- [上流の配布元と更新ルール](docs/upstreams.md)
- [プレーヤー内の更新チェック機能](docs/update-checker.md)
- [自動更新とトランザクション方式のインストール](docs/updater.md)
- [ユーザー設定パッチ](docs/user-patches.md)
- [単一起動ランチャー umpv](docs/umpv.md)
- [Lua スクリプトの取り扱い一覧](docs/lua-disposition.md)
- [ベース版の監査概要](docs/baseline-audit.md)

---

<p align="center"><a href="https://github.com/100pangci">100pangci</a> &nbsp; · &nbsp; <a href="#project-top">↑ mpv_PlayKit_TLS</a></p>
