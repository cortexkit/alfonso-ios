//! C entry points for delivery of signed vault answers. The caller owns the clocks and serializes access.

use std::ptr;

use serde_json::{Value, json};
use signed_answers::{Event, Now, SignedAnswers};

use crate::{Reply, approval::private_turn, input};

mod ids;
mod lines;
mod read;
mod say;

#[cfg(test)]
mod tests;

use ids::Ids;

/// A stateful signed answer machine. A panic discards its state instead of resuming a half-finished turn.
pub struct RulesAnswers(Option<Live>);

struct Live {
    machine: SignedAnswers,
    ids: Ids,
}

enum Refusal {
    BadRequest(&'static str),
    Panicked,
    Ended,
}

type Result<T> = std::result::Result<T, Refusal>;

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

impl Live {
    fn start(now: Now) -> Self {
        let mut machine = SignedAnswers::start(now);
        // This caller doesn't load or submit signed permission records. An empty load completes their startup
        // without creating any record work; no later bridge event can create it either.
        assert!(machine.handle(Event::RecordsFound(vec![]), now).is_empty());
        Self {
            machine,
            ids: Ids::default(),
        }
    }

    fn handle(&mut self, request: &[u8]) -> Result<Reply> {
        let (now, event) = read::request(request, &mut self.ids)?;
        #[cfg(test)]
        tests::check_decoded();
        let actions = self.machine.handle(event, now);
        let actions = actions
            .iter()
            .map(|action| self.ids.say(action))
            .collect::<Vec<_>>();
        Ok(success(
            json!({"actions": actions, "wake_at": self.machine.wake_at()}),
        ))
    }
}

impl RulesAnswers {
    fn handle(&mut self, request: &[u8]) -> Reply {
        let Some(live) = self.0.as_mut() else {
            return Refusal::Ended.reply();
        };
        match private_turn(|| live.handle(request)) {
            Ok(Ok(reply)) => reply,
            Ok(Err(refusal)) => refusal.reply(),
            Err(_) => {
                self.0 = None;
                Refusal::Panicked.reply()
            }
        }
    }
}

fn success(value: Value) -> Reply {
    Reply::new(json!({"ok": value}).to_string())
}

/// Starts a machine and writes its first reply. Returns NULL on refusal or panic.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn answers_start(
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) -> *mut RulesAnswers {
    // SAFETY: the caller promises the bytes.
    let request = unsafe { input(request, len) };
    let (handle, says) = match private_turn(|| {
        let live = Live::start(read::initial_now(request)?);
        let says = success(json!({"actions": [], "wake_at": live.machine.wake_at()}));
        Ok::<_, Refusal>((Box::new(RulesAnswers(Some(live))), says))
    }) {
        Ok(Ok((live, says))) => (Box::into_raw(live), says),
        Ok(Err(refusal)) => (ptr::null_mut(), refusal.reply()),
        Err(_) => (ptr::null_mut(), Refusal::Panicked.reply()),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
    handle
}

/// Handles one event. An unreadable request does not change the machine.
///
/// # Safety
/// `answers` is NULL or exclusively borrowed from [`answers_start`], `request` is NULL or points to `len`
/// readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn answers_handle(
    answers: *mut RulesAnswers,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    let says = match unsafe { answers.as_mut() } {
        Some(answers) => answers.handle(unsafe { input(request, len) }),
        None => Refusal::BadRequest("answers").reply(),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Frees a signed answer machine.
///
/// # Safety
/// `answers` is NULL or a live pointer returned by [`answers_start`] with no borrows.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn answers_free(answers: *mut RulesAnswers) {
    if !answers.is_null() {
        // SAFETY: the caller transfers ownership back.
        drop(unsafe { Box::from_raw(answers) });
    }
}
