use std::{path::Path, slice};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use phone_approval::*;
use phone_signed::{OwnFonso, OwnName, PublicKey, ThisComputer};
use serde_json::value::to_raw_value;

use super::*;
use crate::signed_kit_free_reply;

mod glance_tests;
mod stories;

const START: i64 = 1_800_000_000_000;
const FIRST: i64 = 5_000_000;
const COMPUTER: &str = "garden-computer";
const PRIVATE: &str = "private-calendar-title-F9b4e";

thread_local! {
    static EXPECT_EVENT: RefCell<Option<(Now, Event)>> = const { RefCell::new(None) };
    static PANIC_NEXT: Cell<bool> = const { Cell::new(false) };
}

pub(super) fn check_decoded(now: Now, event: &Event) {
    assert!(!PANIC_NEXT.replace(false), "{PRIVATE}");
    if let Some((expected_now, expected)) = EXPECT_EVENT.take() {
        assert!(
            now == expected_now && *event == expected,
            "the decoded event must match the typed event"
        );
    }
}

fn c_reply(call: impl FnOnce(*mut Reply)) -> Value {
    let mut reply = Reply {
        bytes: ptr::null_mut(),
        len: 0,
    };
    call(&mut reply);
    assert!(!reply.bytes.is_null());
    // SAFETY: the C reply owns these bytes until it is freed.
    let bytes = unsafe { slice::from_raw_parts(reply.bytes, reply.len) }.to_vec();
    unsafe { signed_kit_free_reply(&mut reply) };
    serde_json::from_slice(&bytes).unwrap()
}

struct Wire(*mut RulesApproval);

impl Wire {
    fn new(now: Now) -> Self {
        Self::start(now, json!([])).expect("an empty log is a good one")
    }

    fn start(now: Now, transfers: Value) -> Option<Self> {
        let value = json!({"now": time(now), "transfers": transfers}).to_string();
        let handle = unsafe { rules_approval_new(value.as_ptr(), value.len()) };
        (!handle.is_null()).then_some(Self(handle))
    }

    fn event(&self, now: Now, event: Value) -> Value {
        self.request(&json!({"now": time(now), "event": event}).to_string())
    }

    fn request(&self, request: &str) -> Value {
        c_reply(|reply| unsafe {
            rules_approval_handle(self.0, request.as_ptr(), request.len(), reply)
        })
    }

    fn know(&self, app: &Value) -> Value {
        let app = app.to_string();
        c_reply(|reply| unsafe { rules_approval_know(self.0, app.as_ptr(), app.len(), reply) })
    }

    fn may_leave(&self, number: u64, steady: i64) -> Value {
        let request = json!({"answer": number, "steady": steady}).to_string();
        c_reply(|reply| unsafe {
            rules_approval_may_leave(self.0, request.as_ptr(), request.len(), reply)
        })
    }
}

impl Drop for Wire {
    fn drop(&mut self) {
        unsafe { rules_approval_free(self.0) };
    }
}

struct Walk {
    wire: Wire,
    direct: Approval,
    now: Now,
    previous_page: Option<Page>,
    ids: Ids,
    actions: Vec<Action>,
    replies: Vec<Value>,
}

impl Walk {
    fn new(real: i64) -> Self {
        let now = Now {
            steady: FIRST,
            real,
        };
        Self {
            wire: Wire::new(now),
            direct: Approval::with_transfer_attempts_and_draws(now, Ok(vec![]), DRAWS).unwrap(),
            now,
            previous_page: None,
            ids: Ids::default(),
            actions: Vec::new(),
            replies: Vec::new(),
        }
    }

    fn step(&mut self, wire: Value, event: Event) -> Value {
        let tag = wire.as_object().unwrap().keys().next().unwrap().clone();
        EXPECT_EVENT.set(Some((self.now, event.clone())));
        let reply = self.wire.event(self.now, wire);
        assert!(
            EXPECT_EVENT.take().is_none(),
            "{tag} did not reach the machine"
        );
        let says = reply
            .get("ok")
            .unwrap_or_else(|| panic!("{tag} was refused"));

        let end = self.ids.end(&event);
        self.actions = self.direct.handle(event, self.now);
        let page = self.direct.page();
        let app = AppSays::default();
        let actions: Vec<_> = (self.actions.iter())
            .map(|action| {
                (self.ids).say(action, self.direct.reading().as_ref(), &app, &self.direct)
            })
            .collect();
        self.ids.finish(end);
        assert!(
            says["actions"] == json!(actions),
            "different actions on {tag}"
        );
        for (wire, direct) in says["actions"]
            .as_array()
            .unwrap()
            .iter()
            .zip(&self.actions)
        {
            check_payload(wire, direct);
        }

        let expected_same = page.is_some() && self.previous_page == page;
        assert_eq!(says["is_same_page"], expected_same);
        assert!(
            says["page"]
                == if expected_same {
                    Value::Null
                } else {
                    page.say()
                },
            "different page on {tag}"
        );
        let words = self
            .direct
            .reading()
            .as_ref()
            .filter(|_| !expected_same)
            .map(|page| app.page(page));
        assert!(says["words"] == json!(words), "different words on {tag}");
        self.previous_page = page;
        assert_eq!(
            says["settled_transfers"],
            self.direct.take_settled_transfer_attempts().say()
        );
        assert_eq!(says["wake_at"], json!(self.direct.wake_at()));
        assert_eq!(says["knows_who_signs"], self.direct.knows_who_signs());
        assert_eq!(says["could_take_a_tap"], self.direct.could_take_a_tap());
        assert_eq!(says["unknown"], json!(self.direct.unknown()));
        assert!(says["signs_for"] == self.direct.signs_for().say());
        let open = self
            .direct
            .open_card()
            .map(|(id, round)| json!({"computer": COMPUTER, "id": id, "round": round}));
        assert_eq!(says["open"], json!(open));
        let result = says.clone();
        self.replies.push(reply);
        result
    }

    /// The entry as the rules' own type.
    fn direct_attempt(&self, entry: &Value) -> TransferAttempt {
        let text = |name: &str| entry[name].as_str().unwrap().to_owned();
        let (statement, envelope) = (text("statement_sha256"), text("envelope_sha256"));
        TransferAttempt::new(
            text("computer"),
            text("id"),
            statement,
            envelope,
            &text("pairing"),
        )
        .unwrap()
    }

    fn step_empty(&mut self, tag: &str, event: Event) -> Value {
        self.step(json!({tag: {}}), event)
    }

    fn age(&self) -> Age {
        Age {
            asked: self.now.steady - 19,
            clock_ahead: Some(31),
        }
    }

    fn passes(&mut self, millis: i64) {
        self.now.steady += millis;
        self.now.real += millis;
    }

    fn tick(&mut self) -> Value {
        self.step_empty("tick", Event::Tick)
    }

    fn open(&mut self, card: &Value, vault: Option<&str>) -> Value {
        let id = card["elicitationId"].as_str().unwrap();
        let age = self.age();
        let names = names(vault);
        let came = came(card, age);
        self.step(json!({"open": {
            "computer": COMPUTER, "id": id, "card": wire_came(&came), "names": wire_names(&names),
            "own_device": "11111111111111111111111111111111"
        }}), Event::Open(Opening {
            computer: COMPUTER.into(), id: id.into(), card: Some(came), names,
            own_device: Some("11111111111111111111111111111111".into()),
        }))
    }

    fn read_card(&mut self, read: &Value, card: &Value) -> Value {
        let number = action_number(read, "read", "number");
        let id = self.ids.read(number).unwrap();
        let age = self.age();
        let body = json!({"result": card}).to_string().into_bytes();
        self.step(json!({"read": {"number": number, "end": {"answered": {"body": STANDARD.encode(&body), "age": wire_age(age)}}}}),
            Event::Read(id, Reading::Answered(body, age)))
    }

    fn tap(&mut self, tag: &str, option: &str) -> Value {
        let page = self.previous_page.as_ref().unwrap();
        let tap = Tap {
            version: page.version,
            choices: page.choices,
            option: option.into(),
        };
        let wire =
            json!({tag: {"version": tap.version.0, "choices": tap.choices.0, "option": option}});
        let event = if tag == "tap" {
            Event::Tap(tap)
        } else {
            Event::Send(tap)
        };
        self.step(wire, event)
    }

    fn checked(&mut self, check: &Value) -> Value {
        let number = action_number(check, "check", "number");
        let id = self.ids.check(number).unwrap();
        let at = self.now.steady - 2;
        self.step(
            json!({"checked": {"number": number, "end": {"verified": {}}, "at": at}}),
            Event::Checked(id, Checked::Verified, at),
        )
    }
}

fn time(now: Now) -> Value {
    json!({"steady": now.steady, "real": now.real})
}

fn came(card: &Value, age: Age) -> Came {
    Came {
        computer: COMPUTER.into(),
        age,
        card: to_raw_value(card).unwrap().into(),
    }
}

fn wire_came(came: &Came) -> Value {
    json!({"computer": came.computer, "card": STANDARD.encode(came.card.get()), "age": wire_age(came.age)})
}

fn wire_age(age: Age) -> Value {
    json!({"asked": age.asked, "clock_ahead": age.clock_ahead})
}

fn names(vault: Option<&str>) -> Names {
    Names {
        computer: "Garden studio".into(),
        vaults: vault
            .into_iter()
            .map(|id| VaultName {
                id: id.into(),
                name: "Garden vault".into(),
            })
            .collect(),
        computers: phone_signed::Place {
            this_computer: ThisComputer::Known("22222222222222222222222222222222".into()),
            this_vault: vault.map(str::to_owned),
            own_names: vec![OwnName {
                machine_id: "22222222222222222222222222222222".into(),
                name: "Garden studio".into(),
            }],
            own_fonsos: vec![OwnFonso {
                agent_id: "agent-lark".into(),
                name: "Known Lark".into(),
            }],
        },
    }
}

fn wire_names(names: &Names) -> Value {
    let this_computer = match &names.computers.this_computer {
        ThisComputer::Known(id) => json!({"known": {"id": id}}),
        ThisComputer::NotKnown => json!({"not_known": {}}),
    };
    let vaults: Vec<_> = names
        .vaults
        .iter()
        .map(|v| json!({"id": v.id, "name": v.name}))
        .collect();
    let own_names: Vec<_> = names
        .computers
        .own_names
        .iter()
        .map(|v| json!({"machine_id": v.machine_id, "name": v.name}))
        .collect();
    let own_fonsos: Vec<_> = names
        .computers
        .own_fonsos
        .iter()
        .map(|v| json!({"agent_id": v.agent_id, "name": v.name}))
        .collect();
    json!({"computer": names.computer, "vaults": vaults, "computers": {
        "this_computer": this_computer, "this_vault": names.computers.this_vault, "own_names": own_names, "own_fonsos": own_fonsos
    }})
}

fn action<'a>(reply: &'a Value, tag: &str) -> &'a Value {
    reply["actions"]
        .as_array()
        .unwrap()
        .iter()
        .find_map(|action| action.get(tag))
        .unwrap_or_else(|| panic!("missing {tag} action"))
}

fn action_number(reply: &Value, tag: &str, field: &str) -> u64 {
    action(reply, tag)[field].as_u64().unwrap()
}

fn check_payload(wire: &Value, direct: &Action) {
    let bytes = |part: &Value| STANDARD.decode(part.as_str().unwrap()).unwrap();
    let call_matches = |actual: &Value, call: &Call| {
        assert_eq!(actual["computer"], call.computer);
        assert_eq!(actual["service"], call.service);
        assert_eq!(actual["operation"], call.operation);
        assert!(
            actual["params"].as_str() == Some(call.params.as_str()),
            "the serialized call text must be unchanged"
        );
    };
    match direct {
        Action::Seal(seal) => {
            let actual = &wire["seal"];
            assert_eq!(actual["version"], seal.version.0);
            assert_eq!(actual["max_bytes"], seal.max_bytes);
            assert!(
                bytes(&actual["public_key"]) == seal.public_key
                    && bytes(&actual["info"]) == seal.info
            );
        }
        Action::Read(_, call) => call_matches(&wire["read"]["call"], call),
        Action::OpenText(id, call) => {
            assert_eq!(wire["open_text"]["number"], id.0);
            call_matches(&wire["open_text"]["call"], call);
        }
        Action::ShowText(text) => {
            assert_eq!(wire["show_text"]["number"], text.number.0);
            assert_eq!(
                wire["show_text"]["paragraphs"].as_array().unwrap().len(),
                text.paragraphs.len()
            );
        }
        // Whose words these are is the shared crate's business. That they are its words, the comparison of all actions has shown.
        Action::Check(_) => assert!(wire["check"]["words"]["line"]["pieces"].is_array()),
        Action::Sign(sign) => assert!(bytes(&wire["sign"]["bytes"]) == sign.bytes),
        Action::SignByTap(sign) => {
            assert!(bytes(&wire["sign_by_tap"]["bytes"]) == sign.bytes);
            assert!(bytes(&wire["sign_by_tap"]["key"]) == sign.key.to_bytes());
        }
        Action::Introduce(introduce) => {
            let actual = &wire["introduce"];
            assert!(bytes(&actual["statement"]) == introduce.statement);
            assert!(bytes(&actual["signature"]) == introduce.signature);
            assert!(bytes(&actual["key"]) == introduce.key.to_bytes());
        }
        Action::ToTheVault(vault) => {
            let actual = &wire["to_the_vault"];
            assert_eq!(actual["round"], vault.round);
            assert_eq!(actual["vault"], json!(vault.vault));
            assert_eq!(actual["requests"], json!(vault.requests));
            assert_eq!(actual["all_or_nothing"], vault.all_or_nothing);
            assert_eq!(actual["tapped"], vault.tapped);
            assert_eq!(actual["until"], vault.until);
            assert!(
                actual["params"].as_str() == Some(vault.params.as_str())
                    && actual["answer"].as_str() == Some(vault.answer.as_str())
            );
        }
        Action::Answer {
            number: _,
            call,
            until,
            sealed,
            sealed_after_check,
        } => {
            let actual = &wire["answer"];
            call_matches(&actual["call"], call);
            assert_eq!(actual["until"], *until);
            assert_eq!(actual["sealed"], *sealed);
            assert_eq!(actual["sealed_after_check"], *sealed_after_check);
        }
        // The stories check the reason for the note and the correspondence of the ended ids to their original actions.
        Action::Note(_) | Action::EndCheck(_) | Action::EndSign(_) => {}
    }
}

fn now() -> Now {
    Now {
        steady: FIRST,
        real: START,
    }
}

#[test]
fn malformed_requests_never_reach_the_machine_and_do_not_echo_the_input() {
    let wire = Wire::new(now());
    for (event, part) in [
        (json!({"in_front": {}}), "is_in_front"),
        (json!({"in_front": {"is_in_front": PRIVATE}}), "is_in_front"),
        (
            json!({"in_front": {"is_in_front": true, PRIVATE: PRIVATE}}),
            "in_front",
        ),
        (json!({PRIVATE: {}}), "event"),
        (
            json!({"read": {"number": 19, "end": {"failed": {}}}}),
            "number",
        ),
    ] {
        EXPECT_EVENT.set(Some((now(), Event::Tick)));
        let reply = wire.event(now(), event);
        assert!(EXPECT_EVENT.take().is_some());
        assert_eq!(reply, json!({"refused": {"bad_request": {"part": part}}}));
        assert!(!reply.to_string().contains(PRIVATE));
    }
    let duplicate = format!(
        r#"{{"now":{},"event":{{"in_front":{{"is_in_front":true,"is_in_front":false}}}}}}"#,
        time(now())
    );
    assert_eq!(
        wire.request(&duplicate),
        json!({"refused": {"bad_request": {"part": "in_front"}}})
    );
    assert_eq!(
        wire.event(now(), json!({"tick": {}}))["ok"]["open"],
        Value::Null
    );
}

#[test]
fn a_panicked_handle_is_dead_even_with_an_unreadable_later_request() {
    let wire = Wire::new(now());
    let panic = panics(&wire);
    assert_eq!(panic, json!({"refused": {"panicked": {}}}));
    assert_eq!(wire.request(PRIVATE), json!({"refused": {"ended": {}}}));
    assert_eq!(wire.may_leave(1, 0), json!({"ok": false}));
}

fn panics(wire: &Wire) -> Value {
    PANIC_NEXT.set(true);
    wire.event(now(), json!({"tick": {}}))
}

#[test]
fn features_are_the_crates_own_in_order() {
    let reply = c_reply(|reply| unsafe { rules_approval_client_features(reply) });
    assert_eq!(reply, json!({"ok": phone_approval::client_features(DRAWS)}));
}
