import Foundation
import Observation

enum CommandArgumentInput: Equatable {
    case text(String)
    case value(CommandArgumentValue)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.text(a), .text(b)): return a.utf8.elementsEqual(b.utf8)
        case let (.value(a), .value(b)): return a == b
        default: return false
        }
    }
}

/// The commands a person can run on one chat's session from its message bar,
/// and the one they picked: its preview, its run and what the run did.
///
/// The chat feeds it the draft as it changes and tells it when the
/// conversation moved on; it decides what the bar and the card above it show.
/// The rules that matter are enforced here rather than in the views: a run
/// goes out only for the preview on screen, only once its confirmation was
/// given, and each press makes exactly one request id, which every repeat of
/// that press reuses.
@MainActor @Observable
final class CommandPalette {
    enum PreviewState: Equatable {
        case waitingForArguments
        case loading
        case loaded(UserCommandPreview)
        case failed
    }

    /// The subject, command and preview the reader saw when activating Run.
    struct RunSnapshot: Equatable {
        let subject: UserCommandSubject
        let command: UserCommand
        let preview: UserCommandPreview
        let args: [String: CommandArgumentValue]
        fileprivate let revision: UInt64
    }

    enum Phase: Equatable {
        case idle
        /// A run is out. After a moment without an answer the card says it's
        /// waiting for approval, since a module may hold the call open for up
        /// to five minutes while it asks.
        case running(waitingForApproval: Bool)
    }

    /// What the card shows once a run answered.
    struct Result: Equatable {
        let title: String
        let sentence: String
        let facts: [CommandFactLine]
        let open: UserCommandRunReply.Open?
        let succeeded: Bool
    }

    /// At most this many suggestions show above the bar.
    static let suggestionLimit = 4
    /// Previews are asked again at most this often.
    static let refreshInterval: Duration = .milliseconds(500)
    static let argumentEditDelay: Duration = .milliseconds(400)
    /// How long a run may go unanswered before the card says it's waiting.
    static let approvalNoticeDelay: Duration = .seconds(2)

    private let client: any ManagementClient
    private let computerName: String?
    private let makeRequestID: () -> String
    private let confirmOwner: (String) async -> Bool
    private let runner: CommandRunner

    @ObservationIgnored private var runRevision: UInt64 = 0
    private(set) var subject: UserCommandSubject? {
        didSet { if subject != oldValue { runRevision &+= 1 } }
    }
    private(set) var commands: [UserCommand] = []
    /// Shown above the bar while the draft is a slash and a filter.
    private(set) var suggestions: [UserCommand] = []
    private(set) var picked: UserCommand? {
        didSet { if picked != oldValue { runRevision &+= 1 } }
    }
    private(set) var preview: PreviewState? {
        didSet { if preview != oldValue { runRevision &+= 1 } }
    }
    /// The last preview's shape leaves room for the loading line without moving the card.
    private(set) var previewReserve: UserCommandPreview?
    private var previewArgs: [String: CommandArgumentValue]?
    private var argumentEdits: [String: CommandArgumentInput] = [:]
    private var moduleRefusedKey: String?
    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { runRevision &+= 1 } }
    }
    private(set) var result: Result?
    private(set) var showsSummarizer = false
    private var latestSummarizer: SummarizerState?
    private var earlierWrapup: SummarizerState.Wrapup?
    var onSummarizerScheduled: (() -> Void)?
    /// A short line under the preview, such as why a press didn't run.
    private(set) var notice: String?
    /// Whether the preview's table is open.
    var tableExpanded = false {
        didSet {
            guard tableExpanded != oldValue else { return }
            runRevision &+= 1
            onChange?()
        }
    }
    /// Called after anything the bar or the card draws changed.
    var onChange: (() -> Void)?

    private var listTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration: UUID?
    private var lastPreviewRequest: ContinuousClock.Instant?
    /// Where the preview being asked stands. It is always for the arguments
    /// on screen: changing one cancels it and asks for a new preview.
    private enum PreviewRequest {
        /// Not sent yet, so it will show whatever the conversation holds then.
        case waitingToSend
        case sent
        /// The conversation moved on after it was sent.
        case sentAndDueAgain
    }
    private var previewRequest: PreviewRequest?
    private var isActive = true
    private var draft = ""
    private var draftHasOtherContent = false

    init(
        client: any ManagementClient,
        computerName: String?,
        makeRequestID: @escaping () -> String = UserCommandRequests.makeRequestID,
        confirmOwner: @escaping (String) async -> Bool = CommandOwnerCheck.confirm(reason:),
        runner: CommandRunner? = nil
    ) {
        self.client = client
        self.computerName = computerName
        self.makeRequestID = makeRequestID
        self.confirmOwner = confirmOwner
        self.runner = runner ?? CommandRunner(client: client)
    }

    // MARK: The chat's session

    /// Takes the subject from the chat's latest details reply. Nil means the
    /// chat has none, and offers no commands.
    func setSubject(_ subject: UserCommandSubject?) {
        guard subject != self.subject else { return }
        self.subject = subject
        listTask?.cancel()
        commands = []
        clearPick()
        result = nil
        refreshSuggestions()
        onChange?()
        guard let subject else { return }
        listTask = Task { [weak self] in
            guard let self else { return }
            let params = UserCommandRequests.list(subject: subject)
            guard let data = try? await client.call(method: FedOperation.commandsList.rawValue, params: params),
                  let commands = try? UserCommandList.decode(data),
                  !Task.isCancelled, self.subject == subject
            else { return }
            self.commands = commands
            refreshSuggestions()
            onChange?()
        }
    }

    /// Waits for the command list a subject started, for tests.
    func listLoaded() async { await listTask?.value }

    // MARK: Suggestions

    /// The draft as the person typed it. `hasOtherContent` is true when it
    /// also holds quotes or staged attachments, which no command takes.
    func draftChanged(_ text: String, hasOtherContent: Bool = false) {
        draft = text
        draftHasOtherContent = hasOtherContent
        let before = suggestions
        refreshSuggestions()
        if suggestions != before { onChange?() }
    }

    private func refreshSuggestions() {
        suggestions = Self.suggestions(
            for: draft, in: commands, enabled: picked == nil && !draftHasOtherContent)
    }

    /// The commands a slash draft offers. Only a draft that starts with `/`
    /// and is still one line offers any; the rest of it filters by title,
    /// command id and module name, with matches at a word's start first.
    static func suggestions(for draft: String, in commands: [UserCommand], enabled: Bool = true) -> [UserCommand] {
        guard enabled, draft.hasPrefix("/"), !draft.contains("\n") else { return [] }
        let query = draft.dropFirst().trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return Array(commands.prefix(suggestionLimit)) }
        func words(_ command: UserCommand) -> [String] {
            (command.title + " " + command.commandID.replacingOccurrences(of: "_", with: " ") + " "
                + ModuleNames.name(for: command.module)).lowercased()
                .split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
        }
        let atStart = commands.filter { words($0).contains { $0.hasPrefix(query) } }
        let inside = commands.filter { command in
            !atStart.contains(command)
                && (command.title.lowercased().contains(query) || command.commandID.contains(query))
        }
        return Array((atStart + inside).prefix(suggestionLimit))
    }

    // MARK: Picking

    /// Puts `command` in the bar in place of the draft and asks its preview.
    func pick(_ command: UserCommand) {
        guard commands.contains(command) else { return }
        clearPick()
        picked = command
        result = nil
        suggestions = []
        loadPreview()
    }

    /// Takes the command out of the bar; the bar is a message bar again. A
    /// command stays while its run is out, so its answer has a card to land on.
    func unpick() {
        guard picked != nil, phase == .idle else { return }
        clearPick()
        refreshSuggestions()
        onChange?()
    }

    /// A tap on a Run that needs the hold says so.
    func showHoldHint() {
        guard picked?.confirmation.needsHold == true, notice != CommandWording.holdHint else { return }
        notice = CommandWording.holdHint
        onChange?()
    }

    func dismissResult() {
        guard result != nil else { return }
        result = nil
        onChange?()
    }

    private func clearPick() {
        cancelPreview()
        cancelPreviewRefresh()
        picked = nil
        preview = nil
        previewArgs = nil
        previewReserve = nil
        argumentEdits = [:]
        moduleRefusedKey = nil
        notice = nil
        showsSummarizer = false
        earlierWrapup = nil
        tableExpanded = false
        phase = .idle
    }

    private func cancelPreview() {
        previewTask?.cancel()
        previewRequest = nil
    }

    private func cancelPreviewRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        refreshGeneration = nil
    }

    // MARK: Preview

    func argumentInput(for arg: UserCommand.Arg) -> CommandArgumentInput? {
        argumentEdits[arg.key] ?? arg.defaultValue.map(CommandArgumentInput.value)
            ?? (arg.kind == "toggle" ? .value(.toggle(false)) : nil)
    }

    func setArgument(_ input: CommandArgumentInput, for key: String) {
        guard phase == .idle, !showsSummarizer, let arg = picked?.args.first(where: { $0.key == key }),
              arg.isEditable, argumentInput(for: arg) != input else { return }
        argumentEdits[key] = input
        if moduleRefusedKey == key { moduleRefusedKey = nil }
        notice = nil
        runRevision &+= 1
        cancelPreviewRefresh()
        loadPreview(after: Self.argumentEditDelay)
    }

    func argumentIsRefused(_ arg: UserCommand.Arg) -> Bool {
        if moduleRefusedKey == arg.key { return true }
        if case .refused = resolve(arg) { return true }
        return false
    }

    private enum ResolvedArgument {
        case omitted, missing, refused
        case changed(CommandArgumentValue)
    }

    private func resolve(_ arg: UserCommand.Arg) -> ResolvedArgument {
        guard arg.isEditable else { return .omitted }
        let value: CommandArgumentValue
        switch argumentInput(for: arg) {
        case .none: return .missing
        case .value(let input)?: value = input
        case .text(let text)?:
            if arg.kind == "number" {
                guard !text.isEmpty else { return .missing }
                let decimal = Locale.current.decimalSeparator ?? "."
                let normalized = text.replacingOccurrences(of: decimal, with: ".")
                guard normalized.wholeMatch(of: #/[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?/#) != nil,
                      let number = Double(normalized) else { return .refused }
                value = .number(number)
            } else {
                if arg.kind == "agent", text.isEmpty { return .missing }
                value = .string(text)
            }
        }
        guard arg.accepts(value) else { return .refused }
        return value == arg.defaultValue ? .omitted : .changed(value)
    }

    private func argumentParams(for command: UserCommand) -> [String: CommandArgumentValue]? {
        var args: [String: CommandArgumentValue] = [:]
        for arg in command.args {
            switch resolve(arg) {
            case .changed(let value): args[arg.key] = value
            case .omitted: break
            case .missing, .refused: return nil
            }
        }
        return args
    }

    private func refusedKey(for field: String?, in command: UserCommand) -> String? {
        command.args.first { field == "args.\($0.key)" }?.key
    }

    /// The conversation moved on (a transcript or live-text notice), so the
    /// preview may be out of date. It's asked again at most twice a second,
    /// only while a picked command's card shows and the app is in front.
    ///
    /// A preview already on its way is left to arrive, and another is asked
    /// once it has: on a slow link, replacing it at every change would mean
    /// none ever arrives while the reply is being written.
    func conversationChanged() {
        guard let picked, isActive, refreshTask == nil, moduleRefusedKey == nil else { return }
        switch previewRequest {
        case .waitingToSend?, .sentAndDueAgain?: return
        case .sent?:
            previewRequest = .sentAndDueAgain
            return
        case nil: break
        }
        guard argumentParams(for: picked) != nil else { return }
        let wait: Duration
        if let last = lastPreviewRequest {
            let elapsed = ContinuousClock.now - last
            wait = elapsed >= Self.refreshInterval ? .zero : Self.refreshInterval - elapsed
        } else {
            wait = .zero
        }
        let generation = UUID()
        refreshGeneration = generation
        refreshTask = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard let self, !Task.isCancelled, refreshGeneration == generation else { return }
            refreshTask = nil
            refreshGeneration = nil
            // A conversation notice doesn't change the arguments of the preview on screen.
            loadPreview(keepingCurrent: true)
        }
    }

    /// The app went to the background (false) or came back (true). Previews
    /// stop in the background and are asked once on return.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            if picked != nil, moduleRefusedKey == nil { loadPreview(keepingCurrent: showsSummarizer) }
        } else {
            cancelPreviewRefresh()
            if picked?.args.isEmpty == false { cancelPreview() }
        }
    }

    private func loadPreview(after delay: Duration = .zero, keepingCurrent: Bool = false) {
        guard let command = picked, let subject else { return }
        cancelPreview()
        // This request also answers a refresh still waiting for its turn,
        // which would otherwise cancel it half a second later.
        cancelPreviewRefresh()
        guard let args = argumentParams(for: command) else {
            previewArgs = nil
            preview = .waitingForArguments
            onChange?()
            return
        }
        if !keepingCurrent {
            previewArgs = nil
            preview = .loading
            onChange?()
        }
        guard isActive else { return }
        previewRequest = .waitingToSend
        previewTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled else { return }
            lastPreviewRequest = .now
            previewRequest = .sent
            let params = UserCommandRequests.preview(command, subject: subject, args: args)
            do {
                let data = try await client.call(method: FedOperation.commandsPreview.rawValue, params: params)
                guard !Task.isCancelled else { return }
                let next = try UserCommandPreview.decode(data)
                previewArgs = args
                previewReserve = next
                preview = .loaded(next)
            } catch {
                guard !Task.isCancelled else { return }
                if let key = refusedKey(for: CommandArgumentRefusal.field(in: error), in: command) {
                    moduleRefusedKey = key
                    previewArgs = nil
                    preview = .waitingForArguments
                } else if !keepingCurrent || previewReserve == nil {
                    preview = .failed
                }
            }
            let isDueAgain = previewRequest == .sentAndDueAgain
            previewRequest = nil
            onChange?()
            if isDueAgain { conversationChanged() }
        }
    }

    /// Waits for the preview being asked, for tests.
    func previewLoaded() async { await previewTask?.value }

    var summarizerProgress: SummarizerProgress? {
        guard showsSummarizer, let latestSummarizer,
              let progress = SummarizerPresentation(value: latestSummarizer).progress(in: .card),
              progress.isActive || latestSummarizer.wrapup != earlierWrapup else { return nil }
        return progress
    }

    /// The wrapup card uses live state for the join notice before Run and progress after Run.
    var summarizerCardNeedsState: Bool {
        guard let picked else { return false }
        return picked.module == MagicContextReads.moduleID && picked.commandID == "wrapup"
    }

    var summarizerJoinNotice: SummarizerProgress? {
        guard phase == .idle, !showsSummarizer, summarizerCardNeedsState,
              let latestSummarizer else { return nil }
        return SummarizerPresentation(value: latestSummarizer).joinNotice
    }

    func updateSummarizer(_ state: SummarizerState?) {
        let before = summarizerProgress
        let previousNotice = summarizerJoinNotice
        latestSummarizer = state
        if summarizerProgress != before || summarizerJoinNotice != previousNotice { onChange?() }
    }

    // MARK: Running

    var runSnapshot: RunSnapshot? {
        guard let subject, let picked, let preview = runnablePreview, let args = previewArgs else { return nil }
        return RunSnapshot(subject: subject, command: picked, preview: preview, args: args, revision: runRevision)
    }

    /// The preview Run would act on, when Run is offered and enabled.
    var runnablePreview: UserCommandPreview? {
        guard let picked, picked.confirmation.offersRun, phase == .idle, !showsSummarizer,
              moduleRefusedKey == nil, previewArgs != nil,
              case .loaded(let preview) = preview, preview.available
        else { return nil }
        return preview
    }

    /// Runs the picked command against the preview on screen. `held` says the
    /// hold was completed; a command that needs it sends nothing
    /// without it. The owner check, where the effects need one, comes after
    /// the hold and before anything is sent.
    func run(held: Bool, snapshot: RunSnapshot) async {
        guard runSnapshot == snapshot else { return }
        let (command, subject, preview) = (snapshot.command, snapshot.subject, snapshot.preview)
        let confirmation = command.confirmation
        guard !confirmation.needsHold || held else { return }
        notice = nil
        if confirmation.needsBiometric {
            guard await confirmOwner(String(localized: .Commands.commandConfirmReason(title: command.title))) else {
                guard runSnapshot == snapshot else { return }
                notice = CommandWording.biometricDeclined
                onChange?()
                return
            }
            guard runSnapshot == snapshot else { return }
        }
        // One id for this press. Every repeat of the press reuses this very
        // request; only a new press makes a new id.
        let params = UserCommandRequests.run(
            command, subject: subject, args: snapshot.args,
            previewVersion: preview.version, requestID: makeRequestID())
        // A retained completion from a previous press isn't this press's outcome.
        earlierWrapup = latestSummarizer?.wrapup
        phase = .running(waitingForApproval: false)
        onChange?()
        let approvalNotice = Task { [weak self] in
            try? await Task.sleep(for: Self.approvalNoticeDelay)
            guard let self, !Task.isCancelled, phase == .running(waitingForApproval: false) else { return }
            phase = .running(waitingForApproval: true)
            onChange?()
        }
        let outcome = await runner.run(params: params)
        approvalNotice.cancel()
        guard picked == command else { return }
        phase = .idle
        switch outcome {
        case .reply(let reply) where ["preview_stale", "not_ready", "stop_all_turn_not_ended"].contains(reply.outcome):
            // Nothing ran, or a stopped reply hasn't ended yet. The fresh
            // preview replaces the old one and the person presses again; no
            // confirmation carries over. A module that wasn't ready yet is
            // tried again the same way.
            notice = CommandWording.outcome(reply.outcome)
            loadPreview()
        case .reply(let reply) where reply.outcome == "scheduled"
            && command.module == MagicContextReads.moduleID && command.commandID == "wrapup":
            showsSummarizer = true
            onSummarizerScheduled?()
            conversationChanged()
        case .reply(let reply):
            finish(Result(
                title: command.title, sentence: CommandWording.outcome(reply.outcome),
                facts: reply.facts.map(CommandFactLine.init), open: reply.open,
                succeeded: CommandWording.succeeded(reply.outcome)))
            return
        case .uncertain:
            finish(Result(title: command.title, sentence: CommandWording.uncertain, facts: [], open: nil,
                          succeeded: false))
            return
        case .unreachable:
            notice = CommandWording.unreachable(module: command.module, computerName: computerName)
        case .notExposed:
            notice = CommandWording.notExposed(computerName: computerName)
        case .refusedArgument(let field) where refusedKey(for: field, in: command) != nil:
            cancelPreview()
            cancelPreviewRefresh()
            moduleRefusedKey = refusedKey(for: field, in: command)
            previewArgs = nil
            self.preview = .waitingForArguments
        case .refused, .refusedArgument:
            notice = CommandWording.refused
        }
        onChange?()
    }

    #if DEBUG
    func run(held: Bool) async {
        guard let snapshot = runSnapshot else { return }
        await run(held: held, snapshot: snapshot)
    }
    #endif

    private func finish(_ result: Result) {
        clearPick()
        self.result = result
        refreshSuggestions()
        onChange?()
    }
}
