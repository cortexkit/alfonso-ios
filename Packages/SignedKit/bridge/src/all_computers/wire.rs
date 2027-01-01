use std::collections::HashMap;

use all_computers::Reach;
use sentences::Millis;
use serde::Deserialize;

use super::object::Object;

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Request {
    Answer(Object<Answer>),
    Forget(Forget),
    Notes(Object<NoteAnswer>),
    ForgetNotes(Object<Empty>),
    Pages(Object<Pages>),
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Empty {}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Answer {
    pub(super) id: String,
    pub(super) body: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct NoteAnswer {
    pub(super) body: String,
}

#[derive(Deserialize)]
#[serde(untagged, deny_unknown_fields)]
pub(super) enum Forget {
    OneOf(Object<Ids>),
    All(All),
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Ids {
    pub(super) ids: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum All {
    All,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Pages {
    pub(super) languages: Vec<String>,
    pub(super) computers: Vec<Object<Computer>>,
    pub(super) notes_refused: HashMap<String, Vec<String>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Computer {
    pub(super) id: String,
    pub(super) name: String,
    pub(super) main: bool,
    pub(super) reach: Reaches,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Reaches {
    Connected,
    Off(Object<Off>),
    TooOld,
    Refused,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Off {
    pub(super) since_ms: Option<Millis>,
}

impl From<&Reaches> for Reach {
    fn from(reach: &Reaches) -> Self {
        match reach {
            Reaches::Connected => Self::Connected,
            Reaches::Off(Object(Off { since_ms })) => Self::Off {
                since_ms: *since_ms,
            },
            Reaches::TooOld => Self::TooOld,
            Reaches::Refused => Self::Refused,
        }
    }
}
