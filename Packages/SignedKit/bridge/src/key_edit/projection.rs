use key_edit::{
    Action, Blocked, Button, Coverage, Field, Kind, Labels, Material, NoChanges, Page, Said, Seal,
};
use sentences::Language;
use serde_json::{Value, json};

use crate::{
    bytes::Bytes,
    say::{Say, members, object, structs, words},
};

structs! {
    Button { blocked, under_way, last_try, why, lines }
    Labels { edit, websites, key, add, remove, cancel, save_websites, replace, replace_key,
        saved, never_shown, current_websites }
}

words! {
    Kind { ApiKey => "api_key", Login => "login", }
    Said { None => "none", Done => "done", Changed => "changed", Missing => "missing",
        Declined => "declined", NotAnswered => "not_answered", Refused => "refused",
        NotReached => "not_reached", Unclear => "unclear", LeftUnclear => "left_unclear", }
    Seal { Anew => "anew", TheSameBytes => "the_same_bytes", }
}

impl Say for Blocked {
    fn say(&self) -> Value {
        match self {
            Self::NothingChanged => "nothing_changed",
            Self::SomethingWrong => "something_wrong",
            Self::TheOtherIsUnderWay => "the_other_is_under_way",
            Self::UnderWay => "under_way",
            Self::NoConnection => "no_connection",
            Self::NoChangesHere(NoChanges::Unsupported) => "unsupported",
            Self::NoChangesHere(NoChanges::ReadOnly) => "read_only",
            Self::NoChangesHere(NoChanges::Elsewhere) => "elsewhere",
            Self::NoChangesHere(NoChanges::MissingSetup) => "missing_setup",
            Self::WaitsForAnotherComputer => "waits_for_another_computer",
            Self::DifferentVersions => "different_versions",
            Self::NotEditable => "not_editable",
            Self::Gone => "gone",
            Self::Reading => "reading",
            Self::NotOpen => "not_open",
            Self::Ended => "ended",
        }
        .into()
    }
}

fn field(field: &Field, l: Language) -> Value {
    let problem = field.problem(l);
    let Field { text, trouble: _ } = field;
    json!({"text": text, "problem": problem.say()})
}

fn coverage_line(coverage: &Coverage, l: Language) -> Value {
    let Coverage {
        permission,
        websites,
    } = coverage;
    json!({"permission": permission, "websites": websites, "line": coverage.line(l).say()})
}

pub(super) fn page(page: Page, l: Language) -> Value {
    let Page {
        kind,
        title,
        labels,
        offer_edit,
        offer_replace,
        websites,
        can_add,
        can_remove,
        can_type,
        current_websites,
        website_hints,
        save_websites,
        replace_open,
        new_value,
        replace_title,
        replacement_goes,
        replacement_keeps,
        key_problem,
        replace_key,
        awaits,
        behind,
        coverage,
        missing,
        closed,
    } = &page;
    let websites = &websites.iter().map(|one| field(one, l)).collect::<Vec<_>>();
    let coverage = &coverage
        .iter()
        .map(|one| coverage_line(one, l))
        .collect::<Vec<_>>();
    members!(
        kind,
        title,
        labels,
        offer_edit,
        offer_replace,
        websites,
        can_add,
        can_remove,
        can_type,
        current_websites,
        website_hints,
        save_websites,
        replace_open,
        new_value,
        replace_title,
        replacement_goes,
        replacement_keeps,
        key_problem,
        replace_key,
        awaits,
        behind,
        coverage,
        missing,
        closed
    )
}

pub(super) fn card(page: Page, l: Language) -> Value {
    // A replacement still on its way from a peer keeps the Edit button visible but disabled.
    let dim = page.save_websites.blocked == Some(Blocked::WaitsForAnotherComputer);
    let coverage = Value::Object(
        page.coverage
            .iter()
            .filter_map(|one| {
                one.line(l)
                    .map(|sentence| (one.permission.clone(), sentence.say()))
            })
            .collect(),
    );
    json!({"offer_edit": page.offer_edit || dim, "dim": dim, "label": page.labels.edit.say(),
        "awaits": page.awaits.say(), "behind": page.behind.say(), "coverage": coverage})
}

fn material(material: Material) -> Value {
    match material {
        Material::ApiKeyTrimAscii => json!({"api_key_trim_ascii": {}}),
        Material::Login {
            username,
            codes_address,
        } => json!({"login": {"username": username, "codes_address": codes_address}}),
    }
}

fn json_bytes(body: &Value) -> Value {
    Bytes(serde_json::to_vec(body).expect("JSON values can be written as bytes")).say()
}

pub(super) fn action(action: Action, number: u64) -> Value {
    match action {
        Action::Websites {
            attempt: _,
            id,
            method,
            body,
        } => json!({"websites": {
            "attempt": number, "id": id, "method": method, "body": json_bytes(&body),
        }}),
        Action::Key {
            attempt: _,
            id,
            method,
            fields,
            replaces,
            aad,
            material: plain,
            seal,
        } => json!({"key": {
            "attempt": number, "id": id, "method": method, "fields": json_bytes(&fields),
            "replaces": json_bytes(&replaces), "aad": Bytes(aad).say(), "material": material(plain), "seal": seal.say(),
        }}),
        Action::ForgetKey => json!({"forget_key": {}}),
        Action::ForgetSealed => json!({"forget_sealed": {}}),
        Action::ReadAgain => json!({"read_again": {}}),
    }
}
