//! Numbers stand for the crate's exact keys, not for what happens to be at the same place on the next page.

use mail_page::page::{AddressKey, BoxesKey, ButtonKey};

use crate::rules_handle::Numbers;

#[derive(Clone, PartialEq, Eq)]
pub(super) enum Key {
    Button(ButtonKey),
    Address(AddressKey),
    Boxes(BoxesKey),
}

#[derive(Default)]
pub(super) struct Keys {
    numbers: Numbers,
    current: Vec<(u64, Key)>,
    previous: Vec<(u64, Key)>,
    drawing: Vec<(u64, Key)>,
}

impl Keys {
    pub(super) fn number(&mut self, key: Key) -> u64 {
        let known = self
            .current
            .iter()
            .chain(&self.previous)
            .chain(&self.drawing)
            .find_map(|(number, known)| (*known == key).then_some(*number));
        let number = known.unwrap_or_else(|| self.numbers.next());
        self.drawing.push((number, key));
        number
    }

    pub(super) fn key(&self, number: u64) -> Option<Key> {
        self.current
            .iter()
            .chain(&self.previous)
            .find_map(|(known, key)| (*known == number).then(|| key.clone()))
    }

    pub(super) fn finish_page(&mut self) {
        // Keep whole pages, including when a search has hundreds of rows. An unchanged drawing must not evict the previous keys.
        if self.drawing == self.current {
            self.drawing.clear();
        } else {
            self.previous = std::mem::replace(&mut self.current, std::mem::take(&mut self.drawing));
        }
    }
}
