//! How the installer's questions are laid out in the installation window.

use crate::ChoiceItem;

const APP_TITLE: &str = "PsychoPy Linux Installer";
const HEADING_MAX: usize = 110;

/// A short first paragraph, line or sentence becomes the heading.
pub fn split_heading(title: &str, text: &str) -> (String, String) {
    if !title.trim().is_empty() {
        return (title.trim().to_string(), text.trim().to_string());
    }
    let text = text.trim();
    let short = |s: &str| s.chars().count() <= HEADING_MAX && !s.contains('\n');
    if let Some((first, rest)) = text.split_once("\n\n")
        && short(first.trim())
    {
        return (first.trim().to_string(), rest.trim().to_string());
    }
    if short(text) && !has_second_sentence(text) {
        return (text.to_string(), String::new());
    }
    if let Some((first, rest)) = text.split_once('\n')
        && short(first.trim())
    {
        return (first.trim().to_string(), rest.trim().to_string());
    }
    if let Some(end) = first_sentence_end(text)
        && short(&text[..end])
    {
        return (
            text[..end].trim().to_string(),
            text[end..].trim().to_string(),
        );
    }
    (APP_TITLE.to_string(), text.to_string())
}

/// Where the first sentence ends (after its '.', '?' or '!' and before a space), if more text follows it.
fn first_sentence_end(text: &str) -> Option<usize> {
    text.char_indices().find_map(|(i, c)| {
        let end = i + c.len_utf8();
        let rest = &text[end..];
        (matches!(c, '.' | '?' | '!') && rest.starts_with(' ') && !rest.trim().is_empty())
            .then_some(end)
    })
}

fn has_second_sentence(text: &str) -> bool {
    first_sentence_end(text).is_some()
}

/// "Use sudo (this and future 'apt' commands)" becomes the title "Use sudo" and its detail; the answer stays whole.
pub fn choice_items(options: &[String]) -> Vec<ChoiceItem> {
    options
        .iter()
        .map(|option| {
            let (title, detail) = match option.strip_suffix(')').and_then(|o| o.split_once(" (")) {
                Some((title, detail)) if !title.trim().is_empty() => {
                    (title.trim().to_string(), capitalize(detail.trim()))
                }
                _ => (option.clone(), String::new()),
            };
            ChoiceItem {
                value: option.into(),
                title: title.into(),
                detail: detail.into(),
            }
        })
        .collect()
}

fn capitalize(text: &str) -> String {
    let mut chars = text.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().chain(chars).collect(),
        None => String::new(),
    }
}

fn destructive(option: &str) -> bool {
    let option = option.to_lowercase();
    ["overwrite", "replace", "delete", "remove", "stop"]
        .iter()
        .any(|w| option.contains(w))
}

/// The question's icon: 1, a warning, when an answer destroys something; else 0, a question.
pub fn icon_kind(options: &[String]) -> i32 {
    if options.iter().any(|o| destructive(o)) {
        1
    } else {
        0
    }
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
    match options.first() {
        Some(first) if !destructive(first) => 0,
        _ => -1,
    }
}

/// An option such as "Cancel installation" or "Quit" becomes the Cancel button (and Escape).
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

#[cfg(test)]
mod tests {
    use super::*;

    fn strings(items: &[&str]) -> Vec<String> {
        items.iter().map(std::string::ToString::to_string).collect()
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
        assert_eq!(
            split_heading("", "No wheel was found.\nWould you like to build it?"),
            (
                "No wheel was found.".into(),
                "Would you like to build it?".into()
            )
        );
        assert_eq!(
            split_heading("", "Need sudo for 'bob'. Proceed?"),
            ("Need sudo for 'bob'.".into(), "Proceed?".into())
        );
        assert_eq!(
            split_heading("", "Installing wxPython 4.3.2 ..."),
            ("Installing wxPython 4.3.2 ...".into(), String::new())
        );
    }

    #[test]
    fn parenthesised_parts_become_details() {
        let items = choice_items(&strings(&[
            "Use sudo (this and future 'apt' commands)",
            "Quit",
            "(odd)",
        ]));
        assert_eq!(items[0].title, "Use sudo");
        assert_eq!(items[0].detail, "This and future 'apt' commands");
        assert_eq!(items[0].value, "Use sudo (this and future 'apt' commands)");
        assert_eq!(
            (items[1].title.as_str(), items[1].detail.as_str()),
            ("Quit", "")
        );
        assert_eq!(items[2].title, "(odd)");
    }

    #[test]
    fn destructive_answers_warn() {
        assert_eq!(
            icon_kind(&strings(&["Overwrite directory", "Cancel installation"])),
            1
        );
        assert_eq!(icon_kind(&strings(&["Update now", "Skip update"])), 0);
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
