use std::collections::BTreeMap;

use p256::ecdsa::{Signature, SigningKey, signature::Signer as _};
use phone_signed::{Pairing, Session};

use super::*;

fn recorded(path: &str) -> Value {
    // Both fixture trees belong to the same pinned checkout, so no independent copy can grow stale.
    phone_signed_fakes::sample(&format!("../../phone-approval/fixtures/{path}"))
}

fn starts_at(card: &Value) -> i64 {
    card["createdAtMs"].as_i64().unwrap()
}

fn params(action: &Value) -> Value {
    serde_json::from_str(action["call"]["params"].as_str().unwrap()).unwrap()
}

fn answer(walk: &mut Walk, reply: &Value, end: Value, direct: Answered) -> Value {
    let number = action_number(reply, "answer", "number");
    let id = walk.ids.answer(number).unwrap();
    walk.step(
        json!({"answered": {"number": number, "end": end}}),
        Event::Answered(id, direct),
    )
}

fn answer_from_computer(walk: &mut Walk, reply: &Value, body: &Value) -> Value {
    let body = body.to_string().into_bytes();
    let age = walk.age();
    answer(
        walk,
        reply,
        json!({"answered": {"body": STANDARD.encode(&body), "age": wire_age(age)}}),
        Answered::Answered(body, age),
    )
}

fn ordinary() -> Vec<Value> {
    let recorded = recorded("card-check-setting-v1/phone.json");
    let case = &recorded["website"]["tap_and_check"];
    let card = &case["get"]["reply"]["result"];
    let mut walk = Walk::new(starts_at(card));
    let opened = walk.open(card, None);
    walk.read_card(&opened, card);
    walk.passes(1_000);
    let checked = walk.tap("tap", "allow");
    let check = action_number(&checked, "check", "number");
    let closed = walk.step_empty("close", Event::Close);
    assert_eq!(action(&closed, "end_check"), &json!({"number": check}));
    assert_eq!(closed["page"], Value::Null);
    assert_eq!(closed["is_same_page"], false);

    let opened = walk.open(card, None);
    // An old CheckId cannot be used as a ReadId, even while another reading is pending.
    let wrong = walk.wire.event(
        walk.now,
        json!({"read": {"number": check, "end": {"failed": {}}}}),
    );
    assert_eq!(
        wrong,
        json!({"refused": {"bad_request": {"part": "number"}}})
    );
    walk.read_card(&opened, card);
    let same = walk.tick();
    assert_eq!(same["page"], Value::Null);
    assert_eq!(same["is_same_page"], true);
    walk.passes(1_000);
    let check = walk.tap("tap", "allow");
    let outgoing = walk.checked(&check);
    let sent = action(&outgoing, "answer");
    assert_eq!(sent["sealed"], false);
    assert_eq!(sent["sealed_after_check"], false);
    let sent = params(sent);
    for field in ["elicitationId", "choiceId", "userPresence"] {
        assert_eq!(sent[field], case["answer"]["params"][field]);
    }
    let refused = answer(
        &mut walk,
        &outgoing,
        json!({"refused": {"code": "choice_not_offered", "message": PRIVATE}}),
        Answered::Refused {
            code: "choice_not_offered".into(),
            message: PRIVATE.into(),
        },
    );
    assert!(!refused.to_string().contains(PRIVATE));
    walk.replies.push(wrong);
    walk.replies
}

fn text() -> Vec<Value> {
    let recording = recorded("transient-preview-v1/phone.json");
    let card = &recording["get"]["reply"]["result"];
    let mut walk = Walk::new(10_000);
    let opened = walk.open(card, None);
    let read = walk.read_card(&opened, card);
    let opening = if read["actions"]
        .as_array()
        .unwrap()
        .iter()
        .any(|a| a.get("open_text").is_some())
    {
        &read
    } else {
        &opened
    };
    let number = TextId(action_number(opening, "open_text", "number"));
    let source = &recording["preview_open"]["reply"];
    let challenge = source["result"]["challenge"].as_str().unwrap();
    let body = source.to_string().into_bytes();
    let shown = walk.step(json!({"text_came": {"number": number.0, "end": {"answered": {"body": STANDARD.encode(&body)}}}}),
        Event::TextCame(number, TextEnd::Answered(body)));
    assert_eq!(action(&shown, "show_text")["number"], number.0);
    assert!(!shown.to_string().contains(challenge));
    walk.passes(1_000);
    assert!(
        walk.tap("tap", "create_once")["actions"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    walk.step(
        json!({"text_was_read": {"number": number.0}}),
        Event::TextWasRead(number),
    );
    walk.passes(1_000);
    let answer_call = walk.tap("tap", "create_once");
    assert_eq!(
        params(action(&answer_call, "answer"))["previewChallenge"],
        challenge
    );
    let doubt = answer(
        &mut walk,
        &answer_call,
        json!({"not_known": {"card": null}}),
        Answered::NotKnown(None),
    );
    walk.read_card(&doubt, card);
    assert!(!doubt.to_string().contains(challenge));
    walk.replies
}

fn sealed_field() -> Vec<Value> {
    let recording = recorded("sealed-text-v1.2/phone-card-reply.json");
    let card = &recording["result"];
    let mut walk = Walk::new(starts_at(card));
    let opened = walk.open(card, None);
    walk.read_card(&opened, card);
    walk.passes(1_000);
    let version = walk
        .previous_page
        .as_ref()
        .unwrap()
        .what
        .as_ref()
        .unwrap()
        .field
        .as_ref()
        .unwrap()
        .version;
    let bytes = b"invented-sudo-password".len();
    walk.step(
        json!({"field_changed": {"version": version.0, "bytes": bytes}}),
        Event::FieldChanged { version, bytes },
    );
    let seal = walk.tap("send", "allow_once");
    let seal = action(&seal, "seal");
    assert_eq!(seal["version"], version.0);
    assert_eq!(
        STANDARD
            .decode(seal["public_key"].as_str().unwrap())
            .unwrap()
            .len(),
        32
    );
    let request = recorded("sealed-text-v1.2/approve-request.json");
    let input = &request["params"]["inputs"][0];
    let envelope = Sealed {
        enc: input["enc"].as_str().unwrap().into(),
        ciphertext: input["ciphertext"].as_str().unwrap().into(),
    };
    let outgoing = walk.step(json!({"sealed": {"version": version.0, "sealed": {"enc": envelope.enc, "ciphertext": envelope.ciphertext}}}),
        Event::Sealed { version, sealed: Some(envelope) });
    let outgoing = if outgoing["actions"]
        .as_array()
        .unwrap()
        .iter()
        .any(|a| a.get("check").is_some())
    {
        walk.checked(&outgoing)
    } else {
        outgoing
    };
    let sent = action(&outgoing, "answer");
    let number = sent["number"].as_u64().unwrap();
    assert_eq!(sent["sealed"], true);
    assert_eq!(params(sent)["inputs"], request["params"]["inputs"]);
    assert_eq!(
        walk.wire.may_leave(number, walk.now.steady),
        json!({"ok": true})
    );
    let repeated = answer(
        &mut walk,
        &outgoing,
        json!({"not_known": {"card": null}}),
        Answered::NotKnown(None),
    );
    let repeat = action(&repeated, "answer");
    assert_eq!(sent["call"]["params"], repeat["call"]["params"]);
    assert_eq!(sent["until"], repeat["until"]);
    assert_ne!(sent["number"], repeat["number"]);
    assert_eq!(
        walk.wire.may_leave(number, walk.now.steady),
        json!({"ok": false})
    );
    let end = recorded("sealed-text-v1.2/approve-repeat-reply.json");
    answer_from_computer(&mut walk, &repeated, &end);
    assert!(matches!(
        walk.previous_page.as_ref().unwrap().state,
        State::Settled(_)
    ));
    walk.replies
}

fn key(seed: u8) -> SigningKey {
    SigningKey::from_slice(&[seed; 32]).unwrap()
}

fn public_key(key: &SigningKey) -> PublicKey {
    PublicKey::new(key.verifying_key().to_encoded_point(false).as_bytes()).unwrap()
}

fn signing(walk: &mut Walk, key: &SigningKey, second: SecondKey) -> Value {
    let about = walk.direct.signs_for().unwrap();
    let key = public_key(key);
    let pairing = "11111111111111111111111111111111";
    let machine = "01".repeat(32);
    let session = "garden:3";
    let clock = walk.now.real - walk.now.steady;
    let second_key = match &second {
        SecondKey::Not => json!({"not": {}}),
        SecondKey::New(key) => json!({"new": {"key": STANDARD.encode(key.to_bytes())}}),
        SecondKey::Known(key) => json!({"known": {"key": STANDARD.encode(key.to_bytes())}}),
    };
    let wire = json!({"signing": {
        "about": about.say(), "clock": clock, "second": second_key, "here": {"ready": {"signer": {
            "key": STANDARD.encode(key.to_bytes()), "pairing": pairing,
            "session": {"computer": machine, "pairing": pairing, "pairing_id": session}
        }}}
    }});
    let pairing = Pairing::new(pairing).unwrap();
    let here = SigningHere::Ready(Box::new(Signer {
        key,
        pairing: Some(pairing.clone()),
        session: Some(Session::new(&machine, pairing, session).unwrap()),
    }));
    walk.step(
        wire,
        Event::Signing(Signing {
            about,
            here,
            clock: Some(clock),
            second,
        }),
    )
}

fn allow(walk: &mut Walk) -> Value {
    let page = walk.previous_page.as_ref().unwrap();
    let yes = page
        .signed
        .as_ref()
        .unwrap()
        .yes
        .as_ref()
        .expect("a signed yes is offered");
    let allow = Allow {
        version: page.version,
        length: yes.choice.id.clone(),
        things: yes.things.clone(),
    };
    walk.step(json!({"allow": {"version": allow.version.0, "length": allow.length, "things": allow.things}}), Event::Allow(allow))
}

fn sign_request(walk: &mut Walk) -> Value {
    let first = allow(walk);
    if first["actions"].as_array().unwrap().is_empty() {
        walk.passes(800);
        allow(walk)
    } else {
        first
    }
}

fn sign_end(walk: &mut Walk, request: &Value, tag: &str, key: &SigningKey) -> Value {
    let sign = action(request, tag);
    let number = sign["id"].as_u64().unwrap();
    let id = walk.ids.signed(number).unwrap();
    let bytes = STANDARD.decode(sign["bytes"].as_str().unwrap()).unwrap();
    let signature: Signature = key.sign(&bytes);
    let der = signature.to_der().as_bytes().to_vec();
    let at = walk.now.steady;
    walk.step(
        json!({"signed": {"id": number, "end": {"signature": {"bytes": STANDARD.encode(&der)}}, "at": at}}),
        Event::Signed(id, SignEnd::Signature(der), at),
    )
}

fn signed_yes() -> Vec<Value> {
    let sample = recorded("bot-grants-served-v1/cases.json");
    let case = &sample["cases"][0];
    let card = &case["get"]["reply"]["result"];
    let first = key(7);
    let mut walk = Walk::new(starts_at(card));
    let read = walk.open(card, None);
    walk.read_card(&read, card);
    signing(&mut walk, &first, SecondKey::Not);
    walk.passes(1_000);

    let sign = sign_request(&mut walk);
    let number = action_number(&sign, "sign", "id");
    let closed = walk.step_empty("close", Event::Close);
    assert_eq!(action(&closed, "end_sign"), &json!({"id": number}));
    let read = walk.open(card, None);
    walk.read_card(&read, card);
    signing(&mut walk, &first, SecondKey::Not);
    walk.passes(1_000);
    let sign = sign_request(&mut walk);
    let wrong = sign_end(&mut walk, &sign, "sign", &key(30));
    assert!(
        action(&wrong, "note")["note"]
            .get("wrong_signature")
            .is_some()
    );

    walk.passes(1_000);
    let sign = sign_request(&mut walk);
    let sent = sign_end(&mut walk, &sign, "sign", &first);
    let params = params(action(&sent, "answer"));
    assert_eq!(params["elicitationId"], card["elicitationId"]);
    assert_eq!(params["choiceId"], case["approve"]["params"]["choiceId"]);
    answer_from_computer(&mut walk, &sent, &case["approve"]["reply"]);
    walk.replies
}

fn vault_yes() -> Vec<Value> {
    let sample = phone_signed_fakes::sample("secret-use-approval-v1/single-phone-get.json");
    let card = &sample["result"];
    let vault = "fed-computer:22222222222222222222222222222222";
    let first = key(7);
    let mut walk = Walk::new(starts_at(card));
    let read = walk.open(card, Some(vault));
    walk.read_card(&read, card);
    let signing = signing(&mut walk, &first, SecondKey::Not);
    assert_eq!(signing["knows_who_signs"], true);
    walk.passes(1_000);
    let thing = walk
        .previous_page
        .as_ref()
        .unwrap()
        .signed
        .as_ref()
        .unwrap()
        .things[0]
        .id
        .clone()
        .unwrap();
    for on in [false, true] {
        let version = walk.previous_page.as_ref().unwrap().version;
        walk.step(
            json!({"switch": {"version": version.0, "thing": thing, "on": on}}),
            Event::Switch {
                version,
                thing: thing.clone(),
                on,
            },
        );
    }
    let page = walk.previous_page.as_ref().unwrap();
    let version = page.version;
    let length = "hour".to_owned();
    walk.step(
        json!({"length": {"version": version.0, "length": length}}),
        Event::Length { version, length },
    );
    walk.passes(1_000);
    let sign = sign_request(&mut walk);
    let sent = sign_end(&mut walk, &sign, "sign", &first);
    let handed = action(&sent, "to_the_vault");
    assert_eq!(handed["computer"], COMPUTER);
    assert_eq!(handed["id"], card["elicitationId"]);
    assert_eq!(handed["call"], "secret_approve");
    let number = handed["number"].as_u64().unwrap();
    let id = walk.ids.handed(number).unwrap();
    walk.step(
        json!({"handed": {"number": number, "end": "kept"}}),
        Event::Handed(id, Handed::Kept),
    );
    let id = card["elicitationId"].as_str().unwrap();
    let round = handed["round"].as_u64().unwrap();
    walk.step(json!({"vault": {"computer": COMPUTER, "id": id, "round": round, "stage": {"allowed": {"left_out": [], "heard": true}}}}),
        Event::Vault(VaultNews { computer: COMPUTER.into(), id: id.into(), round, stage: VaultStage::Allowed { left_out: vec![], heard: true } }));
    walk.replies
}

fn tap_key() -> Vec<Value> {
    let sample = phone_signed_fakes::sample("option-grant-v1/tap.json");
    let result = &sample["option"]["list"]["reply"]["result"];
    let card = [&result["records"][0], &result["elicitation"], result]
        .into_iter()
        .find(|card| card["elicitationId"].is_string())
        .unwrap();
    let first = key(7);
    let second = key(30);
    let mut walk = Walk::new(9_000);
    let read = walk.open(card, None);
    walk.read_card(&read, card);
    signing(&mut walk, &first, SecondKey::New(public_key(&second)));
    walk.passes(1_000);
    let sign = walk.tap("tap", "always_exact");
    let introduce = sign_end(&mut walk, &sign, "sign", &first);
    let number = action_number(&introduce, "introduce", "id");
    assert_eq!(number, action_number(&sign, "sign", "id"));
    assert_eq!(
        action(&introduce, "introduce")["statement"],
        action(&sign, "sign")["bytes"]
    );
    let id = walk.ids.introduced(number).unwrap();
    let by_tap = walk.step(
        json!({"introduced": {"id": number, "end": "taken"}}),
        Event::Introduced(id, Introduced::Taken),
    );
    assert_eq!(
        action(&by_tap, "sign_by_tap")["key"],
        STANDARD.encode(public_key(&second).to_bytes())
    );
    let answer = sign_end(&mut walk, &by_tap, "sign_by_tap", &second);
    assert_eq!(
        params(action(&answer, "answer"))["choiceId"],
        "always_exact"
    );
    walk.replies
}

fn other_events() -> Vec<Value> {
    let sandbox = recorded("sandbox-escape-v1/always.json");
    let card = &sandbox["get-with-feature"]["reply"]["result"];
    let mut walk = Walk::new(starts_at(card));
    let opened = walk.open(card, None);
    walk.read_card(&opened, card);
    let proof = AppProof::Proven;
    walk.step(
        json!({"app_proof": {"computer": COMPUTER, "proof": "proven"}}),
        Event::AppProof {
            computer: COMPUTER.into(),
            proof,
        },
    );
    let version = walk.previous_page.as_ref().unwrap().version;
    walk.step(
        json!({"worktrees": {"version": version.0, "on": true}}),
        Event::Worktrees { version, on: true },
    );
    walk.step_empty("folded", Event::Folded);
    let mut names = names(None);
    names.computer = "Allotment studio".into();
    walk.step(json!({"names": wire_names(&names)}), Event::Names(names));
    let age = walk.age();
    let came = came(card, age);
    walk.step(json!({"listed": {"computer": COMPUTER, "cards": [STANDARD.encode(came.card.get())], "age": wire_age(age)}}),
        Event::Listed(Listed { computer: COMPUTER.into(), cards: vec![came.card.clone()], age }));
    walk.step(json!({"came": wire_came(&came)}), Event::Came(came));
    walk.step(
        json!({"in_front": {"is_in_front": false}}),
        Event::InFront(false),
    );
    walk.step_empty("connection_ended", Event::ConnectionEnded);
    walk.step_empty("look_again", Event::LookAgain);
    walk.replies
}

fn choose_and_read_rows() -> Vec<Value> {
    let sample = phone_signed_fakes::sample("option-grant-v1/tap.json");
    let case = &sample["sections_with_one_everyday"];
    let result = &case["answer_with_tap_refused"]["reply"]["result"];
    let mut card = [&result["records"][0], &result["elicitation"], result]
        .into_iter()
        .find(|card| card["elicitationId"].is_string())
        .unwrap()
        .clone();
    card["signatureList"] = true.into();
    let mut walk = Walk::new(9_000);
    let opened = walk.open(&card, None);
    walk.read_card(&opened, &card);
    signing(&mut walk, &key(7), SecondKey::Known(public_key(&key(30))));
    walk.passes(1_000);
    let grants = &case["picked_grants"];
    for (section, things) in grants["params"]["selections"].as_object().unwrap() {
        for thing in things.as_array().unwrap() {
            let version = walk.previous_page.as_ref().unwrap().version;
            walk.step(json!({"pick": {"version": version.0, "section": section, "thing": thing, "on": true}}),
                Event::Pick { version, section: section.clone(), thing: thing.as_str().unwrap().into(), on: true });
        }
    }
    walk.passes(300);
    let read = walk.tick();
    let number = action_number(&read, "read", "number");
    let id = walk.ids.read(number).unwrap();
    let age = walk.age();
    let body = grants["reply"].to_string().into_bytes();
    walk.step(json!({"read": {"number": number, "end": {"answered": {"body": STANDARD.encode(&body), "age": wire_age(age)}}}}),
        Event::Read(id, Reading::Answered(body, age)));
    let rows = walk
        .previous_page
        .as_ref()
        .unwrap()
        .options
        .iter()
        .find_map(|option| option.signs.as_ref()?.rows)
        .unwrap();
    walk.step(
        json!({"rows_were_read": {"number": rows.id.0}}),
        Event::RowsWereRead(rows.id),
    );
    walk.replies
}

#[test]
fn shared_replies_match_fixture() {
    let replies = [
        ordinary(),
        text(),
        sealed_field(),
        signed_yes(),
        vault_yes(),
        tap_key(),
        other_events(),
        choose_and_read_rows(),
    ]
    .concat();
    let mut fixture = BTreeMap::new();
    for reply in &replies {
        if let Some(ok) = reply.get("ok") {
            for action in ok["actions"].as_array().unwrap() {
                let tag = action.as_object().unwrap().keys().next().unwrap();
                fixture.entry(tag.as_str()).or_insert_with(|| reply.clone());
            }
            if ok["is_same_page"] == true {
                fixture.entry("same_page").or_insert_with(|| reply.clone());
            }
            if ok["open"].is_null() {
                fixture.entry("no_page").or_insert_with(|| reply.clone());
            }
        } else {
            fixture
                .entry("bad_request")
                .or_insert_with(|| reply.clone());
        }
    }
    let wire = Wire::new(now());
    let panicked = panics(&wire);
    fixture.insert("panicked", panicked);
    fixture.insert("ended", wire.event(now(), json!({"tick": {}})));
    assert_eq!(
        fixture.keys().copied().collect::<Vec<_>>(),
        [
            "answer",
            "bad_request",
            "check",
            "end_check",
            "end_sign",
            "ended",
            "introduce",
            "no_page",
            "note",
            "open_text",
            "panicked",
            "read",
            "same_page",
            "seal",
            "show_text",
            "sign",
            "sign_by_tap",
            "to_the_vault",
        ]
    );
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/approval/replies.json");
    let expected = serde_json::to_string_pretty(&fixture).unwrap() + "\n";
    if std::env::var_os("WRITE_APPROVAL_FIXTURES").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, expected).unwrap();
    } else {
        assert!(
            std::fs::read_to_string(path).is_ok_and(|found| found == expected),
            "bridge replies changed; review and regenerate with WRITE_APPROVAL_FIXTURES=1"
        );
    }
}

fn recovery_key(case: &str) -> Value {
    let sample =
        recorded("../../phone-signed/fixtures/vault-recovery-transfer-served-v1/phone-wins.json");
    let cases = sample["cases"].as_array().unwrap();
    let case = cases.iter().find(|one| one["case"] == case).unwrap();
    case["reply"]["result"].clone()
}

const GIVING_VAULT: &str = "fed-computer:9a1b770246dc582398a10d395abc782d";

/// Opens the card and reads it until the yes is offered. The rules want the computer's time from a reading that began after they knew
/// who signs.
fn open_recovery_key(walk: &mut Walk, card: &Value, key: &SigningKey) -> Value {
    let opened = walk.open(card, Some(GIVING_VAULT));
    let shown = opened.clone();
    signing(walk, key, SecondKey::Not);
    let again = walk.read_card(&opened, card);
    if walk
        .previous_page
        .as_ref()
        .unwrap()
        .signed
        .as_ref()
        .unwrap()
        .yes
        .is_none()
    {
        walk.read_card(&again, card);
    }
    walk.passes(1_000);
    shown
}

/// What stands on the page comes from the statement of the vault.
#[test]
fn a_recovery_key_for_another_computer_is_shown_with_four_lines() {
    let card = recovery_key("phone-get");
    let mut walk = Walk::new(1_900_000_000_000);
    let reply = walk.open(&card, Some(GIVING_VAULT));
    let (page, words) = (&reply["page"], &reply["words"]);
    assert_eq!(page["what"]["kind"], json!({"recovery_transfer": {}}));
    assert_eq!(page["signed"]["facts"], json!({"recovery_transfer": {}}));
    let signed = &words["signed"];
    assert!(signed["yes"].is_null() && !signed["no_yes"].as_array().unwrap().is_empty());
    let rows = signed["transfer"]["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 4);
    assert!(
        rows.iter()
            .all(|row| !row["title"].is_null() && !row["line"].is_null())
    );
}

/// The app has to write the entry down before the answer leaves, and may only forget it when these rules name it.
#[test]
fn a_yes_to_a_recovery_key_names_the_entry_for_the_disk_until_its_end() {
    let (card, key) = (recovery_key("phone-get"), key(7));
    let mut walk = Walk::new(1_900_000_000_000);
    open_recovery_key(&mut walk, &card, &key);
    let sign = sign_request(&mut walk);
    // The signature is followed by one more look at the card, and only then something leaves.
    let checks = sign_end(&mut walk, &sign, "sign", &key);
    let sent = walk.read_card(&checks, &card);
    let sent = action(&sent, "answer").clone();
    let (number, entry) = (sent["number"].as_u64().unwrap(), sent["transfer"].clone());
    assert_eq!(
        (&entry["computer"], &entry["id"]),
        (&json!(COMPUTER), &card["elicitationId"])
    );
    assert_eq!(entry["pairing"], "11111111111111111111111111111111");
    let start = walk.now.steady;
    assert_eq!(walk.wire.may_leave(number, start), json!({"ok": true}));
    // An end that the rules haven't heard of yet counts as well.
    let end = walk.direct.wake_at().unwrap();
    assert_eq!(walk.wire.may_leave(number, end), json!({"ok": false}));

    // The app ends before an answer comes. With the entry the next start offers nothing, and without the whole log there's no start.
    let mut later = Walk::new(1_900_000_100_000);
    later.wire = Wire::start(later.now, json!([entry])).unwrap();
    let kept = later.direct_attempt(&entry);
    later.direct =
        Approval::with_transfer_attempts_and_draws(later.now, Ok(vec![kept]), DRAWS).unwrap();
    open_recovery_key(&mut later, &card, &key);
    let page = later.previous_page.as_ref().unwrap();
    assert!(
        page.options.is_empty()
            && page
                .signed
                .as_ref()
                .is_none_or(|signed| signed.yes.is_none())
    );
    let mut other = entry.clone();
    other["envelope_sha256"] = json!("0".repeat(64));
    let mut broken = entry.clone();
    broken["pairing"] = json!("");
    for log in [
        json!([entry, other]),
        json!([broken]),
        json!(null),
        json!([{}]),
    ] {
        assert!(Wire::start(later.now, log).is_none());
    }

    // Its own end lets it go. The recorded one has another envelope, because another key signed it.
    let mut won = recovery_key("phone-allow-wins");
    won["elicitation"]["vaultRecoveryTransfer"]["envelope_sha256"] =
        entry["envelope_sha256"].clone();
    won["elicitation"]["answeredDevice"] = entry["pairing"].clone();
    let settled = answer_from_computer(
        &mut walk,
        &json!({"actions": [{"answer": sent}]}),
        &json!({"result": won}),
    );
    assert_eq!(settled["settled_transfers"], json!([entry]));
    let State::Settled(how) = &walk.previous_page.as_ref().unwrap().state else {
        panic!("it has an end");
    };
    assert_eq!(how.how, Ending::ApprovalRecorded);
}

/// The person ticks something and taps the no before the page is drawn again, so the tap names the ticks from before.
#[test]
fn a_no_reaches_the_rules_right_after_a_tick() {
    let sample = phone_signed_fakes::sample("option-grant-v1/tap.json");
    let result =
        &sample["sections_with_one_everyday"]["answer_with_tap_refused"]["reply"]["result"];
    let card = [&result["records"][0], &result["elicitation"], result]
        .into_iter()
        .find(|card| card["elicitationId"].is_string())
        .unwrap();
    let mut walk = Walk::new(9_000);
    let opened = walk.open(card, None);
    walk.read_card(&opened, card);
    walk.passes(1_000);
    let before = walk.previous_page.clone().unwrap();
    let section = &before.sections[0].section;
    let (section, thing) = (section.key.clone(), section.options[0].id.clone());
    let no = before.options.iter().find(|option| !option.allows).unwrap();
    let version = before.version;
    walk.step(
        json!({"pick": {"version": version.0, "section": section, "thing": thing, "on": true}}),
        Event::Pick {
            version,
            section,
            thing,
            on: true,
        },
    );
    assert_ne!(walk.previous_page.as_ref().unwrap().choices, before.choices);
    let sent = walk.step(
        json!({"tap": {"version": version.0, "choices": before.choices.0, "option": no.id}}),
        Event::Tap(Tap {
            version,
            choices: before.choices,
            option: no.id.clone(),
        }),
    );
    let call = &action(&sent, "answer")["call"];
    assert!(call["params"].as_str().unwrap().contains(&no.id));
}

/// A media request names the project and the Fonso only by their ids, so its sentences come from what the app knows.
#[test]
fn the_names_come_from_the_app_and_never_an_id() {
    let recorded = recorded("consent-requester-astrocyte-media-v1.3/rule-ask-phone-get-reply.json");
    let card = &recorded["result"];
    let mut walk = Walk::new(starts_at(card));
    let opened = walk.open(card, None);
    walk.read_card(&opened, card);
    let app = |projects: Value| {
        json!({"languages": ["en"], "device": "iphone", "check": "face_id", "computers": {}, "fonsos": {}, "projects": projects, "workspaces": {},
               "providers": {}, "saved": {}})
    };
    let project = card["scope"]["project_id"]
        .as_str()
        .expect("the recorded request has a project");
    let nameless = walk.wire.know(&app(json!({})));
    let named = walk.wire.know(&app(json!({project: "Orchard"})));
    let value = |words: &Value| words["ok"]["media"]["project"]["value"].to_string();
    assert!(value(&named).contains("Orchard") && !value(&nameless).contains("Orchard"));
    // The id stands beside a name so that the app can look something up. No text that the app draws has it.
    each(&nameless, "text", &mut |text| {
        assert!(
            !text.as_str().unwrap_or_default().contains(project),
            "an id is no name"
        );
    });
    assert_eq!(
        walk.wire.know(&json!({"device": "iphone"})),
        json!({"refused": {"bad_request": {"part": "app"}}})
    );
    assert_eq!(
        walk.wire.know(&app(json!({})))["ok"],
        nameless["ok"],
        "the machine goes on after a wrong request"
    );
}

/// Never two languages on one page, also when the app hasn't the wanted one in all of its sentences.
#[test]
fn a_page_is_in_one_language() {
    let recorded = recorded("consent-requester-astrocyte-media-v1.3/rule-ask-phone-get-reply.json");
    let card = &recorded["result"];
    let mut walk = Walk::new(starts_at(card));
    let opened = walk.open(card, None);
    walk.read_card(&opened, card);
    let app = |languages: Value| {
        json!({"languages": languages, "device": "iphone", "check": "face_id", "computers": {}, "fonsos": {}, "projects": {},
               "workspaces": {}, "providers": {}, "saved": {}})
    };
    let languages = |wanted: Value| {
        let said = walk.wire.know(&app(wanted));
        let mut found = std::collections::BTreeSet::new();
        each(&said["ok"], "language", &mut |tag| {
            found.insert(tag.as_str().unwrap().to_owned());
        });
        found.into_iter().collect::<Vec<_>>()
    };
    assert_eq!(languages(json!(["en"])), ["en"]);
    assert_eq!(languages(json!([])), ["en"]);
    assert_eq!(languages(json!(["xx", "de-AT", "en"])), ["de"]);
}

#[test]
fn a_cards_words_follow_the_page_language_without_replacing_filed_text() {
    let card: Value =
        serde_json::from_str(include_str!("../../../fixtures/approval/command.json")).unwrap();
    let mut walk = Walk::new(starts_at(&card));
    let opened = walk.open(&card, None);
    let page = &opened["page"]["what"];
    assert_eq!(
        page["title"],
        json!({"text": "Fonso permission", "at": {"card": {"path": "title"}}})
    );
    assert_eq!(
        page["tool"]["command"],
        json!({"text": "ls", "at": {"as_written": {}}})
    );
    assert_eq!(page["tool"]["paths"][0]["text"], "/example/orchard");
    // The rules use the filed English rather than rebuilding the same text from phrases.
    assert_eq!(opened["words"].get("card"), Some(&Value::Null));
    assert_eq!(opened["words"]["head"]["place"]["language"], "en");

    let sentence =
        |language, text| json!([[{"language": language, "pieces": [{"words": {"text": text}}]}]]);
    walk.read_card(&opened, &card);
    let turkish = walk.wire.know(&app_in_turkish());
    assert_eq!(
        turkish["ok"]["card"]["title"],
        sentence("tr", "Fonso için izin")
    );
    assert_eq!(
        turkish["ok"]["card"]["facts/0/value"],
        sentence("tr", "Bir komut çalıştırmak")
    );
    assert!(
        !turkish["ok"]["card"]
            .as_object()
            .unwrap()
            .contains_key("facts/1/value")
    );
}

#[test]
fn missing_or_unreadable_words_leave_the_whole_card_as_filed() {
    let card: Value =
        serde_json::from_str(include_str!("../../../fixtures/approval/command.json")).unwrap();
    let mut missing = card.clone();
    missing.as_object_mut().unwrap().remove("words");
    let mut unreadable = card;
    unreadable["words"]["facts"][0]["label"]["code"] = json!("no_such_phrase");
    for card in [&missing, &unreadable] {
        let mut walk = Walk::new(starts_at(card));
        let opened = walk.open(card, None);
        let what = &opened["page"]["what"];
        assert_eq!(what["title"]["text"], card["title"]);
        assert_eq!(what["facts"][0]["label"]["text"], "Action");
        assert_eq!(what["facts"][0]["value"]["text"], "Runs a command");
        assert_eq!(opened["words"].get("card"), Some(&Value::Null));
        walk.read_card(&opened, card);
        let turkish = walk.wire.know(&app_in_turkish());
        assert_eq!(turkish["ok"].get("card"), Some(&Value::Null));
        assert_eq!(turkish["ok"]["head"]["place"]["language"], "tr");
    }
}

fn app_in_turkish() -> Value {
    json!({"languages": ["tr"], "device": "iphone", "check": "face_id", "computers": {}, "fonsos": {}, "projects": {},
           "workspaces": {}, "providers": {}, "saved": {}})
}

/// Every member with this name, however deep it is.
fn each(value: &Value, name: &str, see: &mut impl FnMut(&Value)) {
    match value {
        Value::Object(members) => {
            for (key, value) in members {
                if key == name {
                    see(value);
                }
                each(value, name, see);
            }
        }
        Value::Array(values) => values.iter().for_each(|value| each(value, name, see)),
        _ => {}
    }
}
