//! Replies take the crate's actions in order. Only routing ids are translated; finished texts are never parsed here.

use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Value, json};
use signed_answers::{
    Action, Answer, Call, Card, CardEnd, Key, Line, NotGranted, Outcome, Receipt, RecordsState,
    Said, StorageTrouble, VaultEnd, VaultState,
};

use super::Ids;
use crate::say::{Say, enums, members, object, structs, words};

impl Ids {
    pub(super) fn card(&self, card: &Card) -> Value {
        let Card {
            computer,
            id,
            round,
        } = card;
        json!({"computer": self.name(*computer), "id": id, "round": round})
    }

    fn key(&self, key: &Key) -> Value {
        match key {
            Key::Yes(key) => json!({"yes": {"key": key.0}}),
            Key::Vault(card) => json!({"vault": {"card": self.card(card)}}),
            Key::Card(card) => json!({"card": {"card": self.card(card)}}),
            Key::Records(computer, key) => {
                json!({"records": {"computer": self.name(*computer), "key": key}})
            }
        }
    }

    fn line(&self, line: &Line) -> Value {
        match line {
            Line::Yes(line) => json!({"yes": {"line": self.say_vault_line(line)}}),
            Line::Card(line) => json!({"card": {"line": self.say_card_line(line)}}),
            Line::Records(line) => json!({"records": {"line": self.say_records_line(line)}}),
        }
    }

    pub(super) fn say(&self, action: &Action) -> Value {
        match action {
            Action::Store(key, line) => {
                json!({"store": {"key": self.key(key), "line": self.line(line)}})
            }
            Action::Delete(key) => json!({"delete": {"key": self.key(key)}}),
            Action::CardFinished(line, end) => {
                json!({"card_finished": {"line": self.say_card_line(line), "end": end.say()}})
            }
            Action::CardHeard(computer) => {
                json!({"card_heard": {"computer": self.name(*computer)}})
            }
            Action::Send {
                change,
                computer,
                call:
                    Call {
                        service,
                        operation,
                        params,
                    },
                time,
            } => json!({
                "send": {"change": change.0, "call": {"computer": self.name(*computer), "service": service, "operation": operation, "params": params}, "time": time},
            }),
            Action::Register(computer) => json!({"register": {"computer": self.name(*computer)}}),
            Action::Receipt(key, receipt) => {
                json!({"receipt": {"key": key.0, "receipt": receipt.say()}})
            }
            Action::Vault(card, state) => {
                let said = match state {
                    VaultState::Over(VaultEnd::MayBeAllowed { said }) => said.say(),
                    _ => Value::Null,
                };
                json!({"vault": {"card": self.card(card), "stage": state.say(), "said": said}})
            }
            Action::NotMine(change, outcome) => {
                json!({"not_mine": {"change": change.0, "outcome": outcome.say()}})
            }
            Action::Records {
                computer,
                key,
                about,
                state,
            } => json!({
                "records": {"computer": self.name(*computer), "key": key, "about": about, "state": state.say()},
            }),
        }
    }
}

structs! {
    NotGranted { request, code }
}

words! {
    StorageTrouble { Full => "full", Other => "other", }
}

enums! {
    CardEnd {
        CardEnd::Done => "done"(),
        CardEnd::Refused(code) => "refused"(code),
        CardEnd::TooOld => "too_old"(),
        CardEnd::Unpaired => "unpaired"(),
    }
    Receipt {
        Receipt::Kept => "kept"(),
        Receipt::NotStored(trouble) => "not_stored"(trouble),
        Receipt::NotSent => "not_sent"(),
        Receipt::MaybeSent => "maybe_sent"(),
    }
    Outcome {
        Outcome::Ran(answer) => "ran"(answer),
        Outcome::DidNotRun { updating } => "did_not_run"(updating),
        Outcome::Unknown => "unknown"(),
        Outcome::LeftOut => "left_out"(),
    }
    RecordsState {
        RecordsState::UnderWay => "under_way"(),
        RecordsState::Unsure => "unsure"(),
        RecordsState::Taken => "taken"(),
        RecordsState::Refused(code) => "refused"(code),
        RecordsState::NotSent => "not_sent"(),
        RecordsState::MaybeSent => "maybe_sent"(),
    }
    Said {
        Said::Code(code) => "code"(code),
        Said::Unreadable => "unreadable"(),
    }
    VaultEnd {
        VaultEnd::Allowed { left_out, heard } => "allowed"(left_out, heard),
        VaultEnd::NotAllowed { granted, refused } => "not_allowed"(granted, refused),
        VaultEnd::Refused(code) => "refused"(code),
        VaultEnd::MayBeAllowed { said: _ } => "may_be_allowed"(),
        VaultEnd::NeedsAnotherYes => "needs_another_yes"(),
        VaultEnd::TooLate => "too_late"(),
    }
}

impl Say for VaultState {
    fn say(&self) -> Value {
        match self {
            Self::Asking => json!({"asking": {}}),
            Self::Unsure => json!({"unsure": {}}),
            Self::Telling => json!({"telling": {}}),
            Self::Over(end) => end.say(),
        }
    }
}

impl Say for Answer {
    fn say(&self) -> Value {
        match self {
            Self::Body(body) => json!({"body": {"body": STANDARD.encode(body)}}),
            Self::Refused {
                code,
                detail,
                message,
            } => json!({
                "refused": {"code": code, "detail": detail.as_ref().map(|bytes| STANDARD.encode(bytes)), "message": message}
            }),
        }
    }
}
