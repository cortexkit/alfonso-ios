//! Which spellings a recording is told first, from what stands on the screen.

use std::panic::{AssertUnwindSafe, catch_unwind};

use serde::Deserialize;
use serde_json::{Value, json};
use speech_hints::{Term, rank};

use crate::{Reply, input};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Hints {
    /// The languages of the app, the wanted one first.
    languages: Vec<String>,
    visible: Vec<String>,
    terms: Vec<Term>,
}

fn read(request: &[u8]) -> Value {
    match serde_json::from_slice::<Hints>(request) {
        Ok(hints) => {
            let language = sentences::Language::choose(&hints.languages);
            let visible = hints.visible.iter().map(String::as_str);
            json!({"ok": {"terms": rank(language, visible, &hints.terms)}})
        }
        Err(_) => json!({"refused": {"bad_request": {"part": "hints"}}}),
    }
}

/// Puts the spellings that stand on the screen first, and adds those names of well-known programs and services (`speech-hints` has the list)
/// that stand there and that `terms` doesn't have.
///
/// `request` is `{languages, visible, terms: [{text, weight}]}`, and the reply `{terms}`. Nothing of `visible` comes back or stays.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_speech_hints(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the bytes.
    let request = unsafe { input(request, len) };
    let says = catch_unwind(AssertUnwindSafe(|| read(request)))
        .unwrap_or_else(|_| json!({"refused": {"panicked": {}}}));
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(Reply::new(says.to_string())) };
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_stands_on_the_screen_comes_first_and_nothing_else_of_it() {
        let asked = json!({
            "languages": ["tr", "en"],
            "visible": ["Which Fonso moves to Orchard, and what about the ferry timetable?", "Only Lighthouse"],
            "terms": [{"text": "Pier", "weight": 0.5}, {"text": "Lighthouse", "weight": 0.25}, {"text": "Orchard", "weight": 1}],
        });
        assert_eq!(
            read(asked.to_string().as_bytes()),
            json!({"ok": {"terms": [
                {"text": "Lighthouse", "weight": 0.25}, {"text": "Orchard", "weight": 1},
                {"text": "Fonso", "weight": 1.0}, {"text": "Pier", "weight": 0.5},
            ]}})
        );
    }

    #[test]
    fn a_request_that_cannot_be_read_says_nothing_of_it() {
        let says = read(br#"{"languages": [], "visible": ["a secret question"], "terms": 3}"#);
        assert_eq!(says, json!({"refused": {"bad_request": {"part": "hints"}}}));
    }
}
