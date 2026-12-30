//! What a card says, as JSON.
//!
//! The crate's types have no `Serialize`, and this is all that is known about them here. **Each is taken apart by name and
//! without a rest,** so that a field or a variant that the crate adds stops the build in this file and is never lost on
//! the way to the screen.

use phone_signed::{
    Ability, Applies, Asker, Automation, Change, Choice, ChoiceGrant, Clock, Compared, Computer,
    Decision, Destination, Effect, Entry, Facts, File, FileOperation, FileScope, FileState,
    ForTheVault, Holder, Install, InstallPermission, InstallRequest, InstallWants, Lasts, Launch,
    ModuleEffect, ModuleStart, Named, Needs, NotHere, NothingOn, OnlyNo, Part, Permission,
    PermissionLine, Policy, ProgramChange, ProgramFile, Reach, Record, RefusedRow,
    ReplacesUnreadable, Request, Resource, ResourceKind, RollbackProgram, Row, Rule, RunsOn,
    SafetyLevel, SafetyLevelChange, SecretUse, Settings, SignedCard, Source, Subject, SubjectKind,
    TakesEffect, TimeState, Timing, Transition, Undoable, Use, Value as Shown, Vault, VaultAccess,
    VaultCall, VaultChange, VaultEntries, VaultFirst, VaultGrant, VaultRequest, VaultRight, Wants,
    Who,
};
use serde_json::{Value, json};

/// Something that can stand in a reply.
pub(crate) trait Say {
    fn say(&self) -> Value;
}

macro_rules! plain {
    ($($type:ty)*) => {$(
        impl Say for $type {
            fn say(&self) -> Value {
                (*self).into()
            }
        }
    )*};
}

plain! { bool i64 u64 u16 usize &'static str }

/// What is JSON already.
impl Say for Value {
    fn say(&self) -> Value {
        self.clone()
    }
}

impl Say for String {
    fn say(&self) -> Value {
        self.as_str().into()
    }
}

impl<T: Say> Say for Option<T> {
    fn say(&self) -> Value {
        self.as_ref().map_or(Value::Null, Say::say)
    }
}

impl<T: Say> Say for Vec<T> {
    fn say(&self) -> Value {
        self.iter().map(Say::say).collect()
    }
}

impl<T: Say, const COUNT: usize> Say for [T; COUNT] {
    fn say(&self) -> Value {
        self.as_slice().say()
    }
}

impl<T: Say> Say for [T] {
    fn say(&self) -> Value {
        self.iter().map(Say::say).collect()
    }
}

/// An object with these members. It's one function for all types, because written out in each it would be a tenth of the
/// library.
#[inline(never)]
pub(crate) fn object(members: &[(&str, &dyn Say)]) -> Value {
    let member = |(name, value): &(&str, &dyn Say)| ((*name).to_owned(), value.say());
    Value::Object(members.iter().map(member).collect())
}

/// An object with these members, named as the variables are.
macro_rules! members {
    ($($field:ident),*) => {
        object(&[$((stringify!($field), $field as &dyn Say)),*])
    };
}

macro_rules! structs {
    ($($type:ident { $($field:ident),* $(,)? })*) => {$(
        impl Say for $type {
            fn say(&self) -> Value {
                let Self { $($field),* } = self;
                members!($($field),*)
            }
        }
    )*};
}

/// Enums of which a variant can carry something. Each variant is an object with one member.
macro_rules! enums {
    ($($type:ident { $($variant:pat => $name:literal ($($field:ident),*),)* })*) => {$(
        impl Say for $type {
            fn say(&self) -> Value {
                match self {
                    $($variant => object(&[($name, &members!($($field),*))]),)*
                }
            }
        }
    )*};
}

/// Enums of mere words.
macro_rules! words {
    ($($type:ident { $($variant:ident => $word:literal,)* })*) => {$(
        impl Say for $type {
            fn say(&self) -> Value {
                match self {
                    $(Self::$variant => $word.into(),)*
                }
            }
        }
    )*};
}

pub(crate) use {enums, members, structs, words};

impl Say for SignedCard {
    fn say(&self) -> Value {
        let choices: Vec<&Choice> = self.choices().collect();
        json!({
            "id": self.id().to_owned().say(),
            "facts": self.facts().map(Say::say),
            "only_no": self.only_no().say(),
            "choices": choices.into_iter().map(Say::say).collect::<Value>(),
            "on": self.on().say(),
            "nothing_on": self.nothing_on().say(),
            "ends_at_ms": self.ends_at_ms().say(),
            "vault_first": self.vault_first().say(),
            "needs": self.needs().say(),
            "signs_a_list": self.signs_a_list(),
            "takes_a_list": self.takes_a_list(),
        })
    }
}

/// Its members are private, so a new one doesn't stop the build here. What the crate says about it is these four.
impl Say for ChoiceGrant {
    fn say(&self) -> Value {
        json!({
            "permission": self.permission().say(),
            "lines": self.lines().say(),
            "lasts": self.lasts().say(),
            "takes_a_tap": self.takes_a_tap(),
        })
    }
}

/// What a card's switches change of what it says. All else about it stays.
pub(crate) fn switches(card: &SignedCard) -> Value {
    let choices: Vec<&Choice> = card.choices().collect();
    json!({
        "choices": choices.into_iter().map(Say::say).collect::<Value>(),
        "on": card.on().say(),
        "nothing_on": card.nothing_on().say(),
        "ends_at_ms": card.ends_at_ms().say(),
    })
}

enums! {
    OnlyNo {
        OnlyNo::Unreadable(part) => "unreadable"(part),
        OnlyNo::Contradiction(part) => "contradiction"(part),
        OnlyNo::HiddenCharacters => "hidden_characters"(),
        OnlyNo::HiddenValue => "hidden_value"(),
        OnlyNo::UnknownWord(part) => "unknown_word"(part),
        OnlyNo::NewerVersion => "newer_version"(),
        OnlyNo::MoreThanShown => "more_than_shown"(),
        OnlyNo::Choices => "choices"(),
        OnlyNo::NeedsMore => "needs_more"(),
        OnlyNo::TooManyThings(count) => "too_many_things"(count),
        OnlyNo::OtherComputer => "other_computer"(),
        OnlyNo::OtherVault => "other_vault"(),
        OnlyNo::NoFonso => "no_fonso"(),
    }
    Facts {
        Facts::Permission(permission) => "permission"(permission),
        Facts::Permissions(permissions) => "permissions"(permissions),
        Facts::Settings(settings) => "settings"(settings),
        Facts::Install(install) => "install"(install),
        Facts::SecretUse(secret_use) => "secret_use"(secret_use),
        Facts::VaultAccess(vault_access) => "vault_access"(vault_access),
        // The page needs only its sentences, which come with the words of the card.
        Facts::RecoveryTransfer(_) => "recovery_transfer"(),
    }
    Lasts {
        Lasts::Once => "once"(),
        Lasts::Day => "day"(),
        Lasts::Hour { ends_at_ms } => "hour"(ends_at_ms),
        Lasts::Until { ends_at_ms } => "until"(ends_at_ms),
        Lasts::UntilRevoked => "until_revoked"(),
        Lasts::HourFromNow => "hour_from_now"(),
        Lasts::WhileInstalled => "while_installed"(),
    }
    Reach {
        Reach::ListedComputers => "listed_computers"(),
        Reach::OnlyVault { vault } => "only_vault"(vault),
        Reach::ThisComputer => "this_computer"(),
        Reach::EachPart => "each_part"(),
    }
    Holder {
        Holder::Fonso { name, workers } => "fonso"(name, workers),
        Holder::Project(name) => "project"(name),
        Holder::Package(name) => "package"(name),
        Holder::Computer => "computer"(),
        Holder::Automation(automation) => "automation"(automation),
    }
    Destination {
        Destination::Key { rules, location } => "key"(rules, location),
        Destination::Login { origins } => "login"(origins),
        Destination::Sudo { users, computer } => "sudo"(users, computer),
    }
    Source {
        Source::Default => "default"(),
        Source::User => "user"(),
        Source::Workspace => "workspace"(),
        Source::Project => "project"(),
        Source::Other(word) => "other"(word),
    }
    Applies {
        Applies::Live => "live"(),
        Applies::ModuleRestart => "module_restart"(),
        Applies::DaemonRestart => "daemon_restart"(),
        Applies::NextStart => "next_start"(),
        Applies::RouteRebind => "route_rebind"(),
        Applies::NewSessions => "new_sessions"(),
        Applies::Other(word) => "other"(word),
    }
    ProgramFile {
        ProgramFile::Absent => "absent"(),
        ProgramFile::File { program, sha256 } => "file"(program, sha256),
        ProgramFile::Other(value) => "other"(value),
    }
    Policy {
        Policy::Declaration { module_id, entries, is_new, is_gone, reason } =>
            "declaration"(module_id, entries, is_new, is_gone, reason),
        Policy::OwnSettings { entries, reason } => "own_settings"(entries, reason),
        Policy::ReviewedProgram { module_id, old, new, reason } =>
            "reviewed_program"(module_id, old, new, reason),
        Policy::LayerFile { module_id, layer, old, new } => "layer_file"(module_id, layer, old, new),
    }
    FileState {
        FileState::Absent => "absent"(),
        FileState::There { sha256, bytes } => "there"(sha256, bytes),
    }
    Launch {
        Launch::Absent => "absent"(),
        Launch::Program { program, arguments } => "program"(program, arguments),
        Launch::Other(value) => "other"(value),
    }
    RunsOn {
        RunsOn::ThisComputer => "this_computer"(),
        RunsOn::OtherComputer => "other_computer"(),
        RunsOn::NotKnown => "not_known"(),
        RunsOn::Member(id) => "member"(id),
    }
    InstallWants {
        InstallWants::Secret { name, secret_version } => "secret"(name, secret_version),
        InstallWants::SavedKey { name, id, key_version } => "saved_key"(name, id, key_version),
        InstallWants::Connection { name, provider, reference } =>
            "connection"(name, provider, reference),
    }
    Part {
        Part::Itself => "itself"(),
        Part::Worker => "worker"(),
        Part::Other(word) => "other"(word),
    }
    Wants {
        Wants::Secret { name, secret_version, goes_to } => "secret"(name, secret_version, goes_to),
        Wants::Sudo { name, secret_version, user, command, folder, purpose, expects, undoable } =>
            "sudo"(name, secret_version, user, command, folder, purpose, expects, undoable),
        Wants::Program { name, secret_version, program, path, file, argument_lines, folder, purpose, expects, undoable } =>
            "program"(name, secret_version, program, path, file, argument_lines, folder, purpose, expects, undoable),
        Wants::Ssh { key, key_version, fingerprint, user, host, port, command, folder } =>
            "ssh"(key, key_version, fingerprint, user, host, port, command, folder),
    }
    Who {
        Who::Plugin(name) => "plugin"(name),
        Who::Module(name) => "module"(name),
    }
    VaultChange {
        VaultChange::TakesIn { asked_name, label, gets } => "takes_in"(asked_name, label, gets),
        VaultChange::Gives(grant) => "gives"(grant),
    }
    VaultEntries {
        VaultEntries::One(id) => "one"(id),
        VaultEntries::Category(name) => "category"(name),
    }
}

structs! {
    Timing { state, by }
    Choice { id, lasts, workers, reach, reaches_far, grant_id }
    VaultFirst { vault }
    Permission { issuer, decision, rows, computers, replaces, records, request }
    Record { grant_id, fleet, issued_at_ms, deliver_until_ms, ends_at_ms }
    Row { holder, subject, resource, abilities, signs_in, methods }
    Automation { flow_id, install_id, version, code_hash, computer }
    PermissionLine { text, leaves_out }
    Subject { kind, name, destination }
    Rule { host, port, path_prefix, text }
    Resource { kind, key, label }
    Ability { effect, label, id, digest, is_set }
    RefusedRow { holder, subject }
    Named { id, name, named_by, needs_id }
    Computer { machine_id, short_id, name, named_by, needs_id }
    VaultRequest {
        request_id, vault, secret_version, chat_owner, chat, chat_epoch, durations, ends_at_ms,
    }
    Settings {
        round, unverified, plan_digest, base_revision, changes, effect, projects, policies, starts, files,
        safety_level, replaces, not_shown,
    }
    Change {
        module_id, project_id, path, old, new, compared, old_source, new_source, applies, held_until,
    }
    TakesEffect { rolls_back_to, modules, reconciles, programs }
    ModuleEffect {
        module_id, transition, all_together, waits_for_start, waits_for_daemon, held, explanation,
    }
    RollbackProgram { module_id, input, approved_then, on_disk_now }
    Entry { path, old, new, compared }
    ModuleStart { module_id, origin, programs, changed_since_target, changed_since_active }
    ProgramChange { input, old, new }
    File { module_id, operation, scope, scope_id, folder, file }
    SafetyLevelChange { old, new }
    ReplacesUnreadable { module_id, message, path }
    Install { automation, runs_on, permissions, requests, vault }
    InstallPermission { request_id, permission }
    InstallRequest { id, wants, goes_to, methods, lasts, ends_at_ms }
    SecretUse { requests }
    Request { id, says, only_no }
    Use { wants, signs_in, asks, workers, vault, asked_from, lengths, ends_at_ms }
    Vault { id, name }
    Asker { fonso, part, chat_owner, chat, chat_epoch }
    VaultAccess { request_id, vault, who, change, change_digest, made_at_ms, ends_at_ms }
    VaultGrant { entries, right }
    ForTheVault { call, vault, params, requests, all_or_nothing, answer, ends_at_ms }
}

words! {
    Clock {
        Computer => "computer",
        Phone => "phone",
    }
    NotHere {
        OtherKind => "other_kind",
        PlainInstall => "plain_install",
        Unreadable => "unreadable",
    }
    NothingOn {
        NoneOn => "none_on",
        NoLengthInCommon => "no_length_in_common",
        NotUsable => "not_usable",
    }
    Needs {
        OnlyTheKey => "only_the_key",
        Pairing => "pairing",
        Session => "session",
    }
    TimeState {
        Open => "open",
        CheckClock => "check_clock",
        PermissionOver => "permission_over",
        DeliveryOver => "delivery_over",
        RequestOver => "request_over",
    }
    Decision {
        Install => "install",
        Use => "use",
        InstallAndUse => "install_and_use",
        KeepExisting => "keep_existing",
    }
    SubjectKind {
        Bot => "bot",
        Connection => "connection",
        Package => "package",
        Ability => "ability",
        Credential => "credential",
        Secret => "secret",
    }
    ResourceKind {
        Repository => "repository",
        Account => "account",
        MailDomain => "mail_domain",
        Host => "host",
        Folder => "folder",
        Target => "target",
        Email => "email",
        Website => "website",
    }
    Effect {
        Read => "read",
        Change => "change",
        Send => "send",
    }
    Compared {
        Changed => "changed",
        Same => "same",
        NotKnown => "not_known",
    }
    Transition {
        Live => "live",
        ModuleRestart => "module_restart",
        RouteRebind => "route_rebind",
        NextStart => "next_start",
        DaemonRestart => "daemon_restart",
    }
    FileOperation {
        Write => "write",
        Adopt => "adopt",
        Removed => "removed",
    }
    FileScope {
        Project => "project",
        Workspace => "workspace",
    }
    SafetyLevel {
        Open => "open",
        Balanced => "balanced",
        Careful => "careful",
        Locked => "locked",
        Custom => "custom",
    }
    Undoable {
        Yes => "yes",
        No => "no",
        Unknown => "unknown",
    }
    VaultRight {
        Read => "read",
        List => "list",
    }
    VaultCall {
        SecretApprove => "secret_approve",
        AccessApprove => "access_approve",
    }
}

/// An object's members are a list, because their order is the card's, and a name could be anything.
impl Say for Shown {
    fn say(&self) -> Value {
        match self {
            Self::Null => json!({"null": {}}),
            Self::Bool(value) => json!({"bool": {"value": value}}),
            Self::Number(digits) => json!({"number": {"digits": digits}}),
            Self::Text(text) => json!({"text": {"text": text}}),
            Self::List(entries) => json!({"list": {"entries": entries.say()}}),
            Self::Object(members) => {
                let member =
                    |(name, value): &(String, Self)| json!({"name": name, "value": value.say()});
                json!({"object": {"members": members.iter().map(member).collect::<Value>()}})
            }
            Self::Hidden { digest } => json!({"hidden": {"digest": digest}}),
        }
    }
}
