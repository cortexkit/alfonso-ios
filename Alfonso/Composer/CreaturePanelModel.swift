import Foundation
import SignedKit
import UIKit

/// The creature panel's live data for one chat: the head's model and any
/// change waiting to apply (prefrontal's `agent.details`), what fills the context
/// (Magic Context's token breakdown, the read Details makes), the models
/// the head may switch to (routing's `route.head_choices`) and their display
/// names (Occipital's `display.model_names`), and the person's model picks
/// (`runner_head.set_model`).
///
/// A pick is a tracked mutation. Its success is never shown as the phone's
/// own guess: the panel shows the model `agent.details` reports once the
/// change is recorded. A reply lost on the way back is settled by reading
/// the outcome the transport recorded, never by sending the change again.
@MainActor
final class CreaturePanelModel {
    /// Where a model pick stands.
    enum PickStatus: Equatable {
        case idle
        /// Sent; the reply hasn't come back.
        case saving
        /// The reply was lost; the recorded outcome is being looked up.
        case checking
        /// The pick didn't go through, or it isn't known yet whether it
        /// did, in a plain sentence.
        case failed(String)
    }

    /// Where the picker's list stands.
    enum ChoicesStatus: Equatable { case notRead, reading, read, failed }

    let agentID: String
    private let client: any ManagementClient
    private let harness: String
    private let session: String
    private let computer: String?
    /// Magic Context's name for the runner the chat runs on, once the chat
    /// has confirmed it; nil until then, which leaves the context unread.
    private let runner: @MainActor () -> String?
    private let modelNames: ModelNamesStore?
    private let choicesStore: HeadModelChoicesStore
    /// The name the home screen shows for an agent id.
    private let fonsoName: @MainActor (String) -> String?

    private var head: HeadModelChoicesStore.Head? {
        details.map(HeadModelChoicesStore.Head.init) ?? choicesStore.head(for: agentID)
    }

    private(set) var details: RunnerHeadDetails?
    var nextSendModel: SessionNextSendModel? {
        didSet {
            if nextSendModel != oldValue { changed() }
        }
    }
    /// The turn that a change of the model would meet, as the chat knows it.
    var turn = ModelChoosing.Facts.Turn.none {
        didSet { if turn != oldValue { change.factsMayHaveChanged(facts) } }
    }
    /// A change that doesn't count yet, or that didn't happen, as the chat says it.
    var waitingChange: WaitingModelChange? {
        didSet { if waitingChange != oldValue { changed() } }
    }
    /// What another model costs, and from when it counts.
    private(set) lazy var change = ModelChange(
        readCosts: { [weak self] in await self?.costs(of: $0) ?? .lost },
        send: { [weak self] change in Task { await self?.pick(change) } })
    /// The model the chat last ran, from the same usage history Chat
    /// details reads its model from: the read-only line for a head that
    /// can't switch.
    private(set) var lastRun: HeadModelPick?
    private(set) var context: SessionContextReads.Breakdown = .loading
    /// The last list routing gave, shared across chats and launches, so the
    /// picker opens on it while a fresh one is read.
    private(set) var choices: [HeadModelChoice] = []
    private(set) var choicesStatus = ChoicesStatus.notRead
    /// Why the last read was refused, while there is no list to show.
    private var refusedModels: RefusedModelList?
    private(set) var status = PickStatus.idle
    /// Called on the main actor whenever anything the panel shows changes.
    var onChange: (() -> Void)?

    /// The newest pick made while another was being sent: sent next, so the
    /// last tap wins and no two changes race.
    private var queued: ModelChange.Sent?
    private var sending = false

    init(
        client: any ManagementClient, agentID: String, harness: String, session: String,
        runner: @escaping @MainActor () -> String?, modelNames: ModelNamesStore?,
        choicesStore: HeadModelChoicesStore? = nil, computerName: String? = nil,
        fonsoName: @escaping @MainActor (String) -> String? = { AgentCreatureDirectory.shared.entry(agentID: $0)?.name }
    ) {
        self.fonsoName = fonsoName
        self.client = client
        self.agentID = agentID
        self.harness = harness
        self.session = session
        computer = computerName
        self.runner = runner
        self.modelNames = modelNames
        self.choicesStore = choicesStore ?? HeadModelChoicesStore(client: client)
        adoptCachedChoices()
    }

    /// What the chat says about its model and its turn.
    func take(_ state: ChatListState) {
        turn = state.turnToChange
        waitingChange = state.modelChange
        nextSendModel = state.nextSendModel
    }

    // MARK: - What the panel shows

    /// Which tiles the panel offers, given what the chat accepts and whether
    /// this phone has a camera.
    var tiles: [CreaturePanelTile] = CreaturePanelTile.allCases

    var content: CreaturePanelContent {
        let remembered = head.flatMap { $0.canSwitchModel ? $0.model : nil }.map(HeadModelPick.init)
        let topRow = details.map { HeadModelPresentation.topRow($0, fallback: lastRun) }
            ?? remembered.map { .switchable($0) } ?? .readOnly(lastRun)
        return CreaturePanelContent(
            topRow: topRow,
            pendingChange: pendingModelChange,
            waiting: waitingRow,
            context: context,
            names: names,
            note: note,
            tiles: tiles,
            modelCaption: modelCaption(topRow),
            defaultVariant: displayedDefaultVariant,
            refusedModels: choicesStatus == .failed ? refusedModels : nil)
    }

    /// The page can name the vendor's default, but the panel's head details
    /// still decide which model and explicit effort are current.
    private var displayedDefaultVariant: String? {
        guard !pendingModelChange, status != .saving, status != .checking,
              let model = details?.runnerHeadModel, model.variant == nil,
              let nextSendModel, nextSendModel.model == model.model, nextSendModel.variant == nil else { return nil }
        return nextSendModel.defaultVariant
    }

    /// The caption under the model line, by the picker rows' rule. Its room
    /// is kept until routing's list has answered once, so the line never
    /// appears late under a model already drawn; a list that failed to
    /// arrive leaves no caption.
    private func modelCaption(_ topRow: HeadModelPresentation.TopRow) -> HeadModelPresentation.TopCaption {
        // The head isn't known yet: whether it needs a caption can't be told.
        if details == nil, head == nil, !detailsAnswered { return .pending }
        guard case let .switchable(pick) = topRow else { return .none }
        switch choicesStatus {
        case .notRead, .reading where choices.isEmpty: return .pending
        case .failed where choices.isEmpty: return .none
        default: return HeadModelPresentation.topCaption(for: pick, choices: choices, answers: names)
        }
    }

    /// Whether a different model waits for the next message, as prefrontal
    /// reports it (`RunnerHeadDetails.modelChangeWaits`), whichever device
    /// picked it.
    var pendingModelChange: Bool { details?.modelChangeWaits ?? false }

    /// The quiet line under the model: a pick on its way, a lost reply being
    /// checked, or why a pick didn't go through.
    var note: String? {
        switch status {
        case .idle: nil
        case .saving: String(localized: .Composer.panelChanging)
        case .checking: HeadModelFailure.checking
        case let .failed(sentence): sentence
        }
    }

    /// The catalog's names for the models on screen, by model id.
    var names: [String: ModelNameAnswer] {
        guard let modelNames else { return [:] }
        var names: [String: ModelNameAnswer] = [:]
        for id in shownModelIDs {
            if let answer = modelNames.answer(for: id) { names[id] = answer }
        }
        return names
    }

    private var shownModelIDs: [String] {
        var ids = choices.map(\.modelID)
        if let model = details?.runnerHeadModel { ids.append(HeadModelPick(model).modelID) }
        if let lastRun, !lastRun.provider.isEmpty { ids.append(lastRun.modelID) }
        return ids
    }

    private func changed() {
        change.factsMayHaveChanged(facts)
        onChange?()
    }

    /// Takes the breakdown the chat read when it opened, while this panel
    /// has none of its own, so the first opening lays the card out at the
    /// height its context section gives it and the creature flies straight
    /// to its final place. The panel still reads the context afresh when it
    /// opens; a breakdown it read itself is never replaced.
    func seedContext(_ breakdown: SessionContextReads.Breakdown) {
        guard context == .loading, breakdown != .loading else { return }
        context = breakdown
        changed()
    }

    // MARK: - Reads

    /// The panel opened: reads the head's model and the context, and for a
    /// head that can't switch, the model the chat last ran.
    ///
    /// Routing's list is read in the same opening, for a head that can
    /// switch, so a model billed by the token is labelled straight away; the
    /// picker reuses that answer. With the head's runner known from an
    /// earlier chat or launch, the list is read alongside the head; only a
    /// never-seen agent needs to wait for its head's runner.
    func panelOpened() async {
        choicesReadThisOpening = false
        adoptCachedChoices()
        changed()
        let known = head
        async let cachedNames: Void = readNames()
        async let detailsRead: Void = readDetails()
        async let contextRead: Void = readContext()
        async let choicesRead: Void = readChoices(for: known)
        _ = await (detailsRead, contextRead, choicesRead)
        if head?.key != known?.key { await readChoices(for: head) }
        if details?.runnerHeadModel == nil { await readLastRun() }
        _ = await cachedNames
        await readNames()
    }

    private func adoptCachedChoices() {
        guard let key = head?.key, let cached = choicesStore.choices(for: key) else { return }
        choices = cached
        choicesStatus = .read
    }

    /// Whether `agent.details` has answered, or failed to, at least once.
    private var detailsAnswered = false

    /// Whether the picker already reads the list again until the head's program has started.
    private var awaitsStart = false

    /// Why there are no models, if the computer says so.
    var emptyChoicesSentence: String? { head?.key.flatMap { choicesStore.emptySentence(for: $0, computer: computer) } }

    /// Whether this opening has read routing's list already.
    private var choicesReadThisOpening = false

    /// The picker opened: reads routing's list for the head's runner and
    /// harness, keeping the last list on screen while it does.
    /// While the head's program is still starting, the list is read again as long as the picker is open.
    func pickerOpened(isOpen: @escaping @MainActor () -> Bool = { false }) async {
        await readListForPicker()
        guard let key = head?.key, !awaitsStart else { return }
        awaitsStart = true
        defer { awaitsStart = false }
        while await choicesStore.waitsForStart(key, while: isOpen) {
            await readChoices(for: head)
            await readNames()
        }
    }

    private func readListForPicker() async {
        // The presenter already holds the list. Opening it never waits for a refresh or names.
        if choicesStatus == .read { return }
        guard !choicesReadThisOpening else {
            changed()
            return
        }
        guard head?.key != nil else {
            if choices.isEmpty { (choicesStatus, refusedModels) = (.failed, nil) }
            changed()
            return
        }
        await readChoices(for: head)
        await readNames()
    }

    /// Reads routing's list for the remembered or freshly reported head, if it can
    /// switch, keeping the last list when a read fails.
    private func readChoices(for head: HeadModelChoicesStore.Head?) async {
        guard let key = head?.key else { return }
        choicesReadThisOpening = true
        if choices.isEmpty, choicesStatus != .read { choicesStatus = .reading }
        changed()
        do {
            let fresh = try await choicesStore.refresh(key)
            guard self.head?.key == key else { return }
            choices = fresh
            choicesStatus = .read
        } catch {
            if !error.isCancellation, choices.isEmpty {
                choicesStatus = .failed
                refusedModels = RefusedModelList(error, computer: computer)
            }
        }
        changed()
    }

    func readDetails() async {
        do {
            let data = try await ModelPickerTiming.call(client,
                method: FedOperation.agentDetails.rawValue, params: HeadModelWire.detailsParams(agentID: agentID))
            let start = ModelPickerTiming.begin("details.decode")
            defer { ModelPickerTiming.end("details.decode", since: start) }
            details = try RunnerHeadDetails.decode(data)
            if let details { choicesStore.remember(details, agent: agentID) }
            detailsAnswered = true
        } catch {
            detailsAnswered = true
            // The panel keeps what it showed; a later opening reads again.
        }
        changed()
    }

    private func readContext() async {
        guard let runner = runner() else {
            context = .unavailable(code: nil)
            changed()
            return
        }
        do {
            let reply = try await client.magicContextTokenBreakdown(runner: runner, harness: harness, session: session)
            if let row = reply.row { context = row.isManaged ? .managed(row) : .unmanaged }
        } catch {
            if error.isCancellation { return }
            if case .managed = context {
                // A breakdown already shown stays, whatever the failure. With
                // nothing shown yet, `SessionContextReads.isLasting` sorts it:
                // a permanent refusal, or a code in `lastingRefusals` such as
                // `session_not_found`, marks the context unavailable; any other
                // failure, such as a dropped connection or a code outside that
                // list, is passing and shows as failed until the next opening.
            } else {
                context = SessionContextReads.isLasting(error) ? .unavailable(code: error.managementCode) : .failed
            }
        }
        changed()
    }

    private func readLastRun() async {
        guard let reply = try? await client.usageCacheSteps(.newest(harness, session, limit: 1)),
              let newest = SessionDiagnosticsPresentation.newest(reply.steps),
              let model = newest.model else { return }
        lastRun = HeadModelPick(provider: newest.provider ?? "", model: model)
        changed()
    }

    private func readNames() async {
        guard let modelNames else { return }
        let start = ModelPickerTiming.begin("names.load")
        defer { ModelPickerTiming.end("names.load", since: start) }
        await modelNames.load(shownModelIDs)
        changed()
    }

    // MARK: - Picking

    /// The person picked a model. In the middle of a turn the shared rules may ask from when it counts. A computer that can't say what
    /// that costs takes the change as before.
    func choose(_ pick: HeadModelPick) async {
        guard head?.canSwitchModel == true else { return }
        guard await client.listsOperation(FedOperation.runnerHeadModelChangeCosts.rawValue) == true else {
            return await self.pick(.init(pick: pick))
        }
        change.pick(pick, facts: facts)
    }

    /// The person tapped the row of a change that waits, or that didn't happen.
    func openWaitingChange() {
        guard let waitingChange, let picked = head?.model else { return }
        change.open(waitingChange, pick: HeadModelPick(picked), facts: facts)
    }

    /// Puts the change back that waits, without asking: the running model stays.
    func keepRunningModel() async {
        guard let waitingChange else { return }
        await pick(.init(pick: waitingChange.running, from: "next_run"))
    }

    private var waitingRow: CreaturePanelContent.Waiting? {
        guard let waitingChange, let picked = head?.model,
              let row = ModelChoosing.row(change: waitingChange.raw, facts: facts(HeadModelPick(picked))) else { return nil }
        return .init(running: waitingChange.running, row: row)
    }

    private func facts(_ pick: HeadModelPick) -> ModelChange.Facts {
        func model(_ pick: HeadModelPick) -> ModelChange.Facts.Model {
            let answer = names[pick.modelID]
            return .init(selection: pick.selection, name: HeadModelPresentation.modelName(provider: pick.provider, model: pick.model, answer: answer),
                         full: HeadModelPresentation.modelLine(pick, answer: answer))
        }
        let running = waitingChange?.running ?? (details?.runnerHeadModel).map(HeadModelPick.init) ?? pick
        let billing = choices.first { pick.isModel(of: $0) }?.billing
        let fonso = fonsoName(agentID)
        return .init(fonso: fonso, picked: model(pick), current: model(running),
                     pays: billing == "subscription" ? .plan(name: nil) : billing == "per_token" ? .byUse(price: nil) : .unknown, turn: turn,
                     computer: computer, names: .init(fonsos: fonso.map { [agentID: $0] } ?? [:]))
    }

    private func costs(of pick: HeadModelPick) async -> ModelChoosing.CostsAnswer {
        do {
            return .answer(body: try await client.call(
                method: FedOperation.runnerHeadModelChangeCosts.rawValue, params: HeadModelWire.costsParams(agentID: agentID, pick: pick)))
        } catch {
            return .lost
        }
    }

    /// Asks prefrontal to run a model. While a change is on its way, a newer one waits
    /// and is sent after it, so only the last tap's choice is left standing.
    func pick(_ change: ModelChange.Sent) async {
        guard head?.canSwitchModel == true else { return }
        queued = change
        guard !sending else { return }
        sending = true
        defer { sending = false }
        while let next = queued {
            queued = nil
            await send(next)
        }
    }

    private func send(_ change: ModelChange.Sent) async {
        let method = FedOperation.runnerHeadSetModel.rawValue, pick = change.pick
        status = .saving
        changed()
        do {
            let reply = try await client.callTracked(
                method: method, params: HeadModelWire.setModelParams(agentID: agentID, change: change))
            await recorded(reply.body)
        } catch let tracked as ManagementTrackedCallError {
            if let effect = tracked.lostReplyEffect {
                await settle(effect: effect, method: method, pick: pick)
            } else {
                await failed(tracked.underlying, pick: pick)
            }
        } catch {
            await failed(error, pick: pick)
        }
        changed()
    }

    /// Prefrontal answered. A change is shown by reading the head back; an answer
    /// that nothing changed needs nothing.
    private func recorded(_ body: Data) async {
        status = .idle
        if let reply = try? HeadModelWire.setModelReply(body), !reply.changed { return }
        await readDetails()
    }

    /// The reply was lost: the outcome the transport recorded for the
    /// change's effect id decides, and the change is never sent again.
    private func settle(effect: String, method: String, pick: HeadModelPick) async {
        status = .checking
        changed()
        switch await client.settledMutation(effect: effect, method: method) {
        case let .reply(body):
            await recorded(body)
        case let .refused(error):
            status = .failed(refusalSentence(error))
        case .notSent:
            status = .failed(HeadModelFailure.notSent)
        case .indeterminate:
            // Nothing is in flight any more: prefrontal's record says whether it landed.
            await readDetails()
            status = landed(pick) ? .idle : .failed(HeadModelFailure.notChanged)
        case .unknown:
            await readDetails()
            status = landed(pick) ? .idle : .failed(HeadModelFailure.notKnownYet)
        }
    }

    private func failed(_ error: any Error, pick: HeadModelPick) async {
        if error.isCancellation {
            status = .idle
            return
        }
        if error.managementCode != nil || error.provedNotSent {
            status = .failed(refusalSentence(error))
            return
        }
        // Lost with no effect id to look up: read the head back instead.
        await readDetails()
        status = landed(pick) ? .idle : .failed(HeadModelFailure.notKnownYet)
    }

    private func refusalSentence(_ error: any Error) -> String {
        switch error.managementCode {
        case "agent_move_frozen": FonsoMoveWords.moving(fonsoName(agentID))
        case "agent_move_released": FonsoMoveWords.moved(fonsoName(agentID))
        default: HeadModelFailure.sentence(for: error, computer: computer)
        }
    }

    /// Whether the head now runs `pick`, as prefrontal reports it.
    private func landed(_ pick: HeadModelPick) -> Bool {
        guard let model = details?.runnerHeadModel else { return false }
        return HeadModelPick(model) == pick
    }
}
