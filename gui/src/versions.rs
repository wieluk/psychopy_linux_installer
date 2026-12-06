//! Version handling that mirrors the installer's bash helpers, so the GUI rejects what the installer would.

use std::cmp::Ordering;

/// The numeric release part of a version: "2026.2.0rc1" -> [2026, 2, 0]. None when it doesn't start with one.
pub fn release(version: &str) -> Option<Vec<u64>> {
    let end = version
        .find(|c: char| !c.is_ascii_digit() && c != '.')
        .unwrap_or(version.len());
    let numeric = version[..end].trim_end_matches('.');
    if numeric.is_empty() {
        return None;
    }
    numeric.split('.').map(|part| part.parse().ok()).collect()
}

fn compare_release(a: &[u64], b: &[u64]) -> Ordering {
    for i in 0..a.len().max(b.len()) {
        let ordering = a.get(i).unwrap_or(&0).cmp(b.get(i).unwrap_or(&0));
        if ordering != Ordering::Equal {
            return ordering;
        }
    }
    Ordering::Equal
}

/// Like the installer's is_version_greater: release numbers only, and false for 'latest' or 'git'.
/// Unlike `sort -V`, 3.10 and 3.10.0 are equal, which is all the checks need.
pub fn is_greater(a: &str, b: &str) -> bool {
    match (release(a), release(b)) {
        (Some(a), Some(b)) => compare_release(&a, &b) == Ordering::Greater,
        _ => false,
    }
}

/// Pre-releases sort below their final release, post-releases above it.
fn suffix_rank(version: &str) -> (i32, String) {
    let end = version
        .find(|c: char| !c.is_ascii_digit() && c != '.')
        .unwrap_or(version.len());
    let suffix = version[end..]
        .trim_start_matches(['.', '-', '_'])
        .to_ascii_lowercase();
    let rank = if suffix.is_empty() {
        3
    } else if suffix.starts_with("post") {
        4
    } else if suffix.starts_with("rc") || suffix.starts_with('c') {
        2
    } else if suffix.starts_with('b') {
        1
    } else if suffix.starts_with('a') {
        0
    } else {
        -1
    };
    (rank, suffix)
}

/// Newest first, the order the dropdowns show.
pub fn sort_desc(versions: &mut [String]) {
    versions.sort_by(|a, b| {
        let by_release = match (release(a), release(b)) {
            (Some(ra), Some(rb)) => compare_release(&rb, &ra),
            (Some(_), None) => Ordering::Less,
            (None, Some(_)) => Ordering::Greater,
            (None, None) => Ordering::Equal,
        };
        by_release
            .then_with(|| suffix_rank(b).cmp(&suffix_rank(a)))
            .then_with(|| b.cmp(a))
    });
}

/// Python 3.8 and 3.9 get the legacy wxPython, as in is_legacy_python.
pub fn is_legacy_python(python: &str) -> bool {
    matches!(
        release(python).as_deref(),
        Some([3, 8, ..]) | Some([3, 9, ..])
    )
}

/// The CPython wheel tag of a Python version, e.g. 3.10.4 -> cp310.
pub fn python_abi(python: &str) -> String {
    let mut parts = python.split('.');
    format!(
        "cp{}{}",
        parts.next().unwrap_or(""),
        parts.next().unwrap_or("")
    )
}

/// The minor version of a valid --python-version (3.x or 3.x.y), else None.
pub fn python_minor(python: &str) -> Option<u64> {
    let parts: Vec<&str> = python.split('.').collect();
    if !(2..=3).contains(&parts.len()) || parts[0] != "3" {
        return None;
    }
    if parts
        .iter()
        .any(|p| p.is_empty() || !p.chars().all(|c| c.is_ascii_digit()))
    {
        return None;
    }
    parts[1].parse().ok()
}

/// Why a package's requires_python rules out a Python version, as check_pypi_python_compatibility decides it.
pub fn python_incompatibility(requires_python: &str, python: &str) -> Option<&'static str> {
    // The installer only looks at the upper bound when the lower one passed or is missing.
    if let Some(min) = first_bound(requires_python, ">=")
        && is_greater(&min, python)
    {
        return Some("too old");
    }
    if let Some((inclusive, max)) = upper_bound(requires_python) {
        let too_new = if inclusive {
            is_greater(python, &max)
        } else {
            !is_greater(&max, python)
        };
        if too_new {
            return Some("too new");
        }
    }
    None
}

/// The X.Y after the first `op`, allowing blanks between.
fn first_bound(spec: &str, op: &str) -> Option<String> {
    let start = spec.find(op)? + op.len();
    major_minor(spec[start..].trim_start())
}

/// The first `<` or `<=` bound; `inclusive` is true for `<=`.
fn upper_bound(spec: &str) -> Option<(bool, String)> {
    let start = spec.find('<')?;
    let rest = &spec[start + 1..];
    let (inclusive, rest) = match rest.strip_prefix('=') {
        Some(rest) => (true, rest),
        None => (false, rest),
    };
    Some((inclusive, major_minor(rest.trim_start())?))
}

/// "3.10.2,<4" -> "3.10"; needs at least major.minor like the installer's regex.
fn major_minor(text: &str) -> Option<String> {
    let mut chars = text.char_indices().peekable();
    let mut end = 0;
    let mut dots = 0;
    let mut digits_after_dot = false;
    while let Some(&(i, c)) = chars.peek() {
        if c.is_ascii_digit() {
            if dots == 1 {
                digits_after_dot = true;
            }
            end = i + 1;
        } else if c == '.' && dots == 0 && end > 0 {
            dots = 1;
        } else {
            break;
        }
        chars.next();
    }
    (dots == 1 && digits_after_dot).then(|| text[..end].to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn greater_compares_release_numbers_only() {
        assert!(is_greater("2026.2.0", "2026.1.99"));
        assert!(is_greater("2026.2.0rc1", "2026.1.99"));
        assert!(!is_greater("2026.1.0", "2026.1.0"));
        assert!(!is_greater("latest", "2024.1.0"));
        assert!(!is_greater("git", "1"));
        assert!(is_greater("3.10", "3.9"));
        assert!(!is_greater("3.10", "3.10.0"));
    }

    #[test]
    fn sorts_newest_first_with_prereleases_below_finals() {
        let mut v: Vec<String> = [
            "2024.1.4",
            "2026.1.0rc1",
            "2026.1.0",
            "2023.2.3",
            "2026.1.0.post1",
            "4.2.10",
            "4.2.9",
        ]
        .iter()
        .map(|s| s.to_string())
        .collect();
        sort_desc(&mut v);
        assert_eq!(
            v,
            [
                "2026.1.0.post1",
                "2026.1.0",
                "2026.1.0rc1",
                "2024.1.4",
                "2023.2.3",
                "4.2.10",
                "4.2.9"
            ]
        );
    }

    #[test]
    fn legacy_python_and_abi() {
        assert!(is_legacy_python("3.8"));
        assert!(is_legacy_python("3.9.18"));
        assert!(!is_legacy_python("3.10"));
        assert_eq!(python_abi("3.10.4"), "cp310");
        assert_eq!(python_minor("3.11"), Some(11));
        assert_eq!(python_minor("3.11.2"), Some(11));
        assert_eq!(python_minor("3"), None);
        assert_eq!(python_minor("3.x"), None);
        assert_eq!(python_minor("2.7"), None);
    }

    #[test]
    fn requires_python_matches_the_installer() {
        assert_eq!(python_incompatibility(">=3.9", "3.8"), Some("too old"));
        assert_eq!(python_incompatibility(">=3.9", "3.10"), None);
        assert_eq!(python_incompatibility(">=3.9, <3.12", "3.11"), None);
        assert_eq!(
            python_incompatibility(">=3.9, <3.11", "3.11"),
            Some("too new")
        );
        assert_eq!(python_incompatibility("<=3.10", "3.10"), None);
        assert_eq!(python_incompatibility("<=3.10", "3.11"), Some("too new"));
        assert_eq!(python_incompatibility("", "3.10"), None);
        assert_eq!(python_incompatibility(">=3.8.0", "3.10.4"), None);
    }
}
