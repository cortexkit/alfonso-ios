use computer_devices::{
    Clock, Identity, MutationReply, Operations, PublicKey, Session, SessionId, SignReply,
};
use serde::Deserialize;

use crate::{bytes::Bytes, rules_handle::BadRequest};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct IdentityInput {
    computer: String,
    phone: String,
}

impl TryFrom<IdentityInput> for Identity {
    type Error = &'static str;

    fn try_from(input: IdentityInput) -> Result<Self, Self::Error> {
        Self::new(&input.computer, &input.phone).ok_or("identity")
    }
}

#[derive(Deserialize)]
#[serde(try_from = "IdentityInput")]
pub(super) struct Configured(pub Identity);

impl TryFrom<IdentityInput> for Configured {
    type Error = &'static str;

    fn try_from(input: IdentityInput) -> Result<Self, Self::Error> {
        Identity::try_from(input).map(Self)
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Start {
    pub identity: Configured,
    pub computer: String,
    pub languages: Vec<String>,
    pub known: std::collections::HashMap<String, String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ClockInput {
    epoch: u64,
    steady_ms: u64,
}

impl From<ClockInput> for Clock {
    fn from(ClockInput { epoch, steady_ms }: ClockInput) -> Self {
        Self { epoch, steady_ms }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Offers {
    read: bool,
    watch: bool,
    rename: bool,
    unpair: bool,
    introduce: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Facts {
    id: u64,
    authenticated: Configured,
    production_phone: bool,
    operations: Offers,
    approval_key: Option<Bytes>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Connection {
    Offline {},
    Live { facts: Facts },
}

impl Connection {
    pub fn session(self) -> Result<Option<Session>, BadRequest> {
        let Self::Live { facts } = self else {
            return Ok(None);
        };
        let Facts {
            id,
            authenticated,
            production_phone,
            operations,
            approval_key,
        } = facts;
        let Offers {
            read,
            watch,
            rename,
            unpair,
            introduce,
        } = operations;
        let approval_key = approval_key
            .map(|bytes| PublicKey::new(&bytes.0).ok_or(BadRequest("approval_key")))
            .transpose()?;
        Ok(Some(Session {
            id: SessionId(u128::from(id)),
            authenticated: authenticated.0,
            production_phone,
            operations: Operations {
                read,
                watch,
                rename,
                unpair,
                introduce,
            },
            approval_key,
        }))
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Event {
    SetSession {
        connection: Connection,
    },
    Refresh {},
    PageReply {
        ticket: u64,
        body: Bytes,
        clock: ClockInput,
    },
    ReadEnded {
        ticket: u64,
    },
    WatchNotice {
        ticket: u64,
        body: Bytes,
        clock: ClockInput,
    },
    WatchEnded {
        ticket: u64,
    },
    Press {
        key: u64,
        name: Option<String>,
    },
    Confirm {
        ticket: u64,
        yes: bool,
        clock: ClockInput,
    },
    Signed {
        ticket: u64,
        reply: Signed,
        clock: ClockInput,
    },
    Dispatch {
        ticket: u64,
        clock: ClockInput,
    },
    MutationReply {
        ticket: u64,
        reply: MutationEnd,
    },
    MutationNotSent {
        ticket: u64,
    },
    CancelAction {
        ticket: u64,
    },
    Close {},
    Reopen {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Question {
    MaySign { ticket: u64, clock: ClockInput },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Signed {
    Signature { bytes: Bytes },
    Cancelled {},
    Failed {},
}

impl From<Signed> for SignReply {
    fn from(reply: Signed) -> Self {
        match reply {
            Signed::Signature { bytes } => Self::Signature(bytes.0),
            Signed::Cancelled {} => Self::Cancelled,
            Signed::Failed {} => Self::Failed,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum MutationEnd {
    Reply { body: Bytes },
    ErrorCode { code: String },
    NotSent {},
    Unknown {},
}

impl MutationEnd {
    pub fn reply(&self) -> MutationReply<'_> {
        match self {
            Self::Reply { body } => MutationReply::Reply(raw(body)),
            Self::ErrorCode { code } => MutationReply::ErrorCode(code),
            Self::NotSent {} => MutationReply::NotSent,
            Self::Unknown {} => MutationReply::Unknown,
        }
    }
}

/// A non-UTF-8 transport body is an unreadable answer, not a malformed bridge request.
pub(super) fn raw(body: &Bytes) -> &str {
    std::str::from_utf8(&body.0).unwrap_or_default()
}
