use super::*;

const ME: &str = "test-phone";
const ISSUED: i64 = 1_798_737_600_000;
const MINUTE: i64 = 60_000;
const FIRST: [&str; 3] = ["aa", "bb", "cc"];

fn digest(short: &str) -> String {
    short.repeat(32)
}

fn fact(id: &str, name: &str, main: bool) -> Value {
    json!({"id": id, "name": name, "main": main, "reach": "connected",
        "updates_from_here": "offered", "counts_there": "yes", "is_current": true})
}

fn fact_list() -> Vec<Value> {
    vec![
        fact("b", "Birch", true),
        fact("c", "Cedar", false),
        fact("a", "Alder", false),
    ]
}

fn snapshot(plan: Option<&str>, word: Value, apply: Value, healthy: bool, at: i64) -> Value {
    let rows = plan.map(|_| json!({"id": "broca", "from": "1.0.0", "to": "2.0.0"}));
    let state = if healthy { "running" } else { "failed" };
    json!({
        "schema": "ck.computer/v1", "read_at_ms": at,
        "cortexkit": {"version": "1.0.0"},
        "parts": [{"module_id": "broca", "name": "Model Runner", "version": "1.0.0",
            "enabled": true, "state": state, "health": "ok"}],
        "updates": {"report": {"schema": "ck.upgrade.check/v1", "index": {"state": "ok"},
            "plan_digest": plan.map(digest), "updates": rows.into_iter().collect::<Vec<_>>()}, "apply": apply},
        "update_from_here": word,
    })
}

fn possible() -> Value {
    json!({"possible": true})
}

fn acceptance(plan: &str, issued: i64) -> Value {
    json!({"possible": true, "approvals": [{"plan_digest": digest(plan), "by": ME,
        "issued_at_ms": issued.to_string(), "good_until_ms": issued + 120 * MINUTE}]})
}

fn apply(plan: &str, state: &str, worse: &[&str], at: i64) -> Value {
    json!({"run_id": "r", "state": state, "plan_digest": digest(plan), "by": ME,
        "issued_at_ms": ISSUED, "started_at_ms": at, "worse": worse})
}

fn put(core: &mut Core<RulesAllComputers>, id: &str, value: &Value) {
    assert_eq!(answer(core, id, &value.to_string())["is_readable"], true);
}

fn window(core: &mut Core<RulesAllComputers>, facts: &[Value], ticked: Value) -> Value {
    core.handle(json!({"window": {"languages": ["en"], "computers": facts, "ticked": ticked}}))
}

fn button(core: &mut Core<RulesAllComputers>, facts: &[Value]) -> Value {
    core.handle(pages_request("en", facts.to_vec(), json!({})))["updates"]["update_button"].take()
}

#[test]
fn window_and_page_buttons_follow_the_current_ticks() {
    let mut core = core();
    let mut facts = fact_list();
    put(
        &mut core,
        "a",
        &snapshot(Some(FIRST[0]), possible(), Value::Null, true, ISSUED),
    );
    put(
        &mut core,
        "b",
        &snapshot(Some(FIRST[1]), possible(), Value::Null, true, ISSUED),
    );
    let other = "An update is waiting for a maintenance window.";
    let blocked = json!({"possible": false, "code": "maintenance_window", "sentence": other});
    put(
        &mut core,
        "c",
        &snapshot(Some(FIRST[2]), blocked, Value::Null, true, ISSUED),
    );

    let all = window(&mut core, &facts, Value::Null);
    let initial = rows(&all["rows"]);
    let ticks: Vec<_> = initial
        .iter()
        .map(|one| (string(&one["id"]), one["is_ticked"].as_bool().unwrap()))
        .collect();
    assert_eq!(ticks, [("a", true), ("c", false), ("b", true)]);
    assert_eq!(initial[0]["plan_digest"], digest(FIRST[0]));
    assert!(initial[1]["plan_digest"].is_null());
    assert!(initial[1]["quote"] == other);
    assert_eq!(text(&initial[0]["says"]), "1 update");
    assert_eq!(text(&all["button"]), "Update 2 computers");
    let page = button(&mut core, &facts);
    assert!(page["computer"].is_null());
    assert_eq!(text(&page["says"]), "Update all computers…");

    // The person had ticked both, but what they confirm no longer counts on Birch.
    facts[0]["counts_there"] = json!("no");
    let one = window(&mut core, &facts, json!(["a", "b", "c"]));
    let after = rows(&one["rows"]);
    assert_eq!(after[1]["is_ticked"], false);
    assert_eq!(after[2]["is_ticked"], false);
    assert_eq!(
        text(&after[2]["says"]),
        "Birch doesn’t count what you confirm here yet."
    );
    assert_eq!(text(&one["button"]), "Update Alder");
    assert_ne!(one["what_happens"], all["what_happens"]);
    assert_eq!(button(&mut core, &facts)["computer"], "a");

    assert!(window(&mut core, &facts, json!([]))["button"].is_null());
    facts[2]["updates_from_here"] = json!("switched_off");
    assert!(button(&mut core, &facts).is_null());
}

#[test]
fn consent_is_the_same_as_the_recorded_service_statement() {
    let sample: Value = serde_json::from_str(include_str!(
        "../../../fixtures/all_computers/update-consent-v1/operations.json"
    ))
    .unwrap();
    let expected = string(&sample["accept"]["request"]["approval"]["statement"]);
    let bytes = URL_SAFE_NO_PAD.decode(expected).ok().unwrap();
    let statement: Value = serde_json::from_slice(&bytes).ok().unwrap();
    let computers: Vec<_> = rows(&statement["computers"]).iter().map(|one| json!({
        "id": one["computer"], "pairing_id": one["pairing_id"], "plan_digest": one["plan_digest"],
    })).collect();
    let issued: u64 = string(&statement["issued_at_ms"]).parse().unwrap();
    let reply = core().handle(
        json!({"consent": {"device_fingerprint": statement["device_fingerprint"],
        "issued_at_ms": issued, "computers": computers}}),
    );
    assert!(
        reply["statement"] == expected,
        "the service's statement must match byte for byte"
    );
}

#[test]
fn consent_leaves_row_order_and_validation_to_the_statement() {
    let row =
        |id| json!({"id": digest(id), "pairing_id": "test-pairing", "plan_digest": digest("01")});
    let request = |computers| json!({"consent": {"device_fingerprint": ME, "issued_at_ms": ISSUED, "computers": computers}});
    let mut core = core();
    let first = core.handle(request(vec![row("bb"), row("aa")]));
    let second = core.handle(request(vec![row("aa"), row("bb")]));
    assert!(first == second, "row order must not affect the statement");
    let duplicated = request(vec![row("aa"), row("aa")]);
    let refusal = core.raw(duplicated.to_string().as_bytes());
    assert!(refusal == json!({"refused": {"bad_request": {"part": "consent"}}}));
}

fn step(core: &mut Core<RulesAllComputers>, step: Value) -> String {
    let reply = core.handle(json!({"round_step": {"step": step, "is_tried": false}}));
    string(&reply["memory"]).to_owned()
}

fn confirm(plans: &[(&str, &str)], at: i64) -> Value {
    let computers: Vec<_> = plans
        .iter()
        .map(|(id, plan)| json!({"id": id, "plan_digest": digest(plan)}))
        .collect();
    json!({"confirm": {"me": ME, "issued_at_ms": at, "computers": computers}})
}

fn start_ended(id: &str, end: Value) -> Value {
    json!({"start_ended": {"id": id, "end": end}})
}

fn take(core: &mut Core<RulesAllComputers>, memory: &str) -> Value {
    core.handle(json!({"round_take": {"memory": memory}}))
}

fn stands_request(language: &str, facts: &[Value], now: i64) -> Value {
    json!({"round_stands": {"languages": [language], "known": facts, "now_ms": now}})
}

fn standing(
    core: &mut Core<RulesAllComputers>,
    language: &str,
    facts: &[Value],
    now: i64,
) -> Value {
    core.handle(stands_request(language, facts, now))["round"].take()
}

fn assert_states(stand: &Value, expected: &[(&str, &str)]) {
    let states: Vec<_> = rows(&stand["lines"])
        .iter()
        .map(|line| (string(&line["id"]), string(&line["state"])))
        .collect();
    assert_eq!(states, expected);
    if stand["next"].get("start").is_some() {
        assert_eq!(states.iter().filter(|(_, s)| *s == "starts").count(), 1);
        assert!(
            !states
                .iter()
                .any(|(_, s)| matches!(*s, "working" | "restarting"))
        );
    }
}

fn kept(plan: &str) -> Value {
    snapshot(
        Some(plan),
        acceptance(plan, ISSUED),
        Value::Null,
        true,
        ISSUED,
    )
}

fn finished(plan: &str, healthy: bool, at: i64) -> Value {
    snapshot(
        None,
        json!({"possible": false, "code": "nothing_to_update"}),
        apply(
            plan,
            "succeeded",
            if healthy { &[] } else { &["broca"] },
            at,
        ),
        healthy,
        at,
    )
}

#[test]
fn a_round_waits_for_each_computer_and_goes_on_after_a_restart() {
    let mut handle = core();
    let mut facts = fact_list();
    assert_eq!(
        handle.handle(stands_request("en", &facts, ISSUED)),
        json!({"round": null})
    );
    for (id, plan) in [("a", FIRST[0]), ("b", FIRST[1]), ("c", FIRST[2])] {
        put(&mut handle, id, &kept(plan));
    }
    assert!(!button(&mut handle, &facts).is_null());
    step(
        &mut handle,
        confirm(&[("b", FIRST[1]), ("c", FIRST[2]), ("a", FIRST[0])], ISSUED),
    );
    let mut meanwhile = pages_request("en", facts.clone(), json!({}));
    meanwhile["pages"]["round_goes_on"] = json!(true);
    assert!(handle.handle(meanwhile)["updates"]["update_button"].is_null());
    let began = standing(&mut handle, "en", &facts, ISSUED);
    assert_states(&began, &[("a", "starts"), ("c", "waits"), ("b", "waits")]);
    assert_eq!(
        began["next"],
        json!({"start": {"id": "a", "plan_digest": digest(FIRST[0])}})
    );
    assert_eq!(
        text(&began["above"]),
        "You can close Alfonso. Open it again for the next computer."
    );

    // The start is about to go out. What the phone stores now has to say so after the app was closed.
    let memory = step(&mut handle, json!({"starts": {"id": "a"}}));
    let sent = standing(&mut handle, "en", &facts, ISSUED);
    assert_states(&sent, &[("a", "starts"), ("c", "waits"), ("b", "waits")]);
    assert_eq!(sent["next"], "wait");

    let mut restarted = core();
    for (id, plan) in [("a", FIRST[0]), ("b", FIRST[1]), ("c", FIRST[2])] {
        put(&mut restarted, id, &kept(plan));
    }
    assert_eq!(take(&mut restarted, &memory), json!({"is_taken": true}));
    facts[2]["reach"] = json!({"off": {"since_ms": ISSUED}});
    let restarting = standing(&mut restarted, "en", &facts, ISSUED + MINUTE);
    assert_states(
        &restarting,
        &[("a", "restarting"), ("c", "waits"), ("b", "waits")],
    );
    assert_eq!(restarting["next"], "wait");
    let away = standing(&mut restarted, "en", &facts, ISSUED + 6 * MINUTE);
    assert_states(&away, &[("a", "away"), ("c", "waits"), ("b", "waits")]);
    assert_eq!(away["next"]["ask_to_go_on"]["then"], "c");
    assert_eq!(
        text(&away["lines"][0]["says"]),
        format!("Alder hasn’t come back since <at {ISSUED}>.")
    );

    facts[2]["reach"] = json!("connected");
    let well = finished(FIRST[0], true, ISSUED + 7 * MINUTE);
    put(&mut restarted, "a", &well);
    step(&mut restarted, json!({"read_anew": {"id": "a"}}));
    let back = standing(&mut restarted, "en", &facts, ISSUED + 7 * MINUTE);
    assert_states(&back, &[("a", "updated"), ("c", "starts"), ("b", "waits")]);
    assert_eq!(
        back["next"],
        json!({"start": {"id": "c", "plan_digest": digest(FIRST[2])}})
    );
    assert_eq!(back["lines"][0]["plan_digest"], digest(FIRST[0]));

    // An answer from before the app was opened lets nothing begin.
    facts[2]["is_current"] = json!(false);
    let old = standing(&mut restarted, "en", &facts, ISSUED + 7 * MINUTE);
    assert_eq!(old["next"], "wait");
    facts[2]["is_current"] = json!(true);

    step(&mut restarted, json!({"starts": {"id": "c"}}));
    step(&mut restarted, start_ended("c", json!({"accepted": {}})));
    put(
        &mut restarted,
        "c",
        &finished(FIRST[2], false, ISSUED + 8 * MINUTE),
    );
    step(&mut restarted, json!({"read_anew": {"id": "c"}}));
    let trouble = standing(&mut restarted, "tr", &facts, ISSUED + 8 * MINUTE);
    assert_states(
        &trouble,
        &[("a", "updated"), ("c", "trouble"), ("b", "waits")],
    );
    assert_eq!(
        text(&trouble["lines"][1]["says"]),
        "Güncellendi, ama Model Runner çalışmıyor."
    );
    let question = &trouble["next"]["ask_to_go_on"];
    assert_eq!(question["about"], "c");
    assert_eq!(question["then"], "b");
    assert_eq!(
        text(&question["says"]),
        "Cedar güncellendi, ama Model Runner çalışmıyor. Birch yine de güncellensin mi?"
    );
    assert_eq!(text(&question["button"]), "Birch bilgisayarını güncelle");

    step(&mut restarted, json!({"goes_on": {"id": "c"}}));
    let past = standing(&mut restarted, "en", &facts, ISSUED + 8 * MINUTE);
    assert_states(
        &past,
        &[("a", "updated"), ("c", "trouble"), ("b", "starts")],
    );
    assert_eq!(
        past["next"],
        json!({"start": {"id": "b", "plan_digest": digest(FIRST[1])}})
    );
    put(
        &mut restarted,
        "b",
        &finished(FIRST[1], true, ISSUED + 9 * MINUTE),
    );
    let over = standing(&mut restarted, "en", &facts, ISSUED + 9 * MINUTE);
    assert_states(
        &over,
        &[("a", "updated"), ("c", "trouble"), ("b", "updated")],
    );
    assert_eq!(over["next"], "over");
    assert_eq!(restarted.handle(json!({"round_end": {}})), json!({}));
    assert!(standing(&mut restarted, "en", &facts, ISSUED + 9 * MINUTE).is_null());
}

#[test]
fn expired_or_changed_plans_need_confirmation_again() {
    let mut handle = core();
    let facts = fact_list();
    step(
        &mut handle,
        confirm(&[("a", FIRST[0]), ("b", FIRST[1])], ISSUED),
    );
    put(&mut handle, "a", &finished(FIRST[0], true, ISSUED + MINUTE));

    let later = ISSUED + 121 * MINUTE;
    let now_offers = |plan| snapshot(Some(plan), possible(), Value::Null, true, later);
    put(&mut handle, "b", &now_offers(FIRST[1]));
    let expired = standing(&mut handle, "en", &facts, later);
    assert_states(&expired, &[("a", "updated"), ("b", "not_started")]);
    let again = &expired["next"]["ask_again"];
    assert_eq!(again["ids"], json!(["b"]));
    assert_eq!(
        text(&again["says"]),
        "More time has passed than one confirmation allows. Confirm once more for Birch."
    );

    put(&mut handle, "b", &now_offers("dd"));
    let changed = standing(&mut handle, "en", &facts, later);
    assert_eq!(changed["lines"][1]["plan_digest"], digest(FIRST[1]));
    let again = &changed["next"]["ask_again"];
    assert_eq!(again["ids"], json!(["b"]));
    assert_eq!(
        text(&again["says"]),
        "The updates have changed. Confirm once more for Birch."
    );

    // What was confirmed is only tried first, and the round stays as it is until the computers have it.
    let tried = handle
        .handle(json!({"round_step": {"step": confirm(&[("b", "dd")], later), "is_tried": true}}));
    assert!(standing(&mut handle, "en", &facts, later) == changed);
    put(
        &mut handle,
        "b",
        &snapshot(
            Some("dd"),
            acceptance("dd", later),
            Value::Null,
            true,
            later,
        ),
    );
    assert_eq!(
        take(&mut handle, string(&tried["memory"])),
        json!({"is_taken": true})
    );
    let confirmed_again = standing(&mut handle, "en", &facts, later);
    assert_states(&confirmed_again, &[("a", "updated"), ("b", "starts")]);
    assert_eq!(
        confirmed_again["next"],
        json!({"start": {"id": "b", "plan_digest": digest("dd")}})
    );
}

#[test]
fn a_refusal_stands_in_its_computers_line_also_after_a_restart() {
    let facts = fact_list();
    let mut handle = core();
    put(&mut handle, "a", &kept(FIRST[0]));
    let offered = |plan| snapshot(Some(plan), possible(), Value::Null, true, ISSUED);
    put(&mut handle, "c", &offered(FIRST[2]));
    step(
        &mut handle,
        confirm(&[("a", FIRST[0]), ("c", FIRST[2])], ISSUED),
    );
    step(
        &mut handle,
        json!({"accept_refused": {"id": "c", "code": "approval_expired"}}),
    );
    step(&mut handle, json!({"starts": {"id": "a"}}));
    step(
        &mut handle,
        start_ended("a", json!({"refused": {"code": "future_private_reason"}})),
    );
    let waits = standing(&mut handle, "en", &facts, ISSUED);
    assert_eq!(waits["next"], "wait", "it has to be read first");
    let memory = step(&mut handle, json!({"read_anew": {"id": "a"}}));

    let mut restarted = core();
    put(&mut restarted, "a", &kept(FIRST[0]));
    put(&mut restarted, "c", &offered(FIRST[2]));
    take(&mut restarted, &memory);
    let stand = standing(&mut restarted, "tr", &facts, ISSUED);
    assert_states(&stand, &[("a", "not_started"), ("c", "not_started")]);
    assert_eq!(
        text(&stand["lines"][1]["refusal"]),
        "Onayınızın süresi doldu. Bir kez daha onay verin."
    );
    let english = standing(&mut restarted, "en", &facts, ISSUED);
    assert_eq!(
        text(&english["lines"][0]["refusal"]),
        "It can’t be updated from here at the moment."
    );
    assert_eq!(english["next"]["ask_again"]["ids"], json!(["c"]));
}

#[test]
fn a_round_that_cannot_be_read_is_none() {
    let mut handle = core();
    let facts = fact_list();
    for text in ["", "{}", "[1]", "not json"] {
        assert_eq!(take(&mut handle, text), json!({"is_taken": false}));
        assert!(standing(&mut handle, "en", &facts, ISSUED).is_null());
        let reply = handle.raw(
            json!({"round_step": {"step": {"starts": {"id": "a"}}, "is_tried": false}})
                .to_string()
                .as_bytes(),
        );
        assert!(reply == json!({"refused": {"bad_request": {"part": "round_step"}}}));
    }
}

#[test]
fn malformed_update_requests_do_not_change_round_or_echo_values() {
    let mut handle = core();
    let facts = fact_list();
    put(&mut handle, "a", &kept(FIRST[0]));
    step(&mut handle, confirm(&[("a", FIRST[0])], ISSUED));
    let before = standing(&mut handle, "en", &facts, ISSUED);
    for invalid in [
        r#"{"round_end":{"name":"Do not show this computer name"}}"#,
        r#"{"round_step":{"step":{"confirm":{"me":"Do not show this fingerprint","issued_at_ms":1,"computers":[["a","changed"]]}},"is_tried":false}}"#,
        r#"{"round_step":{"step":{"start_ended":{"id":"a","end":"Do not show this end"}},"is_tried":false}}"#,
        r#"{"window":{"languages":["en"],"computers":[{"id":"a","name":"Do not show this computer name","main":false,"reach":"connected","is_current":"private value"}],"ticked":null}}"#,
        r#"{"consent":{"device_fingerprint":"Do not show this fingerprint","issued_at_ms":1,"computers":[{"id":"a","pairing_id":"Do not show this pairing id","plan_digest":false}]}}"#,
    ] {
        let reply = handle.raw(invalid.as_bytes());
        assert!(reply == json!({"refused": {"bad_request": {"part": "request"}}}));
        assert!(standing(&mut handle, "en", &facts, ISSUED) == before);
    }
}

#[test]
fn a_round_stops_after_the_computer_that_is_being_updated() {
    let mut handle = core();
    let facts = fact_list();
    let all = [("a", FIRST[0]), ("b", FIRST[1]), ("c", FIRST[2])];
    for (id, plan) in all {
        put(&mut handle, id, &kept(plan));
    }
    step(&mut handle, confirm(&all, ISSUED));
    // Nothing is under way yet.
    assert_eq!(
        standing(&mut handle, "en", &facts, ISSUED)["stop"],
        Value::Null
    );
    step(&mut handle, json!({"starts": {"id": "a"}}));
    let sent = standing(&mut handle, "en", &facts, ISSUED);
    assert_eq!(sent["stop"]["id"], "a");
    assert_eq!(text(&sent["stop"]["label"]), "Stop after Alder");

    let memory = step(&mut handle, json!({"stops_after": {"id": "a"}}));
    let mut restarted = core();
    for (id, plan) in all {
        put(&mut restarted, id, &kept(plan));
    }
    assert_eq!(take(&mut restarted, &memory), json!({"is_taken": true}));
    for (handle, has_restarted) in [(&mut handle, false), (&mut restarted, true)] {
        let stopped = standing(handle, "en", &facts, ISSUED);
        assert_eq!(stopped["stop"], Value::Null);
        assert_eq!(
            text(&stopped["above"]),
            "Alder is finished first. The others stay as they are."
        );
        assert_states(
            &stopped,
            &[("a", "starts"), ("c", "not_started"), ("b", "not_started")],
        );
        // The answer to the start is lost with the app.
        if !has_restarted {
            step(handle, start_ended("a", json!({"accepted": {}})));
        }
        put(handle, "a", &finished(FIRST[0], true, ISSUED + 7 * MINUTE));
        step(handle, json!({"read_anew": {"id": "a"}}));
        let over = standing(handle, "en", &facts, ISSUED + 7 * MINUTE);
        assert_eq!(over["next"], "over");
    }
}

#[test]
#[ignore = "Measures the full bridge request in a release build"]
fn time_round_stands_for_ten_computers() {
    let mut handle = core();
    let ids: Vec<_> = (0..10).map(|i| format!("computer-{i}")).collect();
    let mut facts = Vec::new();
    let mut plans = Vec::new();
    for id in &ids {
        facts.push(fact(id, id, false));
        plans.push((id.as_str(), FIRST[0]));
        put(&mut handle, id, &kept(FIRST[0]));
    }
    step(&mut handle, confirm(&plans, ISSUED));
    let request = stands_request("en", &facts, ISSUED).to_string();
    assert_eq!(
        rows(&handle.raw(request.as_bytes())["ok"]["round"]["lines"]).len(),
        10
    );
    let mut samples: Vec<_> = (0..200)
        .map(|_| {
            let mut reply = Reply {
                bytes: std::ptr::null_mut(),
                len: 0,
            };
            let start = Instant::now();
            unsafe {
                rules_all_computers_handle(handle.ptr, request.as_ptr(), request.len(), &mut reply)
            };
            black_box(reply.len);
            unsafe { crate::signed_kit_free_reply(&mut reply) };
            start.elapsed()
        })
        .collect();
    samples.sort_unstable();
    eprintln!(
        "round_stands, 10 computers, {} calls: median {:?}, p95 {:?}",
        samples.len(),
        samples[100],
        samples[189]
    );
}
