from __future__ import annotations

import json
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

from .common import (
    BuildError,
    canonical_hash,
    fail,
    license_scope_for,
    log,
    scoped_license_fields,
    sha256_bytes,
)

API_ROOT = "https://api.github.com"
RAW_ROOT = "https://raw.githubusercontent.com"
USER_AGENT = "mpv-PlayKit-build/1.0"
FULL_COMMIT = re.compile(r"[0-9a-f]{40}")


class GitHubNotFound(RuntimeError):
    pass


def github_token() -> str:
    return os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""


def github_headers(accept: str = "application/vnd.github+json") -> dict[str, str]:
    headers = {
        "Accept": accept,
        "User-Agent": USER_AGENT,
        "X-GitHub-Api-Version": "2022-11-28",
    }
    token = github_token()
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


RETRYABLE_STATUS = frozenset({429, 500, 502, 503, 504})


def github_request(
    url: str,
    *,
    accept: str = "application/vnd.github+json",
    timeout: int = 60,
    retries: int = 4,
) -> bytes:
    """Fetch a GitHub API URL, retrying transient failures.

    A single 5xx or connection reset in CI previously aborted the whole build.
    Only transient conditions are retried: 404 stays a `GitHubNotFound` and the
    other 4xx responses stay fatal because repeating them cannot help.
    """
    last_error: Exception | None = None
    for attempt in range(1, retries + 1):
        request = urllib.request.Request(url, headers=github_headers(accept))
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return response.read()
        except urllib.error.HTTPError as exc:
            body = exc.read(2000).decode("utf-8", errors="replace")
            if exc.code == 404:
                raise GitHubNotFound(f"GitHub 404: {url}\n{body}") from exc
            error: Exception = BuildError(f"GitHub HTTP {exc.code} for {url}\n{body}")
            if exc.code not in RETRYABLE_STATUS:
                raise error from exc
            last_error = error
        except urllib.error.URLError as exc:
            last_error = BuildError(f"GitHub request failed for {url}: {exc}")
        except TimeoutError as exc:
            last_error = BuildError(f"GitHub request timed out for {url}: {exc}")
        if attempt < retries:
            time.sleep(attempt * 2)
    assert last_error is not None
    raise last_error


def github_json(url: str) -> Any:
    return json.loads(github_request(url).decode("utf-8"))


def get_release(repository: str, mode: str, tag: str | None = None) -> dict[str, Any]:
    if mode == "latest":
        url = f"{API_ROOT}/repos/{repository}/releases/latest"
    elif mode == "tag":
        if not tag:
            fail(f"{repository}: release.mode=tag requires release.tag")
        url = f"{API_ROOT}/repos/{repository}/releases/tags/{urllib.parse.quote(tag, safe='')}"
    else:
        fail(f"{repository}: unsupported release mode {mode!r}")
    release = github_json(url)
    if not isinstance(release, dict) or "tag_name" not in release:
        fail(f"{repository}: release response is invalid")
    return release


def list_releases(repository: str, per_page: int = 100) -> list[dict[str, Any]]:
    url = f"{API_ROOT}/repos/{repository}/releases?per_page={per_page}"
    releases = github_json(url)
    if not isinstance(releases, list):
        fail(f"{repository}: release list response is invalid")
    return releases


def latest_commit(repository: str) -> tuple[str, str]:
    """Return the default-branch HEAD commit and its committer date.

    The returned commit is a full SHA.  Callers update their manifest pin to
    this commit; no branch name is ever written into the lock or package.
    """
    commits = github_json(f"{API_ROOT}/repos/{repository}/commits?per_page=1")
    if not isinstance(commits, list) or not commits:
        fail(f"{repository}: empty commit list")
    entry = commits[0]
    commit = entry.get("sha") if isinstance(entry, dict) else None
    if not isinstance(commit, str) or not FULL_COMMIT.fullmatch(commit):
        fail(f"{repository}: latest commit response is invalid")
    committer = ((entry.get("commit") or {}).get("committer") or {})
    date = str(committer.get("date") or "")[:10]
    return commit, date


def latest_tag_commit(repository: str) -> tuple[str, str]:
    """Return the newest non-prerelease release tag and its full commit."""
    release = get_release(repository, "latest")
    tag = str(release.get("tag_name") or "")
    if not tag:
        fail(f"{repository}: latest release has no tag")
    return resolve_commit(repository, tag), tag


def download_asset_bytes(asset: dict[str, Any]) -> bytes:
    """Download a release asset through the API so private repos work."""
    url = asset.get("url")
    if not url:
        fail("asset has no API URL")
    return github_request(url, accept="application/octet-stream")


def resolve_commit(
    repository: str,
    ref: str,
    cache: dict[tuple[str, str], str] | None = None,
) -> str:
    """Resolve a tag, branch or short commit to a full commit SHA.

    Every license text is pinned this way so neither sources.lock.json nor a
    shipped download URL can contain a floating branch name.
    """
    if not ref:
        fail(f"{repository}: cannot resolve an empty ref")
    key = (repository, ref)
    if cache is not None and key in cache:
        return cache[key]
    if FULL_COMMIT.fullmatch(ref):
        commit = ref
    else:
        data = github_json(
            f"{API_ROOT}/repos/{repository}/commits/{urllib.parse.quote(ref, safe='')}"
        )
        commit = data.get("sha") if isinstance(data, dict) else None
        if not isinstance(commit, str) or not FULL_COMMIT.fullmatch(commit):
            fail(f"{repository}: could not resolve {ref!r} to a full commit")
    if cache is not None:
        cache[key] = commit
    return commit


def raw_url(repository: str, commit: str, path: str) -> str:
    # Upstream paths such as AiUpscale's "mpv user shaders/" contain spaces.
    # Percent-encode the path so urllib accepts it while keeping the repository
    # and commit untouched.
    encoded = urllib.parse.quote(path.lstrip("/"), safe="/")
    return f"{RAW_ROOT}/{repository}/{commit}/{encoded}"


def download_raw(
    url: str,
    *,
    timeout: int = 60,
    retries: int = 3,
    limit: int = 2 * 1024 * 1024,
) -> bytes:
    """Download a small immutable file (license text) from raw.githubusercontent."""
    last_error: Exception | None = None
    for attempt in range(1, retries + 1):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(request, timeout=timeout) as response:
                payload = response.read(limit + 1)
            if not payload:
                raise BuildError(f"empty response: {url}")
            if len(payload) > limit:
                raise BuildError(f"response exceeds {limit} bytes: {url}")
            return payload
        except Exception as exc:  # noqa: BLE001 - retried below
            last_error = exc
            if attempt < retries:
                time.sleep(attempt)
    raise BuildError(f"failed to download {url}: {last_error}")


class StrictFormat(dict[str, Any]):
    def __missing__(self, key: str) -> str:
        raise BuildError(f"template references missing value {key!r}")


def render(template: str, context: dict[str, Any]) -> str:
    if not template:
        return ""
    try:
        return template.format_map(StrictFormat(context))
    except BuildError:
        raise
    except (KeyError, ValueError) as exc:
        raise BuildError(f"could not render template {template!r}: {exc}") from exc


def resolve_license_files(
    license_info: dict[str, Any],
    context: dict[str, Any],
    *,
    identifier: str,
    commit_cache: dict[tuple[str, str], str] | None,
    license_cache: dict[str, bytes] | None,
) -> list[dict[str, Any]]:
    license_files = []
    for item in license_info.get("files", []):
        license_repository = str(item["repository"])
        license_ref = render(item["ref"], context)
        pinned_commit = resolve_commit(license_repository, license_ref, commit_cache)
        source_path = str(item.get("source_path") or item["path"])
        url = raw_url(license_repository, pinned_commit, source_path)
        if license_cache is not None and url in license_cache:
            payload = license_cache[url]
        else:
            log(f"pinning license {identifier}/{item['path']} at {pinned_commit}")
            payload = download_raw(url)
            if license_cache is not None:
                license_cache[url] = payload
        entry = {
            "path": item["path"],
            "license": item.get("license"),
            "repository": license_repository,
            "commit": pinned_commit,
            "source_path": source_path,
            "url": url,
            "sha256": sha256_bytes(payload),
            "size": len(payload),
        }
        scope = license_scope_for(license_info, item.get("license"))
        if scope:
            entry["scope"] = scope
        license_files.append(entry)
    return license_files


def shader_lock_fields(
    component: dict[str, Any],
    license_files: list[dict[str, Any]],
    embedded: list[dict[str, Any]],
) -> dict[str, Any]:
    """Carry shader provenance and model licensing into the lock.

    Model weights are not a separate downloadable asset for these shaders: they
    are embedded in the GLSL/.hook file or in the release asset.  The lock
    therefore records the model declaration plus a content hash for every file
    that contains the weights, and resolves the declared model licence to the
    exact upstream commit and SHA-256 already pinned for that license text.
    """
    result: dict[str, Any] = {}
    for key in ("family", "status", "derived_from"):
        value = component.get(key)
        if value:
            result[key] = value
    model = component.get("model")
    if model:
        locked_model = dict(model)
        license_path = str(model.get("license_path") or "")
        match = next(
            (item for item in license_files if item.get("path") == license_path),
            None,
        )
        if match is None:
            fail(
                f"{component['id']}: model license_path {license_path!r} "
                "was not resolved from license.files"
            )
        locked_model["license_file"] = {
            key: match.get(key)
            for key in (
                "path",
                "license",
                "repository",
                "commit",
                "source_path",
                "url",
                "sha256",
                "size",
            )
            if match.get(key) is not None
        }
        locked_model["embedded_in"] = embedded
        result["model"] = locked_model
    return result


def resolve_raw_component(
    component: dict[str, Any],
    *,
    commit_cache: dict[tuple[str, str], str] | None = None,
    license_cache: dict[str, bytes] | None = None,
) -> dict[str, Any]:
    """Resolve shader-style raw files pinned by one repository commit.

    The manifest already carries each file's SHA-256.  Resolving downloads the
    immutable raw URL through the commit (never a branch) and fails closed if
    the content does not match, so a moved tag cannot silently change a build.
    """
    identifier = component["id"]
    repository = str(component["upstream"])
    ref = str(component["ref"])
    commit = resolve_commit(repository, ref, commit_cache)
    context: dict[str, Any] = {
        "repository": repository,
        "ref": ref,
        "commit": commit,
        "version": component.get("version", ""),
    }
    version = render(component.get("version", ""), context) or ref

    files = []
    for item in component.get("files", []):
        source = str(item["source"])
        target = str(item["target"])
        expected = str(item["sha256"]).lower()
        url = raw_url(repository, commit, source)
        log(f"pinning raw file {identifier}/{target} at {commit}")
        payload = download_raw(url, limit=8 * 1024 * 1024)
        actual = sha256_bytes(payload)
        if actual != expected:
            fail(
                f"{identifier}: raw file {source} sha256 mismatch: "
                f"expected {expected}, got {actual}"
            )
        files.append(
            {
                "source": source,
                "target": target,
                "license": item.get("license"),
                "url": url,
                "sha256": actual,
                "size": len(payload),
            }
        )

    license_info = component["license"]
    license_files = resolve_license_files(
        license_info,
        context,
        identifier=identifier,
        commit_cache=commit_cache,
        license_cache=license_cache,
    )
    locked = {
        "id": identifier,
        "kind": "raw-files",
        "platforms": component.get("platforms", "all"),
        "upstream": repository,
        "ref": ref,
        "version": version,
        "commit": commit,
        "files": files,
        "license": {
            "spdx": license_info.get("spdx"),
            "files": license_files,
            **scoped_license_fields(license_info),
        },
        **shader_lock_fields(
            component,
            license_files,
            [
                {"path": item["target"], "sha256": item["sha256"]}
                for item in files
            ],
        ),
    }
    log(f"resolved {identifier}: {version} <- {repository}@{commit} ({len(files)} files)")
    return locked


def resolve_component(
    component: dict[str, Any],
    *,
    commit_cache: dict[tuple[str, str], str] | None = None,
    license_cache: dict[str, bytes] | None = None,
) -> dict[str, Any]:
    if component.get("kind") == "raw-files":
        return resolve_raw_component(
            component,
            commit_cache=commit_cache,
            license_cache=license_cache,
        )
    identifier = component["id"]
    repository = component["upstream"]
    release_config = component.get("release") or {}
    mode = release_config.get("mode", "latest")
    release = get_release(repository, mode, release_config.get("tag"))
    release_tag = str(release["tag_name"])

    pattern = re.compile(component["asset"]["pattern"])
    matches = [asset for asset in release.get("assets", []) if pattern.match(str(asset.get("name", "")))]
    if len(matches) != 1:
        names = ", ".join(str(asset.get("name")) for asset in release.get("assets", []))
        raise BuildError(
            f"{identifier}: expected exactly one asset matching {pattern.pattern!r} "
            f"in {repository}@{release_tag}, found {len(matches)}. Assets: {names}"
        )
    asset = matches[0]
    asset_name = str(asset["name"])
    match = pattern.match(asset_name)
    assert match is not None
    # Optional capture groups render as empty strings. Unknown placeholders
    # still raise so template typos stay fatal.
    groups = {key: value or "" for key, value in match.groupdict().items()}

    context: dict[str, Any] = {
        "release_tag": release_tag,
        "asset_name": asset_name,
        "repository": repository,
        **groups,
    }
    version = render(component["asset"]["version"], context)
    commit_ref = render(component["asset"].get("commit", ""), context) or None
    commit = None
    if commit_ref:
        commit_repository = component["asset"].get("commit_repository")
        commit = (
            resolve_commit(commit_repository, commit_ref, commit_cache)
            if commit_repository
            else commit_ref
        )
        # License templates can reuse the resolved commit, including when the
        # asset name contains a tag instead of a commit hash.
        context["commit"] = commit

    license_info = component["license"]
    license_files = resolve_license_files(
        license_info,
        context,
        identifier=identifier,
        commit_cache=commit_cache,
        license_cache=license_cache,
    )

    digest = asset.get("digest")
    sha256 = None
    if isinstance(digest, str) and digest.startswith("sha256:"):
        sha256 = digest.split(":", 1)[1].lower()
        if not re.fullmatch(r"[0-9a-f]{64}", sha256):
            fail(f"{identifier}: invalid sha256 digest {digest!r}")

    browser_url = asset.get("browser_download_url")
    locked = {
        "id": identifier,
        "kind": component.get("kind", "binary"),
        "platforms": component.get("platforms", "all"),
        "upstream": repository,
        "release_mode": mode,
        "release_tag": release_tag,
        "release_url": release.get("html_url"),
        "published_at": release.get("published_at"),
        "version": version,
        "commit": commit,
        "asset_name": asset_name,
        "asset_id": asset.get("id"),
        "api_url": asset.get("url"),
        "url": browser_url,
        "sha256": sha256,
        "size": asset.get("size"),
        "license": {
            "spdx": license_info.get("spdx"),
            "files": license_files,
            **scoped_license_fields(license_info),
        },
    }
    if component.get("provides"):
        # Marks the component that provides the player for a platform, so the
        # release manifest can state the exact mpv version/commit per platform.
        locked["provides"] = str(component["provides"])
    if not locked["sha256"]:
        # Older GitHub Enterprise instances may not expose asset digests.  Fall
        # back to downloading once so the lock stays complete and reproducible.
        api_url = locked.get("api_url")
        if not api_url:
            fail(f"{identifier}: asset has no digest and no API URL")
        log(f"{identifier}: digest missing, downloading asset to compute sha256")
        payload = github_request(api_url, accept="application/octet-stream", timeout=180)
        locked["sha256"] = sha256_bytes(payload)
        locked["size"] = len(payload)
    locked.update(
        shader_lock_fields(
            component,
            license_files,
            [{"path": asset_name, "sha256": locked["sha256"]}],
        )
    )
    log(f"resolved {identifier}: {version} <- {repository}@{release_tag} / {asset_name}")
    return locked


def build_lock(
    repository: str,
    components: dict[str, dict[str, Any]],
    generated_at: str,
) -> dict[str, Any]:
    commit_cache: dict[tuple[str, str], str] = {}
    license_cache: dict[str, bytes] = {}
    resolved = {
        identifier: resolve_component(
            component,
            commit_cache=commit_cache,
            license_cache=license_cache,
        )
        for identifier, component in sorted(components.items())
    }
    return {
        "schema": 1,
        "generated_at": generated_at,
        "repository": repository,
        "components": resolved,
    }


def lock_content(lock: dict[str, Any]) -> dict[str, Any]:
    return {"components": lock.get("components", {})}


def lock_hash(lock: dict[str, Any]) -> str:
    return canonical_hash(lock_content(lock))


def component_summary(lock: dict[str, Any]) -> dict[str, Any]:
    summary: dict[str, Any] = {}
    for identifier, component in sorted(lock.get("components", {}).items()):
        entry = {
            "version": component.get("version"),
            "commit": component.get("commit"),
            "upstream": component.get("upstream"),
            "release_tag": component.get("release_tag"),
            "release_url": component.get("release_url"),
            "asset_name": component.get("asset_name"),
            "sha256": component.get("sha256"),
            "license": (component.get("license") or {}).get("spdx"),
        }
        if component.get("family"):
            entry["family"] = component["family"]
        if component.get("status"):
            entry["license_status"] = component["status"]
        model = component.get("model")
        if isinstance(model, dict):
            entry["model_license"] = model.get("license_spdx")
        if component.get("kind") == "raw-files":
            entry["kind"] = "raw-files"
            entry["files"] = [
                {"path": item.get("target"), "sha256": item.get("sha256")}
                for item in component.get("files", [])
            ]
        summary[identifier] = entry
    return summary
