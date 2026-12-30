//! Names for private Rust identifiers. Only the handle that issued a number can turn it back into an identifier.

use std::collections::BTreeMap;

use phone_approval::*;
use serde_json::Value;

use super::{say::Binary, words::AppSays};
use crate::say::{Say, members, object};

#[derive(Default)]
pub(super) struct Ids {
    last: u64,
    reads: BTreeMap<u64, ReadId>,
    checks: BTreeMap<u64, CheckId>,
    answers: BTreeMap<u64, AnswerId>,
    handed: BTreeMap<u64, AnswerId>,
    signs: BTreeMap<u64, (SignId, Phase)>,
    text_open: Option<TextId>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Signing,
    Introducing,
    Introduced,
}

pub(super) enum End {
    Read(ReadId),
    Check(CheckId),
    Answer(AnswerId),
    Handed(AnswerId),
    Signed(SignId),
    Introduced(SignId, Introduced),
    Text(TextId),
    Nothing,
}

fn next(last: &mut u64) -> u64 {
    *last = last.checked_add(1).expect("approval identifiers exhausted");
    *last
}

fn name<T: Copy + Eq>(last: &mut u64, table: &mut BTreeMap<u64, T>, id: T) -> u64 {
    if let Some((&number, _)) = table.iter().find(|&(_, other)| *other == id) {
        return number;
    }
    let number = next(last);
    table.insert(number, id);
    number
}

impl Ids {
    pub fn read(&self, number: u64) -> Option<ReadId> {
        self.reads.get(&number).copied()
    }
    pub fn check(&self, number: u64) -> Option<CheckId> {
        self.checks.get(&number).copied()
    }
    pub fn answer(&self, number: u64) -> Option<AnswerId> {
        self.answers.get(&number).copied()
    }
    pub fn handed(&self, number: u64) -> Option<AnswerId> {
        self.handed.get(&number).copied()
    }
    pub fn signed(&self, number: u64) -> Option<SignId> {
        self.sign_at(number, Phase::Signing)
    }
    pub fn introduced(&self, number: u64) -> Option<SignId> {
        self.sign_at(number, Phase::Introducing)
    }
    pub fn text_open(&self, number: u64) -> Option<TextId> {
        self.text_open.filter(|text| text.0 == number)
    }
    pub fn no_text_opening(&mut self) {
        self.text_open = None;
    }

    fn sign_at(&self, number: u64, phase: Phase) -> Option<SignId> {
        let &(id, seen) = self.signs.get(&number)?;
        (seen == phase).then_some(id)
    }

    fn sign_name(&mut self, id: SignId, phase: Phase) -> u64 {
        if let Some((&number, (_, seen))) = self.signs.iter_mut().find(|(_, value)| value.0 == id) {
            *seen = phase;
            return number;
        }
        let number = next(&mut self.last);
        // The machine has only one ceremony. Once it asks for another signature, no end can match an older ceremony.
        self.signs.clear();
        self.signs.insert(number, (id, phase));
        number
    }

    pub fn end(&self, event: &Event) -> End {
        match *event {
            Event::Read(id, _) => End::Read(id),
            Event::Checked(id, _, _) => End::Check(id),
            Event::Answered(id, _) => End::Answer(id),
            Event::Handed(id, _) => End::Handed(id),
            Event::Signed(id, _, _) => End::Signed(id),
            Event::Introduced(id, end) => End::Introduced(id, end),
            Event::TextCame(id, _) => End::Text(id),
            Event::Open(_)
            | Event::Close
            | Event::Tap(_)
            | Event::Folded
            | Event::FieldChanged {
                version: _,
                bytes: _,
            }
            | Event::Send(_)
            | Event::Sealed {
                version: _,
                sealed: _,
            }
            | Event::Pick {
                version: _,
                section: _,
                thing: _,
                on: _,
            }
            | Event::Allow(_)
            | Event::Switch {
                version: _,
                thing: _,
                on: _,
            }
            | Event::Length {
                version: _,
                length: _,
            }
            | Event::Worktrees { version: _, on: _ }
            | Event::ChooseFolder {
                version: _,
                option: _,
            }
            | Event::Listed(_)
            | Event::Came(_)
            | Event::LookAgain
            | Event::TextWasRead(_)
            | Event::RowsWereRead(_)
            | Event::InFront(_)
            | Event::ConnectionEnded
            | Event::Names(_)
            | Event::AppProof {
                computer: _,
                proof: _,
            }
            | Event::Signing(_)
            | Event::Vault(_)
            | Event::Standing { .. }
            | Event::Tick => End::Nothing,
        }
    }

    pub fn finish(&mut self, end: End) {
        match end {
            End::Read(id) => self.reads.retain(|_, other| *other != id),
            End::Check(id) => self.checks.retain(|_, other| *other != id),
            // These ends are mandatory even after close or a timeout. The entries are only the calls still outstanding.
            End::Answer(id) => self.answers.retain(|_, other| *other != id),
            End::Handed(id) => self.handed.retain(|_, other| *other != id),
            // A signature that introduces a key leaves the same id in the next phase. Only the old phase ends.
            End::Signed(id) => self.signs.retain(|_, other| *other != (id, Phase::Signing)),
            End::Introduced(id, Introduced::NotTaken) => self
                .signs
                .retain(|_, other| *other != (id, Phase::Introducing)),
            End::Introduced(id, Introduced::Taken) => {
                // In the background, the ceremony still waits to sign. It may emit EndSign until the app returns.
                if let Some((_, phase)) = self
                    .signs
                    .values_mut()
                    .find(|entry| **entry == (id, Phase::Introducing))
                {
                    *phase = Phase::Introduced;
                }
            }
            End::Text(id) if self.text_open == Some(id) => self.text_open = None,
            End::Text(_) | End::Nothing => {}
        }
    }

    /// `page` is the page after this turn. A check says for what it asks, and that stands on the page. `machine` knows which answer
    /// has to be on the disk before it leaves.
    pub fn say(
        &mut self,
        action: &Action,
        page: Option<&PageReading<'_>>,
        app: &AppSays,
        machine: &Approval,
    ) -> Value {
        macro_rules! action {
            ($tag:literal: $($field:ident),* $(,)?) => { object(&[($tag, &members!($($field),*))]) };
        }
        match action {
            Action::Seal(ToSeal {
                version,
                public_key,
                info,
                max_bytes,
            }) => {
                let (public_key, info) = (&Binary(public_key), &Binary(info));
                action!("seal": version, public_key, info, max_bytes)
            }
            Action::Read(id, call) => {
                let number = &name(&mut self.last, &mut self.reads, *id);
                // Reads have no cancel action when replaced or timed out. Dropping the oldest outstanding number is
                // equivalent to having no reply for that call; it cannot be confused with a newer call.
                if self.reads.len() > 128 {
                    self.reads.pop_first();
                }
                action!("read": number, call)
            }
            Action::OpenText(number, call) => {
                // When a new opening starts the machine stops waiting for the earlier one.
                self.text_open = Some(*number);
                action!("open_text": number, call)
            }
            Action::ShowText(text) => {
                let OpenedText { number, paragraphs } = &**text;
                action!("show_text": number, paragraphs)
            }
            Action::Check(check) => {
                let number = &name(&mut self.last, &mut self.checks, check.number);
                let words = &app.with(|app| approval_words::check(check, page, app));
                action!("check": number, words)
            }
            Action::EndCheck(id) => {
                let number = &self
                    .checks
                    .iter()
                    .find_map(|(&number, &other)| (other == *id).then_some(number))
                    .expect("an ended check was previously requested");
                self.checks.remove(number);
                action!("end_check": number)
            }
            Action::Sign(sign) => {
                let Sign { id, words, bytes } = &**sign;
                let id = &self.sign_name(*id, Phase::Signing);
                let bytes = &Binary(bytes);
                let words = &app.with(|app| approval_words::sign(words, app));
                action!("sign": id, words, bytes)
            }
            Action::SignByTap(sign) => {
                let SignByTap { id, key, bytes } = &**sign;
                let id = &self.sign_name(*id, Phase::Signing);
                let bytes = &Binary(bytes);
                action!("sign_by_tap": id, key, bytes)
            }
            Action::Introduce(introduce) => {
                let Introduce {
                    id,
                    key,
                    statement,
                    signature,
                } = &**introduce;
                let id = &self.sign_name(*id, Phase::Introducing);
                let (statement, signature) = (&Binary(statement), &Binary(signature));
                action!("introduce": id, key, statement, signature)
            }
            Action::EndSign(id) => {
                let id = &self
                    .signs
                    .iter()
                    .find_map(|(&number, &(other, _))| (other == *id).then_some(number))
                    .expect("an ended signature was previously requested");
                self.signs.remove(id);
                action!("end_sign": id)
            }
            Action::ToTheVault(to) => {
                let ToTheVault {
                    number,
                    computer,
                    id,
                    round,
                    vault,
                    call,
                    params,
                    requests,
                    all_or_nothing,
                    answer,
                    tapped,
                    until,
                } = &**to;
                let number = &name(&mut self.last, &mut self.handed, *number);
                action!("to_the_vault": number, computer, id, round, vault, call, params, requests, all_or_nothing, answer, tapped, until)
            }
            Action::Note(note) => action!("note": note),
            Action::Answer {
                number,
                call,
                until,
                sealed,
                sealed_after_check,
            } => {
                let transfer = &machine.transfer_attempt(*number).cloned();
                let number = &name(&mut self.last, &mut self.answers, *number);
                action!("answer": number, call, until, sealed, sealed_after_check, transfer)
            }
        }
    }
}
