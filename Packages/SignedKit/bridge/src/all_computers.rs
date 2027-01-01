//! One handle for the phone's computer and updates pages. Keep the parsed answers so drawing never reads them again.

use std::collections::HashMap;

use all_computers::{FromHere, Notes, Seen, Snapshot, Which};
use sentences::Language;
use serde_json::{Value, json};

use crate::{
    Reply,
    rules_handle::{BadRequest, page_handle},
};

mod object;
mod projection;
mod wire;

use object::Object;
use wire::{Answer, Empty, Forget, Ids, NoteAnswer, Pages, Request};

#[derive(Default)]
struct Live {
    snapshots: HashMap<String, Snapshot>,
    notes: HashMap<Which, Notes>,
}

impl Live {
    fn new(_: Object<Empty>) -> (Self, Value) {
        (Self::default(), json!({}))
    }

    fn handle(&mut self, request: Request) -> Result<Value, BadRequest> {
        Ok(match request {
            Request::Answer(Object(Answer { id, body })) => {
                match Snapshot::read_answer(body.as_bytes()) {
                    Ok(snapshot) => {
                        let read_at_ms = snapshot.read_at_ms();
                        self.snapshots.insert(id, snapshot);
                        json!({"is_readable": true, "read_at_ms": read_at_ms})
                    }
                    Err(why) => json!({"is_readable": false, "why": why.reason()}),
                }
            }
            Request::Forget(Forget::OneOf(Object(Ids { ids }))) => {
                for id in ids {
                    self.snapshots.remove(&id);
                }
                json!({})
            }
            Request::Forget(Forget::All(_)) => {
                self.snapshots.clear();
                json!({})
            }
            Request::Notes(Object(NoteAnswer { body })) => {
                match Notes::read_answer(body.as_bytes()) {
                    Ok(notes) => {
                        let which = notes.which().clone();
                        let reply = json!({"is_readable": true, "part": which.id()});
                        self.notes.insert(which, notes);
                        reply
                    }
                    Err(why) => json!({"is_readable": false, "why": why.reason()}),
                }
            }
            Request::ForgetNotes(_) => {
                self.notes.clear();
                json!({})
            }
            Request::Pages(Object(question)) => self.pages(question),
        })
    }

    fn pages(&self, question: Pages) -> Value {
        let all: Vec<_> = question
            .computers
            .iter()
            .map(|Object(one)| Seen {
                id: &one.id,
                name: &one.name,
                snapshot: self.snapshots.get(&one.id),
                reach: (&one.reach).into(),
                main: one.main,
                here: false,
                updates_from_here: FromHere::NotKnown,
                counts_there: None,
                start_sent: false,
            })
            .collect();
        projection::pages(
            Language::choose(&question.languages),
            &all,
            &self.notes,
            &question.notes_refused,
        )
    }
}

page_handle!(
    RulesAllComputers,
    rules_all_computers_new,
    rules_all_computers_handle,
    rules_all_computers_free
);

#[cfg(test)]
mod tests;
