use super::{independent::*, *};

const SAMPLES: &str = include_str!("../../fixtures/bot_links/bot-links-v1/operations.json");
const ALL: &str = "all_states_and_roles";
const JUNIPER: &str = "cb_000000000001";
const MAPLE: &str = "cb_000000000002";
const CLIO_DISCORD: &str = "cb_00000000000e";
const RESTORED: &str = "cb_000000000015";
const AT: i64 = 1_000;

fn sample(name: &str) -> Value {
    let all: Value = serde_json::from_str(SAMPLES).unwrap();
    all["samples"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["name"] == name)
        .unwrap_or_else(|| panic!("missing sample {name}"))
        .clone()
}

fn body(name: &str) -> Value {
    sample(name)["reply"]["body"].clone()
}

fn heard(body: &Value) -> Value {
    json!({"body": {"text": body.to_string()}})
}

fn computer(name: &str) -> Value {
    json!({"id": "birch", "name": name})
}

fn fonso(id: &str, name: &str) -> Value {
    json!({"id": id, "name": name, "computer": computer("studio")})
}

fn text(sentence: &Value) -> String {
    sentence["pieces"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|piece| {
            ["words", "name", "quote"]
                .iter()
                .find_map(|tag| piece[tag]["text"].as_str())
        })
        .collect()
}

fn button(buttons: &Value, label: &str) -> Value {
    buttons
        .as_array()
        .unwrap()
        .iter()
        .find(|one| !one.is_null() && text(&one["label"]) == label)
        .unwrap_or_else(|| panic!("missing button {label}"))
        .clone()
}

fn person(page: &Value, name: &str) -> Value {
    page["people"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| text(&one["name"]).contains(name))
        .unwrap_or_else(|| panic!("missing person {name}"))
        .clone()
}

fn reply() -> Reply {
    Reply {
        bytes: std::ptr::null_mut(),
        len: 0,
    }
}

fn unpack(mut reply: Reply) -> Value {
    let bytes = unsafe { std::slice::from_raw_parts(reply.bytes, reply.len) };
    let value = serde_json::from_slice(bytes);
    unsafe { crate::signed_kit_free_reply(&mut reply) };
    value.unwrap()
}

fn ok(mut reply: Value) -> Value {
    assert!(reply["ok"].is_object(), "bridge refused a test request");
    reply["ok"]["value"].take()
}

struct Core {
    handle: *mut RulesBotLinks,
}

impl Core {
    fn new(id: &str, name: &str) -> Self {
        Self::for_fonso(fonso(id, name))
    }

    fn for_fonso(fonso: Value) -> Self {
        let start = json!({"fonso": fonso, "languages": ["en"]}).to_string();
        let mut out = reply();
        let handle = unsafe { rules_bot_links_new(start.as_ptr(), start.len(), &mut out) };
        assert!(unpack(out)["ok"].is_object());
        assert!(!handle.is_null());
        Self { handle }
    }

    fn raw(&mut self, request: &str) -> Value {
        let mut out = reply();
        unsafe { rules_bot_links_handle(self.handle, request.as_ptr(), request.len(), &mut out) };
        unpack(out)
    }

    fn event(&mut self, event: Value) -> Value {
        ok(self.raw(&event.to_string()))
    }

    fn said(&mut self, github: Value, chats: Value) {
        assert!(
            self.event(json!({"said": {"github": github, "chats": chats}}))
                .is_null()
        );
    }

    fn chats(&mut self, body: &Value) {
        self.said(json!({"not_offered": {}}), heard(body));
    }

    fn draw(&mut self, what: Value) -> Value {
        self.event(json!({"draw": {"what": what, "clock": {"now": 1_800_000_000_000_i64, "turns": [{"from": 0, "seconds": 0}]}}}))
    }

    fn page(&mut self) -> Value {
        self.draw(json!({"page": {}}))["page"].take()
    }

    fn chat(&mut self, id: &str) -> Value {
        self.draw(json!({"chat": {"id": id}}))["chat"].take()
    }

    fn setup(&mut self, service: &str) -> Value {
        self.draw(json!({"setup": {"service": service}}))["setup"].take()
    }

    fn press(&mut self, button: &Value) -> Value {
        self.event(json!({"press": {"number": button["number"], "labels": []}}))
    }

    fn send(&mut self, button: &Value) -> Value {
        let pressed = self.press(button);
        if let Some(question) = pressed.get("ask") {
            self.press(&question["yes"])["send"].take()
        } else {
            pressed["send"].clone()
        }
    }

    fn answered(&mut self, send: &Value, answer: Value) -> Value {
        self.event(json!({"answered": {"number": send["number"], "answer": answer, "at": AT}}))
    }

    fn save_button(&mut self, service: &str) -> Value {
        let setup = self.setup(service);
        let buttons = setup["steps"]
            .as_array()
            .unwrap()
            .iter()
            .map(|one| one["button"].clone())
            .collect();
        button(&Value::Array(buttons), "Connect")
    }

    fn saved(&mut self, form: &Value, entry: Value) -> Value {
        self.event(json!({"saved": {"number": form["number"], "entry": entry}}))
    }

    fn connect(&mut self, service: &str, credential: &str) -> Value {
        let button = self.save_button(service);
        let form = self.press(&button)["save"].take();
        self.saved(&form, json!({"id": credential, "incarnation": "inc_1"}))
    }

    fn change(&self, send: &Value) -> Change {
        // Inspect only the pending crate value, not its projection, to compare the original request bytes and words.
        let live = unsafe { &*self.handle }.0.as_ref().unwrap();
        live.pending[&send["number"].as_u64().unwrap()]
            .change
            .clone()
    }

    fn play(&mut self, name: &str, send: &Value) -> Value {
        let sample = sample(name);
        let expected = &sample["request"];
        let change = self.change(send);
        let request = change.request();
        let sent = send["body"].as_str().unwrap();
        // The recording stores a JSON value, with its keys in a different order than the crate's request text.
        assert_eq!(
            serde_json::from_str::<Value>(sent).unwrap(),
            *expected,
            "{name}"
        );
        assert_eq!(sent.as_bytes(), request.body.as_bytes(), "{name}");
        assert_eq!(send["operation"], expected["method"], "{name}");
        assert_eq!(send["part"], request.part);
        assert_eq!(send["wait_ms"], request.wait.as_millis() as u64);
        assert_eq!(send["checks"], change.asks_check());
        let body = sample["reply"]["body"].to_string();
        let after = change.answered(body.as_bytes(), AT);
        let tag = if sample["reply"]["frame"] == "error" {
            "refused"
        } else {
            "body"
        };
        let crossed = self.answered(send, json!({tag: {"text": body}}));
        assert_eq!(
            crossed["sentences"],
            words::after(Language::English, &after).say(),
            "{name}"
        );
        crossed
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        unsafe { rules_bot_links_free(self.handle) };
    }
}

use crate::say::Say;

fn waiting(id: &str, agent: &str) -> Value {
    let mut list = body(ALL);
    let people = list["people"].as_array_mut().unwrap();
    people.retain(|one| one["person_id"] != id || one["role"] == "allowed");
    let one = people
        .iter_mut()
        .find(|one| one["person_id"] == id)
        .unwrap()
        .as_object_mut()
        .unwrap();
    one.remove("all");
    one.insert("role".into(), json!("waiting"));
    one.insert("fonsos".into(), json!([agent]));
    list
}

#[test]
fn an_older_allow_uses_only_the_name_drawn_then() {
    let mut core = Core::new("agent_cedar", "Cedar");
    let mut list = waiting("cp_fixture_sam", "agent_cedar");
    core.chats(&list);
    let page = core.page();
    let row = page["rows"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["key"]["chat"]["id"] == MAPLE)
        .unwrap();
    let id = row["key"]["chat"]["id"].as_str().unwrap();
    let old = person(&core.chat(id), "Sam Ortiz");
    let allow = button(&old["buttons"], "Allow for Cedar");
    let sam = list["people"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|one| one["person_id"] == "cp_fixture_sam")
        .unwrap();
    sam["name"] = json!("A changed name");
    core.chats(&list);
    let new = person(&core.chat(id), "A changed name");
    assert_eq!(old["key"], new["key"]);
    let send = core.send(&allow);
    assert_eq!(
        send["body"],
        r#"{"method":"chat_people.allow","params":{"person_id":"cp_fixture_sam","agent_id":"agent_cedar","shown":{"name":"Sam Ortiz","handle":"sam"}}}"#
    );
    assert_eq!(core.play("allow", &send)["then"], "read");
}

#[test]
fn an_unreadable_list_is_not_an_empty_list() {
    let mut core = Core::new("agent_clio", "Clio");
    core.chats(&body("empty"));
    assert_eq!(core.page()["count"], 0);
    core.said(
        heard(&json!({"state": "none"})),
        json!({"body": {"text": "unreadable"}}),
    );
    let page = core.page();
    assert!(page["count"].is_null());
    assert_eq!(page["trouble"].as_array().unwrap().len(), 1);
    let offers = page["offers"].as_array().unwrap();
    assert_eq!(offers.len(), 1);
    assert_eq!(offers[0]["place"], "github");
    assert!(offers[0]["connect"].is_null());
    assert!(core.setup("telegram").is_null());
}

#[test]
fn the_page_keeps_reading_separate_from_silence_and_a_partial_list() {
    let mut core = Core::new("agent_clio", "Clio");
    core.said(json!({"reading": {}}), json!({"reading": {}}));
    let reading = core.page();
    assert_eq!(reading["is_reading"], true);
    assert!(reading["count"].is_null());
    assert_eq!(reading["trouble"], json!([]));

    core.said(json!({"no_answer": {}}), json!({"no_answer": {}}));
    let silent = core.page();
    assert_eq!(silent["is_reading"], false);
    assert!(silent["count"].is_null());
    assert_eq!(silent["trouble"].as_array().unwrap().len(), 2);

    let mut partial = body(ALL);
    let bot = partial["bots"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|bot| bot["bot_id"] == CLIO_DISCORD)
        .unwrap();
    bot["state"] = json!(7);
    core.chats(&partial);
    let page = core.page();
    assert!(page["count"].is_null());
    assert_eq!(page["rows"].as_array().unwrap().len(), 1);
    assert_eq!(page["trouble"].as_array().unwrap().len(), 1);
    assert!(
        !page["offers"]
            .as_array()
            .unwrap()
            .iter()
            .any(|offer| offer["place"] == "discord")
    );
}

#[test]
fn only_the_last_two_drawings_can_be_pressed_once() {
    let mut core = Core::new("agent_clio", "Clio");
    core.chats(&body(ALL));
    let first = core.chat(JUNIPER)["remove"].take();
    let second = core.chat(JUNIPER)["remove"].take();
    core.setup("slack");
    core.chat(JUNIPER);
    assert!(core.press(&first).is_null());
    assert!(core.press(&json!({"number": u64::MAX})).is_null());
    let question = core.press(&second)["ask"].take();
    assert!(core.press(&second).is_null());
    core.page();
    core.chat(JUNIPER);
    let send = core.send(&question["yes"]);
    assert_eq!(send["operation"], "chat_bots.remove");
    assert!(core.press(&question["yes"]).is_null());
    assert_eq!(
        core.play("remove_telegram", &send)["delete"],
        "apikey:juniper"
    );
    assert!(
        core.answered(&send, heard(&body("remove_telegram")))
            .is_null()
    );

    let button = core.chat(JUNIPER)["remove"].take();
    let question = core.press(&button)["ask"].take();
    core.page();
    core.page();
    assert!(core.press(&question["yes"]).is_null());
}

#[test]
fn a_lost_removal_needs_a_fresh_list_and_never_resends_itself() {
    for is_gone in [false, true] {
        let mut core = Core::new("agent_clio", "Clio");
        core.chats(&body(ALL));
        let button = core.chat(JUNIPER)["remove"].take();
        let send = core.send(&button);
        let lost = json!({"lost": {}});
        assert_eq!(core.answered(&send, lost.clone()), json!({"is_open": true}));
        core.chats(&json!(null));
        assert_eq!(core.answered(&send, lost.clone()), json!({"is_open": true}));
        core.chats(&body(if is_gone { "empty" } else { ALL }));
        let after = core.answered(&send, lost.clone());
        assert!(after["take_back"].is_null());
        assert_eq!(after["then"], "nothing");
        assert!(core.answered(&send, lost).is_null());
        if is_gone {
            assert!(after["again"].is_null());
            assert_eq!(after["delete"], "apikey:juniper");
        } else {
            assert!(after["delete"].is_null());
            assert_eq!(
                text(&after["sentences"][0]),
                "No answer came. This is how it stands now."
            );
            assert_eq!(text(&after["again"]["label"]), "Remove");
            core.page();
            let retry = core.send(&after["again"]);
            assert_ne!(retry["number"], send["number"]);
            assert_eq!(retry["body"], send["body"]);
            assert!(core.press(&after["again"]).is_null());
        }
    }
}

#[test]
fn an_unreadable_answer_stays_open_for_loss_but_does_not_count_twice() {
    let mut core = Core::new("agent_clio", "Clio");
    core.chats(&body(ALL));
    let button = core.chat(JUNIPER)["remove"].take();
    let send = core.send(&button);
    assert_eq!(
        core.answered(&send, json!({"body": {"text": "unreadable"}}))["then"],
        "read_and_ask"
    );
    assert!(
        core.answered(&send, heard(&body("remove_telegram")))
            .is_null()
    );
    let lost = json!({"lost": {}});
    assert_eq!(core.answered(&send, lost.clone()), json!({"is_open": true}));
    core.chats(&body(ALL));
    let retry = core.answered(&send, lost)["again"].take();
    assert!(retry.is_object());
    core.page();
    core.page();
    assert!(core.press(&retry).is_null());
}

#[test]
fn recorded_connects_and_their_refusals_cross_as_crate_requests() {
    for (name, service, key) in [
        ("telegram_connect", "telegram", "apikey:juniper"),
        ("discord_connect", "discord", "apikey:maple"),
        ("connect_workspace", "slack", "apikey:oak-manager"),
        ("operator_only", "telegram", "apikey:juniper"),
        ("verify_refused", "telegram", "apikey:juniper"),
        ("token_refused", "telegram", "apikey:juniper"),
        ("service_unreachable", "discord", "apikey:maple"),
        ("token_missing", "telegram", "apikey:juniper"),
        ("vault_unavailable", "telegram", "apikey:juniper"),
        ("agent_unknown", "telegram", "apikey:juniper"),
    ] {
        let mut core = Core::new("agent_cedar", "Cedar");
        core.chats(&body("empty"));
        let send = core.connect(service, key);
        let after = core.play(name, &send);
        if name == "token_refused" {
            let take_back = &after["take_back"];
            assert_eq!(take_back["part"], "claustrum");
            assert_eq!(take_back["operation"], "key.take_back");
            assert_eq!(take_back["checks"], false);
        }
        if name == "verify_refused" {
            assert_eq!(text(&after["again"]["label"]), "Connect");
            let retry = core.press(&after["again"]);
            assert_eq!(retry["send"]["body"], send["body"]);
            assert!(retry["save"].is_null());
        }
    }

    // The setup sees a connected workspace before it offers a per-Fonso bot. The recorded refusal
    // is still possible if the workspace was disconnected after the drawing.
    for (name, id, called) in [
        ("slack_connect", "agent_fixture", "Fonso"),
        ("already_connected", "agent_fixture", "Fonso"),
        ("slack_not_connected", "agent_cedar", "Cedar"),
    ] {
        let mut core = Core::new(id, called);
        let mut list = body("slack_pending");
        list["bots"] = json!([]);
        core.chats(&list);
        let button = core.save_button("slack");
        let send = core.send(&button);
        core.play(name, &send);
    }
}

#[test]
fn save_connect_and_leave_wait_for_the_list_and_take_back_once() {
    let mut core = Core::new("agent_cedar", "Cedar");
    let empty = body("empty");
    core.chats(&empty);
    let page = core.page();
    let telegram = page["offers"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["place"] == "telegram")
        .unwrap();
    assert_eq!(
        core.press(&telegram["connect"]),
        json!({"setup": {"service": "telegram"}})
    );
    let button = core.save_button("telegram");
    let labels = [bot_links::label(bot_links::Service::Telegram, "Cedar", &[])];
    let form =
        core.event(json!({"press": {"number": button["number"], "labels": labels}}))["save"].take();
    assert_eq!(form["provider"], "telegram-bot");
    assert_eq!(form["fields"], json!(["bot_token"]));
    assert_ne!(form["label"], labels[0]);
    let leave = json!({"left": {"number": form["number"]}});
    assert!(core.event(leave.clone()).is_null());
    let key = json!({"id": "apikey:juniper", "incarnation": "inc_1"});
    let send = core.saved(&form, key.clone());
    assert!(core.saved(&form, key).is_null());
    assert!(core.event(leave.clone()).is_null());
    core.play("telegram_connect", &send);
    assert!(core.event(leave.clone()).is_null());
    core.chats(&body(ALL));
    assert!(core.event(leave.clone()).is_null());
    core.chats(&empty);
    let back = core.event(leave.clone());
    assert_eq!(
        back["body"],
        r#"{"method":"key.take_back","params":{"id":"apikey:juniper","incarnation":"inc_1"}}"#
    );
    assert!(core.event(leave).is_null());
    assert_eq!(core.answered(&back, heard(&json!({})))["then"], "nothing");

    let button = core.save_button("telegram");
    let form = core.press(&button)["save"].take();
    assert!(core.saved(&form, Value::Null).is_null());
    assert!(
        core.saved(&form, json!({"id": "no longer waiting"}))
            .is_null()
    );
}

#[test]
fn recorded_people_and_bot_changes_cross_as_crate_requests() {
    let mut cedar = Core::new("agent_cedar", "Cedar");
    let mut clio = Core::new("agent_clio", "Clio");
    let mut pine = Core::new("agent_pine", "Pine");
    let all = body(ALL);
    pine.chats(&waiting("cp_ada", "agent_pine"));
    let ada = person(&pine.chat("cb_000000000011"), "Ada");
    let send = pine.send(&button(&ada["more"], "Allow for all my Fonsos on Slack"));
    pine.play("allow_all", &send);

    let mut old = waiting("cp_ada", "agent_pine");
    let ada = old["people"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|one| one["person_id"] == "cp_ada")
        .unwrap();
    ada["name"] = json!("Old Ada");
    pine.chats(&old);
    let ada = person(&pine.chat("cb_000000000011"), "Old Ada");
    let send = pine.send(&button(&ada["more"], "Allow for all my Fonsos on Slack"));
    let after = pine.play("person_changed", &send);
    assert_eq!(after["beside"], ada["key"]);
    assert!(after["again"].is_null());

    clio.chats(&all);
    let sam = person(&clio.chat(CLIO_DISCORD), "Sam");
    let send = clio.send(&button(&sam["buttons"], "Ignore"));
    clio.play("ignore_while_allowed", &send);
    let mut was_waiting = all.clone();
    let max = was_waiting["people"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|one| one["person_id"] == "cp_ignored")
        .unwrap();
    max["role"] = json!("waiting");
    max["fonsos"] = json!(["agent_clio"]);
    clio.chats(&was_waiting);
    let max = person(&clio.chat(CLIO_DISCORD), "Max");
    let send = clio.send(&button(&max["buttons"], "Ignore"));
    clio.play("ignore", &send);

    cedar.chats(&all);
    let sam = person(&cedar.chat(MAPLE), "Sam");
    let send = cedar.send(&button(&sam["buttons"], "Remove"));
    cedar.play("remove_person_for_agent", &send);
    let mut was_owner = all.clone();
    was_owner["people"] = json!([{"handle": "sam", "name": "Sam Ortiz", "person_id": "cp_fixture_sam", "role": "owner", "service": "discord"}]);
    cedar.chats(&was_owner);
    let sam = person(&cedar.chat(MAPLE), "Sam");
    let send = cedar.send(&button(&sam["buttons"], "Not me…"));
    cedar.play("remove_person_everywhere", &send);

    let mut old = all.clone();
    let juniper = old["bots"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|one| one["bot_id"] == JUNIPER)
        .unwrap();
    juniper["agent_id"] = json!("agent_cedar");
    cedar.chats(&old);
    let question =
        cedar.event(json!({"give_to": {"id": JUNIPER, "other": fonso("agent_clio", "Clio")}}));
    let send = cedar.send(&question["yes"]);
    cedar.play("set_agent", &send);

    let mut fixture = Core::new("agent_fixture", "Fonso");
    fixture.chats(&body("slack_pending"));
    let remove = fixture.chat("cb_000000000013")["remove"].take();
    let send = fixture.send(&remove);
    fixture.play("remove_slack", &send);
    assert!(
        fixture
            .event(
                json!({"give_to": {"id": "cb_000000000013", "other": fonso("agent_clio", "Clio")}})
            )
            .is_null()
    );

    cedar.chats(&body("restored_and_connected"));
    let on = cedar.chat(RESTORED)["switch_on"].take();
    let send = cedar.send(&on);
    cedar.play("switch_on", &send);
}

#[test]
fn recorded_races_cross_even_if_the_drawn_list_did_not_know_yet() {
    let mut cedar = Core::new("agent_cedar", "Cedar");
    let mut clio = Core::new("agent_clio", "Clio");
    let mut before = body(ALL);
    let juniper = before["bots"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|one| one["bot_id"] == JUNIPER)
        .unwrap();
    juniper["bot_id"] = json!("cb_000000000012");
    clio.chats(&before);
    let remove = clio.chat("cb_000000000012")["remove"].take();
    clio.chats(&body(ALL));
    let send = clio.send(&remove);
    assert_eq!(clio.play("not_found", &send)["then"], "read");

    let mut before = body(ALL);
    let owner = before["people"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|one| one["person_id"] == "cp_owner")
        .unwrap();
    owner["role"] = json!("allowed");
    owner["service"] = json!("discord");
    owner["fonsos"] = json!(["agent_cedar"]);
    cedar.chats(&before);
    let owner = person(&cedar.chat(MAPLE), "Owner");
    let send = cedar.send(&button(&owner["buttons"], "Remove"));
    cedar.play("owner_is_for_all", &send);

    let restored = body("restored_and_connected");
    let mut before = restored.clone();
    before["bots"][1]["state"] = json!("connected");
    before["bots"][1].as_object_mut().unwrap().remove("reason");
    cedar.chats(&before);
    let link = cedar.chat(RESTORED)["this_is_me"].take();
    cedar.chats(&restored);
    let send = cedar.send(&link);
    cedar.play("bot_switched_off", &send);

    // These server refusals have words even though the recorded requests aren't available as phone presses:
    // an unknown service, a Slack transfer, and a list read (which is an app action, not a button).
    for name in ["bad_request", "one_fonso_per_app", "store_damaged"] {
        cedar.chats(&body("empty"));
        let send = cedar.connect("telegram", "apikey:juniper");
        let expected = cedar
            .change(&send)
            .answered(body(name).to_string().as_bytes(), AT);
        let after = cedar.answered(&send, json!({"refused": {"text": body(name).to_string()}}));
        assert_eq!(
            after["sentences"],
            words::after(Language::English, &expected).say()
        );
        assert!(!after["sentences"].as_array().unwrap().is_empty());
    }
}

#[test]
fn a_take_back_uses_the_recorded_vault_form_and_answer_even_when_wrapped() {
    let described: Value = serde_json::from_str(include_str!(
        "../../fixtures/bot_links/chat-bot-key-v1-pretag/desktop.json"
    ))
    .unwrap();
    for service in ["slack", "discord", "telegram"] {
        let mut core = Core::new("agent_cedar", "Cedar");
        core.chats(&body("empty"));
        let button = core.save_button(service);
        let save = core.press(&button)["save"].take();
        let provider = save["provider"].as_str().unwrap();
        let fields: Vec<_> = described["connect.describe"]["providers"][provider]["fields"]
            .as_array()
            .unwrap()
            .iter()
            .map(|one| one["name"].clone())
            .collect();
        assert_eq!(save["fields"], json!(fields));
    }
    let vault: Value = serde_json::from_str(include_str!(
        "../../fixtures/bot_links/chat-bot-key-v1-pretag/phone-take-back.json"
    ))
    .unwrap();
    for (name, stays) in [("remove", false), ("repeat", true)] {
        let mut core = Core::new("agent_cedar", "Cedar");
        core.chats(&body("empty"));
        let button = core.save_button("telegram");
        let save = core.press(&button)["save"].take();
        let connect = core.saved(&save, vault[name]["params"].clone());
        let leave = core.answered(
            &connect,
            json!({"refused": {"text": body("token_refused").to_string()}}),
        )["take_back"]
            .take();
        let body: Value = serde_json::from_str(leave["body"].as_str().unwrap()).unwrap();
        assert_eq!(
            body,
            json!({"method": "key.take_back", "params": vault[name]["params"]})
        );
        let after = core.answered(&leave, heard(&vault[name]["body"]));
        assert_eq!(after["then"], "nothing");
        assert_eq!(!after["sentences"].as_array().unwrap().is_empty(), stays);
        assert!(after["again"].is_null());
    }
}

#[test]
fn this_is_me_uses_the_steady_clock_and_keeps_the_crates_code_words() {
    let mut not_confirmed = body(ALL);
    for service in not_confirmed["services"].as_array_mut().unwrap() {
        service["owner_confirmed"] = json!(false);
    }
    for (name, id, called, bot) in [
        ("link_me_telegram", "agent_clio", "Clio", JUNIPER),
        ("link_me_discord", "agent_cedar", "Cedar", MAPLE),
    ] {
        let mut core = Core::new(id, called);
        core.chats(&not_confirmed);
        let press = core.chat(bot)["this_is_me"].take();
        let send = core.send(&press);
        let change = core.change(&send);
        let expected = change
            .answered(body(name).to_string().as_bytes(), AT)
            .code
            .unwrap();
        let after = core.play(name, &send);
        let code = &after["code"];
        assert_eq!(code["code"], body(name)["code"]);
        assert_eq!(code["open"], body(name)["open_url"]);
        assert_eq!(code["until"], 601_000);
        let service = if bot == JUNIPER {
            bot_links::Service::Telegram
        } else {
            bot_links::Service::Discord
        };
        let fonso: Fonso = serde_json::from_value::<wire::FonsoSays>(fonso(id, called))
            .unwrap()
            .into();
        let says = words::code(Language::English, &expected, &fonso, service);
        assert_eq!(code["how"], says.how.say());
        assert_eq!(code["until_words"], says.until.say());
        assert!(projection::code(Language::English, &expected, &fonso, service, 600_999).is_some());
        assert!(projection::code(Language::English, &expected, &fonso, service, 601_000).is_none());
    }
}

fn deleting(provider: &str, credential: &str, body: &str) -> (Value, RemovalCore) {
    let request = json!({"provider": provider, "credential": credential, "lists": [{"computer": computer("studio"), "body": body}],
        "is_everyone": true, "names": {"agent_clio": "Clio", "agent_cedar": "Cedar"}, "languages": ["en"]}).to_string();
    let mut out = reply();
    let removal =
        unsafe { rules_bot_links_deleting_token(request.as_ptr(), request.len(), &mut out) };
    (ok(unpack(out)), RemovalCore(removal))
}

struct RemovalCore(*mut RulesBotRemoval);

impl RemovalCore {
    fn answered(&mut self, answer: Value, list: Option<&Value>) -> Value {
        let request =
            json!({"answer": answer, "at": AT, "list": list.map(Value::to_string)}).to_string();
        let mut out = reply();
        unsafe { rules_bot_removal_answered(self.0, request.as_ptr(), request.len(), &mut out) };
        ok(unpack(out))
    }
}

impl Drop for RemovalCore {
    fn drop(&mut self) {
        unsafe { rules_bot_removal_free(self.0) };
    }
}

#[test]
fn deleting_a_used_token_returns_the_exact_removal_and_its_own_continuation() {
    let (page, mut removal) = deleting("telegram-bot", "apikey:juniper", &body(ALL).to_string());
    assert_eq!(
        text(&page["goes"]),
        "This also removes @juniper_bot on Telegram."
    );
    assert_eq!(page["remove"]["computer"], "birch");
    assert_eq!(
        page["remove"]["body"],
        sample("remove_telegram")["request"].to_string()
    );
    assert!(!removal.0.is_null());
    let result = removal.answered(heard(&body("remove_telegram")), None);
    assert_eq!(result["after"]["then"], "read");
    assert_eq!(result["after"]["delete"], "apikey:juniper");
    assert!(removal.answered(json!({"lost": {}}), None).is_null());

    for (name, gone) in [(ALL, false), ("empty", true)] {
        let (_, mut removal) = deleting("telegram-bot", "apikey:juniper", &body(ALL).to_string());
        let lost = json!({"lost": {}});
        assert_eq!(
            removal.answered(lost.clone(), Some(&json!(null))),
            json!({"is_open": true})
        );
        let result = removal.answered(lost, Some(&body(name)));
        assert_eq!(result["is_gone"], gone);
        assert_eq!(result["can_retry"], !gone);
        assert!(result["after"]["take_back"].is_null());
    }

    let (_, mut removal) = deleting("telegram-bot", "apikey:juniper", &body(ALL).to_string());
    let result = removal.answered(
        json!({"refused": {"text": body("verify_refused").to_string()}}),
        None,
    );
    assert_eq!(result["after"]["then"], "nothing");
    assert!(!result["after"]["sentences"].as_array().unwrap().is_empty());
    assert!(result["after"]["delete"].is_null());
}

#[test]
fn a_refused_removal_without_a_code_cannot_delete_a_token() {
    let mut core = Core::new("agent_clio", "Clio");
    core.chats(&body(ALL));
    let remove = core.chat(JUNIPER)["remove"].take();
    let send = core.send(&remove);
    let refused = json!({"refused": {"text": body("remove_telegram").to_string()}});
    let after = core.answered(&send, refused.clone());
    assert!(
        after["delete"].is_null(),
        "a refused removal must not delete its token"
    );
    assert!(!after["sentences"].as_array().unwrap().is_empty());

    let (_, mut removal) = deleting("telegram-bot", "apikey:juniper", &body(ALL).to_string());
    let after = removal.answered(refused, None);
    assert!(after["after"]["delete"].is_null());
    assert!(!after["after"]["sentences"].as_array().unwrap().is_empty());

    let (_, mut removal) = deleting("telegram-bot", "apikey:juniper", &body(ALL).to_string());
    let refusal = json!({"result": {"error": {"code": "verify_refused"}}});
    let result = removal.answered(json!({"refused": {"text": refusal.to_string()}}), None);
    assert_eq!(result["after"]["then"], "nothing");
    assert_eq!(result["can_retry"], true);
}

#[test]
fn a_switched_off_bot_never_automatically_deletes_its_token_on_removal() {
    for answer in [
        heard(&json!({"credential": "cortexkit:test-bot:1"})),
        json!({"lost": {}}),
    ] {
        let mut core = Core::new("agent_cedar", "Cedar");
        core.chats(&body("restored_and_connected"));
        let remove = core.chat(RESTORED)["remove"].take();
        let question = core.press(&remove)["ask"].take();
        assert!(text(&question["text"]).contains("old computer still uses it"));
        let send = core.send(&question["yes"]);
        core.chats(&body("empty"));
        let after = core.answered(&send, answer);
        assert!(after.is_object());
        assert!(after["delete"].is_null());
        assert!(after["take_back"].is_null());
        assert!(after["again"].is_null());
    }
}

#[test]
fn deliberate_vault_deletion_warns_about_switched_off_or_unreadable_bots() {
    let (off, removal) = deleting(
        "telegram-bot",
        "cortexkit:test-bot:1",
        &body("restored_and_connected").to_string(),
    );
    assert_eq!(
        text(&off["goes"]),
        "@juniper_bot on Telegram uses this key."
    );
    assert_eq!(
        text(&off["then"]),
        "The bot is switched off on your new computer since the restore, but your old one may still be using it. If you delete the key, the bot won’t work there either, the next time it starts."
    );
    assert!(off["remove"].is_null());
    assert!(removal.0.is_null());

    let (unknown, removal) = deleting("telegram-bot", "unlisted", "not a list");
    assert!(text(&unknown["goes"]).contains("may be using this key"));
    assert!(unknown["remove"].is_null());
    assert!(removal.0.is_null());

    let (unlisted, removal) = deleting("telegram-bot", "unlisted", &body("empty").to_string());
    assert!(unlisted.is_null());
    assert!(removal.0.is_null());
}

#[test]
fn a_malformed_request_does_not_change_the_list_or_repeat_its_values() {
    let mut core = Core::new("agent_clio", "Clio");
    core.chats(&body(ALL));
    let remove = core.chat(JUNIPER)["remove"].take();
    let malformed = core.raw(r#"{"said":{"github":{"body":{"text":"Private GitHub body"}},"chats":{"body":{"text":["Private chat body"]}}}}"#);
    assert_eq!(
        malformed,
        json!({"refused": {"bad_request": {"part": "request"}}})
    );
    let bad_press =
        json!({"press": {"number": remove["number"], "labels": ["Private key label", 123]}});
    assert_eq!(core.raw(&bad_press.to_string()), malformed);
    assert_eq!(core.page()["count"], 2);
    assert_eq!(core.send(&remove)["operation"], "chat_bots.remove");
}

fn github_sample(name: &str) -> Value {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("fixtures/bot_links/github-bot-state-v1")
        .join(format!("{name}.json"));
    let mut sample: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    sample["reply"]["body"].take()
}

fn words_reply(request: Value) -> Value {
    let request = request.to_string();
    let mut out = reply();
    unsafe { rules_bot_links_words(request.as_ptr(), request.len(), &mut out) };
    ok(unpack(out))
}

#[test]
fn the_recorded_english_page_and_people_cross_with_their_actions() {
    let mut core = Core::new("agent_clio", "Clio");
    let mut list: Value = serde_json::from_str(include_str!(
        "../../fixtures/bot_links/chat-bots-by-hand/list.json"
    ))
    .unwrap();
    core.said(heard(&github_sample("ready")), heard(&list));
    let page = core.page();
    assert_eq!(text(&page["title"]), "Bot links");
    assert_eq!(
        page["rows"]
            .as_array()
            .unwrap()
            .iter()
            .map(|one| one["place"].as_str().unwrap())
            .collect::<Vec<_>>(),
        ["github", "slack", "telegram"]
    );
    assert_eq!(page["count"], 3);
    assert!(!page["needs_you"].is_null());
    assert!(!page["not_linked"].is_null());

    let slack = core.chat("cb_slack_clio");
    let sam = person(&slack, "Sam Ortiz");
    assert_eq!(text(&sam["name"]), "@sam_o · Sam Ortiz");
    assert!(!sam["more"].as_array().unwrap().is_empty());
    assert_eq!(
        core.press(&slack["open"]),
        json!({"open": {"address": "https://slack.com/app_redirect?app=A0CLIO"}})
    );
    let telegram = core.chat("cb_telegram_clio");
    assert!(!telegram["heading"].is_null());
    assert!(!telegram["below"].is_null());
    let done = core.setup("telegram");
    assert_eq!(done["is_done"], true);
    assert!(text(&done["you"]["words"]).contains("ada_orchard"));
    assert_eq!(text(&done["you"]["button"]["label"]), "Not me…");

    let stay = |list: &Value, to: &str| {
        words_reply(json!({"stay_behind": {
            "languages": ["en"], "fonso": fonso("agent_clio", "Clio"), "body": list.to_string(), "to": computer(to)
        }}))
    };
    assert!(!stay(&list, "Oak").is_null());
    assert_ne!(stay(&list, "Oak"), stay(&list, ""));
    list["bots"]
        .as_array_mut()
        .unwrap()
        .retain(|bot| bot["service"] != "telegram");
    assert!(text(&stay(&list, "Oak")).contains("Slack"));
    assert!(stay(&body("empty"), "Oak").is_null());

    let words = words_reply(json!({"plain": {"languages": ["en"]}}));
    for (field, sentence) in [
        ("give_away", words::give_away(Language::English)),
        ("verify", words::verify(Language::English)),
        ("cancel", words::cancel(Language::English)),
        ("token_left", words::token_left(Language::English)),
    ] {
        assert_eq!(words[field], sentence.say());
    }
}

#[test]
fn recorded_github_states_and_buttons_cross_with_the_phone_rules() {
    for name in [
        "none",
        "setting-up",
        "waiting-for-approval-card-not-filed",
        "waiting-for-approval",
        "ready",
        "ready-and-waiting",
        "no-repository",
        "declined",
        "disabled",
        "moving",
        "elsewhere",
        "unknown",
    ] {
        let body = if name == "unknown" {
            json!({"state": "later", "slug": "ada-bot"})
        } else {
            github_sample(name)
        };
        let bot = github::Bot::read(body.to_string().as_bytes()).unwrap();
        for called in ["studio", ""] {
            let mut input = fonso("agent_clio", "Clio");
            input["computer"] = computer(called);
            let fonso: Fonso = serde_json::from_value::<wire::FonsoSays>(input.clone())
                .unwrap()
                .into();
            let sources = Sources {
                github: Source::Said(&bot),
                chats: Source::NotOffered,
                beside: Beside::default(),
            };
            let mut core = Core::for_fonso(input);
            core.said(heard(&body), json!({"not_offered": {}}));
            let drawn = core.page();
            let expected = words::page(Language::English, &bot_links::page(&fonso, &sources));
            assert_eq!(drawn["trouble"], expected.trouble.say(), "{name}");
            assert_eq!(
                drawn["rows"].as_array().unwrap().len(),
                expected.rows.len(),
                "{name}"
            );
            if let Some(row) = expected.rows.first() {
                assert_eq!(drawn["rows"][0]["says"], row.says.say());
                assert_eq!(drawn["rows"][0]["attention"], row.attention.say());
            }
            if let Some(offer) = expected.offers.first() {
                assert_eq!(drawn["offers"][0]["note"], offer.note.say());
                assert!(drawn["offers"][0]["connect"].is_null());
            }
            let mut result = core.draw(json!({"github": {}}));
            match bot_links::github_bot(&fonso, &sources) {
                None => assert!(result.is_null()),
                Some(page) => {
                    let result = result["github"].take();
                    let says = words::github(Language::English, &page);
                    assert_eq!(result["says"], says.says.say());
                    assert_eq!(result["note"], says.note.say());
                    assert_eq!(result["refused"], says.refused.say());
                    let buttons = result["buttons"].as_array().unwrap();
                    assert_eq!(buttons.len(), page.buttons.len());
                    for (button, expected) in buttons.iter().zip(page.buttons) {
                        assert_eq!(
                            button["label"],
                            words::button(Language::English, &expected).say()
                        );
                        let pressed = core.press(button);
                        match expected.does {
                            Does::ShowRequest(id) => assert_eq!(pressed["card"]["id"], id),
                            Does::Open(link) => {
                                assert_eq!(pressed["open"]["address"], link.as_str())
                            }
                            _ => panic!("a phone got a setup button on GitHub"),
                        }
                    }
                }
            }
        }
    }
}

#[test]
fn chat_checkpoints_and_setup_steps_keep_the_recorded_order() {
    for (name, id, called) in [
        (ALL, "agent_cedar", "Cedar"),
        (ALL, "agent_clio", "Clio"),
        (ALL, "agent_oak", "Oak"),
        (ALL, "agent_elm", "Elm"),
        ("slack_pending", "agent_fixture", "Fonso"),
        ("restored_and_connected", "agent_cedar", "Cedar"),
        ("allowed_and_ignored", "agent_clio", "Clio"),
        ("empty", "agent_clio", "Clio"),
    ] {
        let input = fonso(id, called);
        let fonso = serde_json::from_value::<wire::FonsoSays>(input.clone())
            .unwrap()
            .into();
        let mut core = Core::for_fonso(input);
        let list = body(name);
        core.chats(&list);
        let facts = List::read(list.to_string().as_bytes()).unwrap();
        let sources = Sources {
            github: Source::NotOffered,
            chats: Source::Said(&facts),
            beside: Beside::default(),
        };
        let expected = bot_links::page(&fonso, &sources);
        let english = words::page(Language::English, &expected);
        let drawn = core.page();
        assert_eq!(drawn["count"], json!(expected.count));
        assert_eq!(drawn["needs_you"], english.needs_you.say());
        let rows = drawn["rows"].as_array().unwrap();
        assert_eq!(rows.len(), expected.rows.len());
        let zone = Clock::default();
        let clock = words::Clock {
            now: 1_800_000_000_000,
            zone: &zone,
        };
        for (row, english) in rows.iter().zip(english.rows) {
            let id = row["key"]["chat"]["id"].as_str().unwrap();
            assert_eq!(row["says"], english.says.say());
            let expected = bot_links::bot(&fonso, &facts, id).unwrap();
            let words = words::bot(Language::English, &expected, &clock);
            let chat = core.chat(id);
            assert_eq!(chat["says"], words.says.say());
            assert_eq!(chat["above"], words.above.say());
            assert_eq!(chat["state"], words.state.say());
            assert_eq!(chat["ignored"], words.ignored.say());
            for (field, words) in [
                ("people", words.people),
                ("ignored_people", words.ignored_people),
            ] {
                let people = chat[field].as_array().unwrap();
                assert_eq!(people.len(), words.len());
                for (person, words) in people.iter().zip(words) {
                    assert_eq!(person["name"], words.name.say());
                    assert_eq!(person["handle"], words.handle.say());
                    assert_eq!(person["says"], words.says.say());
                    assert_eq!(person["warnings"], words.warnings.say());
                }
            }
        }
        for service in bot_links::Service::ALL {
            let actual = core.setup(projection::service(service));
            let Some(setup) = bot_links::setup(&fonso, &facts, service) else {
                assert!(actual.is_null());
                continue;
            };
            let english = words::setup(Language::English, &setup);
            assert_eq!(actual["title"], english.title.say());
            assert_eq!(actual["trouble"], english.trouble.say());
            assert_eq!(actual["is_done"], setup.is_done);
            let steps = actual["steps"].as_array().unwrap();
            assert_eq!(steps.len(), setup.steps.len());
            for ((actual, step), words) in steps.iter().zip(setup.steps).zip(english.steps) {
                assert_eq!(actual["title"], words.title.say());
                assert_eq!(actual["how"], words.how.say());
                assert_eq!(actual["hint"], words.hint.say());
                assert_eq!(
                    actual["button"]["label"],
                    step.button
                        .as_ref()
                        .map(|one| bot_links::words::button(Language::English, one))
                        .say()
                );
                let fields: Vec<_> = words
                    .fields
                    .iter()
                    .map(|one| json!({"name": one.name.say(), "place": one.place.say()}))
                    .collect();
                assert_eq!(actual["fields"], json!(fields));
            }
        }
    }
}

#[test]
fn alternate_english_setup_and_owner_pages_can_be_drawn_from_recorded_rows() {
    let mut core = Core::new("agent_clio", "Clio");
    let mut list = body("empty");
    for (state, standing, trouble) in [
        ("token_refused", "now", true),
        ("vault_unavailable", "later", true),
        ("connected", "done", false),
    ] {
        let slack = list["services"]
            .as_array_mut()
            .unwrap()
            .iter_mut()
            .find(|one| one["service"] == "slack")
            .unwrap();
        slack["workspace"] = json!({"state": state});
        core.chats(&list);
        let drawn = core.setup("slack");
        assert_eq!(!drawn["trouble"].is_null(), trouble);
        assert_eq!(drawn["steps"][0]["standing"], standing);
        if state == "vault_unavailable" {
            let page = core.page();
            let slack = page["offers"]
                .as_array()
                .unwrap()
                .iter()
                .find(|one| one["place"] == "slack")
                .unwrap();
            assert!(slack["connect"].is_null());
            assert!(!slack["note"].is_null());
        }
        if state == "connected" {
            assert!(text(&drawn["steps"][2]["title"]).contains("your workspace"));
            assert_eq!(drawn["steps"][2]["standing"], "now");
        }
    }

    let mut list = body(ALL);
    list["who_can_ask"] = json!("owner");
    list["services"][0]["owner_requests"] = json!(false);
    let people = list["people"].as_array_mut().unwrap();
    let mut ignored = people
        .iter()
        .find(|one| one["person_id"] == "cp_ignored")
        .unwrap()
        .clone();
    ignored["service"] = json!("telegram");
    people.push(ignored);
    core.chats(&list);
    let drawn = core.chat(JUNIPER);
    assert!(text(&drawn["above"][0]).contains("Only you can ask"));
    assert_eq!(drawn["ignored_people"].as_array().unwrap().len(), 1);
    assert!(drawn["this_is_me"].is_null());

    let mut list = body(ALL);
    list["bots"]
        .as_array_mut()
        .unwrap()
        .retain(|one| one["bot_id"] == "cb_000000000004");
    let mut cedar = Core::new("agent_cedar", "Cedar");
    cedar.chats(&list);
    let needs_server = cedar.setup("discord");
    let step = &needs_server["steps"][2];
    assert_eq!(step["standing"], "now");
    assert_eq!(text(&step["button"]["label"]), "Choose a server");
    assert!(text(&needs_server["stop"]["label"]).contains("Stop setting up"));
}

#[test]
fn shared_replies_match_fixture() {
    let mut core = Core::new("agent_clio", "Clio");
    core.said(heard(&github_sample("ready")), heard(&body(ALL)));
    let page = core.draw(json!({"page": {}}));
    let github = core.draw(json!({"github": {}}));
    let setup = core.draw(json!({"setup": {"service": "slack"}}));
    let chat = core.draw(json!({"chat": {"id": JUNIPER}}));
    let question = core.press(&chat["chat"]["remove"]);
    let press = core.press(&question["ask"]["yes"]);
    let after = core.answered(&press["send"], heard(&body("remove_telegram")));
    let replies = json!({"page": page, "github": github, "setup": setup, "chat": chat,
        "question": question, "press": press, "after": after});
    let path =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/bot_links/replies.json");
    if std::env::var_os("WRITE_BOT_LINKS_FIXTURES").is_some() {
        std::fs::write(
            &path,
            format!("{}\n", serde_json::to_string_pretty(&replies).unwrap()),
        )
        .unwrap();
    }
    let expected: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert_eq!(
        replies, expected,
        "review these replies before refreshing with WRITE_BOT_LINKS_FIXTURES=1"
    );
}
