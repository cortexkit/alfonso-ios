//! Another model for a Fonso, from the pick to the moment that the app can send it: the rules of the crate `model-change`.
//!
//! One handle holds one choice at a time. A request is one event:
//!
//! | Event | Members |
//! |---|---|
//! | `pick` | `facts`: a new choice |
//! | `waiting` | `change` (base64) and `facts`: the choice of the row of a change that waits |
//! | `facts` | `facts`, after any of them has changed |
//! | `costs` | `id`, and `answer`: `{"answer": {"body": base64}}`, `{"lost": {}}` or `{"not_offered": {}}` |
//! | `press` | `button`, as in the sheet |
//! | `slow` | none, [`OPENS_AFTER`] after a `pick` |
//!
//! `ok` is `{"does": … or null, "sheet": … or null}`, with `does` as `{"read": {"id"}}`,
//! `{"send": {"model", "model_from", "model_basis"}}` or `{"close": {}}`. The row of a waiting change needs no choice, so it's a call of
//! its own: `{"change": base64, "facts": …}` gives `{"row": … or null}`.

use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
};

use cause_words::{Where, on_computer};
use model_change::{
    About, Around, ButtonId, Choosing, CostsAnswer, Does, Facts, Line, LineKind, Model,
    ModelChange, OPENS_AFTER, Pays, Price, Row, Selection, Sheet, Turn, row,
};
use sentences::{Language, Of, Piece, Sentence};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply,
    bytes::Bytes,
    causes::{ComputerSays, NamesSay},
    input,
    say::Say,
};

/// The choice of one chat, or nothing before the first one.
#[derive(Default)]
pub struct RulesModelChange {
    choosing: Option<(Choosing, Near)>,
    /// How many choices there were. Each one counts its readings from the start, so an id outside carries this number, too, and the
    /// answer to an earlier choice's reading can't be taken for one of this choice.
    choices: u64,
}

/// The readings of one choice are far fewer than this.
const READS: u64 = 1 << 32;

impl RulesModelChange {
    fn begin(&mut self, choosing: Choosing, near: Near) {
        self.choosing = Some((choosing, near));
        self.choices += 1;
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Event {
    Pick { facts: FactsSay },
    Waiting { change: Bytes, facts: FactsSay },
    Facts { facts: FactsSay },
    Costs { id: u64, answer: AnswerSays },
    Press { button: String },
    Slow {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RowAsked {
    change: Bytes,
    facts: FactsSay,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum AnswerSays {
    Answer { body: Bytes },
    Lost {},
    NotOffered {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FactsSay {
    /// The languages of the app, the wanted one first.
    languages: Vec<String>,
    /// The Fonso's name. Null for a chat without one.
    fonso: Option<String>,
    picked: ModelSays,
    current: ModelSays,
    pays: PaysSays,
    turn: TurnSays,
    around: AroundSays,
}

/// The computer that the chat is on, and what the app calls the things that a reason can name.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AroundSays {
    computer: ComputerSays,
    names: NamesSay,
}

/// The same with the language in which the computer is named.
struct Near {
    on: Where,
    names: NamesSay,
}

impl Near {
    fn around(&self) -> Around<'_> {
        Around {
            on: self.on.clone(),
            names: &self.names,
        }
    }
}

/// A selection, what the app calls the model alone, and what it calls it with its effort and speed.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ModelSays {
    selection: Selection,
    name: String,
    full: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum PaysSays {
    Unknown {},
    Plan { name: Option<String> },
    ByUse { price: Option<PriceSays> },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PriceSays {
    nanos_per_million: u64,
    currency: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum TurnSays {
    None {},
    Running {
        run_id: Option<String>,
    },
    WaitingForLimit {
        run_id: Option<String>,
        resets_at_ms: Option<i64>,
    },
}

impl FactsSay {
    fn read(self) -> (Facts, Near) {
        let says = self;
        let language = Language::choose(&says.languages);
        let model = |says: ModelSays| Model {
            name: says.name,
            full: Sentence {
                language,
                pieces: vec![Piece::Name {
                    text: says.full,
                    of: Of::Model,
                    id: Some(says.selection.model.clone()),
                }],
            },
            selection: says.selection,
        };
        let facts = Facts {
            language,
            about: says.fonso.map_or(About::ThisChat, About::Fonso),
            picked: model(says.picked),
            current: model(says.current),
            pays: match says.pays {
                PaysSays::Unknown {} => Pays::Unknown,
                PaysSays::Plan { name } => Pays::Plan(name),
                PaysSays::ByUse { price } => Pays::ByUse(price.map(|price| Price {
                    nanos_per_million: price.nanos_per_million,
                    currency: price.currency,
                })),
            },
            turn: match says.turn {
                TurnSays::None {} => Turn::None,
                TurnSays::Running { run_id } => Turn::Running { run_id },
                TurnSays::WaitingForLimit {
                    run_id,
                    resets_at_ms,
                } => Turn::WaitingForLimit {
                    run_id,
                    resets_at_ms,
                },
            },
        };
        let AroundSays { computer, names } = says.around;
        let on = on_computer(&computer.name, computer.id.as_deref(), language);
        (facts, Near { on, names })
    }
}

const BUTTONS: [ButtonId; 7] = [
    ButtonId::Now,
    ButtonId::AfterTurn,
    ButtonId::Change,
    ButtonId::Keep,
    ButtonId::TryAgain,
    ButtonId::Cancel,
    ButtonId::Close,
];

/// An error names a value inside the event that can't be read. Nothing has changed then.
fn handle(rules: &mut RulesModelChange, event: Event) -> Result<Value, &'static str> {
    let does = match event {
        Event::Pick { facts } => {
            let (facts, near) = facts.read();
            let (choosing, does) = Choosing::pick(facts);
            rules.begin(choosing, near);
            Some(does)
        }
        Event::Waiting { change, facts } => {
            let change = ModelChange::read(&change.0).ok_or("change")?;
            let (facts, near) = facts.read();
            let (choosing, does) = Choosing::waiting(change, facts);
            rules.begin(choosing, near);
            does
        }
        event => match &mut rules.choosing {
            None => None,
            Some((choosing, near)) => match event {
                Event::Facts { facts } => {
                    let (facts, now) = facts.read();
                    *near = now;
                    choosing.facts(facts)
                }
                Event::Costs { id, .. } if id / READS != rules.choices => None,
                Event::Costs { id, answer } => choosing.costs(
                    id % READS,
                    match &answer {
                        AnswerSays::Answer { body } => CostsAnswer::Answer(&body.0),
                        AnswerSays::Lost {} => CostsAnswer::Lost,
                        AnswerSays::NotOffered {} => CostsAnswer::NotOffered,
                    },
                ),
                Event::Press { button } => {
                    let button = BUTTONS
                        .into_iter()
                        .find(|one| one.as_str() == button)
                        .ok_or("button")?;
                    choosing.press(button)
                }
                Event::Slow {} => {
                    choosing.slow();
                    None
                }
                Event::Pick { .. } | Event::Waiting { .. } => None,
            },
        },
    };
    let sheet = rules
        .choosing
        .as_ref()
        .and_then(|(choosing, near)| choosing.sheet(&near.around()));
    Ok(
        json!({"does": does.as_ref().map(|does| does_says(does, rules.choices)), "sheet": sheet.as_ref().map(sheet_says)}),
    )
}

fn does_says(does: &Does, choice: u64) -> Value {
    match does {
        Does::Read(id) => json!({"read": {"id": choice * READS + id}}),
        Does::Send {
            model,
            model_from,
            model_basis,
        } => json!({"send": {
            "model": model,
            "model_from": model_from.map(|from| from.as_str()),
            "model_basis": model_basis,
        }}),
        Does::Close => json!({"close": {}}),
    }
}

fn sheet_says(
    Sheet {
        title,
        lines,
        buttons,
    }: &Sheet,
) -> Value {
    json!({
        "title": title.say(),
        "lines": lines.iter().map(|Line { says, kind }| json!({
            "says": says.say(),
            "kind": match kind {
                LineKind::Reading => "reading",
                LineKind::Holds => "holds",
                LineKind::Cost => "cost",
                LineKind::Problem => "problem",
            },
        })).collect::<Vec<_>>(),
        "buttons": buttons.iter().map(|button| json!({
            "id": button.id.as_str(),
            "title": button.title.say(),
            "below": button.below.iter().map(Say::say).collect::<Vec<_>>(),
            "filled": button.filled,
        })).collect::<Vec<_>>(),
    })
}

fn row_says(
    Row {
        text,
        problem,
        keep,
    }: &Row,
) -> Value {
    json!({"text": text.say(), "problem": problem, "keep": keep.say()})
}

/// How long the app waits before the event `slow`, in milliseconds.
#[unsafe(no_mangle)]
pub extern "C" fn rules_model_change_opens_after() -> u64 {
    u64::try_from(OPENS_AFTER.as_millis()).unwrap_or(u64::MAX)
}

/// Makes the rules for one chat, or returns NULL if the library fails.
#[unsafe(no_mangle)]
pub extern "C" fn rules_model_change_new() -> *mut RulesModelChange {
    catch_unwind(|| Box::into_raw(Box::new(RulesModelChange::default()))).unwrap_or(ptr::null_mut())
}

/// Handles one event. A request that can't be read changes nothing. A panic ends the choice, never the app.
///
/// # Safety
/// `rules` is NULL or comes from [`rules_model_change_new`], and nobody else uses it during the call. `request` is NULL or points to
/// `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_model_change_handle(
    rules: *mut RulesModelChange,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises both.
    let (rules, request) = unsafe { (rules.as_mut(), input(request, len)) };
    let bad = |part| json!({"refused": {"bad_request": {"part": part}}});
    let says = match (rules, serde_json::from_slice(request)) {
        (None, _) => bad("rules"),
        (_, Err(_)) => bad("event"),
        (Some(rules), Ok(event)) => match catch_unwind(AssertUnwindSafe(|| handle(rules, event))) {
            Ok(Ok(says)) => json!({"ok": says}),
            Ok(Err(part)) => bad(part),
            Err(_) => {
                rules.choosing = None;
                json!({"refused": {"panicked": {}}})
            }
        },
    };
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(Reply::new(says.to_string())) };
}

/// The row of a change that waits, or that was tried and didn't happen.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_model_change_row(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises it.
    let request = unsafe { input(request, len) };
    let says = catch_unwind(|| {
        let asked: RowAsked = serde_json::from_slice(request).ok()?;
        // A change that can't be read has no row: the app's own line stays.
        let change = ModelChange::read(&asked.change.0);
        let (facts, near) = asked.facts.read();
        let row = row(change.as_ref(), &facts, &near.around());
        Some(json!({"ok": {"row": row.as_ref().map(row_says)}}))
    });
    let says = match says {
        Ok(says) => says.unwrap_or_else(|| json!({"refused": {"bad_request": {"part": "row"}}})),
        Err(_) => json!({"refused": {"panicked": {}}}),
    };
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(Reply::new(says.to_string())) };
}

/// Frees the rules of one chat. NULL does nothing.
///
/// # Safety
/// `rules` is NULL or comes from [`rules_model_change_new`], wasn't freed yet, and nobody uses it any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_model_change_free(rules: *mut RulesModelChange) {
    // SAFETY: the caller promises what `free` needs.
    unsafe { crate::free(rules) };
}

#[cfg(test)]
mod tests;
