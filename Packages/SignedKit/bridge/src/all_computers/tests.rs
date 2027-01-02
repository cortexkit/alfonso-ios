use std::{fmt::Write as _, hint::black_box, time::Instant};

use super::*;
use crate::rules_handle::tests::{Core, fixture};

mod update_round;

const BIRCH: &str = include_str!("../../fixtures/all_computers/ck-computer-v1/invented-birch.json");
const OAK: &str =
    include_str!("../../fixtures/all_computers/ck-computer-v1/invented-oak-server.json");
const WILLOW: &str =
    include_str!("../../fixtures/all_computers/ck-computer-v1/invented-willow.json");
const ENGLISH: &str = include_str!("../../fixtures/all_computers/pages/english.txt");
const TURKISH: &str = include_str!("../../fixtures/all_computers/pages/turkish.txt");
const OFF_AT: i64 = 1_798_737_600_000;
const THREE: [(&str, &str, &str); 3] = [
    ("willow", "Willow", WILLOW),
    ("oak-server", "Oak server", OAK),
    ("birch", "Birch", BIRCH),
];

fn core() -> Core<RulesAllComputers> {
    let (core, first) = Core::new(
        b"{}",
        rules_all_computers_new,
        rules_all_computers_handle,
        rules_all_computers_handle,
        rules_all_computers_free,
    );
    assert_eq!(first, json!({}));
    core
}

fn answer(core: &mut Core<RulesAllComputers>, id: &str, body: &str) -> Value {
    core.handle(json!({"answer": {"id": id, "body": format!(r#"{{"computer": {body}}}"#)}}))
}

fn notes(core: &mut Core<RulesAllComputers>, body: Value) -> Value {
    core.handle(json!({"notes": {"body": json!({"notes": body}).to_string()}}))
}

fn computer(id: &str, name: &str, reach: Value) -> Value {
    json!({"id": id, "name": name, "main": false, "reach": reach})
}

fn three_computers() -> Vec<Value> {
    THREE
        .iter()
        .map(|(id, name, _)| {
            let reach = if *id == "willow" {
                json!({"off": {"since_ms": OFF_AT}})
            } else {
                json!("connected")
            };
            computer(id, name, reach)
        })
        .collect()
}

fn three() -> Core<RulesAllComputers> {
    let mut core = core();
    for (id, _, body) in THREE {
        assert_eq!(answer(&mut core, id, body)["is_readable"], true);
    }
    core
}

fn pages_request(lang: &str, computers: Vec<Value>, refused: Value) -> Value {
    json!({"pages": {"languages": [lang], "computers": computers, "notes_refused": refused,
        "round_goes_on": false}})
}

fn pages(core: &mut Core<RulesAllComputers>) -> Value {
    core.handle(pages_request("en", three_computers(), json!({})))
}

fn rows(value: &Value) -> &[Value] {
    value.as_array().unwrap()
}

fn string(value: &Value) -> &str {
    value.as_str().unwrap()
}

fn text(sentence: &Value) -> String {
    if sentence.is_null() {
        return "(nothing)".to_owned();
    }
    rows(&sentence["pieces"])
        .iter()
        .map(|piece| {
            if let Some(piece) = piece.get("words").or_else(|| piece.get("name")) {
                string(&piece["text"]).to_owned()
            } else if let Some(piece) = piece.get("time") {
                assert_eq!(piece["form"], "moment");
                format!("<at {}>", piece["at"])
            } else {
                piece["count"]["count"].as_u64().unwrap().to_string()
            }
        })
        .collect()
}

fn section<'a>(recording: &'a str, heading: &str) -> &'a str {
    recording
        .split_once(&format!("\n{heading}\n"))
        .unwrap()
        .1
        .split_once("\n\n")
        .unwrap()
        .0
}

fn phone_lines(reply: &Value) -> String {
    let mut out = String::new();
    for (id, name, _) in THREE {
        writeln!(
            out,
            "  {name}: {}",
            text(&reply["computers"][id]["brief"]["says"])
        )
        .unwrap();
    }
    for (id, name, _) in THREE {
        let one = &reply["computers"][id];
        let cortexkit = &one["cortexkit"];
        let parts = &one["parts"];
        writeln!(
            out,
            "  The parts of {name}: {} {} | {}",
            string(&cortexkit["title"]),
            string(&cortexkit["version"]),
            text(&cortexkit["below"]["says"])
        )
        .unwrap();
        writeln!(out, "    {}", text(&parts["line"])).unwrap();
        for group in rows(&parts["groups"]) {
            for row in rows(&group["rows"]) {
                writeln!(
                    out,
                    "    {}: {}",
                    string(&row["name"]),
                    text(&row["version"])
                )
                .unwrap();
                for line in rows(&row["lines"]) {
                    writeln!(out, "      {}", text(line)).unwrap();
                }
                // The crate's recording prints health prose only for troubled rows. The reply also carries it for healthy ones.
                if row["needs_attention"] == true {
                    for quote in rows(&row["quotes"]) {
                        writeln!(out, "      (the computer, in English) {}", string(quote))
                            .unwrap();
                    }
                }
            }
        }
    }
    out
}

fn updates_lines(reply: &Value) -> String {
    let mut out = format!("  The row: {}\n", text(&reply["row"]["below"]));
    let updates = &reply["updates"];
    for one in rows(&updates["computers"]) {
        writeln!(out, "  {}: {}", text(&one["name"]), text(&one["says"])).unwrap();
    }
    for part in rows(&updates["parts"]) {
        writeln!(
            out,
            "    {}: {}",
            string(&part["name"]),
            text(&part["versions"])
        )
        .unwrap();
        writeln!(out, "      {}", text(&part["others"])).unwrap();
    }
    out
}

fn compare_phone(lang: &str, recording: &str, newest: &str) {
    let reply = three().handle(pages_request(lang, three_computers(), json!({})));
    // The crate's transcript prints the newest version in the cell too. The phone's plain cell puts it only in the line below.
    let phone: Vec<_> = section(recording, "On a phone")
        .lines()
        .map(|line| line.split_once(newest).map_or(line, |(plain, _)| plain))
        .collect();
    assert_eq!(phone_lines(&reply).lines().collect::<Vec<_>>(), phone);
    assert_eq!(
        updates_lines(&reply).trim_end(),
        section(recording, "Updates on a phone")
    );
}

#[test]
fn phone_and_updates_match_the_english_recording() {
    compare_phone("en", ENGLISH, ", newest ");
}

#[test]
fn phone_and_updates_match_the_turkish_recording() {
    compare_phone("tr", TURKISH, ", en yenisi ");
}

#[test]
fn unreadable_answer_keeps_the_older_snapshot() {
    let mut core = three();
    let before = pages(&mut core);
    let rejected = answer(&mut core, "birch", r#"{"schema":"private payload"}"#);
    assert_eq!(
        rejected,
        json!({"is_readable": false, "why": "its form isn't ck.computer/v1"})
    );
    assert_eq!(pages(&mut core), before);
}

#[test]
fn forget_one_snapshot_then_all() {
    let mut core = three();
    assert_eq!(
        core.handle(json!({"forget": {"ids": ["oak-server"]}})),
        json!({})
    );
    let after_one = pages(&mut core);
    assert!(after_one["computers"]["oak-server"]["cortexkit"].is_null());
    assert_eq!(
        after_one["computers"]["birch"]["cortexkit"]["version"],
        "0.25.79"
    );
    assert_eq!(
        after_one["computers"]["willow"]["cortexkit"]["version"],
        "0.25.73"
    );
    assert_eq!(core.handle(json!({"forget": "all"})), json!({}));
    assert_eq!(pages(&mut core), pages(&mut self::core()));
}

#[test]
fn off_snapshot_does_not_make_a_connected_computer_old() {
    let mut core = three();
    let mut willow: Value = serde_json::from_str(WILLOW).unwrap();
    willow["cortexkit"]["version"] = json!("99.0.0");
    assert_eq!(
        answer(&mut core, "willow", &willow.to_string())["is_readable"],
        true
    );
    let reply = pages(&mut core);
    assert_eq!(
        reply["computers"]["willow"]["cortexkit"]["version"],
        "99.0.0"
    );
    assert_eq!(
        text(&reply["computers"]["willow"]["parts"]["line"]),
        "Off, as of <at 1798737600000>"
    );
    let oak = &reply["computers"]["oak-server"]["parts"]["groups"][0]["rows"][0];
    assert_eq!(oak["id"], "core");
    assert_eq!(oak["is_strong"], true);
    assert_eq!(text(&oak["version"]), "0.25.76");
    assert_eq!(text(&oak["lines"][0]), "Birch has 0.25.79");
}

#[test]
fn served_words_are_only_quotes_not_sentences() {
    let mut core = three();
    let mut birch: Value = serde_json::from_str(BIRCH).unwrap();
    birch["update_from_here"] =
        json!({"possible": false, "code": "future_reason", "sentence": "Use a desk nearby."});
    assert_eq!(
        answer(&mut core, "birch", &birch.to_string())["is_readable"],
        true
    );
    let reply = pages(&mut core);
    let birch = &reply["computers"]["birch"]["parts"]["groups"];
    let trouble = &birch[0]["rows"][0];
    assert_eq!(trouble["name"], "Backup and Restore");
    assert_eq!(
        trouble["quotes"],
        json!(["The backup disk can’t be reached."])
    );
    assert_eq!(
        rows(&trouble["lines"]).iter().map(text).collect::<Vec<_>>(),
        ["It isn’t running."]
    );
    let well = rows(&birch[1]["rows"])
        .iter()
        .find(|row| row["id"] == "aft")
        .unwrap();
    assert_eq!(well["needs_attention"], false);
    assert_eq!(well["quotes"], json!(["Running normally"]));
    let offer = &reply["updates"]["computers"][2];
    assert_eq!(offer["id"], "birch");
    assert_eq!(
        text(&offer["says"]),
        "It can’t be updated from here at the moment."
    );
    assert_eq!(offer["quote"], "Use a desk nearby.");
}

#[test]
fn headings_appear_only_when_there_are_multiple_groups() {
    let mut core = three();
    let reply = pages(&mut core);
    let birch = &reply["computers"]["birch"]["parts"]["groups"];
    assert_eq!(
        rows(birch)
            .iter()
            .map(|group| text(&group["heading"]))
            .collect::<Vec<_>>(),
        ["Needs attention", "Other parts"]
    );
    let oak_only = core.handle(pages_request(
        "en",
        vec![computer("oak-server", "Oak server", json!("connected"))],
        json!({}),
    ));
    let groups = rows(&oak_only["computers"]["oak-server"]["parts"]["groups"]);
    assert_eq!(groups.len(), 1);
    assert!(groups[0]["heading"].is_null());
}

fn update<'a>(page: &'a Value, part: &str) -> &'a Value {
    rows(&page["updates"]["parts"])
        .iter()
        .find(|row| row["id"] == part)
        .unwrap()
}

fn core_notes() -> Value {
    json!({"part": "subc", "to": "0.25.80", "changelog": {
        "earlier_missing": true,
        "entries": [
            {"version": "0.25.80", "published_at": "2026-12-29T14:00:00Z", "notes": "### New\n\n- One"},
            {"version": "0.25.79", "notes": "Old.", "truncated": true}
        ]
    }})
}

#[test]
fn notes_disappear_beside_a_newer_version_and_return_with_their_version() {
    let mut core = three();
    assert_eq!(
        notes(&mut core, core_notes()),
        json!({"is_readable": true, "part": "core"})
    );
    let before = pages(&mut core);
    let kept = &update(&before, "core")["notes"];
    assert_eq!(
        kept["versions"],
        json!([
            {"version": "0.25.80", "published_at_ms": 1_798_552_800_000_i64, "text": "### New\n\n- One", "is_cut": false},
            {"version": "0.25.79", "published_at_ms": null, "text": "Old.", "is_cut": true},
        ])
    );
    assert_eq!(text(&kept["older"]), "Older notes aren’t available.");
    let rejected = notes(
        &mut core,
        json!({"part": "subc", "private": "unreadable notes"}),
    );
    assert_eq!(
        rejected,
        json!({"is_readable": false, "why": "no version in it"})
    );
    assert_eq!(&update(&pages(&mut core), "core")["notes"], kept);

    let mut birch: Value = serde_json::from_str(BIRCH).unwrap();
    let newer = rows(&birch["updates"]["report"]["updates"])
        .iter()
        .position(|row| row["id"] == "core")
        .unwrap();
    birch["updates"]["report"]["updates"][newer]["to"] = json!("0.25.81");
    assert_eq!(
        answer(&mut core, "birch", &birch.to_string())["is_readable"],
        true
    );
    let changed = pages(&mut core);
    assert_eq!(
        text(&update(&changed, "core")["versions"]),
        "0.25.73 → 0.25.81"
    );
    assert!(update(&changed, "core")["notes"].is_null());

    assert_eq!(answer(&mut core, "birch", BIRCH)["is_readable"], true);
    assert_eq!(&update(&pages(&mut core), "core")["notes"], kept);
    assert_eq!(core.handle(json!({"forget_notes": {}})), json!({}));
    assert!(update(&pages(&mut core), "core")["notes"].is_null());
    assert_eq!(pages(&mut core), pages(&mut three()));
}

#[test]
fn refusal_selects_the_next_oldest_computer_for_notes() {
    let mut core = three();
    assert_eq!(update(&pages(&mut core), "core")["ask_notes"], "oak-server");
    let refused = core.handle(pages_request(
        "en",
        three_computers(),
        json!({"core": ["oak-server"]}),
    ));
    assert_eq!(update(&refused, "core")["ask_notes"], "birch");
    assert_eq!(update(&refused, "aft")["ask_notes"], "oak-server");
}

#[test]
fn part_leads_to_cortexkit_from_a_report_or_from_its_notes() {
    let changelogs: Value = serde_json::from_str(include_str!(
        "../../fixtures/all_computers/ck-changelogs/ck-changelogs.json"
    ))
    .unwrap();
    let part = "mcp-stdio-adapter";
    let bundle = rows(&changelogs["updates"])
        .iter()
        .find(|row| row["id"] == part)
        .unwrap();
    let mut body = json!({"schema": "ck.computer/v1", "updates": {"report": changelogs}});
    let mut core = core();
    assert_eq!(
        answer(&mut core, "birch", &body.to_string())["is_readable"],
        true
    );
    let reported = pages(&mut core);
    let part_row = update(&reported, part);
    assert_eq!(part_row["comes_with"]["part"], "core");
    assert_eq!(
        text(&part_row["comes_with"]["says"]),
        "Released with CortexKit."
    );
    assert!(part_row["ask_notes"].is_null());

    // Older reports could omit the link even when the answer giving the notes knew it.
    let report = body["updates"]["report"]["updates"].as_array_mut().unwrap();
    report
        .iter_mut()
        .find(|row| row["id"] == part)
        .unwrap()
        .as_object_mut()
        .unwrap()
        .remove("changelog_in");
    assert_eq!(
        answer(&mut core, "birch", &body.to_string())["is_readable"],
        true
    );
    assert_eq!(update(&pages(&mut core), part)["ask_notes"], "birch");
    assert_eq!(
        notes(&mut core, bundle.clone()),
        json!({"is_readable": true, "part": part})
    );
    let loaded = pages(&mut core);
    assert_eq!(update(&loaded, part)["comes_with"], part_row["comes_with"]);
    assert!(update(&loaded, part)["ask_notes"].is_null());
}

#[test]
fn unavailable_computers_do_not_show_a_version_or_parts() {
    let mut core = core();
    for id in ["elm", "fir"] {
        assert_eq!(
            answer(&mut core, id, BIRCH)["read_at_ms"],
            1_798_816_500_000_i64
        );
    }
    let reply = core.handle(pages_request(
        "en",
        vec![
            computer("elm", "Elm", json!("too_old")),
            computer("fir", "Fir", json!("refused")),
            computer("hazel", "Hazel", json!("connected")),
            computer("gum", "Gum", json!({"off": {"since_ms": null}})),
        ],
        json!({}),
    ));
    assert!(reply["row"].is_null());
    assert_eq!(reply["updates"]["parts"], json!([]));
    for (id, line, offer) in [
        (
            "elm",
            "Its CortexKit is too old to show its parts here.",
            "Its CortexKit is too old to show its parts here.",
        ),
        (
            "fir",
            "Doesn’t show its parts to this device.",
            "Doesn’t show its parts to this device.",
        ),
        (
            "hazel",
            "(nothing)",
            "It isn’t known whether it has updates.",
        ),
        ("gum", "Off", "Off"),
    ] {
        let one = &reply["computers"][id];
        assert!(one["cortexkit"].is_null());
        assert!(one["brief"].is_null());
        assert_eq!(one["parts"]["title"], "CortexKit");
        assert_eq!(one["parts"]["groups"], json!([]));
        assert_eq!(text(&one["parts"]["line"]), line);
        let update = rows(&reply["updates"]["computers"])
            .iter()
            .find(|row| row["id"] == id)
            .unwrap();
        assert_eq!(text(&update["says"]), offer);
    }
}

#[test]
fn malformed_requests_change_nothing_and_echo_no_input() {
    let mut core = three();
    assert_eq!(notes(&mut core, core_notes())["is_readable"], true);
    let before = pages(&mut core);
    for invalid in [
        r#"{"forget_notes":[]}"#,
        r#"{"answer":["birch", "Private answer"]}"#,
        r#"{"forget":[["birch"]]}"#,
        r#"{"forget":{"ids":["birch", "private-id", false]}}"#,
        r#"{"answer":{"id":"birch","body":4,"name":"Private computer"}}"#,
        r#"{"forget":"private instruction"}"#,
        r#"{"forget_notes":{"body":"Private release notes"}}"#,
        r#"{"pages":{"languages":["en"],"computers":[{"id":"birch","name":"Private computer","main":true,"reach":"private reach"}],"notes_refused":{}}}"#,
    ] {
        assert_eq!(
            core.raw(invalid.as_bytes()),
            json!({"refused": {"bad_request": {"part": "request"}}})
        );
        assert_eq!(pages(&mut core), before);
    }
}

#[test]
fn recorded_page_reply() {
    let mut core = three();
    assert_eq!(notes(&mut core, core_notes())["is_readable"], true);
    fixture("all_computers", pages(&mut core));
}

#[test]
#[ignore = "Measures the full bridge request in a release build"]
fn time_pages_for_ten_computers_with_twenty_parts() {
    let mut core = core();
    let mut computers = Vec::new();
    for i in 0..10 {
        let id = format!("computer-{i}");
        let version = format!("1.{i}.0");
        let parts: Vec<_> = (0..20).map(|p| json!({
            "module_id": format!("part-{p}"), "name": format!("Part {p}"), "version": version,
            "enabled": true, "live": true, "state": "running", "health": "ok",
        })).collect();
        let updates: Vec<_> = (0..20)
            .map(|p| json!({"id": format!("part-{p}"), "from": version, "to": "2.0.0"}))
            .collect();
        let body = json!({"schema": "ck.computer/v1", "cortexkit": {"version": version}, "parts": parts,
            "updates": {"report": {"updates": updates}}, "extra": "x".repeat(200 * 1024)});
        assert_eq!(
            answer(&mut core, &id, &body.to_string())["is_readable"],
            true
        );
        computers.push(computer(&id, &format!("Computer {i}"), json!("connected")));
    }
    let request = pages_request("en", computers, json!({})).to_string();
    assert_eq!(
        rows(&core.raw(request.as_bytes())["ok"]["updates"]["parts"]).len(),
        20
    );
    let mut samples: Vec<_> = (0..200)
        .map(|_| {
            let start = Instant::now();
            let mut reply = Reply {
                bytes: std::ptr::null_mut(),
                len: 0,
            };
            unsafe {
                rules_all_computers_handle(core.ptr, request.as_ptr(), request.len(), &mut reply)
            };
            black_box(reply.len);
            unsafe { crate::signed_kit_free_reply(&mut reply) };
            start.elapsed()
        })
        .collect();
    samples.sort_unstable();
    eprintln!(
        "pages, 10 computers × 20 parts, {} calls: median {:?}, p95 {:?}",
        samples.len(),
        samples[100],
        samples[189]
    );
}
