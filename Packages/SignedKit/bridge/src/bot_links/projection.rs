//! The facts and the crate's words cross together. Nothing here chooses their order or wording.

use bot_links::{
    After, BotPage, Button, Change, Code, Fonso, GitHubPage, GitHubStep, Look, Page, PersonRow,
    Place, Question, Request, RowKey, Service, Setup, Standing, Then, words,
};
use chrono::TimeZone;
use sentences::Language;
use serde_json::{Value, json};

use crate::say::Say;

use super::keys::{Action, Drawing, Keys};

pub(super) const fn service(service: Service) -> &'static str {
    match service {
        Service::Slack => "slack",
        Service::Discord => "discord",
        Service::Telegram => "telegram",
    }
}

const fn place(place: Place) -> &'static str {
    match place {
        Place::GitHub => "github",
        Place::Chat(on) => service(on),
    }
}

pub(super) const fn github_step(step: GitHubStep) -> &'static str {
    match step {
        GitHubStep::Begin => "begin",
        GitHubStep::Continue => "continue",
        GitHubStep::Repositories => "repositories",
    }
}

pub(super) fn request(
    Request {
        part,
        operation,
        body,
        wait,
    }: Request,
) -> Value {
    json!({"part": part, "operation": operation, "body": body, "wait_ms": wait.as_millis()})
}

pub(super) fn send(change: &Change, number: u64) -> Value {
    let mut request = request(change.request());
    request["number"] = json!(number);
    request["checks"] = json!(change.asks_check());
    request
}

pub(super) struct Projection<'a> {
    pub language: Language,
    pub drawing: Drawing,
    pub keys: &'a mut Keys,
    pub service: Option<Service>,
}

impl Projection<'_> {
    pub(super) fn button(&mut self, button: &Button) -> Value {
        self.action(button, None, self.service)
    }

    fn action(&mut self, button: &Button, tokens: Option<u64>, service: Option<Service>) -> Value {
        json!({
            "number": self.keys.button(self.drawing, Action { button: button.clone(), tokens, service }),
            "label": words::button(self.language, button).say(),
            "look": match button.look { Look::Main => "main", Look::Plain => "plain", Look::Danger => "danger" },
            "checks": button.asks_check(),
        })
    }

    pub(super) fn question(&mut self, question: &Question) -> Value {
        let says = words::question(self.language, question);
        json!({"title": says.title.say(), "text": says.text.say(), "yes": self.button(&question.yes), "no": says.no.say()})
    }

    pub(super) fn page(&mut self, page: &Page) -> Value {
        let says = words::page(self.language, page);
        let rows: Vec<_> = page.rows.iter().zip(says.rows).map(|(row, says)| {
            let key = match &row.key { RowKey::GitHub => json!({"github": {}}), RowKey::Chat(id) => json!({"chat": {"id": id}}) };
            json!({"key": key, "place": place(row.place), "needs_person": row.needs_person,
                "name": says.name.say(), "says": says.says.say(), "attention": says.attention.say()})
        }).collect();
        let offers: Vec<_> = page.not_linked.iter().zip(says.offers).map(|(offer, says)| json!({
            "place": place(offer.place), "name": says.name.say(), "says": says.says.say(),
            "note": says.note.say(), "connect": offer.connect.as_ref().map(|one| self.button(one)),
        })).collect();
        json!({"title": says.title.say(), "rows": rows, "not_linked": says.not_linked.say(), "offers": offers,
            "trouble": says.trouble.say(), "below": says.below.say(), "count": page.count,
            "needs_you": says.needs_you.say(), "is_reading": page.is_reading})
    }

    fn people(&mut self, people: &[PersonRow], says: Vec<words::PersonWords>) -> Vec<Value> {
        people.iter().zip(says).map(|(person, says)| json!({
            "key": self.keys.person(&person.key), "name": says.name.say(), "handle": says.handle.say(),
            "says": says.says.say(), "warnings": says.warnings.say(),
            "buttons": person.buttons.iter().map(|one| self.button(one)).collect::<Vec<_>>(),
            "more": person.more.iter().map(|one| self.button(one)).collect::<Vec<_>>(),
        })).collect()
    }

    pub(super) fn chat<Zone: TimeZone>(
        &mut self,
        page: &BotPage,
        clock: &words::Clock<'_, Zone>,
    ) -> Value {
        let says = words::bot(self.language, page, clock);
        json!({"service": service(page.service), "says": says.says.say(), "state": says.state.say(),
            "heading": says.heading.say(), "above": says.above.say(), "people": self.people(&page.people, says.people),
            "ignored": says.ignored.say(), "ignored_people": self.people(&page.ignored, says.ignored_people),
            "below": says.below.say(), "open": page.open.as_ref().map(|one| self.button(one)),
            "switch_on": page.switch_on.as_ref().map(|one| self.button(one)),
            "this_is_me": page.this_is_me.as_ref().map(|one| self.button(one)), "remove": self.button(&page.remove),
        })
    }

    pub(super) fn github(&mut self, page: &GitHubPage) -> Value {
        let says = words::github(self.language, page);
        json!({"says": says.says.say(), "note": says.note.say(), "refused": says.refused.say(),
            "buttons": page.buttons.iter().map(|one| self.button(one)).collect::<Vec<_>>()})
    }

    pub(super) fn setup(&mut self, page: &Setup) -> Value {
        let says = words::setup(self.language, page);
        let steps: Vec<_> = page.steps.iter().zip(says.steps).map(|(step, says)| {
            let fields: Vec<_> = says.fields.iter().map(|one| json!({"name": one.name.say(), "place": one.place.say()})).collect();
            json!({"standing": match step.standing { Standing::Done => "done", Standing::Now => "now", Standing::Later => "later" },
                "title": says.title.say(), "how": says.how.say(), "hint": says.hint.say(), "fields": fields,
                "button": step.button.as_ref().map(|one| self.button(one)),
            })
        }).collect();
        let you = page.you.as_ref().zip(says.you).map(|(row, says)| {
            json!({
                "words": says.say(), "button": row.buttons.first().map(|one| self.button(one)),
            })
        });
        json!({"service": service(page.service), "title": says.title.say(), "trouble": says.trouble.say(), "steps": steps,
            "you": you, "stop": page.stop.as_ref().map(|one| self.button(one)), "is_done": page.is_done})
    }

    pub(super) fn after(
        &mut self,
        after: &After,
        again: Option<&Action>,
        take_back: Option<Value>,
        code: Option<Value>,
    ) -> Value {
        json!({"then": match after.then { Then::Nothing => "nothing", Then::Read => "read", Then::ReadAndAsk => "read_and_ask" },
            "sentences": words::after(self.language, after).say(), "again": again.map(|one| self.action(&one.button, one.tokens, one.service)),
            "take_back": take_back, "delete": after.delete.as_ref().map(bot_links::Private::as_str),
            "beside": after.beside.as_ref().map(|key| self.keys.person(key)), "code": code})
    }
}

pub(super) fn code(
    language: Language,
    code: &Code,
    fonso: &Fonso,
    service: Service,
    at: i64,
) -> Option<Value> {
    code.is_good(at).then(|| {
        let says = words::code(language, code, fonso, service);
        json!({"code": code.as_str(), "open": code.open.as_ref().map(bot_links::Link::as_str),
            "until": code.until, "how": says.how.say(), "until_words": says.until.say()})
    })
}
