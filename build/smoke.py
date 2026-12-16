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


def run_test(command: list[str | Path], *, cwd: Path, timeout: int, env: dict[str, str] | None = None) -> str:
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
    return output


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
