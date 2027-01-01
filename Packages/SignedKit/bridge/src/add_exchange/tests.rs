use cortexkit_add_computer::{
    AboutNewComputer, AwaitDecision, Decided, NewComputer, NotStoredReason, Platform, Recipient,
    verify_recipient,
};
use p256::ecdsa::{Signature, SigningKey, signature::Signer};
use serde_json::{Value, json};

use super::{Live, Start, Step, URL_SAFE_NO_PAD};
use crate::{bytes::Bytes, say::Say};
use base64::Engine as _;

const REQUEST: &str = "01J00000000000000000000001";
const NOW: u64 = 1_798_740_799_000;

fn said(bytes: &[u8]) -> Value {
    Bytes(bytes.to_vec()).say()
}

fn heard(says: &Value) -> Vec<u8> {
    let Ok(Bytes(bytes)) = serde_json::from_value(says.clone()) else {
        panic!("no bytes: {says}")
    };
    bytes
}

fn step(live: &mut Live, step: Value) -> Value {
    let step: Step = serde_json::from_value(step).unwrap();
    live.handle(step).ok().expect("the step is the next one")
}

fn about() -> AboutNewComputer {
    AboutNewComputer {
        device_key: "11".repeat(32),
        ed25519: "22".repeat(32),
        machine_id: "33".repeat(16),
        machine_key: "44".repeat(32),
        name: "Test Mac".into(),
        platform: Platform::Macos,
        member: None,
    }
}

fn decision(computers: Value) -> Value {
    json!({"prepare": {
        "account": {"id": "01J00000000000000000000002", "key_id": "key-1", "public_key": "55".repeat(32)},
        "phone": {"device_key": "66".repeat(32), "ed25519": "77".repeat(32), "name": "Ada|s\u{7} phone"},
        "computers": computers, "replaces": null, "near": false,
        "proof": {"key_id": said(&[7; 32]), "attestation": said(&[8; 90])}, "now_ms": NOW,
    }})
}

fn studio() -> Value {
    json!([{"device_key": "88".repeat(32), "machine_id": "99".repeat(16), "name": "Studio", "pairing_id": "pair:1"}])
}

/// Up to the question: the phone's side, and the new computer that waits for the decision.
fn asked(scans: bool) -> (Live, AwaitDecision) {
    let (new, m0) = NewComputer::start(REQUEST).unwrap();
    let code = new.code("4711").unwrap();
    let start = if scans {
        json!({"scanned": code.scan.as_str()})
    } else {
        json!({"typed": code.typed.as_str()})
    };
    let (mut live, says) = Live::new(serde_json::from_value::<Start>(start).unwrap());
    assert_eq!(says, json!({"finder": "4711"}));
    let run = live.ask(serde_json::from_value(json!({"run": {"m0": said(&m0)}})).unwrap());
    assert_eq!(heard(&run.ok().unwrap()["run"]).len(), 32);
    let m1 = step(
        &mut live,
        json!({"begin": {"request": REQUEST, "m0": said(&m0)}}),
    );
    let (new, m2) = new
        .answer(&heard(&m1["send"]["message"]), &about())
        .unwrap();
    let question = step(&mut live, json!({"read": {"m2": said(&m2)}}));
    assert_eq!(question["question"]["about"]["name"], "Test Mac");
    assert_eq!(heard(&question["question"]["challenge"]).len(), 32);
    (live, new)
}

/// One of the two signatures that fit, the one that the computers refuse.
fn higher(signature: Signature) -> Vec<u8> {
    let signature = signature.normalize_s().unwrap_or(signature);
    let (r, s) = (signature.r(), -*signature.s());
    Signature::from_scalars(r.to_bytes(), s.to_bytes())
        .unwrap()
        .to_der()
        .as_bytes()
        .to_vec()
}

#[test]
fn a_yes_leads_to_a_statement_that_the_other_computers_take() {
    for scans in [true, false] {
        let (mut live, new) = asked(scans);
        let text = step(&mut live, decision(studio()));
        let text = heard(&text["to_sign"]["text"]);
        let m3 = step(&mut live, json!({"approve": {}}));
        let Decided::Add(approval, new) = new.read(&heard(&m3["send"]["message"])).unwrap() else {
            panic!("declined")
        };
        assert_eq!(approval.approver.name, "Adas phone");
        assert_eq!(approval.effective_after_ms, 600_000);
        assert_eq!(approval.computers.len(), 1);
        assert_eq!(
            step(&mut live, json!({"receipt": {"m4": said(&new.stored())}})),
            json!({"stored": {}})
        );

        let key = SigningKey::from_slice(&[5; 32]).unwrap();
        let signature = higher(key.sign(&text));
        let ask = json!({"statements": {"signature": said(&signature)}});
        let all = live.ask(serde_json::from_value(ask).unwrap()).ok().unwrap();
        let recipient = Recipient {
            device_key: "88".repeat(32),
            pairing_id: "pair:1".into(),
        };
        let public = key.verifying_key().to_encoded_point(false);
        let statement =
            verify_recipient(&heard(&all["statements"]), &recipient, public.as_bytes()).unwrap();
        assert_eq!(statement.text(), text);
        assert_eq!(statement.claims().request, REQUEST);
        assert_eq!(statement.claims().expires_at_ms, NOW + 604_800_000);
    }
}

#[test]
fn what_was_prepared_last_is_what_goes_out() {
    let (mut live, new) = asked(true);
    step(&mut live, decision(studio()));
    assert_eq!(
        step(&mut live, decision(json!([]))),
        json!({"to_sign": null})
    );
    let m3 = step(&mut live, json!({"approve": {}}));
    let Decided::Add(approval, new) = new.read(&heard(&m3["send"]["message"])).unwrap() else {
        panic!("declined")
    };
    assert!(approval.computers.is_empty());
    let m4 = new.not_stored(NotStoredReason::Storage);
    assert_eq!(
        step(&mut live, json!({"receipt": {"m4": said(&m4)}})),
        json!({"not_stored": {"reason": "storage"}})
    );
}

#[test]
fn no_can_be_said_after_something_was_prepared() {
    let (mut live, new) = asked(true);
    step(&mut live, decision(studio()));
    let m3 = step(&mut live, json!({"decline": {}}));
    assert!(matches!(
        new.read(&heard(&m3["send"]["message"])),
        Ok(Decided::No)
    ));
}

#[test]
fn a_wrong_code_ends_it_and_a_step_out_of_order_does_not() {
    let (new, m0) = NewComputer::start(REQUEST).unwrap();
    let code = new.code("4711").unwrap();
    let last = code.typed.as_str().chars().last().unwrap();
    let mut wrong = code.typed.as_str().to_owned();
    wrong.pop();
    wrong.push(if last == '0' { '1' } else { '0' });
    let (mut live, _) = Live::new(Start::Typed(wrong));
    let receipt = json!({"receipt": {"m4": said(b"{}")}});
    let early = live.handle(serde_json::from_value(receipt).unwrap());
    assert!(early.is_err());
    let m1 = step(
        &mut live,
        json!({"begin": {"request": REQUEST, "m0": said(&m0)}}),
    );
    // The new computer sends nothing then. An answer that somebody else made up fails here.
    assert!(
        new.answer(&heard(&m1["send"]["message"]), &about())
            .is_err()
    );
    let made_up =
        json!({"tag": URL_SAFE_NO_PAD.encode([0; 64]), "sealed": URL_SAFE_NO_PAD.encode([0; 40])});
    let says = step(
        &mut live,
        json!({"read": {"m2": said(made_up.to_string().as_bytes())}}),
    );
    assert_eq!(says, json!({"failed": {"why": "wrong_code"}}));
    assert!(
        live.handle(serde_json::from_value(json!({"decline": {}})).unwrap())
            .is_err()
    );
}

#[test]
fn a_text_that_is_no_code_says_so() {
    for start in [
        json!({"typed": "4711 8302"}),
        json!({"scanned": "ckpair:1/abc"}),
        json!({"scanned": ""}),
    ] {
        let (mut live, says) = Live::new(serde_json::from_value(start).unwrap());
        assert_eq!(says, json!({"failed": {"why": "not_allowed"}}));
        assert!(
            live.handle(serde_json::from_value(json!({"approve": {}})).unwrap())
                .is_err()
        );
    }
}
