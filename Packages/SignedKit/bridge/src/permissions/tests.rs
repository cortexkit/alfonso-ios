use super::*;
use base64::{
    Engine as _,
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
};
use std::path::Path;

use crate::rules_handle::tests::refusal_with_a_reason;

const NOW: i64 = 1_060_000;
/// The other clock, which began with the app.
const STEADY: i64 = 5_000;
const STUDIO: &str = "studio";
const ALF: &str = "agent-alf";

struct Core(*mut RulesPermissions);

impl Core {
    fn new() -> (Self, Value) {
        let request = br#"{"languages":["en"],"device":"iphone","check":"face_id"}"#;
        let mut reply = empty_reply();
        let raw = unsafe { rules_permissions_new(request.as_ptr(), request.len(), &mut reply) };
        assert!(!raw.is_null());
        (Self(raw), unpack(reply)["ok"].take())
    }

    fn send(&mut self, event: Value) -> Value {
        self.raw(event.to_string().as_bytes())
    }

    fn raw(&mut self, request: &[u8]) -> Value {
        let mut reply = empty_reply();
        unsafe { rules_permissions_handle(self.0, request.as_ptr(), request.len(), &mut reply) };
        unpack(reply)
    }

    fn handle(&mut self, event: Value) -> Value {
        ok(self.send(event))
    }

    fn ask(&mut self, question: Value) -> Value {
        let request = question.to_string();
        let mut reply = empty_reply();
        unsafe { rules_permissions_ask(self.0, request.as_ptr(), request.len(), &mut reply) };
        ok(unpack(reply))
    }

    fn read(&mut self, computer: &str) -> Value {
        self.handle(json!({"read": {"computers": [computer]}}))
    }

    fn heard(&mut self, turn: &Value, body: &Value) -> Value {
        self.handle(
            json!({"heard": {"id": turn["asks"][0]["id"], "now": {"steady": STEADY, "real": NOW}, "end": answer(body)}}),
        )
    }

    fn list(&mut self, computer: &str, body: &Value) -> Value {
        let asked = self.read(computer);
        self.heard(&asked, body)
    }

    fn page(&mut self) -> Value {
        self.ask(json!({"page": {"steady": STEADY}}))
    }
    fn asking(&mut self) -> Value {
        self.ask(json!({"asking": {}}))["asking"].take()
    }

    fn holder(&mut self, key: Value) -> Value {
        self.ask(json!({"holder": {"key": key, "now": NOW}}))
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        unsafe { rules_permissions_free(self.0) }
    }
}

fn empty_reply() -> Reply {
    Reply {
        bytes: ptr::null_mut(),
        len: 0,
    }
}

fn unpack(mut reply: Reply) -> Value {
    let value = serde_json::from_slice(unsafe { input(reply.bytes, reply.len) }).unwrap();
    unsafe { crate::signed_kit_free_reply(&mut reply) };
    value
}

fn ok(mut reply: Value) -> Value {
    assert!(
        reply.get("ok").is_some(),
        "expected a successful bridge reply"
    );
    reply["ok"].take()
}

fn sample(path: &str) -> Value {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../AlfonsoTests/Fixtures")
        .join(path);
    serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap()
}

fn answer(body: &Value) -> Value {
    json!({"answer": {"body": STANDARD.encode(body.to_string())}})
}
fn decode_url(v: &Value) -> Vec<u8> {
    URL_SAFE_NO_PAD.decode(v.as_str().unwrap()).unwrap()
}

fn computers(keys: &[&str]) -> Value {
    let machines = [
        "10000000000000000000000000000000",
        "20000000000000000000000000000000",
    ];
    let computers: Vec<_> = keys
        .iter()
        .enumerate()
        .map(|(i, key)| json!({"key": key, "name": key, "machine": machines.get(i), "modules": []}))
        .collect();
    json!({"computers": {"computers": computers}})
}

fn names() -> Value {
    json!({"fonsos": {"fonsos": [{"id": ALF, "name": "Alf", "on": STUDIO},
        {"id": "agent-cedar", "name": "Cedar", "on": STUDIO}]}})
}

fn text(value: &Value) -> String {
    match value {
        Value::Array(values) => values.iter().map(text).collect(),
        Value::Object(object) => {
            if let Some(value) = object.get("text").and_then(Value::as_str) {
                return value.into();
            }
            if let Some(value) = object.get("as_written").and_then(Value::as_str) {
                return value.into();
            }
            object.values().map(text).collect()
        }
        _ => String::new(),
    }
}

fn permission_list() -> Value {
    sample("permissions-v1/list-all-ok.json")["reply"].take()
}

fn first_question(core: &mut Core) -> (Value, Value, Value) {
    let search = core.ask(json!({"search": {"text": "github.com", "now": NOW}}));
    let row = &search["groups"][0]["rows"][0];
    assert_eq!(row["module"], "cerebellum");
    assert_eq!(row["refusal"], false);
    assert_eq!(row["title"], json!({"as_written": "github.com"}));
    assert_eq!(row["buttons"][0]["command"], "revoke");
    let pressed = core.handle(json!({"press": {"row": row["key"]}}));
    assert_eq!(pressed["asks"][0]["operation"], "permissions.list_all");
    let refresh = core.heard(
        &pressed,
        &sample("permissions-v1/list-all-unchanged.json")["reply"],
    );
    let question = core.asking();
    assert_eq!(question["question"]["row"], row["key"]);
    assert!(text(&question["question"]["title"]).contains("Revoke"));
    (pressed, refresh, question)
}

fn confirm(core: &mut Core, asking: &Value) -> Value {
    let question = &asking["question"];
    let called = core
        .handle(json!({"confirm": {"id": question["id"], "choice": question["choices"][0]["id"]}}));
    assert_eq!(called["calls"][0]["operation"], "permissions.revoke");
    assert_eq!(
        called["calls"][0]["params"],
        r#"{"module":"cerebellum","id":"grt_03"}"#
    );
    called
}

fn revoke_story() -> Value {
    let (mut core, first) = Core::new();
    let paired = core.handle(computers(&[STUDIO]));
    core.handle(names());
    let read = core.read(STUDIO);
    let mut list = permission_list();
    let heard = core.heard(&read, &list);
    assert_eq!(heard["keep"], json!([STUDIO]));
    let page = core.page();
    assert_eq!(page["holders"][0]["key"], json!({"fonso": {"id": ALF}}));
    assert_eq!(page["holders"][0]["count"], 5);
    let kept = core.ask(json!({"to_keep": {"computer": STUDIO}}));
    assert!(!kept["bytes"].as_str().unwrap().is_empty());
    let holder = core.holder(page["holders"][0]["key"].clone());
    let search = core.ask(json!({"search": {"text": "github.com", "now": NOW}}));
    let (pressed, refresh, asking) = first_question(&mut core);
    assert_eq!(core.asking(), asking);
    let called = confirm(&mut core, &asking);
    let id = &called["calls"][0]["id"];
    let ended = core.handle(json!({"ended": {"id": id, "end": answer(&sample("permissions-v1/revoke-revoked.json")["reply"])}}));
    let ended_search = core.ask(json!({"search": {"text": "github.com", "now": NOW}}));
    assert!(text(&ended_search["groups"][0]["rows"][0]["lines"]).contains("Revoked"));
    list["version"] = json!("after-revoke");
    list["modules"][0]["grants"]
        .as_array_mut()
        .unwrap()
        .retain(|one| one["id"] != "grt_03");
    let settled = core.heard(&ended, &list);
    let gone = core.ask(json!({"search": {"text": "github.com", "now": NOW}}));
    assert_eq!(gone["groups"], json!([]));
    json!({"turns": [first, paired, read, heard, pressed, refresh, called, ended, settled],
        "pages": [page], "holders": [holder], "searches": [search, ended_search, gone],
        "asking": [asking, core.asking()], "kept": [kept]})
}

/// Three permissions that end with a fourth one: they stand below it, and the question names them.
fn linked_story() -> Value {
    let (mut core, _) = Core::new();
    core.handle(computers(&[STUDIO]));
    let list = sample("permissions-linked-rows-v1/list-live.json")["reply"].take();
    core.list(STUDIO, &list);
    let holder = core.holder(json!({"fonso": {"id": "agent-juniper"}}));
    let rows = holder["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 4);
    assert_eq!(rows[0]["parent"], Value::Null);
    assert_eq!(
        text(&rows[0]["below"]),
        "These permissions end with the one above."
    );
    for child in &rows[1..] {
        assert_eq!(child["parent"], rows[0]["key"]);
        assert_eq!(child["below"], Value::Null);
    }

    let pressed = core.handle(json!({"press": {"row": rows[0]["key"]}}));
    core.heard(&pressed, &list);
    let asking = core.asking();
    let ends = &asking["question"]["choices"][0]["also_ends"];
    assert_eq!(text(&ends["heading"]), "This also ends:");
    let named: Vec<_> = ends["ends"]
        .as_array()
        .unwrap()
        .iter()
        .map(|one| text(&one["words"]))
        .collect();
    assert_eq!(
        named,
        rows[1..]
            .iter()
            .map(|one| text(&one["lines"][0]))
            .collect::<Vec<_>>()
    );

    core.handle(json!({"close": {}}));
    let pressed = core.handle(json!({"press": {"row": rows[1]["key"]}}));
    core.heard(&pressed, &list);
    let alone = core.asking();
    assert_eq!(alone["question"]["choices"][0]["also_ends"], Value::Null);
    json!({"holders": [holder], "asking": [asking, alone]})
}

#[test]
fn shared_permissions_replies_match_fixture() {
    let mut actual = revoke_story();
    actual["service_rules"] = json!([connection_rules_story()]);
    for story in [lift_story(), linked_story()] {
        for (field, entries) in story.as_object().unwrap() {
            actual[field]
                .as_array_mut()
                .unwrap()
                .extend(entries.as_array().unwrap().iter().cloned());
        }
    }
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/permissions/replies.json");
    if std::env::var_os("WRITE_PERMISSION_FIXTURES").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(
            &path,
            format!("{}\n", serde_json::to_string_pretty(&actual).unwrap()),
        )
        .unwrap();
    }
    let expected: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert_eq!(actual, expected);
}

#[test]
fn no_answer_preserves_the_list_and_a_revoke_in_doubt_accepts_its_late_end() {
    let (mut core, _) = Core::new();
    core.handle(computers(&[STUDIO]));
    core.list(STUDIO, &permission_list());
    let (_, _, question) = first_question(&mut core);
    let called = confirm(&mut core, &question);
    let id = &called["calls"][0]["id"];
    let unknown = core.handle(json!({"ended": {"id": id, "end": {"not_known": {}}}}));
    assert_eq!(unknown["calls"], json!([]));
    let result = core.handle(
        json!({"heard": {"id": unknown["asks"][0]["id"], "end": {"no_answer": {}}, "now": {"steady": STEADY, "real": NOW}}}),
    );
    assert_eq!(result["keep"], json!([]));
    assert_eq!(core.page()["holders"][0]["count"], 5);
    assert_eq!(core.page()["notes"].as_array().unwrap().len(), 1);
    let late = core.handle(json!({"ended": {"id": id, "end": answer(&sample("permissions-v1/revoke-revoked.json")["reply"])}}));
    assert_eq!(late["asks"].as_array().unwrap().len(), 1);
    assert_eq!(
        core.send(json!({"ended": {"id": id, "end": {"not_known": {}}}})),
        json!({"refused": {"bad_request": {"part": "id"}}})
    );
}

fn signing_list() -> Value {
    sample("permissions-sign-v1/list.json")["with_the_feature"]["reply"].take()
}

fn unchanged(list: &Value) -> Value {
    json!({"unchanged": true, "version": list["version"]})
}

#[test]
fn confirm_press_emits_prepare_once_and_a_late_end_after_dismiss_is_inert() {
    let (mut core, _) = Core::new();
    core.handle(computers(&[STUDIO, "laptop"]));
    core.handle(names());
    let list = signing_list();
    core.list(STUDIO, &list);
    let holder = core.holder(json!({"fonso": {"id": "agent-cedar"}}));
    let row = holder["rows"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| {
            row["buttons"]
                .as_array()
                .unwrap()
                .iter()
                .any(|one| one["command"] == json!({"confirm": {"computer": STUDIO}}))
        })
        .unwrap();
    let pressed = core.handle(json!({"press_confirm": {"row": row["key"], "computer": STUDIO}}));
    assert!(pressed["prepare"].is_null());
    let heard = core.heard(&pressed, &unchanged(&list));
    let prepare = heard["prepare"]
        .as_object()
        .expect("reading for Confirm must hand out the prepare");
    assert_eq!(prepare["computer"], STUDIO);
    let params: Value = serde_json::from_str(prepare["params"].as_str().unwrap()).unwrap();
    assert_eq!(params["action"], "confirm");
    let next = core.handle(json!({"language": {"languages": ["en"]}}));
    assert!(next["prepare"].is_null());
    core.handle(json!({"dismiss": {}}));
    let after_dismiss = core.page();
    let late = core.handle(json!({"prepared": {"id": prepare["id"], "end": {"no_answer": {}}}}));
    assert_eq!(late, next);
    assert!(core.asking().is_null());
    assert_eq!(core.page(), after_dismiss);
}

/// A computer answers before all its parts are there. The page says so once, and the turn names the moment for the next reading.
#[test]
fn a_computer_that_is_still_starting_names_its_next_reading() {
    let (mut core, _) = Core::new();
    let steps =
        &sample("permissions-catalog-state-v1/cases.json")["cases"]["no-module-local-desktop"];
    core.handle(computers(&[STUDIO]));
    let heard = core.list(STUDIO, &steps[0]["reply"]);
    let at = heard["wake_at"]
        .as_i64()
        .expect("the next reading has a moment");
    let holder = core.holder(json!({"fonso": {"id": "agent-cedar"}}));
    assert!(!holder["empty"].is_null());
    assert_eq!(holder["notes"], json!([]));
    let woken = core.handle(json!({"wake": {"steady": at}}));
    assert_eq!(woken["asks"][0]["computer"], STUDIO);
    let all = steps
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["catalog"]["catalog_complete"] == true)
        .unwrap();
    assert!(core.heard(&woken, &all["reply"])["wake_at"].is_null());
}

fn lift_story() -> Value {
    let (mut core, _) = Core::new();
    core.handle(computers(&[STUDIO, "laptop"]));
    let case = &sample("permissions-sign-v1/lift.json")["two_denials_of_the_same_computers"];
    let prepare = &case["prepare"];
    let mut list = signing_list();
    let grants = list["modules"][0]["grants"].as_array_mut().unwrap();
    let template = grants
        .iter()
        .find(|one| one["id"] == "no-2")
        .unwrap()
        .clone();
    // Match the identities of the two refusals in this recorded preparation. The list sample serves a different pair.
    *grants = prepare["reply"]["records"][0]["denies"].as_array().unwrap().iter()
        .zip(prepare["params"]["targets"].as_array().unwrap()).flat_map(|(deny, target)| {
            let payload: Value = serde_json::from_slice(&decode_url(&deny["payload_b64url"])).unwrap();
            payload["rows"].as_array().unwrap().iter().enumerate().map(|(i, row)| {
                let mut filed = template.clone();
                let id = target["id"].as_str().unwrap();
                filed["id"] = if i == 0 { json!(id) } else { json!(format!("{id}-{i}")) };
                filed["line"] = deny["lines"][i].clone();
                filed["scope_label"] = deny["lines"][i].clone();
                filed["fleet"] = json!({"computers": "fleet", "deny_id": deny["deny_id"],
                    "record_digest": target["record_digest"], "row_key": format!("every_agent|connection:connection:gmail-1|email:{}", row["resource"]["key"].as_str().unwrap())});
                filed
            }).collect::<Vec<_>>()
        }).collect();
    core.list(STUDIO, &list);
    let holder = core.holder(json!("any_fonso"));
    let row = holder["rows"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| text(&one["lines"]).contains("press@example.com"))
        .unwrap();
    assert_eq!(
        row["refusal"], true,
        "a recorded refusal must not be drawn as a permission"
    );
    assert_eq!(row["buttons"][0]["command"], "allow_again");
    let pressed = core.handle(json!({"press": {"row": row["key"]}}));
    let heard = core.heard(&pressed, &unchanged(&list));
    let id = heard["prepare"]["id"].as_u64().unwrap();
    let status = core.asking();
    assert!(status["status"].is_object());
    let prepared = core.handle(json!({"prepared": {"id": id, "end": answer(&prepare["reply"])}}));
    assert_eq!(prepared["unexpected"], json!([]));
    let asking = core.asking();
    let sheet = &asking["sheet"];
    assert_eq!(sheet["computer"], STUDIO);
    assert!(text(&sheet["parts"]).contains("press@example.com"));
    let key = phone_signed_fakes::computer::Phone::new(7).public();
    let sign = core.handle(
        json!({"sign": {"id": sheet["id"], "public_key": STANDARD.encode(key),
        "now": {"ms": 20_000, "clock": "computer"}}}),
    );
    assert_eq!(sign["signing"], sign["sign"]["id"]);
    assert_eq!(
        STANDARD
            .decode(sign["sign"]["bytes"].as_str().unwrap())
            .unwrap(),
        decode_url(&case["publish"]["signed"][0]["text_b64url"])
    );
    let during_sign = core.handle(json!({"language": {"languages": ["en"]}}));
    assert_eq!(during_sign["signing"], sign["signing"]);
    assert!(during_sign["sign"].is_null());
    let recorded = &case["publish"]["params"]["containers_b64url"][0];
    let container: Value = serde_json::from_slice(&decode_url(recorded)).unwrap();
    let signed = core.handle(json!({"signed": {"id": sign["sign"]["id"],
        "end": {"signature": {"bytes": STANDARD.encode(decode_url(&container["signature"]))}}}}));
    let publish = &signed["publish"];
    assert_eq!(publish["computer"], STUDIO);
    assert_eq!(publish["ids"], json!([container["record"]["id"]]));
    assert!(signed["signing"].is_null());
    let params: Value = serde_json::from_str(publish["params"].as_str().unwrap()).unwrap();
    let made: Value = serde_json::from_slice(&decode_url(&params["containers_b64url"][0])).unwrap();
    assert_eq!(made["record"], container["record"]);
    assert_eq!(params["subject_names"], prepare["reply"]["subject_names"]);
    let published = core.handle(json!({"published": {"computer": STUDIO, "about": publish["about"], "state": {"taken": {}}}}));
    assert_eq!(published["asks"][0]["computer"], STUDIO);
    assert_eq!(published["asks"][0]["operation"], "permissions.list_all");
    assert!(published["publish"].is_null());
    json!({"turns": [pressed, heard, prepared, sign, during_sign, signed, published], "holders": [holder], "asking": [status, asking]})
}

#[test]
fn a_fleet_refusal_is_drawn_as_a_refusal_and_goes_to_publish() {
    lift_story();
}

#[test]
fn a_computers_reason_stands_beside_what_it_refused() {
    let (mut core, _) = Core::new();
    core.handle(computers(&[STUDIO, "laptop"]));
    let (end, causes) = refusal_with_a_reason("store_error");
    let read = core.read("laptop");
    core.handle(json!({"heard": {"id": read["asks"][0]["id"], "end": end, "now": {"steady": STEADY, "real": NOW}}}));
    let reason = |computer: &str, module: Value| json!([{"causes": causes, "computer": computer, "module": module}]);
    core.list(STUDIO, &permission_list());
    let page = core.page();
    assert_eq!(
        page["notes"][0]["reasons"],
        reason("laptop", Value::Null),
        "{}",
        page["notes"]
    );
    let (_, _, asking) = first_question(&mut core);
    let called = confirm(&mut core, &asking);
    core.handle(json!({"ended": {"id": called["calls"][0]["id"], "end": end}}));
    let found = core.ask(json!({"search": {"text": "github.com", "now": NOW}}));
    let lines = found["groups"][0]["rows"][0]["lines"]
        .as_array()
        .unwrap()
        .clone();
    let because: Vec<_> = lines
        .iter()
        .filter(|one| one["reasons"] != json!([]))
        .collect();
    assert_eq!(because.len(), 1);
    assert_eq!(because[0]["reasons"], reason(STUDIO, json!("cerebellum")));

    // A detail that can't be read explains nothing, and the refusal counts all the same.
    let read = core.read("laptop");
    core.handle(
        json!({"heard": {"id": read["asks"][0]["id"], "now": {"steady": STEADY, "real": NOW},
        "end": {"refused": {"code": "store_error", "detail": STANDARD.encode("{")}}}}),
    );
    assert_eq!(core.page()["notes"][0]["reasons"], json!([]));
}

#[test]
fn unreadable_words_stay_filed_and_went_back_is_acknowledged_once() {
    let (mut core, _) = Core::new();
    core.handle(computers(&[STUDIO, "laptop"]));
    core.list(
        STUDIO,
        &sample("permissions-last-read-v1/row-words.json")["live"]["reply"],
    );
    let holder = core.holder(json!({"fonso": {"id": "agent-cedar"}}));
    let grove = holder["rows"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["module"] == "grove-tools")
        .unwrap();
    assert_eq!(grove["title"], json!({"as_written": "Grove settings"}));
    assert!(
        grove["lines"]
            .as_array()
            .unwrap()
            .iter()
            .any(|line| line["says"] == json!({"as_written": "Check the grove"}))
    );
    core.handle(json!({"can_dismiss_went_back": {"computers": ["laptop"]}}));
    core.list(
        "laptop",
        &sample("permissions-went-back-v1/list-phone.json")["reply"],
    );
    let page = core.page();
    let restore = &page["restored"][0];
    let key = json!({"computer": restore["computer"], "noticed_at_ms": restore["noticed_at_ms"]});
    let dismissed = core.handle(json!({"dismiss_went_back": key}));
    assert_eq!(
        dismissed["seen"]["params"],
        format!(r#"{{"noticed_at_ms":{}}}"#, key["noticed_at_ms"])
    );
    assert!(core.handle(json!({"dismiss_went_back": key}))["seen"].is_null());
    let mut end = key;
    end["answered"] = json!(true);
    let read = core.handle(json!({"went_back_seen_ended": end}));
    core.heard(
        &read,
        &sample("permissions-went-back-v1/list-after-seen.json")["reply"],
    );
    assert_eq!(core.page()["restored"], json!([]));
}

#[test]
fn a_changed_date_makes_no_list_old() {
    let checked = |real: i64, later: i64| {
        let (mut core, _) = Core::new();
        core.handle(computers(&[STUDIO]));
        let read = core.read(STUDIO);
        core.handle(
            json!({"heard": {"id": read["asks"][0]["id"], "end": answer(&permission_list()),
            "now": {"steady": STEADY, "real": real}}}),
        );
        core.ask(json!({"page": {"steady": STEADY + later}}))["checked"].take()
    };
    let now = checked(NOW, 0);
    assert!(now.is_object());
    assert_eq!(checked(NOW - 31_536_000_000, 0), now);
    assert_ne!(checked(NOW, 300_000), now);
    assert_eq!(checked(NOW, 9 * 60_000)["old"], false);
    assert_eq!(checked(NOW, 10 * 60_000)["old"], true);
}

#[test]
fn malformed_requests_and_unknown_ids_never_change_state_or_echo_values() {
    let (mut core, _) = Core::new();
    core.handle(computers(&[STUDIO]));
    let ask = core.read(STUDIO);
    let before = core.page();
    let private = "a secret in a request";
    for event in [
        json!({"heard": {"id": ask["asks"][0]["id"], "end": {"answer": {"body": private}}, "now": {"steady": STEADY, "real": NOW}}}),
        json!({"heard": {"id": ask["asks"][0]["id"], "end": {"no_answer": {}}, "now": {"steady": STEADY, "real": NOW}, private: true}}),
        json!({"sign": {"id": 800, "public_key": STANDARD.encode(private), "now": {"ms": NOW, "clock": "computer"}}}),
        json!({"read": {"computers": [private, private]}}),
    ] {
        let reply = core.send(event);
        assert!(reply["refused"]["bad_request"]["part"].is_string());
        assert!(!reply.to_string().contains(private));
        assert_eq!(core.page(), before);
    }
    assert!(core.raw(br#"{"close":{}} null"#)["refused"].is_object());
    assert_eq!(
        core.heard(&ask, &permission_list())["keep"],
        json!([STUDIO])
    );
    let read = core.read(STUDIO);
    let unexpected = core.heard(&read, &json!({"modules": private}));
    assert_eq!(unexpected["unexpected"][0]["computer"], STUDIO);
    assert!(!unexpected.to_string().contains(private));
}

#[test]
fn a_panic_consumes_the_handle_without_leaking_its_payload() {
    let (mut core, _) = Core::new();
    let reply = unsafe { &mut *core.0 }.run(|_| panic!("a private permission body"));
    assert_eq!(unpack(reply), json!({"refused": {"panicked": {}}}));
    assert_eq!(
        core.send(json!({"close": {}})),
        json!({"refused": {"ended": {}}})
    );
}

#[test]
fn the_page_keeps_every_note_and_their_order() {
    let (mut core, _) = Core::new();
    let keys = [
        "not-read",
        "silent",
        "not-allowed",
        "module-off",
        "module-unread",
        "private",
        "incomplete",
        "bad-row",
    ];
    core.handle(computers(&keys));
    let read = core.read("silent");
    core.handle(
        json!({"heard": {"id": read["asks"][0]["id"], "end": {"no_answer": {}}, "now": {"steady": STEADY, "real": NOW}}}),
    );
    let read = core.read("not-allowed");
    core.handle(json!({"heard": {"id": read["asks"][0]["id"],
        "end": {"refused": {"code": "permissions_operator_required"}}, "now": {"steady": STEADY, "real": NOW}}}));
    core.list(
        "module-off",
        &sample("permissions-last-read-v1/empty.json")["stopped"]["reply"],
    );
    core.list(
        "module-unread",
        &sample("permissions-v1/list-all-unsupported.json")["reply"],
    );
    core.list("private", &signing_list());
    let kept = core.ask(json!({"to_keep": {"computer": "private"}}));
    core.handle(computers(
        &keys
            .into_iter()
            .filter(|key| *key != "private")
            .collect::<Vec<_>>(),
    ));
    core.handle(computers(&keys));
    core.handle(json!({"restore": {"computer": "private", "bytes": kept["bytes"]}}));
    core.list(
        "incomplete",
        &sample("permissions-incomplete-v1/incomplete-phone.json")["with_feature"]["reply"],
    );
    let mut broken = permission_list();
    broken["modules"][0]["grants"]
        .as_array_mut()
        .unwrap()
        .push(json!({"unreadable": true}));
    core.list("bad-row", &broken);
    let page = core.page();
    let notes = page["notes"].as_array().unwrap();
    let expected = [
        "not-read",
        "silent",
        "not-allowed",
        "module-off",
        "module-unread",
        "private",
        "private",
        "incomplete",
        "bad-row",
    ];
    assert_eq!(notes.len(), expected.len());
    for (note, name) in notes.iter().zip(expected) {
        assert!(
            text(&note["title"]).contains(name),
            "expected a note naming {name}"
        );
    }
    assert_ne!(
        notes[5], notes[6],
        "the restored computer has both a read and a privacy note"
    );
}

fn connection_rules_story() -> Value {
    let (mut core, _) = Core::new();
    core.handle(computers(&[STUDIO]));
    let grants = sample("person-action-rules-v1/permissions-list.json")["result"]["grants"].take();
    let list = json!({"version": "connection-rules", "modules": [{"module": "plexus", "status": "ok", "grants": grants}]});
    core.list(STUDIO, &list);
    let service = core.ask(json!({"service_rules": {"computer": STUDIO}}));
    let id = "plxr_fixture_exact";
    let entry = service["rules"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["id"] == id)
        .unwrap();
    assert_eq!(
        entry["removable"],
        json!({"offered": {"asks_the_person": false}})
    );
    let pressed =
        core.handle(json!({"press_id": {"computer": STUDIO, "module": "plexus", "id": id}}));
    core.heard(&pressed, &unchanged(&list));
    let question = core.asking();
    assert!(text(&question["question"]["title"]).contains("Revoke"));
    core.handle(json!({"close_over_the_rules": {}}));
    let stale = core.send(json!({"confirm": {"id": question["question"]["id"], "choice": 0}}));
    assert_eq!(stale, json!({"refused": {"bad_request": {"part": "id"}}}));
    assert_eq!(
        core.ask(json!({"service_rules": {"computer": STUDIO}})),
        service
    );
    service
}
