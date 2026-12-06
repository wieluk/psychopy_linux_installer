//! Graphical front end of psychopy_linux_installer.
//!
//! The installer downloads this binary, runs it and deletes it again. It never installs anything itself:
//! `form` turns the user's choices into installer arguments, `choose` and `entry` answer the installer's questions.
//!
//! Exit codes: 0 answered, 1 cancelled, 2 no window could be opened, 3 wrong usage.
//! Anything else (a crash) counts as "no GUI" to the installer, which then stops (form) or asks in the terminal (prompts).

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
use std::io::{self, Write};
use std::path::PathBuf;
use std::process::{Command, ExitCode, Stdio};

use protocol::{Context, PROTOCOL};

const EXIT_CANCELLED: u8 = 1;
const EXIT_NO_UI: u8 = 2;
const EXIT_USAGE: u8 = 3;
/// Set on the re-run that skips Wayland, so it is tried only once.
const X11_RETRY_ENV: &str = "PSYCHOPY_INSTALLER_GUI_X11_RETRY";

const USAGE: &str = "\
Usage:
  psychopy_linux_installer_gui form                                  < KEY=VALUE pairs, NUL-separated
  psychopy_linux_installer_gui session --socket=PATH [--installer-pid=PID] < KEY=VALUE pairs
  psychopy_linux_installer_gui send --socket=PATH -- REQUEST [ARG...]
  psychopy_linux_installer_gui choose --title=T --text=MSG -- OPTION...
  psychopy_linux_installer_gui entry --title=T --text=MSG [--default=VALUE]
  psychopy_linux_installer_gui --protocol | --version | --help

Every mode also takes --smoke-test=FILE.png: show the window, save a screenshot and exit 0.
Meant to be run by psychopy_linux_installer, not by hand.";

/// What a window ended with.
pub enum Outcome<T> {
    Answered(T),
    Cancelled,
    /// --smoke-test took its screenshot.
    Smoke,
}

struct Request {
    mode: String,
    title: String,
    text: String,
    default: String,
    options: Vec<String>,
    smoke: Option<PathBuf>,
    socket: Option<PathBuf>,
    installer_pid: Option<i32>,
}

fn parse_request(args: &[String]) -> Result<Request, String> {
    let mut request = Request {
        mode: args.first().cloned().unwrap_or_default(),
        title: String::new(),
        text: String::new(),
        default: String::new(),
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
            "--title" => request.title = value.to_string(),
            "--text" => request.text = protocol::unescape(value),
            "--default" => request.default = value.to_string(),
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
    if request.mode == "choose" && request.options.is_empty() {
        return Err("choose needs at least one option after --".into());
    }
    if matches!(request.mode.as_str(), "session" | "send") && request.socket.is_none() {
        return Err(format!("{} needs --socket=PATH", request.mode));
    }
    if request.mode == "send" && request.options.is_empty() {
        return Err("send needs a request after --".into());
    }
    Ok(request)
}

/// Software rendering through winit: needs no GPU, OpenGL or Mesa, only the display server.
fn select_backend() -> Result<(), slint::PlatformError> {
    slint::BackendSelector::new()
        .backend_name("winit".into())
        .renderer_name("software".into())
        .select()
}

/// Runs the request's window; Err means no window could be shown at all.
fn run_window(request: &Request, input: &[u8]) -> Result<Vec<u8>, (u8, String)> {
    let no_ui = |e: slint::PlatformError| (EXIT_NO_UI, e.to_string());
    select_backend().map_err(no_ui)?;
    let smoke = request.smoke.clone();
    let outcome = match request.mode.as_str() {
        "form" => match form::run(Context::parse(input), smoke).map_err(no_ui)? {
            Outcome::Answered(args) => {
                let mut out = Vec::new();
                for arg in args {
                    out.extend_from_slice(arg.as_bytes());
                    out.push(0);
                }
                Outcome::Answered(out)
            }
            Outcome::Cancelled => Outcome::Cancelled,
            Outcome::Smoke => Outcome::Smoke,
        },
        "session" => {
            let socket = request.socket.clone().unwrap_or_default();
            match session::run(Context::parse(input), socket, request.installer_pid, smoke)
                .map_err(no_ui)?
            {
                Outcome::Answered(()) | Outcome::Smoke => Outcome::Smoke,
                Outcome::Cancelled => Outcome::Cancelled,
            }
        }
        "choose" => map_text(
            dialog::choose(&request.title, &request.text, &request.options, smoke)
                .map_err(no_ui)?,
        ),
        "entry" => map_text(
            dialog::entry(&request.title, &request.text, &request.default, smoke).map_err(no_ui)?,
        ),
        other => return Err((EXIT_USAGE, format!("unknown mode '{other}'"))),
    };
    match outcome {
        Outcome::Answered(bytes) => Ok(bytes),
        Outcome::Smoke => Ok(Vec::new()),
        Outcome::Cancelled => Err((EXIT_CANCELLED, String::new())),
    }
}

fn map_text(outcome: Outcome<String>) -> Outcome<Vec<u8>> {
    match outcome {
        Outcome::Answered(text) => Outcome::Answered(format!("{text}\n").into_bytes()),
        Outcome::Cancelled => Outcome::Cancelled,
        Outcome::Smoke => Outcome::Smoke,
    }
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
        Ok(request)
            if matches!(
                request.mode.as_str(),
                "form" | "choose" | "entry" | "session"
            ) =>
        {
            request
        }
        Ok(_) => {
            eprintln!("{USAGE}");
            return ExitCode::from(EXIT_USAGE);
        }
        Err(problem) => {
            eprintln!("psychopy_linux_installer_gui: {problem}\n\n{USAGE}");
            return ExitCode::from(EXIT_USAGE);
        }
    };

    // Read before any window exists, so a retry on X11 can hand the same input on.
    // Its own session, so Ctrl-C in the installer's terminal, or stopping the installation, leaves the window open.
    if request.mode == "session" {
        // SAFETY: setsid has no preconditions; failing (already a group leader) changes nothing.
        unsafe {
            libc::setsid();
        }
    }

    let input = if matches!(request.mode.as_str(), "form" | "session") {
        match protocol::read_stdin() {
            Ok(input) => input,
            Err(e) => {
                eprintln!("psychopy_linux_installer_gui: cannot read the installer's input: {e}");
                return ExitCode::from(EXIT_USAGE);
            }
        }
    } else {
        Vec::new()
    };

    match run_window(&request, &input) {
        Ok(output) => {
            let mut stdout = io::stdout().lock();
            if stdout
                .write_all(&output)
                .and_then(|_| stdout.flush())
                .is_err()
            {
                return ExitCode::from(EXIT_NO_UI);
            }
            ExitCode::SUCCESS
        }
        Err((EXIT_NO_UI, problem)) => {
            eprintln!("psychopy_linux_installer_gui: cannot open a window: {problem}");
            retry_on_x11(&input).unwrap_or(ExitCode::from(EXIT_NO_UI))
        }
        Err((code, problem)) => {
            if !problem.is_empty() {
                eprintln!("psychopy_linux_installer_gui: {problem}");
            }
            ExitCode::from(code)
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
    fn parses_choose_requests() {
        let r = parse_request(&strings(&[
            "choose",
            "--title=T",
            r"--text=a\nb",
            "--",
            "Yes",
            "--no",
            "x=y",
        ]))
        .unwrap();
        assert_eq!(r.title, "T");
        assert_eq!(r.text, "a\nb");
        assert_eq!(r.options, ["Yes", "--no", "x=y"]);
        assert!(parse_request(&strings(&["choose", "--text=x"])).is_err());
        assert!(parse_request(&strings(&["entry", "--bogus=1"])).is_err());
        assert!(parse_request(&strings(&["entry", "loose"])).is_err());
    }
}
