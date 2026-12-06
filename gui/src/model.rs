//! The form's choices, the arguments they become, and the checks the installer would otherwise fail on later.

use std::collections::{HashMap, HashSet};
use std::path::Path;

use crate::location::{self, Location};
use crate::protocol::Context;
use crate::versions;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WxSource {
    Auto,
    Index,
    Build,
}

/// Everything the user can choose; each field is the value the installer option takes.
#[derive(Debug, Clone)]
pub struct Form {
    pub studio: bool,
    pub psychopy_version: String,
    pub app_version: String,
    pub python_version: String,
    pub wx_version: String,
    pub studio_version: String,
    pub install_dir: String,
    pub venv_name: String,
    pub all_users: bool,
    pub users: Vec<String>,
    pub shortcut_psychopy: bool,
    pub shortcut_builder: bool,
    pub shortcut_coder: bool,
    pub add_to_path: bool,
    pub install_fonts: bool,
    pub remove_settings: bool,
    pub force_overwrite: bool,
    pub additional_packages: String,
    pub requirements_file: String,
    pub wx_source: WxSource,
    pub wx_index: String,
    pub cleanup: bool,
    pub sudo_mode: String,
    pub non_interactive: bool,
    pub log_level: String,
}

/// What the network told us; every field may still be unknown.
#[derive(Debug, Clone, Default)]
pub struct Facts {
    pub psychopy_latest: Option<String>,
    pub psychopy_requires: HashMap<String, String>,
    pub app_latest: Option<String>,
    pub app_requires: HashMap<String, String>,
    pub studio_latest: Option<String>,
    /// Whether the chosen wheel index has a matching wheel: None while unknown.
    pub wx_index_has_wheel: Option<bool>,
    /// Every release of each, to check a typed version right away; None until loaded.
    pub psychopy_versions: Option<HashSet<String>>,
    pub app_versions: Option<HashSet<String>>,
    pub wx_versions: Option<HashSet<String>>,
    pub studio_versions: Option<HashSet<String>>,
    /// Python patch releases (3.x.y) on python.org for the tested minors.
    pub python_patches: Option<HashSet<String>>,
    /// PsychoPy versions not on PyPI looked up as GitHub tags: None while asking or when GitHub can't be asked.
    pub psychopy_tags: HashMap<String, Option<bool>>,
    /// Where a prebuilt wxPython for the chosen versions would come from.
    pub wx_prebuilt: Prebuilt,
    /// This system as the installer names it, e.g. ubuntu-24.04.
    pub os_name: String,
    /// The installation folder as it is now; None until looked at.
    pub location: Option<Location>,
    /// Whether the installer runs as root, which needs no sudo.
    pub root: bool,
}

/// Roughly what an installation takes, uv's cache included (it lives in the installation folder).
const CLASSIC_BYTES: u64 = 3_000_000_000;
const STUDIO_BYTES: u64 = 1_000_000_000;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub enum Prebuilt {
    #[default]
    Unknown,
    Checking,
    From(String),
    Missing,
}

/// Why a typed version isn't one of the known releases; nothing while the list isn't loaded.
fn unknown_release(known: &Option<HashSet<String>>, version: &str, what: &str) -> Option<String> {
    let known = known.as_ref()?;
    (!known.contains(version)).then(|| format!("{what} {version} doesn't exist."))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Section {
    App,
    Versions,
    Location,
    Users,
    Advanced,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Level {
    Info,
    Warning,
    Error,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Note {
    pub section: Section,
    pub level: Level,
    pub text: String,
}

/// The result of checking the form.
#[derive(Debug, Clone)]
pub struct Review {
    pub args: Vec<String>,
    pub notes: Vec<Note>,
    pub default_venv_name: String,
    pub target_path: String,
    pub target_exists: bool,
    pub shows_app_version: bool,
    pub advanced_changed: bool,
}

impl Review {
    pub fn first_error(&self) -> Option<&Note> {
        self.notes.iter().find(|n| n.level == Level::Error)
    }
}

pub const SHORTCUTS: [&str; 3] = ["psychopy", "builder", "coder"];

impl Form {
    /// The form as the installer's defaults leave it.
    pub fn new(ctx: &Context) -> Form {
        let d = |key: &str| ctx.default_of(key).to_string();
        let shortcuts = d("DESKTOP_SHORTCUTS");
        let has = |name: &str| shortcuts == "all" || shortcuts.split(',').any(|s| s.trim() == name);
        let default_user = d("TARGET_USERS");
        Form {
            studio: d("STUDIO") == "true",
            psychopy_version: d("PSYCHOPY_VERSION"),
            app_version: d("PSYCHOPY_APP_VERSION"),
            python_version: d("PYTHON_VERSION"),
            wx_version: default_wx(ctx, &d("PYTHON_VERSION")),
            studio_version: d("STUDIO_VERSION"),
            install_dir: d("INSTALL_DIR"),
            venv_name: d("VENV_NAME"),
            all_users: default_user == "*",
            users: if default_user.is_empty() || default_user == "*" {
                vec![]
            } else {
                vec![default_user]
            },
            shortcut_psychopy: has("psychopy"),
            shortcut_builder: has("builder"),
            shortcut_coder: has("coder"),
            add_to_path: d("DISABLE_PATH") != "true",
            install_fonts: d("NO_FONTS") != "true",
            remove_settings: false,
            force_overwrite: d("FORCE_OVERWRITE") == "true",
            additional_packages: d("ADDITIONAL_PACKAGES"),
            requirements_file: String::new(),
            wx_source: WxSource::Auto,
            wx_index: String::new(),
            cleanup: d("CLEANUP") == "true",
            sudo_mode: d("SUDO_MODE"),
            non_interactive: d("NON_INTERACTIVE") == "true",
            log_level: d("LOG_LEVEL"),
        }
    }
}

/// The wxPython the installer picks for a Python version when none is chosen (default_wxpython_version).
pub fn default_wx(ctx: &Context, python: &str) -> String {
    if versions::is_legacy_python(python) && !ctx.wx_legacy_version.is_empty() {
        ctx.wx_legacy_version.clone()
    } else {
        ctx.default_of("WXPYTHON_VERSION").to_string()
    }
}

/// 'latest' as far as it is known.
fn resolved(version: &str, latest: &Option<String>) -> Option<String> {
    match version {
        "latest" => latest.clone(),
        "" => None,
        v => Some(v.to_string()),
    }
}

/// The venv name the installer would choose itself.
pub fn default_venv_name(form: &Form, facts: &Facts) -> String {
    if form.studio {
        let version = resolved(&form.studio_version, &facts.studio_latest)
            .unwrap_or_else(|| form.studio_version.clone());
        format!("PsychoPy-Studio-{version}")
    } else {
        let version = resolved(&form.psychopy_version, &facts.psychopy_latest)
            .unwrap_or_else(|| form.psychopy_version.clone());
        format!("PsychoPy-{version}-Python{}", form.python_version)
    }
}

/// The venv name as the installer will get it: blanks become underscores, as the old GUI did.
pub fn clean_venv_name(name: &str) -> String {
    name.split_whitespace().collect::<Vec<_>>().join("_")
}

/// The install directory the way main() resolves it: ~ expanded, relative to the working directory, no trailing /.
pub fn resolve_install_dir(dir: &str, home: &str, cwd: &Path) -> String {
    let dir = dir.trim();
    let expanded = if dir == "~" {
        home.to_string()
    } else if let Some(rest) = dir.strip_prefix("~/") {
        format!("{}/{rest}", home.trim_end_matches('/'))
    } else {
        dir.to_string()
    };
    let absolute = if expanded.starts_with('/') {
        expanded
    } else {
        format!("{}/{expanded}", cwd.display())
    };
    let trimmed = absolute.trim_end_matches('/');
    if trimmed.is_empty() {
        "/".to_string()
    } else {
        trimmed.to_string()
    }
}

/// The additional packages, cleaned up, or why they can't be used.
fn parse_packages(text: &str) -> Result<String, String> {
    let mut packages = Vec::new();
    for package in text.split(',').map(str::trim).filter(|p| !p.is_empty()) {
        if package.contains(char::is_whitespace) {
            return Err(format!(
                "'{package}' contains a space; separate packages with commas, e.g. psychopy-bids,seedir==0.4.2."
            ));
        }
        packages.push(package);
    }
    Ok(packages.join(","))
}

fn version_problem(label: &str, version: &str) -> Option<String> {
    if version.trim().is_empty() {
        Some(format!("Enter a {label} version."))
    } else if version.contains(char::is_whitespace) {
        Some(format!("The {label} version must not contain spaces."))
    } else {
        None
    }
}

/// Checks the form and builds the installer arguments, in the order --help lists them.
/// Free space, whether sudo is needed for the folder, and the installations already there.
fn location_notes(
    place: &Location,
    form: &Form,
    leaf: &str,
    root: bool,
    note: &mut impl FnMut(Section, Level, String),
) {
    let others: Vec<&str> = place
        .installs
        .iter()
        .map(String::as_str)
        .filter(|name| *name != leaf)
        .collect();
    if !others.is_empty() {
        note(
            Section::Location,
            Level::Info,
            format!(
                "Already installed here: {}. They stay as they are.",
                others.join(", ")
            ),
        );
    }

    let needed = if form.studio {
        STUDIO_BYTES
    } else {
        CLASSIC_BYTES
    };
    match place.free_bytes {
        Some(free) if free < needed => note(
            Section::Location,
            Level::Warning,
            format!(
                "Only {} free in '{}'; PsychoPy{} needs about {}.",
                location::human_size(free),
                place.existing,
                if form.studio { " Studio" } else { "" },
                location::human_size(needed)
            ),
        ),
        Some(free) => note(
            Section::Location,
            Level::Info,
            format!(
                "{} free in '{}'; about {} is needed.",
                location::human_size(free),
                place.existing,
                location::human_size(needed)
            ),
        ),
        None => {}
    }

    if place.writable || root {
        return;
    }
    let sudo = if form.non_interactive && form.sudo_mode == "ask" {
        "auto"
    } else {
        form.sudo_mode.as_str()
    };
    let folder = &place.existing;
    match sudo {
        "error" => note(
            Section::Location,
            Level::Error,
            format!(
                "You can't write to '{folder}', and with sudo set to 'Stop' the installation would stop there. Choose a folder of your own or another sudo setting."
            ),
        ),
        "continue" => note(
            Section::Location,
            Level::Warning,
            format!(
                "You can't write to '{folder}', and with sudo set to 'Continue without' creating the installation there will fail."
            ),
        ),
        "ask" => note(
            Section::Location,
            Level::Info,
            format!(
                "You can't write to '{folder}', so the installer will ask to use sudo (your password) to create the installation."
            ),
        ),
        _ => note(
            Section::Location,
            Level::Info,
            format!(
                "You can't write to '{folder}', so the installer uses sudo (your password) to create the installation."
            ),
        ),
    }
}

pub fn review(form: &Form, facts: &Facts, ctx: &Context, cwd: &Path) -> Review {
    let mut notes = Vec::new();
    let mut args: Vec<String> = Vec::new();
    let mut note = |section, level, text: String| {
        notes.push(Note {
            section,
            level,
            text,
        })
    };
    let classic = !form.studio;

    // --- App and versions ---
    let psychopy = form.psychopy_version.trim();
    let python = form.python_version.trim();
    let resolved_psychopy = resolved(psychopy, &facts.psychopy_latest);
    let mut shows_app_version = false;

    if form.studio {
        args.push("--studio".into());
        note(
            Section::App,
            Level::Info,
            "PsychoPy Studio is a single AppImage that brings its own Python and packages.".into(),
        );
        let studio = form.studio_version.trim();
        if let Some(problem) = version_problem("PsychoPy Studio", studio) {
            note(Section::Versions, Level::Error, problem);
        } else {
            if studio != ctx.default_of("STUDIO_VERSION") {
                args.push(format!("--studio-version={studio}"));
            }
            if studio != "latest"
                && let Some(problem) =
                    unknown_release(&facts.studio_versions, studio, "PsychoPy Studio")
            {
                note(Section::Versions, Level::Error, problem);
            }
        }
    } else {
        if let Some(problem) = version_problem("PsychoPy", psychopy) {
            note(Section::Versions, Level::Error, problem);
        } else {
            if psychopy != ctx.default_of("PSYCHOPY_VERSION") {
                args.push(format!("--psychopy-version={psychopy}"));
            }
            // The installer also takes a tag of PsychoPy's GitHub repository (check_pypi_for_version).
            if psychopy != "latest"
                && psychopy != "git"
                && unknown_release(&facts.psychopy_versions, psychopy, "").is_some()
            {
                match facts.psychopy_tags.get(psychopy) {
                    Some(Some(true)) => note(
                        Section::Versions,
                        Level::Info,
                        format!(
                            "PsychoPy {psychopy} isn't on PyPI; it will be installed from its GitHub tag."
                        ),
                    ),
                    Some(Some(false)) => note(
                        Section::Versions,
                        Level::Error,
                        format!(
                            "PsychoPy {psychopy} doesn't exist, neither on PyPI nor as a GitHub tag."
                        ),
                    ),
                    _ => note(
                        Section::Versions,
                        Level::Info,
                        format!(
                            "PsychoPy {psychopy} isn't on PyPI; checking GitHub for a tag of that name…"
                        ),
                    ),
                }
            }
        }

        if let Some(version) = &resolved_psychopy
            && versions::is_greater(version, "2026.0.99")
        {
            note(
                Section::App,
                Level::Info,
                format!("PsychoPy Studio is also available for PsychoPy {version}."),
            );
        }

        // The app package only exists from 2026.2.0 on (uses_psychopy_app_module).
        shows_app_version = psychopy != "git"
            && resolved_psychopy
                .as_deref()
                .is_some_and(|v| versions::is_greater(v, "2026.1.99"));
        let app = form.app_version.trim();
        if shows_app_version {
            if let Some(problem) = version_problem("PsychoPy App", app) {
                note(Section::Versions, Level::Error, problem);
            } else {
                if app != ctx.default_of("PSYCHOPY_APP_VERSION") {
                    args.push(format!("--psychopy-app-version={app}"));
                }
                if app != "latest"
                    && let Some(problem) = unknown_release(&facts.app_versions, app, "PsychoPy App")
                {
                    note(Section::Versions, Level::Error, problem);
                }
            }
        }

        match versions::python_minor(python) {
            None => note(
                Section::Versions,
                Level::Error,
                format!("'{python}' is not a Python version; use 3.x or 3.x.x, e.g. 3.10."),
            ),
            Some(minor) if minor < 8 => note(
                Section::Versions,
                Level::Error,
                "PsychoPy needs Python 3.8 or newer.".into(),
            ),
            Some(minor) => {
                // A full version must exist on python.org; uv picks the patch release of a minor itself.
                if python.split('.').count() == 3
                    && minor <= ctx.python_max_tested_minor
                    && let Some(problem) = unknown_release(&facts.python_patches, python, "Python")
                {
                    note(Section::Versions, Level::Error, problem);
                }
                if minor > ctx.python_max_tested_minor {
                    note(
                        Section::Versions,
                        Level::Warning,
                        format!(
                            "Python {python} is untested; tested are 3.8 to 3.{}.",
                            ctx.python_max_tested_minor
                        ),
                    );
                }
                if python != ctx.default_of("PYTHON_VERSION") {
                    args.push(format!("--python-version={python}"));
                }
                if let Some(version) = &resolved_psychopy {
                    if versions::is_greater(version, "2024.99.99")
                        && versions::is_greater("3.9", python)
                    {
                        note(
                            Section::Versions,
                            Level::Error,
                            format!("PsychoPy {version} needs Python 3.9 or newer."),
                        );
                    } else if let Some(spec) = facts.psychopy_requires.get(version)
                        && let Some(problem) = versions::python_incompatibility(spec, python)
                    {
                        note(
                            Section::Versions,
                            Level::Error,
                            format!(
                                "PsychoPy {version} requires Python {spec}; Python {python} is {problem}."
                            ),
                        );
                    }
                }
                if shows_app_version
                    && let Some(app_version) = resolved(app, &facts.app_latest)
                    && let Some(spec) = facts.app_requires.get(&app_version)
                    && let Some(problem) = versions::python_incompatibility(spec, python)
                {
                    note(
                        Section::Versions,
                        Level::Error,
                        format!(
                            "PsychoPy App {app_version} requires Python {spec}; Python {python} is {problem}."
                        ),
                    );
                }
            }
        }

        let wx = form.wx_version.trim();
        if let Some(problem) = version_problem("wxPython", wx) {
            note(Section::Versions, Level::Error, problem);
        } else {
            if wx != default_wx(ctx, python) {
                args.push(format!("--wxpython-version={wx}"));
            }
            let known_wx = wx == "git" || unknown_release(&facts.wx_versions, wx, "").is_none();
            if !known_wx {
                note(
                    Section::Versions,
                    Level::Error,
                    format!("wxPython {wx} doesn't exist."),
                );
            }
            if known_wx && form.wx_source == WxSource::Auto {
                let system = if facts.os_name.is_empty() {
                    "this system".to_string()
                } else {
                    facts.os_name.clone()
                };
                match &facts.wx_prebuilt {
                    _ if wx == "git" => note(
                        Section::Versions,
                        Level::Warning,
                        "wxPython from git is built from source, which takes 30 minutes or more."
                            .into(),
                    ),
                    Prebuilt::From(source) => note(
                        Section::Versions,
                        Level::Info,
                        format!(
                            "A prebuilt wxPython {wx} for Python {python} on {system} comes from {source}; no build needed."
                        ),
                    ),
                    Prebuilt::Missing => note(
                        Section::Versions,
                        Level::Warning,
                        format!(
                            "There is no prebuilt wxPython {wx} for Python {python} on {system}, so it will be built from source, which takes 30 minutes or more."
                        ),
                    ),
                    Prebuilt::Checking => note(
                        Section::Versions,
                        Level::Info,
                        format!("Checking for a prebuilt wxPython {wx} for Python {python}…"),
                    ),
                    Prebuilt::Unknown => {}
                }
            }
            if versions::is_legacy_python(python) {
                if versions::is_greater(wx, &ctx.wx_legacy_version) {
                    note(
                        Section::Versions,
                        Level::Warning,
                        format!(
                            "wxPython {wx} needs Python 3.10 or newer; Python {python} works with wxPython {} and older.",
                            ctx.wx_legacy_version
                        ),
                    );
                } else {
                    note(
                        Section::Versions,
                        Level::Info,
                        format!(
                            "Python {python} uses wxPython {} by default, the newest with prebuilt wheels for it.",
                            ctx.wx_legacy_version
                        ),
                    );
                }
            }
        }

        match form.wx_source {
            WxSource::Auto => {}
            WxSource::Build => {
                args.push("--build-wxpython".into());
                note(
                    Section::Advanced,
                    Level::Warning,
                    "Building wxPython from source can take 30 minutes or more.".into(),
                );
            }
            WxSource::Index => {
                let index = form.wx_index.trim();
                if index.is_empty() {
                    note(
                        Section::Advanced,
                        Level::Error,
                        "Choose a wxPython wheel folder or enter a URL.".into(),
                    );
                } else {
                    args.push(format!("--wxpython-wheel-index={index}"));
                    match facts.wx_index_has_wheel {
                        Some(true) => note(
                            Section::Advanced,
                            Level::Info,
                            format!("Found a wxPython {wx} wheel for Python {python} there."),
                        ),
                        Some(false) => note(
                            Section::Advanced,
                            Level::Warning,
                            format!(
                                "No wxPython {wx} wheel for Python {python} ({}) there; the installation will probably fail.",
                                versions::python_abi(python)
                            ),
                        ),
                        None => {}
                    }
                }
            }
        }
    }

    // --- Location ---
    let install_dir = form.install_dir.trim();
    if install_dir.is_empty() {
        note(
            Section::Location,
            Level::Error,
            "Choose an installation folder.".into(),
        );
    } else if install_dir != ctx.default_of("INSTALL_DIR") {
        args.push(format!("--install-dir={install_dir}"));
    }

    let users: Vec<&str> = form.users.iter().map(String::as_str).collect();
    let target_users = if form.all_users {
        "*".to_string()
    } else {
        users.join(",")
    };
    if target_users.is_empty() {
        note(
            Section::Users,
            Level::Error,
            "Select at least one user.".into(),
        );
    } else if target_users != ctx.default_of("TARGET_USERS") {
        args.push(format!("--target-users={target_users}"));
    }

    let default_venv_name = default_venv_name(form, facts);
    let venv_name = clean_venv_name(&form.venv_name);
    if !venv_name.is_empty() {
        let lower = venv_name.to_lowercase();
        if venv_name.contains('/') || venv_name == "." || venv_name == ".." {
            note(
                Section::Location,
                Level::Error,
                "The name must be a plain folder name: no '/', and not '.' or '..'.".into(),
            );
        } else if matches!(lower.as_str(), "python" | ".python" | "uv" | ".uv") {
            note(
                Section::Location,
                Level::Error,
                "The name can't be 'python', '.python', 'uv' or '.uv'.".into(),
            );
        } else if venv_name != form.venv_name.trim() {
            note(
                Section::Location,
                Level::Info,
                format!("Spaces become underscores: '{venv_name}'."),
            );
        }
        if venv_name != ctx.default_of("VENV_NAME") {
            args.push(format!("--venv-name={venv_name}"));
        }
    }

    let base = resolve_install_dir(install_dir, &ctx.home, cwd);
    let leaf = if venv_name.is_empty() {
        default_venv_name.clone()
    } else {
        venv_name.clone()
    };
    let target_path = format!("{}/{leaf}", base.trim_end_matches('/'));
    let target_exists = !install_dir.is_empty() && Path::new(&target_path).exists();
    if target_exists && !form.force_overwrite {
        note(
            Section::Location,
            Level::Warning,
            "This folder already exists; the installer will ask before replacing it.".into(),
        );
    }
    if let Some(place) = facts.location.as_ref().filter(|l| l.base == base) {
        location_notes(place, form, &leaf, facts.root, &mut note);
    }

    // --- Packages ---
    if classic {
        match parse_packages(&form.additional_packages) {
            Err(problem) => note(Section::Advanced, Level::Error, problem),
            Ok(packages)
                if !packages.is_empty() && packages != ctx.default_of("ADDITIONAL_PACKAGES") =>
            {
                args.push(format!("--additional-packages={packages}"))
            }
            Ok(_) => {}
        }
        let file = form.requirements_file.trim();
        if !file.is_empty() {
            let path = Path::new(file);
            match std::fs::metadata(path) {
                Ok(meta) if meta.is_file() && meta.len() > 0 => {
                    args.push(format!("--requirements-file={file}"));
                    note(Section::Advanced, Level::Info, "PsychoPy, Python and wxPython versions pinned in the requirements file take precedence.".into());
                }
                Ok(meta) if meta.is_file() => note(
                    Section::Advanced,
                    Level::Error,
                    "The requirements file is empty.".into(),
                ),
                _ => note(
                    Section::Advanced,
                    Level::Error,
                    format!("The requirements file '{file}' doesn't exist or isn't a file."),
                ),
            }
        }
    }

    // --- Sudo and interaction ---
    let sudo = form.sudo_mode.as_str();
    if form.non_interactive {
        // --non-interactive implies auto; 'ask' can't work without prompts.
        if sudo != "ask" && sudo != "auto" {
            args.push(format!("--sudo-mode={sudo}"));
        }
        args.push("--non-interactive".into());
    } else if sudo != ctx.default_of("SUDO_MODE") {
        args.push(format!("--sudo-mode={sudo}"));
    }

    // --- Shortcuts and options ---
    let shortcuts = if form.studio {
        if form.shortcut_psychopy {
            "psychopy".to_string()
        } else {
            "none".to_string()
        }
    } else {
        let chosen: Vec<&str> = SHORTCUTS
            .iter()
            .zip([
                form.shortcut_psychopy,
                form.shortcut_builder,
                form.shortcut_coder,
            ])
            .filter(|(_, on)| *on)
            .map(|(name, _)| *name)
            .collect();
        if chosen.is_empty() {
            "none".to_string()
        } else {
            chosen.join(",")
        }
    };
    if shortcuts != ctx.default_of("DESKTOP_SHORTCUTS") {
        args.push(format!("--desktop-shortcuts={shortcuts}"));
    }
    if !form.add_to_path {
        args.push("--disable-path".into());
    }
    if form.remove_settings {
        args.push(
            if form.studio {
                "--remove-studio-settings"
            } else {
                "--remove-psychopy-settings"
            }
            .into(),
        );
    }
    if classic && !form.install_fonts {
        args.push("--no-fonts".into());
    }
    if classic && form.cleanup {
        args.push("--cleanup".into());
        note(
            Section::Advanced,
            Level::Info,
            "Later installs without admin rights may fail once the build packages are removed."
                .into(),
        );
    }
    // The checkbox only shows for an existing folder, so a tick left from another folder doesn't count.
    if form.force_overwrite && target_exists {
        args.push("--force-overwrite".into());
    }
    if form.log_level != ctx.default_of("LOG_LEVEL") {
        args.push(format!("--log-level={}", form.log_level));
    }

    let advanced_changed = (classic
        && (!form.additional_packages.trim().is_empty()
            || !form.requirements_file.trim().is_empty()
            || form.wx_source != WxSource::Auto
            || form.cleanup))
        || form.sudo_mode != ctx.default_of("SUDO_MODE")
        || form.non_interactive
        || form.log_level != ctx.default_of("LOG_LEVEL");

    notes.sort_by_key(|n| std::cmp::Reverse(n.level));
    Review {
        args,
        notes,
        default_venv_name,
        target_path,
        target_exists,
        shows_app_version,
        advanced_changed,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ctx() -> Context {
        let mut input = Vec::new();
        for (k, v) in [
            ("default.PSYCHOPY_VERSION", "latest"),
            ("default.PSYCHOPY_APP_VERSION", "latest"),
            ("default.PYTHON_VERSION", "3.10"),
            ("default.WXPYTHON_VERSION", "4.3.2"),
            ("default.INSTALL_DIR", "/opt/psychopy"),
            ("default.TARGET_USERS", "bob"),
            ("default.VENV_NAME", ""),
            ("default.ADDITIONAL_PACKAGES", ""),
            ("default.SUDO_MODE", "ask"),
            ("default.DESKTOP_SHORTCUTS", "psychopy"),
            ("default.DISABLE_PATH", "false"),
            ("default.NON_INTERACTIVE", "false"),
            ("default.NO_FONTS", "false"),
            ("default.CLEANUP", "false"),
            ("default.FORCE_OVERWRITE", "false"),
            ("default.LOG_LEVEL", "info"),
            ("default.STUDIO", "false"),
            ("default.STUDIO_VERSION", "latest"),
            ("user", "alice"),
            ("user", "bob"),
            ("home", "/home/bob"),
            ("wx_legacy_version", "4.2.1"),
            ("python_max_tested_minor", "11"),
        ] {
            input.extend_from_slice(format!("{k}={v}").as_bytes());
            input.push(0);
        }
        Context::parse(&input)
    }

    fn run(form: &Form) -> Review {
        review(form, &Facts::default(), &ctx(), Path::new("/work"))
    }

    #[test]
    fn defaults_give_no_arguments() {
        let ctx = ctx();
        let r = run(&Form::new(&ctx));
        assert!(r.args.is_empty(), "{:?}", r.args);
        assert!(r.first_error().is_none(), "{:?}", r.notes);
        assert_eq!(r.target_path, "/opt/psychopy/PsychoPy-latest-Python3.10");
        assert!(!r.advanced_changed);
    }

    #[test]
    fn changed_options_become_flags_in_help_order() {
        let ctx = ctx();
        let mut f = Form::new(&ctx);
        f.python_version = "3.11".into();
        f.install_dir = "~/psychopy".into();
        f.users = vec!["alice".into(), "bob".into()];
        f.venv_name = "my lab".into();
        f.additional_packages = " psychopy-bids , seedir==0.4.2,".into();
        f.non_interactive = true;
        f.shortcut_coder = true;
        f.add_to_path = false;
        f.install_fonts = false;
        f.cleanup = true;
        f.log_level = "debug".into();
        let r = run(&f);
        assert_eq!(
            r.args,
            [
                "--python-version=3.11",
                "--install-dir=~/psychopy",
                "--target-users=alice,bob",
                "--venv-name=my_lab",
                "--additional-packages=psychopy-bids,seedir==0.4.2",
                "--non-interactive",
                "--desktop-shortcuts=psychopy,coder",
                "--disable-path",
                "--no-fonts",
                "--cleanup",
                "--log-level=debug",
            ]
        );
        assert_eq!(r.target_path, "/home/bob/psychopy/my_lab");
        assert!(r.advanced_changed);
    }

    #[test]
    fn studio_drops_classic_options() {
        let ctx = ctx();
        let mut f = Form::new(&ctx);
        f.studio = true;
        f.python_version = "3.11".into();
        f.install_fonts = false;
        f.cleanup = true;
        f.additional_packages = "x".into();
        f.remove_settings = true;
        f.shortcut_builder = true;
        let r = run(&f);
        assert_eq!(r.args, ["--studio", "--remove-studio-settings"]);
        f.shortcut_psychopy = false;
        assert_eq!(
            run(&f).args,
            [
                "--studio",
                "--desktop-shortcuts=none",
                "--remove-studio-settings"
            ]
        );
    }

    #[test]
    fn legacy_python_keeps_its_wx_default() {
        let ctx = ctx();
        let mut f = Form::new(&ctx);
        f.python_version = "3.9".into();
        f.wx_version = "4.2.1".into();
        assert_eq!(run(&f).args, ["--python-version=3.9"]);
        f.wx_version = "4.3.2".into();
        let r = run(&f);
        assert_eq!(r.args, ["--python-version=3.9", "--wxpython-version=4.3.2"]);
        assert!(r.notes.iter().any(|n| n.level == Level::Warning));
    }

    #[test]
    fn errors_block_like_the_installer() {
        let ctx = ctx();
        let mut f = Form::new(&ctx);
        f.venv_name = "uv".into();
        assert!(run(&f).first_error().is_some());
        f.venv_name = "a/b".into();
        assert!(run(&f).first_error().is_some());
        f.venv_name = String::new();
        f.users.clear();
        assert!(run(&f).first_error().is_some());
        f.users = vec!["bob".into()];
        f.python_version = "3.7".into();
        assert!(run(&f).first_error().is_some());
        f.python_version = "3.x".into();
        assert!(run(&f).first_error().is_some());
        f.python_version = "3.10".into();
        f.additional_packages = "a b".into();
        assert!(run(&f).first_error().is_some());
        f.additional_packages.clear();
        f.wx_source = WxSource::Index;
        assert!(run(&f).first_error().is_some());
        f.wx_index = "https://example.org/wheels/".into();
        assert!(run(&f).first_error().is_none());
        f.requirements_file = "/does/not/exist.txt".into();
        assert!(run(&f).first_error().is_some());
    }

    #[test]
    fn python_compatibility_uses_pypi_facts() {
        let ctx = ctx();
        let mut f = Form::new(&ctx);
        let mut facts = Facts {
            psychopy_latest: Some("2026.2.0".into()),
            ..Facts::default()
        };
        facts
            .psychopy_requires
            .insert("2026.2.0".into(), ">=3.10, <3.12".into());
        f.python_version = "3.9".into();
        f.wx_version = "4.2.1".into();
        let r = review(&f, &facts, &ctx, Path::new("/"));
        assert!(r.first_error().unwrap().text.contains("too old"));
        assert!(r.shows_app_version);
        f.psychopy_version = "2025.1.1".into();
        f.python_version = "3.8".into();
        let r = review(&f, &facts, &ctx, Path::new("/"));
        assert!(r.first_error().unwrap().text.contains("3.9 or newer"));
        f.psychopy_version = "git".into();
        assert!(!review(&f, &facts, &ctx, Path::new("/")).shows_app_version);
    }

    fn set(items: &[&str]) -> Option<HashSet<String>> {
        Some(items.iter().map(|s| s.to_string()).collect())
    }

    #[test]
    fn typed_versions_are_checked_against_the_releases() {
        let ctx = ctx();
        let mut f = Form::new(&ctx);
        let mut facts = Facts {
            psychopy_versions: set(&["2024.2.4"]),
            wx_versions: set(&["4.3.2", "4.2.1"]),
            python_patches: set(&["3.10.12"]),
            ..Facts::default()
        };
        let errors = |f: &Form, facts: &Facts| {
            review(f, facts, &ctx, Path::new("/"))
                .notes
                .into_iter()
                .filter(|n| n.level == Level::Error)
                .map(|n| n.text)
                .collect::<Vec<_>>()
        };
        f.psychopy_version = "2024.2.4".into();
        f.python_version = "3.10.12".into();
        assert!(errors(&f, &facts).is_empty());
        f.python_version = "3.10.99".into();
        assert_eq!(errors(&f, &facts), ["Python 3.10.99 doesn't exist."]);
        f.python_version = "3.10".into();
        f.wx_version = "9.9".into();
        assert_eq!(errors(&f, &facts), ["wxPython 9.9 doesn't exist."]);
        f.wx_version = "4.3.2".into();
        f.psychopy_version = "2099.1.0".into();
        assert!(
            errors(&f, &facts).is_empty(),
            "unknown until GitHub answers"
        );
        facts.psychopy_tags.insert("2099.1.0".into(), Some(false));
        assert_eq!(errors(&f, &facts).len(), 1);
        facts.psychopy_tags.insert("2099.1.0".into(), Some(true));
        assert!(errors(&f, &facts).is_empty());
        // Nothing is checked before the lists are loaded.
        f.python_version = "3.10.99".into();
        assert!(errors(&f, &Facts::default()).is_empty());
    }

    #[test]
    fn says_whether_wxpython_is_built() {
        let ctx = ctx();
        let f = Form::new(&ctx);
        let mut facts = Facts {
            os_name: "ubuntu-24.04".into(),
            wx_prebuilt: Prebuilt::Missing,
            ..Facts::default()
        };
        let note = |facts: &Facts| review(&f, facts, &ctx, Path::new("/")).notes;
        assert!(
            note(&facts)
                .iter()
                .any(|n| n.level == Level::Warning && n.text.contains("built from source"))
        );
        facts.wx_prebuilt = Prebuilt::From("this installer's prebuilt wheels".into());
        assert!(
            note(&facts)
                .iter()
                .any(|n| n.level == Level::Info && n.text.contains("no build needed"))
        );
    }

    #[test]
    fn non_interactive_and_sudo_modes() {
        let ctx = ctx();
        let mut f = Form::new(&ctx);
        f.sudo_mode = "auto".into();
        assert_eq!(run(&f).args, ["--sudo-mode=auto"]);
        f.non_interactive = true;
        assert_eq!(run(&f).args, ["--non-interactive"]);
        f.sudo_mode = "continue".into();
        assert_eq!(run(&f).args, ["--sudo-mode=continue", "--non-interactive"]);
        f.sudo_mode = "ask".into();
        assert_eq!(run(&f).args, ["--non-interactive"]);
    }

    #[test]
    fn all_users_and_wheel_sources() {
        let ctx = ctx();
        let mut f = Form::new(&ctx);
        f.all_users = true;
        f.wx_source = WxSource::Build;
        assert_eq!(run(&f).args, ["--build-wxpython", "--target-users=*"]);
    }

    #[test]
    fn the_folder_says_what_it_needs() {
        let ctx = ctx();
        let mut f = Form::new(&ctx);
        f.install_dir = "/opt/psychopy".into();
        let mut facts = Facts {
            location: Some(Location {
                base: "/opt/psychopy".into(),
                existing: "/opt".into(),
                free_bytes: Some(500_000_000),
                writable: false,
                installs: vec!["PsychoPy-2025.1.1-Python3.10".into()],
            }),
            ..Facts::default()
        };
        let texts = |facts: &Facts, f: &Form| -> Vec<(Level, String)> {
            review(f, facts, &ctx, Path::new("/"))
                .notes
                .into_iter()
                .filter(|n| n.section == Section::Location)
                .map(|n| (n.level, n.text))
                .collect()
        };
        let notes = texts(&facts, &f);
        assert!(
            notes
                .iter()
                .any(|(l, t)| *l == Level::Info && t.contains("PsychoPy-2025.1.1-Python3.10"))
        );
        assert!(
            notes
                .iter()
                .any(|(l, t)| *l == Level::Warning && t.starts_with("Only 500 MB free"))
        );
        assert!(
            notes
                .iter()
                .any(|(l, t)| *l == Level::Info && t.contains("ask to use sudo"))
        );

        f.sudo_mode = "error".into();
        assert!(texts(&facts, &f).iter().any(|(l, _)| *l == Level::Error));
        facts.root = true;
        assert!(!texts(&facts, &f).iter().any(|(_, t)| t.contains("sudo")));
        // Facts about another folder don't count.
        f.install_dir = "/srv".into();
        assert!(texts(&facts, &f).is_empty());
    }

    #[test]
    fn install_dir_resolution() {
        let cwd = Path::new("/work");
        assert_eq!(resolve_install_dir("~", "/home/a", cwd), "/home/a");
        assert_eq!(resolve_install_dir("~/x/", "/home/a/", cwd), "/home/a/x");
        assert_eq!(resolve_install_dir("rel", "/home/a", cwd), "/work/rel");
        assert_eq!(resolve_install_dir("/", "/home/a", cwd), "/");
    }
}
