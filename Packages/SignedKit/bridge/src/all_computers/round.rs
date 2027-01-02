//! Project the update window and round without deciding what to start or what to say.

use all_computers::{
    ComputerName, Next, Offer, Opens, Run, RunLine, RunState, Seen, Stand, Stop, Why, words,
};
use sentences::Language;
use serde_json::{Value, json};

use crate::{rules_handle::BadRequest, say::Say};

pub(super) fn update_button(language: Language, seen: &[Seen<'_>]) -> Option<Value> {
    let opens = all_computers::opens(seen)?;
    let computer = match &opens {
        Opens::All => None,
        Opens::One(one) => Some(&one.id),
    };
    Some(json!({"says": words::open(language, &opens).say(), "computer": computer}))
}

pub(super) fn window(language: Language, seen: &[Seen<'_>], ticked: Option<&[String]>) -> Value {
    let mut selected = Vec::new();
    let rows: Vec<_> = all_computers::ticks(seen)
        .iter()
        .map(|tick| {
            let is_ticked =
                tick.plan_digest.is_some() && ticked.is_none_or(|ids| ids.contains(&tick.id));
            if is_ticked {
                selected.push(ComputerName {
                    id: tick.id.clone(),
                    name: tick.name.clone(),
                });
            }
            json!({
                "id": tick.id,
                "name": words::computer(language, &tick.id, &tick.name).say(),
                "says": words::tick(language, tick).say(),
                "quote": offer_quote(&tick.offer),
                "plan_digest": tick.plan_digest,
                "is_ticked": is_ticked,
                "asks_first": words::asks_first(language, tick).map(|says| says.say()),
            })
        })
        .collect();
    let opens = all_computers::opens(seen).unwrap_or(Opens::All);
    json!({
        "title": words::open_title(language, &opens).say(),
        "what_happens": words::what_happens(language, &selected, None).say(),
        "rows": rows,
        "button": words::update_ticked(language, &selected).say(),
    })
}

pub(super) fn offer_quote(offer: &Offer) -> Option<&str> {
    match offer {
        Offer::Not(Why::Other(Some(quote))) => Some(quote.text()),
        _ => None,
    }
}

pub(super) fn stands(language: Language, run: &Run, stand: &Stand) -> Result<Value, BadRequest> {
    let lines = stand
        .lines
        .iter()
        .map(|one| Ok(line(language, one, plan_of(run, &one.id)?)))
        .collect::<Result<Vec<_>, _>>()?;
    let may_close = || words::may_close(language, words::Device::Phone);
    let (above, stop) = match &stand.stop {
        Stop::No => (may_close(), None),
        Stop::Possible(computer) => {
            let label = words::stop_after(language, computer).say();
            (
                may_close(),
                Some(json!({"id": computer.id, "label": label})),
            )
        }
        Stop::After { computer, others } => (words::stops_after(language, computer, *others), None),
    };
    Ok(json!({
        "title": words::updating(language).say(),
        "above": above.say(),
        "stop": stop,
        "lines": lines,
        "next": next(language, run, stand)?,
    }))
}

fn line(language: Language, one: &RunLine, plan_digest: &str) -> Value {
    let state = match &one.state {
        RunState::Waits(_) => "waits",
        RunState::Starts => "starts",
        RunState::Working(_) => "working",
        RunState::Restarting => "restarting",
        RunState::Away { .. } => "away",
        RunState::Updated => "updated",
        RunState::Trouble { .. } => "trouble",
        RunState::NothingChanged { .. } => "nothing_changed",
        RunState::NotFinished { .. } => "not_finished",
        RunState::OffNow => "off_now",
        RunState::Busy => "busy",
        RunState::DoesntStart => "doesnt_start",
        RunState::AllowThere => "allow_there",
        RunState::NotStarted => "not_started",
    };
    let quote = match &one.state {
        RunState::NothingChanged { says } | RunState::NotFinished { says } => {
            says.as_ref().map(|says| says.text())
        }
        _ => None,
    };
    let refusal = one
        .refusal
        .as_ref()
        .map(|refusal| words::refused(language, refusal, &one.id, &one.name).say());
    json!({
        "id": one.id,
        "name": words::computer(language, &one.id, &one.name).say(),
        "refusal": refusal,
        "plan_digest": plan_digest,
        "says": words::run_line(language, one).say(),
        "quote": quote,
        "state": state,
    })
}

fn plan_of<'a>(run: &'a Run, id: &str) -> Result<&'a str, BadRequest> {
    run.computers()
        .find(|(computer, _)| *computer == id)
        .map(|(_, plan)| plan)
        .ok_or(BadRequest("round_stands"))
}

fn next(language: Language, run: &Run, stand: &Stand) -> Result<Value, BadRequest> {
    // Without the rules' plan or question there is no complete action to return.
    let incomplete = BadRequest("round_stands");
    Ok(match &stand.next {
        Next::Start(id) => {
            json!({"start": {"id": id, "plan_digest": plan_of(run, id)?}})
        }
        Next::Wait => json!("wait"),
        Next::AskToGoOn { about, then } => {
            let one = stand
                .lines
                .iter()
                .find(|line| line.id == *then)
                .ok_or(incomplete)?;
            let computer = ComputerName {
                id: one.id.clone(),
                name: one.name.clone(),
            };
            let says = words::go_on(language, stand).ok_or(incomplete)?;
            json!({"ask_to_go_on": {
                "about": about, "then": then, "says": says.say(),
                "button": words::update_one(language, &computer).say(),
            }})
        }
        Next::AskAgain { ids, .. } => {
            let says = words::ask_again(language, stand).ok_or(incomplete)?;
            json!({"ask_again": {"ids": ids, "says": says.say()}})
        }
        Next::Done => json!("done"),
        Next::Over => json!("over"),
    })
}
