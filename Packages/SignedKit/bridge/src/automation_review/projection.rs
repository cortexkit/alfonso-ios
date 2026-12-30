use ::automation_review::{Card, Choice, Notice, Row, Status};
use restore_words::{
    AutomationRowWords, AutomationWords, ChoiceWords, CountedLink, ReminderWords, RemindersWords,
    ReviewButtons, ReviewCardWords, ReviewDetailWords, ReviewNoticeWords,
};
use serde_json::{Value, json, value::RawValue};

use super::{BadRequest, Live, wire::Question};
use crate::{
    rules_handle::restore::{Words, shown},
    say::{Say, members, object, structs, words},
};

impl Live {
    pub(super) fn ask(&mut self, question: Question) -> Result<Value, BadRequest> {
        Ok(match question {
            Question::Card { words, .. } => self.card(&words),
            Question::Reminders { words, .. } => {
                let AutomationWords { card, .. } = self.words(&words);
                let reminders = card.and_then(|card| {
                    let ReviewDetailWords::Reminders(words) = card.detail? else {
                        return None;
                    };
                    let key = shown(&mut self.keys, &mut self.numbers, &card.key);
                    Some(reminders(&words, key))
                });
                json!({"reminders": reminders})
            }
            Question::Row { restore, words } => {
                // The crate reads an overview row. Wrap its restore member without resaving anything inside it.
                let restore: &RawValue =
                    serde_json::from_slice(&restore.0).map_err(|_| BadRequest("restore"))?;
                let row = Row::read(format!(r#"{{"restore":{restore}}}"#).as_bytes());
                let AutomationRowWords { label, causes } = restore_words::automation_row(
                    &row,
                    words.language(&self.languages),
                    &words.computer,
                    &words.names,
                );
                json!({"row": {"would_resume": row.would_resume, "can_go_on": self.rules.can_go_on(&row),
                    "restore_pending": row.restore_pending, "label": label.say(), "causes": causes.say()}})
            }
            Question::NotListed {
                listed,
                count,
                words,
            } => {
                let some =
                    restore_words::some_not_listed(words.language(&self.languages), listed, count);
                json!({"not_listed": some.say()})
            }
            Question::MayDispatch { number } => {
                json!({"may_dispatch": self.calls.pending(number, ())?
                .is_some_and(|id| self.rules.may_dispatch(id))})
            }
        })
    }

    fn words(&self, words: &Words) -> AutomationWords {
        restore_words::automations(
            self.rules.page(),
            words.language(&self.languages),
            &words.computer,
            &words.names,
        )
    }

    fn card(&mut self, words: &Words) -> Value {
        let AutomationWords { card, notice } = self.words(words);
        let page = self.rules.page();
        let (status, card) = match &page.status {
            Status::NeverAsked => ("never_asked", None),
            Status::Unavailable => ("unavailable", None),
            Status::Empty => ("empty", None),
            Status::Pending(facts) => (
                "pending",
                card.map(|words| {
                    let key = shown(&mut self.keys, &mut self.numbers, &words.key);
                    card_view(words, facts, key)
                }),
            ),
        };
        let notice = notice
            .zip(page.notice.as_ref())
            .map(|(words, facts)| notice_view(words, facts));
        json!({"status": status, "card": card, "notice": notice})
    }
}

fn card_view(words: ReviewCardWords, facts: &Card, key: u64) -> Value {
    let ReviewCardWords {
        key: _,
        heading,
        intro,
        can_go_on,
        reminders: reminder_link,
        buttons,
        advice,
        detail,
    } = words;
    let link =
        |CountedLink { label, count }| json!({"key": key, "label": label.say(), "count": count});
    let button = |ChoiceWords { label, choice }| json!({"key": key, "label": label.say(), "choice": choice.say()});
    let buttons: Vec<_> = match buttons {
        Some(ReviewButtons::Choices {
            switch_back_on,
            keep_all_off,
        }) => vec![button(switch_back_on), button(keep_all_off)],
        Some(ReviewButtons::Done(done)) => vec![button(done)],
        None => Vec::new(),
    };
    let detail = detail.map(|detail| match detail {
        ReviewDetailWords::CanGoOn {
            title,
            intro,
            count,
        } => {
            json!({"can_go_on": {"title": title.say(), "intro": intro.say(), "count": count}})
        }
        ReviewDetailWords::Reminders(words) => json!({"reminders": reminders(&words, key)}),
    });
    json!({"heading": heading.say(), "intro": intro.say(), "can_go_on": link(can_go_on), "reminders": link(reminder_link),
        "buttons": buttons, "advice": advice.say(), "detail": detail, "can_press": facts.can_press, "sending": facts.sending.say()})
}

fn reminders(words: &RemindersWords, key: u64) -> Value {
    let RemindersWords {
        title,
        intro,
        incomplete,
        next_offset,
        rows,
    } = words;
    json!({"title": title.say(), "intro": intro.say(), "incomplete": incomplete.say(), "next_offset": next_offset,
        "next_key": next_offset.map(|_| key), "rows": rows.say()})
}

fn notice_view(words: ReviewNoticeWords, facts: &Notice) -> Value {
    let ReviewNoticeWords {
        notice,
        confirmed,
        check_again,
    } = words;
    let kind = match facts {
        Notice::Changed => "changed",
        Notice::Waiting => "waiting",
        Notice::Confirmed(_) => "confirmed",
        Notice::Unknown { .. } => "unknown",
        Notice::NotSent(_) => "not_sent",
        Notice::Refused { .. } => "refused",
    };
    json!({"kind": kind, "words": notice.say(), "confirmed": confirmed.say(), "check_again": check_again.say()})
}

structs! { ReminderWords { flow_id, agent_id, heading, title, note, outcome } }
words! { Choice { SwitchBackOn => "switch_back_on", KeepAllOff => "keep_all_off", } }
