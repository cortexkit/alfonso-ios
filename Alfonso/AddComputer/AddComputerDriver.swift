import Foundation
import Observation
import SignedKit

/// What the shared rules for adding a computer ask the phone to do. Each answer goes back to them as it is.
@MainActor protocol AddComputerHands: AnyObject {
    func takeUp(digits: String) async -> AddPage.Found
    func exchange(_ code: AddExchange.Code) async -> AddPage.Exchanged
    /// All computers with which this phone is paired now.
    func computers() -> [AddPage.Computer]
    func prepare(request: String, far: Bool) async -> AddPage.Came
    func check(_ decision: AddPage.Decision) async -> AddPage.Checked
    /// Keeps the text and the signed bytes that belong to it, in one step.
    func store(request: String, text: String) async -> Bool
    func send(_ decision: AddPage.Decision) async -> AddPage.Came
    func receipt(request: String) async -> AddPage.Receipt
    func approve(request: String) async -> AddPage.Approved
    func handOut(request: String) async -> AddPage.Came
    func takeBack(request: String) async -> AddPage.TakenBack
    func standing(request: String) async -> AddPage.Standing
    func decline(request: String?) async -> AddPage.Came
    func takeIn(request: String) async
    func takeOut(request: String) async
    func forget(request: String) async
    /// The question for which the check began doesn't stand any more.
    func stopCheck()
    /// The person has closed the last page with its button.
    func wasRead()
    /// Nothing of it goes on, because this phone has left the account.
    func stop()
    /// The new computer.
    func computer(of request: String) -> RemoveComputerTarget?
    /// Known from the person's yes on, or from the notice about a computer that another device added.
    var request: String? { get }
    /// Something has to be signed, and nobody stands before the phone who could confirm it.
    var waitsForThePerson: Bool { get }
    /// After the person's yes it came to an end, and the computer isn't in this phone's list.
    var endsWithoutIt: Bool { get }
    /// Whether the page stands open, so that a check can't appear out of nowhere.
    var isOpen: () -> Bool { get set }
    /// How the new computer stands with the others and with this phone, as far as anybody has said it.
    func links(of request: String) -> [AddPage.Link]
    /// Something is known that nobody asked for at that moment.
    var onNews: (AddComputerNews) -> Void { get set }
}

enum AddComputerNews: Equatable {
    /// What ``AddComputerHands/computers()`` says.
    case computers
    /// What ``AddComputerHands/links(of:)`` says.
    case links(request: String)
    /// ``AddComputerHands/waitsForThePerson`` has become true.
    case waitsForThePerson
    /// The rules are done with it, or it has joined, and now ``AddComputers/followUp()`` has to see to the rest.
    case hasToBeFollowed
}

/// One new computer, from its code to its end. The shared rules say what stands on the page and what comes next, and this carries that out.
/// It goes on when the page is closed, so somebody has to keep it until ``onEnd``.
@MainActor @Observable final class AddComputerDriver {
    /// Where a button leads that leaves the page.
    enum Exit: Equatable {
        case close, openSettings, openComputers, signIn
        case openComputer(request: String), openRemoval(request: String)
        /// A pairing code of the kind that computers had before. It has a page of its own.
        case olderCode(String)
    }

    struct Time {
        /// Milliseconds on a clock that nobody can set and that goes on while the phone sleeps.
        var steady: @MainActor () -> UInt64 = { ChatListFeed.sleeplessClock() }
        var now: @MainActor () -> Date = { Date() }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0, clock: .continuous) }
    }

    private(set) var page: AddPage.Page
    /// Nothing is left to do, also in the background. A page that is still open goes on: its buttons work, and it hears news.
    private(set) var isOver = false
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var onExit: (Exit) -> Void = { _ in }
    /// It's over, and no page shows it any more.
    @ObservationIgnored var onEnd: () -> Void = {}
    /// Something has to be signed, and its page is closed.
    @ObservationIgnored var onPersonNeeded: () -> Void = {}
    @ObservationIgnored var onToFollow: () -> Void = {}
    /// The computer has joined meanwhile, so only the account can remove it now, and no page stands open that could lead there.
    @ObservationIgnored var onToRemove: (RemoveComputerTarget) -> Void = { _ in }
    @ObservationIgnored private let rules: AddPage
    @ObservationIgnored private let hands: any AddComputerHands
    @ObservationIgnored private let time: Time
    @ObservationIgnored private var waiting: [AddPage.Event] = []
    @ObservationIgnored private var isBusy = false
    private(set) var hasPage: Bool
    /// Without its page the bell has a card for it. Somebody may have put that away while it's still being taken back.
    private(set) var isShown = true
    /// The rules can't be asked any more.
    @ObservationIgnored private var isBroken = false
    /// The check for the question that stands there now. An earlier one can end after the next has begun.
    @ObservationIgnored private var checking: UInt64?
    @ObservationIgnored private var wake: (at: UInt64, task: Task<Void, Never>)?
    /// Changes to the phone's own list and files, one after the other.
    @ObservationIgnored private var own: Task<Void, Never>?

    init(_ what: AddPage.What, hands: any AddComputerHands, camera: Bool, tablet: Bool,
         hasPage: Bool = true, languages: [String] = Bundle.main.preferredLocalizations, time: Time = Time()) throws(SignedKit.Refusal) {
        rules = try AddPage(what, languages: languages, tablet: tablet, camera: camera, now: time.now())
        (self.hands, self.time, page) = (hands, time, rules.first.page)
        // What a restart interrupted goes on without one.
        self.hasPage = if case .kept = what { false } else { hasPage }
        hands.onNews = { [weak self] in self?.hear($0) }
        hands.isOpen = { [weak self] in self?.hasPage == true }
        setWake(rules.first.wakesAt)
    }

    deinit { wake?.task.cancel() }

    func typed(_ text: String) -> AddPage.Typed? { rules.typed(text) }

    func computer(of request: String) -> RemoveComputerTarget? { hands.computer(of: request) }

    var request: String? { hands.request }

    var waitsForThePerson: Bool { !isOver && hands.waitsForThePerson }

    /// The person pressed this button before the app ended.
    func goesOn(with press: AddPage.Page.Button.Press) {
        if let button = [page.main, page.second].compactMap({ $0 }).first(where: { $0.press == press && $0.works }) {
            hear(.pressed(button: button.number))
        }
    }

    /// A page shows it again. What waited for the person goes on at once.
    func opens() {
        guard !hasPage else { return }
        hasPage = true
        hear(.online)
    }

    func stop() {
        (isBroken, waiting) = (true, [])
        wake?.task.cancel()
        hands.stop()
    }

    func hear(_ event: AddPage.Event) {
        waiting.append(event)
        // An exit can close the page, and closing is an event, too.
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        while !waiting.isEmpty, !isBroken { take(waiting.removeFirst()) }
    }

    /// The person's own computers have changed, or one of them came or went.
    func computersChanged() { hear(.paired(computers: hands.computers())) }

    private func hear(_ news: AddComputerNews) {
        switch news {
        case .computers: computersChanged()
        case let .links(request): hear(.links(request: request, links: hands.links(of: request)))
        case .waitsForThePerson: if !hasPage { onPersonNeeded() }
        case .hasToBeFollowed: onToFollow()
        }
    }

    private func take(_ event: AddPage.Event) {
        guard let turn = try? rules.handle(event, at: time.steady(), now: time.now()) else {
            // Nothing is approved without the rules.
            (isBroken, isOver, waiting) = (true, true, [])
            wake?.task.cancel()
            onExit(.close)
            onEnd()
            return
        }
        switch event {
        case .closed:
            hasPage = false
            // Nobody can see any more what it's for.
            hands.stopCheck()
        case let .checked(number, _): if checking == number { checking = nil }
        default: break
        }
        (page, isOver, isShown) = (turn.page, turn.isOver, turn.isShown)
        if turn.isOver, turn.do.contains(.close) { hands.wasRead() }
        for order in turn.do { carryOut(order) }
        // The question can change while the check stands over it. That one was about something else then.
        if checking != nil, turn.page.main?.works == true {
            checking = nil
            hands.stopCheck()
        }
        onChange()
        setWake(turn.isOver ? nil : turn.wakesAt)
        // Somebody who closed the page early believes that the computer is added. If it isn't, the bell still has to say so.
        if isOver, !hasPage, !hands.endsWithoutIt { onEnd() }
    }

    // MARK: The orders

    private func carryOut(_ order: AddPage.Order) {
        switch order {
        case let .lookUp(number, digits): answer { .found(number: number, found: await $0.takeUp(digits: digits)) }
        case let .exchange(number, scanned, code):
            answer { hands in
                let exchanged = await hands.exchange(scanned ? .scanned(code) : .typed(code))
                // The new computer can be one that this phone has paired before. Only its first message says so.
                if case .met = exchanged { self.computersChanged() }
                return .exchanged(number: number, exchanged: exchanged)
            }
        case let .prepare(number, request, far): answer { .prepared(number: number, came: await $0.prepare(request: request, far: far)) }
        case let .check(number, decision):
            checking = number
            answer { hands in
                let checked = await hands.check(decision)
                // It can have failed because a computer isn't paired any more. The question then has to say so.
                if checked != .passed, self.checking == number { self.computersChanged() }
                return .checked(number: number, checked: checked)
            }
        case let .store(number, request, text): answer { .stored(number: number, stored: await $0.store(request: request, text: text)) }
        case let .send(number, decision): answer { .sent(number: number, came: await $0.send(decision)) }
        case let .awaitReceipt(number, request): answer { .receipt(number: number, receipt: await $0.receipt(request: request)) }
        case let .approve(number, request): answer { .approved(number: number, approved: await $0.approve(request: request)) }
        case let .handOut(number, request): answer { .handedOut(number: number, came: await $0.handOut(request: request)) }
        case let .takeBack(number, request): answer { .takenBack(number: number, taken: await $0.takeBack(request: request)) }
        case let .decline(number, request): answer { .declined(number: number, came: await $0.decline(request: request)) }
        case let .readAdds(number, request): answer { .standing(number: number, standing: await $0.standing(request: request)) }
        case let .takeIn(request): change { await $0.takeIn(request: request) }
        case let .takeOut(request): change { await $0.takeOut(request: request) }
        case let .forget(request): change { await $0.forget(request: request) }
        case .close: onExit(.close)
        case .openSettings: onExit(.openSettings)
        case .openComputers: onExit(.openComputers)
        case .signIn: onExit(.signIn)
        case let .pairInstead(code): onExit(.olderCode(code))
        case let .openComputer(request): onExit(.openComputer(request: request))
        case let .openRemoval(request):
            if !hasPage, let computer = hands.computer(of: request) { onToRemove(computer) } else { onExit(.openRemoval(request: request)) }
        }
    }

    private func answer(_ ask: @escaping @MainActor (any AddComputerHands) async -> AddPage.Event) {
        Task { [hands] in hear(await ask(hands)) }
    }

    private func change(_ edit: @escaping @MainActor (any AddComputerHands) async -> Void) {
        own = Task { [hands, own] in
            await own?.value
            await edit(hands)
        }
    }

    /// Lets a test wait until the changes to this phone's own list and files are done. The rules get no answer for those.
    func settleOwn() async { await own?.value }

    // MARK: The clock

    private func setWake(_ at: UInt64?) {
        guard wake?.at != at else { return }
        wake?.task.cancel()
        wake = at.map { at in
            (at, Task { [weak self, time] in
                // Never at once: rules that name a moment in the past again would otherwise keep the phone busy.
                let left = max(at &- min(at, time.steady()), 50)
                do {
                    try await time.sleep(.milliseconds(left))
                    // After the phone has slept, the answers that came meanwhile count before the time that has run out.
                    if time.steady() > at + 1_000 { try await time.sleep(.seconds(2)) }
                } catch { return }
                self?.wakes()
            })
        }
    }

    private func wakes() {
        // The rules can name the same moment again.
        wake = nil
        hear(.woke)
    }
}
