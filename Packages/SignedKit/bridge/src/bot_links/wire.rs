//! Values from the app. A service's body is passed to the crate's reader, not interpreted here.

use bot_links::{Computer, Device, Fonso, Service, Source};
use serde::Deserialize;

use crate::automations::Turn;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Start {
    pub fonso: FonsoSays,
    pub languages: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct FonsoSays {
    id: String,
    name: String,
    computer: ComputerSays,
}

impl From<FonsoSays> for Fonso {
    fn from(value: FonsoSays) -> Self {
        Self {
            id: value.id,
            name: value.name.into(),
            computer: value.computer.into(),
            device: Device::Phone,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ComputerSays {
    id: String,
    name: String,
}

impl From<ComputerSays> for Computer {
    fn from(value: ComputerSays) -> Self {
        Self {
            id: value.id,
            name: value.name.into(),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct WallClock {
    pub now: i64,
    pub turns: Vec<Turn>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Heard {
    NotOffered {},
    Reading {},
    NoAnswer {},
    Body { text: String },
}

#[derive(Default)]
pub(super) enum Known<T> {
    #[default]
    NotOffered,
    Reading,
    Read(Option<T>),
}

impl<T> Known<T> {
    pub(super) fn read(heard: Heard, read: impl FnOnce(&[u8]) -> Option<T>) -> Self {
        match heard {
            Heard::NotOffered {} => Self::NotOffered,
            Heard::Reading {} => Self::Reading,
            Heard::NoAnswer {} => Self::Read(None),
            Heard::Body { text } => Self::Read(read(text.as_bytes())),
        }
    }

    pub(super) fn source(&self) -> Source<'_, T> {
        match self {
            Self::NotOffered => Source::NotOffered,
            Self::Reading => Source::Reading,
            Self::Read(body) => Source::from_read(body.as_ref()),
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum ChatService {
    Slack,
    Discord,
    Telegram,
}

impl From<ChatService> for Service {
    fn from(value: ChatService) -> Self {
        match value {
            ChatService::Slack => Self::Slack,
            ChatService::Discord => Self::Discord,
            ChatService::Telegram => Self::Telegram,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Draw {
    Page {},
    Chat { id: String },
    Github {},
    Setup { service: ChatService },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Answer {
    Body { text: String },
    Refused { text: String },
    Lost {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct SavedSays {
    pub id: String,
    pub incarnation: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Event {
    Said {
        github: Heard,
        chats: Heard,
    },
    Draw {
        what: Draw,
        clock: WallClock,
    },
    Press {
        number: u64,
        labels: Vec<String>,
    },
    Answered {
        number: u64,
        answer: Answer,
        at: i64,
    },
    Saved {
        number: u64,
        entry: Option<SavedSays>,
    },
    Left {
        number: u64,
    },
    GiveTo {
        id: String,
        other: FonsoSays,
    },
}
