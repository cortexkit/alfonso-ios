//! C interface for the shared list from all paired computers. Replies use the `ok` or `refused` envelope.
//!
//! | Call | Request | Reply inside `ok` |
//! |---|---|---|
//! | `new` | `saved` (versioned text or null), `dock` (`order`, `chosen`) | `saved_was_read` |
//! | `begins` | `computer` | `reading` (pass it with the questions read from this computer) |
//! | `hears` | `paired` (computer keys in pairing order), `said` (a batch) | `changed`, `fonsos`, `questions`, `approvals`, `rooms`, `bell`, `saved` |
//! | `dock` | `now` (steady milliseconds), `event`, `shown` (Fonso ids or null for all) | `order`, `chosen`, `remember`, `wake_at` |
//!
//! Each `said` entry is a flat object with `computer` and exactly one part:
//!
//! | Part | Value |
//! |---|---|
//! | `box` | place-service box id or null |
//! | `names` | `log_position`, `fonsos` (ids in the computer's order) |
//! | `running` | rows with `fonso`, `running`, `board`, `questions` (count), `active` |
//! | `places` | rows with `fonso`, `status`, `known`, `stale`, `epoch`, `holder_box`, `holder_name` |
//! | `questions` | `reading` (number or null), `rows` with `id`, `revision`, `asker`, `head`, `stops`, `readable`, `counts`, `asked_at` |
//! | `approvals` | rows with `id`, `round`, `fonso`, `stops`, `readable`, `counts` |
//! | `rooms` | rows with `id`, `head_seq`, `active` |
//! | `silent` | last answer in milliseconds, or null once it answers |
//!
//! Parts not in the batch are unchanged unless the computer is no longer paired. A batch that repeats a computer's
//! part is refused. The first list sends every section; after that, equal sections are
//! null and not named in `changed`. A change to saved memory is independent of the sections.
//!
//! Dock events are `"rows"`, `"filter"`, or one of `{"answered":{"all"}}`, `{"touched":{"on"}}`, `{"front":{"away"}}`,
//! and `{"chosen":{"fonso"}}`. An unchanged `order` is null, not an empty list.

use std::collections::{HashMap, HashSet, VecDeque};
use std::ptr;

use phone_merge as phone;
use serde::{Deserialize, Serialize};
use serde_json::json;

use crate::{Reply, approval::private_turn, input};

mod news;
mod wire;

#[cfg(test)]
mod tests;

#[derive(Clone, Debug, PartialEq)]
struct Carry;

impl phone::Carried for Carry {
    type Name = ();
    type Run = phone::ComputerKey;
    type Place = phone::ComputerKey;
    type Question = ();
    type Approval = ();
    type Room = ();
}

type Questions = phone::Read<phone::Question<()>>;
const READINGS_PER_COMPUTER: usize = 8;

/// A stateful list. The caller serializes access; a panic makes the handle unusable.
pub struct RulesOneList {
    live: Option<Live>,
    #[cfg(test)]
    _alive: crate::tests::Alive,
}

struct Live {
    known: phone::Known<Carry>,
    memory: phone::Memory<Carry>,
    saved: phone::SavedMemory,
    last: Option<phone::Merged<Carry>>,
    dock: phone::Dock,
    reading: i64,
    readings: HashMap<phone::ComputerKey, VecDeque<(i64, Questions)>>,
}

impl Live {
    fn start(request: wire::Start) -> (Self, bool) {
        let saved = request.saved.as_deref().and_then(wire::Saved::read);
        let saved_was_read = saved.is_some();
        let memory = saved.map(phone::Memory::from_saved).unwrap_or_default();
        let dock = phone::Dock::new(
            request.dock.order.into_iter().map(Into::into).collect(),
            request.dock.chosen.map(Into::into),
        );
        (
            Self {
                known: phone::Known {
                    computers: Vec::new(),
                },
                saved: memory.saved(),
                memory,
                last: None,
                dock,
                reading: 0,
                readings: HashMap::new(),
            },
            saved_was_read,
        )
    }

    fn begins(&mut self, request: wire::Begins) -> Result<Reply, Refusal> {
        let computer = request.computer.into();
        let places = self
            .known
            .computers
            .iter()
            .find(|row| row.key == computer)
            .and_then(|row| row.places.as_deref());
        // An empty Read captures just the epochs the crate needs, without copying a whole place list.
        let reading = self
            .reading
            .checked_add(1)
            .ok_or(Refusal::BadRequest("reading"))?;
        let recent = self.readings.entry(computer).or_default();
        if recent.len() == READINGS_PER_COMPUTER {
            recent.pop_front();
        }
        recent.push_back((reading, phone::Read::new(Vec::new(), places)));
        self.reading = reading;
        Ok(success(json!({"reading": reading})))
    }

    fn hears(&mut self, request: wire::Hears) -> Result<Reply, Refusal> {
        let paired: HashSet<_> = request.paired.iter().map(String::as_str).collect();
        if paired.len() != request.paired.len() {
            return Err(Refusal::BadRequest("paired"));
        }
        let mut parts = HashSet::new();
        if request.said.iter().any(|said| {
            !paired.contains(said.computer())
                || !parts.insert((said.computer(), std::mem::discriminant(said)))
        }) {
            return Err(Refusal::BadRequest("said"));
        }

        self.readings.retain(|key, _| paired.contains(key.as_str()));
        if !self
            .known
            .computers
            .iter()
            .map(|c| c.key.as_str())
            .eq(request.paired.iter().map(String::as_str))
        {
            let mut before: HashMap<_, _> = self
                .known
                .computers
                .drain(..)
                .map(|computer| (computer.key.clone(), computer))
                .collect();
            self.known
                .computers
                .extend(request.paired.into_iter().map(|key| {
                    let key = key.into();
                    before
                        .remove(&key)
                        .unwrap_or_else(|| phone::Computer::new(key))
                }));
        }
        for said in request.said {
            let computer = self
                .known
                .computers
                .iter_mut()
                .find(|row| row.key.as_str() == said.computer())
                .expect("all entries name a paired computer");
            Self::take_in(computer, said, &self.readings);
        }

        let (after, memory) = phone::merge(&self.known, &self.memory);
        let saved = memory.saved();
        let saved_text = (saved != self.saved).then(|| wire::Saved::write(saved.clone()));
        let reply = success(news::News::from_lists(
            self.last.as_ref(),
            &after,
            saved_text,
        ));
        self.memory = memory;
        self.saved = saved;
        self.last = Some(after);
        Ok(reply)
    }

    fn take_in(
        computer: &mut phone::Computer<Carry>,
        said: wire::Said,
        readings: &HashMap<phone::ComputerKey, VecDeque<(i64, Questions)>>,
    ) {
        use wire::Said;
        match said {
            Said::Box { box_id, .. } => computer.box_id = box_id.0.map(Into::into),
            Said::Names { names, .. } => {
                computer.directory = Some(phone::Directory {
                    log_position: names.log_position,
                    rows: names
                        .fonsos
                        .into_iter()
                        .map(|id| phone::NameRow {
                            fonso: id.into(),
                            carry: (),
                        })
                        .collect(),
                })
            }
            Said::Running { running, .. } => {
                computer.running = Some(
                    running
                        .into_iter()
                        .map(|run| phone::RunRow {
                            fonso: run.fonso.into(),
                            running: run.running,
                            board: run.board.map(Into::into),
                            pending_ask_count: run.questions,
                            latest_activity: run.active,
                            carry: computer.key.clone(),
                        })
                        .collect(),
                )
            }
            Said::Places { places, .. } => {
                computer.places = Some(
                    places
                        .into_iter()
                        .map(|row| row.carried(&computer.key))
                        .collect(),
                )
            }
            Said::Questions { questions, .. } => {
                let before = questions.reading.and_then(|number| {
                    readings
                        .get(&computer.key)?
                        .iter()
                        .find(|(reading, _)| *reading == number)
                });
                let mut read = before
                    .map(|(_, read)| read.clone())
                    .unwrap_or_else(|| phone::Read::new::<()>(Vec::new(), None));
                read.rows = questions.rows.into_iter().map(Into::into).collect();
                computer.questions = Some(read);
            }
            Said::Approvals { approvals, .. } => {
                computer.approvals = Some(approvals.into_iter().map(Into::into).collect())
            }
            Said::Rooms { rooms, .. } => {
                computer.rooms = Some(rooms.into_iter().map(Into::into).collect())
            }
            Said::Silent { silent, .. } => computer.silent_since = silent.0,
        }
    }

    fn dock(&mut self, request: wire::Dock) -> Reply {
        let shown = request
            .shown
            .as_ref()
            .map(|ids| ids.iter().map(String::as_str).collect::<HashSet<_>>());
        let view = self
            .last
            .as_ref()
            .map(|last| {
                last.dock_view(|row| {
                    shown
                        .as_ref()
                        .is_none_or(|ids| ids.contains(row.fonso.as_str()))
                })
            })
            .unwrap_or(phone::DockView {
                needs: Vec::new(),
                names_read: false,
            });
        let order = self
            .dock
            .handle(request.event.into(), &view, request.now)
            .map(|ids| ids.into_iter().map(|id| id.to_string()).collect::<Vec<_>>());
        success(json!({
            "order": order,
            "chosen": self.dock.chosen().map(phone::FonsoId::as_str),
            "remember": self.dock.to_remember().map(phone::FonsoId::as_str),
            "wake_at": self.dock.wake_at(),
        }))
    }
}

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

fn read<'a, T: Deserialize<'a>>(request: &'a [u8]) -> Result<T, Refusal> {
    serde_json::from_slice(request).map_err(|_| Refusal::BadRequest("request"))
}

fn success<T: Serialize>(value: T) -> Reply {
    #[derive(Serialize)]
    struct Success<T> {
        ok: T,
    }
    Reply::new(
        serde_json::to_string(&Success { ok: value }).expect("reply contains only JSON values"),
    )
}

impl RulesOneList {
    fn turn(&mut self, run: impl FnOnce(&mut Live) -> Result<Reply, Refusal>) -> Reply {
        let Some(live) = &mut self.live else {
            return Refusal::Ended.reply();
        };
        match private_turn(|| run(live)) {
            Ok(Ok(reply)) => reply,
            Ok(Err(refusal)) => refusal.reply(),
            Err(_) => {
                self.live = None;
                Refusal::Panicked.reply()
            }
        }
    }
}

/// Starts a list and reports whether the saved memory was read. Returns NULL on refusal.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_one_list_new(
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) -> *mut RulesOneList {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { input(request, len) };
    let (handle, says) = match private_turn(|| -> Result<_, Refusal> {
        let (live, saved_was_read) = Live::start(read(request)?);
        Ok((
            Box::new(RulesOneList {
                live: Some(live),
                #[cfg(test)]
                _alive: crate::tests::Alive::new(),
            }),
            success(json!({"saved_was_read": saved_was_read})),
        ))
    }) {
        Ok(Ok((handle, reply))) => (Box::into_raw(handle), reply),
        Ok(Err(refusal)) => (ptr::null_mut(), refusal.reply()),
        Err(_) => (ptr::null_mut(), Refusal::Panicked.reply()),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
    handle
}

/// Records what was known about places before reading the questions of one computer.
///
/// # Safety
/// `rules` is NULL or borrowed exclusively from `rules_one_list_new`; `request` and `reply` follow `rules_one_list_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_one_list_begins(
    rules: *mut RulesOneList,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    unsafe { with_request(rules, request, len, reply, Live::begins) };
}

/// Takes one batch and replies with the parts of the list that changed. An invalid request changes nothing.
///
/// # Safety
/// `rules` is NULL or borrowed exclusively from `rules_one_list_new`; `request` and `reply` follow `rules_one_list_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_one_list_hears(
    rules: *mut RulesOneList,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    unsafe { with_request(rules, request, len, reply, Live::hears) };
}

/// Handles one dock event using the latest list.
///
/// # Safety
/// `rules` is NULL or borrowed exclusively from `rules_one_list_new`; `request` and `reply` follow `rules_one_list_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_one_list_dock(
    rules: *mut RulesOneList,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    unsafe {
        with_request(rules, request, len, reply, |live, request| {
            Ok(live.dock(request))
        })
    };
}

unsafe fn with_request<T: for<'a> Deserialize<'a>>(
    rules: *mut RulesOneList,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
    run: impl FnOnce(&mut Live, T) -> Result<Reply, Refusal>,
) {
    // SAFETY: the caller promises the pointers for this call.
    let says = match unsafe { rules.as_mut() } {
        Some(rules) => rules.turn(|live| run(live, read(unsafe { input(request, len) })?)),
        None => Refusal::BadRequest("rules").reply(),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Frees a list. A NULL handle is allowed.
///
/// # Safety
/// A non-NULL `rules` must be a live allocation from `rules_one_list_new`, not freed or in use by another call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_one_list_free(rules: *mut RulesOneList) {
    if !rules.is_null() {
        // SAFETY: the caller promises exclusive ownership of the allocation.
        drop(unsafe { Box::from_raw(rules) });
    }
}
