//! What went wrong in a part of CortexKit, in the person's language.

use std::{
    collections::BTreeMap,
    panic::{AssertUnwindSafe, catch_unwind},
};

use cause_words::{
    Asked, Causes, Names, Quote, Reader, Step, Told, Where, command_title, details, link_title,
    on_computer, tell,
};
use sentences::{Language, Of, Piece, Sentence, TimeForm};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply, input,
    say::{Say, enums, members, object, words},
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Tell {
    /// The object that has the member `causes`: a refusal's detail, a row of a list, or an answer.
    object: Value,
    /// The id of the part of CortexKit that answered.
    module: String,
    /// Whether the request could cost or change something.
    changes: bool,
    /// Whether exactly this request can go out once more and is never done twice.
    same_again: bool,
    computer: ComputerSays,
    /// The languages of the app, the wanted one first.
    languages: Vec<String>,
    names: NamesSay,
    /// The program's own message, only for the text to copy.
    message: Option<String>,
}

/// The computer that all of this is about. It's always another one than the phone.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ComputerSays {
    /// Empty when the app has no name for it.
    name: String,
    id: Option<String>,
}

/// What the app itself calls things, each by its id.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct NamesSay {
    computers: BTreeMap<String, String>,
    fonsos: BTreeMap<String, String>,
    projects: BTreeMap<String, String>,
    providers: BTreeMap<String, String>,
    modules: BTreeMap<String, String>,
}

impl Names for NamesSay {
    fn name(&self, of: Of, id: &str) -> Option<String> {
        let names = match of {
            Of::Computer => &self.computers,
            Of::Fonso => &self.fonsos,
            Of::Project => &self.projects,
            Of::Provider => &self.providers,
            Of::Module => &self.modules,
            // These have their names in the crate or in what the program has sent.
            Of::Program | Of::Model | Of::Other => return None,
        };
        names.get(id).cloned()
    }
}

/// With the text to copy beside it, because that needs the cause as it came.
struct Line {
    told: Told,
    /// Where the command of `told` is typed. It stands above it.
    command_title: Sentence,
    /// What stands on the button that opens the page of `told`.
    link_title: Sentence,
    details: String,
}

impl Say for Line {
    fn say(&self) -> Value {
        let Self {
            told,
            command_title,
            link_title,
            details,
        } = self;
        let Told {
            module,
            code,
            group,
            is_known,
            says,
            short,
            help,
            command,
            // It's in the title already.
            command_on: _,
            link,
            quotes,
            step,
            page,
            about,
            can_try_again,
            doubt,
        } = told;
        let command = &command.map(|text| Titled {
            title: command_title,
            text: text.to_owned(),
        });
        let link = &link.map(|address| Titled {
            title: link_title,
            text: address.to_owned(),
        });
        members!(
            module,
            code,
            group,
            is_known,
            says,
            short,
            help,
            command,
            link,
            quotes,
            step,
            page,
            about,
            can_try_again,
            doubt,
            details
        )
    }
}

/// A command for a terminal below the computer on which it's typed, or the address of a page below the words of its button.
struct Titled<'a> {
    title: &'a Sentence,
    text: String,
}

impl Say for Titled<'_> {
    fn say(&self) -> Value {
        let Self { title, text } = self;
        let title: &Sentence = title;
        members!(title, text)
    }
}

impl Say for Quote {
    fn say(&self) -> Value {
        let Self { text, from } = self;
        members!(text, from)
    }
}

impl Say for Sentence {
    fn say(&self) -> Value {
        let Self { language, pieces } = self;
        let language = &language.tag();
        members!(language, pieces)
    }
}

impl Say for Of {
    fn say(&self) -> Value {
        match self {
            Self::Fonso => "fonso",
            Self::Computer => "computer",
            Self::Project => "project",
            Self::Provider => "provider",
            Self::Program => "program",
            Self::Module => "module",
            Self::Model => "model",
            Self::Other => "other",
        }
        .into()
    }
}

impl Say for TimeForm {
    fn say(&self) -> Value {
        match self {
            Self::Moment => "moment",
            Self::Day => "day",
            Self::Left => "left",
        }
        .into()
    }
}

// Written out, so that a step that the crate adds stops the build here and gets its page in the app.
words! {
    Step {
        SignInAgain => "sign_in_again",
        OpenSignIns => "open_sign_ins",
        UnlockVault => "unlock_vault",
        ReplaceKey => "replace_key",
        RemoveOneKey => "remove_one_key",
        OpenSettings => "open_settings",
        OpenPermissions => "open_permissions",
        OpenUpdates => "open_updates",
        RestartModule => "restart_module",
        InstallProgram => "install_program",
        ChooseModel => "choose_model",
        RaiseLimit => "raise_limit",
        OpenProvider => "open_provider",
        OpenApprovals => "open_approvals",
        SignInToCortexkit => "sign_in_to_cortexkit",
        UpdateApp => "update_app",
        DownloadModel => "download_model",
        OpenFonsos => "open_fonsos",
        RepairRoom => "repair_room",
        OpenAutomations => "open_automations",
    }
}

enums! {
    Piece {
        Piece::Words(text) => "words"(text),
        Piece::Name { text, of, id } => "name"(text, of, id),
        Piece::Quote { text, from } => "quote"(text, from),
        Piece::Count(count) => "count"(count),
        Piece::Size(bytes) => "size"(bytes),
        Piece::Money { nanos, currency } => "money"(nanos, currency),
        Piece::Time { at, form } => "time"(at, form),
        Piece::Duration(milliseconds) => "duration"(milliseconds),
    }
}

fn read(request: &[u8]) -> Value {
    let Ok(asked) = serde_json::from_slice::<Tell>(request) else {
        return json!({"refused": {"bad_request": {"part": "causes"}}});
    };
    let language = Language::choose(&asked.languages);
    // An object without causes comes from an older program, and one whose causes can't be read has nothing to say here either. The app
    // goes on with its own sentence for both.
    let Some(causes) = Causes::from_object(&asked.object) else {
        return json!({"ok": {"told": []}});
    };
    let on: Where = on_computer(&asked.computer.name, asked.computer.id.as_deref(), language);
    let told = tell(
        &causes,
        &Asked {
            module: &asked.module,
            changes: asked.changes,
            same_again: asked.same_again,
            on: on.clone(),
        },
        &Reader {
            language,
            names: &asked.names,
        },
    );
    let lines: Vec<Line> = (causes.iter().zip(told))
        .map(|(cause, told)| Line {
            details: details(&told, cause, asked.message.as_deref()),
            command_title: command_title(language, &told.command_on),
            link_title: link_title(language),
            told,
        })
        .collect();
    json!({"ok": {"told": lines.say()}})
}

/// Puts words to what a part of CortexKit has sent about a fault. **Never for a card that asks for a yes:** its words come from checked facts.
///
/// `request` is `{object, module, changes, same_again, computer: {name, id}, languages, names: {computers, fonsos, projects, providers, modules}, message}`,
/// where `object` has the member `causes`. The reply is `{told: [{module, code, group, is_known, says, short, help, command: {title, text}, link:
/// {title, text}, quotes: [{text, from}], step, page, about, can_try_again, doubt, details}]}`, one entry per cause and none without causes. A sentence
/// is `{language, pieces}`, and the text of a link is its address.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_causes(request: *const u8, len: usize, reply: *mut Reply) {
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

    fn asked(object: Value, language: &str) -> Value {
        read(
            json!({
                "object": object, "module": "insula", "changes": false, "same_again": false, "computer": {"name": "Studio", "id": null}, "languages": [language],
                "names": {"computers": {}, "fonsos": {}, "projects": {}, "providers": {"codex": "ChatGPT"}, "modules": {}},
                "message": "unauthorized",
            })
            .to_string()
            .as_bytes(),
        )
    }

    fn text(sentence: &Value) -> String {
        let piece = |piece: &Value| {
            let (_, holds) = piece.as_object().unwrap().iter().next().unwrap();
            holds["text"].as_str().unwrap().to_owned()
        };
        (sentence["pieces"].as_array().unwrap().iter())
            .map(piece)
            .collect()
    }

    #[test]
    fn a_refused_key_says_so_and_what_to_do() {
        let says = asked(
            json!({"account": "unread@example.com", "causes": [
                {"code": "key_refused", "group": "sign_in", "values": {"provider": {"id": "codex"}}},
            ]}),
            "en-GB",
        );
        let told = &says["ok"]["told"][0];
        assert_eq!(told["is_known"], true);
        assert!(text(&told["says"]).contains("ChatGPT"), "{told}");
        assert_eq!(told["says"]["language"], "en");
        assert_eq!(told["step"], "replace_key");
        assert_eq!(told["can_try_again"], true);
        assert!(told["details"].as_str().unwrap().contains("unauthorized"));
    }

    #[test]
    fn a_command_says_on_which_computer_it_is_typed() {
        let says = asked(
            json!({"causes": [{"module": "claustrum", "code": "grant_revocations_pending", "group": "internal"}]}),
            "en",
        );
        let command = &says["ok"]["told"][0]["command"];
        assert_eq!(command["text"], "ck doctor", "{says}");
        assert_eq!(text(&command["title"]), "In a terminal on Studio:");
    }

    #[test]
    fn a_page_that_helps_has_its_address_and_the_words_of_its_button() {
        let says = asked(
            json!({"causes": [{"module": "synapse", "code": "gpu_driver_old", "group": "update", "values": {"needed": "580.65"}}]}),
            "de",
        );
        let told = &says["ok"]["told"][0];
        let address = told["link"]["text"].as_str().unwrap();
        assert!(address.starts_with("https://"), "{told}");
        assert_eq!(told["link"]["title"]["language"], "de");
        assert_eq!(told["command"], Value::Null);
    }

    /// A provider whose page nobody has looked up gets no button.
    #[test]
    fn a_used_up_credit_leads_to_the_providers_page_if_there_is_one() {
        let told = |provider: &str| {
            asked(
                json!({"causes": [{"module": "colliculus", "code": "provider_credit_used_up", "group": "limit",
                    "values": {"provider": {"id": provider}}, "page": "https://example.com"}]}),
                "en",
            )["ok"]["told"][0]
                .clone()
        };
        let known = told("elevenlabs");
        assert_eq!(known["step"], "open_provider", "{known}");
        assert_eq!(known["page"], "https://elevenlabs.io/app/subscription");
        let unknown = told("nobody-knows-it");
        assert_eq!(
            (&unknown["step"], &unknown["page"]),
            (&Value::Null, &Value::Null)
        );
    }

    /// The CortexKit service says that another part has stopped, and a button may restart only that one.
    #[test]
    fn a_step_says_whose_part_it_is_about() {
        let says = asked(
            json!({"causes": [{"module": "subc", "code": "part_stopped", "group": "other", "values": {"module": {"id": "insula"}}}]}),
            "en",
        );
        let told = &says["ok"]["told"][0];
        assert_eq!(
            (&told["module"], &told["about"]),
            (&json!("subc"), &json!("insula"))
        );
        assert_eq!(told["step"], "restart_module");
        assert_eq!(told["link"], Value::Null);
    }

    #[test]
    fn a_code_from_a_newer_program_gets_the_sentence_of_its_group() {
        let says = asked(
            json!({"causes": [{"code": "from_next_year", "group": "limit"}]}),
            "de",
        );
        let told = &says["ok"]["told"][0];
        assert_eq!(told["is_known"], false);
        assert_eq!(told["says"]["language"], "de");
        assert!(!text(&told["says"]).is_empty());
    }

    #[test]
    fn nothing_is_said_without_causes_or_with_unreadable_ones() {
        for object in [json!({}), json!(null), json!({"causes": "no list"})] {
            assert_eq!(asked(object, "en"), json!({"ok": {"told": []}}));
        }
    }

    #[test]
    fn what_is_no_request_is_refused() {
        for request in ["", "{}", r#"{"object": {}}"#] {
            assert_eq!(
                read(request.as_bytes()),
                json!({"refused": {"bad_request": {"part": "causes"}}})
            );
        }
    }
}
