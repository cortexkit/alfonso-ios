//! Read the whole request before changing the machine or assigning computer ids.

use serde::{
    Deserialize, Deserializer, Serialize,
    de::{DeserializeOwned, Error as _},
};
use serde_json::value::RawValue;
use signed_answers::{
    Answer, Card, ChangeId, Event, Key, Now, Outcome, Records, StorageTrouble, VaultCall, VaultYes,
    YesKey,
};

use super::{
    Ids, Refusal, Result,
    lines::{CardText, RecordsText, VaultText},
};
use crate::bytes::Bytes;

/// A derived struct reader also accepts an array with fields in declaration order. The wire takes objects only.
#[derive(Serialize)]
#[serde(transparent)]
pub(super) struct Object<T>(pub(super) T);

impl<'de, T: DeserializeOwned> Deserialize<'de> for Object<T> {
    fn deserialize<D: Deserializer<'de>>(decoder: D) -> std::result::Result<Self, D::Error> {
        let value = Box::<RawValue>::deserialize(decoder)?;
        if !value.get().starts_with('{') {
            return Err(D::Error::custom("expected object"));
        }
        serde_json::from_str(value.get())
            .map(Self)
            .map_err(D::Error::custom)
    }
}

/// Like the approval bridge, a nullable member is required even if its value is null.
pub(super) fn nullable<'de, D: Deserializer<'de>, T: Deserialize<'de>>(
    decoder: D,
) -> std::result::Result<Option<T>, D::Error> {
    Option::deserialize(decoder)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Start {
    now: Box<RawValue>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    now: Box<RawValue>,
    event: Box<RawValue>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Time {
    steady: i64,
    real: i64,
}

fn now(raw: &RawValue) -> Result<Now> {
    let Object(Time { steady, real }) = read(raw.get().as_bytes(), "now")?;
    Ok(Now { steady, real })
}

fn read<T: DeserializeOwned>(bytes: &[u8], part: &'static str) -> Result<T> {
    // Neither an unknown field name nor an invalid value is safe to put into a refusal.
    serde_json::from_slice(bytes).map_err(|_| Refusal::BadRequest(part))
}

pub(super) fn initial_now(bytes: &[u8]) -> Result<Now> {
    let Object(start) = read::<Object<Start>>(bytes, "request")?;
    now(&start.now)
}

pub(super) fn request(bytes: &[u8], ids: &mut Ids) -> Result<(Now, Event)> {
    let Object(request) = read::<Object<Request>>(bytes, "request")?;
    let now = now(&request.now)?;
    let event: WireEvent = read(request.event.get().as_bytes(), "event")?;
    Ok((now, event.into_event(ids)?))
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum WireEvent {
    YesFound(Object<FoundVaults>),
    CardFound(Object<FoundCard>),
    Yes(Object<Submission>),
    RecordsFound(Object<FoundRecords>),
    Records(Object<Batch>),
    Stored(Object<Storage>),
    NotStored(Object<StorageFailure>),
    Deleted(Object<Storage>),
    NotDeleted(Object<Storage>),
    SessionUp(Object<Computer>),
    SessionDown(Object<Computer>),
    Unpaired(Object<Computer>),
    CardsGone(Object<Computer>),
    Registered(Object<Computer>),
    Ended(Object<Completion>),
    Tick(Object<Empty>),
}

impl WireEvent {
    fn into_event(self, ids: &mut Ids) -> Result<Event> {
        Ok(match self {
            Self::YesFound(Object(it)) => Event::YesFound(
                it.lines
                    .into_iter()
                    .map(|Object(line)| line.open(ids))
                    .collect(),
            ),
            Self::CardFound(Object(FoundCard { line: Object(it) })) => {
                Event::CardFound(it.open(ids)?)
            }
            Self::Yes(Object(Submission {
                key,
                may_have_begun,
                yes: Object(yes),
            })) => Event::Yes {
                key: YesKey(key),
                may_have_begun,
                yes: yes.into_yes(ids),
            },
            Self::RecordsFound(Object(it)) => Event::RecordsFound(
                it.lines
                    .into_iter()
                    .map(|Object(line)| line.open(ids))
                    .collect(),
            ),
            Self::Records(Object(it)) => Event::Records(it.into_records(ids)),
            Self::Stored(Object(it)) => Event::Stored(it.key.into_key(ids)),
            Self::NotStored(Object(it)) => {
                Event::NotStored(it.key.into_key(ids), it.trouble.into())
            }
            Self::Deleted(Object(it)) => Event::Deleted(it.key.into_key(ids)),
            Self::NotDeleted(Object(it)) => Event::NotDeleted(it.key.into_key(ids)),
            Self::SessionUp(Object(it)) => Event::SessionUp(ids.intern(it.computer)),
            Self::SessionDown(Object(it)) => Event::SessionDown(ids.intern(it.computer)),
            Self::Unpaired(Object(it)) => Event::Unpaired(ids.intern(it.computer)),
            Self::CardsGone(Object(it)) => Event::CardsGone(ids.intern(it.computer)),
            Self::Registered(Object(it)) => Event::Registered(ids.intern(it.computer)),
            Self::Ended(Object(it)) => Event::Ended(ChangeId(it.change), it.outcome.into()),
            Self::Tick(Object(Empty {})) => Event::Tick,
        })
    }
}

#[derive(Deserialize, Serialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub(super) struct CardName {
    pub(super) computer: String,
    pub(super) id: String,
    pub(super) round: u64,
}

impl CardName {
    pub(super) fn into_card(self, ids: &mut Ids) -> Card {
        let Self {
            computer,
            id,
            round,
        } = self;
        Card {
            computer: ids.intern(computer),
            id,
            round,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Yes {
    card: Object<CardName>,
    vault: String,
    call: WireCall,
    params: String,
    requests: Vec<String>,
    all_or_nothing: bool,
    answer: String,
    tapped: i64,
    until: i64,
}

impl Yes {
    fn into_yes(self, ids: &mut Ids) -> VaultYes {
        let Self {
            card: Object(card),
            vault,
            call,
            params,
            requests,
            all_or_nothing,
            answer,
            tapped,
            until,
        } = self;
        VaultYes {
            card: card.into_card(ids),
            vault: ids.intern(vault),
            call: call.into(),
            params,
            requests,
            all_or_nothing,
            answer,
            tapped,
            until,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Submission {
    key: u64,
    may_have_begun: bool,
    yes: Object<Yes>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FoundVaults {
    lines: Vec<Object<VaultText>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FoundCard {
    line: Object<CardText>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FoundRecords {
    lines: Vec<Object<RecordsText>>,
}

/// What a computer is to take, signed already. `about` is the page's own note for a later start, and isn't sent.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Batch {
    computer: String,
    ids: Vec<String>,
    params: String,
    about: String,
    until: i64,
}

impl Batch {
    fn into_records(self, ids: &mut Ids) -> Records {
        let Self {
            computer,
            ids: records,
            params,
            about,
            until,
        } = self;
        Records {
            computer: ids.intern(computer),
            ids: records,
            params,
            about,
            until,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum WireCall {
    SecretApprove,
    AccessApprove,
}

impl From<WireCall> for VaultCall {
    fn from(call: WireCall) -> Self {
        match call {
            WireCall::SecretApprove => Self::Secret,
            WireCall::AccessApprove => Self::Access,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Storage {
    key: WireKey,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StorageFailure {
    key: WireKey,
    trouble: Trouble,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum WireKey {
    Yes(Object<SubmissionKey>),
    Vault(Object<CardKey>),
    Card(Object<CardKey>),
    Records(Object<BatchKey>),
}

impl WireKey {
    fn into_key(self, ids: &mut Ids) -> Key {
        match self {
            Self::Yes(Object(it)) => Key::Yes(YesKey(it.key)),
            Self::Vault(Object(CardKey { card: Object(it) })) => Key::Vault(it.into_card(ids)),
            Self::Card(Object(CardKey { card: Object(it) })) => Key::Card(it.into_card(ids)),
            Self::Records(Object(it)) => Key::Records(ids.intern(it.computer), it.key),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SubmissionKey {
    key: u64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CardKey {
    card: Object<CardName>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct BatchKey {
    computer: String,
    key: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Trouble {
    Full,
    Other,
}

impl From<Trouble> for StorageTrouble {
    fn from(trouble: Trouble) -> Self {
        match trouble {
            Trouble::Full => Self::Full,
            Trouble::Other => Self::Other,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Computer {
    computer: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Completion {
    change: u64,
    outcome: WireOutcome,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum WireOutcome {
    Ran(Object<Ran>),
    DidNotRun(Object<DidNotRun>),
    Unknown(Object<Empty>),
    LeftOut(Object<Empty>),
}

impl From<WireOutcome> for Outcome {
    fn from(outcome: WireOutcome) -> Self {
        match outcome {
            WireOutcome::Ran(Object(it)) => Self::Ran(it.answer.into()),
            WireOutcome::DidNotRun(Object(it)) => Self::DidNotRun {
                updating: it.updating,
            },
            WireOutcome::Unknown(Object(Empty {})) => Self::Unknown,
            WireOutcome::LeftOut(Object(Empty {})) => Self::LeftOut,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Ran {
    answer: WireAnswer,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct DidNotRun {
    updating: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum WireAnswer {
    Body(Object<Body>),
    Refused(Object<Refused>),
}

impl From<WireAnswer> for Answer {
    fn from(answer: WireAnswer) -> Self {
        match answer {
            WireAnswer::Body(Object(Body { body: Bytes(bytes) })) => Self::Body(bytes),
            WireAnswer::Refused(Object(Refused {
                code,
                detail,
                message,
            })) => Self::Refused {
                code,
                detail: detail.map(|Bytes(bytes)| bytes),
                message,
            },
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Body {
    body: Bytes,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Refused {
    code: String,
    #[serde(deserialize_with = "nullable")]
    detail: Option<Bytes>,
    #[serde(deserialize_with = "nullable")]
    message: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Empty {}
