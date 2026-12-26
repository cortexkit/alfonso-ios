import Foundation

extension AccountLosses {
    /// Reads what the phone would lose now. `roomPosts` are the posts of the
    /// app's one room outbox, which lives with the app's environment.
    ///
    /// Something that may have arrived already stands under what is on its way,
    /// and never under what is lost.
    @MainActor
    static func read(from stores: AppStores, roomPosts: [RoomPostOutbox.Entry]) async -> AccountLosses {
        var reader = AccountLossReader(stores: stores)
        reader.readPosts(roomPosts)
        reader.readMessages()
        reader.readShares()
        await reader.readDrafts()
        reader.readNotes()
        reader.readAnswers()
        reader.readVoiceMessages()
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
    private var posts: [AccountLosses.Lost] = []
    private var messages: [AccountLosses.Lost] = []
    private var drafts: [AccountLosses.Lost] = []
    private var notes: [AccountLosses.Lost] = []
    private var answers: [AccountLosses.Lost] = []
    private var voice: [AccountLosses.Lost] = []
    private var onTheWay: [ThingOnTheWay] = []
    /// Shares that another store holds already.
    private var takenShares: Set<String> = []
    /// Lost replies that a store has counted, by the transport's name for them.
    private var countedEffects: Set<String> = []

    init(stores: AppStores) { self.stores = stores }

    var losses: AccountLosses {
        AccountLosses(lost: posts + messages + drafts + notes + answers + voice, onTheWay: onTheWay)
    }

    private func name(agent: String?, session: String? = nil) -> String? {
        let directory = stores.agentCreatures
        return (directory.entry(agentID: agent) ?? directory.entry(session: session))?.name
    }

    mutating func readPosts(_ entries: [RoomPostOutbox.Entry]) {
        for entry in entries {
            if entry.phase == .sending || entry.mayHaveArrived == true { onTheWay.append(.post) }
            else { posts.append(.post(text: entry.request.text)) }
        }
        for share in stores.unknownRoomShares.all {
            takenShares.insert(share.shareId)
            onTheWay.append(.post)
        }
    }

    mutating func readMessages() {
        for message in stores.messageOutbox.unsent {
            takenShares.insert(message.recordID)
            let name = name(agent: message.agentID, session: message.session)
            if message.mayHaveArrived { onTheWay.append(.message(to: name)) }
            else { messages.append(.message(to: name, text: message.text, files: message.files)) }
        }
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
        case let .agent(agentID, session, _, _):
            let name = name(agent: agentID, session: session)
            if mayHaveArrived { onTheWay.append(.message(to: name)) }
            else { messages.append(.message(to: name, text: item.text, files: item.attachmentCount)) }
        case .room:
            if mayHaveArrived { onTheWay.append(.post) } else { posts.append(.post(text: item.text)) }
        }
    }

    mutating func readDrafts() async {
        for draft in await stores.unsentDrafts.all() {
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
        for entry in stores.secretApprovals.entries() where entry.granted == nil {
            cards.insert([entry.cardComputer, entry.cardID])
            countedEffects.insert(entry.effect)
        }
        for entry in stores.manifestBindings.entries() {
            cards.insert([entry.cardComputerKey, entry.cardID])
            countedEffects.formUnion([entry.effect, entry.answerEffect].compactMap(\.self))
        }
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
        onTheWay += stores.callsUnderWay.all.filter { call in
            call.effect.map { !countedEffects.contains($0) } ?? true
        }.compactMap { ThingOnTheWay($0.operation) }
    }
}

private extension RoomLifecycleActions.Action {
    var thing: ThingOnTheWay {
        switch kind {
        case .create: .creatingRoom
        case .invite: .invitingToRoom
        case .leave: .leavingRoom
        case .adjourn: .endingRoom
        }
    }
}
