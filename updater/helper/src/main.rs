use std::process::ExitCode;

use playkit_updater::i18n::{init, text};
use playkit_updater::util::ErrorKind;

fn main() -> ExitCode {
    let args: Vec<std::ffi::OsString> = std::env::args_os().skip(1).collect();
    init(
        args.windows(2)
            .find(|p| p[0] == "--root")
            .map(|p| std::path::Path::new(&p[1])),
    );
    match playkit_updater::cli::run(args) {
        Ok(code) => ExitCode::from(code as u8),
        Err(error) => {
            eprintln!("{}", text("cli.fail", &[&error.user]));
            eprintln!("{}", text("cli.detail", &[&error.detail]));
            let code = match error.kind {
                ErrorKind::Blocked => 2,
                ErrorKind::Failed => 1,
                ErrorKind::Usage => 64,
                ErrorKind::Internal => 70,
            };
            ExitCode::from(code)
        }
    }
}
