use std::collections::HashMap;

use all_computers::{Reach, StartEnd};
use sentences::Millis;
use serde::Deserialize;

use super::object::Object;

pub(super) type Known = Vec<Object<Computer>>;

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Request {
    Answer(Object<Answer>),
    Forget(Forget),
    Notes(Object<NoteAnswer>),
    ForgetNotes(Object<Empty>),
    Pages(Object<Pages>),
    Window(Object<Window>),
    Consent(Object<Consent>),
    RoundStep(Object<RoundStep>),
    RoundTake(Object<RoundTake>),
    RoundStands(Object<RoundStands>),
    RoundEnd(Object<Empty>),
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
    /// Then the button that begins a round isn't there.
    pub(super) round_goes_on: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Computer {
    pub(super) id: String,
    pub(super) name: String,
    pub(super) main: bool,
    pub(super) reach: Reaches,
    #[serde(default)]
    pub(super) updates_from_here: FromHere,
    #[serde(default)]
    pub(super) counts_there: CountsThere,
    pub(super) clock_ahead_ms: Option<Millis>,
    #[serde(default)]
    pub(super) is_current: bool,
}

#[derive(Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum CountsThere {
    Yes,
    AsksFirst,
    No,
    #[default]
    NotKnown,
}

impl From<CountsThere> for all_computers::CountsThere {
    fn from(value: CountsThere) -> Self {
        match value {
            CountsThere::Yes => Self::Yes,
            CountsThere::AsksFirst => Self::AsksFirst,
            CountsThere::No => Self::No,
            CountsThere::NotKnown => Self::NotKnown,
        }
    }
}

#[derive(Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum FromHere {
    Offered,
    SwitchedOff,
    TooOld,
    #[default]
    NotKnown,
}

impl From<FromHere> for all_computers::FromHere {
    fn from(value: FromHere) -> Self {
        match value {
            FromHere::Offered => Self::Offered,
            FromHere::SwitchedOff => Self::SwitchedOff,
            FromHere::TooOld => Self::TooOld,
            FromHere::NotKnown => Self::NotKnown,
        }
    }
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

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Window {
    pub(super) languages: Vec<String>,
    pub(super) computers: Known,
    pub(super) ticked: Option<Vec<String>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Consent {
    pub(super) device_fingerprint: String,
    pub(super) issued_at_ms: u64,
    pub(super) computers: Vec<Object<ConsentComputer>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ConsentComputer {
    pub(super) id: String,
    pub(super) pairing_id: String,
    pub(super) plan_digest: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct RoundStep {
    pub(super) step: Step,
    /// Then the round stays as it is, and only what it would remember comes back.
    pub(super) is_tried: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Step {
    Confirm(Object<Confirm>),
    AcceptRefused(Object<AcceptRefused>),
    Starts(Object<Of>),
    StartEnded(Object<StartEnded>),
    ReadAnew(Object<Of>),
    GoesOn(Object<Of>),
    StopsAfter(Object<Of>),
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Confirm {
    pub(super) me: String,
    pub(super) issued_at_ms: Millis,
    pub(super) computers: Vec<Object<ConfirmedComputer>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ConfirmedComputer {
    pub(super) id: String,
    pub(super) plan_digest: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct AcceptRefused {
    pub(super) id: String,
    pub(super) code: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Of {
    pub(super) id: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct StartEnded {
    pub(super) id: String,
    pub(super) end: End,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum End {
    Accepted(Object<Empty>),
    Lost(Object<Empty>),
    Refused(Object<Code>),
}

impl<'a> From<&'a End> for StartEnd<'a> {
    fn from(end: &'a End) -> Self {
        match end {
            End::Accepted(_) => Self::Accepted,
            End::Lost(_) => Self::Lost,
            End::Refused(Object(Code { code })) => Self::Refused(code),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Code {
    pub(super) code: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct RoundTake {
    pub(super) memory: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct RoundStands {
    pub(super) languages: Vec<String>,
    pub(super) known: Known,
    pub(super) now_ms: Millis,
}
