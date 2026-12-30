//! Plugins that are turned on for a Fonso, with the recorded switch of `shared-permissions-writing-v1`. The folder lies in
//! this package, and not among the app's pinned samples, until Service Connections publishes it under a fixed tag.

use super::*;
use crate::records::{
    Input, Records, Signing, signed_kit_free_records, signed_kit_free_signing,
    signed_kit_is_same_records, signed_kit_plugin_access, signed_kit_publish,
    signed_kit_records_timing, signed_kit_rule_access, signed_kit_sign_records,
};

const FONSO: &str = "agent_0000000000000001";
const NOTES: &str = "@example/plugin-notes";
const OLD: &str = "@example/plugin-old";
const STUDIO: &str = "0000000000000000000000000000000a";

fn rule_sample(name: &str) -> Value {
    let folder = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../AlfonsoTests/Fixtures/rules-prepare-v1");
    serde_json::from_slice(&fs::read(folder.join(name)).unwrap()).unwrap()
}

fn asked_rule() -> Value {
    json!({
        "fonso": "agent_cedar", "subject": "@example/plugin-mail", "tool": "save_note",
        "place": {"this_computer": STUDIO, "own_names": [], "fonsos": {"known": []}},
    })
}

fn c_rule_access(body: &Value, request: &Value) -> (*mut Records, Value) {
    let body = body.to_string();
    let request = request.to_string();
    let (records, says) = reply(|reply| unsafe {
        signed_kit_rule_access(
            body.as_ptr(),
            body.len(),
            request.as_ptr(),
            request.len(),
            reply,
        )
    });
    (records, says.unwrap())
}

#[test]
fn recorded_tool_rule_signs_what_it_shows() {
    let body = rule_sample("prepare-tool.json")["reply"]["result"].take();
    let (records, says) = c_rule_access(&body, &asked_rule());
    let grant = &says["shared"]["grant"];
    assert!(
        grant["lines"][0]["text"]
            .as_str()
            .unwrap()
            .contains("save_note")
    );
    assert_eq!(
        grant["permission"]["computers"].as_array().unwrap().len(),
        2
    );
    let (signing, bytes) = c_sign(records, FILED);
    unsafe { signed_kit_free_records(records) };
    let published = c_publish(signing, &bytes.unwrap());
    unsafe { signed_kit_free_signing(signing) };
    assert_eq!(
        published["ids"],
        json!(["00000000000000000000000000000001"])
    );
    let params: Value = serde_json::from_str(published["params"].as_str().unwrap()).unwrap();
    assert_eq!(params["subject_names"], body["subject_names"]);
}

#[test]
fn a_rule_for_another_fonso_subject_tool_or_computer_cannot_be_signed() {
    let body = &rule_sample("prepare-tool.json")["reply"]["result"];
    for (field, other, part) in [
        ("fonso", "agent_birch", "holder"),
        ("subject", "@example/plugin-notes", "subject"),
        ("tool", "read_note", "action"),
        ("computer", "0000000000000000000000000000000c", "computers"),
    ] {
        let mut asked = asked_rule();
        if field == "computer" {
            asked["place"]["this_computer"] = json!(other);
        } else {
            asked[field] = json!(other);
        }
        let (records, says) = c_rule_access(body, &asked);
        assert_eq!(
            says,
            json!({"only_no": {"why": {"contradiction": {"part": part}}}})
        );
        assert_eq!(
            c_sign(records, FILED).1,
            Err(json!({"not_offered": {"nothing_on": null}}))
        );
        unsafe { signed_kit_free_records(records) };
    }
}

#[test]
fn a_second_signed_row_cannot_be_hidden_behind_the_first() {
    use phone_signed_fakes::computer::{canonical, sha256};

    let mut body = rule_sample("prepare-tool.json")["reply"]["result"].take();
    let served = &mut body["records"][0];
    let decoded = |key| {
        let bytes = URL_SAFE_NO_PAD
            .decode(served[key].as_str().unwrap())
            .unwrap();
        serde_json::from_slice::<Value>(&bytes).unwrap()
    };
    let (mut record, mut payload) = (decoded("record_b64url"), decoded("payload_b64url"));
    let mut second = payload["rows"][0].clone();
    second["holder"]["agent_id"] = json!("agent_zinnia");
    payload["rows"].as_array_mut().unwrap().push(second);
    let payload = canonical(&payload);
    record["payload_digest"] = json!(sha256(&payload));
    served["record_b64url"] = json!(URL_SAFE_NO_PAD.encode(canonical(&record)));
    served["payload_b64url"] = json!(URL_SAFE_NO_PAD.encode(payload));
    let (records, says) = c_rule_access(&body, &asked_rule());
    assert_eq!(
        says,
        json!({"only_no": {"why": {"contradiction": {"part": "rows"}}}})
    );
    assert_eq!(
        c_sign(records, FILED).1,
        Err(json!({"not_offered": {"nothing_on": null}}))
    );
    unsafe { signed_kit_free_records(records) };
}

fn recorded(name: &str) -> Value {
    let folder =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/shared-permissions-writing-v1");
    serde_json::from_slice(&fs::read(folder.join(name)).unwrap()).unwrap()
}

fn prepared() -> Value {
    recorded("switch-prepare.json")["reply"]["result"].clone()
}

fn asked(fonso: &str, packages: &[&str]) -> Value {
    json!({
        "fonso": fonso, "packages": packages,
        "place": {
            "this_computer": STUDIO, "own_names": [],
            "fonsos": {"known": [{"agent_id": FONSO, "name": "Ada"}]},
        },
    })
}

fn c_access(replies: &[&[u8]], asked: &Value) -> (*mut Records, Result<Value, Value>) {
    let replies: Vec<Input> = replies.iter().map(|bytes| Input::of(bytes)).collect();
    let asked = asked.to_string();
    let (records, says) = reply(|reply| unsafe {
        signed_kit_plugin_access(
            replies.as_ptr(),
            replies.len(),
            asked.as_ptr(),
            asked.len(),
            reply,
        )
    });
    assert_eq!(records.is_null(), says.is_err());
    (records, says)
}

fn c_sign(records: *const Records, now_ms: i64) -> (*mut Signing, Result<Value, Value>) {
    let key = PublicKey::new(&public_key()).unwrap();
    let request = json!({"now_ms": now_ms, "clock": "phone", "key": key.fingerprint().as_str()});
    let request = request.to_string();
    reply(|reply| unsafe {
        signed_kit_sign_records(records, request.as_ptr(), request.len(), reply)
    })
}

fn c_publish(signing: *const Signing, says: &Value) -> Value {
    let bytes = STANDARD.decode(says["bytes"].as_str().unwrap()).unwrap();
    let request = json!({
        "signature": STANDARD.encode(sign(&bytes)), "public_key": STANDARD.encode(public_key()),
    });
    let request = request.to_string();
    reply(|reply| unsafe { signed_kit_publish(signing, request.as_ptr(), request.len(), reply) })
        .1
        .unwrap()
}

/// The recorded permission comes out as it was sent, but for the key and the signature. A plugin that only counts on this computer and
/// one whose reply can't be read stand beside it with their own answers.
#[test]
fn the_recorded_permission_comes_out_again() {
    let (notes, old) = (
        prepared().to_string(),
        recorded("switch-prepare-only-this-computer.json")["reply"]["result"].to_string(),
    );
    let replies = [old.as_bytes(), b"{", notes.as_bytes(), notes.as_bytes()];
    let packages = [OLD, "@example/plugin-cut", NOTES, "@example/plugin-mail"];
    let (records, says) = c_access(&replies, &asked(FONSO, &packages));
    let says = says.unwrap()["plugins"].clone();
    let all = says["all"].as_array().unwrap();
    let named: Vec<&Value> = all.iter().map(|its| &its["package"]).collect();
    assert_eq!(json!(named), json!(packages));
    assert_eq!(all[0]["access"], json!({"only_here": {}}));
    let why = json!({"only_no": {"why": {"unreadable": {"part": "records"}}}});
    assert_eq!(all[1]["access"], why);
    assert_eq!(
        all[2]["access"]["shared"]["grant"]["lines"][0]["text"],
        "Ada may read, and change things after asking you, with Notes (@example)."
    );
    // It's a permission for another plugin than the one that was asked about.
    let why = json!({"only_no": {"why": {"contradiction": {"part": "subject"}}}});
    assert_eq!(all[3]["access"], why);

    let time = json!({"now_ms": FILED, "clock": "phone"}).to_string();
    let open = reply(|reply| unsafe {
        signed_kit_records_timing(records, time.as_ptr(), time.len(), reply)
    });
    assert_eq!(open.1, Ok(json!({"state": "open", "by": "phone"})));
    let same = reply(|reply| unsafe { signed_kit_is_same_records(records, records, reply) }).1;
    assert_eq!(same, Ok(json!(true)));
    let (signing, bytes) = c_sign(records, FILED);
    unsafe { signed_kit_free_records(records) };
    let published = c_publish(signing, &bytes.unwrap());
    unsafe { signed_kit_free_signing(signing) };
    let [made] = &published["containers"].as_array().unwrap()[..] else {
        panic!("one permission")
    };
    assert!(made.as_str().unwrap().len() <= says["containers_size"].as_u64().unwrap() as usize);
    let sent = &recorded("switch-grant.json")["request"]["params"]["container_b64url"];
    let read = |container: &Value| -> Value {
        let bytes = URL_SAFE_NO_PAD.decode(container.as_str().unwrap());
        let mut read: Value = serde_json::from_slice(&bytes.unwrap()).unwrap();
        read["signer"].take();
        read["signature"].take();
        read
    };
    assert_eq!(read(made).to_string(), read(sent).to_string());
    let params: Value = serde_json::from_str(published["params"].as_str().unwrap()).unwrap();
    assert_eq!(
        params,
        json!({"containers_b64url": [made], "subject_names": prepared()["subject_names"]})
    );
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn nothing_shared_or_somebody_else_is_never_signed() {
    let old = json!({"records": [], "reason": "this_computer_only"}).to_string();
    let (records, says) = c_access(&[old.as_bytes()], &asked(FONSO, &[OLD]));
    assert_eq!(says.unwrap()["plugins"]["containers_size"], 0);
    let not_offered = Err(json!({"not_offered": {"nothing_on": null}}));
    assert_eq!(c_sign(records, FILED).1, not_offered);
    unsafe { signed_kit_free_records(records) };

    let notes = prepared().to_string();
    let other = asked("agent_0000000000000002", &[NOTES]);
    let (records, says) = c_access(&[notes.as_bytes()], &other);
    let why = json!({"only_no": {"why": {"contradiction": {"part": "holder"}}}});
    assert_eq!(says.unwrap()["plugins"]["all"][0]["access"], why);
    assert_eq!(c_sign(records, FILED).1, not_offered);
    unsafe { signed_kit_free_records(records) };
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn wrong_requests_and_broken_replies_are_refused_and_never_a_panic() {
    let nothing = |part: &str| Err(json!({"bad_request": {"part": part}}));
    let notes = prepared().to_string();
    let replies = [notes.as_bytes()];
    let good = asked(FONSO, &[NOTES]);
    assert_eq!(c_access(&[], &good).1, nothing("packages"));
    assert_eq!(c_access(&replies, &json!({})).1, nothing("request"));
    // The names in these replies come from a computer that somebody may have taken over.
    let mut judged = good.clone();
    judged["place"]["fonsos"] = json!("judged_by_app");
    assert_eq!(c_access(&replies, &judged).1, nothing("fonsos"));
    let text = good.to_string();
    let none = reply(|reply| unsafe {
        signed_kit_plugin_access(ptr::null(), 1, text.as_ptr(), text.len(), reply)
    });
    assert_eq!(none.1, nothing("packages"));
    for number in 0..400 {
        let mut changed = notes.clone().into_bytes();
        let at = changed.len() * number / 400;
        changed[at] = b"0Aa9-_"[number % 6];
        for one in [&changed[..], &notes.as_bytes()[..at]] {
            let (records, _) = c_access(&[one], &good);
            let (signing, says) = c_sign(records, FILED);
            if let Ok(says) = says {
                c_publish(signing, &says);
            }
            unsafe {
                signed_kit_free_signing(signing);
                signed_kit_free_records(records);
            }
        }
    }
    assert_eq!(ALIVE.get(), 0);
}
