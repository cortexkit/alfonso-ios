//! What the app does and draws, as JSON.

use add_computer_page::{
    Afterwards, Button, ButtonKey, Decision, Do, Field, Ground, Look, Page, Press, RowKey,
    words::PageWords,
};
use sentences::Sentence;
use serde_json::{Value, json};

use crate::say::{Say, words};

words! {
    Ground { Usual => "usual", Warning => "warning", }
    Look { Strong => "strong", Plain => "plain", Red => "red", }
    Field { Scanner => "scanner", Digits => "digits", }
    Press {
        TypeInstead => "type_instead", TypeCode => "type_code", OpenSettings => "open_settings", Continue => "continue", Cancel => "cancel",
        Add => "add", Connect => "connect", AddAnyway => "add_anyway", ConnectAnyway => "connect_anyway",
        PressAgainToAdd => "press_again_to_add", PressAgainToConnect => "press_again_to_connect", DontAdd => "dont_add", NotNow => "not_now",
        Close => "close", Done => "done", Remove => "remove", Open => "open", ScanAgain => "scan_again", TypeAgain => "type_again",
        OpenComputers => "open_computers", SignIn => "sign_in", NotMe => "not_me",
    }
    Afterwards { KeepLooking => "keep_looking", LetGo => "let_go", TakeOut => "take_out", }
}

/// The page with its sentences. `number` gives a button's number.
pub(super) fn page(
    page: &Page,
    says: &PageWords,
    mut number: impl FnMut(ButtonKey) -> u64,
) -> Value {
    let mut button = |button: Option<&Button>, label: Option<&Sentence>| {
        button.zip(label).map(|(button, label)| {
            let Button {
                key,
                press,
                look,
                works,
                checks,
            } = button;
            json!({
                "number": number(*key), "press": press.say(), "label": label.say(), "look": look.say(), "works": works, "checks": checks,
            })
        })
    };
    let rows: Vec<_> = says
        .rows
        .iter()
        .map(|row| {
            let computer = match &row.key {
                RowKey::Computer(key) => Some(key),
                RowKey::ThisDevice => None,
            };
            json!({"computer": computer, "name": row.name.say(), "says": row.says.say()})
        })
        .collect();
    json!({
        "ground": page.ground.say(), "title": says.title.say(), "strong": says.strong.say(), "texts": says.texts.say(),
        "field": page.field.say(), "heading": says.heading.say(), "rows": rows, "below": says.below.say(),
        "note": says.note.say(), "main": button(page.main.as_ref(), says.main.as_ref()),
        "second": button(page.second.as_ref(), says.second.as_ref()),
    })
}

fn decision(decision: Decision) -> Value {
    let Decision {
        request,
        name,
        only_connects,
        from_other_network,
        computers,
        replaces,
    } = decision;
    json!({
        "request": request, "name": name.as_str(), "only_connects": only_connects,
        "from_other_network": from_other_network, "computers": computers, "replaces": replaces,
    })
}

pub(super) fn order(order: Do) -> Value {
    match order {
        Do::LookUp { number, find } => {
            json!({"look_up": {"number": number, "digits": find.digits()}})
        }
        Do::Exchange { number, code } => {
            let scanned = code.is_scanned();
            json!({"exchange": {"number": number, "scanned": scanned, "code": *code.into_exchange()}})
        }
        Do::Prepare {
            number,
            request,
            from_other_network,
        } => {
            json!({"prepare": {"number": number, "request": request, "from_other_network": from_other_network}})
        }
        Do::Check {
            number,
            decision: about,
        } => json!({"check": {"number": number, "decision": decision(about)}}),
        Do::Store { number, kept } => {
            json!({"store": {"number": number, "request": kept.request(), "text": kept.to_text()}})
        }
        Do::Send {
            number,
            decision: about,
        } => json!({"send": {"number": number, "decision": decision(about)}}),
        Do::AwaitReceipt { number, request } => {
            json!({"await_receipt": {"number": number, "request": request}})
        }
        Do::Approve { number, request } => {
            json!({"approve": {"number": number, "request": request}})
        }
        Do::HandOut { number, request } => {
            json!({"hand_out": {"number": number, "request": request}})
        }
        Do::TakeBack { number, request } => {
            json!({"take_back": {"number": number, "request": request}})
        }
        Do::ReadAdds { number, request } => {
            json!({"read_adds": {"number": number, "request": request}})
        }
        Do::Decline { number, request } => {
            json!({"decline": {"number": number, "request": request}})
        }
        Do::TakeIn { request } => json!({"take_in": {"request": request}}),
        Do::TakeOut { request } => json!({"take_out": {"request": request}}),
        Do::Forget { request } => json!({"forget": {"request": request}}),
        Do::Close => json!({"close": {}}),
        Do::OpenSettings => json!({"open_settings": {}}),
        Do::OpenComputers => json!({"open_computers": {}}),
        Do::OpenComputer { request } => json!({"open_computer": {"request": request}}),
        Do::OpenRemoval { request } => json!({"open_removal": {"request": request}}),
        Do::SignIn => json!({"sign_in": {}}),
        Do::PairInstead(code) => json!({"pair_instead": {"code": *code.into_pairing()}}),
    }
}
