//! One handle for the Bot links page of a Fonso. The app carries out the crate's orders.

use std::collections::HashMap;

use bot_links::{
    After, Beside, Change, Does, Fonso, Saved, Source, Sources, Then, Tokens, chats::List, github,
    words,
};
use sentences::Language;
use serde_json::{Value, json};

use crate::{
    Reply,
    automations::Clock,
    rules_handle::{BadRequest, page_handle},
};

mod keys;
mod projection;
mod wire;

use keys::{Action, Drawing, Keys};
use projection::Projection;
use wire::{Answer, Draw, Event, Known, SavedSays, Start, WallClock};

struct Pending {
    change: Change,
    pressed: Option<Action>,
    reading: u64,
    only_lost: bool,
}

struct Pasting {
    tokens: Tokens,
    pressed: Action,
    saved: Option<Saved>,
    read_after: u64,
}

struct Live {
    fonso: Fonso,
    language: Language,
    github: Known<github::Bot>,
    chats: Known<List>,
    reading: u64,
    keys: Keys,
    pending: HashMap<u64, Pending>,
    pasting: HashMap<u64, Pasting>,
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        (
            Self {
                fonso: start.fonso.into(),
                language: Language::choose(&start.languages),
                github: Known::NotOffered,
                chats: Known::NotOffered,
                reading: 0,
                keys: Keys::default(),
                pending: HashMap::new(),
                pasting: HashMap::new(),
            },
            json!({}),
        )
    }

    fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let value = match event {
            Event::Said { github, chats } => {
                self.github = Known::read(github, github::Bot::read);
                self.chats = Known::read(chats, List::read);
                self.reading = self.keys.next();
                Value::Null
            }
            Event::Draw { what, clock } => self.draw(what, clock),
            Event::Press { number, labels } => self.press(number, &labels),
            Event::Answered { number, answer, at } => self.answered(number, answer, at),
            Event::Saved { number, entry } => self.saved(number, entry).unwrap_or(Value::Null),
            Event::Left { number } => self.left(number).unwrap_or(Value::Null),
            Event::GiveTo { id, other } => self.give_to(&id, &other.into()).unwrap_or(Value::Null),
        };
        Ok(json!({"value": value}))
    }

    fn project(&mut self, drawing: Drawing) -> Projection<'_> {
        Projection {
            language: self.language,
            drawing,
            keys: &mut self.keys,
            service: None,
        }
    }

    fn draw(&mut self, what: Draw, clock: WallClock) -> Value {
        let sources = Sources {
            github: self.github.source(),
            chats: self.chats.source(),
            beside: Beside::default(),
        };
        let drawing = match what {
            Draw::Page {} => Drawing::Page,
            Draw::Chat { .. } => Drawing::Chat,
            Draw::Github {} => Drawing::GitHub,
            Draw::Setup { .. } => Drawing::Setup,
        };
        self.keys.begin(drawing);
        let mut projection = Projection {
            language: self.language,
            drawing,
            keys: &mut self.keys,
            service: None,
        };
        let chats = match sources.chats {
            Source::Said(list) => Some(list),
            _ => None,
        };
        match what {
            Draw::Page {} => {
                json!({"page": projection.page(&bot_links::page(&self.fonso, &sources))})
            }
            Draw::Chat { id } => chats
                .and_then(|list| bot_links::bot(&self.fonso, list, &id))
                .map_or(Value::Null, |page| {
                    let zone = Clock::new(&clock.turns).unwrap_or_default();
                    let clock = words::Clock {
                        now: clock.now,
                        zone: &zone,
                    };
                    projection.service = Some(page.service);
                    json!({"chat": projection.chat(&page, &clock)})
                }),
            Draw::Github {} => bot_links::github_bot(&self.fonso, &sources).map_or(
                Value::Null,
                |page| json!({"github": projection.github(&page)}),
            ),
            Draw::Setup { service } => chats
                .and_then(|list| bot_links::setup(&self.fonso, list, service.into()))
                .map_or(Value::Null, |page| {
                    projection.service = Some(page.service);
                    json!({"setup": projection.setup(&page)})
                }),
        }
    }

    fn press(&mut self, number: u64, labels: &[String]) -> Value {
        let Some(action) = self.keys.press(number) else {
            return Value::Null;
        };
        // A retry cannot use tokens that the app has since left and already taken back.
        if action
            .tokens
            .is_some_and(|number| !self.pasting.contains_key(&number))
        {
            return Value::Null;
        }
        match &action.button.does {
            Does::Send(change) => json!({"send": self.send(change.clone(), Some(action))}),
            Does::Ask(question) => {
                let mut projection = self.project(Drawing::Detached);
                projection.service = action.service;
                json!({"ask": projection.question(question)})
            }
            Does::Open(link) => json!({"open": {"address": link.as_str()}}),
            Does::Connect(service) => json!({"setup": {"service": projection::service(*service)}}),
            Does::Save(tokens) => {
                let number = self.keys.next();
                let form = tokens.form();
                let labels: Vec<_> = labels.iter().map(String::as_str).collect();
                let label = tokens.label(&labels);
                self.pasting.insert(
                    number,
                    Pasting {
                        tokens: tokens.clone(),
                        pressed: action,
                        saved: None,
                        read_after: self.reading,
                    },
                );
                json!({"save": {"number": number, "provider": form.provider, "fields": form.fields, "label": label}})
            }
            Does::ShowRequest(id) => json!({"card": {"id": id}}),
            Does::SetUpGitHub(step) => json!({"github": {"step": projection::github_step(*step)}}),
        }
    }

    fn send(&mut self, change: Change, pressed: Option<Action>) -> Value {
        let number = self.keys.next();
        let send = projection::send(&change, number);
        self.pending.insert(
            number,
            Pending {
                change,
                pressed,
                reading: self.reading,
                only_lost: false,
            },
        );
        send
    }

    fn answered(&mut self, number: u64, answer: Answer, at: i64) -> Value {
        let Some(pending) = self.pending.get_mut(&number) else {
            return Value::Null;
        };
        let reconciled = matches!(answer, Answer::Lost {});
        if pending.only_lost && !reconciled {
            return Value::Null;
        }
        let list = if self.reading > pending.reading {
            said(&self.chats)
        } else {
            None
        };
        let Some(after) = outcome(&pending.change, answer, list, at) else {
            return json!({"is_open": true});
        };
        let service = pending.pressed.as_ref().and_then(|action| action.service);
        let code = after
            .code
            .as_ref()
            .zip(service)
            .and_then(|(code, service)| {
                projection::code(self.language, code, &self.fonso, service, at)
            });
        if after.then == Then::ReadAndAsk {
            pending.only_lost = true;
            return self
                .project(Drawing::Detached)
                .after(&after, None, None, code);
        }
        let Some(pending) = self.pending.remove(&number) else {
            return Value::Null;
        };
        if let Some(tokens) = pending.pressed.as_ref().and_then(|one| one.tokens) {
            if after.take_back.is_some() {
                self.pasting.remove(&tokens);
            } else if !reconciled && let Some(pasting) = self.pasting.get_mut(&tokens) {
                // Leaving must use a reading taken after the last answer, not the setup's old list.
                pasting.read_after = self.reading;
            }
        }
        let again = after
            .again
            .as_ref()
            .zip(pending.pressed)
            .map(|(change, mut action)| {
                action.button.does = Does::Send(change.clone());
                action
            });
        let take_back = after
            .take_back
            .clone()
            .map(|change| self.send(change, None));
        self.project(Drawing::Detached)
            .after(&after, again.as_ref(), take_back, code)
    }

    fn saved(&mut self, number: u64, entry: Option<SavedSays>) -> Option<Value> {
        let pasting = self.pasting.get_mut(&number)?;
        if pasting.saved.is_some() {
            return None;
        }
        let Some(entry) = entry else {
            self.pasting.remove(&number);
            return None;
        };
        let saved = Saved::new(&entry.id, entry.incarnation.as_deref());
        let change = pasting.tokens.connect(saved.clone());
        let pressed = Action {
            button: pasting.pressed.button.clone(),
            service: pasting.pressed.service,
            tokens: Some(number),
        };
        pasting.saved = Some(saved);
        pasting.read_after = self.reading;
        Some(self.send(change, Some(pressed)))
    }

    fn left(&mut self, number: u64) -> Option<Value> {
        let pasting = self.pasting.get(&number)?;
        let list = said(&self.chats)?;
        if self.reading <= pasting.read_after
            || self
                .pending
                .values()
                .any(|change| change.pressed.as_ref().and_then(|one| one.tokens) == Some(number))
        {
            return None;
        }
        let change = pasting.tokens.leave(pasting.saved.as_ref()?, list)?;
        self.pasting.remove(&number);
        Some(self.send(change, None))
    }

    fn give_to(&mut self, id: &str, other: &Fonso) -> Option<Value> {
        let page = bot_links::bot(&self.fonso, said(&self.chats)?, id)?;
        let question = page.give_to(other)?;
        let mut projection = self.project(Drawing::Detached);
        projection.service = Some(page.service);
        Some(projection.question(&question))
    }
}

fn said<T>(known: &Known<T>) -> Option<&T> {
    match known.source() {
        Source::Said(list) => Some(list),
        _ => None,
    }
}

fn outcome(change: &Change, answer: Answer, list: Option<&List>, at: i64) -> Option<After> {
    Some(match answer {
        Answer::Body { text } => change.answered(text.as_bytes(), at),
        Answer::Refused { text } => change.refused_body(text.as_bytes()),
        Answer::Lost {} => change.lost(list?),
    })
}

page_handle!(
    RulesBotLinks,
    rules_bot_links_new,
    rules_bot_links_handle,
    rules_bot_links_free
);

mod independent;
pub use independent::RulesBotRemoval;

#[cfg(test)]
mod tests;
