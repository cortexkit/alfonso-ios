use phone_restore::{Bytes, Notice, Part, PartState, Phase, Run, State, Task};
use restore_words::{
    ChecklistWords, ComputerWords, PartWords, PartsWords, ProgressWords, RunWords, TaskWords,
};
use serde_json::{Value, json};

use super::{BadRequest, Kind, Live, wire::Question};
use crate::{
    rules_handle::restore::{Words, shown},
    say::{Say, members, object, structs, words},
};

impl Live {
    pub(super) fn ask(&mut self, question: Question) -> Result<Value, BadRequest> {
        Ok(match question {
            Question::Page { words, .. } => json!({"page": self.page(&words)}),
            Question::MayDispatch { number } => {
                json!({"may_dispatch": self.calls.pending(number, Kind::Tick)?
                .is_some_and(|id| self.rules.may_dispatch(id))})
            }
        })
    }

    fn page(&mut self, words: &Words) -> Value {
        let card = self.rules.card();
        let (kind, causes) = self.rules.notice();
        let language = words.language(&self.languages);
        let ComputerWords {
            run,
            checklist,
            notice,
        } = restore_words::computer(
            card.as_ref(),
            (kind, causes.as_ref()),
            language,
            &words.computer,
            &words.names,
        );
        let run = run
            .zip(card.as_ref().and_then(|card| card.run.as_ref()))
            .map(|(words, facts)| run_view(words, facts));
        let checklist = checklist
            .zip(card.as_ref())
            .map(|(words, card)| self.checklist(words, &card.todo));
        let notice = notice.map(|notice| json!({"kind": kind.say(), "words": notice.say()}));
        json!({"run": run, "checklist": checklist, "notice": notice, "list_label": restore_words::list_label(language).say()})
    }

    fn checklist(&mut self, words: ChecklistWords, tasks: &[Task]) -> Value {
        let ChecklistWords { run, heading, rows } = words;
        let rows: Vec<_> = rows.into_iter().zip(tasks).map(|(task, facts)| {
            let TaskWords { key, done, pending, causes } = task;
            let key = key.as_ref().map(|key| shown(&mut self.keys, &mut self.numbers, key));
            json!({"id": facts.id, "key": key, "can_tick": key.is_some(), "done": done, "pending": pending, "causes": causes.say()})
        }).collect();
        json!({"run": run, "heading": heading.say(), "rows": rows})
    }
}

fn run_view(words: RunWords, facts: &Run) -> Value {
    let RunWords {
        id,
        heading,
        phase,
        progress,
        continuation,
        unchanged,
        lost_removed,
        causes,
        parts,
    } = words;
    let parts = parts.map(|parts| {
        let PartsWords {
            heading,
            chats,
            rows,
        } = parts;
        let rows: Vec<_> = rows
            .into_iter()
            .zip(&facts.parts)
            .map(|(words, facts)| part_view(words, facts))
            .collect();
        json!({"heading": heading.say(), "chats": chats.say(), "rows": rows})
    });
    json!({"id": id, "heading": heading.say(), "phase": phase.say(), "progress": progress.say(),
        "continuation": continuation.say(), "unchanged": unchanged.say(), "lost_removed": lost_removed.say(),
        "causes": causes.say(), "parts": parts, "state": facts.state.say(), "phase_fact": facts.phase.say(),
        "alive": facts.alive, "bytes": facts.bytes.say()})
}

fn part_view(words: PartWords, facts: &Part) -> Value {
    let PartWords {
        id,
        title,
        state,
        progress,
        causes,
    } = words;
    json!({"id": id, "title": title.say(), "state": state.say(), "state_fact": facts.state.say(),
        "progress": progress.say(), "bytes": facts.bytes.say(), "causes": causes.say()})
}

structs! {
    Bytes { done, total }
    ProgressWords { text, bytes }
}

words! {
    State {
        Running => "running", Stopped => "stopped", Partial => "partial", Done => "done",
        Undone => "undone", Expired => "expired", Other => "other",
    }
    Phase {
        Here => "here", Prepare => "prepare", Check => "check", Place => "place", Start => "start", Undo => "undo", Other => "other",
    }
    PartState {
        Waiting => "waiting", Held => "held", Preparing => "preparing", Prepared => "prepared", Placing => "placing",
        Back => "back", LeftOut => "left_out", AsBefore => "as_before", Other => "other",
    }
    Notice { NotSent => "not_sent", Refused => "refused", MayHaveRun => "may_have_run", }
}
