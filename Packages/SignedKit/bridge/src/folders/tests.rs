use super::*;
use crate::rules_handle::{
    run,
    tests::{Core, answer, fixture, refusal_with_a_reason, sample, unpack},
};
use serde_json::json;

const STUDIO: &str = "studio";
const NOW: i64 = 11_000;

fn start() -> (Core<RulesFolders>, Value) {
    Core::new(
        br#"{"languages":["en"]}"#,
        rules_folders_new,
        rules_folders_handle,
        rules_folders_ask,
        rules_folders_free,
    )
}

fn computers() -> Value {
    json!({"computers": {"computers": [{"key": STUDIO, "name": "Studio", "mark": "12ab", "is_starting": false,
        "session": {"number": 1, "lists": true, "approves_projects": true, "approves_workspaces": true}}]}})
}

fn page(core: &mut Core<RulesFolders>) -> Value {
    core.ask(json!({"page": {"now": NOW}}))["page"].take()
}

fn opened(core: &mut Core<RulesFolders>) -> Value {
    core.handle(json!({"open": {"computer": STUDIO}}))
}

fn heard(core: &mut Core<RulesFolders>, read: &Value, body: &Value) -> Value {
    core.handle(json!({"heard": {"id": read["asks"][0]["id"], "end": answer(body)}}))
}

fn recorded(file: &str, name: &str) -> Value {
    sample(&format!("projects-place-v1.18/{file}.json"))
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|one| one["case"] == name)
        .unwrap()
        .take()
}

fn before_approval(proof: &Value) -> Value {
    // The recording starts after approval. Keep the same folder and registration, but put it back in its untapped state.
    let mut project = proof["result"]["projects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["projectId"] == "pj-single")
        .unwrap()
        .clone();
    project["rootRecords"][0]["approval"] = json!({"state": "unapproved"});
    json!({"result": {"workspaces": [], "projects": [project]}})
}

fn story(lost: bool) -> Value {
    let (mut core, first) = start();
    let paired = core.handle(computers());
    let read = opened(&mut core);
    assert_eq!(read["asks"].as_array().unwrap().len(), 1);
    assert_eq!(read["asks"][0]["operation"], "enumerate");
    assert_eq!(read["asks"][0]["params"], "{}");
    let proof = recorded("paired-folder-approval", "desktop-check-lost-approval")["reply"].clone();
    let before = before_approval(&proof);
    let seen = heard(&mut core, &read, &before);
    let list = page(&mut core);
    let row = &list["projects"][0];
    assert!(row["button"].is_object());
    let pressed = core.handle(json!({"press": {"row": row["key"]}}));
    let checking = page(&mut core);
    assert!(checking["sheet"]["approve"].is_null());
    let fresh = heard(&mut core, &pressed, &before);
    let ready = page(&mut core);
    assert_eq!(ready, page(&mut core));
    assert!(ready["sheet"]["approve"].is_object());
    let approve = json!({"approve": {"id": ready["sheet"]["id"]}});
    let approved = core.handle(approve.clone());
    assert_eq!(approved["approvals"].as_array().unwrap().len(), 1);
    assert_eq!(approved["asks"], json!([]));
    let sent = &approved["approvals"][0];
    let recording = recorded("approve-confirmed", "root-checked-match-phone");
    assert_eq!(sent["operation"], recording["request"]["method"]);
    assert_eq!(
        serde_json::from_str::<Value>(sent["params"].as_str().unwrap()).unwrap(),
        recording["request"]["params"]
    );
    assert_eq!(
        sent["params"],
        r#"{"root":"/fixture/single","expected_registration_epoch":"00000000000000000000000000000001"}"#
    );
    let repeated = core.send(approve);
    assert_eq!(
        repeated,
        json!({"refused": {"bad_request": {"part": "id"}}})
    );
    let waiting = page(&mut core);

    let end = if lost {
        json!({"not_known": {}})
    } else {
        answer(&recording["reply"])
    };
    let event = json!({"ended": {"id": sent["id"], "end": end}});
    let ended = core.handle(event.clone());
    assert_eq!(ended["asks"].as_array().unwrap().len(), 1);
    assert_eq!(ended["approvals"], json!([]));
    let second_end = core.send(event);
    assert_eq!(
        second_end,
        json!({"refused": {"bad_request": {"part": "id"}}})
    );
    let reading = page(&mut core);
    let verified = heard(&mut core, &ended, &proof);
    let after = page(&mut core);
    let final_row = after["projects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["key"] == row["key"])
        .unwrap();
    assert!(final_row["button"].is_null());
    assert_ne!(
        reading["projects"][0]["status"], final_row["status"],
        "only the list proves approval"
    );
    assert!(final_row["status"].to_string().contains("Approved"));
    let unpaired = core.handle(json!({"computers": {"computers": []}}));
    let gone = page(&mut core);
    assert!(gone.is_null());

    json!({"turns": [first, paired, read, seen, pressed, fresh, approved, ended, verified, unpaired],
        "pages": [list, checking, ready, waiting, reading, after, gone], "refusals": [repeated, second_end]})
}

fn hidden_path() -> Value {
    let (mut core, first) = start();
    let paired = core.handle(computers());
    let read = opened(&mut core);
    // A right-to-left override must be visible, and the row must not offer approval.
    let root = "/work/a\u{202e}b";
    let body = json!({"workspaces": [], "projects": [{"projectId": "a", "name": "A\u{200b}",
        "roots": [root], "rootRecords": [{"root": root, "identity": "bound", "registrationEpoch": "00000000000000000000000000000001",
            "approval": {"state": "unapproved"}}]}]});
    let seen = heard(&mut core, &read, &body);
    let list = page(&mut core);
    let row = &list["projects"][0];
    assert!(row["button"].is_null());
    assert!(row["status"].is_object());
    assert_eq!(
        row["path"][1]["parts"],
        json!([{"words": {"text": "a"}}, {"code": {"text": r"\u202e"}}, {"words": {"text": "b"}}])
    );
    assert_eq!(row["name"][1], json!({"code": {"text": r"\u200b"}}));
    json!({"turns": [first, paired, read, seen], "pages": [list], "refusals": []})
}

#[test]
fn an_approval_leaves_once_and_only_the_list_proves_it() {
    fixture(
        "folders",
        json!({"approved": story(false), "lost": story(true), "hidden": hidden_path()}),
    );
}

#[test]
fn a_computers_reason_stands_beside_what_it_refused() {
    let (mut core, _) = start();
    core.handle(computers());
    let read = opened(&mut core);
    let (end, causes) = refusal_with_a_reason("store_error");
    core.handle(json!({"heard": {"id": read["asks"][0]["id"], "end": end}}));
    assert_eq!(page(&mut core)["causes"], json!(causes));

    let proof = recorded("paired-folder-approval", "desktop-check-lost-approval")["reply"].clone();
    let before = before_approval(&proof);
    let read = core.handle(json!({"look": {}}));
    heard(&mut core, &read, &before);
    let row = page(&mut core)["projects"][0].take();
    let pressed = core.handle(json!({"press": {"row": row["key"]}}));
    heard(&mut core, &pressed, &before);
    let sheet = page(&mut core)["sheet"]["id"].take();
    let approved = core.handle(json!({"approve": {"id": sheet}}));
    let ended = core.handle(json!({"ended": {"id": approved["approvals"][0]["id"], "end": end}}));
    heard(&mut core, &ended, &before);
    let after = page(&mut core);
    assert_eq!(after["causes"], Value::Null);
    assert_eq!(after["projects"][0]["causes"], json!(causes));
}

#[test]
fn a_hidden_path_character_stays_visible_and_cannot_be_approved() {
    hidden_path();
}

#[test]
fn unreadable_requests_refuse_without_consuming_the_read_or_echoing_values() {
    let (mut core, _) = start();
    core.handle(computers());
    let read = opened(&mut core);
    let before = page(&mut core);
    let malformed = json!({"heard": {"id": read["asks"][0]["id"], "end": {"answer": {"body": "private path"}}}});
    assert_eq!(
        core.send(malformed),
        json!({"refused": {"bad_request": {"part": "request"}}})
    );
    assert_eq!(page(&mut core), before);
    heard(&mut core, &read, &recorded("list", "list")["reply"]);
    assert!(!page(&mut core)["projects"].as_array().unwrap().is_empty());
}

#[test]
fn a_panic_consumes_the_handle_without_leaking_its_payload() {
    let (mut core, _) = start();
    let state = &mut unsafe { &mut *core.ptr }.0;
    let reply = run(state, b"null", |_, _: ()| panic!("a private folder path"));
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

/// The page of one project never borrows a folder from another one, and says so when the list doesn't have the project.
#[test]
fn a_page_can_be_about_one_project() {
    let (mut core, _) = start();
    let _ = core.handle(computers());
    let read = opened(&mut core);
    let proof = recorded("paired-folder-approval", "desktop-check-lost-approval")["reply"].clone();
    let _ = heard(&mut core, &read, &before_approval(&proof));
    let whole = page(&mut core);
    let mut of =
        |project: &str| core.ask(json!({"page": {"now": NOW, "project": project}}))["page"].take();
    let its = of("pj-single");
    assert_eq!(its["projects"], whole["projects"]);
    assert_eq!(
        (&its["nothing"], &its["is_reading"]),
        (&json!(false), &json!(false))
    );
    assert_eq!(its["notes"], json!([]));
    let gone = of("pj-gone");
    assert_eq!(
        (&gone["projects"], &gone["nothing"]),
        (&json!([]), &json!(false))
    );
    assert_eq!(gone["notes"].as_array().unwrap().len(), 1);
    assert!(gone["retry"].is_object());
}
