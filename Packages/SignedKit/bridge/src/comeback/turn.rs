use phone_restore as phone;
use serde_json::{Value, json};

use super::{BadRequest, Kind, Live, wire::Event};
use crate::rules_handle::{ReadEnd, restore::pressed};

impl Live {
    pub(super) fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let orders = match event {
            Event::Connection {
                source,
                read_withdrawn,
                can_tick,
                new_session,
            } => self.rules.connection(
                source.map(Into::into),
                read_withdrawn,
                can_tick,
                new_session,
            ),
            Event::Frame { number, body } => {
                let Some(id) = self.calls.pending(number, Kind::Watch)? else {
                    return Ok(self.turn(Vec::new(), Some(number)));
                };
                self.rules.frame(id, &body.0);
                Vec::new()
            }
            Event::Answered { number, end, now } => {
                let Some(id) = self.calls.finish(number, Kind::Read)? else {
                    return Ok(self.turn(Vec::new(), Some(number)));
                };
                let body = match &end {
                    ReadEnd::Answer { body } => Some(body.0.as_slice()),
                    ReadEnd::Refused { .. } | ReadEnd::NoAnswer {} => None,
                };
                self.rules.answered(id, body, now).into_iter().collect()
            }
            Event::WatchEnded { number, now } => {
                let Some(id) = self.calls.finish(number, Kind::Watch)? else {
                    return Ok(self.turn(Vec::new(), Some(number)));
                };
                self.rules.watch_ended(id, now);
                Vec::new()
            }
            Event::Tick { key, done } => self
                .rules
                .tick(pressed(&self.keys, key)?, done)
                .into_iter()
                .collect(),
            Event::Tapped { number, end } => {
                let Some(id) = self.calls.finish(number, Kind::Tick)? else {
                    return Ok(self.turn(Vec::new(), Some(number)));
                };
                self.rules.tapped(id, end.into())
            }
            Event::Wake { now } => self.rules.wake(now).into_iter().collect(),
            Event::Reread {} => self.rules.reread(),
        };
        Ok(self.turn(orders, None))
    }

    pub(super) fn turn(&mut self, orders: Vec<phone::Order>, unexpected: Option<u64>) -> Value {
        let (mut read, mut watch, mut stop) = (None, None, false);
        let mut ticks = Vec::new();
        for order in orders {
            match order {
                phone::Order::Read { number } => {
                    read = Some(self.calls.issued(&mut self.numbers, Kind::Read, number))
                }
                phone::Order::Watch { number } => {
                    watch = Some(self.calls.issued(&mut self.numbers, Kind::Watch, number))
                }
                phone::Order::Stop => stop = true,
                phone::Order::Tick { number, key, done } => {
                    // This is the entire wire input of Order::Tick. The checklist key never goes to the service.
                    let params = json!({"id": key.id(), "done": done}).to_string();
                    let number = self.calls.issued(&mut self.numbers, Kind::Tick, number);
                    ticks.push(json!({"number": number, "params": params}));
                }
            }
        }
        json!({"read": read, "watch": watch, "stop": stop, "ticks": ticks,
            "wake_at": self.rules.wake_at(), "unexpected": unexpected})
    }
}
