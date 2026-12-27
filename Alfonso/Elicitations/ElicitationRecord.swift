import Foundation

/// Every wire name the consent-card surface reads or sends, in one place.
/// Card id and choice params are camelCase. Cingulate's list uses `if_revision`
/// and `continuation` exactly as served, without camelizing the continuation's
/// snake_case keys; `CingulateListReply` holds its revision and continuation.
///
/// Pinned to Cingulate's consent samples under `AlfonsoTests/Fixtures/`,
/// including `consent-phone-v1`, `consent-no-expiry-v1` and
/// `consent-session-ended-v1`, decoded in `ConsentPhoneTests`.
///
/// Records also carry keys the phone does not read (`expiresInMs`, `sessionRef`,
/// `duration`, `parentSessionRef`); they are ignored. `duration` in
/// particular is not shown: option labels carry the length of a grant.
enum ElicitationWireKeys {
    // Parameters sent with the operations.
    static let paramElicitationID = "elicitationId"
    static let paramChoiceID = "choiceId"
    static let paramIncludeWorktrees = "includeWorktrees"
    static let paramUserPresence = "userPresence"
    /// Tells the consent module on the user's computer (Cingulate) which card
    /// features this app can display. Sent on every Cingulate call that
    /// returns card options. An option marked as danger (a grant much broader
    /// than the request) is left out of the reply unless the call declares
    /// `option-group`, and an answer naming one is refused, so only an app that
    /// marks such options as dangerous ever shows them. The rules are in
    /// Cingulate's `docs/contracts/danger-option-group.md`.
    static let paramClientFeatures = "clientFeatures"
    static let featureOptionGroup = "option-group"
    /// Declares that this app can show and answer `secret_use` cards: an
    /// agent asking to use a secret held in the computer's vault, approved
    /// with a signature from this phone's Secure Enclave. Cingulate shows those
    /// cards only to a phone that declares it (its `consent-phone-v2.md`,
    /// "Vault secret-use approvals").
    static let featureSecretUseApproval = "secret-use-approval"
    /// Declares that this app reads fleet-mode `secret_use` statements and
    /// answers them with an envelope it signed itself (`envelope_b64url` and
    /// `signature_b64url` on `consent.answer`). Without it Cingulate hides
    /// fleet cards from the list and refuses an answer to one.
    static let featureSecretUseEnvelope = "secret-use-envelope"
    /// Declares that this app shows on the card of a saved secret that an
    /// hour counts from the yes, and that a yes to a saved login also presses
    /// the website's sign-in button. Without them Cingulate refuses the yes
    /// to such a card (its `consent-phone-v2.md`).
    static let savedSecretFeatures = ["secret-hour", "secret-sign-in"]
    /// The signature over `envelope_b64url` a fleet `secret_use` allow carries.
    static let paramSignature = "signature_b64url"
    /// The signed approval envelope a `secret_use` allow carries, as the exact
    /// unpadded base64url text sent to the vault.
    static let paramEnvelope = "envelope_b64url"
    /// Declares that this app can show a card's temporary preview: text the
    /// card shows only while it is pending, which the computer never stores.
    /// Cingulate lists, serves and accepts answers to such cards only for a
    /// reader that declares it. Lists, opened cards and the watch declare it
    /// on device builds (`CingulateClientFeatures.declared`), since the card
    /// page shows the text; the computer refuses the open to a simulator, so
    /// a simulator never asks for these cards. Answers send it only to a card
    /// that carries a preview. The additional feature lets the computer mark
    /// a complete preview and its one-time choice independently of the text.
    static let featureTransientPreview = "transient-preview"
    static let featureTransientPreviewOnce = "transient-preview-once"
    /// One choice of a card can ask for the owner's check by itself. Without
    /// this feature Cingulate leaves such a choice out of the card.
    static let featureOptionPresence = "option-presence"
    /// A choice and a section's ticks can have a permission behind them that
    /// this phone signs and that counts on several computers. Without this
    /// feature Cingulate serves such a choice as one for its computer alone.
    static let featureOptionGrant = "option-grant"
    /// Asks for the computer's time on every card (`servedAtMs`). It changes
    /// nothing else about a reply, so every call that returns cards declares it.
    static let featureServedTime = "served-time"
    /// The challenge `consent.preview_open` gave this device, sent with an
    /// approving answer to a card with a temporary preview. Never sent with a
    /// decline: Cingulate refuses that (`elicitation_invalid_answer`).
    static let paramPreviewChallenge = "previewChallenge"

    /// Cingulate uses `records` on full list replies.
    static let listRows = "records"

    // The record.
    static let elicitationID = "elicitationId"
    static let createdAtMs = "createdAtMs"
    static let expiresAtMs = "expiresAtMs"
    /// The ids of the cards this one took the place of, newest first. Sent on
    /// a card whose requester filed the same question again with other terms.
    static let replaces = "replaces"
    static let blockUntilMs = "blockUntilMs"
    /// The computer's clock when it built the reply. It differs in every
    /// reply, so it goes to the computer's `ServedClock` and is never kept on
    /// the record, where it would make two readings of one card unequal.
    static let servedAtMs = "servedAtMs"
    static let kind = "kind"
    /// The kind of a card that asks to let an agent use a vault secret.
    static let kindSecretUse = "secret_use"
    /// A `secret_use` card's body: `{items: [{request_id, statement_b64url}]}`.
    /// The record spells the body's own key in camelCase, while the items
    /// keep the vault's snake_case.
    static let secretUse = "secretUse"
    static let secretUseItems = "items"
    static let secretUseRequestID = "request_id"
    static let secretUseStatement = "statement_b64url"
    /// The kind of a card that asks to install a flow.
    static let kindFlowInstall = "flow_install"
    /// A `flow_install` card's body. Like `secretUse`, the record spells the
    /// body's own key in camelCase while its fields keep snake_case. A body
    /// carrying `secrets` asks the vault to let the flow use those secrets
    /// (`flow_identity` names the installed version, and each entry is a
    /// `{request_id, statement_b64url}` pair, or, from a vault that keeps
    /// keys on every computer, a `{request_id, grant}` pair); one without it
    /// is an install alone.
    static let flowInstall = "flowInstall"
    static let flowInstallIdentity = "flow_identity"
    static let flowInstallSecrets = "secrets"
    /// A flow install entry's prepared vault grant:
    /// `{record_b64url, payload_b64url, rows}`.
    static let flowInstallGrant = "grant"
    static let title = "title"
    static let prompt = "prompt"
    static let subject = "subject"
    static let subjectAgentID = "agentId"
    static let subjectHeadAgentID = "headAgentId"
    static let subjectLabel = "label"
    /// True when one of the head agent's workers asked, not the head itself.
    /// The card is still shown under the head, which answers for its workers.
    static let subjectViaWorker = "viaWorker"
    static let subjectWorkerTitle = "workerTitle"
    /// The readable name of the computer module that raised the card, such as
    /// "Basal". The consent module sends it only for requesters it knows.
    static let requesterName = "requesterName"
    static let appliesTo = "appliesTo"
    static let noAnswer = "noAnswer"
    /// What a card's button opens on the computer when a service refused a
    /// call because the saved sign-in lacks a permission:
    /// `{label, provider, id, resource, scopes}`.
    static let signIn = "signIn"
    static let signInLabel = "label"
    static let signInProvider = "provider"
    static let signInID = "id"
    static let signInResource = "resource"
    static let signInScopes = "scopes"
    static let target = "target"
    static let targetKind = "kind"
    static let targetLabel = "label"
    static let facts = "facts"
    static let factLabel = "label"
    static let factValue = "value"
    static let preview = "preview"
    static let previewLabel = "label"
    static let previewText = "text"
    /// A pending card's temporary preview marker: `{label, bytes}`, the
    /// label and the text's size in UTF-8 bytes, never the text itself.
    static let transientPreview = "transientPreview"
    static let transientPreviewBytes = "bytes"
    static let transientPreviewComplete = "complete"
    static let explanation = "explanation"
    static let changes = "changes"
    static let authorTextLabel = "label"
    static let authorTextText = "text"
    /// The code a `flow_install` or `package` card asks to install. Served by
    /// the consent module (Cingulate) once it advertises the
    /// `consent-card-text/v1` capability; older cards omit it.
    static let sourceCode = "source"
    static let sourceLanguage = "language"
    static let sourceText = "text"
    /// The dry run in words, written by the flow runtime (Basal) that tried the
    /// flow before asking: what the flow would do, and only real problems.
    static let dryRunText = "dryRunText"
    static let dryRunSummary = "summary"
    static let dryRunWould = "would"
    static let dryRunProblems = "problems"
    static let options = "options"
    static let optionID = "id"
    static let optionLabel = "label"
    static let optionEffect = "effect"
    static let optionOnce = "once"
    static let optionRequirePresence = "require_presence"
    /// The permission behind an option: `{record_b64url, payload_b64url, card, signing}`.
    static let optionGrant = "grant"
    static let optionDetail = "detail"
    /// Present on an option that grants far more than the request needs, such
    /// as the whole computer or every site. `danger` is the only defined value.
    static let optionGroup = "group"
    static let groupDanger = "danger"
    static let defaultChoice = "default"
    static let urgency = "urgency"
    static let materialDamage = "materialDamage"
    static let onExpiry = "onExpiry"
    static let lateExecution = "lateExecution"
    static let requirePresence = "requirePresence"
    static let cardPicks = "cardPicks"
    static let picksDigest = "picksDigest"
    static let state = "state"
    static let answeredChoiceID = "answeredChoiceId"
    static let answeredAtMs = "answeredAtMs"
    static let execution = "execution"
    /// Why an approved action didn't run, on Cingulate's cards: an open set of
    /// codes sent with `approved_not_executed`.
    static let executionReason = "executionReason"
    /// Why the requester took back an unanswered card, when it said.
    static let withdrawnReason = "withdrawnReason"
    /// The person signed in again on the computer, so the permission the card
    /// was about is there now.
    static let withdrawnReasonAccessAdded = "access_added"

    // Option effects. Advisory: styling and tap-to-arm only.
    static let effectGrant = "grant"
    static let effectDecline = "decline"

    // Record states.
    static let statePending = "pending"
    static let stateAnswered = "answered"
    static let stateExpired = "expired"
    static let stateWithdrawn = "withdrawn"

    // Execution reports describe what followed an answer, not permission to act.
    static let executionExecuted = "executed"
    static let executionApprovedNotExecuted = "approved_not_executed"
    static let executionOutcomeUnknown = "outcome_unknown"
    // The reason codes Cingulate documents for `executionReason` (its consent
    // requester contract, `consent.report_execution`). Requesters may send
    // others: Cingulate stores any well-formed code.
    static let executionReasonSessionEnded = "session_ended"
    static let executionReasonTargetGone = "target_gone"
    static let executionReasonGrantStoreUnavailable = "grant_store_unavailable"
    static let executionReasonRefusedAtDispatch = "refused_at_dispatch"

    // The answer reply, mirroring `ask.persist_answer` with the elicitation noun:
    //   success   {ok: true, alreadyAnswered, elicitation}
    //   conflict  {ok: false, code: "conflict", elicitation}
    //   unknown   {ok: false, code: "not_found"}
    static let replyOK = "ok"
    static let replyAlreadyAnswered = "alreadyAnswered"
    static let replyCode = "code"
    static let replyRecord = "elicitation"
    static let codeConflict = "conflict"
    static let codeNotFound = "not_found"
    /// `config_plan` answer refusals that come back as a result, not an error.
    static let codeRoundChanged = "round_changed"
    static let codeStatementReused = "statement_reused"
    /// The round a `config_plan` answer is for; Cingulate refuses it with
    /// `round_changed` when the card is in another round.
    static let paramExpectedRound = "expectedRound"
}

/// What choosing an option does, as the producer describes it.
///
/// Advisory only: the phone sends back the option's id and the provider decides
/// what that id means. The phone uses this for styling and for whether a tap
/// must be confirmed. A value this build does not know is kept as `.other` and
/// treated as neutral — never as a grant, which is the one reading that could
/// make an unfamiliar option look like the safe choice.
enum ElicitationEffect: Equatable, Sendable {
    case grant
    case decline
    case other(String)

    init(wire: String?) {
        switch wire {
        case ElicitationWireKeys.effectGrant: self = .grant
        case ElicitationWireKeys.effectDecline: self = .decline
        default: self = .other(wire ?? "")
        }
    }

    var isGrant: Bool { self == .grant }
    var isDecline: Bool { self == .decline }

    /// A decline never needs confirmation. Only an explicit one-time grant
    /// with a complete preview can replace the second tap, never a required
    /// check that the person owns the device (such as Face ID).
    var requiresConfirmation: Bool { !isDecline }
}

/// One consent request an agent has raised for the operator.
///
/// A separate record from an ask: it carries structured parts (who is asking,
/// for what target, with which facts) rather than prose, and its options are
/// decisions supplied with the request, so the phone never accepts free-form
/// prose as an answer, ask for clarification or dismiss it. A consent card
/// may instead ask for one typed value sealed to its requester's one-use key.
struct ElicitationRecord: Equatable, Identifiable, Sendable {
    struct Subject: Equatable, Sendable {
        let agentID: String?
        /// The agent the card is shown under. Absent when no agent asked: a
        /// card raised by the operator or by an unverified local caller names
        /// only its label, and is listed with the cards no agent owns.
        let headAgentID: String?
        let label: String
        /// One of the head agent's workers asked, so the card says so: the
        /// same request from a worker and from the head would otherwise look
        /// alike.
        var viaWorker: Bool = false
        var workerTitle: String? = nil
    }

    struct Target: Equatable, Sendable {
        /// `site`, `app`, `machine` or `service` today; kept verbatim because
        /// only the label is rendered.
        let kind: String
        let label: String
    }

    struct Fact: Equatable, Sendable, Identifiable {
        let label: String
        let value: String
        var id: String { label + "\u{1}" + value }
    }

    struct Preview: Equatable, Sendable {
        let label: String
        let text: String
    }

    /// The service sign-in that a card's button opens on the computer that
    /// holds the card. The phone can't open that page, so it only says where
    /// the button is and shows none of these values. They are kept because a
    /// card that asks for another sign-in is a changed card.
    struct SignIn: Equatable, Sendable {
        let label: String
        let provider: String
        let id: String
        /// Missing for a provider whose address the vault knows itself.
        let resource: String?
        let scopes: [String]
    }

    /// The author's account of a flow or its changes, with the served label.
    struct AuthorText: Equatable, Sendable {
        let label: String
        let text: String
    }

    /// The code a flow or package card asks to install.
    struct SourceCode: Equatable, Sendable {
        let language: String?
        let text: String
    }

    /// What a trial run of the flow being installed found, in the sentences the
    /// flow runtime (Basal) wrote. Text quoted from the flow's script stays
    /// quoted, as served.
    struct DryRun: Equatable, Sendable {
        let summary: String
        let would: [String]
        /// Only real failures; empty when nothing went wrong.
        let problems: [String]
    }

    struct Option: Equatable, Sendable, Identifiable {
        /// The provider's decision word. This is what the phone sends back.
        let id: String
        /// What the reader sees.
        let label: String
        let effect: ElicitationEffect
        let detail: String?
        /// Kept verbatim. `danger` marks a grant much broader than the
        /// request; the card shows it apart, in its danger zone.
        var group: String? = nil
        /// A present but unreadable group is unknown, not absent.
        var groupUnreadable = false
        var once = false
        /// This choice alone asks the person to verify it's them, whatever the
        /// rest of the card asks for.
        var requirePresence = false
        /// Set if a permission stands behind this choice, also one that can't
        /// be read. Such a choice is never answered without its signature.
        var carriesPermission = false

        var isOrdinary: Bool { group == nil && !groupUnreadable }
        var isDanger: Bool { group == ElicitationWireKeys.groupDanger }
    }

    /// The paired computer that served this card, as an index into the card
    /// store's clients, recorded by the store so get and answer return to that
    /// computer. Each computer numbers its own cards, so two computers can
    /// serve different cards with the same `elicitationID`.
    var computer: Int = 0
    /// The card's id as its computer serves it, and as every call about the
    /// card names it.
    let elicitationID: String
    /// Reopen count. The initial record omits it on the wire.
    var round: UInt64 = 0
    var unverified: Unverified? = nil

    struct Unverified: Equatable, Sendable {
        let code: String
        let reportedAtMs: Int64
    }
    let createdAtMs: Int64?
    let expiresAtMs: Int64?
    /// The cards on the same computer that this one took the place of, newest
    /// first, by the ids their computer serves them under. That computer
    /// withdrew each of them before it opened this card.
    private(set) var replaces: [String] = []
    /// Present only while the asking call is still blocking on an answer.
    private(set) var blockUntilMs: Int64?

    /// The caller can renew or stop its wait without changing the request.
    /// Compare the clock when refreshing the display, not when checking terms.
    /// Which older cards this one replaced isn't on the page and isn't part of
    /// what the person approves either.
    /// Everything else, including the card's expiry, must still match.
    func hasSameTerms(as other: Self) -> Bool {
        var copy = self
        copy.blockUntilMs = other.blockUntilMs
        copy.replaces = other.replaces
        return copy == other && (transientPreview == nil || samePreviewOptionIDs(as: other))
    }

    // Swift strings can compare equal despite different bytes. Choice IDs
    // are opaque wire identifiers, including when they contain non-ASCII text.
    private func samePreviewOptionIDs(as other: Self) -> Bool {
        options.count == other.options.count && zip(options, other.options).allSatisfy {
            $0.id.utf8.elementsEqual($1.id.utf8)
        }
    }

    /// A receipt drops the temporary content marker and the flags that say how
    /// a choice is made (`once`, `requirePresence`), and adds the outcome. It must still describe the entire reviewed choice set.
    func matchesPreviewReceipt(_ receipt: Self) -> Bool {
        guard transientPreview != nil, !receipt.isPending, receipt.transientPreview == nil,
              receipt.preview == nil, !optionsIncomplete, !receipt.optionsIncomplete,
              samePreviewOptionIDs(as: receipt), createdAtMs == receipt.createdAtMs,
              expiresAtMs == receipt.expiresAtMs, subject == receipt.subject, target == receipt.target,
              requesterName == receipt.requesterName, prompt == receipt.prompt, title == receipt.title,
              facts == receipt.facts, requirePresence == receipt.requirePresence,
              appliesTo == receipt.appliesTo, signIn == receipt.signIn, defaultChoiceID == receipt.defaultChoiceID,
              materialDamage == receipt.materialDamage, onExpiry == receipt.onExpiry,
              lateExecution == receipt.lateExecution, noAnswer == receipt.noAnswer,
              explanation == receipt.explanation, changes == receipt.changes, sourceCode == receipt.sourceCode,
              dryRun == receipt.dryRun, cardPicks == receipt.cardPicks, picksDigest == receipt.picksDigest else { return false }
        return zip(options, receipt.options).allSatisfy { original, returned in
            var expected = original
            expected.once = false
            expected.requirePresence = false
            return expected == returned
        }
    }

    let kind: String
    let title: String?
    let prompt: String
    /// The title, when it says something that the prompt doesn't. Some cards
    /// are filed with one sentence as both.
    var ownTitle: String? {
        func words(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return title.flatMap { words($0).isEmpty || words($0) == words(prompt) ? nil : $0 }
    }
    let subject: Subject
    /// Which module on the computer asked, by its readable name; absent when
    /// the consent module did not name it.
    let requesterName: String?
    /// The asking module's own line for what happens if nobody answers, shown
    /// as served in place of the "If you don't answer" line. It never changes
    /// what the card does when it ends.
    let noAnswer: String?
    /// Cingulate's mark for an approval whose Allow changes every computer
    /// (`"every_computer"`). Absent means the card changes only the computer
    /// that sent it. Kept as served, and a value this build doesn't know counts
    /// as absent. The card's `scope` names what the request is about (an
    /// ability, a flow) and says nothing about computers.
    let appliesTo: String?
    var changesEveryComputer: Bool { appliesTo == "every_computer" }
    /// Present on an ordinary card whose button opens a service's sign-in on
    /// the computer. Nil when any part of it can't be read: the card is then
    /// drawn without the line that says where the button is.
    var signIn: SignIn? = nil
    let target: Target?
    var spendingScope: SpendingCardScope? = nil
    /// A Spending Tracker card asking to spend on generated media, read from
    /// its typed scope; nil for every other card and for one this build can't
    /// read exactly. Part of the card's equality, so a change to any filed
    /// amount or rule counts as a changed card.
    var spendingMedia: SpendingMediaCard? = nil
    /// The Spending Tracker marked this card as a media request, whether or
    /// not its facts could be read.
    var spendingMediaMarked = false
    let facts: [Fact]
    let preview: Preview?
    /// The marker of a temporary preview, present only while the card is
    /// pending. Its text is fetched separately (`consent.preview_open`) and
    /// never held on the record. Part of the card's terms, so a changed
    /// marker is a changed card.
    var transientPreview: TransientPreviewMarker? = nil
    var explanation: AuthorText? = nil
    var changes: AuthorText? = nil
    var warnings: [String]? = nil
    var comparison: ElicitationComparison? = nil
    var capabilities: ElicitationCapabilities? = nil

    var hasStructuredSections: Bool {
        warnings != nil || comparison != nil || capabilities != nil
    }
    let sourceCode: SourceCode?
    let dryRun: DryRun?
    let options: [Option]
    /// Some served choices couldn't be read. The choices that remain can
    /// still be shown, but don't establish that an action is unambiguous.
    let optionsIncomplete: Bool
    /// An option id: the choice taken on silence.
    let defaultChoiceID: String?
    // Carried for completeness; not rendered.
    let urgency: String?
    let materialDamage: Bool?
    let onExpiry: String?
    let lateExecution: String?
    let state: String
    let answeredChoiceID: String?
    let answeredAtMs: Int64?
    let execution: String?
    /// Why an approved action didn't run, when the requester said
    /// (`executionReason`, with `approved_not_executed`). Kept as text: the set
    /// of codes is open.
    let executionReason: String?
    /// Why the requester took the card back (`withdrawnReason`). Kept as text,
    /// so a reason this build doesn't know reads like none.
    var withdrawnReason: String? = nil
    let atConsole: String?
    /// Package bodies are absent on list records and fetched by get on opening.
    private(set) var package: Package?
    /// A `secret_use` card's items as served, before their statements are
    /// read. Nil when the record carries no body; an item missing either
    /// field keeps nil there, so the card can show it as unreadable.
    var secretUseItems: [SecretUseWireItem]? = nil

    struct SecretUseWireItem: Equatable, Sendable {
        let requestID: String?
        let statementB64URL: String?
    }

    /// The envelope of the signed answer Cingulate recorded for a
    /// `secret_use` card (`secretUseAnswer.envelope_b64url`), decoded. Nil on
    /// a card with no recorded signed answer, or one that can't be decoded.
    var secretUseAnswerEnvelope: Data? = nil

    var isSecretUse: Bool { kind == ElicitationWireKeys.kindSecretUse }

    var isVaultAccess: Bool { kind == VaultAccessCard.kind }
    /// Nil preserves a card that can be declined but not approved.
    var vaultAccess: VaultAccessStatement? = nil
    var vaultAccessBytes: Data? = nil

    var isRecoveryPasskeyPhone: Bool { kind == RecoveryPasskeyPhoneCard.kind }
    var recoveryPasskeyPhone: RecoveryPasskeyPhoneStatement? = nil

    /// A settings change the computer asks the person to approve, approved
    /// only with this phone's consent key (`ConfigPlanCard`).
    var isConfigPlan: Bool { kind == ConfigPlanCard.kind }
    /// A `config_plan` card's body, read strictly. Nil leaves the card
    /// unreadable, which can only be declined.
    var configPlan: ConfigPlanCard.Plan? = nil
    /// The plan's changes in words, when the computer sent words that fit it.
    var configPlanTexts: ConfigPlanTexts? = nil

    var isGrantCard: Bool { kind == "grant" }
    /// What a permission card asks for, one permission or several. Nil when
    /// it can only be declined here, and `inputsUnreadable` then holds, too.
    private(set) var permissionCard: PermissionCard? = nil

    /// Whether everything on the card's computer takes one signature over a
    /// list, which a card with several signed things needs for its Allow. A
    /// computer that doesn't say so with a plain `true` doesn't take one. Part
    /// of the card's terms: it decides whether Allow is on the page.
    private(set) var signatureList = false

    /// The card inside the reply to an answer never says whether a list is taken. What the last read said still holds then.
    mutating func keepSignatureList(of read: ElicitationRecord) { signatureList = signatureList || read.signatureList }

    var isSandboxEscape: Bool { kind == SandboxEscapeCard.kind }

    /// The name of the chat that asks, when no agent runs it: "Quick session".
    /// Only chats ask with these two kinds of card. On any other kind, a subject
    /// without an agent's id is the service that made the card.
    var askingSession: String? {
        guard isSandboxEscape || kind == "tool_permission",
              (subject.headAgentID ?? "").isEmpty, (subject.agentID ?? "").isEmpty, !subject.label.isEmpty else { return nil }
        // Approvals before 0.78.0 put the internal name of the service there,
        // such as "reserved:aft".
        return subject.label.hasPrefix("reserved:") ? "Quick session" : subject.label
    }
    var sandboxEscape: SandboxEscapeCard.Request? = nil
    /// The computer's sentence below the command of a sandbox card, when part of the command couldn't be read.
    var commandNote: String?
    private(set) var includeWorktrees: Bool? = nil

    var sealedTextInput: SealedTextInput? = nil
    var inputsUnreadable = false
    var inputSupplied = false

    var requirePresence = false

    /// The computer says that a command outside the sandbox needs no check,
    /// because the person has set it so: the card has `requirePresence`, and it
    /// is `false`. An older computer sends a card without it, and there the
    /// phone asks in any case.
    private(set) var isTapEnough = false

    /// Whether the person must verify it's them before `option` is sent.
    /// Declining never asks.
    func requiresPresence(for option: Option) -> Bool {
        (requirePresence || option.requirePresence) && option.effect.requiresConfirmation
    }

    /// What opening and answering a card with a temporary preview declares.
    var previewFeatures: [String]? {
        transientPreview.map { marker in
            marker.features + (options.contains(where: \.requirePresence) ? [ElicitationWireKeys.featureOptionPresence] : [])
                + (hasSignedChoices ? [ElicitationWireKeys.featureOptionGrant] : [])
        }
    }

    /// Only an explicit false can relax a present requirement.
    private static func presenceRequired(_ value: Any?) -> Bool {
        guard let value else { return false }
        return (value as? NSNumber).map { CFGetTypeID($0) != CFBooleanGetTypeID() || $0.boolValue } ?? true
    }
    /// The permissions behind this ordinary card's choices. Nil if there are
    /// none, and once the card is no longer pending.
    private(set) var choices: CardChoices? = nil
    var cardPicks: CardPicks? = nil
    var picksDigest: String? = nil
    var recordedSelections: [String: [String]]? = nil
    private(set) var cardPicksUnreadable = false

    // An unreadable set of picks must not turn into an approvable card.
    var asksForPicks: Bool { cardPicks != nil || cardPicksUnreadable }

    struct CardPicks: Equatable, Sendable {
        struct Section: Equatable, Sendable {
            struct Option: Equatable, Sendable {
                let id: String
                let label: String
            }

            let key: String
            let kind: String
            let label: String
            let itemNoun: String?
            let providerModule: String?
            let reads: String?
            let min: Int64
            let max: Int64
            let options: [Option]
            /// The options ticked when the card opens. The person can change every one.
            let preselected: [String]
            /// A tick here can have a permission behind it. Which one, the
            /// computer says when it's asked for the ticks.
            let signsGrants: Bool

            init?(wire: [String: Any]) {
                guard let key = wire["key"] as? String, let kind = wire["kind"] as? String,
                      let label = wire["label"] as? String,
                      let min = Wire.int64(wire, "min"), let max = Wire.int64(wire, "max"),
                      let rawOptions = wire["options"] as? [[String: Any]] else { return nil }
                let options = rawOptions.compactMap { option -> Option? in
                    guard let id = option["id"] as? String, let label = option["label"] as? String else { return nil }
                    return Option(id: id, label: label)
                }
                guard !options.isEmpty, options.count == rawOptions.count,
                      Set(options.map(\.id)).count == options.count,
                      0 <= min, min <= max, max <= Int64(options.count) else { return nil }
                // A tick may give access, so a list that isn't exactly these options refuses the card.
                if let raw = wire["preselected"] {
                    guard let ids = raw as? [String], Int64(ids.count) <= max, Set(ids).count == ids.count,
                          Set(ids).isSubset(of: options.map(\.id)) else { return nil }
                    preselected = ids
                } else {
                    preselected = []
                }
                switch wire["signsGrants"] {
                case nil: signsGrants = false
                case let flag as NSNumber where CFGetTypeID(flag) == CFBooleanGetTypeID(): signsGrants = flag.boolValue
                // Taken for a plain list, its ticks would be answered without a signature.
                default: return nil
                }
                self.key = key
                self.kind = kind
                self.label = label
                itemNoun = (wire["itemNoun"] as? String).flatMap { noun in
                    let words = noun.split(separator: " ", omittingEmptySubsequences: false)
                    guard (1...40).contains(noun.utf8.count),
                          words.first.map({ !["a", "an", "the"].contains(String($0)) }) == true,
                          words.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (97...122).contains($0) } }) else { return nil }
                    return noun
                }
                self.min = min
                self.max = max
                self.options = options
                providerModule = wire["providerModule"] as? String
                reads = wire["reads"] as? String
            }
        }

        let sections: [Section]

        init?(wire: Any) {
            guard let object = wire as? [String: Any],
                  let entries = object["sections"] as? [[String: Any]] else { return nil }
            sections = entries.compactMap(Section.init(wire:))
            guard !sections.isEmpty, sections.count == entries.count,
                  Set(sections.map(\.key)).count == sections.count else { return nil }
        }
    }

    /// A `flow_install` card's secrets as served, before their statements
    /// are read. Nil when the card asks for no secrets, in which case it is
    /// an install alone and is drawn as any other card.
    var flowSecrets: FlowSecretsWire? = nil

    struct FlowSecretsWire: Equatable, Sendable {
        /// The card's `flow_identity`, or nil when it is missing or can't be
        /// read strictly; such a card can't be allowed.
        let identity: SecretFlowIdentity?
        /// The served entries, or nil when `secrets` isn't a list. An entry
        /// missing a field keeps nil there.
        let entries: [FlowSecretsWireEntry]?

        /// Whether any entry carries a vault grant, readable or not. Allow
        /// requires a signature for each prepared grant.
        var carriesGrants: Bool {
            entries?.contains { $0.members.contains(ElicitationWireKeys.flowInstallGrant) } == true
        }

        var carriesFleetStatements: Bool {
            entries?.contains {
                guard let text = $0.statementB64URL, let bytes = Base64URL.decode(text),
                      let statement = try? SecretFlowStatement(bytes: bytes) else { return false }
                return statement.isFleetEntry
            } == true
        }

        var requiresVaultFlowAnswer: Bool { carriesGrants || carriesFleetStatements }
    }

    /// One `flowInstall.secrets` entry as served, before it is read.
    struct FlowSecretsWireEntry: Equatable, Sendable {
        let requestID: String?
        let statementB64URL: String?
        /// The permission the entry asks for, as SignedKit reads it on this
        /// card. Nil for a statement, and on a card SignedKit offers no yes to.
        let permission: SignedPermission?
        /// Every member name the entry carries, so a reader can refuse an
        /// entry with a member it doesn't know, or with both a statement and
        /// a grant.
        let members: Set<String>
    }

    /// A `flow_install` card that asks for secrets, approved with this
    /// phone's signature before the card is answered.
    var isFlowInstallSecrets: Bool { kind == ElicitationWireKeys.kindFlowInstall && flowSecrets != nil }

    /// Whether answering the card allow needs the vault's approval first,
    /// signed on this phone: a `secret_use` card, or a flow install that asks
    /// for secrets. Such a card is never answered allow through the generic
    /// option path.
    var isSecretApproval: Bool { isSecretUse || isFlowInstallSecrets }

    struct Package: Equatable, Sendable {
        let name: String
        let version: Int64
        let codeHash: String
        let script: String?
        let manifestJSON: String?
    }

    /// The pending list deliberately omits the package bodies returned by a
    /// detail read. Never carry them across a change of package or round.
    mutating func retainPackageBodies(from detail: Self) {
        guard id == detail.id, round == detail.round, let listed = package, let full = detail.package,
              listed.name == full.name, listed.version == full.version, listed.codeHash == full.codeHash,
              listed.script == nil, listed.manifestJSON == nil else { return }
        package = full
    }

    /// The phone's key for the card: the index of the computer that served it
    /// joined to `elicitationID`, so two computers' cards never share a key.
    /// Lists, screens and this device's answer state are keyed by it; calls
    /// use `elicitationID`. Every key names its computer, so an id that isn't
    /// a key is always a card's id as its computer served it, which is what a
    /// notification carries.
    var id: String { Self.key(elicitationID, computer: computer) }

    static func key(_ elicitationID: String, computer: Int) -> String {
        // U+0001 never appears in a served id, so a key can't equal one.
        "\(computer)\u{1}\(elicitationID)"
    }

    /// The computer and card id a key names; nil for an id that isn't a key.
    static func split(key: String) -> (computer: Int, elicitationID: String)? {
        let parts = key.split(separator: "\u{1}", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let computer = Int(parts[0]), computer >= 0, !parts[1].isEmpty
        else { return nil }
        return (computer, String(parts[1]))
    }

    var isPending: Bool { state == ElicitationWireKeys.statePending }

    /// The computer compares ids byte by byte. Swift's `==` also takes two spellings of one letter for the same, and could
    /// find another option than the one that's sent.
    func option(id: String?) -> Option? {
        guard let id else { return nil }
        return options.first { $0.id.utf8.elementsEqual(id.utf8) }
    }

    /// Whoever files the card names its choices. Cingulate, which serves the
    /// card, guarantees an ordinary grant and decline. A dedicated action
    /// can't pick between several choices or stand in for a grouped option.
    func soleOrdinaryOption(effect: ElicitationEffect) -> Option? {
        guard !optionsIncomplete else { return nil }
        let matching = options.filter { $0.isOrdinary && $0.effect == effect }
        guard matching.count == 1, let option = matching.first else { return nil }
        // Only the id is sent, so even a choice in another group must not share it.
        guard options.filter({ $0.id == option.id }).count == 1 else { return nil }
        return option
    }

    /// The option taken on silence, when the default names one of the options.
    /// A default naming no option is left unshown rather than printed as a raw
    /// decision word.
    var defaultOption: Option? { option(id: defaultChoiceID) }

    var answeredOption: Option? { option(id: answeredChoiceID) }
}

/// Why a record could not be read. Kept with the unreadable row for diagnosis;
/// the reader is only told that the card can't be read here.
struct ElicitationDecodeError: Error, Equatable, LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

extension ElicitationRecord {
    /// A time on a card, in milliseconds since 1970, kept between 1970 and the year 9999. Everything that counts with it can
    /// then add and subtract without running over, and a deadline outside still means "over" or "not in our lifetime".
    private static func moment(_ object: [String: Any], _ key: String) -> Int64? {
        Wire.int64(object, key).map { min(max($0, 0), 253_402_300_799_999) }
    }

    /// The card kinds this build knows how to answer. A card of any other kind
    /// has no answer path of its own here, so it can only be declined.
    private static let knownKinds: Set<String> = [
        "consent", "flow_decision", ElicitationWireKeys.kindFlowInstall, "macos_permission", "package", "tool_permission",
        ConfigPlanCard.kind, SandboxEscapeCard.kind, VaultAccessCard.kind, RecoveryPasskeyPhoneCard.kind,
        ElicitationWireKeys.kindSecretUse, "grant",
    ]

    /// Whether the card has a fact, a preview or a text that isn't in the form in which this phone shows it. An empty one
    /// is nothing to show, and so is a member that isn't there.
    private static func leavesOut(_ object: [String: Any]) -> Bool {
        typealias K = ElicitationWireKeys
        func broken(_ value: Any?, _ members: String...) -> Bool {
            guard let value, !(value is NSNull) else { return false }
            guard let entry = value as? [String: Any] else { return true }
            return !members.allSatisfy { entry[$0] is String }
        }
        if let facts = object[K.facts], !(facts is NSNull) {
            guard let facts = facts as? [Any], !facts.contains(where: { broken($0, K.factLabel, K.factValue) }) else { return true }
        }
        return broken(object[K.preview], K.previewLabel, K.previewText) || broken(object[K.dryRunText], K.dryRunSummary)
            || broken(object[K.explanation], K.authorTextLabel, K.authorTextText)
            || broken(object[K.changes], K.authorTextLabel, K.authorTextText)
    }

    /// Detect the wire marker without requiring any of the batch to be readable.
    static func hasGrantBatchMarker(_ object: [String: Any]) -> Bool {
        (object["grant"] as? [String: Any])?.keys.contains("records") == true
    }

    /// Builds a record from one decoded reply object.
    ///
    /// Read field by field rather than through `Codable` so every name comes from
    /// `ElicitationWireKeys`, and so an optional part that is malformed costs only
    /// that part: a fact with an empty value is skipped, a preview with no text
    /// is absent. A card with a part that isn't in its form at all can only be
    /// declined (`leavesOut`). Only the parts without which the card cannot be answered safely
    /// are required: the id, the owning agent, the prompt, and at least one
    /// option carrying both an id and a label.
    ///
    /// `vault` is the one of the computer that has sent the card, from its pairing (`ManagementClient.vaultMemberID`). Without
    /// it a permission or an installation that would be signed for any vault can only be declined.
    init(wire value: Any, vault: String? = nil) throws {
        typealias K = ElicitationWireKeys
        guard let object = value as? [String: Any] else {
            throw ElicitationDecodeError(reason: "the record is not an object")
        }
        if Self.hasGrantBatchMarker(object), (object[K.kind] as? String) != "grant" {
            throw ElicitationDecodeError(reason: "the record has a grant batch under the wrong kind")
        }
        guard let id = Wire.string(object, K.elicitationID) else {
            throw ElicitationDecodeError(reason: "the record has no id")
        }
        guard let prompt = Wire.string(object, K.prompt) else {
            throw ElicitationDecodeError(reason: "the record has no prompt")
        }
        let subjectObject = object[K.subject] as? [String: Any] ?? [:]
        guard let subjectLabel = Wire.string(subjectObject, K.subjectLabel) else {
            throw ElicitationDecodeError(reason: "the record does not say who is asking")
        }
        // Every record the provider serves states where it stands. Guessing a
        // missing state could show a settled request as answerable, so a
        // record without one is unreadable rather than inferred.
        guard let state = Wire.string(object, K.state) else {
            throw ElicitationDecodeError(reason: "the record does not say whether it is still open")
        }
        guard let kind = Wire.string(object, K.kind) else {
            throw ElicitationDecodeError(reason: "the record does not say what kind of request it is")
        }
        let rawOptions = object[K.options] as? [Any] ?? []
        let options = try rawOptions.compactMap { raw -> Option? in
            let once = try TransientPreviewMarker.assertion((raw as? [String: Any])?[K.optionOnce])
            guard let entry = raw as? [String: Any],
                  let optionID = Wire.string(entry, K.optionID),
                  let label = Wire.string(entry, K.optionLabel)
            else {
                if once { throw ElicitationDecodeError(reason: "the one-time choice is unreadable") }
                return nil
            }
            let group = Wire.string(entry, K.optionGroup)
            return Option(
                id: optionID, label: label,
                effect: ElicitationEffect(wire: entry[K.optionEffect] as? String),
                detail: Wire.string(entry, K.optionDetail),
                group: group, groupUnreadable: entry[K.optionGroup] != nil && group == nil, once: once,
                requirePresence: Self.presenceRequired(entry[K.optionRequirePresence]),
                carriesPermission: entry.keys.contains(K.optionGrant))
        }
        // A card with no options at all is informational: it tells the reader
        // to do something elsewhere, such as granting a macOS privacy
        // permission, and the provider refuses any answer to it. A card that
        // offers options of which none can be read is a different matter:
        // something is answerable and this build can't show it.
        guard rawOptions.isEmpty || !options.isEmpty else {
            throw ElicitationDecodeError(reason: "the record offers no readable options")
        }

        elicitationID = id
        if let value = object["round"] {
            guard let number = value as? NSNumber,
                  CFGetTypeID(number) == CFNumberGetTypeID(), !CFNumberIsFloatType(number),
                  number.uint64Value > 0, number == NSNumber(value: number.uint64Value)
            else { throw ElicitationDecodeError(reason: "the record has an invalid round") }
            round = number.uint64Value
        }
        if let body = object["unverified"] as? [String: Any],
           let code = Wire.string(body, "code"), let at = Wire.int64(body, "reported_at_ms") {
            unverified = Unverified(code: code, reportedAtMs: at)
        }
        self.prompt = prompt
        self.options = options
        optionsIncomplete = options.count != rawOptions.count
        subject = Subject(
            agentID: Wire.string(subjectObject, K.subjectAgentID),
            headAgentID: Wire.string(subjectObject, K.subjectHeadAgentID),
            label: subjectLabel,
            viaWorker: (subjectObject[K.subjectViaWorker] as? Bool) == true,
            workerTitle: Wire.string(subjectObject, K.subjectWorkerTitle))
        requesterName = Wire.string(object, K.requesterName)
        noAnswer = Wire.string(object, K.noAnswer).flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        appliesTo = Wire.string(object, K.appliesTo)
        if kind == "consent" { signIn = SignIn(wire: object[K.signIn]) }
        createdAtMs = Self.moment(object, K.createdAtMs)
        expiresAtMs = Self.moment(object, K.expiresAtMs)
        blockUntilMs = Self.moment(object, K.blockUntilMs)
        replaces = (object[K.replaces] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty && $0 != id }
        self.kind = kind
        self.state = state
        // Only an ordinary card can have a permission behind an option. The
        // ways to answer the other kinds don't look for one, so a yes there
        // would leave out its signature.
        if kind != "consent", options.contains(where: { $0.carriesPermission }) { inputsUnreadable = true }
        if !Self.knownKinds.contains(kind) { inputsUnreadable = true }
        requirePresence = Self.presenceRequired(object[K.requirePresence])
        isTapEnough = kind == SandboxEscapeCard.kind && object[K.requirePresence] != nil && !requirePresence
        if let rawPicks = object[K.cardPicks] {
            cardPicks = CardPicks(wire: rawPicks)
            cardPicksUnreadable = cardPicks == nil
        }
        picksDigest = object[K.picksDigest] as? String
        if object[K.picksDigest] != nil, cardPicks == nil { cardPicksUnreadable = true }
        recordedSelections = object["selections"] as? [String: [String]]
        inputSupplied = object["input_supplied"] as? Bool == true
        if let inputs = object["inputs"] {
            if kind != "consent" {
                inputsUnreadable = true
            } else if let list = inputs as? [Any], list.isEmpty {
                // An empty list is the ordinary card with no field.
            } else if let list = inputs as? [Any], list.count == 1,
                      let input = try? SealedTextInput(wire: list[0]) {
                sealedTextInput = input
            } else {
                inputsUnreadable = true
            }
        }
        title = Wire.string(object, K.title)
        if let targetObject = object[K.target] as? [String: Any],
           let label = Wire.string(targetObject, K.targetLabel),
           let targetKind = Wire.string(targetObject, K.targetKind) {
            target = Target(kind: targetKind, label: label)
        } else {
            target = nil
        }
        // A card the tracker marked as a media request never shows the
        // ordinary spending card's rows, even when its scope also carries
        // ordinary limit fields.
        let mediaMarked = SpendingMediaCard.isMarked(requesterLabel: object["requesterLabel"], scope: object["scope"])
        if !mediaMarked, kind == "consent", target?.kind == "spend", object["requesterLabel"] as? String == "reserved:astrocyte" {
            spendingScope = SpendingCardScope(wire: object["scope"])
        }
        facts = (object[K.facts] as? [Any] ?? []).compactMap { raw in
            guard let entry = raw as? [String: Any],
                  let label = Wire.string(entry, K.factLabel),
                  let value = Wire.string(entry, K.factValue)
            else { return nil }
            return Fact(label: label, value: value)
        }
        if let previewObject = object[K.preview] as? [String: Any],
           let previewLabel = Wire.string(previewObject, K.previewLabel),
           let text = Wire.string(previewObject, K.previewText) {
            preview = Preview(label: previewLabel, text: text)
        } else {
            preview = nil
        }
        // The person says yes to all that the card says. If the computer sent a
        // part that this phone can't show, there's only a no.
        if Self.leavesOut(object) { inputsUnreadable = true }
        // A malformed marker makes the whole card unreadable: a card that
        // asks for its text to be read before an approve must never be shown
        // as an ordinary card that can be approved without it.
        if let marker = object[K.transientPreview] {
            guard kind == "consent", state == K.statePending, object[K.preview] == nil,
                  Set(options.map(\.id)).count == options.count else {
                throw ElicitationDecodeError(reason: "the temporary preview conflicts with the card")
            }
            transientPreview = try TransientPreviewMarker(wire: marker)
        }
        if let choice = options.first(where: \.once) {
            guard kind == "consent", state == K.statePending, transientPreview?.complete == true,
                  options.count == rawOptions.count, options.filter(\.once).count == 1,
                  choice.isOrdinary, choice.effect.isGrant, Set(options.map(\.id)).count == options.count else {
                throw ElicitationDecodeError(reason: "the one-time choice does not match a complete preview")
            }
        }
        func authorText(_ key: String) -> AuthorText? {
            guard let block = object[key] as? [String: Any],
                  let label = Wire.string(block, K.authorTextLabel),
                  let text = Wire.string(block, K.authorTextText)
            else { return nil }
            return AuthorText(label: label, text: text)
        }
        explanation = authorText(K.explanation)
        changes = authorText(K.changes)
        if kind == "flow_install" || kind == "package" {
            warnings = ElicitationStructuredContent.warnings(object["warnings"])
            comparison = ElicitationStructuredContent.comparison(object["comparison"])
            capabilities = ElicitationStructuredContent.capabilities(object["capabilities"])
        }
        if let codeObject = object[K.sourceCode] as? [String: Any],
           let text = Wire.string(codeObject, K.sourceText) {
            sourceCode = SourceCode(language: Wire.string(codeObject, K.sourceLanguage), text: text)
        } else {
            sourceCode = nil
        }
        if let dryRunObject = object[K.dryRunText] as? [String: Any],
           let summary = Wire.string(dryRunObject, K.dryRunSummary) {
            func lines(_ key: String) -> [String] {
                (dryRunObject[key] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
            }
            dryRun = DryRun(
                summary: summary, would: lines(K.dryRunWould), problems: lines(K.dryRunProblems))
        } else {
            dryRun = nil
        }
        defaultChoiceID = Wire.string(object, K.defaultChoice)
        urgency = Wire.string(object, K.urgency)
        materialDamage = object[K.materialDamage] as? Bool
        onExpiry = Wire.string(object, K.onExpiry)
        lateExecution = Wire.string(object, K.lateExecution)
        answeredChoiceID = Wire.string(object, K.answeredChoiceID)
        answeredAtMs = Wire.int64(object, K.answeredAtMs)
        execution = Wire.string(object, K.execution)
        executionReason = Wire.string(object, K.executionReason)
        withdrawnReason = Wire.string(object, K.withdrawnReason)
        atConsole = Wire.string(object, "atConsole")
        if let flag = object["signatureList"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
            signatureList = flag.boolValue
        }
        if let body = object["package"] as? [String: Any],
           let name = Wire.string(body, "package"),
           let version = Wire.int64(body, "version"),
           let hash = Wire.string(body, "code_hash") {
            package = Package(name: name, version: version, codeHash: hash,
                              script: body["script"] as? String,
                              manifestJSON: body["manifest_json"] as? String)
        } else {
            package = nil
        }
        if let body = object[K.secretUse] as? [String: Any], let items = body[K.secretUseItems] as? [Any] {
            secretUseItems = items.map { raw in
                let item = raw as? [String: Any] ?? [:]
                return SecretUseWireItem(
                    requestID: Wire.string(item, K.secretUseRequestID),
                    statementB64URL: Wire.string(item, K.secretUseStatement))
            }
        }
        if isSecretUse, let answer = object["secretUseAnswer"] as? [String: Any] {
            secretUseAnswerEnvelope = Wire.string(answer, K.paramEnvelope).flatMap(Base64URL.decode)
        }
        if isConfigPlan {
            configPlan = ConfigPlanCard.plan(wire: object["configPlan"])
            configPlanTexts = ConfigPlanTexts(texts: object["fieldTexts"], directions: object["fieldDirections"], plan: configPlan)
        }
        if isVaultAccess {
            vaultAccessBytes = VaultAccessCard.statementBytes(from: object)
            vaultAccess = try? VaultAccessCard.read(object)
        }
        if isRecoveryPasskeyPhone {
            recoveryPasskeyPhone = RecoveryPasskeyPhoneCard.statement(from: object)
        }
        if isSandboxEscape {
            sandboxEscape = SandboxEscapeCard.Request.read(object["sandboxEscape"])
            if let value = object["commandNote"] {
                // The line warns that something isn't shown, so a card that loses it must not offer to run the command.
                guard let note = value as? String, (1...500).contains(note.count), SecretLocalUse.isSingleLineText(note) else {
                    throw ElicitationDecodeError(reason: "the sandbox card has an unreadable note about its command")
                }
                commandNote = note
            }
            if let value = object["includeWorktrees"] {
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                    throw ElicitationDecodeError(reason: "the sandbox answer has an invalid worktree scope")
                }
                includeWorktrees = number.boolValue
            }
        }
        // Only the presence of `secrets` makes this a card that asks for
        // them; a malformed value still does, and is then unreadable rather
        // than drawn as an install that asks for nothing.
        if let body = object[K.flowInstall] as? [String: Any], body.keys.contains(K.flowInstallSecrets) {
            let served = (body[K.flowInstallSecrets] as? [Any])?.map { $0 as? [String: Any] ?? [:] }
            let asksForPermissions = served?.contains { $0.keys.contains(K.flowInstallGrant) } == true
            let permissions = asksForPermissions ? FlowSecretsCard.permissions(object, vault: vault) : [:]
            let entries = served?.map { entry in
                let requestID = Wire.string(entry, K.secretUseRequestID)
                let served = SignedPermission.Served(entry[K.flowInstallGrant])
                return FlowSecretsWireEntry(
                    requestID: requestID, statementB64URL: Wire.string(entry, K.secretUseStatement),
                    permission: requestID.flatMap { permissions[$0] }.flatMap { SignedPermission($0, served: served) },
                    members: Set(entry.keys))
            }
            flowSecrets = FlowSecretsWire(
                identity: try? SecretFlowIdentity(object: body[K.flowInstallIdentity]), entries: entries)
        }
        // Read last: whether the media card can be drawn depends on every
        // other part of the card. A marked card that can't be read exactly
        // goes down the unreadable path, where only its decline is offered.
        if mediaMarked {
            spendingMediaMarked = true
            spendingMedia = SpendingMediaCard.read(self, served: object)
            if spendingMedia == nil { inputsUnreadable = true }
        }
        if kind == "consent", state == K.statePending, hasSignedChoices { choices = CardChoices(object) }
        if isGrantCard {
            // SignedKit reads what is signed, who files it, the target, the
            // default and the choices. These parts it doesn't look at: an
            // unanswered card has to end in a no, and a choice in a group of
            // its own isn't one of the card's plain choices.
            guard onExpiry == "deny", !inputSupplied, !mediaMarked, !asksForPicks,
                  !optionsIncomplete, options.allSatisfy(\.isOrdinary),
                  soleOrdinaryOption(effect: .decline)?.id == "decline",
                  let card = PermissionCard(wire: object, vault: vault)
            else { inputsUnreadable = true; return }
            permissionCard = card
        }
        // What is signed decides what a yes means. On a card of another kind nobody reads it, so that one could ask in ordinary
        // words for something else.
        let signedParts = ["grant": "grant", K.secretUse: K.kindSecretUse, "configPlan": ConfigPlanCard.kind, "vaultAccess": VaultAccessCard.kind]
        if signedParts.contains(where: { kind != $0.value && !(object[$0.key] is NSNull?) }) { inputsUnreadable = true }
    }

    /// Names can resolve between reads, even within a round. The computer
    /// identifies a decision by the exact record and payload, not their labels.
    func sameGrantStatement(as other: Self) -> Bool {
        guard isGrantCard, other.isGrantCard, elicitationID.utf8.elementsEqual(other.elicitationID.utf8),
              round == other.round else { return false }
        if let permissionCard, let fresh = other.permissionCard {
            // Several permissions with another end are another decision.
            return permissionCard.asksTheSame(as: fresh) && (permissionCard.permissions.count < 2 || expiresAtMs == other.expiresAtMs)
        }
        // An unreadable card can acknowledge a decline, never an approval.
        return permissionCard == nil && (other.answeredChoiceID == "decline" || other == self)
    }

    func keepsGrantReviewOpen(with other: Self) -> Bool {
        permissionCard != nil && other.permissionCard != nil && sameGrantStatement(as: other)
            && signatureList == other.signatureList
            && isPending && other.isPending && computer == other.computer && atConsole == nil && other.atConsole == nil
            && expiresAtMs == other.expiresAtMs
    }
}

private extension ElicitationRecord.SignIn {
    init?(wire value: Any?) {
        typealias K = ElicitationWireKeys
        guard let object = value as? [String: Any],
              let label = Wire.string(object, K.signInLabel),
              let provider = Wire.string(object, K.signInProvider),
              let id = Wire.string(object, K.signInID),
              let scopes = object[K.signInScopes] as? [String]
        else { return nil }
        let resource = Wire.string(object, K.signInResource)
        guard resource != nil || object[K.signInResource] == nil else { return nil }
        self.init(label: label, provider: provider, id: id, resource: resource, scopes: scopes)
    }
}

/// Field readers for decoded JSON objects. Numbers arrive as `NSNumber`, and a
/// timestamp sent as a float must still read as milliseconds.
private enum Wire {
    static func string(_ object: [String: Any], _ key: String) -> String? {
        guard let value = object[key] as? String, !value.isEmpty else { return nil }
        return value
    }

    static func int64(_ object: [String: Any], _ key: String) -> Int64? {
        (object[key] as? NSNumber)?.int64Value
    }
}

/// One consent row this build could not read.
///
/// Kept rather than dropped for the same reason unreadable asks are: a consent
/// request that silently vanishes leaves an agent waiting with nothing on the
/// phone to say so. The identity and owning agent are salvaged when present, so
/// the notice can appear under the right agent.
struct UnreadableElicitationRow: Equatable, Sendable, Identifiable {
    let elicitationID: String?
    let headAgentID: String?
    let prompt: String?
    let reason: String
    /// The paired computer that served the row, as on `ElicitationRecord`.
    var computer: Int = 0
    var id: String { ElicitationRecord.key(elicitationID ?? reason, computer: computer) }
}

/// A pending-consent read: the records this build understood, and the rows it
/// could not.
struct ElicitationListPage: Equatable, Sendable {
    var records: [ElicitationRecord]
    var unreadable: [UnreadableElicitationRow]
}

/// How an answer landed.
enum ElicitationAnswerOutcome: Equatable, Sendable {
    /// This device's choice is the recorded one. Repeating the same choice
    /// after it settled also lands here (`alreadyAnswered: true` on the wire)
    /// and is shown the same way: the operation is idempotent.
    case settled(ElicitationRecord)
    /// The record had already settled some other way — a different choice from
    /// another device, an expiry, or a withdrawal. Carries what was recorded so
    /// the card can show it; this is an outcome, not a failure.
    case conflict(ElicitationRecord)
    /// The provider no longer has the record.
    case notFound
    /// A `config_plan` answer named a round the card is no longer in
    /// (`round_changed`). Nothing was recorded.
    case roundChanged(currentRound: UInt64)
    /// A `config_plan` approval carried a statement already recorded once
    /// (`statement_reused`). Nothing was recorded, and the same statement is
    /// never sent again.
    case statementReused
    /// The provider refused this answer without settling the returned card.
    case cardRefused(CardRefusal, ElicitationRecord, pickSection: String?)

    enum CardRefusal: String, Equatable, Sendable {
        case changed = "elicitation_card_changed"
        case pickInvalid = "elicitation_pick_invalid"
        case presenceRequired = "elicitation_presence_required"
        /// An approve of a card with a temporary preview carried no challenge.
        case previewRequired = "elicitation_preview_required"
    }

    var record: ElicitationRecord? {
        switch self {
        case let .settled(record), let .conflict(record): return record
        case let .cardRefused(_, record, _): return record
        case .notFound, .roundChanged, .statementReused: return nil
        }
    }
}

enum ElicitationReplyParser {
    /// Decodes the list row by row, so one unreadable record costs only itself.
    ///
    /// The reply is `{records: [...]}`. Any other shape throws: that is the
    /// operation being wrong, and reading it as "nothing pending" would hide a
    /// broken read.
    static func page(from raw: Any, hidingKinds: Set<String> = [], vault: String? = nil) throws -> ElicitationListPage {
        guard let rows = (raw as? [String: Any])?[ElicitationWireKeys.listRows] as? [Any] else {
            throw ManagementCallError(message: "consent list reply had no records list")
        }
        var records: [ElicitationRecord] = []
        var unreadable: [UnreadableElicitationRow] = []
        for row in rows {
            if let object = row as? [String: Any], let kind = object[ElicitationWireKeys.kind] as? String,
               hidingKinds.contains(kind), !ElicitationRecord.hasGrantBatchMarker(object) { continue }
            do {
                records.append(try ElicitationRecord(wire: row, vault: vault))
            } catch {
                unreadable.append(salvagedRow(from: row, reason: error.localizedDescription))
            }
        }
        return ElicitationListPage(records: records, unreadable: unreadable)
    }

    private static func salvagedRow(from row: Any, reason: String) -> UnreadableElicitationRow {
        typealias K = ElicitationWireKeys
        let object = row as? [String: Any] ?? [:]
        let subject = object[K.subject] as? [String: Any] ?? [:]
        func text(_ source: [String: Any], _ key: String) -> String? {
            guard let value = source[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        return UnreadableElicitationRow(
            elicitationID: text(object, K.elicitationID),
            headAgentID: text(subject, K.subjectHeadAgentID),
            prompt: (object[K.kind] as? String) == RecoveryPasskeyPhoneCard.kind ? RecoveryPasskeyPhoneCard.title : text(object, K.prompt),
            reason: reason)
    }

    /// Reads the reply to `consent.answer`.
    ///
    /// Every reply is an object with `ok`. Success and conflict both carry the
    /// record under `elicitation`; a conflict's record is the outcome that was
    /// already recorded, which the card shows in place of this device's choice.
    /// `alreadyAnswered` on a success needs no separate handling: the same
    /// choice sent twice is shown exactly as the first answer was.
    static func answerOutcome(from raw: Any, vault: String? = nil) throws -> ElicitationAnswerOutcome {
        typealias K = ElicitationWireKeys
        guard let object = raw as? [String: Any], let ok = object[K.replyOK] as? Bool else {
            throw ManagementCallError(message: "consent answer reply had no ok field")
        }
        let code = object[K.replyCode] as? String
        if !ok, code == "elicitation_expired" {
            throw ManagementCallError(message: "Consent request expired", code: code)
        }
        if !ok, code == K.codeNotFound { return .notFound }
        if !ok, code == K.codeRoundChanged {
            guard let detail = object["detail"] as? [String: Any], let round = detail["currentRound"] as? NSNumber,
                  CFGetTypeID(round) == CFNumberGetTypeID(), !CFNumberIsFloatType(round), round.int64Value >= 0
            else { throw ManagementCallError(message: "round_changed reply had no current round") }
            return .roundChanged(currentRound: round.uint64Value)
        }
        if !ok, code == K.codeStatementReused { return .statementReused }
        guard let recordValue = object[K.replyRecord] else {
            throw ManagementCallError(message: "consent answer reply carried no record")
        }
        let record = try ElicitationRecord(wire: recordValue, vault: vault)
        if ok { return .settled(record) }
        if let code, let refusal = ElicitationAnswerOutcome.CardRefusal(rawValue: code), record.isPending {
            let section = refusal == .pickInvalid ? (object["message"] as? [String: Any])?["section"] as? String : nil
            return .cardRefused(refusal, record, pickSection: section)
        }
        guard code == K.codeConflict else {
            throw ManagementCallError(message: "consent answer was refused: \(code ?? "no code")")
        }
        return .conflict(record)
    }
}
