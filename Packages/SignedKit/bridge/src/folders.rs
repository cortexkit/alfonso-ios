//! C interface to the shared folder approval rules. Events yield a turn; `page` only reads.
//! Each request has one snake-case arm, even if it takes no fields. Bodies are base64,
//! params are opaque text, and replies have an `ok` or `refused` envelope.

use std::collections::HashMap;

use phone_folders as phone;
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
    rules: phone::Folders,
    languages: Vec<String>,
    computers: Vec<wire::Computer>,
    numbers: Numbers,
    asks: HashMap<u64, phone::AskId>,
    approvals: HashMap<u64, phone::CallId>,
    sheet: Option<(u64, phone::SheetId)>,
}

impl Live {
    fn new(start: wire::Start) -> (Self, Value) {
        let mut live = Self {
            rules: phone::Folders::new(),
            languages: start.languages,
            computers: Vec::new(),
            numbers: Numbers::default(),
            asks: HashMap::new(),
            approvals: HashMap::new(),
            sheet: None,
        };
        let turn = live.turn(Vec::new());
        (live, turn)
    }
}

page_handle!(
    RulesFolders,
    rules_folders_new,
    rules_folders_handle,
    rules_folders_ask,
    rules_folders_free
);
