use std::{path::Path, ptr};

use serde_json::{Value, json};

use crate::rules_handle::tests::{fixture, unpack};

use super::{keys::Key, *};

mod pages;

const FONSO: &str = "agent_0123456789abcdef";
const BIRCH: &str = "01010101010101010101010101010101";
const STEADY: u64 = 1_000;
const WALL: i64 = 700;

fn fonso() -> Value {
    json!({"id": FONSO, "name": "Mira"})
}

fn clock(now: i64) -> Value {
    json!({"now": now, "turns": [{"from": -259_200_000, "seconds": 0}]})
}

fn computer() -> Value {
    json!({"key": BIRCH, "name": "Birch", "answers": true, "signs_in": true, "parts": [
        {"id": "entorhinal", "operations": ["mail.assignments_read", "mail.assignments_watch", "mail.prepare", "mail.commit", "mail.result"], "features": []},
        {"id": "plexus", "operations": ["mail.source_addresses", "mail.source_state", "mail.source_state_watch", "mail.gap_seen"], "features": ["gmail-addresses/v1"]},
        {"id": "basal", "operations": [], "features": ["mail-delivery/v1"]},
        {"id": "prefrontal", "operations": [], "features": ["mail-notices/v1"]},
    ]})
}

fn reply() -> Reply {
    Reply {
        bytes: ptr::null_mut(),
        len: 0,
    }
}

fn recording(folder: &str, name: &str) -> Value {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("fixtures/mail-page")
        .join(folder)
        .join(format!("{name}.json"));
    serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap()
}

fn registry(name: &str) -> Value {
    recording("mail-assignments-v1-lift", name)["reply"].clone()
}

fn gmail(name: &str) -> Value {
    recording("mail-source-v1-pretag", name)["reply"]["body"].clone()
}

fn orders(turn: &Value) -> &[Value] {
    turn["do"].as_array().unwrap()
}

fn calls<'t>(turn: &'t Value, operation: &str) -> Vec<&'t Value> {
    orders(turn)
        .iter()
        .filter_map(|order| order.get("ask"))
        .filter(|ask| ask["operation"] == operation)
        .collect()
}

fn ask(turn: &Value, operation: &str) -> u64 {
    let asks = calls(turn, operation);
    assert_eq!(asks.len(), 1, "expected one {operation}");
    number(asks[0])
}

fn number(item: &Value) -> u64 {
    item["number"].as_u64().unwrap()
}

struct Core {
    handle: *mut RulesMailPage,
    turn: Value,
    history: Vec<Value>,
}

impl Core {
    fn new() -> Self {
        let start =
            json!({"fonso": fonso(), "tablet": false, "languages": ["en"], "clock": clock(WALL)})
                .to_string();
        let mut out = reply();
        let handle = unsafe { rules_mail_page_new(start.as_ptr(), start.len(), &mut out) };
        let mut value = unpack(out);
        assert!(!handle.is_null());
        let turn = value["ok"].take();
        Self {
            handle,
            history: vec![turn.clone()],
            turn,
        }
    }

    fn raw(&mut self, request: &str) -> Value {
        let mut out = reply();
        unsafe { rules_mail_page_handle(self.handle, request.as_ptr(), request.len(), &mut out) };
        unpack(out)
    }

    fn event(&mut self, event: Value) -> Value {
        self.event_at(event, STEADY, WALL)
    }

    fn event_at(&mut self, event: Value, at: u64, wall: i64) -> Value {
        let mut out =
            self.raw(&json!({"event": event, "at": at, "clock": clock(wall)}).to_string());
        assert!(out.get("ok").is_some(), "bridge refused Mail event");
        self.turn = out["ok"].take();
        self.history.push(self.turn.clone());
        self.turn.clone()
    }

    fn answer(&mut self, number: u64, body: Value) -> Value {
        self.event(
            json!({"answer": {"number": number, "answer": {"body": {"text": body.to_string()}}}}),
        )
    }

    fn press(&mut self, number: u64) -> Value {
        self.event(json!({"pressed": {"button": number}}))
    }
    fn pick(&mut self, number: u64) -> Value {
        self.event(json!({"picked": {"address": number}}))
    }
    fn see(&mut self, boxes: u64) -> Value {
        self.event(json!({"saw_end": {"boxes": boxes}}))
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        unsafe { rules_mail_page_free(self.handle) };
    }
}

fn empty_assignments() -> Value {
    // The recorded registry reply supplies the envelope and the list position. These tests start before the first assignment.
    let mut body = registry("assignments-read");
    body["result"]["assignments"] = json!([]);
    body["result"]["limit"] =
        json!({"restricted": false, "restriction_revision": "0", "active": [], "waiting": []});
    body
}

fn open_with(body: Value) -> Core {
    let mut core = Core::new();
    core.event(json!({"home": {"computer": BIRCH}}));
    let met = core.event(json!({"computers": {"computers": [computer()]}}));
    assert_eq!(met["asks"], BIRCH);
    let opened = core.event(json!({"opened": {}}));
    core.event(json!({"standing": {"computer": BIRCH, "standing": "counts"}}));
    core.answer(ask(&opened, "mail.assignments_read"), body);
    core
}

fn pick_list(core: &mut Core, addresses: Value, fleet: Value) -> Value {
    let assign = number(&core.turn["page"]["list"]["assign"]);
    let turn = core.press(assign);
    let source = ask(&turn, "mail.source_addresses");
    let fleet_number = ask(&turn, "mail.assignments_read");
    let mut fleet = fleet;
    let result = fleet["result"].as_object_mut().unwrap();
    result.remove("agent_id");
    result.remove("limit");
    core.answer(fleet_number, fleet);
    core.answer(source, addresses)
}

fn review_for(turn: &Value) -> Value {
    let mut review = registry("prepare-assign");
    let calls = calls(turn, "mail.prepare");
    let call: Value = serde_json::from_str(calls[0]["body"].as_str().unwrap()).unwrap();
    // Use the recorded review's result, echoing the actual request's address id and rule as the service does.
    review["result"]["change"] = call["params"]["change"].clone();
    review
}

fn edit_new() -> Core {
    let mut core = open_with(empty_assignments());
    let pick = pick_list(&mut core, gmail("source-addresses"), empty_assignments());
    let row = &pick["page"]["pick"]["rows"][0];
    assert_eq!(row["can_pick"], true);
    let early = core.pick(number(row));
    core.answer(ask(&early, "mail.prepare"), review_for(&early));
    core
}

fn commit(core: &mut Core) -> (u64, u64, Value) {
    let boxes = core.turn["page"]["rule"]["boxes"].as_u64().unwrap();
    assert!(
        core.turn["page"]["rule"]["scroll"]
            .to_string()
            .contains("Scroll down to assign")
    );
    core.see(boxes);
    assert!(core.turn["page"]["rule"]["scroll"].is_null());
    core.event(json!({"add_rule": {"field": "subject"}}));
    core.event(json!({"typed_subject": {"text": "Invoice"}}));
    let button = number(&core.turn["page"]["rule"]["main"]);
    let turn = core.press(button);
    let prepare = ask(&turn, "mail.prepare");
    let review = review_for(&turn);
    let sent = core.answer(prepare, review.clone());
    let commit = ask(&sent, "mail.commit");
    assert_eq!(calls(&sent, "mail.commit")[0]["checks"], true);
    (prepare, commit, review)
}

#[test]
fn a_recorded_change_commits_once_even_if_the_same_answer_returns_twice() {
    let mut core = edit_new();
    let (prepare, commit, review) = commit(&mut core);
    assert!(calls(&core.answer(prepare, review), "mail.commit").is_empty());

    let done = registry("commit-active");
    let turn = core.answer(commit, done.clone());
    let reads = calls(&turn, "mail.assignments_read");
    let own = reads
        .into_iter()
        .find(|call| {
            let body: Value = serde_json::from_str(call["body"].as_str().unwrap()).unwrap();
            body["params"]["agent_id"] == FONSO
        })
        .unwrap();
    assert!(calls(&turn, "mail.commit").is_empty());
    assert!(orders(&core.answer(commit, done)).is_empty());
    let mut list = registry("assignments-read");
    let row = &mut list["result"]["assignments"][0];
    row["address"] = json!("billing@example.com");
    row["address_id"] = json!("opaque-1");
    row["source"] = json!("gmail");
    row["module_id"] = json!("plexus");
    row["rule"] = json!({"subject_contains": "Invoice"});
    let listed = core.answer(number(own), list);
    assert_eq!(listed["is_changing"], false);
    assert_eq!(
        listed["page"]["list"]["rows"][0]["assignment_id"],
        registry("commit-active")["result"]["assignment_id"]
    );
    assert_eq!(listed["page"]["list"]["rows"][0]["source"], "gmail");

    fixture("mail-page", json!(core.history));
}

#[test]
fn an_answer_that_may_have_arrived_asks_for_the_result_but_not_sent_does_not() {
    for (lost, asks_result) in [("may_have_arrived", true), ("not_sent", false)] {
        let mut core = edit_new();
        let (_, number, _) = commit(&mut core);
        let turn = core.event(json!({"answer": {"number": number, "answer": {lost: {}}}}));
        assert!(calls(&turn, "mail.commit").is_empty());
        assert_eq!(turn["is_changing"], asks_result);
        if asks_result {
            let result = ask(&turn, "mail.result");
            let done = core.answer(result, registry("result-done"));
            assert!(calls(&done, "mail.commit").is_empty());
            assert!(orders(&core.answer(result, registry("result-done"))).is_empty());
        } else {
            assert!(calls(&turn, "mail.result").is_empty());
        }
    }
}

#[test]
fn an_old_button_does_not_press_the_new_one_and_an_unknown_number_does_nothing() {
    let mut core = edit_new();
    let boxes = core.turn["page"]["rule"]["boxes"].as_u64().unwrap();
    core.see(boxes);
    core.event(json!({"add_rule": {"field": "subject"}}));
    core.event(json!({"typed_subject": {"text": "Invoice"}}));
    let old = number(&core.turn["page"]["rule"]["main"]);
    let allowed = core.event(json!({"typed_subject": {"text": "Receipt"}}));
    let new = number(&allowed["page"]["rule"]["main"]);
    assert_ne!(old, new);
    kept_keys(&core, &[old]);
    assert_eq!(allowed["page"]["rule"]["main"]["works"], true);
    assert_eq!(core.press(old), allowed);
    assert_eq!(
        core.event_at(
            json!({"pressed": {"button": u64::MAX}}),
            STEADY + 1_000_000,
            WALL + 1_000_000
        ),
        allowed
    );
    assert!(!orders(&core.press(new)).is_empty());
}

fn shown_numbers(page: &Value) -> Vec<u64> {
    match page {
        Value::Array(values) => values.iter().flat_map(shown_numbers).collect(),
        Value::Object(object) => object
            .get("number")
            .and_then(Value::as_u64)
            .into_iter()
            .chain(object.values().flat_map(shown_numbers))
            .collect(),
        _ => Vec::new(),
    }
}

fn kept_keys(core: &Core, numbers: &[u64]) {
    // The crate can ignore an old key for the same reason the bridge ignores an unknown number. Check retention separately from behavior.
    let live = unsafe { (*core.handle).0.as_ref() }.unwrap();
    for number in numbers {
        assert!(
            live.keys.key(*number).is_some(),
            "lost a number from the preceding page: {number}"
        );
    }
}

fn keys_at(core: &Core, numbers: &[u64]) -> Vec<Key> {
    let live = unsafe { (*core.handle).0.as_ref() }.unwrap();
    numbers
        .iter()
        .map(|number| live.keys.key(*number).expect("missing displayed key"))
        .collect()
}

#[test]
fn whole_pages_of_32_assigned_and_300_pickable_addresses_keep_their_keys() {
    let mut body = registry("assignments-read");
    let sample = body["result"]["assignments"][0].clone();
    let list: Vec<_> = (0..32_u64)
        .map(|i| {
            let mut row = sample.clone();
            row["assignment_id"] = json!(format!("{:032x}", i + 1));
            row["address_id"] = json!(format!("opaque-{i}"));
            row["address"] = json!(format!("user{i:03}@example.com"));
            row["revision"] = json!("7");
            row["module_id"] = json!("plexus");
            row["source"] = json!("gmail");
            row
        })
        .collect();
    body["result"]["assignments"] = json!(list);
    let mut assigned = open_with(body);
    let mut states: Vec<Value> = assigned
        .history
        .iter()
        .flat_map(|turn| calls(turn, "mail.source_state"))
        .cloned()
        .collect();
    let mut cursor = 0;
    while let Some(call) = states.get(cursor).cloned() {
        let request: Value = serde_json::from_str(call["body"].as_str().unwrap()).unwrap();
        let mut state = gmail("state-gap");
        state["result"]["assignment_id"] = request["params"]["assignment_id"].clone();
        state["result"]["revision"] = request["params"]["revision"].clone();
        state["result"]["gap"]["assignment_id"] = request["params"]["assignment_id"].clone();
        let turn = assigned.answer(number(&call), state);
        states.extend(calls(&turn, "mail.source_state").into_iter().cloned());
        cursor += 1;
    }
    let rows = assigned.turn["page"]["list"]["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 32);
    assert!(
        rows.iter()
            .all(|row| row["actions"].as_array().unwrap().len() == 2)
    );
    let numbers = shown_numbers(&assigned.turn["page"]);
    assert!(numbers.len() >= 96);
    let keys = keys_at(&assigned, &numbers);
    let first = number(&rows[0]["open"]);
    assert!(assigned.press(first)["page"]["rule"].is_object());
    assert!(keys_at(&assigned, &numbers) == keys);

    let mut picker = open_with(empty_assignments());
    let mut addresses = gmail("source-addresses");
    addresses["result"]["addresses"] = json!((0..300).map(|i| json!({
        "address_id": format!("opaque-{i}"), "address": format!("user{i:03}@example.com"), "account_name": "", "can_assign": true,
    })).collect::<Vec<_>>());
    let full = pick_list(&mut picker, addresses, empty_assignments());
    let rows = full["page"]["pick"]["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 300);
    let numbers = shown_numbers(&full["page"]);
    let keys = keys_at(&picker, &numbers);
    picker.event(json!({"searched": {"text": "user299"}}));
    assert_eq!(
        number(&picker.turn["page"]["pick"]["rows"][0]),
        number(&rows[299])
    );
    assert!(keys_at(&picker, &numbers) == keys);
    let _ = picker.event(json!({"searched": {"text": "user299"}}));
    assert!(keys_at(&picker, &numbers) == keys);
}

#[test]
fn seeing_the_end_of_another_rules_boxes_does_not_enable_the_main_button() {
    let cedar = "agent_1123456789abcdef";
    let mut core = open_with(empty_assignments());
    core.event(json!({"named": {"agents": [fonso(), {"id": cedar, "name": "Cedar"}]}}));
    let mut fleet = registry("assignments-read");
    let row = &mut fleet["result"]["assignments"][0];
    row["agent_id"] = json!(cedar);
    row["address"] = json!("billing@example.com");
    row["normalized_address"] = row["address"].clone();
    row["address_id"] = json!("opaque-1");
    row["module_id"] = json!("plexus");
    row["source"] = json!("gmail");
    let pick = pick_list(&mut core, gmail("source-addresses"), fleet);
    let early = core.pick(number(&pick["page"]["pick"]["rows"][0]));
    let old = early["page"]["rule"]["boxes"].as_u64().unwrap();
    assert!(early["page"]["rule"]["moves_from"].is_object());
    assert!(early["page"]["rule"]["limit"].is_null());
    let change = review_for(&early)["result"]["change"].clone();
    let mut review = registry("prepare-move");
    review["result"]["agent_id"] = json!(FONSO);
    review["result"]["change"] = change.clone();
    review["result"]["previous"] = json!({
        "agent_id": cedar, "assignment_id": change["assignment_id"], "revision": change["expected_revision"],
    });
    let other = core.answer(ask(&early, "mail.prepare"), review);
    kept_keys(&core, &[old]);
    assert!(other["page"]["rule"]["limit"].is_object());
    let main = &other["page"]["rule"]["main"];
    let boxes = other["page"]["rule"]["boxes"].as_u64().unwrap();
    assert_ne!(old, boxes);
    assert_eq!(main["works"], false);
    let pressed = core.press(number(main));
    assert!(orders(&pressed).is_empty());
    assert_eq!(core.see(old), pressed);
    assert_eq!(core.see(boxes)["page"]["rule"]["main"]["works"], true);
}

#[test]
fn malformed_requests_neither_advance_mail_nor_echo_private_values() {
    let mut core = edit_new();
    let before = core.turn.clone();
    let at = STEADY + 1_000_000;
    let out = core.raw(&format!(r#"{{"at":{at},"clock":{},"event":{{"typed_subject":{{"text":"secret@example.com","extra":"Private Name"}}}}}}"#, clock(WALL)));
    assert_eq!(
        out,
        json!({"refused": {"bad_request": {"part": "request"}}})
    );
    assert_eq!(core.press(u64::MAX), before);
}

#[test]
fn asks_and_watches_keep_the_whole_body_as_text() {
    let body = "{ \"method\": \"mail.assignments_read\",\n \"params\": {\"agent_id\": \"agent_0123456789abcdef\"} }\n";
    let operation = mail_page::wire::ASSIGNMENTS_READ;
    let ask = projection::order(Do::Ask {
        number: 12,
        computer: BIRCH.into(),
        operation,
        body: body.into(),
        checks: true,
    });
    let watch_body = body.replace("assignments_read", "assignments_watch");
    let watch = projection::order(Do::Watch {
        number: 13,
        computer: BIRCH.into(),
        operation: mail_page::wire::ASSIGNMENTS_WATCH,
        body: watch_body.clone(),
    });
    assert_eq!(
        ask,
        json!({"ask": {
            "number": 12, "computer": BIRCH, "part": "entorhinal", "operation": "mail.assignments_read", "body": body, "checks": true,
        }})
    );
    assert_eq!(
        watch,
        json!({"watch": {
            "number": 13, "computer": BIRCH, "part": "entorhinal", "operation": "mail.assignments_watch", "body": watch_body,
        }})
    );
}
