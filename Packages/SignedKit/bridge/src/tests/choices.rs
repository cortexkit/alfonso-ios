//! Permissions behind the options and the ticks of an ordinary card, with every recorded case of `option-grant-v1`.

use super::*;

pub(super) fn cases() -> Vec<(String, Value)> {
    let Value::Object(cases) = sample("option-grant-v1/phone.json") else {
        panic!("not the samples");
    };
    cases.into_iter().collect()
}

pub(super) fn card(case: &Value) -> &Value {
    &case["get"]["reply"]["result"]
}

fn place() -> Value {
    serde_json::from_str(PLACE).unwrap()
}

/// The same ticks as in the recorded question.
pub(super) fn ticked(params: &Value) -> Value {
    let sections = params["selections"].as_object().unwrap();
    let sections: Vec<_> = (sections.iter())
        .map(|(key, options)| json!({"key": key, "options": options}))
        .collect();
    json!({"sections": sections, "place": place()})
}

fn c_options(card: &[u8]) -> (*mut Grants, Result<Value, Value>) {
    c_options_at(card, PLACE)
}

pub(super) fn c_options_at(card: &[u8], place: &str) -> (*mut Grants, Result<Value, Value>) {
    let (grants, says) = reply(|reply| unsafe {
        signed_kit_choice_grants(
            card.as_ptr(),
            card.len(),
            place.as_ptr(),
            place.len(),
            reply,
        )
    });
    assert_eq!(grants.is_null(), says.is_err());
    (grants, says)
}

pub(super) fn c_ticks(
    picked: &[u8],
    card: &[u8],
    ticked: &Value,
) -> (*mut Grants, Result<Value, Value>) {
    let ticked = ticked.to_string();
    let (grants, says) = reply(|reply| unsafe {
        signed_kit_section_grants(
            picked.as_ptr(),
            picked.len(),
            card.as_ptr(),
            card.len(),
            ticked.as_ptr(),
            ticked.len(),
            reply,
        )
    });
    assert_eq!(grants.is_null(), says.is_err());
    (grants, says)
}

pub(super) fn choose(option: Option<&str>, key: &PublicKey, now_ms: i64) -> Value {
    json!({
        "option": option, "now_ms": now_ms, "clock": "phone", "key": key.fingerprint().as_str(),
    })
}

pub(super) fn c_sign(
    options: *const Grants,
    ticks: *const Grants,
    choose: &Value,
) -> (*mut Prepared, Result<Value, Value>) {
    let choose = choose.to_string();
    let (prepared, says) = reply(|reply| unsafe {
        signed_kit_sign_choice(options, ticks, choose.as_ptr(), choose.len(), reply)
    });
    assert_eq!(prepared.is_null(), says.is_err());
    (prepared, says)
}

/// The question about the time takes the same request without its key.
fn c_time(options: *const Grants, ticks: *const Grants, choose: &Value) -> Result<Value, Value> {
    let mut choose = choose.clone();
    choose.as_object_mut().unwrap().remove("key");
    let choose = choose.to_string();
    reply(|reply| unsafe {
        signed_kit_choice_timing(options, ticks, choose.as_ptr(), choose.len(), reply)
    })
    .1
}

fn c_same(one: *const Grants, other: *const Grants) -> Result<Value, Value> {
    reply(|reply| unsafe { signed_kit_is_same_grants(one, other, reply) }).1
}

fn decode(text: &Value) -> Vec<u8> {
    URL_SAFE_NO_PAD.decode(text.as_str().unwrap()).unwrap()
}

/// The recorded device signed exactly the bytes that come out here, and its answer has exactly these members.
#[test]
fn every_recorded_answer_comes_out_again() {
    let mut forms = [0, 0];
    for (name, case) in cases() {
        let signed = &case["signed"];
        if signed.is_null() {
            continue;
        }
        let served = card(&case).to_string();
        let params = &case["answer"]["params"];
        let (options, says) = c_options(served.as_bytes());
        let choice = params["choiceId"].as_str().unwrap();
        let has_its_own = (says.unwrap().as_array().unwrap().iter())
            .any(|its| its["behind"] == choice && its["only_no"].is_null());
        let ticks = match case.get("picked_grants") {
            Some(asked) => {
                let picked = asked["reply"]["result"].to_string();
                let ticked = ticked(&asked["params"]);
                let (ticks, says) = c_ticks(picked.as_bytes(), served.as_bytes(), &ticked);
                assert!(!says.unwrap().as_array().unwrap().is_empty());
                ticks
            }
            None => ptr::null_mut(),
        };
        let public_key = decode(&signed["public_key_b64url"]);
        let key = PublicKey::new(&public_key).unwrap();
        let choose = choose(has_its_own.then_some(choice), &key, 10_000);
        assert_eq!(
            c_time(options, ticks, &choose),
            Ok(json!({"state": "open", "by": "phone"}))
        );
        let (prepared, says) = c_sign(options, ticks, &choose);
        // What was made ready doesn't need what it was made from.
        unsafe {
            signed_kit_free_grants(options);
            signed_kit_free_grants(ticks);
        }
        let bytes = STANDARD
            .decode(says.unwrap()["bytes"].as_str().unwrap())
            .unwrap();
        assert_eq!(bytes, decode(&signed["text_b64url"]), "{name}");
        let form = signed["form"].as_str().unwrap();
        let recorded = &params[form];
        let signature = match form {
            "grantSignatures" => &recorded[0]["signature_b64url"],
            _ => &recorded["signature_b64url"],
        };
        let answer = c_answer(
            prepared,
            &json!({
                "signature": STANDARD.encode(decode(signature)),
                "public_key": STANDARD.encode(&public_key), "client_features": [],
            }),
        );
        let answer = answer.unwrap()["to_the_card"]["answer"].clone();
        let answer: Value = serde_json::from_str(answer.as_str().unwrap()).unwrap();
        assert_eq!(answer, json!({form: recorded}), "{name}");
        unsafe { signed_kit_free_prepared(prepared) };
        forms[usize::from(form == "grantListSignature")] += 1;
        assert_eq!(ALIVE.get(), 0);
    }
    assert!(forms[0] >= 6 && forms[1] >= 1, "{forms:?}");
}

#[test]
fn the_words_and_the_facts_are_the_crates_own() {
    for (_, case) in cases() {
        let served = card(&case).to_string();
        if served == "null" {
            continue;
        }
        let raw: &RawValue = serde_json::from_str(&served).unwrap();
        let place = home(b"", &none_known());
        let (options, says) = c_options_at(served.as_bytes(), &place);
        let says = says.unwrap();
        let direct = choice_grants(raw, &Place::default());
        assert_eq!(says.as_array().unwrap().len(), direct.len());
        for (its, (id, grant)) in says.as_array().unwrap().iter().zip(direct) {
            let grant = grant.unwrap();
            assert_eq!(its["behind"], id);
            assert_eq!(
                its["grant"]["lines"].as_array().unwrap().len(),
                grant.lines().len()
            );
            for (line, own) in its["grant"]["lines"]
                .as_array()
                .unwrap()
                .iter()
                .zip(grant.lines())
            {
                assert_eq!(line["text"], own.text);
                assert_eq!(line["leaves_out"], json!(own.leaves_out));
            }
            assert_eq!(its["grant"]["permission"], grant.permission().say());
            assert_eq!(its["grant"]["lasts"], json!({"until_revoked": {}}));
            assert_eq!(its["grant"]["takes_a_tap"], grant.takes_a_tap());
        }
        unsafe { signed_kit_free_grants(options) };
    }
    assert_eq!(ALIVE.get(), 0);
}

/// The computer's word alone never lets a tap sign: in these cards it says so also for a permission that isn't an everyday one.
#[test]
fn a_tap_is_enough_only_for_what_the_crate_calls_everyday() {
    let mut says_yes = 0;
    for (name, case) in cases() {
        let mut card = card(&case).clone();
        let Some(options) = card["options"].as_array_mut() else {
            continue;
        };
        for option in options
            .iter_mut()
            .filter(|option| option["grant"].is_object())
        {
            option["grant"]["signing"] = json!("tap");
        }
        let served = card.to_string();
        let raw: &RawValue = serde_json::from_str(&served).unwrap();
        let (options, says) = c_options(served.as_bytes());
        for (its, (_, grant)) in says
            .unwrap()
            .as_array()
            .unwrap()
            .iter()
            .zip(choice_grants(raw, &Place::default()))
        {
            let Ok(grant) = grant else { continue };
            assert_eq!(its["grant"]["takes_a_tap"], grant.takes_a_tap(), "{name}");
            says_yes += usize::from(grant.takes_a_tap());
        }
        unsafe { signed_kit_free_grants(options) };
    }
    assert!(says_yes >= 1);
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn a_choice_or_a_reply_cut_or_changed_is_an_error_and_never_a_panic() {
    let key = PublicKey::new(&public_key()).unwrap();
    for (_, case) in cases() {
        let (served, asked) = (card(&case).to_string(), case.get("picked_grants"));
        if served == "null" {
            continue;
        }
        let picked = asked.map(|asked| asked["reply"]["result"].to_string());
        let ticks_of = |served: &[u8], picked: &[u8]| {
            let (ticks, says) = c_ticks(picked, served, &ticked(&asked.unwrap()["params"]));
            unsafe { signed_kit_free_grants(ticks) };
            says
        };
        for number in 0..200 {
            let cut = &served.as_bytes()[..served.len() * number / 200];
            assert_eq!(c_options(cut).1, Err(json!({"not_json": {}})));
            let mut changed = served.clone().into_bytes();
            let at = changed.len() * number / 200;
            changed[at] = b"0Aa9-_"[number % 6];
            let (options, says) = c_options(&changed);
            for its in says.iter().flat_map(|says| says.as_array().unwrap()) {
                let option = its["behind"].as_str();
                let (prepared, says) = c_sign(options, ptr::null(), &choose(option, &key, 10_000));
                assert!(its["only_no"].is_null() || says.is_err());
                unsafe { signed_kit_free_prepared(prepared) };
            }
            unsafe { signed_kit_free_grants(options) };
            if let Some(picked) = &picked {
                let cut = &picked.as_bytes()[..picked.len() * number / 200];
                assert_eq!(
                    ticks_of(served.as_bytes(), cut),
                    Err(json!({"not_json": {}}))
                );
                let mut other = picked.clone().into_bytes();
                let at = other.len() * number / 200;
                other[at] = b"0Aa9-_"[number % 6];
                let _ = ticks_of(served.as_bytes(), &other);
                let _ = ticks_of(&changed, picked.as_bytes());
            }
        }
        assert_eq!(ALIVE.get(), 0);
    }
}

pub(super) fn case(name: &str) -> Value {
    sample("option-grant-v1/phone.json")[name].clone()
}

/// A reply for two ticks isn't one for a single tick, and an option that can't be read is never signed as if it had nothing.
#[test]
fn what_does_not_fit_is_refused_with_its_reason() {
    let section = case("section");
    let (served, asked) = (card(&section).to_string(), &section["picked_grants"]);
    let picked = asked["reply"]["result"].to_string();
    let one = json!({
        "sections": [{"key": "gmail", "options": ["cedar"]}], "place": place(),
    });
    let refused = c_ticks(picked.as_bytes(), served.as_bytes(), &one).1;
    let why = json!({"only_no": {"why": {"contradiction": {"part": "holder"}}}});
    assert_eq!(refused, Err(why));
    let twice = json!({
        "sections": [{"key": "gmail", "options": ["cedar"]}, {"key": "gmail", "options": []}],
        "place": place(),
    });
    let refused = c_ticks(picked.as_bytes(), served.as_bytes(), &twice).1;
    assert_eq!(refused, Err(json!({"bad_request": {"part": "sections"}})));

    let key = PublicKey::new(&public_key()).unwrap();
    let mut served = card(&case("option")).clone();
    let (good, _) = c_options(served.to_string().as_bytes());
    served["options"][1]["once"] = json!(true);
    let (options, says) = c_options(served.to_string().as_bytes());
    assert_eq!(
        says.unwrap()[0],
        json!({"behind": "always_exact", "grant": null, "only_no": {"contradiction": {"part": "once"}}})
    );
    let its = choose(Some("always_exact"), &key, 10_000);
    let why = Err(json!({"only_no": {"why": {"contradiction": {"part": "once"}}}}));
    assert_eq!(c_sign(options, ptr::null(), &its).1, why);
    assert_eq!(c_time(options, ptr::null(), &its), why);
    let without = choose(Some("send"), &key, 10_000);
    let no_option = Err(json!({"bad_request": {"part": "option"}}));
    assert_eq!(c_sign(good, ptr::null(), &without).1, no_option);
    let nothing = choose(None, &key, 10_000);
    let not_offered = Err(json!({"not_offered": {"nothing_on": null}}));
    assert_eq!(c_sign(good, ptr::null(), &nothing).1, not_offered);
    let over = choose(Some("always_exact"), &key, 700_000);
    assert_eq!(
        c_sign(good, ptr::null(), &over).1,
        Err(json!({"time": {"state": "delivery_over"}}))
    );
    assert_eq!(c_same(good, good), Ok(json!(true)));
    assert_eq!(c_same(good, options), Ok(json!(false)));
    unsafe {
        signed_kit_free_grants(good);
        signed_kit_free_grants(options);
        signed_kit_free_grants(ptr::null_mut());
    }
    let nothing = |part: &str| Err(json!({"bad_request": {"part": part}}));
    assert_eq!(c_same(ptr::null(), ptr::null()), nothing("grants"));
    assert_eq!(c_sign(ptr::null(), ptr::null(), &its).1, nothing("option"));
    assert_eq!(
        c_sign(ptr::null(), ptr::null(), &json!({})).1,
        nothing("request")
    );
    assert_eq!(ALIVE.get(), 0);
}

#[test]
fn another_permission_is_not_the_same() {
    let read = |name: &str| c_options(card(&case(name)).to_string().as_bytes()).0;
    let (one, again, other) = (read("option"), read("option"), read("option_that_replaces"));
    assert_eq!(c_same(one, again), Ok(json!(true)));
    assert_eq!(c_same(one, other), Ok(json!(false)));
    for grants in [one, again, other] {
        unsafe { signed_kit_free_grants(grants) };
    }
    assert_eq!(ALIVE.get(), 0);
}
