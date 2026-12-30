//! C interface to the shared permissions rules. Replies use the `ok` or `refused` envelope.
//!
//! | Entry point | Request (one snake-case arm for handle and ask) | Reply inside `ok` |
//! |---|---|---|
//! | `new` | `{languages, device, check}` | Turn |
//! | `handle` | `computers {computers}`, `fonsos {fonsos}`, `language {languages}` | Turn |
//! | `handle` | `restore {computer, bytes}`, `read {computers}`, `heard {id, end, now}` | Turn |
//! | `handle` | `press {row}`, `press_confirm {row, computer}`, `press_confirm_all {holder, computer}`, `press_id {computer, module, id}` | Turn |
//! | `handle` | `again`, `dismiss`, `confirm {id, choice}`, `ended {id, end}` | Turn |
//! | `handle` | `prepared {id, end}`, `sign {id, public_key, now}`, `signed {id, end}`, `published {computer, about, state}` | Turn |
//! | `handle` | `can_dismiss_went_back {computers}`, `dismiss_went_back {computer, noticed_at_ms}`, `went_back_seen_ended {computer, noticed_at_ms, answered}` | Turn |
//! | `handle` | `put_away {id}`, `close`, `close_over_the_rules` | Turn |
//! | `ask` | `page {now}` | Page words, holders and notices |
//! | `ask` | `holder {key, now}`, `search {text, now}` | Holder words and rows, or matches |
//! | `ask` | `asking {cannot_sign?}` | `{asking}`: question, sheet, status, or null |
//! | `ask` | `to_keep {computer}`, `service_rules {computer}` | `{bytes}` or `{rules}` |
//!
//! An arm has one key even when it takes no fields (e.g. `{"close":{}}` or `{"read":{"computers":["studio"]}}`).
//! Times are Unix milliseconds. Bodies and signatures are base64. Params and publish metadata are opaque text.
//! Each turn hands out only the work produced by that call. Only `signing` describes work still in progress.

use std::{collections::HashMap, ptr};

use phone_permissions as phone;
use serde_json::{Value, json};

use crate::{Reply, approval::private_turn, input};

mod projection;
mod turn;
mod wire;

#[cfg(test)]
mod tests;

/// A stateful permissions handle. Calls must be serialized; a panic makes the handle unusable.
pub struct RulesPermissions(Option<Live>);

struct Live {
    rules: phone::Permissions,
    app: wire::App,
    computers: Vec<phone::Computer>,
    fonsos: Vec<phone::Fonso>,
    next: u64,
    asks: HashMap<u64, (phone::AskId, phone::ComputerKey)>,
    calls: HashMap<u64, (phone::CallId, phone::ComputerKey)>,
    prepares: HashMap<u64, (phone::PrepareId, phone::ComputerKey)>,
    signs: HashMap<u64, phone::SigningId>,
    question: Option<(u64, phone::QuestionId)>,
}

impl Live {
    fn new(app: wire::App) -> Self {
        let mut rules = phone::Permissions::new();
        rules.set_language(app.language());
        Self {
            rules,
            app,
            computers: Vec::new(),
            fonsos: Vec::new(),
            next: 0,
            asks: HashMap::new(),
            calls: HashMap::new(),
            prepares: HashMap::new(),
            signs: HashMap::new(),
            question: None,
        }
    }

    fn number(&mut self) -> u64 {
        self.next = self
            .next
            .checked_add(1)
            .expect("permissions id space exhausted");
        self.next
    }
}

#[derive(Clone, Copy)]
enum Refusal {
    BadRequest(&'static str),
    Panicked,
    Ended,
}

impl Refusal {
    fn reply(self) -> Reply {
        let refusal = match self {
            Self::BadRequest(part) => json!({"bad_request": {"part": part}}),
            Self::Panicked => json!({"panicked": {}}),
            Self::Ended => json!({"ended": {}}),
        };
        Reply::new(json!({"refused": refusal}).to_string())
    }
}

fn success(value: Value) -> Reply {
    Reply::new(json!({"ok": value}).to_string())
}

impl RulesPermissions {
    fn run(&mut self, call: impl FnOnce(&mut Live) -> Result<Value, Refusal>) -> Reply {
        let Some(live) = &mut self.0 else {
            return Refusal::Ended.reply();
        };
        match private_turn(|| call(live).map(success)) {
            Ok(Ok(reply)) => reply,
            Ok(Err(refusal)) => refusal.reply(),
            Err(_) => {
                self.0 = None;
                Refusal::Panicked.reply()
            }
        }
    }
}

/// Starts the rules and returns their first turn, or returns NULL on refusal.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_permissions_new(
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) -> *mut RulesPermissions {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { input(request, len) };
    let (handle, says) = match private_turn(|| {
        let mut live = Live::new(wire::read(request)?);
        let value = live.turn(turn::Work::default());
        Ok::<_, Refusal>((Box::new(RulesPermissions(Some(live))), success(value)))
    }) {
        Ok(Ok((handle, reply))) => (Box::into_raw(handle), reply),
        Ok(Err(refusal)) => (ptr::null_mut(), refusal.reply()),
        Err(_) => (ptr::null_mut(), Refusal::Panicked.reply()),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
    handle
}

/// Takes one event. An invalid request changes nothing.
///
/// # Safety
/// `rules` is NULL or borrowed exclusively from `rules_permissions_new`; the other pointers follow `rules_permissions_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_permissions_handle(
    rules: *mut RulesPermissions,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    unsafe { with_request(rules, request, len, reply, Live::handle) };
}

/// Reads the rules without advancing them or taking work out of a turn.
///
/// # Safety
/// `rules` is NULL or borrowed exclusively from `rules_permissions_new`; the other pointers follow `rules_permissions_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_permissions_ask(
    rules: *mut RulesPermissions,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    unsafe {
        with_request(rules, request, len, reply, |live, request| {
            Ok(live.ask(request))
        })
    };
}

unsafe fn with_request<T: serde::de::DeserializeOwned>(
    rules: *mut RulesPermissions,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
    call: impl FnOnce(&mut Live, T) -> Result<Value, Refusal>,
) {
    // SAFETY: the caller promises the pointers for this call.
    let says = match unsafe { rules.as_mut() } {
        Some(rules) => rules.run(|live| call(live, wire::read(unsafe { input(request, len) })?)),
        None => Refusal::BadRequest("rules").reply(),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Releases the handle. NULL is allowed.
///
/// # Safety
/// A non-NULL `rules` must be a live allocation from `rules_permissions_new`, not freed or in use by another call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_permissions_free(rules: *mut RulesPermissions) {
    if !rules.is_null() {
        // SAFETY: the caller gives back the handle's unique ownership.
        drop(unsafe { Box::from_raw(rules) });
    }
}
