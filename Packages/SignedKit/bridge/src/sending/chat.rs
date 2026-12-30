use std::collections::{BTreeMap, BTreeSet};

use chat_outbox::{self as out, Address, MessageId, Shows};
use chat_own::{Call, Deletes, Heard, List, Own, Renamed};
use serde::Deserialize;
use serde_json::{Map, Value, json};

#[derive(Deserialize)]
pub(super) struct End {
    log: String,
    as_of: u64,
}

#[derive(Deserialize)]
pub(super) struct Entry {
    pub state: String,
    pub content: Map<String, Value>,
}

struct ChatList {
    end: Option<End>,
    gives_back: bool,
    entries: BTreeMap<MessageId, Shows>,
}

impl List for ChatList {
    fn shows(&self, id: &MessageId) -> Option<Shows> {
        self.entries.get(id).cloned()
    }

    fn end(&self) -> Option<(&str, u64)> {
        self.end.as_ref().map(|end| (end.log.as_str(), end.as_of))
    }

    fn gives_back(&self) -> bool {
        self.gives_back
    }
}

#[derive(Default, PartialEq, Eq)]
struct Draw {
    hidden: BTreeSet<MessageId>,
    without_entry: Vec<MessageId>,
    deletes: Deletes,
    retrying: Vec<Retrying>,
}

#[derive(PartialEq, Eq, serde::Serialize)]
struct Retrying {
    previous: MessageId,
    new: MessageId,
    shown_under: Option<MessageId>,
}

impl Draw {
    fn say(self, renamed: Vec<Renamed>) -> Value {
        let wanted = self
            .deletes
            .wanted
            .into_iter()
            .map(|(id, stays)| {
                let stays = stays.map(|stays| match stays {
                    out::Stays::HasArrived => "has_arrived",
                    out::Stays::StillWaits => "still_waits",
                    out::Stays::CannotBe => "cannot_be",
                });
                json!({"id": id, "stays": stays})
            })
            .collect::<Vec<_>>();
        let renamed = renamed
            .into_iter()
            .map(|renamed| json!({"from": renamed.from, "to": renamed.to}))
            .collect::<Vec<_>>();
        json!({"hidden": self.hidden, "without_entry": self.without_entry,
               "deletes": {"is_offered": self.deletes.is_offered, "wanted": wanted}, "renamed": renamed,
               "retrying": self.retrying})
    }
}

pub(super) struct OpenChat {
    own: Own,
    list: Option<ChatList>,
    fresh: bool,
    owned: Vec<MessageId>,
    retry_pairs: BTreeMap<MessageId, MessageId>,
    // Keep an id while Own may still be using its list entry to finish a deletion.
    deleting: BTreeSet<MessageId>,
    pending_delete: BTreeSet<MessageId>,
    renamed: Vec<Renamed>,
    last_drawn: (Draw, Draw),
}

impl OpenChat {
    pub fn new(chat: Address) -> Self {
        Self {
            own: Own::new(chat),
            list: None,
            fresh: false,
            owned: Vec::new(),
            retry_pairs: BTreeMap::new(),
            deleting: BTreeSet::new(),
            pending_delete: BTreeSet::new(),
            renamed: Vec::new(),
            last_drawn: (Draw::default(), Draw::default()),
        }
    }

    pub fn list(
        &mut self,
        end: Option<End>,
        gives_back: bool,
        entries: BTreeMap<MessageId, Entry>,
        now: i64,
    ) -> Heard {
        let entries = entries
            .into_iter()
            .map(|(id, entry)| (id, Shows::read(&entry.state, &entry.content)))
            .collect();
        self.list = Some(ChatList {
            end,
            gives_back,
            entries,
        });
        self.fresh = true;
        let heard = self.news();
        if let Some(list) = &self.list {
            for id in std::mem::take(&mut self.pending_delete) {
                self.own.deletes_other(&id, list, now);
            }
            let wanted = self.own.deletes(Some(list), true).wanted;
            self.deleting
                .retain(|id| list.entries.contains_key(id) || wanted.contains_key(id));
        }
        heard
    }

    pub fn news(&mut self) -> Heard {
        match self.list.as_ref().filter(|_| self.fresh) {
            Some(list) => self.own.list_shows(list),
            None => Heard::default(),
        }
    }

    /// Why the computer hasn't delivered a message that the list shows as refused.
    pub fn refusal(&self, id: &MessageId) -> Option<out::Unsent> {
        match self.list.as_ref().filter(|_| self.fresh)?.entries.get(id)? {
            Shows::Refused(unsent) => Some(unsent.clone()),
            _ => None,
        }
    }

    pub fn read_retry(&mut self, previous: MessageId, replacement: MessageId) {
        self.own.read_retry(previous, replacement);
    }

    pub fn set_retry_pairs(&mut self, pairs: BTreeMap<MessageId, MessageId>) {
        self.own.set_retry_pairs(pairs.clone());
        self.retry_pairs = pairs;
    }

    pub fn delete(&mut self, id: MessageId, now: i64) {
        self.deleting.insert(id.clone());
        match self
            .list
            .as_ref()
            .filter(|list| self.fresh && list.entries.contains_key(&id))
        {
            Some(list) => self.own.deletes_other(&id, list, now),
            // Until the app includes the row in its compact list, Own doesn't know how it stands.
            None => {
                self.pending_delete.insert(id);
            }
        }
    }

    pub fn watch_opened(&mut self) {
        self.fresh = false;
        self.own.is_opened();
    }

    pub fn new_session(&mut self) {
        self.fresh = false;
        self.own.is_new_session();
    }

    pub fn ended(
        &mut self,
        number: chat_own::CallNumber,
        outcome: &out::Outcome,
        now: i64,
    ) -> Heard {
        self.own.has_ended(number, outcome, now);
        self.news()
    }

    pub fn wake_at(&self) -> Option<i64> {
        self.own.wake_at()
    }
    pub fn tick(&mut self, now: i64) {
        self.own.tick(now);
    }

    pub fn reconcile(&mut self, messages: &[out::Message], settled: &[MessageId]) -> bool {
        self.owned = messages.iter().map(|message| message.id.clone()).collect();
        let renamed = self.own.outbox_has(messages, settled, self.list.as_ref());
        let drawn = (self.draw(false), self.draw(true));
        let changed = !renamed.is_empty() || drawn != self.last_drawn;
        self.last_drawn = drawn;
        self.renamed.extend(renamed);
        changed
    }

    fn draw(&self, is_sure: bool) -> Draw {
        let is_sure = is_sure && self.fresh;
        let list = self.list.as_ref();
        Draw {
            hidden: self.own.hidden(list, is_sure),
            without_entry: self
                .owned
                .iter()
                .filter(|id| self.own.without_entry(id))
                .cloned()
                .collect(),
            deletes: self.own.deletes(list, is_sure),
            retrying: self
                .retry_pairs
                .iter()
                .map(|(previous, new)| Retrying {
                    previous: previous.clone(),
                    new: new.clone(),
                    shown_under: self.own.shown_under(previous).cloned(),
                })
                .collect(),
        }
    }

    pub fn asks(&mut self, now: i64) -> Vec<Call> {
        self.list
            .as_ref()
            .filter(|_| self.fresh)
            .map_or_else(Vec::new, |list| self.own.asks(list, now))
    }

    pub fn read(&mut self, is_sure: bool) -> Value {
        self.draw(is_sure).say(std::mem::take(&mut self.renamed))
    }

    pub fn empty() -> Value {
        Draw::default().say(Vec::new())
    }

    pub fn wanted_ids(&self) -> impl Iterator<Item = &MessageId> {
        self.owned.iter().chain(&self.deleting)
    }
}

pub(super) fn concerns(
    message: &out::Message,
    chat: &Address,
    places: &BTreeMap<out::FonsoId, Address>,
) -> bool {
    if message.went_to.as_ref() == Some(chat) || message.refused_by.as_ref() == Some(chat) {
        return true;
    }
    match &message.to {
        out::To::Chat { chat: to, .. } => to == chat,
        out::To::Fonso { fonso, .. } => places.get(fonso) == Some(chat),
        out::To::Room { .. } => false,
    }
}
