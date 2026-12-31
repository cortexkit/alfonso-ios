use std::collections::HashSet;

use phone_permissions as phone;
use serde_json::{Value, json};

use super::{Live, Refusal, wire::Event};
use crate::{bytes::Bytes, rules_handle::CallEnd, say::Say};

#[derive(Default)]
pub(super) struct Work {
    asks: Vec<phone::Ask>,
    calls: Vec<phone::Call>,
    sign: Option<phone::ToSign>,
    publish: Option<phone::Publish>,
    seen: Option<phone::SeenWentBack>,
    keep: Vec<phone::ComputerKey>,
    unexpected: Vec<Value>,
}

impl Work {
    fn unexpected(
        &mut self,
        computer: &phone::ComputerKey,
        part: &'static str,
        unexpected: Option<phone::Unexpected>,
    ) {
        if let Some(unexpected) = unexpected {
            self.unexpected.push(
                json!({"code": unexpected.reason(), "computer": computer.as_str(), "part": part}),
            );
        }
    }
}

fn distinct<'a>(
    values: impl IntoIterator<Item = &'a str>,
    part: &'static str,
) -> Result<(), Refusal> {
    let mut seen = HashSet::new();
    if values.into_iter().any(|key| !seen.insert(key)) {
        return Err(Refusal::BadRequest(part));
    }
    Ok(())
}

impl Live {
    pub(super) fn handle(&mut self, event: Event) -> Result<Value, Refusal> {
        let mut work = Work::default();
        match event {
            Event::Computers { computers } => {
                distinct(computers.iter().map(|one| one.key.as_str()), "computers")?;
                self.computers = computers.into_iter().map(Into::into).collect();
                self.rules.set_computers(self.computers.clone());
            }
            Event::Fonsos { fonsos } => {
                distinct(fonsos.iter().map(|one| one.id.as_str()), "fonsos")?;
                self.fonsos = fonsos.into_iter().map(Into::into).collect();
                self.rules.set_fonsos(self.fonsos.clone());
            }
            Event::Language { languages } => {
                self.app.languages = languages;
                self.rules.set_language(self.app.language());
            }
            Event::Restore { computer, bytes } => {
                self.rules.restore(&computer.into(), &bytes.0);
            }
            Event::Read { computers } => {
                distinct(computers.iter().map(String::as_str), "computers")?;
                work.asks.extend(
                    computers
                        .into_iter()
                        .filter_map(|one| self.rules.ask(&one.into())),
                );
            }
            Event::Heard { id, end, now } => {
                let (id, computer) = self.asks.remove(&id).ok_or(Refusal::BadRequest("id"))?;
                let now = phone_merge::Now {
                    steady: now.steady,
                    real: now.real,
                };
                let taken = self.rules.heard_at(id, (&end).into(), now);
                work.unexpected(&computer, "read", taken.unexpected);
                if taken.list_changed {
                    work.keep.push(computer);
                }
            }
            Event::Wake { steady } => work.asks = self.rules.wake(steady),
            Event::Press { row } => work.asks = self.rules.press(&row.as_str().into()),
            Event::PressConfirm { row, computer } => {
                work.asks = self
                    .rules
                    .press_confirm(&row.as_str().into(), &computer.into());
            }
            Event::PressConfirmAll { holder, computer } => {
                work.asks = self
                    .rules
                    .press_confirm_all(&holder.into(), &computer.into());
            }
            Event::PressId {
                computer,
                module,
                id,
            } => work.asks = self.rules.press_id(&computer.into(), &module, &id),
            Event::Again {} => work.asks = self.rules.again(),
            Event::Dismiss {} => self.rules.dismiss(),
            Event::Confirm { id, choice } => {
                let id = self.question_id(id)?;
                let Some(phone::Asking::Ask(question)) = self.rules.asking() else {
                    return Err(Refusal::BadRequest("id"));
                };
                let choice = question
                    .choices
                    .get(choice)
                    .ok_or(Refusal::BadRequest("choice"))?
                    .clone();
                work.calls = self.rules.confirm(id, &choice);
            }
            Event::Ended { id, end } => {
                let (call, computer) = self
                    .calls
                    .get(&id)
                    .cloned()
                    .ok_or(Refusal::BadRequest("id"))?;
                let ended = self.rules.ended(call, (&end).into());
                // An unreadable answer also leaves the revoke in doubt in the rules.
                if !matches!(end, CallEnd::NotKnown {}) && ended.unexpected.is_none() {
                    self.calls.remove(&id);
                }
                work.asks.extend(ended.ask);
                work.unexpected(&computer, "revoke", ended.unexpected);
            }
            Event::Prepared { id, end } => {
                let (id, computer) = self.prepares.remove(&id).ok_or(Refusal::BadRequest("id"))?;
                let prepared = self.rules.prepared(id, (&end).into());
                work.asks.extend(prepared.ask);
                work.unexpected(&computer, "prepare", prepared.unexpected);
            }
            Event::Sign {
                id,
                public_key,
                now,
            } => {
                let id = self.question_id(id)?;
                let key = phone_signed::PublicKey::new(&public_key.0)
                    .ok_or(Refusal::BadRequest("public_key"))?;
                work.sign = self.rules.sign(id, &key, crate::now(now.ms, now.clock));
            }
            Event::Signed { id, end } => {
                let id = self.signs.remove(&id).ok_or(Refusal::BadRequest("id"))?;
                work.publish = self.rules.signed(id, (&end).into());
            }
            Event::Published {
                computer,
                about,
                state,
            } => {
                work.asks.extend(
                    self.rules
                        .published(&computer.into(), &about, (&state).into()),
                );
            }
            Event::PutAway { id } => self.rules.put_away(id),
            Event::Close {} => self.rules.close(),
            Event::CloseOverTheRules {} => self.rules.close_over_the_rules(),
            Event::CanDismissWentBack { computers } => {
                let computers: Vec<_> = computers.into_iter().map(Into::into).collect();
                self.rules.can_dismiss_went_back(&computers);
            }
            Event::DismissWentBack {
                computer,
                noticed_at_ms,
            } => {
                work.seen = self
                    .rules
                    .dismiss_went_back(&computer.into(), noticed_at_ms);
            }
            Event::WentBackSeenEnded {
                computer,
                noticed_at_ms,
                answered,
            } => {
                let seen = phone::SeenWentBack {
                    computer: computer.into(),
                    noticed_at_ms,
                };
                work.asks
                    .extend(self.rules.went_back_seen_ended(&seen, answered));
            }
        }
        Ok(self.turn(work))
    }

    fn question_id(&self, id: u64) -> Result<phone::QuestionId, Refusal> {
        self.question
            .filter(|one| one.0 == id)
            .map(|one| one.1)
            .ok_or(Refusal::BadRequest("id"))
    }

    pub(super) fn turn(&mut self, work: Work) -> Value {
        let current = match self.rules.asking() {
            Some(phone::Asking::Ask(question)) => Some(question.id),
            Some(phone::Asking::Sign(sheet)) => Some(sheet.id),
            _ => None,
        };
        if current != self.question.map(|one| one.1) {
            self.question = current.map(|id| (self.number(), id));
        }
        let asks: Vec<_> = work.asks.into_iter().map(|one| {
            let id = self.number();
            let value = json!({"id": id, "computer": one.computer.as_str(), "operation": "permissions.list_all", "params": one.params});
            self.asks.insert(id, (one.id, one.computer));
            value
        }).collect();
        let calls: Vec<_> = work.calls.into_iter().map(|one| {
            let id = self.number();
            let value = json!({"id": id, "computer": one.computer.as_str(), "operation": "permissions.revoke", "params": one.params});
            self.calls.insert(id, (one.id, one.computer));
            value
        }).collect();
        let prepare = self.rules.to_prepare().map(|one| {
            let id = self.number();
            let value = json!({"id": id, "computer": one.computer.as_str(), "params": one.params});
            self.prepares.insert(id, (one.id, one.computer));
            value
        });
        let sign = work.sign.map(|one| {
            let id = self.number();
            self.signs.insert(id, one.id);
            json!({"id": id, "bytes": Bytes(one.bytes).say()})
        });
        let signing = self.rules.signing().and_then(|current| {
            self.signs
                .iter()
                .find_map(|(&id, &one)| (one == current).then_some(id))
        });
        let publish = work.publish.map(|one| {
            json!({
                "computer": one.computer.as_str(), "ids": one.ids, "params": one.params,
                "about": one.about, "deliver_until_ms": one.deliver_until_ms,
            })
        });
        let seen = work.seen.map(|one| json!({
            "computer": one.computer.as_str(), "noticed_at_ms": one.noticed_at_ms, "params": one.params(),
        }));
        let keep: Vec<_> = work.keep.iter().map(|one| one.as_str()).collect();
        json!({"asks": asks, "calls": calls, "prepare": prepare, "sign": sign, "signing": signing,
            "publish": publish, "seen": seen, "keep": keep, "unexpected": work.unexpected, "wake_at": self.rules.next_wake()})
    }
}
