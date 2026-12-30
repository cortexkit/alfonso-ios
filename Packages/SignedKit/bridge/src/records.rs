//! Permissions that are confirmed and refusals that are lifted, from the list of a computer's permissions, and those of plugins that
//! are turned on for a Fonso.
//!
//! No card is behind them. The app hands over the computer's reply to `permissions.prepare` and what its own list says of
//! the rows that the person has pressed on. What comes back is read from the bytes that get signed.
//!
//! `signed_kit_records` says `{"confirms": {"grants": [grant, …]}}`, each as behind a choice, or
//! `{"lifts": {"lines": [line, …], "rows": [row, …], "computers": [computer, …] or null, "refusals": [id, …]}}`.
//! A row has the signed holder and subject of the line at its place, and `holder` is `null` if the refusal is for everybody. `computers`
//! is `null` when the refusals count on all computers of the person.
//!
//! `signed_kit_plugin_access` says `{"plugins": {"all": [{"package", "access"}, …], "containers_size": bytes}}`, one for each package in
//! the order of the request. `access` is `{"only_here": {}}`, `{"shared": {"grant": grant}}` or `{"only_no": {"why": why}}`. A signature
//! is over all that are shared, in this order. **One that can't be signed is never turned on in another way.**
//!
//! The app always has to say which Fonsos this phone knows. It can't judge that by itself here as for a card, because the names in the
//! reply come from a computer that somebody may have taken over.

use std::{collections::BTreeSet, ptr, slice};

use phone_signed::{
    ApprovalKey, CantSign, ChoiceGrant, HistoryNames, Lift, OnlyNo, PluginAccess, PressedRecord,
    PublicKey, RecordsToSign, Timing, ToolRule, ToolTarget, choice_timing, confirmations,
    containers_size, history_names, history_names_of_all, lift, plugin_access, sign_confirmations,
    tool_rule,
};
use serde::Deserialize;
use serde_json::{Value, json, value::RawValue};

#[cfg(test)]
use crate::tests;
use crate::{
    ClockSays, PlaceSays, Refused, Reply, bytes::Bytes, free, guarded, input, now, request,
    say::Say, served,
};

/// What a computer has prepared, from one reading.
pub struct Records {
    what: What,
    /// Unsigned names that go back to the computer with the signed records, if it wants them.
    names: Option<HistoryNames>,
    #[cfg(test)]
    _alive: tests::Alive,
}

enum What {
    Confirms(Vec<ChoiceGrant>),
    Lifts(Box<Lift>),
    Plugins(Vec<Plugin>),
}

/// What a computer has prepared for one plugin.
#[derive(PartialEq)]
struct Plugin {
    package: String,
    access: Result<PluginAccess, OnlyNo>,
}

/// The permissions in the order in which they are signed.
fn shared(plugins: &[Plugin]) -> Vec<ChoiceGrant> {
    let grant = |plugin: &Plugin| match &plugin.access {
        Ok(PluginAccess::Shared(grant)) => Some((**grant).clone()),
        Ok(PluginAccess::OnlyHere) | Err(_) => None,
    };
    plugins.iter().filter_map(grant).collect()
}

/// Prepared records made ready to sign.
pub struct Signing {
    records: RecordsToSign,
    names: Option<HistoryNames>,
    #[cfg(test)]
    _alive: tests::Alive,
}

/// As for the handles of a card.
const _: () = {
    const fn shared<T: Send + Sync>() {}
    shared::<Records>();
    shared::<Signing>();
};

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Action {
    Confirm,
    Lift,
}

/// What the app has asked the computer for.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Asked {
    action: Action,
    /// One entry for each record.
    pressed: Vec<PressedSays>,
    place: PlaceSays,
}

/// [`PressedRecord`] as JSON.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PressedSays {
    id: String,
    digest: String,
    issuer: String,
    row_keys: BTreeSet<String>,
    /// Missing or `null`: on all computers of the person.
    computers: Option<BTreeSet<String>>,
    ends_at_ms: Option<i64>,
}

/// The plugins that the app has asked the computer about, for one Fonso.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AskedPlugins {
    fonso: String,
    /// One for each reply, in their order.
    packages: Vec<String>,
    place: PlaceSays,
}

/// A rule can be shared only when it names one Fonso, one package and one tool.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AskedRule {
    fonso: Option<String>,
    subject: Option<String>,
    tool: Option<String>,
    place: PlaceSays,
}

/// One of several replies, as it came.
#[repr(C)]
pub struct Input {
    bytes: *const u8,
    len: usize,
}

#[cfg(test)]
impl Input {
    pub fn of(bytes: &[u8]) -> Self {
        Self {
            bytes: bytes.as_ptr(),
            len: bytes.len(),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct SignAt {
    now_ms: i64,
    clock: ClockSays,
    /// The fingerprint of the approval key.
    key: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TimeAt {
    now_ms: i64,
    clock: ClockSays,
}

/// The signature over the prepared bytes, as for a card.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SignedRecords {
    signature: Bytes,
    public_key: Bytes,
}

impl Say for What {
    fn say(&self) -> Value {
        match self {
            Self::Confirms(grants) => json!({"confirms": {"grants": grants.say()}}),
            Self::Lifts(lift) => json!({"lifts": {
                "lines": lift.lines().say(),
                "rows": lift.rows().say(),
                "computers": lift.computers().map(Say::say),
                "refusals": lift.refusals().collect::<Vec<_>>(),
            }}),
            Self::Plugins(all) => json!({"plugins": {
                "all": all.say(),
                "containers_size": containers_size(&shared(all)),
            }}),
        }
    }
}

impl Say for Plugin {
    fn say(&self) -> Value {
        let access = match &self.access {
            Ok(PluginAccess::OnlyHere) => json!({"only_here": {}}),
            Ok(PluginAccess::Shared(grant)) => json!({"shared": {"grant": grant.say()}}),
            Err(why) => json!({"only_no": {"why": why.say()}}),
        };
        json!({"package": self.package, "access": access})
    }
}

fn read(reply: &[u8], asked: &[u8]) -> Result<(Records, Value), Refused> {
    let asked: Asked = request(asked, "request")?;
    let (place, is_judged_by_app) = asked.place.read();
    if is_judged_by_app {
        return Err(Refused::BadRequest("fonsos"));
    }
    let pressed: Vec<PressedRecord> = (asked.pressed.into_iter())
        .map(|says| PressedRecord {
            id: says.id,
            digest: says.digest,
            issuer: says.issuer,
            row_keys: says.row_keys,
            computers: says.computers,
            ends_at_ms: says.ends_at_ms,
        })
        .collect();
    let reply = served(reply)?;
    let what = match asked.action {
        Action::Confirm => {
            What::Confirms(confirmations(reply, &pressed, &place).map_err(Refused::OnlyNo)?)
        }
        Action::Lift => What::Lifts(Box::new(
            lift(reply, &pressed, &place).map_err(Refused::OnlyNo)?,
        )),
    };
    let says = what.say();
    let records = Records {
        what,
        names: history_names(reply),
        #[cfg(test)]
        _alive: tests::Alive::new(),
    };
    Ok((records, says))
}

/// Each package with its reply. One reply that can't be read costs only its own plugin.
fn read_plugins(replies: &[&[u8]], asked: &[u8]) -> Result<(Records, Value), Refused> {
    let asked: AskedPlugins = request(asked, "request")?;
    let (place, is_judged_by_app) = asked.place.read();
    if is_judged_by_app {
        return Err(Refused::BadRequest("fonsos"));
    }
    if asked.packages.len() != replies.len() {
        return Err(Refused::BadRequest("packages"));
    }
    let replies: Vec<Option<&RawValue>> = replies.iter().map(|one| served(one).ok()).collect();
    let readable: Vec<(&str, &RawValue)> = (asked.packages.iter().zip(&replies))
        .filter_map(|(package, reply)| Some((package.as_str(), (*reply)?)))
        .collect();
    let mut read = plugin_access(&readable, &asked.fonso, &place).into_iter();
    let unreadable = Err(OnlyNo::Unreadable("records"));
    let all: Vec<Plugin> = (asked.packages.iter().zip(&replies))
        .map(|(package, reply)| Plugin {
            package: package.clone(),
            access: (reply.and_then(|_| read.next())).unwrap_or_else(|| unreadable.clone()),
        })
        .collect();
    let signed = (all.iter().zip(&replies))
        .filter(|(plugin, _)| matches!(plugin.access, Ok(PluginAccess::Shared(_))));
    let names = history_names_of_all(signed.filter_map(|(_, reply)| *reply));
    let what = What::Plugins(all);
    let says = what.say();
    let records = Records {
        what,
        names,
        #[cfg(test)]
        _alive: tests::Alive::new(),
    };
    Ok((records, says))
}

fn read_rule(reply: &[u8], asked: &[u8]) -> Result<(Records, Value), Refused> {
    let asked: AskedRule = request(asked, "request")?;
    let (place, is_judged_by_app) = asked.place.read();
    if is_judged_by_app {
        return Err(Refused::BadRequest("fonsos"));
    }
    let target = match (&asked.subject, &asked.fonso, &asked.tool) {
        (Some(package), Some(fonso), Some(action)) => Some(ToolTarget {
            package,
            fonso,
            action,
        }),
        _ => None,
    };
    let reply = served(reply).map_err(|_| OnlyNo::Unreadable("records"));
    let read = reply.and_then(|reply| Ok((reply, tool_rule(reply, target, &place)?)));
    let (signed, says) = match read {
        Ok((_, ToolRule::ThisComputerOnly)) => {
            (None, json!({"only_here": {"reason": "this_computer_only"}}))
        }
        Ok((_, ToolRule::StaysHere { from_ms })) => (
            None,
            json!({"only_here": {"reason": "stays_here", "from_ms": from_ms}}),
        ),
        Ok((reply, ToolRule::Shared(grant))) => {
            let says = json!({"shared": {
                "grant": grant.say(), "digest": grant.digest(), "containers_size": containers_size(std::slice::from_ref(&*grant)),
            }});
            (Some((*grant, history_names(reply))), says)
        }
        Err(why) => (None, json!({"only_no": {"why": why.say()}})),
    };
    let (grants, names) = signed.map_or((Vec::new(), None), |(grant, names)| (vec![grant], names));
    Ok((
        Records {
            what: What::Confirms(grants),
            names,
            #[cfg(test)]
            _alive: tests::Alive::new(),
        },
        says,
    ))
}

fn sign(records: &Records, at: &[u8]) -> Result<(Signing, Value), Refused> {
    let at: SignAt = request(at, "request")?;
    match &records.what {
        What::Confirms(grants) => signing(grants, records.names.clone(), &at),
        What::Plugins(all) => signing(&shared(all), records.names.clone(), &at),
        What::Lifts(lift) => {
            let made = lift.sign(&key(&at)?, now(at.now_ms, at.clock));
            made_ready(made, records.names.clone())
        }
    }
}

fn key(at: &SignAt) -> Result<ApprovalKey, Refused> {
    ApprovalKey::new(&at.key).ok_or(Refused::BadRequest("key"))
}

/// Makes these permissions ready for one signature. Their containers come out in the same order.
pub(crate) fn signing(
    grants: &[ChoiceGrant],
    names: Option<HistoryNames>,
    at: &SignAt,
) -> Result<(Signing, Value), Refused> {
    let made = sign_confirmations(grants, &key(at)?, now(at.now_ms, at.clock));
    made_ready(made, names)
}

fn made_ready(
    made: Result<RecordsToSign, CantSign>,
    names: Option<HistoryNames>,
) -> Result<(Signing, Value), Refused> {
    let made = made.map_err(|why| Refused::CantSign(why, None))?;
    let says = json!({
        "bytes": Bytes(made.bytes().to_vec()).say(),
        "digests": made.digests().collect::<Vec<_>>(),
    });
    let signing = Signing {
        records: made,
        names,
        #[cfg(test)]
        _alive: tests::Alive::new(),
    };
    Ok((signing, says))
}

fn timing(records: &Records, at: &[u8]) -> Result<Value, Refused> {
    let at: TimeAt = request(at, "request")?;
    let now = now(at.now_ms, at.clock);
    Ok(match &records.what {
        What::Confirms(grants) => choice_timing(&grants.iter().collect::<Vec<_>>(), now).say(),
        What::Plugins(all) => choice_timing(&shared(all).iter().collect::<Vec<_>>(), now).say(),
        What::Lifts(lift) => Timing {
            state: lift.timing(now),
            by: now.by,
        }
        .say(),
    })
}

fn is_same(one: &Records, other: &Records) -> bool {
    match (&one.what, &other.what) {
        (What::Confirms(one), What::Confirms(other)) => one == other,
        (What::Lifts(one), What::Lifts(other)) => one == other,
        (What::Plugins(one), What::Plugins(other)) => one == other,
        _ => false,
    }
}

fn publish(signing: &Signing, signed: &[u8]) -> Result<Value, Refused> {
    let signed: SignedRecords = request(signed, "request")?;
    let key = PublicKey::new(&signed.public_key.0).ok_or(Refused::BadRequest("public_key"))?;
    let made = (signing.records)
        .publish(&signed.signature.0, &key, signing.names.as_ref())
        .map_err(Refused::NoAnswer)?;
    Ok(json!({
        "params": made.params,
        "ids": made.ids,
        "containers": made.containers,
        "deliver_until_ms": made.deliver_until_ms,
    }))
}

/// Reads what a computer has prepared for the rows that the person has pressed on.
///
/// # Safety
/// As in [`signed_kit_read`](crate::signed_kit_read), for both inputs. The result is freed with [`signed_kit_free_records`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_records(
    prepared: *const u8,
    prepared_len: usize,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) -> *mut Records {
    // SAFETY: the caller promises both.
    let (prepared, request) =
        unsafe { (input(prepared, prepared_len), input(request, request_len)) };
    let (records, says) = guarded(|| read(prepared, request));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    records.map_or(ptr::null_mut(), |records| Box::into_raw(Box::new(records)))
}

/// Reads what a computer has prepared for plugins that are turned on for a Fonso: one reply for each package in the request.
///
/// Give all replies of one page at once. Only then two plugins with the same name are found.
///
/// # Safety
/// `replies` is NULL or points to `count` readable [`Input`]s, whose own bytes are as in [`signed_kit_read`](crate::signed_kit_read). The
/// rest is as in [`signed_kit_records`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_plugin_access(
    replies: *const Input,
    count: usize,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) -> *mut Records {
    let (records, says) = guarded(|| {
        let fits = count.checked_mul(size_of::<Input>()).map(isize::try_from);
        let replies = match fits {
            // SAFETY: the caller promises it, and the length fits.
            Some(Ok(_)) if !replies.is_null() => unsafe { slice::from_raw_parts(replies, count) },
            _ => &[],
        };
        // SAFETY: the caller promises it of each.
        let each = |one: &Input| unsafe { input(one.bytes, one.len) };
        let replies: Vec<&[u8]> = replies.iter().map(each).collect();
        // SAFETY: the caller promises it.
        read_plugins(&replies, unsafe { input(request, request_len) })
    });
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    records.map_or(ptr::null_mut(), |records| Box::into_raw(Box::new(records)))
}

/// Reads the reply of `rules.prepare` for the one rule the person chose.
///
/// # Safety
/// As in [`signed_kit_records`], including how to free the result.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_rule_access(
    prepared: *const u8,
    prepared_len: usize,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) -> *mut Records {
    // SAFETY: the caller promises both.
    let (prepared, request) =
        unsafe { (input(prepared, prepared_len), input(request, request_len)) };
    let (records, says) = guarded(|| read_rule(prepared, request));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    records.map_or(ptr::null_mut(), |records| Box::into_raw(Box::new(records)))
}

/// Makes the bytes to sign for all of them, with one signature.
///
/// # Safety
/// `records` is NULL or comes from [`signed_kit_records`] or [`signed_kit_plugin_access`] and isn't freed before this call is over. The rest is as there. The
/// result is freed with [`signed_kit_free_signing`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_sign_records(
    records: *const Records,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) -> *mut Signing {
    // SAFETY: the caller promises both.
    let (records, request) = unsafe { (records.as_ref(), input(request, request_len)) };
    let records = records.ok_or(Refused::BadRequest("records"));
    let (signing, says) = guarded(|| sign(records?, request));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    signing.map_or(ptr::null_mut(), |signing| Box::into_raw(Box::new(signing)))
}

/// Says whether they can be signed at a moment.
///
/// # Safety
/// As in [`signed_kit_sign_records`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_records_timing(
    records: *const Records,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises both.
    let (records, request) = unsafe { (records.as_ref(), input(request, request_len)) };
    let records = records.ok_or(Refused::BadRequest("records"));
    let (_, says) = guarded(|| Ok(((), timing(records?, request)?)));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Says whether two readings show the same and give the same bytes to sign.
///
/// # Safety
/// As in [`signed_kit_sign_records`], for both. They may be the same one.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_is_same_records(
    records: *const Records,
    other: *const Records,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises it of both.
    let both = unsafe { records.as_ref().zip(other.as_ref()) };
    let both = both.ok_or(Refused::BadRequest("records"));
    let (_, says) = guarded(|| both.map(|(one, other)| ((), is_same(one, other).into())));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Makes the call that brings the signed records to the computer.
///
/// # Safety
/// `signing` is NULL or comes from [`signed_kit_sign_records`] or [`signed_kit_sign_grants`](crate::review::signed_kit_sign_grants) and isn't freed before this call is over. The rest is as
/// there.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_publish(
    signing: *const Signing,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises both.
    let (signing, request) = unsafe { (signing.as_ref(), input(request, request_len)) };
    let signing = signing.ok_or(Refused::BadRequest("signing"));
    let (_, says) = guarded(|| Ok(((), publish(signing?, request)?)));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Frees what was read of a computer's reply. NULL does nothing.
///
/// # Safety
/// `records` is NULL or comes from [`signed_kit_records`] or [`signed_kit_plugin_access`], wasn't freed yet, and nobody uses it any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_free_records(records: *mut Records) {
    // SAFETY: the caller promises what `free` needs.
    unsafe { free(records) };
}

/// Frees records that were made ready to sign. NULL does nothing.
///
/// # Safety
/// `signing` is NULL or comes from one of the calls that make something ready to sign, wasn't freed yet, and nobody uses it any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_free_signing(signing: *mut Signing) {
    // SAFETY: the caller promises what `free` needs.
    unsafe { free(signing) };
}
