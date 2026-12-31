use permission_words::{self as words, permissions as view};
use phone_permissions as phone;
use serde_json::{Value, json};
use view::Role;

use super::{
    Live,
    wire::{Check, Device, Question},
};
use crate::{
    bytes::Bytes,
    notices::paragraphs,
    say::{Say, words},
};

impl Live {
    pub(super) fn ask(&self, question: Question) -> Value {
        self.with_app(|app| match question {
            Question::Page { steady } => self.page(steady, app),
            Question::Holder { key, now } => self.holder(&key.into(), &self.around(now, app)),
            Question::Search { text, now } => self.search(&text, &self.around(now, app)),
            Question::Asking { cannot_sign } => {
                self.asking(cannot_sign.map(Into::into).as_ref(), app)
            }
            Question::ToKeep { computer } => {
                json!({"bytes": self.rules.to_keep(&computer.into()).map(Bytes).say()})
            }
            Question::ServiceRules { computer } => {
                let rules: Vec<_> = self
                    .rules
                    .service_rules(&computer.into())
                    .into_iter()
                    .map(|(id, state)| json!({"id": &*id, "removable": removable(state)}))
                    .collect();
                json!({"rules": rules})
            }
        })
    }

    fn with_app<T>(&self, show: impl FnOnce(&words::App<'_>) -> T) -> T {
        show(&words::App {
            language: self.app.language(),
            device: match self.app.device {
                Device::Iphone => words::Device::IPhone,
                Device::Ipad => words::Device::IPad,
            },
            check: match self.app.check {
                Check::FaceId => words::CheckBy::FaceId,
                Check::TouchId => words::CheckBy::TouchId,
                Check::ScreenLock => words::CheckBy::ScreenLock,
                Check::Sign => words::CheckBy::Icon,
            },
            computer: &|id| {
                self.computers
                    .iter()
                    .find(|one| one.key.as_str() == id)
                    .map(|one| one.name.to_string())
            },
            fonso: &|id| {
                self.fonsos
                    .iter()
                    .find(|one| one.id.as_str() == id)
                    .map(|one| one.name.to_string())
            },
            project: &|_| None,
            workspace: &|_| None,
            provider: &|_| None,
            saved: &|_| None,
        })
    }

    fn around<'a>(&self, now: i64, app: &'a words::App<'a>) -> view::Around<'a> {
        view::Around {
            app,
            now,
            several_computers: self.computers.len() > 1,
        }
    }

    fn page(&self, steady: i64, app: &words::App<'_>) -> Value {
        let page = self.rules.page();
        let says = view::page(&page, app);
        let holders: Vec<_> = page
            .holders
            .iter()
            .map(|one| holder(one, app.language))
            .collect();
        let restored: Vec<_> = page.went_back.iter().zip(says.restored).map(|(notice, (words, dismiss))| {
            json!({"computer": notice.computer.key.as_str(), "noticed_at_ms": notice.noticed_at_ms,
                "words": words.say(), "dismiss": dismiss.say()})
        }).collect();
        json!({"title": says.title.say(), "intro": says.intro.say(), "search": says.search.say(),
            "fonsos": says.fonsos.say(), "other": says.other.say(), "empty": says.empty.say(),
            "notes": says.notes.say(), "restored": restored, "holders": holders,
            "checked": checked(page.checked_at, steady, app.language), "said": said(&page.said, app.language)})
    }

    fn holder(&self, key: &phone::HolderKey, around: &view::Around<'_>) -> Value {
        let page = self.rules.holder(key, around.now);
        let app = around.app;
        let confirm_all: Vec<_> = page
            .confirm_all
            .iter()
            .map(|one| {
                let (heading, button) = view::confirm_all(one, app.language);
                json!({"computer": one.computer.key.as_str(), "count": one.count,
                "heading": heading.say(), "button": button.say()})
            })
            .collect();
        json!({"holder": holder(&page.holder, app.language), "rows": rows(&page.rows, around),
            "notes": view::holder_notes(&page, app).say(), "said": said(&page.said, app.language),
            "checked": checked(page.checked_at, around.now, app.language), "changes_at": page.changes_at,
            "confirm_all": confirm_all, "empty": view::empty_holder(&page, app.language).say()})
    }

    fn search(&self, text: &str, around: &view::Around<'_>) -> Value {
        let found = view::search(&self.rules, text, around);
        let l = around.app.language;
        let groups: Vec<_> = found
            .iter()
            .map(|one| {
                json!({
                    "holder": holder(&one.holder, l), "rows": rows(&one.rows, around),
                })
            })
            .collect();
        json!({"groups": groups, "empty": groups.is_empty().then(|| view::no_match(text, l)).say()})
    }

    fn asking(&self, cannot_sign: Option<&phone_approval::NotHere>, app: &words::App<'_>) -> Value {
        let id = self.question.map(|one| one.0);
        let asking = self.rules.asking().map(|state| match state {
            phone::Asking::Ask(question) => {
                let says = view::question(question, app);
                // What ends with a permission is said without a time, so there's no moment to hand on.
                let around = self.around(0, app);
                let choices: Vec<_> = says.choices.iter().zip(&question.choices).enumerate().map(|(id, (one, choice))| {
                    let ends: Vec<_> = view::linked_ends(question, choice, &around)
                        .iter()
                        .map(|end| json!({"words": end.words.say(), "places": end.places.say()}))
                        .collect();
                    let also = (!ends.is_empty())
                        .then(|| json!({"heading": view::also_ends(app.language).say(), "ends": ends}));
                    json!({"id": id, "label": one.label.say(), "button": one.button.say(), "also_ends": also})
                }).collect();
                json!({"question": {"id": id, "row": question.row.as_str(), "title": says.title.say(),
                    "whom": says.whom.say(), "identity": says.identity.say(), "paragraphs": says.paragraphs.say(),
                    "afterwards": says.afterwards.say(), "silent": says.silent.say(), "elsewhere": says.elsewhere.say(),
                    "choices": choices}})
            }
            phone::Asking::Sign(sheet) => {
                let says = view::sheet(sheet, cannot_sign, app);
                json!({"sheet": {"id": id, "computer": sheet.computer.key.as_str(), "title": says.title.say(),
                    "whom": says.whom.say(), "identity": says.identity.say(), "parts": says.parts.say(),
                    "some": says.some.say(), "afterwards": says.afterwards.say(), "left_out": says.left_out.say(),
                    "not_known": says.not_known.say(), "button": says.button.say(), "under_way": says.under_way,
                    "blocked": says.blocked.say(), "not_signed": says.not_signed.say(), "scroll": says.scroll.say()}})
            }
            _ => {
                let says = view::asking(state, app);
                // `Permissions::again` takes any end. These are the ones that another try can change.
                let again = match state {
                    phone::Asking::NoAnswer { .. } | phone::Asking::CantRead { .. } => true,
                    phone::Asking::NothingLeft(rows) => !rows.is_empty(),
                    _ => false,
                };
                json!({"status": {"words": says.status.say(), "left_out": says.left_out.say(), "reasons": says.reasons.say(),
                    "reading": matches!(state, phone::Asking::Reading), "again": again}})
            }
        });
        json!({"asking": asking})
    }
}

fn holder(one: &phone::HolderRow, lang: words::Language) -> Value {
    use phone::HolderKey::*;
    let (key, fonso) = match &one.key {
        Fonso(id) => (json!({"fonso": {"id": id.as_str()}}), Some(id.as_str())),
        FonsoAndWorkers(id) => (
            json!({"fonso_and_workers": {"id": id.as_str()}}),
            Some(id.as_str()),
        ),
        AnyFonso => (json!("any_fonso"), None),
        Project(id) => (json!({"project": {"id": &**id}}), None),
        Modules => (json!("modules"), None),
        Installed(id) => (json!({"installed": {"id": &**id}}), None),
        Programs => (json!("programs"), None),
        Flows => (json!("flows"), None),
        Yours => (json!("yours"), None),
        Others => (json!("others"), None),
    };
    let says = view::holder(one, lang);
    json!({"key": key, "fonso": fonso, "count": one.count, "title": says.title.say(),
        "count_words": says.count.say(), "note": says.note.say(), "identity": says.identity.say()})
}

fn rows(rows: &[phone::Row], around: &view::Around<'_>) -> Vec<Value> {
    rows.iter().map(|one| {
        let says = view::row(one, around);
        let linked: Vec<_> = rows.iter().filter(|child| child.parent.as_ref() == Some(&one.key)).collect();
        let below = (!linked.is_empty()).then(|| view::linked(around.app.language, one));
        json!({"key": one.key.as_str(), "module": &*one.module.id, "refusal": one.effect == phone::Effect::Refused,
            "title": says.title.say(), "lines": says.lines.say(), "buttons": says.buttons.say(), "changes_at": says.changes_at,
            "service": one.identity.as_ref().map(service), "parent": one.parent.as_ref().map(phone::RowKey::as_str),
            "below": below.say()})
    }).collect()
}

/// What the permission is for, so that the app can draw its mark. It decides nothing.
fn service(one: &phone::PermissionIdentity) -> Value {
    match one {
        phone::PermissionIdentity::GitHub => json!("github"),
        phone::PermissionIdentity::Plugin { id } => json!({"plugin": {"id": &**id}}),
    }
}

fn said(said: &[phone::Said], lang: words::Language) -> Vec<Value> {
    said.iter().map(|one| {
        let (computer, subject, message, reason) = view::said(one, lang);
        json!({"id": one.id, "computer": computer.say(), "subject": subject.say(), "message": message.say(), "reason": reason.say()})
    }).collect()
}

/// A list that was read more recently is the usual case, and a page doesn't say it.
const SAYS_ITS_AGE_MS: i64 = 10 * 60_000;

fn checked(at: Option<i64>, now: i64, lang: words::Language) -> Option<Value> {
    at.map(|when| {
        let says = view::checked(when, now, lang);
        json!({"words": says.words.say(), "old": now - when >= SAYS_ITS_AGE_MS, "changes_at": says.changes_at})
    })
}

fn removable(state: phone::Removable) -> Value {
    use phone::Removable::*;
    match state {
        NotOffered => json!("not_offered"),
        Offered { asks_the_person } => json!({"offered": {"asks_the_person": asks_the_person}}),
        Underway => json!("underway"),
        Pending => json!("pending"),
        Removed => json!("removed"),
    }
}

impl Say for words::Reading {
    fn say(&self) -> Value {
        match &self.text {
            card_words::Text::AsWritten => {
                json!({"as_written": self.as_written.as_deref().unwrap_or_default()})
            }
            card_words::Text::Ours(_) => json!({"ours": paragraphs(&self.text)}),
        }
    }
}

impl Say for words::Heading {
    fn say(&self) -> Value {
        json!({"title": self.title.say(), "text": self.text.say(), "reasons": self.reasons.say()})
    }
}

impl Say for words::Reason {
    fn say(&self) -> Value {
        let phone::ComputerName { name, mark, .. } = &*self.computer;
        let computer = mark
            .as_ref()
            .map_or_else(|| name.to_string(), |mark| format!("{name} · {mark}"));
        json!({"causes": self.why.say(), "computer": computer, "module": self.module.as_deref()})
    }
}

words! {
    Role {
        Scope => "scope", Status => "status", Places => "places", Limits => "limits",
        Ends => "ends", Stands => "stands", Warning => "warning", Problem => "problem",
    }
}

impl Say for view::Line {
    fn say(&self) -> Value {
        json!({"role": self.role.say(), "says": self.says.say(), "leads_to": self.leads_to.as_ref().map(phone::RowKey::as_str),
            "reasons": self.reasons.say()})
    }
}

impl Say for view::Button {
    fn say(&self) -> Value {
        let command = match &self.command {
            view::Command::Revoke => json!("revoke"),
            view::Command::AllowAgain => json!("allow_again"),
            view::Command::Confirm(computer) => json!({"confirm": {"computer": computer.as_str()}}),
        };
        json!({"command": command, "words": self.words.say(), "under_way": self.under_way})
    }
}

impl Say for view::LeftOutSays {
    fn say(&self) -> Value {
        json!({"row": self.row.as_str(), "subject": self.subject.say(), "scope": self.scope.say(), "reason": self.reason.say()})
    }
}

impl Say for view::SheetPartSays {
    fn say(&self) -> Value {
        json!({"paragraphs": self.paragraphs.say(), "where": self.where_.say(), "ends": self.ends.say()})
    }
}
