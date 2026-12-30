//! What the asking Fonso did with a question's documents since the person last looked at them.

use std::panic::{AssertUnwindSafe, catch_unwind};

use review_news::{File, News, Review, on_none};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{Reply, input, say::Say};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Asked {
    /// The languages of the app, the wanted one first.
    languages: Vec<String>,
    /// The name of the Fonso that asks, or empty.
    fonso: String,
    files: Vec<Listed>,
    reviews: Vec<Reviewed>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Listed {
    artifact: String,
    earlier: Vec<String>,
    last_opened: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reviewed {
    id: String,
    file: Option<String>,
    answered_at: Option<i64>,
    /// The time of the last answer in it that this phone has shown.
    seen: Option<i64>,
}

fn read(request: &[u8]) -> Value {
    let Ok(asked) = serde_json::from_slice::<Asked>(request) else {
        return json!({"refused": {"bad_request": {"part": "news"}}});
    };
    let language = Language::choose(&asked.languages);
    let earlier: Vec<Vec<&str>> = asked
        .files
        .iter()
        .map(|file| file.earlier.iter().map(String::as_str).collect())
        .collect();
    let files: Vec<File> = asked
        .files
        .iter()
        .zip(&earlier)
        .map(|(file, earlier)| File {
            artifact: &file.artifact,
            earlier,
            last_opened: file.last_opened.as_deref(),
        })
        .collect();
    let reviews: Vec<Review> = asked
        .reviews
        .iter()
        .map(|review| Review {
            id: &review.id,
            file: review.file.as_deref(),
            answered_at: review.answered_at,
        })
        .collect();
    let seen = |id: &str| asked.reviews.iter().find(|review| review.id == id)?.seen;
    let lines: Vec<Value> = files
        .iter()
        .filter_map(|file| {
            let line = News::of_file(file, &reviews, seen).on_file(
                file.artifact,
                &asked.fonso,
                language,
            )?;
            Some(json!({"artifact": file.artifact, "line": line.say()}))
        })
        .collect();
    let gone = on_none(&files, &reviews, seen).and_then(|review| {
        let only = [*review];
        let line = News::of_question(&[], &only, seen).on_card(&asked.fonso, language)?;
        Some(json!({"review": review.id, "opens": review.file.is_some(), "line": line.say()}))
    });
    json!({"ok": {
        "card": News::of_question(&files, &reviews, seen).on_card(&asked.fonso, language).map(|line| line.say()),
        "files": lines,
        "gone": gone,
    }})
}

/// Says what is new on a question's documents: on its row in a list, below each document, and for notes on a document that the question no
/// longer has.
///
/// `request` is `{languages, fonso, files: [{artifact, earlier, last_opened}], reviews: [{id, file, answered_at, seen}]}`, and the reply
/// `{card, files: [{artifact, line}], gone: {review, opens, line}}`. A line that has nothing to say is null, and a document without news is
/// left out.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_review_news(request: *const u8, len: usize, reply: *mut Reply) {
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

    fn asked(reviews: Value) -> Value {
        read(
            json!({
                "languages": ["en"], "fonso": "Ada",
                "files": [{"artifact": "now", "earlier": ["old"], "last_opened": "now"}, {"artifact": "other", "earlier": [], "last_opened": null}],
                "reviews": reviews,
            })
            .to_string()
            .as_bytes(),
        )
    }

    fn said(line: &Value) -> String {
        line.to_string()
    }

    #[test]
    fn each_line_goes_to_its_own_place() {
        let read = asked(json!([{"id": "rv", "file": "old", "answered_at": 50, "seen": 49}]));
        let ok = &read["ok"];
        assert!(said(&ok["card"]).contains("answered your notes"));
        assert_eq!(ok["files"].as_array().unwrap().len(), 1);
        assert_eq!(ok["files"][0]["artifact"], "now");
        assert!(said(&ok["files"][0]["line"]).contains("on the earlier version"));
        assert!(ok["gone"].is_null());
    }

    #[test]
    fn notes_on_a_document_that_is_gone_stand_on_the_question() {
        let read = asked(json!([
            {"id": "rv_1", "file": "now", "answered_at": 50, "seen": 50},
            {"id": "rv_2", "file": "gone", "answered_at": 50, "seen": null},
        ]));
        let ok = &read["ok"];
        assert!(said(&ok["card"]).contains("answered your notes"));
        assert_eq!(ok["files"], json!([]));
        assert_eq!(ok["gone"]["review"], "rv_2");
        assert_eq!(ok["gone"]["opens"], true);
        assert!(said(&ok["gone"]["line"]).contains("answered your notes"));
    }

    #[test]
    fn nothing_new_says_nothing() {
        let read = asked(json!([{"id": "rv", "file": null, "answered_at": null, "seen": null}]));
        assert_eq!(
            read,
            json!({"ok": {"card": null, "files": [], "gone": null}})
        );
        assert_eq!(
            super::read(b"{}"),
            json!({"refused": {"bad_request": {"part": "news"}}})
        );
    }
}
