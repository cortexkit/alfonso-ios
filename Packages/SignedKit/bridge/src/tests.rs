//! The C interface, called as Swift calls it, with every card that the owners have recorded.

use std::{cell::Cell, collections::BTreeMap, fs, path::Path, thread};

use base64::{
    Engine as _,
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
};
use p256::ecdsa::{Signature, SigningKey, signature::Signer as _};
use phone_signed::{Clock, Now, Pairing, PublicKey, Session, SignsAs};
use serde_json::{Value, json, value::RawValue};

use super::*;

thread_local! {
    /// How many handles and replies this thread has made and not freed. Each test runs on threads of its own.
    static ALIVE: Cell<isize> = const { Cell::new(0) };
}

pub(super) fn alive(change: isize) {
    ALIVE.set(ALIVE.get() + change);
}

pub(super) struct Alive;

impl Alive {
    pub fn new() -> Self {
        alive(1);
        Self
    }
}

impl Drop for Alive {
    fn drop(&mut self) {
        alive(-1);
    }
}

/// When most of the recorded cards were made.
const FILED: i64 = 1_800_000_000_000;
const KINDS: [&str; 5] = [
    "grant",
    "config_plan",
    "flow_install",
    "secret_use",
    "vault_access",
];

fn key() -> SigningKey {
    SigningKey::from_slice(&[7; 32]).unwrap()
}

fn public_key() -> Vec<u8> {
    (key().verifying_key().to_encoded_point(false).as_bytes()).to_vec()
}

fn sign(bytes: &[u8]) -> Vec<u8> {
    let signature: Signature = key().sign(bytes);
    signature.to_der().as_bytes().to_vec()
}

fn yes(choice: &str, now_ms: i64) -> Value {
    json!({
        "choice": choice, "on": null, "now_ms": now_ms, "clock": "computer",
        "key": PublicKey::new(&public_key()).unwrap().fingerprint().as_str(),
        "pairing": "1".repeat(32),
        "session": {"computer": "01".repeat(32), "pairing": "2".repeat(32), "pairing_id": "a:3"},
    })
}

fn signature(over: &[u8]) -> Value {
    json!({
        "signature": STANDARD.encode(sign(over)), "public_key": STANDARD.encode(public_key()),
        "client_features": ["one"],
    })
}

/// As the app reads cards.
const PLACE: &str = r#"{"this_computer":null,"own_names":[],"fonsos":"judged_by_app"}"#;

/// Runs a call, takes its reply and frees that. Each reply is `ok` or a reason, and never a panic.
fn reply<T>(call: impl FnOnce(*mut Reply) -> T) -> (T, Result<Value, Value>) {
    let mut reply = Reply {
        bytes: ptr::null_mut(),
        len: 0,
    };
    let made = call(&mut reply);
    let text = unsafe { slice::from_raw_parts(reply.bytes, reply.len) };
    let mut says: Value = serde_json::from_slice(text).unwrap();
    unsafe {
        signed_kit_free_reply(&mut reply);
        // A second time does nothing.
        signed_kit_free_reply(&mut reply);
    }
    let says = says.as_object_mut().unwrap();
    assert_eq!(says.len(), 1);
    if let Some(ok) = says.remove("ok") {
        return (made, Ok(ok));
    }
    let why = says.remove("refused").unwrap();
    assert_eq!(why.as_object().unwrap().len(), 1);
    assert!(why.get("panicked").is_none());
    (made, Err(why))
}

/// The vault of the computer that this card was made for, by its first statement. The samples come from several computers.
fn home_of(card: &Value) -> Option<String> {
    let says = |text: &str| -> Option<Value> {
        serde_json::from_slice(&URL_SAFE_NO_PAD.decode(text).ok()?).ok()
    };
    match card {
        Value::Object(members) => members.iter().find_map(|(name, value)| {
            let text = value
                .as_str()
                .filter(|_| name.ends_with("statement_b64url"));
            let says = text.and_then(says).unwrap_or_default();
            let home = (["asking_member_id", "member_id", "computer"].iter())
                .find_map(|name| says[*name].as_str());
            home.map(str::to_owned).or_else(|| home_of(value))
        }),
        Value::Array(entries) => entries.iter().find_map(home_of),
        _ => None,
    }
}

/// The computer that this card was made for, for a phone with these Fonsos.
fn home(card: &[u8], fonsos: &Value) -> String {
    let card = serde_json::from_slice(card).unwrap_or_default();
    let vault = home_of(&card);
    json!({"this_computer": null, "this_vault": vault, "own_names": [], "fonsos": fonsos})
        .to_string()
}

/// No Fonso is known on this phone. The crate says so of [`Place::default`], too.
fn none_known() -> Value {
    json!({"known": []})
}

fn place_at_home(card: &str) -> Place {
    Place {
        this_vault: home_of(&serde_json::from_str(card).unwrap()),
        ..Place::default()
    }
}

/// With [`PLACE`] the card comes from the computer that it was made for.
fn c_read(card: &[u8], place: &str) -> (*mut Card, Result<Value, Value>) {
    let home = (place == PLACE).then(|| home(card, &json!("judged_by_app")));
    let place = home.as_deref().unwrap_or(place);
    let (card, says) = reply(|reply| unsafe {
        signed_kit_read(
            card.as_ptr(),
            card.len(),
            place.as_ptr(),
            place.len(),
            reply,
        )
    });
    assert_eq!(card.is_null(), says.is_err());
    (card, says)
}

fn c_prepare(card: *const Card, yes: &Value) -> (*mut Prepared, Result<Value, Value>) {
    let yes = yes.to_string();
    let (prepared, says) =
        reply(|reply| unsafe { signed_kit_prepare(card, yes.as_ptr(), yes.len(), reply) });
    assert_eq!(prepared.is_null(), says.is_err());
    (prepared, says)
}

fn c_answer(prepared: *const Prepared, signed: &Value) -> Result<Value, Value> {
    let signed = signed.to_string();
    reply(|reply| unsafe { signed_kit_answer(prepared, signed.as_ptr(), signed.len(), reply) }).1
}

fn at(choice: &str, on: Option<&[&str]>, now_ms: i64) -> Value {
    json!({"choice": choice, "on": on, "now_ms": now_ms, "clock": "phone"})
}

fn c_timing(card: *const Card, at: &Value) -> Result<Value, Value> {
    let at = at.to_string();
    reply(|reply| unsafe { signed_kit_timing(card, at.as_ptr(), at.len(), reply) }).1
}

fn c_switched(card: *const Card, on: &Value) -> Result<Value, Value> {
    let on = json!({"on": on}).to_string();
    reply(|reply| unsafe { signed_kit_switched(card, on.as_ptr(), on.len(), reply) }).1
}

fn c_is_same(card: *const Card, other: *const Card) -> Result<Value, Value> {
    reply(|reply| unsafe { signed_kit_is_same(card, other, reply) }).1
}

/// The whole way of one card through every entry. Says how many choices could be signed.
fn walk(card: &[u8], now_ms: i64) -> usize {
    let (card, says) = c_read(card, PLACE);
    let Ok(says) = says else { return 0 };
    let _ = reply(|reply| unsafe { signed_kit_decline(card, reply) });
    assert_eq!(c_is_same(card, card), Ok(json!(true)));
    let all_on = c_switched(card, &says["on"]).unwrap();
    assert!((all_on.as_object().unwrap().iter()).all(|(name, value)| says[name] == *value));
    let choices = says["choices"].as_array().unwrap();
    let ids = (choices.iter()).map(|choice| choice["id"].as_str().unwrap());
    let mut signed = 0;
    for choice in ids.chain(["no such choice"]) {
        let (prepared, says) = c_prepare(card, &yes(choice, now_ms));
        // Without a time or with one that isn't open there are no bytes.
        match c_timing(card, &at(choice, None, now_ms)) {
            Ok(timing) if timing["state"] == "open" => assert_eq!(timing["by"], "phone"),
            _ => assert!(says.is_err()),
        }
        let Ok(says) = says else { continue };
        let bytes = STANDARD.decode(says["bytes"].as_str().unwrap()).unwrap();
        let answer = c_answer(prepared, &signature(&bytes)).unwrap();
        let way = if says["is_for_the_vault"] == true {
            "to_the_vault"
        } else {
            "to_the_card"
        };
        assert!(answer.get(way).is_some());
        assert_eq!(
            c_answer(prepared, &signature(b"something else")),
            Err(json!({"wrong_signature": {}}))
        );
        unsafe { signed_kit_free_prepared(prepared) };
        signed += 1;
    }
    unsafe { signed_kit_free_card(card) };
    signed
}

fn is_card(value: &Value) -> bool {
    value["elicitationId"].is_string()
        && value["kind"]
            .as_str()
            .is_some_and(|kind| KINDS.contains(&kind))
        && value["options"].is_array()
}

fn collect(value: &Value, found: &mut BTreeMap<String, i64>) {
    if is_card(value) {
        // A few minutes before its end, or when the first of them were made.
        let ends = value["expiresAtMs"].as_i64();
        found.insert(
            value.to_string(),
            ends.map_or(FILED, |ends| (ends - 60_000).max(0)),
        );
    }
    match value {
        Value::Object(members) => members.values().for_each(|value| collect(value, found)),
        Value::Array(entries) => entries.iter().for_each(|entry| collect(entry, found)),
        _ => {}
    }
}

fn read_folder(folder: &Path, found: &mut BTreeMap<String, i64>) {
    for entry in fs::read_dir(folder).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            read_folder(&path, found);
        } else if path.extension().is_some_and(|name| name == "json")
            && let Ok(value) = serde_json::from_slice(&fs::read(&path).unwrap())
        {
            collect(&value, found);
        }
    }
}

/// Every card in the crate's own samples and in the app's, once, with a time at which it waits.
fn cards() -> Vec<(String, i64)> {
    let here = Path::new(env!("CARGO_MANIFEST_DIR"));
    let mut found = BTreeMap::new();
    read_folder(&here.join("../vendor/phone-signed/fixtures"), &mut found);
    read_folder(&here.join("../../../AlfonsoTests/Fixtures"), &mut found);
    found.into_iter().collect()
}

/// Runs this for every card, on as many threads as there are processors, and wants everything freed on each.
fn for_each_card(run: impl Fn(&str, i64) -> usize + Sync) -> (usize, usize) {
    let cards = cards();
    let threads = thread::available_parallelism().map_or(1, usize::from);
    let results = thread::scope(|scope| {
        let start = |number: usize| {
            let (cards, run) = (&cards, &run);
            scope.spawn(move || {
                let mine = cards.iter().skip(number).step_by(threads);
                let result: usize = mine.map(|(card, now_ms)| run(card, *now_ms)).sum();
                assert_eq!(ALIVE.get(), 0, "something was not freed");
                result
            })
        };
        let started: Vec<_> = (0..threads).map(start).collect();
        (started.into_iter().map(|one| one.join().unwrap())).sum()
    });
    (cards.len(), results)
}

#[test]
fn every_recorded_card_goes_through_every_entry() {
    let (cards, signed) = for_each_card(|card, now_ms| {
        assert_eq!(ALIVE.get(), 0);
        walk(card.as_bytes(), now_ms)
    });
    println!("{cards} cards, {signed} choices signed");
    // Fewer would mean that the samples aren't found any more, and then this test says nothing.
    assert!(
        cards >= 150 && signed >= 100,
        "{cards} cards, {signed} signed"
    );
}

#[test]
fn a_card_cut_anywhere_is_an_error() {
    let (_, readings) = for_each_card(|card, now_ms| {
        let card = card.as_bytes();
        let cuts = (0..200).map(|number| card.len() * number / 200);
        cuts.map(|cut| {
            let (handle, says) = c_read(&card[..cut], PLACE);
            assert_eq!(says, Err(json!({"not_json": {}})));
            assert!(handle.is_null());
            walk(&card[..cut], now_ms)
        })
        .sum()
    });
    assert_eq!(readings, 0);
}

/// Most of these are still JSON. They're another card, or one that can only be declined, or none at all.
#[test]
fn a_card_with_one_byte_changed_is_a_reading_or_an_error() {
    let (cards, signed) = for_each_card(|card, now_ms| {
        let mut chance = 0x9E37_79B9_7F4A_7C15_u64 ^ card.len() as u64;
        let mut changed = card.as_bytes().to_vec();
        let mut signed = 0;
        for number in 0..200 {
            chance ^= chance << 13;
            chance ^= chance >> 7;
            chance ^= chance << 17;
            let at = changed.len() * number / 200;
            let before = changed[at];
            // Half of them stay letters and digits, so that they get past the reader of JSON.
            changed[at] = if number % 2 == 0 {
                b"0Aa9-_"[(chance % 6) as usize]
            } else {
                before ^ (1 << (chance % 8))
            };
            signed += walk(&changed, now_ms);
            changed[at] = before;
        }
        signed
    });
    println!("{cards} cards, {signed} changed choices signed");
}

/// The same card with every part of what is signed cut short, so that the cuts get past the reader of JSON.
#[test]
fn a_signed_part_cut_anywhere_offers_no_yes() {
    let parts = [
        "record_b64url",
        "payload_b64url",
        "statement_b64url",
        "local_statement_b64url",
    ];
    /// Whether there was anything to cut.
    fn cut(value: &mut Value, parts: &[&str], places: (usize, usize)) -> bool {
        let mut found = false;
        match value {
            Value::Object(members) => {
                for (name, value) in members {
                    let text = value.as_str().filter(|_| parts.contains(&name.as_str()));
                    if let Some(text) = text {
                        *value = text[..text.len() * places.0 / places.1].into();
                        found = true;
                    } else {
                        found |= cut(value, parts, places);
                    }
                }
            }
            Value::Array(entries) => {
                for entry in entries {
                    found |= cut(entry, parts, places);
                }
            }
            _ => {}
        }
        found
    }
    let (_, signed) = for_each_card(|card, now_ms| {
        let card: Value = serde_json::from_str(card).unwrap();
        let shortened = (0..40).map(|number| {
            let mut card = card.clone();
            if cut(&mut card, &parts, (number, 40)) {
                walk(card.to_string().as_bytes(), now_ms)
            } else {
                0
            }
        });
        shortened.sum()
    });
    assert_eq!(signed, 0);
}

fn sample(path: &str) -> Value {
    let folder = Path::new(env!("CARGO_MANIFEST_DIR")).join("../vendor/phone-signed/fixtures");
    serde_json::from_slice(&fs::read(folder.join(path)).unwrap()).unwrap()
}

fn permission() -> Value {
    let cases = sample("grant-card-v2.3/cases.json");
    cases["cases"][0]["get"]["reply"]["result"].clone()
}

/// The bytes and the answer are those of the crate itself, for a yes to the card and for one that a vault hears first.
#[test]
fn bytes_and_answers_are_the_crates_own() {
    let pairing = Pairing::new(&"1".repeat(32)).unwrap();
    let session = Session::new(
        &"01".repeat(32),
        Pairing::new(&"2".repeat(32)).unwrap(),
        "a:3",
    )
    .unwrap();
    let public = PublicKey::new(&public_key()).unwrap();
    let mut ways = [0, 0];
    for (card, now_ms) in cards() {
        let raw: &RawValue = serde_json::from_str(&card).unwrap();
        let Reading::Here(direct) = read(raw, &place_at_home(&card)) else {
            continue;
        };
        let (handle, says) = c_read(card.as_bytes(), &home(card.as_bytes(), &none_known()));
        assert_eq!(says.unwrap(), direct.say());
        let (_, no) = reply(|reply| unsafe { signed_kit_decline(handle, reply) });
        let direct_no = direct
            .decline()
            .map(|no| Value::Object(no).to_string().into());
        assert_eq!(no.ok(), direct_no);
        for choice in direct.choices() {
            let by = SignsAs {
                key: public.fingerprint(),
                pairing: Some(&pairing),
                session: Some(&session),
            };
            let now = Now {
                ms: now_ms,
                by: Clock::Computer,
            };
            let (prepared, says) = c_prepare(handle, &yes(&choice.id, now_ms));
            let Ok(expected) = direct.prepare(&choice.id, by, now) else {
                assert!(says.is_err());
                continue;
            };
            let bytes = STANDARD.encode(expected.bytes());
            assert_eq!(says.unwrap()["bytes"], bytes);
            let signature_bytes = sign(expected.bytes());
            let answer = c_answer(prepared, &signature(expected.bytes())).unwrap();
            if expected.is_for_the_vault() {
                let both = expected
                    .for_the_vault(&signature_bytes, &public, &["one"])
                    .unwrap();
                assert_eq!(answer["to_the_vault"]["calls"]["params"], both.params);
                assert_eq!(answer["to_the_vault"]["calls"]["answer"], both.answer);
                ways[0] += 1;
            } else {
                let members = expected.answer(&signature_bytes, &public).unwrap();
                let text = Value::Object(members).to_string();
                assert_eq!(answer, json!({"to_the_card": {"answer": text}}));
                ways[1] += 1;
            }
            unsafe { signed_kit_free_prepared(prepared) };
        }
        unsafe { signed_kit_free_card(handle) };
    }
    assert!(ways.iter().all(|&count| count > 20), "{ways:?}");
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn the_time_of_a_choice_is_the_crates_own() {
    let (card, says) = c_read(permission().to_string().as_bytes(), PLACE);
    let says = says.unwrap();
    let record = &says["facts"]["permission"]["permission"]["records"][0];
    let moment = |name: &str| record[name].as_i64().unwrap();
    let (made, late) = (moment("issued_at_ms"), moment("deliver_until_ms"));
    let ends = says["ends_at_ms"].as_i64().unwrap();
    assert!(made < ends && ends <= late);
    let state = |now_ms| c_timing(card, &at("approve", None, now_ms)).unwrap()["state"].clone();
    assert_eq!(state(made - 300_001), "check_clock");
    assert_eq!(state(made - 300_000), "open");
    assert_eq!(state(ends - 1), "open");
    assert_eq!(state(ends), "request_over");
    assert_eq!(state(late + 1), "delivery_over");
    assert_eq!(
        c_timing(card, &at("?", None, made)),
        Err(json!({"not_offered": {"nothing_on": null}}))
    );
    unsafe { signed_kit_free_card(card) };
    assert_eq!(ALIVE.get(), 0);
}

/// Two requests on one card: each set of switches has its own lengths, and the card itself stays as it was read.
#[test]
fn switches_change_only_what_can_be_chosen() {
    let mut switched = 0;
    for (card, now_ms) in cards() {
        let raw: &RawValue = serde_json::from_str(&card).unwrap();
        let Reading::Here(direct) = read(raw, &place_at_home(&card)) else {
            continue;
        };
        if direct.on().len() < 2 {
            continue;
        }
        let (handle, before) = c_read(card.as_bytes(), PLACE);
        for on in direct.on() {
            let says = c_switched(handle, &json!([on])).unwrap();
            let expected = direct.switched(&[on]);
            let choices: Vec<_> = expected.choices().map(Say::say).collect();
            assert_eq!(says["choices"], Value::Array(choices));
            assert_eq!(says["on"], json!([on]));
            assert_eq!(says["ends_at_ms"], json!(expected.ends_at_ms()));
            for choice in expected.choices() {
                let timing = c_timing(handle, &at(&choice.id, Some(&[on.as_str()]), now_ms));
                assert_eq!(timing.unwrap()["state"], "open");
            }
        }
        let nothing = c_switched(handle, &json!([])).unwrap();
        assert_eq!(nothing["nothing_on"], "none_on");
        assert_eq!(nothing["choices"], json!([]));
        let unknown = c_switched(handle, &json!(["?"])).unwrap();
        assert_eq!(unknown["nothing_on"], "not_usable");
        let (again, after) = c_read(card.as_bytes(), PLACE);
        assert_eq!(before, after);
        assert_eq!(c_is_same(handle, again), Ok(json!(true)));
        unsafe { signed_kit_free_card(again) };
        unsafe { signed_kit_free_card(handle) };
        switched += 1;
    }
    assert!(switched >= 3, "{switched}");
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn another_card_is_not_the_same() {
    let (card, _) = c_read(permission().to_string().as_bytes(), PLACE);
    let mut later = permission();
    later["expiresAtMs"] = json!(later["expiresAtMs"].as_i64().unwrap() - 1);
    let (later, _) = c_read(later.to_string().as_bytes(), PLACE);
    // The end of a card isn't signed, and a computer can move it.
    assert_eq!(c_is_same(card, later), Ok(json!(true)));
    let mut other = permission();
    other["elicitationId"] = json!("another");
    let (other, _) = c_read(other.to_string().as_bytes(), PLACE);
    assert_eq!(c_is_same(card, other), Ok(json!(false)));
    for card in [card, later, other] {
        unsafe { signed_kit_free_card(card) };
    }
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn a_prepared_choice_outlives_its_card() {
    let (card, _) = c_read(permission().to_string().as_bytes(), PLACE);
    let (prepared, says) = c_prepare(card, &yes("approve", FILED));
    assert_eq!(ALIVE.get(), 2);
    unsafe { signed_kit_free_card(card) };
    let says = says.unwrap();
    let bytes = STANDARD.decode(says["bytes"].as_str().unwrap()).unwrap();
    assert!(c_answer(prepared, &signature(&bytes)).is_ok());
    unsafe { signed_kit_free_prepared(prepared) };
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn each_refusal_has_a_code_of_its_own() {
    let read_as = |card: &Value| c_read(card.to_string().as_bytes(), PLACE).1.unwrap_err();
    assert_eq!(c_read(b"{", PLACE).1, Err(json!({"not_json": {}})));
    let why = |why: &str| json!({"not_here": {"why": why}});
    assert_eq!(read_as(&json!([])), why("unreadable"));
    let other = json!({"elicitationId": "el_1", "kind": "question"});
    assert_eq!(read_as(&other), why("other_kind"));
    let plain = json!({"elicitationId": "el_1", "kind": "flow_install", "flowInstall": {}});
    assert_eq!(read_as(&plain), why("plain_install"));

    let (card, says) = c_read(permission().to_string().as_bytes(), PLACE);
    let says = says.unwrap();
    let refused = |yes: &Value| c_prepare(card, yes).1.unwrap_err();
    assert_eq!(
        refused(&yes("?", FILED)),
        json!({"not_offered": {"nothing_on": null}})
    );
    let record = &says["facts"]["permission"]["permission"]["records"][0];
    let made = record["issued_at_ms"].as_i64().unwrap();
    let late = record["deliver_until_ms"].as_i64().unwrap() + 1;
    let time = |state: &str| json!({"time": {"state": state}});
    assert_eq!(
        refused(&yes("approve", made - 300_001)),
        time("check_clock")
    );
    assert_eq!(refused(&yes("approve", late)), time("delivery_over"));
    for (member, value) in [
        ("key", json!("ab")),
        ("pairing", json!("ab")),
        (
            "session",
            json!({"computer": "", "pairing": "1".repeat(32), "pairing_id": "a"}),
        ),
    ] {
        let mut bad = yes("approve", FILED);
        bad[member] = value;
        assert_eq!(refused(&bad), json!({"bad_request": {"part": member}}));
    }
    let mut unknown = yes("approve", FILED);
    unknown["more"] = json!(1);
    assert_eq!(
        refused(&unknown),
        json!({"bad_request": {"part": "request"}})
    );

    let (prepared, says) = c_prepare(card, &yes("approve", FILED));
    let bytes = STANDARD
        .decode(says.unwrap()["bytes"].as_str().unwrap())
        .unwrap();
    let mut signed = signature(&bytes);
    signed["signature"] = "no base64".into();
    assert_eq!(
        c_answer(prepared, &signed),
        Err(json!({"bad_request": {"part": "request"}}))
    );
    signed = signature(&bytes);
    signed["public_key"] = "BAAA".into();
    assert_eq!(
        c_answer(prepared, &signed),
        Err(json!({"bad_request": {"part": "public_key"}}))
    );
    let other = SigningKey::from_slice(&[8; 32]).unwrap();
    let point = other.verifying_key().to_encoded_point(false);
    signed["public_key"] = STANDARD.encode(point.as_bytes()).into();
    assert_eq!(c_answer(prepared, &signed), Err(json!({"other_key": {}})));
    unsafe { signed_kit_free_prepared(prepared) };
    unsafe { signed_kit_free_card(card) };

    let mut endless = permission();
    endless["options"] = json!([]);
    let (card, _) = c_read(endless.to_string().as_bytes(), PLACE);
    let (_, no) = reply(|reply| unsafe { signed_kit_decline(card, reply) });
    assert_eq!(no, Err(json!({"no_decline": {}})));
    unsafe { signed_kit_free_card(card) };

    let bad_place = c_read(permission().to_string().as_bytes(), "{}").1;
    assert_eq!(bad_place, Err(json!({"bad_request": {"part": "place"}})));
    assert_eq!(ALIVE.get(), 0);
}

/// What only some cards ask for: a session for settings, a pairing for the older requests, and something that's on.
#[test]
fn what_is_missing_has_a_code_of_its_own() {
    let refused = |path: &str, choice: &str, change: &dyn Fn(&mut Value)| {
        let card = sample(path)["result"].to_string();
        let (card, says) = c_read(card.as_bytes(), PLACE);
        let ends = says.unwrap()["ends_at_ms"].as_i64().unwrap();
        let mut yes = yes(choice, ends - 60_000);
        change(&mut yes);
        let why = c_prepare(card, &yes).1.unwrap_err();
        unsafe { signed_kit_free_card(card) };
        why
    };
    let settings = "config-plan-v5/desktop-key-removed-get-reply.json";
    let no_session = refused(settings, "approve", &|yes| yes["session"] = Value::Null);
    assert_eq!(no_session, json!({"no_session": {}}));
    let one = "secret-use-approval-v1/single-phone-get.json";
    let no_pairing = refused(one, "once", &|yes| yes["pairing"] = Value::Null);
    assert_eq!(no_pairing, json!({"no_pairing": {}}));
    let over = refused(one, "once", &|yes| {
        yes["now_ms"] = json!(yes["now_ms"].as_i64().unwrap() + 60_000);
    });
    assert_eq!(over, json!({"time": {"state": "request_over"}}));
    let nothing = refused(one, "once", &|yes| yes["on"] = json!([]));
    assert_eq!(nothing, json!({"not_offered": {"nothing_on": "none_on"}}));
    let unknown = refused(one, "once", &|yes| yes["on"] = json!(["?"]));
    assert_eq!(
        unknown,
        json!({"not_offered": {"nothing_on": "not_usable"}})
    );
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn missing_handles_and_inputs_are_refused() {
    let nothing = |part: &str| Err(json!({"bad_request": {"part": part}}));
    let (card, says) = reply(|reply| unsafe {
        signed_kit_read(ptr::null(), 5, PLACE.as_ptr(), PLACE.len(), reply)
    });
    assert!(card.is_null());
    assert_eq!(says, Err(json!({"not_json": {}})));
    assert_eq!(
        c_prepare(ptr::null(), &yes("approve", FILED)).1,
        nothing("card")
    );
    assert_eq!(c_answer(ptr::null(), &signature(b"")), nothing("prepared"));
    let (_, no) = reply(|reply| unsafe { signed_kit_decline(ptr::null(), reply) });
    assert_eq!(no, nothing("card"));
    assert_eq!(
        c_timing(ptr::null(), &at("approve", None, FILED)),
        nothing("card")
    );
    assert_eq!(c_switched(ptr::null(), &json!([])), nothing("card"));
    let (card, _) = c_read(permission().to_string().as_bytes(), PLACE);
    assert_eq!(c_is_same(card, ptr::null()), nothing("card"));
    assert_eq!(c_is_same(ptr::null(), card), nothing("card"));
    assert_eq!(c_timing(card, &json!({})), nothing("request"));
    assert_eq!(c_switched(card, &json!("all")), nothing("request"));
    unsafe {
        signed_kit_free_card(card);
        signed_kit_free_card(ptr::null_mut());
        signed_kit_free_prepared(ptr::null_mut());
        signed_kit_free_reply(ptr::null_mut());
    }
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn a_panic_becomes_a_reply() {
    let (made, mut reply) = guarded::<()>(|| panic!("on purpose"));
    assert!(made.is_none());
    let text = unsafe { slice::from_raw_parts(reply.bytes, reply.len) };
    assert_eq!(text, br#"{"refused":{"panicked":{}}}"#);
    unsafe { signed_kit_free_reply(&mut reply) };
    assert_eq!(ALIVE.get(), 0);
}

/// A yes would go to a vault, so the card has to come from that vault's computer.
#[test]
fn a_card_of_another_vault_can_only_be_declined() {
    let card = sample("secret-use-approval-v1/single-phone-get.json")["result"].to_string();
    let stranger = format!("fed-computer:{}", "9".repeat(32));
    let elsewhere = json!({"this_computer": null, "this_vault": stranger, "own_names": [],
        "fonsos": "judged_by_app"});
    let unknown = r#"{"own_names":[],"fonsos":"judged_by_app"}"#.to_owned();
    for place in [elsewhere.to_string(), unknown] {
        let (card, says) = c_read(card.as_bytes(), &place);
        let says = says.unwrap();
        assert_eq!(says["only_no"], json!([{"other_vault": {}}]));
        assert_eq!(says["choices"], json!([]));
        unsafe { signed_kit_free_card(card) };
    }
    let (card, says) = c_read(card.as_bytes(), PLACE);
    assert_eq!(says.unwrap()["only_no"], json!([]));
    unsafe { signed_kit_free_card(card) };
    assert_eq!(ALIVE.get(), 0);
}

mod choices;
mod names;
mod plugins;
mod records;
mod reviews;

/// How long the largest cards take, for the report: `cargo test --release -- --ignored --nocapture time`.
#[test]
#[ignore = "it measures and checks nothing"]
fn time_of_the_largest_cards() {
    let mut cards = cards();
    cards.sort_by_key(|(card, _)| std::cmp::Reverse(card.len()));
    let mut kinds: BTreeMap<String, usize> = BTreeMap::new();
    for (card, _) in cards {
        let kind = serde_json::from_str::<Value>(&card).unwrap()["kind"].to_string();
        let count = kinds.entry(kind.clone()).or_default();
        *count += 1;
        if *count > 1 {
            continue;
        }
        let mut times: Vec<_> = (0..50)
            .map(|_| {
                let start = std::time::Instant::now();
                let (handle, _) = c_read(card.as_bytes(), PLACE);
                let time = start.elapsed();
                unsafe { signed_kit_free_card(handle) };
                time
            })
            .collect();
        times.sort_unstable();
        println!(
            "{kind} {} bytes: median {:?}, worst {:?}",
            card.len(),
            times[25],
            times[49]
        );
    }
}
