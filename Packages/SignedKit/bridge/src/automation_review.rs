//! C interface to the shared automation review. Keep one handle per paired computer so a choice
//! can be checked even after the page closes.

use ::automation_review as flow;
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

struct Live {
    rules: flow::Review,
    languages: Vec<String>,
    numbers: Numbers,
    calls: Calls<()>,
    keys: Vec<(u64, flow::Key)>,
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        let mut live = Self {
            rules: flow::Review::default(),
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
    RulesAutomationReview,
    rules_automation_review_new,
    rules_automation_review_handle,
    rules_automation_review_ask,
    rules_automation_review_free,
    Live::ask
);
