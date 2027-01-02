//! One handle for the phone's computer pages and update round. Keep the parsed answers so drawing never reads them again.

use std::collections::HashMap;

use all_computers::{Notes, Run, RunLine, Seen, Snapshot, Which};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use cortexkit_approval_statement::update;
use sentences::Language;
use serde_json::{Value, json};

use crate::{
    Reply,
    rules_handle::{BadRequest, page_handle},
};

mod object;
mod projection;
mod round;
mod wire;

use object::Object;
use wire::{Answer, Consent, Empty, Forget, Ids, NoteAnswer, Pages, Request, Step};

#[derive(Default)]
struct Live {
    snapshots: HashMap<String, Snapshot>,
    notes: HashMap<Which, Notes>,
    run: Option<Run>,
    /// The round's lines as they were given last.
    lines: Vec<RunLine>,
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
            Request::Window(Object(question)) => round::window(
                Language::choose(&question.languages),
                &self.seen(&question.computers),
                question.ticked.as_deref(),
            ),
            Request::Consent(Object(question)) => return consent(question),
            Request::RoundStep(Object(question)) => {
                let next = self.after(question.step).ok_or(BadRequest("round_step"))?;
                let memory = next.to_kept();
                if !question.is_tried {
                    self.run = Some(next);
                }
                json!({"memory": memory})
            }
            Request::RoundTake(Object(question)) => {
                self.run = Run::from_kept(&question.memory);
                self.lines.clear();
                json!({"is_taken": self.run.is_some()})
            }
            Request::RoundStands(Object(question)) => {
                let round = if let Some(run) = &self.run {
                    let seen = self.seen(&question.known);
                    let stand = all_computers::where_it_stands(&seen, run, question.now_ms);
                    let round = round::stands(Language::choose(&question.languages), run, &stand)?;
                    self.lines = stand.lines;
                    round
                } else {
                    Value::Null
                };
                json!({"round": round})
            }
            Request::RoundEnd(_) => {
                self.run = None;
                self.lines.clear();
                json!({})
            }
        })
    }

    fn seen<'a>(&'a self, computers: &'a [Object<wire::Computer>]) -> Vec<Seen<'a>> {
        computers
            .iter()
            .map(|Object(one)| Seen {
                id: &one.id,
                name: &one.name,
                snapshot: self.snapshots.get(&one.id),
                reach: (&one.reach).into(),
                main: one.main,
                here: false,
                updates_from_here: one.updates_from_here.into(),
                counts_there: one.counts_there.into(),
                clock_ahead_ms: one.clock_ahead_ms,
                is_current: one.is_current,
            })
            .collect()
    }

    fn pages(&self, question: Pages) -> Value {
        let all = self.seen(&question.computers);
        projection::pages(
            Language::choose(&question.languages),
            &all,
            &self.notes,
            &question.notes_refused,
            question.round_goes_on,
        )
    }

    /// The round after a step. `None` if there's no round that it could belong to.
    fn after(&self, step: Step) -> Option<Run> {
        let run = self.run.as_ref();
        Some(match step {
            Step::Confirm(Object(confirm)) => {
                let computers: Vec<_> = confirm
                    .computers
                    .iter()
                    .map(|Object(one)| (one.id.as_str(), one.plan_digest.as_str()))
                    .collect();
                match run {
                    Some(run) => run.confirmed_again(confirm.issued_at_ms, &computers),
                    None => Run::new(&confirm.me, confirm.issued_at_ms, &computers),
                }
            }
            Step::AcceptRefused(Object(one)) => run?.accept_refused(&one.id, &one.code),
            Step::Starts(Object(one)) => run?.starts(&one.id),
            Step::StartEnded(Object(one)) => run?.start_ended(&one.id, (&one.end).into()),
            Step::ReadAnew(Object(one)) => run?.read_anew(&one.id),
            // The person was asked about the line as it stood last.
            Step::GoesOn(Object(one)) => {
                let line = self.lines.iter().find(|line| line.id == one.id)?;
                run?.goes_on(line)
            }
            Step::StopsAfter(Object(one)) => run?.stops(&one.id),
        })
    }
}

fn consent(question: Consent) -> Result<Value, BadRequest> {
    let computers = question
        .computers
        .into_iter()
        .map(|Object(one)| update::Computer::new(one.id, one.pairing_id, one.plan_digest))
        .collect::<Option<Vec<_>>>()
        .ok_or(BadRequest("consent"))?;
    let statement = update::Statement::new(
        computers,
        question.device_fingerprint,
        question.issued_at_ms,
    )
    .ok_or(BadRequest("consent"))?;
    Ok(json!({"statement": URL_SAFE_NO_PAD.encode(statement.to_bytes())}))
}

page_handle!(
    RulesAllComputers,
    rules_all_computers_new,
    rules_all_computers_handle,
    rules_all_computers_free
);

#[cfg(test)]
mod tests;
