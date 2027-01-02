use super::*;
use base64::{Engine as _, engine::general_purpose::STANDARD};
use chat_files_fakes::{Chat, ChatViews, Takes, digest};

const REAL: i64 = 1_800_000_000_000;
const PHOTO: &[u8] = b"A small photo from the test camera";
const SECOND: &[u8] = b"Another small photo from the test camera";

struct Core(*mut RulesSending);

impl Core {
    fn new(messages: Value, files: Value) -> (Self, Value) {
        let request = json!({"now": now(0), "messages": messages, "files": files, "follow": true})
            .to_string();
        let mut reply = Reply {
            bytes: ptr::null_mut(),
            len: 0,
        };
        let raw = unsafe { rules_sending_new(request.as_ptr(), request.len(), &mut reply) };
        assert!(!raw.is_null());
        (Self(raw), unpack(reply))
    }

    fn empty() -> (Self, Value) {
        Self::new(json!([]), json!([]))
    }

    fn handle(&mut self, event: Value) -> Value {
        self.handle_at(event, 0)
    }

    fn handle_at(&mut self, event: Value, steady: i64) -> Value {
        let request = json!({"now": now(steady), "event": event}).to_string();
        let mut reply = Reply {
            bytes: ptr::null_mut(),
            len: 0,
        };
        unsafe { rules_sending_handle(self.0, request.as_ptr(), request.len(), &mut reply) };
        unpack(reply)
    }

    fn ask(&mut self, question: Value) -> Value {
        let request = question.to_string();
        let mut reply = Reply {
            bytes: ptr::null_mut(),
            len: 0,
        };
        unsafe { rules_sending_ask(self.0, request.as_ptr(), request.len(), &mut reply) };
        unpack(reply)
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        unsafe { rules_sending_free(self.0) }
    }
}

fn unpack(mut reply: Reply) -> Value {
    let value = serde_json::from_slice(unsafe { input(reply.bytes, reply.len) }).unwrap();
    unsafe { crate::signed_kit_free_reply(&mut reply) };
    value
}

fn now(steady: i64) -> Value {
    json!({"steady": steady, "real": REAL + steady})
}

fn address() -> Value {
    json!({"computer": "desk", "harness": "opencode2", "session": "chat"})
}

fn file(id: &str, data: &[u8]) -> Value {
    json!({"id": id, "stored_as": format!("{id}.jpg"), "name": format!("{id}.jpg"),
           "mime": "image/jpeg", "size": data.len(), "sha256": digest(data), "long_side": 240})
}

fn letter(id: &str, files: &[Value]) -> Value {
    json!({"id": id, "to": {"chat": {"chat": address(), "mode": null}},
           "text": "A test message", "files": files, "written": REAL})
}

fn here() -> Value {
    json!({"computer": {"id": "desk", "standing": {"here": {
        "session": 1, "wakes_sleeping": true, "max_bytes": 131_072, "photos": null,
    }}}})
}

fn actions(reply: &Value) -> &[Value] {
    reply["ok"]["actions"]
        .as_array()
        .unwrap_or_else(|| panic!("expected a turn, got {reply}"))
}

fn action<'a>(reply: &'a Value, tag: &str) -> &'a Value {
    actions(reply)
        .iter()
        .find_map(|action| action.get(tag))
        .unwrap_or_else(|| panic!("no {tag}: {reply}"))
}

fn stored(write: &Value) -> Value {
    json!({"stored": {"of": write["of"], "number": write["number"]}})
}

fn computers() -> ChatViews {
    ChatViews::new(vec![Chat {
        address: serde_json::from_value(address()).unwrap(),
        is_moving: false,
        takes: Takes {
            files: true,
            files_alone: true,
            is_known: true,
            photo: None,
        },
        folder: 0,
        may_write: true,
    }])
}

fn end(outcome: out::Outcome) -> Value {
    match outcome {
        out::Outcome::Answered(body) => json!({"answered": {"body": STANDARD.encode(body)}}),
        out::Outcome::Refused { code, detail } => {
            json!({"refused": {"code": code, "detail": detail.map(|d| STANDARD.encode(d))}})
        }
        other => panic!("unexpected fake outcome: {other:?}"),
    }
}

fn response(action: &Value, fake: &mut ChatViews) -> Option<Value> {
    if let Some(write) = action.get("write") {
        return Some(stored(write));
    }
    let (kind, call) = if let Some(call) = action.get("call") {
        ("file", call)
    } else {
        ("message", action.get("send")?)
    };
    let params = serde_json::from_str(call["params"].as_str().unwrap()).unwrap();
    let bytes = match call["piece"]["stored_as"].as_str() {
        Some("photo.jpg") => PHOTO,
        Some("second.jpg") => SECOND,
        Some(other) => panic!("unexpected stored file {other}"),
        None => b"",
    };
    let outcome = fake.answer(
        call["computer"].as_str().unwrap(),
        call["operation"].as_str().unwrap(),
        &params,
        bytes,
        REAL,
    );
    Some(json!({"ended": {"of": kind, "number": call["number"], "end": end(outcome)}}))
}

fn drive(core: &mut Core, turn: &Value, fake: &mut ChatViews) -> Vec<(Value, Value)> {
    let mut more: VecDeque<_> = actions(turn).iter().cloned().collect();
    let mut turns = Vec::new();
    while let Some(action) = more.pop_front() {
        if let Some(response) = response(&action, fake) {
            let reply = core.handle(response.clone());
            more.extend(actions(&reply).iter().cloned());
            turns.push((response, reply));
        }
        assert!(turns.len() < 60, "the calls and writes should end");
    }
    turns
}

fn message(core: &mut Core) -> Value {
    core.ask(json!({"messages": {"line": null, "around": words_around()}}))["ok"][0].clone()
}

fn words_around() -> Value {
    json!({"languages": ["en"], "device": "iphone", "is_offline": false,
           "fonsos": {"mila": "Fixture Fonso"}, "computers": {"desk": "Fixture Computer"}})
}

fn sentence_shape(sentence: &Value) -> Value {
    if sentence.is_null() {
        return Value::Null;
    }
    let pieces = sentence["pieces"].as_array().unwrap();
    let names = pieces
        .iter()
        .filter_map(|piece| piece.get("name"))
        .collect::<Vec<_>>();
    let filled = pieces.iter().any(|piece| {
        piece["words"]["text"]
            .as_str()
            .is_some_and(|text| !text.trim().is_empty())
    });
    json!({"language": sentence["language"], "filled": filled, "names": names})
}

fn words_shape(says: &Value) -> Value {
    let buttons: Vec<_> = says["buttons"]
        .as_array()
        .unwrap()
        .iter()
        .map(|one| json!({"command": one["command"], "label": sentence_shape(&one["label"])}))
        .collect();
    json!({"title": sentence_shape(&says["title"]), "text": sentence_shape(&says["text"]), "help": says["help"], "buttons": buttons})
}

fn words_story() -> Value {
    let (mut core, _) = Core::empty();
    core.handle(here());
    core.handle(json!({"fonso": {"id": "mila", "place": {"at": {"chat": address()}}}}));
    let mut brought = letter("m1", &[]);
    let to = json!({"fonso": {"fonso": "mila", "mode": null}});
    brought["to"] = to.clone();
    brought["was"] = json!({"stopped": {
        "why": {"no_program": {"harness": "claude-code", "is_broken": false}},
        "since": REAL, "again": {"same_id": {}},
    }});
    let tap = core.handle(json!({"take_in": {"brought": brought}}));
    core.handle(stored(action(&tap, "write")));
    let stopped = words_shape(&message(&mut core)["says"]);
    assert_eq!(
        stopped["help"],
        json!({"install_program": {"program": "claude-code"}})
    );
    assert_eq!(stopped["text"]["filled"], true);
    assert!(
        stopped["text"]["names"]
            .as_array()
            .unwrap()
            .iter()
            .any(|name| name["text"] == "Fixture Computer")
    );
    let buttons: Vec<_> = stopped["buttons"]
        .as_array()
        .unwrap()
        .iter()
        .map(|button| button["command"].as_str().unwrap())
        .collect();
    assert_eq!(buttons, ["send_again", "edit", "delete"]);

    let answer = core.ask(
        json!({"entry": {"state": "waiting", "content": {"awaits": {"reason": "agent_asleep"}},
        "to": to, "around": words_around()}}),
    );
    let waiting = words_shape(&answer["ok"]["entry"]);
    assert_eq!(waiting["title"]["filled"], true);
    assert_eq!(
        waiting["title"]["names"],
        json!([{"text": "Fixture Fonso", "id": "mila", "of": "fonso"}])
    );
    assert_eq!(waiting["help"], json!({"step": {"step": "open_fonsos"}}));
    assert_eq!(waiting["buttons"], json!([]));
    let plain = core.ask(
        json!({"entry": {"state": "waiting", "content": {}, "to": to, "around": words_around()}}),
    );
    assert_eq!(plain["ok"]["entry"], Value::Null);
    let settled = core.ask(
        json!({"entry": {"state": "settled", "content": {}, "to": to, "around": words_around()}}),
    );
    assert_eq!(settled["ok"]["entry"], Value::Null);
    let unsure = core.ask(
        json!({"entry": {"state": "unknown", "content": {}, "to": to, "around": words_around()}}),
    );
    let unsure = words_shape(&unsure["ok"]["entry"]);
    assert_eq!(unsure["title"]["filled"], true);
    assert_eq!(
        (&unsure["text"], &unsure["buttons"]),
        (&Value::Null, &json!([]))
    );
    json!({"stopped": stopped, "waiting": waiting})
}

fn photo_story() -> Value {
    let alive = crate::tests::ALIVE.get();
    let (mut core, first) = Core::empty();
    let online = core.handle(here());
    let tap = core.handle(json!({"send": {"letter": letter("m1", &[file("photo", PHOTO)])}}));
    assert_eq!(actions(&tap).len(), 1);
    let stored_turn = core.handle(stored(action(&tap, "write")));
    let mut fake = computers();
    let replies = drive(&mut core, &stored_turn, &mut fake);
    assert_eq!(fake.arrived.len(), 1);
    assert_eq!(fake.arrived[0].parts, vec![PHOTO.to_vec()]);
    let taken = message(&mut core);
    assert_eq!(taken["state"], json!({"taken": {"awaits": null}}));
    assert_eq!(
        taken["says"],
        json!({"title": null, "text": null, "help": null, "details": null, "buttons": []})
    );
    drop(core);
    assert_eq!(crate::tests::ALIVE.get(), alive);
    json!({"first": first["ok"], "online": online["ok"], "tap": tap["ok"], "stored": stored_turn["ok"],
           "steps": replies.into_iter().map(|(event, reply)| json!({"event": event, "turn": reply["ok"]})).collect::<Vec<_>>(),
           "taken": taken, "words": words_story()})
}

#[test]
fn shared_sending_replies_match_fixture() {
    let actual = photo_story();
    let path =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/sending/replies.json");
    if std::env::var_os("WRITE_SENDING_FIXTURES").is_some() {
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
fn two_files_and_the_message_respect_storage_order() {
    let (mut core, _) = Core::empty();
    core.handle(here());
    let tap = core.handle(
        json!({"send": {"letter": letter("m1", &[file("photo", PHOTO), file("second", SECOND)])}}),
    );
    let write = action(&tap, "write");
    assert_eq!(actions(&tap).len(), 1);
    assert_eq!(
        write["changes"][0]["begin"]["files"],
        json!(["photo", "second"])
    );
    let begin = core.handle(stored(write));
    let call = action(&begin, "call");
    assert_eq!(call["operation"], "upload.begin");
    let mut fake = computers();
    let reply = core.handle(response(&json!({"call": call}), &mut fake).unwrap());
    assert_eq!(
        actions(&reply)
            .iter()
            .filter(|a| a.get("call").is_some() || a.get("send").is_some())
            .count(),
        0
    );
    assert_eq!(
        action(&reply, "write")["changes"][0]["upload"]["file"],
        "photo"
    );
    let all = drive(&mut core, &reply, &mut fake);
    let emitted: Vec<_> = all.iter().flat_map(|(_, turn)| actions(turn)).collect();
    let send_index = emitted
        .iter()
        .position(|a| a.get("send").is_some())
        .unwrap();
    for (index, item) in emitted.iter().enumerate() {
        if item["write"]["of"] == "files" {
            assert!(index < send_index);
        }
    }
    assert_eq!(fake.arrived[0].parts, vec![PHOTO.to_vec(), SECOND.to_vec()]);
}

#[test]
fn resumes_a_partly_uploaded_photo_from_both_stores() {
    let photo = file("photo", PHOTO);
    let (mut core, _) = Core::empty();
    core.handle(here());
    let tap = core.handle(json!({"send": {"letter": letter("m1", std::slice::from_ref(&photo))}}));
    let write = action(&tap, "write");
    let message_record = write["changes"][0]["begin"]["record"].clone();
    let begin = core.handle(stored(write));
    let mut fake = computers();
    let upload =
        core.handle(response(&json!({"call": action(&begin, "call")}), &mut fake).unwrap());
    let write = action(&upload, "write");
    let file_record = write["changes"][0]["upload"]["record"].clone();
    let chunk = core.handle(stored(write));
    // The computer took the piece but the app died before hearing the answer.
    let _ = response(&json!({"call": action(&chunk, "call")}), &mut fake).unwrap();
    drop(core);
    let (mut core, first) = Core::new(
        json!([{"id": "m1", "record": message_record}]),
        json!([{"owner": "m1", "file": photo, "record": file_record}]),
    );
    assert!(
        actions(&first)
            .iter()
            .all(|a| a.get("send").is_none() && a.get("call").is_none())
    );
    let online = core.handle(here());
    assert_eq!(action(&online, "call")["operation"], "upload.status");
    drive(&mut core, &online, &mut fake);
    assert_eq!(fake.arrived.len(), 1);
    assert_eq!(fake.arrived[0].parts, vec![PHOTO.to_vec()]);
    assert_eq!(
        message(&mut core)["state"],
        json!({"taken": {"awaits": null}})
    );
}

#[test]
fn brings_a_taken_in_photo_again_after_upload_not_yours() {
    let (mut core, _) = Core::empty();
    core.handle(here());
    let mut brought = letter("m1", &[file("photo", PHOTO)]);
    brought["first_id"] = Value::Null;
    brought["was"] = json!({"may_have_left": {
        "door": {"chat": address()}, "first_at": REAL,
        "given": [{"attachment": {"id": "share-upload", "name": "photo.jpg", "mime": "image/jpeg"}}],
    }});
    let tap = core.handle(json!({"take_in": {"brought": brought}}));
    let write = action(&tap, "write");
    assert_eq!(write["changes"][0]["take_in"]["files"], json!(["photo"]));
    let replay = core.handle(stored(write));
    assert_eq!(action(&replay, "reply")["command"], "take_in");
    let send = action(&replay, "send");
    assert!(send["params"].as_str().unwrap().contains("share-upload"));
    let refusal = core.handle(json!({"ended": {"of": "message", "number": send["number"],
        "end": {"refused": {"code": "upload_not_yours", "detail": null}}}}));
    let mut fake = computers();
    let later = drive(&mut core, &refusal, &mut fake);
    assert!(
        actions(&refusal)
            .iter()
            .chain(later.iter().flat_map(|(_, turn)| actions(turn)))
            .all(|action| action.get("make_smaller").is_none())
    );
    assert_eq!(fake.arrived.len(), 1);
    assert_eq!(fake.arrived[0].id, "m1");
    assert_eq!(fake.arrived[0].parts, vec![PHOTO.to_vec()]);
}

#[test]
fn a_room_post_stays_until_the_room_lists_its_event() {
    let (mut core, _) = Core::empty();
    core.handle(here());
    let room = json!({"computer": "desk", "room": "rm_release"});
    let mut post = letter("m1", &[]);
    post["to"] = json!({"room": {"room": room, "urgent": true, "answers": 10}});
    let tap = core.handle(json!({"send": {"letter": post}}));
    let leaves = core.handle(stored(action(&tap, "write")));
    let send = action(&leaves, "send");
    assert_eq!(send["operation"], "rooms.post");
    assert_eq!(send["door"]["room"], room);
    let answer = r#"{"result":{"eventId":"ev:1","roomId":"rm_release","state":"committed"}}"#;
    core.handle(json!({"ended": {"of": "message", "number": send["number"], "end": {"answered": {"body": STANDARD.encode(answer)}}}}));
    assert_eq!(
        message(&mut core)["state"],
        json!({"taken": {"awaits": null}})
    );
    core.handle(
        json!({"room_shows": {"room": {"computer": "elsewhere", "room": "rm_release"}, "events": [],
            "posts": ["m1"], "oldest": REAL, "answer": "{}"}}),
    );
    assert_eq!(
        core.ask(json!({"messages": {"line": {"room": {"room": room}}, "around": words_around()}}))
            ["ok"],
        json!([])
    );
}

#[test]
fn a_catalog_update_does_not_restart_the_connections_retry() {
    let (mut core, _) = Core::empty();
    core.handle(here());
    let tap = core.handle(json!({"send": {"letter": letter("m1", &[])}}));
    let sending = core.handle(stored(action(&tap, "write")));
    let send = action(&sending, "send");
    let failed = core.handle(json!({"ended": {"of": "message", "number": send["number"],
        "end": {"did_not_run": {"why": "no_connection"}}}}));
    let waiting = core.handle(stored(action(&failed, "write")));
    assert!(
        actions(&waiting)
            .iter()
            .all(|action| action.get("send").is_none())
    );
    let mut catalog = here();
    catalog["computer"]["standing"]["here"]["photos"] = json!({"as_text": {}});
    let updated = core.handle(catalog.clone());
    assert!(actions(&updated).is_empty());
    catalog["computer"]["standing"]["here"]["session"] = json!(2);
    let new_session = core.handle(catalog);
    let retry = core.handle(stored(action(&new_session, "write")));
    assert_eq!(
        action(&retry, "send")["operation"],
        "session.enqueue_user_message"
    );
}

fn chat_list(chat: &Value, entries: Value) -> Value {
    json!({"chat_list": {"chat": chat, "end": {"log": "log", "as_of": 1}, "gives_back": true, "entries": entries}})
}

#[test]
fn open_chats_keep_separate_news_and_call_numbers() {
    let (mut core, _) = Core::empty();
    core.handle(here());
    let chat_a = address();
    let mut chat_b = address();
    chat_b["session"] = json!("other-chat");
    for chat in [&chat_a, &chat_b] {
        core.handle(json!({"chat_opened": {"chat": chat}}));
        core.handle(json!({"watch_opened": {"chat": chat}}));
        core.handle(chat_list(chat, json!({})));
    }
    let tap = core.handle(json!({"send": {"letter": letter("m1", &[])}}));
    let sending = core.handle(stored(action(&tap, "write")));
    let sent = action(&sending, "send");
    assert_eq!(
        core.ask(json!({"wanted_ids": {"chat": chat_a}}))["ok"],
        json!(["m1"])
    );
    assert_eq!(
        core.ask(json!({"wanted_ids": {"chat": chat_b}}))["ok"],
        json!([])
    );
    let answer = json!({"ended": {"of": "message", "number": sent["number"], "end": {"answered": {"body": "eyJvayI6dHJ1ZX0="}}}});
    let taken = core.handle(answer);
    let call_a = action(&taken, "chat_call");
    assert_eq!(call_a["chat"], chat_a);
    assert_eq!(call_a["operation"], "session.chat_read");
    let last = actions(&taken).last().unwrap();
    assert_eq!(last["chat_call"], *call_a);

    let deletion = core.handle(json!({"deletes_other": {"chat": chat_b, "id": "elsewhere"}}));
    assert!(actions(&deletion).is_empty());
    assert_eq!(
        core.ask(json!({"wanted_ids": {"chat": chat_b}}))["ok"],
        json!(["elsewhere"])
    );
    let others = core.handle(chat_list(
        &chat_b,
        json!({"elsewhere": {"state": "waiting", "content": {}}}),
    ));
    let call_b = action(&others, "chat_call");
    assert_eq!(call_b["chat"], chat_b);
    assert_eq!(call_b["operation"], "session.chat_take_back");
    assert_ne!(call_a["number"], call_b["number"]);
    assert_eq!(others["ok"]["chats"], json!([chat_b]));
    let wrong = core.handle(json!({"ended": {"of": "chat", "chat": chat_a, "number": call_b["number"], "end": {"unknown": {}}}}));
    assert_eq!(wrong["ok"]["chats"], json!([]));
    let right = core.handle(json!({"ended": {"of": "chat", "chat": chat_b, "number": call_b["number"], "end": {"unknown": {}}}}));
    assert_eq!(right["ok"]["wake_at"], 5_000);

    let shown = core.handle(chat_list(
        &chat_a,
        json!({"m1": {"state": "settled", "content": {}}}),
    ));
    assert_eq!(shown["ok"]["changed"], json!(["m1"]));
    assert_eq!(
        core.ask(json!({"messages": {"line": null, "around": words_around()}}))["ok"],
        json!([])
    );
    // Settled ids are deliberately whole, even for the other chat, where they were never drawn.
    assert_eq!(
        core.ask(json!({"wanted_ids": {"chat": chat_b}}))["ok"],
        json!(["elsewhere", "m1"])
    );
    core.handle(json!({"chat_closed": {"chat": chat_b}}));
    assert_eq!(
        core.ask(json!({"wanted_ids": {"chat": chat_b}}))["ok"],
        json!(["m1"])
    );
}

#[test]
fn less_common_actions_keep_their_named_fields_and_logs_omit_text() {
    let mut ids = Ids::default();
    let id = MessageId::new("m1");
    let found = say::outbox(out::Action::PlaceIsOld(FonsoId::new("mila")), &mut ids);
    assert_eq!(found, json!({"place_is_old": {"fonso": "mila"}}));
    let (mut core, first) = Core::new(json!([{"id": "bad", "record": "//8="}]), json!([]));
    assert_eq!(action(&first, "unreadable"), &json!({"id": "bad"}));
    let smaller = say::files(
        file::Action::MakeSmaller {
            file: read::read::<read::FileSays>(self::file("photo", PHOTO).to_string().as_bytes())
                .unwrap()
                .into(),
            max_bytes: Some(12),
            max_side: None,
        },
        &mut ids,
    );
    assert_eq!(
        smaller,
        json!({"make_smaller": {"file": self::file("photo", PHOTO), "max_bytes": 12, "max_side": null}})
    );

    core.handle(here());
    let tap = core.handle(json!({"send": {"letter": letter("m1", &[])}}));
    let sending = core.handle(stored(action(&tap, "write")));
    let send = action(&sending, "send");
    let response = core.handle(
        json!({"ended": {"of": "message", "number": send["number"], "end": {"refused": {
            "code": "not_a_known_code", "detail": STANDARD.encode(r#"{"words":"Also private"}"#),
        }}}}),
    );
    let log = action(&response, "log");
    assert_eq!(
        log,
        &json!({"kind": "unknown_code", "id": "m1", "service": send["service"],
                           "operation": send["operation"], "code": "not_a_known_code"})
    );
    let mistake = say::outbox(
        out::Action::OurMistake {
            id,
            service: "occipital",
            operation: "session.enqueue_user_message",
            code: "upload_not_finished".into(),
        },
        &mut ids,
    );
    assert_eq!(mistake["log"]["kind"], "our_mistake");
    assert!(!log.to_string().contains("private"));
}

// These wire recordings come from the shared outbox's tests. The original had files but no text.
const RETRY_WIRE: &str =
    include_str!("../../fixtures/sending/retry-unsent/05-file-only.request.json");
const RETRY_ACCEPTED: &str = include_str!("../../fixtures/sending/retry-unsent/05-file-only.json");
const RETRY_READBACK: &str =
    include_str!("../../fixtures/sending/retry-unsent/07-lost-receipt.json");
const RETRY_MISSING: &str = include_str!("../../fixtures/sending/retry-unsent/02-missing.json");

fn retry_chat() -> Value {
    json!({"computer": "desk", "harness": "broca", "session": "s"})
}

fn retry_listed() -> Value {
    let chat = retry_chat();
    json!({"retry_listed": {"to": {"chat": {"chat": chat}}, "chat": chat, "id": "first", "new_id": "retry"}})
}

fn retry_offer() -> Value {
    json!({"retry_offer": {"chat": retry_chat(), "model": {
        "provider": "sample", "model": "green", "variant": "high", "service_tier": "fast"
    }}})
}

fn refused_entry() -> Value {
    json!({"state": "refused", "content": {
        "state": "unsent", "reason": "error", "runnerCode": "account_limit_exhausted"
    }})
}

fn open_with_list(core: &mut Core, chat: &Value, entries: Value) -> Value {
    core.handle(json!({"chat_opened": {"chat": chat}}));
    core.handle(chat_list(chat, entries))
}

fn listed_core() -> Core {
    let (mut core, _) = Core::empty();
    assert!(actions(&core.handle(here())).is_empty());
    open_with_list(&mut core, &retry_chat(), json!({"first": refused_entry()}));
    core
}

fn retry_reply(answer: Value) -> Value {
    json!({"reply": {"id": "first", "command": "send_again", "answer": answer}})
}

fn store_retry(core: &mut Core, tap: &Value) -> (Value, Value) {
    let prepared = core.handle(stored(action(tap, "write")));
    let write = action(&prepared, "write");
    let record = json!({"id": "first", "record": write["changes"][0]["keep"]["record"]});
    let sent = core.handle(stored(write));
    (action(&sent, "send").clone(), record)
}

fn queue_listed_retry(core: &mut Core) -> (Value, Value) {
    assert!(actions(&core.handle(retry_offer())).is_empty());
    let tap = core.handle(retry_listed());
    store_retry(core, &tap)
}

fn may_dispatch(core: &mut Core, request: &Value, steady: i64) -> bool {
    core.ask(json!({"may_dispatch": {"number": request["number"], "now": now(steady)}}))["ok"]
        .as_bool()
        .expect("the dispatch question must answer with a boolean")
}

fn message_ended(core: &mut Core, request: &Value, end: Value) -> Value {
    core.handle(json!({"ended": {"of": "message", "number": request["number"], "end": end}}))
}

fn json_body(bytes: &str) -> Value {
    json!({"answered": {"body": STANDARD.encode(bytes)}})
}

fn chat_view(core: &mut Core, chat: &Value) -> Value {
    core.ask(json!({"chat": {"chat": chat, "is_sure": true}}))["ok"].clone()
}

fn retry_pair(shown_under: Option<&str>) -> Value {
    json!([{"previous": "first", "new": "retry", "shown_under": shown_under}])
}

fn assert_retry_read(turn: &Value) {
    let call = action(turn, "chat_call");
    assert_eq!(call["chat"], retry_chat());
    assert_eq!(call["operation"], "session.chat_read");
    assert_eq!(
        serde_json::from_str::<Value>(call["params"].as_str().unwrap()).unwrap(),
        json!({"harness": "broca", "session": "s", "ids": ["first", "retry"]})
    );
}

#[test]
fn listed_retry_passes_only_ids_and_reads_both_after_the_receipt() {
    let mut core = listed_core();
    let (request, record) = queue_listed_retry(&mut core);
    let wire: Value = serde_json::from_str(RETRY_WIRE).unwrap();
    assert_eq!(request["operation"], wire["method"]);
    assert_eq!(
        serde_json::from_str::<Value>(request["params"].as_str().unwrap()).unwrap(),
        wire["params"]
    );
    let bytes = STANDARD.decode(record["record"].as_str().unwrap()).unwrap();
    // The rules store one version byte in front of the JSON record.
    let record: Value = serde_json::from_slice(&bytes[1..]).unwrap();
    assert_eq!(record["message"]["text"], "");
    assert!(record["message"]["files"].is_null());
    assert!(may_dispatch(&mut core, &request, 0));
    assert_eq!(
        message(&mut core),
        Value::Null,
        "no local copy of the message"
    );

    let end = message_ended(&mut core, &request, json_body(RETRY_ACCEPTED));
    assert!(!may_dispatch(&mut core, &request, 0));
    assert_eq!(
        chat_view(&mut core, &retry_chat())["retrying"],
        retry_pair(None)
    );
    let settled = core.handle(stored(action(&end, "write")));
    assert_eq!(
        actions(&settled)[0],
        retry_reply(json!({"done": {"id": "retry"}}))
    );
    assert_retry_read(&settled);
    assert_eq!(settled["ok"]["chats"], json!([retry_chat()]));
    assert_eq!(chat_view(&mut core, &retry_chat())["retrying"], json!([]));
}

#[test]
fn retry_dispatch_requires_a_current_offer_session_and_time() {
    let mut core = listed_core();
    let not_now = retry_reply(json!({"not_now": {}}));
    assert_eq!(
        actions(&core.handle(retry_listed())),
        std::slice::from_ref(&not_now)
    );
    let mut new_session = here();
    new_session["computer"]["standing"]["here"]["session"] = json!(2);
    for (event, at) in [
        (
            Some(json!({"retry_offer": {"chat": retry_chat(), "model": null}})),
            0,
        ),
        (Some(new_session), 0),
        (None, 300_000),
    ] {
        let mut core = listed_core();
        let (request, _) = queue_listed_retry(&mut core);
        assert!(may_dispatch(&mut core, &request, 0));
        if let Some(event) = event {
            assert!(actions(&core.handle(event)).is_empty());
        }
        assert!(
            !may_dispatch(&mut core, &request, at),
            "permission cannot outlive the offer, connection or request deadline"
        );
        let end = message_ended(
            &mut core,
            &request,
            json!({"did_not_run": {"why": "not_offered"}}),
        );
        let stored = core.handle(stored(action(&end, "write")));
        assert_eq!(actions(&stored), std::slice::from_ref(&not_now));
        assert_eq!(chat_view(&mut core, &retry_chat())["retrying"], json!([]));
        assert!(!may_dispatch(&mut core, &request, 0));
    }
}

#[test]
fn listed_retry_uses_the_fresh_refusal_from_its_own_chat() {
    let chat = retry_chat();
    let mut other = chat.clone();
    other["session"] = json!("other");
    let mut core = listed_core();
    core.handle(retry_offer());
    open_with_list(&mut core, &other, json!({"first": refused_entry()}));
    for entries in [
        json!({}),
        json!({"first": {"state": "waiting", "content": {}}}),
        json!({"first": {"state": "refused", "content": {
            "state": "unsent", "reason": "start_refused", "runnerCode": "pre_user_unavailable"
        }}}),
    ] {
        core.handle(chat_list(&chat, entries));
        let press = core.handle(retry_listed());
        assert_eq!(actions(&press), [retry_reply(json!({"not_now": {}}))]);
        assert_eq!(press["ok"]["chats"], json!([]));
    }
    core.handle(chat_list(&chat, json!({"first": refused_entry()})));
    core.handle(json!({"watch_opened": {"chat": chat}}));
    assert_eq!(
        actions(&core.handle(retry_listed())),
        [retry_reply(json!({"not_now": {}}))]
    );
    core.handle(chat_list(&chat, json!({"first": refused_entry()})));
    let mut malformed = retry_listed();
    malformed["retry_listed"]["refusal"] = refused_entry()["content"].clone();
    malformed["retry_listed"]["refusal"]["path"] = json!("not from the chat");
    let refused = core.handle(malformed);
    assert_eq!(
        refused,
        json!({"refused": {"bad_request": {"part": "request"}}})
    );
    assert_eq!(chat_view(&mut core, &chat)["retrying"], json!([]));
    let press = core.handle(retry_listed());
    assert_eq!(actions(&press).len(), 1);
    assert_eq!(
        action(&press, "write")["number"],
        1,
        "none of the rejected presses wrote anything"
    );
}

#[test]
fn a_rejected_listed_retry_does_not_advance_another_request() {
    let mut core = listed_core();
    let (request, _) = queue_listed_retry(&mut core);
    let end = message_ended(&mut core, &request, json_body(RETRY_ACCEPTED));
    let settled = core.handle(stored(action(&end, "write")));
    let call = action(&settled, "chat_call");
    let waiting = core.handle(json!({"ended": {"of": "chat", "chat": call["chat"],
        "number": call["number"], "end": {"unknown": {}}}}));
    let due = waiting["ok"]["wake_at"].as_i64().unwrap();

    let mut absent = retry_listed();
    absent["retry_listed"]["id"] = json!("absent");
    let rejected = core.handle_at(absent, due);
    assert_eq!(
        actions(&rejected),
        [json!({"reply": {"id": "absent", "command": "send_again", "answer": {"not_now": {}}}})]
    );
    assert_eq!(rejected["ok"]["wake_at"], due);
    assert_retry_read(&core.handle_at(json!({"tick": {}}), due));
}

/// Versions before the shared rules kept their messages in a file, and `take_in` brings them over. Here it's one that its chat had
/// refused, which the chat's list still shows.
#[test]
fn a_refused_message_from_an_earlier_version_goes_again_as_a_whole() {
    let chat = retry_chat();
    let (mut core, _) = Core::empty();
    let mut brought = letter("first", &[]);
    brought["to"] = json!({"fonso": {"fonso": "mila", "mode": null}});
    brought["was"] = json!({"stopped": {
        "why": "unknown", "code": "runner_unavailable", "since": REAL, "again": {"new_id": {"not_before": null}},
        "left": {"chat": chat},
    }});
    let tap = core.handle(json!({"take_in": {"brought": brought}}));
    core.handle(stored(action(&tap, "write")));
    assert_eq!(core.ask(json!({"fonsos": {}}))["ok"], json!(["mila"]));
    core.handle(json!({"fonso": {"id": "mila", "place": {"at": {"chat": chat}}}}));
    core.handle(here());
    let entry =
        json!({"state": "refused", "content": {"state": "unsent", "reason": "runner_unavailable"}});
    let list = open_with_list(&mut core, &chat, json!({"first": entry}));
    core.handle(stored(action(&list, "write")));
    core.handle(retry_offer());
    let press = core.handle(json!({"send_again": {"id": "first", "new_id": "retry"}}));
    let (request, _) = store_retry(&mut core, &press);
    assert_eq!(request["operation"], "session.retry_unsent");
}

#[test]
fn listed_retry_pair_belongs_to_one_chat_and_guards_both_ids() {
    let chat = retry_chat();
    let mut other = chat.clone();
    other["session"] = json!("other");
    let mut core = listed_core();
    open_with_list(
        &mut core,
        &other,
        json!({"first": refused_entry(), "retry": {"state": "waiting", "content": {}}}),
    );
    core.handle(retry_offer());
    let tap = core.handle(retry_listed());
    assert_eq!(tap["ok"]["chats"], json!([chat]));
    assert_eq!(chat_view(&mut core, &chat)["retrying"], retry_pair(None));
    assert_eq!(chat_view(&mut core, &other)["retrying"], json!([]));
    let (request, _) = store_retry(&mut core, &tap);
    assert!(
        actions(&core.handle(json!({"deletes_other": {"chat": chat, "id": "first"}}))).is_empty()
    );
    let replacement = core.handle(chat_list(
        &chat,
        json!({"retry": {"state": "waiting", "content": {}}}),
    ));
    assert!(actions(&replacement).is_empty());
    let view = chat_view(&mut core, &chat);
    assert_eq!(view["hidden"], json!(["first"]));
    assert_eq!(view["retrying"], retry_pair(None));
    assert_eq!(chat_view(&mut core, &other)["hidden"], json!([]));
    assert!(
        actions(&core.handle(json!({"deletes_other": {"chat": chat, "id": "retry"}}))).is_empty()
    );
    for (id, answer) in [("first", "not_now"), ("retry", "id_in_use")] {
        let mut words = letter(id, &[]);
        words["to"] = json!({"chat": {"chat": chat}});
        let take_over = core.handle(json!({"take_over": {"letter": words, "chat": chat}}));
        assert_eq!(
            actions(&take_over),
            [json!({"reply": {"id": id, "command": "edit", "answer": {answer: {}}}})]
        );
    }
    assert!(
        may_dispatch(&mut core, &request, 0),
        "the list isn't a receipt or a veto after the request may have left"
    );
}

#[test]
fn local_retry_uses_the_listed_replacement_for_its_row_before_the_receipt() {
    let chat = retry_chat();
    let (mut core, _) = Core::empty();
    core.handle(here());
    open_with_list(
        &mut core,
        &chat,
        json!({"first": {"state": "waiting", "content": {}}}),
    );
    let mut words = letter("first", &[]);
    words["to"] = json!({"chat": {"chat": chat}});
    let tap = core.handle(json!({"send": {"letter": words}}));
    let sending = core.handle(stored(action(&tap, "write")));
    let request = action(&sending, "send");
    assert!(may_dispatch(&mut core, request, 0));
    let accepted = message_ended(&mut core, request, json_body(r#"{"ok":true}"#));
    assert!(!may_dispatch(&mut core, request, 0));
    if let Some(write) = actions(&accepted)
        .iter()
        .find_map(|action| action.get("write"))
    {
        core.handle(stored(write));
    }
    let refused = core.handle(chat_list(&chat, json!({"first": refused_entry()})));
    core.handle(stored(action(&refused, "write")));
    core.handle(retry_offer());
    let tap = core.handle(json!({"send_again": {"id": "first", "new_id": "retry"}}));
    let (request, _) = store_retry(&mut core, &tap);
    assert_eq!(chat_view(&mut core, &chat)["retrying"], retry_pair(None));

    let replacement = core.handle(chat_list(
        &chat,
        json!({"first": refused_entry(), "retry": {"state": "waiting", "content": {}}}),
    ));
    assert!(actions(&replacement).is_empty());
    assert_eq!(replacement["ok"]["chats"], json!([chat]));
    let view = chat_view(&mut core, &chat);
    assert_eq!(view["retrying"], retry_pair(Some("retry")));
    assert_eq!(view["hidden"], json!(["first"]));
    assert_eq!(view["without_entry"], json!([]));
    assert_eq!(
        message(&mut core)["id"],
        "first",
        "the old message is still kept until the receipt"
    );
    assert!(may_dispatch(&mut core, &request, 0));
}

#[test]
fn lost_listed_retry_receipt_replays_after_restart_before_later_messages() {
    let mut core = listed_core();
    let (request, retry_record) = queue_listed_retry(&mut core);
    let chat = retry_chat();
    let mut words = letter("later", &[]);
    words["to"] = json!({"chat": {"chat": chat}});
    let tap = core.handle(json!({"send": {"letter": words}}));
    let write = action(&tap, "write");
    let later_record = json!({"id": "later", "record": write["changes"][0]["begin"]["record"]});
    let later = core.handle(stored(write));
    assert!(
        actions(&later)
            .iter()
            .all(|action| action.get("send").is_none())
    );
    assert!(actions(&message_ended(&mut core, &request, json!({"unknown": {}}))).is_empty());
    drop(core);

    let (mut core, opened) = Core::new(json!([retry_record, later_record]), json!([]));
    assert!(actions(&opened).is_empty());
    assert!(actions(&core.handle(here())).is_empty());
    let open = core.handle(json!({"chat_opened": {"chat": chat}}));
    assert_eq!(open["ok"]["chats"], json!([chat]));
    assert_eq!(chat_view(&mut core, &chat)["retrying"], retry_pair(None));
    assert!(actions(&core.handle(chat_list(&chat, json!({"first": refused_entry()})))).is_empty());
    let readback = core.handle(retry_offer());
    assert_eq!(actions(&readback).len(), 1);
    let replayed = action(&readback, "send");
    for key in ["computer", "door", "service", "operation", "params"] {
        assert_eq!(replayed[key], request[key]);
    }
    assert!(may_dispatch(&mut core, replayed, 0));
    let end = message_ended(&mut core, replayed, json_body(RETRY_READBACK));
    assert_eq!(actions(&end).len(), 1);
    let settled = core.handle(stored(action(&end, "write")));
    assert_retry_read(&settled);
}

#[test]
fn incomplete_retry_forgets_only_the_reservation() {
    let mut core = listed_core();
    let (request, _) = queue_listed_retry(&mut core);
    let body: Value = serde_json::from_str(RETRY_MISSING).unwrap();
    let end = message_ended(
        &mut core,
        &request,
        json!({"refused": {"code": body["code"]}}),
    );
    let forget = action(&end, "write");
    assert_eq!(forget["changes"], json!([{"forget": {"id": "first"}}]));
    let settled = core.handle(stored(forget));
    assert_eq!(
        actions(&settled),
        [retry_reply(json!({"retry_incomplete": {}}))]
    );
    assert_eq!(chat_view(&mut core, &retry_chat())["retrying"], json!([]));
    assert!(
        chat_view(&mut core, &retry_chat())["hidden"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    assert_eq!(message(&mut core), Value::Null);
    let press = core.handle(retry_listed());
    assert_eq!(actions(&press).len(), 1);
    assert_eq!(
        action(&press, "write")["changes"][0]["take_in"]["id"],
        "first",
        "the original entry still stands and both ids are free"
    );
}

#[test]
fn read_of_a_closed_chat_waits_for_exactly_that_chat_and_is_dropped_on_unpairing() {
    let chat = retry_chat();
    let mut other = chat.clone();
    other["session"] = json!("other");
    let unpair = json!({"computer": {"id": "desk", "standing": {"not_paired": {}}}});
    for (unpair_before_write, unpair_after_write) in [(false, false), (true, false), (false, true)]
    {
        let mut core = listed_core();
        let (request, _) = queue_listed_retry(&mut core);
        assert!(actions(&core.handle(json!({"chat_closed": {"chat": chat}}))).is_empty());
        core.handle(json!({"fonso": {"id": "mila", "place": {"at": {"chat": other}}}}));
        open_with_list(&mut core, &other, json!({}));
        let end = message_ended(&mut core, &request, json_body(RETRY_ACCEPTED));
        if unpair_before_write {
            core.handle(unpair.clone());
        }
        let settled = core.handle(stored(action(&end, "write")));
        assert_eq!(
            actions(&settled),
            [retry_reply(json!({"done": {"id": "retry"}}))]
        );
        assert!(
            actions(&core.handle(chat_list(&other, json!({"first": refused_entry()})))).is_empty()
        );
        if unpair_after_write {
            core.handle(unpair.clone());
        }
        if unpair_before_write || unpair_after_write {
            core.handle(here());
        }
        let reopened = open_with_list(&mut core, &chat, json!({}));
        if unpair_before_write || unpair_after_write {
            assert!(actions(&reopened).is_empty());
        } else {
            assert_retry_read(&reopened);
        }
    }
}

#[test]
fn reads_each_sending_event_and_call_end() {
    let mut brought = letter("m1", &[]);
    brought["was"] = json!({"stopped": {
        "why": {"request_too_long": {"bytes": 20, "max_bytes": 10}}, "since": REAL, "again": {"same_id": {}},
    }});
    let events = [
        json!({"send": {"letter": letter("m1", &[])}}),
        json!({"send_together": {"letters": [letter("m1", &[]), letter("m2", &[])]}}),
        json!({"take_in": {"brought": brought}}),
        json!({"take_over": {"letter": letter("m1", &[]), "chat": address()}}),
        json!({"try_now": {"id": "m1"}}),
        json!({"edit": {"id": "m1"}}),
        json!({"delete": {"id": "m1"}}),
        json!({"agree": {"id": "m1"}}),
        json!({"send_again": {"id": "m1", "new_id": "m2"}}),
        json!({"stored": {"of": "messages", "number": 0}}),
        json!({"not_stored": {"of": "files", "number": 0}}),
        json!({"leaves": {"number": 0}}),
        json!({"not_readable": {"number": 0}}),
        json!({"smaller": {"file": "photo", "made": file("photo", PHOTO)}}),
        json!({"computer": {"id": "desk", "standing": {"away": {}}}}),
        json!({"computer": {"id": "desk", "standing": {"not_paired": {}}}}),
        here(),
        json!({"computer": {"id": "desk", "standing": {"here": {"session": 2, "wakes_sleeping": false, "photos": {"as_text": {}}}}}}),
        json!({"computer": {"id": "desk", "standing": {"here": {"session": 2, "wakes_sleeping": false, "photos": {"pieces": {"max_bytes": 2048}}}}}}),
        json!({"takes": {"chat": address(), "limits": {"photos": 2, "files": 1}}}),
        json!({"fonso": {"id": "f", "place": {"at": {"chat": address()}}}}),
        json!({"answers_with": {"fonso": "f", "model": "model"}}),
        json!({"opened": {}}),
        json!({"tick": {}}),
        json!({"room_shows": {"room": {"computer": "desk", "room": "rm"}, "events": [], "posts": [], "oldest": null, "answer": null}}),
    ];
    for event in events {
        assert!(
            read::read::<read::Event>(event.to_string().as_bytes()).is_ok(),
            "could not read {event}"
        );
    }
    let mut ends = vec![
        json!({"answered": {"body": "e30="}}),
        json!({"refused": {"code": "closed", "detail": "e30="}}),
        json!({"unknown": {}}),
        json!({"left_out": {}}),
    ];
    ends.extend(
        [
            "no_connection",
            "not_ready",
            "restoring",
            "too_large",
            "not_offered",
        ]
        .map(|why| json!({"did_not_run": {"why": why}})),
    );
    for end in ends {
        let parsed = read::read::<read::End>(end.to_string().as_bytes()).unwrap();
        assert!(
            out::Outcome::try_from(parsed).is_ok(),
            "could not read {end}"
        );
    }
}

#[test]
fn malformed_events_do_not_advance_the_handle() {
    let (mut core, first) = Core::empty();
    let malformed = [
        json!({"tick": {"extra": true}}),
        json!({"unknown_event": {}}),
        json!({"tick": {}, "opened": {}}),
        json!({"ended": {"of": "message", "number": 1, "end": {"answered": {"body": "bad base64"}}}}),
        json!({"ended": {"of": "file", "number": 1, "end": {"answered": {"body": "/w=="}}}}),
        json!({"send": {"letter": {"id": "a", "text": "", "written": REAL, "files": [],
               "to": {"chat": {"chat": {"computer": "a", "harness": "b", "session": "c", "extra": 9}, "mode": null}}}}}),
    ];
    for input in malformed {
        assert!(
            core.handle(input.clone()).get("refused").is_some(),
            "accepted {input}"
        );
    }
    assert_eq!(core.handle(json!({"tick": {}})), first);
}

#[test]
fn a_panic_ends_the_handle() {
    let (mut core, _) = Core::empty();
    let reply = unsafe { &mut *core.0 }.turn(|_| panic!("private words"));
    assert_eq!(unpack(reply), json!({"refused": {"panicked": {}}}));
    assert_eq!(
        core.handle(json!({"tick": {}})),
        json!({"refused": {"ended": {}}})
    );
    assert_eq!(
        core.ask(json!({"fonsos": {}})),
        json!({"refused": {"ended": {}}})
    );
}
