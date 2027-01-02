//! A button number belongs to the exact drawing that produced it, even after the services answer again.

use std::collections::HashMap;

use bot_links::{Button, PersonKey, Service};

use crate::rules_handle::Numbers;

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub(super) enum Drawing {
    Page,
    Chat,
    GitHub,
    Setup,
    Detached,
}

pub(super) struct Action {
    pub button: Button,
    pub tokens: Option<u64>,
    pub service: Option<Service>,
}

type Buttons = HashMap<u64, Action>;

#[derive(Default)]
pub(super) struct Keys {
    numbers: Numbers,
    buttons: HashMap<Drawing, [Buttons; 2]>,
    people: HashMap<PersonKey, u64>,
}

impl Keys {
    pub(super) fn begin(&mut self, drawing: Drawing) {
        self.advance(drawing);
        // A question or a retry can outlive a sheet drawing. Only the main page ages it.
        if drawing == Drawing::Page {
            self.advance(Drawing::Detached);
        }
    }

    fn advance(&mut self, drawing: Drawing) {
        let [now, previous] = self.buttons.entry(drawing).or_default();
        *previous = std::mem::take(now);
    }

    pub(super) fn next(&mut self) -> u64 {
        self.numbers.next()
    }

    pub(super) fn button(&mut self, drawing: Drawing, action: Action) -> u64 {
        let number = self.next();
        let [now, _] = self.buttons.entry(drawing).or_default();
        now.insert(number, action);
        number
    }

    pub(super) fn press(&mut self, number: u64) -> Option<Action> {
        // Taking it before using it makes a repeated event harmless, including a question's yes.
        self.buttons
            .values_mut()
            .flatten()
            .find_map(|buttons| buttons.remove(&number))
    }

    pub(super) fn person(&mut self, key: &PersonKey) -> u64 {
        *self
            .people
            .entry(key.clone())
            .or_insert_with(|| self.numbers.next())
    }
}
