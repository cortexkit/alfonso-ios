//! What stands where on the page of automations, and its words.
//!
//! The handle keeps the automations in order. It's made of `{languages, all}` and gives the page's fixed words. The one event is
//! `{"automations": {"all"}}`, a newer answer of the computers. A question is `{asked: {typed, fonsos, workspaces}, now, clock, page}`, with
//! `page` as `"main"`, `"paused"` or `{"kind": {"id"}}`, or `{runs: {count, failed}}` for the words over the last runs.
//!
//! `clock` is the person's time zone: `[{from, seconds}]`, how far it's ahead of Greenwich from each moment on, the earliest first. So nothing
//! here needs a list of the world's zones, which the phone has.

use std::sync::Arc;

use automations_page::{
    About, Asked, Automation, Automations, Due, Fonso, FoundSays, KindSays, LastRun, LeftOut, Need,
    NeedRow, Others, RunRow, Shown, Stands, TheirWords, words,
};
use chrono::{FixedOffset, LocalResult, NaiveDate, NaiveDateTime, Offset, TimeZone};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply,
    rules_handle::{BadRequest, page_handle},
    say::Say,
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Start {
    /// The languages of the app, the wanted one first.
    languages: Vec<String>,
    all: Vec<Told>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Event {
    Automations { all: Vec<Told> },
}

/// One automation. Its members are those of [`Automation`].
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Told {
    key: String,
    name: String,
    line: Option<String>,
    purpose: Option<String>,
    kind: Option<KindTold>,
    fonso: Option<FonsoTold>,
    reaches_everyone: bool,
    computer: String,
    values: Vec<String>,
    stands: StandsTold,
    needs: Option<NeedTold>,
    held_by_review: bool,
    last_run: Option<RunTold>,
    next_run_at: Option<i64>,
    runs_once: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct KindTold {
    id: String,
    title: Option<String>,
    line: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FonsoTold {
    id: String,
    name: Option<String>,
    workspace: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RunTold {
    at: i64,
    failed: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum StandsTold {
    On {},
    Paused {},
    Off { need: NeedTold },
    Unknown {},
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum NeedTold {
    Approval,
    UpdateApproval,
    Key,
    SignIn,
    RunFailed,
    Decision,
    StoppedByComputer,
    StoppedByMove,
}

impl From<NeedTold> for Need {
    fn from(need: NeedTold) -> Self {
        match need {
            NeedTold::Approval => Self::Approval,
            NeedTold::UpdateApproval => Self::UpdateApproval,
            NeedTold::Key => Self::Key,
            NeedTold::SignIn => Self::SignIn,
            NeedTold::RunFailed => Self::RunFailed,
            NeedTold::Decision => Self::Decision,
            NeedTold::StoppedByComputer => Self::StoppedByComputer,
            NeedTold::StoppedByMove => Self::StoppedByMove,
        }
    }
}

fn named(need: Need) -> &'static str {
    match need {
        Need::Approval => "approval",
        Need::UpdateApproval => "update_approval",
        Need::Key => "key",
        Need::SignIn => "sign_in",
        Need::RunFailed => "run_failed",
        Need::Decision => "decision",
        Need::StoppedByComputer => "stopped_by_computer",
        Need::StoppedByMove => "stopped_by_move",
    }
}

fn automation(told: Told) -> Automation {
    let words = |text: Option<String>| text.map(TheirWords::from);
    Automation {
        key: told.key.into(),
        name: told.name.into(),
        line: words(told.line),
        purpose: words(told.purpose),
        kind: told.kind.map(|kind| automations_page::Kind {
            id: kind.id.into(),
            title: words(kind.title),
            line: words(kind.line),
        }),
        fonso: told.fonso.map(|fonso| Fonso {
            id: fonso.id.into(),
            name: words(fonso.name),
            workspace: fonso.workspace.map(Arc::from),
        }),
        reaches_everyone: told.reaches_everyone,
        computer: told.computer.into(),
        values: told.values.into_iter().map(TheirWords::from).collect(),
        stands: match told.stands {
            StandsTold::On {} => Stands::On,
            StandsTold::Paused {} => Stands::Paused,
            StandsTold::Off { need } => Stands::Off(need.into()),
            StandsTold::Unknown {} => Stands::Unknown,
        },
        needs: told.needs.map(Need::from),
        held_by_review: told.held_by_review,
        last_run: told.last_run.map(|run| LastRun {
            at: run.at,
            failed: run.failed,
        }),
        next_run_at: told.next_run_at,
        runs_once: told.runs_once,
    }
}

/// The person's time zone, as far as it's asked for.
#[derive(Clone, Debug, Default)]
pub(crate) struct Clock(Arc<[(i64, FixedOffset)]>);

#[derive(Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Turn {
    /// Milliseconds since 1970.
    from: i64,
    seconds: i32,
}

impl Clock {
    pub(crate) fn new(turns: &[Turn]) -> Option<Self> {
        let turns: Option<Vec<_>> = turns
            .iter()
            .map(|turn| Some((turn.from, FixedOffset::east_opt(turn.seconds)?)))
            .collect();
        turns.map(|turns| Self(turns.into()))
    }

    fn at(&self, utc: i64) -> FixedOffset {
        let past = self.0.iter().rev().find(|(from, _)| *from <= utc);
        past.or_else(|| self.0.first())
            .map_or_else(|| chrono::Utc.fix(), |(_, ahead)| *ahead)
    }
}

/// The offset of a moment, with the zone that it's from.
#[derive(Clone, Debug)]
pub(crate) struct Ahead(FixedOffset, Clock);

impl Offset for Ahead {
    fn fix(&self) -> FixedOffset {
        self.0
    }
}

impl TimeZone for Clock {
    type Offset = Ahead;

    fn from_offset(offset: &Ahead) -> Self {
        offset.1.clone()
    }

    fn offset_from_local_date(&self, local: &NaiveDate) -> LocalResult<Ahead> {
        self.offset_from_local_datetime(&local.and_time(chrono::NaiveTime::MIN))
    }

    /// Of two moments that read the same it's the earlier one. One that no clock shows gets the offset after it.
    fn offset_from_local_datetime(&self, local: &NaiveDateTime) -> LocalResult<Ahead> {
        let reads = |ahead: &FixedOffset| {
            let utc = *local - *ahead;
            self.at(utc.and_utc().timestamp_millis()) == *ahead
        };
        let mut fits = self.0.iter().map(|(_, ahead)| *ahead).filter(reads);
        let ahead = fits
            .next()
            .unwrap_or_else(|| self.at(local.and_utc().timestamp_millis()));
        LocalResult::Single(Ahead(ahead, self.clone()))
    }

    fn offset_from_utc_date(&self, utc: &NaiveDate) -> Ahead {
        self.offset_from_utc_datetime(&utc.and_time(chrono::NaiveTime::MIN))
    }

    fn offset_from_utc_datetime(&self, utc: &NaiveDateTime) -> Ahead {
        Ahead(self.at(utc.and_utc().timestamp_millis()), self.clone())
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Question {
    Show {
        asked: Looking,
        now: i64,
        clock: Vec<Turn>,
        page: Where,
    },
    Runs {
        count: u64,
        failed: u64,
    },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Looking {
    typed: String,
    fonsos: Vec<String>,
    workspaces: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Where {
    Main {},
    Paused {},
    Kind { id: String },
}

struct Live {
    language: Language,
    all: Automations,
}

fn left_out(left: LeftOut) -> Value {
    json!({"filter": left.filter, "search": left.search, "review": left.review})
}

fn keys(keys: &[automations_page::Key]) -> Value {
    keys.iter().map(|key| Value::from(&**key)).collect()
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        let language = Language::choose(&start.languages);
        let all = Automations::new(start.all.into_iter().map(automation).collect());
        let words = json!({
            "needs_you": words::needs_you(language).say(),
            "running": words::running(language).say(),
            "paused_heading": words::paused_heading(language).say(),
            "today": words::today_heading(language).say(),
            "tomorrow": words::tomorrow_heading(language).say(),
            "later": words::later_heading(language).say(),
            "runs": words::runs_heading(language).say(),
            "paused": words::paused(language).say(),
            "paused_list": words::paused_list(language).say(),
            "removed_list": words::removed_list(language).say(),
            "can_set_up": words::can_set_up(language).say(),
            "nothing_yet": words::nothing_yet(language).say(),
            "all_fine": words::all_fine(language).say(),
            "never_ran": words::never_ran(language).say(),
        });
        (Self { language, all }, words)
    }

    fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let Event::Automations { all } = event;
        self.all = Automations::new(all.into_iter().map(automation).collect());
        Ok(json!({}))
    }

    fn ask(&mut self, question: Question) -> Result<Value, BadRequest> {
        let language = self.language;
        let (asked, now, clock, page) = match question {
            Question::Runs { count, failed } => {
                return Ok(json!({"runs": {
                    "last": words::last_runs(language, count).say(),
                    "failed": words::runs_failed(language, failed).say(),
                }}));
            }
            Question::Show {
                asked,
                now,
                clock,
                page,
            } => (asked, now, clock, page),
        };
        let zone = Clock::new(&clock).ok_or(BadRequest("clock"))?;
        let asked = Asked {
            typed: asked.typed.into(),
            fonsos: asked.fonsos.into_iter().map(Arc::from).collect(),
            workspaces: asked.workspaces.into_iter().map(Arc::from).collect(),
        };
        Ok(match page {
            Where::Main {} => match self.all.page(&asked, now, &zone) {
                Shown::Page(page) => json!({"page": self.page(&page, &zone)}),
                Shown::Found(found) => json!({"found": {
                    "rows": found.rows.iter().map(|row| json!({
                        "key": &*row.key,
                        "says": row.says.as_ref().map(|says| match says {
                            FoundSays::Kind(text)
                            | FoundSays::Line(text)
                            | FoundSays::Value(text)
                            | FoundSays::Fonso(text) => text.as_str(),
                        }),
                        "is_paused": row.is_paused,
                    })).collect::<Value>(),
                    "left_out": left_out(found.left_out),
                }}),
            },
            Where::Paused {} => {
                let page = self.all.paused_page(&asked);
                json!({"paused": {"keys": keys(&page.paused), "left_out": left_out(page.left_out)}})
            }
            Where::Kind { id } => match self.all.kind_page(&id, &asked, now, &zone) {
                Some(page) => json!({"kind": self.kind(&page, &zone)}),
                None => json!({"gone": {}}),
            },
        })
    }

    fn page(&self, page: &automations_page::Page, zone: &Clock) -> Value {
        let language = self.language;
        let needs: Value = page
            .needs
            .iter()
            .map(|row| match row {
                NeedRow::One { key, need } => json!({"one": {"key": &**key, "need": named(*need)}}),
                NeedRow::Several {
                    kind,
                    title,
                    need,
                    count,
                    of,
                } => json!({"several": {
                    "kind": &**kind, "title": title.as_str(), "need": named(*need),
                    "line": words::several(language, *need, *count, *of).say(),
                }}),
            })
            .collect();
        let running: Value = page
            .running
            .iter()
            .map(|row| match row {
                RunRow::One { key } => json!({"one": {"key": &**key}}),
                RunRow::Kind {
                    kind,
                    title,
                    says,
                    count,
                } => json!({"kind": {
                    "kind": &**kind, "title": title.as_str(), "count": count,
                    "line": match says {
                        Some(KindSays::Line(line)) => Value::from(line.as_str()),
                        _ => Value::Null,
                    },
                    "next": match says {
                        Some(KindSays::Next(when)) => words::next(language, *when, zone).say(),
                        _ => Value::Null,
                    },
                }}),
            })
            .collect();
        json!({
            "needs": needs, "running": running, "paused": page.paused, "is_empty": page.is_empty,
            "left_out": left_out(page.left_out), "changes_at": page.changes_at,
        })
    }

    fn kind(&self, page: &automations_page::KindPage, zone: &Clock) -> Value {
        let due = |all: &[Due]| -> Value {
            all.iter()
                .map(|one| {
                    json!({"key": &*one.key, "moment": words::moment(self.language, one.when, zone).say()})
                })
                .collect()
        };
        json!({
            "title": page.title.as_str(),
            "about": page.about.as_ref().map(|about| match about {
                About::Purpose(text) => json!({"purpose": {"text": text.as_str()}}),
                About::Line(text) => json!({"line": {"text": text.as_str()}}),
            }),
            "needs": keys(&page.needs),
            "others": match &page.others {
                Others::ByName(all) => json!({"by_name": {"keys": keys(all)}}),
                Others::ByDay { today, tomorrow, later } => {
                    json!({"by_day": {"today": due(today), "tomorrow": due(tomorrow), "later": due(later)}})
                }
            },
            "paused": keys(&page.paused),
            "left_out": left_out(page.left_out),
            "changes_at": page.changes_at,
        })
    }
}

page_handle!(
    RulesAutomations,
    rules_automations_new,
    rules_automations_handle,
    rules_automations_ask,
    rules_automations_free,
    Live::ask
);

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR: i64 = 3_600_000;

    fn told(key: &str, changes: Value) -> Value {
        let mut told = json!({
            "key": key, "name": key, "line": null, "purpose": null, "kind": null, "fonso": null,
            "reaches_everyone": false, "computer": "Studio", "values": [],
            "stands": {"on": {}}, "needs": null, "held_by_review": false, "last_run": null, "next_run_at": null, "runs_once": false,
        });
        for (name, value) in changes.as_object().unwrap() {
            told[name] = value.clone();
        }
        told
    }

    fn start(all: Value) -> Live {
        let start = serde_json::from_value(json!({"languages": ["en"], "all": all})).unwrap();
        let (live, words) = Live::new(start);
        assert!(words.as_object().unwrap().values().all(Value::is_object));
        live
    }

    fn ask(live: &mut Live, page: Value, typed: &str, now: i64) -> Value {
        let question = json!({"show": {
            "asked": {"typed": typed, "fonsos": [], "workspaces": []}, "now": now, "page": page,
            "clock": [{"from": 0, "seconds": 3_600}, {"from": 100 * HOUR, "seconds": 7_200}],
        }});
        live.ask(serde_json::from_value(question).unwrap())
            .ok()
            .unwrap()
    }

    fn text(sentence: &Value) -> String {
        let pieces = sentence["pieces"].as_array().unwrap();
        pieces
            .iter()
            .map(|piece| {
                let piece = piece.as_object().unwrap().values().next().unwrap();
                if let Some(at) = piece["at"].as_i64() {
                    return format!("{at} {}", piece["form"].as_str().unwrap());
                }
                piece["text"]
                    .as_str()
                    .map_or_else(|| piece["count"].to_string(), str::to_owned)
            })
            .collect()
    }

    #[test]
    fn the_page_a_kind_and_a_search_come_across() {
        let reminders = json!({"id": "remind", "title": "Reminders", "line": "At a chosen time."});
        let reminder = |key, at: i64| {
            told(
                key,
                json!({"kind": reminders, "runs_once": true, "next_run_at": at}),
            )
        };
        let mut live = start(json!([
            reminder("bakery", 17 * HOUR),
            reminder("plants", 23 * HOUR),
            told(
                "backup",
                json!({"last_run": {"at": 1, "failed": true}, "values": ["harbor"]})
            ),
            told("rest", json!({"stands": {"paused": {}}})),
        ]));
        let page = ask(&mut live, json!({"main": {}}), "", 10 * HOUR);
        let page = &page["page"];
        assert_eq!(
            page["needs"],
            json!([{"one": {"key": "backup", "need": "run_failed"}}])
        );
        let kind = &page["running"][0]["kind"];
        assert_eq!(
            (&kind["kind"], &kind["count"]),
            (&json!("remind"), &json!(2))
        );
        // One hour ahead of Greenwich.
        assert_eq!(
            text(&kind["next"]),
            format!("Next: today at {} clock", 17 * HOUR)
        );
        assert_eq!(
            (&page["paused"], &page["changes_at"]),
            (&json!(1), &json!(17 * HOUR))
        );

        let page = ask(&mut live, json!({"kind": {"id": "remind"}}), "", 10 * HOUR);
        let days = &page["kind"]["others"]["by_day"];
        assert_eq!(days["today"][0]["key"], "bakery");
        // The other one is at midnight there, so it's tomorrow's.
        assert_eq!(
            text(&days["tomorrow"][0]["moment"]),
            format!("{} clock", 23 * HOUR)
        );
        assert_eq!(
            ask(&mut live, json!({"kind": {"id": "gone"}}), "", 0),
            json!({"gone": {}})
        );

        let found = ask(&mut live, json!({"main": {}}), "harb", 0);
        assert_eq!(
            found["found"]["rows"],
            json!([{"key": "backup", "says": "harbor", "is_paused": false}])
        );
        let rest = ask(&mut live, json!({"paused": {}}), "", 0);
        assert_eq!(rest["paused"]["keys"], json!(["rest"]));
    }

    #[test]
    fn a_filter_keeps_what_reaches_every_fonso() {
        let maple = json!({"id": "maple", "name": "Maple", "workspace": null});
        let mut live = start(json!([
            told("mine", json!({"fonso": maple})),
            told("all", json!({"fonso": maple, "reaches_everyone": true})),
        ]));
        let question = json!({"show": {
            "asked": {"typed": "", "fonsos": ["juniper"], "workspaces": []}, "now": 0, "page": {"main": {}},
            "clock": [{"from": 0, "seconds": 0}],
        }});
        let page = live.ask(serde_json::from_value(question).unwrap());
        let running = page.ok().unwrap()["page"]["running"].clone();
        assert_eq!(running.as_array().unwrap().len(), 1);
        assert_eq!(running[0]["one"]["key"], "all");
    }

    #[test]
    fn many_failed_are_one_row_and_a_newer_answer_replaces_the_old() {
        let failed = |key: &str| {
            told(
                key,
                json!({"kind": {"id": "watch", "title": "Watch", "line": null}, "last_run": {"at": 1, "failed": true}}),
            )
        };
        let mut live = start(json!([failed("a"), failed("b"), failed("c")]));
        let page = ask(&mut live, json!({"main": {}}), "", 0);
        assert_eq!(
            text(&page["page"]["needs"][0]["several"]["line"]),
            "3 of 3 failed"
        );
        let event = json!({"automations": {"all": []}});
        live.handle(serde_json::from_value(event).unwrap())
            .ok()
            .unwrap();
        let page = ask(&mut live, json!({"main": {}}), "", 0);
        assert_eq!(page["page"]["is_empty"], json!(true));
        let runs =
            live.ask(serde_json::from_value(json!({"runs": {"count": 20, "failed": 3}})).unwrap());
        assert_eq!(text(&runs.ok().unwrap()["runs"]["failed"]), "3 failed");
    }

    #[test]
    fn the_clock_follows_the_persons_zone() {
        let clock = Clock::new(&[
            Turn {
                from: 0,
                seconds: 3_600,
            },
            Turn {
                from: 100 * HOUR,
                seconds: 7_200,
            },
        ])
        .unwrap();
        let hour = |at: i64| {
            clock
                .timestamp_millis_opt(at)
                .unwrap()
                .naive_local()
                .format("%H")
                .to_string()
        };
        assert_eq!(
            (hour(99 * HOUR), hour(100 * HOUR)),
            ("04".into(), "06".into())
        );
        assert_eq!(
            hour(-HOUR),
            "00",
            "before the first turn the first offset counts"
        );
        assert!(
            Clock::new(&[Turn {
                from: 0,
                seconds: 90_000
            }])
            .is_none()
        );
    }
}
