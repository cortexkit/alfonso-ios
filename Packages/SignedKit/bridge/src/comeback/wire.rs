use phone_restore as phone;
use serde::Deserialize;

use crate::{
    bytes::Bytes,
    rules_handle::{Detail, ReadEnd, restore::Words},
};

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Source {
    Read,
    Watch,
}

impl From<Source> for phone::Source {
    fn from(value: Source) -> Self {
        match value {
            Source::Read => Self::Read,
            Source::Watch => Self::Watch,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Event {
    Connection {
        source: Option<Source>,
        read_withdrawn: bool,
        can_tick: bool,
        new_session: bool,
    },
    Frame {
        number: u64,
        body: Bytes,
    },
    Answered {
        number: u64,
        end: ReadEnd,
        now: i64,
    },
    WatchEnded {
        number: u64,
        now: i64,
    },
    Tick {
        key: u64,
        done: bool,
    },
    Tapped {
        number: u64,
        end: End,
    },
    Wake {
        now: i64,
    },
    Reread {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum End {
    Answer {},
    Refused {
        #[serde(rename = "code")]
        _code: String,
        #[serde(default)]
        detail: Detail,
    },
    NotSent {},
    MayHaveRun {},
    Stale {},
}

impl From<End> for phone::End {
    fn from(end: End) -> Self {
        match end {
            End::Answer {} => Self::Done,
            End::Refused { _code: _, detail } => Self::Refused(detail.0),
            End::NotSent {} => Self::NotSent,
            End::MayHaveRun {} => Self::MayHaveRun,
            End::Stale {} => Self::Stale,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Question {
    Page {
        #[serde(rename = "now")]
        _now: i64,
        words: Words,
    },
    MayDispatch {
        number: u64,
    },
}
