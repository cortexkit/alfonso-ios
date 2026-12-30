//! C interface to the shared rules for what a computer says about an answer to "Verify it's you": whether it counted, and why not.
//!
//! One handle belongs to one computer, one pairing and one approval key. Times are milliseconds of a clock that never jumps.
//!
//! | Event | Members | Reply |
//! |---|---|---|
//! | `sent` | `request`, `statement` and `signature` in base64, `now` | `{"number"}`, the same for the same answer |
//! | `notice` | `body` in base64, `now` | `{"ordinary": {}}`, `{"ignored": {}}` or `{"matched": {"number", "reason"}}`, with `reason` null for an answer that counted |
//!
//! The question `words` with `reason`, `computer` and `languages` answers `{"heading", "lines"}`; `heading` is null where the computer's
//! name stands as the title.

use presence_results::{Answers, Notice, Outcome, Reason, Receipt};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply,
    bytes::Bytes,
    rules_handle::{BadRequest, page_handle},
    say::Say,
};

/// How many numbers are kept. `Answers` remembers fewer answers, so it never names one whose number is gone here.
const NUMBERS: usize = 64;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Start {}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Event {
    Sent {
        request: String,
        statement: Bytes,
        signature: Bytes,
        now: i64,
    },
    Notice {
        body: Bytes,
        now: i64,
    },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Question {
    Words {
        reason: String,
        computer: String,
        languages: Vec<String>,
    },
}

const REASONS: [(&str, Reason); 5] = [
    ("key_waits", Reason::KeyWaits),
    ("key_unknown", Reason::KeyUnknown),
    ("invalid_proof", Reason::InvalidProof),
    ("already_closed", Reason::AlreadyClosed),
    ("unknown", Reason::Unknown),
];

struct Live {
    answers: Answers,
    numbers: std::collections::VecDeque<(Receipt, u64)>,
    last: u64,
}

impl Live {
    fn new(_: Start) -> (Self, Value) {
        let live = Self {
            answers: Answers::default(),
            numbers: Default::default(),
            last: 0,
        };
        (live, json!({}))
    }

    fn number(&self, receipt: Receipt) -> Option<u64> {
        self.numbers
            .iter()
            .find_map(|(known, number)| (*known == receipt).then_some(*number))
    }

    fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        Ok(match event {
            Event::Sent {
                request,
                statement,
                signature,
                now,
            } => {
                let receipt = self.answers.sent(&request, &statement.0, &signature.0, now);
                let number = self.number(receipt).unwrap_or_else(|| {
                    self.last += 1;
                    if self.numbers.len() == NUMBERS {
                        self.numbers.pop_front();
                    }
                    self.numbers.push_back((receipt, self.last));
                    self.last
                });
                json!({"number": number})
            }
            Event::Notice { body, now } => match self.answers.notice(&body.0, now) {
                Notice::Ordinary => json!({"ordinary": {}}),
                Notice::Ignored => json!({"ignored": {}}),
                Notice::Matched { receipt, outcome } => {
                    let reason = match outcome {
                        Outcome::Counted => None,
                        Outcome::NotCounted(reason) => REASONS
                            .iter()
                            .find_map(|(name, known)| (*known == reason).then_some(*name)),
                    };
                    let number = self.number(receipt).ok_or(BadRequest("number"))?;
                    json!({"matched": {"number": number, "reason": reason}})
                }
            },
        })
    }

    fn ask(&mut self, question: Question) -> Result<Value, BadRequest> {
        let Question::Words {
            reason,
            computer,
            languages,
        } = question;
        let reason = REASONS
            .iter()
            .find_map(|(name, known)| (*name == reason).then_some(*known))
            .ok_or(BadRequest("reason"))?;
        let mut lines = Outcome::NotCounted(reason).words(Language::choose(&languages), &computer);
        let heading =
            (reason != Reason::AlreadyClosed && !lines.is_empty()).then(|| lines.remove(0));
        Ok(
            json!({"heading": heading.as_ref().map(Say::say), "lines": lines.iter().map(Say::say).collect::<Vec<_>>()}),
        )
    }
}

page_handle!(
    RulesPresence,
    rules_presence_new,
    rules_presence_handle,
    rules_presence_ask,
    rules_presence_free,
    Live::ask
);

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rules_handle::tests::Core;
    use base64::{Engine as _, engine::general_purpose::STANDARD};

    fn start() -> Core<RulesPresence> {
        Core::new(
            b"{}",
            rules_presence_new,
            rules_presence_handle,
            rules_presence_ask,
            rules_presence_free,
        )
        .0
    }

    fn cases() -> Vec<Value> {
        let all: Value =
            serde_json::from_str(include_str!("../fixtures/presence-result-v1/cases.json"))
                .unwrap();
        all["answers"].as_array().unwrap().clone()
    }

    fn sent(core: &mut Core<RulesPresence>, case: &Value) -> Value {
        let params = &case["answer"]["request"]["params"];
        let statement = STANDARD.encode(params["statement"].as_str().unwrap());
        core.handle(
            json!({"sent": {"request": params["request_id"], "statement": statement,
            "signature": params["signature"], "now": 0}}),
        )
    }

    fn notice(core: &mut Core<RulesPresence>, notice: &Value) -> Value {
        let body = STANDARD.encode(notice.to_string());
        core.handle(json!({"notice": {"body": body, "now": 1_000}}))
    }

    /// Each recorded answer gets its own result, and what the computer sends beside it stays an ordinary notice.
    #[test]
    fn a_recorded_result_finds_its_answer() {
        for case in cases() {
            let mut core = start();
            let number = sent(&mut core, &case)["number"].clone();
            assert_eq!(sent(&mut core, &case)["number"], number);
            let mut matched = 0;
            for says in case["notices"].as_array().unwrap() {
                let reply = notice(&mut core, says);
                let Some(result) = says.get("result") else {
                    assert_eq!(reply, json!({"ordinary": {}}), "{}", case["case"]);
                    continue;
                };
                matched += 1;
                assert_eq!(reply["matched"]["number"], number, "{}", case["case"]);
                assert_eq!(
                    reply["matched"]["reason"].is_null(),
                    result["counted"] == json!(true)
                );
                assert_eq!(notice(&mut core, says), json!({"ignored": {}}));
            }
            assert_eq!(matched, 1, "{}", case["case"]);
        }
    }

    #[test]
    fn the_computers_name_stands_above_a_question_that_had_closed() {
        let mut core = start();
        let mut words = |reason: &str| {
            core.ask(
                json!({"words": {"reason": reason, "computer": "home-pc", "languages": ["en"]}}),
            )
        };
        assert!(words("already_closed")["heading"].is_null());
        assert_eq!(
            words("already_closed")["lines"].as_array().unwrap().len(),
            1
        );
        assert!(words("unknown")["heading"].is_object());
        assert!(words("unknown")["lines"].as_array().unwrap().is_empty());
        assert!(!words("key_waits")["lines"].as_array().unwrap().is_empty());
    }
}
