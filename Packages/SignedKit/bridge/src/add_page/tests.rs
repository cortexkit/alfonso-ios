use serde_json::{Value, json};

use super::*;

const REQUEST: &str = "01J00000000000000000000001";

struct Story {
    live: Live,
    at: u64,
    turn: Value,
}

impl Story {
    fn new(what: Value) -> Self {
        let start = json!({"what": what, "languages": ["en"], "tablet": false, "camera": true, "clock": clock()});
        let (live, turn) = Live::new(serde_json::from_value(start).unwrap());
        Self {
            live,
            at: 1_000,
            turn,
        }
    }

    /// Gives the orders. Two seconds go by before each event, because a press right after a new page isn't meant for it.
    fn event(&mut self, event: Value) -> Vec<Value> {
        self.at += 2_000;
        let request = json!({"at": self.at, "clock": clock(), "event": event});
        let turn = self.live.handle(serde_json::from_value(request).unwrap());
        self.turn = turn.map_err(|_| "refused").unwrap();
        self.turn["do"].as_array().unwrap().clone()
    }

    fn press(&mut self, which: &str) -> Vec<Value> {
        let number = self.turn["page"][which]["number"].clone();
        self.event(json!({"pressed": {"button": number}}))
    }

    fn says(&self, part: &str) -> String {
        text(&self.turn["page"][part])
    }
    fn label(&self, which: &str) -> String {
        text(&self.turn["page"][which]["label"])
    }
}

fn clock() -> Value {
    json!({"now": 1_798_740_000_000_i64, "turns": [{"from": 0, "seconds": 3600}]})
}

/// A sentence as one text.
fn text(sentence: &Value) -> String {
    let pieces = sentence["pieces"].as_array().into_iter().flatten();
    let texts = pieces.filter_map(|piece| {
        ["words", "name", "quote"]
            .iter()
            .find_map(|kind| piece[kind]["text"].as_str())
    });
    texts.collect()
}

/// The number of the first order of this kind.
fn number(orders: &[Value], kind: &str) -> Value {
    let order = orders.iter().find_map(|order| order.get(kind));
    order.unwrap_or_else(|| panic!("no {kind} in {orders:?}"))["number"].clone()
}

/// Up to the question.
fn asked() -> Story {
    let mut story = Story::new(json!({"fresh": {}}));
    assert_eq!(story.says("title"), "Add a computer");
    assert_eq!(story.turn["page"]["field"], "scanner");
    story.press("main");
    assert_eq!(story.turn["page"]["field"], "digits");
    assert_eq!(story.turn["page"]["main"]["press"], "continue");
    let orders = story.event(json!({"typed": {"text": "4711 8302 5519"}}));
    assert_eq!(orders[0]["look_up"]["digits"], "4711");
    let looked = number(&orders, "look_up");
    let orders = story.event(json!({"found": {"number": looked, "found": {"taken": {"request": REQUEST, "ends_in": 600_000}}}}));
    assert_eq!(orders[0]["exchange"]["code"], "471183025519");
    assert_eq!(orders[0]["exchange"]["scanned"], false);
    let exchanged = number(&orders, "exchange");
    let mut orders = story.event(json!({"exchanged": {"number": exchanged, "exchanged":
        {"met": {"name": "Juniper studio", "member": "new", "network": {"kind": "same", "city": null, "country": null}}}}}));
    orders.extend(
        story.event(json!({"paired": {"computers": [
        {"key": "88", "name": "Den", "on_now": true, "same_machine": false, "takes_yes": true}]}})),
    );
    let prepared = number(&orders, "prepare");
    story.event(json!({"prepared": {"number": prepared, "came": {"through": {}}}}));
    story
}

#[test]
fn the_question_names_the_computers_and_its_yes_carries_them() {
    let mut story = asked();
    assert_eq!(
        story.says("title"),
        "Add “Juniper studio” to your computers?"
    );
    let rows = story.turn["page"]["rows"].as_array().unwrap().clone();
    assert_eq!(
        rows.iter()
            .map(|row| row["computer"].clone())
            .collect::<Vec<_>>(),
        [json!("88"), json!(null)]
    );
    assert_eq!(text(&rows[0]["says"]), "on now");
    assert_eq!(story.label("main"), "Add");
    assert_eq!(story.turn["page"]["main"]["checks"], true);

    let orders = story.press("main");
    let check = &orders[0]["check"];
    assert_eq!(check["decision"]["computers"], json!(["88"]));
    assert_eq!(check["decision"]["name"], "Juniper studio");
    let checked = number(&orders, "check");
    let orders = story.event(json!({"checked": {"number": checked, "checked": {"passed": {}}}}));
    let kept = orders[0]["store"]["text"].as_str().unwrap().to_owned();
    assert_eq!(orders[0]["store"]["request"], REQUEST);
    let stored = number(&orders, "store");
    let orders = story.event(json!({"stored": {"number": stored, "stored": true}}));
    let sent = number(&orders, "send");
    let receipt = number(&orders, "await_receipt");
    story.event(json!({"sent": {"number": sent, "came": {"through": {}}}}));
    let orders = story.event(json!({"receipt": {"number": receipt, "receipt": "stored"}}));
    let stored = number(&orders, "store");
    let orders = story.event(json!({"stored": {"number": stored, "stored": true}}));
    // The signed statements lie at the account service before it tells the other computers of the approval.
    assert!(
        orders.iter().all(|order| order.get("approve").is_none()),
        "{orders:?}"
    );
    let handed = number(&orders, "hand_out");
    let orders = story.event(json!({"handed_out": {"number": handed, "came": {"through": {}}}}));
    let approved = number(&orders, "approve");
    // Without an answer it goes again, and at once when there's a network again.
    story.event(json!({"approved": {"number": approved, "approved": {"no_answer": {}}}}));
    let orders = story.event(json!({"online": {}}));
    let approved = number(&orders, "approve");
    let orders = story.event(json!({"approved": {"number": approved, "approved":
        {"added": {"works_at": 1_798_740_000_000_i64, "works_in": 0}}}}));
    assert!(
        orders
            .iter()
            .any(|order| order["take_in"]["request"] == REQUEST),
        "{orders:?}"
    );
    assert_eq!(story.says("title"), "“Juniper studio” is added");

    // Without a receipt nothing is approved after a restart.
    let mut again = Story::new(json!({"kept": {"text": kept}}));
    let orders = again.event(json!({"woke": {}}));
    assert_eq!(orders[0]["decline"]["request"], REQUEST);
    assert!(orders.iter().all(|order| order.get("approve").is_none()));
}

#[test]
fn a_press_on_a_button_that_is_gone_does_nothing() {
    let mut story = asked();
    let old = story.turn["page"]["main"]["number"].clone();
    story.event(json!({"paired": {"computers": []}}));
    let orders = story.event(json!({"pressed": {"button": old}}));
    assert!(
        orders.iter().all(|order| order.get("check").is_none()),
        "{orders:?}"
    );
    assert!(
        story
            .event(json!({"pressed": {"button": 9_999}}))
            .is_empty()
    );
}

#[test]
fn a_check_that_led_to_nothing_leaves_the_question_with_a_note() {
    for (checked, note) in [
        (
            json!({"no_answer": {}}),
            "This phone can’t reach CortexKit.",
        ),
        (json!({"no_screen_lock": {}}), "This phone has no passcode"),
    ] {
        let mut story = asked();
        let orders = story.press("main");
        let number = number(&orders, "check");
        story.event(json!({"checked": {"number": number, "checked": checked}}));
        assert_eq!(
            story.says("title"),
            "Add “Juniper studio” to your computers?"
        );
        assert!(
            story.says("note").starts_with(note),
            "{}",
            story.says("note")
        );
    }
}

#[test]
fn the_card_about_another_devices_computer_can_take_it_back() {
    let news = json!({"added": {"request": REQUEST, "name": "Test Mac", "by": "Juniper’s iPhone", "works_at": null}});
    let mut story = Story::new(news);
    assert_eq!(story.says("title"), "A computer was added");
    assert_eq!(
        text(&story.turn["page"]["texts"][0]),
        "“Test Mac” is in your account, allowed on Juniper’s iPhone."
    );
    assert_eq!(story.turn["page"]["main"]["look"], "red");
    let orders = story.press("main");
    let read = number(&orders, "read_adds");
    let orders =
        story.event(json!({"standing": {"number": read, "standing": {"row": {"state": "ready"}}}}));
    let taken = number(&orders, "take_back");
    story.event(json!({"taken_back": {"number": taken, "taken": {"done": {}}}}));
    assert_eq!(story.says("title"), "“Test Mac” was removed");
}

#[test]
fn typing_shows_groups_and_ten_wrong_codes_in_an_hour_are_too_many() {
    let mut story = Story::new(json!({"fresh": {}}));
    let question = serde_json::from_value(json!({"typed": {"text": "471183025519"}})).unwrap();
    assert_eq!(
        story.live.ask(question),
        json!({"can_continue": true, "in_groups": "4711 8302 5519"})
    );

    let says = info(json!({"wait_until": {"begun": vec![1_000_000; 10], "now": 1_000_000}}));
    assert_eq!(says, json!({"ok": {"until": 1_000_000 + 3_600_000}}));
}

#[test]
fn the_code_of_a_computer_that_has_alfonso_already_leads_to_the_apps_own_pairing() {
    let (code, read) = ("ckpair:1/AYw8f8cV", " ckpair:1/AYw8f8cV\n");
    let goes_on = json!({"pair_instead": {"code": code}});
    let mut story = Story::new(json!({"fresh": {}}));
    let orders = story.event(json!({"scanned": {"text": read}}));
    assert_eq!(orders, std::slice::from_ref(&goes_on));

    let mut story = Story::new(json!({"fresh": {}}));
    story.press("main");
    let question = serde_json::from_value(json!({"typed": {"text": read}})).unwrap();
    let says = json!({"can_continue": true, "in_groups": read});
    assert_eq!(story.live.ask(question), says);
    let orders = story.event(json!({"typed": {"text": read}}));
    assert_eq!(orders, [goes_on]);

    let before = &info(json!({"before": {"languages": ["en"]}}))["ok"];
    assert_eq!(text(&before["button"]), "Scan or type its code");
    let names: Vec<_> = before["names"]
        .as_array()
        .into_iter()
        .flatten()
        .map(text)
        .collect();
    assert_eq!(names, ["Computers", "Add a phone"]);
    let sentence = text(&before["text"]);
    assert!(
        names.iter().all(|name| sentence.contains(name)),
        "{sentence}"
    );
}

#[test]
fn a_computer_that_was_taken_in_is_looked_after_until_it_has_joined() {
    let what = |standing: Value, ago: u64| {
        let says = info(json!({"afterwards": {"standing": standing, "taken_in_ms_ago": ago}}));
        says["ok"]["what"].as_str().unwrap().to_owned()
    };
    let (row, day) = (|state: Value| json!({"row": {"state": state}}), 86_400_000);
    assert_eq!(what(row(json!("ready")), 0), "keep_looking");
    assert_eq!(what(row(json!("joined")), 0), "let_go");
    assert_eq!(what(row(json!("cancelled")), day), "take_out");
    assert_eq!(what(row(Value::Null), day), "let_go");
    assert_eq!(what(json!({"no_answer": {}}), day), "keep_looking");
}

fn info(ask: Value) -> Value {
    let ask = ask.to_string();
    let mut reply = Reply {
        bytes: std::ptr::null_mut(),
        len: 0,
    };
    unsafe {
        rules_add_page_info(ask.as_ptr(), ask.len(), &mut reply);
        let says: Value = serde_json::from_slice(crate::input(reply.bytes, reply.len)).unwrap();
        crate::signed_kit_free_reply(&mut reply);
        says
    }
}
