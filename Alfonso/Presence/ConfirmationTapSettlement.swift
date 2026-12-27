import Foundation

/// What happens to a verified tap on a waiting-confirmation alert while the
/// live watch hasn't delivered the matching request.
///
/// The tap is held in memory only, never past its expiry. Only a request
/// delivered by the tapped computer's live watch with the same reference and
/// expiry can open a confirmation (`OperatorPresenceService` decides that);
/// this type never creates, answers or unlocks anything. Only newer computers
/// mark the end of the replay on the watch, and the mark isn't used here, so
/// silence proves nothing. When no match arrives, it sends at most one status
/// read per tap on that computer:
/// once its watch has opened and `settleDelay` has passed, or after
/// `watchOpenWait` if the watch doesn't open. The read counts as used when it
/// is sent, so a read cancelled in flight is never sent again. `open` says
/// nothing and keeps waiting; only `ended` says the request is no longer
/// waiting.
@MainActor
final class ConfirmationTapSettlement {
    static let settleDelay: Duration = .seconds(2)
    static let watchOpenWait: Duration = .seconds(10)
    static let endedMessage = String(localized: .Presence.verifyAlertOver)
    static let uncheckedMessage = String(localized: .Presence.verifyAlertUnchecked)

    private let timing: OperatorPresenceService.Timing
    private let toast: (String) -> Void
    private(set) var tap: ConfirmationTap?
    private var computer: OperatorPresenceService.Computer?
    private var watchOpen = false
    /// Set when the one status read is sent, whatever becomes of it.
    private var readSent = false
    private var generation = 0
    private var timer: Task<Void, Never>?
    private var read: Task<Void, Never>?
    private var expiry: Task<Void, Never>?

    init(timing: OperatorPresenceService.Timing, toast: @escaping (String) -> Void) {
        self.timing = timing
        self.toast = toast
    }

    /// Holds a tap that no queued request matches. A newer tap replaces the
    /// older one and drops its read. `computer` is nil when the tapped
    /// computer has no client, which can't be checked.
    func hold(_ tap: ConfirmationTap, computer: OperatorPresenceService.Computer?, watchOpen: Bool) {
        drop()
        guard let computer else {
            toast(Self.uncheckedMessage)
            return
        }
        self.tap = tap
        self.computer = computer
        self.watchOpen = watchOpen
        // An expired tap can't be matched by the watch, which drops requests
        // past their deadline, so only the read can say anything about it.
        guard tap.deadline > timing.now() else {
            startRead()
            return
        }
        let current = generation
        let timing = self.timing
        expiry = Task { [weak self] in
            do { try await timing.sleepUntil(tap.deadline) } catch { return }
            // Time passing on the phone is not an outcome, so this says nothing.
            guard !Task.isCancelled, self?.generation == current else { return }
            self?.drop()
        }
        schedule(after: watchOpen ? Self.settleDelay : Self.watchOpenWait)
    }

    /// Forgets the tap and any read for it, saying nothing.
    func drop() {
        generation += 1
        tap = nil
        computer = nil
        watchOpen = false
        readSent = false
        for task in [timer, read, expiry] { task?.cancel() }
        timer = nil
        read = nil
        expiry = nil
    }

    func watchOpened(_ opened: OperatorPresenceService.Computer) {
        guard let tap, opened.id == tap.computerID, !watchOpen, !readSent else { return }
        watchOpen = true
        computer = opened
        schedule(after: Self.settleDelay)
    }

    /// Called when the computers change. An unpaired computer drops the tap.
    /// A replaced client cancels a read in flight on the old one and never
    /// sends another: the tap then waits silently for the new client's watch
    /// or its expiry. A read not yet sent still goes out once, on the new client.
    func computerChanged(to replacement: OperatorPresenceService.Computer?) {
        guard tap != nil, let computer else { return }
        guard let replacement else {
            drop()
            return
        }
        guard replacement.identity != computer.identity else { return }
        self.computer = replacement
        watchOpen = false
        read?.cancel()
        read = nil
    }

    /// A withdrawal of the same request drops the tap and its read.
    func withdraw(computerID: String, reference: ConfirmationReference) {
        guard let tap, tap.computerID.utf8.elementsEqual(computerID.utf8), tap.reference == reference else { return }
        drop()
    }

    private func schedule(after delay: Duration) {
        timer?.cancel()
        let current = generation
        let timing = self.timing
        // The wait is measured from now, when the tap or watch arrived, not
        // from whenever the task first runs: a duration slept later would
        // wake late by however long the task took to start (`Timing`).
        let parts = delay.components
        let fire = timing.now().addingTimeInterval(Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
        timer = Task { [weak self] in
            do { try await timing.sleepUntil(fire) } catch { return }
            guard !Task.isCancelled, let self, self.generation == current else { return }
            self.timer = nil
            self.startRead()
        }
    }

    /// The one read of the referenced request's status, on the tapped computer.
    private func startRead() {
        guard let tap, let computer, !readSent else { return }
        readSent = true
        timer?.cancel()
        timer = nil
        let current = generation
        read = Task { [weak self] in
            let status = try? await tap.reference.status(on: computer.client)
            guard !Task.isCancelled, let self, self.generation == current else { return }
            self.read = nil
            switch status {
            case .open?:
                // Not an authorization or an outcome: keep waiting for the
                // watch until the expiry, unless that has already passed.
                if tap.deadline <= self.timing.now() { self.drop() }
            case .ended?:
                self.drop()
                self.toast(Self.endedMessage)
            case .unknown?, nil:
                self.drop()
                self.toast(Self.uncheckedMessage)
            }
        }
    }
}

/// Carries an authenticated withdrawal from the app's silent-push handler to
/// every scene: a tap still waiting in a scene's link, not yet taken by its
/// presenter, is cleared, and each presence service drops a tap it holds
/// for that request and its status read. Memory only.
@MainActor
final class ConfirmationWithdrawals {
    static let shared = ConfirmationWithdrawals()

    private final class Listener {
        weak var service: OperatorPresenceService?
        init(_ service: OperatorPresenceService) { self.service = service }
    }

    private final class LinkListener {
        weak var link: PendingLink<ConfirmationTap>?
        init(_ link: PendingLink<ConfirmationTap>) { self.link = link }
    }

    private var listeners: [Listener] = []
    private var links: [LinkListener] = []

    func register(_ service: OperatorPresenceService) {
        listeners.removeAll { $0.service == nil || $0.service === service }
        listeners.append(Listener(service))
    }

    func register(_ link: PendingLink<ConfirmationTap>) {
        links.removeAll { $0.link == nil || $0.link === link }
        links.append(LinkListener(link))
    }

    func withdraw(computerID: String, requestRef: String) {
        listeners.removeAll { $0.service == nil }
        links.removeAll { $0.link == nil }
        if let reference = ConfirmationReference(requestRef) {
            for link in links.compactMap(\.link) {
                guard let tap = link.value, tap.computerID.utf8.elementsEqual(computerID.utf8),
                      tap.reference == reference else { continue }
                link.value = nil
            }
        }
        for listener in listeners { listener.service?.withdraw(computerID: computerID, requestRef: requestRef) }
    }
}
