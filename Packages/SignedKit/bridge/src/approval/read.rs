//! Strict request decoding. Refusals contain only names from this schema, never an unknown key or a value from the input.

use std::{collections::BTreeMap, fmt};

use phone_approval::*;
use phone_signed::{OwnFonso, OwnName, Pairing, PublicKey, Session, ThisComputer, VaultFirst};
use serde::{
    Deserialize, Deserializer,
    de::{self, MapAccess, Visitor},
};
use serde_json::value::RawValue;
use service_answers::{Json, VaultCode};

use super::{AppSays, Ids, Refusal, Result};
use crate::bytes::Bytes;

struct Members<'a>(BTreeMap<String, &'a RawValue>);

impl<'de> Deserialize<'de> for Members<'de> {
    fn deserialize<D: Deserializer<'de>>(decoder: D) -> std::result::Result<Self, D::Error> {
        struct Object;
        impl<'de> Visitor<'de> for Object {
            type Value = Members<'de>;

            fn expecting(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
                out.write_str("an object with unique members")
            }

            fn visit_map<M: MapAccess<'de>>(
                self,
                mut map: M,
            ) -> std::result::Result<Self::Value, M::Error> {
                let mut members = BTreeMap::new();
                while let Some((name, value)) = map.next_entry()? {
                    if members.insert(name, value).is_some() {
                        return Err(de::Error::custom("duplicate member"));
                    }
                }
                Ok(Members(members))
            }
        }
        decoder.deserialize_map(Object)
    }
}

struct Object<'a> {
    members: BTreeMap<String, &'a RawValue>,
    part: &'static str,
}

impl<'a> Object<'a> {
    fn read(value: &'a RawValue, part: &'static str) -> Result<Self> {
        let Members(members) = plain(value, part)?;
        Ok(Self { members, part })
    }

    fn take<T: FromWire>(&mut self, field: &'static str) -> Result<T> {
        let value = self
            .members
            .remove(field)
            .ok_or(Refusal::BadRequest(field))?;
        T::read(value, field)
    }

    fn end(self) -> Result<()> {
        // An unknown name may itself be private. Name its enclosing member instead.
        if self.members.is_empty() {
            Ok(())
        } else {
            Err(Refusal::BadRequest(self.part))
        }
    }

    fn variant(self) -> Result<(String, &'a RawValue)> {
        if self.members.len() != 1 {
            return Err(Refusal::BadRequest(self.part));
        }
        self.members
            .into_iter()
            .next()
            .ok_or(Refusal::BadRequest(self.part))
    }
}

macro_rules! fields {
    ($raw:expr, $part:expr; $($field:ident),* $(,)?) => {
        #[allow(unused_mut)]
        let mut object = Object::read($raw, $part)?;
        $(let $field = object.take(stringify!($field))?;)*
        object.end()?;
    };
}

trait FromWire: Sized {
    fn read(value: &RawValue, part: &'static str) -> Result<Self>;
}

fn plain<'a, T: Deserialize<'a>>(value: &'a RawValue, part: &'static str) -> Result<T> {
    serde_json::from_str(value.get()).map_err(|_| Refusal::BadRequest(part))
}

fn read_member<'de, D: Deserializer<'de>, T: FromWire>(
    deserializer: D,
    part: &'static str,
) -> std::result::Result<T, D::Error> {
    let raw = Box::<RawValue>::deserialize(deserializer)?;
    T::read(&raw, part).map_err(|_| de::Error::custom(part))
}

pub(crate) fn read_place<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<phone_signed::Place, D::Error> {
    read_member(deserializer, "place")
}

pub(crate) fn read_signing_here<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<SigningHere, D::Error> {
    read_member(deserializer, "signing")
}

pub(crate) fn read_sign_end<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<SignEnd, D::Error> {
    read_member(deserializer, "end")
}

macro_rules! plain_types {
    ($($kind:ty),+) => {$(
        impl FromWire for $kind {
            fn read(value: &RawValue, part: &'static str) -> Result<Self> { plain(value, part) }
        }
    )+};
}
plain_types!(u64, i64, usize, bool, String, Bytes, VaultCode, AppSays);

impl<T: FromWire> FromWire for Option<T> {
    fn read(value: &RawValue, part: &'static str) -> Result<Self> {
        if value.get() == "null" {
            Ok(None)
        } else {
            T::read(value, part).map(Some)
        }
    }
}

impl<T: FromWire> FromWire for Vec<T> {
    fn read(value: &RawValue, part: &'static str) -> Result<Self> {
        let items: Vec<&RawValue> = plain(value, part)?;
        items
            .into_iter()
            .map(|value| T::read(value, part))
            .collect()
    }
}

impl FromWire for Json {
    fn read(value: &RawValue, part: &'static str) -> Result<Self> {
        let Bytes(bytes) = Bytes::read(value, part)?;
        let card: Box<RawValue> =
            serde_json::from_slice(&bytes).map_err(|_| Refusal::BadRequest(part))?;
        // The caller supplies the JSON value's exact bytes, not a document with leading or trailing padding.
        if card.get().as_bytes() != bytes {
            return Err(Refusal::BadRequest(part));
        }
        Ok(card.into())
    }
}

impl FromWire for PublicKey {
    fn read(value: &RawValue, part: &'static str) -> Result<Self> {
        let Bytes(bytes) = Bytes::read(value, part)?;
        Self::new(&bytes).ok_or(Refusal::BadRequest(part))
    }
}

impl FromWire for Pairing {
    fn read(value: &RawValue, part: &'static str) -> Result<Self> {
        Self::new(&String::read(value, part)?).ok_or(Refusal::BadRequest(part))
    }
}

impl FromWire for TransferAttempt {
    fn read(value: &RawValue, part: &'static str) -> Result<Self> {
        let mut object = Object::read(value, part)?;
        let mut text = |field| object.take::<String>(field);
        let (computer, id) = (text("computer")?, text("id")?);
        let (statement, envelope) = (text("statement_sha256")?, text("envelope_sha256")?);
        let pairing = text("pairing")?;
        object.end()?;
        Self::new(computer, id, statement, envelope, &pairing)
            .map_err(|_| Refusal::BadRequest(part))
    }
}

impl FromWire for Session {
    fn read(value: &RawValue, part: &'static str) -> Result<Self> {
        let mut object = Object::read(value, part)?;
        let computer: String = object.take("computer")?;
        let pairing = object.take("pairing")?;
        let pairing_id: String = object.take("pairing_id")?;
        object.end()?;
        Self::new(&computer, pairing, &pairing_id).ok_or(Refusal::BadRequest(part))
    }
}

macro_rules! structs {
    ($($kind:ty { $($field:ident),+ $(,)? })+) => {$(
        impl FromWire for $kind {
            fn read(value: &RawValue, part: &'static str) -> Result<Self> {
                fields!(value, part; $($field),+);
                Ok(Self { $($field),+ })
            }
        }
    )+};
}

structs! {
    Now { steady, real }
    Opening { computer, id, card, names, own_device }
    Names { computer, vaults, computers }
    VaultName { id, name }
    phone_signed::Place { this_computer, this_vault, own_names, own_fonsos }
    OwnName { machine_id, name }
    OwnFonso { agent_id, name }
    Came { computer, card, age }
    Age { asked, clock_ahead }
    Listed { computer, cards, age }
    Sealed { enc, ciphertext }
    SignsFor { computer, vault, card_checks_too, names_the_pairing }
    VaultFirst { vault }
    Signing { about, here, clock, second }
    Signer { key, pairing, session }
    VaultNews { computer, id, round, stage }
    LeftOut { request, code }
}

macro_rules! words {
    ($($kind:ty { $($word:literal => $variant:ident),+ $(,)? })+) => {$(
        impl FromWire for $kind {
            fn read(value: &RawValue, part: &'static str) -> Result<Self> {
                match String::read(value, part)?.as_str() {
                    $($word => Ok(Self::$variant),)+
                    _ => Err(Refusal::BadRequest(part)),
                }
            }
        }
    )+};
}

words! {
    AppProof { "proven" => Proven, "not_proven" => NotProven, "not_known" => NotKnown }
    NoCheck { "no_screen_lock" => NoScreenLock, "key_gone" => KeyGone, "other" => Other }
    Introduced { "taken" => Taken, "not_taken" => NotTaken }
    Handed { "kept" => Kept, "not_sent" => NotSent, "not_known" => NotKnown }
}

macro_rules! variants {
    ($($kind:ty { $($word:literal ($($field:ident),*) => $result:expr,)+ })+) => {$(
        impl FromWire for $kind {
            fn read(value: &RawValue, part: &'static str) -> Result<Self> {
                let (name, value) = Object::read(value, part)?.variant()?;
                match name.as_str() {
                    $($word => {
                        fields!(value, $word; $($field),*);
                        Ok($result)
                    },)+
                    _ => Err(Refusal::BadRequest(part)),
                }
            }
        }
    )+};
}

variants! {
    ThisComputer {
        "not_known" () => Self::NotKnown,
        "known" (id) => Self::Known(id),
    }
    Reading {
        "answered" (body, age) => Self::Answered(unbytes(body), age),
        "refused" (code, age) => Self::Refused(code, age),
        "failed" () => Self::Failed,
    }
    TextEnd {
        "answered" (body) => Self::Answered(unbytes(body)),
        "refused" (code) => Self::Refused(code),
        "failed" () => Self::Failed,
    }
    Checked {
        "verified" () => Self::Verified,
        "cancelled" () => Self::Cancelled,
        "not_possible" (why) => Self::NotPossible(why),
    }
    Answered {
        "answered" (body, age) => Self::Answered(unbytes(body), age),
        "refused" (code, message) => Self::Refused { code, message },
        "not_sent" () => Self::NotSent,
        "not_known" (card) => Self::NotKnown(card),
    }
    SigningHere {
        "ready" (signer) => Self::Ready(Box::new(signer)),
        "not" (why) => Self::Not(why),
    }
    NotHere {
        "preparing" () => Self::Preparing,
        "no_screen_lock" () => Self::NoScreenLock,
        "not_accepted" () => Self::NotAccepted,
        "not_accepted_at_the_vault" () => Self::NotAcceptedAtTheVault,
        "vault_takes_no_phones" () => Self::VaultTakesNoPhones,
        "vault_refuses_this_phone" () => Self::VaultRefusesThisPhone,
        "vault_wants_a_word" (phone) => Self::VaultWantsAWord { phone },
        "vault_is_elsewhere" () => Self::VaultIsElsewhere,
        "vault_is_away" () => Self::VaultIsAway,
    }
    SecondKey {
        "not" () => Self::Not,
        "new" (key) => Self::New(key),
        "known" (key) => Self::Known(key),
    }
    SignEnd {
        "signature" (bytes) => Self::Signature(unbytes(bytes)),
        "cancelled" () => Self::Cancelled,
        "not_possible" (why) => Self::NotPossible(why),
        "key_gone" () => Self::KeyGone,
    }
    VaultStage {
        "asking" () => Self::Asking,
        "unsure" () => Self::Unsure,
        "telling" () => Self::Telling,
        "allowed" (left_out, heard) => Self::Allowed { left_out, heard },
        "not_allowed" (granted, refused) => Self::NotAllowed { granted, refused },
        "refused" (code) => Self::Refused(code),
        "may_be_allowed" () => Self::MayBeAllowed,
        "needs_another_yes" () => Self::NeedsAnotherYes,
        "too_late" () => Self::TooLate,
    }
}

fn unbytes(Bytes(bytes): Bytes) -> Vec<u8> {
    bytes
}

fn document<'a>(bytes: &'a [u8], part: &'static str) -> Result<&'a RawValue> {
    serde_json::from_slice(bytes).map_err(|_| Refusal::BadRequest(part))
}

pub(super) fn glance(facts: &[u8]) -> Result<(Names, AppSays)> {
    fields!(document(facts, "facts")?, "facts"; names, app);
    Ok((names, app))
}

pub(super) fn start(bytes: &[u8]) -> Result<(Now, Vec<TransferAttempt>)> {
    fields!(document(bytes, "start")?, "start"; now, transfers);
    Ok((now, transfers))
}

pub(super) fn answer_query(bytes: &[u8]) -> Result<(u64, Millis)> {
    fields!(document(bytes, "request")?, "request"; answer, steady);
    Ok((answer, steady))
}

pub(super) fn request(bytes: &[u8], ids: &Ids, page: Option<&Page>) -> Result<(Now, Event)> {
    let mut object = Object::read(document(bytes, "request")?, "request")?;
    let now = object.take("now")?;
    let event = object
        .members
        .remove("event")
        .ok_or(Refusal::BadRequest("event"))?;
    object.end()?;
    Ok((now, event_from(event, ids, page)?))
}

fn event_from(raw: &RawValue, ids: &Ids, page: Option<&Page>) -> Result<Event> {
    let (name, value) = Object::read(raw, "event")?.variant()?;
    let bad = Refusal::BadRequest;
    // The last page owns the tap, editor and row numbers until a changed page or a close replaces it.
    let page_version = |number: u64| {
        page.map(|page| page.version)
            .filter(|version| version.0 == number)
            .ok_or(bad("version"))
    };
    let field_version = |number: u64| {
        page.and_then(|page| {
            page.what
                .as_ref()?
                .field
                .as_ref()
                .map(|field| field.version)
        })
        .filter(|version| version.0 == number)
        .ok_or(bad("version"))
    };
    let tap = |part| {
        fields!(value, part; version, choices, option);
        // A tick can change right before the tap. Which answers still count then is for the rules to say: a no may, a yes doesn't.
        Ok(Tap {
            version: page_version(version)?,
            choices: ChoicesVersion(choices),
            option,
        })
    };
    Ok(match name.as_str() {
        "open" => Event::Open(Opening::read(value, "open")?),
        "standing" => {
            #[derive(serde::Deserialize)]
            #[serde(deny_unknown_fields)]
            struct Standing {
                computer: String,
                standing: crate::approval_standing::Standing,
            }
            let update: Standing = plain(value, "standing")?;
            Event::Standing {
                computer: update.computer,
                standing: update.standing.into(),
            }
        }
        "close" => {
            fields!(value, "close";);
            Event::Close
        }
        "tap" => Event::Tap(tap("tap")?),
        "folded" => {
            fields!(value, "folded";);
            Event::Folded
        }
        "field_changed" => {
            fields!(value, "field_changed"; version, bytes);
            Event::FieldChanged {
                version: field_version(version)?,
                bytes,
            }
        }
        "send" => Event::Send(tap("send")?),
        "sealed" => {
            fields!(value, "sealed"; version, sealed);
            Event::Sealed {
                version: field_version(version)?,
                sealed,
            }
        }
        "pick" => {
            fields!(value, "pick"; version, section, thing, on);
            Event::Pick {
                version: page_version(version)?,
                section,
                thing,
                on,
            }
        }
        "allow" => {
            fields!(value, "allow"; version, length, things);
            Event::Allow(Allow {
                version: page_version(version)?,
                length,
                things,
            })
        }
        "switch" => {
            fields!(value, "switch"; version, thing, on);
            Event::Switch {
                version: page_version(version)?,
                thing,
                on,
            }
        }
        "length" => {
            fields!(value, "length"; version, length);
            Event::Length {
                version: page_version(version)?,
                length,
            }
        }
        "choose_folder" => {
            fields!(value, "choose_folder"; version, option);
            Event::ChooseFolder {
                version: page_version(version)?,
                option,
            }
        }
        "worktrees" => {
            fields!(value, "worktrees"; version, on);
            Event::Worktrees {
                version: page_version(version)?,
                on,
            }
        }
        "listed" => Event::Listed(Listed::read(value, "listed")?),
        "came" => Event::Came(Came::read(value, "came")?),
        "read" => {
            fields!(value, "read"; number, end);
            Event::Read(ids.read(number).ok_or(bad("number"))?, end)
        }
        "look_again" => {
            fields!(value, "look_again";);
            Event::LookAgain
        }
        "text_came" => {
            fields!(value, "text_came"; number, end);
            Event::TextCame(ids.text_open(number).ok_or(bad("number"))?, end)
        }
        "text_was_read" => {
            fields!(value, "text_was_read"; number);
            let number: u64 = number;
            let shown = page.and_then(|page| match page.text.as_ref()?.is {
                TextIs::Here { text, was_read: _ } if text.0 == number => Some(text),
                _ => None,
            });
            Event::TextWasRead(shown.ok_or(bad("number"))?)
        }
        "rows_were_read" => {
            fields!(value, "rows_were_read"; number);
            let number: u64 = number;
            let rows = page.and_then(|page| {
                page.options
                    .iter()
                    .filter_map(|option| option.signs.as_ref()?.rows)
                    .find(|rows| rows.id.0 == number)
            });
            Event::RowsWereRead(rows.ok_or(bad("number"))?.id)
        }
        "in_front" => {
            fields!(value, "in_front"; is_in_front);
            Event::InFront(is_in_front)
        }
        "connection_ended" => {
            fields!(value, "connection_ended";);
            Event::ConnectionEnded
        }
        "names" => Event::Names(Names::read(value, "names")?),
        "app_proof" => {
            fields!(value, "app_proof"; computer, proof);
            Event::AppProof { computer, proof }
        }
        "signing" => Event::Signing(Signing::read(value, "signing")?),
        "signed" => {
            fields!(value, "signed"; id, end, at);
            Event::Signed(ids.signed(id).ok_or(bad("id"))?, end, at)
        }
        "introduced" => {
            fields!(value, "introduced"; id, end);
            Event::Introduced(ids.introduced(id).ok_or(bad("id"))?, end)
        }
        "handed" => {
            fields!(value, "handed"; number, end);
            Event::Handed(ids.handed(number).ok_or(bad("number"))?, end)
        }
        "vault" => Event::Vault(VaultNews::read(value, "vault")?),
        "checked" => {
            fields!(value, "checked"; number, end, at);
            Event::Checked(ids.check(number).ok_or(bad("number"))?, end, at)
        }
        "answered" => {
            fields!(value, "answered"; number, end);
            Event::Answered(ids.answer(number).ok_or(bad("number"))?, end)
        }
        "tick" => {
            fields!(value, "tick";);
            Event::Tick
        }
        _ => return Err(bad("event")),
    })
}
