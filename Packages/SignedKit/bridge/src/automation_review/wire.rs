use ::automation_review as flow;
use serde::Deserialize;

use crate::{
    bytes::Bytes,
    rules_handle::{Detail, restore::Words},
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Event {
    Connected { status: bool, resume: bool },
    Disconnected {},
    Open {},
    Close {},
    Refresh {},
    Check {},
    OpenCanGoOn { key: u64 },
    OpenReminders { key: u64 },
    NextReminders { key: u64 },
    Choose { key: u64, choice: Choice },
    Answer { id: u64, end: End },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Choice {
    SwitchBackOn,
    KeepAllOff,
}

impl From<Choice> for flow::Choice {
    fn from(choice: Choice) -> Self {
        match choice {
            Choice::SwitchBackOn => Self::SwitchBackOn,
            Choice::KeepAllOff => Self::KeepAllOff,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum End {
    Answer {
        body: Bytes,
    },
    Refused {
        code: String,
        #[serde(default)]
        detail: Detail,
    },
    NotSent {
        #[serde(default)]
        detail: Detail,
    },
    MayHaveRun {},
}

impl From<End> for flow::End {
    fn from(end: End) -> Self {
        match end {
            End::Answer { body } => Self::Answer(body.0),
            End::Refused { code, detail } => Self::Refused {
                code,
                causes: detail.0,
            },
            End::NotSent { detail } => Self::NotSent(detail.0),
            End::MayHaveRun {} => Self::MayHaveRun,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Question {
    Card {
        #[serde(rename = "now")]
        _now: i64,
        words: Words,
    },
    Reminders {
        #[serde(rename = "now")]
        _now: i64,
        words: Words,
    },
    Row {
        restore: Bytes,
        words: Words,
    },
    NotListed {
        listed: usize,
        count: usize,
        words: Words,
    },
    MayDispatch {
        number: u64,
    },
}
