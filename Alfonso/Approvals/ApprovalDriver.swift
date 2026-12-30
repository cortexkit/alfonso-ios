import Foundation
import SignedKit
import Synchronization

/// Runs the shared rules of an approval page (the crate `phone-approval` of `alfonso-rules`) for this app. It tells them what has happened,
/// does what they ask for, and hands on the page to draw.
///
/// It decides nothing about a request. What a tap allows, what is signed, what an answer meant and when a request is over stands in the rules,
/// once for all apps. Whoever adds a kind of request changes nothing here.
///
/// There's one for the whole app and not one per page: an answer goes on when its page is closed, and is still under way when the page is
/// opened again.
actor ApprovalDriver {
    typealias Rules = ApprovalMachine

    /// What stands on the screen now.
    struct Showing: Sendable {
        /// The request that the app has opened, also after the rules have changed over to a newer one. It tells a page that was still on its way
        /// when the app opened another request.
        var opened: Card?
        /// Nil while no request is open, and for one that the rules couldn't go on with.
        var page: Rules.Page?
        /// What this app says on that page.
        var words: ApprovalWords.Page?
        /// The text that has to be read before a yes, as long as the page names it. It's only ever in memory.
        var text: ReadableText?
        /// The rules have failed on this request, so nothing can be answered here.
        var isBroken = false
        var needsStanding: String?
    }

    /// It has the rules' own form of a private value, so neither a log nor a debugger's dump can show the text.
    struct ReadableText: ApprovalPayload {
        let number: UInt64
        let paragraphs: [Rules.Paragraph]
    }

    /// The newest page. It has one reader. A page that nobody has drawn before the next one comes is left out.
    nonisolated let showings: AsyncStream<Showing>
    private let shown: AsyncStream<Showing>.Continuation
    private var showing = Showing()

    /// The result of a call belongs to the rules that asked for it. After a fault, new rules take their place and number their calls from the
    /// beginning again, so a late result of the old ones would pass for one of theirs.
    private enum Item: Sendable {
        case happened(Rules.Event, asker: Int?)
        case knows(Rules.App)
        #if DEBUG
        case barrier(CheckedContinuation<Void, Never>)
        case fault
        #endif
    }

    private let inbox: AsyncStream<Item>
    private let items: AsyncStream<Item>.Continuation
    private let hands: any ApprovalHands

    private var rules: LockedRules?
    private var starts = 0
    /// What was said before a request was opened and still counts, for the rules that take the place of broken ones.
    private var isInFront = true
    private var proofs: [String: Rules.AppProof] = [:]
    private var standings: [String: ApprovalStanding.Standing] = [:]
    private var app: Rules.App?
    private var opened: Card?
    /// The requests that the rules have failed on. They aren't tried again before the app's next start.
    private var broken = Set<Card>()
    /// The requests with an answer that has no end yet, by the answer's number.
    private var answering: [UInt64: Card] = [:]

    private var prompts: [Prompt: (task: Task<Void, Never>, began: Int64)] = [:]
    /// When the prompt began that the person has passed last.
    private var checkBegan: Int64?
    private var wakesAt: Int64?
    private var alarm: Task<Void, Never>?
    private var signer: (about: Signs, for: Rules.SignsFor, news: Task<Void, Never>, isKnown: Bool)?
    /// The entries of recovery keys that have an end and couldn't be deleted yet.
    private var toForget: [Rules.TransferAttempt] = []
    /// How each yes stands that a vault hears first. A page that is opened has to know, or it would offer a no that takes nothing back.
    private var atVaults: [Card: Rules.VaultNews] = [:]

    /// One request of one computer.
    struct Card: Hashable, Sendable { let computer: String, id: String }

    private enum Prompt: Hashable { case check(UInt64), signature(UInt64) }

    /// Whose word counts for a signature, in a form that can be compared.
    private struct Signs: Equatable {
        let computer: String, vaultFirst: Bool, vault: String?, cardChecksToo: Bool, namesThePairing: Bool, couldTakeATap: Bool

        init(_ about: Rules.SignsFor, couldTakeATap: Bool) {
            self.couldTakeATap = couldTakeATap
            (computer, cardChecksToo, namesThePairing) = (about.computer, about.cardChecksToo, about.namesThePairing)
            (vaultFirst, vault) = (about.vault != nil, about.vault?.vault)
        }
    }

    init(hands: any ApprovalHands) {
        self.hands = hands
        (inbox, items) = AsyncStream.makeStream()
        (showings, shown) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Says that something has happened. Everything is taken in this order, each with the time at which it's taken.
    nonisolated func tell(_ event: Rules.Event) { items.yield(.happened(event, asker: nil)) }

    /// Says what the names of the person's Fonsos, computers and projects are, and how this device checks the person.
    nonisolated func tell(_ app: Rules.App) { items.yield(.knows(app)) }

    #if DEBUG
    /// Returns after the rules have processed the events already in the queue.
    nonisolated func finishReadingForTest() async {
        await withCheckedContinuation { _ = items.yield(.barrier($0)) }
    }

    /// The rules fail on the open request.
    nonisolated func failForTest() { items.yield(.fault) }
    #endif

    private nonisolated func end(_ event: Rules.Event, for asker: Int) { items.yield(.happened(event, asker: asker)) }

    /// Works until the calling task ends, which is the app's.
    func run() async {
        for await item in inbox {
            if Task.isCancelled { return }
            switch item {
            case let .happened(event, asker): if asker == nil || asker == starts { take(event, endsACall: asker != nil) }
            case let .knows(app): know(app)
            #if DEBUG
            case let .barrier(done): done.resume()
            case .fault: failed(.panicked)
            #endif
            }
        }
    }

    // MARK: One event

    private func take(_ happened: Rules.Event, endsACall: Bool) {
        var event = happened
        switch event {
        case let .open(opening):
            opened = Card(computer: opening.computer, id: opening.id)
            showing.opened = opened
        case .close: (opened, showing.opened) = (nil, nil)
        case let .inFront(value): isInFront = value
        case let .appProof(computer, proof): proofs[computer] = proof
        case let .standing(computer, standing): standings[computer] = standing == .notKnown ? nil : standing
        case let .checked(number, _, _): promptEnded(.check(number), isThePerson: event.isThePerson)
        case let .signed(id, _, _): promptEnded(.signature(id), isThePerson: event.isThePerson)
        case let .answered(number, _): answering[number] = nil
        case let .handed(number, _): answering[number] = nil
        case let .vault(news): atVaults[Card(computer: news.computer, id: news.id)] = news
        default: break
        }
        let isBroken = opened.map(broken.contains) ?? false
        if isBroken {
            show(Showing(opened: showing.opened, isBroken: true))
            // The rules have no page for this request. But an answer to another one can still be on its way with them, and without its end they
            // would wait for it as long as the app runs.
            guard rules != nil else { return }
            if case .open = event { event = .close } else if !endsACall, !event.isForAllRequests { return }
        }
        let reply: Rules.Reply
        do throws(Rules.Failure) {
            guard let ready = try startedRules() else { return show(Showing(opened: showing.opened, isBroken: opened != nil)) }
            reply = try ready.handle(event, now: hands.now())
        }
        catch {
            // A request that can't even be opened has no page of its own to go on with.
            if case .open = event, let opened { broken.insert(opened) }
            return failed(error)
        }
        // The rules change over to another request by themselves when a newer one takes the place of this one.
        if let card = reply.open { opened = Card(computer: card.computer, id: card.id) }
        toForget += reply.settledTransfers
        // Before a new entry is written for the same request.
        toForget.removeAll { (try? hands.forget($0)) != nil }
        for action in reply.actions { perform(action, for: opened, isThePerson: event.isThePerson) }
        wake(at: reply.wakeAt)
        followSigner(reply)
        if isBroken { return }
        if !reply.isSamePage { (showing.page, showing.words) = (reply.page, reply.words) }
        showing.needsStanding = reply.needsStanding
        if showing.text?.number != showing.page?.text?.numberHere { showing.text = nil }
        showing.isBroken = false
        show(showing)
    }

    private func promptEnded(_ prompt: Prompt, isThePerson: Bool) {
        guard let began = prompts.removeValue(forKey: prompt)?.began, isThePerson else { return }
        checkBegan = began
    }

    private func know(_ app: Rules.App) {
        guard self.app != app else { return }
        self.app = app
        guard let rules else { return }
        do throws(Rules.Failure) { showing.words = try rules.know(app) } catch { return failed(error) }
        if showing.page != nil { show(showing) }
    }

    private func show(_ now: Showing) {
        showing = now
        shown.yield(now)
    }

    /// The rules of one request have ended in a fault. The page says that it has to be answered on the computer, and the next request gets
    /// new rules. An answer that still waits for its computer doesn't leave any more. One that has left arrives or not as before; the new rules
    /// know nothing of it and would offer a second one, so its request isn't opened here again either.
    private func failed(_ failure: Rules.Failure) {
        hands.note(failure)
        // Something that this app has written wrongly changes nothing in the rules, so they go on.
        if case .badRequest = failure {
            if let opened, broken.contains(opened) { show(Showing(opened: showing.opened, isBroken: true)) }
            return
        }
        rules?.end()
        rules = nil
        broken.formUnion(answering.values)
        answering = [:]
        for prompt in prompts.values { prompt.task.cancel() }
        prompts = [:]
        wake(at: nil)
        signer?.news.cancel()
        signer = nil
        guard let opened else { return show(Showing()) }
        broken.insert(opened)
        show(Showing(opened: showing.opened, isBroken: true))
    }

    /// Nil while this phone can't say to which recovery keys it has said yes. Nothing is answered here then, whatever it's about, and the next
    /// event tries again.
    private func startedRules() throws(Rules.Failure) -> LockedRules? {
        if let rules { return rules }
        guard let transfers = try? hands.unsettledRecoveryKeys() else { return nil }
        let now = hands.now()
        let started = LockedRules(try Rules(now: now, transfers: transfers))
        if let app { _ = try started.know(app) }
        if !isInFront { _ = try started.handle(.inFront(isInFront: false), now: now) }
        for (computer, proof) in proofs { _ = try started.handle(.appProof(computer: computer, proof: proof), now: now) }
        for (computer, standing) in standings { _ = try started.handle(.standing(computer: computer, standing: standing), now: now) }
        for news in atVaults.values { _ = try started.handle(.vault(news), now: now) }
        rules = started
        starts += 1
        return started
    }

    // MARK: What the rules ask for

    /// `isThePerson` says that the person's check or signature has just led to this.
    private func perform(_ action: Rules.Action, for card: Card?, isThePerson: Bool) {
        let hands = hands, asker = starts, computer = card?.computer
        switch action {
        case let .read(number, call):
            Task { end(.read(number: number, end: await hands.read(call)), for: asker) }
        case let .openText(number, call):
            Task { end(.textCame(number: number, end: await hands.openText(call)), for: asker) }
        case let .showText(number, paragraphs):
            showing.text = ReadableText(number: number, paragraphs: paragraphs)
        case let .check(number, words):
            prompts[.check(number)] = (Task {
                let said = await hands.check(saying: words)
                end(.checked(number: number, end: said.checked, at: said.at), for: asker)
            }, hands.now().steady)
        case let .endCheck(number):
            prompts.removeValue(forKey: .check(number))?.task.cancel()
        case let .sign(id, words, bytes):
            let about = signer?.for
            prompts[.signature(id)] = (Task {
                guard let about else { return end(.signed(id: id, end: .keyGone, at: hands.now().steady), for: asker) }
                guard let words else { return end(.signed(id: id, end: .notPossible(why: .other), at: hands.now().steady), for: asker) }
                let said = await hands.sign(bytes, saying: words, for: about)
                end(.signed(id: id, end: said.end, at: said.at), for: asker)
            }, hands.now().steady)
        case let .signByTap(id, key, bytes):
            prompts[.signature(id)] = (Task {
                let end = await hands.signByTap(bytes, with: key)
                self.end(.signed(id: id, end: end, at: hands.now().steady), for: asker)
            }, hands.now().steady)
        case let .endSign(id):
            prompts.removeValue(forKey: .signature(id))?.task.cancel()
        case let .introduce(id, key, statement, signature):
            // It holds for every computer, whatever becomes of this request, so nothing takes it back.
            Task {
                let taken = await hands.introduce(key, statement: statement, signature: signature, to: computer)
                end(.introduced(id: id, end: taken ? .taken : .notTaken), for: asker)
            }
        case let .seal(version, publicKey, info, maxBytes):
            Task { end(.sealed(version: version, sealed: await hands.seal(to: publicKey, info: info, maxBytes: Int(clamping: maxBytes))), for: asker) }
        case let .toTheVault(number, computer, id, round, vault, call, params, requests, allOrNothing, answer, tapped, until):
            answering[number] = card
            // The signature was given for the one who held the phone. Once it was locked, that can be somebody else.
            guard !hands.wasLocked(since: checkBegan ?? hands.now().steady) else { return end(.handed(number: number, end: .notSent), for: asker) }
            hands.bringToAVault(.init(card: .init(computer: computer, id: id, round: round), vault: vault, call: call, params: params, requests: requests,
                                      allOrNothing: allOrNothing, answer: answer, tapped: tapped, until: until)) { [self] end in
                self.end(.handed(number: number, end: end), for: asker)
            }
        case let .note(note):
            hands.note(note)
        case let .answer(number, call, until, _, sealedAfterCheck, transfer):
            answering[number] = card
            if let transfer {
                toForget.removeAll { ($0.computer, $0.id) == (transfer.computer, transfer.id) }
                // Whatever becomes of the answer, this phone has to know afterwards that it said yes.
                guard (try? hands.keep(transfer)) != nil else { return end(.answered(number: number, end: .notSent), for: asker) }
            }
            // The check says who holds the phone. Once it was locked, that can be somebody else. The phone never stays locked behind a check
            // that was passed, so the time counts from the beginning of the check, and none is missed while the app didn't run.
            let rules = rules, begun = checkBegan ?? hands.now().steady, isChecked = isThePerson || sealedAfterCheck || transfer != nil
            let mayLeave: @Sendable () -> Bool = {
                let now = hands.now().steady
                return now < until && !(isChecked && hands.wasLocked(since: begun)) && (try? rules?.mayLeave(answer: number, at: now)) == true
            }
            Task { end(.answered(number: number, end: await hands.answer(call, mayLeave: mayLeave)), for: asker) }
        }
    }

    // MARK: The time

    private func wake(at moment: Int64?) {
        guard moment != wakesAt else { return }
        alarm?.cancel()
        wakesAt = moment
        guard let moment else { return alarm = nil }
        let hands = hands
        alarm = Task {
            while !Task.isCancelled {
                let left = moment - hands.now().steady
                guard left > 0 else { return tell(.tick) }
                try? await hands.sleep(.milliseconds(left))
            }
        }
    }

    // MARK: Who signs

    /// Keeps the rules told whether this phone may sign for the open request. They ask anew when they've forgotten it.
    private func followSigner(_ reply: Rules.Reply) {
        guard let about = reply.signsFor else {
            signer?.news.cancel()
            signer = nil
            return
        }
        let wanted = Signs(about, couldTakeATap: reply.couldTakeATap)
        if let signer, signer.about == wanted, reply.knowsWhoSigns || !signer.isKnown {
            self.signer?.isKnown = reply.knowsWhoSigns
            return
        }
        signer?.news.cancel()
        let news = hands.signing(for: about, couldTakeATap: reply.couldTakeATap), asker = starts
        signer = (wanted, about, Task { for await state in news { end(.signing(state), for: asker) } }, false)
    }
}

private extension ApprovalMachine.Event {
    /// The device has just said that it's the person, by a check or by a signature that needs one.
    var isThePerson: Bool {
        switch self {
        case .checked(_, .verified, _), .signed(_, .signature, _): true
        default: false
        }
    }

    /// It says something that isn't about the open request, or that it's gone.
    var isForAllRequests: Bool {
        switch self {
        case .close, .inFront, .appProof, .standing, .vault, .tick: true
        default: false
        }
    }
}

private extension ApprovalMachine.ToRead {
    var numberHere: UInt64? {
        if case let .here(number, _) = `is` { number } else { nil }
    }
}

/// The rules' handle. An answer that is about to leave asks it on another thread than the driver's.
private final class LockedRules: Sendable {
    private let rules: Synchronization.Mutex<ApprovalMachine>
    private let isOver = Atomic(false)

    init(_ rules: sending ApprovalMachine) { self.rules = Synchronization.Mutex(rules) }

    /// Nobody tells these rules anything from now on, so they can't say any more whether an answer may leave.
    func end() { isOver.store(true, ordering: .sequentiallyConsistent) }

    func handle(_ event: ApprovalMachine.Event, now: ApprovalMachine.Now) throws(ApprovalMachine.Failure) -> ApprovalMachine.Reply {
        try rules.withLock { rules throws(ApprovalMachine.Failure) in try rules.handle(event, now: now) }
    }

    func know(_ app: ApprovalMachine.App) throws(ApprovalMachine.Failure) -> ApprovalWords.Page? {
        try rules.withLock { rules throws(ApprovalMachine.Failure) in try rules.know(app) }
    }

    func mayLeave(answer: UInt64, at steady: Int64) throws(ApprovalMachine.Failure) -> Bool {
        if isOver.load(ordering: .sequentiallyConsistent) { return false }
        return try rules.withLock { rules throws(ApprovalMachine.Failure) in try rules.mayLeave(answer: answer, at: steady) }
    }
}
