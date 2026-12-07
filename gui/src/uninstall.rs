//! The form's Uninstall view: installations made by this installer in a folder, and the arguments that have the
//! installer remove the ticked ones, each with its own `start_psychopy --uninstall --non-interactive=y|n`.

use std::fs;
use std::path::Path;

/// An installation folder with a `start_psychopy` in it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Installation {
    pub name: String,
    pub path: String,
    /// What the list shows below the name.
    pub detail: String,
    /// Its `start_psychopy` can uninstall without asking (`--uninstall` and `--non-interactive`), as the installer
    /// checks before it runs it.
    pub removable: bool,
}

/// What a manifest line `key=value` says, for the first `key`.
fn manifest_value<'a>(manifest: &'a str, key: &str) -> Option<&'a str> {
    manifest
        .lines()
        .find_map(|line| line.strip_prefix(key)?.strip_prefix('='))
}

fn describe(dir: &Path) -> Installation {
    let start = dir.join("start_psychopy");
    let script = fs::read_to_string(&start).unwrap_or_default();
    let executable = {
        use std::os::unix::fs::PermissionsExt;
        fs::metadata(&start).is_ok_and(|m| m.permissions().mode() & 0o111 != 0)
    };
    let removable =
        executable && script.contains("--uninstall") && script.contains("--non-interactive");
    let manifest = fs::read_to_string(dir.join(".install_manifest")).unwrap_or_default();
    let app = match manifest_value(&manifest, "launcher") {
        Some("studio") => "PsychoPy Studio",
        _ => "PsychoPy",
    };
    let mut detail = match manifest_value(&manifest, "installer_version") {
        Some(version) => format!("{app}, installed with installer {version}"),
        None => format!("{app}, installed with an older installer"),
    };
    if !removable {
        detail =
            format!("{detail}. Its uninstaller can't run from here; remove the folder by hand.");
    }
    Installation {
        name: dir
            .file_name()
            .map_or_default(|n| n.to_string_lossy().to_string()),
        path: dir.to_string_lossy().to_string(),
        detail,
        removable,
    }
}

/// The installations in `base`, by name.
pub fn find(base: &str) -> Vec<Installation> {
    let Ok(entries) = fs::read_dir(base) else {
        return Vec::new();
    };
    let mut found: Vec<Installation> = entries
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.is_dir() && p.join("start_psychopy").is_file())
        .map(|p| describe(&p))
        .collect();
    found.sort_by(|a, b| a.name.cmp(&b.name));
    found
}

/// The installer's arguments for removing `paths`; `everything` also removes what they set up.
pub fn args(paths: &[&str], everything: bool) -> Vec<String> {
    let mut args: Vec<String> = paths.iter().map(|p| format!("--uninstall={p}")).collect();
    if everything {
        args.push("--uninstall-all".to_string());
    }
    args
}

/// The command the installer runs for one installation, for the form's command line; removing what it set up
/// (group, limits file, packages) takes sudo.
pub fn command(path: &str, everything: bool) -> Vec<String> {
    let mut command = Vec::new();
    if everything {
        command.push("sudo".to_string());
    }
    command.extend([
        format!("{}/start_psychopy", path.trim_end_matches('/')),
        "--uninstall".to_string(),
        format!("--non-interactive={}", if everything { "y" } else { "n" }),
    ]);
    command
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn installation(base: &Path, name: &str, script: &str, manifest: Option<&str>, mode: u32) {
        let dir = base.join(name);
        fs::create_dir_all(&dir).unwrap();
        let start = dir.join("start_psychopy");
        fs::write(&start, script).unwrap();
        fs::set_permissions(&start, fs::Permissions::from_mode(mode)).unwrap();
        if let Some(manifest) = manifest {
            fs::write(dir.join(".install_manifest"), manifest).unwrap();
        }
    }

    #[test]
    fn lists_installations_and_whether_they_can_be_removed() {
        let base = std::env::temp_dir().join(format!("uninstall-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        let uninstaller = "case x in --uninstall) ;; esac; NON=--non-interactive";
        installation(
            &base,
            "PsychoPy-2025.1.1-Python3.10",
            uninstaller,
            Some("# comment\ninstaller_version=3.5.1\nlauncher=psychopy\n"),
            0o755,
        );
        installation(
            &base,
            "Studio",
            uninstaller,
            Some("installer_version=3.5.1\nlauncher=studio\n"),
            0o755,
        );
        installation(&base, "old", uninstaller, None, 0o755);
        installation(&base, "plain", "exec psychopy", None, 0o755);
        installation(&base, "not-executable", uninstaller, None, 0o644);
        fs::create_dir_all(base.join("other")).unwrap();

        let found = find(&base.to_string_lossy());
        let names: Vec<&str> = found.iter().map(|i| i.name.as_str()).collect();
        assert_eq!(
            names,
            [
                "PsychoPy-2025.1.1-Python3.10",
                "Studio",
                "not-executable",
                "old",
                "plain"
            ]
        );
        assert_eq!(found[0].detail, "PsychoPy, installed with installer 3.5.1");
        assert!(found[0].removable);
        assert_eq!(
            found[1].detail,
            "PsychoPy Studio, installed with installer 3.5.1"
        );
        assert!(!found[2].removable);
        assert_eq!(
            found[3].detail,
            "PsychoPy, installed with an older installer"
        );
        assert!(found[3].removable);
        assert!(!found[4].removable);
        assert!(found[4].detail.ends_with("remove the folder by hand."));
        assert_eq!(
            found[0].path,
            base.join("PsychoPy-2025.1.1-Python3.10").to_string_lossy()
        );
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn arguments_and_command() {
        assert_eq!(args(&["/opt/p/A"], false), ["--uninstall=/opt/p/A"]);
        assert_eq!(
            args(&["/opt/p/A", "/opt/p/B"], true),
            [
                "--uninstall=/opt/p/A",
                "--uninstall=/opt/p/B",
                "--uninstall-all"
            ]
        );
        assert_eq!(
            command("/opt/p/A/", true),
            [
                "sudo",
                "/opt/p/A/start_psychopy",
                "--uninstall",
                "--non-interactive=y"
            ]
        );
        assert_eq!(
            command("/opt/p/A", false),
            [
                "/opt/p/A/start_psychopy",
                "--uninstall",
                "--non-interactive=n"
            ]
        );
    }
}
