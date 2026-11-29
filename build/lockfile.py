from __future__ import annotations

import argparse
import re
from pathlib import Path

from .common import fail, log, read_json, run_cli, sha256_file
from .upstream import lock_hash

SHA256 = re.compile(r"[0-9a-f]{64}")


def content_hash(path: Path) -> str:
    """Hash only the locked components, ignoring `generated_at`/`inputs_hash`.

    CI keys the download cache with this so a re-resolve that changes nothing
    but the timestamp still reuses the downloaded upstream assets.  The file
    hash is still the source of truth when a workflow passes an explicit
    candidate lock; this value only decides cache reuse.
    """
    if not path.is_file():
        fail(f"missing lock file: {path}")
    return lock_hash(read_json(path))


def verify_lock_file(path: Path, expected_sha256: str) -> str:
    """Verify that a lock file is valid JSON with the expected exact bytes."""
    expected = str(expected_sha256 or "").strip().lower()
    if not SHA256.fullmatch(expected):
        fail(f"invalid expected sha256: {expected_sha256!r}")
    if not path.is_file():
        fail(f"missing lock file: {path}")
    read_json(path)
    actual = sha256_file(path)
    if actual != expected:
        fail(f"{path}: sha256 {actual} does not match the expected candidate lock {expected}")
    return actual


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify that sources.lock.json is exactly the candidate lock built in this run"
    )
    parser.add_argument("--lock", type=Path, required=True)
    parser.add_argument("--sha256", default=None, help="expected exact file sha256 (candidate lock)")
    parser.add_argument(
        "--content-hash",
        action="store_true",
        help="print the component-only lock hash used as the download cache key",
    )
    args = parser.parse_args(argv)

    if args.content_hash:
        print(content_hash(args.lock))
        return 0
    if not args.sha256:
        parser.error("--sha256 is required unless --content-hash is given")
    actual = verify_lock_file(args.lock, args.sha256)
    log(f"verified {args.lock} sha256={actual}")
    return 0


if __name__ == "__main__":
    run_cli(main)
