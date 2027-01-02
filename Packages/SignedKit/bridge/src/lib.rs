//! The C interface of [`phone_signed`] for the iPhone's app.
//!
//! Nothing is decided here. A card is read once and stays behind a handle, so what the person reads, the bytes that are
//! signed and the answer come from the same reading.
//!
//! # Forms
//!
//! Every reply is `{"ok": …}` or `{"refused": {reason: {…}}}`. Members and words are the names of the Rust fields and
//! variants. A variant that can carry something is an object with one member, for example `{"fonso": {"name": …}}` or
//! `{"computer": {}}`, and an enum of mere words is a string. Bytes are standard base64, with padding.
//!
//! | Call | Takes | `ok` |
//! |---|---|---|
//! | `signed_kit_read` | the card as it was served, and [`PlaceSays`] | the card, see the module `say` |
//! | `signed_kit_prepare` | [`Yes`] | `{"bytes": base64, "is_for_the_vault": bool}` |
//! | `signed_kit_answer` | [`Signed`] | `{"to_the_card": {"answer": text}}` or `{"to_the_vault": {"calls": {…}}}` |
//! | `signed_kit_decline` | nothing | the answer as text |
//! | `signed_kit_timing` | [`At`] | `{"state": …, "by": …}` |
//! | `signed_kit_switched` | [`On`] | `{"choices", "on", "nothing_on", "ends_at_ms"}`, each as in the card |
//! | `signed_kit_is_same` | another card | a bool |
//! | `signed_kit_choice_grants` | an ordinary card as it was served, and [`PlaceSays`] | `[{"behind": option, "grant": {…} or null, "only_no": why or null}]` |
//! | `signed_kit_section_grants` | the reply of `consent.picked_grants`, the card, and [`Ticked`] | the same list, with a section's key in `behind` |
//! | `signed_kit_sign_choice` | [`Choose`], and what stands behind the options and behind the ticks | as `signed_kit_prepare` |
//! | `signed_kit_choice_timing` | [`ChooseAt`] and the same two | as `signed_kit_timing` |
//! | `signed_kit_is_same_grants` | the permissions of another reading | a bool |
//! | `signed_kit_records` | the reply of `permissions.prepare`, and what was asked for | `{"confirms": {"grants": […]}}` or `{"lifts": {…}}`, see the module `records` |
//! | `signed_kit_sign_records` | the time and the key | `{"bytes": base64, "digests": […]}` |
//! | `signed_kit_records_timing` | the time | `{"state": …, "by": …}` |
//! | `signed_kit_is_same_records` | another reading of prepared records | a bool |
//! | `signed_kit_publish` | [`Signed`] without `client_features` | `{"params": text, "ids": […], "containers": […], "deliver_until_ms"}` |
//! | `signed_kit_review` | the review of an installation as it was served | what its ticks can allow, see the module `review` |
//! | `signed_kit_review_permissions` | [`Ticked`] without `place` | how many permissions these ticks lead to |
//! | `signed_kit_review_grants` | the reply of `catalog.review_picked_grants`, and [`Ticked`] | the permissions, see the module `review` |
//! | `signed_kit_sign_grants` | the time and the key | as `signed_kit_sign_records` |
//! | `signed_kit_plugin_access` | the replies of `plugin_access.prepare`, and what was asked for | `{"plugins": {…}}`, see the module `records` |
//!
//! `signed_kit_max_picked` takes nothing and gives a number: the most permissions of one signature when the person has put them together.
//!
//! The answer to a choice on an ordinary card comes from `signed_kit_answer`, too, and holds only the signature's members.
//!
//! Calls to a computer come out as finished JSON texts, because a vault wants the very same bytes when they're sent again.

use std::{
    borrow::Cow,
    collections::BTreeMap,
    mem::take,
    panic::{AssertUnwindSafe, catch_unwind},
    ptr, slice,
};

use phone_signed::{
    ApprovalKey, CantSign, ChoiceGrant, Clock, NoAnswer, NotHere, NothingOn, Now, OnlyNo, OwnName,
    Pairing, Place, PublicKey, Reading, Session, SignedCard, SignsAs, ThisComputer, ToSign,
    choice_grants, choice_timing, read, section_grants, sign_choice,
};
use serde::Deserialize;
use serde_json::{Value, json, value::RawValue};

use crate::{bytes::Bytes, fonsos::Fonsos, say::Say};

mod add_exchange;
mod add_page;
mod all_computers;
mod answers;
mod approval;
mod approval_standing;
mod automation_review;
mod automations;
mod bot_links;
mod bytes;
mod catalog;
mod causes;
mod comeback;
mod device_rules;
mod folders;
mod fonsos;
mod history;
mod key_edit;
mod links;
mod mail_page;
mod model_change;
mod new_fonso;
mod news;
mod notices;
mod one_list;
mod permission_words;
mod permissions;
mod presence;
mod records;
mod removal;
mod review;
mod rules_handle;
mod say;
mod sending;
mod sentence;
mod speech;
mod ticks;
mod worker;

pub use add_exchange::RulesAddExchange;
pub use add_page::RulesAddPage;
pub use all_computers::RulesAllComputers;
pub use answers::RulesAnswers;
pub use approval::RulesApproval;
pub use automation_review::RulesAutomationReview;
pub use automations::RulesAutomations;
pub use bot_links::{RulesBotLinks, RulesBotRemoval};
pub use comeback::RulesReturn;
pub use key_edit::RulesKeyEdit;
pub use mail_page::RulesMailPage;
pub use model_change::RulesModelChange;
pub use permissions::RulesPermissions;
pub use presence::RulesPresence;
pub use removal::RulesRemoval;
pub use sending::RulesSending;
pub use worker::RulesWorker;

/// One reading of one card.
pub struct Card {
    card: SignedCard,
    #[cfg(test)]
    _alive: tests::Alive,
}

/// One choice made ready to sign.
pub struct Prepared {
    to_sign: ToSign,
    #[cfg(test)]
    _alive: tests::Alive,
}

/// What stands behind the options of one ordinary card, behind the ticks in its sections, or behind those in the review of an
/// installation, from one reading.
pub struct Grants {
    all: Vec<Behind>,
    #[cfg(test)]
    _alive: tests::Alive,
}

/// The permission behind one option, or one of those behind a section's ticks.
#[derive(PartialEq)]
struct Behind {
    /// The option's id or the section's key.
    of: String,
    /// The permission, or why nobody can sign it.
    grant: Result<ChoiceGrant, OnlyNo>,
}

/// The header promises that several threads may use one handle at the same time.
const _: () = {
    const fn shared<T: Send + Sync>() {}
    shared::<Card>();
    shared::<Prepared>();
    shared::<Grants>();
};

/// JSON that belongs to the caller until it's given back.
#[repr(C)]
pub struct Reply {
    bytes: *mut u8,
    len: usize,
}

/// Where the card was read: [`Place`] as JSON. `this_computer` is a machine id, or `null` if the app doesn't know it.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PlaceSays {
    this_computer: Option<String>,
    /// The vault of that computer, from its pairing. Without it a card that names any vault can only be declined.
    this_vault: Option<String>,
    own_names: Vec<OwnNameSays>,
    fonsos: Fonsos,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct OwnNameSays {
    machine_id: String,
    name: String,
}

/// A yes that isn't signed yet.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Yes {
    /// The id of a choice.
    choice: String,
    /// The requests that are switched on. `null`: the card as it was read, with all of them on that can be allowed.
    on: Option<Vec<String>>,
    now_ms: i64,
    clock: ClockSays,
    /// The fingerprint of the approval key.
    key: String,
    pairing: Option<String>,
    session: Option<SessionSays>,
}

/// A choice, and the moment at which it would be signed.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct At {
    /// As in [`Yes`], as are the next three.
    choice: String,
    on: Option<Vec<String>>,
    now_ms: i64,
    clock: ClockSays,
}

/// The requests that are switched on.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct On {
    on: Vec<String>,
}

/// What is ticked in the sections of an ordinary card.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Ticked {
    /// One entry for each section of the card.
    sections: Vec<TickedIn>,
    place: PlaceSays,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TickedIn {
    key: String,
    /// The ids of the ticked options.
    options: Vec<String>,
}

/// A yes to an ordinary card. It signs what stands behind the option, and all that stands behind the ticks.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Choose {
    /// The option's id, or `null` if nothing stands behind it. An option without a permission is refused here.
    option: Option<String>,
    now_ms: i64,
    clock: ClockSays,
    /// The fingerprint of the key that signs.
    key: String,
}

/// The same yes at a moment. No key is needed to know whether it's in time.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ChooseAt {
    option: Option<String>,
    now_ms: i64,
    clock: ClockSays,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum ClockSays {
    Computer,
    Phone,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SessionSays {
    computer: String,
    pairing: String,
    pairing_id: String,
}

/// The signature over the prepared bytes.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Signed {
    /// In DER form.
    signature: Bytes,
    /// The 65 raw bytes that start with `04`.
    public_key: Bytes,
    /// They only go into the finished text for the card behind a vault.
    client_features: Vec<String>,
}

/// Why there's nothing. Each reason of the crate is one of its own, and the last few are the bridge's.
enum Refused {
    /// The bytes aren't JSON.
    NotJson,
    NotHere(NotHere),
    /// `nothing_on` says why the choice isn't there, if switches are the reason.
    CantSign(CantSign, Option<NothingOn>),
    NoAnswer(NoAnswer),
    /// The card has no no that can be read.
    NoDecline,
    /// What stands behind these ticks, or behind this option, can't be signed.
    OnlyNo(OnlyNo),
    /// This part of the caller's own request can't be right.
    BadRequest(&'static str),
    /// A mistake in the library. It's caught here, because it may not run on into Swift.
    Panicked,
}

impl Say for Refused {
    fn say(&self) -> Value {
        match self {
            Self::NotJson => json!({"not_json": {}}),
            Self::NotHere(why) => json!({"not_here": {"why": why.say()}}),
            Self::CantSign(why, nothing_on) => match why {
                CantSign::NotOffered => json!({"not_offered": {"nothing_on": nothing_on.say()}}),
                CantSign::Time(state) => json!({"time": {"state": state.say()}}),
                CantSign::NoSession => json!({"no_session": {}}),
                CantSign::NoPairing => json!({"no_pairing": {}}),
                CantSign::Form => json!({"form": {}}),
            },
            Self::NoAnswer(why) => match why {
                NoAnswer::OtherKey => json!({"other_key": {}}),
                NoAnswer::OtherWay => json!({"other_way": {}}),
                NoAnswer::Wrong => json!({"wrong_signature": {}}),
            },
            Self::NoDecline => json!({"no_decline": {}}),
            Self::OnlyNo(why) => json!({"only_no": {"why": why.say()}}),
            Self::BadRequest(part) => json!({"bad_request": {"part": part}}),
            Self::Panicked => json!({"panicked": {}}),
        }
    }
}

fn request<'a, T: Deserialize<'a>>(bytes: &'a [u8], part: &'static str) -> Result<T, Refused> {
    serde_json::from_slice(bytes).map_err(|_| Refused::BadRequest(part))
}

impl PlaceSays {
    /// The place, and whether the app judges by itself which Fonsos the person knows. See the module `fonsos`.
    fn read(self) -> (Place, bool) {
        let own_name = |OwnNameSays { machine_id, name }| OwnName { machine_id, name };
        let known = self.fonsos.known();
        let is_judged_by_app = known.is_none();
        let place = Place {
            this_computer: (self.this_computer).map_or(ThisComputer::NotKnown, ThisComputer::Known),
            this_vault: self.this_vault,
            own_names: self.own_names.into_iter().map(own_name).collect(),
            own_fonsos: known.unwrap_or_default(),
        };
        (place, is_judged_by_app)
    }
}

fn served(bytes: &[u8]) -> Result<&RawValue, Refused> {
    serde_json::from_slice(bytes).map_err(|_| Refused::NotJson)
}

fn read_card(card: &[u8], place: &[u8]) -> Result<(Card, Value), Refused> {
    let (place, is_judged_by_app) = request::<PlaceSays>(place, "place")?.read();
    let served = served(card)?;
    match read(served, &place) {
        Reading::NotHere(why) => Err(Refused::NotHere(why)),
        Reading::Here(card) => {
            let mut says = card.say();
            if is_judged_by_app {
                let found = fonsos::on_card(card.facts()).into_iter();
                if let Reading::Here(again) = read(served, &fonsos::named_as_found(&place, found)) {
                    let first = std::mem::replace(&mut says, again.say());
                    fonsos::named_by_the_card(&first, &mut says);
                }
            }
            let card = Card {
                card: *card,
                #[cfg(test)]
                _alive: tests::Alive::new(),
            };
            Ok((card, says))
        }
    }
}

fn prepare(card: &Card, yes: &[u8]) -> Result<(Prepared, Value), Refused> {
    let yes: Yes = request(yes, "request")?;
    let bad = Refused::BadRequest;
    let key = ApprovalKey::new(&yes.key).ok_or(bad("key"))?;
    let read_pairing = |digits: &str, part| Pairing::new(digits).ok_or(bad(part));
    let pairing = (yes.pairing.as_deref())
        .map(|digits| read_pairing(digits, "pairing"))
        .transpose()?;
    let read_session = |says: &SessionSays| {
        let pairing = read_pairing(&says.pairing, "session")?;
        Session::new(&says.computer, pairing, &says.pairing_id).ok_or(bad("session"))
    };
    let session = yes.session.as_ref().map(read_session).transpose()?;
    let by = SignsAs {
        key: &key,
        pairing: pairing.as_ref(),
        session: session.as_ref(),
    };
    let card = switched(card, yes.on.as_deref());
    let to_sign = (card.prepare(&yes.choice, by, now(yes.now_ms, yes.clock)))
        .map_err(|why| Refused::CantSign(why, card.nothing_on()))?;
    Ok(prepared(to_sign))
}

impl Say for Behind {
    fn say(&self) -> Value {
        json!({
            "behind": self.of,
            "grant": self.grant.as_ref().ok().map(Say::say),
            "only_no": self.grant.as_ref().err().map(Say::say),
        })
    }
}

/// `read` reads all of them at a place. It's done twice if the app judges by itself which Fonsos the person knows.
fn grants(
    place: PlaceSays,
    read: impl Fn(&Place) -> Result<Vec<Behind>, Refused>,
) -> Result<(Grants, Value), Refused> {
    let (place, is_judged_by_app) = place.read();
    let all = read(&place)?;
    let mut says = all.say();
    if is_judged_by_app {
        let found = all.iter().filter_map(|behind| behind.grant.as_ref().ok());
        let again = read(&fonsos::named_as_found(
            &place,
            found.flat_map(fonsos::behind),
        ))?;
        let first = std::mem::replace(&mut says, again.say());
        fonsos::named_by_the_card(&first, &mut says);
    }
    let grants = Grants {
        all,
        #[cfg(test)]
        _alive: tests::Alive::new(),
    };
    Ok((grants, says))
}

fn behind_options(card: &[u8], place: &[u8]) -> Result<(Grants, Value), Refused> {
    let place = request(place, "place")?;
    let card = served(card)?;
    grants(place, |place| {
        let all = choice_grants(card, place).into_iter();
        Ok(all.map(|(of, grant)| Behind { of, grant }).collect())
    })
}

/// What is ticked, by the key of the section.
fn selections(sections: Vec<TickedIn>) -> Result<BTreeMap<String, Vec<String>>, Refused> {
    let count = sections.len();
    let selections: BTreeMap<String, Vec<String>> = (sections.into_iter())
        .map(|TickedIn { key, options }| (key, options))
        .collect();
    if selections.len() == count {
        Ok(selections)
    } else {
        Err(Refused::BadRequest("sections"))
    }
}

fn behind_ticks(reply: &[u8], card: &[u8], ticked: &[u8]) -> Result<(Grants, Value), Refused> {
    let Ticked { sections, place } = request(ticked, "request")?;
    let selections = selections(sections)?;
    let (reply, card) = (served(reply)?, served(card)?);
    grants(place, |place| {
        let all = section_grants(reply, card, &selections, place).map_err(Refused::OnlyNo)?;
        let behind = |its: phone_signed::SectionGrant| Behind {
            of: its.section,
            grant: Ok(its.grant),
        };
        Ok(all.into_iter().map(behind).collect())
    })
}

/// All that one yes signs: what stands behind its option first, then what stands behind the ticks, in their order.
fn chosen<'a>(
    option: Option<&str>,
    options: Option<&'a Grants>,
    ticks: Option<&'a Grants>,
) -> Result<Vec<&'a ChoiceGrant>, Refused> {
    let own = match option {
        Some(option) => {
            let mut all = options.iter().flat_map(|options| &options.all);
            let its = all.find(|behind| behind.of == option);
            Some(its.ok_or(Refused::BadRequest("option"))?)
        }
        None => None,
    };
    (own.into_iter())
        .chain(ticks.iter().flat_map(|ticks| &ticks.all))
        .map(|behind| behind.grant.as_ref().map_err(|why| Refused::OnlyNo(*why)))
        .collect()
}

fn prepare_choice(
    request_bytes: &[u8],
    options: Option<&Grants>,
    ticks: Option<&Grants>,
) -> Result<(Prepared, Value), Refused> {
    let choose: Choose = request(request_bytes, "request")?;
    let key = ApprovalKey::new(&choose.key).ok_or(Refused::BadRequest("key"))?;
    let all = chosen(choose.option.as_deref(), options, ticks)?;
    let by = SignsAs {
        key: &key,
        pairing: None,
        session: None,
    };
    let to_sign = sign_choice(&all, by, now(choose.now_ms, choose.clock))
        .map_err(|why| Refused::CantSign(why, None))?;
    Ok(prepared(to_sign))
}

fn time_of_choice(
    request_bytes: &[u8],
    options: Option<&Grants>,
    ticks: Option<&Grants>,
) -> Result<Value, Refused> {
    let choose: ChooseAt = request(request_bytes, "request")?;
    let all = chosen(choose.option.as_deref(), options, ticks)?;
    Ok(choice_timing(&all, now(choose.now_ms, choose.clock)).say())
}

fn prepared(to_sign: ToSign) -> (Prepared, Value) {
    let says = json!({
        "bytes": Bytes(to_sign.bytes().to_vec()).say(),
        "is_for_the_vault": to_sign.is_for_the_vault(),
    });
    let prepared = Prepared {
        to_sign,
        #[cfg(test)]
        _alive: tests::Alive::new(),
    };
    (prepared, says)
}

fn answer(prepared: &Prepared, signed: &[u8]) -> Result<Value, Refused> {
    let signed: Signed = request(signed, "request")?;
    let key = PublicKey::new(&signed.public_key.0).ok_or(Refused::BadRequest("public_key"))?;
    let signature = &signed.signature.0;
    let to_sign = &prepared.to_sign;
    if to_sign.is_for_the_vault() {
        let features: Vec<&str> = signed.client_features.iter().map(String::as_str).collect();
        let both = to_sign.for_the_vault(signature, &key, &features);
        let both = both.map_err(Refused::NoAnswer)?;
        Ok(json!({"to_the_vault": {"calls": both.say()}}))
    } else {
        let answer = to_sign.answer(signature, &key).map_err(Refused::NoAnswer)?;
        let answer = Value::Object(answer).to_string();
        Ok(json!({"to_the_card": {"answer": answer}}))
    }
}

fn decline(card: &Card) -> Result<Value, Refused> {
    let answer = card.card.decline().ok_or(Refused::NoDecline)?;
    Ok(Value::Object(answer).to_string().into())
}

fn now(ms: i64, clock: ClockSays) -> Now {
    let by = match clock {
        ClockSays::Computer => Clock::Computer,
        ClockSays::Phone => Clock::Phone,
    };
    Now { ms, by }
}

/// The card with these requests on, or as it was read.
fn switched<'a>(card: &'a Card, on: Option<&[String]>) -> Cow<'a, SignedCard> {
    on.map_or(Cow::Borrowed(&card.card), |on| {
        Cow::Owned(card.card.switched(on))
    })
}

fn timing(card: &Card, at: &[u8]) -> Result<Value, Refused> {
    let at: At = request(at, "request")?;
    let card = switched(card, at.on.as_deref());
    let timing = (card.timing(&at.choice, now(at.now_ms, at.clock)))
        .ok_or_else(|| Refused::CantSign(CantSign::NotOffered, card.nothing_on()))?;
    Ok(timing.say())
}

fn choices(card: &Card, on: &[u8]) -> Result<Value, Refused> {
    let On { on } = request(on, "request")?;
    Ok(say::switches(&card.card.switched(&on)))
}

/// Runs one call. A panic ends here, whatever caused it, and the caller gets a reply all the same.
fn guarded<T>(run: impl FnOnce() -> Result<(T, Value), Refused>) -> (Option<T>, Reply) {
    // The handles never change, so a call that stops halfway leaves nothing half done in them.
    let result = catch_unwind(AssertUnwindSafe(|| {
        run().map(|(made, says)| (made, json!({"ok": says}).to_string()))
    }));
    match result.unwrap_or(Err(Refused::Panicked)) {
        Ok((made, says)) => (Some(made), Reply::new(says)),
        Err(why) => (None, Reply::new(json!({"refused": why.say()}).to_string())),
    }
}

impl Reply {
    fn new(text: String) -> Self {
        let bytes = text.into_bytes().into_boxed_slice();
        #[cfg(test)]
        tests::alive(1);
        Self {
            len: bytes.len(),
            bytes: Box::into_raw(bytes).cast(),
        }
    }
}

/// The caller's bytes. NULL is the same as none at all, which no request is.
///
/// # Safety
/// `bytes` is NULL or points to `len` readable bytes that nobody changes while the result is used.
unsafe fn input<'a>(bytes: *const u8, len: usize) -> &'a [u8] {
    if bytes.is_null() || isize::try_from(len).is_err() {
        return &[];
    }
    // SAFETY: the caller promises it, and the length fits.
    unsafe { slice::from_raw_parts(bytes, len) }
}

/// The most permissions that one signature can be over when the person has put them together: by ticks, and by "Confirm…".
#[unsafe(no_mangle)]
pub extern "C" fn signed_kit_max_picked() -> usize {
    phone_signed::MAX_THINGS
}

/// Reads a card and says what's on it.
///
/// # Safety
/// `card` and `place` are NULL or point to as many readable bytes as named, for the length of the call. `reply` points to
/// a [`Reply`] that may be overwritten. The result is freed with [`signed_kit_free_card`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_read(
    card: *const u8,
    card_len: usize,
    place: *const u8,
    place_len: usize,
    reply: *mut Reply,
) -> *mut Card {
    // SAFETY: the caller promises both.
    let (card, place) = unsafe { (input(card, card_len), input(place, place_len)) };
    let (card, says) = guarded(|| read_card(card, place));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    card.map_or(ptr::null_mut(), |card| Box::into_raw(Box::new(card)))
}

/// Makes the bytes to sign for one choice.
///
/// # Safety
/// `card` is NULL or comes from [`signed_kit_read`] and isn't freed before this call is over. The rest is as there. The
/// result is freed with [`signed_kit_free_prepared`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_prepare(
    card: *const Card,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) -> *mut Prepared {
    // SAFETY: the caller promises both.
    let (card, request) = unsafe { (card.as_ref(), input(request, request_len)) };
    let card = card.ok_or(Refused::BadRequest("card"));
    let (prepared, says) = guarded(|| prepare(card?, request));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    prepared.map_or(ptr::null_mut(), |prepared| {
        Box::into_raw(Box::new(prepared))
    })
}

/// Makes the answer from the signature.
///
/// # Safety
/// `prepared` is NULL or comes from [`signed_kit_prepare`] or [`signed_kit_sign_choice`] and isn't freed before this call is over. The rest is as in
/// [`signed_kit_read`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_answer(
    prepared: *const Prepared,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises both.
    let (prepared, request) = unsafe { (prepared.as_ref(), input(request, request_len)) };
    let prepared = prepared.ok_or(Refused::BadRequest("prepared"));
    let (_, says) = guarded(|| Ok(((), answer(prepared?, request)?)));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Makes the no, which carries no signature.
///
/// # Safety
/// As in [`signed_kit_prepare`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_decline(card: *const Card, reply: *mut Reply) {
    // SAFETY: the caller promises it.
    let card = unsafe { card.as_ref() }.ok_or(Refused::BadRequest("card"));
    let (_, says) = guarded(|| Ok(((), decline(card?)?)));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Says whether a choice can be signed at a moment.
///
/// # Safety
/// As in [`signed_kit_prepare`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_timing(
    card: *const Card,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises both.
    let (card, request) = unsafe { (card.as_ref(), input(request, request_len)) };
    let card = card.ok_or(Refused::BadRequest("card"));
    let (_, says) = guarded(|| Ok(((), timing(card?, request)?)));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Says what can be chosen with only some requests switched on.
///
/// # Safety
/// As in [`signed_kit_prepare`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_switched(
    card: *const Card,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises both.
    let (card, request) = unsafe { (card.as_ref(), input(request, request_len)) };
    let card = card.ok_or(Refused::BadRequest("card"));
    let (_, says) = guarded(|| Ok(((), choices(card?, request)?)));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Says whether another reading says and signs the same.
///
/// # Safety
/// As in [`signed_kit_prepare`], for both cards. They may be the same one.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_is_same(
    card: *const Card,
    other: *const Card,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises it of both.
    let cards = unsafe { card.as_ref().zip(other.as_ref()) };
    let cards = cards.ok_or(Refused::BadRequest("card"));
    let (_, says) =
        guarded(|| cards.map(|(one, other)| ((), one.card.is_same(&other.card).into())));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Reads the permissions behind the options of an ordinary card.
///
/// # Safety
/// As in [`signed_kit_read`]. The result is freed with [`signed_kit_free_grants`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_choice_grants(
    card: *const u8,
    card_len: usize,
    place: *const u8,
    place_len: usize,
    reply: *mut Reply,
) -> *mut Grants {
    // SAFETY: the caller promises both.
    let (card, place) = unsafe { (input(card, card_len), input(place, place_len)) };
    let (grants, says) = guarded(|| behind_options(card, place));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    grants.map_or(ptr::null_mut(), |grants| Box::into_raw(Box::new(grants)))
}

/// Reads the permissions behind the ticks of an ordinary card from the computer's reply for exactly these ticks.
///
/// # Safety
/// As in [`signed_kit_choice_grants`], for all three inputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_section_grants(
    picked: *const u8,
    picked_len: usize,
    card: *const u8,
    card_len: usize,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) -> *mut Grants {
    // SAFETY: the caller promises all three.
    let (picked, card, request) = unsafe {
        (
            input(picked, picked_len),
            input(card, card_len),
            input(request, request_len),
        )
    };
    let (grants, says) = guarded(|| behind_ticks(picked, card, request));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    grants.map_or(ptr::null_mut(), |grants| Box::into_raw(Box::new(grants)))
}

/// Makes the bytes to sign for a yes on an ordinary card.
///
/// # Safety
/// `options` and `ticks` are each NULL, if there are none, or come from one of the two calls above and aren't freed before
/// this call is over. The rest is as in [`signed_kit_prepare`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_sign_choice(
    options: *const Grants,
    ticks: *const Grants,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) -> *mut Prepared {
    // SAFETY: the caller promises all three.
    let (options, ticks, request) = unsafe {
        (
            options.as_ref(),
            ticks.as_ref(),
            input(request, request_len),
        )
    };
    let (prepared, says) = guarded(|| prepare_choice(request, options, ticks));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    prepared.map_or(ptr::null_mut(), |prepared| {
        Box::into_raw(Box::new(prepared))
    })
}

/// Says whether a yes on an ordinary card can be signed at a moment.
///
/// # Safety
/// As in [`signed_kit_sign_choice`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_choice_timing(
    options: *const Grants,
    ticks: *const Grants,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises all three.
    let (options, ticks, request) = unsafe {
        (
            options.as_ref(),
            ticks.as_ref(),
            input(request, request_len),
        )
    };
    let (_, says) = guarded(|| Ok(((), time_of_choice(request, options, ticks)?)));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Says whether two readings show the same permissions at the same places and give the same bytes to sign.
///
/// # Safety
/// As in [`signed_kit_is_same`], for what the calls above return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_is_same_grants(
    grants: *const Grants,
    other: *const Grants,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises it of both.
    let both = unsafe { grants.as_ref().zip(other.as_ref()) };
    let both = both.ok_or(Refused::BadRequest("grants"));
    let (_, says) = guarded(|| both.map(|(one, other)| ((), (one.all == other.all).into())));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Frees the permissions of one reading. NULL does nothing.
///
/// # Safety
/// `grants` is NULL or comes from [`signed_kit_choice_grants`], [`signed_kit_section_grants`] or
/// [`signed_kit_review_grants`](review::signed_kit_review_grants), wasn't freed yet, and nobody uses it any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_free_grants(grants: *mut Grants) {
    // SAFETY: the caller promises what `free` needs.
    unsafe { free(grants) };
}

/// Frees a card. NULL does nothing.
///
/// # Safety
/// `card` is NULL or comes from [`signed_kit_read`], wasn't freed yet, and nobody uses it any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_free_card(card: *mut Card) {
    // SAFETY: the caller promises what `free` needs.
    unsafe { free(card) };
}

/// Frees a prepared choice. NULL does nothing.
///
/// # Safety
/// `prepared` is NULL or comes from [`signed_kit_prepare`] or [`signed_kit_sign_choice`], wasn't freed yet, and nobody uses it any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_free_prepared(prepared: *mut Prepared) {
    // SAFETY: the caller promises what `free` needs.
    unsafe { free(prepared) };
}

/// # Safety
/// `made` is NULL or a box that was given away, and nobody else has it.
unsafe fn free<T>(made: *mut T) {
    if !made.is_null() {
        // SAFETY: the caller promises that it's a box and the only one.
        let made = unsafe { Box::from_raw(made) };
        // Nothing in there panics when it's dropped. If that changes, the app goes on.
        let _ = catch_unwind(AssertUnwindSafe(move || drop(made)));
    }
}

/// Frees a reply and leaves an empty one in its place. NULL and an empty one do nothing.
///
/// # Safety
/// `reply` is NULL or points to a [`Reply`] that one of the calls above has written, and nobody else uses it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_free_reply(reply: *mut Reply) {
    // SAFETY: the caller promises that it's NULL or one of ours.
    let Some(reply) = (unsafe { reply.as_mut() }) else {
        return;
    };
    let len = take(&mut reply.len);
    let bytes = std::mem::replace(&mut reply.bytes, ptr::null_mut());
    if !bytes.is_null() {
        // SAFETY: `Reply::new` has made both from one box, and this pointer was still there, so it's freed only once.
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(bytes, len)) });
        #[cfg(test)]
        tests::alive(-1);
    }
}

#[cfg(test)]
mod tests;
