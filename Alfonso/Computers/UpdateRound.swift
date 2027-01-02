import Foundation
import Observation
import SignedKit

/// Updates several computers one after the other, with one confirmation.
///
/// The shared rules (`AllComputers`) remember who was confirmed and who was told to start. They say from the computers' own answers how far each
/// one is and what comes next. This class signs, sends, asks the computers and stores what the rules remember, and decides nothing about them.
/// It belongs to the account's `ComputerVersions` and goes on when the sheet is closed, but never starts anything while the app isn't in front.
@MainActor @Observable
final class UpdateRound {
    enum Signed: Equatable {
        case signature(Data), cancelled, impossible
    }

    struct Hands {
        /// The fingerprint by which the computers know this phone.
        var me: @MainActor () async -> String?
        /// The pairing under which a computer holds this phone's confirmation key.
        var pairing: @MainActor (_ computer: String) -> String?
        /// Whether that key counts there. It's observed.
        var countsThere: @MainActor (_ computer: String) -> AllComputers.CountsThere
        /// Whether that has to be known at the moment, because a page or a round needs it.
        var wantStandings: @MainActor (Bool) -> Void
        var sign: @MainActor (_ statement: Data, _ reason: String) async -> Signed
    }

    enum Problem {
        case notSigned, notSaved
    }

    private enum Phase {
        case idle
        case signing(RevocableLease)
        case delivering(Delivery)
    }

    /// The way of one confirmation to its computers. An answer to an earlier one never counts for it.
    @MainActor
    private final class Delivery {
        let permit: RevocableLease
        let began: Int64
        /// Those that haven't answered yet.
        var open: Set<String>
        /// Those that have, with the number of the last question before that. Only an answer to a later question shows that it keeps the
        /// confirmation.
        var answered: [String: UInt64] = [:]
        /// The codes with which some have refused it.
        var refused: [String: String] = [:]
        var tasks: [Task<Void, Never>] = []

        init(permit: RevocableLease, open: Set<String>, began: Int64) { (self.permit, self.open, self.began) = (permit, open, began) }

        func end() {
            permit.revoke()
            for task in tasks { task.cancel() }
        }
    }

    /// A confirmation as it was signed, for a computer that asks its person first whether this phone may update it. It's only in memory: once the
    /// app has ended, the person confirms again.
    @MainActor
    private final class Signature {
        let step: ComputerUpdateStep
        let made: Int64
        /// When the computer was last given it.
        var handedIn: Int64
        var task: Task<Void, Never>?

        init(step: ComputerUpdateStep, made: Int64) { (self.step, self.made, handedIn) = (step, made, made) }
    }

    /// For so long the round waits until every computer has the confirmation. Then it begins without the others.
    private static let firstAnswers: Int64 = 30_000
    private static let pace: Int64 = 5_000
    /// A computer that says nothing about its start gets the same one again, but not at once.
    private static let untilSameStart: Int64 = 10_000
    private static let untilHandedInAgain: Int64 = 10_000
    /// After that no computer takes a signature any more.
    private static let signatureHolds: Int64 = 600_000

    /// The ticks, as long as the sheet asks for them.
    private(set) var window: AllComputers.UpdateWindow?
    /// Where the round stands. It stays after the round is over, until its page has closed.
    private(set) var stand: AllComputers.RoundStand?
    private(set) var problem: Problem?
    private var phase = Phase.idle

    @ObservationIgnored private weak var versions: ComputerVersions?
    @ObservationIgnored let hands: Hands
    @ObservationIgnored private let clock: SendingClock
    @ObservationIgnored private let visit = UUID()
    @ObservationIgnored private var ticked: [String]?
    @ObservationIgnored private var signing: Task<Void, Never>?
    /// Reads whether the app ended in the middle of a round.
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var isLoaded = false

    /// What the rules remember of the round. Nil if there's none, or if it's over.
    @ObservationIgnored private var memory: String?
    /// Ends with the round, so that nothing of it goes out or counts any more.
    @ObservationIgnored private var permit = RevocableLease()
    /// The last question whose answer the rules know about, or that was asked before a start ended. An answer to a later one is news for them.
    @ObservationIgnored private var heard: [String: UInt64] = [:]
    @ObservationIgnored private var signatures: [String: Signature] = [:]
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var lastStart: (id: String, ended: Int64)?
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var toldPages = false
    @ObservationIgnored private var isUnsaved = false

    init(versions: ComputerVersions, hands: Hands, clock: SendingClock) {
        self.versions = versions
        self.hands = hands
        self.clock = clock
    }

    isolated deinit { endWork() }

    /// From the press until the round goes on with it.
    var isConfirming: Bool { if case .idle = phase { false } else { true } }

    /// Whether the person can choose computers now: if there's no round, or if nothing in it can go on without them. Computers that are chosen
    /// then join the round.
    var takesTicks: Bool {
        isLoaded && !isConfirming && takesMore(stand)
    }

    private func takesMore(_ stand: AllComputers.RoundStand?) -> Bool {
        switch stand?.next {
        case nil: memory == nil
        case .done?, .over?, .askAgain?, .askToGoOn?: true
        case .start?, .wait?, .other?: false
        }
    }

    // MARK: The ticks

    func open() {
        guard takesTicks else { return }
        forgetIfOver()
        problem = nil
        ticked = if case .askAgain(let ids, _)? = stand?.next { ids } else { nil }
        readWindow()
    }

    func close() {
        guard !isConfirming else { return }
        closeWindow()
    }

    private func closeWindow() {
        window = nil
        ticked = nil
    }

    func toggle(_ id: String) {
        guard !isConfirming, let window else { return }
        var ids = window.rows.filter(\.isTicked).map(\.id)
        if let at = ids.firstIndex(of: id) { ids.remove(at: at) } else { ids.append(id) }
        ticked = ids
        readWindow()
    }

    private func readWindow() {
        guard let versions else { return }
        let next = try? versions.rules.window(languages: versions.languages, computers: versions.facts(forRound: false), ticked: ticked)
        if window != next { window = next }
        // What the person sees ticked at first stays. A computer that can be updated only a moment later isn't ticked by itself under their finger.
        let shown = next?.rows.filter(\.isTicked).map(\.id) ?? []
        if ticked == nil, !shown.isEmpty { ticked = shown }
    }

    // MARK: The confirmation

    /// `drawn` is what the person saw when they pressed. If a computer has other updates by now, the sheet only shows them.
    func confirm(_ drawn: AllComputers.UpdateWindow) {
        guard takesTicks, window != nil else { return }
        readWindow()
        guard window == drawn, let button = drawn.button else { return }
        let chosen = drawn.rows.filter(\.isTicked)
        let computers = chosen.compactMap { row -> AllComputers.ConsentRow? in
            guard let plan = row.planDigest, let pairing = hands.pairing(row.id) else { return nil }
            return .init(id: row.id, pairingID: pairing, planDigest: plan)
        }
        guard !computers.isEmpty, computers.count == chosen.count else { return }
        forgetIfOver()
        let permit = RevocableLease(), reason = CauseText().string(button)
        problem = nil
        phase = .signing(permit)
        signing = Task { [weak self] in await self?.sign(computers, reason: reason, permit: permit) }
        factsChanged()
    }

    private func sign(_ computers: [AllComputers.ConsentRow], reason: String, permit: RevocableLease) async {
        let me = await hands.me()
        guard permit.isLive, let versions else { return }
        let issuedAt = clock.now().real
        guard let me, let statement = try? versions.rules.consent(deviceFingerprint: me, issuedAtMs: UInt64(clamping: issuedAt), computers: computers),
              let bytes = WanMaterial.dataFromBase64URL(statement) else { return notConfirmed(.notSigned) }
        let signed = await hands.sign(bytes, reason)
        guard permit.isLive else { return }
        guard case .signature(let signature) = signed else { return notConfirmed(signed == .cancelled ? nil : .notSigned) }
        // First the phone keeps it, then the computers get it. So there's never a confirmation out there of which this phone knows nothing.
        let confirmed = computers.map { AllComputers.Planned(id: $0.id, planDigest: $0.planDigest) }
        let step = AllComputers.RoundStep.confirm(me: me, issuedAtMs: issuedAt, computers: confirmed)
        var saved: String?
        while true {
            // The check and the storing took their time, and a computer of this round may have gone on meanwhile. Then nothing joins it, and the
            // page shows how it stands.
            factsChanged()
            guard takesMore(stand) else {
                if saved != nil { save() }
                return notConfirmed(nil)
            }
            forgetIfOver()
            guard let next = try? versions.rules.roundWould(step) else { return notConfirmed(.notSaved) }
            if next == saved { break }
            let isSaved = await save(next)
            guard permit.isLive else { return }
            guard isSaved else { return notConfirmed(.notSaved) }
            saved = next
        }
        guard let next = try? versions.rules.roundStep(step) else { return notConfirmed(.notSaved) }
        if memory == nil { self.permit = RevocableLease() }
        memory = next
        deliver(.init(permit: permit, open: Set(computers.map(\.id)), began: clock.steady()), computers,
                statement: statement, signature: WanMaterial.base64URL(signature))
    }

    private func notConfirmed(_ problem: Problem?) {
        phase = .idle
        self.problem = problem
        factsChanged()
    }

    private func deliver(_ delivery: Delivery, _ computers: [AllComputers.ConsentRow], statement: String, signature: String) {
        phase = .delivering(delivery)
        delivery.tasks = computers.map { one in
            let step = ComputerUpdateStep.accept(plan: one.planDigest, statement: statement, signature: signature)
            forgetSignature(one.id)
            signatures[one.id] = .init(step: step, made: delivery.began)
            return Task { [weak self] in await self?.deliver(step, to: one.id, delivery) }
        }
    }

    private func deliver(_ step: ComputerUpdateStep, to id: String, _ delivery: Delivery) async {
        let permit = delivery.permit
        while permit.isLive, let versions {
            let reply = await versions.send(step, to: id) { permit.isLive }
            guard permit.isLive else { return }
            if reply != .noAnswer {
                delivery.open.remove(id)
                delivery.answered[id] = versions.askedSoFar
                if case .refused(let code) = reply { delivery.refused[id] = code }
                signatures[id]?.handedIn = clock.steady()
                versions.readAnew(id)
                return factsChanged()
            }
            do { try await clock.wait(2_000) } catch { return }
        }
    }

    /// The rules take a computer that doesn't show the confirmation yet for one that has dropped it. So the round goes on when all have
    /// answered, or without those that don't answer.
    private func goOnIfAnswered() {
        guard case .delivering(let delivery) = phase, let versions else { return }
        let haveAnswered = delivery.open.isEmpty && delivery.answered.allSatisfy { versions.hasAnswered($0.key, after: $0.value) }
        guard haveAnswered || clock.steady() - delivery.began > Self.firstAnswers else { return }
        delivery.end()
        phase = .idle
        closeWindow()
        for (id, code) in delivery.refused { remember(.acceptRefused(id: id, code: code)) }
    }

    // MARK: The round

    private func take(_ memory: String) {
        guard let versions, (try? versions.rules.roundTake(memory)) == true else { return end() }
        if self.memory == nil { permit = RevocableLease() }
        self.memory = memory
    }

    private func remember(_ step: AllComputers.RoundStep) {
        guard memory != nil, let next = try? versions?.rules.roundStep(step), next != memory else { return }
        memory = next
        save()
    }

    /// Something about the computers has changed: an answer, a connection, or only the time.
    func factsChanged() {
        if window != nil, !isConfirming { readWindow() }
        goOnIfAnswered()
        for line in stand?.lines ?? [] {
            guard let answered = versions?.answered(line.id), answered > heard[line.id] ?? 0 else { continue }
            heard[line.id] = answered
            remember(.readAnew(id: line.id))
        }
        // While a confirmation is on its way, its computers don't show yet that they keep it. Until then the lines stay as they were.
        let isOnItsWay = if case .delivering = phase { true } else { false }
        let next = isOnItsWay ? stand : standing()
        if stand != next { stand = next }
        // The lines stay as long as the page shows them, but nothing of this round begins any more, and the rules aren't asked about it again:
        // a computer that is paired once more would seem to go on with it.
        if next?.next == .over, memory != nil, !isOnItsWay {
            permit.revoke()
            starting?.cancel()
            (memory, starting) = (nil, nil)
            forgetSignatures()
            try? versions?.rules.roundEnd()
            save()
        }
        // The ticks would hide that a computer has begun.
        if window != nil, !isConfirming, !takesTicks { closeWindow() }
        keepAsking()
        tellPages()
        handInAgain()
        if starting == nil, let id = due(next) { start(id) }
    }

    /// A computer that asks its person first takes the same confirmation once they have allowed this phone there. Nobody waits for it.
    private func handInAgain() {
        for (id, one) in signatures where clock.steady() - one.made >= Self.signatureHolds { forgetSignature(id) }
        guard memory != nil, !isConfirming, versions?.isInFront == true else { return }
        let permit = self.permit
        for line in stand?.lines ?? [] where line.state == .allowThere {
            guard let one = signatures[line.id], one.task == nil, clock.steady() - one.handedIn >= Self.untilHandedInAgain else { continue }
            one.task = Task { [weak self, weak one] in
                guard let versions = self?.versions, let step = one?.step else { return }
                let reply = await versions.send(step, to: line.id) { permit.isLive && !Task.isCancelled }
                guard let self, let one, permit.isLive, signatures[line.id] === one else { return }
                (one.task, one.handedIn) = (nil, clock.steady())
                if case .refused(let code) = reply { remember(.acceptRefused(id: line.id, code: code)) }
                if reply != .noAnswer { versions.readAnew(line.id) }
                factsChanged()
            }
        }
    }

    private func forgetSignature(_ id: String) { signatures.removeValue(forKey: id)?.task?.cancel() }
    private func forgetSignatures() { for id in signatures.keys { forgetSignature(id) } }

    /// The button that begins a round isn't there while the person can't choose anything.
    private func tellPages() {
        guard toldPages != takesTicks else { return }
        toldPages = takesTicks
        versions?.roundChanged()
    }

    private func standing() -> AllComputers.RoundStand? {
        guard let versions, memory != nil else { return stand }
        return try? versions.rules.roundStands(languages: versions.languages, known: versions.facts(forRound: true), nowMs: clock.now().real)
    }

    /// The computer that gets its start now.
    private func due(_ stand: AllComputers.RoundStand?) -> String? {
        guard memory != nil, !isConfirming, let versions, versions.isInFront, case .start(let id, _)? = stand?.next else { return nil }
        if let lastStart, lastStart.id == id, clock.steady() - lastStart.ended < Self.untilSameStart { return nil }
        return id
    }

    private func start(_ id: String) {
        let permit = self.permit
        starting = Task { [weak self] in
            await self?.sendStart(to: id, permit)
            guard let self, permit.isLive else { return }
            starting = nil
            factsChanged()
        }
    }

    private func sendStart(to id: String, _ permit: RevocableLease) async {
        // First the phone keeps that it was sent: if the app ends right after that, the next computer still waits for this one.
        var saved: String?
        while let next = try? versions?.rules.roundWould(.starts(id: id)), next != saved {
            let isSaved = await save(next)
            guard permit.isLive else { return }
            problem = isSaved ? nil : .notSaved
            guard isSaved else { return lastStart = (id, clock.steady()) }
            // The computers may have said something else while that was written.
            guard due(standing()) == id else { return save() }
            saved = next
        }
        guard let versions, case .start(_, let plan)? = standing()?.next else { return }
        remember(.starts(id: id))
        stand = standing()
        let reply = await versions.send(.start(plan: plan), to: id) { permit.isLive }
        guard permit.isLive else { return }
        heard[id] = versions.askedSoFar
        lastStart = (id, clock.steady())
        remember(.startEnded(id: id, end: reply.startEnd))
        versions.readAnew(id)
    }

    /// The person goes on without the computer about which the sheet asked. `drawn` is how the round stood there.
    func goOn(_ drawn: AllComputers.RoundStand) {
        guard case .askToGoOn(let about, _, _, _)? = stand?.next, stand?.next == drawn.next else { return }
        remember(.goesOn(id: about))
        factsChanged()
    }

    /// The computer that is being updated is the last one. `drawn` is how the round stood when the person pressed.
    func stopAfter(_ drawn: AllComputers.RoundStand) {
        guard !isConfirming, let stop = stand?.stop, stop == drawn.stop else { return }
        remember(.stopsAfter(id: stop.id))
        factsChanged()
    }

    /// The page with the lines has closed. A round that is over doesn't stand there the next time.
    func pageClosed() {
        close()
        if !isConfirming, stand?.isOver == true { end() }
    }

    /// What is confirmed after a round is over begins a new one.
    private func forgetIfOver() { if memory == nil, stand != nil { end() } }

    private func end() {
        permit.revoke()
        starting?.cancel()
        (memory, stand, starting, lastStart, problem) = (nil, nil, nil, nil, nil)
        forgetSignatures()
        heard = [:]
        try? versions?.rules.roundEnd()
        save()
        keepAsking()
        tellPages()
    }

    // MARK: Time and storage

    /// Reads once whether the app ended in the middle of a round. Without that, nobody is asked.
    func load() {
        guard loading == nil else { return }
        let clock = self.clock
        loading = Task { [weak self] in
            while let kept = await self?.versions?.keptRound(), !Task.isCancelled {
                guard kept == .unreadable else { return self?.loaded(kept) ?? () }
                // Nobody knows whether a computer was told to start, so nothing can be chosen until it can be read.
                do { try await clock.wait(Self.pace) } catch { return }
            }
        }
    }

    private func loaded(_ kept: UpdateRoundStore.Kept) {
        guard let versions else { return }
        isLoaded = true
        if case .round(let memory) = kept {
            // The first answer of each computer says what came of a start that was sent before.
            for id in versions.computers { heard[id] = versions.askedSoFar }
            take(memory)
        }
        factsChanged()
    }

    /// The phone asks the computers every few seconds as long as something can go on without the person, also when no page needs it.
    private func keepAsking() {
        let isNeeded = isConfirming || (memory != nil && stand?.isOver != true)
        guard isNeeded != (ticking != nil), let versions else { return }
        if !isNeeded {
            ticking?.cancel()
            ticking = nil
            return versions.leave(visit)
        }
        let clock = self.clock
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.wait(Self.pace) } catch { return }
                self?.tick()
            }
        }
        versions.appear(visit, updates: true)
    }

    private func tick() {
        guard let versions, versions.isInFront else { return }
        // The others follow once a minute, as on the page.
        for line in stand?.lines ?? [] where line.state.isAtWork || !versions.isCurrent(line.id) { versions.readAnew(line.id) }
        if isUnsaved { save() }
        factsChanged()
    }

    /// If it can't be stored now, `tick` tries again: the phone would otherwise forget after a restart what the person has decided here.
    private func save() { versions?.keepRound(memory) { [weak self] isStored in self?.isUnsaved = !isStored } }

    private func save(_ memory: String) async -> Bool {
        await withCheckedContinuation { saved in
            guard let versions else { return saved.resume(returning: false) }
            versions.keepRound(memory) { saved.resume(returning: $0) }
        }
    }

    /// The account is left.
    func stop() {
        endWork()
        (phase, memory, window, stand, ticking, problem) = (.idle, nil, nil, nil, nil, nil)
        heard = [:]
    }

    private func endWork() {
        permit.revoke()
        switch phase {
        case .idle: break
        case .signing(let permit): permit.revoke()
        case .delivering(let delivery): delivery.end()
        }
        for task in [loading, signing, starting, ticking] { task?.cancel() }
        forgetSignatures()
    }
}

extension ComputerUpdateReply {
    var startEnd: AllComputers.StartEnd {
        switch self {
        case .done: .accepted
        case .refused(let code): .refused(code: code)
        case .noAnswer: .lost
        }
    }
}

extension AllComputers.RoundStand {
    func refusal(of id: String) -> SharedSentence? { lines.first { $0.id == id }?.refusal }

    /// Nothing can go on any more, except that the person confirms something again.
    var isOver: Bool {
        switch next {
        case .over: true
        case .askAgain: lines.allSatisfy(\.state.isFinal)
        default: false
        }
    }
}

extension AllComputers.RunState {
    var isAtWork: Bool {
        switch self {
        case .starts, .working, .restarting, .busy: true
        default: false
        }
    }

    var isFinal: Bool {
        switch self {
        case .updated, .trouble, .nothingChanged, .notFinished, .notStarted: true
        default: false
        }
    }
}
