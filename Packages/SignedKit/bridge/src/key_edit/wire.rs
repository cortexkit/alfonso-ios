use key_edit::{IdInput, Looked, NoChanges, Part};
use serde::Deserialize;

use crate::bytes::Bytes;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Start {
    pub name: String,
    pub member_id: String,
    pub computer: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Event {
    BeginRead {},
    Access {
        connected: bool,
        changes: Changes,
    },
    Read {
        id: u64,
        reading: Reading,
        rule_ports: bool,
    },
    WebsiteChanged {
        field: usize,
        text: String,
    },
    WebsiteLeft {
        field: usize,
    },
    AddWebsite {},
    RemoveWebsite {
        field: usize,
    },
    CancelWebsites {},
    OpenReplace {},
    CloseReplace {},
    KeyChanged {
        looked: Judgment,
    },
    Press {
        part: Press,
        unix_ms: u64,
        random: [u8; 10],
    },
    Ended {
        attempt: u64,
        answer: Answer,
    },
    Close {},
    PairingEnded {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Reading {
    Row { body: Bytes },
    Gone {},
    Unavailable {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Answer {
    Answered { body: Bytes },
    NotSent {},
    NotPrepared {},
    Lost {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Question {
    Page { languages: Vec<String> },
    MayDispatch { attempt: u64 },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Card {
    pub member_id: String,
    pub computer: Option<String>,
    pub row: Bytes,
    pub changes: Changes,
    pub languages: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Changes {
    Allowed,
    Unsupported,
    ReadOnly,
    Elsewhere,
    MissingSetup,
}

impl From<Changes> for Result<(), NoChanges> {
    fn from(value: Changes) -> Self {
        match value {
            Changes::Allowed => Ok(()),
            Changes::Unsupported => Err(NoChanges::Unsupported),
            Changes::ReadOnly => Err(NoChanges::ReadOnly),
            Changes::Elsewhere => Err(NoChanges::Elsewhere),
            Changes::MissingSetup => Err(NoChanges::MissingSetup),
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Judgment {
    Empty,
    Fine,
    NeverInAHeader,
    TooShort,
    Placeholder,
    CantBeSent,
    TooLong,
}

impl From<Judgment> for Looked {
    fn from(value: Judgment) -> Self {
        match value {
            Judgment::Empty => Self::Empty,
            Judgment::Fine => Self::Fine,
            Judgment::NeverInAHeader => Self::NeverInAHeader,
            Judgment::TooShort => Self::TooShort,
            Judgment::Placeholder => Self::Placeholder,
            Judgment::CantBeSent => Self::CantBeSent,
            Judgment::TooLong => Self::TooLong,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Press {
    Websites,
    Key,
}

impl Press {
    pub(super) fn with(self, unix_ms: u64, random: [u8; 10]) -> key_edit::Event<'static> {
        let part = match self {
            Self::Websites => Part::Websites,
            Self::Key => Part::Key,
        };
        key_edit::Event::Press(part, IdInput { unix_ms, random })
    }
}
