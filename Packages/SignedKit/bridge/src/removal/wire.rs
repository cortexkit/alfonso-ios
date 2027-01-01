use std::collections::BTreeMap;

use remove_computer::{
    Came as Outcome, Keyed as Made, Listed as Row, Lock, Offer as Sentence, Refusal, Removal,
    Reply, Signed as Signature,
};
use serde::{Deserialize, Deserializer, de::Error};

use crate::{bytes::Bytes, rules_handle::BadRequest};

pub(super) struct Start {
    pub rules: Removal,
    pub words: Words,
    pub fingerprint: Option<String>,
}

impl<'de> Deserialize<'de> for Start {
    fn deserialize<D: Deserializer<'de>>(decoder: D) -> Result<Self, D::Error> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Input {
            device: String,
            /// Whether the phone has its approval key.
            has_key: bool,
            now: i64,
            words: Words,
            fingerprint: Option<String>,
        }
        let Input {
            device,
            has_key,
            now,
            words,
            fingerprint,
        } = Input::deserialize(decoder)?;
        let begin = if has_key {
            Removal::new
        } else {
            Removal::without_key
        };
        let rules = begin(&device, now).ok_or_else(|| D::Error::custom("invalid device"))?;
        Ok(Self {
            rules,
            words,
            fingerprint,
        })
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Words {
    pub languages: Vec<String>,
    pub name: String,
    pub fonsos: Vec<String>,
    pub loses: bool,
    /// The person has pressed “That wasn’t me: remove it” on the notice about this computer.
    pub not_mine: Option<NotMine>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct NotMine {
    /// The name of the device on which somebody said yes.
    pub by: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Event {
    Press {
        now: i64,
    },
    KeyMade {
        number: u64,
        keyed: Keyed,
        now: i64,
    },
    Signed {
        number: u64,
        signed: Signed,
        now: i64,
    },
    Came {
        number: u64,
        came: Came,
        now: i64,
    },
    CopiesChecked {
        result: Bytes,
    },
    CopiesNamed {
        result: Bytes,
        kept: Option<String>,
    },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Kept {
    pub list: String,
    pub row: Option<usize>,
    pub languages: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Keyed {
    Made {},
    Stopped {},
    Unreached {},
    NoPasscode {},
    NoKey {},
    TooMany {},
    Refused {},
}

impl From<Keyed> for Made {
    fn from(value: Keyed) -> Self {
        match value {
            Keyed::Made {} => Self::Made,
            Keyed::Stopped {} => Self::Stopped,
            Keyed::Unreached {} => Self::Unreached,
            Keyed::NoPasscode {} => Self::NoLock(Lock::Passcode),
            Keyed::NoKey {} => Self::Refused(Refusal::NoKey),
            Keyed::TooMany {} => Self::Refused(Refusal::TooMany),
            Keyed::Refused {} => Self::Refused(Refusal::Other),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Signed {
    Body { body: String },
    Stopped {},
    NoKey {},
    Refused {},
}

impl From<Signed> for Signature {
    fn from(value: Signed) -> Self {
        match value {
            Signed::Body { body } => Self::Body(body),
            Signed::Stopped {} => Self::Stopped,
            Signed::NoKey {} => Self::NoKey,
            Signed::Refused {} => Self::Refused,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Came {
    Reply {
        status: u16,
        body: Bytes,
        headers: BTreeMap<String, String>,
    },
    NotSent {},
    Lost {},
}

impl Came {
    pub(super) fn reply(&self) -> Result<Outcome<'_>, BadRequest> {
        Ok(match self {
            Came::Reply {
                status,
                body,
                headers,
            } => {
                if headers
                    .keys()
                    .any(|key| !remove_computer::HEADERS.contains(&key.as_str()))
                {
                    return Err(BadRequest("headers"));
                }
                let [_, scope, entries, last_approver] = remove_computer::HEADERS;
                let header = |name| headers.get(name).map(String::as_str);
                Outcome::Reply(Reply {
                    status: *status,
                    body: &body.0,
                    scope: header(scope),
                    entries: header(entries),
                    last_approver: header(last_approver),
                })
            }
            Came::NotSent {} => Outcome::NotSent,
            Came::Lost {} => Outcome::Lost,
        })
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Question {
    OthersLeft { list: Vec<Listed> },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Listed {
    id: String,
    platform: String,
    serves: bool,
}

impl<'a> From<&'a Listed> for Row<'a> {
    fn from(value: &'a Listed) -> Self {
        Self {
            id: &value.id,
            platform: &value.platform,
            serves: value.serves,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Info {
    Routes {},
    Offered {
        header: String,
    },
    CopiesAgain {
        result: Bytes,
    },
    Offer {
        offer: Offer,
        languages: Vec<String>,
    },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Offer {
    Text {},
    Button {},
    Unpaired {},
    UnpairedLink {},
}

impl From<Offer> for Sentence {
    fn from(value: Offer) -> Self {
        match value {
            Offer::Text {} => Self::Text,
            Offer::Button {} => Self::Button,
            Offer::Unpaired {} => Self::Unpaired,
            Offer::UnpairedLink {} => Self::UnpairedLink,
        }
    }
}
