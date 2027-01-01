//! C interface for the shared sending rules. Each request yields one ordered turn for the caller to carry out.
//!
//! `new` takes `{"now", "messages": [{"id", "record"}], "files": [{"owner", "file", "record"}], "follow"}`.
//! `now` has `steady` and `real` milliseconds. Records and exact answer bytes use padded standard base64.
//! `handle` takes `{"now", "event": {name: {…}}}`:
//!
//! | Event | Members |
//! |---|---|
//! | `send`, `send_together`, `take_in` | `letter`, `letters`, or `brought`, with whole files |
//! | `take_over` | `letter` (without files), `chat` |
//! | `retry_listed` | `to`, `chat`, `id`, `new_id` |
//! | `retry_offer` | `chat`, `model` (null or `provider`, `model`, optional `variant` and `service_tier`) |
//! | `try_now`, `edit`, `delete`, `agree` | `id` |
//! | `send_again` | `id`, `new_id` |
//! | `stored`, `not_stored` | `of` (`messages` or `files`), `number` |
//! | `ended` | `of` (`message`, `file` or `chat`), `chat` for chat calls, `number`, `end` (`answered`, `refused`, `did_not_run`, `unknown`, `left_out`) |
//! | `leaves`, `not_readable` | `number` of a file call |
//! | `smaller` | `file`, `made` (a file or null) |
//! | `computer` | `id`, `standing`; `here` has `session`, `wakes_sleeping`, optional `max_bytes`, optional `photos` (`as_text` or `pieces` with `max_bytes`) |
//! | `takes` | `chat`, `limits` |
//! | `fonso`, `answers_with` | `id`, `place`; or `fonso`, `model` |
//! | `opened`, `tick` | none |
//! | `chat_opened`, `chat_closed`, `watch_opened` | `chat` |
//! | `chat_list` | `chat`, `end` (log and as_of or null), `gives_back`, `entries` keyed by message id, each with `state` and `content` |
//! | `deletes_other` | `chat`, `id` |
//! | `room_shows` | `room`, `events`, `posts` (send ids), `oldest`, `answer` (JSON text or null) |
//!
//! The turn is `{"actions", "changed", "chats", "progress", "wake_at"}`. `changed` and `progress` are ids, each at most
//! once. `wake_at` is in steady milliseconds or null. Actions are externally tagged:
//!
//! | Action | Members |
//! |---|---|
//! | `write` | `of` (`messages` or `files`), `number`, `changes` |
//! | `send` | `number`, `computer`, `door`, `service`, `operation`, `params` (JSON text), `first_try` |
//! | `call` | `number`, `computer`, `service`, `operation`, `params` (JSON text), `piece` (or null) |
//! | `chat_call` | `chat`, `number`, `service`, `operation`, `params` (JSON text) |
//! | `make_smaller` | `file`, `max_bytes`, `max_side` |
//! | `reply` | `id`, `command`, `answer` |
//! | `place_is_old`, `unreadable` | `fonso`, or `id` |
//! | `log` | `kind`, `id`, `service`, `operation`, `code` |
//!
//! `ask` reads `messages` (`line` or null for all, `around`), `entry` (`state`, `content`, `to`, `around`),
//! `can_retry` (`state`, `content` of a refused entry: whether its computer can be asked to send the whole message again),
//! `chat` (`chat`, `is_sure`), `wanted_ids` (`chat`), `fonsos`, `left_to_send`, `is_unsure` (`id`),
//! `may_dispatch` (`number`, `now`) or `progress` (`owner`).
//! The `chat` reply returns each change of a row's message id only once. Reading it does not change the machines.
//! `limits` needs no handle: `{ "files": [{"size", "mime"}], "limits" }` reads as `{ "trouble" }`.

use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    ptr,
};

use chat_files::{self as file, Files, OwnerId};
use chat_outbox::{self as out, Address, FonsoId, MessageId, Now, Outbox};
use serde_json::{Value, json};

use crate::{Reply, approval::private_turn, input};

mod chat;
mod read;
mod say;
mod words;

#[cfg(test)]
mod tests;

/// A stateful sender. The caller serializes access; a panic makes the handle unusable.
pub struct RulesSending {
    live: Option<Live>,
    #[cfg(test)]
    _alive: crate::tests::Alive,
}

struct Live {
    outbox: Outbox,
    files: Files,
    ids: Ids,
    sessions: BTreeMap<out::ComputerId, u64>,
    // The final write for a receipt can finish after the computer is unpaired.
    unpaired: BTreeSet<out::ComputerId>,
    chats: BTreeMap<Address, chat::OpenChat>,
    retry_reads: BTreeMap<Address, BTreeSet<(MessageId, MessageId)>>,
    places: BTreeMap<FonsoId, Address>,
}

// The underlying identifiers are private to each crate. Keep the entries only until the app answers the action.
#[derive(Default)]
struct Ids {
    last: u64,
    messages: BTreeMap<u64, out::WriteId>,
    files: BTreeMap<u64, file::WriteId>,
    sends: BTreeMap<u64, out::Request>,
    calls: BTreeMap<u64, file::CallId>,
    chat_calls: BTreeMap<u64, (Address, chat_own::CallNumber)>,
}

fn name<T>(last: &mut u64, table: &mut BTreeMap<u64, T>, id: T) -> u64 {
    *last = last.checked_add(1).expect("sending identifiers exhausted");
    table.insert(*last, id);
    *last
}

// Only a handful of them exist at a time, on the way from one of the two to the other.
#[allow(clippy::large_enum_variant)]
enum Work {
    ToOutbox(out::Event),
    ToFiles(file::Event),
    FromOutbox(out::Action),
    FromFiles(file::Action),
    OutboxHas(Vec<out::Message>, Vec<MessageId>),
}

#[derive(Default)]
struct Turn {
    work: VecDeque<Work>,
    letters: BTreeMap<MessageId, Vec<file::File>>,
    brought: Option<Vec<file::File>>,
    actions: Vec<Value>,
    changed: BTreeSet<MessageId>,
    chats: BTreeSet<Address>,
    progress: BTreeSet<String>,
}

impl Turn {
    fn outbox(&mut self, event: out::Event) {
        self.work.push_back(Work::ToOutbox(event));
    }
    fn files(&mut self, event: file::Event) {
        self.work.push_back(Work::ToFiles(event));
    }

    fn heard(&mut self, chat: Address, heard: chat_own::Heard) {
        if let Some(is_offered) = heard.gives_back {
            self.outbox(out::Event::ChatTakesBack {
                chat: chat.clone(),
                is_offered,
            });
        }
        if !heard.news.is_empty() {
            self.outbox(out::Event::ChatShows(out::ChatShows {
                chat,
                messages: heard.news,
            }));
        }
    }

    fn has(&mut self, id: &MessageId, files: Option<Vec<file::File>>) {
        if let Some(files) = files.filter(|files| !files.is_empty()) {
            self.files(file::Event::Has {
                owner: id.clone().into(),
                files,
            });
        }
    }

    fn begins(&mut self, write: &out::Write) {
        for change in &write.changes {
            match change {
                out::Change::Begin { id, from: None, .. } => {
                    let files = self.letters.remove(id);
                    self.has(id, files);
                }
                out::Change::TakeIn { id, .. } => {
                    // This turn has at most one intake, and the outbox may give it a different id.
                    let files = self.brought.take();
                    self.has(id, files);
                }
                _ => {}
            }
        }
    }
}

impl Live {
    fn start(start: read::Start) -> (Self, Value) {
        let now: Now = start.now.into();
        let found = out::Found {
            kept: start.messages.into_iter().map(Into::into).collect(),
            follow: start.follow,
        };
        let (outbox, actions) = Outbox::start(found, now);
        let files = Files::start(
            start.files.into_iter().map(Into::into).collect(),
            now.steady,
        );
        let mut live = Self {
            outbox,
            files,
            ids: Ids::default(),
            sessions: BTreeMap::new(),
            unpaired: BTreeSet::new(),
            chats: BTreeMap::new(),
            retry_reads: BTreeMap::new(),
            places: BTreeMap::new(),
        };
        let turn = Turn {
            work: actions.into_iter().map(Work::FromOutbox).collect(),
            ..Turn::default()
        };
        let reply = live.finish(turn, now);
        (live, reply)
    }

    fn handle(&mut self, read::Request { now, event }: read::Request) -> Result<Value, Refusal> {
        use read::{Call, Event, Standing, Store};
        let now: Now = now.into();
        let mut turn = Turn::default();
        match event {
            Event::Send { letter } => {
                let (letter, files) = letter.split();
                turn.letters.insert(letter.id.clone(), files);
                turn.outbox(out::Event::Send(letter));
            }
            Event::SendTogether { letters } => {
                let letters = letters
                    .into_iter()
                    .map(|letter| {
                        let (letter, files) = letter.split();
                        turn.letters.insert(letter.id.clone(), files);
                        letter
                    })
                    .collect();
                turn.outbox(out::Event::SendTogether(letters));
            }
            Event::TakeIn { brought } => {
                let (brought, files) = brought.split();
                turn.brought = Some(files);
                turn.outbox(out::Event::TakeIn(brought));
            }
            Event::TakeOver { letter, chat } => {
                let (letter, files) = letter.split();
                if !files.is_empty() {
                    return Err(Refusal::BadRequest("letter"));
                }
                turn.outbox(out::Event::TakeOver { letter, chat });
            }
            Event::RetryListed {
                to,
                chat,
                id,
                new_id,
            } => {
                if let Some(refusal) = self.chats.get(&chat).and_then(|open| open.refusal(&id)) {
                    turn.outbox(out::Event::RetryListed {
                        to,
                        chat,
                        id,
                        new_id,
                        refusal,
                    });
                } else {
                    turn.actions.push(say::outbox(
                        out::Action::Reply {
                            id,
                            command: out::Command::SendAgain,
                            answer: out::Answer::NotNow,
                        },
                        &mut self.ids,
                    ));
                    // A rejected press must not advance any pending reads or writes.
                    return Ok(self.turn_reply(turn));
                }
            }
            Event::RetryOffer { chat, model } => turn.outbox(out::Event::RetryOffer {
                chat,
                model: model.map(Into::into),
            }),
            Event::TryNow { id } => turn.outbox(out::Event::TryNow(id)),
            Event::Edit { id } => turn.outbox(out::Event::Edit(id)),
            Event::Delete { id } => turn.outbox(out::Event::Delete(id)),
            Event::Agree { id } => turn.outbox(out::Event::Agree(id)),
            Event::SendAgain { id, new_id } => turn.outbox(out::Event::SendAgain { id, new_id }),
            Event::Stored { of, number } | Event::NotStored { of, number } => {
                let stored = matches!(event, Event::Stored { .. });
                match of {
                    Store::Messages => {
                        if let Some(id) = self.ids.messages.remove(&number) {
                            turn.outbox(if stored {
                                out::Event::Stored(id)
                            } else {
                                out::Event::NotStored(id)
                            });
                        }
                    }
                    Store::Files => {
                        if let Some(id) = self.ids.files.remove(&number) {
                            turn.files(if stored {
                                file::Event::Stored(id)
                            } else {
                                file::Event::NotStored(id)
                            });
                        }
                    }
                }
            }
            Event::Ended {
                of,
                chat,
                number,
                end,
            } => {
                if matches!(of, Call::Chat) != chat.is_some() {
                    return Err(Refusal::BadRequest("chat"));
                }
                let end = end.try_into()?;
                match of {
                    Call::Message => {
                        if let Some(request) = self.ids.sends.remove(&number) {
                            turn.outbox(out::Event::Ended(request.number, end));
                        }
                    }
                    Call::File => {
                        if let Some(id) = self.ids.calls.remove(&number) {
                            turn.files(file::Event::Ended(id, end));
                        }
                    }
                    Call::Chat => {
                        if let Some(chat) = chat
                            && self
                                .ids
                                .chat_calls
                                .get(&number)
                                .is_some_and(|(address, _)| *address == chat)
                            && let Some((_, id)) = self.ids.chat_calls.remove(&number)
                            && let Some(open) = self.chats.get_mut(&chat)
                        {
                            turn.heard(chat, open.ended(id, &end, now.steady));
                        }
                    }
                }
            }
            Event::Leaves { number } => {
                if let Some(&id) = self.ids.calls.get(&number) {
                    turn.files(file::Event::Leaves(id));
                }
            }
            Event::NotReadable { number } => {
                if let Some(id) = self.ids.calls.remove(&number) {
                    turn.files(file::Event::NotReadable(id));
                }
            }
            Event::Smaller { file, made } => {
                let made: Option<file::File> = made.map(Into::into);
                if made.as_ref().is_some_and(|made| made.id != file) {
                    return Err(Refusal::BadRequest("made"));
                }
                turn.files(file::Event::Smaller { file, made });
            }
            Event::Computer { id, standing } => {
                if matches!(standing, Standing::NotPaired {}) {
                    self.unpaired.insert(id.clone());
                    self.retry_reads.retain(|chat, _| chat.computer != id);
                } else {
                    self.unpaired.remove(&id);
                }
                let new_standing = match standing {
                    Standing::Here {
                        session,
                        wakes_sleeping,
                        ..
                    } => {
                        turn.outbox(out::Event::WakesSleeping(id.clone(), wakes_sleeping));
                        (self.sessions.insert(id.clone(), session) != Some(session))
                            .then_some(out::Standing::Here)
                    }
                    Standing::Away {} | Standing::NotPaired {} => {
                        self.sessions.remove(&id);
                        Some(if matches!(standing, Standing::Away {}) {
                            out::Standing::Away
                        } else {
                            out::Standing::NotPaired
                        })
                    }
                };
                if let Some(seen) = new_standing {
                    for (chat, open) in self
                        .chats
                        .iter_mut()
                        .filter(|(chat, _)| chat.computer == id)
                    {
                        open.new_session();
                        self.ids.chat_calls.retain(|_, (other, _)| chat != other);
                    }
                    turn.outbox(out::Event::Computer(id.clone(), seen));
                    turn.files(file::Event::Computer(id.clone(), seen));
                }
                if let Standing::Here {
                    max_bytes, photos, ..
                } = standing
                {
                    if let Some(max_bytes) = max_bytes {
                        turn.files(file::Event::Carries {
                            computer: id.clone(),
                            max_bytes,
                        });
                    }
                    if let Some(photos) = photos {
                        let max_bytes = match photos {
                            read::Photos::AsText {} => None,
                            read::Photos::Pieces { max_bytes } => Some(max_bytes),
                        };
                        turn.files(file::Event::CarriesPhotos {
                            computer: id,
                            max_bytes,
                        });
                    }
                }
            }
            Event::Takes { chat, limits } => turn.files(file::Event::Takes {
                chat,
                limits: limits.into(),
            }),
            Event::Fonso { id, place } => {
                let place = out::Place::from(place);
                if let out::Place::At(chat) = &place {
                    self.places.insert(id.clone(), chat.clone());
                } else {
                    self.places.remove(&id);
                }
                turn.outbox(out::Event::Fonso(id, place));
            }
            Event::AnswersWith { fonso, model } => {
                turn.outbox(out::Event::AnswersWith { fonso, model })
            }
            Event::Opened {} => turn.outbox(out::Event::Opened),
            Event::Tick {} => {
                turn.outbox(out::Event::Tick);
                turn.files(file::Event::Tick);
                for open in self.chats.values_mut() {
                    open.tick(now.steady);
                }
            }
            Event::ChatOpened { chat } => {
                let open = self
                    .chats
                    .entry(chat.clone())
                    .or_insert_with(|| chat::OpenChat::new(chat.clone()));
                if let Some(pairs) = self.retry_reads.remove(&chat) {
                    for (previous, new) in pairs {
                        open.read_retry(previous, new);
                    }
                    turn.chats.insert(chat);
                }
            }
            Event::ChatClosed { chat } => {
                self.chats.remove(&chat);
                self.ids.chat_calls.retain(|_, (other, _)| *other != chat);
            }
            Event::WatchOpened { chat } => {
                if let Some(open) = self.chats.get_mut(&chat) {
                    open.watch_opened();
                }
            }
            Event::ChatList {
                chat,
                end,
                gives_back,
                entries,
            } => {
                if let Some(open) = self.chats.get_mut(&chat) {
                    turn.heard(chat, open.list(end, gives_back, entries, now.steady));
                }
            }
            Event::DeletesOther { chat, id } => {
                if let Some(open) = self.chats.get_mut(&chat) {
                    open.delete(id, now.steady);
                }
            }
            Event::RoomShows {
                room,
                events,
                posts,
                oldest,
                answer,
            } => {
                let waiting = answer.as_deref().map(out::WaitingPosts::read);
                turn.outbox(out::Event::RoomShows(out::RoomShows {
                    room,
                    events,
                    posts,
                    oldest,
                    waiting,
                }));
            }
        }
        Ok(self.finish(turn, now))
    }

    fn finish(&mut self, mut turn: Turn, now: Now) -> Value {
        // A request passed from one machine to another goes behind even the actions not yet inspected, so it cannot
        // produce a call ahead of an earlier write.
        while let Some(work) = turn.work.pop_front() {
            match work {
                Work::ToOutbox(event) => {
                    let actions = self.outbox.handle(event, now);
                    let changed = actions
                        .iter()
                        .any(|action| matches!(action, out::Action::Changed(_)));
                    turn.work.extend(actions.into_iter().map(Work::FromOutbox));
                    if changed && !self.chats.is_empty() {
                        // Keep this view even if another queued event changes the outbox before the chats see it.
                        let messages = self.outbox.all_messages().into_iter().cloned().collect();
                        turn.work
                            .push_back(Work::OutboxHas(messages, self.outbox.settled_ids()));
                    }
                }
                Work::ToFiles(event) => turn.work.extend(
                    self.files
                        .handle(event, now.steady)
                        .into_iter()
                        .map(Work::FromFiles),
                ),
                Work::FromOutbox(out::Action::Files(order)) => turn.files(order.into()),
                Work::FromOutbox(out::Action::Changed(id)) => {
                    turn.changed.insert(id);
                }
                Work::FromOutbox(out::Action::ReadRetry {
                    chat,
                    previous_id,
                    new_id,
                }) => {
                    if self.unpaired.contains(&chat.computer) {
                        continue;
                    }
                    if let Some(open) = self.chats.get_mut(&chat) {
                        open.read_retry(previous_id, new_id);
                        turn.chats.insert(chat);
                    } else {
                        self.retry_reads
                            .entry(chat)
                            .or_default()
                            .insert((previous_id, new_id));
                    }
                }
                Work::FromOutbox(action) => {
                    if let out::Action::Write(write) = &action {
                        turn.begins(write);
                    }
                    turn.actions.push(say::outbox(action, &mut self.ids));
                }
                Work::FromFiles(file::Action::Say { owner, to, says }) => {
                    turn.outbox(out::Event::Files {
                        id: MessageId::new(owner.as_str()),
                        to,
                        says,
                    })
                }
                Work::FromFiles(file::Action::Progress(owner)) => {
                    turn.progress.insert(owner.as_str().to_owned());
                }
                // This handle has no event that requests uploads for questions.
                Work::FromFiles(file::Action::PhotosSay { .. }) => {}
                Work::FromFiles(action) => turn.actions.push(say::files(action, &mut self.ids)),
                Work::OutboxHas(messages, settled) => {
                    reconcile_chats(
                        &mut self.chats,
                        &messages.iter().collect::<Vec<_>>(),
                        &settled,
                        &self.places,
                        &mut turn.chats,
                    );
                }
            }
        }
        if !self.chats.is_empty() {
            let mut pairs_by_chat: BTreeMap<_, BTreeMap<_, _>> = BTreeMap::new();
            for (chat, previous, new) in self.outbox.retry_pairs() {
                pairs_by_chat
                    .entry(chat)
                    .or_default()
                    .insert(previous.clone(), new.clone());
            }
            for (chat, open) in &mut self.chats {
                open.set_retry_pairs(pairs_by_chat.remove(chat).unwrap_or_default());
            }
            // A new list or chat also needs the current view when the outbox has not changed.
            reconcile_chats(
                &mut self.chats,
                &self.outbox.all_messages(),
                &self.outbox.settled_ids(),
                &self.places,
                &mut turn.chats,
            );
            self.chat_calls(&mut turn.actions, now.steady);
        }
        self.turn_reply(turn)
    }

    fn turn_reply(&self, turn: Turn) -> Value {
        let wake_at = self
            .outbox
            .wake_at()
            .into_iter()
            .chain(self.files.wake_at())
            .chain(self.chats.values().filter_map(chat::OpenChat::wake_at))
            .min();
        json!({"actions": turn.actions, "changed": turn.changed, "chats": turn.chats, "progress": turn.progress, "wake_at": wake_at})
    }

    fn chat_calls(&mut self, actions: &mut Vec<Value>, now: i64) {
        for (chat, open) in &mut self.chats {
            // Own can ask only after its list's news reached the outbox and the resulting rows are known.
            if self.sessions.contains_key(&chat.computer) {
                for call in open.asks(now) {
                    let number = name(
                        &mut self.ids.last,
                        &mut self.ids.chat_calls,
                        (chat.clone(), call.number),
                    );
                    actions.push(json!({"chat_call": {"chat": chat, "number": number, "service": call.service,
                        "operation": call.operation, "params": call.params}}));
                }
            }
        }
    }

    fn ask(&mut self, question: read::Question) -> Value {
        use read::Question;
        match question {
            Question::Messages { line, around } => {
                let messages = match line {
                    Some(line) => self.outbox.messages(&line.into()),
                    None => self.outbox.all_messages(),
                };
                json!(
                    messages
                        .into_iter()
                        .map(|message| {
                            let fonso_is_on = match &message.to {
                                out::To::Fonso { fonso, .. } => {
                                    self.places.get(fonso).map(|chat| &chat.computer)
                                }
                                _ => None,
                            };
                            say::message(message, around.message(message, fonso_is_on))
                        })
                        .collect::<Vec<_>>()
                )
            }
            Question::Entry {
                state,
                content,
                to,
                around,
            } => {
                let fonso_is_on = match &to {
                    out::To::Fonso { fonso, .. } => {
                        self.places.get(fonso).map(|chat| &chat.computer)
                    }
                    _ => None,
                };
                json!({"entry": around.entry(out::Shows::read(&state, &content), &to, fonso_is_on)})
            }
            Question::CanRetry { state, content } => json!(
                content.get("state").and_then(Value::as_str) == Some("unsent")
                    && matches!(out::Shows::read(&state, &content), out::Shows::Refused(unsent)
                    if service_answers::allows_listed_retry(
                        unsent.reason.as_deref(),
                        unsent.runner_code.as_deref(),
                        unsent.cause.as_deref(),
                    ))
            ),
            Question::Chat { chat, is_sure } => self
                .chats
                .get_mut(&chat)
                .map_or_else(chat::OpenChat::empty, |open| open.read(is_sure)),
            Question::WantedIds { chat } => {
                let mut ids: BTreeSet<_> = self.outbox.settled_ids().into_iter().collect();
                if let Some(open) = self.chats.get(&chat) {
                    ids.extend(open.wanted_ids().cloned());
                }
                json!(ids)
            }
            Question::Fonsos {} => json!(self.outbox.fonsos()),
            Question::LeftToSend {} => json!({"left": self.outbox.left_to_send().map(|left| {
                let computers: Vec<_> = left.computers.into_iter().map(|(computer, after)| json!({"computer": computer, "after": after})).collect();
                json!({"computers": computers, "fonsos": left.fonsos})
            })}),
            Question::IsUnsure { id } => json!(self.outbox.is_unsure(&id)),
            Question::MayDispatch { number, now } => {
                json!(self.ids.sends.get(&number).map_or_else(
                    || self.ids.calls.contains_key(&number)
                        || self.ids.chat_calls.contains_key(&number),
                    |request| self.outbox.may_dispatch(request, now.into()),
                ))
            }
            Question::Progress { owner } => {
                json!({"progress": self.files.progress(&OwnerId::new(owner)).map(|p| {
                    json!({"number": p.number, "of": p.of, "percent": p.percent})
                })})
            }
        }
    }
}

#[derive(Debug)]
enum Refusal {
    BadRequest(&'static str),
    Panicked,
    Ended,
}

fn reconcile_chats(
    chats: &mut BTreeMap<Address, chat::OpenChat>,
    messages: &[&out::Message],
    settled: &[MessageId],
    places: &BTreeMap<FonsoId, Address>,
    changed: &mut BTreeSet<Address>,
) {
    for (chat, open) in chats {
        let messages: Vec<_> = messages
            .iter()
            .filter(|message| chat::concerns(message, chat, places))
            .map(|&message| message.clone())
            .collect();
        if open.reconcile(&messages, settled) {
            changed.insert(chat.clone());
        }
    }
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

impl RulesSending {
    fn turn(&mut self, run: impl FnOnce(&mut Live) -> Result<Value, Refusal>) -> Reply {
        let Some(live) = &mut self.live else {
            return Refusal::Ended.reply();
        };
        match private_turn(|| run(live).map(success)) {
            Ok(Ok(reply)) => reply,
            Ok(Err(refusal)) => refusal.reply(),
            Err(_) => {
                self.live = None;
                Refusal::Panicked.reply()
            }
        }
    }
}

/// Starts the machines and replies with their first turn, or returns NULL on refusal.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_sending_new(
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) -> *mut RulesSending {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { input(request, len) };
    let (handle, says) = match private_turn(|| -> Result<_, Refusal> {
        let (live, value) = Live::start(read::read(request)?);
        Ok((
            Box::new(RulesSending {
                live: Some(live),
                #[cfg(test)]
                _alive: crate::tests::Alive::new(),
            }),
            success(value),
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

/// Handles one event. An invalid request changes nothing.
///
/// # Safety
/// `rules` is NULL or borrowed exclusively from `rules_sending_new`; `request` and `reply` follow `rules_sending_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_sending_handle(
    rules: *mut RulesSending,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    let says = match unsafe { rules.as_mut() } {
        Some(rules) => rules.turn(|live| live.handle(read::read(unsafe { input(request, len) })?)),
        None => Refusal::BadRequest("rules").reply(),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Answers one question without advancing the machines.
///
/// # Safety
/// `rules` is NULL or borrowed exclusively from `rules_sending_new`; `request` and `reply` follow `rules_sending_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_sending_ask(
    rules: *mut RulesSending,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    let says = match unsafe { rules.as_mut() } {
        Some(rules) => rules.turn(|live| Ok(live.ask(read::read(unsafe { input(request, len) })?))),
        None => Refusal::BadRequest("rules").reply(),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Checks the sizes and types the composer wants to send against the chat's limits.
///
/// # Safety
/// `request` and `reply` follow `rules_sending_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_sending_limits(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { input(request, len) };
    let says = match private_turn(|| -> Result<_, Refusal> {
        let read::CheckLimits { limits, files } = read::read(request)?;
        let files: Vec<_> = files
            .into_iter()
            .map(|size| file::File {
                id: out::FileId::new(""),
                stored_as: String::new(),
                name: String::new(),
                mime: size.mime,
                size: size.size,
                sha256: String::new(),
                long_side: None,
            })
            .collect();
        let trouble = file::Limits::from(limits).check(&files).err();
        Ok(success(json!({"trouble": trouble})))
    }) {
        Ok(Ok(reply)) => reply,
        Ok(Err(refusal)) => refusal.reply(),
        Err(_) => Refusal::Panicked.reply(),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}

/// Releases the handle. NULL is allowed.
///
/// # Safety
/// `rules` is NULL or a handle returned by `rules_sending_new` that has not been freed and is not borrowed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_sending_free(rules: *mut RulesSending) {
    if !rules.is_null() {
        // SAFETY: the caller gives back the handle's unique ownership.
        drop(unsafe { Box::from_raw(rules) });
    }
}
