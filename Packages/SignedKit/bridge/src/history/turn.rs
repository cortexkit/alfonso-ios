use permission_words::Sentence;
use phone_history as phone;
use serde_json::{Value, json};

use super::{Live, wire::Event};
use crate::{rules_handle::BadRequest, say::Say};

impl Live {
    pub(super) fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let mut reason = None;
        let mut unexpected = Vec::new();
        match event {
            Event::Computers { computers, now } => self
                .rules
                .set_computers(computers.into_iter().map(Into::into).collect(), now),
            Event::Fonsos { fonsos } => self
                .rules
                .set_fonsos(fonsos.into_iter().map(Into::into).collect()),
            Event::OwnDevice { id } => self.rules.set_own_device(id.map(Into::into)),
            Event::Language { languages } => {
                self.app.languages = languages;
                self.rules.set_language(self.app.language());
            }
            Event::Open { about, now } => self.rules.open(about.map(Into::into), now),
            Event::Close {} => self.rules.close(),
            Event::CameBack { now } => self.rules.came_back(now),
            Event::Refresh { now } => self.rules.refresh(now),
            Event::More { now } => self.rules.more(now),
            Event::IsThere { computer, now } => self.rules.is_there(&computer.into(), now),
            Event::Heard { id, end, now } => {
                let (id, computer) = self.asks.remove(&id).ok_or(BadRequest("id"))?;
                if let Some(why) = self.rules.heard(id, (&end).into(), now) {
                    unexpected.push(json!({"computer": computer.as_str(), "reason": why.reason()}));
                }
            }
            Event::ChooseBy { by, now } => self.rules.choose_by(by.into(), now),
            Event::ChooseFonso { fonso, now } => {
                self.rules.choose_fonso(fonso.map(Into::into), now)
            }
            Event::ShowAll { now } => self.rules.show_all(now),
            Event::OpenAnswer { row } => {
                self.rules.open_answer(&row.as_str().into());
            }
            Event::CloseAnswer {} => self.rules.close_answer(),
            Event::PressDelete { computer } => self.rules.press_delete(&computer.into()),
            Event::Confirm { id } => {
                let (_, id) = self
                    .question
                    .filter(|&(number, _)| number == id)
                    .ok_or(BadRequest("id"))?;
                // The system check uses the words of the question that was just confirmed.
                reason = self
                    .rules
                    .question()
                    .map(|question| self.question_words(question).reason);
                self.rules.confirm(id);
            }
            Event::Dismiss {} => self.rules.dismiss(),
            Event::Checked { id, end, now } => {
                let id = self.checks.remove(&id).ok_or(BadRequest("id"))?;
                self.rules.checked(id, end.into(), now);
            }
            Event::Ended { id, end, now } => {
                let (id, computer) = self.deletes.remove(&id).ok_or(BadRequest("id"))?;
                if let Some(why) = self.rules.ended(id, (&end).into(), now) {
                    unexpected.push(json!({"computer": computer.as_str(), "reason": why.reason()}));
                }
            }
            Event::PutAway { computer } => self.rules.put_away(&computer.into()),
            Event::Tick { now } => self.rules.tick(now),
        }
        Ok(self.turn(reason, unexpected))
    }

    pub(super) fn turn(&mut self, reason: Option<Sentence>, unexpected: Vec<Value>) -> Value {
        self.numbers.current(
            &mut self.question,
            self.rules.question().map(|question| question.id),
        );

        // Forget only reads already handed out. A reply received in this event is already finished.
        let mut forget = Vec::new();
        self.asks.retain(|number, (id, _)| {
            if self.rules.waits_for(*id) {
                true
            } else {
                forget.push(*number);
                false
            }
        });

        let mut asks = Vec::new();
        let mut checks = Vec::new();
        let mut deletes = Vec::new();
        for order in self.rules.orders() {
            let number = self.numbers.next();
            match order {
                phone::Order::Ask {
                    id,
                    computer,
                    params,
                } => {
                    asks.push(json!({"id": number, "computer": computer.as_str(), "operation": phone::HISTORY, "params": params}));
                    self.asks.insert(number, (id, computer));
                }
                phone::Order::Check { id, computer } => {
                    let reason = reason.as_ref().expect("a check follows a confirmation");
                    checks.push(json!({"id": number, "computer": computer.key.as_str(), "reason": reason.say()}));
                    self.checks.insert(number, id);
                }
                phone::Order::Delete {
                    id,
                    computer,
                    params,
                    until,
                } => {
                    deletes.push(json!({"id": number, "computer": computer.as_str(), "operation": phone::DELETE,
                        "params": params, "until": until}));
                    self.deletes.insert(number, (id, computer));
                }
            }
        }
        json!({"asks": asks, "checks": checks, "deletes": deletes, "forget": forget,
            "wake_at": self.rules.wake_at(), "unexpected": unexpected})
    }
}
