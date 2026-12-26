//! The ticks in the review of an installation, with every recorded case of `catalog-option-grants-v1`.

use super::*;
use crate::records::{
    Signing, signed_kit_free_signing, signed_kit_publish, signed_kit_sign_records,
};
use crate::review::{
    Review, signed_kit_free_review, signed_kit_review, signed_kit_review_grants,
    signed_kit_review_permissions, signed_kit_sign_grants,
};

const ADA: &str = "agent_000000000000000a";
const GRACE: &str = "agent_000000000000000b";
const SAM: &str = "agent_000000000000000c";

/// The recorded exchange of this name: the parameters of the call, and the reply's bytes as they were sent, without what's around them.
fn recorded(file: &str, case: &str) -> (Value, String) {
    #[derive(Deserialize)]
    struct Reply<'a> {
        #[serde(borrow)]
        result: Option<&'a RawValue>,
    }
    let all = sample(&format!("catalog-option-grants-v1/{file}"));
    let its = (all.as_array().unwrap().iter()).find(|its| its["case"] == case);
    let its = its.unwrap();
    let request: Value = serde_json::from_str(its["request_bytes"].as_str().unwrap()).unwrap();
    let bytes = its["reply_bytes"].as_str().unwrap();
    let reply: Reply = serde_json::from_str(bytes).unwrap();
    let result = reply.result.map_or(bytes, RawValue::get);
    (request["params"].clone(), result.to_owned())
}

fn the_review() -> String {
    recorded("review.json", "two-sections-with-grants").1
}

fn c_review(served: &[u8]) -> (*mut Review, Result<Value, Value>) {
    let (review, says) =
        reply(|reply| unsafe { signed_kit_review(served.as_ptr(), served.len(), reply) });
    assert_eq!(review.is_null(), says.is_err());
    (review, says)
}

fn sections(ticks: &[(&str, &[&str])]) -> Value {
    let sections = ticks.iter();
    (sections.map(|(key, options)| json!({"key": key, "options": options}))).collect()
}

fn c_count(review: *const Review, ticks: &[(&str, &[&str])]) -> Result<Value, Value> {
    let request = json!({"sections": sections(ticks)}).to_string();
    reply(|reply| unsafe {
        signed_kit_review_permissions(review, request.as_ptr(), request.len(), reply)
    })
    .1
}

fn asked(ticks: &[(&str, &[&str])], fonsos: Value) -> Value {
    json!({
        "sections": sections(ticks),
        "place": {"this_computer": null, "own_names": [], "fonsos": fonsos},
    })
}

fn c_grants(
    review: *const Review,
    picked: &[u8],
    asked: &Value,
) -> (*mut Grants, Result<Value, Value>) {
    let asked = asked.to_string();
    let (grants, says) = reply(|reply| unsafe {
        signed_kit_review_grants(
            review,
            picked.as_ptr(),
            picked.len(),
            asked.as_ptr(),
            asked.len(),
            reply,
        )
    });
    assert_eq!(grants.is_null(), says.is_err());
    (grants, says)
}

fn c_sign(grants: *const Grants, now_ms: i64) -> (*mut Signing, Result<Value, Value>) {
    let key = PublicKey::new(&public_key()).unwrap();
    let request = json!({"now_ms": now_ms, "clock": "phone", "key": key.fingerprint().as_str()});
    let request = request.to_string();
    let (signing, says) = reply(|reply| unsafe {
        signed_kit_sign_grants(grants, request.as_ptr(), request.len(), reply)
    });
    assert_eq!(signing.is_null(), says.is_err());
    (signing, says)
}

/// Signs what has just been made ready, and gives the reply of the last call.
fn c_publish(signing: *const Signing, says: &Value) -> Value {
    let bytes = STANDARD.decode(says["bytes"].as_str().unwrap()).unwrap();
    let request = json!({
        "signature": STANDARD.encode(sign(&bytes)), "public_key": STANDARD.encode(public_key()),
    });
    let request = request.to_string();
    reply(|reply| unsafe { signed_kit_publish(signing, request.as_ptr(), request.len(), reply) })
        .1
        .unwrap()
}

const ALL: [(&str, &[&str]); 2] = [("alfonsos", &[ADA, GRACE]), ("assistants", &[SAM])];

#[test]
fn a_review_says_which_ticks_need_a_signature() {
    let (review, says) = c_review(the_review().as_bytes());
    let says = says.unwrap();
    assert_eq!(
        says["sections"],
        json!([
            {"key": "alfonsos", "options": [ADA, GRACE]}, {"key": "assistants", "options": [SAM]},
        ])
    );
    assert_eq!(says["review_id"], "<review-1>");
    let counts = [
        ALL.as_slice(),
        &[("alfonsos", &[]), ("assistants", &[])],
        &[("alfonsos", &[GRACE])],
        // A tick that promises nothing, and a section that isn't one of these.
        &[("alfonsos", &[SAM]), ("others", &[ADA])],
    ]
    .map(|ticks| c_count(review, ticks).unwrap());
    assert_eq!(counts, [3, 0, 1, 0].map(|count| json!(count)));
    let twice = c_count(review, &[("alfonsos", &[ADA]), ("alfonsos", &[])]);
    assert_eq!(twice, Err(json!({"bad_request": {"part": "sections"}})));
    unsafe { signed_kit_free_review(review) };

    // One without picks promises nothing, and its ticks need no signature.
    let mut plain: Value = serde_json::from_str(&the_review()).unwrap();
    plain.as_object_mut().unwrap().remove("picks");
    let (review, says) = c_review(plain.to_string().as_bytes());
    assert_eq!(says.unwrap()["sections"], json!([]));
    assert_eq!(c_count(review, &ALL), Ok(json!(0)));
    unsafe { signed_kit_free_review(review) };
    assert_eq!(ALIVE.get(), 0);
    assert_eq!(signed_kit_max_picked(), phone_signed::MAX_PICKED);
}

/// A promise that can't be read whole makes the review unreadable, and so does one that is there twice in the computer's bytes.
#[test]
fn an_unclear_promise_is_a_flaw_of_the_whole_review() {
    let whole = the_review();
    let unreadable = |part: &str| Err(json!({"only_no": {"why": {"unreadable": {"part": part}}}}));
    let grant = whole.find(r#""grant":{"#).unwrap() + r#""grant":"#.len();
    let mut twice = whole.clone();
    twice.insert_str(grant, r#"null,"grant":"#);
    assert_eq!(c_review(twice.as_bytes()).1, unreadable("review"));
    let mut twice_inside = whole.clone();
    twice_inside.insert_str(grant + 1, r#""issuer":"cerebellum","#);
    assert_eq!(c_review(twice_inside.as_bytes()).1, unreadable("grant"));
    let mut picks_twice = whole.clone();
    picks_twice.insert_str(1, r#""picks":null,"#);
    assert_eq!(c_review(picks_twice.as_bytes()).1, unreadable("review"));

    let changed = |change: fn(&mut Value)| {
        let mut review: Value = serde_json::from_str(&whole).unwrap();
        change(&mut review["picks"]["sections"]);
        c_review(review.to_string().as_bytes()).1
    };
    let nothing = changed(|sections| sections[0]["grant"] = Value::Null);
    assert_eq!(nothing, unreadable("grant"));
    let unknown = changed(|sections| sections[1]["grant"]["note"] = json!("new"));
    assert_eq!(unknown, unreadable("grant"));
    let same_key = changed(|sections| sections[1]["key"] = json!("alfonsos"));
    let why = json!({"only_no": {"why": {"contradiction": {"part": "sections"}}}});
    assert_eq!(same_key, Err(why));
    assert_eq!(c_review(b"").1, Err(json!({"not_json": {}})));
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn every_recorded_answer_for_ticks_is_read_with_its_words() {
    let (review, _) = c_review(the_review().as_bytes());
    let known = json!({"known": [{"agent_id": ADA, "name": "Ada"}]});
    let mut seen = Vec::new();
    for case in ["ticked-fonsos", "no-ticks", "no-signature-list"] {
        let (params, picked) = recorded("picked-grants.json", case);
        let ticked = params["selections"].as_object().unwrap().iter();
        let ticked: Value = ticked
            .map(|(key, options)| json!({"key": key, "options": options}))
            .collect();
        let mut asked = asked(&[], known.clone());
        asked["sections"] = ticked;
        let (grants, says) = c_grants(review, picked.as_bytes(), &asked);
        let says = says.unwrap();
        let behind = says["grants"].as_array().unwrap();
        let sections: Vec<&Value> = behind.iter().map(|its| &its["behind"]).collect();
        let lines: Vec<&Value> = (behind.iter())
            .map(|its| &its["grant"]["lines"][0]["text"])
            .collect();
        if case == "no-ticks" {
            assert!(behind.is_empty());
            assert_eq!(says["containers_size"], 0);
        } else {
            assert_eq!(sections, ["alfonsos", "alfonsos", "assistants"]);
            // Only the first one is known to this phone.
            assert_eq!(
                json!(lines),
                json!([
                    "Ada may read mail with Mail.",
                    format!("Grace ‹{GRACE}› may read mail with Mail."),
                    format!("Sam ‹{SAM}› may read mail with Mail."),
                ])
            );
        }
        seen.push(says["takes_a_list"].clone());
        unsafe { signed_kit_free_grants(grants) };
    }
    assert_eq!(seen, [json!(true), json!(true), json!(false)]);
    unsafe { signed_kit_free_review(review) };
    assert_eq!(ALIVE.get(), 0);
}

/// Each recorded container comes out again but for the key and the signature, in the order of the answer. Whether the phone or the app
/// judges the names makes no difference to them.
#[test]
fn every_recorded_container_comes_out_again() {
    let (_, picked) = recorded("picked-grants.json", "ticked-fonsos");
    let all = sample("catalog-option-grants-v1/apply.json");
    let mut count = 0;
    for case in all.as_array().unwrap() {
        let (params, _) = recorded("apply.json", case["case"].as_str().unwrap());
        let sent = params["grant_containers"].as_array().unwrap();
        // The computer was asked for the ticks behind these containers.
        let mut picked: Value = serde_json::from_str(&picked).unwrap();
        let ids: Vec<&Value> = sent.iter().map(|its| &its["grant_id"]).collect();
        let grants = picked["grants"].as_array_mut().unwrap();
        grants.retain(|its| ids.contains(&&its["grant_id"]));
        let ticks: &[(&str, &[&str])] = match sent.len() {
            1 => &[("alfonsos", &[ADA]), ("assistants", &[])],
            2 => &[("alfonsos", &[ADA, GRACE]), ("assistants", &[])],
            _ => &ALL,
        };
        let selections = ticks.iter().map(|(key, ids)| ((*key).into(), json!(ids)));
        picked["selections"] = Value::Object(selections.collect());

        let (review, _) = c_review(the_review().as_bytes());
        let mut made_ready = Vec::new();
        for fonsos in [json!("judged_by_app"), none_known()] {
            let (grants, says) =
                c_grants(review, picked.to_string().as_bytes(), &asked(ticks, fonsos));
            made_ready.push((grants, says.unwrap(), c_sign(grants, 200)));
        }
        // What was made ready doesn't need what it was made from.
        unsafe { signed_kit_free_review(review) };
        let texts: Vec<Value> = (made_ready.iter())
            .map(|(_, _, (_, says))| says.as_ref().unwrap()["bytes"].clone())
            .collect();
        assert_eq!(texts[0], texts[1]);
        for (grants, says, (signing, bytes)) in made_ready {
            unsafe { signed_kit_free_grants(grants) };
            let published = c_publish(signing, &bytes.unwrap());
            unsafe { signed_kit_free_signing(signing) };
            let containers = published["containers"].as_array().unwrap();
            let size: usize = (containers.iter())
                .map(|its| its.as_str().unwrap().len())
                .sum();
            assert!(size <= says["containers_size"].as_u64().unwrap() as usize);
            assert_eq!(containers.len(), sent.len());
            for (at, (ours, theirs)) in containers.iter().zip(sent).enumerate() {
                assert_eq!(says["grants"][at]["behind"], theirs["section"]);
                assert_eq!(published["ids"][at], theirs["grant_id"]);
                let read = |container: &Value| -> Value {
                    let bytes = URL_SAFE_NO_PAD.decode(container.as_str().unwrap());
                    serde_json::from_slice(&bytes.unwrap()).unwrap()
                };
                let (mut ours, mut theirs) = (read(ours), read(&theirs["container_b64url"]));
                for container in [&mut ours, &mut theirs] {
                    container["signer"].take();
                    container["signature"].take();
                }
                assert_eq!(ours.to_string(), theirs.to_string());
                count += 1;
            }
        }
    }
    assert_eq!(count, 14);
    assert_eq!(ALIVE.get(), 0);
}

/// An answer counts only for the review and the ticks that it was asked for.
#[test]
fn an_answer_for_anything_else_is_refused() {
    let (review, _) = c_review(the_review().as_bytes());
    let (_, picked) = recorded("picked-grants.json", "ticked-fonsos");
    let refused = |picked: &str, ticks: &[(&str, &[&str])]| {
        let asked = asked(ticks, json!("judged_by_app"));
        c_grants(review, picked.as_bytes(), &asked).1.unwrap_err()
    };
    let part = |part: &str| json!({"only_no": {"why": {"contradiction": {"part": part}}}});
    let fewer: [(&str, &[&str]); 2] = [("alfonsos", &[ADA]), ("assistants", &[SAM])];
    assert_eq!(refused(&picked, &fewer), part("selections"));
    let another = picked.replace("<review-1>", "<review-2>");
    assert_eq!(refused(&another, &ALL), part("review_id"));
    let mut missing: Value = serde_json::from_str(&picked).unwrap();
    missing["grants"].as_array_mut().unwrap().pop();
    assert_eq!(refused(&missing.to_string(), &ALL), part("grants"));

    // The refusal of an answer that is over, and the permissions of another reading.
    let all = asked(&ALL, json!("judged_by_app"));
    let (grants, _) = c_grants(review, picked.as_bytes(), &all);
    let (again, _) = c_grants(review, picked.as_bytes(), &all);
    let over = c_sign(grants, 80_001).1;
    assert_eq!(over, Err(json!({"time": {"state": "delivery_over"}})));
    let same = reply(|reply| unsafe { signed_kit_is_same_grants(grants, again, reply) }).1;
    assert_eq!(same, Ok(json!(true)));
    unsafe {
        signed_kit_free_grants(grants);
        signed_kit_free_grants(again);
        signed_kit_free_review(review);
    }
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn a_review_or_an_answer_cut_or_changed_is_an_error_or_a_reading_and_never_a_panic() {
    let whole = the_review();
    let (_, picked) = recorded("picked-grants.json", "ticked-fonsos");
    let all = asked(&ALL, json!("judged_by_app"));
    let (good, _) = c_review(whole.as_bytes());
    for number in 0..400 {
        let changed = |text: &str| {
            let mut changed = text.as_bytes().to_vec();
            let at = changed.len() * number / 400;
            changed[at] = b"0Aa9-_"[number % 6];
            changed
        };
        let cut = |text: &str| text.as_bytes()[..text.len() * number / 400].to_vec();
        assert_eq!(c_review(&cut(&whole)).1, Err(json!({"not_json": {}})));
        let (review, _) = c_review(&changed(&whole));
        let _ = c_count(review, &ALL);
        for (review, picked) in [
            (review.cast_const(), picked.clone().into_bytes()),
            (good.cast_const(), changed(&picked)),
            (good.cast_const(), cut(&picked)),
        ] {
            let (grants, _) = c_grants(review, &picked, &all);
            let (signing, says) = c_sign(grants, 200);
            if let Ok(says) = says {
                c_publish(signing, &says);
            }
            unsafe {
                signed_kit_free_signing(signing);
                signed_kit_free_grants(grants);
            }
        }
        unsafe { signed_kit_free_review(review) };
    }
    unsafe { signed_kit_free_review(good) };
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn missing_handles_and_wrong_requests_are_refused() {
    let nothing = |part: &str| Err(json!({"bad_request": {"part": part}}));
    let all = asked(&ALL, json!("judged_by_app"));
    assert_eq!(c_count(ptr::null(), &ALL), nothing("review"));
    assert_eq!(c_grants(ptr::null(), b"{}", &all).1, nothing("review"));
    assert_eq!(c_sign(ptr::null(), 200).1, nothing("grants"));
    let (review, _) = c_review(the_review().as_bytes());
    assert_eq!(c_grants(review, b"{}", &json!({})).1, nothing("request"));
    assert_eq!(c_grants(review, b"", &all).1, Err(json!({"not_json": {}})));
    let none =
        reply(|reply| unsafe { signed_kit_sign_records(ptr::null(), ptr::null(), 0, reply) });
    assert_eq!(none.1, nothing("records"));
    unsafe {
        signed_kit_free_review(review);
        signed_kit_free_review(ptr::null_mut());
    }
    assert_eq!(ALIVE.get(), 0);
}

/// The sections together can promise more than one signature can be over. That's known before the computer is asked.
#[test]
fn more_than_one_signature_can_hold_is_counted() {
    let most = signed_kit_max_picked();
    let ids: Vec<String> = (1..=most + 1)
        .map(|id| format!("agent_{id:016x}"))
        .collect();
    let records: Vec<Value> = (ids.iter().enumerate())
        .map(|(at, id)| {
            json!({
                "grant_id": format!("{:032x}", at + 1),
                "holders": {id: {"holder": {"agent_id": id, "kind": "agent"}}},
            })
        })
        .collect();
    let mut review: Value = serde_json::from_str(&the_review()).unwrap();
    let sections = &mut review["picks"]["sections"];
    sections[0]["grant"]["records"] = json!(records[..most / 2]);
    sections[1]["grant"]["records"] = json!(records[most / 2..]);
    let (review, says) = c_review(review.to_string().as_bytes());
    says.unwrap();
    let ids: Vec<&str> = ids.iter().map(String::as_str).collect();
    let (first, second) = ids.split_at(most / 2);
    let all = c_count(review, &[("alfonsos", first), ("assistants", second)]);
    assert_eq!(all, Ok(json!(most + 1)));
    let fewer = c_count(review, &[("alfonsos", &first[1..]), ("assistants", second)]);
    assert_eq!(fewer, Ok(json!(most)));
    unsafe { signed_kit_free_review(review) };
    assert_eq!(ALIVE.get(), 0);
}
