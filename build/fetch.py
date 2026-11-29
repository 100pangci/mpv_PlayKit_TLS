from __future__ import annotations

import argparse
import hashlib
import os
import re
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

from .common import (
    DEFAULT_LOCK,
    BuildError,
    fail,
    human_size,
    log,
    read_json,
    run_cli,
    sha256_file,
    write_json,
)
from .upstream import FULL_COMMIT

USER_AGENT = "mpv-PlayKit-build/1.0"
# Status codes worth a second attempt: rate limits and gateway/upstream errors.
# A 404/410 means the asset is gone for good and is never retried.
TRANSIENT_STATUS = frozenset({408, 425, 429, 500, 502, 503, 504})


def safe_name(value: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9_.-]+", "_", value)
    return cleaned or "unknown"


def selected(component: dict[str, Any], platform: str | None) -> bool:
    if platform is None:
        return True
    platforms = component.get("platforms", "all")
    return platforms == "all" or platform in platforms


def download(url: str, destination: Path, *, timeout: int = 180, retries: int = 3) -> tuple[str, int]:
    if not url:
        fail(f"no download URL for {destination}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    last_error: Exception | None = None
    for attempt in range(1, retries + 1):
        temporary = destination.with_suffix(destination.suffix + f".part{attempt}")
        try:
            request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
            digest = hashlib.sha256()
            size = 0
            with urllib.request.urlopen(request, timeout=timeout) as response, temporary.open("wb") as handle:
                while True:
                    block = response.read(1024 * 1024)
                    if not block:
                        break
                    digest.update(block)
                    handle.write(block)
                    size += len(block)
            if size < 32:
                raise BuildError(f"downloaded file is suspiciously small ({size} bytes): {url}")
            os.replace(temporary, destination)
            return digest.hexdigest(), size
        except urllib.error.HTTPError as exc:
            last_error = exc
            _discard(temporary)
            if exc.code in (404, 410):
                # The asset is gone, not temporarily unavailable.  Retrying
                # cannot help; fail with an actionable message instead.
                raise BuildError(
                    f"upstream asset no longer exists ({exc.code}): {url}\n"
                    "The lock names a file the upstream deleted or overwrote. "
                    "Re-resolve the component (python -m build.resolve --only <id>) "
                    "and pin an immutable release."
                ) from exc
            if exc.code not in TRANSIENT_STATUS:
                raise BuildError(f"failed to download {url}: {exc}") from exc
        except Exception as exc:  # noqa: BLE001 - retried below
            last_error = exc
            _discard(temporary)
        if attempt < retries:
            wait = attempt * 2
            log(f"download failed (attempt {attempt}/{retries}), retrying in {wait}s: {last_error}")
            time.sleep(wait)
    raise BuildError(f"failed to download {url}: {last_error}")


def _discard(path: Path) -> None:
    try:
        path.unlink(missing_ok=True)
    except OSError:
        pass


def fetch_license_files(component: dict[str, Any], work: Path, version_dir: str) -> list[dict[str, Any]]:
    identifier = component["id"]
    license_entries = []
    for item in (component.get("license") or {}).get("files", []):
        relative = Path(item["path"])
        if relative.is_absolute() or ".." in relative.parts:
            fail(f"{identifier}: unsafe license path {relative}")
        # A lock entry must pin the license text to a full commit and hash.
        # Refuse to build from an old/unpinned lock instead of downloading a
        # floating branch.
        expected_license = item.get("sha256")
        pinned_commit = str(item.get("commit") or "")
        if not expected_license or not FULL_COMMIT.fullmatch(pinned_commit):
            fail(
                f"{identifier}: license {relative} is not pinned to a commit and sha256; "
                "regenerate sources.lock.json"
            )
        if f"/{pinned_commit}/" not in item.get("url", ""):
            fail(f"{identifier}: license {relative} URL does not use its pinned commit")
        license_dest = work / "licenses" / identifier / version_dir / relative
        log(f"fetching license {identifier}/{relative} @ {pinned_commit}")
        license_hash, license_size = download(item["url"], license_dest)
        if license_hash != expected_license:
            license_dest.unlink(missing_ok=True)
            fail(
                f"{identifier}: license {relative} sha256 mismatch: "
                f"expected {expected_license}, got {license_hash}"
            )
        license_entries.append(
            {
                "path": str(relative).replace("\\", "/"),
                "local_path": str(license_dest.relative_to(work)).replace("\\", "/"),
                "license": item.get("license"),
                "repository": item.get("repository"),
                "commit": pinned_commit,
                "source_path": item.get("source_path"),
                "scope": item.get("scope"),
                "url": item["url"],
                "sha256": license_hash,
                "size": license_size,
            }
        )
    return license_entries


def fetch_raw_component(component: dict[str, Any], work: Path) -> dict[str, Any]:
    identifier = component["id"]
    commit = str(component.get("commit") or "")
    if not FULL_COMMIT.fullmatch(commit):
        fail(f"{identifier}: raw-files component is not pinned to a full commit")
    version_dir = safe_name(str(component.get("version") or component.get("ref") or "unknown"))
    files = []
    for item in component.get("files", []):
        target = str(item.get("target") or "")
        relative = Path(target)
        if not target or relative.is_absolute() or ".." in relative.parts:
            fail(f"{identifier}: unsafe raw file target {target!r}")
        expected = str(item.get("sha256") or "")
        if not FULL_COMMIT.fullmatch(commit) or not expected:
            fail(f"{identifier}: raw file {target} has no pinned sha256")
        if not item.get("url") or f"/{commit}/" not in item["url"]:
            fail(f"{identifier}: raw file {target} URL does not use its pinned commit")
        destination = work / "downloads" / identifier / relative
        if destination.is_file() and sha256_file(destination) == expected:
            log(f"cached {identifier}/{target}: {human_size(destination.stat().st_size)}")
            actual, size = expected, destination.stat().st_size
        else:
            log(f"fetching {identifier}/{target}: {item['url']}")
            actual, size = download(item["url"], destination)
            if actual != expected:
                destination.unlink(missing_ok=True)
                fail(
                    f"{identifier}: raw file {target} sha256 mismatch: "
                    f"expected {expected}, got {actual}"
                )
        files.append(
            {
                "source": item.get("source"),
                "target": target,
                "local_path": str(destination.relative_to(work)).replace("\\", "/"),
                "license": item.get("license"),
                "url": item["url"],
                "sha256": actual,
                "size": size,
            }
        )
    return {
        "id": identifier,
        "kind": "raw-files",
        "version": component.get("version"),
        "ref": component.get("ref"),
        "commit": commit,
        "files": files,
        "license_files": fetch_license_files(component, work, version_dir),
    }


def fetch_component(component: dict[str, Any], work: Path) -> dict[str, Any]:
    if component.get("kind") == "raw-files":
        return fetch_raw_component(component, work)
    identifier = component["id"]
    asset_name = component["asset_name"]
    destination = work / "downloads" / identifier / asset_name
    expected = component.get("sha256")
    if destination.is_file() and expected and sha256_file(destination) == expected:
        log(f"cached {identifier}: {destination.name} ({human_size(destination.stat().st_size)})")
        actual, size = expected, destination.stat().st_size
    else:
        log(f"fetching {identifier}: {component.get('url')}")
        actual, size = download(component["url"], destination)
        if expected and actual != expected:
            destination.unlink(missing_ok=True)
            fail(f"{identifier}: sha256 mismatch: expected {expected}, got {actual}")
        if not expected:
            log(f"{identifier}: no digest in lock; recorded {actual}")

    version_dir = safe_name(str(component.get("version") or component.get("release_tag") or "unknown"))
    return {
        "id": identifier,
        "asset_name": asset_name,
        "asset_path": str(destination.relative_to(work)).replace("\\", "/"),
        "sha256": actual,
        "size": size,
        "version": component.get("version"),
        "release_tag": component.get("release_tag"),
        "license_files": fetch_license_files(component, work, version_dir),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Download and verify locked upstream assets")
    parser.add_argument("--lock", type=Path, default=DEFAULT_LOCK)
    parser.add_argument("--work", type=Path, default=Path(".work"))
    parser.add_argument("--platform", default=None)
    parser.add_argument("--timeout", type=int, default=180)
    args = parser.parse_args(argv)

    lock = read_json(args.lock)
    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    fetched: dict[str, Any] = {}
    for identifier, component in sorted(lock.get("components", {}).items()):
        if not selected(component, args.platform):
            continue
        fetched[identifier] = fetch_component(component, work)
    output = work / "fetched.json"
    write_json(output, {"schema": 1, "components": fetched})
    log(f"fetched {len(fetched)} components -> {output}")
    return 0


if __name__ == "__main__":
    run_cli(main)
