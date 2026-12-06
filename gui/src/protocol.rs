//! What the installer and the GUI exchange: NUL-separated KEY=VALUE pairs in, NUL-separated CLI arguments out.
//! NUL can't occur in arguments, so values need no escaping in either direction.

use std::collections::HashMap;
use std::io::{self, Read};

/// Bumped whenever the input keys, the output or the session's requests change meaning; the installer refuses
/// a binary with another one. 2: the session mode.
pub const PROTOCOL: u32 = 2;

/// The installer's view of things: defaults, users and paths.
#[derive(Debug, Clone, Default)]
pub struct Context {
    pub script_version: String,
    pub defaults: HashMap<String, String>,
    pub users: Vec<String>,
    pub current_user: String,
    pub home: String,
    pub installer: String,
    pub wx_legacy_version: String,
    pub python_max_tested_minor: u64,
    pub wx_extras_url: String,
    /// The machine, as wheels name it: x86_64 or aarch64.
    pub arch: String,
    /// This system as detect_os_version names it: os_version (ubuntu-24) keys the local wheel cache,
    /// os_name (ubuntu-24.04) is for messages, extras_folder is its extras.wxpython.org folder.
    pub os_version: String,
    pub os_name: String,
    pub extras_folder: String,
    /// This release's wxPython wheel pages for this system and the systems it is based on.
    pub wheel_pages: Vec<String>,
    /// Screenshot states for CI: 'advanced' (expanded), 'dark' (dark theme), 'tall' (the whole page).
    pub preview: Vec<String>,
}

impl Context {
    pub fn default_of(&self, key: &str) -> &str {
        self.defaults.get(key).map(String::as_str).unwrap_or("")
    }

    pub fn parse(input: &[u8]) -> Context {
        let mut ctx = Context {
            python_max_tested_minor: 11,
            arch: std::env::consts::ARCH.to_string(),
            ..Context::default()
        };
        for entry in input.split(|&b| b == 0) {
            let entry = String::from_utf8_lossy(entry);
            let Some((key, value)) = entry.split_once('=') else {
                continue;
            };
            let value = value.to_string();
            if let Some(name) = key.strip_prefix("default.") {
                ctx.defaults.insert(name.to_string(), value);
                continue;
            }
            match key {
                "version" => ctx.script_version = value,
                "user" if !value.is_empty() => ctx.users.push(value),
                "current_user" => ctx.current_user = value,
                "home" => ctx.home = value,
                "installer" => ctx.installer = value,
                "wx_legacy_version" => ctx.wx_legacy_version = value,
                "python_max_tested_minor" => {
                    ctx.python_max_tested_minor =
                        value.parse().unwrap_or(ctx.python_max_tested_minor)
                }
                "wx_extras_url" => ctx.wx_extras_url = value.trim_end_matches('/').to_string(),
                "arch" => ctx.arch = value,
                "os_version" if value != "unknown" => ctx.os_version = value,
                "os_name" if value != "unknown" => ctx.os_name = value,
                "extras_folder" if value != "unknown" => ctx.extras_folder = value,
                "wheel_page" if !value.is_empty() => ctx.wheel_pages.push(value),
                "preview" => ctx.preview = value.split(',').map(|v| v.trim().to_string()).collect(),
                _ => {}
            }
        }
        // The default user is selectable even when /etc/passwd lists it oddly (or not at all).
        let default_user = ctx.default_of("TARGET_USERS").to_string();
        if !default_user.is_empty() && !ctx.users.contains(&default_user) {
            ctx.users.insert(0, default_user);
        }
        ctx
    }
}

/// The installer's input, read whole before any window opens.
pub fn read_stdin() -> io::Result<Vec<u8>> {
    let mut input = Vec::new();
    io::stdin().read_to_end(&mut input)?;
    Ok(input)
}

/// Turns the `\n`, `\t` and `\\` the installer writes in its messages (meant for `echo -e`) into real characters.
pub fn unescape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some('n') => out.push('\n'),
            Some('t') => out.push('\t'),
            Some('\\') => out.push('\\'),
            Some(other) => {
                out.push('\\');
                out.push(other);
            }
            None => out.push('\\'),
        }
    }
    out
}

/// Quotes an argument for display so it can be pasted into a shell, like bash's printf %q would need.
pub fn shell_quote(arg: &str) -> String {
    let safe = |c: char| c.is_ascii_alphanumeric() || "_-./:=,@%+".contains(c);
    if !arg.is_empty() && arg.chars().all(safe) {
        return arg.to_string();
    }
    format!("'{}'", arg.replace('\'', r"'\''"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_installer_input() {
        let input = b"version=3.5.0\0default.INSTALL_DIR=/opt/psychopy\0default.TARGET_USERS=bob\0user=alice\0user=bob\0home=/home/bob\0weird\0python_max_tested_minor=12\0wx_extras_url=https://x/y/\0";
        let ctx = Context::parse(input);
        assert_eq!(ctx.script_version, "3.5.0");
        assert_eq!(ctx.default_of("INSTALL_DIR"), "/opt/psychopy");
        assert_eq!(ctx.users, ["alice", "bob"]);
        assert_eq!(ctx.home, "/home/bob");
        assert_eq!(ctx.python_max_tested_minor, 12);
        assert_eq!(ctx.wx_extras_url, "https://x/y");
    }

    #[test]
    fn parses_system_keys() {
        let ctx = Context::parse(
            b"arch=aarch64\0os_version=ubuntu-24\0os_name=ubuntu-24.04\0extras_folder=ubuntu-24.04\0wheel_page=https://a/ubuntu24/\0wheel_page=https://a/debian12/\0",
        );
        assert_eq!(ctx.arch, "aarch64");
        assert_eq!(ctx.os_name, "ubuntu-24.04");
        assert_eq!(ctx.wheel_pages.len(), 2);
        let unknown = Context::parse(b"os_version=unknown\0");
        assert!(unknown.os_version.is_empty());
        assert_eq!(unknown.arch, std::env::consts::ARCH);
    }

    #[test]
    fn default_user_is_always_listed() {
        let ctx = Context::parse(b"default.TARGET_USERS=root\0user=alice\0");
        assert_eq!(ctx.users, ["root", "alice"]);
    }

    #[test]
    fn values_keep_equals_signs() {
        let ctx = Context::parse(b"default.ADDITIONAL_PACKAGES=a==1,b\0");
        assert_eq!(ctx.default_of("ADDITIONAL_PACKAGES"), "a==1,b");
    }

    #[test]
    fn unescapes_like_echo_e() {
        assert_eq!(unescape(r"a\nb\tc\\d\q"), "a\nb\tc\\d\\q");
        assert_eq!(unescape("trailing\\"), "trailing\\");
    }

    #[test]
    fn quotes_for_the_shell() {
        assert_eq!(
            shell_quote("--python-version=3.10"),
            "--python-version=3.10"
        );
        assert_eq!(shell_quote("--target-users=*"), "'--target-users=*'");
        assert_eq!(shell_quote("--venv-name=it's"), r"'--venv-name=it'\''s'");
        assert_eq!(shell_quote(""), "''");
    }
}
