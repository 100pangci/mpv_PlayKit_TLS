from __future__ import annotations

import argparse
import json
import os
import re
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
        # Exercise the actual input dispatch with all packaged scripts present.
        # Use a fresh log, separate from the ordinary playback smoke above.
        run_test(
            [
                *player, *(opt for opt in runtime_options if not opt.startswith("--frames=")),
                "--pause", "--keep-open=yes", "--msg-level=all=info",
                "--script-opts-append=SimpleHistory-log_file=privacy.log",
                f"--script={ROOT / 'tests/lua/smoke_history.lua'}", sample,
            ],
            cwd=stage, timeout=args.timeout, env=env,
            required_output="HISTORY_PRIVACY_OK",
        )
        # Exercise the packaged Lua with controlled timers, media and worker
        # responses. No live update or shutdown of an installed player.
        run_test(
            [
                *player, *runtime_options, "--load-scripts=no",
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
