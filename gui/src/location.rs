//! What the installation folder looks like before anything is installed: free space, whether this user
//! can write there (or the installer needs sudo), and which installations it already holds.

use std::ffi::CString;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Location {
    /// The folder the facts are about.
    pub base: String,
    /// The nearest folder of `base` that exists; the installer creates the rest.
    pub existing: String,
    /// Free space for this user there; None when it can't be read.
    pub free_bytes: Option<u64>,
    /// Whether this user can create the installation there without sudo.
    pub writable: bool,
    /// Installations made by this installer that are already in `base`.
    pub installs: Vec<String>,
}

/// The nearest folder of `path` that exists.
fn existing_ancestor(path: &Path) -> PathBuf {
    let mut candidate = path.to_path_buf();
    while !candidate.is_dir() {
        if !candidate.pop() {
            return PathBuf::from("/");
        }
    }
    candidate
}

fn c_path(path: &Path) -> Option<CString> {
    CString::new(path.as_os_str().as_bytes()).ok()
}

fn free_bytes(path: &Path) -> Option<u64> {
    let path = c_path(path)?;
    let mut stat: libc::statvfs = unsafe { std::mem::zeroed() };
    // SAFETY: a valid NUL-terminated path and a zeroed struct for statvfs to fill.
    if unsafe { libc::statvfs(path.as_ptr(), &mut stat) } != 0 {
        return None;
    }
    Some((stat.f_bavail as u64).saturating_mul(stat.f_frsize as u64))
}

fn writable(path: &Path) -> bool {
    let Some(path) = c_path(path) else {
        return false;
    };
    // SAFETY: a valid NUL-terminated path.
    unsafe { libc::access(path.as_ptr(), libc::W_OK | libc::X_OK) == 0 }
}

/// Folders holding a start_psychopy, the launcher every installation of this installer has.
fn installations(base: &Path) -> Vec<String> {
    let Ok(entries) = std::fs::read_dir(base) else {
        return Vec::new();
    };
    let mut found: Vec<String> = entries
        .flatten()
        .filter(|e| e.path().join("start_psychopy").is_file())
        .map(|e| e.file_name().to_string_lossy().to_string())
        .collect();
    found.sort();
    found
}

pub fn inspect(base: &str) -> Location {
    let path = Path::new(base);
    let existing = existing_ancestor(path);
    Location {
        base: base.to_string(),
        existing: existing.to_string_lossy().to_string(),
        free_bytes: free_bytes(&existing),
        writable: writable(&existing),
        installs: if path.is_dir() {
            installations(path)
        } else {
            Vec::new()
        },
    }
}

pub fn is_root() -> bool {
    // SAFETY: geteuid has no preconditions.
    unsafe { libc::geteuid() == 0 }
}

/// 1.5 GB, 820 MB: one decimal from GB on, as file managers show it.
pub fn human_size(bytes: u64) -> String {
    const MB: f64 = 1_000_000.0;
    const GB: f64 = 1_000_000_000.0;
    let b = bytes as f64;
    if b >= GB {
        format!("{:.1} GB", b / GB)
    } else {
        format!("{:.0} MB", b / MB)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_nearest_existing_folder() {
        let dir = std::env::temp_dir();
        let missing = dir.join("psychopy_gui_test_missing/a/b");
        assert_eq!(existing_ancestor(&missing), dir);
        let info = inspect(&missing.to_string_lossy());
        assert_eq!(info.existing, dir.to_string_lossy());
        assert!(info.free_bytes.is_some());
        assert!(info.installs.is_empty());
    }

    #[test]
    fn lists_installations_with_a_launcher() {
        let base = std::env::temp_dir().join(format!("psychopy_gui_test_{}", std::process::id()));
        std::fs::create_dir_all(base.join("PsychoPy-2025.1.1-Python3.10")).unwrap();
        std::fs::write(base.join("PsychoPy-2025.1.1-Python3.10/start_psychopy"), "").unwrap();
        std::fs::create_dir_all(base.join(".uv")).unwrap();
        let info = inspect(&base.to_string_lossy());
        assert_eq!(info.installs, ["PsychoPy-2025.1.1-Python3.10"]);
        assert!(info.writable);
        std::fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn sizes_read_like_a_file_manager() {
        assert_eq!(human_size(1_500_000_000), "1.5 GB");
        assert_eq!(human_size(820_000_000), "820 MB");
    }
}
