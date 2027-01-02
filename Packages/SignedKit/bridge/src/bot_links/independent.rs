//! Questions that don't depend on an open Bot links page.

use std::collections::HashMap;

use bot_links::{Change, Device, Said, Then, chats::List, words};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply,
    rules_handle::{self, BadRequest},
    say::Say,
};

use super::{
    Answer, Drawing, Keys, Projection, outcome, projection,
    wire::{ComputerSays, FonsoSays},
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Words {
    Plain {
        languages: Vec<String>,
    },
    StayBehind {
        languages: Vec<String>,
        fonso: FonsoSays,
        body: String,
        to: ComputerSays,
    },
}

impl Words {
    fn answer(self) -> Value {
        match self {
            Self::Plain { languages } => {
                let language = Language::choose(&languages);
                json!({"verify": words::verify(language).say(), "cancel": words::cancel(language).say(),
                    "give_away": words::give_away(language).say(), "token_left": words::token_left(language).say()})
            }
            Self::StayBehind {
                languages,
                fonso,
                body,
                to,
            } => {
                let fonso = fonso.into();
                let to = to.into();
                List::read(body.as_bytes())
                    .and_then(|list| bot_links::stay_behind(&fonso, &list))
                    .map_or(Value::Null, |bots| {
                        words::stay_behind(Language::choose(&languages), &fonso, &bots, &to).say()
                    })
            }
        }
    }
}

/// Words that don't need a handle.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_bot_links_words(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { crate::input(request, len) };
    let (_, says) = rules_handle::start(request, |words: Words| {
        ((), json!({"value": words.answer()}))
    });
    // SAFETY: the caller supplies the reply slot.
    unsafe { reply.write(says) };
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Deleting {
    languages: Vec<String>,
    provider: String,
    credential: String,
    lists: Vec<Reading>,
    is_everyone: bool,
    names: HashMap<String, String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reading {
    computer: ComputerSays,
    body: String,
}

/// A pending removal before a key can be deleted. It never uses the list of whichever Fonso happens to be open.
pub struct RulesBotRemoval(Option<Removal>);

struct Removal {
    language: Language,
    change: Option<Change>,
    only_lost: bool,
}

impl Deleting {
    fn answer(self) -> (Option<RulesBotRemoval>, Value) {
        let lists: Vec<_> = self
            .lists
            .into_iter()
            .map(|one| (one.computer.into(), List::read(one.body.as_bytes())))
            .collect();
        let is_everyone = self.is_everyone && lists.iter().all(|(_, list)| list.is_some());
        let read = lists.iter().filter_map(|(computer, list)| {
            Some(Said {
                computer,
                device: Device::Phone,
                list: list.as_ref()?,
            })
        });
        let Some(token) =
            bot_links::token_in_use(&self.provider, &self.credential, read, is_everyone, |id| {
                self.names.get(id).cloned()
            })
        else {
            return (None, Value::Null);
        };
        let language = Language::choose(&self.languages);
        let says = words::deleting_token(language, &token);
        let remove = token.remove().zip(token.fonso()).map(|(change, fonso)| {
            let mut request = projection::request(change.request());
            request["computer"] = json!(fonso.computer.id);
            request
        });
        let removal = token.remove().cloned().map(|change| {
            RulesBotRemoval(Some(Removal {
                language,
                change: Some(change),
                only_lost: false,
            }))
        });
        (
            removal,
            json!({"goes": says.goes.say(), "then": says.then.say(), "remove": remove}),
        )
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Answered {
    answer: Answer,
    at: i64,
    list: Option<String>,
}

impl Removal {
    fn answered(&mut self, request: Answered) -> Result<Value, BadRequest> {
        let Some(change) = self.change.as_ref() else {
            return Ok(Value::Null);
        };
        let is_lost = matches!(request.answer, Answer::Lost {});
        if self.only_lost && !is_lost {
            return Ok(Value::Null);
        }
        // For loss reconciliation the app supplies a fresh reading from the computer that got the removal.
        let list = request
            .list
            .as_deref()
            .and_then(|body| List::read(body.as_bytes()));
        let Some(after) = outcome(change, request.answer, list.as_ref(), request.at) else {
            return Ok(json!({"is_open": true}));
        };
        let mut keys = Keys::default();
        let after_reply = Projection {
            language: self.language,
            drawing: Drawing::Detached,
            keys: &mut keys,
            service: None,
        }
        .after(&after, None, None, None);
        let is_gone = if is_lost {
            list.as_ref().map(|list| change.stands_in(list))
        } else {
            None
        };
        if after.then == Then::ReadAndAsk {
            self.only_lost = true;
        } else {
            self.change = None;
        }
        // Ask to delete the key again at Sign-ins & keys. There is no numbered Bot links button to press here.
        Ok(json!({"after": after_reply, "can_retry": after.again.is_some(), "is_gone": is_gone}))
    }
}

/// What goes with a key, and a continuation only when the crate says to remove a bot first.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_bot_links_deleting_token(
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) -> *mut RulesBotRemoval {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { crate::input(request, len) };
    let (removal, says) = rules_handle::start(request, |deleting: Deleting| {
        let (removal, value) = deleting.answer();
        (removal, json!({"value": value}))
    });
    unsafe { reply.write(says) };
    removal.flatten().map_or(std::ptr::null_mut(), |removal| {
        Box::into_raw(Box::new(removal))
    })
}

/// What came of the removal. A finished change cannot be answered twice.
///
/// # Safety
/// `removal` is NULL or exclusively borrowed from the constructor; the other pointers follow the constructor.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_bot_removal_answered(
    removal: *mut RulesBotRemoval,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    let says = match unsafe { removal.as_mut() } {
        Some(removal) => rules_handle::run(
            &mut removal.0,
            unsafe { crate::input(request, len) },
            |removal, request| Ok(json!({"value": removal.answered(request)?})),
        ),
        None => rules_handle::bad_request("removal"),
    };
    unsafe { reply.write(says) };
}

/// Releases the continuation. NULL is allowed.
///
/// # Safety
/// A non-NULL `removal` must be a live allocation from the constructor, not freed or in use by another call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_bot_removal_free(removal: *mut RulesBotRemoval) {
    if !removal.is_null() {
        // SAFETY: the caller gives back the continuation's unique ownership.
        drop(unsafe { Box::from_raw(removal) });
    }
}
