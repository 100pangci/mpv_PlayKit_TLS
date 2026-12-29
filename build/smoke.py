from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from .common import PLATFORM_OS, ROOT, fail, log, run_cli

FATAL_PATTERNS = re.compile(
    r"(Error parsing option|Failed to parse|script error|Lua error|"
    r"Error loading (?:Lua )?script|"
    r"Could not open|Failed to open|Traceback|No such file or directory)",
    re.IGNORECASE,
)


def run_test(
    command: list[str | Path],
    *,
    cwd: Path,
    timeout: int,
    env: dict[str, str] | None = None,
    required_output: str | None = None,
) -> str:
    log("smoke: " + " ".join(str(part) for part in command))
    process = subprocess.run(
        [str(part) for part in command],
        cwd=str(cwd),
        encoding="utf-8",
        errors="replace",
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout,
        env=env,
    )
    output = (process.stdout or "") + (process.stderr or "")
    if process.returncode != 0:
        fail(f"smoke command failed ({process.returncode}): {command}\n{output[-8000:]}")
    match = FATAL_PATTERNS.search(output)
    if match:
        fail(f"smoke output contains a fatal-looking message ({match.group(0)}):\n{output[-8000:]}")
    if required_output and required_output not in output:
        fail(
            f"smoke command did not print required success marker {required_output!r}:\n"
            f"{output[-8000:]}"
        )
    return output


def write_window_video(path: Path) -> None:
    """Write a small seekable Y4M clip with real duration for windowed smoke."""
    width, height = 160, 90
    frames = []
    for index in range(90):
        y = 40 + (index % 6) * 30
        frame = (
            b"FRAME\n"
            + bytes([y]) * (width * height)
            + bytes([128]) * ((width // 2) * (height // 2))
            + bytes([128]) * ((width // 2) * (height // 2))
        )
        frames.append(frame)
    header = f"YUV4MPEG2 W{width} H{height} F30:1 Ip A1:1 C420jpeg\n".encode("ascii")
    path.write_bytes(header + b"".join(frames))


def smoke_languages(
    player: list[str | Path], *, stage: Path, home: Path, platform: str, timeout: int,
    env: dict[str, str], options: list[str],
) -> None:
    # Work on a copy: the tests actually save preferences and emulate patched
    # menus. A second --config-dir also overrides the Linux launcher default.
    cfg = home / "portable_config"
    shutil.copytree(stage / "portable_config", cfg)
    tests = ROOT / "tests/lua"
    isolated = [
        *player, f"--config-dir={cfg}",
        *(opt for opt in options if not opt.startswith("--frames=")),
        "--idle=yes", "--pause", "--keep-open=yes", "--msg-level=all=info",
    ]
    runtime = {**env, "PLAYKIT_TEST_CONFIG": str(cfg), "PLAYKIT_TEST_ROOT": str(ROOT)}
    for test, marker in (("test_language", "LOCALE_OK"), ("test_local_ui", "LOCAL_UI_SMOKE_OK"),
                         ("test_inspector", "INSPECTOR_OK")):
        run_test([*isolated, "--load-scripts=no", f"--script={tests / (test + '.lua')}"],
                 cwd=home, env=runtime, timeout=timeout, required_output=marker)
        log(marker)

    first, second = home / "工具.y4m", home / "播放.y4m"
    write_window_video(first)
    shutil.copyfile(first, second)
    for code in ("en", "zh-Hans", "zh-Hant", "ja"):
        run_test([*isolated, "--load-scripts=no", f"--script-opts-append=playkit-language={code}",
                  f"--script={tests / 'smoke_eisa.lua'}", first],
                 cwd=home, env=runtime, timeout=timeout, required_output=f"EISA_LANGUAGE_OK {code}")

    with (cfg / "input.conf").open("a", encoding="utf-8") as handle:
        handle.write('\n# show-text "custom" #! 工具 > 播放\n')
    menu = cfg / "menu.conf"
    text = menu.read_text(encoding="utf-8").replace("退出mpv (&Q)", '工具\tshow-text "custom"\n退出mpv (&Q)')
    menu.write_text(text, encoding="utf-8", newline="\n")
    with (cfg / "scripts/uosc/main.lua").open("a", encoding="utf-8") as handle:
        handle.write("\ndofile(" + json.dumps((tests / "smoke_language.lua").as_posix(), ensure_ascii=False) + ")\n")

    def exercise(override: str, expected: str, mode: str, save: str = "",
                 locale: str = "C.UTF-8", preferred: str = "") -> None:
        params = [f"--script-opts-append=playkit-language={override}"] if override else []
        session = {**runtime, "PLAYKIT_EXPECT": expected, "PLAYKIT_MODE": mode,
                   "LC_ALL": locale, "LANGUAGE": preferred}
        session.pop("PLAYKIT_LC_MESSAGES", None)
        if save:
            session["PLAYKIT_CHOOSE"] = save
        else:
            session.pop("PLAYKIT_CHOOSE", None)
        output = run_test([*isolated, *params, first, second], cwd=home, env=session, timeout=timeout,
                          required_output="MENU_LANGUAGE_OK")
        log(next(line for line in output.splitlines() if "MENU_LANGUAGE_OK" in line))

    preference = cfg / "user/data/language.txt"
    exercise("", "system", "auto")
    if platform == "linux-x64":
        exercise("", "ja", "auto", locale="ja_JP.UTF-8")
        exercise("", "zh-Hans", "auto", locale="zh_CN.UTF-8")
        exercise("", "zh-Hant", "auto", locale="de_DE.UTF-8", preferred="fr:zh_HK:en")
        exercise("", "en", "auto", preferred="ja")
    if preference.exists():
        fail("automatic detection wrote a preference")
    for code in ("zh-Hans", "zh-Hant", "ja", "en"):
        exercise(code, code, code, "ja" if code == "en" else "")
    exercise("", "ja", "ja")
    exercise("auto", "system", "auto")
    exercise("zh-Hant", "zh-Hant", "zh-Hant")
    exercise("", "ja", "ja", "auto")
    exercise("", "system", "auto")
    if preference.read_text(encoding="utf-8").strip() != "auto":
        fail("restoring automatic mode failed")
    preference.unlink()
    exercise("", "system", "auto")
    if preference.exists():
        fail("automatic detection recreated a deleted preference")


def smoke_history(player, *, stage: Path, home: Path, env: dict[str, str],
                  options: list[str], timeout: int) -> None:
    cfg = home / "history-config"
    shutil.copytree(stage / "portable_config", cfg)
    tests = ROOT / "tests/lua"
    probe = (tests / "smoke_history_probe.lua").read_bytes()
    for name in ("SimpleHistory.lua", "SimpleBookmark.lua"):
        with (cfg / "scripts" / name).open("ab") as script:
            script.write(b"\n" + probe)
    for code in ("en", "zh-Hans", "zh-Hant", "ja"):
        isolated = home / ("history-" + code)
        isolated.mkdir()
        video = isolated / "privacy.y4m"
        write_window_video(video)
        marker = f"HISTORY_PRIVACY_OK {code}"
        run_test(
            [*player, f"--config-dir={cfg}", *(opt for opt in options if not opt.startswith("--frames=")),
             "--pause", "--keep-open=yes", "--start=1", "--msg-level=all=info",
             f"--watch-later-dir={isolated / 'resume'}",
             f"--script-opts-append=playkit-language={code}",
             "--script-opts-append=SimpleHistory-log_file=privacy.log",
             "--script-opts-append=SimpleBookmark-log_file=manual.log",
             f"--script={tests / 'smoke_history.lua'}", video],
            cwd=isolated, timeout=timeout, env={**env, "HOME": str(isolated)}, required_output=marker,
        )
        if (isolated / "privacy.log").read_bytes():
            fail("privacy mode recorded an entry on shutdown")
        log(marker)


def smoke_touch(
    player: list[str | Path],
    *,
    stage: Path,
    platform: str,
    home: Path,
    timeout: int,
    env: dict[str, str],
) -> None:
    if platform != "windows-x64":
        return
    mpv = stage / "mpv.exe"
    module_dir = stage / "portable_config" / "scripts" / "uosc" / "lib" / "playkit_touch"
    if not module_dir.is_dir():
        fail(f"Windows touch module directory missing: {module_dir}")

    # 1. Drive the production packaged Lua modules with the fake clock/mpv
    # environment inside the real packaged mpv Lua runtime.
    replay_env = {
        **env,
        "PLAYKIT_TEST_ROOT": str(ROOT),
        "PLAYKIT_TOUCH_MODULE_DIR": str(module_dir),
        "PLAYKIT_TEST_CONFIG": str(stage / "portable_config"),
    }
    replay = run_test(
        [
            mpv, "--no-config", "--vo=null", "--no-audio", "--force-window=no",
            "--load-scripts=no", "--idle=yes",
            f"--script={ROOT / 'tests' / 'lua' / 'test_touch.lua'}",
            "--msg-level=all=info",
        ],
        cwd=stage, timeout=timeout, env=replay_env,
        required_output="touch Lua tests passed",
    )
    marker_line = next(
        (line for line in replay.splitlines() if "touch Lua tests passed" in line),
        "touch Lua replay ok",
    )
    log(marker_line)

    real_config_options = [
        "--no-save-position-on-quit",
        "--script-opts-append=update-check-enabled=no",
        f"--script-opts-append=save_global_props-file={home / 'saved-props.json'}",
        f"--script-opts-append=thumbfast-cache_dir={home / 'thumbfast'}",
        "--script-opts-append=SimpleHistory-log_path=/:var%HOME%",
        "--script-opts-append=SimpleBookmark-log_path=/:var%HOME%",
        f"--watch-later-dir={home / 'watch_later'}",
        f"--icc-cache-dir={home / 'icc'}",
        f"--gpu-shader-cache-dir={home / 'shader'}",
    ]

    # 2. Real packaged uosc + adapter load in the packaged mpv; verify runtime
    # input option initialization/readback, disable/enable fallback and no
    # Lua errors.
    output = run_test(
        [
            mpv, f"--config-dir={stage / 'portable_config'}",
            "--vo=null", "--ao=null", "--force-window=no", "--idle=yes",
            *real_config_options,
            f"--script={ROOT / 'tests' / 'lua' / 'smoke_touch_runtime.lua'}",
            "--msg-level=all=info",
        ],
        cwd=stage, timeout=timeout, env=env,
        required_output="TOUCH_RUNTIME_SMOKE_OK",
    )
    log("touch runtime uosc smoke ok")
    if "TOUCH_RUNTIME_SMOKE_FAIL" in output:
        fail(f"touch runtime smoke reported failure:\n{output[-4000:]}")

    # 3. Real Windows window + seekable video: confirms OSD dimensions,
    # windowed native-touch option readback, seek and adapter status.
    sample = home / "window-touch-test.y4m"
    write_window_video(sample)
    subtitles = sample.with_suffix(".srt")
    subtitles.write_text("1\n00:00:00,000 --> 00:00:02,900\nPlayKit subtitles\n\n", encoding="ascii")
    shots = home / "gesture-captures"
    shots.mkdir()
    output = run_test(
        [
            mpv, f"--config-dir={stage / 'portable_config'}",
            "--vo=gpu-next", "--no-audio", "--force-window=yes",
            "--keep-open=yes", "--pause", *real_config_options,
            "--sub-auto=no", f"--sub-file={subtitles}", "--sid=1", "--sub-visibility=yes",
            f"--screenshot-directory={shots}", "--screenshot-template=touch-%04n", "--screenshot-format=png",
            f"--script={ROOT / 'tests' / 'lua' / 'smoke_touch_window.lua'}",
            "--msg-level=all=info",
            sample,
        ],
        cwd=stage, timeout=timeout, env=env,
        required_output="TOUCH_WINDOW_SMOKE_OK",
    )
    captures = sorted(shots.glob("touch-*.png"))
    if len(captures) != 4:
        fail(f"expected four gesture test screenshots, got {len(captures)}")
    video, sub, video_again, sub_again = [path.read_bytes() for path in captures]
    if not video or not sub or video == sub:
        fail("subtitle and clean screenshot modes did not produce distinct images")
    if video != video_again or sub != sub_again:
        fail("changing OSD altered screenshots of the same paused frame")
    log("touch real-window video, screenshot modes and paused frame steps ok")
    if "TOUCH_WINDOW_SMOKE_FAIL" in output:
        fail(f"touch window smoke reported failure:\n{output[-4000:]}")

    # Real mouse/keyboard dispatch and window state, with both capture
    # destinations and the burst queue outside the stage and user's Desktop.
    captures_dir = home / "controls"
    captures_dir.mkdir()
    control_config = home / "control-config"
    shutil.copytree(stage / "portable_config", control_config)
    run_test(
        [
            mpv, f"--config-dir={control_config}", "--vo=gpu-next", "--no-audio", "--force-window=yes",
            "--keep-open=yes", "--pause", "--border=yes", "--ontop=no", "--geometry=960x540",
            *real_config_options, "--script-opts-append=playkit-language=ja",
            f"--screenshot-directory={captures_dir}",
            f"--script-opts-append=screenshot_tools-directory={captures_dir}",
            "--script-opts-append=screenshot_tools-queue_file=~~/user/control-queue.jsonl",
            "--script-opts-append=screenshot_tools-burst_count=12",
            "--script-opts-append=screenshot_tools-burst_interval=0.2",
            f"--script={ROOT / 'tests/lua/smoke_controls.lua'}", "--msg-level=all=info", sample,
        ],
        cwd=home, timeout=timeout, env=env, required_output="CONTROLS_OK",
    )
    log("right-click menu, keyboard, PiP and burst cancellation ok")


def smoke_thumbnail(
    player: list[str | Path], *, stage: Path, home: Path, timeout: int, env: dict[str, str]
) -> None:
    # Use distinct colors to prove the worker seeks instead of returning the old frame.
    def yuv_frame(y: int, u: int, v: int) -> bytes:
        return b"FRAME\n" + bytes([y]) * (32 * 18) + bytes([u]) * (16 * 9) + bytes([v]) * (16 * 9)

    sample = home / "thumbnail.y4m"
    sample.write_bytes(
        b"YUV4MPEG2 W32 H18 F1:1 Ip A1:1 C420jpeg\n"
        + yuv_frame(81, 90, 240) * 2 + yuv_frame(145, 54, 34) * 2 + yuv_frame(41, 240, 110) * 2
    )
    cache = home / "thumbnail-cache"
    cache.mkdir()
    output = run_test(
        [
            *player, "--vo=null", "--no-audio", "--no-ytdl", "--pause", "--keep-open=yes",
            "--no-save-position-on-quit", "--force-window=no", "--load-scripts=no",
            f"--script={stage / 'portable_config/scripts/thumbfast.lua'}",
            f"--script={ROOT / 'tests/lua/smoke_thumbfast.lua'}",
            f"--script-opts-append=thumbfast-cache_dir={cache}",
            "--script-opts-append=thumbfast-min_duration=0",
            "--script-opts-append=thumbfast-precise=2", "--msg-level=thumbfast=v", sample,
        ],
        cwd=stage, timeout=timeout, env=env,
    )
    if output.count("starting thumbnail worker") != 1:
        fail("thumbnail requests did not reuse a single worker")
    previews = sorted(cache.glob("*.bgra.json"))
    if len(previews) != 3:
        fail(f"expected three cached previews, found {len(previews)}")
    for preview, expected_channel in zip(previews, (2, 1, 0)):
        meta = json.loads(preview.read_text(encoding="utf-8"))
        width, height, stride = (meta[key] for key in ("w", "h", "stride"))
        pixels = preview.with_suffix("").read_bytes()
        if width < 1 or height < 1 or stride < width * 4 or len(pixels) != stride * height:
            fail("thumbnail dimensions do not match cached BGRA data")
        for offset in range(0, len(pixels), stride):
            if pixels[offset + 3 : offset + width * 4 : 4] != b"\xff" * width:
                fail("thumbnail is not opaque BGRA; it would appear black over the timeline background")
        if pixels[expected_channel] < 128 or pixels[:3].index(max(pixels[:3])) != expected_channel:
            fail(f"thumbnail does not contain the expected test frame: {preview.name}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Run platform smoke tests on an assembled tree")
    parser.add_argument("--stage", type=Path, required=True)
    parser.add_argument("--platform", required=True, choices=sorted(PLATFORM_OS))
    parser.add_argument("--timeout", type=int, default=90)
    args = parser.parse_args(argv)

    stage = args.stage.resolve()
    sample = ROOT / "tests" / "assets" / "1x1.png"
    if not sample.is_file():
        fail(f"missing test image: {sample}")

    with tempfile.TemporaryDirectory(prefix="playkit-smoke-") as temporary:
        home = Path(temporary)
        # SimpleHistory/SimpleBookmark write under user/data relative to the
        # configured log_path.  The package ships this directory with a README
        # placeholder; mirror it here because the smoke run redirects log_path
        # to the temporary HOME.
        (home / "user" / "data").mkdir(parents=True)
        env = {
            **os.environ,
            "HOME": str(home),
            "XDG_CONFIG_HOME": str(home / ".config"),
            "XDG_CACHE_HOME": str(home / ".cache"),
            "XDG_DATA_HOME": str(home / ".local" / "share"),
            "LC_ALL": "C.UTF-8",
        }
        env.pop("DISPLAY", None)
        env.pop("WAYLAND_DISPLAY", None)

        runtime_options = [
            "--vo=null",
            "--ao=null",
            "--frames=1",
            "--keep-open=no",
            "--idle=no",
            "--force-window=no",
            "--save-position-on-quit=no",
            "--script-opts-append=update-check-enabled=no",
            f"--script-opts-append=save_global_props-file={home / 'saved-props.json'}",
            f"--script-opts-append=thumbfast-cache_dir={home / 'thumbfast'}",
            "--script-opts-append=SimpleHistory-log_path=/:var%HOME%",
            "--script-opts-append=SimpleBookmark-log_path=/:var%HOME%",
            f"--watch-later-dir={home / 'watch_later'}",
            f"--icc-cache-dir={home / 'icc'}",
            f"--gpu-shader-cache-dir={home / 'shader'}",
            "--msg-level=all=warn",
        ]

        if args.platform == "windows-x64":
            run_test(
                ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                 "-File", ROOT / "tests" / "smoke_in_place.ps1", "-Stage", stage, "-Work", home],
                cwd=stage, timeout=args.timeout, env=env,
                required_output="in-place installer smoke passed",
            )
            mpv = stage / "mpv.exe"
            ytdlp = stage / "yt-dlp.exe"
            player = [mpv, f"--config-dir={stage / 'portable_config'}"]
            version = run_test([mpv, "--version"], cwd=stage, timeout=args.timeout, env=env)
        elif args.platform == "linux-x64":
            launcher = stage / "mpv-playkit"
            ytdlp = stage / "yt-dlp"
            player = [launcher]
            version = run_test([launcher, "--version"], cwd=stage, timeout=args.timeout, env=env)
            # thumbfast decodes frames with the AppImage's inner mpv binary,
            # not through the launcher.  Verify that entry point works on its
            # own so timeline thumbnails cannot fail silently.
            inner_mpv = stage / "mpv" / "bin" / "mpv"
            if not inner_mpv.is_file():
                fail(f"thumbfast helper binary is missing: {inner_mpv}")
            inner_version = run_test(
                [inner_mpv, "--no-config", "--version"],
                cwd=stage,
                timeout=args.timeout,
                env=env,
            )
            log(
                inner_version.splitlines()[0]
                if inner_version.splitlines()
                else "inner mpv --version"
            )
        else:
            fail(f"unknown platform: {args.platform}")

        log(version.partition(" Copyright")[0].splitlines()[0] if version else "mpv --version")
        run_test([*player, *runtime_options, sample], cwd=stage, timeout=args.timeout, env=env)
        smoke_languages(player, stage=stage, home=home, platform=args.platform,
                        timeout=args.timeout, env=env, options=runtime_options)
        smoke_history(player, stage=stage, home=home, env=env, options=runtime_options,
                      timeout=args.timeout)
        # Exercise the packaged Lua with controlled timers, media and worker
        # responses. No live update or shutdown of an installed player.
        for language in ("en", "zh-Hans", "zh-Hant", "ja"):
            run_test(
                [
                    *player, *runtime_options, "--load-scripts=no",
                    f"--script-opts-append=playkit-language={language}",
                    f"--script={ROOT / 'tests/lua/smoke_update_check.lua'}", sample,
                ],
                cwd=stage, timeout=args.timeout, env=env,
            )
        smoke_thumbnail(player, stage=stage, home=home, timeout=args.timeout, env=env)
        smoke_touch(player, stage=stage, platform=args.platform, home=home, timeout=args.timeout, env=env)
        if args.platform == "linux-x64":
            portable = stage / "portable_config"
            if (portable / "scripts" / "uosc" / "lib" / "playkit_touch").exists():
                fail("Linux package must not contain the Windows touch module directory")
            if (portable / "script-opts" / "playkit_touch.conf").exists():
                fail("Linux package must not contain playkit_touch.conf")

        ytdlp_version = run_test([ytdlp, "--version"], cwd=stage, timeout=args.timeout, env=env)
        log(f"yt-dlp {ytdlp_version.strip().splitlines()[0] if ytdlp_version.strip() else '--version ok'}")

        # The updater is a separate native executable.  Running --version
        # proves its static runtime and DLL dependencies are satisfied before
        # it is shipped to users.
        updater = stage / "updater" / (
            "playkit-updater.exe" if args.platform == "windows-x64" else "playkit-updater"
        )
        if not updater.is_file():
            fail(f"updater helper is missing: {updater}")
        updater_version = run_test([updater, "--version"], cwd=stage, timeout=args.timeout, env=env)
        if "playkit-updater" not in updater_version:
            fail(f"unexpected updater version output: {updater_version!r}")
        log(updater_version.strip().splitlines()[0])

        # umpv is the single-instance launcher.  --version must start cleanly;
        # on Windows the release binary uses the GUI subsystem, so its output
        # may be empty even though the exit status is zero.
        umpv = stage / ("umpv.exe" if args.platform == "windows-x64" else "umpv")
        if not umpv.is_file():
            fail(f"umpv launcher is missing: {umpv}")
        umpv_version = run_test([umpv, "--version"], cwd=stage, timeout=args.timeout, env=env)
        if args.platform == "linux-x64" and "umpv" not in umpv_version:
            fail(f"unexpected umpv version output: {umpv_version!r}")
        log(umpv_version.strip().splitlines()[0] if umpv_version.strip() else "umpv --version ok")
    log(f"smoke tests passed for {args.platform}")
    return 0


if __name__ == "__main__":
    run_cli(main)
