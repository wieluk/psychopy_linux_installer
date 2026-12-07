//! Started without arguments, e.g. by a double-click, the binary runs the installer script built into it with
//! `--gui`, and the script opens this binary's window. Binary and script come from the same commit, so they always
//! speak the same protocol; the script's temporary copy is removed when it ends.

use std::env;
use std::ffi::{CString, OsStr};
use std::fs;
use std::io::Write;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

/// The installer script of this build.
pub const INSTALLER: &str = include_str!("../../psychopy_linux_installer");
/// Tells the script it runs from here: no file of its own to name or update, and the window binary is this one.
const EMBEDDED_ENV: &str = "PSYCHOPY_INSTALLER_EMBEDDED";
/// The script's override for its window binary, checked with `--version` before it is used.
const GUI_ENV: &str = "PSYCHOPY_INSTALLER_GUI";

/// `SCRIPT_VERSION` of the built-in script.
pub fn installer_version() -> Option<&'static str> {
    INSTALLER.lines().find_map(|line| {
        line.strip_prefix("SCRIPT_VERSION=\"")?
            .strip_suffix('"')
            .filter(|v| !v.is_empty())
    })
}

/// A private folder that is removed with everything in it when dropped.
struct TempDir(PathBuf);

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// A new folder only this user can enter (mkdtemp), in the first of `bases` where one can be made.
fn private_dir(bases: &[PathBuf]) -> Option<TempDir> {
    bases.iter().find_map(|base| {
        let template = CString::new(
            base.join("psychopy_linux_installer_launcher.XXXXXX")
                .into_os_string()
                .into_vec(),
        )
        .ok()?;
        let mut bytes = template.into_bytes_with_nul();
        // SAFETY: a writable, NUL-terminated template ending in XXXXXX, as mkdtemp requires.
        let made = unsafe { libc::mkdtemp(bytes.as_mut_ptr().cast()) };
        if made.is_null() {
            return None;
        }
        bytes.pop();
        Some(TempDir(PathBuf::from(OsStr::from_bytes(&bytes))))
    })
}

/// Where the script's copy goes: the user's runtime folder, else the temporary one; bash reads it, so noexec is fine.
fn bases() -> Vec<PathBuf> {
    let mut bases: Vec<PathBuf> = env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute() && p.is_dir())
        .into_iter()
        .collect();
    bases.push(env::temp_dir());
    bases
}

fn write_script(dir: &Path) -> std::io::Result<PathBuf> {
    let path = dir.join("psychopy_linux_installer");
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o700)
        .open(&path)?
        .write_all(INSTALLER.as_bytes())?;
    Ok(path)
}

fn installer_command(script: &Path, exe: &Path) -> Command {
    let mut command = Command::new("bash");
    command
        .arg(script)
        .arg("--gui")
        .env(GUI_ENV, exe)
        .env(EMBEDDED_ENV, "1");
    command
}

extern "C" fn ignore_signal(_: libc::c_int) {}

pub fn run() -> ExitCode {
    let exe = match env::current_exe() {
        Ok(exe) => exe,
        Err(e) => {
            eprintln!("psychopy_linux_installer_gui: cannot find this program's own file: {e}");
            return ExitCode::FAILURE;
        }
    };
    let Some(dir) = private_dir(&bases()) else {
        eprintln!(
            "psychopy_linux_installer_gui: cannot create a temporary folder for the installer"
        );
        return ExitCode::FAILURE;
    };
    let script = match write_script(&dir.0) {
        Ok(script) => script,
        Err(e) => {
            eprintln!("psychopy_linux_installer_gui: cannot write the installer: {e}");
            return ExitCode::FAILURE;
        }
    };
    // Ctrl-C in a terminal reaches the installer too, which then cleans up; this waits for it, so the copy goes as
    // well. A handler, not SIG_IGN, since the installer inherits ignored signals but not handlers.
    for signal in [libc::SIGINT, libc::SIGTERM, libc::SIGHUP] {
        // SAFETY: the handler does nothing, so it is async-signal-safe.
        unsafe {
            libc::signal(signal, ignore_signal as *const () as libc::sighandler_t);
        }
    }
    let status = installer_command(&script, &exe).status();
    drop(dir);
    match status {
        Ok(status) => ExitCode::from(
            status
                .code()
                .and_then(|c| u8::try_from(c).ok())
                .unwrap_or(1),
        ),
        Err(e) => {
            eprintln!("psychopy_linux_installer_gui: cannot run the installer with bash: {e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn carries_the_installer_and_its_version() {
        assert!(INSTALLER.starts_with("#!/bin/bash"));
        let version = installer_version().expect("SCRIPT_VERSION in the installer");
        assert!(version.split('.').all(|part| part.parse::<u32>().is_ok()));
    }

    #[test]
    fn the_copy_is_private_and_goes_with_its_folder() {
        let base = env::temp_dir();
        let dir = private_dir(&[PathBuf::from("/nonexistent/folder"), base.clone()]).unwrap();
        let folder = dir.0.clone();
        assert!(folder.starts_with(&base));
        let script = write_script(&folder).unwrap();
        assert_eq!(fs::read_to_string(&script).unwrap(), INSTALLER);
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            fs::metadata(&folder).unwrap().permissions().mode() & 0o777,
            0o700
        );
        drop(dir);
        assert!(!folder.exists());
    }
}
