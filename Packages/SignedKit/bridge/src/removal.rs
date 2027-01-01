//! C interface to the shared rules for one open removal question.

use remove_computer::{Copies, KeyList, Say as Context, Why, copies_again, offer, offered};
use sentences::Language;
use serde_json::{Value, json};

use crate::{
    Reply,
    rules_handle::{BadRequest, page_handle},
    say::Say,
};
use wire::{Event, Info, Kept, Question, Start};

mod projection;
mod wire;

struct Live {
    start: Start,
    copies: Copies,
    list: Option<KeyList>,
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        let mut live = Self {
            start,
            copies: Copies::default(),
            list: None,
        };
        let turn = live.turn();
        (live, turn)
    }

    fn handle(&mut self, event: Event) -> Result<Value, BadRequest> {
        let rules = &mut self.start.rules;
        match event {
            Event::Press { now } => {
                rules.press(now);
            }
            Event::KeyMade { number, keyed, now } => rules.key_made(number, keyed.into(), now),
            Event::Signed {
                number,
                signed,
                now,
            } => rules.signed(number, signed.into(), now),
            Event::Came { number, came, now } => rules.came(number, came.reply()?, now),
            Event::CopiesChecked { result } => {
                let result = serde_json::from_slice(&result.0).map_err(|_| BadRequest("result"))?;
                self.copies.checked(&result);
            }
            Event::CopiesNamed { result, kept } => {
                let result = serde_json::from_slice(&result.0).map_err(|_| BadRequest("result"))?;
                let kept = kept.as_deref().map(read_list).transpose()?;
                if rules.removed().is_some() {
                    self.list = KeyList::new(&self.start.words.name, &result).map(|new| {
                        if let Some(mut old) = kept {
                            old.renew(new);
                            old
                        } else {
                            new
                        }
                    });
                }
            }
        }
        Ok(self.turn())
    }

    fn turn(&mut self) -> Value {
        let Start {
            rules,
            words,
            fingerprint,
        } = &mut self.start;
        let step = rules.next_step().say();
        let removed = rules.removed();
        let fonsos: Vec<_> = words.fonsos.iter().map(String::as_str).collect();
        let context = Context {
            language: Language::choose(&words.languages),
            name: &words.name,
            fonsos: &fonsos,
            loses: words.loses,
            why: words
                .not_mine
                .as_ref()
                .map_or(Why::Gone, |it| Why::NotMine {
                    by: it.by.as_deref(),
                }),
            keys: self.list.as_ref(),
        };
        let check = removed
            .is_none()
            .then(|| fingerprint.as_deref().map(Copies::check))
            .flatten();
        let names = removed.is_some().then(|| self.copies.names()).flatten();
        json!({
            "step": step, "page": rules.page(&context).say(), "is_busy": rules.is_busy(),
            "removed": removed.map(Say::say), "copies_check": check.map(|value| value.to_string()),
            "copies_names": names.map(|value| value.to_string()), "key_list": self.list.as_ref().map(keep_list),
        })
    }

    fn ask(&mut self, question: Question) -> Value {
        match question {
            Question::OthersLeft { list } => {
                let list: Vec<_> = list.iter().map(Into::into).collect();
                json!(self.start.rules.others_left(&list))
            }
        }
    }
}

page_handle!(
    RulesRemoval,
    rules_removal_new,
    rules_removal_handle,
    rules_removal_ask,
    rules_removal_free
);

fn read_list(value: &str) -> Result<KeyList, BadRequest> {
    serde_json::from_str(value).map_err(|_| BadRequest("list"))
}

fn keep_list(list: &KeyList) -> String {
    serde_json::to_string(list).expect("key lists can be written as JSON")
}

/// Projects a kept list, optionally changing one row. An invalid request changes nothing.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_removal_key_list(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { crate::input(request, len) };
    let says = crate::rules_handle::run(&mut Some(()), request, |_, kept: Kept| {
        let mut list = read_list(&kept.list)?;
        if let Some(row) = kept.row {
            list.press(row);
        }
        let language = Language::choose(&kept.languages);
        Ok(json!({
            "list": keep_list(&list), "page": list.page(language).say(),
            "left": list.left(language).say(), "is_done": list.is_done(),
        }))
    });
    unsafe { reply.write(says) };
}

/// Reads the route metadata, whether the service offers removal, a sentence for the offer, or whether the vault's reply lets the app ask again.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_removal_info(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the pointers for this call.
    let request = unsafe { crate::input(request, len) };
    let (_, says) = crate::rules_handle::start(request, |info: Info| {
        let value = match info {
            Info::Routes {} => {
                json!({"ask_path": remove_computer::ASK_PATH, "send_path": remove_computer::SEND_PATH, "feature_header": remove_computer::HEADERS[0], "headers": remove_computer::HEADERS})
            }
            Info::Offered { header } => json!(offered(&header)),
            Info::CopiesAgain { result } => {
                json!(serde_json::from_slice(&result.0).is_ok_and(|value| copies_again(&value)))
            }
            Info::Offer {
                offer: which,
                languages,
            } => offer(which.into(), sentences::Language::choose(&languages)).say(),
        };
        ((), value)
    });
    unsafe { reply.write(says) };
}
