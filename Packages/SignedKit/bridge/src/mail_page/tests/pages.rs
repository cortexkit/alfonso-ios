//! Replay the scenarios of the crate's English golden pages through the C boundary, resolving taps from the displayed page.

use std::fmt::Write as _;

use chrono::{TimeZone as _, Utc};

use super::{Core, Value, json, number};

const TAPES: &str = include_str!("../../../fixtures/mail-page-pages/tapes.json");
const IPHONE: &str = include_str!("../../../fixtures/mail-page-pages/iphone.txt");

fn items(value: &Value) -> &[Value] {
    value.as_array().unwrap()
}

fn word(value: &Value) -> &str {
    value.as_str().unwrap()
}

fn at(value: &Value) -> usize {
    value.as_u64().unwrap().try_into().unwrap()
}

fn page_buttons(page: &Value) -> Vec<&Value> {
    if let Some(page) = page.get("list") {
        items(&page["rows"])
            .iter()
            .flat_map(|row| [&row["open"]].into_iter().chain(items(&row["actions"])))
            .chain([&page["check_again"], &page["try_again"], &page["assign"]])
            .filter(|button| !button.is_null())
            .collect()
    } else if let Some(page) = page.get("pick") {
        vec![&page["connect"]]
    } else if let Some(page) = page.get("rule") {
        items(&page["actions"])
            .iter()
            .chain([
                &page["check_again"],
                &page["what_counts"],
                &page["main"],
                &page["unassign"],
            ])
            .filter(|button| !button.is_null())
            .collect()
    } else {
        let page = &page["unassign"];
        [&page["check_again"], &page["unassign"], &page["cancel"]]
            .into_iter()
            .filter(|button| !button.is_null())
            .collect()
    }
}

fn event(recorded: &Value, page: &Value) -> Value {
    if let Some(index) = recorded.get("button_at") {
        json!({"pressed": {"button": number(page_buttons(page)[at(index)])}})
    } else if let Some(index) = recorded.get("address_at") {
        json!({"picked": {"address": number(&page["pick"]["rows"][at(index)])}})
    } else if recorded.get("end_of_boxes").is_some() {
        let boxes = page["rule"]["boxes"].as_u64().unwrap();
        json!({"saw_end": {"boxes": boxes}})
    } else {
        recorded.clone()
    }
}

fn sentence(value: &Value, wall: i64) -> String {
    items(&value["pieces"])
        .iter()
        .map(|piece| {
            let (kind, fields) = piece.as_object().unwrap().iter().next().unwrap();
            match kind.as_str() {
                "words" | "name" | "quote" => word(&fields["text"]).to_owned(),
                "count" => fields["count"].as_u64().unwrap().to_string(),
                "time" => {
                    let moment = Utc
                        .timestamp_millis_opt(fields["at"].as_i64().unwrap())
                        .unwrap();
                    let now = Utc.timestamp_millis_opt(wall).unwrap();
                    let form =
                        if fields["form"] == "clock" || moment.date_naive() == now.date_naive() {
                            "%H:%M"
                        } else {
                            "%-d %b, %H:%M"
                        };
                    moment.format(form).to_string()
                }
                _ => panic!("unexpected sentence piece in the Mail golden pages"),
            }
        })
        .collect()
}

// Match the layout of the crate's text recording, including the marks for disabled, busy and verifying buttons.
fn reads(page: &Value, wall: i64) -> Vec<String> {
    let text = |value: &Value| sentence(value, wall);
    let maybe = |value: &Value| (!value.is_null()).then(|| text(value));
    let button = |value: &Value| {
        let (left, right) = if value["works"] == true {
            ('[', ']')
        } else {
            ('(', ')')
        };
        let checks = if value["checks"] == true { " ✓" } else { "" };
        let waits = if value["waits"] == true { " …" } else { "" };
        format!("{left}{}{checks}{waits}{right}", text(&value["label"]))
    };
    let maybe_button = |value: &Value| (!value.is_null()).then(|| button(value));
    let line = |value: &Value| {
        let mark = match word(&value["tone"]) {
            "quiet" => "",
            "warning" => "! ",
            "stopped" => "!! ",
            _ => panic!("unknown tone"),
        };
        format!("{mark}{}", text(&value["text"]))
    };
    let heading = |value: &Value| {
        [&value["title"], &value["line"]]
            .into_iter()
            .filter_map(maybe)
            .map(|line| format!("! {line}"))
            .collect::<Vec<_>>()
    };
    let mut out = Vec::new();
    if let Some(page) = page.get("list") {
        out.push(text(&page["title"]));
        out.extend(maybe(&page["told"]));
        out.extend(maybe(&page["limit"]).map(|text| format!("! {text}")));
        out.extend(
            ["reading", "note"]
                .into_iter()
                .filter_map(|field| maybe(&page[field])),
        );
        out.extend(maybe_button(&page["check_again"]));
        for row in items(&page["rows"]) {
            assert!(row["open"]["label"].is_null());
            let arrow = if row["open"]["works"] == true {
                " >"
            } else {
                ""
            };
            out.push(format!("- {}{arrow}", text(&row["address"])));
            out.extend(
                items(&row["lines"])
                    .iter()
                    .map(|one| format!("  {}", line(one))),
            );
            out.extend(
                items(&row["actions"])
                    .iter()
                    .map(|one| format!("  {}", button(one))),
            );
        }
        out.extend(
            ["empty", "full"]
                .into_iter()
                .filter_map(|field| maybe(&page[field])),
        );
        out.extend(maybe_button(&page["try_again"]));
        out.push(button(&page["assign"]));
    } else if let Some(page) = page.get("pick") {
        out.push(text(&page["title"]));
        let query = word(&page["query"]);
        let search = if query.is_empty() {
            text(&page["search"])
        } else {
            query.to_owned()
        };
        out.push(format!("search: {search}"));
        for row in items(&page["rows"]) {
            let arrow = if row["can_pick"] == true { " >" } else { "" };
            out.push(format!("- {}{arrow}", text(&row["address"])));
            out.extend(maybe(&row["line"]).map(|line| format!("  {line}")));
        }
        out.extend(maybe(&page["no_match"]));
        out.extend(items(&page["below"]).iter().map(text));
        out.push(button(&page["connect"]));
        out.extend(maybe(&page["add_there"]));
    } else if let Some(page) = page.get("rule") {
        out.extend([text(&page["title"]), text(&page["address"])]);
        out.extend(heading(&page["not_counted"]));
        out.extend(items(&page["status"]).iter().map(line));
        out.extend(items(&page["actions"]).iter().map(button));
        out.extend(maybe(&page["moves_from"]).map(|sentence| format!("| {sentence}")));
        let limit = &page["limit"];
        if !limit.is_null() {
            out.push(format!("| *{}*", text(&limit["bold"])));
            out.push(format!("| {}", text(&limit["text"])));
        }
        out.push(format!(
            "{} [{}]",
            text(&page["receiving"]),
            text(&page["what_counts"]["label"])
        ));
        let from = &page["from"];
        if !from.is_null() {
            let addresses: String = items(&from["addresses"])
                .iter()
                .map(|one| format!("({} x) ", word(&one["address"])))
                .collect();
            let typed = word(&from["typed"]);
            let field = if typed.is_empty() {
                text(&from["placeholder"])
            } else {
                typed.to_owned()
            };
            out.push(format!("{}: {addresses}{field}", text(&from["label"])));
            out.extend(maybe(&from["issue"]).map(|issue| format!("  ! {issue}")));
        }
        let subject = &page["subject"];
        if !subject.is_null() {
            out.push(format!(
                "{}: {}",
                text(&subject["label"]),
                word(&subject["typed"])
            ));
            out.extend(maybe(&subject["issue"]).map(|issue| format!("  ! {issue}")));
        }
        if let Some(add) = maybe(&page["add_rule"]) {
            let choices: Vec<_> = items(&page["missing"])
                .iter()
                .map(|one| text(&one["label"]))
                .collect();
            out.push(format!("[{add}: {}]", choices.join(" / ")));
        }
        out.push(text(&page["means"]));
        out.extend(items(&page["below"]).iter().map(text));
        out.extend(maybe(&page["note"]));
        out.extend(
            ["check_again", "main", "unassign"]
                .into_iter()
                .filter_map(|field| maybe_button(&page[field])),
        );
    } else {
        let page = &page["unassign"];
        out.push(text(&page["title"]));
        out.extend(items(&page["texts"]).iter().map(text));
        out.extend(heading(&page["not_counted"]));
        out.extend(maybe(&page["note"]));
        out.extend(
            ["check_again", "unassign", "cancel"]
                .into_iter()
                .filter_map(|field| maybe_button(&page[field])),
        );
    }
    out
}

#[test]
fn all_english_golden_pages_cross_the_bridge() {
    let tapes: Value = serde_json::from_str(TAPES).unwrap();
    let mut shown = String::new();
    for case in items(&tapes["cases"]) {
        let mut core = Core::new();
        let mut wall = 0;
        for index in items(&case[1]) {
            let step = &tapes["steps"][at(index)];
            wall = step[1].as_i64().unwrap();
            core.event_at(
                event(&step[2], &core.turn["page"]),
                step[0].as_u64().unwrap(),
                wall,
            );
        }
        writeln!(shown, "{}", word(&case[0])).unwrap();
        for line in reads(&core.turn["page"], wall) {
            writeln!(shown, "    {line}").unwrap();
        }
        shown.push('\n');
    }
    assert_eq!(shown, IPHONE);
}
