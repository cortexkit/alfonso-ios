use std::{fs, hint::black_box, time::Instant};

use base64::engine::general_purpose::URL_SAFE_NO_PAD;

use super::*;

fn app() -> Value {
    json!({"languages": ["en"], "device": "iphone", "check": "face_id", "computers": {},
        "fonsos": {}, "projects": {}, "workspaces": {}, "providers": {}, "saved": {}})
}

fn facts(names: &Value) -> Vec<u8> {
    serde_json::to_vec(&json!({"names": names, "app": app()})).unwrap()
}

fn said(card: &[u8], facts: &[u8]) -> Value {
    c_reply(|reply| unsafe {
        glance::rules_glance(
            card.as_ptr(),
            card.len(),
            facts.as_ptr(),
            facts.len(),
            reply,
        )
    })
}

#[test]
fn broken_card_bytes_get_the_same_words_as_an_unreadable_json_value() {
    let input = facts(&wire_names(&names(None)));
    let unreadable = said(b"null", &input);
    assert_eq!(said(b"not JSON", &input), unreadable);
    assert!(unreadable["ok"]["line"]["app"].is_object());
    assert_eq!(unreadable["ok"]["asker"], json!({"approval_needed": {}}));
    assert!(unreadable["ok"]["expires_at_ms"].is_null());
}

fn fixture_paths(folder: &Path, paths: &mut Vec<std::path::PathBuf>) {
    for path in fs::read_dir(folder).unwrap().map(|one| one.unwrap().path()) {
        if path.is_dir() {
            fixture_paths(&path, paths);
        } else if path.extension().is_some_and(|ext| ext == "json") {
            paths.push(path);
        }
    }
}

fn fixture_cards(path: &str, value: &Value, cards: &mut Vec<(String, Value)>) {
    match value {
        Value::Object(object) => {
            if value["elicitationId"].is_string()
                && value["options"].is_array()
                && value["state"].as_str().unwrap_or("pending") == "pending"
            {
                cards.push((path.to_owned(), value.clone()));
            }
            let sorted: BTreeSet<_> = object.keys().collect();
            for key in sorted {
                fixture_cards(&format!("{path}/{key}"), &object[key], cards);
            }
        }
        Value::Array(values) => {
            for (index, value) in values.iter().enumerate() {
                fixture_cards(&format!("{path}/{index}"), value, cards);
            }
        }
        _ => {}
    }
}

fn recorded() -> Vec<(String, Value)> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../AlfonsoTests/Fixtures");
    let mut paths = Vec::new();
    fixture_paths(&root, &mut paths);
    paths.sort();
    let mut cards = Vec::new();
    for path in paths {
        let name = path.strip_prefix(&root).unwrap().to_string_lossy();
        if let Ok(value) = serde_json::from_slice(&fs::read(path.as_path()).unwrap()) {
            fixture_cards(&name, &value, &mut cards);
        }
    }
    let mut seen = BTreeSet::new();
    cards.retain(|(_, card)| seen.insert(card.to_string()));
    cards
}

fn fixture_vault(value: &Value) -> Option<String> {
    match value {
        Value::Object(object) => {
            let sorted: BTreeSet<_> = object.keys().collect();
            sorted.into_iter().find_map(|key| {
                if key.ends_with("statement_b64url")
                    && let Some(text) = object[key].as_str()
                    && let Ok(bytes) = URL_SAFE_NO_PAD.decode(text)
                    && let Ok(val) = serde_json::from_slice::<Value>(&bytes)
                {
                    for field in ["asking_member_id", "member_id", "computer"] {
                        if let Some(id) = val[field].as_str() {
                            return Some(id.to_owned());
                        }
                    }
                }
                fixture_vault(&object[key])
            })
        }
        Value::Array(values) => values.iter().find_map(fixture_vault),
        _ => None,
    }
}

#[test]
#[ignore = "manual release-mode measurement"]
fn glance_cost_for_fifty_recorded_cards() {
    let all = recorded();
    let cards: Vec<_> = (0..50)
        .map(|index| &all[index * all.len() / 50].1)
        .map(|card| {
            let input = facts(&wire_names(&names(fixture_vault(card).as_deref())));
            (card.to_string(), input)
        })
        .collect();
    let passes = 100;
    let start = Instant::now();
    for _ in 0..passes {
        for (card, facts) in &cards {
            black_box(said(black_box(card.as_bytes()), black_box(facts)));
        }
    }
    println!(
        "{:.3} ms per 50 recorded cards",
        start.elapsed().as_secs_f64() * 1_000.0 / f64::from(passes)
    );
}
