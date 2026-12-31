//! C entry points for the shared approval machine. The caller owns the clock and serializes access to the handle.

use std::{
    cell::{Cell, RefCell},
    collections::BTreeSet,
    panic::{self, AssertUnwindSafe},
    ptr,
    sync::Once,
};

use phone_approval::{Action, Approval, Event, Kind, Page, PageReading, TextIs};
use serde_json::{Value, json};

use crate::{Reply, input, say::Say};

mod glance;
mod ids;
mod read;
pub(crate) use read::{read_place, read_sign_end, read_signing_here};
mod say;
mod words;

#[cfg(test)]
mod tests;

use ids::Ids;
use words::AppSays;

/// A stateful approval machine. A panic discards its state instead of resuming a half-finished turn.
pub struct RulesApproval(RefCell<Option<Live>>);

struct Live {
    machine: Approval,
    ids: Ids,
    last_page: Option<Page>,
    computer: Option<String>,
    app: AppSays,
    /// The answers on their way that are about a recovery key. They keep to the giving computer's time up to the last moment.
    to_transfers: BTreeSet<u64>,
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
    fn handle(&mut self, request: &[u8]) -> Result<Value> {
        let (now, event) = read::request(request, &self.ids, self.last_page.as_ref())?;
        #[cfg(test)]
        tests::check_decoded(now, &event);
        if let Event::Open(opening) = &event {
            self.computer = Some(opening.computer.clone());
        }
        // The machine may replace the card on the same computer. Only a new Open can change the computer.
        let end = self.ids.end(&event);
        let actions = self.machine.handle(event, now);
        let reading = self.machine.reading();
        let page = reading.as_ref().map(PageReading::page);
        let is_transfer = page
            .and_then(|page| page.what.as_ref())
            .is_some_and(|what| what.kind == Kind::RecoveryTransfer);
        let actions = actions
            .iter()
            .map(|action| {
                let says = (self.ids).say(action, reading.as_ref(), &self.app, &self.machine);
                if matches!(action, Action::Answer { number, .. } if is_transfer || self.machine.transfer_attempt(*number).is_some())
                    && let Some(number) = says["answer"]["number"].as_u64()
                {
                    self.to_transfers.insert(number);
                }
                says
            })
            .collect::<Vec<_>>();
        self.ids.finish(end);
        (self.to_transfers).retain(|number| self.ids.answer(*number).is_some());
        if !matches!(
            page.and_then(|page| page.text.as_ref()).map(|text| text.is),
            Some(TextIs::Opening)
        ) {
            self.ids.no_text_opening();
        }
        let is_same_page = page.is_some() && page == self.last_page.as_ref();
        let (says, words) = if is_same_page {
            (Value::Null, Value::Null)
        } else {
            (
                page.map_or(Value::Null, Say::say),
                self.words(reading.as_ref()),
            )
        };
        self.last_page = page.cloned();
        let open = self.machine.open_card().map(|(id, round)| {
            json!({"computer": self.computer.as_deref().expect("an open card has a computer"), "id": id, "round": round})
        });
        let settled = self.machine.take_settled_transfer_attempts();
        Ok(json!({
            "actions": actions,
            "settled_transfers": settled.say(),
            "page": says,
            "words": words,
            "is_same_page": is_same_page,
            "wake_at": self.machine.wake_at(),
            "open": open,
            "signs_for": self.machine.signs_for().say(),
            "knows_who_signs": self.machine.knows_who_signs(),
            "could_take_a_tap": self.machine.could_take_a_tap(),
            "needs_standing": self.machine.needs_standing(),
            "unknown": self.machine.unknown(),
        }))
    }
}

impl Live {
    fn words(&self, reading: Option<&PageReading<'_>>) -> Value {
        reading.map_or(Value::Null, |reading| self.app.page(reading))
    }

    fn know(&mut self, app: &[u8]) -> Result<Value> {
        self.app = serde_json::from_slice(app).map_err(|_| Refusal::BadRequest("app"))?;
        Ok(self.words(self.machine.reading().as_ref()))
    }
}

thread_local! {
    static PRIVATE_TURN: Cell<bool> = const { Cell::new(false) };
}

pub(super) fn private_turn<T>(run: impl FnOnce() -> T) -> std::thread::Result<T> {
    static INSTALL: Once = Once::new();
    let before = PRIVATE_TURN.replace(true);
    let result = panic::catch_unwind(AssertUnwindSafe(|| {
        INSTALL.call_once(|| {
            // The panic hook runs before catch_unwind. Don't print payloads or backtraces from private bridge calls.
            // On other threads or outside a private turn, the previous hook still reports panics normally.
            let previous = panic::take_hook();
            panic::set_hook(Box::new(move |info| {
                if !PRIVATE_TURN.try_with(Cell::get).unwrap_or(false) {
                    previous(info);
                }
            }));
        });
        run()
    }));
    PRIVATE_TURN.set(before);
    result
}

impl RulesApproval {
    fn turn(&mut self, run: impl FnOnce(&mut Live) -> Result<Value>) -> Reply {
        let Some(live) = self.0.get_mut() else {
            return Refusal::Ended.reply();
        };
        match private_turn(|| run(live).map(success)) {
            Ok(Ok(reply)) => reply,
            Ok(Err(refusal)) => refusal.reply(),
            Err(_) => {
                *self.0.get_mut() = None;
                Refusal::Panicked.reply()
            }
        }
    }
}

fn success(value: Value) -> Reply {
    Reply::new(json!({"ok": value}).to_string())
}

/// The optional parts of a request that the iPhone draws. The machine and the declared features have to agree about them.
pub(crate) const DRAWS: phone_approval::Draws = phone_approval::Draws {
    folder_choice: true,
    program_input: true,
};

/// Makes one machine from the times and the complete log of recovery keys that this phone has said yes to and whose end isn't known.
/// It returns NULL if either can't be read, or if two entries of the log contradict each other. Then nothing may be answered.
///
/// # Safety
/// `start` is NULL or points to `len` readable bytes for the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_approval_new(start: *const u8, len: usize) -> *mut RulesApproval {
    // SAFETY: the caller promises the bytes.
    let start = unsafe { input(start, len) };
    let begin = || {
        let (now, attempts) = read::start(start)?;
        Approval::with_transfer_attempts_and_draws(now, Ok(attempts), DRAWS)
            .map_err(|_| Refusal::BadRequest("transfers"))
    };
    match private_turn(begin) {
        Ok(Ok(machine)) => Box::into_raw(Box::new(RulesApproval(RefCell::new(Some(Live {
            machine,
            ids: Ids::default(),
            last_page: None,
            computer: None,
            app: AppSays::default(),
            to_transfers: BTreeSet::new(),
        }))))),
        _ => ptr::null_mut(),
    }
}

/// Handles one event. The machine is unchanged when a request is refused as invalid.
///
/// # Safety
/// `approval` is NULL or exclusively borrowed from `rules_approval_new`, `request` is NULL or points to `len`
/// readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_approval_handle(
    approval: *mut RulesApproval,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    let says = match unsafe { approval.as_mut() } {
        Some(approval) => approval.turn(|live| live.handle(unsafe { input(request, len) })),
        None => Refusal::BadRequest("approval").reply(),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Says what the app knows: the device, how it checks the person, and the names of what the person has, by their ids. The reply has the
/// sentences of the page that's open, put anew with it, or null while none is.
///
/// # Safety
/// The pointers follow the same rules as [`rules_approval_handle`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_approval_know(
    approval: *mut RulesApproval,
    app: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    let says = match unsafe { approval.as_mut() } {
        Some(approval) => approval.turn(|live| live.know(unsafe { input(app, len) })),
        None => Refusal::BadRequest("approval").reply(),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Checks whether a waiting answer may still leave at this steady moment. A missing answer or an ended machine returns false.
///
/// # Safety
/// The pointers follow the same rules as [`rules_approval_handle`], except the handle is read-only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_approval_may_leave(
    approval: *const RulesApproval,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    let approval = unsafe { approval.as_ref() };
    let says = match private_turn(|| -> Result<bool> {
        let live = approval.map(|approval| approval.0.borrow());
        let Some(live) = live.as_deref().and_then(Option::as_ref) else {
            return Ok(false);
        };
        let (number, now) = read::answer_query(unsafe { input(request, len) })?;
        // The machine only knows the time of its last event. An end that has come since and that it hasn't heard of yet counts already.
        if live.to_transfers.contains(&number) && live.machine.wake_at().is_some_and(|at| at <= now)
        {
            return Ok(false);
        }
        Ok(live
            .ids
            .answer(number)
            .is_some_and(|id| live.machine.may_leave(id)))
    }) {
        Ok(Ok(may_leave)) => success(may_leave.into()),
        Ok(Err(refusal)) => refusal.reply(),
        Err(_) => {
            if let Some(approval) = approval {
                approval.0.replace(None);
            }
            success(false.into())
        }
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Gives the ordered features that must accompany every approval call, including the list and its watch.
///
/// # Safety
/// `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_approval_client_features(reply: *mut Reply) {
    let says = private_turn(|| success(phone_approval::client_features(DRAWS).say()))
        .unwrap_or_else(|_| Refusal::Panicked.reply());
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Frees an approval machine.
///
/// # Safety
/// `approval` is NULL or a live pointer returned by [`rules_approval_new`] with no borrows.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_approval_free(approval: *mut RulesApproval) {
    if !approval.is_null() {
        // SAFETY: the caller transfers ownership back.
        drop(unsafe { Box::from_raw(approval) });
    }
}
