//! Release and package metadata, plus the SHA256SUMS verification chain.

use std::collections::{BTreeMap, HashMap};

use serde::Deserialize;

use crate::util::{
    compare_versions, is_safe_asset_name, is_sha256, is_valid_repository, Failure, Result,
};

pub const SUPPORTED_UPDATER_PROTOCOL: u32 = 1;
/// Newest patch schema this helper understands.  Schema 1 remains accepted so
/// an existing installation can upgrade through a bridge release.
pub const SUPPORTED_PATCH_SCHEMA: u32 = 2;
pub const MIN_PATCH_SCHEMA: u32 = 1;
pub const MAX_ARCHIVE_BYTES: u64 = 1024 * 1024 * 1024;
pub const MAX_METADATA_BYTES: u64 = 2 * 1024 * 1024;

#[derive(Debug, Clone, Deserialize)]
pub struct PlatformEntry {
    pub asset: String,
    pub sha256: String,
    pub size: u64,
    #[serde(default)]
    pub format: Option<String>,
    #[serde(default)]
    pub mpv_version: Option<String>,
    #[serde(default)]
    pub mpv_commit: Option<String>,
}

#[derive(Debug, Clone, Deserialize, Default)]
pub struct UpdaterBlock {
    #[serde(default)]
    pub protocol: Option<u32>,
    #[serde(default)]
    pub min_helper_version: Option<String>,
    #[serde(default)]
    pub patch_schema: Option<u32>,
    #[serde(default)]
    pub user_layer: Option<String>,
    #[serde(default)]
    pub state_dir: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ReleaseManifest {
    pub schema: u32,
    #[serde(rename = "playkit_version")]
    pub version: String,
    #[serde(default)]
    pub tag: Option<String>,
    #[serde(default)]
    pub repository: Option<String>,
    #[serde(default)]
    pub built_at: Option<String>,
    #[serde(default)]
    pub source_commit: Option<String>,
    #[serde(default)]
    pub inputs_hash: Option<String>,
    #[serde(default)]
    pub platforms: BTreeMap<String, PlatformEntry>,
    #[serde(default)]
    pub updater: Option<UpdaterBlock>,
}

impl ReleaseManifest {
    pub fn parse(data: &[u8]) -> Result<Self> {
        if data.len() as u64 > MAX_METADATA_BYTES {
            return Err(Failure::failed(
                "error.release_size",
                format!("manifest.json is {} bytes", data.len()),
            ));
        }
        let manifest: Self = serde_json::from_slice(data).map_err(|error| {
            Failure::failed("error.release_format", format!("manifest.json: {error}"))
        })?;
        manifest.validate()?;
        Ok(manifest)
    }

    fn validate(&self) -> Result<()> {
        if self.schema == 0 || self.schema > 2 {
            return Err(Failure::failed(
                "error.release_manual",
                format!("release manifest schema {}", self.schema),
            ));
        }
        if crate::util::version_parts(&self.version).is_none() {
            return Err(Failure::failed(
                "error.release_version",
                format!("version {:?}", self.version),
            ));
        }
        if let Some(tag) = &self.tag {
            if normalize_tag(tag) != self.version {
                return Err(Failure::failed(
                    "error.release_tag",
                    format!("tag {tag:?}, version {:?}", self.version),
                ));
            }
        }
        if let Some(repository) = &self.repository {
            if !is_valid_repository(repository) {
                return Err(Failure::failed(
                    "error.release_repo",
                    format!("repository {repository:?}"),
                ));
            }
        }
        if let Some(updater) = &self.updater {
            if let Some(protocol) = updater.protocol {
                if protocol != SUPPORTED_UPDATER_PROTOCOL {
                    return Err(Failure::blocked(
                        "error.new_helper",
                        format!("updater protocol {protocol}"),
                    ));
                }
            }
            if let Some(patch_schema) = updater.patch_schema {
                if !(MIN_PATCH_SCHEMA..=SUPPORTED_PATCH_SCHEMA).contains(&patch_schema) {
                    return Err(Failure::blocked(
                        "error.patch_incompatible",
                        format!("patch schema {patch_schema}"),
                    ));
                }
            }
            if let Some(minimum) = &updater.min_helper_version {
                if compare_versions(minimum, env!("CARGO_PKG_VERSION"))
                    == Some(std::cmp::Ordering::Greater)
                {
                    return Err(Failure::blocked(
                        "error.new_helper",
                        format!(
                            "requires updater {minimum}, this is {}",
                            env!("CARGO_PKG_VERSION")
                        ),
                    ));
                }
            }
        }
        for (platform, entry) in &self.platforms {
            if !is_safe_asset_name(&entry.asset) {
                return Err(Failure::failed(
                    "error.release_asset",
                    format!("{platform}: {:?}", entry.asset),
                ));
            }
            if !is_sha256(&entry.sha256) {
                return Err(Failure::failed(
                    "error.release_sha",
                    format!("{platform}: {:?}", entry.sha256),
                ));
            }
            if entry.size == 0 || entry.size > MAX_ARCHIVE_BYTES {
                return Err(Failure::failed(
                    "error.release_file_size",
                    format!("{platform}: {}", entry.size),
                ));
            }
        }
        Ok(())
    }

    pub fn platform(&self, platform: &str) -> Result<&PlatformEntry> {
        self.platforms.get(platform).ok_or_else(|| {
            Failure::failed(
                "error.release_platform",
                format!(
                    "platform {platform} not in {:?}",
                    self.platforms.keys().collect::<Vec<_>>()
                ),
            )
        })
    }

    pub fn check_identity(&self, repository: &str, tag: &str) -> Result<()> {
        let version = normalize_tag(tag);
        if version != self.version {
            return Err(Failure::failed(
                "error.tag_mismatch",
                format!("tag {tag:?} -> {version}, manifest {:?}", self.version),
            ));
        }
        if let Some(found) = &self.repository {
            if !found.eq_ignore_ascii_case(repository) {
                return Err(Failure::failed(
                    "error.repo_mismatch",
                    format!("manifest repository {found:?}, expected {repository:?}"),
                ));
            }
        }
        if let Some(found_tag) = &self.tag {
            if found_tag != tag {
                return Err(Failure::failed(
                    "error.release_tag_mismatch",
                    format!("manifest tag {found_tag:?}, requested {tag:?}"),
                ));
            }
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Deserialize)]
pub struct PackageBlock {
    #[serde(default)]
    pub asset: Option<String>,
    #[serde(default)]
    pub platform: Option<String>,
    #[serde(default)]
    pub format: Option<String>,
    #[serde(default)]
    pub root: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct PackageManifest {
    pub schema: u32,
    #[serde(rename = "playkit_version")]
    pub version: String,
    pub platform: String,
    #[serde(default)]
    pub repository: Option<String>,
    #[serde(default)]
    pub source_commit: Option<String>,
    #[serde(default)]
    pub inputs_hash: Option<String>,
    #[serde(default)]
    pub package: Option<PackageBlock>,
    #[serde(default)]
    pub components: BTreeMap<String, serde_json::Value>,
}

impl PackageManifest {
    pub fn parse(data: &[u8], source: &str) -> Result<Self> {
        if data.len() as u64 > MAX_METADATA_BYTES {
            return Err(Failure::failed(
                "error.package_metadata_size",
                format!("{source}: {} bytes", data.len()),
            ));
        }
        serde_json::from_slice(data).map_err(|error| {
            Failure::failed(
                "error.package_metadata_format",
                format!("{source}: {error}"),
            )
        })
    }

    pub fn check(&self, release: &ReleaseManifest, platform: &str, source: &str) -> Result<()> {
        if self.schema != 1 {
            return Err(Failure::failed(
                "error.package_schema",
                format!("{source}: schema {}", self.schema),
            ));
        }
        if self.version != release.version {
            return Err(Failure::failed(
                "error.version_mismatch",
                format!("{source}: {:?} != {:?}", self.version, release.version),
            ));
        }
        if self.platform != platform {
            return Err(Failure::failed(
                "error.package_platform",
                format!("{source}: {:?} != {platform:?}", self.platform),
            ));
        }
        if let (Some(expected), Some(actual)) = (&release.repository, &self.repository) {
            if !expected.eq_ignore_ascii_case(actual) {
                return Err(Failure::failed(
                    "error.package_repo",
                    format!("{source}: {actual:?} != {expected:?}"),
                ));
            }
        }
        if let (Some(expected), Some(actual)) = (&release.source_commit, &self.source_commit) {
            if expected != actual {
                return Err(Failure::failed(
                    "error.package_commit",
                    format!("{source}: {actual:?} != {expected:?}"),
                ));
            }
        }
        if let (Some(expected), Some(actual)) = (&release.inputs_hash, &self.inputs_hash) {
            if expected != actual {
                return Err(Failure::failed(
                    "error.package_inputs",
                    format!("{source}: {actual:?} != {expected:?}"),
                ));
            }
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Deserialize)]
pub struct VersionInfo {
    pub schema: u32,
    #[serde(rename = "playkit_version")]
    pub version: String,
    pub platform: String,
    #[serde(default)]
    pub repository: Option<String>,
    #[serde(default)]
    pub source_commit: Option<String>,
    #[serde(default)]
    pub inputs_hash: Option<String>,
}

impl VersionInfo {
    pub fn parse(data: &[u8], source: &str) -> Result<Self> {
        if data.len() as u64 > MAX_METADATA_BYTES {
            return Err(Failure::failed(
                "error.version_size",
                format!("{source}: {} bytes", data.len()),
            ));
        }
        let info: Self = serde_json::from_slice(data).map_err(|error| {
            Failure::failed("error.version_format", format!("{source}: {error}"))
        })?;
        if info.schema != 1 {
            return Err(Failure::failed(
                "error.version_schema",
                format!("{source}: schema {}", info.schema),
            ));
        }
        Ok(info)
    }

    pub fn check(&self, release: &ReleaseManifest, platform: &str, source: &str) -> Result<()> {
        if self.version != release.version {
            return Err(Failure::failed(
                "error.version_mismatch",
                format!("{source}: {:?} != {:?}", self.version, release.version),
            ));
        }
        if self.platform != platform {
            return Err(Failure::failed(
                "error.package_platform",
                format!("{source}: {:?} != {platform:?}", self.platform),
            ));
        }
        if let (Some(expected), Some(actual)) = (&release.source_commit, &self.source_commit) {
            if expected != actual {
                return Err(Failure::failed(
                    "error.package_commit",
                    format!("{source}: {actual:?} != {expected:?}"),
                ));
            }
        }
        if let (Some(expected), Some(actual)) = (&release.inputs_hash, &self.inputs_hash) {
            if expected != actual {
                return Err(Failure::failed(
                    "error.package_inputs",
                    format!("{source}: {actual:?} != {expected:?}"),
                ));
            }
        }
        Ok(())
    }
}

/// Parse the release `SHA256SUMS` file.  The format is the standard
/// `sha256sum` output; names are validated as plain asset file names.
pub fn parse_sha256sums(text: &str) -> Result<HashMap<String, String>> {
    let mut result: HashMap<String, String> = HashMap::new();
    for (index, raw) in text.lines().enumerate() {
        let line_number = index + 1;
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut parts = line.splitn(2, char::is_whitespace);
        let digest = parts.next().unwrap_or("").trim();
        let mut name = parts.next().unwrap_or("").trim();
        if let Some(stripped) = name.strip_prefix('*') {
            name = stripped;
        }
        if let Some(stripped) = name.strip_prefix("./") {
            name = stripped;
        }
        if !is_sha256(digest) {
            return Err(Failure::failed(
                "error.sums_format",
                format!("line {line_number}: invalid digest"),
            ));
        }
        if !is_safe_asset_name(name) {
            return Err(Failure::failed(
                "error.sums_format",
                format!("line {line_number}: invalid file name {name:?}"),
            ));
        }
        if let Some(existing) = result.get(name) {
            if existing != digest {
                return Err(Failure::failed(
                    "error.sums_conflict",
                    format!("line {line_number}: {name}"),
                ));
            }
            continue;
        }
        result.insert(name.to_string(), digest.to_ascii_lowercase());
    }
    if result.is_empty() {
        return Err(Failure::failed("error.sums_empty", "no checksum lines"));
    }
    Ok(result)
}

pub fn expected_asset_name(version: &str, platform: &str) -> Result<String> {
    let extension = match platform {
        "windows-x64" => "zip",
        "linux-x64" => "tar.gz",
        other => {
            return Err(Failure::failed(
                "error.platform",
                format!("platform {other:?}"),
            ))
        }
    };
    Ok(format!("mpv-PlayKit-{version}-{platform}.{extension}"))
}

pub fn normalize_tag(tag: &str) -> String {
    tag.strip_prefix('v').unwrap_or(tag).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn release_json() -> String {
        r#"{
          "schema": 2,
          "playkit_version": "2026.11",
          "tag": "v2026.11",
          "repository": "owner/repo",
          "source_commit": "abc",
          "inputs_hash": "def",
          "platforms": {
            "windows-x64": {
              "asset": "mpv-PlayKit-2026.11-windows-x64.zip",
              "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              "size": 123,
              "format": "zip"
            }
          },
          "updater": {"protocol": 1, "patch_schema": 1, "min_helper_version": "1.0.0"}
        }"#
        .to_string()
    }

    #[test]
    fn parses_release_manifest() {
        let manifest = ReleaseManifest::parse(release_json().as_bytes()).unwrap();
        assert_eq!(manifest.version, "2026.11");
        assert!(manifest.platform("windows-x64").is_ok());
        manifest.check_identity("owner/repo", "v2026.11").unwrap();
    }

    #[test]
    fn rejects_wrong_repository() {
        let manifest = ReleaseManifest::parse(release_json().as_bytes()).unwrap();
        assert!(manifest.check_identity("other/repo", "v2026.11").is_err());
    }

    #[test]
    fn rejects_newer_protocol() {
        let text = release_json().replace("\"protocol\": 1", "\"protocol\": 2");
        let error = ReleaseManifest::parse(text.as_bytes()).unwrap_err();
        assert_eq!(error.kind, crate::util::ErrorKind::Blocked);
    }

    #[test]
    fn rejects_bad_hash() {
        let text = release_json().replace(
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "not-a-hash",
        );
        assert!(ReleaseManifest::parse(text.as_bytes()).is_err());
    }

    #[test]
    fn sha256sums_parsing() {
        let text = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  mpv-PlayKit-2026.11-windows-x64.zip\n\
                    bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb *manifest.json\n";
        let sums = parse_sha256sums(text).unwrap();
        assert!(sums.contains_key("manifest.json"));
        assert!(sums.contains_key("mpv-PlayKit-2026.11-windows-x64.zip"));
    }

    #[test]
    fn sha256sums_reject_traversal_names() {
        assert!(parse_sha256sums(
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  ../evil\n"
        )
        .is_err());
    }

    #[test]
    fn sha256sums_reject_conflicts() {
        assert!(parse_sha256sums(
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  a.zip\n\
             bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  a.zip\n"
        )
        .is_err());
    }

    #[test]
    fn expected_names() {
        assert_eq!(
            expected_asset_name("2026.11", "windows-x64").unwrap(),
            "mpv-PlayKit-2026.11-windows-x64.zip"
        );
        assert_eq!(
            expected_asset_name("2026.11", "linux-x64").unwrap(),
            "mpv-PlayKit-2026.11-linux-x64.tar.gz"
        );
        assert!(expected_asset_name("2026.11", "macos-arm64").is_err());
    }
}
