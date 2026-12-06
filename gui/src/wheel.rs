//! Where wxPython comes from when no automatic source has it: an extras.wxpython.org folder, another wheel
//! index, or a build; folders and the typed index are checked for a matching wheel meanwhile.
//! Request: `wheel WX PYTHON EXTRAS_URL SUGGESTED_URL SYSTEM ARCH`; the answer is the index, empty to build.

use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use slint::{ComponentHandle, Model, ModelRc, SharedString, Timer, TimerMode, VecModel, Weak};

use crate::{FormWindow, Session, WheelFolder, fetch, form};

/// Folders checked at once; extras.wxpython.org lists about thirty.
const CHECKERS: usize = 6;
/// How long typing pauses before the typed index is checked.
const TYPING_PAUSE: Duration = Duration::from_millis(500);

#[derive(Clone)]
struct Wanted {
    wx: String,
    python: String,
    arch: String,
}

impl Wanted {
    fn has_wheel(&self, index: &str) -> Option<bool> {
        fetch::index_has_wheel(index, &self.wx, &self.python, &self.arch)
    }
}

#[derive(Default)]
struct State {
    /// Counts questions, so late answers for an earlier one are dropped.
    question: u64,
    /// Counts edits, so only the newest typed index's check counts.
    typed: u64,
    wanted: Option<Wanted>,
    extras_url: String,
    suggested_url: String,
    folders: Rc<VecModel<WheelFolder>>,
    /// Folder checks still running, and whether one found a wheel.
    unchecked: usize,
    found: bool,
    pause: Option<Timer>,
}

thread_local! {
    static STATE: RefCell<State> = RefCell::new(State::default());
}

fn with_state<R>(f: impl FnOnce(&mut State) -> R) -> R {
    STATE.with(|cell| f(&mut cell.borrow_mut()))
}

/// Sets the question up and starts loading the folders; returns its heading and message.
pub fn open(ui: &FormWindow, fields: &[String]) -> (String, String) {
    let field = |i: usize| fields.get(i).cloned().unwrap_or_default();
    let wanted = Wanted {
        wx: field(1),
        python: field(2),
        arch: Some(field(6))
            .filter(|a| !a.is_empty())
            .unwrap_or_else(|| std::env::consts::ARCH.to_string()),
    };
    let extras_url = field(3).trim_end_matches('/').to_string();
    let system = field(5);
    let session = ui.global::<Session>();
    let folders = Rc::new(VecModel::<WheelFolder>::default());
    let question = with_state(|st| {
        st.question += 1;
        st.typed += 1;
        st.wanted = Some(wanted.clone());
        st.extras_url = extras_url.clone();
        st.suggested_url = field(4);
        st.folders = folders.clone();
        st.pause = None;
        st.question
    });
    session.set_w_wanted(format!("wxPython {} for Python {}", wanted.wx, wanted.python).into());
    session.set_w_extras_url(extras_url.clone().into());
    session.set_w_folders(ModelRc::from(folders));
    session.set_w_folders_state(0);
    session.set_w_none_found(false);
    session.set_w_source(0);
    session.set_w_folder(-1);
    session.set_w_custom(SharedString::new());
    session.set_w_custom_check(0);
    session.set_w_can_browse(form::portal_possible());

    let weak = ui.as_weak();
    thread::spawn(move || {
        let folders = fetch::extras_folders(&extras_url);
        let _ = slint::invoke_from_event_loop(move || show_folders(weak, question, folders));
    });

    let on = if system.is_empty() {
        String::new()
    } else {
        format!(" on {system}")
    };
    (
        "No prebuilt wxPython for this system".into(),
        format!(
            "None of the automatic sources has wxPython {} for Python {}{on}. Pick a wheel built for a \
             similar system, or build wxPython here. If a wheel doesn't load, wxPython is built from source instead.",
            wanted.wx, wanted.python
        ),
    )
}

/// This system's folder first, selected; then each folder's check starts.
fn show_folders(weak: Weak<FormWindow>, question: u64, folders: Result<Vec<String>, String>) {
    let Some(ui) = weak.upgrade() else { return };
    let Some((model, extras_url, suggested_url, wanted)) = with_state(|st| {
        (st.question == question).then(|| {
            (
                st.folders.clone(),
                st.extras_url.clone(),
                st.suggested_url.clone(),
                st.wanted.clone(),
            )
        })
    }) else {
        return;
    };
    let session = ui.global::<Session>();
    let Ok(mut names) = folders else {
        eprintln!("psychopy_linux_installer_gui: cannot list {extras_url}/");
        session.set_w_folders_state(2);
        session.set_w_source(1);
        session.set_w_custom(suggested_url.clone().into());
        check_typed(&ui, &suggested_url);
        return;
    };
    let suggested = suggested_url
        .trim_end_matches('/')
        .rsplit('/')
        .next()
        .unwrap_or_default()
        .to_string();
    if let Some(i) = names.iter().position(|n| *n == suggested) {
        let name = names.remove(i);
        names.insert(0, name);
    }
    model.set_vec(
        names
            .iter()
            .map(|name| WheelFolder {
                name: name.into(),
                state: 0,
                suggested: *name == suggested,
            })
            .collect::<Vec<_>>(),
    );
    session.set_w_folder(if names.first() == Some(&suggested) {
        0
    } else {
        -1
    });
    session.set_w_folders_state(1);
    with_state(|st| {
        st.unchecked = names.len();
        st.found = false;
    });

    let Some(wanted) = wanted else { return };
    let queue: Arc<Mutex<VecDeque<(usize, String)>>> = Arc::new(Mutex::new(
        names
            .iter()
            .enumerate()
            .map(|(i, name)| (i, format!("{extras_url}/{name}/")))
            .collect(),
    ));
    for _ in 0..CHECKERS.min(names.len()) {
        let (queue, wanted, weak) = (queue.clone(), wanted.clone(), weak.clone());
        thread::spawn(move || {
            while let Some((row, url)) = queue.lock().ok().and_then(|mut q| q.pop_front()) {
                let state = match wanted.has_wheel(&url) {
                    Some(true) => 1,
                    Some(false) => 2,
                    None => 3,
                };
                let weak = weak.clone();
                let _ = slint::invoke_from_event_loop(move || {
                    let Some(ui) = weak.upgrade() else { return };
                    let none_found = with_state(|st| {
                        if st.question != question {
                            return false;
                        }
                        if let Some(mut folder) = st.folders.row_data(row) {
                            folder.state = state;
                            st.folders.set_row_data(row, folder);
                        }
                        st.found |= state == 1;
                        st.unchecked = st.unchecked.saturating_sub(1);
                        st.unchecked == 0 && !st.found
                    });
                    // Nothing to pick: say so and preselect building.
                    if none_found {
                        let session = ui.global::<Session>();
                        session.set_w_none_found(true);
                        if session.get_w_source() == 0 {
                            session.set_w_source(2);
                        }
                    }
                });
            }
        });
    }
}

/// Checks the typed wheel index once typing pauses.
fn check_typed(ui: &FormWindow, text: &str) {
    let text = text.trim().to_string();
    let session = ui.global::<Session>();
    session.set_w_custom_check(if text.is_empty() { 0 } else { 1 });
    let Some((typed, wanted)) = with_state(|st| {
        st.typed += 1;
        st.pause = None;
        st.wanted.clone().map(|w| (st.typed, w))
    }) else {
        return;
    };
    if text.is_empty() {
        return;
    }
    let weak = ui.as_weak();
    let timer = Timer::default();
    timer.start(TimerMode::SingleShot, TYPING_PAUSE, move || {
        let (weak, text, wanted) = (weak.clone(), text.clone(), wanted.clone());
        thread::spawn(move || {
            let state = match wanted.has_wheel(&text) {
                Some(true) => 2,
                Some(false) => 3,
                None => 4,
            };
            let _ = slint::invoke_from_event_loop(move || {
                let Some(ui) = weak.upgrade() else { return };
                if with_state(|st| st.typed == typed) {
                    ui.global::<Session>().set_w_custom_check(state);
                }
            });
        });
    });
    with_state(|st| st.pause = Some(timer));
}

pub fn connect(ui: &FormWindow) {
    let session = ui.global::<Session>();
    session.on_w_custom_edited(with_ui!(ui, |ui, text| check_typed(&ui, &text)));
    session.on_w_browse(with_ui!(ui, |ui| {
        let current = ui.global::<Session>().get_w_custom();
        form::browse(&ui, true, &current, |ui, path| {
            ui.global::<Session>().set_w_custom(path.clone().into());
            check_typed(ui, &path);
        })
    }));
}

/// The question for CI previews, without the network.
pub fn preview(ui: &FormWindow) {
    let session = ui.global::<Session>();
    let folder = |name: &str, state: i32, suggested: bool| WheelFolder {
        name: name.into(),
        state,
        suggested,
    };
    session.set_question(4);
    session.set_q_heading("No prebuilt wxPython for this system".into());
    session.set_q_message("None of the automatic sources has wxPython 4.3.2 for Python 3.10 on ubuntu-25.10. Pick a wheel built for a similar system, or build wxPython here. If a wheel doesn't load, wxPython is built from source instead.".into());
    session.set_w_wanted("wxPython 4.3.2 for Python 3.10".into());
    session.set_w_extras_url("https://extras.wxpython.org/wxPython4/extras/linux/gtk3".into());
    session.set_w_folders(ModelRc::new(VecModel::from(vec![
        folder("ubuntu-24.04", 1, true),
        folder("debian-11", 2, false),
        folder("debian-12", 1, false),
        folder("fedora-40", 3, false),
        folder("ubuntu-22.04", 0, false),
    ])));
    session.set_w_folders_state(1);
    session.set_w_folder(0);
}
