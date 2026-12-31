use base64::{Engine as _, engine::general_purpose::STANDARD};

use super::*;
use crate::rules_handle::tests::{Core, answer, fixture, sample, unpack};

mod installation;

const BROWSE: &str = include_str!("../../fixtures/catalog/browse-title.json");
const SWITCH: &str = include_str!("../../fixtures/catalog/switch.json");

#[test]
fn recorded_plugin_list_size() {
    let sample: Value = serde_json::from_str(include_str!(
        "../../../../../AlfonsoTests/Fixtures/catalog-browse-category-v1/browse.json"
    ))
    .unwrap();
    let mut story = Story::new(&[], vec![]);
    let opens = story.send(json!({"opens": {}}));
    story.send(
        json!({"fetched": {"id": id(&opens, "fetches", 0), "end": {"answer": {
            "status": sample["complete"]["status"],
            "body": STANDARD.encode(sample["complete"]["body"].as_str().unwrap())
        }}}}),
    );
    story.send(json!({"looks": {"filter": "plugins", "search": ""}}));
    let reply = story.question("list", json!({"now": now(story.at)}));
    println!("catalog-browse-category-v1 list: {} bytes", reply.len());
    let list: Value = serde_json::from_str(&reply).unwrap();
    assert_eq!(list["ok"]["rows"], json!([]));
    assert!(
        list["ok"]["shelves"]
            .as_array()
            .unwrap()
            .iter()
            .all(|one| one.get("rows").is_none())
    );
}

fn now(at: i64) -> Value {
    json!({"steady": at, "real": at + 100, "lasting": at + 100})
}

fn computer(key: &str) -> Value {
    json!({"key": key, "name": if key == "studio" { "Studio" } else { "Attic" }})
}

fn key(kind: &str, name: &str) -> Value {
    json!({"kind": kind, "name": name})
}

fn recorded(samples: &Value, name: &str) -> String {
    samples
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["case"] == name)
        .unwrap()["reply_bytes"]
        .as_str()
        .unwrap()
        .to_owned()
}

fn bytes_answer(body: &str) -> Value {
    json!({"answer": {"body": STANDARD.encode(body)}})
}

fn id(turn: &Value, field: &str, index: usize) -> u64 {
    turn[field][index]["id"].as_u64().unwrap()
}

struct Story {
    core: Core<RulesCatalog>,
    turns: Vec<Value>,
    refusals: Vec<Value>,
    at: i64,
    questions: Vec<Value>,
}

impl Story {
    fn new(computers: &[&str], records: Vec<Value>) -> Self {
        Self::in_language(computers, records, "en")
    }

    fn in_language(computers: &[&str], records: Vec<Value>, language: &str) -> Self {
        let computers: Vec<_> = computers.iter().map(|one| computer(one)).collect();
        let start = json!({"now": now(0), "computers": computers, "lists": [], "records": records,
            "app": {"languages": [language], "device": "iphone"}});
        let (core, first) = Core::new(
            start.to_string().as_bytes(),
            rules_catalog_new,
            rules_catalog_handle,
            rules_catalog_to_store,
            rules_catalog_free,
        );
        Self {
            core,
            turns: vec![first],
            refusals: Vec::new(),
            at: 0,
            questions: Vec::new(),
        }
    }

    fn live(&self) -> &Live {
        // The helper owns the handle for the duration of the story.
        unsafe { &*self.core.ptr }.0.as_ref().unwrap()
    }

    fn send(&mut self, event: Value) -> Value {
        self.at += 1;
        let turn = self
            .core
            .handle(json!({"now": now(self.at), "event": event}));
        self.turns.push(turn.clone());
        turn
    }

    fn refuses(&mut self, event: Value, part: &str) {
        let refusal = self
            .core
            .send(json!({"now": now(self.at + 1), "event": event}));
        assert_eq!(refusal, json!({"refused": {"bad_request": {"part": part}}}));
        self.refusals.push(refusal);
    }

    fn connect(&mut self, computer: &str) -> Value {
        let turn = self.send(json!({"session_up": {"computer": computer}}));
        self.send(json!({"offers": {"computer": computer, "review": true, "switch": true}}));
        turn
    }

    fn heard(&mut self, id: u64, end: Value) -> Value {
        self.send(json!({"heard": {"id": id, "end": end, "asked": self.at, "clock_ahead": 0}}))
    }

    fn version(&self, key: &Value) -> u64 {
        self.live()
            .pages
            .version(&serde_json::from_value(key.clone()).unwrap())
            .unwrap()
    }

    fn test_install(&mut self, event: install::Event) -> Value {
        // The bridge doesn't take review input yet. Set up an on-disk request by driving
        // the same Install instance that will receive the bridge's real events.
        self.at += 1;
        let now = serde_json::from_value(now(self.at)).unwrap();
        let live = unsafe { &mut *self.core.ptr }.0.as_mut().unwrap();
        let mut turn = Turn::default();
        live.installs(event, now, &mut turn);
        live.finish(turn, now)
    }

    fn fixture(self) -> Value {
        let mut fixture = json!({"turns": self.turns, "refusals": self.refusals});
        if !self.questions.is_empty() {
            fixture["questions"] = self.questions.into();
        }
        fixture
    }

    fn question(&self, kind: &str, body: Value) -> String {
        let bytes = json!({kind: body}).to_string();
        let mut reply = Reply {
            bytes: std::ptr::null_mut(),
            len: 0,
        };
        let text = unsafe {
            rules_catalog_ask(self.core.ptr, bytes.as_ptr(), bytes.len(), &mut reply);
            let text = std::str::from_utf8(crate::input(reply.bytes, reply.len))
                .unwrap()
                .to_owned();
            crate::signed_kit_free_reply(&mut reply);
            text
        };
        text
    }

    fn view(&mut self, kind: &str, body: Value) -> Value {
        let bytes = self.question(kind, body);
        let reply: Value = serde_json::from_str(&bytes).unwrap();
        assert!(reply.get("ok").is_some());
        self.questions
            .push(json!({"kind": kind, "reply_bytes": bytes}));
        reply["ok"].clone()
    }

    fn list(&mut self) -> Value {
        let mut list = self.view("list", json!({"now": now(self.at)}));
        for rows in ["rows", "in_use_rows"] {
            list[rows] = self.rows(list[rows].take());
        }
        list
    }

    fn shelf(&mut self, code: &str) -> Value {
        let numbers = self.view("shelf", json!({"code": code, "now": now(self.at)}))["rows"].take();
        self.rows(numbers)
    }

    fn rows(&mut self, numbers: Value) -> Value {
        if numbers.as_array().is_none_or(Vec::is_empty) {
            return numbers;
        }
        self.view("rows", json!({"numbers": numbers}))["rows"].take()
    }

    fn package(&mut self, key: &Value) -> Value {
        self.view("package", json!({"key": key, "now": now(self.at)}))
    }
}

fn switch_work_is_given_once() -> Value {
    let vectors: Value = serde_json::from_str(SWITCH).unwrap();
    let mut story = Story::new(&["studio"], vec![]);
    let opened = story.send(json!({"opens": {}}));
    assert_eq!(opened["fetches"][0]["path"], "/v1/browse?limit=50");
    let session = story.connect("studio");
    let ask = id(&session, "asks", 0);
    let end = bytes_answer(&recorded(&vectors, "terminal-never-set"));
    story.refuses(json!({"watch_ended": {"id": ask}}), "id");
    story.heard(ask, end.clone());
    story.refuses(json!({"heard": {"id": ask, "end": end, "asked": 4}}), "id");

    let seen = story.live().pages.switch.unwrap().0;
    let switch = &story.list()["switch"];
    assert_eq!(switch["seen"], seen);
    assert_eq!(switch["can_tap"], true);
    assert_eq!(switch["on"], false);
    let tap = json!({"tap_switch": {"seen": seen, "on": true, "request_key": "terminal-on"}});
    let turn = story.send(tap.clone());
    assert_eq!(turn["calls"].as_array().unwrap().len(), 1);
    let params: Value = serde_json::from_str(turn["calls"][0]["params"].as_str().unwrap()).unwrap();
    assert_eq!(
        params,
        json!({"on": true, "expect_log_position": 0, "request_key": "terminal-on"})
    );
    let call = id(&turn, "calls", 0);
    story.refuses(tap, "seen");
    assert_eq!(story.send(json!({"tick": {}}))["calls"], json!([]));
    let done = story.send(
        json!({"ended": {"id": call, "end": bytes_answer(&recorded(&vectors, "terminal-set-on"))}}),
    );
    assert_eq!(done["calls"], json!([]));
    assert_eq!(story.live().catalog.list().switch.unwrap().on, Some(true));
    assert_eq!(story.list()["switch"]["on"], true);
    story.refuses(
        json!({"ended": {"id": call, "end": {"not_known": {}}}}),
        "id",
    );
    let reading = id(&done, "asks", 0);
    story.heard(
        reading,
        bytes_answer(&recorded(&vectors, "terminal-read-on")),
    );

    let seen = story.live().pages.switch.unwrap().0;
    let turn = story
        .send(json!({"tap_switch": {"seen": seen, "on": false, "request_key": "terminal-off"}}));
    let call = id(&turn, "calls", 0);
    let doubt = json!({"ended": {"id": call, "end": {"not_known": {}}}});
    let reading = story.send(doubt.clone());
    assert_eq!(reading["calls"], json!([]));
    story.refuses(doubt, "end");
    story.heard(
        id(&reading, "asks", 0),
        bytes_answer(&recorded(&vectors, "terminal-read-on")),
    );
    assert_eq!(
        story.live().catalog.list().switch.unwrap().status,
        Some(catalog::SwitchStatus::NotConfirmed)
    );
    let refused: Value = serde_json::from_str(&recorded(&vectors, "terminal-stale")).unwrap();
    let turn =
        story.send(json!({"ended": {"id": call, "end": {"refused": {"code": refused["code"]}}}}));
    assert_eq!(turn["calls"], json!([]));
    assert_eq!(
        story.live().catalog.list().switch.unwrap().status,
        Some(catalog::SwitchStatus::ChangedElsewhere)
    );
    story.refuses(
        json!({"ended": {"id": call, "end": {"refused": {"code": refused["code"]}}}}),
        "id",
    );
    story.fixture()
}

fn stale_tap_does_not_open_and_another_package_keeps_its_version() -> Value {
    let mut story = Story::new(&["studio"], vec![]);
    let opens = story.send(json!({"opens": {}}));
    let sample: Value = serde_json::from_str(BROWSE).unwrap();
    let mut body: Value =
        serde_json::from_str(sample["complete"]["body"].as_str().unwrap()).unwrap();
    // Two entries deliberately share a name and a title. Only the kind separates their keys.
    let mut plugin = body["packages"][1].clone();
    plugin["kind"] = json!("plugin");
    body["packages"].as_array_mut().unwrap().push(plugin);
    story.send(
        json!({"fetched": {"id": id(&opens, "fetches", 0), "end": {"answer": {
        "status": sample["complete"]["status"], "body": STANDARD.encode(body.to_string()) }}}}),
    );
    let session = story.connect("studio");
    story.heard(id(&session, "asks", 0), answer(&json!({"packages": []})));

    let name = "@vendor/skill-title-third-party";
    let skill = key("skill", name);
    let plugin = key("plugin", name);
    for key in [&skill, &plugin, &skill] {
        story.send(json!({"package_opens": {"key": key}}));
    }
    let seen = story.version(&skill);
    let plugin_seen = story.version(&plugin);
    assert_eq!(
        story.package(&skill)["page"]["button"]["review"]["tap"]["version"],
        seen
    );
    assert_eq!(
        story.package(&plugin)["page"]["button"]["review"]["tap"]["version"],
        plugin_seen
    );
    story.send(json!({"package_closes": {"key": skill}}));
    assert_eq!(story.version(&skill), seen);
    let reading = story.send(json!({"must_read": {"computer": "studio"}}));
    let installed = json!({"packages": [{"kind": "skill", "name": name, "version": "1.0.0",
        "here": "active", "selected": true, "title": "Board tidy"}]});
    story.heard(id(&reading, "asks", 0), answer(&installed));
    assert_ne!(story.version(&skill), seen);
    assert_eq!(story.version(&plugin), plugin_seen);
    let turn =
        story.send(json!({"open": {"key": skill, "version": seen, "command": {"button": {}}}}));
    assert_eq!(turn["asks"], json!([]));
    assert_eq!(turn["packages"], json!([skill]));
    assert!(story.live().install.page().is_none());

    let turn = story
        .send(json!({"open": {"key": plugin, "version": plugin_seen, "command": {"button": {}}}}));
    assert_eq!(turn["asks"][0]["operation"], "catalog.review_prepare");
    let page = story.live().install.page().unwrap();
    assert_eq!(page.asked.kind, install::PackageKind::Plugin);
    assert_eq!(page.asked.name, name);
    assert_eq!(page.asked.title.as_deref(), Some("Board tidy"));
    story.send(json!({"package_closes": {"key": skill}}));
    story.refuses(
        json!({"open": {"key": skill, "version": seen, "command": {"button": {}}}}),
        "key",
    );
    story.send(json!({"package_opens": {"key": skill}}));
    assert!(story.version(&skill) > seen);
    story.fixture()
}

const SKILL: &str = "@example/hello-skill";

fn asked(computer: &str) -> install::Asked {
    install::Asked {
        computer: computer.into(),
        what: install::What::Add,
        kind: install::PackageKind::Skill,
        name: SKILL.into(),
        version: "1.0.0".into(),
        content: None,
        title: None,
    }
}

fn skill_reply(name: &str) -> Value {
    bytes_answer(&recorded(
        &sample("catalog-review-v2/plain-skill.json"),
        name,
    ))
}

fn saving(computer: &str, request_key: &str) -> (Story, Value) {
    let mut story = Story::new(&[computer], vec![]);
    story.connect(computer);
    let review = story.test_install(install::Event::Open(asked(computer)));
    story.heard(id(&review, "asks", 0), skill_reply("phone-prepare-skill"));
    let page = story.live().install.page().unwrap();
    assert!(page.can_say_yes);
    story.at = page.yes_ready_at;
    let review = page.review.unwrap();
    let turn = story.test_install(install::Event::Yes(install::Yes {
        version: page.version,
        choices: page.choices,
        review: review.id.clone(),
        digest: review.digest.clone(),
        key: request_key.into(),
    }));
    assert_eq!(turn["calls"], json!([]));
    assert_eq!(turn["records"].as_array().unwrap().len(), 1);
    (story, turn["records"][0].clone())
}

fn restored_request_checks_status_and_saved_rereads_once() -> Value {
    let (mut before, record) = saving("studio", "skill-apply");
    let sent = before.send(json!({"kept": {"key": "skill-apply"}}));
    assert_eq!(
        sent["calls"][0]["operation"],
        "catalog.review_apply_checked"
    );
    assert!(sent["calls"][0]["begin_within_ms"].as_i64().unwrap() > 0);
    before.refuses(json!({"kept": {"key": "skill-apply"}}), "key");

    let mut story = Story::new(&["studio", "attic"], vec![record]);
    let first = story.connect("studio");
    assert_eq!(first["asks"][0]["operation"], "catalog.review_status");
    assert_eq!(first["calls"], json!([]));
    let status = id(&first, "asks", 0);
    story.connect("attic");
    let open = story.send(json!({"opens": {}}));
    for (i, _) in open["asks"].as_array().unwrap().iter().enumerate() {
        story.heard(id(&open, "asks", i), answer(&json!({"packages": []})));
    }
    let applied = skill_reply("phone-status-by-review");
    let saved = story.heard(status, applied.clone());
    let reread: Vec<_> = saved["asks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|one| {
            assert_eq!(one["operation"], "catalog.installed");
            one["computer"].as_str().unwrap()
        })
        .collect();
    assert_eq!(reread, ["studio", "attic"]);
    assert!(story.live().install.under_way().next().is_none());
    assert_eq!(saved["drop"], json!(["skill-apply"]));
    story.refuses(
        json!({"heard": {"id": status,"end": applied,"asked": 1}}),
        "id",
    );
    let tick = story.send(json!({"tick": {}}));
    assert_eq!(tick["asks"], json!([]));
    assert!(story.turns.iter().all(|turn| turn["calls"] == json!([])));
    story.fixture()
}

fn studio_readiness(state: install::State) -> install::Here {
    let install::State::Saved(saved) = state else {
        panic!("the review isn't saved")
    };
    saved
        .computers
        .into_iter()
        .find(|(computer, _)| computer.id == "studio")
        .unwrap()
        .1
}

fn unpair_discards_the_computers_lists_records_and_work() -> Value {
    let (_, studio_record) = saving("studio", "studio-request");
    let (_, attic_record) = saving("attic", "attic-request");
    let mut story = Story::new(&["studio", "attic"], vec![attic_record, studio_record]);
    let studio = story.connect("studio");
    let attic = story.connect("attic");
    let studio_status = id(&studio, "asks", 0);
    let attic_status = id(&attic, "asks", 0);
    let open = story.send(json!({"opens": {}}));
    story.test_install(install::Event::Open(asked("attic")));
    let saved = story.heard(attic_status, skill_reply("phone-status-by-review"));
    assert_eq!(saved["asks"].as_array().unwrap().len(), 2);
    let studio_read = id(&saved, "asks", 0);
    let studio_watch = id(&open, "open", 0);
    story.heard(
        studio_read,
        answer(&json!({"packages": [{"kind": "skill", "name": SKILL,
        "version": "1.0.0", "pinned": true, "selected": true, "here": "active"}]})),
    );
    let attic_saved = story
        .live()
        .install
        .under_way()
        .find(|one| one.asked.computer == "attic")
        .unwrap();
    assert_eq!(studio_readiness(attic_saved.state), install::Here::Ready);
    assert!(story.core.ask(json!({"name": "computer-studio"}))["bytes"].is_string());

    let turn = story.send(json!({"computers": {"computers": [computer("attic")]}}));
    assert_eq!(turn["store"], json!([{"name": "computer-studio"}]));
    assert_eq!(turn["drop"], json!(["studio-request"]));
    assert_eq!(turn["close"], json!([studio_watch]));
    assert_eq!(turn["forget"], json!([studio_status]));
    assert_eq!(
        story.core.ask(json!({"name": "computer-studio"}))["bytes"],
        Value::Null
    );
    story.refuses(
        json!({"heard": {"id": studio_status, "end": {"no_answer": {}}, "asked": 4}}),
        "id",
    );
    story.refuses(json!({"watch_ended": {"id": studio_watch}}), "id");

    story.send(json!({"computers": {"computers": [computer("studio"), computer("attic")]}}));
    story.connect("studio");
    let page = story.live().install.page().unwrap();
    assert_eq!(studio_readiness(page.state), install::Here::NotKnown);
    story.send(json!({"close_sheet": {}}));
    story.test_install(install::Event::Open(asked("attic")));
    assert_eq!(
        story.live().install.page().unwrap().state,
        install::State::Checking
    );
    assert!(
        story
            .live()
            .catalog
            .package(&catalog::PackageId {
                kind: "skill".into(),
                name: SKILL.into()
            })
            .is_none()
    );
    story.fixture()
}

fn listing(name: &str, title: &str, category: Option<&str>) -> Value {
    let mut listing = json!({"kind": "plugin", "name": name, "latest_version": "1.0.0", "title": title,
        "first_party": false, "summary": "Publisher **plain** words."});
    if let Some(category) = category {
        listing["category"] = category.into();
    }
    listing
}

fn public(story: &mut Story, fetch: u64, listings: &[Value]) {
    let body = json!({"schema": "ck-catalog-browse/v1", "packages": listings});
    story.send(json!({"fetched": {"id": fetch, "end": {"answer":
        {"status": 200, "body": STANDARD.encode(body.to_string())}}}}));
}

fn view_story(language: &str) -> Story {
    let mut story = Story::in_language(&["studio", "attic"], vec![], language);
    let opens = story.send(json!({"opens": {}}));
    let mut unknown = listing(
        "@vendor/unknown",
        "Unknown category",
        Some("future_category"),
    );
    unknown["icon"] =
        json!({"sha256": "a".repeat(64), "url": "https://example.test/not-a-picture"});
    public(
        &mut story,
        id(&opens, "fetches", 0),
        &[
            unknown,
            listing("@vendor/no-category", "No category", None),
            listing("@vendor/code", "Code plugin", Some("code")),
            listing("@vendor/data", "Data plugin", Some("data")),
            listing("@vendor/calendar", "Calendar plugin", Some("calendar")),
        ],
    );
    let studio = story.connect("studio");
    let attic = story.connect("attic");
    let installed = json!({"packages": [
        {"kind": "plugin", "name": "@vendor/code", "version": "1.0.0", "here": "active", "selected": true,
         "used_by": {"agents": ["ag_juniper"], "projects": [], "computer": []}},
        {"kind": "plugin", "name": "@vendor/installed-only", "version": "1.0.0", "here": "active", "selected": true,
         "title": "Installed only"}
    ]});
    story.heard(id(&studio, "asks", 0), answer(&installed));
    story.heard(id(&attic, "asks", 0), json!({"no_answer": {}}));
    story.send(
        json!({"names": {"fonsos": [{"id": "ag_juniper", "name": "Juniper"}], "projects": []}}),
    );
    assert_eq!(
        story.send(json!({"looks": {"filter": "plugins", "search": ""}}))["changed"],
        json!(["list"])
    );
    story
}

#[test]
fn silent_computer_is_named_and_usage_stays_uncertain() {
    let mut story = view_story("en");
    let list = story.list();
    assert!(list["notes"].as_array().unwrap().iter().any(|note| {
        note["is_checking"] == false
            && note["words"]["pieces"]
                .as_array()
                .unwrap()
                .iter()
                .any(|piece| piece["name"]["text"] == "Attic")
    }));
    let rows = story.shelf("other");
    let row = rows
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["key"]["name"] == "@vendor/unknown")
        .unwrap();
    let detail = row["detail"]["pieces"].as_array().unwrap();
    assert!(
        detail.iter().any(|piece| piece["words"]["text"]
            .as_str()
            .is_some_and(|text| text.contains("Use unknown"))),
        "{detail:?}"
    );
}

#[test]
fn incomplete_plugin_shelves_do_not_count_and_other_keeps_registry_order() {
    let mut story = view_story("en");
    let list = story.list();
    assert_eq!(list["in_use_rows"][0]["key"]["name"], "@vendor/code");
    let shelves = list["shelves"].as_array().unwrap();
    assert!(shelves.iter().all(|shelf| shelf["count"].is_null()));
    assert_eq!(list["rows"], json!([]));
    assert!(shelves.iter().all(|shelf| shelf.get("rows").is_none()));
    assert_eq!(story.shelf("code")[0]["key"]["name"], "@vendor/code");
    assert!(story.shelf("unknown-code").is_null());
    let other = shelves
        .iter()
        .find(|shelf| shelf["code"] == "other")
        .unwrap();
    let other_rows = story.shelf("other");
    let names: Vec<_> = other_rows
        .as_array()
        .unwrap()
        .iter()
        .map(|one| one["key"]["name"].as_str().unwrap())
        .collect();
    assert_eq!(
        names,
        [
            "@vendor/unknown",
            "@vendor/no-category",
            "@vendor/installed-only"
        ]
    );
    assert_eq!(other_rows[0]["picture"], "a".repeat(64));
    assert!(!list.to_string().contains("not-a-picture"));
    assert!(
        other["examples"]["ours"]["words"]["pieces"]
            .as_array()
            .unwrap()
            .iter()
            .any(|piece| piece["name"]["text"] == "Unknown category")
    );

    let reading = story.send(json!({"must_read": {"computer": "attic"}}));
    story.heard(id(&reading, "asks", 0), answer(&json!({"packages": []})));
    let complete = story.list();
    assert_eq!(
        complete["shelves"]
            .as_array()
            .unwrap()
            .iter()
            .find(|shelf| shelf["code"] == "other")
            .unwrap()["count"],
        3
    );
}

#[test]
fn outside_publisher_and_summary_stay_out_of_app_sentences() {
    let mut story = view_story("en");
    let package = story.package(&key("plugin", "@vendor/unknown"));
    let page = &package["page"];
    assert!(page["outside"].is_object());
    assert_eq!(page["by"]["name"], json!({"own": {"text": "@vendor"}}));
    assert!(page["by"]["certified"].is_null());
    assert_eq!(
        page["summary"],
        json!({"own": {"text": "Publisher **plain** words."}})
    );
    assert!(
        !page["outside"]
            .to_string()
            .contains("Publisher **plain** words.")
    );
}

#[test]
fn a_letter_in_the_search_names_rows_that_the_app_has() {
    let mut story = Story::new(&["studio"], vec![]);
    let opens = story.send(json!({"opens": {}}));
    public(
        &mut story,
        id(&opens, "fetches", 0),
        &[
            listing("@vendor/code", "Code", None),
            listing("@vendor/data", "Data", None),
        ],
    );
    let studio = story.connect("studio");
    let used = json!({"packages": [
        {"kind": "plugin", "name": "@vendor/code", "version": "1.0.0", "here": "active", "selected": true,
         "used_by": {"agents": ["ag_juniper"], "projects": [], "computer": []}}
    ]});
    story.heard(id(&studio, "asks", 0), answer(&used));
    story.send(
        json!({"names": {"fonsos": [{"id": "ag_juniper", "name": "Juniper"}], "projects": []}}),
    );
    let numbers = |story: &mut Story, search: &str| -> Vec<u64> {
        story.send(json!({"looks": {"filter": "all", "search": search}}));
        let mut list = story.view("list", json!({"now": now(story.at)}));
        serde_json::from_value(list["rows"].take()).unwrap()
    };
    let all = numbers(&mut story, "");
    let found = numbers(&mut story, "data");
    assert_eq!(found.len(), 1);
    assert!(all.contains(&found[0]));
    assert_eq!(numbers(&mut story, ""), all);
    let before = story.rows(json!(all));

    // A Fonso's new name stands in one row. Only that one is another row now.
    story.send(
        json!({"names": {"fonsos": [{"id": "ag_juniper", "name": "Maple"}], "projects": []}}),
    );
    let after = numbers(&mut story, "");
    let changed: Vec<_> = (0..all.len()).filter(|at| all[*at] != after[*at]).collect();
    assert_eq!(changed.len(), 1);
    let drawn = story.rows(json!(after));
    assert_eq!(drawn[changed[0]]["key"]["name"], "@vendor/code");
    assert_ne!(drawn[changed[0]], before[changed[0]]);
    assert!(story.rows(json!([all[changed[0]]]))[0].is_null());
}

#[test]
fn questions_return_identical_bytes_without_changing_the_tap_or_doing_work() {
    let mut story = view_story("en");
    let key = key("plugin", "@vendor/unknown");
    let unopened = story.package(&key);
    assert!(unopened["page"]["button"]["review"]["tap"].is_null());
    story.send(json!({"package_opens": {"key": key}}));
    let tap = story.package(&key)["page"]["button"]["review"]["tap"].clone();
    let version = tap["version"].as_u64().unwrap();
    for (kind, body) in [
        ("list", json!({"now": now(story.at)})),
        ("package", json!({"key": key, "now": now(story.at)})),
        ("text", json!({"id": 9, "offset": 0})),
    ] {
        assert_eq!(
            story.question(kind, body.clone()),
            story.question(kind, body)
        );
    }
    assert_eq!(story.version(&key), version);
    let tick = story.send(json!({"tick": {}}));
    for field in [
        "fetches", "asks", "calls", "open", "close", "forget", "changed",
    ] {
        assert_eq!(tick[field], json!([]));
    }
    assert_eq!(story.package(&key)["page"]["button"]["review"]["tap"], tap);
    let turn =
        story.send(json!({"open": {"key": key, "version": version, "command": tap["command"]}}));
    assert_eq!(turn["asks"][0]["operation"], "catalog.review_prepare");
}

#[test]
fn a_withdrawn_package_remains_readable_when_a_computer_has_it() {
    let mut story = Story::new(&["studio"], vec![]);
    let opens = story.send(json!({"opens": {}}));
    let name = "@vendor/withdrawn";
    let key = key("plugin", name);
    public(
        &mut story,
        id(&opens, "fetches", 0),
        &[listing(name, "Public title", None)],
    );
    let studio = story.connect("studio");
    story.heard(id(&studio, "asks", 0), answer(&json!({"packages": [
        {"kind": "plugin", "name": name, "version": "1.0.0", "here": "active", "selected": true, "title": "Installed title"}
    ]})));
    let listed = story.package(&key);
    assert_eq!(listed["page"]["title"]["own"]["text"], "Public title");
    story.send(json!({"closes": {}}));
    story.at += 60_000;
    let opens = story.send(json!({"opens": {}}));
    public(&mut story, id(&opens, "fetches", 0), &[]);
    let withdrawn = story.package(&key);
    assert_eq!(withdrawn["page"]["title"]["own"]["text"], "Installed title");
    assert_eq!(
        withdrawn["page"]["computers"][0]["versions"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
}

fn drawing_in(language: &str) -> Value {
    let mut story = view_story(language);
    let list = story.list();
    story.shelf("other");
    story.shelf("unknown-code");
    let named = key("plugin", "@vendor/unknown");
    story.send(json!({"package_opens": {"key": named}}));
    let third_party = story.package(&named);
    let installed = story.package(&key("plugin", "@vendor/installed-only"));
    let missing = story.package(&key("plugin", "@vendor/nowhere"));
    assert!(
        installed["page"]["computers"]
            .as_array()
            .unwrap()
            .iter()
            .any(|one| one["key"] == "studio" && !one["versions"].as_array().unwrap().is_empty())
    );
    assert!(!missing["missing"]["words"].as_array().unwrap().is_empty());
    assert!(third_party["page"]["outside"].is_object());
    assert!(list["plugins_only"].as_bool().unwrap());
    let filtered = story.send(json!({"looks": {"filter": "plugins", "search": "data"}}));
    assert_eq!(filtered["changed"], json!(["list"]));
    let searched = story.list();
    assert_eq!(searched["rows"].as_array().unwrap().len(), 1);
    assert_eq!(searched["rows"][0]["key"]["name"], "@vendor/data");
    assert_eq!(searched["shelves"], json!([]));
    story.view("text", json!({"id": 1, "offset": 0}));
    story.fixture()
}

fn sentence_count(value: &Value, language: &str) -> usize {
    match value {
        Value::Array(values) => values.iter().map(|one| sentence_count(one, language)).sum(),
        Value::Object(object) if object.contains_key("pieces") => {
            assert_eq!(object["language"], language);
            1
        }
        Value::Object(object) => object
            .values()
            .map(|one| sentence_count(one, language))
            .sum(),
        _ => 0,
    }
}

fn all_sentences(fixture: &Value, language: &str) -> usize {
    fixture["questions"]
        .as_array()
        .unwrap()
        .iter()
        .map(|question| {
            let reply = serde_json::from_str(question["reply_bytes"].as_str().unwrap()).unwrap();
            sentence_count(&reply, language)
        })
        .sum()
}

fn text_story() -> Value {
    use install::{Text, TextContent, TextId, TextOf, TextPage, TextState};
    let mut story = Story::new(&[], vec![]);
    let id = TextId(7);
    let of = TextOf::Source {
        package: "@vendor/flow".into(),
    };
    let text = (0..401)
        .map(|i| format!("line {i}"))
        .collect::<Vec<_>>()
        .join("\n");
    let live = unsafe { &mut *story.core.ptr }.0.as_mut().unwrap();
    live.install_actions(
        vec![install::Action::ShowText(Box::new(Text {
            id,
            of: of.clone(),
            content: TextContent::Source {
                language: "plain".into(),
                text: words_prose(&text),
            },
        }))],
        serde_json::from_value(now(0)).unwrap(),
        &mut Turn::default(),
    );
    let page = TextPage {
        id,
        of,
        state: TextState::Ready,
    };
    live.pages.text_slot.refresh(Some(&page), &live.app.words());
    let first = story.view("text", json!({"id": 7, "offset": 0}));
    let second = story.view("text", json!({"id": 7, "offset": 200}));
    let third = story.view("text", json!({"id": 7, "offset": 400}));
    for (view, offset, number, next) in [
        (first, 0, 200, json!(200)),
        (second, 200, 200, json!(400)),
        (third, 400, 1, Value::Null),
    ] {
        assert_eq!(view["text"]["lines"].as_array().unwrap().len(), number);
        assert_eq!(
            view["text"]["lines"][0]["line"]["parts"][0]["words"]["text"],
            format!("line {offset}")
        );
        assert_eq!(view["text"]["next_offset"], next);
    }
    assert!(story.view("text", json!({"id": 8, "offset": 0}))["text"].is_null());
    assert_eq!(
        story.send(json!({"close_sheet": {}}))["changed"],
        json!(["text"])
    );
    assert!(story.view("text", json!({"id": 7, "offset": 0}))["text"].is_null());
    story.fixture()
}

fn words_prose(text: &str) -> package_words::Prose {
    package_words::Prose {
        paragraphs: phone_approval::paragraphs(text),
    }
}

#[test]
fn comparison_pages_cross_file_boundaries_without_losing_marks() {
    use install::{
        Changed, Comparison, FileChange, Text, TextContent, TextId, TextOf, TextPage, TextState,
    };
    let mut slot = text::TextSlot::default();
    let id = TextId(8);
    let of = TextOf::Files {
        package: "@vendor/flow".into(),
    };
    let file = |path: &str, lines: Option<package_words::Prose>| FileChange {
        path: path.into(),
        change: Changed::Changed,
        before: None,
        after: None,
        lines,
    };
    slot.show(Box::new(Text {
        id,
        of: of.clone(),
        content: TextContent::Files(Comparison {
            files: vec![
                file(
                    "first.txt",
                    Some(words_prose(&vec!["plain"; 199].join("\n"))),
                ),
                file("no-lines.txt", None),
                file("last.txt", Some(words_prose("last\u{202e}\n**literal**"))),
            ],
            files_are_cut: true,
            used_by: None,
        }),
    }));
    let page = TextPage {
        id,
        of,
        state: TextState::Ready,
    };
    let app = wire::App::default();
    assert!(slot.refresh(Some(&page), &app.words()));
    let first = slot.read(8, 0).unwrap();
    let second = slot.read(8, 200).unwrap();
    assert_eq!(first["lines"].as_array().unwrap().len(), 200);
    assert_eq!(first["lines"][198]["file"], 0);
    assert_eq!(first["lines"][199]["file"], 2);
    assert_eq!(
        first["lines"][199]["line"]["parts"][1]["code"]["text"],
        "\\u202e"
    );
    assert!(first["information"]["files"][1]["no_lines"].is_object());
    assert!(first["information"]["cut"].is_object());
    assert_eq!(second["lines"][0]["file"], 2);
    assert_eq!(
        second["lines"][0]["line"]["parts"][0]["words"]["text"],
        "**literal**"
    );
    assert!(second["next_offset"].is_null());
}

#[test]
fn catalog_replies() {
    let (english, turkish) = (drawing_in("en"), drawing_in("tr"));
    let sentences = all_sentences(&english, "en");
    assert!(sentences > 0);
    assert_eq!(all_sentences(&turkish, "tr"), sentences);
    fixture(
        "catalog",
        json!({
            "switch": switch_work_is_given_once(),
            "packages": stale_tap_does_not_open_and_another_package_keeps_its_version(),
            "restored": restored_request_checks_status_and_saved_rereads_once(),
            "unpaired": unpair_discards_the_computers_lists_records_and_work(),
            "drawing_en": english,
            "drawing_tr": turkish,
            "text": text_story(),
            "installations": installation::whole_installation(),
            "signed_installation": installation::sealed_before_apply(),
            "uncertain_installation": installation::lost_and_restored(),
            "unopenable_seal": installation::unopenable_seal(),
            "stale_yes": installation::stale_yes(),
            "cancelled_signature": installation::cancelled_signature(),
            "ended_signature": installation::late_signature(),
            "flawed_review": installation::flawed_review(),
            "review_needs": installation::review_needs(),
            "review_text": installation::program(),
            "review_tr": installation::turkish(),
            "standing": installation::standing(),
        }),
    );
}

#[test]
fn malformed_catalog_requests_are_atomic_and_panic_ends_the_handle() {
    let mut story = Story::new(&["studio"], vec![]);
    let open = story.send(json!({"opens": {}}));
    let fetch = id(&open, "fetches", 0);
    let reply = story.core.raw(br#"{"now":{"steady":1,"real":101,"lasting":101},"event":{"fetched":{"id":1,"end":{"answer":{"status":200,"body":"private text"}}}}}"#);
    assert_eq!(reply, json!({"refused":{"bad_request":{"part":"request"}}}));
    story.send(json!({"fetched":{"id":fetch,"end":{"no_answer":{}}}}));

    let state = &mut unsafe { &mut *story.core.ptr }.0;
    let reply = crate::rules_handle::run(state, b"null", |_, (): ()| panic!("private text"));
    assert_eq!(unpack(reply), json!({"refused":{"panicked":{}}}));
    assert_eq!(
        story
            .core
            .send(json!({"now": now(20), "event": {"tick": {}}})),
        json!({"refused":{"ended":{}}})
    );
}
