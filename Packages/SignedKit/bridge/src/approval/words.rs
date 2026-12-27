//! The sentences on an approval page, as JSON. A name of one of the person's Fonsos, computers, projects or workspaces comes from the app,
//! which knows them; the rest is in the shared crate.
//!
//! A sentence is the list of its parts. Its key stays here, because the app only draws.

use std::collections::BTreeMap;

use approval_words::*;
use phone_approval::Page;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::say::{Say, enums, members, object, structs};

/// What the app knows that isn't a rule of a request.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct AppSays {
    device: DeviceSays,
    check: CheckSays,
    /// Each of these by its id.
    computers: BTreeMap<String, String>,
    fonsos: BTreeMap<String, String>,
    projects: BTreeMap<String, String>,
    workspaces: BTreeMap<String, String>,
    providers: BTreeMap<String, String>,
    /// What the vault's list calls a saved key.
    saved: BTreeMap<String, String>,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum DeviceSays {
    Iphone,
    Ipad,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum CheckSays {
    FaceId,
    TouchId,
    ScreenLock,
}

impl Default for AppSays {
    fn default() -> Self {
        Self {
            device: DeviceSays::Iphone,
            check: CheckSays::ScreenLock,
            computers: BTreeMap::new(),
            fonsos: BTreeMap::new(),
            projects: BTreeMap::new(),
            workspaces: BTreeMap::new(),
            providers: BTreeMap::new(),
            saved: BTreeMap::new(),
        }
    }
}

impl AppSays {
    /// Puts words to something with what the app knows.
    pub fn with<T>(&self, put: impl FnOnce(&App<'_>) -> T) -> T {
        put(&App {
            language: Language::English,
            check: match self.check {
                CheckSays::FaceId => CheckBy::FaceId,
                CheckSays::TouchId => CheckBy::TouchId,
                CheckSays::ScreenLock => CheckBy::ScreenLock,
            },
            device: match self.device {
                DeviceSays::Iphone => Device::IPhone,
                DeviceSays::Ipad => Device::IPad,
            },
            computer: &|id| self.computers.get(id).cloned(),
            fonso: &|id| self.fonsos.get(id).cloned(),
            project: &|id| self.projects.get(id).cloned(),
            workspace: &|id| self.workspaces.get(id).cloned(),
            provider: &|id| self.providers.get(id).cloned(),
            saved: &|id| self.saved.get(id).cloned(),
        })
    }

    pub fn page(&self, shown: &Page) -> Value {
        self.with(|app| page(shown, app)).say()
    }
}

impl Say for Sentence {
    fn say(&self) -> Value {
        let Self { key: _, parts } = self;
        parts.say()
    }
}

/// Two things that belong together, such as a value before and after.
impl<A: Say, B: Say> Say for (A, B) {
    fn say(&self) -> Value {
        json!([self.0.say(), self.1.say()])
    }
}

structs! {
    Shown { head, state, settled, line, question, end, continue_until, silence, details, media, spends_for, lookalikes, field, sections, ticks,
            to_read, programs, options, only_decline, danger, signed, try_again, send_again, open_permissions }
    Heading { title, line, spoken }
    Head { title, work, place, asked_on, calls_itself, filed_by }
    SettledWords { at, always_allowed, replaced, open_newer }
    Details { in_their_words, keeps_running, source, trial, sign_in, comparison, capabilities }
    ComparisonWords { title, rows, rest }
    FieldWords { hint, sealed, note }
    SectionWords { limit, missing, full, rows }
    RowWords { stays_out, more, no_longer_follows }
    TicksWords { title, reason, permissions }
    PermissionWords { computers, replaces }
    TextWords { label, status }
    ProgramWords { title, project, programs, worktrees, note }
    OptionWords { title, hint, pale, then_a_tap, waits, permission }
    CheckWords { title, line }
    MediaWords { kind, model, cost, project, asked_by, crossed_title, crossed, may_cost_more, only_this_one }
    LabelledWords { label, value }
    CrossedRow { covers, title, amounts }
    SpendsFor { covers, title }
    SettingsWords { changes, exact, safety, replaces, policies, programs_title, starts, files_title, files, projects_title,
                    effects_title, effects, modules, rollback, not_shown }
    ChangeWords { module, values, sources, applies, loosens }
    PolicyWords { title, note, entries, programs }
    EntryWords { title, before, after }
    StartWords { title, note, programs }
    RollbackWords { title, approved_then, on_disk_now }
    SignedWords { question, asker_note, requests, lengths, lengths_title, reach, covers, lasts_long, yes, no_yes, open_settings,
                  permissions, settings, install, vault }
    RequestWords { unreadable, switch, destination, undoable, why, expects, asked_from, signs_in }
    DestinationWords { title, key_place }
    SignedPermission { rows, computers, lasts, replaces }
    PermissionRow { holder, subject, unnamed, resource, effects, methods, destination, signs_in }
    InstallWords { runs_on, version, allows, requests, says_itself, source, trial, comparison, capabilities }
    InstallRequestWords { subject, destination, methods, lasts }
    VaultWords { grants, asked_name, lasts }
}

enums! {
    Part {
        Self::Words(text) => "words" (text),
        Self::Name { text, of } => "name" (text, of),
        Self::Quoted(text) => "quoted" (text),
        Self::Plain(text) => "plain" (text),
        Self::Moment(moment) => "moment" (moment),
        Self::Number(number) => "number" (number),
        Self::Money(text) => "money" (text),
    }
    Whose {
        Self::Fonso(id) => "fonso" (id),
        Self::Computer(id) => "computer" (id),
        Self::Plugin(id) => "plugin" (id),
        Self::Program => "program" (),
        Self::Service(id) => "service" (id),
        Self::Project(id) => "project" (id),
        Self::Workspace(id) => "workspace" (id),
        Self::Thing => "thing" (),
    }
    Moment {
        Self::Left { until } => "left" (until),
        Self::At { at } => "at" (at),
    }
    CheckTitle {
        Self::Card(text) => "card" (text),
        Self::App(text) => "app" (text),
    }
    SettingValue {
        Self::App(text) => "app" (text),
        Self::Own(text) => "own" (text),
    }
    Covers {
        Self::Fonso(id) => "fonso" (id),
        Self::Project(id) => "project" (id),
        Self::Workspace(id) => "workspace" (id),
        Self::SignIn => "sign_in" (),
        Self::Everyone => "everyone" (),
    }
}
