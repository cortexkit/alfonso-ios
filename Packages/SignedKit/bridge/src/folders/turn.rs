use phone_folders as phone;
use serde_json::{Value, json};

use super::{Live, wire::Event};
use crate::rules_handle::BadRequest;

impl Live {
    pub(super) fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let event = match event {
            Event::Computers { computers } => {
                self.computers = computers;
                phone::Event::Computers(self.computers.iter().map(Into::into).collect())
            }
            Event::Language { languages } => {
                self.languages = languages;
                return Ok(self.turn(Vec::new()));
            }
            Event::Open { computer } => phone::Event::Open(computer.into()),
            Event::Look {} => phone::Event::Look,
            Event::Close {} => phone::Event::Close,
            Event::Press { row } => phone::Event::Press(row.as_str().into()),
            Event::Approve { id } => {
                let (_, id) = self
                    .sheet
                    .filter(|&(number, _)| number == id)
                    .ok_or(BadRequest("id"))?;
                phone::Event::Approve(id)
            }
            Event::Dismiss {} => phone::Event::Dismiss,
            Event::Heard { id, ref end } => {
                let id = self.asks.remove(&id).ok_or(BadRequest("id"))?;
                phone::Event::Heard(id, end.into())
            }
            Event::Ended { id, ref end } => {
                let id = self.approvals.remove(&id).ok_or(BadRequest("id"))?;
                phone::Event::Ended(id, end.into())
            }
        };
        let orders = self.rules.handle(event);
        Ok(self.turn(orders))
    }

    pub(super) fn turn(&mut self, orders: Vec<phone::Order>) -> Value {
        self.numbers.current(
            &mut self.sheet,
            self.rules
                .page()
                .and_then(|page| page.sheet)
                .map(|sheet| sheet.id),
        );

        let mut asks = Vec::new();
        let mut approvals = Vec::new();
        for order in orders {
            let number = self.numbers.next();
            match order {
                phone::Order::Ask { id, computer } => {
                    // This is the fixed request of Order::Ask; approvals already carry their own params.
                    asks.push(json!({"id": number, "computer": computer.as_str(), "operation": "enumerate", "params": "{}"}));
                    self.asks.insert(number, id);
                }
                phone::Order::Approve(call) => {
                    approvals.push(json!({"id": number, "computer": call.computer.as_str(),
                        "operation": call.operation(), "params": call.params}));
                    self.approvals.insert(number, call.id);
                }
            }
        }
        json!({"asks": asks, "approvals": approvals})
    }
}
