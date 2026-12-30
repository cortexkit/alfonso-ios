use ::automation_review as flow;
use serde_json::{Value, json};

use super::{BadRequest, Live, wire::Event};
use crate::rules_handle::restore::pressed;

impl Live {
    pub(super) fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let event = match event {
            Event::Connected { status, resume } => {
                flow::Event::Connected(flow::Offered { status, resume })
            }
            Event::Disconnected {} => flow::Event::Disconnected,
            Event::Open {} => flow::Event::Open,
            Event::Close {} => flow::Event::Close,
            Event::Refresh {} => flow::Event::Refresh,
            Event::Check {} => flow::Event::Check,
            Event::OpenCanGoOn { key } => flow::Event::OpenCanGoOn(pressed(&self.keys, key)?),
            Event::OpenReminders { key } => flow::Event::OpenReminders(pressed(&self.keys, key)?),
            Event::NextReminders { key } => flow::Event::NextReminders(pressed(&self.keys, key)?),
            Event::Choose { key, choice } => flow::Event::Choose {
                key: pressed(&self.keys, key)?,
                choice: choice.into(),
            },
            Event::Answer { id, end } => {
                let Some(number) = self.calls.finish(id, ())? else {
                    return Ok(self.turn(Vec::new(), Some(id)));
                };
                flow::Event::Answer {
                    number,
                    end: end.into(),
                }
            }
        };
        let orders = self.rules.event(event);
        Ok(self.turn(orders, None))
    }

    pub(super) fn turn(&mut self, orders: Vec<flow::Order>, unexpected: Option<u64>) -> Value {
        let (mut asks, mut changes) = (Vec::new(), Vec::new());
        for order in orders {
            let target = if order.needs_resume_check() {
                &mut changes
            } else {
                &mut asks
            };
            let flow::Order {
                number,
                operation,
                params,
            } = order;
            let id = self.calls.issued(&mut self.numbers, (), number);
            target.push(json!({"id": id, "operation": operation, "params": params.to_string()}));
        }
        json!({"asks": asks, "changes": changes, "unexpected": unexpected})
    }
}
