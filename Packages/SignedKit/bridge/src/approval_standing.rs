//! C interface to the approval key at one paired computer.

use ::approval_standing::{self as rules, PhoneKey};
use approval_words::{
    Device, Heading,
    standing::{AskAgainWords, VaultWords},
};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply,
    bytes::Bytes,
    rules_handle::{self, BadRequest, page_handle},
    say::{Say, members, object, structs, words},
};
use rules::{AskAgain, AskFailed, Note, Standing as KeyStanding, View};

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Standing {
    Counts,
    Waits,
    NotListed,
    NotKnown,
    NoKey,
}

impl From<Standing> for rules::Standing {
    fn from(value: Standing) -> Self {
        match value {
            Standing::Counts => Self::Counts,
            Standing::Waits => Self::Waits,
            Standing::NotListed => Self::NotListed,
            Standing::NotKnown => Self::NotKnown,
            Standing::NoKey => Self::NoKey,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Session {
    id: u64,
    pairing: String,
    account: String,
    key: Option<String>,
    offers_standing: bool,
    offers_register: bool,
}

impl From<Session> for rules::Session {
    fn from(value: Session) -> Self {
        let Session {
            id,
            pairing,
            account,
            key,
            offers_standing,
            offers_register,
        } = value;
        Self {
            id,
            pairing,
            account,
            key,
            offers_standing,
            offers_register,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Front {
    Settings { card: String },
    Verify { request: String },
    Computer {},
}

impl From<Front> for rules::Front {
    fn from(value: Front) -> Self {
        match value {
            Front::Settings { card } => Self::Settings { card },
            Front::Verify { request } => Self::Verify { request },
            Front::Computer {} => Self::Computer,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum End {
    Sent,
    Refused,
    Unknown,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Event {
    Session { session: Option<Session> },
    Front { front: Option<Front> },
    Answered { number: u64, reply: Option<Bytes> },
    AskAgain {},
    Asked { number: u64, end: End },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Start {}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Question {
    View {},
    MayLeave { number: u64 },
}

struct Live(PhoneKey);

impl Live {
    fn new(_: Start) -> (Self, Value) {
        let live = Self(PhoneKey::default());
        let view = live.0.view().say();
        (live, view)
    }

    fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let actions = self.0.handle(match event {
            Event::Session { session } => rules::Event::Session(session.map(Into::into)),
            Event::Front { front } => rules::Event::Front(front.map(Into::into)),
            Event::Answered { number, reply } => rules::Event::Answered {
                number: rules::Number(number),
                reply: reply.map(|bytes| bytes.0),
            },
            Event::AskAgain {} => rules::Event::AskAgain,
            Event::Asked { number, end } => rules::Event::Asked {
                number: rules::Number(number),
                end: match end {
                    End::Sent => rules::AskEnd::Sent,
                    End::Refused => rules::AskEnd::Refused,
                    End::Unknown => rules::AskEnd::Unknown,
                },
            },
        });
        Ok(json!({"actions": actions.say(), "view": self.0.view().say()}))
    }

    fn ask(&mut self, question: Question) -> Value {
        match question {
            Question::View {} => self.0.view().say(),
            Question::MayLeave { number } => self.0.may_leave(rules::Number(number)).into(),
        }
    }
}

page_handle!(
    RulesApprovalStanding,
    rules_approval_standing_new,
    rules_approval_standing_handle,
    rules_approval_standing_ask,
    rules_approval_standing_free
);

impl Say for rules::Action {
    fn say(&self) -> Value {
        match self {
            Self::Read { number, session } => {
                json!({"read": {"number": number.0, "session": session}})
            }
            Self::Register {
                number,
                session,
                key,
            } => json!({"register": {"number": number.0, "session": session, "key": key}}),
        }
    }
}

words! {
    KeyStanding { Counts => "counts", Waits => "waits", NotListed => "not_listed", NotKnown => "not_known", NoKey => "no_key", }
    AskFailed { Refused => "refused", Unknown => "unknown", }
    Note { Waits => "waits", NotListed => "not_listed", }
}

structs! {
    View { standing, ask_again }
    AskAgain { can_press, is_under_way, failed }
    AskAgainWords { note, ask_again, failed }
    VaultWords { text, command }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Phone {
    Iphone,
    Ipad,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Words {
    computer: String,
    device: Phone,
    languages: Vec<String>,
}

impl Words {
    fn say<T>(&self, put: impl FnOnce(&str, Device, Language) -> T) -> T {
        let device = match self.device {
            Phone::Iphone => Device::IPhone,
            Phone::Ipad => Device::IPad,
        };
        put(&self.computer, device, Language::choose(&self.languages))
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Failed {
    Refused,
    Unknown,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Info {
    Verify {
        standing: Standing,
        words: Words,
    },
    OnItsPage {
        failed: Option<Failed>,
        can_press: bool,
        is_under_way: bool,
        words: Words,
    },
    /// What stands where a computer's sign-ins would be while it keeps its vault from this phone. `fingerprint` is the phone's own.
    Vault {
        fingerprint: String,
        words: Words,
    },
}

/// Reads the shared page for a standing without changing a handle.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_approval_standing_info(
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    let (_, says) = rules_handle::start(unsafe { crate::input(request, len) }, |info: Info| {
        let value = match info {
            Info::Verify { standing, words } => {
                let rules::Verify { note, may_say_yes } = rules::verify(standing.into());
                let heading: Option<Heading> = note.map(|note| {
                    words.say(|computer, device, language| {
                        approval_words::standing::verify(note, computer, device, language)
                    })
                });
                json!({"note": note.say(), "may_say_yes": may_say_yes, "words": heading.say()})
            }
            Info::OnItsPage {
                failed,
                can_press,
                is_under_way,
                words,
            } => {
                let asks = AskAgain {
                    can_press,
                    is_under_way,
                    failed: failed.map(|failed| match failed {
                        Failed::Refused => AskFailed::Refused,
                        Failed::Unknown => AskFailed::Unknown,
                    }),
                };
                words
                    .say(|computer, device, language| {
                        approval_words::standing::on_its_page(&asks, computer, device, language)
                    })
                    .say()
            }
            Info::Vault { fingerprint, words } => words
                .say(|computer, device, language| {
                    approval_words::standing::vault(computer, &fingerprint, device, language)
                })
                .say(),
        };
        ((), value)
    });
    unsafe { reply.write(says) };
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use crate::{Reply, rules_handle::tests::unpack};

    #[test]
    fn the_vaults_sentence_names_the_computer_the_device_and_the_command() {
        for (device, named) in [("iphone", "this iPhone"), ("ipad", "this iPad")] {
            let asked = json!({"vault": {"fingerprint": "ec25", "words": {"computer": "Studio", "device": device, "languages": ["en"]}}})
                .to_string();
            let mut reply = Reply {
                bytes: std::ptr::null_mut(),
                len: 0,
            };
            // SAFETY: both pointers are valid for the call.
            unsafe {
                super::rules_approval_standing_info(asked.as_ptr(), asked.len(), &raw mut reply);
            }
            let words = unpack(reply)["ok"].take();
            assert_eq!(words["command"], "ck callosum vault-hold clear ec25");
            let text = words["text"].to_string();
            assert!(text.contains("Studio") && text.contains(named), "{text}");
        }
    }
}
