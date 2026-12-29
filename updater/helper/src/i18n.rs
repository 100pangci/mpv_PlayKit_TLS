//! The detached worker must keep its messages when the install tree is swapped.
//! Share the player catalog at build time. Never execute strings from a package.

use std::collections::HashMap;
use std::io::Read;
use std::path::Path;
use std::sync::{LazyLock, OnceLock};

const EN: usize = 0;
const HANS: usize = 1;
const HANT: usize = 2;
const JA: usize = 3;

static LANGUAGE: OnceLock<usize> = OnceLock::new();
static CATALOG: LazyLock<HashMap<String, Vec<String>>> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../config/common/playkit/helper.json"))
        .unwrap_or_default()
});

fn normalize(tag: &str) -> Option<usize> {
    let input = tag.trim();
    if !input
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'@'))
    {
        return None;
    }
    let tag = input.split(['.', '@']).next()?.to_ascii_lowercase();
    let mut parts = tag.split(['-', '_']);
    if parts
        .clone()
        .any(|p| p.is_empty() || !p.bytes().all(|b| b.is_ascii_alphanumeric()))
    {
        return None;
    }
    match parts.next()? {
        "en" => Some(EN),
        "ja" => Some(JA),
        "zh" => {
            let mut region = HANS;
            for part in parts.take_while(|p| p.len() > 1) {
                match part {
                    "hans" => return Some(HANS),
                    "hant" => return Some(HANT),
                    "hk" | "mo" | "tw" => region = HANT,
                    _ => {}
                }
            }
            Some(region)
        }
        _ => None,
    }
}

#[cfg(windows)]
fn system() -> usize {
    use windows_sys::Win32::Globalization::{GetUserPreferredUILanguages, MUI_LANGUAGE_NAME};
    let mut count = 0;
    let mut size = 0;
    // SAFETY: size query uses a null buffer. The second call receives exactly
    // the requested capacity in UTF-16 code units, including both final NULs.
    let mut buffer;
    unsafe {
        if GetUserPreferredUILanguages(
            MUI_LANGUAGE_NAME,
            &mut count,
            std::ptr::null_mut(),
            &mut size,
        ) == 0
            || !(2..=65536).contains(&size)
        {
            return EN;
        }
        buffer = vec![0u16; size as usize];
        if GetUserPreferredUILanguages(
            MUI_LANGUAGE_NAME,
            &mut count,
            buffer.as_mut_ptr(),
            &mut size,
        ) == 0
            || size as usize > buffer.len()
        {
            return EN;
        }
    }
    buffer.truncate(size as usize);
    if !buffer.ends_with(&[0, 0]) {
        return EN;
    }
    buffer
        .split(|&c| c == 0)
        .take(count as usize)
        .take_while(|s| !s.is_empty())
        .find_map(|s| normalize(&String::from_utf16(s).ok()?))
        .unwrap_or(EN)
}

#[cfg(any(not(windows), test))]
fn messages(locale: &str, languages: &str) -> usize {
    let base = locale.trim().split(['.', '@']).next().unwrap_or("");
    if base.eq_ignore_ascii_case("c") || base.eq_ignore_ascii_case("posix") {
        return EN;
    }
    languages
        .split(':')
        .find_map(normalize)
        .or_else(|| normalize(locale))
        .unwrap_or(EN)
}

#[cfg(not(windows))]
fn system() -> usize {
    let var = |name| std::env::var(name).unwrap_or_default();
    let locale = std::env::var("PLAYKIT_LC_MESSAGES").unwrap_or_else(|_| {
        ["LC_ALL", "LC_MESSAGES", "LANG"]
            .into_iter()
            .map(var)
            .find(|v| !v.trim().is_empty())
            .unwrap_or_default()
    });
    messages(&locale, &var("LANGUAGE"))
}

fn saved(root: &Path) -> Option<usize> {
    let path = root.join("portable_config/user/data/language.txt");
    if !path.is_file() {
        return None;
    }
    let mut value = String::new();
    std::fs::File::open(path)
        .ok()?
        .take(129)
        .read_to_string(&mut value)
        .ok()?;
    if value.len() > 128 {
        return None;
    }
    normalize(&value)
}

pub fn init(root: Option<&Path>) {
    LANGUAGE.get_or_init(|| root.and_then(saved).unwrap_or_else(system));
}

pub fn text(id: &str, args: &[&str]) -> String {
    let index = LANGUAGE.get().copied().unwrap_or(EN);
    let Some(row) = CATALOG.get(id) else {
        return id.to_owned();
    };
    let Some(template) = row
        .get(index)
        .filter(|s| !s.is_empty())
        .or_else(|| row.first())
    else {
        return id.to_owned();
    };
    // Only %s and %% occur here. Never rescan substituted paths or details.
    let mut args = args.iter();
    let mut chars = template.chars().peekable();
    let mut result = String::new();
    while let Some(ch) = chars.next() {
        if ch == '%' && chars.next_if_eq(&'s').is_some() {
            result.push_str(args.next().copied().unwrap_or(""));
        } else {
            if ch == '%' {
                chars.next_if_eq(&'%');
            }
            result.push(ch);
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn selection_matches_player() {
        for (tag, expected) in [
            ("zh", HANS),
            ("zh-Hans-HK", HANS),
            ("zh_SG.UTF-8", HANS),
            ("zh-Hant-CN", HANT),
            ("ZH_MO@latin", HANT),
            ("en_GB.UTF-8", EN),
            ("ja-JP", JA),
        ] {
            assert_eq!(normalize(tag), Some(expected));
        }
        for tag in [
            "ja-../",
            "ja.UTF-8/other",
            "zh_HK@../ja",
            "en.utf 8",
            "ja@_日",
        ] {
            assert_eq!(normalize(tag), None);
        }
        assert_eq!(messages("zh_HK", "fr:ja:en"), JA);
        assert_eq!(messages("zh_HK", "fr"), HANT);
        for tag in ["C", "C.UTF-8", "POSIX"] {
            assert_eq!(messages(tag, "ja"), EN);
        }
    }

    #[test]
    fn substitutions_are_literal() {
        assert_eq!(
            text("status.progress", &["40", "4", "10"]),
            "Downloading update 40% (4 / 10)"
        );
        assert_eq!(
            text("umpv.read", &["%s.txt", "bad%"]),
            "Could not read configuration file %s.txt: bad%"
        );
    }
}
