import Foundation
import os
import SignedKit
import UIKit

/// Carries out what the shared rules for sending decide, and tells them what has happened.
///
/// What the person has written to a Fonso, a chat or a room has to arrive, and only once. When to try, when to wait and when to stop is
/// decided by `SendingRules`, for all Alfonso apps alike. This type keeps what they want kept, sends what they want sent, and asks nothing
/// of a refusal itself.
@MainActor
final class OutboxDriver {
    typealias Rules = SendingRules

    /// What a message brings along beside its letter. The draft that it was sent from is found by its id
    /// (``UnsentDraftStore/holdSending(_:id:attachments:for:)``).
    struct Origin: Sendable {
        var files: [WrittenStore.NewFile] = []
        /// What only this phone knows of the message.
        var about: Data?
    }

    /// What has changed about messages, for the pages that show them.
    struct News: Sendable {
        var messages: Set<String> = []
        var chats: Set<Rules.Address> = []
        /// The owners of files that got a step further.
        var progress: Set<String> = []
        /// The connection to these is another one, or none, or can do something else now.
        var computers: Set<String> = []
        /// The rules have just started, and `messages` are all that are kept.
        var isStart = false

        var isEmpty: Bool { !isStart && messages.isEmpty && chats.isEmpty && progress.isEmpty && computers.isEmpty }
    }

    /// What the app does for the rules beside storing and sending.
    struct Hands {
        /// Where a Fonso is, as soon as this launch knows it. Nil as long as it doesn't.
        var place: (_ fonso: String) async -> Rules.Place? = { _ in nil }
        /// A computer says that a Fonso isn't where the list has it.
        var placeIsOld: (_ fonso: String) -> Void = { _ in }
        /// A message to this Fonso leaves for the first time, and its computer doesn't wake a sleeping Fonso by itself.
        var wake: (_ fonso: String, _ written: Date) -> Void = { _, _ in }
        /// Where the draft of a Fonso's chat is kept, for the chat that the app shows now. Words of a message that comes back go there.
        var draft: (_ fonso: String) -> WrittenStore.Place? = { _ in nil }
        /// The names and the language for what is said about the messages of a line, or of all.
        var around: (_ line: Rules.Line?) -> Rules.Around = { _ in .init() }
    }

    private enum Stage { case asleep, starting, running(Rules) }

    var hands = Hands()

    private let store: WrittenStore
    private let drafts: UnsentDraftStore
    private let computers: SendingComputers
    private let calls: SendingCalls
    private let clock: SendingClock
    private static let log = Logger(subsystem: "com.cortexkit.alfonso", category: "OutboxDriver")

    private var stage = Stage.asleep
    private var hasStopped = false
    private var restarts: [Int64] = []
    private var events: [Rules.Event] = []
    private var isTelling = false
    private var alarm: (at: Int64, task: Task<Void, Never>)?
    private var writes: AsyncStream<Rules.Write>.Continuation?
    private var openWrites = 0
    private var writing: Task<Void, Never>?
    private var appListeners: [any NSObjectProtocol] = []
    /// With how many commands need each: a second press on one message can be answered before the first one's record is stored.
    private var origins: [String: (origin: Origin, commands: Int)] = [:]
    /// What only this phone knows of each message that is kept.
    private var abouts: [String: Data] = [:]
    private var askers: [Asked: [(Rules.Answer) -> Void]] = [:]
    /// Whoever had asked when the rules lost a turn. What is stored says what became of a message.
    private var unanswered: [Asked: [(Rules.Answer) -> Void]] = [:]
    private var starters: [CheckedContinuation<Void, Never>] = []
    /// The place of each Fonso as `rules` last got it.
    private var places: [String: Rules.Place] = [:]
    /// The last chat that this launch has seen of each Fonso.
    private var chats: [String: WrittenStore.Place] = [:]
    private var models: [String: String] = [:]
    /// How many pages have each chat open.
    private var openChats: [Rules.Address: Int] = [:]
    private var searches: [String: Task<Void, Never>] = [:]
    private var searchesAgain: Set<String> = []
    private var listeners: [UUID: (News) -> Void] = [:]
    /// The requests to send again that are on their way out, and whether they may still leave.
    private var guarded: [UInt64: LockedValue<Bool>] = [:]
    private var background: BackgroundWork?
    private(set) var unreadable: Set<String> = []

    private struct Asked: Hashable { let id: String, command: Rules.Command }

    /// Milliseconds. The rules take a request for lost after five minutes.
    private nonisolated static let leavesWithin: Int64 = 240_000

    init(store: WrittenStore, drafts: UnsentDraftStore, computers: SendingComputers, clock: SendingClock = .init(), deadline: Duration = .seconds(30)) {
        self.store = store
        self.drafts = drafts
        self.computers = computers
        self.clock = clock
        calls = SendingCalls(client: { id in await computers.client(id) }, deadline: deadline)
        computers.onChange = { [weak self] id, standing in
            guard let self else { return }
            tell(.computer(id: id, standing: .init(standing)))
            for listener in listeners.values { listener(News(computers: [id])) }
        }
    }

    isolated deinit {
        alarm?.task.cancel()
        writes?.finish()
        for search in searches.values { search.cancel() }
        for listener in appListeners { NotificationCenter.default.removeObserver(listener) }
    }

    // MARK: The start

    /// The live app's outbox runs as the app does.
    func followApp() {
        guard appListeners.isEmpty else { return }
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (OutboxDriver) async -> Void) {
            appListeners.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { Task { await act(self) } } }
            })
        }
        on(UIApplication.didBecomeActiveNotification) { await $0.cameToFront() }
        on(UIApplication.didEnterBackgroundNotification) { $0.leftFront() }
        on(UIApplication.protectedDataDidBecomeAvailableNotification) { await $0.start() }
    }

    /// Reads what is kept and goes on from there. To be called at the start, when protected data becomes available, and when the person opens
    /// the app; nothing happens when it runs already.
    ///
    /// Before the first unlock after a restart nothing can be read. Then nothing starts, rather than starting as if nothing were kept.
    func start() async {
        switch stage {
        case .running: return
        case .starting: return await withCheckedContinuation { starters.append($0) }
        case .asleep: break
        }
        guard !hasStopped else { return }
        stage = .starting
        // What the last ones still wanted kept counts no more, but a write that has begun is waited for.
        await writing?.value
        defer {
            if case .starting = stage { stage = .asleep }
            for starter in starters { starter.resume() }
            starters = []
        }
        let read = await store.messages()
        if case let .value(kept) = read { answerWhoeverIsLeft(Set(kept.map(\.id))) }
        guard case let .value(kept) = read,
              case let .value(files) = await store.files(ofMessages: kept.map(\.id)), !hasStopped else { return }
        abouts = Dictionary(uniqueKeysWithValues: kept.compactMap { message in message.about.map { (message.id, $0) } })
        let rules = Rules(start: .init(
            now: clock.now(), messages: kept.map { .init(id: $0.id, record: $0.record) },
            files: kept.flatMap { message in
                (files[message.id] ?? []).map { .init(owner: message.id, file: .init($0), record: $0.upload) }
            }, follow: true))
        guard !rules.firstTurn.hasEnded else { return Self.log.fault("The rules for sending can't take what is stored") }
        let (stream, writes) = AsyncStream.makeStream(of: Rules.Write.self)
        self.writes = writes
        writing = Task { [weak self] in
            for await write in stream {
                guard let self, isRunning(rules) else { return }
                await carryOut(write, of: rules)
                if isRunning(rules) { openWrites -= 1 }
            }
        }
        stage = .running(rules)
        events = computers.all.map { .computer(id: $0.key, standing: .init($0.value)) } + openChats.keys.map { .chatOpened(chat: $0) }
        tellAll(after: rules.firstTurn, News(messages: Set(kept.map(\.id)), isStart: true))
    }

    /// Ends before everything that is kept gets deleted. Nothing is written any more when this returns.
    func stop() async {
        hasStopped = true
        end()
        await writing?.value
        if case let .value(kept) = await store.messages() { answerWhoeverIsLeft(Set(kept.map(\.id))) } else { answerWhoeverIsLeft([]) }
    }

    /// After ``stop()``, when nothing is kept any more: ``start()`` begins anew.
    func mayStartAgain() { hasStopped = false }

    /// Whether the rules still wait for the storage to keep something.
    var isWriting: Bool { openWrites > 0 }

    private func isRunning(_ rules: Rules) -> Bool {
        if case let .running(now) = stage { now === rules } else { false }
    }

    private func end() {
        stage = .asleep
        alarm?.task.cancel()
        alarm = nil
        writes?.finish()
        (writes, openWrites) = (nil, 0)
        for search in searches.values { search.cancel() }
        (searches, searchesAgain, places) = ([:], [], [:])
        events = []
        unanswered.merge(askers, uniquingKeysWith: +)
        askers = [:]
        letGoOfBackground()
    }

    /// A message can have been stored in the moment in which the rules ended. It goes on then, so its words may not come back into the field.
    private func answerWhoeverIsLeft(_ stored: Set<String>) {
        let waiting = unanswered
        unanswered = [:]
        for (asked, askers) in waiting {
            let answer: Rules.Answer = switch asked.command {
            case .send, .takeIn: stored.contains(asked.id) ? .done(id: asked.id) : .notStored
            default: .notNow
            }
            for asker in askers { asker(answer) }
        }
    }

    /// The rules have lost a turn, and only what is stored counts now. Several times in a minute would mean that it's what is stored that
    /// they can't take; then they rest until the person comes back.
    private func startAnew() {
        Self.log.fault("The rules for sending have ended")
        let now = clock.now().steady
        restarts = restarts.filter { now - $0 < 60_000 } + [now]
        end()
        Task {
            if restarts.count < 3 { await start() }
            // Nothing can be read, or nothing starts any more. Then the words are better in the field twice than nowhere.
            await writing?.value
            if !unanswered.isEmpty, case let .value(kept) = await store.messages() { answerWhoeverIsLeft(Set(kept.map(\.id))) }
            answerWhoeverIsLeft([])
        }
    }

    // MARK: What the person does

    func send(_ letter: Rules.Letter, from origin: Origin) async -> Rules.Answer {
        await send([letter], from: [letter.id: origin])[letter.id] ?? .notStored
    }

    /// The same words to several at once. All of them are taken over, or none.
    func send(_ letters: [Rules.Letter], from origins: [String: Origin]) async -> [String: Rules.Answer] {
        var kept: [Rules.Letter] = [], origins = origins
        for letter in letters {
            guard let files = await keep(letter.files, of: &origins[letter.id, default: Origin()]) else {
                return Dictionary(uniqueKeysWithValues: letters.map { ($0.id, .notStored) })
            }
            kept.append(.init(id: letter.id, to: letter.to, text: letter.text, files: files, written: letter.written))
        }
        guard let first = kept.first else { return [:] }
        return await ask(kept.count == 1 ? .send(letter: first) : .sendTogether(letters: kept), .send, of: kept.map(\.id), from: origins)
    }

    /// A message that something else has kept so far. It may go from there only after `done`.
    func takeIn(_ brought: Rules.Brought, from origin: Origin) async -> Rules.Answer {
        // Its other copy is still there because it couldn't be deleted.
        if await store.hasTaken(brought.id) { return .done(id: brought.id) }
        var origin = origin
        guard let files = await keep(brought.files, of: &origin) else { return .notStored }
        let kept = Rules.Brought(id: brought.id, firstID: brought.firstID, to: brought.to, text: brought.text, files: files,
                                 written: brought.written, was: brought.was)
        return await ask(.takeIn(brought: kept), .takeIn, of: [kept.id], from: [kept.id: origin])[kept.id] ?? .notStored
    }

    /// The rules name a file by the name under which it lies in the store's folder, so the bytes of a new one have to be there first.
    private func keep(_ files: [Rules.File], of origin: inout Origin) async -> [Rules.File]? {
        guard !origin.files.isEmpty else { return files }
        guard let kept = await store.keepBytes(of: origin.files) else { return nil }
        origin.files = kept.map(\.file)
        let names = Dictionary(uniqueKeysWithValues: kept.map { ($0.file.id, $0.name) })
        return files.map { file in
            names[file.id].map { .init(id: file.id, storedAs: $0, name: file.name, mime: file.mime, size: file.size, sha256: file.sha256,
                                       longSide: file.longSide) } ?? file
        }
    }

    func tryNow(_ id: String) async -> Rules.Answer { await ask(.tryNow(id: id), .tryNow, of: id) }
    func delete(_ id: String) async -> Rules.Answer { await ask(.delete(id: id), .delete, of: id) }
    func agree(_ id: String) async -> Rules.Answer { await ask(.agree(id: id), .agree, of: id) }
    func sendAgain(_ id: String) async -> Rules.Answer { await ask(.sendAgain(id: id, newID: Self.newID()), .sendAgain, of: id) }

    /// After `done` the words and the files are in the draft again.
    func edit(_ id: String) async -> Rules.Answer {
        let answer = await ask(.edit(id: id), .edit, of: id)
        // One that waited at its computer has only stopped by now. The person has asked for the words, so they aren't asked twice.
        guard case let .done(now) = answer, case .stopped(why: .takenBack, _, _)? = message(now)?.state else { return answer }
        return await ask(.edit(id: now), .edit, of: now)
    }

    /// Has a computer send a refused message of another device again, as a whole. This phone needs neither its words nor its files for that.
    /// It goes to the chat that refused it and nowhere else, also when its Fonso has another one by now.
    func sendAgain(_ id: String, in chat: Rules.Address) async -> Rules.Answer {
        // Its record begins on this phone with the press.
        await ask(.retryListed(to: .chat(chat: chat, mode: nil), chat: chat, id: id, newID: Self.newID()), .sendAgain,
                  of: [id], from: [id: Origin()])[id] ?? .notStored
    }

    /// Takes over a refused message of another device to edit it.
    func takeOver(_ letter: Rules.Letter, in chat: Rules.Address) async -> Rules.Answer {
        let answer = await ask(.takeOver(letter: letter, chat: chat), .edit, of: [letter.id], from: [letter.id: Origin()])[letter.id] ?? .notStored
        guard case let .done(now) = answer, message(now) != nil else { return answer }
        return await ask(.edit(id: now), .edit, of: now)
    }

    /// The services take only this form.
    nonisolated static func newID() -> String { UUID().uuidString.lowercased() }

    private func ask(_ event: Rules.Event, _ command: Rules.Command, of id: String) async -> Rules.Answer {
        await ask(event, command, of: [id], from: [:])[id] ?? .notStored
    }

    private func ask(_ event: Rules.Event, _ command: Rules.Command, of ids: [String], from origins: [String: Origin]) async -> [String: Rules.Answer] {
        await start()
        guard case .running = stage else { return Dictionary(uniqueKeysWithValues: ids.map { ($0, .notStored) }) }
        for (id, origin) in origins { self.origins[id] = (origin, (self.origins[id]?.commands ?? 0) + 1) }
        defer {
            for id in origins.keys {
                self.origins[id]?.commands -= 1
                if self.origins[id]?.commands == 0 { self.origins[id] = nil }
            }
        }
        return await withCheckedContinuation { continuation in
            var answers: [String: Rules.Answer] = [:]
            for id in ids {
                askers[Asked(id: id, command: command), default: []].append { answer in
                    answers[id] = answer
                    if answers.count == ids.count { continuation.resume(returning: answers) }
                }
            }
            tell(event)
        }
    }

    // MARK: What the pages show

    /// The messages of a Fonso, a chat or a room in their order, or all of them.
    func messages(_ line: Rules.Line? = nil) -> [Rules.Message] {
        guard case let .running(rules) = stage else { return [] }
        return (try? rules.messages(line: line, around: hands.around(line))) ?? []
    }

    /// What is said about an entry that another device of the person's has sent, or nil when nothing has to be.
    func says(ofEntry state: String, content: [String: Rules.JSON], in chat: Rules.Address, to: Rules.To) -> Rules.Says? {
        guard case let .running(rules) = stage else { return nil }
        return (try? rules.entry(state: state, content: content, to: to, around: hands.around(.chat(chat: chat)))) ?? nil
    }

    /// Whether what a refused entry says allows sending it again. Its computer has to offer it, too (`ChatOwnMessages`).
    func canSendAgain(_ state: String, content: [String: Rules.JSON]) -> Bool {
        guard case let .running(rules) = stage else { return false }
        return (try? rules.canRetry(state: state, content: content)) == true
    }

    func message(_ id: String) -> Rules.Message? { messages().first { $0.id == id } }

    /// What this phone alone knows of a message that is kept.
    func about(_ id: String) -> Data? { abouts[id] ?? origins[id]?.origin.about }

    func progress(of owner: String) -> Rules.Progress? {
        guard case let .running(rules) = stage else { return nil }
        return (try? rules.progress(owner: owner)) ?? nil
    }

    /// The person looks at this chat, and its list says how messages stand until ``close(_:)``.
    func open(_ chat: Rules.Address) {
        openChats[chat, default: 0] += 1
        if openChats[chat] == 1 { tell(.chatOpened(chat: chat)) }
    }

    func close(_ chat: Rules.Address) {
        guard let pages = openChats[chat] else { return }
        openChats[chat] = pages > 1 ? pages - 1 : nil
        if pages == 1 { tell(.chatClosed(chat: chat)) }
    }

    /// How the person's own messages stand in an open chat. `isSure` is false for rows that this phone has kept from before. Names that have
    /// changed are said once.
    func chat(_ chat: Rules.Address, isSure: Bool) -> Rules.ChatView? {
        guard case let .running(rules) = stage else { return nil }
        return try? rules.chat(chat: chat, isSure: isSure)
    }

    /// The number of the connection to a computer that the rules know of.
    func connection(with computer: String) -> UInt64? {
        if case let .here(session) = computers.standing(of: computer) { session.serial } else { nil }
    }

    /// The number of the connection to a computer as it is now. The rules may hear of it a moment later.
    func connectionNow(with computer: String) async -> UInt64? { await computers.client(computer)?.sendingSession()?.serial }

    func computer(_ id: String, offers operation: FedOperation) async -> Bool { await computers.client(id)?.isOperationAvailable(operation.rawValue) ?? false }

    /// The messages whose entries the rules want to hear about from this chat's list.
    func wantedIDs(in chat: Rules.Address) -> Set<String> {
        guard case let .running(rules) = stage else { return [] }
        return Set((try? rules.wantedIDs(chat: chat)) ?? [])
    }

    /// `body` hears what has changed until `stopObserving` is called with the answer.
    func observe(_ body: @escaping (News) -> Void) -> UUID {
        let id = UUID()
        listeners[id] = body
        return id
    }

    func stopObserving(_ id: UUID) { listeners[id] = nil }

    // MARK: What the app says

    /// The model that a Fonso answers the next message with.
    func answers(_ fonso: String, with model: SessionNextSendModel) {
        let name = [model.provider, model.model].compactMap(\.self).joined(separator: "/")
        if models.updateValue(name, forKey: fonso) != name { tell(.answersWith(fonso: fonso, model: name)) }
    }

    /// The app is in front of the person.
    func cameToFront() async {
        letGoOfBackground()
        restarts = []
        await start()
        tell(.opened)
    }

    /// The app isn't in front any more. What can still go within the time that iOS gives goes.
    func leftFront() {
        guard background == nil, canGoSoon else { return }
        background = BackgroundWork.begin(if: true, named: "Send what waits")
        connect()
    }

    /// The computers have been heard from, and a Fonso can be somewhere else now: this one, or any. Also one that nothing waits for hears
    /// that, because the rules go by its last place as soon as the person writes to it.
    func mayHaveMoved(_ only: String? = nil) {
        guard case let .running(rules) = stage else { return }
        for fonso in Set((try? rules.fonsos()) ?? []).union(places.keys) where only == nil || fonso == only { look(for: fonso) }
    }

    /// Names or the phone's connection have changed, and what is said about messages goes by them.
    func wordsMayHaveChanged() {
        let ids = Set(messages().map(\.id))
        guard !ids.isEmpty else { return }
        for listener in listeners.values { listener(News(messages: ids)) }
    }

    /// Something that has happened. While the rules aren't there it's left out: they hear at their start how things stand.
    func tell(_ event: Rules.Event) {
        guard case .running = stage else { return }
        events.append(event)
        if !isTelling { tellAll() }
    }

    // MARK: Carrying out

    /// What an action gives back at once waits until all actions before it are carried out.
    private func tellAll(after first: Rules.Turn? = nil, _ known: News = News()) {
        guard case let .running(rules) = stage else { return }
        isTelling = true
        var news = known, turn = first
        repeat {
            if let turn {
                guard !turn.hasEnded else {
                    isTelling = false
                    return startAnew()
                }
                news.messages.formUnion(turn.changed)
                news.chats.formUnion(turn.chats)
                news.progress.formUnion(turn.progress)
                for action in turn.actions { carryOut(action) }
                wake(at: turn.wakeAt)
            }
            turn = events.isEmpty ? nil : rules.handle(events.removeFirst(), now: clock.now())
        } while turn != nil
        // What follows can tell something new at once, for example that a computer isn't paired any more.
        isTelling = false
        for (number, may) in guarded where (try? rules.mayDispatch(number: number, now: clock.now())) != true { may.withLock { $0 = false } }
        if !news.messages.isEmpty { findNewFonsos(rules) }
        connect()
        if background != nil, !canGoSoon { letGoOfBackground() }
        guard !news.isEmpty else { return }
        for listener in listeners.values { listener(news) }
    }

    private func carryOut(_ action: Rules.Action) {
        switch action {
        case let .write(write):
            openWrites += 1
            writes?.yield(write)
        case let .send(request): carryOut(request)
        case let .call(call): carryOut(call)
        case let .chatCall(call):
            Task { [weak self, calls] in
                let end = await calls.run(.init(computer: call.chat.computer, service: call.service, operation: call.operation,
                                                params: Data(call.params.utf8)))
                self?.tell(.ended(of: .chat, chat: call.chat, number: call.number, end: .init(end)))
            }
        case let .makeSmaller(order):
            Task { [weak self, store] in
                let made = await store.keepSmaller(order.file, maxBytes: order.maxBytes.map(Int.init), maxSide: order.maxSide.map(Int.init))
                self?.tell(.smaller(file: order.file.id, made: made))
            }
        case let .reply(reply):
            let asked = Asked(id: reply.id, command: reply.command)
            guard var waiting = askers.removeValue(forKey: asked), !waiting.isEmpty else { return }
            let asker = waiting.removeFirst()
            if !waiting.isEmpty { askers[asked] = waiting }
            asker(reply.answer)
        case let .placeIsOld(fonso):
            places[fonso] = nil
            hands.placeIsOld(fonso)
            look(for: fonso)
        case let .unreadable(id): unreadable.insert(id)
        case let .log(note):
            Self.log.error("\(String(describing: note.kind), privacy: .public): \(note.operation, privacy: .public) \(note.code, privacy: .public)")
        case let .other(word): Self.log.fault("The rules for sending want something unknown: \(word, privacy: .public)")
        }
    }

    private func carryOut(_ request: Rules.Send) {
        guard case let .running(rules) = stage else { return }
        if let id = request.firstTry, case let .here(session) = computers.standing(of: request.computer), !session.wakesSleeping,
           let message = message(id), case let .fonso(fonso, _) = message.to {
            hands.wake(fonso, Date(timeIntervalSince1970: Double(message.written) / 1000))
        }
        Task { [weak self, calls, clock] in
            guard self?.isRunning(rules) == true else { return }
            let isAgain = request.operation == FedOperation.sessionRetryUnsent.rawValue
            guard (try? rules.mayDispatch(number: request.number, now: clock.now())) == true else {
                self?.tell(.ended(of: .message, number: request.number, end: .didNotRun(why: isAgain ? .notOffered : .noConnection)))
                return
            }
            // Up to the moment in which it leaves, the computer or another device can end the offer to send again.
            let may = LockedValue(true), begun = clock.steady()
            if isAgain { self?.guarded[request.number] = may }
            defer { self?.guarded[request.number] = nil }
            let end = await calls.run(.init(computer: request.computer, service: request.service, operation: request.operation,
                                            params: Data(request.params.utf8)), veto: {
                // iOS can have stopped the app right before the request leaves, for days. Its computer may not know the id any more then,
                // and a repeat would arrive twice.
                if clock.steady() - begun > Self.leavesWithin { return .noConnection }
                return may.withLock(\.self) ? nil : .notOffered
            })
            if self?.isRunning(rules) == true { self?.tell(.ended(of: .message, number: request.number, end: .init(end))) }
        }
    }

    private func carryOut(_ call: Rules.Call) {
        Task { [weak self, calls, store] in
            var request = SendingCalls.Request(computer: call.computer, service: call.service, operation: call.operation,
                                               params: Data(call.params.utf8))
            if let piece = call.piece {
                request.piece = await store.bytes(of: piece.storedAs, from: piece.offset, count: Int(piece.length))
                guard request.piece != nil else { return self?.tell(.notReadable(number: call.number)) ?? () }
            }
            let end = await calls.run(request, leaves: { Task { @MainActor in self?.tell(.leaves(number: call.number)) } })
            self?.tell(.ended(of: .file, number: call.number, end: .init(end)))
        }
    }

    /// One after another, in the order in which the rules asked.
    private func carryOut(_ write: Rules.Write, of rules: Rules) async {
        func tell(_ event: Rules.Event) { if isRunning(rules) { self.tell(event) } }
        switch write {
        case let .messages(number, changes):
            let isStored = await drafts.withoutWrites { await store(changes) }
            tell(isStored ? .stored(of: .messages, number: number) : .notStored(of: .messages, number: number))
        case let .files(number, changes):
            let known = changes.compactMap { change -> WrittenStore.FileChange? in
                switch change {
                case let .upload(file, record): .upload(file: file, record: record)
                case let .replaced(file, record): .replaced(file: .init(file), record: record)
                case .other: nil
                }
            }
            let isDone = known.count == changes.count ? await store.write(files: known) : false
            tell(isDone ? .stored(of: .files, number: number) : .notStored(of: .files, number: number))
        case let .other(word): Self.log.fault("The rules for sending want something unknown kept: \(word, privacy: .public)")
        }
    }

    /// Stores all of it together with the drafts that messages leave or come back into, or nothing. Several messages can leave one draft
    /// and come back into it in the same write, so each draft is made once, with everything that happens to it.
    private func store(_ changes: [Rules.MessageChange]) async -> Bool {
        var left: [String: WrittenStore.Place] = [:], back: [String: (words: UnsentDraftStore.ComesBack, place: WrittenStore.Place)] = [:]
        for change in changes {
            switch change {
            case let .begin(id, _, _, nil): left[id] = drafts.place(ofSending: id)
            case let .handBack(id, _, to, text):
                guard let place = draft(of: to), case let .value(files) = await store.attachments(ofMessage: id) else { return false }
                back[id] = (.init(text: text, files: files.found, hasLostFiles: files.areIncomplete), place)
            default: break
            }
        }
        let order = changes.compactMap { if case let .handBack(id, _, _, _) = $0 { back[id] } else { nil } }
        func after(_ place: WrittenStore.Place) -> WrittenStore.DraftChange {
            drafts.draft(for: place, without: Set(left.keys), with: order.filter { $0.place == place }.map(\.words))
        }
        var known: [WrittenStore.MessageChange] = []
        for change in changes {
            switch change {
            case let .begin(id, record, files, from?):
                known.append(.begin(id: id, record: record, about: abouts[from], files: files, from: .message(from), draft: nil))
            case let .begin(id, record, files, nil):
                guard let origin = origins[id]?.origin else { return false }
                known.append(.begin(id: id, record: record, about: origin.about, files: files, from: .new(origin.files), draft: left[id].map(after)))
            case let .takeIn(id, brought, record, files):
                guard let origin = origins[brought]?.origin else { return false }
                known.append(.begin(id: id, record: record, about: origin.about, files: files, from: .new(origin.files), draft: nil,
                                    brought: brought))
            case let .handBack(id, record, _, _):
                guard let place = back[id]?.place else { return false }
                known.append(.handBack(id: id, record: record, draft: after(place)))
            case let .keep(id, record): known.append(.keep(id: id, record: record))
            case let .bare(id, record): known.append(.bare(id: id, record: record))
            case let .forget(id): known.append(.forget(id: id))
            case .other: return false
            }
        }
        guard await store.write(known) else { return false }
        for case let .begin(id, _, about, _, _, _, _) in known {
            abouts[id] = about
            drafts.finishSending(id, isWritten: true)
        }
        for (words, place) in order { drafts.takeBack(words, for: place) }
        for case let .forget(id) in known { abouts[id] = nil }
        return true
    }

    /// The draft into which the words of a message come back.
    func draft(of to: Rules.To) -> WrittenStore.Place? {
        switch to {
        case let .chat(chat, _): .init(computer: chat.computer, place: .chat, id: chat.session)
        case let .room(room, _, _): .init(computer: room.computer, place: .room, id: room.room)
        case let .fonso(fonso, _):
            hands.draft(fonso) ?? chats[fonso]
        case .other: nil
        }
    }

    // MARK: Time, places and connections

    private func wake(at moment: Int64?) {
        guard moment != alarm?.at else { return }
        alarm?.task.cancel()
        alarm = moment.map { moment in
            (moment, Task { [weak self, clock] in
                guard (try? await clock.sleep(until: moment)) != nil else { return }
                // iOS has stopped the app in between. What came for it meanwhile is handled first, because a tick ends what is overdue.
                if clock.now().steady - moment > 1_000, (try? await clock.sleep(until: clock.now().steady + 1_000)) == nil { return }
                guard !Task.isCancelled, let self else { return }
                alarm = nil
                tell(.tick)
            })
        }
    }

    private func findNewFonsos(_ rules: Rules) {
        guard let wanted = try? rules.fonsos() else { return }
        for fonso in wanted where places[fonso] == nil && searches[fonso] == nil { look(for: fonso) }
    }

    private func look(for fonso: String) {
        guard searches[fonso] == nil else { return searchesAgain.formUnion([fonso]) }
        searches[fonso] = Task { [weak self] in
            let place = await self?.hands.place(fonso)
            guard !Task.isCancelled, let self else { return }
            searches[fonso] = nil
            // It has perhaps moved while its place was looked up. By the old one a message could go to a computer that it has left.
            guard searchesAgain.remove(fonso) == nil else { return look(for: fonso) }
            guard let place, places[fonso] != place else { return }
            places[fonso] = place
            if case let .at(chat) = place { chats[fonso] = .init(computer: chat.computer, place: .chat, id: chat.session) }
            tell(.fonso(id: fonso, place: place))
        }
    }

    /// A computer that something can go to now gets its connection, if it has none.
    private func connect() {
        guard case let .running(rules) = stage, let left = try? rules.leftToSend() else { return }
        for wait in left.computers where wait.after == 0 { computers.reach(wait.computer) }
    }

    /// Whether something can go within the half minute that iOS gives behind the front.
    private var canGoSoon: Bool {
        guard case let .running(rules) = stage, let left = try? rules.leftToSend() else { return false }
        return !left.fonsos.isEmpty || left.computers.contains { $0.after < 20_000 }
    }

    private func letGoOfBackground() {
        background?.end()
        background = nil
    }
}

/// The two clocks of the rules for sending.
struct SendingClock: Sendable {
    private static let start = ContinuousClock.now

    /// Milliseconds on a clock that also runs while the phone sleeps.
    var steady: @Sendable () -> Int64 = { Int64((ContinuousClock.now - start) / .milliseconds(1)) }
    var real: @Sendable () -> Date = { Date() }
    var wait: @Sendable (_ milliseconds: Int64) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }

    func now() -> SendingRules.Now { .init(steady: steady(), real: Int64(real().timeIntervalSince1970 * 1000)) }

    func sleep(until moment: Int64) async throws {
        let left = moment - steady()
        if left > 0 { try await wait(left) }
        try Task.checkCancellation()
    }
}

private extension SendingRules.Standing {
    init(_ standing: SendingComputers.Standing) {
        self = switch standing {
        case let .here(session):
            .here(session: session.serial, wakesSleeping: session.wakesSleeping, maxBytes: session.pieceBytes.map(UInt64.init),
                  photos: session.photos.map {
                      switch $0 {
                      case .asText: .asText
                      case let .pieces(maxBytes): .pieces(maxBytes: UInt64(maxBytes))
                      }
                  })
        case .away: .away
        case .notPaired: .notPaired
        }
    }
}

private extension SendingRules.Outcome {
    init(_ end: CallEnd) {
        self = switch end {
        case let .answered(body): .answered(body: body)
        case let .refused(code, detail, _): .refused(code: code, detail: detail.flatMap { try? JSONEncoder().encode($0) })
        case let .didNotRun(why): .didNotRun(why: why.said)
        case .unknown: .unknown
        case .leftOut: .leftOut
        }
    }
}

private extension CallEnd.NotRun {
    var said: SendingRules.NotRun {
        switch self {
        case .noConnection: .noConnection
        case .notReady: .notReady
        case .restoring: .restoring
        case .tooLarge: .tooLarge
        case .notOffered: .notOffered
        }
    }
}

private extension SendingRules.File {
    init(_ file: WrittenStore.File) {
        self.init(id: file.id, storedAs: file.storedAs, name: file.name, mime: file.mime, size: UInt64(file.size), sha256: file.sha256,
                  longSide: file.longSide.map(UInt64.init))
    }
}

private extension WrittenStore.NewFile {
    /// One whose bytes are in the store's folder already.
    init(_ file: SendingRules.File) {
        self.init(id: file.id, bytes: .stored(file.storedAs), name: file.name, mime: file.mime, size: Int(file.size), sha256: file.sha256,
                  longSide: file.longSide.map(Int.init))
    }
}
