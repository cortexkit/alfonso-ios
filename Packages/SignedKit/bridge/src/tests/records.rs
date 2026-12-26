//! What a computer prepares for "Confirm…" and "Allow again…", with every recorded case of `permissions-sign-v1`.

use std::collections::BTreeSet;

use super::*;
use crate::records::{
    Records, Signing, signed_kit_free_records, signed_kit_free_signing, signed_kit_is_same_records,
    signed_kit_publish, signed_kit_records, signed_kit_records_timing, signed_kit_sign_records,
};

/// All of them were made at the same moment.
const MADE: i64 = 10_000;

fn samples(name: &str) -> Value {
    let folder = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../AlfonsoTests/Fixtures/permissions-sign-v1");
    serde_json::from_slice(&fs::read(folder.join(name)).unwrap()).unwrap()
}

fn parts(text: &Value) -> Value {
    serde_json::from_slice(&decode(text)).unwrap()
}

fn decode(text: &Value) -> Vec<u8> {
    URL_SAFE_NO_PAD.decode(text.as_str().unwrap()).unwrap()
}

/// Each prepared case with its `publish`, and what the list says of the records, made from the modules' own containers.
fn cases() -> Vec<(&'static str, Value, Value, Value)> {
    let (confirm, lift) = (samples("confirm.json"), samples("lift.json"));
    let one = &confirm["one_permission"];
    [
        ("confirm", &confirm["a_permission_that_replaced_another"]),
        ("confirm", one),
        ("confirm", &one["confirmed_on_a_second_device"]),
        ("confirm", &confirm["several_rows_of_one_record"]),
        ("confirm", &confirm["two_records"]),
        ("lift", &lift["two_denials_of_the_same_computers"]),
    ]
    .map(|(action, case)| {
        let asked = &case["prepare"];
        let records = asked["module_records"].as_array().unwrap().iter();
        let pressed: Vec<Value> = records.map(|record| pressed(asked, record)).collect();
        let request = json!({
            "action": action, "pressed": pressed,
            "place": {"this_computer": null, "own_names": [], "fonsos": {"known": [
                {"agent_id": "agent-cedar", "name": "Cedar"}, {"agent_id": "agent-marble", "name": "Marble"},
            ]}},
        });
        (
            action,
            asked["reply"].clone(),
            request,
            case["publish"].clone(),
        )
    })
    .into()
}

/// What the list says of this record. A row's key is on the card of the confirmation, and made from the rows in the payload of a refusal.
fn pressed(asked: &Value, record: &Value) -> Value {
    let container = parts(&record["reply"]["container_b64url"]);
    let old = &container["record"];
    let targets = asked["params"]["targets"].as_array().unwrap().iter();
    let digest = targets
        .filter(|target| target["id"] == record["params"]["id"])
        .map(|target| target["record_digest"].clone())
        .next()
        .unwrap();
    let made = asked["reply"]["records"].as_array().unwrap();
    let mut keys = BTreeSet::new();
    for one in made {
        let mut replaces = one["card"]["replaces"].as_array().into_iter().flatten();
        if replaces.any(|id| *id == old["id"]) {
            for row in one["card"]["rows"].as_array().unwrap() {
                keys.insert(row["row_key"].as_str().unwrap().to_owned());
            }
        }
        for deny in one["denies"].as_array().into_iter().flatten() {
            if deny["deny_id"] != old["id"] {
                continue;
            }
            for row in parts(&deny["payload_b64url"])["rows"].as_array().unwrap() {
                let text =
                    |member: &str, name: &str| row[member][name].as_str().unwrap().to_owned();
                assert_eq!(row["holder"], json!({"kind": "every_agent"}));
                keys.insert(format!(
                    "every_agent|{}:{}|{}:{}",
                    text("subject", "kind"),
                    text("subject", "id"),
                    text("resource", "kind"),
                    text("resource", "key"),
                ));
            }
        }
    }
    let computers = old["computers"].as_array();
    json!({
        "id": old["id"], "digest": digest, "issuer": old["issuer"], "row_keys": keys,
        "computers": computers, "ends_at_ms": null,
    })
}

fn c_records(prepared: &[u8], request: &Value) -> (*mut Records, Result<Value, Value>) {
    let request = request.to_string();
    let (records, says) = reply(|reply| unsafe {
        signed_kit_records(
            prepared.as_ptr(),
            prepared.len(),
            request.as_ptr(),
            request.len(),
            reply,
        )
    });
    assert_eq!(records.is_null(), says.is_err());
    (records, says)
}

fn c_sign(records: *const Records, now_ms: i64) -> (*mut Signing, Result<Value, Value>) {
    let key = PublicKey::new(&public_key()).unwrap();
    let request = json!({"now_ms": now_ms, "clock": "computer", "key": key.fingerprint().as_str()});
    let request = request.to_string();
    let (signing, says) = reply(|reply| unsafe {
        signed_kit_sign_records(records, request.as_ptr(), request.len(), reply)
    });
    assert_eq!(signing.is_null(), says.is_err());
    (signing, says)
}

fn c_publish(signing: *const Signing, signature: &[u8]) -> Result<Value, Value> {
    let request = json!({
        "signature": STANDARD.encode(signature), "public_key": STANDARD.encode(public_key()),
    });
    let request = request.to_string();
    reply(|reply| unsafe { signed_kit_publish(signing, request.as_ptr(), request.len(), reply) }).1
}

fn c_time(records: *const Records, now_ms: i64) -> Result<Value, Value> {
    let request = json!({"now_ms": now_ms, "clock": "phone"}).to_string();
    reply(|reply| unsafe {
        signed_kit_records_timing(records, request.as_ptr(), request.len(), reply)
    })
    .1
}

fn c_same(one: *const Records, other: *const Records) -> Result<Value, Value> {
    reply(|reply| unsafe { signed_kit_is_same_records(one, other, reply) }).1
}

/// The container without what differs with another key.
fn unsigned(container: &Value) -> Value {
    let mut container = parts(container);
    let members = container.as_object_mut().unwrap();
    members.remove("signature").unwrap();
    members.remove("signer").unwrap();
    container
}

#[test]
fn every_recorded_call_comes_out_again() {
    for (action, prepared, request, publish) in cases() {
        let (records, says) = c_records(prepared.to_string().as_bytes(), &request);
        let says = says.unwrap();
        if action == "confirm" {
            let grants = says["confirms"]["grants"].as_array().unwrap();
            assert_eq!(grants.len(), prepared["records"].as_array().unwrap().len());
            for (grant, record) in grants.iter().zip(prepared["records"].as_array().unwrap()) {
                let lines = grant["lines"].as_array().unwrap();
                let lines: Vec<&Value> = lines.iter().map(|line| &line["text"]).collect();
                assert_eq!(json!(lines), record["lines"]);
            }
        } else {
            let lift = &says["lifts"];
            assert_eq!(lift["lines"].as_array().unwrap().len(), 3);
            // For everybody, so there's nobody whose name could be a wrong one.
            for row in lift["rows"].as_array().unwrap() {
                assert_eq!(row["holder"], Value::Null);
                assert_eq!(row["subject"]["name"]["id"], "connection:gmail-1");
            }
            assert_eq!(lift["rows"].as_array().unwrap().len(), 3);
            assert_eq!(lift["computers"], Value::Null);
            assert_eq!(lift["refusals"].as_array().unwrap().len(), 2);
        }
        let (signing, says) = c_sign(records, MADE);
        // What was made ready doesn't need what it was made from.
        unsafe { signed_kit_free_records(records) };
        let says = says.unwrap();
        let bytes = STANDARD.decode(says["bytes"].as_str().unwrap()).unwrap();
        let expected = publish["params"]["containers_b64url"].as_array().unwrap();
        assert_eq!(says["digests"].as_array().unwrap().len(), expected.len());
        // The recorded text has the recorded key in it, and is the same otherwise.
        let mut text: Value = serde_json::from_slice(&bytes).unwrap();
        let mut recorded = parts(&publish["signed"][0]["text_b64url"]);
        text["signer"].take();
        recorded["signer"].take();
        assert_eq!(text, recorded);

        assert_eq!(
            c_publish(signing, &sign(b"something else")),
            Err(json!({"wrong_signature": {}}))
        );
        let made = c_publish(signing, &sign(&bytes)).unwrap();
        // Once more is word for word the same call, so a lost answer needs no second signature.
        assert_eq!(c_publish(signing, &sign(&bytes)).unwrap(), made);
        let params: Value = serde_json::from_str(made["params"].as_str().unwrap()).unwrap();
        assert_eq!(params["subject_names"], prepared["subject_names"]);
        let containers = params["containers_b64url"].as_array().unwrap();
        assert_eq!(containers.len(), expected.len());
        for (container, expected) in containers.iter().zip(expected) {
            assert_eq!(unsigned(container), unsigned(expected));
        }
        assert_eq!(made["ids"].as_array().unwrap().len(), expected.len());
        assert!(made["deliver_until_ms"].as_i64().unwrap() > MADE);
        unsafe { signed_kit_free_signing(signing) };
        assert_eq!(ALIVE.get(), 0);
    }
}

/// The computer has to say that it wants the names back.
#[test]
fn names_go_back_only_when_they_are_wanted() {
    for (_, mut prepared, request, _) in cases() {
        prepared.as_object_mut().unwrap().remove("publish_accepts");
        let (records, _) = c_records(prepared.to_string().as_bytes(), &request);
        let (signing, says) = c_sign(records, MADE);
        let bytes = STANDARD
            .decode(says.unwrap()["bytes"].as_str().unwrap())
            .unwrap();
        let made = c_publish(signing, &sign(&bytes)).unwrap();
        let params: Value = serde_json::from_str(made["params"].as_str().unwrap()).unwrap();
        assert_eq!(params.as_object().unwrap().len(), 1);
        unsafe {
            signed_kit_free_signing(signing);
            signed_kit_free_records(records);
        }
    }
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn anything_else_than_what_was_pressed_is_refused() {
    for (action, prepared, request, _) in cases() {
        let served = prepared.to_string();
        for (member, value) in [
            ("id", json!("ab".repeat(16))),
            ("digest", json!("ab".repeat(32))),
            ("issuer", json!("cerebellum")),
            ("row_keys", json!(["agent:other|connection:x|*"])),
            ("computers", json!(["9".repeat(32)])),
        ] {
            let mut other = request.clone();
            other["pressed"][0][member] = value;
            let why = c_records(served.as_bytes(), &other).1.unwrap_err();
            assert!(
                why["only_no"]["why"]["contradiction"].is_object(),
                "{member}: {why}"
            );
        }
        if action == "confirm" {
            let mut other = request.clone();
            other["pressed"][0]["ends_at_ms"] = json!(MADE + 1);
            let why = c_records(served.as_bytes(), &other).1.unwrap_err();
            let part = json!({"contradiction": {"part": "expires_at_ms"}});
            assert_eq!(why["only_no"]["why"], part);
        }
        // A confirmation isn't a lift, and the other way round.
        let mut other = request.clone();
        other["action"] = json!(if action == "confirm" {
            "lift"
        } else {
            "confirm"
        });
        assert!(c_records(served.as_bytes(), &other).1.is_err());
    }
    // Refusals of other computers are a lift of their own, and one signature never covers two.
    let two = &samples("lift.json")["denials_of_other_computers"]["prepare"];
    let records = two["module_records"].as_array().unwrap().iter();
    let request = json!({
        "action": "lift", "pressed": records.map(|record| pressed(two, record)).collect::<Vec<_>>(),
        "place": {"own_names": [], "fonsos": none_known()},
    });
    let why = c_records(two["reply"].to_string().as_bytes(), &request).1;
    let part = json!({"only_no": {"why": {"contradiction": {"part": "records"}}}});
    assert_eq!(why, Err(part));
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn a_reply_cut_or_changed_is_an_error_or_a_reading_and_never_a_panic() {
    for (_, prepared, request, _) in cases() {
        let served = prepared.to_string();
        for number in 0..400 {
            let cut = &served.as_bytes()[..served.len() * number / 400];
            assert_eq!(c_records(cut, &request).1, Err(json!({"not_json": {}})));
            let mut changed = served.clone().into_bytes();
            let at = changed.len() * number / 400;
            changed[at] = b"0Aa9-_"[number % 6];
            let (records, _) = c_records(&changed, &request);
            let (signing, says) = c_sign(records, MADE);
            if let Ok(says) = says {
                let bytes = STANDARD.decode(says["bytes"].as_str().unwrap()).unwrap();
                assert!(c_publish(signing, &sign(&bytes)).is_ok());
            }
            unsafe {
                signed_kit_free_signing(signing);
                signed_kit_free_records(records);
            }
        }
        assert_eq!(ALIVE.get(), 0);
    }
}

#[test]
fn the_time_and_another_reading() {
    let mut all = Vec::new();
    for (action, prepared, request, _) in cases() {
        let (records, _) = c_records(prepared.to_string().as_bytes(), &request);
        let (again, _) = c_records(prepared.to_string().as_bytes(), &request);
        assert_eq!(c_same(records, again), Ok(json!(true)));
        unsafe { signed_kit_free_records(again) };
        assert_eq!(
            c_time(records, MADE),
            Ok(json!({"state": "open", "by": "phone"}))
        );
        let early = MADE - 400_000;
        assert_eq!(c_time(records, early).unwrap()["state"], "check_clock");
        assert_eq!(
            c_sign(records, early).1,
            Err(json!({"time": {"state": "check_clock"}}))
        );
        if action == "confirm" {
            let late = MADE + 30 * 24 * 60 * 60 * 1_000;
            assert_eq!(c_time(records, late).unwrap()["state"], "delivery_over");
        }
        all.push(records);
    }
    for (at, one) in all.iter().enumerate() {
        for other in &all[at + 1..] {
            assert_eq!(c_same(*one, *other), Ok(json!(false)));
        }
    }
    for records in all {
        unsafe { signed_kit_free_records(records) };
    }
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn missing_handles_and_wrong_requests_are_refused() {
    let nothing = |part: &str| Err(json!({"bad_request": {"part": part}}));
    let (_, prepared, request, _) = cases().remove(0);
    let served = prepared.to_string();
    assert_eq!(c_records(b"", &request).1, Err(json!({"not_json": {}})));
    for change in ["action", "pressed", "place"] {
        let mut other = request.clone();
        other.as_object_mut().unwrap().remove(change);
        assert_eq!(c_records(served.as_bytes(), &other).1, nothing("request"));
    }
    assert_eq!(c_sign(ptr::null(), MADE).1, nothing("records"));
    assert_eq!(c_time(ptr::null(), MADE), nothing("records"));
    assert_eq!(c_same(ptr::null(), ptr::null()), nothing("records"));
    assert_eq!(c_publish(ptr::null(), &sign(b"")), nothing("signing"));
    unsafe {
        signed_kit_free_records(ptr::null_mut());
        signed_kit_free_signing(ptr::null_mut());
    }
    assert_eq!(ALIVE.get(), 0);
}

fn texts(says: &Value) -> Vec<String> {
    let grants = says["confirms"]["grants"].as_array().into_iter().flatten();
    let lines = grants.chain([&says["lifts"]]);
    lines
        .flat_map(|its| its["lines"].as_array().into_iter().flatten())
        .map(|line| line["text"].as_str().unwrap().to_owned())
        .collect()
}

/// A phone that knows no Fonso says so with an empty list, and then each one has its id. The app can't leave it open.
#[test]
fn a_fonso_that_this_phone_does_not_know_has_its_id() {
    let (_, prepared, mut request, _) = cases().remove(1);
    let served = prepared.to_string();
    let line = |request: &Value| {
        let (records, says) = c_records(served.as_bytes(), request);
        unsafe { signed_kit_free_records(records) };
        texts(&says.unwrap())
    };
    let known = "Cedar may send email with Gmail to anna@example.com.";
    let unknown = "Cedar ‹agent-cedar› may send email with Gmail to anna@example.com.";
    assert_eq!(line(&request), [known]);
    request["place"]["fonsos"] = none_known();
    assert_eq!(line(&request), [unknown]);
    // Another one that this phone knows is called so. And a known one keeps the name that it has here.
    request["place"]["fonsos"] = json!({"known": [{"agent_id": "agent-other", "name": "Cedar"}]});
    assert_eq!(line(&request), [unknown]);
    request["place"]["fonsos"] = json!({"known": [{"agent_id": "agent-cedar", "name": "Birch"}]});
    assert_eq!(
        line(&request),
        ["Birch may send email with Gmail to anna@example.com."]
    );

    request["place"]["fonsos"] = json!("judged_by_app");
    let why = Err(json!({"bad_request": {"part": "fonsos"}}));
    assert_eq!(c_records(served.as_bytes(), &request).1, why);
    request["place"].as_object_mut().unwrap().remove("fonsos");
    let why = Err(json!({"bad_request": {"part": "request"}}));
    assert_eq!(c_records(served.as_bytes(), &request).1, why);
    assert_eq!(ALIVE.get(), 0);
}

/// What the computer has drawn and written beside the signed record is never compared and never shown.
#[test]
fn other_words_of_the_computer_change_nothing() {
    for (_, prepared, request, _) in cases() {
        let mut other = prepared.clone();
        for record in other["records"].as_array_mut().unwrap() {
            record["lines"] = json!(["Marble may do anything."]);
            if record.get("card").is_some() {
                record["card"]["title"] = json!("Allow nothing?");
                record["card"]["decision"] = json!("install");
                record["card"]["rows"].as_array_mut().unwrap().reverse();
            }
            let denies = record.get_mut("denies").and_then(Value::as_array_mut);
            for deny in denies.into_iter().flatten() {
                deny["lines"] = json!([]);
            }
        }
        let bytes = |served: &Value| {
            let (records, says) = c_records(served.to_string().as_bytes(), &request);
            let (signing, made) = c_sign(records, MADE);
            unsafe {
                signed_kit_free_signing(signing);
                signed_kit_free_records(records);
            }
            (texts(&says.unwrap()), made.unwrap())
        };
        assert_eq!(bytes(&other), bytes(&prepared));
    }
    assert_eq!(ALIVE.get(), 0);
}
