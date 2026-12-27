//! Pausing, resuming and stopping a Fonso's worker: the rules of the crate `phone-worker` for one open card.
//!
//! A request is `{"now": milliseconds, "event": {name: {…}}}`, with a clock that never jumps. The events are the methods of [`Worker`]:
//!
//! | Event | Members |
//! |---|---|
//! | `row` | `execution` (an id or null), `reserves` |
//! | `link` | `capable`, `online`, `new_session`, `only_looks` |
//! | `press` | `action`: `pause`, `resume` or `cancel` |
//! | `confirm` | `mark` and `loss` of the question that the person saw, `loss` as in the view |
//! | `dismiss`, `tick` | none |
//! | `answered` | `number`, and `end`: `{"answer": {"body": base64}}`, `{"refused": {"code", "detail": base64 or null}}` or `{"lost": {}}` |
//!
//! `ok` is `{"orders": […], "view": {…}, "wake_at": milliseconds or null}`. An order is `{"ask": {"number", "execution"}}`,
//! `{"forget": {"number"}}`, `{"send": {"number", "execution", "action"}}` or `{"read_work": {}}`.

use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
};

use phone_worker::{Action, End, Loss, Notice, Order, Question, State, View, Worker};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{Reply, bytes::Bytes, input};

/// The rules of one open card, or nothing once they have panicked: a state that a panic has left halfway can't be trusted.
pub struct RulesWorker {
    worker: Option<Worker>,
    #[cfg(test)]
    _alive: crate::tests::Alive,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    now: i64,
    event: Event,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Event {
    Row {
        execution: Option<String>,
        reserves: bool,
    },
    Link {
        capable: bool,
        online: bool,
        new_session: bool,
        only_looks: bool,
    },
    Press {
        action: ActionSays,
    },
    Confirm {
        mark: u64,
        loss: Option<LossSays>,
    },
    Dismiss {},
    Answered {
        number: u64,
        end: EndSays,
    },
    Tick {},
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum ActionSays {
    Pause,
    Resume,
    Cancel,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LossSays {
    commits: u32,
    uncommitted: bool,
}

/// How a call has ended. The bytes are the computer's own, never a value that was read and written out again.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum EndSays {
    Answer { body: Bytes },
    Refused { code: String, detail: Option<Bytes> },
    Lost {},
}

impl From<ActionSays> for Action {
    fn from(says: ActionSays) -> Self {
        match says {
            ActionSays::Pause => Self::Pause,
            ActionSays::Resume => Self::Resume,
            ActionSays::Cancel => Self::Cancel,
        }
    }
}

fn handle(worker: &mut Worker, Request { now, event }: Request) -> Value {
    let orders = match event {
        Event::Row {
            execution,
            reserves,
        } => worker.row(execution.map(Into::into), reserves),
        Event::Link {
            capable,
            online,
            new_session,
            only_looks,
        } => worker.link(capable, online, new_session, only_looks),
        Event::Press { action } => worker.press(action.into(), now),
        Event::Confirm { mark, loss } => {
            let shown = loss.map(|loss| Loss {
                commits: loss.commits,
                uncommitted: loss.uncommitted,
            });
            worker.confirm(mark, shown, now)
        }
        Event::Dismiss {} => {
            worker.dismiss();
            Vec::new()
        }
        Event::Answered { number, end } => {
            let end = match &end {
                EndSays::Answer { body } => End::Answer(&body.0),
                EndSays::Refused { code, detail } => {
                    End::Refused(code, detail.as_ref().map(|detail| detail.0.as_slice()))
                }
                EndSays::Lost {} => End::Lost,
            };
            worker.answered(number, end, now)
        }
        Event::Tick {} => worker.tick(now),
    };
    json!({
        "orders": orders.iter().map(order).collect::<Vec<_>>(),
        "view": view(&worker.view()),
        "wake_at": worker.wake_at(),
    })
}

fn order(order: &Order) -> Value {
    match order {
        Order::Ask(number, execution) => {
            json!({"ask": {"number": number, "execution": **execution}})
        }
        Order::Forget(number) => json!({"forget": {"number": number}}),
        Order::Send(number, execution, action) => {
            json!({"send": {"number": number, "execution": **execution, "action": action.word()}})
        }
        Order::ReadWork => json!({"read_work": {}}),
    }
}

fn view(view: &View) -> Value {
    let question = view.question.map(|Question { loss, ready, mark }| {
        let loss = loss.map(
            |Loss {
                 commits,
                 uncommitted,
             }| json!({"commits": commits, "uncommitted": uncommitted}),
        );
        json!({"loss": loss, "ready": ready, "mark": mark})
    });
    json!({
        "mark": view.mark,
        "reserves": view.reserves,
        "state": view.state.map(state),
        "actions": view.actions.iter().map(|action| action.word()).collect::<Vec<_>>(),
        "sending": view.sending.map(Action::word),
        "question": question,
        "notice": view.notice.as_ref().map(notice),
    })
}

fn state(state: State) -> &'static str {
    match state {
        State::Running => "running",
        State::Paused => "paused",
        State::PausedByYou => "paused_by_you",
        State::PausedByFonso => "paused_by_fonso",
        State::WaitsForAccount => "waits_for_account",
        State::Resuming => "resuming",
        State::Ended => "ended",
        State::Unknown => "unknown",
    }
}

fn notice(notice: &Notice) -> Value {
    match notice {
        Notice::Busy => json!({"busy": {}}),
        Notice::OnlyFonso => json!({"only_fonso": {}}),
        Notice::PauseUnsupported => json!({"pause_unsupported": {}}),
        Notice::NotFound => json!({"not_found": {}}),
        Notice::OnlyLooks => json!({"only_looks": {}}),
        Notice::Campaign => json!({"campaign": {}}),
        Notice::CampaignPaused => json!({"campaign_paused": {}}),
        Notice::Refused(code) => json!({"refused": {"code": code}}),
        Notice::NoAnswer => json!({"no_answer": {}}),
    }
}

impl RulesWorker {
    fn turn(&mut self, run: impl FnOnce(&mut Worker) -> Value) -> Value {
        let Some(worker) = &mut self.worker else {
            return json!({"refused": {"ended": {}}});
        };
        if let Ok(says) = catch_unwind(AssertUnwindSafe(|| run(worker))) {
            return says;
        }
        self.worker = None;
        json!({"refused": {"panicked": {}}})
    }
}

/// Makes the rules for one open card, or returns NULL if the library fails.
#[unsafe(no_mangle)]
pub extern "C" fn rules_worker_new() -> *mut RulesWorker {
    catch_unwind(|| {
        Box::into_raw(Box::new(RulesWorker {
            worker: Some(Worker::default()),
            #[cfg(test)]
            _alive: crate::tests::Alive::new(),
        }))
    })
    .unwrap_or(ptr::null_mut())
}

/// Handles one event. A request that can't be read changes nothing, and after a panic every call is refused.
///
/// # Safety
/// `worker` is NULL or comes from [`rules_worker_new`], and nobody else uses it during the call. `request` is NULL or points to `len`
/// readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_worker_handle(
    worker: *mut RulesWorker,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises both.
    let (worker, request) = unsafe { (worker.as_mut(), input(request, len)) };
    let bad = |part| json!({"refused": {"bad_request": {"part": part}}});
    let says = match worker {
        None => bad("worker"),
        Some(worker) => worker.turn(|worker| match serde_json::from_slice(request) {
            Ok(request) => json!({"ok": handle(worker, request)}),
            Err(_) => bad("event"),
        }),
    };
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(Reply::new(says.to_string())) };
}

/// Frees the rules of one card. NULL does nothing.
///
/// # Safety
/// `worker` is NULL or comes from [`rules_worker_new`], wasn't freed yet, and nobody uses it any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_worker_free(worker: *mut RulesWorker) {
    // SAFETY: the caller promises what `free` needs.
    unsafe { crate::free(worker) };
}

#[cfg(test)]
mod tests;
