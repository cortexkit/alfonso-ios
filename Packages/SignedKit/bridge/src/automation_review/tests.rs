use super::*;
use crate::rules_handle::{
    run,
    tests::{Core, answer, fixture, restore_words, unpack},
};
use serde_json::json;

const NOW: i64 = 11_000;

fn start() -> (Core<RulesAutomationReview>, Value) {
    Core::new(
        br#"{"languages":["en"]}"#,
        rules_automation_review_new,
        rules_automation_review_handle,
        rules_automation_review_ask,
        rules_automation_review_free,
    )
}

fn samples() -> Value {
    serde_json::from_str(include_str!(
        "../../fixtures/restore-review-v1-pretag2/cases.json"
    ))
    .unwrap()
}

fn receipt() -> Value {
    let mut cases: Value = serde_json::from_str(include_str!(
        "../../fixtures/restore-receipts-v1-pretag/cases.json"
    ))
    .unwrap();
    cases[0].take()
}

fn card_question() -> Value {
    json!({"card": {"now": NOW, "words": restore_words()}})
}

fn card(core: &mut Core<RulesAutomationReview>) -> Value {
    core.ask(card_question())
}

fn paired(core: &mut Core<RulesAutomationReview>) -> Value {
    core.handle(json!({"connected": {"status": true, "resume": true}}))
}

fn open(core: &mut Core<RulesAutomationReview>) -> Value {
    core.handle(json!({"open": {}}))
}

fn hear(core: &mut Core<RulesAutomationReview>, id: &Value, snapshot: &Value) -> Value {
    core.handle(json!({"answer": {"id": id, "end": answer(snapshot)}}))
}

fn choose(key: &Value, choice: &Value) -> Value {
    json!({"choose": {"key": key, "choice": choice}})
}

fn params(call: &Value) -> Value {
    serde_json::from_str(call["params"].as_str().unwrap()).unwrap()
}

fn may_dispatch(core: &mut Core<RulesAutomationReview>, id: &Value) -> Value {
    core.ask(json!({"may_dispatch": {"number": id}}))["may_dispatch"].take()
}

fn choosing(lost: bool) -> Value {
    let recorded = receipt();
    let (mut core, first) = start();
    let paired = paired(&mut core);
    let opened = open(&mut core);
    let discovery = &opened["asks"][0];
    assert_eq!(discovery["operation"], "flow.restore_status");
    let heard = hear(&mut core, &discovery["id"], &recorded["pending"]);
    let ready = card(&mut core);
    assert_eq!(ready["card"]["can_press"], true);
    let submit = &recorded[if lost { "conflicting_submit" } else { "submit" }];
    let buttons = ready["card"]["buttons"].as_array().unwrap();
    let button = buttons
        .iter()
        .find(|button| button["choice"] == submit["choice"])
        .unwrap();
    let press = choose(&button["key"], &button["choice"]);
    let pressed = core.handle(press.clone());
    assert_eq!(pressed["changes"].as_array().unwrap().len(), 1);
    assert_eq!(pressed["asks"], json!([]));
    let order = &pressed["changes"][0];
    assert_eq!(order["operation"], "flow.restore_resume");
    assert_eq!(params(order), *submit);
    assert_eq!(may_dispatch(&mut core, &order["id"]), true);

    // Both presses arrive before any answer, with the key that was shown before the first press.
    let pressed_again = core.handle(press);
    assert_eq!(pressed_again["changes"], json!([]));
    assert_eq!(pressed_again["asks"], json!([]));
    let working = card(&mut core);
    assert_eq!(working["card"]["can_press"], false);
    assert_eq!(working["card"]["sending"], button["choice"]);
    assert_eq!(working["card"]["buttons"].as_array().unwrap(), buttons);

    let end = if lost {
        json!({"may_have_run": {}})
    } else {
        answer(&recorded["receipt"])
    };
    let answer = json!({"answer": {"id": order["id"], "end": end}});
    let ended = core.handle(answer.clone());
    assert_eq!(may_dispatch(&mut core, &order["id"]), false);
    let duplicate = core.handle(answer);
    assert_eq!(duplicate["unexpected"], order["id"]);
    assert_eq!(duplicate["asks"], json!([]));
    assert_eq!(duplicate["changes"], json!([]));
    let mut turns = vec![
        first,
        paired,
        opened,
        heard,
        pressed,
        pressed_again,
        ended.clone(),
        duplicate,
    ];
    let mut cards = vec![ready, working];
    if lost {
        assert_eq!(ended["changes"], json!([]));
        let ask = &ended["asks"][0];
        assert_eq!(ask["operation"], "flow.restore_status");
        assert_eq!(params(ask), recorded["readback_request"]);
        let checking = card(&mut core);
        assert_eq!(checking["notice"]["kind"], "waiting");
        assert_eq!(checking["card"]["can_press"], false);
        cards.push(checking);
        turns.push(hear(&mut core, &ask["id"], &recorded["readback"]));
        assert_ne!(recorded["readback"]["choice"], submit["choice"]);
    }
    let settled = card(&mut core);
    assert_eq!(settled["status"], "empty");
    assert!(settled["card"].is_null());
    assert_eq!(settled["notice"]["confirmed"], "keep_all_off");
    cards.push(settled);
    json!({"turns": turns, "cards": cards, "reminders": [], "rows": []})
}

#[test]
fn two_presses_before_an_answer_send_only_one_choice() {
    choosing(false);
}

#[test]
fn may_have_run_reads_the_receipt_and_reports_the_other_choice() {
    choosing(true);
}

fn replaced() -> Value {
    let proof = samples();
    let (mut core, first) = start();
    let paired = paired(&mut core);
    let opened = open(&mut core);
    let mixed = hear(
        &mut core,
        &opened["asks"][0]["id"],
        &proof["mixed"]["status"],
    );
    let before = card(&mut core);
    let old_key = &before["card"]["buttons"][1]["key"];
    let refresh = core.handle(json!({"refresh": {}}));
    let reading = card(&mut core);
    assert_eq!(reading["card"]["can_press"], false);
    assert_eq!(reading["card"]["buttons"], before["card"]["buttons"]);
    let new_status = &proof["zero_missed"]["status"];
    let replacement = hear(&mut core, &refresh["asks"][0]["id"], new_status);
    let changed = card(&mut core);
    let done = &changed["card"]["buttons"][0];
    assert_eq!(changed["notice"]["kind"], "changed");
    assert_eq!(changed["card"]["can_go_on"]["count"], 0);
    assert_eq!(changed["card"]["buttons"].as_array().unwrap().len(), 1);
    assert_eq!(done["choice"], "keep_all_off");
    assert_ne!(done["key"], *old_key);
    let stale = core.handle(choose(old_key, &done["choice"]));
    assert_eq!(stale["changes"], json!([]));
    assert_eq!(card(&mut core), changed);

    // Even an identical status is a new presentation, not a way to revive a previous press.
    let refresh_again = core.handle(json!({"refresh": {}}));
    let republished = hear(&mut core, &refresh_again["asks"][0]["id"], new_status);
    let current = card(&mut core);
    let new_done = &current["card"]["buttons"][0];
    assert_ne!(new_done["key"], done["key"]);
    let stale_again = core.handle(choose(&done["key"], &done["choice"]));
    assert_eq!(stale_again["changes"], json!([]));
    let pressed = core.handle(choose(&new_done["key"], &new_done["choice"]));
    let call = &pressed["changes"][0];
    assert_eq!(params(call)["choice"], "keep_all_off");
    let call_is_current = may_dispatch(&mut core, &call["id"]);
    assert_eq!(call_is_current, true);
    let closed = core.handle(json!({"close": {}}));
    assert_eq!(may_dispatch(&mut core, &call["id"]), false);
    json!({"turns": [first, paired, opened, mixed, refresh, replacement, stale, refresh_again, republished, stale_again, pressed, closed],
        "cards": [before, reading, changed, current], "reminders": [], "rows": []})
}

#[test]
fn a_press_with_an_older_key_cannot_choose_for_a_new_card() {
    replaced();
}

fn details() -> Value {
    let proof = samples();
    let mixed = &proof["mixed"];
    let (mut core, first) = start();
    let paired = paired(&mut core);
    let opened = open(&mut core);
    let heard = hear(&mut core, &opened["asks"][0]["id"], &mixed["status"]);
    let ready = card(&mut core);
    let go_on = core.handle(json!({"open_can_go_on": {"key": ready["card"]["can_go_on"]["key"]}}));
    let can_go_on = card(&mut core);
    let shown = &can_go_on["card"]["detail"]["can_go_on"];
    assert!(shown["title"].is_object());
    let count = shown["count"].as_u64().unwrap();
    assert_eq!(ready["card"]["can_go_on"]["count"], count);
    let mut not_listed = |listed: u64| {
        core.ask(
            json!({"not_listed": {"listed": listed, "count": count, "words": restore_words()}}),
        )["not_listed"]
            .take()
    };
    assert!(not_listed(count).is_null() && not_listed(count - 1).is_object());
    let rows: Vec<_> = ["automation-ready", "automation-blocked"]
        .into_iter()
        .map(|name| {
            let body = answer(&mixed["rows"][name])["answer"]["body"].take();
            core.ask(json!({"row": {"restore": body, "words": restore_words()}}))["row"].take()
        })
        .collect();
    assert_eq!(rows[0]["can_go_on"], true);
    assert_eq!(rows[0]["restore_pending"], true);
    assert_eq!(rows[1]["would_resume"], false);
    assert!(rows[1]["causes"][0]["text"].is_object());
    let list = core.handle(json!({"open_reminders": {"key": ready["card"]["reminders"]["key"]}}));
    let listen = &list["asks"][0];
    assert_eq!(params(listen)["offset"], 0);
    let received = hear(&mut core, &listen["id"], &mixed["page"]);
    let detail = card(&mut core);
    let reminders =
        core.ask(json!({"reminders": {"now": NOW, "words": restore_words()}}))["reminders"].take();
    assert_eq!(detail["card"]["detail"]["reminders"], reminders);
    assert_eq!(reminders["rows"].as_array().unwrap().len(), 2);
    assert!(reminders["next_key"].is_null());
    json!({"turns": [first, paired, opened, heard, go_on, list, received], "cards": [ready, can_go_on, detail],
        "reminders": [reminders], "rows": rows})
}

#[test]
fn recorded_review_replies() {
    fixture(
        "automation_review",
        json!({"answered": choosing(false), "lost": choosing(true), "replaced": replaced(), "details": details()}),
    );
}

#[test]
fn malformed_and_unknown_requests_do_not_consume_an_answer_or_echo_values() {
    let (mut core, _) = start();
    paired(&mut core);
    let open = open(&mut core);
    let id = &open["asks"][0]["id"];
    let before = card(&mut core);
    let bad = core
        .send(json!({"answer": {"id": id, "end": {"answer": {"body": "private reminder text"}}}}));
    assert_eq!(
        bad,
        json!({"refused": {"bad_request": {"part": "request"}}})
    );
    let bad = core.send(choose(&json!(888_888), &json!("keep_all_off")));
    assert_eq!(bad, json!({"refused": {"bad_request": {"part": "key"}}}));
    assert_eq!(card(&mut core), before);
    hear(&mut core, id, &receipt()["pending"]);
    assert_eq!(card(&mut core)["card"]["can_press"], true);
}

#[test]
fn a_panic_consumes_the_handle_without_leaking_its_payload() {
    let (mut core, _) = start();
    let state = &mut unsafe { &mut *core.ptr }.0;
    let reply = run(state, b"null", |_, _: ()| {
        panic!("a private reminder label")
    });
    assert_eq!(unpack(reply), json!({"refused": {"panicked": {}}}));
    assert_eq!(
        core.raw_ask(card_question()),
        json!({"refused": {"ended": {}}})
    );
    assert_eq!(
        core.send(json!({"close": {}})),
        json!({"refused": {"ended": {}}})
    );
}
