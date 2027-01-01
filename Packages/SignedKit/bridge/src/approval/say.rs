//! The bridge's complete projection of an approval page. Signed facts use the signed-card projection unchanged.

use std::sync::Arc;

use base64::{Engine as _, engine::general_purpose::STANDARD};
use phone_approval::*;
use phone_signed::{NoAnswer, PublicKey};
use serde_json::Value;
use service_answers::VaultCode;

use crate::say::{Say, enums, members, object, structs, words};

pub(super) struct Binary<'a>(pub &'a [u8]);

impl Say for Binary<'_> {
    fn say(&self) -> Value {
        STANDARD.encode(self.0).into()
    }
}

impl Say for PublicKey {
    fn say(&self) -> Value {
        Binary(&self.to_bytes()).say()
    }
}

impl<T: Say + ?Sized> Say for Arc<T> {
    fn say(&self) -> Value {
        (**self).say()
    }
}

impl Say for TransferAttempt {
    fn say(&self) -> Value {
        serde_json::json!({
            "computer": self.computer(),
            "id": self.id(),
            "statement_sha256": self.statement_sha256(),
            "envelope_sha256": self.envelope_sha256(),
            "pairing": self.signing_pairing().as_str(),
        })
    }
}

impl Say for VaultCode {
    fn say(&self) -> Value {
        self.as_str().into()
    }
}

macro_rules! transparent {
    ($($kind:ident),+) => {$(
        impl Say for $kind {
            fn say(&self) -> Value {
                let Self(value) = self;
                value.say()
            }
        }
    )+};
}
transparent!(Version, ChoicesVersion, TextId, RowsId);

impl Say for str {
    fn say(&self) -> Value {
        self.into()
    }
}

structs! {
    CardText { text, at }
    Page { id, version, choices, state, place, who, filed_by, what, end, continue_until, silence,
           sections, ticks_allow, text, programs, has_lookalikes, folder_choice, options, only_decline, signed, line, key_note }
    FolderChoice { chosen, offered }
    ChosenFolder { id, folder }
    Settled { how, by, at, lasting, outcome, replaced_by }
    Fonso { id, name, needs_id }
    Choosing { section, chosen, rows, fits }
    Thing { id, label, title, detail, within, stays_out, more }
    Ticked { mark, can_change, no_longer_follows }
    Offer { id, label, detail, allows, is_dangerous, takes_two_taps, is_armed, needs_check, then_a_tap_is_enough,
            signs, pale, is_ready, waits_for_the_end }
    What { kind, title, prompt, target, command, tool, note, facts, explanation, changes, warnings, comparison,
           capabilities, preview, source, dry_run, field, has_sign_in, media, spending }
    SpendingFor { agent_id, project_id, credential_id }
    Media { agent_id, project_id, workspace_id, request_id, kind, output, provider, model, estimate_nanos, maximum_nanos,
            reason, rule, allowances, limits }
    MediaRule { rule_id, scope, id, covers, mode, period, limit_nanos, spent_nanos, remaining_nanos }
    MediaLimit { scope, id, period, limit_nanos, spent_nanos, remaining_nanos, resets_at_ms, extensions }
    Field { version, label, requester, max_bytes, state, cleared }
    Target { kind, label, id, is_named }
    Command { text, folder, shell, marked, level, keeps_running, reason, note }
    CommandParts { lines, folder, shell }
    Tool { command, paths, covers, operation, home, suggested_is, has_lasting_yes }
    Fact { label, value }
    Labeled { label, text }
    Comparison { against, note, rows }
    Difference { label, change }
    Source { language, text }
    DryRun { summary, would, problems }
    Signs { choice, rows }
    ForGood { section, lines, permission, lasts }
    Rows { id, on_a_sheet, was_read }
    ToRead { label, is }
    Paragraph { parts }
    Programs { project, marked_project, programs, marked_programs, worktrees, are }
    Worktrees { folders, marked_folders, is_ticked }
    Signed { facts, only_no, says_itself, changes, no_does, things, lengths, length, yes, no_yes, vault }
    SaysItself { title, explanation, changes, warnings, comparison, capabilities, preview, source, dry_run, facts }
    Switch { id, is_on, stays_off, left_out, can_change }
    Yes { choice, things, is_armed }
    VaultPlace { id, name }
    ChangeRow { change, loosens, words, changed_by }
    ChangedBy { authors, others }
    Author { who, by_command, wrote }
    ChangeWords { module, title, from, to }
    LeftOut { request, code }
    SignsFor { computer, vault, card_checks_too, names_the_pairing }
    SignWords { facts, who, place, vault, choice }
    Call { computer, service, operation, params }
}

impl Say for Section {
    fn say(&self) -> Value {
        // The private preselection is an input to the machine, not display data. Choosing.chosen has the actual selection.
        let Self {
            key,
            label,
            item_noun,
            min,
            max,
            options,
            signs_grants,
            ..
        } = self;
        members!(key, label, item_noun, min, max, options, signs_grants)
    }
}

words! {
    NoDoes { PutsBack => "puts_back", LeavesTheFile => "leaves_the_file", NotSaid => "not_said", NotKnown => "not_known", }
    AtVault { Asking => "asking", Unsure => "unsure", Telling => "telling", NotHeard => "not_heard", MayBeAllowed => "may_be_allowed", }
    Without { OnlyInforms => "only_informs", Elsewhere => "elsewhere", KeyNotListed => "key_not_listed", }
    Gone { NotThere => "not_there", FonsoDecides => "fonso_decides", }
    Mark { Off => "off", Partly => "partly", On => "on", Through => "through", }
    By { ThisPhone => "this_phone", AnotherDevice => "another_device", Somebody => "somebody", Fonso => "fonso", Nobody => "nobody", }
    OnlyDecline {
        NotBuilt => "not_built", UnknownKind => "unknown_kind", UnknownChoice => "unknown_choice",
        NotReadable => "not_readable", HiddenCharacters => "hidden_characters", Input => "input",
        NoDecline => "no_decline", NoComputerName => "no_computer_name", AppNotProven => "app_not_proven",
    }
    MediaKind { Image => "image", Video => "video", Speech => "speech", Transcription => "transcription", Music => "music", }
    MediaReason { DefaultAsk => "default_ask", RuleAsk => "rule_ask", Allowance => "allowance", Limit => "limit", }
    // Only Android gives the two reasons about a finger, so this app never hears them back.
    NoCheck { NoScreenLock => "no_screen_lock", NoFinger => "no_finger", NoSensor => "no_sensor", KeyGone => "key_gone", Other => "other", }
    FieldState { Empty => "empty", Ready => "ready", TooLong => "too_long", }
    ProgramsAre { Offered => "offered", NotVisible => "not_visible", NotPlain => "not_plain", Allowed => "allowed", }
    NoAnswer { OtherKey => "other_key", OtherWay => "other_way", Wrong => "wrong", }
}

enums! {
    At {
        Self::Card(path) => "card" (path),
        Self::Piece => "piece" (),
        Self::AsWritten => "as_written" (),
    }
    State {
        Self::Looking => "looking" (),
        Self::Away => "away" (),
        Self::Open { without } => "open" (without),
        Self::Checking { option } => "checking" (option),
        Self::Sending { option } => "sending" (option),
        Self::Signing { length } => "signing" (length),
        Self::GivesWay => "gives_way" (),
        Self::AtTheVault(stage) => "at_the_vault" (stage),
        Self::Unsure => "unsure" (),
        Self::NotKnown => "not_known" (),
        Self::Over => "over" (),
        Self::Settled(settled) => "settled" (settled),
        Self::Unreadable => "unreadable" (),
        Self::Gone(why) => "gone" (why),
        Self::HasItsOwnPage => "has_its_own_page" (),
    }
    Ending {
        Self::Allowed(option) => "allowed" (option),
        Self::Declined(option) => "declined" (option),
        Self::Unclear(option) => "unclear" (option),
        Self::Expired => "expired" (),
        Self::Withdrawn => "withdrawn" (),
        Self::AccessAdded => "access_added" (),
        Self::PersonStopped => "person_stopped" (),
        Self::ApprovalRecorded => "approval_recorded" (),
    }
    Outcome {
        Self::Done => "done" (),
        Self::Awaited => "awaited" (),
        Self::NotDone(reason) => "not_done" (reason),
        Self::NotKnown => "not_known" (),
        Self::Other(word) => "other" (word),
    }
    Place {
        Self::On(computer) => "on" (computer),
        Self::EveryComputer { asked_on } => "every_computer" (asked_on),
    }
    Who {
        Self::Fonso(fonso) => "fonso" (fonso),
        Self::Worker { of, title } => "worker" (of, title),
        Self::QuickSession { project } => "quick_session" (project),
        Self::Program(name) => "program" (name),
        Self::NotNamed => "not_named" (),
    }
    End {
        Self::Never => "never" (),
        Self::At(steady) => "at" (steady),
        Self::NotKnown => "not_known" (),
    }
    Silence {
        Self::Words(text) => "words" (text),
        Self::Option(option) => "option" (option),
        Self::NotSaid => "not_said" (),
    }
    Line {
        Self::Changed => "changed" (),
        Self::ChoicesGone { names, more } => "choices_gone" (names, more),
        Self::Replaced => "replaced" (),
        Self::TextChanged => "text_changed" (),
        Self::WrongChoices { section } => "wrong_choices" (section),
        Self::NothingApproved => "nothing_approved" (),
        Self::ConfirmationNowNeeded => "confirmation_now_needed" (),
        Self::NoCheck(why) => "no_check" (why),
        Self::NotOffered => "not_offered" (),
        Self::PhoneNotAccepted => "phone_not_accepted" (),
        Self::YesNotAccepted => "yes_not_accepted" (),
        Self::NotAnswered => "not_answered" (),
        Self::NotSent => "not_sent" (),
        Self::Signed(line) => "signed" (line),
    }
    Kind {
        Self::Consent => "consent" (),
        Self::ToolPermission => "tool_permission" (),
        Self::MacosPermission => "macos_permission" (),
        Self::SandboxEscape => "sandbox_escape" (),
        Self::Install => "install" (),
        Self::FlowDecision => "flow_decision" (),
        Self::Permission => "permission" (),
        Self::Settings => "settings" (),
        Self::SecretUse => "secret_use" (),
        Self::VaultAccess => "vault_access" (),
        Self::RecoveryFile => "recovery_file" (),
        Self::RecoveryTransfer => "recovery_transfer" (),
        Self::Other(word) => "other" (word),
    }
    Change {
        Self::Changed { before, after } => "changed" (before, after),
        Self::Added(text) => "added" (text),
        Self::Removed(text) => "removed" (text),
        Self::Other(texts) => "other" (texts),
    }
    Pale {
        Self::CannotBeSigned(why) => "cannot_be_signed" (why),
        Self::ComputerTooOld => "computer_too_old" (),
        Self::NotReadYet => "not_read_yet" (),
        Self::NotHere(why) => "not_here" (why),
    }
    TicksAllow {
        Self::Reading => "reading" (),
        Self::These(permissions) => "these" (permissions),
        Self::NotRead => "not_read" (),
        Self::CannotBeSigned(why) => "cannot_be_signed" (why),
    }
    TextIs {
        Self::Opening => "opening" (),
        Self::Here { text, was_read } => "here" (text, was_read),
        Self::Failed => "failed" (),
        Self::NotOnThisPhone => "not_on_this_phone" (),
    }
    Part {
        Self::Words(text) => "words" (text),
        Self::Code(text) => "code" (text),
        Self::Lookalike(text) => "lookalike" (text),
    }
    StaysOff {
        Self::CannotBeAllowed(why) => "cannot_be_allowed" (why),
        Self::Over => "over" (),
    }
    NoYes {
        Self::OnlyNo => "only_no" (),
        Self::WordsNotReadable => "words_not_readable" (),
        Self::NoComputerName => "no_computer_name" (),
        Self::VaultRefused(code) => "vault_refused" (code),
        Self::RequestOver => "request_over" (),
        Self::ComputerTooOld => "computer_too_old" (),
        Self::NotReadYet => "not_read_yet" (),
        Self::NotHere(why) => "not_here" (why),
        Self::NothingOn(why) => "nothing_on" (why),
    }
    NotHere {
        Self::Preparing => "preparing" (),
        Self::NoScreenLock => "no_screen_lock" (),
        Self::NoFinger => "no_finger" (),
        Self::NoSensor => "no_sensor" (),
        Self::NotAccepted => "not_accepted" (),
        Self::NotAcceptedAtTheVault => "not_accepted_at_the_vault" (),
        Self::VaultTakesNoPhones => "vault_takes_no_phones" (),
        Self::VaultRefusesThisPhone => "vault_refuses_this_phone" (),
        Self::VaultWantsAWord { phone } => "vault_wants_a_word" (phone),
        Self::VaultIsElsewhere => "vault_is_elsewhere" (),
        Self::VaultIsAway => "vault_is_away" (),
    }
    SignedLine {
        Self::ChangedMeanwhile => "changed_meanwhile" (),
        Self::WrongSignature => "wrong_signature" (),
        Self::CannotBeWritten => "cannot_be_written" (),
        Self::Time(timing) => "time" (timing),
        Self::NotVerified => "not_verified" (),
        Self::TapNotSetUp => "tap_not_set_up" (),
        Self::VaultNotAllowed { granted, refused } => "vault_not_allowed" (granted, refused),
        Self::VaultRefused(code) => "vault_refused" (code),
        Self::VaultNotReached => "vault_not_reached" (),
    }
    CheckAbout {
        Self::TheCard => "the_card" (),
        Self::Programs { with_worktrees } => "programs" (with_worktrees),
    }
    Note {
        Self::CannotBeWritten => "cannot_be_written" (),
        Self::WrongSignature(why) => "wrong_signature" (why),
    }
}
