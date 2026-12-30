//! C interface to the shared rules for one open saved key edit.

use std::collections::BTreeMap;

use key_edit::{Action, Attempt, Event as Edit, KeyEdit, Kind, Looked, ReadId};
use sentences::Language;
use serde_json::{Value, json};

use crate::{
    Reply,
    rules_handle::{BadRequest, Numbers, page_handle},
};
use wire::{Answer, Card, Event, Question, Reading, Start};

mod projection;
mod wire;

struct Live {
    rules: KeyEdit,
    numbers: Numbers,
    reads: BTreeMap<u64, ReadId>,
    attempts: BTreeMap<u64, Attempt>,
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        (
            Self {
                rules: KeyEdit::new(start.name, start.member_id, start.computer),
                numbers: Numbers::default(),
                reads: BTreeMap::new(),
                attempts: BTreeMap::new(),
            },
            json!({"actions": []}),
        )
    }

    fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let value;
        let event = match event {
            Event::BeginRead {} => {
                let id = self.numbers.next();
                self.reads.insert(id, self.rules.begin_read());
                return Ok(json!({"reading": id, "actions": []}));
            }
            Event::Access { connected, changes } => Edit::Access {
                connected,
                changes: changes.into(),
            },
            Event::Read {
                id,
                reading,
                rule_ports,
            } => {
                let id = self.reads.remove(&id).ok_or(BadRequest("reading"))?;
                let reading = match reading {
                    Reading::Row { body } => {
                        value = serde_json::from_slice::<Value>(&body.0).ok();
                        match &value {
                            Some(value) => key_edit::Reading::Row(Some(value)),
                            None => key_edit::Reading::Unavailable,
                        }
                    }
                    Reading::Gone {} => key_edit::Reading::Row(None),
                    Reading::Unavailable {} => key_edit::Reading::Unavailable,
                };
                Edit::Read {
                    id,
                    reading,
                    rule_ports,
                }
            }
            Event::WebsiteChanged { field, text } => Edit::WebsiteChanged(field, text),
            Event::WebsiteLeft { field } => Edit::WebsiteLeft(field),
            Event::AddWebsite {} => Edit::AddWebsite,
            Event::RemoveWebsite { field } => Edit::RemoveWebsite(field),
            Event::CancelWebsites {} => Edit::CancelWebsites,
            Event::OpenReplace {} => Edit::OpenReplace,
            Event::CloseReplace {} => Edit::CloseReplace,
            Event::KeyChanged { looked } => Edit::KeyChanged(looked.into()),
            Event::Press {
                part,
                unix_ms,
                random,
            } => part.with(unix_ms, random),
            Event::Ended { attempt, answer } => {
                let attempt = self
                    .attempts
                    .remove(&attempt)
                    .ok_or(BadRequest("attempt"))?;
                let answer = match answer {
                    Answer::Answered { body } => {
                        value = serde_json::from_slice::<Value>(&body.0).ok();
                        value
                            .as_ref()
                            .map_or(key_edit::Answer::Lost, key_edit::Answer::Answered)
                    }
                    Answer::NotSent {} => key_edit::Answer::NotSent,
                    Answer::NotPrepared {} => key_edit::Answer::NotPrepared,
                    Answer::Lost {} => key_edit::Answer::Lost,
                };
                Edit::Ended(attempt, answer)
            }
            Event::Close {} => Edit::Close,
            Event::PairingEnded {} => Edit::PairingEnded,
        };
        let actions = self.rules.apply(event);
        Ok(
            json!({"actions": actions.into_iter().map(|action| self.action(action)).collect::<Vec<_>>()}),
        )
    }

    fn action(&mut self, action: Action) -> Value {
        let attempt = match &action {
            Action::Websites { attempt, .. } | Action::Key { attempt, .. } => {
                let number = self.numbers.next();
                self.attempts.insert(number, *attempt);
                number
            }
            _ => 0,
        };
        projection::action(action, attempt)
    }

    fn ask(&mut self, question: Question) -> Result<Value, BadRequest> {
        match question {
            Question::Page { languages } => {
                let l = Language::choose(&languages);
                Ok(projection::page(self.rules.page(l), l))
            }
            Question::MayDispatch { attempt } => {
                let attempt = self.attempts.get(&attempt).ok_or(BadRequest("attempt"))?;
                Ok(json!(self.rules.may_dispatch(*attempt)))
            }
        }
    }
}

page_handle!(
    RulesKeyEdit,
    rules_key_edit_new,
    rules_key_edit_handle,
    rules_key_edit_ask,
    rules_key_edit_free,
    Live::ask
);

/// Reads the shared page for a single list row without keeping a handle.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_key_edit_card(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { crate::input(request, len) };
    let says = crate::rules_handle::run(&mut Some(()), request, |_, card: Card| {
        let row: Value = serde_json::from_slice(&card.row.0).map_err(|_| BadRequest("row"))?;
        let name = row["name"].as_str().ok_or(BadRequest("row"))?;
        let mut rules = KeyEdit::new(name.to_owned(), card.member_id, card.computer);
        rules.apply(Edit::Access {
            connected: true,
            changes: card.changes.into(),
        });
        let id = rules.begin_read();
        rules.apply(Edit::Read {
            id,
            reading: key_edit::Reading::Row(Some(&row)),
            rule_ports: false,
        });
        let l = Language::choose(&card.languages);
        Ok(projection::card(rules.page(l), l))
    });
    unsafe { reply.write(says) };
}

/// Judges borrowed replacement bytes. No bytes are copied into a request or a reply.
///
/// # Safety
/// `bytes` is NULL or points to `len` readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_key_edit_look(bytes: *const u8, len: usize, kind: u8) -> u8 {
    let kind = match kind {
        0 => Kind::ApiKey,
        1 => Kind::Login,
        _ => return 5,
    };
    // SAFETY: the caller promises the pointer for this call.
    match key_edit::look(unsafe { crate::input(bytes, len) }, kind) {
        Looked::Empty => 0,
        Looked::Fine => 1,
        Looked::NeverInAHeader => 2,
        Looked::TooShort => 3,
        Looked::Placeholder => 4,
        Looked::CantBeSent => 5,
        Looked::TooLong => 6,
    }
}

#[cfg(test)]
mod tests;
