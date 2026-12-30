//! C interface to the shared device machine and its page.

use std::{
    collections::HashMap,
    sync::atomic::{AtomicU64, Ordering},
};

use computer_devices::{Action, Effect, Machine, PageId, Ticket};
use devices_page::Naming;
use sentences::Language;
use serde_json::{Value, json};

use crate::{
    Reply,
    bytes::Bytes,
    rules_handle::{BadRequest, page_handle},
    say::Say,
};
use projection::Display;
use wire::{Event, Question, Start, raw};

mod projection;
mod wire;

fn fresh() -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    NEXT.try_update(Ordering::Relaxed, Ordering::Relaxed, |id| id.checked_add(1))
        .expect("device rule id space exhausted")
}

struct Live {
    machine: Machine,
    language: Language,
    computer: String,
    known: HashMap<String, String>,
    display: Display,
    read: Option<Ticket>,
    watch: Option<Ticket>,
    action: Option<Ticket>,
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        let mut live = Self {
            machine: Machine::new(PageId(fresh().into()), start.identity.0),
            language: Language::choose(&start.languages),
            computer: start.computer,
            known: start.known,
            display: Display::default(),
            read: None,
            watch: None,
            action: None,
        };
        let turn = live.turn(Vec::new(), Value::Null);
        (live, turn)
    }

    fn ticket(slot: Option<Ticket>, number: u64) -> Result<Ticket, BadRequest> {
        slot.filter(|ticket| ticket.sequence() == number)
            .ok_or(BadRequest("ticket"))
    }

    fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let mut dispatched = Value::Null;
        let effects = match event {
            Event::SetSession { connection } => self.machine.set_session(connection.session()?),
            Event::Refresh {} => self.machine.refresh(),
            Event::PageReply {
                ticket,
                body,
                clock,
            } => {
                let ticket = Self::ticket(self.read, ticket)?;
                self.read = None;
                self.display.invalidate();
                self.machine.page_reply(&ticket, raw(&body), clock.into())
            }
            Event::ReadEnded { ticket } => {
                let ticket = Self::ticket(self.read, ticket)?;
                self.read = None;
                self.machine.read_ended(&ticket);
                Vec::new()
            }
            Event::WatchNotice {
                ticket,
                body,
                clock,
            } => {
                let ticket = Self::ticket(self.watch, ticket)?;
                self.read = None;
                self.display.invalidate();
                self.machine.watch_notice(&ticket, raw(&body), clock.into())
            }
            Event::WatchEnded { ticket } => {
                let ticket = Self::ticket(self.watch, ticket)?;
                self.watch = None;
                self.machine.watch_ended(&ticket)
            }
            Event::Press { key, name } => {
                let key = self.display.key(key).ok_or(BadRequest("key"))?;
                self.machine.press(&key, name.as_deref())
            }
            Event::Confirm { ticket, yes, clock } => {
                self.machine
                    .confirm(&Self::ticket(self.action, ticket)?, yes, clock.into())
            }
            Event::Signed {
                ticket,
                reply,
                clock,
            } => self.machine.signed(
                &Self::ticket(self.action, ticket)?,
                reply.into(),
                clock.into(),
            ),
            Event::Dispatch { ticket, clock } => {
                match self
                    .machine
                    .dispatch(&Self::ticket(self.action, ticket)?, clock.into())
                {
                    Ok(call) => {
                        dispatched = call.say();
                        Vec::new()
                    }
                    Err(effects) => effects,
                }
            }
            Event::MutationReply { ticket, reply } => self
                .machine
                .mutation_reply(&Self::ticket(self.action, ticket)?, reply.reply()),
            Event::MutationNotSent { ticket } => self
                .machine
                .mutation_not_sent(&Self::ticket(self.action, ticket)?),
            Event::CancelAction { ticket } => self
                .machine
                .cancel_action(&Self::ticket(self.action, ticket)?),
            Event::Close {} => {
                self.read = None;
                self.machine.close()
            }
            Event::Reopen {} => self.machine.reopen(PageId(fresh().into())),
        };
        Ok(self.turn(effects, dispatched))
    }

    fn ask(&mut self, question: Question) -> Result<Value, BadRequest> {
        match question {
            Question::MaySign { ticket, clock } => Ok(json!(
                self.machine
                    .may_sign(&Self::ticket(self.action, ticket)?, clock.into())
            )),
        }
    }

    fn turn(&mut self, effects: Vec<Effect>, dispatched: Value) -> Value {
        let known = |id: &str| self.known.get(id).cloned();
        let naming = Naming {
            language: self.language,
            computer: &self.computer,
            known: &known,
        };
        let section = devices_page::section(&self.machine.view(), &naming);
        let effects: Vec<_> = effects.into_iter().map(|effect| match effect {
            Effect::Read(call) => {
                self.read = Some(call.ticket);
                json!({"read": {"call": call.say()}})
            }
            Effect::Watch(call) => {
                self.watch = Some(call.ticket);
                json!({"watch": {"call": call.say()}})
            }
            Effect::StopWatch(ticket) => {
                if self.watch == Some(ticket) { self.watch = None; }
                json!({"stop_watch": {"ticket": ticket.say()}})
            }
            Effect::Confirm { ticket, computer: _, action } => {
                self.action = Some(ticket);
                let device = if let Action::Unpair { target, .. } = &action {
                    section.as_ref().and_then(|section| section.rows.iter().find(|row| row.id == target.peer.fingerprint.as_str()))
                        .map(|row| &row.name)
                } else { None };
                json!({"confirm": {"ticket": ticket.say(), "question": devices_page::question(&action, &naming).say(),
                    "device": device.map(Say::say)}})
            }
            Effect::CancelConfirm(ticket) => json!({"cancel_confirm": {"ticket": ticket.say()}}),
            Effect::Sign { ticket, key, statement } => {
                json!({"sign": {"ticket": ticket.say(), "key": Bytes(key.to_bytes()).say(), "statement": Bytes(statement).say()}})
            }
            Effect::CancelSign(ticket) => json!({"cancel_sign": {"ticket": ticket.say()}}),
            Effect::Mutation(call) => {
                self.action = Some(call.ticket);
                json!({"mutation": {"call": call.say()}})
            }
            Effect::Outcome { ticket, computer: _, action, name, outcome } => {
                if self.action == Some(ticket) { self.action = None; }
                json!({"outcome": {"ticket": ticket.say(), "line": devices_page::outcome(&action, name.as_deref(), outcome, &naming).say()}})
            }
        }).collect();
        json!({"section": self.display.project(section), "effects": effects, "dispatched": dispatched,
            "own_pairing_id": self.machine.own_pairing_id().map(|id| id.as_str())})
    }
}

page_handle!(
    RulesDevices,
    rules_devices_new,
    rules_devices_handle,
    rules_devices_ask,
    rules_devices_free,
    Live::ask
);
