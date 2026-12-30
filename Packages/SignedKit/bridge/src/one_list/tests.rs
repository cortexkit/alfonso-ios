use serde_json::Value;
use std::path::Path;

use super::*;

type Call = unsafe extern "C" fn(*mut RulesOneList, *const u8, usize, *mut Reply);

struct Core(*mut RulesOneList);

impl Core {
    fn new(saved: Option<&str>) -> (Self, Value) {
        let request = json!({"saved": saved, "dock": {"order": ["f"], "chosen": "f"}}).to_string();
        let mut reply = empty_reply();
        let handle = unsafe { rules_one_list_new(request.as_ptr(), request.len(), &mut reply) };
        assert!(!handle.is_null());
        (Self(handle), unpack(reply))
    }

    fn call_raw(&mut self, call: Call, request: &str) -> Value {
        let mut reply = empty_reply();
        unsafe { call(self.0, request.as_ptr(), request.len(), &mut reply) };
        unpack(reply)
    }

    fn call(&mut self, call: Call, request: Value) -> Value {
        self.call_raw(call, &request.to_string())
    }

    fn hears(&mut self, paired: &[&str], said: &[Value]) -> Value {
        self.call(
            rules_one_list_hears,
            json!({"paired": paired, "said": said}),
        )
    }

    fn begins(&mut self, computer: &str) -> i64 {
        self.call(rules_one_list_begins, json!({"computer": computer}))["ok"]["reading"]
            .as_i64()
            .unwrap()
    }

    fn dock(&mut self, event: Value, shown: Option<&[&str]>, now: i64) -> Value {
        self.call(
            rules_one_list_dock,
            json!({"event": event, "shown": shown, "now": now}),
        )
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        unsafe { rules_one_list_free(self.0) }
    }
}

fn empty_reply() -> Reply {
    Reply {
        bytes: ptr::null_mut(),
        len: 0,
    }
}

fn unpack(mut reply: Reply) -> Value {
    let value = serde_json::from_slice(unsafe { input(reply.bytes, reply.len) });
    unsafe { crate::signed_kit_free_reply(&mut reply) };
    value.unwrap()
}

const BOTH: &[&str] = &["a", "b"];

fn initial() -> Vec<Value> {
    vec![
        json!({"computer":"a", "box":"box-a"}),
        json!({"computer":"b", "box":"box-b"}),
        json!({"computer":"a", "names":{"log_position":1,"fonsos":["f"]}}),
        json!({"computer":"b", "names":{"log_position":2,"fonsos":["f"]}}),
        json!({"computer":"a", "running":[{"fonso":"f","running":true,"board":"blocked","questions":1,"active":9}]}),
        places("a", "held_here", 1, None),
        questions("a", None, &[question(1)]),
        json!({"computer":"a", "approvals":[{"id":"card","round":4,"fonso":"f","stops":false,"readable":true,"counts":true}]}),
        json!({"computer":"a", "rooms":[{"id":"room","head_seq":3,"active":5}]}),
        json!({"computer":"b", "rooms":[{"id":"room","head_seq":2,"active":5}]}),
    ]
}

fn places(computer: &str, status: &str, epoch: i64, holder_box: Option<&str>) -> Value {
    json!({"computer":computer, "places":[{
        "fonso":"f", "status":status, "known":true, "stale":false, "epoch":epoch,
        "holder_box":holder_box, "holder_name":null,
    }]})
}

fn questions(computer: &str, reading: Option<i64>, rows: &[Value]) -> Value {
    json!({"computer":computer, "questions":{"reading":reading, "rows":rows}})
}

fn question(revision: i64) -> Value {
    json!({"id":"q", "revision":revision, "asker":"f", "head":null, "stops":true,
        "readable":true, "counts":true, "asked_at":10})
}

fn moving() -> [Value; 3] {
    [
        questions("a", None, &[]),
        places("a", "held_elsewhere", 2, Some("box-b")),
        places("b", "held_here", 2, None),
    ]
}

fn unchanged() -> Value {
    json!({"ok":{"changed":[], "fonsos":null, "questions":null, "approvals":null, "rooms":null, "bell":null, "saved":null}})
}

#[test]
fn a_batch_keeps_a_question_during_a_move_in_either_order() {
    let mut reversed = moving();
    reversed.reverse();
    for parts in [moving(), reversed] {
        let (mut core, _) = Core::new(None);
        let before = core.hears(BOTH, &initial());
        assert_eq!(before["ok"]["questions"][0]["listed"], true);
        let during = core.hears(BOTH, &parts);
        assert_eq!(during["ok"]["fonsos"][0]["at"], json!({"on":"b"}));
        assert_eq!(during["ok"]["questions"][0]["question"], "q");
        assert_eq!(during["ok"]["questions"][0]["computer"], "a");
        assert_eq!(during["ok"]["questions"][0]["listed"], false);
        assert_eq!(core.hears(BOTH, &parts), unchanged());
    }
}

#[test]
fn only_the_last_eight_readings_of_the_same_computer_count() {
    let (mut core, _) = Core::new(None);
    core.hears(BOTH, &initial());
    let too_early = core.begins("b");
    core.hears(BOTH, &moving());
    let wrong = core.begins("a");
    assert_eq!(
        core.hears(BOTH, &[questions("b", Some(too_early), &[])]),
        unchanged()
    );
    let readings: Vec<_> = (0..9).map(|_| core.begins("b")).collect();
    for reading in [wrong, 0, readings[0]] {
        assert_eq!(
            core.hears(BOTH, &[questions("b", Some(reading), &[])]),
            unchanged()
        );
    }
    let after = core.hears(BOTH, &[questions("b", Some(readings[1]), &[])]);
    assert_eq!(after["ok"]["questions"], json!([]));
}

#[test]
fn a_bad_request_changes_nothing_and_discloses_no_rows() {
    let (mut core, _) = Core::new(None);
    core.hears(BOTH, &initial());
    let cases = [
        json!({"paired":["b"], "said":[{"computer":"a", "silent":11}]}),
        json!({"paired":["a","a"], "said":[]}),
        json!({"paired":["b"], "said":[{"computer":"b", "silent":11}, {"computer":"b", "silent":null}]}),
        json!({"paired":["a"], "said":[{"computer":"a"}]}),
        json!({"paired":["a"], "said":[{"computer":"a", "box":null, "silent":null}]}),
        json!({"paired":["a"], "said":[{"computer":"a", "box":null, "extra":null}]}),
        json!({"paired":["a"], "said":[{"computer":"a", "rooms":[{"id":"room", "head_seq":5, "extra":false}]}]}),
        json!({"paired":["a"], "said":[], "extra":false}),
    ];
    for request in cases {
        let refused = core.call(rules_one_list_hears, request);
        assert!(
            refused["refused"]["bad_request"]["part"].is_string(),
            "{refused}"
        );
        assert!(refused.get("ok").is_none());
        assert_eq!(core.hears(BOTH, &[]), unchanged());
    }
    assert_eq!(core.begins("a"), 1);
    assert_eq!(
        core.call(rules_one_list_begins, json!({"computer":"a","extra":1})),
        json!({"refused":{"bad_request":{"part":"request"}}})
    );
    assert_eq!(core.begins("a"), 2);
    assert_eq!(
        core.dock(json!({"answered":{"all":false, "extra":true}}), None, 50)["refused"]["bad_request"]
            ["part"],
        "request"
    );
    assert_eq!(
        core.dock(json!("rows"), None, 50)["ok"]["wake_at"],
        Value::Null
    );
}

#[test]
fn sleep_keeps_rows_but_unpairing_drops_them() {
    let (mut core, _) = Core::new(None);
    core.hears(BOTH, &initial());
    let sleeping = core.hears(BOTH, &[json!({"computer":"a", "silent":12})]);
    assert_eq!(sleeping["ok"]["fonsos"][0]["silent_since"], 12);
    assert_eq!(sleeping["ok"]["questions"][0]["silent_since"], 12);
    assert_eq!(sleeping["ok"]["approvals"][0]["silent_since"], 12);
    assert_eq!(sleeping["ok"]["rooms"][0]["computer"], "b");
    assert_eq!(
        sleeping["ok"]["bell"]["silent"],
        json!([{"computer":"a","since":12}])
    );
    assert_eq!(core.hears(BOTH, &[]), unchanged());

    let wake = core.hears(BOTH, &[json!({"computer":"a", "silent":null})]);
    assert_eq!(wake["ok"]["bell"]["silent"], json!([]));
    assert_eq!(wake["ok"]["questions"][0]["computer"], "a");
    assert!(
        wake["ok"]["rooms"].is_null(),
        "the answering room server stays"
    );
    let unpaired = core.hears(&["b"], &[]);
    assert_eq!(unpaired["ok"]["questions"], json!([]));
    assert_eq!(unpaired["ok"]["approvals"], json!([]));
    assert_eq!(core.hears(BOTH, &[])["ok"]["questions"], Value::Null);
}

#[test]
fn all_dock_events_and_the_wake_time_are_read() {
    let (mut core, _) = Core::new(None);
    assert_eq!(
        core.dock(json!("rows"), None, 0),
        json!({"ok":{"order":null,"chosen":"f","remember":"f","wake_at":null}})
    );
    core.hears(BOTH, &initial());
    assert_eq!(
        core.dock(json!({"answered":{"all":false}}), None, 1)["ok"]["wake_at"],
        2001
    );
    assert_eq!(
        core.dock(json!("rows"), None, 2001)["ok"]["wake_at"],
        Value::Null
    );
    core.dock(json!({"front":{"away":300001}}), None, 2002);
    assert_eq!(
        core.dock(json!({"answered":{"all":false}}), None, 2003)["ok"]["wake_at"],
        4003
    );
    assert_eq!(
        core.dock(json!({"touched":{"on":true}}), None, 2004)["ok"]["wake_at"],
        Value::Null
    );
    let filter = core.dock(json!("filter"), Some(&[]), 2005);
    assert_eq!(
        filter["ok"],
        json!({"order":[],"chosen":null,"remember":"f","wake_at":null})
    );
    assert_eq!(
        core.dock(json!({"chosen":{"fonso":"f"}}), None, 2006)["ok"]["order"],
        json!(["f"])
    );
}

#[test]
fn future_places_are_unclear_and_null_box_is_read() {
    let (mut core, _) = Core::new(None);
    core.hears(BOTH, &initial());
    let unknown = core.hears(BOTH, &[places("a", "later_word", 3, None)]);
    assert_eq!(unknown["ok"]["fonsos"][0]["at"], "unknown");
    let elsewhere = core.hears(
        BOTH,
        &[
            places("a", "held_elsewhere", 4, Some("box-b")),
            json!({"computer":"b", "box":null}),
        ],
    );
    assert_eq!(
        elsewhere["ok"]["fonsos"][0]["at"],
        json!({"elsewhere":{"name":null,"not_paired":false}})
    );
    assert_eq!(elsewhere["ok"]["fonsos"][0]["place_from"], "a");
}

#[test]
fn a_panicked_handle_is_ended() {
    let (mut core, _) = Core::new(None);
    let says = unsafe { &mut *core.0 }.turn(|_| panic!("interrupted list"));
    assert_eq!(unpack(says), json!({"refused":{"panicked":{}}}));
    assert_eq!(core.hears(BOTH, &[]), json!({"refused":{"ended":{}}}));
}

#[test]
fn shared_one_list_replies_match_fixture() {
    let (mut core, start) = Core::new(None);
    assert_eq!(start["ok"]["saved_was_read"], false);
    let before = core.hears(BOTH, &initial());
    assert_eq!(
        before["ok"]["changed"],
        json!(["fonsos", "questions", "approvals", "rooms", "bell"])
    );
    assert_eq!(before["ok"]["fonsos"][0]["name_from"], "b");
    assert_eq!(before["ok"]["fonsos"][0]["runs_on"], "a");
    assert_eq!(before["ok"]["fonsos"][0]["place_from"], "a");
    let no_change = core.hears(BOTH, &[]);
    assert_eq!(no_change, unchanged());
    let during = core.hears(BOTH, &moving());
    assert_eq!(during["ok"]["questions"][0]["listed"], false);
    let saved = during["ok"]["saved"].as_str().unwrap();
    let (mut resumed, restart) = Core::new(Some(saved));
    assert_eq!(restart["ok"]["saved_was_read"], true);
    let after_restart = resumed.hears(BOTH, &[
        json!({"computer":"b","names":{"log_position":2,"fonsos":["f"]}}),
        json!({"computer":"b","places":[{"fonso":"f","status":"unclaimed","known":false,"stale":true,"epoch":0}]}),
    ]);
    assert_eq!(after_restart["ok"]["fonsos"][0]["at"], json!({"on":"b"}));
    assert_eq!(after_restart["ok"]["fonsos"][0]["epoch"], 2);
    assert_eq!(after_restart["ok"]["questions"], json!([]));
    assert_eq!(after_restart["ok"]["saved"], Value::Null);
    for invalid in [
        "unreadable",
        &saved.replace("\"version\":1", "\"version\":2"),
    ] {
        assert_eq!(Core::new(Some(invalid)).1["ok"]["saved_was_read"], false);
    }
    let reading = core.begins("b");
    let after = core.hears(BOTH, &[questions("b", Some(reading), &[question(2)])]);
    assert_eq!(after["ok"]["questions"][0]["computer"], "b");
    assert_eq!(after["ok"]["questions"][0]["listed"], true);
    let dock = core.dock(json!({"answered":{"all":false}}), None, 500);
    assert_eq!(dock["ok"]["wake_at"], 2500);

    let fixture = json!({
        "before": before["ok"], "no_change": no_change["ok"], "during": during["ok"],
        "after_restart": after_restart["ok"], "after": after["ok"], "dock": dock["ok"],
    });
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/one-list/replies.json");
    let text = serde_json::to_string_pretty(&fixture).unwrap() + "\n";
    if std::env::var_os("WRITE_ONE_LIST_FIXTURES").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, &text).unwrap();
    }
    assert_eq!(std::fs::read_to_string(path).unwrap(), text);
}

#[test]
#[ignore = "manual release measurement"]
fn measure_hears() {
    use std::{hint::black_box, time::Instant};

    let (mut core, _) = Core::new(None);
    let paired = ["a", "b", "c"];
    let fonsos: Vec<_> = (0..40).map(|id| format!("f{id}")).collect();
    let mut all = Vec::new();
    for (index, computer) in paired.iter().enumerate() {
        let rooms: Vec<_> = (index..100)
            .step_by(paired.len())
            .map(|id| json!({"id":format!("r{id}"), "head_seq":100+id, "active":1000-id}))
            .collect();
        let questions: Vec<_> = (index..30)
            .step_by(paired.len())
            .map(|id| {
                json!({"id":format!("q{id}"), "revision":1, "asker":fonsos[id], "stops":true,
                   "readable":true, "counts":true, "asked_at":10+id})
            })
            .collect();
        let running: Vec<_> = (index..40)
            .step_by(paired.len())
            .map(
                |id| json!({"fonso":fonsos[id], "running":true, "board":"working", "active":10+id}),
            )
            .collect();
        let places: Vec<_> = (index..40).step_by(paired.len()).map(|id| {
            json!({"fonso":fonsos[id], "status":"held_here", "known":true, "stale":false, "epoch":1})
        }).collect();
        all.extend([
            json!({"computer":computer, "names":{"log_position":1, "fonsos":fonsos}}),
            json!({"computer":computer, "running":running}),
            json!({"computer":computer, "places":places}),
            json!({"computer":computer, "questions":{"rows":questions}}),
            json!({"computer":computer, "rooms":rooms}),
        ]);
    }
    let before = core.hears(&paired, &all);
    assert_eq!(before["ok"]["fonsos"].as_array().unwrap().len(), 40);
    assert_eq!(before["ok"]["rooms"].as_array().unwrap().len(), 100);
    assert_eq!(before["ok"]["questions"].as_array().unwrap().len(), 30);

    let empty = json!({"paired":paired, "said":[]}).to_string();
    let mut rooms = all[4]["rooms"].clone();
    let changed = [101, 102].map(|head| {
        rooms[0]["head_seq"] = json!(head);
        json!({"paired":paired, "said":[{"computer":"a", "rooms":rooms}]}).to_string()
    });
    assert_eq!(core.call_raw(rules_one_list_hears, &empty), unchanged());
    assert_eq!(
        core.call_raw(rules_one_list_hears, &changed[1])["ok"]["changed"],
        json!(["rooms"])
    );

    // Include the complete C call and reply allocation/free. Caller-side JSON encoding and decoding are not timed.
    for (label, inputs) in [
        ("nothing new", std::slice::from_ref(&empty)),
        ("one changed room", &changed[..]),
    ] {
        const CALLS: usize = 5_000;
        let start = Instant::now();
        for request in inputs.iter().cycle().take(CALLS) {
            let mut reply = empty_reply();
            unsafe { rules_one_list_hears(core.0, request.as_ptr(), request.len(), &mut reply) };
            black_box(reply.len);
            unsafe { crate::signed_kit_free_reply(&mut reply) };
        }
        println!(
            "{label}: {:.1} µs/call ({CALLS} calls)",
            start.elapsed().as_secs_f64() * 1e6 / CALLS as f64
        );
    }
}
