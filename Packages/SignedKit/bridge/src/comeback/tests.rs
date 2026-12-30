use super::*;
use crate::rules_handle::{
    run,
    tests::{Core, answer, fixture, restore_words, unpack},
};
use serde_json::json;

const NOW: i64 = 11_000;

fn start() -> (Core<RulesReturn>, Value) {
    Core::new(
        br#"{"languages":["en"]}"#,
        rules_return_new,
        rules_return_handle,
        rules_return_ask,
        rules_return_free,
    )
}

fn recorded(name: &str) -> Value {
    let cases: Vec<Value> =
        serde_json::from_str(include_str!("../../fixtures/restore-status-v1/cases.json")).unwrap();
    cases.into_iter().find(|row| row["case"] == name).unwrap()
}

fn page_question() -> Value {
    json!({"page": {"now": NOW, "words": restore_words()}})
}

fn page(core: &mut Core<RulesReturn>) -> Value {
    core.ask(page_question())["page"].take()
}

fn connection(core: &mut Core<RulesReturn>, source: &str) -> Value {
    core.handle(json!({"connection": {"source": source, "read_withdrawn": false, "can_tick": true, "new_session": true}}))
}

fn frame(core: &mut Core<RulesReturn>, number: &Value, snapshot: &Value) -> Value {
    core.handle(json!({"frame": {"number": number, "body": answer(snapshot)["answer"]["body"]}}))
}

fn read(core: &mut Core<RulesReturn>, number: &Value, snapshot: &Value) -> Value {
    core.handle(json!({"answered": {"number": number, "end": answer(snapshot), "now": NOW}}))
}

fn may_dispatch(core: &mut Core<RulesReturn>, number: &Value) -> Value {
    core.ask(json!({"may_dispatch": {"number": number}}))["may_dispatch"].take()
}

fn watching() -> Value {
    let (mut core, first) = start();
    let opened = connection(&mut core, "watch");
    let number = &opened["watch"];
    let running = recorded("running")["response"].take();
    let seen_running = frame(&mut core, number, &running);
    let running_page = page(&mut core);
    assert_eq!(running_page["run"]["state"], "running");
    assert_eq!(
        running_page["run"]["progress"]["bytes"],
        json!({"done": 262144, "total": 1048576})
    );

    let ended = core.handle(json!({"watch_ended": {"number": number, "now": NOW}}));
    let wake_at = ended["wake_at"].as_i64().unwrap();
    assert!(wake_at > NOW);
    let waiting = core.handle(json!({"wake": {"now": wake_at - 1}}));
    assert!(waiting["watch"].is_null());
    let reopened = core.handle(json!({"wake": {"now": wake_at}}));
    let new_number = &reopened["watch"];
    assert_ne!(new_number, number);
    assert!(new_number.is_u64());

    let mut partial = recorded("partial-with-todo")["response"].take();
    // Keep the producer's part and replace just its state with one a future computer might send.
    partial["run"]["modules"][0]["state"] = json!("in_a_later_version");
    let seen_partial = frame(&mut core, new_number, &partial);
    let partial_page = page(&mut core);
    assert_eq!(partial_page["run"]["state"], "partial");
    assert_eq!(
        partial_page["run"]["parts"]["rows"][0]["state_fact"],
        "other"
    );
    assert!(partial_page["run"]["parts"]["rows"][0]["state"].is_null());
    assert_eq!(
        partial_page["run"]["parts"]["rows"][1]["state_fact"],
        "back"
    );
    let late = frame(&mut core, number, &running);
    assert_eq!(late["unexpected"], *number);
    assert_eq!(page(&mut core), partial_page);
    let mut snapshot = recorded("done")["response"].take();
    // The recorded completion only has history and a checklist. The page must not show history as the current run.
    let only_history = frame(&mut core, new_number, &snapshot);
    let checklist = page(&mut core);
    assert!(checklist["run"].is_null());
    assert_eq!(checklist["checklist"]["rows"][0]["id"], "todo_1");
    // Also cover a computer reporting a completed run as its current run, by moving the recorded facts to that slot.
    snapshot["run"] = snapshot["recent"][0].clone();
    let seen_done = frame(&mut core, new_number, &snapshot);
    let done = page(&mut core);
    assert_eq!(done["run"]["state"], "done");
    json!({"turns": [first, opened, seen_running, ended, waiting, reopened, seen_partial, late, only_history, seen_done],
        "pages": [running_page, partial_page, checklist, done]})
}

fn ticking(end: Value, notice: Option<&str>, still_ticked: bool) -> Value {
    let (mut core, first) = start();
    let opened = connection(&mut core, "read");
    let snapshot = recorded("partial-with-todo")["response"].take();
    let seen = read(&mut core, &opened["read"], &snapshot);
    let before = page(&mut core);
    let task = &before["checklist"]["rows"][0];
    assert_eq!(task["id"], "todo_1");
    assert_eq!(task["done"], false);
    assert_eq!(task["can_tick"], true);
    let tick = core.handle(json!({"tick": {"key": task["key"], "done": true}}));
    let sent = &tick["ticks"][0];
    let number = &sent["number"];
    assert_eq!(
        serde_json::from_str::<Value>(sent["params"].as_str().unwrap()).unwrap(),
        recorded("tick")["request"]["params"]
    );
    assert_eq!(may_dispatch(&mut core, number), true);
    let sending = page(&mut core);
    assert_eq!(sending["checklist"]["rows"][0]["done"], true);
    assert_eq!(sending["checklist"]["rows"][0]["pending"], true);
    let event = json!({"tapped": {"number": number, "end": end}});
    let ended = core.handle(event.clone());
    let after = page(&mut core);
    if let Some(notice) = notice {
        assert_eq!(after["notice"]["kind"], notice);
        assert!(after["notice"]["words"]["text"].is_object());
    } else {
        assert!(after["notice"].is_null());
    }
    assert_eq!(after["checklist"]["rows"][0]["done"], still_ticked);
    assert_eq!(after["checklist"]["rows"][0]["pending"], still_ticked);
    assert_eq!(may_dispatch(&mut core, number), false);
    let duplicate = core.handle(event);
    assert_eq!(duplicate["unexpected"], *number);
    assert!(duplicate["read"].is_null());
    assert_eq!(page(&mut core), after);
    assert!(ended["read"].is_u64());
    let reread = read(&mut core, &ended["read"], &snapshot);
    let fresh = page(&mut core);
    assert_eq!(fresh["checklist"]["rows"][0]["done"], false);
    assert_eq!(fresh["checklist"]["rows"][0]["pending"], false);
    json!({"turns": [first, opened, seen, tick, ended, duplicate, reread], "pages": [before, sending, after, fresh]})
}

fn refusal() -> Value {
    let error = recorded("refused")["error"].take();
    let detail = answer(&error["detail"])["answer"]["body"].take();
    json!({"refused": {"code": error["code"], "detail": detail}})
}

#[test]
fn a_refused_tick_goes_back_immediately() {
    ticking(refusal(), Some("refused"), false);
}

#[test]
fn may_have_run_keeps_the_tick_pending_until_a_fresh_read() {
    ticking(json!({"may_have_run": {}}), Some("may_have_run"), true);
}

#[test]
fn recorded_restore_replies() {
    fixture(
        "comeback",
        json!({"watching": watching(), "refused": ticking(refusal(), Some("refused"), false),
        "uncertain": ticking(json!({"may_have_run": {}}), Some("may_have_run"), true),
        "not_sent": ticking(json!({"not_sent": {}}), Some("not_sent"), false),
        "answered": ticking(json!({"answer": {}}), None, true)}),
    );
}

#[test]
fn malformed_and_unknown_requests_do_not_consume_a_read_or_echo_values() {
    let (mut core, _) = start();
    let opened = connection(&mut core, "read");
    let number = &opened["read"];
    let before = page(&mut core);
    let bad = core.send(json!({"answered": {"number": number, "end": {"answer": {"body": "private file name"}}, "now": NOW}}));
    assert_eq!(
        bad,
        json!({"refused": {"bad_request": {"part": "request"}}})
    );
    let bad = core.send(json!({"tick": {"key": 888_888, "done": true}}));
    assert_eq!(bad, json!({"refused": {"bad_request": {"part": "key"}}}));
    assert_eq!(page(&mut core), before);
    read(&mut core, number, &recorded("running")["response"]);
    assert_eq!(page(&mut core)["run"]["state"], "running");
}

#[test]
fn a_panic_consumes_the_handle_without_leaking_its_payload() {
    let (mut core, _) = start();
    let state = &mut unsafe { &mut *core.ptr }.0;
    let reply = run(state, b"null", |_, _: ()| panic!("a private computer name"));
    assert_eq!(unpack(reply), json!({"refused": {"panicked": {}}}));
    assert_eq!(
        core.raw_ask(page_question()),
        json!({"refused": {"ended": {}}})
    );
    assert_eq!(
        core.send(json!({"reread": {}})),
        json!({"refused": {"ended": {}}})
    );
}
