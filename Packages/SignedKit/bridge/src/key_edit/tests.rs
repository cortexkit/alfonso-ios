use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Value, json};

use super::*;
use crate::rules_handle::tests::{Core, sample};

const MEMBER: &str = "fed-computer:9a2db2e23f1504cd056606553ac049c5";
const INCARNATION: &str = "0123456789abcdef0123456789abcdef";

fn recording(name: &str) -> Value {
    sample(&format!("secret-edit-v1-pretag/{name}.json"))
}

fn start(name: &str, host: &str) -> Core<RulesKeyEdit> {
    let (mut core, _) = Core::new(
        json!({"name": name, "member_id": MEMBER, "computer": "Studio"})
            .to_string()
            .as_bytes(),
        rules_key_edit_new,
        rules_key_edit_handle,
        rules_key_edit_ask,
        rules_key_edit_free,
    );
    core.handle(json!({"access": {"connected": true, "changes": "allowed"}}));
    read(
        &mut core,
        &json!({"name": name, "kind": "agent_api_key", "host": host,
        "location": "authorization_bearer", "incarnation": INCARNATION, "revision": 1, "state": "active"}),
    );
    core
}

fn bytes(body: &Value) -> String {
    STANDARD.encode(body.to_string().as_bytes())
}

fn decoded(value: &Value) -> Value {
    serde_json::from_slice(&STANDARD.decode(value.as_str().unwrap()).unwrap()).unwrap()
}

fn read(core: &mut Core<RulesKeyEdit>, row: &Value) {
    let id = core.handle(json!({"begin_read": {}}))["reading"].clone();
    core.handle(
        json!({"read": {"id": id, "reading": {"row": {"body": bytes(row)}}, "rule_ports": true}}),
    );
}

fn page(core: &mut Core<RulesKeyEdit>) -> Value {
    core.ask(json!({"page": {"languages": ["en"]}}))
}

fn press(core: &mut Core<RulesKeyEdit>, part: &str, last: u8) -> Value {
    core.handle(json!({"press": {"part": part, "unix_ms": 1469922850259_u64,
        "random": [214, 118, 76, 97, 239, 185, 147, 2, 189, last]}}))["actions"]
        .clone()
}

fn answer(core: &mut Core<RulesKeyEdit>, action: &Value, outcome: Value) -> Value {
    core.handle(json!({"ended": {"attempt": action["attempt"], "answer": outcome}}))["actions"]
        .clone()
}

fn replace(core: &mut Core<RulesKeyEdit>) -> Value {
    core.handle(json!({"open_replace": {}}));
    core.handle(json!({"key_changed": {"looked": "fine"}}));
    press(core, "key", 95)[0]["key"].clone()
}

#[test]
fn websites_saved_with_the_recorded_body() {
    let mut core = start("deploy-key", "old.example");
    let recorded = recording("phone-scope");
    core.handle(json!({"website_changed": {"field": 0, "text": "x.test/reports"}}));
    let action = &press(&mut core, "websites", 91)[0]["websites"];
    assert_eq!(action["method"], recorded["method"]);
    assert_eq!(decoded(&action["body"]), recorded["params"]);
    assert_eq!(
        core.ask(json!({"may_dispatch": {"attempt": action["attempt"]}})),
        true
    );
    assert_eq!(
        answer(
            &mut core,
            action,
            json!({"answered": {"body": bytes(&recorded["result"])}})
        ),
        json!([{"forget_key": {}}, {"forget_sealed": {}}, {"read_again": {}}])
    );
    assert_eq!(page(&mut core)["save_websites"]["last_try"], "done");
}

#[test]
fn replacement_uses_the_recorded_fields_and_forgets_all_input() {
    let mut core = start("deploy-key", "x.test");
    let recorded = recording("phone-value");
    let action = replace(&mut core);
    let mut expected = recorded["params"].clone();
    let fields = expected.as_object_mut().unwrap();
    for field in ["enc_b64url", "ciphertext_b64url", "replaces"] {
        fields.shift_remove(field);
    }
    assert_eq!(decoded(&action["fields"]), expected);
    assert_eq!(decoded(&action["replaces"]), recorded["params"]["replaces"]);
    assert_eq!(action["method"], recorded["method"]);
    assert_eq!(action["seal"], "anew");
    assert_eq!(
        answer(
            &mut core,
            &action,
            json!({"answered": {"body": bytes(&recorded["result"])}})
        ),
        json!([{"forget_key": {}}, {"forget_sealed": {}}, {"read_again": {}}])
    );
    assert_eq!(page(&mut core)["replace_open"], false);
}

#[test]
fn a_changed_row_keeps_the_draft_with_or_without_a_row_in_the_reply() {
    for fixture in ["desktop-mark-changed", "desktop-row-lost"] {
        let mut core = start("operations-key", "old.example");
        let action = replace(&mut core);
        let recorded = recording(fixture);
        let turn = answer(
            &mut core,
            &action,
            json!({"answered": {"body": bytes(&recorded["result"])}}),
        );
        assert_eq!(turn[0], json!({"forget_sealed": {}}));
        if fixture == "desktop-row-lost" {
            assert_eq!(turn[1], json!({"read_again": {}}));
            let row = recording("desktop-mark-changed")["result"]["error"]["row"].clone();
            read(&mut core, &row);
        }
        let page = page(&mut core);
        assert_eq!(page["replace_key"]["last_try"], "changed");
        assert_eq!(page["current_websites"], json!(["x.test"]));
        assert!(page["replace_key"]["blocked"].is_null());
        let next = &press(&mut core, "key", 96)[0]["key"];
        assert_ne!(next["id"], action["id"]);
        assert_eq!(next["seal"], "anew");
    }
}

#[test]
fn lost_or_unreadable_answer_retries_only_on_press_with_the_same_seal() {
    for end in [
        json!({"lost": {}}),
        json!({"answered": {"body": STANDARD.encode(b"not JSON")}}),
    ] {
        let mut core = start("deploy-key", "x.test");
        let old = replace(&mut core);
        assert_eq!(answer(&mut core, &old, end), json!([{"read_again": {}}]));
        assert_eq!(page(&mut core)["replace_key"]["last_try"], "unclear");
        let new = &press(&mut core, "key", 96)[0]["key"];
        assert_ne!(new["attempt"], old["attempt"]);
        for field in ["id", "fields", "replaces", "aad"] {
            assert_eq!(new[field], old[field]);
        }
        assert_eq!(new["seal"], "the_same_bytes");
    }
}

#[test]
fn rejects_unknown_numbers_and_malformed_requests_without_echoing_values() {
    let mut core = start("deploy-key", "x.test");
    let action = replace(&mut core);
    let result = core.send(json!({"ended": {"attempt": 9999, "answer": {"not_sent": {}}}}));
    assert_eq!(
        result,
        json!({"refused": {"bad_request": {"part": "attempt"}}})
    );
    let result =
        core.send(json!({"read": {"id": 9999, "reading": {"gone": {}}, "rule_ports": false}}));
    assert_eq!(
        result,
        json!({"refused": {"bad_request": {"part": "reading"}}})
    );
    assert_eq!(
        core.raw(br#"{"key_changed":{"looked":"private-draft","input":"never-repeat-this"}}"#),
        json!({"refused": {"bad_request": {"part": "request"}}})
    );
    assert_eq!(
        core.ask(json!({"may_dispatch": {"attempt": action["attempt"]}})),
        true
    );
}

#[test]
fn look_returns_every_judgment_without_a_reply_buffer() {
    let check =
        |bytes: &[u8], kind| unsafe { rules_key_edit_look(bytes.as_ptr(), bytes.len(), kind) };
    assert_eq!(check(b" \t", 0), 0);
    assert_eq!(check(b" a-usable-example-credential-1234\n", 0), 1);
    assert_eq!(check("a-usable-éxample-credential-1234".as_bytes(), 0), 2);
    assert_eq!(check(b"short", 0), 3);
    assert_eq!(check(b"{{ck-secret:example}}", 0), 4);
    assert_eq!(check(&[0xFF], 1), 5);
    assert_eq!(check(&[b'x'; 1025], 1), 6);
    assert_eq!(check(b" \t", 1), 1);
}
