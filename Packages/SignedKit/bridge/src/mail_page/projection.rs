//! What the app does and draws. The facts carry the keys; the words carry all the sentences.

use mail_page::{
    Do, Page,
    facts::{Field, Source},
    page::{Button, ListPage, PickPage, Press, RulePage, UnassignPage},
    wire::Operation,
    words::{
        self as mail_words, FieldWords, Line, ListWords, PageWords, PickWords, RuleWords, Tone,
        UnassignWords,
    },
};
use sentences::{Language, Sentence};
use serde_json::{Value, json};

use crate::say::{Say, words};

use super::keys::{Key, Keys};

words! {
    Tone { Quiet => "quiet", Warning => "warning", Stopped => "stopped", }
    Field { From => "from", Subject => "subject", }
    Source { Gmail => "gmail", AppleMail => "apple_mail", }
    Press {
        AssignAddress => "assign_address", Open => "open", Assign => "assign", LimitAndAssign => "limit_and_assign",
        Move => "move", Save => "save", AskUnassign => "ask_unassign", Unassign => "unassign", Cancel => "cancel",
        SignIn => "sign_in", ConnectGmail => "connect_gmail", OpenGmail => "open_gmail", Checked => "checked",
        ConnectAccount => "connect_account", WhatCounts => "what_counts", CheckAgain => "check_again", TryAgain => "try_again",
    }
}

impl Say for Line {
    fn say(&self) -> Value {
        let Self { text, tone } = self;
        json!({"text": text.say(), "tone": tone.say()})
    }
}

// Facts and words come from the same page. Refuse rather than drop a row or button if their shapes ever disagree.
fn together<'a, A, B>(a: &'a [A], b: &'a [B]) -> impl Iterator<Item = (&'a A, &'a B)> {
    assert_eq!(a.len(), b.len(), "mail facts and words disagree");
    a.iter().zip(b)
}

fn optional_pair<A, B>(fact: Option<A>, words: Option<B>) -> Option<(A, B)> {
    assert_eq!(
        fact.is_some(),
        words.is_some(),
        "mail facts and words disagree"
    );
    fact.zip(words)
}

fn button(
    keys: &mut Keys,
    button: &Button,
    label: Option<&Sentence>,
    spoken: Option<&Sentence>,
) -> Value {
    let Button {
        key,
        press,
        works,
        waits,
        checks,
    } = button;
    json!({
        "number": keys.number(Key::Button(key.clone())), "press": press.say(), "label": label.map(Say::say),
        "works": works, "waits": waits, "checks": checks, "spoken": spoken.map(Say::say),
    })
}

fn maybe_button(
    keys: &mut Keys,
    fact: Option<&Button>,
    label: Option<&Sentence>,
    spoken: Option<&Sentence>,
) -> Option<Value> {
    optional_pair(fact, label).map(|(fact, label)| button(keys, fact, Some(label), spoken))
}

fn buttons(keys: &mut Keys, facts: &[Button], labels: &[Sentence]) -> Vec<Value> {
    together(facts, labels)
        .map(|(fact, label)| button(keys, fact, Some(label), None))
        .collect()
}

pub(super) fn page(page: &Page, says: &PageWords, keys: &mut Keys, language: Language) -> Value {
    match (page, says) {
        (Page::List(page), PageWords::List(says)) => json!({"list": list(page, says, keys)}),
        (Page::Pick(page), PageWords::Pick(says)) => json!({"pick": pick(page, says, keys)}),
        (Page::Rule(page), PageWords::Rule(says)) => {
            json!({"rule": rule(page, says, keys, language)})
        }
        (Page::Unassign(page), PageWords::Unassign(says)) => {
            json!({"unassign": unassign(page, says, keys)})
        }
        _ => panic!("mail page and words disagree"),
    }
}

fn list(page: &ListPage, says: &ListWords, keys: &mut Keys) -> Value {
    let ListWords {
        title,
        told,
        limit,
        reading,
        note,
        full,
        rows,
        empty,
        check_again,
        try_again,
        assign,
    } = says;
    let rows: Vec<_> = together(page.rows.as_deref().unwrap_or_default(), rows).map(|(row, says)| {
        let mail_words::AssignedWords { address, lines, actions } = says;
        json!({
            "assignment_id": row.assignment.key.assignment_id, "address": address.say(),
            "source": row.assignment.mailbox.source.say(), "lines": lines.say(),
            "open": button(keys, &row.open, None, None), "actions": buttons(keys, &row.actions, actions),
        })
    }).collect();
    json!({
        "title": title.say(), "told": told.say(), "limit": limit.say(), "reading": reading.say(), "note": note.say(),
        "full": full.say(), "rows": rows, "empty": empty.say(),
        "check_again": maybe_button(keys, page.check_again.as_ref(), check_again.as_ref(), None),
        "try_again": maybe_button(keys, page.try_again.as_ref(), try_again.as_ref(), None),
        "assign": button(keys, &page.assign, Some(assign), None),
    })
}

fn pick(page: &PickPage, says: &PickWords, keys: &mut Keys) -> Value {
    let PickWords {
        title,
        search,
        rows,
        no_match,
        below,
        connect,
        add_there,
    } = says;
    let rows: Vec<_> = together(&page.rows, rows).map(|(row, says)| {
        let mail_words::PickRowWords { address, line } = says;
        json!({
            "number": keys.number(Key::Address(row.key.clone())), "address": address.say(), "line": line.say(),
            "can_pick": row.why_not.is_none(), "source": row.mailbox.source.say(),
        })
    }).collect();
    json!({
        "title": title.say(), "query": page.query.as_str(), "search": search.say(), "rows": rows,
        "no_match": no_match.say(), "below": below.say(), "connect": button(keys, &page.connect, Some(connect), None),
        "add_there": add_there.say(),
    })
}

fn rule(page: &RulePage, says: &RuleWords, keys: &mut Keys, language: Language) -> Value {
    let RuleWords {
        title,
        address,
        not_counted,
        status,
        actions,
        moves_from,
        limit,
        receiving,
        what_counts,
        from,
        add_address,
        remove_addresses,
        subject,
        add_rule,
        missing,
        means,
        below,
        note,
        check_again,
        main,
        scroll,
        verify,
        unassign,
    } = says;
    let from = optional_pair(page.from.as_ref(), from.as_ref()).map(|(from, FieldWords { label, issue, remove })| {
        let addresses: Vec<_> = together(&from.addresses, remove_addresses).map(|(address, remove)| json!({
            "address": address.as_str(), "label": mail_words::address(language, address).say(), "remove": remove.say(),
        })).collect();
        json!({
            "addresses": addresses, "typed": from.typed.as_str(), "label": label.say(), "placeholder": add_address.say(),
            "issue": issue.say(), "remove": remove.say(),
        })
    });
    let subject = optional_pair(page.subject.as_ref(), subject.as_ref()).map(|(subject, FieldWords { label, issue, remove })| json!({
        "typed": subject.typed.as_str(), "label": label.say(), "issue": issue.say(), "remove": remove.say(),
    }));
    let missing: Vec<_> = together(&page.missing, missing)
        .map(|(field, label)| json!({"field": field.say(), "label": label.say()}))
        .collect();
    json!({
        "title": title.say(), "address": address.say(), "source": page.mailbox.source.say(), "is_new": page.is_new,
        "not_counted": not_counted.say(), "status": status.say(),
        "actions": buttons(keys, &page.actions, actions), "moves_from": moves_from.say(),
        "limit": limit.as_ref().map(|(bold, text)| json!({"bold": bold.say(), "text": text.say()})),
        "boxes": page.boxes.map(|key| keys.number(Key::Boxes(key))),
        "receiving": receiving.say(), "what_counts": button(keys, &page.what_counts, Some(what_counts), None),
        "edits": page.edits, "from": from, "subject": subject, "add_rule": add_rule.say(), "missing": missing,
        "means": means.say(), "below": below.say(), "note": note.say(),
        "check_again": maybe_button(keys, page.check_again.as_ref(), check_again.as_ref(), None),
        "main": maybe_button(keys, page.main.as_ref(), main.as_ref(), verify.as_ref()), "scroll": scroll.say(),
        "unassign": maybe_button(keys, page.unassign.as_ref(), unassign.as_ref(), None),
    })
}

fn unassign(page: &UnassignPage, says: &UnassignWords, keys: &mut Keys) -> Value {
    let UnassignWords {
        title,
        texts,
        not_counted,
        note,
        check_again,
        unassign,
        cancel,
    } = says;
    json!({
        "title": title.say(), "source": page.mailbox.source.say(), "texts": texts.say(), "not_counted": not_counted.say(), "note": note.say(),
        "check_again": maybe_button(keys, page.check_again.as_ref(), check_again.as_ref(), None),
        "unassign": maybe_button(keys, page.unassign.as_ref(), unassign.as_ref(), None),
        "cancel": button(keys, &page.cancel, Some(cancel), None),
    })
}

pub(super) fn order(order: Do) -> Value {
    match order {
        Do::Ask {
            number,
            computer,
            operation:
                Operation {
                    part,
                    name: operation,
                },
            body,
            checks,
        } => {
            json!({"ask": {"number": number, "computer": computer, "part": part, "operation": operation, "body": body, "checks": checks}})
        }
        Do::Watch {
            number,
            computer,
            operation:
                Operation {
                    part,
                    name: operation,
                },
            body,
        } => {
            json!({"watch": {"number": number, "computer": computer, "part": part, "operation": operation, "body": body}})
        }
        Do::Unwatch { number } => json!({"unwatch": {"number": number}}),
        Do::Keep(text) => json!({"keep": {"text": text}}),
        Do::Forget => json!({"forget": {}}),
        Do::OpenGmail { address } => json!({"open_gmail": {"address": address.as_str()}}),
        Do::OpenSignIns {
            computer,
            credential,
        } => json!({"open_sign_ins": {
            "computer": computer, "credential": credential.as_ref().map(|one| one.as_str()),
        }}),
        Do::OpenHelp => json!({"open_help": {}}),
        Do::Close => json!({"close": {}}),
    }
}
