use super::*;
use crate::rules_handle::{
    run,
    tests::{Core, answer, fixture, sample, unpack},
};
use serde_json::json;

const NOW: i64 = 11_000;
const STUDIO: &str = "studio";
const MISSING: &str = "Cabin Computer";
const BODY: &str = "consent-requester-astrocyte-run-v1/phone-history-reply.json";

fn start() -> (Core<RulesHistory>, Value) {
    Core::new(
        br#"{"languages":["en"],"device":"iphone","check":"face_id"}"#,
        rules_history_new,
        rules_history_handle,
        rules_history_ask,
        rules_history_free,
    )
}

fn computers(second: bool) -> Value {
    let mut list = vec![json!({"key": STUDIO, "name": "Studio", "keeps_history": true})];
    if second {
        list.push(json!({"key": "cabin", "name": MISSING, "keeps_history": true}));
    }
    json!({"computers": {"computers": list, "now": NOW}})
}

fn page(core: &mut Core<RulesHistory>) -> Value {
    core.ask(json!({"page": {"now": NOW}}))["page"].take()
}

fn question(core: &mut Core<RulesHistory>) -> Value {
    core.ask(json!({"question": {"now": NOW}}))["question"].take()
}

fn opened(core: &mut Core<RulesHistory>) -> Value {
    core.handle(json!({"open": {"now": NOW}}))
}

fn feed(core: &mut Core<RulesHistory>, ask: &Value, body: Value) -> Value {
    core.handle(json!({"heard": {"id": ask["id"], "end": answer(&body), "now": NOW}}))
}

fn no_work(turn: &Value) {
    for field in ["asks", "deletes", "checks", "forget", "unexpected"] {
        assert_eq!(turn[field], json!([]), "{field}");
    }
}

fn story(lost: bool) -> Value {
    let (mut core, first) = start();
    let paired = core.handle(computers(true));
    let own = core.handle(json!({"own_device": {"id": "11111111111111111111111111111111"}}));
    let reads = opened(&mut core);
    assert_eq!(reads["asks"].as_array().unwrap().len(), 2);
    assert_eq!(reads["asks"][0]["computer"], STUDIO);
    assert_eq!(reads["asks"][0]["operation"], "consent.history");
    assert_eq!(
        reads["asks"][0]["params"],
        r#"{"limit":50,"answered_by":"person"}"#
    );
    let until = reads["wake_at"].as_i64().unwrap();
    let heard = feed(&mut core, &reads["asks"][0], sample(BODY));
    let ticked = core.handle(json!({"tick": {"now": until}}));
    no_work(&ticked);
    let cabin = core.handle(
        json!({"heard": {"id": reads["asks"][1]["id"], "end": {"no_answer": {}}, "now": until}}),
    );
    no_work(&cabin);
    let list = page(&mut core);
    assert!(
        list["notes"].to_string().contains(MISSING),
        "the missing computer must be named"
    );
    assert_eq!(list["rows"].as_array().unwrap().len(), 3);
    let row = list["rows"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["refusal"] == true)
        .unwrap();
    let open_answer = core.handle(json!({"open_answer": {"row": row["key"]}}));
    let detail = core.ask(json!({"answer": {"now": NOW}}))["answer"].take();
    assert_eq!(detail["key"], row["key"]);
    assert!(!detail["facts"].as_array().unwrap().is_empty());

    let pressed = core.handle(json!({"press_delete": {"computer": STUDIO}}));
    no_work(&pressed);
    let asked = question(&mut core);
    assert_eq!(asked, question(&mut core));
    let confirmed = core.handle(json!({"confirm": {"id": asked["id"]}}));
    assert_eq!(confirmed["checks"].as_array().unwrap().len(), 1);
    assert_eq!(confirmed["checks"][0]["reason"], asked["reason"]);
    let check = json!({"checked": {"id": confirmed["checks"][0]["id"], "end": {"verified": {}}, "now": until}});
    let checked = core.handle(check.clone());
    assert_eq!(checked["deletes"].as_array().unwrap().len(), 1);
    let deletion = &checked["deletes"][0];
    assert_eq!(deletion["operation"], "consent.history_delete");
    assert_eq!(deletion["params"], r#"{"userPresence":"verified"}"#);
    assert!(deletion["until"].as_i64().unwrap() > until);
    assert_eq!(
        core.send(check),
        json!({"refused": {"bad_request": {"part": "id"}}})
    );
    no_work(&core.handle(json!({"tick": {"now": until}})));

    let response = sample("answer-history-v1/deleted.json");
    let end = if lost {
        json!({"not_known": {}})
    } else {
        answer(&response["steps"][1]["reply"])
    };
    let event = json!({"ended": {"id": deletion["id"], "end": end, "now": until + 1}});
    let ended = core.handle(event.clone());
    assert_eq!(ended["asks"].as_array().unwrap().len(), 1);
    assert_eq!(ended["deletes"], json!([]));
    assert_eq!(ended["asks"][0]["computer"], STUDIO);
    let after_end = page(&mut core);
    let second_end = core.send(event);
    assert_eq!(
        second_end,
        json!({"refused": {"bad_request": {"part": "id"}}})
    );
    assert_eq!(page(&mut core), after_end);

    let final_read = if lost {
        core.handle(json!({"heard": {"id": ended["asks"][0]["id"], "end": {"no_answer": {}}, "now": until + 2}}))
    } else {
        feed(
            &mut core,
            &ended["asks"][0],
            response["steps"][2]["reply"].clone(),
        )
    };
    let outcome = page(&mut core);
    assert_eq!(outcome["deletions"][0]["is_over"], true);
    assert_eq!(
        outcome["rows"].as_array().unwrap().len(),
        if lost { 3 } else { 1 }
    );
    let put_away = core.handle(json!({"put_away": {"computer": STUDIO}}));
    assert_eq!(page(&mut core)["deletions"], json!([]));

    json!({"turns": [first, paired, own, reads, heard, ticked, cabin, open_answer, pressed, confirmed, checked, ended, final_read, put_away],
        "pages": [list, after_end, outcome], "answers": [detail], "questions": [asked], "refusals": [second_end]})
}

#[test]
fn a_missing_computer_is_named_and_delete_work_is_given_once() {
    fixture(
        "history",
        json!({"deleted": story(false), "lost": story(true), "filtered": filter_story()}),
    );
}

fn filter_story() -> Value {
    let (mut core, first) = start();
    let paired = core.handle(computers(false));
    let read = opened(&mut core);
    let old = &read["asks"][0]["id"];
    let filtered = core.handle(json!({"choose_by": {"by": "everybody", "now": NOW + 1}}));
    assert_eq!(
        filtered["forget"],
        json!([old]),
        "the old read no longer counts"
    );
    assert_ne!(filtered["asks"][0]["id"], *old);
    let refusal =
        core.send(json!({"heard": {"id": old, "end": {"no_answer": {}}, "now": NOW + 1}}));
    assert_eq!(refusal, json!({"refused": {"bad_request": {"part": "id"}}}));
    let ticked = core.handle(json!({"tick": {"now": NOW + 1}}));
    no_work(&ticked);
    let unreadable = feed(
        &mut core,
        &filtered["asks"][0],
        json!({"secret": "private reading"}),
    );
    assert_eq!(unreadable["unexpected"][0]["computer"], STUDIO);
    assert!(!unreadable.to_string().contains("private reading"));
    json!({"turns": [first, paired, read, filtered, ticked, unreadable], "pages": [page(&mut core)],
        "answers": [], "questions": [], "refusals": [refusal]})
}

#[test]
fn filter_changes_forget_old_reads_once() {
    filter_story();
}

#[test]
fn unreadable_requests_refuse_without_consuming_the_read_or_echoing_values() {
    let (mut core, _) = start();
    core.handle(computers(false));
    let read = opened(&mut core);
    let before = page(&mut core);
    let malformed = json!({"heard": {"id": read["asks"][0]["id"], "end": {"answer": {"body": "private body"}}, "now": NOW}});
    assert_eq!(
        core.send(malformed),
        json!({"refused": {"bad_request": {"part": "request"}}})
    );
    assert_eq!(page(&mut core), before);
    feed(&mut core, &read["asks"][0], sample(BODY));
    assert!(!page(&mut core)["rows"].as_array().unwrap().is_empty());
}

#[test]
fn a_panic_consumes_the_handle_without_leaking_its_payload() {
    let (mut core, _) = start();
    let state = &mut unsafe { &mut *core.ptr }.0;
    let reply = run(state, b"null", |_, _: ()| panic!("a private history body"));
    assert_eq!(unpack(reply), json!({"refused": {"panicked": {}}}));
    assert_eq!(
        core.raw_ask(json!({"page": {"now": NOW}})),
        json!({"refused": {"ended": {}}})
    );
    assert_eq!(
        core.send(json!({"close": {}})),
        json!({"refused": {"ended": {}}})
    );
}
