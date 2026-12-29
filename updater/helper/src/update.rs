//! The install/capture/repair/rollback pipelines.
//!
//! Design rule: a complete, verified package is staged first; the current
//! installation is untouched until the very last rename.  User intent lives in
//! semantic patches and is re-applied to the official configuration of the new
//! version, never carried over as a frozen copy of an old config.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::{Deserialize, Serialize};

use crate::archive;
use crate::config::{
    capture_patch, managed_kind, normalize_key, verify_capture, CapturedPatch, ConfigDoc,
};
use crate::download::{
    fetch_metadata, sha256_of, verify_downloaded, DirFetcher, Fetcher, HttpFetcher, ReleaseLocation,
};
use crate::i18n::text as tr;
use crate::manifest::{
    expected_asset_name, normalize_tag, parse_sha256sums, ReleaseManifest, MAX_ARCHIVE_BYTES,
    MAX_METADATA_BYTES,
};
use crate::patch::{PatchDoc, PatchItem, PatchOp};
use crate::state::{
    auto_patch_dir, auto_v2_patch_dir, discover_managed, generated_dir, managed_targets,
    new_package_state, official_dir, patch_dir, patch_targets, state_path, user_layer_fingerprint,
    v2_patch_dir, State, STATE_SCHEMA,
};
use crate::status::{Logger, Reporter};
use crate::swap::{
    acquire_lock, check_rollback, check_writable, cleanup_stale_temp_dirs, perform_rollback,
    perform_swap, prepare_staging, relaunch, try_acquire_lock, wait_for_process, Layout,
};
use crate::util::{
    atomic_write, compare_versions, copy_file, copy_tree_merge, ensure_dir, human_size, io_context,
    is_valid_repository, read_optional_json, remove_dir_all_retry, remove_file_retry, sha256_file,
    utc_now_iso, Failure, Result,
};

const MAX_PRESERVED_BYTES: u64 = 2 * 1024 * 1024 * 1024;
/// User-owned runtime data (playback history, bookmarks and future log files).
/// The package ships only a README placeholder; runtime files are created and
/// migrated in the user layer.
const USER_DATA_DIR: &str = "user/data";
/// User-owned runtime subtrees that must survive installs and rollbacks.
/// Screenshots and the burst queue are created locally by screenshot_tools.lua
/// and are never part of the official package.
const USER_RUNTIME_DIRS: &[&str] = &["data", "screenshots", "screenshot-tools"];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UnmanagedPolicy {
    Capture,
    Discard,
    Abort,
}

impl UnmanagedPolicy {
    pub fn parse(value: &str) -> Result<Self> {
        match value {
            "capture" => Ok(Self::Capture),
            "discard" => Ok(Self::Discard),
            "abort" => Ok(Self::Abort),
            _ => Err(Failure::usage(tr(
                "cli.unmanaged",
                &[&format!("{value:?}")],
            ))),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RelaunchPolicy {
    Auto,
    Yes,
    No,
}

impl RelaunchPolicy {
    pub fn parse(value: &str) -> Result<Self> {
        match value {
            "auto" => Ok(Self::Auto),
            "yes" => Ok(Self::Yes),
            "no" => Ok(Self::No),
            _ => Err(Failure::usage(tr("cli.relaunch", &[&format!("{value:?}")]))),
        }
    }
}

#[derive(Debug, Clone)]
pub struct InstallOptions {
    pub root: PathBuf,
    pub repository: String,
    pub tag: String,
    pub platform: Option<String>,
    pub wait_pid: u32,
    pub wait_timeout: Duration,
    pub request_id: Option<String>,
    pub require_exit_ack: bool,
    pub unmanaged: UnmanagedPolicy,
    pub relaunch: RelaunchPolicy,
    pub source_dir: Option<PathBuf>,
    pub quiet: bool,
}

#[derive(Debug, Clone)]
pub struct InstallReport {
    pub version: String,
    pub previous_version: String,
    pub warnings: Vec<String>,
    pub relaunched: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Inventory {
    pub schema: u32,
    #[serde(default)]
    pub files: BTreeMap<String, String>,
}

pub fn install(options: &InstallOptions) -> Result<InstallReport> {
    if !is_valid_repository(&options.repository) {
        return Err(Failure::usage(tr(
            "cli.repository",
            &[&format!("{:?}", options.repository)],
        )));
    }
    let layout = Layout::new(&options.root)?;
    let logger = Logger::new(layout.log_path(), options.quiet);
    let mut reporter =
        Reporter::new(&layout.root, None, logger).with_request_id(options.request_id.clone());
    reporter.report("preparing", "status.preparing", &[], None);
    let result = install_inner(options, &layout, &mut reporter);
    // install_stage already reports success, including any relaunch failure.
    if let Err(error) = &result {
        let state = if error.kind == crate::util::ErrorKind::Blocked {
            "blocked"
        } else {
            "failed"
        };
        reporter.report(state, error.message_id, &[], Some(error.detail.clone()));
    }
    result
}

fn install_inner(
    options: &InstallOptions,
    layout: &Layout,
    reporter: &mut Reporter,
) -> Result<InstallReport> {
    check_writable(&layout.root)?;
    check_writable(&layout.parent)?;
    let _lock = acquire_lock(layout)?;
    cleanup_stale_temp_dirs();
    let platform = detect_platform(&layout.root, options.platform.as_deref())?;
    let current_version = read_install_version(&layout.root, platform)?;
    let target_version = normalize_tag(&options.tag);
    if crate::util::version_parts(&target_version).is_none() {
        return Err(Failure::failed(
            "error.update_version",
            format!("tag {:?}", options.tag),
        ));
    }
    match compare_versions(&target_version, &current_version) {
        Some(std::cmp::Ordering::Equal) => {
            return Err(Failure::blocked(
                "error.latest",
                format!("installed {current_version}"),
            ))
        }
        Some(std::cmp::Ordering::Less) => {
            return Err(Failure::blocked(
                "error.downgrade",
                format!("installed {current_version}, target {target_version}"),
            ))
        }
        Some(std::cmp::Ordering::Greater) => {}
        None => {
            return Err(Failure::blocked(
                "error.unknown_version",
                format!("installed version {current_version:?}"),
            ))
        }
    }
    reporter.logger().info(format!(
        "install {} -> {} on {platform} (repository {})",
        current_version, target_version, options.repository
    ));
    reporter.report(
        "preparing",
        "status.upgrade",
        &[&current_version, &target_version],
        None,
    );
    let staging = prepare_staging(layout)?;
    let result = install_stage(
        options,
        layout,
        reporter,
        platform,
        &current_version,
        &target_version,
        &staging,
    );
    if result.is_err() {
        let _ = remove_dir_all_retry(&staging);
    }
    result
}

fn install_stage(
    options: &InstallOptions,
    layout: &Layout,
    reporter: &mut Reporter,
    platform: &str,
    current_version: &str,
    target_version: &str,
    staging: &Path,
) -> Result<InstallReport> {
    let location = ReleaseLocation::new(&options.repository, &options.tag)?;
    let fetcher: Box<dyn Fetcher> = match &options.source_dir {
        Some(dir) => Box::new(DirFetcher::new(dir.clone())),
        None => {
            let http = HttpFetcher::new(location)?;
            if let Some(note) = http.proxy_note() {
                reporter.logger().info(format!("using proxy {note}"));
            }
            Box::new(http)
        }
    };
    let downloads = staging.join("downloads");
    ensure_dir(&downloads)?;

    reporter.report("downloading", "status.release", &[], None);
    let manifest_bytes = fetch_metadata(
        fetcher.as_ref(),
        "manifest.json",
        &downloads.join("manifest.json"),
        MAX_METADATA_BYTES,
    )?;
    let manifest = ReleaseManifest::parse(&manifest_bytes)?;
    manifest.check_identity(&options.repository, &options.tag)?;
    if manifest.version != target_version {
        return Err(Failure::failed(
            "error.requested_version",
            format!("manifest {}, requested {target_version}", manifest.version),
        ));
    }
    let platform_entry = manifest.platform(platform)?.clone();
    let asset = expected_asset_name(target_version, platform)?;
    if platform_entry.asset != asset {
        return Err(Failure::failed(
            "error.asset_platform",
            format!("manifest {:?}, expected {asset:?}", platform_entry.asset),
        ));
    }
    let expected_format = if platform == "windows-x64" {
        "zip"
    } else {
        "tar.gz"
    };
    if let Some(format) = &platform_entry.format {
        if format != expected_format {
            return Err(Failure::failed(
                "error.format_platform",
                format!("manifest format {format:?}, expected {expected_format:?}"),
            ));
        }
    }

    reporter.report("downloading", "status.sums", &[], None);
    let sums_bytes = fetch_metadata(
        fetcher.as_ref(),
        "SHA256SUMS",
        &downloads.join("SHA256SUMS"),
        MAX_METADATA_BYTES,
    )?;
    let sums_text = std::str::from_utf8(&sums_bytes)
        .map_err(|error| Failure::failed("error.sums_utf", format!("{error}")))?;
    let sums = parse_sha256sums(sums_text)?;
    let manifest_hash = sha256_of(&manifest_bytes);
    match sums.get("manifest.json") {
        Some(expected) if expected.eq_ignore_ascii_case(&manifest_hash) => {}
        Some(expected) => {
            return Err(Failure::failed(
                "error.manifest_check",
                format!("manifest.json sha256 {manifest_hash}, SHA256SUMS {expected}"),
            ))
        }
        None => {
            return Err(Failure::failed(
                "error.sums_manifest",
                "incomplete release metadata",
            ))
        }
    }
    match sums.get(&platform_entry.asset) {
        Some(expected) if expected.eq_ignore_ascii_case(&platform_entry.sha256) => {}
        Some(expected) => {
            return Err(Failure::failed(
                "error.sums_disagree",
                format!(
                    "{}: manifest {}, SHA256SUMS {expected}",
                    platform_entry.asset, platform_entry.sha256
                ),
            ))
        }
        None => {
            return Err(Failure::failed(
                "error.sums_package",
                platform_entry.asset.to_string(),
            ))
        }
    }

    reporter.report(
        "downloading",
        "status.asset",
        &[&platform_entry.asset, &human_size(platform_entry.size)],
        None,
    );
    let archive_path = downloads.join(&platform_entry.asset);
    fetcher.fetch(
        &platform_entry.asset,
        &archive_path,
        MAX_ARCHIVE_BYTES,
        &mut |done, total| reporter.progress(done, total),
    )?;
    reporter.report("verifying", "status.verify", &[], None);
    verify_downloaded(
        &archive_path,
        &platform_entry.sha256,
        Some(platform_entry.size),
    )?;

    reporter.report("verifying", "status.structure", &[], None);
    let package_parent = staging.join("package");
    let top = archive::extract_package(&archive_path, &package_parent, target_version, platform)?;
    archive::verify_package_tree(&top, &manifest, platform, &platform_entry.asset)?;

    reporter.report("ready", "status.ready", &[], None);
    reporter.report("staging", "status.stage", &[], None);
    let current_portable = layout.root.join("portable_config");
    let staged_portable = top.join("portable_config");
    let old_state = State::load(&current_portable)?;
    let old_inventory = read_inventory(&layout.root)?;
    let new_inventory = read_inventory(&top)?;
    let mut warnings: Vec<String> = Vec::new();

    let captured = capture_user_edits(
        &CaptureContext {
            current_portable: &current_portable,
            target_user_dir: &staged_portable.join("user"),
            fallback_portable: &staged_portable,
            state_old: old_state.as_ref(),
            policy: options.unmanaged,
            version_label: current_version,
        },
        &mut warnings,
    )?;
    preserve_user_config(
        &current_portable,
        &staged_portable,
        old_inventory.as_ref(),
        new_inventory.as_ref(),
        &mut warnings,
    )?;
    // Capture runs against the current installation, but the patch files must
    // be written after the user layer has been copied into staging.  Writing
    // earlier lets the copy overwrite the fresh capture with an older one.
    merge_auto_patches(&staged_portable.join("user"), &captured)?;
    let user_assets = install_user_assets(&staged_portable, None, &mut warnings)?;
    let applied = apply_patches(
        &staged_portable,
        &staged_portable.join("user"),
        &mut warnings,
    )?;
    finalize_state(
        &staged_portable,
        target_version,
        current_version,
        platform,
        &applied,
        &user_assets,
        &warnings,
    )?;
    if !warnings.is_empty() {
        reporter.warnings(&warnings);
    }

    if options.wait_pid != 0 {
        reporter.report("waiting", "status.wait_install", &[], None);
        wait_for_swap_exit(
            layout,
            options.wait_pid,
            options.wait_timeout,
            options.request_id.as_deref(),
            options.require_exit_ack,
        )?;
    }

    // The user may have changed the installation while we were preparing it.
    // The lock only covers our own helper processes.
    let recheck = read_install_version(&layout.root, platform)?;
    if recheck != current_version {
        return Err(Failure::blocked(
            "error.root_changed",
            format!("expected {current_version}, found {recheck}"),
        ));
    }

    // mpv and scripts can write their final playback state during shutdown.
    preserve_runtime(&current_portable, &staged_portable)?;
    copy_log_to_staged(layout, &staged_portable);
    reporter.report("installing", "status.swap", &[], None);
    perform_swap(layout, &top)?;
    let _ = remove_dir_all_retry(staging);
    reporter.report("installed", "status.installed", &[target_version], None);

    let should_relaunch = match options.relaunch {
        RelaunchPolicy::Yes => true,
        RelaunchPolicy::No => false,
        RelaunchPolicy::Auto => options.wait_pid != 0,
    };
    let mut relaunched = false;
    if should_relaunch {
        match relaunch(layout, platform) {
            Ok(()) => relaunched = true,
            Err(error) => {
                warnings.push(error.user.clone());
                reporter.report("installed", "status.manual", &[], Some(error.detail));
            }
        }
    }
    Ok(InstallReport {
        version: target_version.to_string(),
        previous_version: current_version.to_string(),
        warnings,
        relaunched,
    })
}

fn detect_platform(root: &Path, requested: Option<&str>) -> Result<&'static str> {
    if std::env::consts::ARCH != "x86_64" {
        return Err(Failure::blocked(
            "error.cpu",
            format!("arch {}", std::env::consts::ARCH),
        ));
    }
    let (platform, marker) = if cfg!(windows) {
        ("windows-x64", "mpv.exe")
    } else if cfg!(target_os = "linux") {
        ("linux-x64", "mpv-playkit")
    } else {
        return Err(Failure::blocked(
            "error.os",
            std::env::consts::OS.to_string(),
        ));
    };
    if !root.join(marker).is_file() {
        return Err(Failure::blocked(
            "error.root_invalid",
            format!("{} is missing", root.join(marker).display()),
        ));
    }
    if let Some(requested) = requested {
        if requested != platform {
            return Err(Failure::blocked(
                "error.platform_arg",
                format!("requested {requested}, running {platform}"),
            ));
        }
    }
    Ok(platform)
}

fn read_install_version(root: &Path, platform: &str) -> Result<String> {
    let path = root.join("playkit-version.json");
    let data = fs::read(&path).map_err(|error| {
        Failure::blocked(
            "error.version_missing",
            format!("{}: {error}", path.display()),
        )
    })?;
    let info = crate::manifest::VersionInfo::parse(&data, "playkit-version.json")?;
    if info.platform != platform {
        return Err(Failure::blocked(
            "error.platform_mismatch",
            format!("{} says {}", path.display(), info.platform),
        ));
    }
    if !crate::util::is_safe_version_label(&info.version) {
        return Err(Failure::blocked(
            "error.version_invalid",
            format!("{}: {:?}", path.display(), info.version),
        ));
    }
    Ok(info.version)
}

fn read_inventory(root: &Path) -> Result<Option<Inventory>> {
    let path = root.join("playkit-inventory.json");
    if !path.is_file() {
        return Ok(None);
    }
    let inventory: Inventory = read_optional_json(&path)?
        .ok_or_else(|| Failure::failed("error.manifest_read", format!("{}", path.display())))?;
    if inventory.schema != 1 {
        return Err(Failure::failed(
            "error.manifest_version",
            format!("{}: schema {}", path.display(), inventory.schema),
        ));
    }
    Ok(Some(inventory))
}

struct CaptureContext<'a> {
    current_portable: &'a Path,
    target_user_dir: &'a Path,
    fallback_portable: &'a Path,
    state_old: Option<&'a State>,
    policy: UnmanagedPolicy,
    version_label: &'a str,
}

fn capture_user_edits(
    context: &CaptureContext<'_>,
    warnings: &mut Vec<String>,
) -> Result<BTreeMap<String, CapturedPatch>> {
    let mut targets: BTreeSet<String> =
        managed_targets(context.current_portable, context.state_old)
            .into_iter()
            .collect();
    targets.extend(discover_managed(context.fallback_portable));
    let mut captured: BTreeMap<String, CapturedPatch> = BTreeMap::new();
    let mut conflicts: Vec<String> = Vec::new();
    let mut migration_warned = false;

    for target in targets {
        let Some(kind) = managed_kind(&target) else {
            continue;
        };
        let current_path = context.current_portable.join(&target);
        let current_exists = current_path.is_file();
        let current_hash = if current_exists {
            Some(sha256_file(&current_path)?)
        } else {
            None
        };
        let generated_hash = context
            .state_old
            .and_then(|state| state.generated.get(&target))
            .cloned();
        let baseline_path = baseline_for_target(context, &target);
        let changed = match &generated_hash {
            Some(generated) => current_hash.as_deref() != Some(generated.as_str()),
            None => {
                if !current_exists {
                    false
                } else if let Some(baseline) = &baseline_path {
                    current_hash.as_deref() != Some(sha256_file(baseline)?.as_str())
                } else {
                    true
                }
            }
        };
        if !changed {
            continue;
        }
        if context.state_old.is_none() && context.policy == UnmanagedPolicy::Capture {
            // There is no generated/official snapshot to compare against, so
            // differences include both user edits and changes made by the new
            // official configuration.  Turning those into patches would freeze
            // old official values.  Preserve the old files as a backup and
            // start from the new official configuration instead.
            if current_exists {
                let backup = context
                    .target_user_dir
                    .join("backup")
                    .join(format!("pre-update-{}", context.version_label))
                    .join(&target);
                if !backup.exists() {
                    copy_file(&current_path, &backup)?;
                }
            }
            if !migration_warned {
                warnings.push(tr("warning.migration", &[]));
                migration_warned = true;
            }
            continue;
        }
        match context.policy {
            UnmanagedPolicy::Abort => {
                conflicts.push(target);
                continue;
            }
            UnmanagedPolicy::Discard => {
                warnings.push(tr("warning.discard", &[&target]));
                continue;
            }
            UnmanagedPolicy::Capture => {}
        }
        let current_doc = if current_exists {
            ConfigDoc::read(&current_path, kind)?
        } else {
            ConfigDoc::parse("", kind)?
        };
        let baseline_doc = match &baseline_path {
            Some(path) => ConfigDoc::read(path, kind)?,
            None => ConfigDoc::parse("", kind)?,
        };
        let captured_patch = capture_patch(&current_doc, &baseline_doc)?;
        verify_capture(&current_doc, &baseline_doc, &captured_patch)?;
        if current_exists {
            let backup = context
                .target_user_dir
                .join("backup")
                .join(format!("pre-update-{}", context.version_label))
                .join(&target);
            if !backup.exists() {
                copy_file(&current_path, &backup)?;
            }
        }
        if captured_patch.is_empty() {
            warnings.push(tr("warning.format", &[&target]));
            continue;
        }
        captured.insert(target, captured_patch);
    }

    if !conflicts.is_empty() {
        return Err(Failure::blocked(
            "error.unmanaged",
            format!(
                "changed configs: {} (use --unmanaged capture or discard)",
                conflicts.join(", ")
            ),
        ));
    }
    Ok(captured)
}

fn baseline_for_target(context: &CaptureContext<'_>, target: &str) -> Option<PathBuf> {
    if let Some(state) = context.state_old {
        let generated = state.generated_path(context.current_portable, target);
        if generated.is_file() {
            return Some(generated);
        }
        let official = state.official_path(context.current_portable, target);
        if official.is_file() {
            return Some(official);
        }
    }
    let fallback_official = context
        .fallback_portable
        .join(".playkit")
        .join("official")
        .join(target);
    if fallback_official.is_file() {
        return Some(fallback_official);
    }
    let fallback_config = context.fallback_portable.join(target);
    if fallback_config.is_file() {
        return Some(fallback_config);
    }
    None
}

/// Merge old automatic patches with the newly captured operations and write a
/// schema-2 patch set.  Old schema-1 automatic patches are folded in and then
/// removed so the new helper has a single source of truth; the previous
/// installation directory (used by rollback) still keeps its own copy.
fn merge_auto_patches(user_dir: &Path, captured: &BTreeMap<String, CapturedPatch>) -> Result<()> {
    let auto = user_dir.join("patches").join("auto");
    let auto_v2 = auto.join("v2");
    ensure_dir(&auto_v2)?;

    let mut documents: BTreeMap<String, Vec<PatchItem>> = BTreeMap::new();
    let mut old_schema1: Vec<PathBuf> = Vec::new();
    let mut old_schema1_files: Vec<(PathBuf, String)> = Vec::new();
    collect_auto_files(&auto, Some(&auto_v2), &mut old_schema1_files)?;
    for (path, target) in old_schema1_files {
        let Some(kind) = managed_kind(&target) else {
            continue;
        };
        let doc = PatchDoc::load(&path, &target, kind)?;
        documents.entry(target).or_default().extend(doc.items);
        old_schema1.push(path);
    }
    let mut old_v2_files: Vec<(PathBuf, String)> = Vec::new();
    collect_auto_files(&auto_v2, None, &mut old_v2_files)?;
    for (path, target) in old_v2_files {
        let Some(kind) = managed_kind(&target) else {
            continue;
        };
        let doc = PatchDoc::load(&path, &target, kind)?;
        documents.entry(target).or_default().extend(doc.items);
    }
    for (target, patch) in captured {
        documents
            .entry(target.clone())
            .or_default()
            .extend(patch.items());
    }

    for (target, items) in documents {
        let Some(kind) = managed_kind(&target) else {
            continue;
        };
        let items = compact_auto_items(items, kind);
        let path = auto_v2.join(format!("{target}.patch"));
        if items.is_empty() {
            if path.is_file() {
                fs::remove_file(&path)
                    .map_err(|error| io_context(&format!("remove {}", path.display()), error))?;
            }
            continue;
        }
        let doc = PatchDoc {
            schema: crate::patch::PATCH_SCHEMA,
            target: Some(target.clone()),
            source: format!("auto:{target}"),
            items,
        };
        atomic_write(&path, doc.render().as_bytes())?;
    }
    for path in old_schema1 {
        fs::remove_file(&path)
            .map_err(|error| io_context(&format!("remove {}", path.display()), error))?;
    }
    Ok(())
}

/// Collect `.patch` files under an automatic patch directory.  Targets such as
/// `script-opts/uosc.conf` are stored in nested directories, so a top-level
/// directory scan is not enough.  `skip` excludes the sibling `v2` subtree when
/// walking the schema-1 root.
fn collect_auto_files(
    root: &Path,
    skip: Option<&Path>,
    out: &mut Vec<(PathBuf, String)>,
) -> Result<()> {
    if !root.is_dir() {
        return Ok(());
    }
    let mut pending = vec![root.to_path_buf()];
    while let Some(directory) = pending.pop() {
        let entries = fs::read_dir(&directory)
            .map_err(|error| io_context(&format!("read {}", directory.display()), error))?;
        for entry in entries {
            let entry = entry
                .map_err(|error| io_context(&format!("read {}", directory.display()), error))?;
            let path = entry.path();
            if entry.file_type().map(|kind| kind.is_dir()).unwrap_or(false) {
                if skip.map(|skip| path == skip).unwrap_or(false) {
                    continue;
                }
                pending.push(path);
                continue;
            }
            if !entry
                .file_type()
                .map(|kind| kind.is_file())
                .unwrap_or(false)
            {
                continue;
            }
            if path.extension().and_then(|ext| ext.to_str()) != Some("patch") {
                continue;
            }
            let relative = path
                .strip_prefix(root)
                .map_err(|error| Failure::internal(format!("auto patch path: {error}")))?;
            let text = relative.to_string_lossy().replace('\\', "/");
            let Some(target) = text.strip_suffix(".patch") else {
                continue;
            };
            if managed_kind(target).is_some() {
                out.push((path, target.to_string()));
            }
        }
    }
    out.sort_by(|left, right| left.1.cmp(&right.1));
    Ok(())
}

/// Automatic patches are generated, so repeated captures must not grow without
/// bound.  A later key operation fully determines the final value; keep only
/// the last one per key.  Line operations stay in order because they describe a
/// sequence of edits.  `+key` (append) is preserved verbatim.
fn compact_auto_items(items: Vec<PatchItem>, kind: crate::config::ConfigKind) -> Vec<PatchItem> {
    let mut last_key: BTreeMap<(Option<String>, String), usize> = BTreeMap::new();
    for (index, item) in items.iter().enumerate() {
        if let PatchItem::Key(entry) = item {
            if entry.op != PatchOp::Append {
                last_key.insert(
                    (entry.section.clone(), normalize_key(kind, &entry.key)),
                    index,
                );
            }
        }
    }
    items
        .into_iter()
        .enumerate()
        .filter_map(|(index, item)| match &item {
            PatchItem::Key(entry) if entry.op != PatchOp::Append => {
                let lookup = (entry.section.clone(), normalize_key(kind, &entry.key));
                (last_key.get(&lookup).copied() == Some(index)).then_some(item)
            }
            _ => Some(item),
        })
        .collect()
}

fn check_user_data_dir(portable: &Path) -> Result<bool> {
    runtime_path_exists(portable, true)?;
    runtime_path_exists(&portable.join("user"), true)?;
    runtime_path_exists(&portable.join(USER_DATA_DIR), true)
}

/// The package carries only a README placeholder. Never create the user's
/// data directory through a symlink or junction, including during repair.
fn ensure_user_data_dir(portable: &Path) -> Result<()> {
    if !check_user_data_dir(portable)? {
        ensure_dir(&portable.join(USER_DATA_DIR))?;
    }
    Ok(())
}

/// Merge runtime files, but also carry an explicit reset by deletion of the
/// language preference. Check both paths before touching the backup.
fn preserve_user_data(source_portable: &Path, destination_portable: &Path) -> Result<()> {
    check_user_data_dir(source_portable)?;
    ensure_user_data_dir(destination_portable)?;
    let preference = Path::new(USER_DATA_DIR).join("language.txt");
    let saved = runtime_path_exists(&source_portable.join(&preference), false)?;
    let previous = destination_portable.join(&preference);
    let had_preference = runtime_path_exists(&previous, false)?;
    for name in USER_RUNTIME_DIRS {
        sync_runtime_path(
            &source_portable.join("user").join(name),
            &destination_portable.join("user").join(name),
            true,
            RuntimeSync::Merge,
        )?;
    }
    if !saved && had_preference {
        remove_file_retry(&previous)?;
    }
    Ok(())
}

// Absence is meaningful for playback state. Never mistake an I/O error for
// deletion or follow a linked directory when pruning a previous installation.
fn runtime_path_exists(path: &Path, directory: bool) -> Result<bool> {
    let metadata = match fs::symlink_metadata(path) {
        Ok(metadata) => metadata,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(false),
        Err(e) => return Err(io_context(&format!("stat {}", path.display()), e)),
    };
    #[cfg(windows)]
    let linked = {
        use std::os::windows::fs::MetadataExt;
        metadata.file_attributes() & 0x400 != 0 // FILE_ATTRIBUTE_REPARSE_POINT
    };
    #[cfg(not(windows))]
    let linked = metadata.is_symlink();
    if linked || (directory && !metadata.is_dir()) || (!directory && !metadata.is_file()) {
        let message = if directory && path.ends_with(USER_DATA_DIR) {
            "error.data_dir"
        } else {
            "error.runtime_path"
        };
        return Err(Failure::blocked(message, path.display().to_string()));
    }
    Ok(true)
}

#[derive(Clone, Copy, PartialEq)]
enum RuntimeSync {
    Merge,
    Mirror,
}

fn sync_runtime_path(
    source: &Path,
    destination: &Path,
    directory: bool,
    mode: RuntimeSync,
) -> Result<()> {
    let exists = runtime_path_exists(destination, directory)?;
    if !runtime_path_exists(source, directory)? {
        return if !exists || mode == RuntimeSync::Merge {
            Ok(())
        } else if directory {
            remove_dir_all_retry(destination)
        } else {
            remove_file_retry(destination)
        };
    }
    if !directory {
        if exists {
            // Replace the directory entry without truncating a hard-linked
            // file or leaving partial data when reading the source fails.
            return crate::util::atomic_copy(source, destination);
        }
        return copy_file(source, destination);
    }

    ensure_dir(destination)?;
    // Only playback state mirrors destination-only entries (e.g. a cleared
    // resume point). Leave unrelated user files in the backup alone.
    let mut entries = BTreeMap::new();
    for dir in [destination, source] {
        if mode == RuntimeSync::Merge && dir == destination {
            continue;
        }
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            entries.insert(entry.file_name(), entry.file_type()?.is_dir());
        }
    }
    for (name, is_dir) in entries {
        sync_runtime_path(&source.join(&name), &destination.join(&name), is_dir, mode)?;
    }
    Ok(())
}

fn preserve_runtime(current_portable: &Path, staged_portable: &Path) -> Result<()> {
    for root in [current_portable, staged_portable] {
        runtime_path_exists(root, true)?;
        runtime_path_exists(&root.join("_cache"), true)?;
    }
    preserve_user_data(current_portable, staged_portable)?;
    for (relative, directory) in [
        ("update-check-state.json", false),
        ("saved-props.json", false),
        ("_cache/command_history.txt", false),
        ("watch_later", true),
        ("_cache/watch_later", true),
    ] {
        sync_runtime_path(
            &current_portable.join(relative),
            &staged_portable.join(relative),
            directory,
            RuntimeSync::Mirror,
        )?;
    }
    Ok(())
}

fn preserve_user_config(
    current_portable: &Path,
    staged_portable: &Path,
    old_inventory: Option<&Inventory>,
    new_inventory: Option<&Inventory>,
    warnings: &mut Vec<String>,
) -> Result<()> {
    let current_user = current_portable.join("user");
    let staged_user = staged_portable.join("user");
    for name in ["patches", "scripts", "fonts", "script-opts", "backup"] {
        let source = current_user.join(name);
        if source.is_dir() {
            copy_tree_merge(&source, &staged_user.join(name), current_portable)?;
        }
    }

    let Some(new_inventory) = new_inventory else {
        warnings.push(tr("warning.no_inventory", &[]));
        return Ok(());
    };
    let old_files: BTreeSet<String> = old_inventory
        .map(|inventory| inventory.files.keys().cloned().collect())
        .unwrap_or_default();
    let new_files: BTreeSet<String> = new_inventory.files.keys().cloned().collect();
    let mut copied: u64 = 0;
    let mut pending = vec![current_portable.to_path_buf()];
    while let Some(directory) = pending.pop() {
        let entries = fs::read_dir(&directory)
            .map_err(|error| io_context(&format!("read {}", directory.display()), error))?;
        for entry in entries {
            let entry = entry
                .map_err(|error| io_context(&format!("read {}", directory.display()), error))?;
            let path = entry.path();
            let relative = path
                .strip_prefix(current_portable)
                .map_err(|error| Failure::internal(format!("relative path: {error}")))?
                .to_string_lossy()
                .replace('\\', "/");
            if relative == "user"
                || relative.starts_with("user/")
                || relative == ".playkit"
                || relative.starts_with(".playkit/")
                || relative == "_cache"
                || relative.starts_with("_cache/")
                || relative == "saved-props.json"
                || relative == "update-check-state.json"
                || relative == "watch_later"
            {
                continue;
            }
            let metadata = fs::symlink_metadata(&path)
                .map_err(|error| io_context(&format!("stat {}", path.display()), error))?;
            if metadata.file_type().is_symlink() {
                warnings.push(tr("warning.link", &[&relative]));
                continue;
            }
            if metadata.is_dir() {
                pending.push(path);
                continue;
            }
            if !metadata.is_file() {
                continue;
            }
            if new_files.contains(&relative) || old_files.contains(&relative) {
                continue;
            }
            let destination = if let Some(rest) = relative.strip_prefix("scripts/") {
                staged_portable.join("user").join("scripts").join(rest)
            } else if let Some(rest) = relative.strip_prefix("fonts/") {
                staged_portable.join("user").join("fonts").join(rest)
            } else if let Some(rest) = relative.strip_prefix("script-opts/") {
                staged_portable.join("user").join("script-opts").join(rest)
            } else {
                staged_portable.join(&relative)
            };
            if destination.exists() {
                if destination.is_file()
                    && crate::util::sha256_file(&path)? == crate::util::sha256_file(&destination)?
                {
                    // Runtime state and user scripts were already copied above;
                    // an identical copy is not a conflict.
                    continue;
                }
                warnings.push(tr("warning.conflict", &[&relative]));
                continue;
            }
            copied = copied.saturating_add(metadata.len());
            if copied > MAX_PRESERVED_BYTES {
                return Err(Failure::blocked(
                    "error.unofficial_limit",
                    format!("more than {MAX_PRESERVED_BYTES} bytes under portable_config"),
                ));
            }
            copy_file(&path, &destination)?;
            warnings.push(tr(
                "warning.preserved",
                &[
                    &relative,
                    &destination
                        .strip_prefix(staged_portable)
                        .unwrap_or(&destination)
                        .to_string_lossy(),
                ],
            ));
        }
    }
    Ok(())
}

#[derive(Debug, Clone, Default)]
struct UserAssets {
    scripts: Vec<String>,
    fonts: Vec<String>,
    script_opts: Vec<String>,
    changed: bool,
}

fn install_user_assets(
    portable: &Path,
    old_state: Option<&State>,
    warnings: &mut Vec<String>,
) -> Result<UserAssets> {
    let user = portable.join("user");
    let scripts = old_state.map(|state| state.user_scripts.as_slice());
    let fonts = old_state.map(|state| state.user_fonts.as_slice());
    let script_opts = old_state.map(|state| state.user_script_opts.as_slice());
    let (scripts, scripts_changed) = copy_user_tree(
        &user.join("scripts"),
        &portable.join("scripts"),
        "warning.script",
        scripts,
        warnings,
    )?;
    let (fonts, fonts_changed) = copy_user_tree(
        &user.join("fonts"),
        &portable.join("fonts"),
        "warning.font",
        fonts,
        warnings,
    )?;
    let (script_opts, script_opts_changed) = copy_user_tree(
        &user.join("script-opts"),
        &portable.join("script-opts"),
        "warning.opts",
        script_opts,
        warnings,
    )?;
    Ok(UserAssets {
        scripts,
        fonts,
        script_opts,
        changed: scripts_changed || fonts_changed || script_opts_changed,
    })
}

/// Remove generated copies of user assets that were recorded in the previous
/// state but no longer exist under `user/`.  Only repair needs this: a fresh
/// install starts from the new package, so it never contains old user copies.
fn remove_stale_user_assets(
    portable: &Path,
    old_state: Option<&State>,
    assets: &mut UserAssets,
    warnings: &mut Vec<String>,
) {
    let Some(state) = old_state else {
        return;
    };
    let mut changed = false;
    for (label, directory, previous, current) in [
        (
            "warning.script",
            "scripts",
            &state.user_scripts,
            &assets.scripts,
        ),
        ("warning.font", "fonts", &state.user_fonts, &assets.fonts),
        (
            "warning.opts",
            "script-opts",
            &state.user_script_opts,
            &assets.script_opts,
        ),
    ] {
        let root = portable.join(directory);
        for relative in previous {
            if current.iter().any(|item| item == relative) {
                continue;
            }
            let relative_path = match crate::util::relative_path(relative) {
                Ok(path) => path,
                Err(error) => {
                    warnings.push(tr("warning.unsafe", &[relative, &error.detail]));
                    continue;
                }
            };
            let path = root.join(relative_path);
            if !path.is_file() {
                continue;
            }
            match fs::remove_file(&path) {
                Ok(()) => {
                    changed = true;
                    warnings.push(tr(
                        "warning.removed",
                        &[&tr(label, &[]), &path.to_string_lossy()],
                    ));
                }
                Err(error) => {
                    warnings.push(tr(
                        "warning.remove_failed",
                        &[&tr(label, &[]), &path.to_string_lossy(), &error.to_string()],
                    ));
                    continue;
                }
            }
            let mut parent = path.parent();
            while let Some(directory) = parent {
                if directory == root || !directory.starts_with(&root) {
                    break;
                }
                if fs::remove_dir(directory).is_err() {
                    break;
                }
                parent = directory.parent();
            }
        }
    }
    if changed {
        assets.changed = true;
    }
}

/// Copy user assets into the generated configuration.  During a fresh install
/// any existing target is an official file, so a same-name user file is a
/// conflict.  During in-place repair, a target listed in the previous state is
/// a copy of this same user asset and may be refreshed after the user edited
/// it.
fn copy_user_tree(
    source: &Path,
    destination: &Path,
    label: &str,
    replaceable: Option<&[String]>,
    warnings: &mut Vec<String>,
) -> Result<(Vec<String>, bool)> {
    let mut result = Vec::new();
    let mut changed = false;
    if !source.is_dir() {
        return Ok((result, changed));
    }
    let mut pending = vec![source.to_path_buf()];
    while let Some(directory) = pending.pop() {
        let entries = fs::read_dir(&directory)
            .map_err(|error| io_context(&format!("read {}", directory.display()), error))?;
        for entry in entries {
            let entry = entry
                .map_err(|error| io_context(&format!("read {}", directory.display()), error))?;
            let path = entry.path();
            let metadata = fs::symlink_metadata(&path)
                .map_err(|error| io_context(&format!("stat {}", path.display()), error))?;
            if metadata.file_type().is_symlink() {
                warnings.push(tr(
                    "warning.asset_link",
                    &[&tr(label, &[]), &path.to_string_lossy()],
                ));
                continue;
            }
            if metadata.is_dir() {
                pending.push(path);
                continue;
            }
            if !metadata.is_file() {
                continue;
            }
            let relative = path
                .strip_prefix(source)
                .map_err(|error| Failure::internal(format!("user asset path: {error}")))?;
            let relative_text = relative.to_string_lossy().replace('\\', "/");
            // The package ships README.md placeholders in the user asset
            // directories.  They are documentation, not scripts/fonts/options,
            // and copying them would make the first startup look like a user
            // change.
            if relative_text.eq_ignore_ascii_case("README.md") {
                continue;
            }
            let target = destination.join(relative);
            if target.exists() {
                let listed = replaceable
                    .map(|paths| paths.iter().any(|item| item == &relative_text))
                    .unwrap_or(false);
                // Repair runs against an installation where user assets were
                // already copied once.  An identical file is not a conflict.
                if target.is_file() && sha256_file(&path)? == sha256_file(&target)? {
                    if listed {
                        result.push(relative_text);
                    }
                    continue;
                }
                if listed {
                    copy_file(&path, &target)?;
                    changed = true;
                    result.push(relative_text);
                    continue;
                }
                return Err(Failure::blocked(
                    match destination.file_name().and_then(|v| v.to_str()) {
                        Some("fonts") => "error.conflict_font",
                        Some("scripts") => "error.conflict_script",
                        _ => "error.conflict_opts",
                    },
                    format!("{} conflicts with {}", path.display(), target.display()),
                ));
            }
            copy_file(&path, &target)?;
            changed = true;
            result.push(relative_text);
        }
    }
    result.sort();
    Ok((result, changed))
}

struct PatchedTarget {
    target: String,
    /// Present when the official baseline was missing and has to be seeded
    /// from the current config (or from an empty file).
    official_seed: Option<Vec<u8>>,
    copy_official: bool,
    config_existed: bool,
    rendered: String,
    had_patch: bool,
}

fn apply_patches(
    portable: &Path,
    user_dir: &Path,
    warnings: &mut Vec<String>,
) -> Result<BTreeSet<String>> {
    let mut targets: BTreeSet<String> = discover_managed(portable).into_iter().collect();
    targets.extend(crate::state::patch_targets(portable)?);
    let mut applied = BTreeSet::new();
    warn_unknown_patch_files(user_dir, warnings)?;

    // Parse and apply every patch in memory first.  Repair runs in place, so a
    // malformed patch must not reset the current generated configs to the
    // official baseline before the error is discovered.
    let mut plans = Vec::new();
    for target in targets {
        let Some(kind) = managed_kind(&target) else {
            warnings.push(tr("warning.target", &[&target]));
            continue;
        };
        let config_path = portable.join(&target);
        let official_path = official_dir(portable).join(&target);
        let config_existed = config_path.is_file();
        let (mut doc, official_seed, copy_official) = if official_path.is_file() {
            // Always start from the verified official baseline.  This also
            // makes repair idempotent after an installer copied files.
            (ConfigDoc::read(&official_path, kind)?, None, true)
        } else if config_existed {
            let seed = fs::read(&config_path)
                .map_err(|error| io_context(&format!("read {}", config_path.display()), error))?;
            (ConfigDoc::read(&config_path, kind)?, Some(seed), false)
        } else {
            (ConfigDoc::parse("", kind)?, Some(Vec::new()), false)
        };
        let manual = patch_dir(portable).join(format!("{target}.patch"));
        let automatic = auto_patch_dir(portable).join(format!("{target}.patch"));
        let manual_v2 = v2_patch_dir(portable).join(format!("{target}.patch"));
        let automatic_v2 = auto_v2_patch_dir(portable).join(format!("{target}.patch"));
        let mut had_patch = false;
        // Automatic patches capture direct edits to generated files, while
        // manual patches describe the user's long-term intent.  Apply every
        // automatic patch first so an explicit manual patch always wins when
        // both touch the same line or key.
        for patch_path in [&automatic, &automatic_v2, &manual, &manual_v2] {
            if !patch_path.is_file() {
                continue;
            }
            let patch = PatchDoc::load(patch_path, &target, kind)?;
            if patch.is_empty() {
                continue;
            }
            had_patch = true;
            for warning in doc.apply(&patch)? {
                warnings.push(format!("{target}: {warning}"));
            }
        }
        if had_patch {
            applied.insert(target.clone());
        }
        plans.push(PatchedTarget {
            target,
            official_seed,
            copy_official,
            config_existed,
            rendered: doc.render(),
            had_patch,
        });
    }

    // Only write after every target applied successfully.
    for plan in plans {
        let config_path = portable.join(&plan.target);
        let official_path = official_dir(portable).join(&plan.target);
        if let Some(seed) = &plan.official_seed {
            atomic_write(&official_path, seed)?;
        }
        if plan.had_patch || !plan.config_existed {
            atomic_write(&config_path, plan.rendered.as_bytes())?;
        } else if plan.copy_official {
            copy_file(&official_path, &config_path)?;
        }
        let generated_path = generated_dir(portable).join(&plan.target);
        copy_file(&config_path, &generated_path)?;
        if !official_path.is_file() {
            copy_file(&config_path, &official_path)?;
        }
    }
    Ok(applied)
}

fn warn_unknown_patch_files(user_dir: &Path, warnings: &mut Vec<String>) -> Result<()> {
    let patches = user_dir.join("patches");
    let auto = patches.join("auto");
    let v2 = patches.join("v2");
    let auto_v2 = auto.join("v2");
    for root in [patches.clone(), auto.clone(), v2.clone(), auto_v2.clone()] {
        if !root.is_dir() {
            continue;
        }
        let mut pending = vec![root.clone()];
        while let Some(directory) = pending.pop() {
            let entries = fs::read_dir(&directory)
                .map_err(|error| io_context(&format!("read {}", directory.display()), error))?;
            for entry in entries {
                let entry = entry
                    .map_err(|error| io_context(&format!("read {}", directory.display()), error))?;
                let path = entry.path();
                if entry.file_type().map(|t| t.is_dir()).unwrap_or(false) {
                    // `auto` and both `v2` directories are walked as their own
                    // roots with their own relative paths.
                    if path == auto || path == v2 || path == auto_v2 {
                        continue;
                    }
                    pending.push(path);
                    continue;
                }
                if path.extension().and_then(|ext| ext.to_str()) != Some("patch") {
                    continue;
                }
                let relative = path
                    .strip_prefix(&root)
                    .map_err(|error| Failure::internal(format!("patch path: {error}")))?;
                let text = relative.to_string_lossy().replace('\\', "/");
                let Some(target) = text.strip_suffix(".patch") else {
                    continue;
                };
                if managed_kind(target).is_none() {
                    warnings.push(tr("warning.patch", &[&path.to_string_lossy()]));
                }
            }
        }
    }
    Ok(())
}

fn finalize_state(
    portable: &Path,
    version: &str,
    previous_version: &str,
    platform: &str,
    applied: &BTreeSet<String>,
    assets: &UserAssets,
    warnings: &[String],
) -> Result<()> {
    let mut state = State::load(portable)?.unwrap_or_else(|| new_package_state(version, platform));
    state.schema = STATE_SCHEMA;
    state.installed_version = version.to_string();
    state.platform = platform.to_string();
    state.installed_at = utc_now_iso();
    state.previous_version = Some(previous_version.to_string());
    state.updated_by = Some(format!("playkit-updater/{}", env!("CARGO_PKG_VERSION")));
    state.patches = applied.iter().cloned().collect();
    state.patch_warnings = warnings.to_vec();
    state.user_scripts = assets.scripts.clone();
    state.user_fonts = assets.fonts.clone();
    state.user_script_opts = assets.script_opts.clone();

    let mut official_hashes = BTreeMap::new();
    let mut generated_hashes = BTreeMap::new();
    let mut targets: BTreeSet<String> = discover_managed(portable).into_iter().collect();
    targets.extend(state.official.keys().cloned());
    for target in targets {
        if managed_kind(&target).is_none() {
            continue;
        }
        let config_path = portable.join(&target);
        let official_path = official_dir(portable).join(&target);
        if !official_path.is_file() {
            if config_path.is_file() {
                copy_file(&config_path, &official_path)?;
            } else {
                continue;
            }
        }
        official_hashes.insert(target.clone(), sha256_file(&official_path)?);
        if config_path.is_file() {
            generated_hashes.insert(target.clone(), sha256_file(&config_path)?);
            copy_file(&config_path, &generated_dir(portable).join(&target))?;
        }
    }
    state.official = official_hashes;
    state.generated = generated_hashes;
    state.user_fingerprint = Some(user_layer_fingerprint(portable, version, platform)?);
    state.save(portable)
}

fn copy_log_to_staged(layout: &Layout, staged_portable: &Path) {
    let destination = staged_portable.join(".playkit").join("updater.log");
    let mut data = Vec::new();
    if let Ok(bytes) = fs::read(layout.log_path()) {
        data.extend_from_slice(&bytes);
    }
    data.extend_from_slice(
        format!(
            "[{}] [info] staged new installation; starting transaction\n",
            utc_now_iso()
        )
        .as_bytes(),
    );
    let _ = atomic_write(&destination, &data);
}

#[derive(Debug, Clone)]
pub struct CaptureOptions {
    pub root: PathBuf,
    pub dry_run: bool,
    pub quiet: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct CaptureReport {
    pub targets: BTreeMap<String, usize>,
    pub warnings: Vec<String>,
    pub dry_run: bool,
}

pub fn capture(options: &CaptureOptions) -> Result<CaptureReport> {
    let layout = Layout::new(&options.root)?;
    let logger = Logger::new(layout.log_path(), options.quiet);
    let mut reporter = Reporter::new(&layout.root, None, logger);
    reporter.report("capturing", "status.capture", &[], None);
    let result = capture_inner(options, &layout);
    match &result {
        Ok(report) => reporter.report(
            "captured",
            "status.captured",
            &[&report.targets.len().to_string()],
            None,
        ),
        Err(error) => reporter.report("failed", error.message_id, &[], Some(error.detail.clone())),
    }
    result
}

fn capture_inner(options: &CaptureOptions, layout: &Layout) -> Result<CaptureReport> {
    let _lock = acquire_lock(layout)?;
    let platform = detect_platform(&layout.root, None)?;
    let version = read_install_version(&layout.root, platform)?;
    let portable = layout.root.join("portable_config");
    let state = State::load(&portable)?;
    let has_baseline = state.is_some()
        || portable.join(".playkit").join("official").is_dir()
        || portable.join(".playkit").join("generated").is_dir();
    if !has_baseline {
        return Err(Failure::blocked(
            "error.no_baseline",
            "missing .playkit state; reinstall this version once to create a baseline",
        ));
    }
    let mut warnings = Vec::new();
    let captured = capture_user_edits(
        &CaptureContext {
            current_portable: &portable,
            target_user_dir: &portable.join("user"),
            fallback_portable: &portable,
            state_old: state.as_ref(),
            policy: UnmanagedPolicy::Capture,
            version_label: &version,
        },
        &mut warnings,
    )?;
    if !options.dry_run {
        merge_auto_patches(&portable.join("user"), &captured)?;
        refresh_after_capture(&portable, &version, platform)?;
    }
    Ok(CaptureReport {
        targets: captured
            .iter()
            .map(|(target, patch)| (target.clone(), patch.len()))
            .collect(),
        warnings,
        dry_run: options.dry_run,
    })
}

/// Capture records the current files as the new generated baseline.  Without
/// this, the next repair would see a file that differs from both the official
/// baseline and the old generated snapshot and refuse to run, even though the
/// difference was just captured into an automatic patch.
fn refresh_after_capture(portable: &Path, version: &str, platform: &str) -> Result<()> {
    let Some(mut state) = State::load(portable)? else {
        return Ok(());
    };
    let mut generated_hashes = BTreeMap::new();
    for target in discover_managed(portable) {
        let config_path = portable.join(&target);
        if !config_path.is_file() {
            continue;
        }
        generated_hashes.insert(target.clone(), sha256_file(&config_path)?);
        copy_file(&config_path, &generated_dir(portable).join(&target))?;
    }
    state.generated = generated_hashes;
    state.patches = patch_targets(portable)?;
    state.user_fingerprint = Some(user_layer_fingerprint(portable, version, platform)?);
    state.save(portable)
}

#[derive(Debug, Clone)]
pub struct RepairOptions {
    pub root: PathBuf,
    pub assume_official: bool,
    /// Skip the whole repair when the user layer fingerprint still matches the
    /// state written by the last install, repair or capture.
    pub if_needed: bool,
    /// Write `update-status.json`.  Automatic startup repair disables this so
    /// it cannot overwrite the status of a user-initiated install/rollback.
    pub report_status: bool,
    pub quiet: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct RepairReport {
    pub repaired: bool,
    /// True when repair changed generated configuration files or copied a new
    /// version of a user asset.  The Lua script uses this to decide whether an
    /// automatic restart would load anything new.
    pub changed: bool,
}

pub fn repair(options: &RepairOptions) -> Result<RepairReport> {
    let layout = Layout::new(&options.root)?;
    let logger = Logger::new(layout.log_path(), options.quiet);
    if !options.report_status {
        let result = repair_inner(options, &layout);
        match &result {
            Ok(report) if report.repaired && report.changed => {
                logger.info("repair-auto: changes applied")
            }
            Ok(report) if report.repaired => logger.info("repair-auto: no changes applied"),
            Ok(_) => logger.info("repair-auto: up to date"),
            Err(error) => logger.error(format!(
                "repair-auto failed: {} ({})",
                error.user, error.detail
            )),
        }
        return result;
    }
    let mut reporter = Reporter::new(&layout.root, None, logger);
    reporter.report("repairing", "status.repair", &[], None);
    let result = repair_inner(options, &layout);
    match &result {
        Ok(report) if !report.repaired => {
            reporter.report("up-to-date", "status.unchanged", &[], None)
        }
        Ok(_) => reporter.report("repaired", "status.repaired", &[], None),
        Err(error) => reporter.report("failed", error.message_id, &[], Some(error.detail.clone())),
    }
    result
}

fn repair_inner(options: &RepairOptions, layout: &Layout) -> Result<RepairReport> {
    let platform = detect_platform(&layout.root, None)?;
    let version = read_install_version(&layout.root, platform)?;
    let portable = layout.root.join("portable_config");
    ensure_user_data_dir(&portable)?;
    if options.if_needed {
        if let Some(state) = State::load(&portable)? {
            let fingerprint = user_layer_fingerprint(&portable, &version, platform)?;
            if state.user_fingerprint.as_deref() == Some(fingerprint.as_str())
                && state.installed_version == version
                && state.platform == platform
                && state_has_snapshots(&portable, &state)
            {
                return Ok(RepairReport {
                    repaired: false,
                    changed: false,
                });
            }
        }
    }
    let _lock = match try_acquire_lock(layout)? {
        Some(lock) => lock,
        None if options.if_needed => {
            // An install or rollback owns the lock.  It will write a fresh
            // fingerprint itself; do not interfere or report a failure.
            return Ok(RepairReport {
                repaired: false,
                changed: false,
            });
        }
        None => {
            return Err(Failure::blocked(
                "error.busy",
                format!("{}: lock is held", layout.lock_path().display()),
            ))
        }
    };
    let old_state = State::load(&portable)?;
    let mut warnings = Vec::new();
    let timestamp = utc_now_iso().replace([':', '-'], "");
    let mut targets: BTreeSet<String> = discover_managed(&portable).into_iter().collect();
    targets.extend(patch_targets(&portable)?);
    if let Some(state) = &old_state {
        targets.extend(state.official.keys().cloned());
        targets.extend(state.generated.keys().cloned());
    }
    let before = managed_config_hashes(&portable, &targets)?;
    for target in &targets {
        let Some(kind) = managed_kind(target) else {
            continue;
        };
        let config_path = portable.join(target);
        let official_path = official_dir(&portable).join(target);
        if !config_path.is_file() || !official_path.is_file() {
            continue;
        }
        let current = ConfigDoc::read(&config_path, kind)?;
        let official = ConfigDoc::read(&official_path, kind)?;
        let differs_from_official = current.render() != official.render();
        let differs_from_generated = old_state
            .as_ref()
            .and_then(|state| state.generated.get(target))
            .map(|hash| sha256_file(&config_path).map(|actual| &actual != hash))
            .transpose()?
            .unwrap_or(false);
        if differs_from_official && differs_from_generated {
            let backup = portable
                .join("user")
                .join("backup")
                .join(format!("repair-{timestamp}"))
                .join(target);
            copy_file(&config_path, &backup)?;
            if !options.assume_official {
                return Err(Failure::blocked(
                    "error.repair_unmanaged",
                    format!(
                        "{target}: use --assume-official after backing it up, or run capture first"
                    ),
                ));
            }
            warnings.push(tr("warning.backup", &[target]));
        }
    }
    let mut assets = install_user_assets(&portable, old_state.as_ref(), &mut warnings)?;
    remove_stale_user_assets(&portable, old_state.as_ref(), &mut assets, &mut warnings);
    // Migrate schema-1 automatic patches left by an older helper.  An empty
    // capture set preserves every existing automatic operation.
    merge_auto_patches(&portable.join("user"), &BTreeMap::new())?;
    let applied = apply_patches(&portable, &portable.join("user"), &mut warnings)?;
    let after = managed_config_hashes(&portable, &targets)?;
    let previous = old_state
        .as_ref()
        .map(|state| state.installed_version.clone())
        .unwrap_or_else(|| version.clone());
    finalize_state(
        &portable, &version, &previous, platform, &applied, &assets, &warnings,
    )?;
    Ok(RepairReport {
        repaired: true,
        changed: before != after || assets.changed,
    })
}

fn state_has_snapshots(portable: &Path, state: &State) -> bool {
    state
        .official
        .keys()
        .all(|target| official_dir(portable).join(target).is_file())
        && state
            .generated
            .keys()
            .all(|target| generated_dir(portable).join(target).is_file())
}

fn managed_config_hashes(
    portable: &Path,
    targets: &BTreeSet<String>,
) -> Result<BTreeMap<String, Option<String>>> {
    let mut result = BTreeMap::new();
    for target in targets {
        let path = portable.join(target);
        result.insert(
            target.clone(),
            if path.is_file() {
                Some(sha256_file(&path)?)
            } else {
                None
            },
        );
    }
    Ok(result)
}

#[derive(Debug, Clone)]
pub struct RelaunchOptions {
    pub root: PathBuf,
    pub wait_pid: u32,
    pub wait_timeout: Duration,
    pub quiet: bool,
}

/// Wait for the current player process to exit, then start it again.  Used by
/// `update-check.lua` after an automatic repair changed the generated
/// configuration: the current process has already read the old files.
pub fn relaunch_player(options: &RelaunchOptions) -> Result<()> {
    let layout = Layout::new(&options.root)?;
    let logger = Logger::new(layout.log_path(), options.quiet);
    logger.info(format!("relaunch: waiting for pid {}", options.wait_pid));
    let result = (|| -> Result<()> {
        let platform = detect_platform(&layout.root, None)?;
        if options.wait_pid != 0 {
            wait_for_process(options.wait_pid, options.wait_timeout)?;
        }
        relaunch(&layout, platform)
    })();
    match &result {
        Ok(()) => logger.info("relaunch: player started"),
        Err(error) => logger.error(format!(
            "relaunch failed: {} ({})",
            error.user, error.detail
        )),
    }
    result
}

#[derive(Debug, Clone)]
pub struct RollbackOptions {
    pub root: PathBuf,
    pub wait_pid: u32,
    pub wait_timeout: Duration,
    pub request_id: Option<String>,
    pub require_exit_ack: bool,
    pub relaunch: RelaunchPolicy,
    pub quiet: bool,
}

pub fn rollback(options: &RollbackOptions) -> Result<()> {
    let layout = Layout::new(&options.root)?;
    let logger = Logger::new(layout.log_path(), options.quiet);
    let mut reporter =
        Reporter::new(&layout.root, None, logger).with_request_id(options.request_id.clone());
    reporter.report("rolling-back", "status.rollback", &[], None);
    let result = rollback_inner(options, &layout, &mut reporter);
    match &result {
        Ok(()) => reporter.report("rolled-back", "status.restored", &[], None),
        Err(error) => reporter.report("failed", error.message_id, &[], Some(error.detail.clone())),
    }
    result
}

// A detached worker must not swap merely because the player later exited
// on its own (e.g. after the UI stopped waiting for this request).
fn wait_for_swap_exit(
    layout: &Layout,
    pid: u32,
    timeout: Duration,
    request_id: Option<&str>,
    require_ack: bool,
) -> Result<()> {
    wait_for_process(pid, timeout)?;
    if require_ack {
        let path = layout.status_path().with_file_name("update-exit-ack");
        let ack = fs::read_to_string(&path).ok();
        if request_id.is_none() || ack.as_deref() != request_id {
            return Err(Failure::blocked(
                "error.exit_ack",
                "missing or mismatched player exit acknowledgement",
            ));
        }
        remove_file_retry(&path)?;
    }
    Ok(())
}

fn validate_rollback_backup(layout: &Layout, platform: &str) -> Result<()> {
    check_rollback(layout)?;
    runtime_path_exists(&layout.previous, true)?;
    read_install_version(&layout.previous, platform)?;
    let paths: &[&str] = if platform == "windows-x64" {
        &["mpv.exe"]
    } else {
        &["mpv-playkit", "mpv/AppRun", "mpv/AppRun.sh", "mpv/bin/mpv"]
    };
    for relative in paths {
        let path = layout.previous.join(relative);
        let invalid = || Failure::blocked("error.backup_player", path.display().to_string());
        // The bundled Linux launcher may use internal AppDir links. Allow
        // those, but not a target outside the validated backup directory.
        let resolved = fs::canonicalize(&path).map_err(|_| invalid())?;
        if !resolved.starts_with(&layout.previous) || !resolved.is_file() {
            return Err(invalid());
        }
        let mut file = fs::File::open(&resolved)
            .map_err(|e| io_context(&format!("read {}", path.display()), e))?;
        let mut header = [0; 4];
        if file.read_exact(&mut header).is_err() {
            return Err(invalid());
        }
        let valid_magic = if platform == "windows-x64" {
            let mut offset = [0; 4];
            header.starts_with(b"MZ")
                && file.seek(SeekFrom::Start(0x3c)).is_ok()
                && file.read_exact(&mut offset).is_ok()
                && {
                    let offset = u64::from(u32::from_le_bytes(offset));
                    offset >= 0x40
                        && file.seek(SeekFrom::Start(offset)).is_ok()
                        && file.read_exact(&mut header).is_ok()
                        && &header == b"PE\0\0"
                }
        } else {
            header.starts_with(b"#!") || &header == b"\x7fELF"
        };
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if file.metadata()?.permissions().mode() & 0o111 == 0 {
                return Err(invalid());
            }
        }
        if !valid_magic {
            return Err(invalid());
        }
    }
    Ok(())
}

fn rollback_inner(
    options: &RollbackOptions,
    layout: &Layout,
    reporter: &mut Reporter,
) -> Result<()> {
    let _lock = acquire_lock(layout)?;
    let platform = detect_platform(&layout.root, None)?;
    validate_rollback_backup(layout, platform)?;
    if options.wait_pid != 0 {
        reporter.report("waiting", "status.wait_rollback", &[], None);
        wait_for_swap_exit(
            layout,
            options.wait_pid,
            options.wait_timeout,
            options.request_id.as_deref(),
            options.require_exit_ack,
        )?;
    }
    validate_rollback_backup(layout, platform)?;
    reporter.report("rolling-back", "status.exchange", &[], None);
    // Carry the current playback state into the previous package before
    // restoring it, using the same rules as an install.
    let current_portable = layout.root.join("portable_config");
    let previous_portable = layout.previous.join("portable_config");
    preserve_runtime(&current_portable, &previous_portable)?;
    let recovery_path = perform_rollback(layout)?;
    if let Some(recovery) = &recovery_path {
        reporter
            .logger()
            .warn(tr("warning.recovery", &[&recovery.to_string_lossy()]));
    }
    let should_relaunch = match options.relaunch {
        RelaunchPolicy::Yes => true,
        RelaunchPolicy::No => false,
        RelaunchPolicy::Auto => options.wait_pid != 0,
    };
    if should_relaunch {
        relaunch(layout, platform)
            .map_err(|error| Failure::failed("error.rollback_launch", error.detail))?;
    }
    Ok(())
}

pub fn verify_install(root: &Path) -> Result<Vec<String>> {
    let layout = Layout::new(root)?;
    let platform = detect_platform(&layout.root, None)?;
    let version = read_install_version(&layout.root, platform)?;
    let portable = layout.root.join("portable_config");
    let state = State::load(&portable)?.ok_or_else(|| {
        Failure::failed(
            "error.install_missing",
            format!("{}", state_path(&portable).display()),
        )
    })?;
    if state.installed_version != version {
        return Err(Failure::failed(
            "error.install_version",
            format!("{} != {version}", state.installed_version),
        ));
    }
    let mut warnings = crate::state::verify_state(&portable)?;
    for (target, expected) in &state.generated {
        let path = portable.join(target);
        if !path.is_file() {
            warnings.push(tr("warning.config_missing", &[target]));
            continue;
        }
        let actual = sha256_file(&path)?;
        if &actual != expected {
            warnings.push(tr("warning.config_hash", &[target]));
        }
        if managed_kind(target).is_some() {
            ConfigDoc::read(&path, managed_kind(target).unwrap())?;
        }
    }
    for target in state.user_scripts.iter().map(|s| format!("scripts/{s}")) {
        if !portable.join(&target).is_file() {
            warnings.push(tr("warning.script_missing", &[&target]));
        }
    }
    for target in state.user_fonts.iter().map(|s| format!("fonts/{s}")) {
        if !portable.join(&target).is_file() {
            warnings.push(tr("warning.font_missing", &[&target]));
        }
    }
    Ok(warnings)
}

pub fn read_status_file(root: &Path) -> Result<Option<crate::status::Status>> {
    let layout = Layout::new(root)?;
    crate::status::read_status(&layout.status_path())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::ConfigKind;
    use tempfile::tempdir;

    fn doc(text: &str) -> ConfigDoc {
        ConfigDoc::parse(text, ConfigKind::Mpv).unwrap()
    }

    fn test_platform() -> &'static str {
        if cfg!(windows) {
            "windows-x64"
        } else {
            "linux-x64"
        }
    }

    fn write_version_file(root: &Path, version: &str) {
        fs::create_dir_all(root).unwrap();
        let data = serde_json::json!({
            "schema": 1,
            "playkit_version": version,
            "platform": test_platform(),
        });
        fs::write(
            root.join("playkit-version.json"),
            serde_json::to_vec(&data).unwrap(),
        )
        .unwrap();
    }

    #[test]
    fn detached_swap_requires_matching_exit_ack_even_after_pid_exits() {
        let dir = tempdir().unwrap();
        let layout = Layout::new(dir.path()).unwrap();
        let path = layout.status_path().with_file_name("update-exit-ack");
        ensure_dir(path.parent().unwrap()).unwrap();
        for wrong in [None, Some("different-request")] {
            if let Some(wrong) = wrong {
                fs::write(&path, wrong).unwrap();
            }
            assert!(
                wait_for_swap_exit(&layout, 0, Duration::ZERO, Some("this-request"), true).is_err()
            );
        }
        fs::write(&path, "this-request").unwrap();
        wait_for_swap_exit(&layout, 0, Duration::ZERO, Some("this-request"), true).unwrap();
        assert!(!path.exists());
        wait_for_swap_exit(&layout, 0, Duration::ZERO, None, false).unwrap();
    }

    #[test]
    fn playback_mirror_does_not_delete_a_directory_in_place_of_a_file() {
        let dir = tempdir().unwrap();
        let current = dir.path().join("current");
        let previous = dir.path().join("previous");
        fs::create_dir_all(&current).unwrap();
        let unexpected = previous.join("saved-props.json");
        fs::create_dir_all(&unexpected).unwrap();
        fs::write(unexpected.join("keep"), b"data").unwrap();
        assert!(preserve_runtime(&current, &previous).is_err());
        assert!(unexpected.join("keep").is_file());
    }

    #[test]
    fn language_sync_mirrors_only_the_preference() {
        for latest in [None, Some("auto\n"), Some("zh-Hant\n")] {
            for old in [None, Some("auto\n"), Some("ja\n")] {
                let dir = tempdir().unwrap();
                let current = dir.path().join("current");
                let backup = dir.path().join("backup");
                for (root, value) in [(&current, latest), (&backup, old)] {
                    if let Some(value) = value {
                        let data = root.join(USER_DATA_DIR);
                        fs::create_dir_all(&data).unwrap();
                        fs::write(data.join("language.txt"), value).unwrap();
                    }
                }
                let nested = backup.join(USER_DATA_DIR).join("other");
                fs::create_dir_all(&nested).unwrap();
                fs::write(nested.join("language.txt"), "keep").unwrap();

                preserve_runtime(&current, &backup).unwrap();
                let preference = backup.join(USER_DATA_DIR).join("language.txt");
                match latest {
                    Some(value) => assert_eq!(fs::read_to_string(preference).unwrap(), value),
                    None => assert_eq!(
                        fs::symlink_metadata(preference).unwrap_err().kind(),
                        std::io::ErrorKind::NotFound
                    ),
                }
                assert_eq!(fs::read(nested.join("language.txt")).unwrap(), b"keep");
            }
        }
    }

    #[test]
    fn language_sync_does_not_overwrite_linked_files() {
        let dir = tempdir().unwrap();
        let current = dir.path().join("current");
        let backup = dir.path().join("backup");
        for root in [&current, &backup] {
            fs::create_dir_all(root.join(USER_DATA_DIR)).unwrap();
        }
        let pref = Path::new("user/data/language.txt");
        fs::write(current.join(pref), b"auto\n").unwrap();
        let outside = dir.path().join("outside");
        fs::write(&outside, b"keep").unwrap();
        fs::hard_link(&outside, backup.join(pref)).unwrap();
        preserve_runtime(&current, &backup).unwrap();
        assert_eq!(fs::read(&outside).unwrap(), b"keep");
        assert_eq!(fs::read(backup.join(pref)).unwrap(), b"auto\n");
    }

    #[cfg(unix)]
    #[test]
    fn language_sync_rejects_symlinks_in_both_trees() {
        use std::os::unix::fs::symlink;
        for path in ["user", "user/data", "user/data/language.txt"] {
            let dir = tempdir().unwrap();
            let safe = dir.path().join("safe");
            let linked = dir.path().join("linked");
            let outside = dir.path().join("outside");
            let link = linked.join(path);
            let pref = Path::new("user/data/language.txt");
            fs::create_dir_all(link.parent().unwrap()).unwrap();
            symlink(outside.join(path), &link).unwrap();
            // A dangling link must never be treated as a deleted file.
            assert!(preserve_runtime(&linked, &safe).is_err());
            fs::create_dir_all(outside.join(USER_DATA_DIR)).unwrap();
            fs::write(outside.join(pref), b"keep").unwrap();
            assert!(preserve_runtime(&safe, &linked).is_err());
            fs::create_dir_all(safe.join(USER_DATA_DIR)).unwrap();
            fs::write(safe.join(pref), b"auto").unwrap();
            assert!(preserve_runtime(&safe, &linked).is_err());
            assert!(preserve_runtime(&linked, &safe).is_err());
            assert_eq!(fs::read(outside.join(pref)).unwrap(), b"keep");
            assert_eq!(fs::read(safe.join(pref)).unwrap(), b"auto");
        }
    }

    #[cfg(windows)]
    #[test]
    fn language_sync_rejects_junctions_in_both_trees() {
        let dir = tempdir().unwrap();
        let safe = dir.path().join("safe");
        let linked = dir.path().join("linked");
        let outside = dir.path().join("outside");
        fs::create_dir_all(&outside).unwrap();
        fs::create_dir_all(linked.join("user")).unwrap();
        fs::write(outside.join("language.txt"), b"keep").unwrap();
        let result = std::process::Command::new("cmd.exe")
            .current_dir(dir.path())
            .args(["/d", "/c", "mklink", "/j", r"linked\user\data", "outside"])
            .output()
            .unwrap();
        assert!(result.status.success(), "{result:?}");
        assert!(preserve_runtime(&safe, &linked).is_err());
        assert!(preserve_runtime(&linked, &safe).is_err());
        fs::create_dir_all(safe.join(USER_DATA_DIR)).unwrap();
        fs::write(safe.join("user/data/language.txt"), b"auto").unwrap();
        assert!(preserve_runtime(&safe, &linked).is_err());
        assert_eq!(fs::read(outside.join("language.txt")).unwrap(), b"keep");
    }

    #[test]
    fn preserve_user_data_migrates_the_whole_subtree() {
        let dir = tempdir().unwrap();
        let current = dir.path().join("current");
        let staged = dir.path().join("staged");
        fs::create_dir_all(current.join(USER_DATA_DIR).join("nested")).unwrap();
        fs::create_dir_all(staged.join(USER_DATA_DIR)).unwrap();
        fs::write(
            current.join(USER_DATA_DIR).join("mpvHistory.log"),
            b"new history\n",
        )
        .unwrap();
        fs::write(
            current.join(USER_DATA_DIR).join("mpvBookmark.log"),
            b"new bookmark\n",
        )
        .unwrap();
        fs::write(
            current
                .join(USER_DATA_DIR)
                .join("nested")
                .join("future.log"),
            b"future data\n",
        )
        .unwrap();
        fs::write(
            staged.join(USER_DATA_DIR).join("README.md"),
            b"documentation\n",
        )
        .unwrap();

        preserve_user_data(&current, &staged).unwrap();

        let staged_data = staged.join(USER_DATA_DIR);
        assert_eq!(
            fs::read_to_string(staged_data.join("mpvHistory.log")).unwrap(),
            "new history\n"
        );
        assert_eq!(
            fs::read_to_string(staged_data.join("mpvBookmark.log")).unwrap(),
            "new bookmark\n"
        );
        assert_eq!(
            fs::read_to_string(staged_data.join("nested/future.log")).unwrap(),
            "future data\n"
        );
        assert_eq!(
            fs::read_to_string(staged_data.join("README.md")).unwrap(),
            "documentation\n"
        );
    }

    #[test]
    fn preserve_user_data_migrates_screenshots_and_burst_queue() {
        let dir = tempdir().unwrap();
        let current = dir.path().join("current");
        let staged = dir.path().join("staged");
        fs::create_dir_all(current.join("user/screenshots")).unwrap();
        fs::create_dir_all(current.join("user/screenshot-tools")).unwrap();

        fs::write(current.join("user/screenshots/frame.png"), b"png bytes\n").unwrap();
        fs::write(
            current.join("user/screenshot-tools/queue.jsonl"),
            b"{\"path\":\"frame.png\"}\n",
        )
        .unwrap();

        preserve_user_data(&current, &staged).unwrap();

        assert_eq!(
            fs::read_to_string(staged.join("user/screenshots/frame.png")).unwrap(),
            "png bytes\n"
        );
        assert_eq!(
            fs::read_to_string(staged.join("user/screenshot-tools/queue.jsonl")).unwrap(),
            "{\"path\":\"frame.png\"}\n"
        );
        assert!(staged.join(USER_DATA_DIR).is_dir());
    }

    #[test]
    fn ensure_user_data_dir_creates_a_missing_directory() {
        let dir = tempdir().unwrap();
        let portable = dir.path().join("portable_config");
        fs::create_dir_all(&portable).unwrap();

        ensure_user_data_dir(&portable).unwrap();

        assert!(portable.join(USER_DATA_DIR).is_dir());
    }

    #[test]
    fn read_install_version_accepts_development_labels() {
        let dir = tempdir().unwrap();
        for version in ["ci", "0.0.0-dev", "2026.11"] {
            write_version_file(dir.path(), version);
            assert_eq!(
                read_install_version(dir.path(), test_platform()).unwrap(),
                version
            );
        }
    }

    #[test]
    fn read_install_version_rejects_unsafe_labels() {
        let dir = tempdir().unwrap();
        for version in ["", "..", "../evil", "a/b", "a\\b"] {
            write_version_file(dir.path(), version);
            assert!(
                read_install_version(dir.path(), test_platform()).is_err(),
                "{version:?} should be rejected"
            );
        }
    }

    /// CI packages are stamped with a non-release version such as `ci`.  The
    /// startup auto repair must still work on them; only installs need
    /// comparable release versions.
    #[test]
    fn repair_supports_a_development_install() {
        let dir = tempdir().unwrap();
        let root = dir.path().join("mpv-PlayKit-ci");
        fs::create_dir_all(root.join("portable_config")).unwrap();
        let marker = if cfg!(windows) {
            "mpv.exe"
        } else {
            "mpv-playkit"
        };
        fs::write(root.join(marker), b"").unwrap();
        write_version_file(&root, "ci");
        let options = RepairOptions {
            root: root.clone(),
            assume_official: false,
            if_needed: true,
            report_status: false,
            quiet: true,
        };

        let report = repair(&options).unwrap();
        assert!(report.repaired);
        let state = State::load(&root.join("portable_config")).unwrap().unwrap();
        assert_eq!(state.installed_version, "ci");

        let again = repair(&options).unwrap();
        assert!(!again.repaired);
    }

    #[test]
    fn runtime_data_is_copied_and_the_directory_is_created() {
        let dir = tempdir().unwrap();
        let current = dir.path().join("current/portable_config");
        let staged = dir.path().join("staged/portable_config");
        fs::create_dir_all(current.join(USER_DATA_DIR).join("nested")).unwrap();
        fs::write(
            current.join(USER_DATA_DIR).join("mpvHistory.log"),
            b"history\n",
        )
        .unwrap();
        fs::write(
            current
                .join(USER_DATA_DIR)
                .join("nested")
                .join("mpvBookmark.log"),
            b"bookmark\n",
        )
        .unwrap();

        preserve_runtime(&current, &staged).unwrap();
        assert_eq!(
            fs::read(staged.join(USER_DATA_DIR).join("mpvHistory.log")).unwrap(),
            b"history\n"
        );
        assert_eq!(
            fs::read(
                staged
                    .join(USER_DATA_DIR)
                    .join("nested")
                    .join("mpvBookmark.log")
            )
            .unwrap(),
            b"bookmark\n"
        );

        // A fresh install has no data directory in the package; the helper
        // still creates the user-owned location for runtime writers.
        let empty_current = dir.path().join("empty-current/portable_config");
        let empty_staged = dir.path().join("empty-staged/portable_config");
        preserve_runtime(&empty_current, &empty_staged).unwrap();
        assert!(empty_staged.join(USER_DATA_DIR).is_dir());
    }

    #[test]
    fn repair_if_needed_creates_the_user_data_directory() {
        let dir = tempdir().unwrap();
        let root = dir.path().join("mpv-PlayKit-ci");
        fs::create_dir_all(root.join("portable_config")).unwrap();
        let marker = if cfg!(windows) {
            "mpv.exe"
        } else {
            "mpv-playkit"
        };
        fs::write(root.join(marker), b"").unwrap();
        write_version_file(&root, "ci");
        let options = RepairOptions {
            root: root.clone(),
            assume_official: false,
            if_needed: true,
            report_status: false,
            quiet: true,
        };

        repair(&options).unwrap();
        let data = root.join("portable_config").join(USER_DATA_DIR);
        assert!(data.is_dir());
        fs::remove_dir(&data).unwrap();
        let report = repair(&options).unwrap();
        assert!(!report.repaired);
        assert!(data.is_dir());
    }

    #[test]
    fn compact_auto_items_keeps_last_key_operation() {
        let items = vec![
            PatchItem::Key(crate::patch::PatchEntry {
                section: None,
                key: "volume".into(),
                op: PatchOp::Set,
                value: "60".into(),
                line: 0,
            }),
            PatchItem::Key(crate::patch::PatchEntry {
                section: None,
                key: "volume".into(),
                op: PatchOp::Set,
                value: "70".into(),
                line: 0,
            }),
        ];
        let compacted = compact_auto_items(items, ConfigKind::Mpv);
        assert_eq!(compacted.len(), 1);
        match &compacted[0] {
            PatchItem::Key(entry) => assert_eq!(entry.value, "70"),
            _ => panic!("expected key operation"),
        }
    }

    #[test]
    fn merge_auto_patches_converts_schema_one_and_keeps_newest_key() {
        let dir = tempdir().unwrap();
        let user = dir.path().join("user");
        atomic_write(
            &user.join("patches/auto/mpv.conf.patch"),
            b"schema=1\ntarget=mpv.conf\nvolume=60\n",
        )
        .unwrap();
        atomic_write(
            &user.join("patches/auto/v2/mpv.conf.patch"),
            b"schema=2\ntarget=mpv.conf\n@append\n|# keep me\n@end\n",
        )
        .unwrap();
        atomic_write(
            &user.join("patches/auto/script-opts/uosc.conf.patch"),
            b"schema=1\ntarget=script-opts/uosc.conf\nbackground-color=#000000C0\n",
        )
        .unwrap();
        let mut captured = BTreeMap::new();
        captured.insert(
            "mpv.conf".to_string(),
            CapturedPatch {
                keys: vec![crate::patch::PatchEntry {
                    section: None,
                    key: "volume".into(),
                    op: PatchOp::Set,
                    value: "70".into(),
                    line: 0,
                }],
                lines: Vec::new(),
            },
        );

        merge_auto_patches(&user, &captured).unwrap();

        assert!(!user.join("patches/auto/mpv.conf.patch").exists());
        let text = fs::read_to_string(user.join("patches/auto/v2/mpv.conf.patch")).unwrap();
        assert!(text.contains("schema=2"), "{text}");
        assert!(text.contains("volume=70"), "{text}");
        assert!(!text.contains("volume=60"), "{text}");
        assert!(text.contains("# keep me"), "{text}");
        assert!(!user
            .join("patches/auto/script-opts/uosc.conf.patch")
            .exists());
        let uosc =
            fs::read_to_string(user.join("patches/auto/v2/script-opts/uosc.conf.patch")).unwrap();
        assert!(uosc.contains("background-color=#000000C0"), "{uosc}");
    }

    #[test]
    fn merge_auto_patches_keeps_existing_v2_when_nothing_changed() {
        let dir = tempdir().unwrap();
        let user = dir.path().join("user");
        atomic_write(
            &user.join("patches/auto/v2/mpv.conf.patch"),
            b"schema=2\ntarget=mpv.conf\n@append\n|# keep me\n@end\n",
        )
        .unwrap();

        merge_auto_patches(&user, &BTreeMap::new()).unwrap();

        let text = fs::read_to_string(user.join("patches/auto/v2/mpv.conf.patch")).unwrap();
        assert!(text.contains("# keep me"), "{text}");
    }

    #[test]
    fn comments_are_representable_as_line_operations() {
        let current = doc("# my note\nosc=yes\nvolume=70\n");
        let baseline = doc("# official note\nosc=yes\nvolume=100\n");
        let captured = crate::config::capture_patch(&current, &baseline).unwrap();
        assert_eq!(captured.keys.len(), 1);
        assert_eq!(captured.lines.len(), 1);
        crate::config::verify_capture(&current, &baseline, &captured).unwrap();
    }

    #[test]
    fn policy_parsing() {
        assert_eq!(
            UnmanagedPolicy::parse("capture").unwrap(),
            UnmanagedPolicy::Capture
        );
        assert!(UnmanagedPolicy::parse("other").is_err());
        assert_eq!(RelaunchPolicy::parse("auto").unwrap(), RelaunchPolicy::Auto);
    }
}
