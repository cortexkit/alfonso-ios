//! Project the phone's pages without changing the order or the words from the rules.

use std::collections::HashMap;

use all_computers::{Below, Brief, Notes, PartRow, Seen, Standing, Update, Which, words};
use sentences::Language;
use serde_json::{Value, json};

use crate::say::Say;

use words::{Heading, Says};

pub(super) fn pages(
    language: Language,
    all: &[Seen<'_>],
    notes: &HashMap<Which, Notes>,
    refused: &HashMap<String, Vec<String>>,
    round_goes_on: bool,
) -> Value {
    let title = words::heading(language, Heading::Updates).say();
    let row = words::for_computers(language, &all_computers::with_updates(all))
        .map(|below| json!({"title": title, "below": below.say()}));
    let computers: serde_json::Map<_, _> = all
        .iter()
        .map(|one| (one.id.to_owned(), computer(language, all, one)))
        .collect();
    let parts: Vec<_> = all_computers::updates(all)
        .iter()
        .map(|update| update_part(language, all, update, notes, refused))
        .collect();
    json!({
        "row": row,
        "computers": computers,
        "updates": {
            "title": title,
            "computers_heading": words::heading(language, Heading::YourComputers).say(),
            "news_heading": words::heading(language, Heading::WhatsNew).say(),
            "computers": all.iter().map(|one| update_computer(language, one)).collect::<Vec<_>>(),
            "parts": parts,
            "update_button": (!round_goes_on).then(|| super::round::update_button(language, all)).flatten(),
        },
    })
}

fn computer(language: Language, all: &[Seen<'_>], one: &Seen<'_>) -> Value {
    let parts = all_computers::parts(all, one.id);
    let title = words::part_name(&Which::CortexKit);
    let brief = all_computers::line(one).map(|brief| {
        let tone = match brief {
            Brief::NeedAttention(_) => "attention",
            Brief::Updates(_) => "updates",
        };
        json!({"tone": tone, "says": words::brief(language, &brief).say()})
    });
    let cortexkit = parts.version.map(|version| {
        let below = parts.below.map(|below| {
            let tone = match below {
                Below::NeedAttention(_) => "attention",
                Below::Older { .. } => "older",
            };
            json!({"tone": tone, "says": words::below(language, &below).say()})
        });
        json!({"title": title, "version": version, "below": below})
    });
    json!({
        "brief": brief,
        "cortexkit": cortexkit,
        "parts": {
            "title": title,
            "on": words::on_computer(language, one.id, one.name).say(),
            "line": words::line(language, &parts.line).say(),
            "groups": groups(language, &parts.rows),
        },
    })
}

fn groups(language: Language, rows: &[PartRow]) -> Vec<Value> {
    let groups: Vec<_> = rows.chunk_by(|a, b| a.group() == b.group()).collect();
    let has_headings = groups.len() > 1;
    groups.into_iter().map(|group| {
        let heading = group.first().filter(|_| has_headings)
            .map(|first| words::heading(language, first.group().into()));
        json!({"heading": heading.say(), "rows": group.iter().map(|row| part_row(language, row)).collect::<Vec<_>>()})
    }).collect()
}

fn part_row(language: Language, row: &PartRow) -> Value {
    let mut lines: Vec<_> = words::newest_on(language, row).into_iter().collect();
    if row.cell.not_running {
        lines.push(words::not_running(language));
    }
    let mut quotes = Vec::new();
    match words::says(language, &row.cell) {
        Some(Says::Ours(sentence)) => lines.push(sentence),
        Some(Says::Served(quote)) => quotes.push(quote),
        None => {}
    }
    json!({
        "id": row.which.id(),
        "name": row.name,
        "version": words::cell(language, &row.cell).say(),
        "is_strong": row.cell.standing == Standing::Behind,
        "needs_attention": row.cell.attention,
        "lines": lines.say(),
        "quotes": quotes.iter().map(|quote| quote.text()).collect::<Vec<_>>(),
    })
}

fn update_computer(language: Language, one: &Seen<'_>) -> Value {
    let offer = all_computers::offer(one);
    let quote = super::round::offer_quote(&offer);
    json!({
        "id": one.id,
        "name": words::computer(language, one.id, one.name).say(),
        "says": words::offer(language, &offer, one.id, one.name).say(),
        "quote": quote,
    })
}

fn update_part(
    language: Language,
    all: &[Seen<'_>],
    update: &Update,
    kept: &HashMap<Which, Notes>,
    refused: &HashMap<String, Vec<String>>,
) -> Value {
    let part = update.which.id();
    let notes = kept
        .get(&update.which)
        .filter(|notes| notes.belongs_to(update));
    let in_part = notes.and_then(Notes::notes_in).or(update.notes_in.as_ref());
    let comes_with = in_part
        .map(|which| json!({"part": which.id(), "says": words::notes_in(language, which).say()}));
    let ask_notes = if in_part.is_none() {
        let without: Vec<_> = refused
            .get(part)
            .into_iter()
            .flatten()
            .map(String::as_str)
            .collect();
        all_computers::ask_notes(all, &update.which, &without)
    } else {
        None
    };
    json!({
        "id": part,
        "name": update.name,
        "versions": words::versions(language, update).say(),
        "others": words::others(language, &update.others).say(),
        "comes_with": comes_with,
        "ask_notes": ask_notes,
        "notes": notes.map(|notes| release_notes(language, notes)),
    })
}

fn release_notes(language: Language, notes: &Notes) -> Value {
    let versions: Vec<_> = notes
        .versions()
        .iter()
        .map(|one| {
            json!({
                "version": one.version,
                "published_at_ms": one.published_at_ms,
                "text": one.text.text(),
                "is_cut": one.truncated,
            })
        })
        .collect();
    json!({"versions": versions, "older": words::older_notes(language, notes).say()})
}
