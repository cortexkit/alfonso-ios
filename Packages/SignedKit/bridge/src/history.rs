//! C interface to the shared answer history. Each event yields a turn; `page`, `answer` and `question` only read.
//! Each request has one snake-case arm, even if it takes no fields. Times are Unix milliseconds,
//! bodies are base64, and finished params are opaque text. Replies have an `ok` or `refused` envelope.

use std::collections::{BTreeMap, HashMap};

use phone_history as phone;
use serde_json::Value;

use crate::{
    Reply,
    rules_handle::{BadRequest, Numbers, page_handle},
};

mod projection;
mod turn;
mod wire;

#[cfg(test)]
mod tests;

struct Live {
    rules: phone::History,
    app: wire::Start,
    numbers: Numbers,
    asks: BTreeMap<u64, (phone::AskId, phone::ComputerKey)>,
    checks: HashMap<u64, phone::CallId>,
    deletes: HashMap<u64, (phone::CallId, phone::ComputerKey)>,
    question: Option<(u64, phone::QuestionId)>,
}

impl Live {
    fn new(app: wire::Start) -> (Self, Value) {
        let mut rules = phone::History::new();
        rules.set_language(app.language());
        let mut live = Self {
            rules,
            app,
            numbers: Numbers::default(),
            asks: BTreeMap::new(),
            checks: HashMap::new(),
            deletes: HashMap::new(),
            question: None,
        };
        let turn = live.turn(None, Vec::new());
        (live, turn)
    }
}

page_handle!(
    RulesHistory,
    rules_history_new,
    rules_history_handle,
    rules_history_ask,
    rules_history_free
);
