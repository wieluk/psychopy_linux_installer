//! The form: the installer's defaults, live checks and command, and version lists loaded in the background.

use std::cell::RefCell;
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::thread;

use slint::{ComponentHandle, Model, ModelRc, SharedString, VecModel, Weak};

use crate::fetch::{self, PypiInfo};
use crate::location;
use crate::model::{self, Facts, Form, Level, Note, Prebuilt, Section, WxSource};
use crate::protocol::{self, Context};
use crate::uninstall::{self, Installation};
use crate::versions;
use crate::{FormWindow, InstallItem, NoteItem, UserItem};

const OTHER: &str = "Other…";
const SUDO_MODES: [&str; 5] = ["ask", "auto", "error", "continue", "force"];
const LOG_LEVELS: [&str; 4] = ["debug", "info", "warning", "error"];

#[derive(Clone, Copy, PartialEq, Eq)]
enum Field {
    Psychopy,
    App,
    Python,
    Wx,
    Studio,
    WxIndex,
}

type PrebuiltKey = (String, String, String, bool);

struct State {
    ctx: Context,
    cwd: PathBuf,
    facts: Facts,
    psychopy: Option<PypiInfo>,
    app: Option<PypiInfo>,
    wx: Option<PypiInfo>,
    studio_versions: Vec<String>,
    extras_folders: Vec<String>,
    studio_requested: bool,
    extras_requested: bool,
    users: Rc<VecModel<UserItem>>,
    /// wxPython follows the Python version's default until the user picks one.
    wx_follows_python: bool,
    last_python: String,
    last_wx: String,
    /// What the last wheel index and prebuilt-wheel checks were for.
    wheel_checked: Option<(String, String, String)>,
    prebuilt_checked: Option<PrebuiltKey>,
    pending: usize,
    problems: Vec<String>,
    last_preview: String,
    /// The Uninstall view's folder as last scanned, and what was found there.
    uninstall_base: Option<String>,
    installs: Vec<Installation>,
    /// The names of the ticked installations.
    ticked: HashSet<String>,
}

thread_local! {
    static STATE: RefCell<Option<State>> = const { RefCell::new(None) };
}

fn with_state<R>(f: impl FnOnce(&mut State) -> R) -> Option<R> {
    STATE.with(|cell| cell.borrow_mut().as_mut().map(f))
}

fn strings_model(items: &[String]) -> ModelRc<SharedString> {
    ModelRc::new(VecModel::from(
        items.iter().map(SharedString::from).collect::<Vec<_>>(),
    ))
}

/// Each dropdown's entries, chosen index and "Other…" text.
macro_rules! choices {
    ($($field:ident: $gm:ident $gi:ident $gc:ident, $sm:ident $si:ident $sc:ident;)*) => {
        fn get_choice(ui: &FormWindow, field: Field) -> (ModelRc<SharedString>, i32, SharedString) {
            match field {
                $(Field::$field => (ui.$gm(), ui.$gi(), ui.$gc()),)*
            }
        }

        fn set_choice_parts(ui: &FormWindow, field: Field, model: ModelRc<SharedString>, index: i32, custom: SharedString) {
            match field {
                $(Field::$field => {
                    ui.$sm(model);
                    ui.$si(index);
                    ui.$sc(custom);
                })*
            }
        }
    };
}

choices! {
    Psychopy: get_psychopy_model get_psychopy_index get_psychopy_custom, set_psychopy_model set_psychopy_index set_psychopy_custom;
    App: get_app_model get_app_index get_app_custom, set_app_model set_app_index set_app_custom;
    Python: get_python_model get_python_index get_python_custom, set_python_model set_python_index set_python_custom;
    Wx: get_wx_model get_wx_index get_wx_custom, set_wx_model set_wx_index set_wx_custom;
    Studio: get_studio_model get_studio_index get_studio_custom, set_studio_model set_studio_index set_studio_custom;
    WxIndex: get_wxindex_model get_wxindex_index get_wxindex_custom, set_wxindex_model set_wxindex_index set_wxindex_custom;
}

/// "latest (2026.2.5)" says which release 'latest' is; the option's value stays 'latest'.
fn latest_label(latest: &Option<String>) -> String {
    match latest {
        Some(version) => format!("latest ({version})"),
        None => "latest".to_string(),
    }
}

/// The value a dropdown entry stands for.
fn entry_value(entry: &str) -> &str {
    if entry.starts_with("latest (") && entry.ends_with(')') {
        "latest"
    } else {
        entry
    }
}

/// The dropdown's entry, or the typed text when "Other…" is chosen.
fn choice_value(ui: &FormWindow, field: Field) -> String {
    let (model, index, custom) = get_choice(ui, field);
    let entry = usize::try_from(index)
        .ok()
        .and_then(|i| model.row_data(i))
        .unwrap_or_default();
    if entry == OTHER {
        custom.trim().to_string()
    } else {
        entry_value(&entry).to_string()
    }
}

/// Replaces a dropdown's entries and keeps `value` chosen, through "Other…" if it isn't listed.
fn set_choice(ui: &FormWindow, field: Field, items: &[String], value: &str) {
    let mut entries: Vec<String> = Vec::with_capacity(items.len() + 1);
    for item in items {
        if !entries.contains(item) {
            entries.push(item.clone());
        }
    }
    entries.push(OTHER.to_string());
    let (index, custom) = match entries.iter().position(|e| entry_value(e) == value) {
        Some(i) if entries[i] != OTHER => (i, String::new()),
        _ if value.is_empty() => (0, String::new()),
        _ => (entries.len() - 1, value.to_string()),
    };
    set_choice_parts(
        ui,
        field,
        strings_model(&entries),
        index as i32,
        custom.into(),
    );
}

/// How many release series the dropdowns list; any other version goes under "Other…".
const PSYCHOPY_SERIES: usize = 5;
const OTHER_SERIES: usize = 3;

/// 'latest' and the newest release of each of the last few series.
fn latest_entries(latest: &Option<String>, versions: &[String], series: usize) -> Vec<String> {
    let mut entries = vec![latest_label(latest)];
    entries.extend(versions::recent_series(versions, series));
    entries
}

fn info_versions(info: &Option<PypiInfo>) -> &[String] {
    info.as_ref().map_or_default(|i| i.versions.as_slice())
}

fn psychopy_entries(st: &State) -> Vec<String> {
    let mut entries = latest_entries(
        &st.facts.psychopy_latest,
        info_versions(&st.psychopy),
        PSYCHOPY_SERIES,
    );
    entries.push("git".to_string());
    entries
}

fn app_entries(st: &State) -> Vec<String> {
    latest_entries(&st.facts.app_latest, info_versions(&st.app), OTHER_SERIES)
}

/// The default first, then the other tested minors; a patch release goes under "Other…".
fn python_entries(st: &State) -> Vec<String> {
    let default = st.ctx.default_of("PYTHON_VERSION").to_string();
    let mut entries = vec![default.clone()];
    for minor in (8..=st.ctx.python_max_tested_minor).rev() {
        let version = format!("3.{minor}");
        if version != default {
            entries.push(version);
        }
    }
    entries
}

/// The Python version's default first; Python 3.8/3.9 only get wxPython versions with wheels for them.
fn wx_entries(st: &State, python: &str) -> Vec<String> {
    let default = model::default_wx(&st.ctx, python);
    let mut entries = vec![default.clone()];
    if let Some(info) = &st.wx {
        let legacy = versions::is_legacy_python(python);
        let usable: Vec<String> = info
            .versions
            .iter()
            .filter(|v| {
                **v != default && (!legacy || !versions::is_greater(v, &st.ctx.wx_legacy_version))
            })
            .cloned()
            .collect();
        entries.extend(versions::recent_series(&usable, OTHER_SERIES));
    }
    entries
}

fn studio_entries(st: &State) -> Vec<String> {
    latest_entries(&st.facts.studio_latest, &st.studio_versions, OTHER_SERIES)
}

/// The extras.wxpython.org folder for this system, as suggested_wxpython_wheel_url picks it.
fn suggested_extras_folder(folders: &[String]) -> Option<String> {
    let os_release = std::fs::read_to_string("/etc/os-release").unwrap_or_default();
    let field = |name: &str| {
        os_release.lines().find_map(|line| {
            line.strip_prefix(&format!("{name}="))
                .map(|v| v.trim_matches(|c| c == '"' || c == '\'').to_string())
        })
    };
    let ubuntu = |codename: &str| match codename {
        "focal" => Some("20.04"),
        "jammy" => Some("22.04"),
        "noble" => Some("24.04"),
        "resolute" => Some("26.04"),
        _ => None,
    };
    let mut candidates = Vec::new();
    if let (Some(id), Some(version)) = (field("ID"), field("VERSION_ID")) {
        candidates.push(format!("{id}-{version}"));
    }
    if let Some(release) = field("UBUNTU_CODENAME").as_deref().and_then(ubuntu) {
        candidates.push(format!("ubuntu-{release}"));
    }
    candidates.into_iter().find(|c| folders.contains(c))
}

fn wx_index_value(ui: &FormWindow, extras_url: &str) -> String {
    let (model, index, custom) = get_choice(ui, Field::WxIndex);
    match usize::try_from(index).ok().and_then(|i| model.row_data(i)) {
        Some(entry) if entry == OTHER => custom.trim().to_string(),
        Some(entry) if !entry.is_empty() => format!("{extras_url}/{entry}/"),
        _ => String::new(),
    }
}

fn read_form(ui: &FormWindow, st: &State) -> Form {
    let users: Vec<String> = st
        .users
        .iter()
        .filter(|u| u.checked)
        .map(|u| u.name.to_string())
        .collect();
    Form {
        studio: ui.get_studio(),
        psychopy_version: choice_value(ui, Field::Psychopy),
        app_version: choice_value(ui, Field::App),
        python_version: choice_value(ui, Field::Python),
        wx_version: choice_value(ui, Field::Wx),
        studio_version: choice_value(ui, Field::Studio),
        install_dir: ui.get_install_dir().to_string(),
        venv_name: ui.get_venv_name().to_string(),
        all_users: ui.get_all_users(),
        users,
        shortcut_psychopy: ui.get_shortcut_psychopy(),
        shortcut_builder: ui.get_shortcut_builder(),
        shortcut_coder: ui.get_shortcut_coder(),
        add_to_path: ui.get_add_to_path(),
        install_fonts: ui.get_install_fonts(),
        remove_settings: ui.get_remove_settings(),
        force_overwrite: ui.get_force_overwrite(),
        additional_packages: ui.get_additional_packages().to_string(),
        requirements_file: ui.get_requirements_file().to_string(),
        wx_source: match ui.get_wx_source() {
            1 => WxSource::Index,
            2 => WxSource::Build,
            _ => WxSource::Auto,
        },
        wx_index: wx_index_value(ui, &st.ctx.wx_extras_url),
        cleanup: ui.get_cleanup(),
        sudo_mode: SUDO_MODES
            .get(ui.get_sudo_index() as usize)
            .unwrap_or(&"ask")
            .to_string(),
        non_interactive: ui.get_non_interactive(),
        log_level: LOG_LEVELS
            .get(ui.get_log_index() as usize)
            .unwrap_or(&"info")
            .to_string(),
    }
}

fn notes_model(notes: &[Note], section: Section) -> ModelRc<NoteItem> {
    let items: Vec<NoteItem> = notes
        .iter()
        .filter(|n| n.section == section)
        .map(|n| NoteItem {
            level: match n.level {
                Level::Info => 0,
                Level::Warning => 1,
                Level::Error => 2,
            },
            text: n.text.clone().into(),
        })
        .collect();
    ModelRc::new(VecModel::from(items))
}

fn status_text(st: &State) -> String {
    if st.pending > 0 {
        "Loading version lists…".to_string()
    } else if !st.problems.is_empty() {
        format!(
            "Couldn't load everything ({}). You can still type versions under 'Other…'.",
            st.problems.join("; ")
        )
    } else {
        String::new()
    }
}

/// The command line below the form; a new one can be copied again.
fn show_command(ui: &FormWindow, st: &mut State, command: String) {
    if command != st.last_preview {
        ui.set_copied(false);
        st.last_preview = command.clone();
    }
    ui.set_command_preview(command.into());
}

/// The installations the Uninstall view would remove: the ticked ones that can be.
fn chosen_installations(st: &State) -> Vec<&Installation> {
    st.installs
        .iter()
        .filter(|i| i.removable && st.ticked.contains(&i.name))
        .collect()
}

fn install_items(st: &State) -> ModelRc<InstallItem> {
    let items: Vec<InstallItem> = st
        .installs
        .iter()
        .map(|i| InstallItem {
            name: i.name.clone().into(),
            detail: i.detail.clone().into(),
            removable: i.removable,
            checked: i.removable && st.ticked.contains(&i.name),
        })
        .collect();
    ModelRc::new(VecModel::from(items))
}

/// The Uninstall view's list (rescanned when the folder changes), command and whether it can start.
fn refresh_uninstall(ui: &FormWindow, st: &mut State) {
    let dir = ui.get_uninstall_dir().to_string();
    let base =
        (!dir.trim().is_empty()).then(|| model::resolve_install_dir(&dir, &st.ctx.home, &st.cwd));
    if st.uninstall_base != base {
        st.installs = base.as_deref().map_or_default(uninstall::find);
        st.uninstall_base = base;
        // A new folder starts without ticks; the only one that can go is ticked for the user.
        st.ticked.clear();
        let removable: Vec<&Installation> = st.installs.iter().filter(|i| i.removable).collect();
        if removable.len() == 1 {
            st.ticked.insert(removable[0].name.clone());
        }
        ui.set_installs(install_items(st));
    }

    let everything = ui.get_remove_everything();
    let chosen = chosen_installations(st);
    let preview = chosen
        .iter()
        .map(|i| protocol::shell_line(uninstall::command(&i.path, everything)))
        .collect::<Vec<_>>()
        .join(" && ");
    let target = match chosen.as_slice() {
        [] => String::new(),
        [one] => one.path.clone(),
        several => format!(
            "{} installations in {}",
            several.len(),
            st.uninstall_base.as_deref().unwrap_or_default()
        ),
    };
    let ready = !chosen.is_empty();
    // Nothing ticked yet is not an error: the button just waits.
    let problem = if ready || st.installs.iter().any(|i| i.removable) {
        String::new()
    } else if dir.trim().is_empty() {
        "Enter the folder the installations are in.".to_string()
    } else {
        "There is no installation in this folder that can be removed.".to_string()
    };
    show_command(ui, st, preview);
    ui.set_target_path(target.into());
    ui.set_can_install(ready);
    ui.set_first_error(problem.into());
    ui.set_status_text(SharedString::new());
}

/// Recomputes everything that depends on the choices; called after every change.
fn refresh(ui: &FormWindow) {
    if ui.get_uninstall_mode() {
        with_state(|st| refresh_uninstall(ui, st));
        return;
    }
    let follow_up = with_state(|st| {
        // wxPython follows the Python version until the user picks one of their own.
        let python = choice_value(ui, Field::Python);
        let wx = choice_value(ui, Field::Wx);
        if python != st.last_python {
            let entries = wx_entries(st, &python);
            let keep = if st.wx_follows_python {
                model::default_wx(&st.ctx, &python)
            } else {
                wx.clone()
            };
            set_choice(ui, Field::Wx, &entries, &keep);
            st.last_python = python.clone();
            st.last_wx = keep;
        } else if wx != st.last_wx {
            st.wx_follows_python = wx == model::default_wx(&st.ctx, &python);
            st.last_wx = wx;
        }

        let form = read_form(ui, st);
        let base = model::resolve_install_dir(&form.install_dir, &st.ctx.home, &st.cwd);
        if !form.install_dir.trim().is_empty()
            && st.facts.location.as_ref().is_none_or(|l| l.base != base)
        {
            st.facts.location = Some(location::inspect(&base));
        }
        let review = model::review(&form, &st.facts, &st.ctx, &st.cwd);

        // Without a file of its own (the window program, curl | bash) the command downloads this release again.
        let installer = if st.ctx.installer.is_empty() {
            format!(
                "bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/download/v{}/psychopy_linux_installer)",
                st.ctx.script_version
            )
        } else {
            protocol::shell_quote(&st.ctx.installer)
        };
        let command = format!("{installer} {}", protocol::shell_line(&review.args));
        show_command(ui, st, command.trim_end().to_string());
        ui.set_target_path(review.target_path.clone().into());
        ui.set_target_exists(review.target_exists);
        ui.set_venv_placeholder(review.default_venv_name.clone().into());
        ui.set_show_app_version(review.shows_app_version);
        ui.set_advanced_changed(review.advanced_changed);
        ui.set_app_notes(notes_model(&review.notes, Section::App));
        ui.set_version_notes(notes_model(&review.notes, Section::Versions));
        ui.set_location_notes(notes_model(&review.notes, Section::Location));
        ui.set_users_notes(notes_model(&review.notes, Section::Users));
        ui.set_advanced_notes(notes_model(&review.notes, Section::Advanced));
        ui.set_first_error(
            review
                .first_error()
                .map_or_default(|n| n.text.clone())
                .into(),
        );
        ui.set_can_install(review.first_error().is_none());
        ui.set_status_text(status_text(st).into());

        // Work that needs the network, started on first need.
        let mut jobs = Vec::new();
        if form.studio && !st.studio_requested {
            st.studio_requested = true;
            jobs.push(Job::Studio);
        }
        // A typed PsychoPy version that isn't on PyPI may still be a GitHub tag.
        let psychopy = form.psychopy_version.as_str();
        if !form.studio
            && !matches!(psychopy, "latest" | "git" | "")
            && st
                .facts
                .psychopy_versions
                .as_ref()
                .is_some_and(|known| !known.contains(psychopy))
            && !st.facts.psychopy_tags.contains_key(psychopy)
        {
            st.facts.psychopy_tags.insert(psychopy.to_string(), None);
            jobs.push(Job::Tag(psychopy.to_string()));
        }
        // Where wxPython would come from, so the form can say whether it gets built.
        let wx_known = st
            .facts
            .wx_versions
            .as_ref()
            .is_none_or(|known| known.contains(&form.wx_version));
        if !form.studio
            && form.wx_source == WxSource::Auto
            && form.wx_version != "git"
            && wx_known
            && versions::python_minor(&form.python_version).is_some()
        {
            let base = model::resolve_install_dir(&form.install_dir, &st.ctx.home, &st.cwd);
            let local_dir = if st.ctx.os_version.is_empty() {
                String::new()
            } else {
                format!(
                    "{}/.uv/wxpython-wheels/{}",
                    base.trim_end_matches('/'),
                    st.ctx.os_version
                )
            };
            let key: PrebuiltKey = (
                form.wx_version.clone(),
                form.python_version.clone(),
                local_dir.clone(),
                st.wx.is_some(),
            );
            if st.prebuilt_checked.as_ref() != Some(&key) {
                st.prebuilt_checked = Some(key.clone());
                st.facts.wx_prebuilt = Prebuilt::Checking;
                let sources = fetch::WheelSources {
                    local_dir,
                    pypi_wheels: st
                        .wx
                        .as_ref()
                        .and_then(|info| info.linux_wheels.get(&form.wx_version).cloned())
                        .unwrap_or_default(),
                    extras_page: if st.ctx.extras_folder.is_empty() {
                        String::new()
                    } else {
                        format!("{}/{}/", st.ctx.wx_extras_url, st.ctx.extras_folder)
                    },
                    wheel_pages: st.ctx.wheel_pages.clone(),
                };
                jobs.push(Job::Prebuilt(key, sources, st.ctx.arch.clone()));
            }
        }
        if !form.studio && form.wx_source == WxSource::Index {
            if !st.extras_requested {
                st.extras_requested = true;
                jobs.push(Job::Extras(st.ctx.wx_extras_url.clone()));
            }
            let key = (
                form.wx_index.clone(),
                form.wx_version.clone(),
                form.python_version.clone(),
            );
            if !form.wx_index.is_empty() && st.wheel_checked.as_ref() != Some(&key) {
                st.wheel_checked = Some(key.clone());
                st.facts.wx_index_has_wheel = None;
                jobs.push(Job::Wheel(key, st.ctx.arch.clone()));
            }
        }
        (jobs, review.args)
    });
    if let Some((jobs, _)) = follow_up
        && !jobs.is_empty()
    {
        for job in jobs {
            start(ui, job);
        }
        // Shows "checking…" at once.
        refresh(ui);
    }
}

enum Job {
    Pypi(&'static str),
    Python(u64),
    Studio,
    Extras(String),
    Wheel((String, String, String), String),
    Tag(String),
    Prebuilt(PrebuiltKey, fetch::WheelSources, String),
}

enum Answer {
    Pypi(&'static str, Result<PypiInfo, String>),
    Python(Result<Vec<String>, String>),
    Studio(Result<Vec<String>, String>),
    Extras(Result<Vec<String>, String>),
    Wheel((String, String, String), Option<bool>),
    Tag(String, Option<bool>),
    Prebuilt(PrebuiltKey, Option<String>),
}

fn start(ui: &FormWindow, job: Job) {
    // Only the version lists count as "loading"; the checks show their own notes.
    let counts = matches!(
        job,
        Job::Pypi(_) | Job::Python(_) | Job::Studio | Job::Extras(_)
    );
    if counts {
        with_state(|st| st.pending += 1);
        ui.set_status_text("Loading version lists…".into());
    }
    let weak = ui.as_weak();
    thread::spawn(move || {
        let answer = match job {
            Job::Pypi(package) => Answer::Pypi(package, fetch::pypi(package)),
            Job::Python(max_minor) => Answer::Python(fetch::python_versions(max_minor)),
            Job::Studio => Answer::Studio(fetch::studio_versions()),
            Job::Extras(url) => Answer::Extras(fetch::extras_folders(&url)),
            Job::Wheel(key, arch) => {
                let has = fetch::index_has_wheel(&key.0, &key.1, &key.2, &arch);
                Answer::Wheel(key, has)
            }
            Job::Tag(version) => {
                let exists = fetch::psychopy_tag_exists(&version);
                Answer::Tag(version, exists)
            }
            Job::Prebuilt(key, sources, arch) => {
                let found = fetch::find_prebuilt_wx(&sources, &key.0, &key.1, &arch);
                Answer::Prebuilt(key, found)
            }
        };
        let _ = slint::invoke_from_event_loop(move || apply(weak, answer, counts));
    });
}

fn apply(weak: Weak<FormWindow>, answer: Answer, counted: bool) {
    let Some(ui) = weak.upgrade() else { return };
    with_state(|st| {
        if counted {
            st.pending = st.pending.saturating_sub(1);
        }
        let mut problem = |what: &str, e: String| st.problems.push(format!("{what}: {e}"));
        match answer {
            Answer::Pypi("psychopy", Ok(info)) => {
                let current = choice_value(&ui, Field::Psychopy);
                st.facts.psychopy_latest = Some(info.latest.clone()).filter(|v| !v.is_empty());
                st.facts.psychopy_requires = info.requires_python.clone();
                st.facts.psychopy_versions = Some(info.versions.iter().cloned().collect());
                st.psychopy = Some(info);
                set_choice(&ui, Field::Psychopy, &psychopy_entries(st), &current);
            }
            Answer::Pypi("psychopy-app", Ok(info)) => {
                let current = choice_value(&ui, Field::App);
                st.facts.app_latest = Some(info.latest.clone()).filter(|v| !v.is_empty());
                st.facts.app_requires = info.requires_python.clone();
                st.facts.app_versions = Some(info.versions.iter().cloned().collect());
                st.app = Some(info);
                set_choice(&ui, Field::App, &app_entries(st), &current);
            }
            Answer::Pypi(_, Ok(info)) => {
                let current = choice_value(&ui, Field::Wx);
                st.facts.wx_versions = Some(info.versions.iter().cloned().collect());
                st.wx = Some(info);
                let python = choice_value(&ui, Field::Python);
                set_choice(&ui, Field::Wx, &wx_entries(st, &python), &current);
            }
            Answer::Pypi(package, Err(e)) => problem(&format!("PyPI {package}"), e),
            Answer::Python(Ok(patches)) => {
                st.facts.python_patches = Some(patches.into_iter().collect());
            }
            Answer::Python(Err(e)) => problem("python.org", e),
            Answer::Studio(Ok(found)) => {
                let current = choice_value(&ui, Field::Studio);
                st.facts.studio_latest = found.first().cloned();
                st.facts.studio_versions = Some(found.iter().cloned().collect());
                st.studio_versions = found;
                set_choice(&ui, Field::Studio, &studio_entries(st), &current);
            }
            Answer::Studio(Err(e)) => problem("GitHub", e),
            Answer::Extras(Ok(folders)) => {
                let current = choice_value(&ui, Field::WxIndex);
                let keep = if current.is_empty() {
                    suggested_extras_folder(&folders).unwrap_or_default()
                } else {
                    current
                };
                st.extras_folders = folders;
                let (model, index, custom) = get_choice(&ui, Field::WxIndex);
                let other_chosen = usize::try_from(index)
                    .ok()
                    .and_then(|i| model.row_data(i))
                    .is_some_and(|e| e == OTHER);
                // An empty "Other…" is only the starting state, so the suggestion wins.
                if other_chosen && !custom.trim().is_empty() {
                    set_choice(&ui, Field::WxIndex, &st.extras_folders.clone(), &custom);
                    ui.set_wxindex_index(st.extras_folders.len() as i32);
                } else {
                    set_choice(&ui, Field::WxIndex, &st.extras_folders.clone(), &keep);
                }
            }
            Answer::Extras(Err(e)) => problem("extras.wxpython.org", e),
            Answer::Wheel(key, has) => {
                if st.wheel_checked.as_ref() == Some(&key) {
                    st.facts.wx_index_has_wheel = has;
                }
            }
            Answer::Tag(version, exists) => {
                st.facts.psychopy_tags.insert(version, exists);
            }
            Answer::Prebuilt(key, found) => {
                // Only the answer for the current choice counts; an older one may arrive late.
                if st.prebuilt_checked.as_ref() == Some(&key) {
                    st.facts.wx_prebuilt = match found {
                        Some(source) => Prebuilt::From(source),
                        None => Prebuilt::Missing,
                    };
                }
            }
        }
    });
    refresh(&ui);
}

/// The desktop portal's file chooser needs a session bus; without one the paths are typed.
pub(crate) fn portal_possible() -> bool {
    std::env::var_os("DBUS_SESSION_BUS_ADDRESS").is_some()
        || std::env::var_os("XDG_RUNTIME_DIR")
            .is_some_and(|dir| Path::new(&dir).join("bus").exists())
}

/// Opens the desktop's file chooser at the nearest existing folder of `current` and passes on the pick.
pub(crate) fn browse(
    ui: &FormWindow,
    folder: bool,
    current: &str,
    apply: impl FnOnce(&FormWindow, String) + Send + 'static,
) {
    let start = if current.trim().is_empty() {
        with_state(|st| st.ctx.home.clone()).unwrap_or_default()
    } else {
        location::existing_ancestor(Path::new(current.trim()))
            .to_string_lossy()
            .to_string()
    };
    let weak = ui.as_weak();
    thread::spawn(move || {
        let mut dialog = rfd::FileDialog::new().set_title(if folder {
            "Choose a folder"
        } else {
            "Choose a file"
        });
        if Path::new(&start).is_dir() {
            dialog = dialog.set_directory(&start);
        }
        let picked = if folder {
            dialog.pick_folder()
        } else {
            dialog.add_filter("Requirements", &["txt"]).pick_file()
        };
        if let Some(path) = picked {
            let path = path.to_string_lossy().to_string();
            let _ = weak.upgrade_in_event_loop(move |ui| {
                apply(&ui, path);
                refresh(&ui);
            });
        }
    });
}

/// Whether a CI preview state such as 'dark' or 'progress' was asked for.
pub fn preview(name: &str) -> bool {
    with_state(|st| st.ctx.preview.iter().any(|p| p == name)).unwrap_or(false)
}

/// The arguments the form stands for, or None while it has errors.
pub fn chosen_args(ui: &FormWindow) -> Option<Vec<String>> {
    refresh(ui);
    if !ui.get_can_install() {
        return None;
    }
    if ui.get_uninstall_mode() {
        return with_state(|st| {
            let paths: Vec<&str> = chosen_installations(st)
                .iter()
                .map(|i| i.path.as_str())
                .collect();
            uninstall::args(&paths, ui.get_remove_everything())
        });
    }
    with_state(|st| {
        let form = read_form(ui, st);
        model::review(&form, &st.facts, &st.ctx, &st.cwd).args
    })
}

/// Fits 1024x768 screens; a 'tall' preview shows the whole page.
pub fn set_size(ui: &FormWindow) {
    ui.window().set_size(slint::LogicalSize::new(
        960.0,
        if preview("tall") { 1900.0 } else { 720.0 },
    ));
}

/// The form, filled in; the caller decides what Install, Cancel and closing do.
pub fn build(ctx: Context) -> Result<FormWindow, slint::PlatformError> {
    let ui = FormWindow::new()?;
    let form = Form::new(&ctx);

    let users = Rc::new(VecModel::from(
        ctx.users
            .iter()
            .map(|name| UserItem {
                name: name.into(),
                checked: form.users.contains(name),
            })
            .collect::<Vec<_>>(),
    ));
    ui.set_users(ModelRc::from(users.clone()));

    let state = State {
        cwd: std::env::current_dir().unwrap_or_else(|_| PathBuf::from("/")),
        facts: Facts {
            os_name: ctx.os_name.clone(),
            root: location::is_root(),
            ..Facts::default()
        },
        psychopy: None,
        app: None,
        wx: None,
        studio_versions: Vec::new(),
        extras_folders: Vec::new(),
        studio_requested: false,
        extras_requested: false,
        users,
        wx_follows_python: true,
        last_python: form.python_version.clone(),
        last_wx: form.wx_version.clone(),
        wheel_checked: None,
        prebuilt_checked: None,
        pending: 0,
        problems: Vec::new(),
        last_preview: String::new(),
        uninstall_base: None,
        installs: Vec::new(),
        ticked: HashSet::new(),
        ctx,
    };

    ui.set_version(state.ctx.script_version.clone().into());
    ui.set_studio(form.studio);
    set_choice(
        &ui,
        Field::Psychopy,
        &psychopy_entries(&state),
        &form.psychopy_version,
    );
    set_choice(&ui, Field::App, &app_entries(&state), &form.app_version);
    set_choice(
        &ui,
        Field::Python,
        &python_entries(&state),
        &form.python_version,
    );
    set_choice(
        &ui,
        Field::Wx,
        &wx_entries(&state, &form.python_version),
        &form.wx_version,
    );
    set_choice(
        &ui,
        Field::Studio,
        &studio_entries(&state),
        &form.studio_version,
    );
    set_choice(&ui, Field::WxIndex, &[], "");
    ui.set_install_dir(form.install_dir.clone().into());
    ui.set_uninstall_dir(form.install_dir.clone().into());
    ui.set_uninstall_mode(state.ctx.preview.iter().any(|p| p == "uninstall"));
    ui.set_venv_name(form.venv_name.clone().into());
    ui.set_all_users(form.all_users);
    ui.set_shortcut_psychopy(form.shortcut_psychopy);
    ui.set_shortcut_builder(form.shortcut_builder);
    ui.set_shortcut_coder(form.shortcut_coder);
    ui.set_add_to_path(form.add_to_path);
    ui.set_install_fonts(form.install_fonts);
    ui.set_remove_settings(form.remove_settings);
    ui.set_force_overwrite(form.force_overwrite);
    ui.set_additional_packages(form.additional_packages.clone().into());
    ui.set_cleanup(form.cleanup);
    ui.set_sudo_index(
        SUDO_MODES
            .iter()
            .position(|m| *m == form.sudo_mode)
            .unwrap_or(0) as i32,
    );
    ui.set_non_interactive(form.non_interactive);
    ui.set_log_index(
        LOG_LEVELS
            .iter()
            .position(|l| *l == form.log_level)
            .unwrap_or(1) as i32,
    );
    ui.set_browse_available(portal_possible());
    ui.set_advanced_open(state.ctx.preview.iter().any(|p| p == "advanced"));
    if state.ctx.preview.iter().any(|p| p == "dark") {
        ui.global::<crate::Palette>()
            .set_color_scheme(slint::language::ColorScheme::Dark);
    }

    let max_minor = state.ctx.python_max_tested_minor;
    STATE.with(|cell| *cell.borrow_mut() = Some(state));

    ui.on_changed(with_ui!(&ui, |ui| refresh(&ui)));
    ui.on_user_toggled(with_ui!(&ui, |ui, index, checked| {
        with_state(|st| {
            if let Some(mut row) = st.users.row_data(index as usize) {
                row.checked = checked;
                st.users.set_row_data(index as usize, row);
            }
        });
        refresh(&ui);
    }));
    ui.on_browse_install_dir(with_ui!(&ui, |ui| {
        browse(&ui, true, &ui.get_install_dir(), |ui, path| {
            ui.set_install_dir(path.into())
        })
    }));
    ui.on_install_toggled(with_ui!(&ui, |ui, index, checked| {
        with_state(|st| {
            if let Some(name) = st.installs.get(index as usize).map(|i| i.name.clone()) {
                if checked {
                    st.ticked.insert(name);
                } else {
                    st.ticked.remove(&name);
                }
            }
            ui.set_installs(install_items(st));
        });
        refresh(&ui);
    }));
    ui.on_browse_uninstall_dir(with_ui!(&ui, |ui| {
        browse(&ui, true, &ui.get_uninstall_dir(), |ui, path| {
            ui.set_uninstall_dir(path.into())
        })
    }));
    ui.on_browse_requirements(with_ui!(&ui, |ui| {
        browse(&ui, false, &ui.get_requirements_file(), |ui, path| {
            ui.set_requirements_file(path.into())
        })
    }));
    ui.on_browse_wx_index(with_ui!(&ui, |ui| {
        browse(&ui, true, &ui.get_wxindex_custom(), |ui, path| {
            ui.set_wxindex_custom(path.into())
        })
    }));
    refresh(&ui);
    for job in [
        Job::Pypi("psychopy"),
        Job::Pypi("psychopy-app"),
        Job::Pypi("wxPython"),
        Job::Python(max_minor),
    ] {
        start(&ui, job);
    }
    Ok(ui)
}
