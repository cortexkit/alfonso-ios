//! C interface to the shared rules for one open restore page. Requests have a single snake-case arm;
//! service bytes are carried as base64, and finished parameters are carried as text.

use phone_restore as phone;
use serde_json::Value;

use crate::{
    Reply,
    rules_handle::{
        BadRequest, Numbers, page_handle,
        restore::{Calls, Start},
    },
};

mod projection;
mod turn;
mod wire;

#[cfg(test)]
mod tests;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    Read,
    Watch,
    Tick,
}

struct Live {
    rules: phone::Restore,
    languages: Vec<String>,
    numbers: Numbers,
    calls: Calls<Kind>,
    keys: Vec<(u64, phone::TaskKey)>,
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        let mut live = Self {
            rules: phone::Restore::default(),
            languages: start.languages,
            numbers: Numbers::default(),
            calls: Calls::new(),
            keys: Vec::new(),
        };
        let turn = live.turn(Vec::new(), None);
        (live, turn)
    }
}

page_handle!(
    RulesReturn,
    rules_return_new,
    rules_return_handle,
    rules_return_ask,
    rules_return_free,
    Live::ask
);
