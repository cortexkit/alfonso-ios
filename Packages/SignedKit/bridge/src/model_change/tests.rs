//! Every event goes through the C calls, as the app hands it over.

use std::{fs, ptr, slice};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Value, json};

use super::*;
use crate::signed_kit_free_reply;

struct Wire(*mut RulesModelChange);

impl Drop for Wire {
    fn drop(&mut self) {
        // SAFETY: the handle comes from `rules_model_change_new`, and nobody uses it after this.
        unsafe { rules_model_change_free(self.0) };
    }
}

fn read(call: impl FnOnce(*mut Reply)) -> Value {
    let mut reply = Reply {
        bytes: ptr::null_mut(),
        len: 0,
    };
    call(&mut reply);
    // SAFETY: the call has written the reply, which is read before it's freed.
    unsafe {
        let says = serde_json::from_slice(slice::from_raw_parts(reply.bytes, reply.len));
        signed_kit_free_reply(&mut reply);
        says.unwrap()
    }
}

impl Wire {
    fn new() -> Self {
        let rules = rules_model_change_new();
        assert!(!rules.is_null());
        Self(rules)
    }

    fn raw(&self, event: &Value) -> Value {
        let request = event.to_string();
        // SAFETY: the handle is alive, and the request outlives the call.
        read(|reply| unsafe {
            rules_model_change_handle(self.0, request.as_ptr(), request.len(), reply);
        })
    }

    fn tell(&self, event: Value) -> Value {
        let says = self.raw(&event);
        says.get("ok")
            .unwrap_or_else(|| panic!("{event}: {says}"))
            .clone()
    }

    fn costs(&self, id: &Value, answer: &Value) -> Value {
        let body = STANDARD.encode(answer.to_string());
        self.tell(json!({"costs": {"id": id, "answer": {"answer": {"body": body}}}}))
    }
}

fn row_of(change: &Value, facts: &Value) -> Value {
    let request =
        json!({"change": STANDARD.encode(change.to_string()), "facts": facts}).to_string();
    // SAFETY: the request outlives the call.
    read(|reply| unsafe { rules_model_change_row(request.as_ptr(), request.len(), reply) })
}

fn model(name: &str) -> Value {
    json!({"selection": {"provider": "example", "model": name}, "name": name, "full": name})
}

fn facts(turn: Value) -> Value {
    json!({
        "languages": ["en"], "fonso": "Juniper", "picked": model("Next"), "current": model("Old"),
        "pays": {"plan": {"name": null}}, "turn": turn, "around": {
            "computer": {"name": "Studio", "id": null},
            "names": {"computers": {}, "fonsos": {}, "projects": {}, "providers": {"example": "Example"}, "modules": {}},
        },
    })
}

fn running() -> Value {
    json!({"running": {"run_id": "run-1"}})
}

fn costs(ask: bool) -> Value {
    let selection = |name| json!({"provider": "example", "model": name});
    json!({
        "run_id": "run-1", "basis": "basis-1", "current": selection("Old"), "model": selection("Next"), "ask": ask,
        "next_step": if ask { json!([{"code": "reasoning_lost", "values": {}}]) } else { json!([]) },
        "next_run": [],
    })
}

/// The words of a sentence, whatever its pieces are.
fn text(sentence: &Value) -> String {
    let pieces = sentence["pieces"].as_array().unwrap();
    pieces
        .iter()
        .flat_map(|piece| piece.as_object().unwrap().values())
        .filter_map(|piece| piece["text"].as_str())
        .collect()
}

#[test]
fn a_change_that_costs_nothing_goes_out_without_a_sheet() {
    let wire = Wire::new();
    let says = wire.tell(json!({"pick": {"facts": facts(json!({"none": {}}))}}));
    assert_eq!(
        says,
        json!({"does": {"send": {"model": {"provider": "example", "model": "Next"}, "model_from": null, "model_basis": null}}, "sheet": null})
    );
    let says = wire.tell(json!({"pick": {"facts": facts(running())}}));
    assert!(says["sheet"].is_null());
    let says = wire.costs(&says["does"]["read"]["id"], &costs(false));
    assert_eq!(says["does"]["send"]["model_from"], "next_step");
    assert_eq!(says["does"]["send"]["model_basis"], "basis-1");
}

#[test]
fn the_sheet_has_its_words_and_buttons_and_a_press_sends_once() {
    let wire = Wire::new();
    let says = wire.tell(json!({"pick": {"facts": facts(running())}}));
    let id = says["does"]["read"]["id"].clone();
    let reading = wire.tell(json!({"slow": {}}));
    assert_eq!(reading["sheet"]["lines"][0]["kind"], "reading");
    let open = wire.costs(&id, &costs(true));
    assert!(open["does"].is_null());
    let sheet = &open["sheet"];
    assert!(text(&sheet["title"]).contains("Juniper") && text(&sheet["title"]).contains("Next"));
    assert_eq!(sheet["title"]["language"], "en");
    let ids: Vec<_> = sheet["buttons"]
        .as_array()
        .unwrap()
        .iter()
        .map(|button| (button["id"].as_str().unwrap(), button["filled"] == true))
        .collect();
    assert_eq!(
        ids,
        [("now", false), ("after_turn", true), ("cancel", false)]
    );
    let sent = wire.tell(json!({"press": {"button": "now"}}));
    assert_eq!(sent["does"]["send"]["model_basis"], "basis-1");
    assert!(sent["sheet"].is_null());
    let again = wire.tell(json!({"press": {"button": "now"}}));
    assert_eq!(again, json!({"does": null, "sheet": null}));
}

/// Both choices ask for the first time, and the answer to the older one comes last.
#[test]
fn an_answer_for_an_earlier_pick_is_passed_over() {
    let wire = Wire::new();
    let first = wire.tell(json!({"pick": {"facts": facts(running())}}));
    let second = wire.tell(json!({"pick": {"facts": facts(running())}}));
    let (first, second) = (&first["does"]["read"]["id"], &second["does"]["read"]["id"]);
    assert_ne!(first, second);
    assert_eq!(
        wire.costs(first, &costs(false)),
        json!({"does": null, "sheet": null})
    );
    assert!(wire.costs(second, &costs(false))["does"]["send"].is_object());
}

#[test]
fn a_waiting_change_has_a_row_and_opens_its_sheet() {
    let running_model = json!({"provider": "example", "model": "Old"});
    let change =
        json!({"running": running_model, "from": "next_run", "sinceMs": 1_798_420_000_000_i64});
    let row = &row_of(&change, &facts(running()))["ok"]["row"];
    assert!(text(&row["text"]).contains("Next") && row["problem"] == false);
    assert!(text(&row["keep"]).contains("Old"));

    let wire = Wire::new();
    let raw = STANDARD.encode(change.to_string());
    let says = wire.tell(json!({"waiting": {"change": raw, "facts": facts(running())}}));
    assert!(says["does"]["read"].is_object() && says["sheet"].is_object());
    let kept = wire.tell(json!({"press": {"button": "keep"}}));
    assert_eq!(kept["does"]["send"]["model"], running_model);
    assert_eq!(kept["does"]["send"]["model_from"], "next_run");
}

#[test]
fn what_cant_be_read_changes_nothing() {
    let wire = Wire::new();
    let says = wire.tell(json!({"pick": {"facts": facts(running())}}));
    let id = &says["does"]["read"]["id"];
    for (event, part) in [
        (json!({"press": {"button": "later"}}), "button"),
        (json!({"unknown": {}}), "event"),
        (
            json!({"waiting": {"change": STANDARD.encode("{}"), "facts": facts(running())}}),
            "change",
        ),
    ] {
        let refused = wire.raw(&event);
        assert_eq!(refused["refused"]["bad_request"]["part"], part, "{event}");
    }
    assert!(wire.costs(id, &costs(false))["does"]["send"].is_object());
    assert!(row_of(&json!({}), &facts(running()))["ok"]["row"].is_null());
    assert_eq!(rules_model_change_opens_after(), 700);
}

/// What the runner for OpenCode, Pi, Claude Code and Antigravity answers, as it was recorded.
#[test]
fn recorded_answers_open_a_sheet_or_send_at_once() {
    let folder = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../AlfonsoTests/Fixtures/thalamus-model-change-costs-v1-pretag"
    );
    let play = |name: &str| {
        let bytes = fs::read(format!("{folder}/{name}.reply.json")).unwrap();
        let wire = Wire::new();
        let says = wire.tell(json!({"pick": {"facts": facts(running())}}));
        wire.costs(
            &says["does"]["read"]["id"],
            &serde_json::from_slice(&bytes).unwrap(),
        )
    };
    for (name, from) in [
        ("same-model", "next_step"),
        ("effort-costs-nothing", "next_step"),
        ("no-turn-runs", "next_run"),
        ("turn-with-its-own-model", "next_run"),
    ] {
        let says = play(name);
        assert_eq!(says["does"]["send"]["model_from"], from, "{name}");
        assert!(says["sheet"].is_null(), "{name}");
    }
    for (name, lines, can_be_now) in [
        ("effort-costs-the-cache", 1, true),
        ("another-model", 2, true),
        ("a-smaller-model", 5, true),
        ("not-offered", 3, false),
        ("a-cost-without-a-number", 1, true),
        ("costs-unknown", 1, true),
    ] {
        let says = play(name);
        assert!(says["does"].is_null(), "{name}");
        let sheet = &says["sheet"];
        assert_eq!(sheet["lines"].as_array().unwrap().len(), lines, "{name}");
        assert_eq!(sheet["buttons"][0]["id"] == "now", can_be_now, "{name}");
    }
    let kind = |name| play(name)["sheet"]["lines"][0]["kind"].clone();
    assert_eq!(kind("a-cost-without-a-number"), "cost");
    assert_eq!(kind("costs-unknown"), "problem");
    let why = &play("not-offered")["sheet"]["lines"][0];
    assert_eq!(why["kind"], "problem");
    assert_eq!(
        text(&why["says"]),
        "Next can’t work at the moment: other-model isn’t available on Studio."
    );
}
