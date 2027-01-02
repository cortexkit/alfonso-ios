import Foundation
import Observation
import SignedKit

@MainActor @Observable
final class BotLinksTurn {
    var owner: UUID?
}

@MainActor @Observable
final class BotLinksDriver: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    struct Origin: Equatable, Sendable {
        let visit: UUID
        let drawing: BotLinks.Drawing
        let number: UInt64
    }

    enum RouteAction {
        case ask(BotLinks.Question), setup(BotLinks.Service), card(String)
    }

    struct Feedback: Equatable {
        var sentences: [SharedSentence] = []
        var beside: UInt64?
        var again: BotLinks.Button?
        var code: BotLinks.Code?
        var tokenProblem: BotTokenDeposit?
        var invalidFieldIndex: Int?
    }

    let fonso: BotLinks.Fonso
    let client: any BotLinksConnection
    let turn: BotLinksTurn
    private(set) var progress: Origin?
    private(set) var revision: UInt64 = 0
    private(set) var fieldsCleared: UInt64 = 0
    private(set) var available = false
    private(set) var feedback: [UUID: Feedback] = [:]
    private(set) var tokenLeft: SharedSentence?
    var isBusy: Bool { turn.owner != nil }
    var isWorking: Bool { progress != nil }
    nonisolated var description: String { String(describing: Self.self) }
    nonisolated var debugDescription: String { description }
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }
    @ObservationIgnored var onIdle: () -> Void = {}

    private let rules: BotLinks
    private let hands: any BotLinksHands
    private let clock: SendingClock
    private let languages: [String]
    private let mayUsePairing: @Sendable () -> Bool
    private let lifetime = RevocableLease()
    private let owner = UUID()
    private var stopped = false
    private var active = true
    private var wentToBack: Int64?
    private var moved = false
    private var visits: Set<UUID> = []
    private var visible: Set<UUID> = []
    private var offered: BotLinksOffers?
    private var lastKnown: BotLinksOffers?
    private var github = BotLinks.Heard.reading
    private var chats = BotLinks.Heard.reading
    private var readSerial: UInt64 = 0
    private var knownReads: [FedOperation: UInt64] = [:]
    private var readTasks: [UUID: Task<Void, Never>] = [:]
    private var connection: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    private var watchGeneration = UUID()
    private var watchIsOpen = false
    private var poll: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var delayedRead: Task<Void, Never>?
    private var readNow: CheckedContinuation<Void, Never>?
    private var expiry: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pasted: [String]?
    private var connectPermission: RevocableLease?
    private struct HeldToken {
        let origin: Origin
        let number: UInt64
        let until: Int64
    }
    private var savedTokens: [UUID: HeldToken] = [:]

    init(fonso: BotLinks.Fonso, client: any BotLinksConnection, hands: any BotLinksHands, turn: BotLinksTurn,
         languages: [String], clock: SendingClock, mayUsePairing: @escaping @Sendable () -> Bool) throws {
        self.fonso = fonso
        self.client = client
        self.hands = hands
        self.turn = turn
        self.languages = languages
        self.clock = clock
        self.mayUsePairing = mayUsePairing
        rules = try BotLinks(fonso, languages: languages)
    }

    func visit(_ id: UUID) {
        guard !stopped, !moved else { return }
        visits.insert(id)
        guard connection == nil else { return }
        connection = Task { [weak self, client] in
            await self?.readOffers()
            for await _ in await client.botLinksConnectionChanges() {
                guard !Task.isCancelled else { return }
                await self?.readOffers()
            }
        }
    }

    func show(_ id: UUID, _ shows: Bool) {
        guard visits.contains(id) else { return }
        if shows { visible.insert(id) } else { visible.remove(id) }
        updatePoll()
    }

    func leave(_ id: UUID) {
        guard visits.remove(id) != nil else { return }
        visible.remove(id)
        forget(id)
        if progress?.visit == id { clearFields() }
        updatePoll()
        wakeRead()
        if !isWorking, !startLeftovers() { onIdle() }
    }

    func retireForMove() {
        moved = true
        visits.removeAll()
        visible.removeAll()
        for id in Array(feedback.keys) { forget(id) }
        clearFields()
        updatePoll()
        wakeRead()
        if !isWorking, !startLeftovers() { onIdle() }
    }

    func wentAway() {
        active = false
        wentToBack = clock.steady()
        updatePoll()
    }

    func becameActive() {
        guard !stopped else { return }
        if let wentToBack, clock.steady() - wentToBack > 600_000 {
            pasted = nil
            fieldsCleared &+= 1
        }
        wentToBack = nil
        active = true
        updatePoll()
        wakeRead()
        queueRead([.githubBot, .chatBotsList])
    }

    func returnedFromCard() { queueRead([.githubBot, .chatBotsList]) }

    func stop() {
        guard !stopped else { return }
        stopped = true
        lifetime.revoke()
        connection?.cancel()
        watching?.cancel()
        poll?.cancel()
        work?.cancel()
        wakeRead()
        for task in readTasks.values { task.cancel() }
        for id in Array(feedback.keys) { forget(id) }
        visits.removeAll()
        visible.removeAll()
        savedTokens.removeAll()
        clearFields()
        available = false
        if turn.owner == owner { turn.owner = nil }
        progress = nil
    }

    func draw(_ what: BotLinks.Drawing) -> BotLinks.Drawn? {
        _ = revision
        guard available, !moved, !stopped else { return nil }
        return (try? rules.draw(what, now: clock.real())) ?? nil
    }

    func shownCode(for id: UUID, in drawing: BotLinks.Drawn) -> BotLinks.Code? {
        guard let code = feedback[id]?.code, clock.steady() < code.until else { return nil }
        switch drawing {
        case .chat(let chat) where chat.thisIsMe == nil: return nil
        case .setup(let setup) where setup.isDone: return nil
        default: return code
        }
    }

    private func clearFields() {
        pasted = nil
        fieldsCleared &+= 1
        connectPermission?.revoke()
        connectPermission = nil
    }

    private func forget(_ id: UUID) {
        expiry.removeValue(forKey: id)?.cancel()
        feedback[id] = nil
    }
}

extension BotLinksDriver {
    /// Browsing remains possible during a send. Callers mark only the offers and
    /// GitHub controls that can't produce a change as browsing controls.
    func press(_ origin: Origin, browsing: Bool = false) -> RouteAction? {
        guard canPress(origin), !isBusy || browsing else { return nil }
        forget(origin.visit)
        tokenLeft = nil
        guard let press = try? rules.press(origin.number) else { return nil }
        switch press {
        case .ask(let question) where !isBusy: return .ask(question)
        case .setup(let place): return Self.service(place).map(RouteAction.setup)
        case .card(let id): return .card(id)
        case .open(let address):
            Task { [weak self, hands] in if self?.isLive == true { _ = await hands.open(address) } }
        case .send(let send) where !isBusy:
            let session = offered?.session
            begin(origin) { driver in await driver.execute(send, from: origin, session: session) }
        case .save(let save):
            // A save without the form's input cannot leave a pending save in the rules.
            _ = try? rules.saved(save.number, entry: nil)
        default: break
        }
        return nil
    }

    func pressToken(_ origin: Origin, service: BotLinks.Service, values: [String]) {
        guard canPress(origin), !isBusy, active, origin.drawing == .setup(service: service) else { return }
        let provider = "\(service.rawValue)-bot"
        let trimmed = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let names = SealedKey.botFieldNames(provider), trimmed.count == names.count,
              trimmed.allSatisfy({ !$0.isEmpty }) else { return }
        forget(origin.visit)
        tokenLeft = nil
        pasted = trimmed
        connectPermission = RevocableLease()
        begin(origin) { driver in await driver.deposit(origin, provider: provider) }
    }

    func clearTokenWarning() { tokenLeft = nil }

    private func canPress(_ origin: Origin) -> Bool {
        isLive && !moved && visits.contains(origin.visit)
    }

    private func begin(_ origin: Origin, run: @escaping @MainActor (BotLinksDriver) async -> Void) {
        turn.owner = owner
        progress = origin
        work = Task { [weak self] in
            guard let self else { return }
            await run(self)
            await cleanLeftovers()
            pasted = nil
            connectPermission?.revoke()
            connectPermission = nil
            work = nil
            if turn.owner == owner { turn.owner = nil }
            progress = nil
            revision &+= 1
            onIdle()
        }
    }

    private static func service(_ place: BotLinks.Place) -> BotLinks.Service? {
        switch place {
        case .telegram: .telegram
        case .discord: .discord
        case .slack: .slack
        default: nil
        }
    }

    private var mayLeave: @Sendable () -> Bool {
        { [lifetime, mayUsePairing] in lifetime.isLive && mayUsePairing() }
    }

    private func deposit(_ origin: Origin, provider: String) async {
        guard let permission = connectPermission else { return }
        guard var labels = await hands.keyLabels(provider, on: client) else { problem(.notSent, at: origin); return }
        var number = origin.number
        for attempt in 0..<5 {
            guard canPress(origin), pasted != nil, let press = try? rules.press(number, labels: labels),
                  case .save(let save) = press else { return }
            guard save.provider == provider, Set(save.fields) == SealedKey.botFieldNames(provider) else {
                _ = try? rules.saved(save.number, entry: nil)
                return
            }
            let result = await hands.save(save, material: { [weak self] in
                guard let values = self?.pasted, values.count == save.fields.count else { return nil }
                return .namedFields(Dictionary(uniqueKeysWithValues: zip(save.fields, values)))
            }, computer: fonso.computer.id, on: client, mayLeave: mayLeave)
            guard isLive else { return }
            if case .saved(let entry) = result {
                pasted = nil
                fieldsCleared &+= 1
                let until = clock.steady() + 600_000
                guard let send = try? rules.saved(save.number, entry: entry) else { return }
                if entry.incarnation != nil { savedTokens[origin.visit] = HeldToken(origin: origin, number: save.number, until: until) }
                await execute(send, from: origin, session: offered?.session, permission: permission, owesKeyUntil: until)
                return
            }
            _ = try? rules.saved(save.number, entry: nil)
            guard result == .refused(.exists), attempt < 4, canPress(origin), pasted != nil else {
                problem(result, at: origin)
                if case .invalidField(let field) = result, canPress(origin) {
                    feedback[origin.visit]?.invalidFieldIndex = save.fields.firstIndex(of: field)
                }
                return
            }
            labels.append(save.label)
            guard case .setup(let setup) = draw(origin.drawing),
                  let next = setup.steps.first(where: { $0.standing == .now && !$0.fields.isEmpty })?.button else { return }
            number = next.number
        }
    }

    private func problem(_ problem: BotTokenDeposit, at origin: Origin) {
        if canPress(origin) { feedback[origin.visit, default: Feedback()].tokenProblem = problem }
    }

    private func execute(_ send: BotLinks.Send, from origin: Origin, session: UInt64?,
                         permission: RevocableLease? = nil, owesKeyUntil: Int64? = nil) async {
        guard isLive else { return }
        let answer: BotLinks.Answer
        if let session, permission?.isLive != false {
            let live = mayLeave
            // The call's 300-second limit includes the wait for the person's check.
            answer = await hands.send(send, on: client, session: session) { live() && permission?.isLive != false }
        } else {
            answer = .lost
        }
        guard isLive else { return }
        if answer == .lost {
            await settle(send, from: origin, owesKeyUntil: owesKeyUntil)
        } else if case .after(let after) = try? rules.answered(send.number, answer, at: clock.steady()) {
            if after.then == .readAndAsk {
                await settle(send, from: origin, owesKeyUntil: owesKeyUntil)
            } else {
                await apply(after, from: origin)
            }
        } else {
            await settle(send, from: origin, owesKeyUntil: owesKeyUntil)
        }
    }

    private func settle(_ send: BotLinks.Send, from origin: Origin, owesKeyUntil: Int64?) async {
        var retry = 0
        while isLive, !visible.isEmpty || owesKeyUntil.map({ clock.steady() < $0 }) == true {
            if case .body = await readAfterChange(), isLive {
                switch try? rules.answered(send.number, .lost, at: clock.steady()) {
                case .after(let after): await apply(after, from: origin); return
                case .isOpen: break
                case nil: return
                }
            }
            guard isLive, !visible.isEmpty || owesKeyUntil.map({ clock.steady() < $0 }) == true else { return }
            await pauseForRead(retry, until: visible.isEmpty ? owesKeyUntil : nil)
            retry += 1
        }
    }

    private func apply(_ after: BotLinks.After, from origin: Origin) async {
        if after.then == .read { _ = await readAfterChange() }
        if let takeBack = after.takeBack, isLive {
            let until = savedTokens[origin.visit]?.until
            savedTokens[origin.visit] = nil
            await takeBackOnce(takeBack, until: until)
        }
        if let key = after.delete, isLive {
            let deleted = await hands.delete(key, on: client, mayLeave: mayLeave)
            if !deleted, isLive, !visible.isEmpty { tokenLeft = try? BotLinks.words(languages: languages).tokenLeft }
        }
        if let code = after.code, canPress(origin) {
            let opened: Bool
            if let address = code.open { opened = await hands.open(address) } else { opened = false }
            if !opened, canPress(origin), clock.steady() < code.until {
                feedback[origin.visit, default: Feedback()].code = code
                expireCode(for: origin.visit, at: code.until)
            }
        }
        if canPress(origin) {
            feedback[origin.visit, default: Feedback()].sentences = after.sentences
            feedback[origin.visit]?.beside = after.beside
            feedback[origin.visit]?.again = after.again
        }
    }

    private func takeBackOnce(_ send: BotLinks.Send, until: Int64?) async {
        if let until {
            var retry = 0
            while isLive, clock.steady() < until, client.presenceSessionSerial() == nil {
                await client.reach()
                if client.presenceSessionSerial() != nil { break }
                guard isLive else { return }
                await pauseForRead(retry, until: until)
                retry += 1
            }
            guard clock.steady() < until else { return }
        }
        guard isLive, let session = client.presenceSessionSerial() else { return }
        let answer = await hands.send(send, on: client, session: session, mayLeave: mayLeave)
        guard isLive else { return }
        _ = try? rules.answered(send.number, answer, at: clock.steady())
    }

    var hasLeftovers: Bool { savedTokens.keys.contains { !visits.contains($0) } }

    @discardableResult
    func startLeftovers() -> Bool {
        guard isLive, !isBusy, let left = savedTokens.values.first(where: { !visits.contains($0.origin.visit) }) else { return false }
        begin(left.origin) { _ in }
        return true
    }

    private func cleanLeftovers() async {
        while isLive, let left = savedTokens.values.first(where: { !visits.contains($0.origin.visit) }) {
            var retry = 0
            while isLive, clock.steady() < left.until {
                if case .body = await readAfterChange(), isLive {
                    if let send = try? rules.left(left.number) { await takeBackOnce(send, until: left.until) }
                    break
                }
                guard isLive else { return }
                await pauseForRead(retry, until: left.until)
                retry += 1
            }
            savedTokens[left.origin.visit] = nil
        }
    }

    private func pauseForRead(_ retry: Int, until: Int64?) async {
        let delay: Int64 = switch retry { case 0: 2_000; case 1: 5_000; case 2: 10_000; default: 30_000 }
        let duration = until.map { min(delay, max(0, $0 - clock.steady())) } ?? delay
        guard duration > 0 else { return }
        await withCheckedContinuation { wait in
            readNow = wait
            delayedRead = Task { [weak self, clock] in
                do { try await clock.wait(duration); try Task.checkCancellation() } catch { return }
                self?.wakeRead()
            }
        }
    }

    private func wakeRead() {
        delayedRead?.cancel()
        delayedRead = nil
        let wait = readNow
        readNow = nil
        wait?.resume()
    }

    private func expireCode(for visit: UUID, at moment: Int64) {
        expiry[visit]?.cancel()
        expiry[visit] = Task { [weak self, clock] in
            do { try await clock.sleep(until: moment) } catch { return }
            self?.feedback[visit]?.code = nil
            self?.expiry[visit] = nil
        }
    }
}

extension BotLinksDriver {
    private var isLive: Bool { !stopped && lifetime.isLive && mayUsePairing() && !Task.isCancelled }

    private func readOffers() async {
        guard isLive else { return }
        let next = await hands.offers(on: client)
        guard isLive, next?.session == client.presenceSessionSerial() || next == nil else { return }
        guard offered != next else { return }
        let newSession = next?.session != lastKnown?.session
        let earlier = offered
        offered = next
        updateWatch()
        // A missing session does not change the last answer or its availability.
        guard let next else { return }
        lastKnown = next
        available = next.anyPage
        if !next.github { github = .notOffered } else if github == .notOffered { github = .reading }
        if !next.chats { chats = .notOffered } else if chats == .notOffered { chats = .reading }
        said()
        if newSession || earlier == nil {
            queueRead([.githubBot, .chatBotsList])
            wakeRead()
        } else {
            if earlier?.github != next.github { queueRead([.githubBot]) }
            if earlier?.chats != next.chats { queueRead([.chatBotsList]) }
        }
    }

    private func queueRead(_ operations: [FedOperation]) {
        guard !visits.isEmpty, isLive else { return }
        for operation in operations {
            let id = UUID()
            readTasks[id] = Task { [weak self] in
                guard let self else { return }
                defer { readTasks[id] = nil }
                _ = await read(operation)
            }
        }
    }

    @discardableResult
    private func read(_ operation: FedOperation) async -> BotLinks.Heard {
        guard isLive else { return .noAnswer }
        let isGitHub = operation == .githubBot
        if client.presenceSessionSerial() == nil, (isGitHub ? lastKnown?.github : lastKnown?.chats) == false { return .notOffered }
        readSerial &+= 1
        let began = readSerial
        if client.presenceSessionSerial() == nil { await client.reach() }
        if offered?.session != client.presenceSessionSerial() { await readOffers() }
        guard isLive else { return .noAnswer }
        guard let offered, offered.session == client.presenceSessionSerial() else {
            if (isGitHub ? lastKnown?.github : lastKnown?.chats) == false { return .notOffered }
            return accept(.noAnswer, for: operation, began: began)
        }
        guard isGitHub ? offered.github : offered.chats else { return .notOffered }
        let answer = await hands.read(operation, fonso: fonso.id, on: client, session: offered.session)
        guard isLive, offered.session == client.presenceSessionSerial(),
              (isGitHub ? self.offered?.github : self.offered?.chats) == true else { return .noAnswer }
        return accept(answer, for: operation, began: began)
    }

    private func accept(_ answer: BotLinks.Heard, for operation: FedOperation, began: UInt64) -> BotLinks.Heard {
        let isGitHub = operation == .githubBot
        if began > knownReads[operation, default: 0] {
            knownReads[operation] = began
            if isGitHub { github = answer } else { chats = answer }
            said()
        }
        return isGitHub ? github : chats
    }

    private func readAfterChange() async -> BotLinks.Heard {
        guard isLive else { return .noAnswer }
        await readOffers()
        return await read(.chatBotsList)
    }

    private func said() {
        do { try rules.said(github: github, chats: chats) }
        catch { return }
        revision &+= 1
    }

    private func updateWatch() {
        watching?.cancel()
        watchIsOpen = false
        let generation = UUID()
        watchGeneration = generation
        guard let offered, offered.watch, !visits.isEmpty else { return }
        watching = Task { [weak self, hands, client] in
            await hands.watch(on: client, session: offered.session) { [weak self] in
                guard let self, watchGeneration == generation, isLive else { return }
                watchIsOpen = true
                queueRead([.chatBotsList])
            } changed: { [weak self] in
                guard let self, watchGeneration == generation else { return }
                queueRead([.chatBotsList])
            }
            guard let self, watchGeneration == generation else { return }
            watchIsOpen = false
        }
    }

    private func updatePoll() {
        guard active, !visible.isEmpty, isLive else { poll?.cancel(); poll = nil; return }
        guard poll == nil else { return }
        poll = Task { [weak self, clock] in
            while !Task.isCancelled {
                do { try await clock.wait(15_000); try Task.checkCancellation() } catch { return }
                guard let self, isLive else { return }
                queueRead(watchIsOpen ? [.githubBot] : [.githubBot, .chatBotsList])
            }
        }
    }
}
