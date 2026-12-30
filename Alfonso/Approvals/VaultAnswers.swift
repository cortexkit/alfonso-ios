import Foundation
import SignedKit

/// What the shared rules for signed answers can't do themselves: calls, this phone's registration at a vault, and the clock.
protocol VaultAnswerHands: Sendable {
    func now() -> ApprovalMachine.Now
    func sleep(_ duration: Duration) async throws
    /// Sends one call once and says how it ended. It doesn't leave any more after so many milliseconds.
    func send(_ call: ApprovalMachine.Call, within milliseconds: Int64) async -> SignedAnswers.Outcome
    /// Gives this phone's key to the vault on that computer once more, whatever comes of it.
    func register(on computer: String) async

    /// For the app's own record. Neither holds a word of a request.
    func note(_ failure: ApprovalMachine.Failure)
    func note(_ said: SignedAnswers.Said)
}

/// Brings a signed yes to the vault that gives the permission, and tells the request once the vault has given it. It runs the shared rules for
/// that (the crate `signed-answers` of `alfonso-rules`): the bytes are kept before they leave, go out again unchanged for as long as nobody
/// knows what became of them, and "nothing was allowed" is said only when nothing can have arrived.
///
/// Signed records of lasting permissions go the same way to the computer that prepared them.
///
/// It works for the whole app and not for a page. An answer goes on when its page is closed, and also after the app was ended.
actor VaultAnswers {
    typealias Rules = SignedAnswers

    /// How each answer stands, also one from before the app's start. It has one reader.
    nonisolated let news: AsyncStream<ApprovalMachine.VaultNews>
    private let told: AsyncStream<ApprovalMachine.VaultNews>.Continuation

    /// How far signed records are, also some from before the app's start.
    struct RecordsNews: Equatable, Sendable {
        let computer: String
        /// The text that came with them in `take`.
        let about: String
        let state: Rules.RecordsState
    }

    /// Whoever reads the news of signed records. What comes before there's one waits for it.
    private var recordsReader: AsyncStream<RecordsNews>.Continuation?
    private var unreadRecords: [RecordsNews] = []

    private enum Item: Sendable {
        /// The end of a call belongs to the rules that asked for it: new ones after a fault number their calls from the beginning again.
        case happened(Rules.Event, asker: Int?)
        case yes(Rules.Yes, handed: @Sendable (ApprovalMachine.Handed) -> Void)
        case reader(AsyncStream<RecordsNews>.Continuation)
        case begin
        #if DEBUG
        case barrier(CheckedContinuation<Void, Never>)
        #endif
    }

    private let inbox: AsyncStream<Item>
    private let items: AsyncStream<Item>.Continuation
    private let hands: any VaultAnswerHands
    private let store: VaultAnswerStore
    private let computers: Set<String>

    private var rules: Rules?
    private var starts = 0
    private var hasLoaded = false
    private var handing: [UInt64: @Sendable (ApprovalMachine.Handed) -> Void] = [:]
    private var here = Set<String>()
    private var wakesAt: Int64?
    private var alarm: Task<Void, Never>?

    /// `computers` are the ones that this phone is paired with, by the key that they were paired with.
    init(hands: any VaultAnswerHands, store: VaultAnswerStore, computers: Set<String>) {
        (self.hands, self.store, self.computers) = (hands, store, computers)
        (inbox, items) = AsyncStream.makeStream()
        (news, told) = AsyncStream.makeStream()
        items.yield(.begin)
    }

    /// Takes over a yes that was just signed. `handed` says once whether it's kept here; ``news`` says everything after that.
    nonisolated func take(_ yes: Rules.Yes, handed: @escaping @Sendable (ApprovalMachine.Handed) -> Void) { items.yield(.yes(yes, handed: handed)) }

    /// The news of all signed records from now on, and those that nobody has read yet. The last one who asks gets them.
    nonisolated func recordsNews() -> AsyncStream<RecordsNews> {
        let (news, told) = AsyncStream<RecordsNews>.makeStream()
        items.yield(.reader(told))
        return news
    }

    /// Takes over records that were just signed. ``recordsNews()`` says everything after that.
    nonisolated func take(_ records: Rules.Records) {
        items.yield(.happened(.records(computer: records.computer, ids: records.ids, params: records.params, about: records.about,
                                       until: records.until), asker: nil))
    }

    /// Whether calls to that computer can be answered now.
    nonisolated func tell(_ computer: String, isHere: Bool) {
        items.yield(.happened(isHere ? .sessionUp(computer: computer) : .sessionDown(computer: computer), asker: nil))
    }

    #if DEBUG
    /// Returns after everything that is in the queue already.
    nonisolated func finishForTest() async { await withCheckedContinuation { _ = items.yield(.barrier($0)) } }
    #endif

    /// Works until the calling task ends, which is the app's.
    func run() async {
        for await item in inbox {
            if Task.isCancelled { return }
            switch item {
            case .begin: begin()
            case let .yes(yes, handed): submit(yes, handed)
            case let .reader(reader): read(by: reader)
            case let .happened(event, asker): if asker == nil || asker == starts { note(event); take(event) }
            #if DEBUG
            case let .barrier(done): done.resume()
            #endif
            }
        }
    }

    // MARK: The beginning

    private func begin() {
        if rules == nil {
            // Rules that fail each time would send the same bytes without an end.
            guard starts < 4 else { return }
            do throws(ApprovalMachine.Failure) { rules = try Rules(now: hands.now()) } catch { return hands.note(error) }
            starts += 1
            hasLoaded = false
            for computer in here { take(.sessionUp(computer: computer)) }
        }
        guard !hasLoaded else { return }
        let found: VaultAnswerStore.Found
        do { found = try store.found() } catch {
            // The phone hasn't been unlocked since its start.
            Task { [hands, items] in
                try? await hands.sleep(.seconds(2))
                items.yield(.begin)
            }
            return
        }
        hasLoaded = true
        for line in found.cards where !take(.cardFound(line: line)) {
            // Nobody can read any more what the request was to be told.
            try? store.deleteCardLine(of: line.card)
        }
        take(.yesFound(lines: found.vaults))
        take(.recordsFound(lines: found.records))
        // Without any computer the list of them couldn't be read, and that says nothing about one.
        guard !computers.isEmpty else { return }
        for computer in found.computers.subtracting(computers).sorted() { take(.unpaired(computer: computer)) }
    }

    private func submit(_ yes: Rules.Yes, _ handed: @escaping @Sendable (ApprovalMachine.Handed) -> Void) {
        // The rules tell two presses apart by it, also across the app's starts.
        let key = UInt64.random(in: .min ... .max)
        handing[key] = handed
        if !take(.yes(key: key, mayHaveBegun: false, yes: yes)) { handing.removeValue(forKey: key)?(.notSent) }
    }

    private func read(by reader: AsyncStream<RecordsNews>.Continuation) {
        recordsReader?.finish()
        recordsReader = reader
        for news in unreadRecords { reader.yield(news) }
        unreadRecords = []
    }

    private func tell(_ news: RecordsNews) {
        if let recordsReader, case .enqueued = recordsReader.yield(news) { return }
        unreadRecords.append(news)
    }

    private func note(_ event: Rules.Event) {
        switch event {
        case let .sessionUp(computer): here.insert(computer)
        case let .sessionDown(computer): here.remove(computer)
        default: break
        }
    }

    // MARK: One event

    /// False if the rules didn't take it. Then it has changed nothing.
    @discardableResult
    private func take(_ event: Rules.Event) -> Bool {
        var events = [event], isTaken = true, isFirst = true
        while !events.isEmpty {
            guard let rules else { return false }
            let next = events.removeFirst()
            do throws(ApprovalMachine.Failure) {
                let (actions, wakesAt) = try rules.handle(next, now: hands.now())
                // What the disk says to an action is told after all the actions of this event.
                for action in actions { if let then = perform(action) { events.append(then) } }
                wake(at: wakesAt)
            } catch {
                hands.note(error)
                guard case .badRequest = error else { failed(); return false }
                if isFirst { isTaken = false }
            }
            isFirst = false
        }
        return isTaken
    }

    /// New rules find on the disk what the broken ones had begun, and go on with the same bytes.
    private func failed() {
        rules = nil
        wake(at: nil)
        let waiting = handing.values
        handing = [:]
        for handed in waiting { handed(.notKnown) }
        items.yield(.begin)
    }

    // MARK: What the rules ask for

    private func perform(_ action: Rules.Action) -> Rules.Event? {
        let hands = hands, items = items, asker = starts
        switch action {
        case let .store(key, line):
            do { try store.write(line) } catch {
                guard line.isWaitedFor else { return nil }
                return .notStored(key: key, trouble: (error as? CocoaError)?.code == .fileWriteOutOfSpace ? .full : .other)
            }
            return line.isWaitedFor ? .stored(key: key) : nil
        case let .delete(key):
            switch key {
            case let .vault(card):
                do { try store.deleteVaultLine(of: card) } catch { return .notDeleted(key: key) }
                return .deleted(key: key)
            case let .card(card): try? store.deleteCardLine(of: card)
            case let .records(computer, key): try? store.deleteRecords(on: computer, key)
            case .yes: break
            }
        case let .cardFinished(line, _): try? store.deleteCardLine(of: line.card)
        case let .send(change, call, time):
            Task { items.yield(.happened(.ended(change: change, outcome: await hands.send(call, within: time)), asker: asker)) }
        case let .register(computer):
            Task {
                await hands.register(on: computer)
                items.yield(.happened(.registered(computer: computer), asker: asker))
            }
        case let .receipt(key, receipt): handing.removeValue(forKey: key)?(receipt.handed)
        case let .vault(card, stage, said):
            if let said { hands.note(said) }
            told.yield(.init(computer: card.computer, id: card.id, round: card.round, stage: stage))
        case let .records(computer, _, about, state): tell(.init(computer: computer, about: about, state: state))
        case .cardHeard, .notMine: break
        }
        return nil
    }

    private func wake(at moment: Int64?) {
        guard moment != wakesAt else { return }
        alarm?.cancel()
        wakesAt = moment
        guard let moment else { return alarm = nil }
        let hands = hands, items = items, asker = starts
        alarm = Task {
            while !Task.isCancelled {
                let left = moment - hands.now().steady
                guard left > 0 else { items.yield(.happened(.tick, asker: asker)); return }
                try? await hands.sleep(.milliseconds(left))
            }
        }
    }
}

private extension SignedAnswers.Line {
    /// The rules wait to hear whether such a line is on the disk.
    var isWaitedFor: Bool { if case .card = self { false } else { true } }
}

private extension SignedAnswers.Receipt {
    var handed: ApprovalMachine.Handed {
        switch self {
        case .kept: .kept
        case .notStored, .notSent: .notSent
        case .maybeSent: .notKnown
        }
    }
}
