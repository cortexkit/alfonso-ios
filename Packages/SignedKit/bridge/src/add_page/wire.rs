//! Everything that the app says. The names are those of the crate, and a word of a service or a computer crosses as it came.

use add_computer_page::{
    Approved, ButtonKey, Checked, Computer, Event, Exchanged, Found, Link, Member, Network, Place,
    Prepared, Receipt, Refusal, Sent, Standing, TakenBack, TooOld,
};
use serde::Deserialize;

use crate::rules_handle::BadRequest;

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Happened {
    Woke {},
    Online {},
    Scanned {
        text: String,
    },
    Typed {
        text: String,
    },
    CameraForbidden {},
    CameraAllowed {},
    Pressed {
        button: u64,
    },
    Closed {},
    Found {
        number: u64,
        found: FoundSays,
    },
    Exchanged {
        number: u64,
        exchanged: ExchangedSays,
    },
    Network {
        number: u64,
        network: NetworkSays,
    },
    Paired {
        computers: Vec<ComputerSays>,
    },
    Prepared {
        number: u64,
        came: Came,
    },
    Checked {
        number: u64,
        checked: CheckedSays,
    },
    Stored {
        number: u64,
        stored: bool,
    },
    Sent {
        number: u64,
        came: Came,
    },
    Receipt {
        number: u64,
        receipt: ReceiptSays,
    },
    Approved {
        number: u64,
        approved: ApprovedSays,
    },
    HandedOut {
        number: u64,
        came: Came,
    },
    TakenBack {
        number: u64,
        taken: TakenSays,
    },
    Declined {
        number: u64,
        came: Came,
    },
    Standing {
        number: u64,
        standing: StandingSays,
    },
    Links {
        request: String,
        links: Vec<LinkSays>,
    },
    Continued {
        request: String,
    },
    RemovedElsewhere {
        request: String,
    },
}

/// The service's own word, and when it lets the phone try again.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct No {
    error: String,
    until: Option<i64>,
}

impl From<No> for Refusal {
    fn from(no: No) -> Self {
        Self::named(&no.error, no.until)
    }
}

/// What came of a call that carries nothing back.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Came {
    Through {},
    Refused(No),
    NoAnswer {},
}

impl From<Came> for Sent {
    fn from(came: Came) -> Self {
        match came {
            Came::Through {} => Self::Arrived,
            Came::Refused(no) => Self::Refused(no.into()),
            Came::NoAnswer {} => Self::NoAnswer,
        }
    }
}

impl From<Came> for Prepared {
    fn from(came: Came) -> Self {
        match came {
            Came::Through {} => Self::Ready,
            Came::Refused(no) => Self::Refused(no.into()),
            Came::NoAnswer {} => Self::NoAnswer,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Side {
    Here,
    There,
}

impl From<Side> for TooOld {
    fn from(side: Side) -> Self {
        match side {
            Side::Here => Self::Here,
            Side::There => Self::There,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum FoundSays {
    Taken { request: String, ends_in: u64 },
    TooOld { side: Side },
    TooManyWrong { until: Option<i64> },
    Refused(No),
    NoAnswer {},
}

impl From<FoundSays> for Found {
    fn from(found: FoundSays) -> Self {
        match found {
            FoundSays::Taken { request, ends_in } => Self::Taken {
                request,
                ends_in_ms: ends_in,
            },
            FoundSays::TooOld { side } => Self::TooOld(side.into()),
            FoundSays::TooManyWrong { until } => Self::TooManyWrong { until },
            FoundSays::Refused(no) => Self::Refused(no.into()),
            FoundSays::NoAnswer {} => Self::NoAnswer,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum MemberSays {
    New,
    Here,
    Elsewhere,
}

impl From<MemberSays> for Member {
    fn from(member: MemberSays) -> Self {
        match member {
            MemberSays::New => Self::New,
            MemberSays::Here => Self::Here,
            MemberSays::Elsewhere => Self::Elsewhere,
        }
    }
}

/// The service's words. `country` is the name of the country already, not its code.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct NetworkSays {
    kind: Option<String>,
    city: Option<String>,
    country: Option<String>,
}

impl From<NetworkSays> for Network {
    fn from(network: NetworkSays) -> Self {
        let place = Place {
            city: network.city.map(Into::into),
            country: network.country.map(Into::into),
        };
        Self::read(network.kind.as_deref(), place)
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum ExchangedSays {
    Met {
        name: String,
        member: MemberSays,
        network: Option<NetworkSays>,
    },
    NoMatch {},
    TooOld {
        side: Side,
    },
    TooManyWrong {
        until: Option<i64>,
    },
    Refused(No),
    NoAnswer {},
}

impl From<ExchangedSays> for Exchanged {
    fn from(exchanged: ExchangedSays) -> Self {
        match exchanged {
            ExchangedSays::Met {
                name,
                member,
                network,
            } => Self::Met {
                name: name.into(),
                member: member.into(),
                network: network.map(Into::into),
            },
            ExchangedSays::NoMatch {} => Self::NoMatch,
            ExchangedSays::TooOld { side } => Self::TooOld(side.into()),
            ExchangedSays::TooManyWrong { until } => Self::TooManyWrong { until },
            ExchangedSays::Refused(no) => Self::Refused(no.into()),
            ExchangedSays::NoAnswer {} => Self::NoAnswer,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ComputerSays {
    key: String,
    name: String,
    on_now: bool,
    same_machine: bool,
    takes_yes: bool,
}

impl From<ComputerSays> for Computer {
    fn from(computer: ComputerSays) -> Self {
        let ComputerSays {
            key,
            name,
            on_now,
            same_machine,
            takes_yes,
        } = computer;
        Self {
            key,
            name: name.into(),
            on_now,
            same_machine,
            takes_yes,
            // Only the app on a computer knows that of itself.
            asks_there: false,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum CheckedSays {
    Passed {},
    Cancelled {},
    Refused(No),
    NoAnswer {},
    NoScreenLock {},
}

impl From<CheckedSays> for Checked {
    fn from(checked: CheckedSays) -> Self {
        match checked {
            CheckedSays::Passed {} => Self::Passed,
            CheckedSays::Cancelled {} => Self::Cancelled,
            CheckedSays::Refused(no) => Self::Refused(no.into()),
            CheckedSays::NoAnswer {} => Self::NoAnswer,
            CheckedSays::NoScreenLock {} => Self::NoScreenLock,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum ReceiptSays {
    Stored,
    AccountNotAccepted,
    Storage,
    Expired,
}

impl From<ReceiptSays> for Receipt {
    fn from(receipt: ReceiptSays) -> Self {
        match receipt {
            ReceiptSays::Stored => Self::Stored,
            ReceiptSays::AccountNotAccepted => Self::AccountNotAccepted,
            ReceiptSays::Storage => Self::Storage,
            ReceiptSays::Expired => Self::Expired,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum ApprovedSays {
    Added { works_at: i64, works_in: u64 },
    TakenBack {},
    Expired {},
    Refused(No),
    NotSent {},
    NoAnswer {},
}

impl From<ApprovedSays> for Approved {
    fn from(approved: ApprovedSays) -> Self {
        match approved {
            ApprovedSays::Added { works_at, works_in } => Self::Added {
                works_at,
                works_in_ms: works_in,
            },
            ApprovedSays::TakenBack {} => Self::TakenBack,
            ApprovedSays::Expired {} => Self::Expired,
            ApprovedSays::Refused(no) => Self::Refused(no.into()),
            ApprovedSays::NotSent {} => Self::NotSent,
            ApprovedSays::NoAnswer {} => Self::NoAnswer,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum TakenSays {
    Done {},
    Joined {},
    Stopped {},
    NoScreenLock {},
    Refused(No),
    NoAnswer {},
    NotSent {},
}

impl From<TakenSays> for TakenBack {
    fn from(taken: TakenSays) -> Self {
        match taken {
            TakenSays::Done {} => Self::Done,
            TakenSays::Joined {} => Self::Joined,
            TakenSays::Stopped {} => Self::Stopped,
            TakenSays::NoScreenLock {} => Self::NoScreenLock,
            TakenSays::Refused(no) => Self::Refused(no.into()),
            TakenSays::NoAnswer {} => Self::NoAnswer,
            TakenSays::NotSent {} => Self::NotSent,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum StandingSays {
    /// `state` is missing when the account's list has no row for the request.
    Row {
        state: Option<String>,
    },
    Refused(No),
    NoAnswer {},
}

impl From<StandingSays> for Standing {
    fn from(standing: StandingSays) -> Self {
        match standing {
            StandingSays::Row { state } => Self::read(state.as_deref()),
            StandingSays::Refused(no) => Self::Refused(no.into()),
            StandingSays::NoAnswer {} => Self::NoAnswer,
        }
    }
}

/// How the new computer stands with one of the others. Without a `key` it's this phone.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct LinkSays {
    key: Option<String>,
    stands: StandsSays,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum StandsSays {
    Connected {},
    NeedsUpdate {},
    /// The words of that computer or of the service.
    Told {
        state: String,
        why: Option<String>,
        at: Option<i64>,
    },
}

impl LinkSays {
    /// `None` for a state that this version doesn't know.
    fn read(self) -> Option<(Option<String>, Link)> {
        let link = match self.stands {
            StandsSays::Connected {} => Link::Connected,
            StandsSays::NeedsUpdate {} => Link::NeedsUpdate,
            StandsSays::Told { state, why, at } => Link::read(&state, why.as_deref(), at)?,
        };
        Some((self.key, link))
    }
}

impl Happened {
    /// `None` for a press on a button that nobody knows any more.
    pub(super) fn read(
        self,
        button: impl Fn(u64) -> Option<ButtonKey>,
    ) -> Result<Option<Event>, BadRequest> {
        Ok(Some(match self {
            Self::Woke {} => Event::Woke,
            Self::Online {} => Event::Online,
            Self::Scanned { text } => Event::Scanned(text.into()),
            Self::Typed { text } => Event::Typed(text.into()),
            Self::CameraForbidden {} => Event::CameraForbidden,
            Self::CameraAllowed {} => Event::CameraAllowed,
            Self::Pressed { button: number } => match button(number) {
                Some(key) => Event::Pressed(key),
                None => return Ok(None),
            },
            Self::Closed {} => Event::Closed,
            Self::Found { number, found } => Event::Found(number, found.into()),
            Self::Exchanged { number, exchanged } => Event::Exchanged(number, exchanged.into()),
            Self::Network { number, network } => Event::Network(number, network.into()),
            Self::Paired { computers } => {
                Event::Paired(computers.into_iter().map(Into::into).collect())
            }
            Self::Prepared { number, came } => Event::Prepared(number, came.into()),
            Self::Checked { number, checked } => Event::Checked(number, checked.into()),
            Self::Stored { number, stored } => Event::Stored(number, stored),
            Self::Sent { number, came } => Event::Sent(number, came.into()),
            Self::Receipt { number, receipt } => Event::Receipt(number, receipt.into()),
            Self::Approved { number, approved } => Event::Approved(number, approved.into()),
            Self::HandedOut { number, came } => Event::HandedOut(number, came.into()),
            Self::TakenBack { number, taken } => Event::TakenBack(number, taken.into()),
            Self::Declined { number, came } => Event::Declined(number, came.into()),
            Self::Standing { number, standing } => Event::Standing(number, standing.into()),
            Self::Links { request, links } => Event::Links {
                request,
                links: links.into_iter().filter_map(LinkSays::read).collect(),
            },
            Self::Continued { request } => Event::Continued { request },
            Self::RemovedElsewhere { request } => Event::RemovedElsewhere { request },
        }))
    }
}
