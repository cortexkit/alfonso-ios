use phone_history as phone;
use serde::Deserialize;

use crate::rules_handle::{CallEnd, ReadEnd, call_ends};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Start {
    pub languages: Vec<String>,
    pub device: Device,
    pub check: Check,
}

impl Start {
    pub fn language(&self) -> sentences::Language {
        sentences::Language::choose(&self.languages)
    }
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Device {
    Iphone,
    Ipad,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Check {
    FaceId,
    TouchId,
    ScreenLock,
    /// The button wears the sign of the check, so its words don't name it.
    Sign,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Event {
    Computers { computers: Vec<Computer>, now: i64 },
    Fonsos { fonsos: Vec<Fonso> },
    OwnDevice { id: Option<String> },
    Language { languages: Vec<String> },
    Open { about: Option<String>, now: i64 },
    Close {},
    CameBack { now: i64 },
    Refresh { now: i64 },
    More { now: i64 },
    IsThere { computer: String, now: i64 },
    Heard { id: u64, end: ReadEnd, now: i64 },
    ChooseBy { by: Whose, now: i64 },
    ChooseFonso { fonso: Option<String>, now: i64 },
    ShowAll { now: i64 },
    OpenAnswer { row: String },
    CloseAnswer {},
    PressDelete { computer: String },
    Confirm { id: u64 },
    Dismiss {},
    Checked { id: u64, end: Checked, now: i64 },
    Ended { id: u64, end: CallEnd, now: i64 },
    PutAway { computer: String },
    Tick { now: i64 },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Ask {
    Page {
        #[serde(rename = "now")]
        _now: i64,
    },
    Answer {
        #[serde(rename = "now")]
        _now: i64,
    },
    Question {
        #[serde(rename = "now")]
        _now: i64,
    },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Computer {
    key: String,
    name: String,
    machine: Option<String>,
    keeps_history: Option<bool>,
}

impl From<Computer> for phone::Computer {
    fn from(value: Computer) -> Self {
        let Computer {
            key,
            name,
            machine,
            keeps_history,
        } = value;
        Self {
            key: key.into(),
            name: name.into(),
            machine: machine.map(Into::into),
            keeps_history,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Fonso {
    id: String,
    name: String,
    on: Option<String>,
}

impl From<Fonso> for phone::Fonso {
    fn from(value: Fonso) -> Self {
        let Fonso { id, name, on } = value;
        Self {
            id: id.into(),
            name: name.into(),
            on: on.map(Into::into),
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Whose {
    You,
    YourFonsos,
    Everybody,
}

impl From<Whose> for phone::Whose {
    fn from(value: Whose) -> Self {
        match value {
            Whose::You => Self::You,
            Whose::YourFonsos => Self::YourFonsos,
            Whose::Everybody => Self::Everybody,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Checked {
    Verified {},
    Cancelled {},
    NotPossible { why: NoCheck },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum NoCheck {
    NoScreenLock,
    NoFinger,
    NoSensor,
    KeyGone,
    Other,
}

impl From<Checked> for phone::Checked {
    fn from(value: Checked) -> Self {
        match value {
            Checked::Verified {} => Self::Verified,
            Checked::Cancelled {} => Self::Cancelled,
            Checked::NotPossible { why } => Self::NotPossible(match why {
                NoCheck::NoScreenLock => phone::NoCheck::NoScreenLock,
                NoCheck::NoFinger => phone::NoCheck::NoFinger,
                NoCheck::NoSensor => phone::NoCheck::NoSensor,
                NoCheck::KeyGone => phone::NoCheck::KeyGone,
                NoCheck::Other => phone::NoCheck::Other,
            }),
        }
    }
}

// How a reading ends is one type in `phone-history` and `phone-permissions`, and `permissions/wire.rs` has its conversion.
call_ends!(phone);
