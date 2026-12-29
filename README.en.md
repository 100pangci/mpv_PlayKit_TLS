# mpv PlayKit TLS

<a name="project-top"></a>

[简体中文](README.md) · [繁體中文](README.zh-Hant.md) · **English** · [日本語](README.ja.md)

<p align="center"><img src=".github/readme-banner.svg" width="100%" alt="Media / Windows + Linux — A portable cinema"></p>

<p align="center"><a href="#guide-1">Origins and credits</a> &nbsp; · &nbsp; <a href="#guide-2">Download and setup</a> &nbsp; · &nbsp; <a href="#guide-3">Playback features</a> &nbsp; · &nbsp; <a href="#guide-4">Update policy</a></p>

mpv PlayKit TLS is a portable distribution of mpv for Windows x64 and Linux x64.
This repository contains the configuration, original Lua scripts, platform-specific
code, build tools and definitions of upstream sources. The build downloads and
verifies third-party files such as mpv, yt-dlp, uosc and fonts directly from
upstream. These files stay out of the repository.

The goal is to match the experience of `mpv-lazy-20260510.exe`, apart from its
VapourSynth and AI filters. That includes the uosc interface and menus, the full
set of keyboard shortcuts, timeline thumbnails, saved properties, statistics,
the console, profiles, screenshots, online playback via yt-dlp and in-player
update checks. Original implementations or official upstream scripts replace
all legacy PlayKit Lua scripts. The project excludes code of unclear origin.

The distribution includes the following components and features.

- mpv from shinchiro on Windows and the pkgforge-dev AppImage on Linux
- yt-dlp
- uosc and the LXGW WenKai Mono Lite font. Both platforms use automatic UI
  scaling and the [interface language patch](docs/i18n.md). Windows also
  includes touch modules and a touch integration patch.
- Player configuration, profiles, keyboard shortcuts, menus and original local scripts
- Native Windows touch controls for handhelds and touchscreens. Swipe horizontally
  to preview a seek from the first touch, use controls and menus by touch, double-tap,
  press and hold for temporary speed changes, pinch and pan with two fingers, or lock
  touch input. Mouse or touchpad input restores desktop controls automatically.
  This feature is exclusive to Windows. See [docs/windows-touch.md](docs/windows-touch.md).
- GLSL shaders downloaded from their original upstream sources and verified during
  the build, including Anime4K v4/GAN, ACNet/ARNet, ArtCNN, CuNNy, AiUpscale,
  NNEDI3/RAVU, CfL, JointBilateral, PixelClipper, AN3223 nlmeans/guided/hdeband,
  Adaptive sharpen and FSRCNNX. The per-file audit in `docs/shader-license-audit.md`
  records licenses for code and for models or data separately.
- `umpv`, a single-instance launcher written in Rust. Open multiple files in one
  mpv window using the same launcher code on Windows and Linux.
- Playback history and bookmarks with SimpleHistory and SimpleBookmark, pinned
  to a specific upstream commit at build time. Records live in the user layer
  and survive updates and rollbacks.
- Original screenshot tools for choosing capture modes, cropping a region,
  taking a burst of screenshots and stitching images together
- An original picture-in-picture implementation that resizes the window into
  a corner and restores its full previous state
- On-demand dynamic cropping with `dynamic-crop.lua` (MIT) from a pinned
  revision of [Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts)
- Clean, test and benchmark launchers in `installer/modes/` for isolating
  configuration problems and measuring performance
- In-player updates with a Rust updater that handles downloads, verification,
  configuration patches and transactional replacement
- A user configuration layer in `portable_config/user/` whose patches are
  reapplied automatically during updates
- Monthly checks, builds and releases through GitHub Actions

The distribution excludes VapourSynth, CUDA, TensorRT, DirectML and opaque
model files. It also excludes shaders with redistribution restrictions or
unclear licensing. Examples include Ani4Kv2/AniSD models under CC BY-NC 4.0,
AnimeJaNai under CC BY-NC-SA 4.0, and k7, QCOM, ESPCN, LUT and Shadertoy
assets of uncertain origin or permission. These files stay out of the
repository and the builds. The AI shaders that do ship embed their weights in
GLSL or `.hook` files. Model sources and licenses are documented separately.

<a name="guide-1"></a>

## Origins and credits

This project grew out of [hooke007/mpv_PlayKit](https://github.com/hooke007/mpv_PlayKit)
and was rebuilt using `mpv-lazy-20260510` as its baseline. Thank you to hooke007,
the original author, for the work and for sharing it as open source.

The baseline served as a reference for features and configuration structure.
No legacy PlayKit Lua scripts were copied into this repository. Each selected
feature uses an original implementation or the official upstream version.
See `docs/lua-disposition.md` and `LICENSE_PROVENANCE.md` for a feature-by-feature
account.

Playback history and bookmarks use SimpleHistory and SimpleBookmark from
[Eisa01/mpv-scripts](https://github.com/Eisa01/mpv-scripts), copyright
Eisa AlAwadhi, under BSD-2-Clause. The full license ships in
`licenses/eisa01-mpv-scripts/LICENSE`. The build verifies the original files
before applying the [list and message translation patch](docs/history-i18n.md).
The log format and groups remain compatible.

Dynamic cropping uses `dynamic-crop.lua` (MIT) directly from
[Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts), the original
upstream source of the script of the same name in dyphire/mpv-config.
The build downloads a pinned commit and verifies its SHA-256 digest.
The full license ships in `licenses/ashyni-dynamic-crop/LICENSE`.
The screenshot tools and picture-in-picture feature were developed for this project.

Community configurations including [dyphire/mpv-config](https://github.com/dyphire/mpv-config)
also informed the choice of features. We traced the dynamic cropping script
back to Ashyni/mpv-scripts. Thank you to these projects and their authors for
sharing their work.

<a name="guide-2"></a>

## Download and setup

Download a package from <https://github.com/100pangci/mpv_PlayKit_TLS/releases>.

- **Windows** — Extract `mpv-PlayKit-<version>-windows-x64.zip` and double-click `mpv.exe`.
  For an in-place installation, move the extracted folder to its permanent location
  and double-click `installer\windows\install.cmd`. The installer uses the player in
  that folder. It can create Start menu and desktop shortcuts, add context menu
  entries and register the player under **Open with** for the current user.
  No administrator privileges are required. See [installer/README.md](installer/README.md).

  For single-instance playback, open media files with `umpv.exe` in the package
  root or run `installer\windows\umpv-register.cmd` to add `umpv.exe` to **Open with**.
  See [docs/umpv.md](docs/umpv.md).
- **Linux** — Extract `mpv-PlayKit-<version>-linux-x64.tar.gz` and run the following
  command in a terminal.

  ```sh
  ./mpv-PlayKit-<version>-linux-x64/mpv-playkit
  ```

  The Linux installer in `installer/linux/` is a placeholder for future work.

The complete configuration lives in `portable_config/`. The package contains
the original third-party license texts under `licenses/`. Each file's source
and SHA-256 digest appear in `licenses/INDEX.json`.

### Interface language

Both portable packages include Simplified Chinese (简体中文), Traditional Chinese
(繁體中文), English and Japanese (日本語). By default, mpv checks the current
user's display language at each launch and falls back to English if no language
matches. Right-click or use touch to open the menu, then choose **Tools → Language**.
The native menu, available with `Ctrl+right-click`, offers the same choice.
A check mark indicates the setting in use for this session. The detected language
appears next to Auto. Restart mpv when convenient to apply a change. Switching
languages leaves playback, audio track preferences, subtitles and online subtitle
search preferences untouched.

A command-line option takes precedence over a saved preference, followed by
the system display language and finally English.
`--script-opts-append=playkit-language=ja` selects Japanese for one launch.
Valid choices are `auto`, `zh-Hans`, `zh-Hant`, `en` and `ja`. Passing `auto` on
the command line ignores the saved preference for that session.
To restore automatic detection, choose **Use system language / Auto** or delete
`portable_config/user/data/language.txt`, then restart mpv.

**English quick start** — Right-click → **Tools → Language**. Look for **Language** even
in another locale. Choose **English** or **Auto**, then restart mpv. To start in English
once, run `mpv.exe --script-opts-append=playkit-language=en` (Linux uses `./mpv-playkit`).
Auto checks the current user's display language on every launch and falls back to English.

<a name="guide-3"></a>

## Playback features

### Native touch controls on Windows

The Windows x64 package enables native touch by default. The Linux package
contains no touch modules, listeners or configuration. The modules live in
`portable_config/scripts/uosc/lib/playkit_touch/`. They run inside uosc's Lua
environment, where a touch event can be handled using the actual positions
of the controls.

- With the controls hidden, swipe horizontally anywhere on the picture or the
  black bars to preview a position and seek precisely from the first gesture.
- Tap the picture to show larger uosc controls. You can drag the timeline,
  tap buttons and browse menus. The controls hide after about three seconds
  of inactivity. Timeline thumbnails remain visible while dragging when available.
- Double-tap the left or right third to skip backward or forward 10 seconds.
  Three or four consecutive taps skip 20 or 30 seconds. Double-tap the center
  to pause, or press and hold with one finger for temporary 2× playback.
- Swipe vertically on the left to adjust brightness or on the right to adjust
  volume. Use two fingers to pinch and pan, tap to pause or resume, or double-tap
  to reset. You can also lock touch input.
- Swipe right with two fingers to step forward frame by frame, or left to step
  backward. The touch overlay shows the direction and time to the millisecond.
  Playback stays paused when you lift your fingers.
- Tap with three fingers to capture the original frame without subtitles or
  with four fingers to include the current subtitles. Both captures exclude
  player controls and the on-screen display (OSD).

Windows 11 may intercept three- and four-finger gestures. Tap the picture to
show the controls, then **tap the camera above the lock on the left to capture
the original frame, or press and hold it to include subtitles**. This works
without changing system settings.

Moving, clicking or scrolling with a mouse or touchpad restores the original
mouse layout and bindings. The existing `osc=no` and `MBTN_LEFT ignore` settings,
double-click for fullscreen, right-click menu, Alt+mouse seeking and window
dragging, hover thumbnails, keyboard and gamepad controls all stay in place.

The main switch is `enabled=yes/no` in `portable_config/script-opts/playkit_touch.conf`.
Restart after changing it. Setting `enabled=no` restores the original input
handling. Keep personal settings in
`portable_config/user/patches/v2/script-opts/playkit_touch.conf.patch`.
Debug mode (`debug=yes`) applies to the current run only and records no media
paths or URLs. See [docs/windows-touch.md](docs/windows-touch.md) for the full
configuration, debug commands, tests and a checklist for hands-on verification
and rollback on a Lenovo Legion Go.

### Playback history and bookmarks

Playback history and bookmarks use `SimpleHistory` and `SimpleBookmark`
(BSD-2-Clause) from [Eisa01/mpv-scripts](https://github.com/Eisa01/mpv-scripts).
The build downloads both scripts at the commit pinned in `sources.lock.json`
and verifies their SHA-256 digests. PlayKit supplies option overrides and an
[interface translation patch](docs/history-i18n.md). Both scripts require
manual review before an upgrade. Updates and rollbacks preserve their data
in `portable_config/user/data/`.

| Shortcut | Action |
| --- | --- |
| `Ctrl+Alt+H` | Open playback history |
| `Ctrl+Alt+R` | Resume the last position recorded in history |
| `Alt+R` | Open the last file played |
| `Ctrl+Shift+I` or `Ctrl+Alt+I` | Toggle history privacy mode. History recording pauses while it is on. |
| `Ctrl+B` | Bookmark the current position |
| `Alt+B` | Bookmark the file without a timestamp |
| `B` | Open the bookmark list |
| `K` | List bookmarks with assigned keys |
| `Ctrl+Alt+1` | Add the selected entry in the bookmark list to **Favorites** |

Press `B` to open the bookmark list, select an entry with the up and down
arrow keys, then press `Ctrl+Alt+1`. The group name appears next to the entry.
Use the left and right arrow keys to cycle to the **Grouped** filter. Empty
filters are skipped. **Favorites** is the only group configured by default.
`K` still lists only bookmarks with assigned keys. `Ctrl+1` through `Ctrl+9`
still control shaders.

If another program has claimed the shortcuts, use **Navigate → Toggle history
privacy mode** in uosc or **History and bookmarks → Toggle history privacy mode**
in the native menu. Turning privacy mode on removes the current automatic
history entry. Turning it off restores the entry. Manual bookmarks and mpv's
own resume points are saved independently.

| Interface | Message when enabled | Message when disabled |
| --- | --- | --- |
| 简体中文 | 已开启历史隐私模式 | 已关闭历史隐私模式 |
| 繁體中文 | 已開啟播放記錄隱私模式 | 已關閉播放記錄隱私模式 |
| English | History privacy mode on | History privacy mode off |
| 日本語 | 履歴のプライバシーモードをオンにしました | 履歴のプライバシーモードをオフにしました |

To move or back up these records, quit mpv first. Copy `mpvHistory.log`
(history) and `mpvBookmark.log` (bookmarks) from `portable_config/user/data/`.
To troubleshoot shortcut conflicts, check [input.conf](config/common/input.conf)
for `Ctrl+Shift+I` and [SimpleHistory.conf](config/common/script-opts/SimpleHistory.conf)
for `Ctrl+Alt+I`.

SimpleHistory's automatic resume is disabled (`resume_option=none`). By default
mpv's `watch_later` restores the playback position once. To resume from history,
use the manual command in the table. Loading a bookmark also leaves watch-later
data untouched (`preserve_video_settings=no`), keeping position and property
restoration through `watch_later` and `save_global_props` independent.

The history list supports searching, deleting entries and jumping to a file.
Entries with invalid paths remain in the log. mpv reports an error if you open
one, and you can delete it from the list. The upstream scripts have no `enabled`
option. To disable one completely, remove or rename
`portable_config/scripts/SimpleHistory.lua` or `SimpleBookmark.lua`.
See the corresponding `script-opts` files and upstream documentation for list,
filter and privacy options.

### Screenshot tools

The screenshot tools are implemented in `scripts/local/screenshot_tools.lua`.
The native context menu also offers window captures with or without the OSD
under **Screenshots**.

| Shortcut | Action |
| --- | --- |
| `Ctrl+s` | Capture the frame with subtitles |
| `s` | Capture the original frame without subtitles or OSD |
| `Alt+s` | Capture the region defined by `region=x:y:w:h`, which can include the subtitle area |
| `Ctrl+Alt+s` | Take a burst of screenshots (five shots one second apart by default) |
| `Ctrl+Alt+t` | Stitch the latest burst into one long image |
| `Ctrl+Alt+c` | Cancel the current capture, burst or stitching job |

The capture modes are `video` (no subtitles or OSD), `subtitles` (subtitles
without OSD) and `window` (subtitles and OSD). Native screenshots, region
captures, bursts and stitched images go to the desktop (`~~desktop/`) by
default. The tools support PNG, JPG and WebP and use mpv's current
`screenshot-*` properties for quality. A region capture temporarily changes
`video-crop` and restores the previous value when finished.

The burst queue is stored in `portable_config/user/screenshot-tools/queue.jsonl`.
Stitching first tries a subprocess of the bundled mpv. If it is missing or
fails, the script looks for `ffmpeg` on PATH. If neither works, the script
reports a failure and leaves no partial image. Updates and rollbacks preserve
the burst queue and any existing `user/screenshots/` directory.
See `script-opts/screenshot_tools.conf` for options.

### Picture in picture

The project's `scripts/local/pip.lua` uses mpv's window properties exclusively,
so Windows and Linux share the same implementation without platform-specific
window APIs. Press `Alt+p` or select **Video → Picture in picture** in the native
menu to enter or leave this mode.

By default, the window moves to the bottom-right corner, resizes to 25% of
the screen width and leaves a 16-pixel margin. It temporarily stays on top
with its border hidden. On exit, the script restores the previous values of
`geometry`, `autofit`, `autofit-larger`, `autofit-smaller`, `window-scale`,
`window-maximized`, `keepaspect-window`, `border`, `ontop` and `fullscreen` in
reverse order. If the player was in fullscreen, it normally leaves fullscreen
first and returns to it when you exit picture in picture.

Set options in `script-opts/pip.conf`. They include `position` (one of four
corners), `width_percent`, `height_percent` (0 uses the video's aspect ratio),
`margin`, `min_width`, `ontop`, `border`, `exit_fullscreen`, `follow_display`
(reposition after display or DPI changes), `keep_on_new_file` (recalculate
size when switching videos) and `toggle_keybind` (defaults to `Alt+p`, or
leave it blank to use the menu). The script skips properties that fail to
apply or that the video output does not support, so the window can return
to its previous state. A Wayland compositor may ignore absolute positioning.
In that case the script still applies the size and always-on-top settings,
and the compositor decides where the window appears.

### Dynamic cropping

The build downloads `dynamic-crop.lua` (MIT) from
[Ashyni/mpv-scripts](https://github.com/Ashyni/mpv-scripts) at the commit
pinned in `sources.lock.json`, verifies its SHA-256 digest and installs it in
`portable_config/scripts/`. This repository keeps only the option overrides
in `script-opts/dynamic_crop.conf`. The default `mode=1` enables cropping on
demand. Loading the script alone adds no filter and leaves `video-crop` unchanged.

Press `Alt+c` or use **Video → Dynamic cropping** in the native menu. The
upstream `Shift+C` shortcut also works. The first toggle starts cropdetect
and applies the crop once the result stabilizes. The second removes the crop.
The third restores the last crop and resumes detection.

With `crop_method=1` the script uses mpv's `video-crop` property and adds
no filter to the user's `vf` chain. Toggling preserves GLSL shaders, subtitles
and existing `vf` filters. Detection requires `hwdec=no` or a `*-copy` mode. The default
`auto-copy` meets this requirement. See `dynamic_crop.conf` and the comments
at the top of the upstream script for `detect_limit`, `fast_change_timer`,
`ratio_timer`, `prevent_change_*` and other settings.

<a name="guide-4"></a>

## Update policy

GitHub Actions checks upstream sources at 05:17 UTC on the first day of
each month. The update follows a transactional process.

1. **Resolve** — Resolve the upstream components, generate a candidate
   `sources.lock.json` and upload it as a workflow artifact for this run.
2. **Build candidate** — The Windows and Linux jobs download the same candidate
   lock file and verify its SHA-256 digest before replacing `sources.lock.json`
   in each workspace. Each job then builds, smoke-tests, packages and verifies
   its platform's distribution.
3. **Verify** — All unit tests, both platforms' smoke tests, staging checks
   and archive checks must pass.
4. **Promote** — The candidate commit starts on a temporary branch. Only after
   all checks pass does the workflow fast-forward `main` to that commit.
   A failed verification leaves `main` unchanged.
5. **Release** — The release targets the final commit. The tag, the release
   manifest's `source_commit` and the `playkit-version.json` in each package
   all point to the same commit.

As a result, `sources.lock.json` on `main` always represents **the most recent
set of upstream components to pass a complete build and verification on both
platforms**. A failure at any step stops publication.

- If neither the upstream components nor the repository inputs have changed,
  the workflow skips publication. Use `force` in a manual run to publish anyway.
- Select `draft` when starting a monthly run manually to create a draft release.
  You can review the assets for both platforms and the release notes before
  publishing from the Releases page. Scheduled runs publish directly.
- Versions follow `year.month`. Additional releases in the same month use
  suffixes such as `.1` and `.2`.
- `sources.lock.json` pins the version, URL and SHA-256 digest of each upstream
  asset. License texts are also pinned to full upstream commit IDs and SHA-256
  digests. Download URLs avoid moving references such as `main`, `master` and `latest`.
- Each `platforms.<platform>` entry in `manifest.json` includes `mpv_version`
  and `mpv_commit`. Windows (shinchiro) and Linux (pkgforge-dev) may use
  different mpv commits. The release notes list them separately by platform.

The in-player updater checks for new versions. After you confirm, it downloads
the full package, verifies its SHA-256 digest, extracts it into a sibling
staging directory and reapplies configuration patches from `user/`. Once mpv
exits, the updater swaps directories in a transaction. The old installation
remains available as `.previous` for rollback from the menu. Every update
installs a complete new copy of PlayKit. The old installation receives no
incremental patches.

With `enabled=no`, the script makes no network requests and never starts the
updater. Use `install_enabled=no` to disable installation while keeping update
checks. Personal configuration is stored as semantic patches in
`portable_config/user/patches/`, with schema 2 line operations under `v2/`.
The updater replaces the official configuration and automatically reapplies
the patches. Normal updates require no manual intervention to apply patches.

After you edit a patch, restart the player to detect and reapply the change.
If no media has loaded at startup, mpv restarts once automatically to load the
new configuration. If media has already loaded, it prompts you to restart
manually so playback can continue. Use `auto_repair=no` to disable automatic
repair or `auto_repair_relaunch=no` to disable automatic restart. The
**Reapply configuration patches** menu item is useful for applying edits
immediately or migrating settings manually. See the
[updater guide](docs/updater.md) and [user configuration patches](docs/user-patches.md).

The checker reads the latest release through GitHub's public API. If the
repository becomes private, an anonymous check will fail and only write a
log entry. **Open release page** will still take you to the latest release page.

## Repository layout

```text
config/
  common/            Shared mpv settings, bindings, native menu, profiles and script options
  windows/           Windows-specific configuration
  linux/             Linux-specific configuration
  umpv/              Single-instance settings (Windows named pipe / Linux socket)
scripts/local/       Original or rewritten Lua scripts copied to the scripts/ root at build time
installer/           Optional Windows setup, removal and umpv registration, Linux installer stub
installer/modes/     Clean, test and benchmark launchers
updater/             Lua update checker and Rust updater/umpv (updater/helper/)
manifests/           Upstream sources, asset matching and installation rules
sources.lock.json    Pinned upstream versions and hashes
build/               Resolution, download, extraction, assembly, packaging, verification and release tools
tests/               Unit tests and smoke-test fixtures
docs/                Architecture, upstream sources, update checker and licensing notes
.github/workflows/   Monthly checks, builds for both platforms and releases
```

## Building locally

Install Python 3.11+, 7-Zip and Rust 1.85+ with Cargo. Linux also requires
`squashfs-tools` for AppImage extraction. On Windows you can set `SEVEN_ZIP_PATH`
to the path of `7z.exe`. Linux releases use static builds for
`x86_64-unknown-linux-musl`. First run `rustup target add x86_64-unknown-linux-musl`
and install `musl-tools`.

```sh
python -m pip install -r requirements.txt

# 0. Build the Rust updater and umpv (playkit-updater.exe and umpv.exe on Windows)
python -m build.helper --platform windows-x64

# 1. Resolve upstream sources and write the lock file, or use the existing sources.lock.json
python -m build.resolve --output sources.lock.json

# 2. Download and verify the inputs
python -m build.fetch --lock sources.lock.json --work .work --platform windows-x64

# 3. Assemble the package
python -m build.assemble \
  --platform windows-x64 \
  --version 2026.11 \
  --lock sources.lock.json \
  --work .work \
  --out dist/stage/windows-x64 \
  --repository 100pangci/mpv_PlayKit_TLS

# 4. Run smoke tests, package the build and verify it
python -m build.smoke --stage dist/stage/windows-x64 --platform windows-x64
python -m build.package --stage dist/stage/windows-x64 --platform windows-x64 --version 2026.11 --out-dir dist
python -m build.verify --stage dist/stage/windows-x64 --platform windows-x64 --version 2026.11
python -m build.verify --asset dist/mpv-PlayKit-2026.11-windows-x64.zip --platform windows-x64 --version 2026.11
```

By default, `build.assemble` looks for the updater and `umpv` in
`dist/updater/<platform>/`. If you use a custom output directory, pass the
paths to the two binaries with `--helper` and `--umpv`. To build for Linux,
replace `windows-x64` with `linux-x64` and change `.zip` to `.tar.gz` in the
final command. In PowerShell, replace the line continuation character `\`
with a backtick and set the following variable if needed.

```powershell
$env:SEVEN_ZIP_PATH = "D:\Software\7-Zip\7z.exe"
```

Linux AppImage extraction uses `unsquashfs`. If it is missing, the build script
tries the AppImage's own `--appimage-extract` option. For environments without
FUSE, we recommend the Ubuntu runner on GitHub Actions.

## Releases and maintenance

- **Scheduled releases** — The `Monthly update` workflow runs on a cron schedule.
- **Force a release** — Go to `Actions` → `Monthly update` → `Run workflow` and
  select `force`.
- **Build only** — Run [Build](.github/workflows/build.yml) to see build and
  verification results for both platforms in the logs. The workflow stores
  `dist/out` in the Actions cache for the release process. The run page has
  no player packages for direct download.
- **Pin a new upstream version** — Run `build.resolve` to generate a new
  `sources.lock.json` and commit it. A change in the lock file or build inputs
  triggers a build at the next check.

Before publishing, the workflow checks required files and rejects prohibited
paths, including baseline files, undeclared shaders, VapourSynth, models,
self-update hooks and yt-dlp download hooks. It checks that `update-check`
honors the network setting before any request, verifies the archive's top-level
directory and SHA-256 digest, and validates updater and umpv metadata. This
includes `playkit-inventory.json`, `.playkit/state.json`, the version, size and
SHA-256 digest of each binary, and executable permissions on Linux.
Every check must pass before publication.

## Licensing

- Original code in this repository is licensed under **GPL-3.0-or-later**.
  See [LICENSE](LICENSE). [NOTICE](NOTICE) covers copyright, the scope of
  third-party components and how to obtain source code under the GPL.
- Third-party components retain their upstream licenses. The build downloads
  the texts into `licenses/` in the package. See [THIRD_PARTY.md](THIRD_PARTY.md)
  for a summary. This project leaves those licenses unchanged.
- See [LICENSE_PROVENANCE.md](LICENSE_PROVENANCE.md) for the baseline audit and
  the handling of historical PlayKit material.
- This repository neither includes nor grants rights to legacy PlayKit Lua
  files with unresolved licensing. Selected GLSL shaders come only from
  pinned commits in the authors' or projects' upstream repositories. Each
  file has a recorded SHA-256 digest and license. Shaders with model weights
  under CC BY-NC or of unknown origin are excluded.

## Documentation

- [Architecture and build process](docs/architecture.md)
- [Upstream sources and update rules](docs/upstreams.md)
- [In-player update checker](docs/update-checker.md)
- [Automatic updates and transactional installation](docs/updater.md)
- [User configuration patches](docs/user-patches.md)
- [umpv single-instance launcher](docs/umpv.md)
- [Lua script inventory and implementation decisions](docs/lua-disposition.md)
- [Baseline audit summary](docs/baseline-audit.md)

---

<p align="center"><a href="https://github.com/100pangci">100pangci</a> &nbsp; · &nbsp; <a href="#project-top">↑ mpv_PlayKit_TLS</a></p>
