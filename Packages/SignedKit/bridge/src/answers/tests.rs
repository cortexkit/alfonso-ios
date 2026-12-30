use std::{cell::Cell, collections::BTreeMap, path::Path, slice};

use base64::{Engine as _, engine::general_purpose::STANDARD};

use super::*;
use crate::signed_kit_free_reply;

const REAL: i64 = 10_000_000;
const VAULT: &str = "aabbcc";
const CARD: &str = "ddeeff";
const PARAMS: &str = " \n{\t\"large\" : 18446744073709551616123,\n \"signed\": \"\\u0041\\\"\\\\\", \"word\": \"é\"}\t";
const ANSWER: &str = "{  \"choiceId\":\"allow\", \"elicitationId\":\"card:fiction\", \"text\":\"\\/\\n\", \"n\":18446744073709551616123 }";
const GRANT: &str = r#"{"result":{"results":[{"request_id":"r1","outcome":"granted"}]}}"#;
const PRIVATE: &str = "private payload not for a panic hook";

thread_local! {
    static PANIC_NEXT: Cell<bool> = const { Cell::new(false) };
}

pub(super) fn check_decoded() {
    assert!(!PANIC_NEXT.replace(false), "{PRIVATE}");
}

fn c_reply(call: impl FnOnce(*mut Reply)) -> Value {
    let mut reply = Reply {
        bytes: ptr::null_mut(),
        len: 0,
    };
    call(&mut reply);
    assert!(!reply.bytes.is_null());
    // SAFETY: the C reply owns these bytes until it is freed.
    let bytes = unsafe { slice::from_raw_parts(reply.bytes, reply.len) }.to_vec();
    unsafe { signed_kit_free_reply(&mut reply) };
    serde_json::from_slice(&bytes).unwrap()
}

struct Wire(*mut RulesAnswers);

impl Wire {
    fn start(request: &str) -> (Self, Value) {
        let mut handle = ptr::null_mut();
        let reply = c_reply(|reply| unsafe {
            handle = answers_start(request.as_ptr(), request.len(), reply)
        });
        (Self(handle), reply)
    }

    /// Has heard nothing yet of what the storage holds.
    fn started() -> Self {
        let (wire, reply) = Self::start(&json!({"now": now(0)}).to_string());
        assert!(!wire.0.is_null());
        assert_eq!(reply, json!({"ok":{"actions":[],"wake_at":null}}));
        wire
    }

    fn new(at: i64) -> Self {
        let (wire, reply) = Self::start(&json!({"now": now(at)}).to_string());
        assert!(!wire.0.is_null());
        assert_eq!(reply, json!({"ok":{"actions":[],"wake_at":null}}));
        assert!(actions(&wire.event(at, records_found([]))).is_empty());
        wire
    }

    fn request(&self, request: &str) -> Value {
        c_reply(|reply| unsafe { answers_handle(self.0, request.as_ptr(), request.len(), reply) })
    }

    fn event(&self, at: i64, event: Value) -> Value {
        self.request(&json!({"now": now(at), "event": event}).to_string())
    }

    fn connected() -> Self {
        let wire = Self::new(0);
        assert!(actions(&wire.event(0, found_vaults([]))).is_empty());
        for computer in [VAULT, CARD] {
            assert!(actions(&wire.event(0, session("session_up", computer))).is_empty());
        }
        wire
    }
}

impl Drop for Wire {
    fn drop(&mut self) {
        unsafe { answers_free(self.0) }
    }
}

fn now(at: i64) -> Value {
    json!({"steady": at, "real": REAL + at})
}

fn card() -> Value {
    json!({"computer": CARD, "id": "card:fiction", "round": 2})
}

fn yes(
    key: u64,
    all_or_nothing: bool,
    requests: &[&str],
    params: &str,
    may_have_begun: bool,
) -> Value {
    json!({"yes": {"key": key, "may_have_begun": may_have_begun, "yes": {
        "card": card(), "vault": VAULT, "call": "secret_approve", "params": params,
        "requests": requests, "all_or_nothing": all_or_nothing, "answer": ANSWER, "tapped": 0, "until": REAL + 900_000,
    }}})
}

fn submitted() -> Value {
    yes(71, false, &["r1"], PARAMS, false)
}

fn stored() -> Value {
    json!({"stored": {"key": {"yes": {"key": 71}}}})
}

fn deleted() -> Value {
    json!({"deleted": {"key": {"vault": {"card": card()}}}})
}

fn found_vaults<const N: usize>(lines: [Value; N]) -> Value {
    json!({"yes_found": {"lines": lines.as_slice()}})
}

fn found_card(line: Value) -> Value {
    json!({"card_found": {"line": line}})
}

fn session(event: &str, computer: &str) -> Value {
    json!({event: {"computer": computer}})
}

fn ran(body: &str) -> Value {
    json!({"ran": {"answer": {"body": {"body": STANDARD.encode(body)}}}})
}

fn refused(code: &str, detail: Option<&[u8]>, message: Option<&str>) -> Value {
    json!({"ran": {"answer": {"refused": {"code": code, "detail": detail.map(|bytes| STANDARD.encode(bytes)), "message": message}}}})
}

fn ended(change: u64, outcome: Value) -> Value {
    json!({"ended": {"change": change, "outcome": outcome}})
}

fn tick() -> Value {
    json!({"tick": {}})
}

fn bad(part: &str) -> Value {
    json!({"refused": {"bad_request": {"part": part}}})
}

fn actions(reply: &Value) -> &[Value] {
    reply["ok"]["actions"].as_array().unwrap().as_slice()
}

fn names(reply: &Value) -> Vec<&str> {
    actions(reply)
        .iter()
        .map(|action| {
            let fields = action.as_object().unwrap();
            assert_eq!(fields.len(), 1);
            fields.keys().next().unwrap().as_str()
        })
        .collect()
}

fn sent(
    reply: &Value,
    computer: &str,
    service: &str,
    operation: &str,
    params: &str,
    time: i64,
) -> u64 {
    let mut sends = actions(reply)
        .iter()
        .filter_map(|action| action.get("send"));
    let send = sends.next().unwrap();
    assert!(sends.next().is_none());
    assert_eq!(
        send["call"],
        json!({"computer": computer, "service": service, "operation": operation, "params": params})
    );
    assert_eq!(send["time"], time);
    send["change"].as_u64().unwrap()
}

fn to_vault(reply: &Value, params: &str) -> u64 {
    sent(reply, VAULT, "claustrum", "secret.approve", params, 20_000)
}

fn to_card(reply: &Value) -> u64 {
    sent(reply, CARD, "cingulate", "consent.answer", ANSWER, 30_000)
}

fn stage(reply: &Value, name: &str, fields: Value) {
    let action = actions(reply)
        .iter()
        .find_map(|action| action.get("vault"))
        .unwrap();
    assert_eq!(action["card"], card());
    assert_eq!(action["stage"], json!({name: fields}));
}

fn telling(wire: &Wire, change: u64, at: i64) -> Value {
    let reply = wire.event(at, ended(change, ran(GRANT)));
    assert_eq!(names(&reply), ["store", "vault", "delete", "send"]);
    stage(&reply, "telling", json!({}));
    reply
}

fn heard(wire: &Wire, change: u64, at: i64, left_out: Value) -> Value {
    let reply = wire.event(at, ended(change, ran(r#"{"ok":true}"#)));
    assert_eq!(names(&reply), ["card_heard", "card_finished", "vault"]);
    assert_eq!(actions(&reply)[0]["card_heard"]["computer"], CARD);
    assert_eq!(
        actions(&reply)[1]["card_finished"]["end"],
        json!({"done": {}})
    );
    stage(
        &reply,
        "allowed",
        json!({"left_out": left_out, "heard": true}),
    );
    reply
}

#[test]
fn stored_vault_then_card_preserves_all_text_and_action_order() {
    let wire = Wire::connected();
    let writing = wire.event(0, submitted());
    assert_eq!(names(&writing), ["store"]);
    let line = &actions(&writing)[0]["store"]["line"]["yes"]["line"];
    assert_eq!(line["card"], card());
    assert_eq!(line["vault"], VAULT);
    let saved: Value = serde_json::from_str(line["content"].as_str().unwrap()).unwrap();
    let inner: Value = serde_json::from_str(saved["line"]["content"].as_str().unwrap()).unwrap();
    assert_eq!(saved["version"], 1);
    assert_eq!(inner["params"], PARAMS);
    assert_eq!(inner["answer"], ANSWER);
    let asking = wire.event(1, stored());
    assert_eq!(names(&asking), ["vault", "receipt", "send"]);
    stage(&asking, "asking", json!({}));
    assert_eq!(
        actions(&asking)[1]["receipt"],
        json!({"key": 71, "receipt": {"kept": {}}})
    );
    assert_eq!(asking["ok"]["wake_at"], 100_000);
    let telling = telling(&wire, to_vault(&asking, PARAMS), 2);
    let line = &actions(&telling)[0]["store"]["line"]["card"]["line"];
    let saved: Value = serde_json::from_str(line["content"].as_str().unwrap()).unwrap();
    assert_eq!(saved["version"], 1);
    assert_eq!(saved["line"]["answer"], ANSWER);
    assert!(actions(&wire.event(3, deleted())).is_empty());
    let heard = heard(&wire, to_card(&telling), 4, json!([]));
    assert_eq!(actions(&heard)[1]["card_finished"]["line"], *line);
}

#[test]
fn a_lost_vault_reply_retries_the_same_bytes_under_a_new_change_number() {
    let wire = Wire::connected();
    wire.event(0, submitted());
    let first = to_vault(&wire.event(1, stored()), PARAMS);
    let lost = wire.event(2, ended(first, json!({"unknown": {}})));
    assert_eq!(names(&lost), ["vault"]);
    stage(&lost, "unsure", json!({}));
    assert_eq!(lost["ok"]["wake_at"], 1_002);
    assert!(actions(&wire.event(1_001, tick())).is_empty());
    let retry = to_vault(&wire.event(1_002, tick()), PARAMS);
    assert_ne!(first, retry);
    let outcome = ran(GRANT);
    let stale = wire.event(1_003, ended(first, outcome.clone()));
    assert_eq!(
        actions(&stale),
        &[json!({"not_mine": {"change": first, "outcome": outcome}})]
    );
    assert_eq!(to_card(&telling(&wire, retry, 1_004)), retry + 1);
}

#[test]
fn a_partial_grant_only_reaches_a_card_that_does_not_need_every_request() {
    let left_out = json!([{"request": "r2", "code": "pairing_revoked"}]);
    for all in [true, false] {
        let wire = Wire::connected();
        wire.event(0, yes(71, all, &["r1", "r2"], PARAMS, false));
        let change = to_vault(&wire.event(1, stored()), PARAMS);
        let partial = ran(
            r#"{"results":[{"request_id":"r2","outcome":"refused","code":"pairing_revoked"},{"request_id":"r1","outcome":"granted"}]}"#,
        );
        let reply = wire.event(2, ended(change, partial));
        if all {
            assert_eq!(names(&reply), ["delete"]);
            let over = wire.event(3, deleted());
            assert_eq!(names(&over), ["vault"]);
            stage(
                &over,
                "not_allowed",
                json!({"granted": ["r1"], "refused": left_out}),
            );
        } else {
            assert_eq!(names(&reply), ["store", "vault", "delete", "send"]);
            heard(&wire, to_card(&reply), 3, left_out.clone());
        }
    }
}

#[test]
fn a_refusal_is_final_only_if_it_settles_any_earlier_attempt() {
    let wire = Wire::connected();
    wire.event(0, submitted());
    let change = to_vault(&wire.event(1, stored()), PARAMS);
    let refusal = refused("phone_not_attested", Some(PARAMS.as_bytes()), Some(PRIVATE));
    let reply = wire.event(2, ended(change, refusal.clone()));
    assert_eq!(names(&reply), ["delete"]);
    assert!(!reply.to_string().contains(PRIVATE));
    let over = wire.event(3, deleted());
    stage(&over, "refused", json!({"code": "phone_not_attested"}));
    let unknown = wire.event(4, ended(change, refusal.clone()));
    assert_eq!(
        actions(&unknown),
        &[json!({"not_mine": {"change": change, "outcome": refusal}})]
    );
    let detail = actions(&unknown)[0]["not_mine"]["outcome"]["ran"]["answer"]["refused"]["detail"]
        .as_str()
        .unwrap();
    assert_eq!(STANDARD.decode(detail).unwrap(), PARAMS.as_bytes());

    let wire = Wire::connected();
    wire.event(0, submitted());
    let change = to_vault(&wire.event(1, stored()), PARAMS);
    wire.event(2, ended(change, json!({"left_out": {}})));
    let retry = to_vault(&wire.event(1_002, tick()), PARAMS);
    let over = wire.event(1_003, ended(retry, refusal));
    assert_eq!(names(&over), ["vault"]);
    stage(&over, "may_be_allowed", json!({}));
    assert_eq!(
        actions(&over)[0]["vault"]["said"],
        json!({"code": {"code": "phone_not_attested"}})
    );
}

#[test]
fn a_relaunch_at_every_delivery_step_keeps_one_envelope_and_one_grant() {
    for point in 0..=7 {
        let old = Wire::connected();
        let submitted_reply = old.event(0, submitted());
        let vault_line = actions(&submitted_reply)[0]["store"]["line"]["yes"]["line"].clone();

        let mut vault_line = (point >= 1).then_some(vault_line);
        let first = (point >= 2).then(|| to_vault(&old.event(1, stored()), PARAMS));
        let grant = (point >= 3).then(|| telling(&old, first.unwrap(), 2));
        let mut card_line = (point >= 4)
            .then(|| actions(grant.as_ref().unwrap())[0]["store"]["line"]["card"]["line"].clone());
        if point >= 5 {
            assert!(actions(&old.event(3, deleted())).is_empty());
            vault_line = None;
        }
        if point >= 6 {
            heard(&old, to_card(grant.as_ref().unwrap()), 4, json!([]));
        }
        if point == 7 {
            card_line = None;
        }
        drop(old);

        let restored = Wire::new(10);
        let has_card = card_line.is_some();
        if let Some(line) = card_line {
            let reply = restored.event(10, found_card(line));
            assert_eq!(names(&reply), ["vault"], "checkpoint {point}");
            stage(&reply, "telling", json!({}));
        }
        let found = restored.event(
            10,
            match vault_line {
                Some(line) => found_vaults([line]),
                None => found_vaults([]),
            },
        );
        match point {
            1..=3 => {
                assert_eq!(names(&found), ["vault"], "checkpoint {point}");
                stage(&found, "unsure", json!({}));
            }
            4 => assert_eq!(names(&found), ["delete"]),
            _ => assert!(actions(&found).is_empty()),
        }

        if (1..=6).contains(&point) {
            // Even another press for the card with a different envelope cannot replace pending or granted work.
            let duplicate =
                restored.event(11, yes(99, false, &["r1"], "different envelope", false));
            assert_eq!(
                actions(&duplicate),
                &[json!({"receipt": {"key": 99, "receipt": {"not_sent": {}}}})],
                "checkpoint {point}"
            );
        } else {
            // Without a line, a caller retrying the original submission still has to say it may have begun.
            let retry = restored.event(11, yes(71, false, &["r1"], PARAMS, true));
            assert_eq!(
                actions(&retry),
                &[json!({"receipt": {"key": 71, "receipt": {"not_sent": {}}}})],
                "checkpoint {point}"
            );
        }

        let vault = restored.event(12, session("session_up", VAULT));
        let card = restored.event(13, session("session_up", CARD));
        let next = if has_card {
            assert!(actions(&vault).is_empty());
            Some(to_card(&card))
        } else if (1..=3).contains(&point) {
            assert!(actions(&card).is_empty());
            Some(to_card(&telling(&restored, to_vault(&vault, PARAMS), 14)))
        } else {
            assert!(actions(&vault).is_empty() && actions(&card).is_empty());
            None
        };
        if let Some(next) = next {
            heard(&restored, next, 15, json!([]));
        }
    }
}

#[test]
fn unpairing_the_card_computer_does_not_change_the_vault_destination_or_result() {
    let wire = Wire::connected();
    wire.event(0, submitted());
    let change = to_vault(&wire.event(1, stored()), PARAMS);
    assert!(actions(&wire.event(2, session("session_down", CARD))).is_empty());
    assert!(actions(&wire.event(3, session("unpaired", CARD))).is_empty());
    let reply = wire.event(4, ended(change, ran(GRANT)));
    assert_eq!(names(&reply), ["delete", "vault"]);
    assert_eq!(actions(&reply)[0]["delete"]["key"]["vault"]["card"], card());
    stage(&reply, "allowed", json!({"left_out": [], "heard": false}));
    let card_returns = wire.event(5, session("session_up", CARD));
    assert!(actions(&card_returns).is_empty());
}

#[test]
fn unreadable_requests_are_refused_without_advancing_the_machine() {
    let (wire, reply) = Wire::start(r#"{"now":{"steady":0,"real":0},"secret":0}"#);
    assert!(wire.0.is_null());
    assert_eq!(reply, bad("request"));
    let wire = Wire::connected();
    wire.event(0, submitted());
    for (event, part) in [
        (
            json!({"stored": {"key": {"yes": {"key": 71}}, PRIVATE: "foo"}}),
            "event",
        ),
        (json!({PRIVATE: {}}), "event"),
        (json!({"tick": []}), "event"),
        (
            json!({"tick": {}, "stored": {"key": {"yes": {"key": 71}}}}),
            "event",
        ),
        (
            json!({"ended": {"change": 0, "outcome": {"ran": {"answer": {"refused": {"code": "x", "detail": null}}}}}}),
            "event",
        ),
        (
            json!({"ended": {"change": 0, "outcome": {"ran": {"answer": {"body": {"body": "bad base64"}}}}}}),
            "event",
        ),
    ] {
        let reply = wire.event(999_999, event);
        assert_eq!(reply, bad(part));
        assert!(!reply.to_string().contains(PRIVATE));
    }
    assert_eq!(
        wire.request(r#"{"now":[0,1],"event":{"tick":{}}}"#),
        bad("now")
    );
    assert_eq!(
        wire.request(r#"{"now":{"steady":0,"real":0,"real":1},"event":{"tick":{}}}"#),
        bad("now")
    );
    to_vault(&wire.event(1, stored()), PARAMS);
}

#[test]
fn unreadable_vault_text_still_guards_the_card_and_never_goes_out() {
    let old = Wire::connected();
    let writing = old.event(0, submitted());
    let kept = &actions(&writing)[0]["store"]["line"]["yes"]["line"];
    let mut unknown_version: Value =
        serde_json::from_str(kept["content"].as_str().unwrap()).unwrap();
    unknown_version["version"] = json!(2);
    for content in [String::new(), "{broken".into(), unknown_version.to_string()] {
        let wire = Wire::new(0);
        wire.event(0, session("session_up", VAULT));
        let reply = wire.event(
            1,
            found_vaults([json!({"card": card(), "vault": VAULT, "content": content})]),
        );
        assert_eq!(names(&reply), ["vault", "delete"]);
        stage(&reply, "may_be_allowed", json!({}));
        assert_eq!(
            actions(&reply)[0]["vault"]["said"],
            json!({"unreadable": {}})
        );
        let duplicate = wire.event(2, yes(99, false, &["r1"], "different envelope", false));
        assert_eq!(
            actions(&duplicate),
            &[json!({"receipt": {"key": 99, "receipt": {"not_sent": {}}}})]
        );
    }
}

#[test]
fn unreadable_card_text_is_refused_and_the_vault_line_can_still_recover() {
    let old = Wire::connected();
    let writing = old.event(0, submitted());
    let vault = &actions(&writing)[0]["store"]["line"]["yes"]["line"];
    let grant = telling(&old, to_vault(&old.event(1, stored()), PARAMS), 2);
    let kept = &actions(&grant)[0]["store"]["line"]["card"]["line"];
    let mut misrouted = kept.clone();
    misrouted["card"]["round"] = json!(3);

    let wire = Wire::new(3);
    for line in [json!({"card": card(), "content": "{broken"}), misrouted] {
        assert_eq!(wire.event(90_000, found_card(line)), bad("card_line"));
    }
    let restored = wire.event(4, found_vaults([vault.clone()]));
    assert_eq!(names(&restored), ["vault"]);
    stage(&restored, "unsure", json!({}));
    let change = to_vault(&wire.event(5, session("session_up", VAULT)), PARAMS);
    assert!(actions(&wire.event(6, session("session_up", CARD))).is_empty());
    to_card(&telling(&wire, change, 7));
}

fn records() -> Value {
    json!({"records": {"computer": VAULT, "ids": ["r-one", "r-two"], "params": PARAMS, "about": "{\"kind\":\"confirm\"}", "until": REAL + 900_000}})
}

fn records_stored() -> Value {
    json!({"stored": {"key": {"records": {"computer": VAULT, "key": "r-one r-two"}}}})
}

fn records_found<const N: usize>(lines: [Value; N]) -> Value {
    json!({"records_found": {"lines": lines.as_slice()}})
}

fn to_publish(reply: &Value) -> u64 {
    let send = &actions(reply).last().unwrap()["send"];
    assert_eq!(
        send["call"],
        json!({"computer": VAULT, "service": "cingulate", "operation": "fleet.record_publish", "params": PARAMS})
    );
    send["change"].as_u64().unwrap()
}

fn records_state(reply: &Value, state: Value) {
    let said = actions(reply).iter().find_map(|one| one.get("records"));
    assert_eq!(
        said,
        Some(
            &json!({"computer": VAULT, "key": "r-one r-two", "about": "{\"kind\":\"confirm\"}", "state": state})
        )
    );
}

const TAKEN: &str =
    r#"{"records":[{"id":"r-one","state":"queued"},{"id":"r-two","state":"queued"}]}"#;

#[test]
fn signed_records_leave_once_their_line_is_kept_and_go_when_they_are_taken() {
    let wire = Wire::connected();
    let written = wire.event(0, records());
    assert_eq!(names(&written), ["store"]);
    let kept = &actions(&written)[0]["store"];
    assert_eq!(
        kept["key"],
        json!({"records": {"computer": VAULT, "key": "r-one r-two"}})
    );
    assert_eq!(kept["line"]["records"]["line"]["computer"], VAULT);

    let sent = wire.event(1, records_stored());
    records_state(&sent, json!({"under_way": {}}));
    let taken = wire.event(2, ended(to_publish(&sent), ran(TAKEN)));
    assert_eq!(names(&taken), ["delete", "records"]);
    records_state(&taken, json!({"taken": {}}));
}

#[test]
fn records_from_before_a_start_go_again_with_the_same_bytes() {
    let old = Wire::connected();
    let line = actions(&old.event(0, records()))[0]["store"]["line"]["records"]["line"].clone();
    old.event(1, records_stored());

    // Another handle gives the computers other numbers.
    let wire = Wire::started();
    assert!(actions(&wire.event(5, found_vaults([]))).is_empty());
    assert!(actions(&wire.event(5, session("session_up", CARD))).is_empty());
    records_state(&wire.event(5, records_found([line])), json!({"unsure": {}}));
    let again = wire.event(6, session("session_up", VAULT));
    let refused = wire.event(
        7,
        ended(
            to_publish(&again),
            refused("elicitation_request_conflict", None, None),
        ),
    );
    records_state(
        &refused,
        json!({"refused": {"code": "elicitation_request_conflict"}}),
    );
}

#[test]
fn a_records_line_that_cannot_be_read_or_belongs_elsewhere_is_deleted() {
    let old = Wire::connected();
    let line = actions(&old.event(0, records()))[0]["store"]["line"]["records"]["line"].clone();
    let mut elsewhere = line.clone();
    elsewhere["computer"] = json!(CARD);
    let mut broken = line;
    broken["content"] = json!("{broken");
    for line in [elsewhere, broken] {
        let wire = Wire::started();
        assert_eq!(names(&wire.event(0, records_found([line]))), ["delete"]);
    }
}

#[test]
fn a_lock_does_not_cross_the_wire() {
    let wire = Wire::new(0);
    assert_eq!(wire.event(0, json!({"locked": {}})), bad("event"));
}

#[test]
fn a_panic_refuses_the_turn_and_poisons_the_handle() {
    let wire = Wire::connected();
    PANIC_NEXT.set(true);
    let panicked = wire.event(0, tick());
    assert_eq!(panicked, json!({"refused": {"panicked": {}}}));
    assert_eq!(wire.request("{broken"), json!({"refused": {"ended": {}}}));
    assert_eq!(
        wire.event(1, submitted()),
        json!({"refused": {"ended": {}}})
    );
}

#[test]
fn the_recorded_vault_answers_settle_the_same_way_through_json() {
    let recorded = phone_signed_fakes::sample("secret-approve-digests-v1/cases.json");
    let mut seen = BTreeMap::new();
    for case in recorded["cases"].as_array().unwrap() {
        let name = case["case"].as_str().unwrap();
        let (_, what) = name.split_once('.').unwrap();
        let params = case["request"]["params"].to_string();
        let reply = &case["reply"];
        let request = reply["result"]["results"][0]["request_id"]
            .as_str()
            .unwrap_or("r1");
        let wire = Wire::connected();
        wire.event(0, yes(71, true, &[request], &params, false));
        let change = to_vault(&wire.event(1, stored()), &params);
        let transport_refused = case["reply_frame_type"] == "error";
        let outcome = if transport_refused {
            refused(reply["code"].as_str().unwrap(), None, None)
        } else {
            ran(&reply.to_string())
        };
        let reply = wire.event(2, ended(change, outcome));
        if what.starts_with("list_of_") && what != "list_of_1" {
            assert_eq!(
                names(&reply),
                ["store", "vault", "delete", "send"],
                "{name}"
            );
            stage(&reply, "telling", json!({}));
            *seen.entry("telling").or_insert(0) += 1;
            continue;
        }
        assert_eq!(names(&reply), ["delete"], "{name}");
        let over = wire.event(3, deleted());
        let (kind, fields, coverage) = match (what, transport_refused) {
            ("removed_key", _) => (
                "not_allowed",
                json!({"granted": [], "refused": [{"request": request, "code": "pairing_revoked"}]}),
                "removed_key",
            ),
            (_, true) => (
                "refused",
                json!({"code": "invalid_params"}),
                "invalid_params",
            ),
            (_, false) => (
                "refused",
                json!({"code": "approval_invalid"}),
                "approval_invalid",
            ),
        };
        assert_eq!(names(&over), ["vault"], "{name}");
        stage(&over, kind, fields);
        *seen.entry(coverage).or_insert(0) += 1;
    }
    assert_eq!(seen["telling"], 9);
    assert_eq!(seen.len(), 4, "{seen:?}");
}

#[test]
fn an_access_approval_registers_and_reuses_the_original_call() {
    let wire = Wire::connected();
    let mut event = submitted();
    event["yes"]["yes"]["call"] = json!("access_approve");
    wire.event(0, event);
    let send = wire.event(1, stored());
    let first = sent(&send, VAULT, "claustrum", "access.approve", PARAMS, 20_000);
    let registration = wire.event(2, ended(first, refused("phone_not_registered", None, None)));
    assert_eq!(
        actions(&registration),
        &[json!({"register": {"computer": VAULT}})]
    );
    let send = wire.event(3, session("registered", VAULT));
    let retry = sent(&send, VAULT, "claustrum", "access.approve", PARAMS, 20_000);
    assert_ne!(first, retry);
    let granted = wire.event(
        4,
        ended(retry, ran(r#"{"state":"approved","request_id":"r1"}"#)),
    );
    stage(&granted, "telling", json!({}));
    to_card(&granted);
}

#[test]
fn shared_answers_replies_match_fixture() {
    let wire = Wire::connected();
    let writing = wire.event(0, submitted());
    let asking = wire.event(1, stored());
    let first = to_vault(&asking, PARAMS);
    let registration = wire.event(2, ended(first, refused("phone_not_registered", None, None)));
    let retry = wire.event(3, session("registered", VAULT));
    let granting = telling(&wire, to_vault(&retry, PARAMS), 4);
    let heard = heard(&wire, to_card(&granting), 5, json!([]));
    let not_mine = wire.event(6, ended(first, refused("example", Some(b"{}"), None)));

    let mut fixture = BTreeMap::new();
    for reply in [
        &writing,
        &asking,
        &registration,
        &granting,
        &heard,
        &not_mine,
    ] {
        for name in names(reply) {
            fixture.entry(name).or_insert(reply);
        }
    }
    assert_eq!(
        fixture.keys().copied().collect::<Vec<_>>(),
        [
            "card_finished",
            "card_heard",
            "delete",
            "not_mine",
            "receipt",
            "register",
            "send",
            "store",
            "vault",
        ]
    );
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/answers/replies.json");
    let expected = serde_json::to_string_pretty(&fixture).unwrap() + "\n";
    if std::env::var_os("WRITE_APPROVAL_FIXTURES").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, expected).unwrap();
    } else {
        assert!(
            std::fs::read_to_string(path).is_ok_and(|found| found == expected),
            "bridge replies changed; review and regenerate with WRITE_APPROVAL_FIXTURES=1"
        );
    }
}
