//! A notice in the person's language. The computer files it in English and says "this computer" of itself, which is wrong on a phone.

use std::panic::{AssertUnwindSafe, catch_unwind};

use card_words::{Reader, Text, on_computer, read_notice};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply,
    causes::{ComputerSays, NamesSay},
    input,
    say::Say,
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Asked {
    /// `title`, `body`, `resolution` and `words` as they came.
    notice: Value,
    /// The id of the part of CortexKit that wrote it.
    module: String,
    /// The computer that sent it, which is always another one than the phone.
    computer: ComputerSays,
    /// The languages of the app, the wanted one first.
    languages: Vec<String>,
    names: NamesSay,
}

/// Null for somebody's own words, which stay as they were filed.
pub(crate) fn paragraphs(text: &Text) -> Value {
    match text {
        Text::AsWritten => Value::Null,
        Text::Ours(paragraphs) => paragraphs.iter().map(|each| each.lines.say()).collect(),
    }
}

fn read(request: &[u8]) -> Value {
    let Ok(asked) = serde_json::from_slice::<Asked>(request) else {
        return json!({"refused": {"bad_request": {"part": "notice"}}});
    };
    let language = Language::choose(&asked.languages);
    let on = on_computer(&asked.computer.name, asked.computer.id.as_deref(), language);
    let reader = Reader {
        language,
        names: &asked.names,
    };
    // Without words, or with some that can't be read, the notice stays in the English that it was filed in.
    let words = read_notice(&asked.notice, &asked.module, &on, &reader).map(|words| {
        json!({
            "language": words.language.tag(),
            "title": paragraphs(words.title()),
            "body": words.body().map_or(Value::Null, paragraphs),
            "resolution": words.resolution().map_or(Value::Null, paragraphs),
        })
    });
    json!({"ok": {"words": words}})
}

/// Says a notice of the bell in the app's language.
///
/// `request` is `{notice: {title, body, resolution, words}, module, computer: {name, id}, languages, names}`, with `names` as in [`rules_causes`]. The reply is
/// `{words}`, which is null when the notice should stay as it was filed, and else `{language, title, body, resolution}`. The three texts are lists of
/// paragraphs, and a paragraph is a list of lines, each a sentence as in [`rules_causes`]. A text that is null stands as it was filed.
///
/// [`rules_causes`]: crate::causes::rules_causes
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_notice(request: *const u8, len: usize, reply: *mut Reply) {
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

    fn asked(notice: Value, language: &str) -> Value {
        read(
            json!({
                "notice": notice, "module": "prefrontal", "computer": {"name": "Studio", "id": null}, "languages": [language],
                "names": {"computers": {}, "fonsos": {}, "projects": {}, "providers": {}, "modules": {}},
            })
            .to_string()
            .as_bytes(),
        )
    }

    fn text(paragraphs: &Value) -> String {
        let piece = |piece: &Value| {
            let (_, holds) = piece.as_object().unwrap().iter().next().unwrap();
            holds
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or("#")
                .to_owned()
        };
        let line = |line: &Value| -> String {
            line["pieces"]
                .as_array()
                .unwrap()
                .iter()
                .map(piece)
                .collect()
        };
        let paragraph = |each: &Value| {
            each.as_array()
                .unwrap()
                .iter()
                .map(line)
                .collect::<Vec<_>>()
                .join("\n")
        };
        let all: Vec<String> = paragraphs
            .as_array()
            .unwrap()
            .iter()
            .map(paragraph)
            .collect();
        all.join("\n\n")
    }

    /// A notice as Agent Coordination records it.
    fn switched_off() -> Value {
        json!({
            "title": "Key Guard was turned off on this computer.", "body": "Your chats go on without it.",
            "words": {
                "title": {"code": "chat_module_gone", "values": {"how": "stopped", "module": {"id": "key-guard", "name": "Key Guard"}}},
                "body": {"code": "chat_module_gone_more"},
            },
        })
    }

    #[test]
    fn a_notice_names_the_computer_that_sent_it() {
        let words = &asked(switched_off(), "en-GB")["ok"]["words"];
        assert_eq!(words["language"], "en");
        assert_eq!(text(&words["title"]), "Key Guard was turned off on Studio.");
        assert!(text(&words["body"]).starts_with("Your chats go on without it."));
    }

    #[test]
    fn it_speaks_the_language_of_the_app() {
        let words = &asked(switched_off(), "de-AT")["ok"]["words"];
        assert_eq!(words["language"], "de");
        let title = text(&words["title"]);
        assert!(
            title.contains("Studio") && !title.contains("turned off"),
            "{title}"
        );
    }

    #[test]
    fn what_somebody_wrote_stays_as_it_was_filed() {
        let mut question = json!({
            "title": "Mara has waited a minute for your answer.", "body": "Can I ship {this}?",
            "words": {
                "title": {"code": "fonso_waits_for_answer", "values": {"fonso": {"id": "head-a", "name": "Mara"}, "waited": 60000}},
                "body": "as_written",
            },
        });
        let words = &asked(question.clone(), "en")["ok"]["words"];
        assert_eq!(text(&words["title"]), "Mara has waited # for your answer.");
        assert_eq!(words["body"], Value::Null);
        // One that can't be read costs the words of the whole notice, never the notice.
        question["words"]["title"]["values"] = json!({});
        assert_eq!(asked(question, "en"), json!({"ok": {"words": null}}));
    }

    #[test]
    fn a_notice_that_is_over_says_how_in_the_language_of_the_app() {
        let recorded = include_str!("../../../../AlfonsoTests/Fixtures/notice-words-v1/rooms.json");
        fn resolved(from: &Value) -> Vec<Value> {
            match from {
                Value::Object(members)
                    if members
                        .get("words")
                        .is_some_and(|words| words.get("resolution").is_some()) =>
                {
                    vec![from.clone()]
                }
                Value::Object(members) => members.values().flat_map(resolved).collect(),
                Value::Array(all) => all.iter().flat_map(resolved).collect(),
                _ => vec![],
            }
        }
        let over = resolved(&serde_json::from_str(recorded).unwrap());
        assert!(!over.is_empty());
        for notice in over {
            let filed = notice["resolution"].as_str().unwrap().to_owned();
            let words = asked(notice, "tr")["ok"]["words"].clone();
            let says = text(&words["resolution"]);
            assert!(!says.is_empty() && says != filed, "{filed}: {says}");
        }
    }

    #[test]
    fn a_notice_without_words_stays_as_it_was_filed() {
        let says = asked(json!({"title": "The build is ready.", "body": null}), "de");
        assert_eq!(says, json!({"ok": {"words": null}}));
        assert_eq!(read(b"{}")["refused"]["bad_request"]["part"], "notice");
    }
}
