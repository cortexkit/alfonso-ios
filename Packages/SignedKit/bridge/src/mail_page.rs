//! One handle for the Mail page of a Fonso. The crate decides what stands there and what the app does next.

use mail_page::{Device, Do, Mail, Now, On, Steady, words};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply,
    automations::{Clock, Turn},
    rules_handle::{self, BadRequest, page_handle},
    say::Say,
};

mod keys;
mod projection;
mod wire;

use keys::Keys;
use wire::{FonsoSays, Happened};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Start {
    fonso: FonsoSays,
    languages: Vec<String>,
    tablet: bool,
    clock: WallClock,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WallClock {
    now: i64,
    turns: Vec<Turn>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    at: Steady,
    clock: WallClock,
    event: Happened,
}

struct Live {
    mail: Mail,
    language: Language,
    clock: WallClock,
    keys: Keys,
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        let mut live = Self {
            mail: Mail::new(
                start.fonso.into(),
                On {
                    device: if start.tablet {
                        Device::IPad
                    } else {
                        Device::IPhone
                    },
                },
            ),
            language: Language::choose(&start.languages),
            clock: start.clock,
            keys: Keys::default(),
        };
        let turn = live.turn(Vec::new());
        (live, turn)
    }

    fn handle(&mut self, request: Request) -> Result<Value, BadRequest> {
        let Request { at, clock, event } = request;
        let orders = if let Some(event) = event.read(&self.keys) {
            let now = Now {
                steady: at,
                wall: clock.now,
            };
            self.clock = clock;
            self.mail.handle(now, event)
        } else {
            // A number that was never shown or is no longer known does not even advance the clock.
            Vec::new()
        };
        Ok(self.turn(orders))
    }

    fn turn(&mut self, orders: Vec<Do>) -> Value {
        let row = self.mail.row();
        let says = words::row(self.language, row);
        let zone = Clock::new(&self.clock.turns).unwrap_or_default();
        let page = self.mail.page().map(|page| {
            let says = words::page(
                self.language,
                &page,
                &words::Clock {
                    now: self.clock.now,
                    zone: &zone,
                },
            );
            projection::page(&page, &says, &mut self.keys, self.language)
        });
        self.keys.finish_page();
        json!({
            "do": orders.into_iter().map(projection::order).collect::<Vec<_>>(),
            "row": {"is_shown": row.is_shown, "label": says.label.say(), "value": says.value.say()},
            "page": page, "asks": self.mail.asks(), "is_changing": self.mail.is_changing(), "wakes_at": self.mail.wakes_at(),
        })
    }
}

page_handle!(
    RulesMailPage,
    rules_mail_page_new,
    rules_mail_page_handle,
    rules_mail_page_free
);

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Help {
    fonso: FonsoSays,
    languages: Vec<String>,
}

/// The paragraphs of “What counts?”, independent of whether Mail is open.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_mail_page_help(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { crate::input(request, len) };
    let (_, says) = rules_handle::start(request, |Help { fonso, languages }: Help| {
        (
            (),
            words::help(Language::choose(&languages), &fonso.into()).say(),
        )
    });
    unsafe { reply.write(says) };
}

#[cfg(test)]
mod tests;
