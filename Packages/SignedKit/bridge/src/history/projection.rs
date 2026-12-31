use permission_words::{self as words, history as view};
use phone_history as phone;
use serde_json::{Value, json};

use super::{
    Live,
    wire::{Ask, Check, Device},
};
use crate::say::{Say, members, object, structs, words};

impl Live {
    fn app(&self) -> words::App<'_> {
        // History identifies computers, devices and Fonsos from the history's own names.
        words::App {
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
            computer: &|_| None,
            fonso: &|_| None,
            project: &|_| None,
            workspace: &|_| None,
            provider: &|_| None,
            saved: &|_| None,
        }
    }

    pub(super) fn ask(&self, question: Ask) -> Value {
        let app = self.app();
        match question {
            Ask::Page { .. } => json!({"page": self.rules.page().map(|one| page(&one, &app))}),
            Ask::Answer { .. } => {
                json!({"answer": self.rules.answer().map(|one| answer(&one, &app))})
            }
            Ask::Question { .. } => {
                let question = self.rules.question().map(|one| {
                    let view::QuestionSays { title, paragraphs, button, reason } = self.question_words(one);
                    json!({"id": self.question.map(|(number, _)| number), "computer": one.computer.key.as_str(),
                        "title": title.say(), "paragraphs": paragraphs.say(), "button": button.say(), "reason": reason.say()})
                });
                json!({"question": question})
            }
        }
    }

    pub(super) fn question_words(&self, question: &phone::Question) -> view::QuestionSays {
        view::question(question, &self.app())
    }
}

fn page(page: &phone::Page, app: &words::App<'_>) -> Value {
    let view::PageSays {
        title,
        answered_by: (answered_by, choices),
        fonso,
        all_fonsos,
        empty,
        older,
        notes,
        delete,
    } = view::page(page, app);
    let choices: Vec<_> = choices
        .iter()
        .map(|(by, label)| json!({"by": by.say(), "label": label.say()}))
        .collect();
    let rows: Vec<_> = page.rows.iter().map(|one| row(one, app)).collect();
    let delete: Vec<_> = page
        .can_delete
        .iter()
        .zip(delete)
        .map(|(computer, label)| json!({"computer": computer.key.as_str(), "label": label.say()}))
        .collect();
    let deletions: Vec<_> = page.deletions.iter().map(|one| json!({
        "computer": one.computer.key.as_str(), "words": view::deletion(one, app).say(), "is_over": one.is_over,
    })).collect();
    json!({"title": title.say(), "answered_by": answered_by.say(), "by_choices": choices,
        "by": page.choices.by.say(), "selected_fonso": page.choices.fonso.as_ref().map(|id| id.as_str()),
        "fonso": fonso.say(), "all_fonsos": all_fonsos.say(), "is_about_one": page.is_about_one, "fonsos": page.fonsos.say(),
        "is_reading": page.is_reading, "is_refreshing": page.is_refreshing, "more": page.more.say(),
        "empty": empty.map(|(words, reset)| json!({"words": words.say(), "reset": reset.say()})),
        "older": older.say(), "notes": notes.say(), "rows": rows, "delete": delete, "deletions": deletions})
}

/// The Fonso that asked, also through its worker.
fn fonso(who: &phone::Who) -> Option<&str> {
    match who {
        phone::Who::Fonso(one) | phone::Who::Worker { of: one, .. } => Some(one.id.as_str()),
        phone::Who::Other(_) | phone::Who::Part(_) | phone::Who::NotNamed => None,
    }
}

fn row(row: &phone::Row, app: &words::App<'_>) -> Value {
    let view::RowSays {
        day,
        time,
        title,
        asker,
        answer,
        by,
    } = view::row(row, app);
    json!({"key": row.key.as_str(), "at": row.at, "fonso": fonso(&row.who), "refusal": row.given.effect == phone::Effect::NotAllowed,
        "day": day.say(), "time": time.say(), "title": title.say(), "asker": asker.say(), "answer": answer.say(), "by": by.say()})
}

fn answer(answer: &phone::Answer, app: &words::App<'_>) -> Value {
    let view::AnswerSays {
        page,
        title,
        head,
        for_whom,
        prompt,
        prompt_reading,
        target,
        facts,
        details,
        refused,
        allowed_heading,
        refused_heading,
        picked,
        heading,
        answer: given,
        when,
        from,
        verified,
        notes,
        permissions,
        worker_title,
    } = view::answer(answer, app);
    let permissions: Vec<_> = answer
        .permissions_of
        .iter()
        .zip(permissions)
        .map(|(one, words)| {
            json!({
                "fonso": one.id.as_str(), "words": words.say(),
            })
        })
        .collect();
    let labeled = |(label, words): (words::Sentence, words::Sentence)| json!({"label": label.say(), "words": words.say()});
    let plugin = answer.target.as_ref().and_then(|one| one.id.as_deref());
    json!({"key": answer.key.as_str(), "at": answer.at, "fonso": fonso(&answer.who), "plugin": plugin,
        "allowed_heading": allowed_heading.say(), "refused_heading": refused_heading.say(), "page": page.say(), "title": title.say(), "head": head.say(),
        "for_whom": for_whom.say(), "prompt": prompt.say(), "prompt_reading": prompt_reading.say(), "target": target.say(),
        "facts": facts.say(), "details": details.say(), "refused": refused.say(), "picked": picked.say(),
        "heading": heading.say(), "answer": given.say(), "when": labeled(when), "from": labeled(from),
        "verified": verified.map(labeled), "notes": notes.say(), "permissions": permissions, "worker_title": worker_title.say()})
}

use phone::{More, Named, Whose};
use view::DetailSays;

words! {
    Whose { You => "you", YourFonsos => "your_fonsos", Everybody => "everybody", }
    More { None => "none", Can => "can", Loading => "loading", }
}

structs! {
    DetailSays { label, filed, reading, is_command }
}

impl Say for Named {
    fn say(&self) -> Value {
        let Self { id, name } = self;
        json!({"id": id.as_str(), "name": name.as_deref()})
    }
}
