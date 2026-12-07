//! The window's name and icon in docks, which look both up in a .desktop file named like its app ID; this
//! hidden one exists only while the window is open.

use std::fs;
use std::path::{Path, PathBuf};

/// The Wayland app ID and X11 WM_CLASS of the window, and the .desktop file's name.
pub const APP_ID: &str = "psychopy-linux-installer";
const ICON: &[u8] = include_bytes!("../ui/images/psychopy.png");
const ICON_SIZE: &str = "192x192";

/// Removes the files it wrote when dropped, at the end of `session::run`.
pub struct Entry {
    files: Vec<PathBuf>,
}

impl Drop for Entry {
    fn drop(&mut self) {
        for file in &self.files {
            let _ = fs::remove_file(file);
        }
    }
}

/// Writes the .desktop file and its icon; None where it can't.
pub fn register() -> Option<Entry> {
    let data = data_home()?;
    let exe = std::env::current_exe().ok()?;
    let icon = data
        .join("icons/hicolor")
        .join(ICON_SIZE)
        .join("apps")
        .join(format!("{APP_ID}.png"));
    let entry_path = data.join("applications").join(format!("{APP_ID}.desktop"));
    let mut entry = Entry { files: Vec::new() };
    if write(&icon, ICON) {
        entry.files.push(icon.clone());
    }
    if !write(&entry_path, desktop_entry(&exe, &icon).as_bytes()) {
        return None;
    }
    entry.files.push(entry_path);
    Some(entry)
}

fn data_home() -> Option<PathBuf> {
    match std::env::var_os("XDG_DATA_HOME") {
        Some(dir) if Path::new(&dir).is_absolute() => Some(PathBuf::from(dir)),
        _ => std::env::var_os("HOME")
            .filter(|home| !home.is_empty())
            .map(|home| Path::new(&home).join(".local/share")),
    }
}

fn write(path: &Path, bytes: &[u8]) -> bool {
    path.parent()
        .is_some_and(|dir| fs::create_dir_all(dir).is_ok())
        && fs::write(path, bytes).is_ok()
}

/// GLib ignores entries whose Exec doesn't exist; SingleMainWindow hides "New Window".
fn desktop_entry(exe: &Path, icon: &Path) -> String {
    format!(
        "[Desktop Entry]\n\
         Type=Application\n\
         Name=PsychoPy Linux Installer\n\
         Comment=Installs PsychoPy\n\
         Exec={}\n\
         Icon={}\n\
         StartupWMClass={APP_ID}\n\
         SingleMainWindow=true\n\
         NoDisplay=true\n\
         Terminal=false\n",
        exec_quote(&exe.to_string_lossy()),
        icon.display()
    )
}

/// Quotes a path for the Exec key, as the Desktop Entry Specification asks.
fn exec_quote(path: &str) -> String {
    if path
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || "/._-+".contains(c))
    {
        return path.to_string();
    }
    let mut quoted = String::from("\"");
    for c in path.chars() {
        if matches!(c, '"' | '`' | '$' | '\\') {
            quoted.push('\\');
        }
        quoted.push(c);
    }
    quoted.push('"');
    // Desktop files unescape backslashes once more before the Exec key is parsed.
    quoted.replace('\\', "\\\\").replace('%', "%%")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exec_paths_are_quoted() {
        assert_eq!(exec_quote("/tmp/x/gui"), "/tmp/x/gui");
        assert_eq!(exec_quote("/tmp/a b/gui"), "\"/tmp/a b/gui\"");
        assert_eq!(exec_quote("/tmp/$x/gui"), "\"/tmp/\\\\$x/gui\"");
    }

    #[test]
    fn entries_name_the_window() {
        let text = desktop_entry(Path::new("/tmp/gui"), Path::new("/h/icon.png"));
        assert!(text.contains("StartupWMClass=psychopy-linux-installer\n"));
        assert!(text.contains("Exec=/tmp/gui\n"));
        assert!(text.contains("NoDisplay=true\n"));
    }

    #[test]
    fn the_files_go_again() {
        let dir = std::env::temp_dir().join(format!("psychopy_gui_desktop_{}", std::process::id()));
        // SAFETY: tests that read XDG_DATA_HOME run only here.
        unsafe { std::env::set_var("XDG_DATA_HOME", &dir) };
        let entry = register().unwrap();
        let file = dir.join("applications/psychopy-linux-installer.desktop");
        assert!(file.exists());
        assert!(
            dir.join("icons/hicolor/192x192/apps/psychopy-linux-installer.png")
                .exists()
        );
        drop(entry);
        assert!(!file.exists());
        let _ = fs::remove_dir_all(&dir);
    }
}
