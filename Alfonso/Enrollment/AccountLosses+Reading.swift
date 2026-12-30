import Foundation
import SignedKit

extension AccountLosses {
    /// Reads what the phone would lose now.
    ///
    /// Something that may have arrived already stands under what is on its way,
    /// and never under what is lost.
    @MainActor
    static func read(from stores: AppStores, computer: String? = nil) async -> AccountLosses {
        var reader = AccountLossReader(stores: stores, computer: computer)
        reader.readOutbox()
        reader.readShares()
        await reader.readDrafts()
        reader.readNotes()
        reader.readAnswers()
        if computer == nil { reader.readVoiceMessages() }
        reader.readApprovals()
        reader.readRoomActionsMovesAndResets()
        reader.readCallsUnderWay()
        return reader.losses
    }
}

/// Collects from one store after the other. Each kind has a list of its own,
/// because the page shows them in a fixed order.
@MainActor
private struct AccountLossReader {
    let stores: AppStores
    let computer: String?
    private var posts: [AccountLosses.Lost] = []
    private var messages: [AccountLosses.Lost] = []
    private var drafts: [AccountLosses.Lost] = []
    private var notes: [AccountLosses.Lost] = []
    private var answers: [AccountLosses.Lost] = []
    private var voice: [AccountLosses.Lost] = []
    private var onTheWay: [ThingOnTheWay] = []
    /// Shares that another store holds already.
    private var takenShares: Set<String> = []

    init(stores: AppStores, computer: String?) { (self.stores, self.computer) = (stores, computer) }

    var losses: AccountLosses {
        AccountLosses(lost: posts + messages + drafts + notes + answers + voice, onTheWay: onTheWay)
    }

    private func name(agent: String?, session: String? = nil) -> String? {
        let directory = stores.agentCreatures
        return (directory.entry(agentID: agent) ?? directory.entry(session: session))?.name
    }

    mutating func readOutbox() {
        for message in stores.outbox.messages() {
            takenShares.formUnion([message.id, message.firstID])
            if let computer, stores.outbox.draft(of: message.to)?.computer != computer { continue }
            // A computer has it.
            if case .taken = message.state { continue }
            switch message.to {
            case .room:
                if message.hasLeftUnanswered { onTheWay.append(.post) } else { posts.append(.post(text: message.text)) }
            case let .fonso(fonso, _): readMessage(message, to: name(agent: fonso))
            case let .chat(chat, _): readMessage(message, to: name(agent: nil, session: chat.session))
            case .other: break
            }
        }
    }

    private mutating func readMessage(_ message: SendingRules.Message, to name: String?) {
        if message.hasLeftUnanswered { onTheWay.append(.message(to: name)) }
        else { messages.append(.message(to: name, text: message.text, files: message.files.count)) }
    }

    /// What the share sheet left for the app and the app hasn't taken yet.
    mutating func readShares() {
        guard let root = ShareFolder.folder(in: stores.groupFolder) else { return }
        for item in ShareInboxItem.loadAll(from: root) { take(item, mayHaveArrived: item.state == .uncertain) }
        for pending in SharePending.loadAll(from: root) { take(pending.item, mayHaveArrived: pending.state != .refused) }
    }

    private mutating func take(_ item: ShareInboxItem, mayHaveArrived: Bool) {
        guard takenShares.insert(item.id).inserted else { return }
        switch item.target {
        case let .agent(agentID, session, _, target):
            if let computer, target != computer { return }
            let name = name(agent: agentID, session: session)
            if mayHaveArrived { onTheWay.append(.message(to: name)) }
            else { messages.append(.message(to: name, text: item.text, files: item.attachmentCount)) }
        case let .room(_, target):
            if let computer, target != computer { return }
            if mayHaveArrived { onTheWay.append(.post) } else { posts.append(.post(text: item.text)) }
        }
    }

    mutating func readDrafts() async {
        for draft in await stores.unsentDrafts.all() {
            if let computer, draft.key.computer != computer { continue }
            switch draft.key.place {
            case .room: drafts.append(.roomDraft(text: draft.text, files: draft.files))
            case .chat:
                drafts.append(.draft(to: name(agent: draft.agent, session: draft.key.id), text: draft.text, files: draft.files))
            }
        }
    }

    mutating func readNotes() {
        guard let store = stores.reviews.drafts else { return }
        for entry in store.all {
            if let computer, entry.key.computer != computer { continue }
            guard let unsent = ReviewUnsentNotes(entry), unsent.count > 0 else { continue }
            let agent: String? = switch (entry.pending?.target, entry.key.subject) {
            case (.create(let agent, _)?, _): agent
            case (_, .review(let review)):
                store.agent(ofReview: review, on: entry.key.computer)
                    ?? stores.reviews.reads?.agent(ofReview: review, on: entry.key.computer)
            default: nil
            }
            let name = name(agent: agent)
            if entry.pending != nil, entry.disposition == .uncertain { onTheWay.append(.notes(to: name, count: unsent.count)) }
            else { notes.append(.notes(to: name, count: unsent.count)) }
        }
    }

    /// The words of an answer are kept until the computer confirms it. While its
    /// reply is missing they may have arrived, and count only as on their way.
    mutating func readAnswers() {
        let answered = Set(stores.callsUnderWay.all.filter { $0.operation == .askPersistAnswer }.compactMap(\.ask))
        for (key, draft) in stores.askDrafts.all {
            if let computer, key.computerID != computer { continue }
            let questionLeft = draft.clarification != nil && draft.clarificationSentAtMs != nil
            if questionLeft, !isUnderWay(.askRequestClarification, ask: key.requestID) { onTheWay.append(.question) }
            let keepsAnswer = draft.answer != nil && !answered.contains(key.requestID)
            let keepsQuestion = draft.clarification != nil && !questionLeft
            if keepsAnswer || keepsQuestion { answers.append(.answer) }
        }
    }

    private func isUnderWay(_ operation: FedOperation, ask: String) -> Bool {
        stores.callsUnderWay.all.contains { $0.operation == operation && $0.ask == ask }
    }

    mutating func readVoiceMessages() {
        let count = stores.voiceRecordings.countWithoutText
        if count > 0 { voice.append(.voiceMessages(count)) }
    }

    mutating func readApprovals() {
        var cards: Set<[String]> = []
        // One that the vault has allowed counts already, whether or not its request has heard of it.
        for line in (try? stores.vaultAnswers.found())?.vaults ?? [] { cards.insert([line.card.computer, line.card.id]) }
        onTheWay += cards.map { _ in .approval }
    }

    mutating func readRoomActionsMovesAndResets() {
        let open = stores.storesElsewhere.allObjects.compactMap { $0 as? RoomLifecycleActions }
        // Before the rooms page was opened nobody has read them from the disk.
        for actions in open.isEmpty ? [RoomLifecycleActions(storageURL: stores.places.roomActions)] : open {
            onTheWay += actions.unanswered.map(\.thing)
        }
        onTheWay += ComputerMoveStarts(defaults: stores.settings).unanswered.map { _ in .somethingElse }
        onTheWay += SavedResetRequests(defaults: stores.settings).openAccounts.map { _ in .savedReset }
    }

    mutating func readCallsUnderWay() {
        onTheWay += stores.callsUnderWay.all.compactMap { ThingOnTheWay($0.operation) }
    }
}

private extension RoomLifecycleActions.Action {
    var thing: ThingOnTheWay {
        switch kind {
        case .create: .creatingRoom
        case .invite: .invitingToRoom
        case .leave: .leavingRoom
        case .adjourn: .endingRoom
        case .remove: .removingFromRoom
        }
    }
}
