//! `session`: one window for the whole installation. It shows the form; after Install it shows the steps,
//! the log and the result, and asks the installer's questions (including the sudo password) itself.
//!
//! The installer talks to it with `send`, one request per run, over a Unix socket in a folder only its user
//! can open. A request is NUL-separated fields; the answer is a status byte (0 answered, 1 cancelled,
//! 2 unknown request) followed by the answer's text. `send` prints that text and exits with the status, and
//! with 2 when no window answers, so the installer then asks in the terminal instead.
//!
//! Requests: `ping`; `form` (waits for Install: the arguments, NUL-separated, or 1 for Cancel);
//! `choose MESSAGE OPTION...`; `entry TITLE MESSAGE DEFAULT`; `password MESSAGE [PROBLEM]`;
//! `log FILE` (follow this log file, also after it moved); `steps ID=TITLE...`; `step ID [DETAIL]`;
//! `done success|failed|cancelled|updated [MESSAGE] [START_COMMAND]`.

use std::cell::RefCell;
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::net::Shutdown;
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};
use std::rc::Rc;
use std::thread;
use std::time::{Duration, Instant};

use slint::{
    CloseRequestResponse, ComponentHandle, Model, ModelRc, SharedString, StandardListViewItem,
    Timer, TimerMode, VecModel, Weak,
};

use crate::{FormWindow, LogLine, Session, StepItem, dialog, form, protocol, snapshot};

const ANSWERED: u8 = 0;
const CANCELLED: u8 = 1;
const UNKNOWN: u8 = 2;
/// `send`'s exit code when no window answered.
const NO_SESSION: u8 = 2;

/// Command output kept in the window; the log file has all of it.
const MAX_OUTPUT_LINES: usize = 5000;
const STOP: &str = "Stop the installation";
const KEEP_GOING: &str = "Keep installing";

// ---------- the installer's side ----------

/// Sends one request to the session and prints its answer; the exit code is the answer's status.
pub fn send(socket: &Path, request: &[String]) -> ExitCode {
    match exchange(socket, request) {
        Ok(answer) if !answer.is_empty() => {
            let mut stdout = io::stdout().lock();
            if stdout
                .write_all(&answer[1..])
                .and_then(|_| stdout.flush())
                .is_err()
            {
                return ExitCode::from(NO_SESSION);
            }
            ExitCode::from(answer[0])
        }
        Ok(_) => {
            eprintln!(
                "psychopy_linux_installer_gui: the installer window closed without an answer"
            );
            ExitCode::from(NO_SESSION)
        }
        Err(e) => {
            eprintln!(
                "psychopy_linux_installer_gui: cannot reach the installer window at '{}': {e}",
                socket.display()
            );
            ExitCode::from(NO_SESSION)
        }
    }
}

fn exchange(socket: &Path, request: &[String]) -> io::Result<Vec<u8>> {
    let mut stream = UnixStream::connect(socket)?;
    let mut bytes = Vec::new();
    for field in request {
        bytes.extend_from_slice(field.as_bytes());
        bytes.push(0);
    }
    stream.write_all(&bytes)?;
    stream.shutdown(Shutdown::Write)?;
    let mut answer = Vec::new();
    stream.read_to_end(&mut answer)?;
    Ok(answer)
}

fn reply(mut stream: UnixStream, status: u8, text: &[u8]) {
    let mut bytes = Vec::with_capacity(text.len() + 1);
    bytes.push(status);
    bytes.extend_from_slice(text);
    // The installer may be gone already (stopped); nothing is waiting for the answer then.
    let _ = stream.write_all(&bytes);
}

// ---------- the log ----------

/// Reads the installer's log file as it grows; after the installer moves it, it continues in the new file.
#[derive(Default)]
struct LogFollower {
    path: Option<PathBuf>,
    file: Option<File>,
    offset: u64,
    partial: Vec<u8>,
}

impl LogFollower {
    fn follow(&mut self, path: PathBuf) {
        if self.path.as_ref() == Some(&path) {
            return;
        }
        // The moved file starts with what was read so far, so reading goes on where it stopped.
        let mut file = File::open(&path).ok();
        if let Some(f) = file.as_mut() {
            let len = f.metadata().map(|m| m.len()).unwrap_or(0);
            if len < self.offset {
                self.offset = 0;
                self.partial.clear();
            }
            if f.seek(SeekFrom::Start(self.offset)).is_err() {
                file = None;
            }
        }
        self.file = file;
        self.path = Some(path);
    }

    /// The complete lines written since the last call, at most about a megabyte at a time.
    fn read_lines(&mut self) -> Vec<String> {
        let Some(file) = self.file.as_mut() else {
            // Created later than announced, or not readable yet.
            if let Some(path) = self.path.take() {
                self.follow(path);
            }
            return Vec::new();
        };
        let mut chunk = vec![0u8; 1 << 20];
        let n = file.read(&mut chunk).unwrap_or(0);
        self.offset += n as u64;
        self.partial.extend_from_slice(&chunk[..n]);
        let Some(end) = self.partial.iter().rposition(|&b| b == b'\n') else {
            return Vec::new();
        };
        let complete: Vec<u8> = self.partial.drain(..=end).collect();
        String::from_utf8_lossy(&complete)
            .lines()
            .map(str::to_string)
            .collect()
    }
}

/// Drops terminal colour codes and the overwritten parts of progress lines.
fn clean_line(line: &str) -> String {
    let line = line
        .rsplit('\r')
        .find(|part| !part.trim().is_empty())
        .unwrap_or("");
    let mut out = String::with_capacity(line.len());
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\u{1b}' {
            match chars.next() {
                // CSI: up to a final byte in @..~
                Some('[') => {
                    for c in chars.by_ref() {
                        if ('@'..='~').contains(&c) {
                            break;
                        }
                    }
                }
                // OSC: up to BEL or ESC \
                Some(']') => {
                    while let Some(c) = chars.next() {
                        if c == '\u{7}' || (c == '\u{1b}' && chars.next_if_eq(&'\\').is_some()) {
                            break;
                        }
                    }
                }
                _ => {}
            }
        } else if c != '\u{7}' {
            out.push(c);
        }
    }
    out.trim_end().to_string()
}

/// A log line as shown: log_message lines ("2026-01-02 10:11:12 - INFO: ...") become messages with
/// their time and level; anything else is command output.
fn classify(line: &str) -> Option<LogLine> {
    let line = clean_line(line);
    if line.trim().is_empty() {
        return None;
    }
    let b = line.as_bytes();
    // ASCII up to the message, so the slices below fall on character boundaries.
    let stamped = b.len() > 22
        && b[..22].is_ascii()
        && b[4] == b'-'
        && b[7] == b'-'
        && b[10] == b' '
        && b[13] == b':'
        && b[16] == b':'
        && &line[19..22] == " - "
        && b[..4].iter().all(u8::is_ascii_digit);
    if !stamped {
        return Some(LogLine {
            text: line.into(),
            kind: 0,
        });
    }
    let time = &line[11..19];
    let message = &line[22..];
    let (kind, text) = if let Some(rest) = message.strip_prefix("INFO: ") {
        (2, rest)
    } else if let Some(rest) = message.strip_prefix("NOTE: ") {
        (3, rest)
    } else if message.starts_with("WARNING:") {
        (4, message)
    } else if message.starts_with("ERROR:") {
        (5, message)
    } else {
        (1, message)
    };
    Some(LogLine {
        text: format!("{time}  {text}").into(),
        kind,
    })
}

/// The log lines as plain text, one per line, for the clipboard.
fn log_text(lines: impl Iterator<Item = LogLine>) -> String {
    let mut text = String::new();
    for line in lines {
        text.push_str(&line.text);
        text.push('\n');
    }
    text
}

/// A message without its time, for the activity line and the result.
fn message_text(line: &LogLine) -> String {
    let text = line
        .text
        .split_once("  ")
        .map(|(_, text)| text)
        .unwrap_or(&line.text);
    text.strip_prefix("ERROR: ").unwrap_or(text).to_string()
}

// ---------- the window's state ----------

#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    Choose,
    Entry,
    Password,
}

struct Question {
    stream: UnixStream,
    kind: Kind,
    /// Kept to show again after the stop confirmation used the same place.
    heading: String,
    message: String,
    options: Vec<String>,
    /// Decided before a cancel option leaves the list, so the list (with its Cancel button) stays a list.
    layout: i32,
    /// The options the list's filter leaves, as indexes into `options`.
    shown: Vec<usize>,
    /// The option the list's Cancel button stands for.
    cancel_option: Option<String>,
}

struct Step {
    id: String,
    title: String,
    detail: String,
    state: i32,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Form,
    Running,
    Stopping,
    Finished,
}

struct State {
    installer_pid: Option<i32>,
    phase: Phase,
    form_waiter: Option<UnixStream>,
    /// The form's answer while the installer hasn't asked for it yet: Some(args) or None for Cancel.
    form_answer: Option<Option<Vec<String>>>,
    /// The form was cancelled: the window is hidden until the installer has ended.
    hidden: bool,
    question: Option<Question>,
    confirm_stop: bool,
    steps: Vec<Step>,
    started: Option<Instant>,
    finished: Option<Instant>,
    log: LogFollower,
    messages: Rc<VecModel<LogLine>>,
    output: Rc<VecModel<LogLine>>,
    last_error: String,
    start_command: String,
    log_path: String,
    can_open: bool,
    /// The last sudo password typed in, for sudo's askpass helper when the installer has no terminal.
    sudo_password: Option<String>,
}

thread_local! {
    static STATE: RefCell<Option<State>> = const { RefCell::new(None) };
}

fn with_state<R>(f: impl FnOnce(&mut State) -> R) -> Option<R> {
    STATE.with(|cell| cell.borrow_mut().as_mut().map(f))
}

fn installer_alive(pid: i32) -> bool {
    // SAFETY: signal 0 only checks that the process exists.
    let alive = unsafe { libc::kill(pid, 0) == 0 };
    alive || io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
}

/// The window's own messages go to the installer's log, also after it moved to another file system,
/// where the file the installer opened for them is no longer the log.
fn write_output_to(path: &str) {
    use std::os::fd::AsRawFd;
    if path.is_empty() {
        return;
    }
    if let Ok(file) = std::fs::OpenOptions::new().append(true).open(path) {
        // SAFETY: dup2 onto stdout and stderr, which stay open for the whole run.
        unsafe {
            libc::dup2(file.as_raw_fd(), 1);
            libc::dup2(file.as_raw_fd(), 2);
        }
    }
}

/// Like Ctrl-C in the installer's terminal: its whole process group gets SIGINT, so the command it runs
/// stops too and the installer cleans up. If it doesn't lead its own group (`curl ... | bash`, or started
/// by another program), the group isn't only the installer's: then the commands it started get SIGINT
/// one by one, and the installer SIGTERM, which runs its cleanup.
fn interrupt_installer(pid: i32) {
    // SAFETY: plain signal calls on the installer, its own process group or its child processes.
    unsafe {
        if libc::getpgid(pid) == pid {
            libc::kill(-pid, libc::SIGINT);
            return;
        }
        for child in descendants(pid, std::process::id() as i32) {
            libc::kill(child, libc::SIGINT);
        }
        libc::kill(pid, libc::SIGTERM);
    }
}

/// The processes below `pid`, leaving out `skip` and everything below it (this window, which the installer started).
fn descendants(pid: i32, skip: i32) -> Vec<i32> {
    let parents: Vec<(i32, i32)> = std::fs::read_dir("/proc")
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|entry| {
            let child: i32 = entry.file_name().to_str()?.parse().ok()?;
            let stat = std::fs::read_to_string(entry.path().join("stat")).ok()?;
            Some((child, parent_in_stat(&stat)?))
        })
        .collect();
    let mut found = Vec::new();
    let mut queue = vec![pid];
    while let Some(parent) = queue.pop() {
        for &(child, _) in parents.iter().filter(|&&(c, p)| p == parent && c != skip) {
            found.push(child);
            queue.push(child);
        }
    }
    found
}

/// The parent PID from /proc/PID/stat; the command name before it may contain spaces and parentheses.
fn parent_in_stat(stat: &str) -> Option<i32> {
    stat.rsplit_once(')')?
        .1
        .split_whitespace()
        .nth(1)?
        .parse()
        .ok()
}

fn in_path(program: &str) -> bool {
    std::env::var_os("PATH")
        .is_some_and(|paths| std::env::split_paths(&paths).any(|dir| dir.join(program).is_file()))
}

/// Starts a program that outlives this window and doesn't share its terminal.
fn spawn_detached(program: &str, args: &[&str]) {
    let result = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn();
    if let Err(e) = result {
        eprintln!("psychopy_linux_installer_gui: cannot start '{program}': {e}");
    }
}

fn duration_text(d: Duration) -> String {
    let secs = d.as_secs();
    if secs < 60 {
        format!("{secs} s")
    } else if secs < 3600 {
        format!("{} min {} s", secs / 60, secs % 60)
    } else {
        format!("{} h {} min", secs / 3600, (secs % 3600) / 60)
    }
}

// ---------- showing the state ----------

fn show_steps(ui: &FormWindow, st: &State) {
    let items: Vec<StepItem> = st
        .steps
        .iter()
        .map(|s| StepItem {
            title: s.title.clone().into(),
            detail: s.detail.clone().into(),
            state: s.state,
        })
        .collect();
    let session = ui.global::<Session>();
    session.set_steps(ModelRc::new(VecModel::from(items)));
    let done = st.steps.iter().filter(|s| s.state == 2).count();
    let running = st.steps.iter().any(|s| s.state == 1);
    if !st.steps.is_empty() {
        // A running step counts half, so the bar moves when a step starts.
        let progress = (done as f32 + if running { 0.5 } else { 0.0 }) / st.steps.len() as f32;
        session.set_progress(progress.min(1.0));
    }
}

fn show_question(ui: &FormWindow, st: &mut State) {
    let session = ui.global::<Session>();
    if st.confirm_stop {
        let options = [STOP.to_string(), KEEP_GOING.to_string()];
        session.set_question(1);
        session.set_q_heading("Stop the installation?".into());
        session.set_q_message("The command running now is interrupted, as with Ctrl-C in the terminal, and the installer cleans up its temporary files. What it installed so far stays; run the installer again to finish or replace it.".into());
        session.set_q_options(strings(&options));
        session.set_q_layout(0);
        session.set_q_primary(-1);
        return;
    }
    let Some(q) = st.question.as_ref() else {
        session.set_question(0);
        return;
    };
    session.set_question(match q.kind {
        Kind::Choose => 1,
        Kind::Entry => 2,
        Kind::Password => 3,
    });
    session.set_q_heading(q.heading.as_str().into());
    session.set_q_message(q.message.as_str().into());
    if q.kind == Kind::Choose {
        session.set_q_options(strings(&q.options));
        session.set_q_layout(q.layout);
        session.set_q_primary(dialog::primary_index(&q.options));
        session.set_q_cancel_text(q.cancel_option.clone().unwrap_or("Cancel".into()).into());
        show_filtered(ui, q);
    }
}

fn show_filtered(ui: &FormWindow, q: &Question) {
    let items: Vec<StandardListViewItem> = q
        .shown
        .iter()
        .map(|&i| StandardListViewItem::from(q.options[i].as_str()))
        .collect();
    let session = ui.global::<Session>();
    session.set_q_list_current(if q.shown.is_empty() { -1 } else { 0 });
    session.set_q_filtered(ModelRc::new(VecModel::from(items)));
}

fn strings(items: &[String]) -> ModelRc<SharedString> {
    ModelRc::new(VecModel::from(
        items.iter().map(SharedString::from).collect::<Vec<_>>(),
    ))
}

fn show_elapsed(ui: &FormWindow, st: &State) {
    let Some(started) = st.started else { return };
    let text = match st.finished {
        Some(end) => format!("Took {}", duration_text(end - started)),
        None => format!("Running for {}", duration_text(started.elapsed())),
    };
    ui.global::<Session>().set_elapsed(text.into());
}

/// Reads what the log gained and shows it.
fn poll_log(ui: &FormWindow) {
    with_state(|st| {
        let mut activity = None;
        for line in st.log.read_lines() {
            let Some(item) = classify(&line) else {
                continue;
            };
            if item.kind != 0 {
                if item.kind == 5 {
                    st.last_error = message_text(&item);
                }
                if item.kind <= 3 {
                    activity = Some(message_text(&item));
                }
                st.messages.push(item.clone());
            }
            st.output.push(item);
        }
        let excess = st.output.row_count().saturating_sub(MAX_OUTPUT_LINES);
        if excess > 0 {
            let kept: Vec<LogLine> = st.output.iter().skip(excess).collect();
            st.output.set_vec(kept);
        }
        if let Some(text) = activity {
            ui.global::<Session>().set_activity(text.into());
        }
    });
}

// ---------- the installer's requests ----------

fn handle(ui: &FormWindow, fields: Vec<String>, stream: UnixStream) {
    let kind = fields.first().map(String::as_str).unwrap_or("");
    let arg = |i: usize| fields.get(i).cloned().unwrap_or_default();
    match kind {
        "ping" => reply(stream, ANSWERED, b""),
        "askpass" => match with_state(|st| st.sudo_password.clone()).flatten() {
            Some(password) => reply(stream, ANSWERED, format!("{password}\n").as_bytes()),
            None => reply(stream, CANCELLED, b""),
        },
        "form" => with_state(|st| match st.form_answer.take() {
            Some(answer) => answer_form(stream, answer),
            None => st.form_waiter = Some(stream),
        })
        .unwrap_or(()),
        "choose" | "entry" | "password" => ask(ui, &fields, stream),
        "log" => {
            let path = arg(1);
            write_output_to(&path);
            with_state(|st| {
                st.log.follow(PathBuf::from(&path));
                st.log_path = path.clone();
                ui.global::<Session>().set_log_path(path.clone().into());
                ui.global::<Session>()
                    .set_can_open_log(st.can_open && !path.is_empty());
            });
            poll_log(ui);
            reply(stream, ANSWERED, b"");
        }
        "steps" => {
            with_state(|st| {
                st.steps = fields[1..]
                    .iter()
                    .filter_map(|f| f.split_once('='))
                    .map(|(id, title)| Step {
                        id: id.to_string(),
                        title: title.to_string(),
                        detail: String::new(),
                        state: 0,
                    })
                    .collect();
                show_steps(ui, st);
            });
            reply(stream, ANSWERED, b"");
        }
        "step" => {
            let (id, detail) = (arg(1), fields.get(2).cloned());
            with_state(|st| {
                if let Some(current) = st.steps.iter().position(|s| s.id == id) {
                    for (i, step) in st.steps.iter_mut().enumerate() {
                        if i < current {
                            step.state = 2;
                        } else if i == current {
                            step.state = 1;
                            if let Some(detail) = &detail {
                                step.detail = detail.clone();
                            }
                        }
                    }
                }
                show_steps(ui, st);
            });
            reply(stream, ANSWERED, b"");
        }
        "done" => {
            reply(stream, ANSWERED, b"");
            finish(ui, &arg(1), &arg(2), &arg(3));
        }
        _ => reply(stream, UNKNOWN, b""),
    }
}

fn answer_form(stream: UnixStream, answer: Option<Vec<String>>) {
    match answer {
        Some(args) => {
            let mut bytes = Vec::new();
            for arg in args {
                bytes.extend_from_slice(arg.as_bytes());
                bytes.push(0);
            }
            reply(stream, ANSWERED, &bytes);
        }
        None => reply(stream, CANCELLED, b""),
    }
}

fn ask(ui: &FormWindow, fields: &[String], stream: UnixStream) {
    let field = |i: usize| fields.get(i).cloned().unwrap_or_default();
    let session = ui.global::<Session>();
    let (kind, title, text) = match fields[0].as_str() {
        "choose" => (Kind::Choose, String::new(), field(1)),
        "entry" => (Kind::Entry, field(1), field(2)),
        _ => (
            Kind::Password,
            "Administrator rights needed".into(),
            field(1),
        ),
    };
    let (heading, message) = dialog::split_heading(&title, &protocol::unescape(&text));
    session.set_q_problem(SharedString::new());
    session.set_q_ok_text("OK".into());
    let mut options = Vec::new();
    let mut cancel_option = None;
    let mut layout = 0;
    match kind {
        Kind::Choose => {
            options = fields[2..].to_vec();
            layout = dialog::layout_kind(&options);
            if layout == 2 {
                (options, cancel_option) = dialog::split_cancel(&options);
            }
        }
        Kind::Entry => session.set_q_value(field(3).into()),
        Kind::Password => {
            session.set_q_value(SharedString::new());
            session.set_q_problem(field(2).into());
            session.set_q_ok_text("Continue".into());
        }
    }
    with_state(|st| {
        // One question at a time: an older one nobody answered is dropped.
        if let Some(old) = st.question.take() {
            reply(old.stream, CANCELLED, b"");
        }
        st.question = Some(Question {
            stream,
            kind,
            heading,
            message,
            shown: (0..options.len()).collect(),
            options,
            layout,
            cancel_option,
        });
        show_question(ui, st);
    });
    // The window may be behind others while the installation runs.
    let _ = ui.show();
}

/// Answers the open question (None: cancelled) and hides it.
fn answer_question(ui: &FormWindow, answer: Option<String>) {
    with_state(|st| {
        if let Some(q) = st.question.take() {
            if q.kind == Kind::Password {
                st.sudo_password = answer.clone();
            }
            match answer {
                Some(text) => reply(q.stream, ANSWERED, text.as_bytes()),
                None => reply(q.stream, CANCELLED, b""),
            }
        }
        show_question(ui, st);
    });
    // A password doesn't stay in the window.
    ui.global::<Session>().set_q_value(SharedString::new());
}

fn finish(ui: &FormWindow, kind: &str, message: &str, start_command: &str) {
    let quit = with_state(|st| {
        if st.phase == Phase::Finished {
            return st.hidden;
        }
        let stopped = st.phase == Phase::Stopping;
        st.phase = Phase::Finished;
        st.finished = Some(Instant::now());
        st.confirm_stop = false;
        if let Some(q) = st.question.take() {
            reply(q.stream, CANCELLED, b"");
        }
        let succeeded = matches!(kind, "success" | "updated");
        for step in st.steps.iter_mut() {
            if succeeded {
                step.state = 2;
            } else if step.state == 1 {
                step.state = 3;
            }
        }
        st.start_command = start_command.to_string();
        let cancelled = kind == "cancelled"
            || stopped
            || st.last_error.to_lowercase().contains("cancelled by user");
        let (state, title, text) = match kind {
            "success" => (1, "Installation complete", message.to_string()),
            "updated" => (1, "The installer was updated", message.to_string()),
            _ if cancelled => (
                3,
                if stopped {
                    "The installation was stopped"
                } else {
                    "The installation was cancelled"
                },
                "What was installed so far stays; run the installer again to finish or replace it."
                    .to_string(),
            ),
            _ => (
                2,
                "The installation failed",
                if !message.is_empty() {
                    message.to_string()
                } else if !st.last_error.is_empty() {
                    st.last_error.clone()
                } else {
                    "See the log for details.".to_string()
                },
            ),
        };
        let session = ui.global::<Session>();
        // Also when it ends before the form was sent, e.g. after updating the installer.
        ui.set_page(1);
        session.set_state(state);
        session.set_result_title(title.into());
        session.set_result_text(text.into());
        session.set_can_start(state == 1 && !st.start_command.is_empty());
        if succeeded {
            session.set_progress(1.0);
        }
        show_steps(ui, st);
        show_question(ui, st);
        show_elapsed(ui, st);
        st.hidden
    })
    .unwrap_or(false);
    poll_log(ui);
    if quit {
        let _ = slint::quit_event_loop();
    }
}

// ---------- the user's actions ----------

fn install(ui: &FormWindow) {
    let Some(args) = form::chosen_args(ui) else {
        return;
    };
    with_state(|st| {
        if st.phase != Phase::Form {
            return;
        }
        st.phase = Phase::Running;
        st.started = Some(Instant::now());
        match st.form_waiter.take() {
            Some(stream) => answer_form(stream, Some(args)),
            None => st.form_answer = Some(Some(args)),
        }
        show_elapsed(ui, st);
    });
    ui.set_page(1);
}

fn cancel_form(ui: &FormWindow) {
    let quit = with_state(|st| {
        if st.phase != Phase::Form {
            return false;
        }
        st.phase = Phase::Finished;
        st.hidden = true;
        // A question over the form (such as the update offer) is cancelled with it, which ends the installer.
        if let Some(q) = st.question.take() {
            reply(q.stream, CANCELLED, b"");
        }
        st.confirm_stop = false;
        match st.form_waiter.take() {
            Some(stream) => answer_form(stream, None),
            None => st.form_answer = Some(None),
        }
        false
    })
    .unwrap_or(true);
    let _ = ui.hide();
    if quit {
        let _ = slint::quit_event_loop();
    }
}

fn ask_to_stop(ui: &FormWindow) {
    with_state(|st| {
        if st.phase == Phase::Running {
            st.confirm_stop = true;
            show_question(ui, st);
        }
    });
}

fn stop(ui: &FormWindow) {
    with_state(|st| {
        st.confirm_stop = false;
        if st.phase != Phase::Running {
            return;
        }
        st.phase = Phase::Stopping;
        // Its question can't be answered any more; the installer's request ends with it.
        st.question = None;
        show_question(ui, st);
        ui.global::<Session>().set_state(4);
        if let Some(pid) = st.installer_pid {
            interrupt_installer(pid);
        }
    });
}

/// The window's close button: Cancel on the form, a question while installing, closing once it's over.
fn close_requested(ui: &FormWindow) -> CloseRequestResponse {
    match with_state(|st| st.phase).unwrap_or(Phase::Finished) {
        Phase::Form => {
            cancel_form(ui);
            CloseRequestResponse::HideWindow
        }
        Phase::Running => {
            ask_to_stop(ui);
            CloseRequestResponse::KeepWindowShown
        }
        Phase::Stopping => CloseRequestResponse::KeepWindowShown,
        Phase::Finished => {
            let _ = slint::quit_event_loop();
            CloseRequestResponse::HideWindow
        }
    }
}

/// Notices an installer that ended without saying so (killed), so the window doesn't wait forever.
fn check_installer(ui: &FormWindow) {
    let Some((phase, hidden)) = with_state(|st| {
        let gone = st.installer_pid.is_some_and(|pid| !installer_alive(pid));
        gone.then_some((st.phase, st.hidden))
    })
    .flatten() else {
        return;
    };
    if hidden || phase == Phase::Form {
        let _ = slint::quit_event_loop();
    } else if phase != Phase::Finished {
        finish(
            ui,
            "failed",
            "The installer ended without reporting how the installation went. The log shows how far it got.",
            "",
        );
    }
}

fn connect_callbacks(ui: &FormWindow) {
    let session = ui.global::<Session>();
    macro_rules! on {
        ($setter:ident, |$ui:ident $(, $arg:ident)*| $body:expr) => {{
            let weak = ui.as_weak();
            session.$setter(move |$($arg),*| {
                if let Some($ui) = weak.upgrade() {
                    $body
                }
            });
        }};
    }
    on!(on_q_chosen, |ui, option| {
        let confirming = with_state(|st| {
            let confirming = st.confirm_stop;
            if confirming {
                st.confirm_stop = false;
                show_question(&ui, st);
            }
            confirming
        })
        .unwrap_or(false);
        if confirming {
            if option == STOP {
                stop(&ui);
            }
        } else {
            answer_question(&ui, Some(option.to_string()));
        }
    });
    on!(on_q_chosen_filtered, |ui, row| {
        let option = with_state(|st| {
            let q = st.question.as_ref()?;
            let index = *q.shown.get(usize::try_from(row).ok()?)?;
            Some(q.options[index].clone())
        })
        .flatten();
        if let Some(option) = option {
            answer_question(&ui, Some(option));
        }
    });
    on!(on_q_filter, |ui, text| {
        with_state(|st| {
            if let Some(q) = st.question.as_mut() {
                q.shown = dialog::filter_options(&q.options, &text);
                show_filtered(&ui, q);
            }
        });
    });
    on!(on_q_submit, |ui, text| {
        let trimmed = with_state(|st| st.question.as_ref().map(|q| q.kind != Kind::Password))
            .flatten()
            .unwrap_or(true);
        // A password is taken exactly as typed.
        let text = if trimmed {
            text.trim().to_string()
        } else {
            text.to_string()
        };
        answer_question(&ui, Some(text));
    });
    on!(on_q_cancel, |ui| {
        let action = with_state(|st| {
            if st.confirm_stop {
                st.confirm_stop = false;
                show_question(&ui, st);
                return None;
            }
            Some(st.question.as_ref().and_then(|q| q.cancel_option.clone()))
        })
        .flatten();
        match action {
            // The stop confirmation was dismissed.
            None => {}
            Some(Some(option)) => answer_question(&ui, Some(option)),
            Some(None) => answer_question(&ui, None),
        }
    });
    on!(on_prepare_copy, |ui| {
        let session = ui.global::<Session>();
        let text = with_state(|st| {
            let lines = if session.get_show_output() {
                &st.output
            } else {
                &st.messages
            };
            log_text(lines.iter())
        })
        .unwrap_or_default();
        session.set_copy_text(text.into());
    });
    on!(on_stop, |ui| ask_to_stop(&ui));
    on!(on_close, |_ui| {
        let _ = slint::quit_event_loop();
    });
    on!(on_open_log, |_ui| {
        let path = with_state(|st| st.log_path.clone()).unwrap_or_default();
        if !path.is_empty() {
            spawn_detached("xdg-open", &[&path]);
        }
    });
    on!(on_start_psychopy, |_ui| {
        let command = with_state(|st| st.start_command.clone()).unwrap_or_default();
        if !command.is_empty() {
            spawn_detached(&command, &[]);
        }
    });
    {
        let weak = ui.as_weak();
        ui.on_install(move || {
            if let Some(ui) = weak.upgrade() {
                install(&ui);
            }
        });
    }
    {
        let weak = ui.as_weak();
        ui.on_cancel(move || {
            if let Some(ui) = weak.upgrade() {
                cancel_form(&ui);
            }
        });
    }
    {
        let weak = ui.as_weak();
        ui.window()
            .on_close_requested(move || match weak.upgrade() {
                Some(ui) => close_requested(&ui),
                None => CloseRequestResponse::HideWindow,
            });
    }
}

/// Accepts the installer's connections on a thread and handles each request in the window's thread.
fn serve(listener: UnixListener, weak: Weak<FormWindow>) {
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let mut bytes = Vec::new();
            // The installer sends its request and closes its side; a stuck client mustn't block the others.
            let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
            if stream.read_to_end(&mut bytes).is_err() {
                continue;
            }
            let _ = stream.set_read_timeout(None);
            let fields: Vec<String> = bytes
                .split(|&b| b == 0)
                .map(|f| String::from_utf8_lossy(f).to_string())
                .collect::<Vec<_>>();
            // The request ends with a NUL, which leaves an empty last field.
            let fields: Vec<String> = match fields.split_last() {
                Some((last, rest)) if last.is_empty() => rest.to_vec(),
                _ => fields,
            };
            let weak = weak.clone();
            let _ = slint::invoke_from_event_loop(move || {
                if let Some(ui) = weak.upgrade() {
                    handle(&ui, fields, stream);
                }
            });
        }
    });
}

/// Shows the window until the user closes it; Err when no window can be shown. Without a socket
/// (only with --smoke-test) nothing can reach it.
pub fn run(
    ctx: protocol::Context,
    socket: Option<PathBuf>,
    installer_pid: Option<i32>,
    smoke: Option<PathBuf>,
) -> Result<(), slint::PlatformError> {
    let ui = form::build(ctx)?;
    let messages = Rc::new(VecModel::<LogLine>::default());
    let output = Rc::new(VecModel::<LogLine>::default());
    ui.global::<Session>()
        .set_messages(ModelRc::from(messages.clone()));
    ui.global::<Session>()
        .set_output(ModelRc::from(output.clone()));
    STATE.with(|cell| {
        *cell.borrow_mut() = Some(State {
            installer_pid,
            phase: Phase::Form,
            form_waiter: None,
            form_answer: None,
            hidden: false,
            question: None,
            confirm_stop: false,
            steps: Vec::new(),
            started: None,
            finished: None,
            log: LogFollower::default(),
            messages,
            output,
            last_error: String::new(),
            start_command: String::new(),
            log_path: String::new(),
            can_open: in_path("xdg-open"),
            sudo_password: None,
        })
    });
    connect_callbacks(&ui);
    show_preview(&ui);

    let log_timer = Timer::default();
    {
        let weak = ui.as_weak();
        log_timer.start(TimerMode::Repeated, Duration::from_millis(250), move || {
            if let Some(ui) = weak.upgrade() {
                poll_log(&ui);
            }
        });
    }
    let clock = Timer::default();
    {
        let weak = ui.as_weak();
        clock.start(TimerMode::Repeated, Duration::from_secs(1), move || {
            if let Some(ui) = weak.upgrade() {
                with_state(|st| show_elapsed(&ui, st));
                check_installer(&ui);
            }
        });
    }

    if let Some(path) = smoke {
        snapshot::schedule(&ui, path, || {
            let _ = slint::quit_event_loop();
        });
    }

    form::set_size(&ui);
    ui.show()?;
    // Only once the window is up, so a failed start leaves no socket that answers nothing.
    if let Some(socket) = &socket {
        let listener = UnixListener::bind(socket).map_err(|e| {
            slint::PlatformError::Other(format!("cannot listen on '{}': {e}", socket.display()))
        })?;
        serve(listener, ui.as_weak());
    }
    slint::run_event_loop_until_quit()?;
    let _ = ui.hide();
    if let Some(socket) = &socket {
        let _ = std::fs::remove_file(socket);
    }
    Ok(())
}

/// CI screenshot states: 'progress' (installing), 'success' / 'failed' (finished), and the questions
/// 'choose' (buttons), 'list' (a filterable list), 'entry' (a text) and 'password'.
fn show_preview(ui: &FormWindow) {
    let wanted = [
        "progress", "success", "failed", "choose", "list", "entry", "password",
    ]
    .into_iter()
    .any(form::preview);
    if !wanted {
        return;
    }
    let session = ui.global::<Session>();
    ui.set_page(1);
    let titles = [
        "Check versions and options",
        "Prepare the installation folder",
        "Install system packages",
        "Set up Python",
        "Install wxPython",
        "Install PsychoPy and packages",
        "Create shortcuts and commands",
        "Check the installation",
    ];
    let finished = form::preview("success");
    let failed = form::preview("failed");
    let steps: Vec<StepItem> = titles
        .iter()
        .enumerate()
        .map(|(i, t)| StepItem {
            title: (*t).into(),
            detail: if i == 4 {
                "Prebuilt wheel from this installer's wheel pages".into()
            } else {
                SharedString::new()
            },
            state: if finished || i < 4 {
                2
            } else if i == 4 {
                if failed { 3 } else { 1 }
            } else {
                0
            },
        })
        .collect();
    session.set_steps(ModelRc::new(VecModel::from(steps)));
    let lines = [
        "2026-12-06 10:00:01 - NOTE: Logging to temporary file: '/tmp/psychopy_linux_installer_20261206_100001_x.log'",
        "2026-12-06 10:00:02 - Initiating PsychoPy-2026.2.5 installation using psychopy_linux_installer(3.5.0) on ubuntu-24.04 (linux_x86_64).",
        "2026-12-06 10:00:09 - INFO: Installing PsychoPy dependencies. This might take a while ...",
        "Reading package lists...",
        "2026-12-06 10:01:30 - INFO: Creating Python environment with uv ...",
        "Using CPython 3.10.19",
        "2026-12-06 10:01:41 - WARNING: '/tmp' only has '3GB' free.",
        "2026-12-06 10:01:42 - INFO: Installing wxpython '4.3.2' ...",
    ];
    let items: Vec<LogLine> = lines.iter().filter_map(|l| classify(l)).collect();
    session.set_output(ModelRc::new(VecModel::from(items.clone())));
    session.set_messages(ModelRc::new(VecModel::from(
        items
            .into_iter()
            .filter(|l| l.kind != 0)
            .collect::<Vec<_>>(),
    )));
    session.set_activity("Installing wxpython '4.3.2' ...".into());
    session.set_progress(4.5 / 8.0);
    session.set_elapsed("Running for 1 min 42 s".into());
    session.set_log_path(
        "/opt/psychopy/PsychoPy-2026.2.5-Python3.10/psychopy_linux_installer_20261206.log".into(),
    );
    session.set_can_open_log(true);
    if finished {
        session.set_state(1);
        session.set_progress(1.0);
        session.set_result_title("Installation complete".into());
        session.set_result_text("PsychoPy installation completed successfully! Start it from the menu, or with 'PsychoPy-2026.2.5-Python3.10'.".into());
        session.set_elapsed("Took 6 min 12 s".into());
        session.set_can_start(true);
    } else if failed {
        session.set_state(2);
        session.set_result_title("The installation failed".into());
        session.set_result_text("wxPython is not installed. Something went wrong during the installation. You can try '--build-wxpython'.".into());
        session.set_elapsed("Took 2 min 3 s".into());
    }
    if form::preview("choose") {
        let options = [
            "Overwrite directory".to_string(),
            "Cancel installation".to_string(),
        ];
        session.set_question(1);
        session.set_q_heading(
            "Directory '/opt/psychopy/PsychoPy-2026.2.5-Python3.10' already exists.".into(),
        );
        session.set_q_message("What would you like to do?".into());
        session.set_q_layout(dialog::layout_kind(&options));
        session.set_q_primary(dialog::primary_index(&options));
        session.set_q_options(strings(&options));
    }
    if form::preview("list") {
        let all: Vec<String> = [
            "debian-12",
            "debian-13",
            "fedora-41",
            "fedora-42",
            "ubuntu-22.04",
            "ubuntu-24.04",
            "Build from source",
            "Cancel installation",
        ]
        .map(String::from)
        .to_vec();
        let (options, cancel) = dialog::split_cancel(&all);
        session.set_question(1);
        session.set_q_heading("Select the folder matching your Linux distribution/version.".into());
        session.set_q_message(SharedString::new());
        session.set_q_layout(dialog::layout_kind(&all));
        session.set_q_cancel_text(cancel.unwrap_or_default().into());
        session.set_q_filtered(ModelRc::new(VecModel::from(
            options
                .iter()
                .map(|o| StandardListViewItem::from(o.as_str()))
                .collect::<Vec<_>>(),
        )));
    }
    if form::preview("entry") {
        session.set_question(2);
        session.set_q_heading("Custom wxPython Wheel Index".into());
        session.set_q_message("Enter the URL for a custom wxPython wheel index.".into());
        session.set_q_value(
            "https://extras.wxpython.org/wxPython4/extras/linux/gtk3/ubuntu-24.04/".into(),
        );
    }
    if form::preview("password") {
        session.set_question(3);
        session.set_q_heading("Administrator rights needed".into());
        session.set_q_message("To run 'apt-get install -y libgtk-3-dev', the installer needs sudo. Enter the password of 'abc'.".into());
        session.set_q_ok_text("Continue".into());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn non_ascii_where_the_time_stamp_would_be_is_output() {
        let line = classify("abcd-ef-gh ij:kl:m\u{20ac}xyz - text").unwrap();
        assert_eq!(line.kind, 0);
        assert!(classify("1234-ab-cd ef:gh:\u{e9}\u{e9} - x").is_some());
    }

    #[test]
    fn finds_child_processes() {
        assert_eq!(parent_in_stat("42 (a b) c) S 7 42 42 0"), Some(7));
        let mut child = Command::new("sleep").arg("5").spawn().unwrap();
        let me = std::process::id() as i32;
        assert!(descendants(me, -1).contains(&(child.id() as i32)));
        assert!(!descendants(me, child.id() as i32).contains(&(child.id() as i32)));
        let _ = child.kill();
        let _ = child.wait();
    }

    #[test]
    fn log_lines_become_messages_or_output() {
        let line = classify("2026-12-06 10:00:09 - INFO: Installing PsychoPy ...").unwrap();
        assert_eq!(
            (line.text.as_str(), line.kind),
            ("10:00:09  Installing PsychoPy ...", 2)
        );
        assert_eq!(message_text(&line), "Installing PsychoPy ...");
        let line = classify("2026-12-06 10:00:09 - ERROR: Failed.").unwrap();
        assert_eq!(
            (line.text.as_str(), line.kind),
            ("10:00:09  ERROR: Failed.", 5)
        );
        assert_eq!(message_text(&line), "Failed.");
        assert_eq!(classify("2026-12-06 10:00:09 - Done.").unwrap().kind, 1);
        assert_eq!(classify("Reading package lists...").unwrap().kind, 0);
        assert!(classify("   ").is_none());
    }

    #[test]
    fn copied_logs_are_plain_lines() {
        let lines = ["2026-12-06 10:00:09 - INFO: One", "output"]
            .iter()
            .filter_map(|l| classify(l))
            .collect::<Vec<_>>();
        assert_eq!(log_text(lines.into_iter()), "10:00:09  One\noutput\n");
    }

    #[test]
    fn terminal_codes_and_overwritten_progress_go() {
        assert_eq!(clean_line("\u{1b}[32mgreen\u{1b}[0m"), "green");
        assert_eq!(clean_line("10%\r50%\r100%"), "100%");
        assert_eq!(clean_line("done\r   "), "done");
        assert_eq!(clean_line("\u{1b}]0;title\u{7}text"), "text");
    }

    #[test]
    fn the_log_is_followed_across_a_move() {
        let dir = std::env::temp_dir().join(format!("psychopy_gui_log_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let first = dir.join("a.log");
        std::fs::write(&first, "one\ntwo\npar").unwrap();
        let mut log = LogFollower::default();
        log.follow(first.clone());
        assert_eq!(log.read_lines(), ["one", "two"]);
        // Moved (copied) and grown meanwhile.
        let second = dir.join("b.log");
        std::fs::write(&second, "one\ntwo\npartial\nthree\n").unwrap();
        std::fs::remove_file(&first).unwrap();
        log.follow(second);
        assert_eq!(log.read_lines(), ["partial", "three"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn requests_travel_over_the_socket() {
        let dir = std::env::temp_dir().join(format!("psychopy_gui_sock_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("socket");
        let listener = UnixListener::bind(&path).unwrap();
        let server = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut bytes = Vec::new();
            stream.read_to_end(&mut bytes).unwrap();
            assert_eq!(bytes, b"choose\0Proceed?\0Yes\0No\0");
            reply(stream, ANSWERED, b"Yes");
        });
        let answer = exchange(
            &path,
            &[
                "choose".into(),
                "Proceed?".into(),
                "Yes".into(),
                "No".into(),
            ],
        )
        .unwrap();
        assert_eq!(answer, b"\0Yes");
        server.join().unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn durations_read_naturally() {
        assert_eq!(duration_text(Duration::from_secs(42)), "42 s");
        assert_eq!(duration_text(Duration::from_secs(372)), "6 min 12 s");
        assert_eq!(duration_text(Duration::from_secs(3700)), "1 h 1 min");
    }
}
