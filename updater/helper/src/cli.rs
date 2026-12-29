//! Command-line parsing and dispatch.

use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::time::Duration;

use crate::i18n::text;
use crate::status::{Logger, Reporter};
use crate::swap::Layout;
use crate::update::{
    self, CaptureOptions, InstallOptions, RelaunchOptions, RelaunchPolicy, RepairOptions,
    RollbackOptions, UnmanagedPolicy,
};
use crate::util::{Failure, Result};

const USAGE: &str = "\
playkit-updater {version}

{usage}:
  playkit-updater install  --root <root> --repository <owner/repo> --tag <tag>
                            [--wait-pid <pid>] [--wait-timeout <seconds>] [--request-id <id>]
                            [--unmanaged capture|discard|abort]
                            [--relaunch auto|yes|no] [--detach] [--quiet]
  playkit-updater capture  --root <root> [--dry-run] [--quiet]
  playkit-updater repair   --root <root> [--assume-official] [--if-needed] [--quiet]
  playkit-updater relaunch --root <root> [--wait-pid <pid>] [--wait-timeout <seconds>]
                            [--detach] [--quiet]
  playkit-updater rollback --root <root> [--wait-pid <pid>] [--wait-timeout <seconds>]
                            [--request-id <id>]
                            [--relaunch auto|yes|no] [--detach] [--quiet]
  playkit-updater verify   --root <root>
  playkit-updater status   --root <root>
  playkit-updater --version

{about}
";

pub fn run(args: Vec<OsString>) -> Result<i32> {
    let args: Vec<String> = args
        .into_iter()
        .map(|arg| {
            arg.into_string()
                .map_err(|_| Failure::usage(text("cli.utf", &[])))
        })
        .collect::<Result<Vec<_>>>()?;
    let args: Vec<String> = args.into_iter().filter(|arg| arg != "--worker").collect();
    let Some(command) = args.first().map(String::as_str) else {
        print!(
            "{}",
            USAGE
                .replace("{version}", env!("CARGO_PKG_VERSION"))
                .replace("{usage}", &text("cli.usage", &[]))
                .replace("{about}", &text("cli.about", &[]))
        );
        return Ok(0);
    };
    match command {
        "--version" | "version" => {
            println!("playkit-updater {}", env!("CARGO_PKG_VERSION"));
            Ok(0)
        }
        "--help" | "-h" | "help" => {
            print!(
                "{}",
                USAGE
                    .replace("{version}", env!("CARGO_PKG_VERSION"))
                    .replace("{usage}", &text("cli.usage", &[]))
                    .replace("{about}", &text("cli.about", &[]))
            );
            Ok(0)
        }
        "install" => install(&args[1..]),
        "capture" => capture(&args[1..]),
        "repair" => repair(&args[1..], false),
        // Internal alias used by update-check.lua.  A helper older than the
        // fingerprint feature rejects this command with a usage error, which
        // lets the Lua script skip automatic repair instead of repeatedly
        // running a full repair and restarting the player.
        "repair-auto" => repair(&args[1..], true),
        "relaunch" => relaunch(&args[1..]),
        "rollback" => rollback(&args[1..]),
        "verify" => verify(&args[1..]),
        "status" => status(&args[1..]),
        other => Err(Failure::usage(text("cli.unknown", &[other]))),
    }
}

fn install(args: &[String]) -> Result<i32> {
    let root = required_path(args, "--root")?;
    let repository = required_value(args, "--repository")?;
    let tag = required_value(args, "--tag")?;
    let platform = optional_value(args, "--platform");
    let wait_pid = optional_u32(args, "--wait-pid")?.unwrap_or(0);
    let wait_timeout = Duration::from_secs(
        optional_u32(args, "--wait-timeout")?
            .unwrap_or(600)
            .clamp(1, 3600) as u64,
    );
    let unmanaged = UnmanagedPolicy::parse(
        &optional_value(args, "--unmanaged").unwrap_or_else(|| "capture".to_string()),
    )?;
    let relaunch = RelaunchPolicy::parse(
        &optional_value(args, "--relaunch").unwrap_or_else(|| "auto".to_string()),
    )?;
    let quiet = has_flag(args, "--quiet");
    let detach = has_flag(args, "--detach");
    let source_dir = optional_path(args, "--source-dir");
    if source_dir.is_some() && !cfg!(debug_assertions) {
        return Err(Failure::usage(text("cli.source", &[])));
    }
    if detach {
        return detach_worker("install", args, &root);
    }
    let options = InstallOptions {
        root,
        repository,
        tag,
        platform,
        wait_pid,
        wait_timeout,
        request_id: optional_value(args, "--request-id"),
        require_exit_ack: has_flag(args, "--require-exit-ack"),
        unmanaged,
        relaunch,
        source_dir,
        quiet,
    };
    let report = update::install(&options)?;
    if !quiet {
        println!(
            "{}",
            text(
                "cli.installed",
                &[&report.version, &report.previous_version]
            )
        );
        for warning in &report.warnings {
            println!("{}", text("cli.warning", &[warning]));
        }
    }
    Ok(0)
}

fn capture(args: &[String]) -> Result<i32> {
    let root = required_path(args, "--root")?;
    let dry_run = has_flag(args, "--dry-run");
    let quiet = has_flag(args, "--quiet");
    let report = update::capture(&CaptureOptions {
        root,
        dry_run,
        quiet,
    })?;
    if !quiet {
        let json = serde_json::to_string_pretty(&report)
            .map_err(|error| Failure::internal(format!("serialize capture report: {error}")))?;
        println!("{json}");
    }
    Ok(0)
}

fn repair(args: &[String], force_if_needed: bool) -> Result<i32> {
    let root = required_path(args, "--root")?;
    let assume_official = has_flag(args, "--assume-official");
    let if_needed = force_if_needed || has_flag(args, "--if-needed");
    let quiet = has_flag(args, "--quiet");
    let report = update::repair(&RepairOptions {
        root,
        assume_official,
        if_needed,
        report_status: !force_if_needed,
        quiet,
    })?;
    if !quiet {
        if report.repaired {
            println!("{}", text("status.repaired", &[]));
        } else {
            println!("{}", text("status.unchanged", &[]));
        }
    }
    if !if_needed {
        return Ok(0);
    }
    // update-check.lua distinguishes these results without parsing output:
    // 0 = configuration changed and a restart will load it, 3 = nothing to do,
    // 4 = repair ran but produced identical generated files.
    Ok(if !report.repaired {
        3
    } else if report.changed {
        0
    } else {
        4
    })
}

fn relaunch(args: &[String]) -> Result<i32> {
    let root = required_path(args, "--root")?;
    let wait_pid = optional_u32(args, "--wait-pid")?.unwrap_or(0);
    let wait_timeout = Duration::from_secs(
        optional_u32(args, "--wait-timeout")?
            .unwrap_or(600)
            .clamp(1, 3600) as u64,
    );
    let quiet = has_flag(args, "--quiet");
    if has_flag(args, "--detach") {
        return detach_worker("relaunch", args, &root);
    }
    update::relaunch_player(&RelaunchOptions {
        root,
        wait_pid,
        wait_timeout,
        quiet,
    })?;
    Ok(0)
}

fn rollback(args: &[String]) -> Result<i32> {
    let root = required_path(args, "--root")?;
    let wait_pid = optional_u32(args, "--wait-pid")?.unwrap_or(0);
    let wait_timeout = Duration::from_secs(
        optional_u32(args, "--wait-timeout")?
            .unwrap_or(600)
            .clamp(1, 3600) as u64,
    );
    let relaunch = RelaunchPolicy::parse(
        &optional_value(args, "--relaunch").unwrap_or_else(|| "auto".to_string()),
    )?;
    let quiet = has_flag(args, "--quiet");
    if has_flag(args, "--detach") {
        return detach_worker("rollback", args, &root);
    }
    update::rollback(&RollbackOptions {
        root,
        wait_pid,
        wait_timeout,
        request_id: optional_value(args, "--request-id"),
        require_exit_ack: has_flag(args, "--require-exit-ack"),
        relaunch,
        quiet,
    })?;
    Ok(0)
}

fn verify(args: &[String]) -> Result<i32> {
    let root = required_path(args, "--root")?;
    let warnings = update::verify_install(&root)?;
    for warning in &warnings {
        println!("{}", text("cli.warning", &[warning]));
    }
    if warnings.is_empty() {
        println!("{}", text("cli.verify", &[]));
    }
    Ok(0)
}

fn status(args: &[String]) -> Result<i32> {
    let root = required_path(args, "--root")?;
    match update::read_status_file(&root)? {
        Some(status) => {
            let json = serde_json::to_string_pretty(&status)
                .map_err(|error| Failure::internal(format!("serialize status: {error}")))?;
            println!("{json}");
        }
        None => println!("{{\"state\":\"unknown\"}}"),
    }
    Ok(0)
}

/// The initial helper copies itself outside the installation and starts the
/// real worker, so the swap cannot delete the executable that is running.
fn detach_worker(command: &str, args: &[String], root: &Path) -> Result<i32> {
    let mut forwarded: Vec<OsString> = Vec::with_capacity(args.len() + 1);
    forwarded.push(OsString::from(command));
    for arg in args {
        if arg == "--detach" {
            continue;
        }
        forwarded.push(OsString::from(arg));
    }
    if let Err(error) = crate::swap::spawn_detached_worker(&forwarded) {
        // mpv detaches as well, so the status file is the only way to
        // signal a launch failure to a pending install or rollback.
        if let (Some(id), Ok(layout)) = (optional_value(args, "--request-id"), Layout::new(root)) {
            let logger = Logger::new(layout.log_path(), has_flag(args, "--quiet"));
            Reporter::new(&layout.root, None, logger)
                .with_request_id(Some(id))
                .report("failed", error.message_id, &[], Some(error.detail.clone()));
        }
        return Err(error);
    }
    Ok(0)
}

fn has_flag(args: &[String], name: &str) -> bool {
    args.iter().any(|arg| arg == name)
}

fn required_value(args: &[String], name: &str) -> Result<String> {
    optional_value(args, name).ok_or_else(|| Failure::usage(text("cli.missing", &[name])))
}

fn optional_value(args: &[String], name: &str) -> Option<String> {
    args.windows(2)
        .find(|pair| pair[0] == name)
        .map(|pair| pair[1].clone())
}

fn required_path(args: &[String], name: &str) -> Result<PathBuf> {
    let value = required_value(args, name)?;
    let path = PathBuf::from(&value);
    if !path.is_absolute() {
        return Err(Failure::usage(text(
            "cli.path",
            &[name, &format!("{value:?}")],
        )));
    }
    Ok(path)
}

fn optional_path(args: &[String], name: &str) -> Option<PathBuf> {
    optional_value(args, name).map(PathBuf::from)
}

fn optional_u32(args: &[String], name: &str) -> Result<Option<u32>> {
    match optional_value(args, name) {
        None => Ok(None),
        Some(value) => value
            .parse::<u32>()
            .map(Some)
            .map_err(|_| Failure::usage(text("cli.integer", &[name, &format!("{value:?}")]))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_is_available() {
        assert_eq!(run(vec![OsString::from("--version")]).unwrap(), 0);
    }

    #[test]
    fn relative_root_is_rejected() {
        let error = run(vec![
            OsString::from("verify"),
            OsString::from("--root"),
            OsString::from("relative/path"),
        ])
        .unwrap_err();
        assert_eq!(error.kind, crate::util::ErrorKind::Usage);
    }

    #[test]
    fn unknown_command_is_usage_error() {
        assert!(run(vec![OsString::from("nope")]).is_err());
    }
}
