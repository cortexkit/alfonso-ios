//! Every recorded answer goes through the C calls, as the app hands it over.

use std::{fs, path::Path, ptr, slice};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Value, json};

use super::*;
use crate::signed_kit_free_reply;

struct Wire(*mut RulesWorker);

impl Wire {
    fn new() -> Self {
        let worker = rules_worker_new();
        assert!(!worker.is_null());
        Self(worker)
    }

    fn raw(&self, request: &str) -> Value {
        let mut reply = Reply {
            bytes: ptr::null_mut(),
            len: 0,
        };
        // SAFETY: the handle is alive, and the reply is read before it's freed.
        unsafe {
            rules_worker_handle(self.0, request.as_ptr(), request.len(), &mut reply);
            let says = serde_json::from_slice(slice::from_raw_parts(reply.bytes, reply.len));
            signed_kit_free_reply(&mut reply);
            says.unwrap()
        }
    }

    fn at(&self, now: i64, event: Value) -> Value {
        let says = self.raw(&json!({"now": now, "event": event}).to_string());
        says.get("ok")
            .unwrap_or_else(|| panic!("{event}: {says}"))
            .clone()
    }

    /// A card for this execution whose computer offers the controls, and the number of its first reading.
    fn open(execution: &str) -> (Self, u64) {
        let wire = Self::new();
        wire.at(
            0,
            json!({"row": {"execution": execution, "reserves": true}}),
        );
        let says = wire.at(0, json!({"link": {"capable": true, "online": true, "new_session": true, "only_looks": false}}));
        assert_eq!(says["view"]["reserves"], true);
        assert_eq!(says["orders"][0]["ask"]["execution"], execution);
        let number = says["orders"][0]["ask"]["number"].as_u64().unwrap();
        (wire, number)
    }

    fn answered(&self, now: i64, number: u64, body: &[u8]) -> Value {
        self.at(
            now,
            json!({"answered": {"number": number, "end": {"answer": {"body": STANDARD.encode(body)}}}}),
        )
    }
}

impl Drop for Wire {
    fn drop(&mut self) {
        // SAFETY: nobody else has the handle.
        unsafe { rules_worker_free(self.0) };
    }
}

fn text(value: &Value) -> &str {
    value.as_str().unwrap()
}

/// The answer as the app hands it over: the result, or the refusal without the message that nobody reads.
fn end(sample: &Value) -> Value {
    let reply = &sample["reply"];
    let bytes = |value: &Value| STANDARD.encode(value.to_string());
    match text(&sample["frame"]) {
        "response" => json!({"answer": {"body": bytes(&reply["result"])}}),
        "error" => {
            json!({"refused": {"code": reply["code"], "detail": reply.get("detail").map(bytes)}})
        }
        frame => panic!("{frame}"),
    }
}

/// Sends the recorded action from a card where it was on offer, and gives back what the recorded answer to it does.
fn press(sample: &Value) -> (Wire, Value) {
    let params = &sample["request"]["params"];
    let (worker, action) = (text(&params["worker"]), text(&params["action"]));
    let (wire, number) = Wire::open(worker);
    let offer = json!({"worker": worker, "state": "running", "actions": [action],
        "cancel_loses": {"commits": 2, "uncommitted": false}});
    wire.answered(0, number, offer.to_string().as_bytes());
    let mut says = wire.at(0, json!({"press": {"action": action}}));
    if action == "cancel" {
        let question = &says["view"]["question"];
        let number = &says["orders"][0]["ask"]["number"];
        assert_eq!(question["ready"], false);
        says = wire.answered(0, number.as_u64().unwrap(), offer.to_string().as_bytes());
        let question = &says["view"]["question"];
        assert_eq!(
            (&question["ready"], &question["loss"]),
            (&json!(true), &offer["cancel_loses"])
        );
        says = wire.at(
            0,
            json!({"confirm": {"mark": question["mark"], "loss": question["loss"]}}),
        );
    }
    let send = &says["orders"].as_array().unwrap().last().unwrap()["send"];
    assert_eq!(
        (&send["execution"], &send["action"]),
        (&params["worker"], &params["action"])
    );
    assert_eq!(says["view"]["sending"], *action);
    let says = wire.at(
        100,
        json!({"answered": {"number": send["number"], "end": end(sample)}}),
    );
    (wire, says)
}

#[test]
fn every_recorded_answer_goes_through() {
    let folder = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/worker-control-v1");
    let mut seen = Vec::new();
    for file in fs::read_dir(folder).unwrap() {
        let path = file.unwrap().path();
        if path.extension().is_none_or(|kind| kind != "json") {
            continue;
        }
        let name = path.file_stem().unwrap().to_str().unwrap().to_owned();
        let sample: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let (_wire, says) = if sample["request"]["method"] == "worker.control" {
            press(&sample)
        } else {
            let (wire, number) = Wire::open(text(&sample["request"]["params"]["worker"]));
            let says = wire.at(
                0,
                json!({"answered": {"number": number, "end": end(&sample)}}),
            );
            (wire, says)
        };
        let view = &says["view"];
        let reads_work = (says["orders"].as_array().unwrap()).contains(&json!({"read_work": {}}));
        let asks = (says["orders"].as_array().unwrap())
            .iter()
            .any(|order| order.get("ask").is_some());
        seen.push((
            name,
            json!([
                view["state"],
                view["actions"],
                view["notice"],
                reads_work,
                asks,
                says["wake_at"]
            ]),
        ));
    }
    seen.sort_by(|one, other| one.0.cmp(&other.0));
    // The state, what can be pressed, what's said, whether the work is read again, whether the state is asked for again, and
    // when to come back.
    let wanted = [
        (
            "campaign-slice",
            json!(["running", [], {"campaign": {}}, false, false, null]),
        ),
        (
            "campaign-worker",
            json!(["running", ["pause"], {"refused": {"code": "campaign_worker"}}, false, true, null]),
        ),
        ("cancel", json!(["ended", [], null, true, true, null])),
        ("finished", json!(["ended", [], null, true, false, null])),
        (
            "invalid-params",
            json!(["running", ["pause"], {"refused": {"code": "invalid_params"}}, false, true, null]),
        ),
        (
            "operator-required",
            json!(["running", [], {"only_looks": {}}, false, true, null]),
        ),
        ("pause", json!(["paused", [], null, true, true, null])),
        (
            "pause-unsupported",
            json!(["running", [], {"pause_unsupported": {}}, false, true, null]),
        ),
        (
            "paused",
            json!([
                "paused_by_you",
                ["resume", "cancel"],
                null,
                false,
                false,
                null
            ]),
        ),
        ("resume", json!(["running", [], null, true, true, null])),
        (
            "resume-pending",
            json!(["resuming", [], null, true, true, null]),
        ),
        (
            "resuming",
            json!(["resuming", ["cancel"], null, false, false, 3000]),
        ),
        (
            "running-clean",
            json!(["running", ["pause", "cancel"], null, false, false, null]),
        ),
        (
            "running-with-loss",
            json!(["running", ["pause", "cancel"], null, false, false, null]),
        ),
        (
            "worker-busy",
            json!(["running", ["pause"], null, false, false, 1100]),
        ),
        (
            "worker-finished",
            json!(["ended", [], null, true, false, null]),
        ),
        (
            "worker-not-found",
            json!(["running", [], {"not_found": {}}, false, true, null]),
        ),
    ];
    let wanted = wanted.map(|(name, says)| (name.to_owned(), says));
    assert_eq!(seen, wanted);
}

#[test]
fn a_bad_event_changes_nothing_and_is_refused() {
    let sample: Value = serde_json::from_str(include_str!(
        "../../fixtures/worker-control-v1/running-clean.json"
    ))
    .unwrap();
    let (wire, number) = Wire::open("bg_checkout");
    let before = wire.at(
        0,
        json!({"answered": {"number": number, "end": end(&sample)}}),
    );
    for request in [
        "",
        "{}",
        r#"{"now": 1, "event": {"press": {"action": "restart"}}}"#,
        r#"{"now": 1, "event": {"press": {"action": "pause", "more": 1}}}"#,
        r#"{"now": 1, "event": {"answered": {"number": 1, "end": {"answer": {"body": "no base64"}}}}}"#,
        r#"{"now": 1, "event": {"press": {"action": "pause"}}, "more": 1}"#,
    ] {
        assert_eq!(
            wire.raw(request),
            json!({"refused": {"bad_request": {"part": "event"}}})
        );
    }
    assert_eq!(wire.at(1, json!({"tick": {}}))["view"], before["view"]);
    assert_eq!(
        Wire(ptr::null_mut()).raw("{}"),
        json!({"refused": {"bad_request": {"part": "worker"}}})
    );
}

#[test]
fn an_unknown_answer_offers_nothing() {
    for body in [
        "",
        "not json",
        "[]",
        r#"{"worker": "bg_other", "state": "running", "actions": ["pause"]}"#,
    ] {
        let (wire, number) = Wire::open("bg_checkout");
        let view = wire.answered(0, number, body.as_bytes())["view"].clone();
        assert_eq!(
            (&view["state"], &view["actions"]),
            (&Value::Null, &json!([]))
        );
    }
    let (wire, number) = Wire::open("bg_checkout");
    let body =
        r#"{"worker": "bg_checkout", "state": "dreaming", "actions": ["restart", "cancel"]}"#;
    let view = wire.answered(0, number, body.as_bytes())["view"].clone();
    assert_eq!(
        (&view["state"], &view["actions"]),
        (&json!("unknown"), &json!(["cancel"]))
    );
}

#[test]
fn a_panic_ends_the_rules_and_not_the_app() {
    let mut worker = RulesWorker {
        worker: Some(Worker::default()),
        _alive: crate::tests::Alive::new(),
    };
    assert_eq!(
        worker.turn(|_| panic!("made up")),
        json!({"refused": {"panicked": {}}})
    );
    assert_eq!(
        worker.turn(|_| unreachable!()),
        json!({"refused": {"ended": {}}})
    );
}
