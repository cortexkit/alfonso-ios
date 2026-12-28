//! Display words of a permission row, an answer history entry or a question, without changing what was served.

use std::panic::{AssertUnwindSafe, catch_unwind};

use card_words::{Reader, on_computer, read_beside, read_entry, read_row};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Map, Value, json};

use crate::{
    Reply,
    causes::{ComputerSays, NamesSay},
    input,
    notices::paragraphs,
};

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Kind {
    Row,
    Entry,
    Question,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Asked {
    kind: Kind,
    record: Value,
    module: String,
    computer: ComputerSays,
    languages: Vec<String>,
    names: NamesSay,
}

fn read(request: &[u8]) -> Value {
    let Ok(asked) = serde_json::from_slice::<Asked>(request) else {
        return json!({"refused": {"bad_request": {"part": "permission_words"}}});
    };
    let language = Language::choose(&asked.languages);
    let on = on_computer(&asked.computer.name, asked.computer.id.as_deref(), language);
    let reader = Reader {
        language,
        names: &asked.names,
    };
    let words = match asked.kind {
        Kind::Question => {
            let question = asked.record["text"].as_str().and_then(|text| {
                read_beside(text, &asked.record["words"], &asked.module, &on, &reader)
            });
            return json!({"ok": {"words": question.map(|text| {
                json!({"language": language.tag(), "texts": {"text": paragraphs(&card_words::Text::Ours(text))}})
            })}});
        }
        Kind::Row => read_row(&asked.record, &asked.module, &on, &reader),
        Kind::Entry => read_entry(&asked.record, &asked.module, &on, &reader),
    };
    let words = words.map(|words| {
        let texts: Map<String, Value> = words
            .all()
            .map(|(path, text)| (path.to_owned(), paragraphs(text)))
            .collect();
        json!({"language": words.language.tag(), "texts": texts})
    });
    json!({"ok": {"words": words}})
}

/// `request` is `{kind, record, module, computer, languages, names}`. `kind` is `row`, `entry` or `question`, `record` is the served
/// JSON object, or `{text, words}` for a question, and `module` is the id of the part of CortexKit that wrote it. As in `rules_notice`,
/// `computer` describes the source computer, `languages` lists preferred languages, and `names` holds display names by ID. The reply is
/// `{words: null}` for an unreadable record, otherwise `{words: {language, texts}}`. The keys of `texts` are paths relative to `words` in
/// the served object. A present null means to show the filed text as written; an absent path has no words. Other values are paragraphs of
/// lines, as in `rules_notice`. A question has the one path `text`, and only if the English of its words is the served text, letter for
/// letter, because the person says yes to that text.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_permission_words(request: *const u8, len: usize, reply: *mut Reply) {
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

    fn asked(kind: &str, record: &Value, language: &str) -> Value {
        read(json!({
            "kind": kind, "record": record, "module": "prefrontal",
            "computer": {"name": "Studio", "id": null}, "languages": [language],
            "names": {"computers": {}, "fonsos": {}, "projects": {}, "providers": {}, "modules": {}},
        }).to_string().as_bytes())
    }

    const FILED: &str = "Messages in shared rooms don’t leave this computer.";

    fn row() -> Value {
        json!({
            "subject_label": "Chats", "scope_label": FILED, "line": FILED, "removal_note": FILED,
            "problem": {"text": FILED, "reason": "not_installed"},
            "words": {
                "subject_label": "as_written", "scope_label": {"code": "rooms_stuck"},
                "line": {"code": "rooms_stuck"}, "removal_note": {"code": "rooms_stuck"},
                "problem": {"code": "rooms_stuck"},
            },
        })
    }

    #[test]
    fn a_row_carries_every_text_and_names_its_computer() {
        let answer = asked("row", &row(), "en");
        let words = &answer["ok"]["words"];
        assert_eq!(words["language"], "en");
        let texts = words["texts"].as_object().unwrap();
        assert_eq!(texts["subject_label"], Value::Null);
        assert_eq!(texts.len(), 5);
        for path in ["scope_label", "line", "removal_note", "problem"] {
            let text = texts[path].to_string();
            assert!(text.contains("Studio"), "{path}: {text}");
            assert!(!text.contains("this computer"), "{path}: {text}");
        }
    }

    #[test]
    fn a_question_is_said_only_if_it_is_the_one_that_was_asked() {
        let question = |text: &str| json!({"text": text, "words": {"code": "rooms_stuck"}});
        let answer = asked("question", &question(FILED), "tr");
        let words = &answer["ok"]["words"];
        assert_eq!(words["language"], "tr");
        assert!(words["texts"]["text"].to_string().contains("Studio"));
        for other in [
            question("Pair this computer?"),
            json!({"text": FILED}),
            json!({}),
        ] {
            assert_eq!(
                asked("question", &other, "tr"),
                json!({"ok": {"words": null}})
            );
        }
    }

    #[test]
    fn a_recorded_question_of_connected_devices_is_said() {
        let recorded = "Let Alfonso on this computer answer approvals from \"Studio\"?";
        let answer = read(json!({
            "kind": "question", "module": "callosum", "languages": ["tr"],
            "record": {"text": recorded, "words": {"code": "allow_alfonso_to_answer_approvals", "module": "callosum", "values": {"target": "Studio"}}},
            "computer": {"name": "Laptop", "id": null},
            "names": {"computers": {}, "fonsos": {}, "projects": {}, "providers": {}, "modules": {}},
        }).to_string().as_bytes());
        let said = answer["ok"]["words"]["texts"]["text"].to_string();
        assert_eq!(answer["ok"]["words"]["language"], "tr");
        assert!(said.contains("Studio"), "{answer}");
    }

    #[test]
    fn a_bad_phrase_leaves_the_whole_row_as_filed() {
        let mut row = row();
        row["words"]["problem"]["code"] = json!("unknown_phrase");
        assert_eq!(asked("row", &row, "tr"), json!({"ok": {"words": null}}));
        assert_eq!(
            asked("row", &json!({"subject_label": "Chats"}), "tr"),
            json!({"ok": {"words": null}})
        );
        assert_eq!(
            read(b"{}")["refused"]["bad_request"]["part"],
            "permission_words"
        );
    }

    #[test]
    fn an_entry_keeps_paths_and_distinguishes_absent_words_from_as_written() {
        let phrase = json!({"code": "rooms_stuck"});
        let entry = json!({
            "summary": FILED, "title": "Leave out this title", "prompt": "Own words",
            "target": {"label": FILED}, "subject": {"label": FILED},
            "details": [{"label": "Chats", "value": FILED}], "refused": [{"label": FILED, "value": "Own words"}],
            "facts": [{"label": "Own words", "value": FILED}], "picked": [FILED], "choice": {"answer": FILED},
            "words": {
                "summary": phrase, "prompt": "as_written", "target": {"label": phrase}, "subject": {"label": phrase},
                "details": [{"label": "as_written", "value": phrase}], "refused": [{"label": phrase, "value": "as_written"}],
                "facts": [{"label": "as_written", "value": phrase}], "picked": [phrase], "choice": {"answer": phrase},
            },
        });
        let answer = asked("entry", &entry, "tr");
        let words = &answer["ok"]["words"];
        assert_eq!(words["language"], "tr");
        let texts = words["texts"].as_object().unwrap();
        for path in [
            "summary",
            "target/label",
            "subject/label",
            "choice/answer",
            "details/0/value",
            "refused/0/label",
            "facts/0/value",
            "picked/0",
        ] {
            let text = texts[path].to_string();
            assert!(
                text.contains("Studio") && !text.contains("Messages"),
                "{path}: {text}"
            );
        }
        for path in [
            "prompt",
            "details/0/label",
            "refused/0/value",
            "facts/0/label",
        ] {
            assert_eq!(texts[path], Value::Null, "{path}");
        }
        assert!(!texts.contains_key("title"));
    }
}
