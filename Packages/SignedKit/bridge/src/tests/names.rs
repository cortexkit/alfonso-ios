//! The two ways in which the app says who knows a Fonso.

use super::choices::{c_options_at, c_sign, c_ticks, card, case, cases, choose, ticked};
use super::*;

const ID: &str = "agent-cedar";

/// Everything in `says` that isn't about whether a name needs its id, or a sentence with a name in it.
fn without_judgement(says: &mut Value) {
    match says {
        Value::Object(members) => {
            members.remove("needs_id");
            members.remove("lines");
            members.values_mut().for_each(without_judgement);
        }
        Value::Array(entries) => entries.iter_mut().for_each(without_judgement),
        _ => {}
    }
}

/// The app's way reads a card twice, and what is signed comes from the first reading. Both give the same bytes for every choice of
/// every recorded card, and say the same of it, also who has given a name.
#[test]
fn both_readings_of_a_card_are_of_the_same_bytes() {
    let (_, compared) = for_each_card(|card, now_ms| {
        let (first, again) = (
            home(card.as_bytes(), &none_known()),
            home(card.as_bytes(), &json!("judged_by_app")),
        );
        let raw: &RawValue = serde_json::from_str(card).unwrap();
        let ((one, says), (other, other_says)) = (
            c_read(card.as_bytes(), &first),
            c_read(card.as_bytes(), &again),
        );
        let (Ok(mut says), Ok(mut other_says)) = (says, other_says) else {
            return 0;
        };
        let choices = says["choices"].as_array().unwrap().clone();
        without_judgement(&mut says);
        without_judgement(&mut other_says);
        assert_eq!(says, other_says);
        // The second reading itself, which only says something and is thrown away.
        let place = place_at_home(card);
        let Reading::Here(direct) = read(raw, &place) else {
            panic!("it was read before");
        };
        let found = crate::fonsos::on_card(direct.facts()).into_iter();
        let place = crate::fonsos::named_as_found(&place, found);
        let Reading::Here(second) = read(raw, &place) else {
            panic!("it was read before");
        };
        let public = PublicKey::new(&public_key()).unwrap();
        let pairing = Pairing::new(&"1".repeat(32)).unwrap();
        let session = Session::new(
            &"01".repeat(32),
            Pairing::new(&"2".repeat(32)).unwrap(),
            "a:3",
        );
        let mut compared = 0;
        for choice in choices {
            let id = choice["id"].as_str().unwrap();
            let by = SignsAs {
                key: public.fingerprint(),
                pairing: Some(&pairing),
                session: session.as_ref(),
            };
            let now = Now {
                ms: now_ms,
                by: Clock::Computer,
            };
            let made = |handle| {
                let (prepared, says) = c_prepare(handle, &yes(id, now_ms));
                unsafe { signed_kit_free_prepared(prepared) };
                says
            };
            let (first, app) = (made(one), made(other));
            assert_eq!(first, app);
            let Ok(first) = first else { continue };
            let second = second.prepare(id, by, now).unwrap();
            assert_eq!(first["bytes"], STANDARD.encode(second.bytes()));
            compared += 1;
        }
        unsafe {
            signed_kit_free_card(one);
            signed_kit_free_card(other);
        }
        compared
    });
    assert!(compared >= 100, "{compared}");
}

/// The same for what stands behind options and ticks, where the names are in sentences.
#[test]
fn both_readings_of_a_choice_are_of_the_same_bytes() {
    let mut compared = 0;
    for (name, case) in cases() {
        let served = card(&case).to_string();
        if served == "null" {
            continue;
        }
        let key = PublicKey::new(&public_key()).unwrap();
        let mut made = Vec::new();
        for fonsos in [none_known(), json!("judged_by_app")] {
            let place = home(b"", &fonsos);
            let (options, says) = c_options_at(served.as_bytes(), &place);
            let mut says = says.unwrap();
            let own = says.as_array().unwrap().first().cloned();
            let own = own.and_then(|its| Some(its["behind"].as_str()?.to_owned()));
            let ticks = case.get("picked_grants").map_or(ptr::null_mut(), |asked| {
                let mut ticked = ticked(&asked["params"]);
                ticked["place"] = serde_json::from_str(&place).unwrap();
                let picked = asked["reply"]["result"].to_string();
                c_ticks(picked.as_bytes(), served.as_bytes(), &ticked).0
            });
            let yes = choose(own.as_deref(), &key, 10_000);
            let (prepared, bytes) = c_sign(options, ticks, &yes);
            unsafe {
                signed_kit_free_prepared(prepared);
                signed_kit_free_grants(options);
                signed_kit_free_grants(ticks);
            }
            without_judgement(&mut says);
            made.push((says, bytes));
        }
        compared += usize::from(made[0].1.is_ok());
        assert_eq!(made[0], made[1], "{name}");
    }
    assert!(compared >= 4, "{compared}");
    assert_eq!(ALIVE.get(), 0);
}

fn holder_and_line(card: &Value, fonsos: &Value) -> (Value, String) {
    let (options, says) = c_options_at(card.to_string().as_bytes(), &home(b"", fonsos));
    unsafe { signed_kit_free_grants(options) };
    let grant = says.unwrap()[0]["grant"].clone();
    let holder = grant["permission"]["rows"][0]["holder"]["fonso"]["name"].clone();
    let line = grant["lines"][0]["text"].as_str().unwrap().to_owned();
    (holder, line)
}

/// A card keeps its words for the app's way. An empty list of known Fonsos isn't that way: then nobody is known.
#[test]
fn an_empty_list_is_not_the_apps_way() {
    let served = card(&case("option")).clone();
    let (holder, line) = holder_and_line(&served, &json!("judged_by_app"));
    assert_eq!(
        (&holder["id"], &holder["needs_id"]),
        (&json!(ID), &json!(false))
    );
    assert_ne!(holder["named_by"], "this phone");
    assert!(line.starts_with("Cedar may "), "{line}");
    let (holder, line) = holder_and_line(&served, &none_known());
    assert_eq!(holder["needs_id"], true);
    assert!(line.starts_with("Cedar ‹agent-cedar› may "), "{line}");
}

/// What the computer has drawn beside a signed record changes neither the sentence nor whether it can be allowed. The names in it are
/// looked at, and none of its words.
#[test]
fn another_drawing_of_the_same_bytes_changes_nothing() {
    let served = card(&case("option")).clone();
    let before = holder_and_line(&served, &json!("judged_by_app"));
    let mut other = served.clone();
    let drawn = &mut other["options"][1]["grant"]["card"];
    drawn["title"] = json!("Allow nothing?");
    drawn["decision"] = json!("install");
    drawn["rows"][0]["resource"] = json!({"key": "*", "label": "everybody"});
    drawn["rows"][0]["sends"] = json!(["Read the weather"]);
    assert_ne!(served, other);
    assert_eq!(holder_and_line(&other, &json!("judged_by_app")), before);
    assert_eq!(ALIVE.get(), 0);
}
