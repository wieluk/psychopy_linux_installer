//! `choose` and `entry`: the installer's questions while it runs.

use std::cell::RefCell;
use std::path::PathBuf;
use std::rc::Rc;

use slint::{
    CloseRequestResponse, ComponentHandle, ModelRc, SharedString, StandardListViewItem, VecModel,
};

use crate::{ChooseWindow, EntryWindow, Outcome, snapshot};

const APP_TITLE: &str = "PsychoPy Linux Installer";

/// A short first paragraph becomes the heading, as in "Directory 'x' already exists.\n\nWhat would you like to do?".
pub fn split_heading(title: &str, text: &str) -> (String, String) {
    if !title.trim().is_empty() {
        return (title.trim().to_string(), text.trim().to_string());
    }
    let text = text.trim();
    if let Some((first, rest)) = text.split_once("\n\n")
        && first.chars().count() <= 110
        && !first.contains('\n')
    {
        return (first.trim().to_string(), rest.trim().to_string());
    }
    if text.chars().count() <= 110 && !text.contains('\n') {
        return (text.to_string(), String::new());
    }
    (APP_TITLE.to_string(), text.to_string())
}

/// 0: a row of buttons, 1: a column of buttons, 2: a filterable list.
pub fn layout_kind(options: &[String]) -> i32 {
    let total: usize = options.iter().map(|o| o.chars().count()).sum();
    let longest = options.iter().map(|o| o.chars().count()).max().unwrap_or(0);
    if options.len() <= 3 && total <= 60 && longest <= 30 {
        0
    } else if options.len() <= 6 {
        1
    } else {
        2
    }
}

/// The option drawn as the default (blue) button: the first one, unless it destroys something.
pub fn primary_index(options: &[String]) -> i32 {
    let destructive = |o: &str| {
        let o = o.to_lowercase();
        ["overwrite", "replace", "delete", "remove"]
            .iter()
            .any(|w| o.contains(w))
    };
    match options.first() {
        Some(first) if !destructive(first) => 0,
        _ => -1,
    }
}

/// In a list, an option such as "Cancel installation" becomes the Cancel button instead of a list entry.
pub fn split_cancel(options: &[String]) -> (Vec<String>, Option<String>) {
    let is_cancel = |o: &String| {
        let o = o.to_lowercase();
        o.starts_with("cancel") || o == "quit"
    };
    match options.iter().position(is_cancel) {
        Some(i) => {
            let mut rest = options.to_vec();
            let cancel = rest.remove(i);
            (rest, Some(cancel))
        }
        None => (options.to_vec(), None),
    }
}

pub fn filter_options(options: &[String], filter: &str) -> Vec<usize> {
    let filter = filter.trim().to_lowercase();
    (0..options.len())
        .filter(|&i| filter.is_empty() || options[i].to_lowercase().contains(&filter))
        .collect()
}

pub fn choose(
    title: &str,
    text: &str,
    options: &[String],
    smoke: Option<PathBuf>,
) -> Result<Outcome<String>, slint::PlatformError> {
    let window = ChooseWindow::new()?;
    let (heading, message) = split_heading(title, text);
    window.set_heading(heading.into());
    window.set_message(message.into());
    let kind = layout_kind(options);
    let (options, cancel_option) = if kind == 2 {
        split_cancel(options)
    } else {
        (options.to_vec(), None)
    };
    let options = &options[..];
    window.set_layout_kind(kind);
    window.set_primary_index(primary_index(options));
    if let Some(cancel) = &cancel_option {
        window.set_cancel_text(cancel.into());
    }
    window.set_options(ModelRc::new(VecModel::from(
        options.iter().map(SharedString::from).collect::<Vec<_>>(),
    )));

    let result: Rc<RefCell<Outcome<String>>> = Rc::new(RefCell::new(Outcome::Cancelled));
    let shown: Rc<RefCell<Vec<usize>>> = Rc::new(RefCell::new((0..options.len()).collect()));
    let options = Rc::new(options.to_vec());
    let show = {
        let window = window.as_weak();
        let options = options.clone();
        let shown = shown.clone();
        move |filter: &str| {
            let Some(window) = window.upgrade() else {
                return;
            };
            let indexes = filter_options(&options, filter);
            let items: Vec<StandardListViewItem> = indexes
                .iter()
                .map(|&i| StandardListViewItem::from(options[i].as_str()))
                .collect();
            window.set_filtered(ModelRc::new(VecModel::from(items)));
            window.set_list_current(if indexes.is_empty() { -1 } else { 0 });
            *shown.borrow_mut() = indexes;
        }
    };
    show("");
    window.on_filter(move |text| show(&text));

    let finish = |result: Rc<RefCell<Outcome<String>>>| {
        move |outcome: Outcome<String>| {
            *result.borrow_mut() = outcome;
            let _ = slint::quit_event_loop();
        }
    };
    {
        let finish = finish(result.clone());
        window.on_chosen(move |option| finish(Outcome::Answered(option.to_string())));
    }
    {
        let finish = finish(result.clone());
        let shown = shown.clone();
        let options = options.clone();
        window.on_chosen_filtered(move |row| {
            let index = usize::try_from(row)
                .ok()
                .and_then(|row| shown.borrow().get(row).copied());
            if let Some(index) = index {
                finish(Outcome::Answered(options[index].clone()));
            }
        });
    }
    {
        let finish = finish(result.clone());
        window.on_cancel(move || {
            finish(match &cancel_option {
                Some(option) => Outcome::Answered(option.clone()),
                None => Outcome::Cancelled,
            })
        });
    }
    window.window().on_close_requested(|| {
        let _ = slint::quit_event_loop();
        CloseRequestResponse::HideWindow
    });
    if let Some(path) = smoke {
        let result = result.clone();
        snapshot::schedule(&window, path, move || {
            *result.borrow_mut() = Outcome::Smoke;
            let _ = slint::quit_event_loop();
        });
    }

    window.show()?;
    slint::run_event_loop_until_quit()?;
    let _ = window.hide();
    Ok(result.replace(Outcome::Cancelled))
}

pub fn entry(
    title: &str,
    text: &str,
    default: &str,
    smoke: Option<PathBuf>,
) -> Result<Outcome<String>, slint::PlatformError> {
    let window = EntryWindow::new()?;
    let (heading, message) = split_heading(title, text);
    window.set_heading(heading.into());
    window.set_message(message.into());
    window.set_value(default.into());

    let result: Rc<RefCell<Outcome<String>>> = Rc::new(RefCell::new(Outcome::Cancelled));
    {
        let result = result.clone();
        window.on_submit(move |value| {
            *result.borrow_mut() = Outcome::Answered(value.trim().to_string());
            let _ = slint::quit_event_loop();
        });
    }
    {
        let result = result.clone();
        window.on_cancel(move || {
            *result.borrow_mut() = Outcome::Cancelled;
            let _ = slint::quit_event_loop();
        });
    }
    window.window().on_close_requested(|| {
        let _ = slint::quit_event_loop();
        CloseRequestResponse::HideWindow
    });
    if let Some(path) = smoke {
        let result = result.clone();
        snapshot::schedule(&window, path, move || {
            *result.borrow_mut() = Outcome::Smoke;
            let _ = slint::quit_event_loop();
        });
    }

    window.show()?;
    slint::run_event_loop_until_quit()?;
    let _ = window.hide();
    Ok(result.replace(Outcome::Cancelled))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn strings(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn short_first_paragraphs_become_headings() {
        assert_eq!(
            split_heading(
                "",
                "Directory '/x' already exists.\n\nWhat would you like to do?"
            ),
            (
                "Directory '/x' already exists.".into(),
                "What would you like to do?".into()
            )
        );
        assert_eq!(
            split_heading("", "Proceed?"),
            ("Proceed?".into(), String::new())
        );
        assert_eq!(
            split_heading("Title", "Body"),
            ("Title".into(), "Body".into())
        );
        let long = "x".repeat(200);
        assert_eq!(split_heading("", &long).0, APP_TITLE);
    }

    #[test]
    fn layouts_follow_the_options() {
        assert_eq!(layout_kind(&strings(&["Yes", "No"])), 0);
        assert_eq!(
            layout_kind(&strings(&[
                "Use sudo (this and future 'apt' commands)",
                "Automatically use sudo",
                "Continue without sudo",
                "Quit"
            ])),
            1
        );
        assert_eq!(
            layout_kind(&strings(&["a", "b", "c", "d", "e", "f", "g"])),
            2
        );
    }

    #[test]
    fn destructive_answers_are_never_the_default() {
        assert_eq!(primary_index(&strings(&["Update now", "Skip update"])), 0);
        assert_eq!(
            primary_index(&strings(&["Overwrite directory", "Cancel installation"])),
            -1
        );
        assert_eq!(primary_index(&[]), -1);
    }

    #[test]
    fn cancel_options_leave_the_list() {
        let (rest, cancel) =
            split_cancel(&strings(&["a", "Build from source", "Cancel installation"]));
        assert_eq!(rest, ["a", "Build from source"]);
        assert_eq!(cancel.as_deref(), Some("Cancel installation"));
        assert_eq!(split_cancel(&strings(&["a", "b"])).1, None);
    }

    #[test]
    fn filters_case_insensitively() {
        let options = strings(&["ubuntu-22.04", "Ubuntu-24.04", "fedora-40"]);
        assert_eq!(filter_options(&options, "UBUNTU"), [0, 1]);
        assert_eq!(filter_options(&options, ""), [0, 1, 2]);
        assert!(filter_options(&options, "arch").is_empty());
    }
}
