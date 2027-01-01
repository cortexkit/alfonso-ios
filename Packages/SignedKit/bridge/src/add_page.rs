//! The page on which a person adds a new computer, and the card about one that another device added. `add-computer-page` says what stands
//! there and what the app does next; this gives both the same handle.
//!
//! The handle is made of [`Start`] and takes [`Request`]s. Each says a turn: the orders, the page with its sentences, when to wake the rules
//! again, and whether nothing is left to do. A button crosses as a number, because its key can't be made outside of the crate.

use std::collections::VecDeque;

use add_computer_page::{
    Added, Adding, ButtonKey, CheckBy, Device, Do, Event, Kept, News, On, Page, Steady, System,
    TheirName, afterwards, tries, typed, words,
};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply,
    automations::{Clock, Turn},
    rules_handle::{BadRequest, Numbers, page_handle},
    say::Say,
};

mod projection;
mod wire;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Start {
    what: What,
    languages: Vec<String>,
    tablet: bool,
    camera: bool,
    clock: Now,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum What {
    /// The person wants to add a computer.
    Fresh {},
    /// Goes on with what was stored before a restart.
    Kept { text: String },
    /// The card about a computer that another device added.
    Added {
        request: String,
        name: String,
        by: Option<String>,
        works_at: Option<i64>,
    },
}

/// The clock that shows the time of day.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Now {
    now: i64,
    turns: Vec<Turn>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    /// The clock that nobody can set and that doesn't stop while the phone sleeps, in milliseconds.
    at: Steady,
    clock: Now,
    event: wire::Happened,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Question {
    /// How the text in the field looks, and whether it's a whole code.
    Typed { text: String },
}

enum Machine {
    Adding(Box<Adding>),
    Added(Box<Added>),
}

impl Machine {
    fn handle(&mut self, at: Steady, event: Event) -> Vec<Do> {
        match self {
            Self::Adding(it) => it.handle(at, event),
            Self::Added(it) => it.handle(at, event),
        }
    }

    fn page(&self) -> Page {
        match self {
            Self::Adding(it) => it.page(),
            Self::Added(it) => it.page(),
        }
    }

    fn wakes_at(&self) -> Option<Steady> {
        match self {
            Self::Adding(it) => it.wakes_at(),
            Self::Added(it) => it.wakes_at(),
        }
    }

    fn is_over(&self) -> bool {
        match self {
            Self::Adding(it) => it.is_over(),
            Self::Added(it) => it.is_over(),
        }
    }

    /// A page shows itself. Only a card can be away while something still goes on.
    fn is_shown(&self) -> bool {
        match self {
            Self::Adding(_) => true,
            Self::Added(it) => it.is_shown(),
        }
    }
}

/// The buttons that stood on the last pages. A press can come after its page has changed, and the rules have to hear that it was an old one.
#[derive(Default)]
struct Buttons {
    numbers: Numbers,
    known: VecDeque<(u64, ButtonKey)>,
}

impl Buttons {
    const MOST: usize = 32;

    fn number(&mut self, key: ButtonKey) -> u64 {
        if let Some((number, _)) = self.known.iter().find(|(_, known)| *known == key) {
            return *number;
        }
        let number = self.numbers.next();
        self.known.push_back((number, key));
        if self.known.len() > Self::MOST {
            self.known.pop_front();
        }
        number
    }

    fn key(&self, number: u64) -> Option<ButtonKey> {
        let (_, key) = self.known.iter().find(|(known, _)| *known == number)?;
        Some(*key)
    }
}

struct Live {
    machine: Machine,
    language: Language,
    buttons: Buttons,
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        let Start {
            what,
            languages,
            tablet,
            camera,
            clock,
        } = start;
        let on = On {
            device: if tablet {
                Device::Tablet
            } else {
                Device::Phone
            },
            system: System::Apple,
            check: CheckBy::Icon,
            camera,
        };
        let machine = match what {
            What::Fresh {} => Machine::Adding(Box::new(Adding::new(on))),
            What::Kept { text } => {
                Machine::Adding(Box::new(Adding::kept(on, Kept::from_text(&text))))
            }
            What::Added {
                request,
                name,
                by,
                works_at,
            } => {
                let news = News {
                    request,
                    name: name.into(),
                    by: by.map(TheirName::from),
                    works_at,
                };
                Machine::Added(Box::new(Added::new(on, news)))
            }
        };
        let mut live = Self {
            machine,
            language: Language::choose(&languages),
            buttons: Buttons::default(),
        };
        let turn = live.turn(Vec::new(), &clock);
        (live, turn)
    }

    fn handle(&mut self, request: Request) -> Result<Value, BadRequest> {
        let Request { at, clock, event } = request;
        let orders = match event.read(|number| self.buttons.key(number))? {
            Some(event) => self.machine.handle(at, event),
            // The button of a page that is long gone.
            None => Vec::new(),
        };
        Ok(self.turn(orders, &clock))
    }

    fn turn(&mut self, orders: Vec<Do>, clock: &Now) -> Value {
        let page = self.machine.page();
        let zone = Clock::new(&clock.turns).unwrap_or_default();
        let says = words::page(
            self.language,
            &page,
            &words::Clock {
                now: clock.now,
                zone: &zone,
            },
        );
        let page = projection::page(&page, &says, |key| self.buttons.number(key));
        json!({
            "do": orders.into_iter().map(projection::order).collect::<Vec<_>>(), "page": page,
            "wakes_at": self.machine.wakes_at(), "is_over": self.machine.is_over(),
            "is_shown": self.machine.is_shown(),
        })
    }

    fn ask(&mut self, question: Question) -> Value {
        match question {
            Question::Typed { text } => {
                let field = typed(&text);
                json!({"can_continue": field.can_continue, "in_groups": field.in_groups})
            }
        }
    }
}

page_handle!(
    RulesAddPage,
    rules_add_page_new,
    rules_add_page_handle,
    rules_add_page_ask,
    rules_add_page_free
);

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Info {
    /// When the next code can be tried, from the times of those that didn't lead to a computer.
    WaitUntil { begun: Vec<i64>, now: i64 },
    /// Below a new computer in the list, until somebody has pressed “Continue” on it.
    PressThere { languages: Vec<String> },
    /// The page that leads to this one: how a computer shows its code, and the button.
    Before { languages: Vec<String> },
    /// What to do with a computer that was taken in and that hasn't joined the account yet.
    Afterwards {
        standing: wire::StandingSays,
        taken_in_ms_ago: u64,
    },
}

/// What the app needs without a page.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_add_page_info(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { crate::input(request, len) };
    let (_, says) = crate::rules_handle::start(request, |info: Info| {
        let value = match info {
            Info::WaitUntil { begun, now } => json!({"until": tries::wait_until(&begun, now)}),
            Info::PressThere { languages } => {
                words::press_continue_there(Language::choose(&languages)).say()
            }
            Info::Before { languages } => {
                let before = words::before(Language::choose(&languages));
                let names: Vec<_> = before.names.iter().map(Say::say).collect();
                json!({"text": before.text.say(), "names": names, "button": before.button.say()})
            }
            Info::Afterwards {
                standing,
                taken_in_ms_ago,
            } => json!({"what": afterwards(standing.into(), taken_in_ms_ago).say()}),
        };
        ((), value)
    });
    unsafe { reply.write(says) };
}

#[cfg(test)]
mod tests;
