//! Graphical front end of psychopy_linux_installer.
//!
//! The installer downloads this binary, runs it and deletes it again. It never installs anything itself:
//! `session` is the installer's window for a whole installation (the form, then the steps, the log, the
//! questions and the result), and `send` is how the installer talks to it (see session.rs).
//!
//! Exit codes: 0 done, 2 no window could be opened (or, for `send`, no window answered), 3 wrong usage;
//! `send` also exits 1 when the user cancelled.

mod dialog;
mod fetch;
mod form;
mod location;
mod model;
mod protocol;
mod session;
mod snapshot;
mod versions;

slint::include_modules!();

use std::env;
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, ExitCode, Stdio};

use protocol::{Context, PROTOCOL};

const EXIT_NO_UI: u8 = 2;
const EXIT_USAGE: u8 = 3;
/// Set by the installer when it has no terminal: sudo then runs this binary as its askpass helper (with the
/// prompt as the only argument), which prints the password last typed into the window at this socket.
const ASKPASS_ENV: &str = "PSYCHOPY_INSTALLER_GUI_ASKPASS";
/// Set on the re-run that skips Wayland, so it is tried only once.
const X11_RETRY_ENV: &str = "PSYCHOPY_INSTALLER_GUI_X11_RETRY";

const USAGE: &str = "\
Usage:
  psychopy_linux_installer_gui session --socket=PATH [--installer-pid=PID] < KEY=VALUE pairs, NUL-separated
  psychopy_linux_installer_gui session --smoke-test=FILE.png < KEY=VALUE pairs
  psychopy_linux_installer_gui send --socket=PATH -- REQUEST [ARG...]
  psychopy_linux_installer_gui --protocol | --version | --help

--smoke-test shows the window, saves a screenshot and exits; 'preview=...' in the input picks what it shows.
Meant to be run by psychopy_linux_installer, not by hand.";

struct Request {
    mode: String,
    options: Vec<String>,
    smoke: Option<PathBuf>,
    socket: Option<PathBuf>,
    installer_pid: Option<i32>,
}

fn parse_request(args: &[String]) -> Result<Request, String> {
    let mut request = Request {
        mode: args.first().cloned().unwrap_or_default(),
        options: Vec::new(),
        smoke: None,
        socket: None,
        installer_pid: None,
    };
    let mut rest = args.iter().skip(1);
    while let Some(arg) = rest.next() {
        if arg == "--" {
            request.options.extend(rest.by_ref().cloned());
            break;
        }
        let (key, value) = arg
            .split_once('=')
            .ok_or_else(|| format!("unexpected argument '{arg}'"))?;
        match key {
            "--smoke-test" => request.smoke = Some(PathBuf::from(value)),
            "--socket" => request.socket = Some(PathBuf::from(value)),
            "--installer-pid" => {
                request.installer_pid = Some(
                    value
                        .parse()
                        .map_err(|_| format!("'{value}' is not a process ID"))?,
                )
            }
            _ => return Err(format!("unknown option '{key}'")),
        }
    }
    match request.mode.as_str() {
        "session" if request.socket.is_none() && request.smoke.is_none() => {
            Err("session needs --socket=PATH (or --smoke-test=FILE.png)".into())
        }
        "send" if request.socket.is_none() => Err("send needs --socket=PATH".into()),
        "send" if request.options.is_empty() => Err("send needs a request after --".into()),
        "session" | "send" => Ok(request),
        other => Err(format!("unknown mode '{other}'")),
    }
}

/// Software rendering through winit: needs no GPU, OpenGL or Mesa, only the display server.
fn select_backend() -> Result<(), slint::PlatformError> {
    slint::BackendSelector::new()
        .backend_name("winit".into())
        .renderer_name("software".into())
        .select()
}

/// A Wayland session that refuses the connection (an old compositor, a sandbox) usually still runs XWayland.
fn retry_on_x11(input: &[u8]) -> Option<ExitCode> {
    if env::var_os("WAYLAND_DISPLAY").is_none()
        || env::var_os("DISPLAY").is_none()
        || env::var_os(X11_RETRY_ENV).is_some()
    {
        return None;
    }
    let exe = env::current_exe().ok()?;
    eprintln!("psychopy_linux_installer_gui: retrying on X11");
    let mut child = Command::new(exe)
        .args(env::args_os().skip(1))
        .env_remove("WAYLAND_DISPLAY")
        .env(X11_RETRY_ENV, "1")
        .stdin(Stdio::piped())
        .spawn()
        .ok()?;
    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(input);
    }
    let status = child.wait().ok()?;
    Some(ExitCode::from(
        status
            .code()
            .and_then(|c| u8::try_from(c).ok())
            .unwrap_or(EXIT_NO_UI),
    ))
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    if let Some(socket) = env::var_os(ASKPASS_ENV)
        && !matches!(args.first().map(String::as_str), Some("send" | "session"))
    {
        return session::send(&PathBuf::from(socket), &["askpass".to_string()]);
    }
    match args.first().map(String::as_str) {
        Some("--protocol") => {
            println!("{PROTOCOL}");
            return ExitCode::SUCCESS;
        }
        Some("--version") => {
            println!("{}", env!("CARGO_PKG_VERSION"));
            return ExitCode::SUCCESS;
        }
        Some("--help" | "-h") => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        _ => {}
    }

    let request = match parse_request(&args) {
        Ok(request) if request.mode == "send" => {
            return session::send(&request.socket.unwrap_or_default(), &request.options);
        }
        Ok(request) => request,
        Err(problem) => {
            eprintln!("psychopy_linux_installer_gui: {problem}\n\n{USAGE}");
            return ExitCode::from(EXIT_USAGE);
        }
    };

    // Its own session, so Ctrl-C in the installer's terminal, or stopping the installation, leaves the window open.
    // The X11 retry stays in its parent's, so the installer ends both by signalling that process group.
    if env::var_os(X11_RETRY_ENV).is_none() {
        // SAFETY: setsid has no preconditions; failing (already a group leader) changes nothing.
        unsafe {
            libc::setsid();
        }
    }

    // Read before any window exists, so a retry on X11 can hand the same input on.
    let input = match protocol::read_stdin() {
        Ok(input) => input,
        Err(e) => {
            eprintln!("psychopy_linux_installer_gui: cannot read the installer's input: {e}");
            return ExitCode::from(EXIT_USAGE);
        }
    };

    let shown = select_backend().and_then(|()| {
        session::run(
            Context::parse(&input),
            request.socket,
            request.installer_pid,
            request.smoke,
        )
    });
    match shown {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("psychopy_linux_installer_gui: cannot open a window: {e}");
            retry_on_x11(&input).unwrap_or(ExitCode::from(EXIT_NO_UI))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn strings(args: &[&str]) -> Vec<String> {
        args.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn parses_requests() {
        let r = parse_request(&strings(&[
            "send",
            "--socket=/tmp/s",
            "--",
            "choose",
            "--no",
            "x=y",
        ]))
        .unwrap();
        assert_eq!(r.socket, Some(PathBuf::from("/tmp/s")));
        assert_eq!(r.options, ["choose", "--no", "x=y"]);
        let r = parse_request(&strings(&["session", "--socket=/s", "--installer-pid=42"])).unwrap();
        assert_eq!(r.installer_pid, Some(42));
        assert!(parse_request(&strings(&["session", "--smoke-test=a.png"])).is_ok());
        assert!(parse_request(&strings(&["session"])).is_err());
        assert!(parse_request(&strings(&["send", "--socket=/s"])).is_err());
        assert!(parse_request(&strings(&["form"])).is_err());
        assert!(parse_request(&strings(&["session", "loose"])).is_err());
        assert!(parse_request(&strings(&["session", "--installer-pid=x", "--socket=/s"])).is_err());
    }
}
