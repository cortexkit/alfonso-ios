use phone_permissions as phone;
use serde::{Deserialize, de::DeserializeOwned};

use super::Refusal;
use crate::{
    ClockSays,
    bytes::Bytes,
    rules_handle::{CallEnd, ReadEnd, call_ends, read_ends},
};

pub(super) fn read<T: DeserializeOwned>(bytes: &[u8]) -> Result<T, Refusal> {
    serde_json::from_slice(bytes).map_err(|_| Refusal::BadRequest("request"))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct App {
    pub languages: Vec<String>,
    pub device: Device,
    pub check: Check,
}

impl App {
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
    Computers {
        computers: Vec<Computer>,
    },
    Fonsos {
        fonsos: Vec<Fonso>,
    },
    Language {
        languages: Vec<String>,
    },
    Restore {
        computer: String,
        bytes: Bytes,
    },
    Read {
        computers: Vec<String>,
    },
    Heard {
        id: u64,
        end: ReadEnd,
        now: Clocks,
    },
    /// By the steady clock, at the moment that a turn has named.
    Wake {
        steady: i64,
    },
    Press {
        row: String,
    },
    PressConfirm {
        row: String,
        computer: String,
    },
    PressConfirmAll {
        holder: Holder,
        computer: String,
    },
    PressId {
        computer: String,
        module: String,
        id: String,
    },
    Again {},
    Dismiss {},
    Confirm {
        id: u64,
        choice: usize,
    },
    Ended {
        id: u64,
        end: CallEnd,
    },
    Prepared {
        id: u64,
        end: ReadEnd,
    },
    Sign {
        id: u64,
        public_key: Bytes,
        now: Now,
    },
    Signed {
        id: u64,
        end: Signed,
    },
    Published {
        computer: String,
        about: String,
        state: Published,
    },
    PutAway {
        id: u64,
    },
    Close {},
    CloseOverTheRules {},
    CanDismissWentBack {
        computers: Vec<String>,
    },
    DismissWentBack {
        computer: String,
        noticed_at_ms: i64,
    },
    WentBackSeenEnded {
        computer: String,
        noticed_at_ms: i64,
        answered: bool,
    },
}

/// How old a list is goes by the steady clock, so that a changed date makes nothing old. Dates go by the other one.
#[derive(Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Clocks {
    pub steady: i64,
    pub real: i64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Question {
    /// By the steady clock, as the ends of the readings.
    Page {
        steady: i64,
    },
    Holder {
        key: Holder,
        now: i64,
    },
    Search {
        text: String,
        now: i64,
    },
    Asking {
        cannot_sign: Option<Blocked>,
    },
    ToKeep {
        computer: String,
    },
    ServiceRules {
        computer: String,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Blocked {
    Preparing,
    NoScreenLock,
    NoFinger,
    NoSensor,
    NotAccepted,
}

impl From<Blocked> for phone_approval::NotHere {
    fn from(value: Blocked) -> Self {
        match value {
            Blocked::Preparing => Self::Preparing,
            Blocked::NoScreenLock => Self::NoScreenLock,
            Blocked::NoFinger => Self::NoFinger,
            Blocked::NoSensor => Self::NoSensor,
            Blocked::NotAccepted => Self::NotAccepted,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Now {
    pub ms: i64,
    pub clock: ClockSays,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Computer {
    pub key: String,
    name: String,
    machine: Option<String>,
    modules: Vec<Module>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Module {
    id: String,
    name: String,
}

impl From<Computer> for phone::Computer {
    fn from(value: Computer) -> Self {
        Self {
            key: value.key.into(),
            name: value.name.into(),
            machine: value.machine.map(Into::into),
            modules: value
                .modules
                .into_iter()
                .map(|one| phone::Module {
                    id: one.id.into(),
                    name: one.name.into(),
                })
                .collect(),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Fonso {
    pub id: String,
    name: String,
    on: Option<String>,
}

impl From<Fonso> for phone::Fonso {
    fn from(value: Fonso) -> Self {
        Self {
            id: value.id.into(),
            name: value.name.into(),
            on: value.on.map(Into::into),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Holder {
    Fonso { id: String },
    FonsoAndWorkers { id: String },
    AnyFonso,
    Project { id: String },
    Modules,
    Installed { id: String },
    Programs,
    Flows,
    Yours,
    Others,
}

impl From<Holder> for phone::HolderKey {
    fn from(value: Holder) -> Self {
        match value {
            Holder::Fonso { id } => Self::Fonso(id.into()),
            Holder::FonsoAndWorkers { id } => Self::FonsoAndWorkers(id.into()),
            Holder::AnyFonso => Self::AnyFonso,
            Holder::Project { id } => Self::Project(id.into()),
            Holder::Modules => Self::Modules,
            Holder::Installed { id } => Self::Installed(id.into()),
            Holder::Programs => Self::Programs,
            Holder::Flows => Self::Flows,
            Holder::Yours => Self::Yours,
            Holder::Others => Self::Others,
        }
    }
}

read_ends!(phone);
call_ends!(phone);

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Signed {
    Signature { bytes: Bytes },
    NotVerified {},
    NotPossible {},
}

impl<'a> From<&'a Signed> for phone::SignEnd<'a> {
    fn from(value: &'a Signed) -> Self {
        match value {
            Signed::Signature { bytes } => Self::Signature(&bytes.0),
            Signed::NotVerified {} => Self::NotVerified,
            Signed::NotPossible {} => Self::NotPossible,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Published {
    UnderWay {},
    Unsure {},
    Taken {},
    Refused { code: String },
    NotSent {},
    MaybeSent {},
}

impl<'a> From<&'a Published> for phone::Published<'a> {
    fn from(value: &'a Published) -> Self {
        match value {
            Published::UnderWay {} => Self::UnderWay,
            Published::Unsure {} => Self::Unsure,
            Published::Taken {} => Self::Taken,
            Published::Refused { code } => Self::Refused(code),
            Published::NotSent {} => Self::NotSent,
            Published::MaybeSent {} => Self::MaybeSent,
        }
    }
}
