import CryptoKit
import Foundation
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso

/// A paired computer for tap settlement: a scripted presence watch, a status
/// read whose reply each test chooses, and counters for every write.
private actor TapTestComputer: ManagementClient {
    enum Status: Sendable {
        case reply(Data)
        case failure(any Error & Sendable)
        /// Waits until `release` answers, so a test can act while it runs.
        case held
    }

    nonisolated let id: String
    private let updates = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private var offered: Bool
    private var status: Status = .failure(ManagementCallError(message: "No status reply was set"))
    private var waiting: CheckedContinuation<Data, any Error>?
    private(set) var watches: [ScriptedWatch] = []
    private(set) var statusReads: [[String: String]] = []
    private(set) var otherCalls = 0
    private(set) var writes = 0

    init(id: String = ConfirmationPushFixture.computer, offered: Bool = true) {
        self.id = id
        self.offered = offered
    }

    nonisolated func computer() -> OperatorPresenceService.Computer {
        .init(id: id, name: "Studio", identity: ObjectIdentifier(self), client: self,
              availability: { await self.availability() }, changes: { self.updates.stream },
              openWatch: { try await self.openWatch() }, liveSession: { 1 })
    }

    private func availability() -> OperatorPresenceWatchAvailability { offered ? .offered : .notOffered }

    private func openWatch() -> OperatorPresenceSubscription {
        let watch = ScriptedWatch()
        watches.append(watch)
        return OperatorPresenceSubscription(watch: watch, session: 1, includesShared: true)
    }

    func answerStatus(_ status: Status) { self.status = status }

    var isHoldingRead: Bool { waiting != nil }

    func release(_ reply: Data) {
        waiting?.resume(returning: reply)
        waiting = nil
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        otherCalls += 1
        throw ManagementCallError(message: "Unexpected watch")
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.presenceRequestStatus.rawValue else {
            otherCalls += 1
            throw ManagementCallError(message: "Unexpected call")
        }
        statusReads.append(params.compactMapValues { $0 as? String })
        switch status {
        case .reply(let body): return try FedManagementClient.decodeReply(body: body, method: method)
        case .failure(let error): throw error
        case .held:
            let body = try await withCheckedThrowingContinuation { waiting = $0 }
            return try FedManagementClient.decodeReply(body: body, method: method)
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        writes += 1
        throw ManagementCallError(message: "No answer may be sent from a tap")
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        writes += 1
        throw FedFailure.indeterminateMutation
    }
}

/// A clock the test moves by hand. Sleepers wake once it passes their time.
private final class TapTestClock: Sendable {
    private let date: Synchronization.Mutex<Date>
    init(milliseconds: UInt64) { date = .init(Date(timeIntervalSince1970: Double(milliseconds) / 1000)) }
    func now() -> Date { date.withLock { $0 } }
    func advance(seconds: Double) { date.withLock { $0 = $0.addingTimeInterval(seconds) } }

    var timing: OperatorPresenceService.Timing {
        .init(now: { self.now() }, sleep: { duration in
            let parts = duration.components
            let wake = self.now().addingTimeInterval(Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
            while self.now() < wake { try await Task.sleep(for: .milliseconds(2)) }
        }, sleepUntil: { date in
            while self.now() < date { try await Task.sleep(for: .milliseconds(2)) }
        })
    }
}

/// Counts every approval-key lookup and signer request; a tap must cause none
/// that could sign.
@MainActor
private final class ApprovalCounter {
    var signerRequests = 0
    var setUps = 0

    var approvals: OperatorPresenceService.Approvals {
        .init(current: { _ in nil }, facts: { _, _ in nil },
              signer: { [weak self] _ in self?.signerRequests += 1; return nil },
              setUp: { [weak self] _ in self?.setUps += 1 })
    }
}

@MainActor @Suite(.serialized)
struct ConfirmationTapSettlementTests {
    private typealias Push = ConfirmationPushFixture
    private static let startMs: UInt64 = 1_800_000_000_000
    private static let unrelatedRef = "0123456789abcdef0123456789abcdef"

    /// A delayed request as Connected Devices' late watch delivers it, with
    /// the computer, reference and expiry a scenario needs. Everything else,
    /// including the signed members, comes from the recorded
    /// `answered_by_late_watch` notice in `callosum-presence-any-v1.1`.
    private static func notice(id: String, computer: String = Push.computer, reference: String = Push.reference,
                               expiry: UInt64 = Push.expiry) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/callosum-presence-any-v1.1/cases.json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let late = try #require(cases["answered_by_late_watch"] as? [String: Any])
        let notices = try #require((late["watch"] as? [String: Any])?["notices"] as? [[String: Any]])
        var notice = try #require(notices.first)
        notice["request_id"] = id
        notice["computer"] = computer
        notice["request_ref"] = reference
        notice["expires_at_ms"] = expiry
        return try JSONSerialization.data(withJSONObject: notice)
    }

    private static func statusReply(_ state: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/callosum-presence-any-v1.1/cases.json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let replies = try #require(cases["status"] as? [[String: Any]]).compactMap { $0["reply"] as? [String: Any] }
        let reply = try #require(replies.first { $0["state"] as? String == state })
        return try JSONSerialization.data(withJSONObject: reply)
    }

    private static func tap(computer: String = Push.computer, reference: String = Push.reference,
                            expiry: UInt64 = Push.expiry) throws -> ConfirmationTap {
        ConfirmationTap(computerID: computer, reference: try #require(ConfirmationReference(reference)), expiresAtMs: expiry)
    }

    private struct Rig {
        let service: OperatorPresenceService
        let clock: TapTestClock
        let counter: ApprovalCounter
        let toasts: ToastLog
    }

    @MainActor final class ToastLog { var messages: [String] = [] }

    private func makeRig(_ computers: [TapTestComputer], at milliseconds: UInt64 = startMs,
                     closedDefaults: UserDefaults? = nil) -> Rig {
        let clock = TapTestClock(milliseconds: milliseconds)
        let counter = ApprovalCounter()
        let toasts = ToastLog()
        let service = OperatorPresenceService(approvals: counter.approvals, timing: clock.timing,
                                              closedDefaults: closedDefaults) { toasts.messages.append($0) }
        service.setComputers(computers.map { $0.computer() })
        return Rig(service: service, clock: clock, counter: counter, toasts: toasts)
    }

    private func openedWatch(_ computer: TapTestComputer, number: Int = 1) async throws -> ScriptedWatch {
        try #require(await WatchTestSupport.eventually { await computer.watches.count >= number })
        return await computer.watches[number - 1]
    }

    /// Nothing a tap, query or reconnect does may sign or send an answer.
    private func expectNoAnswer(_ rig: Rig, _ computers: [TapTestComputer], sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(rig.counter.signerRequests == 0, sourceLocation: sourceLocation)
        for computer in computers {
            #expect(await computer.writes == 0, sourceLocation: sourceLocation)
            #expect(await computer.otherCalls == 0, sourceLocation: sourceLocation)
        }
    }

    private func passTime(_ rig: Rig, seconds: Double) async {
        rig.clock.advance(seconds: seconds)
        await WatchTestSupport.settle()
        try? await Task.sleep(for: .milliseconds(30))
        await WatchTestSupport.settle()
    }

    // MARK: Alert, tap and watch

    /// The whole path: the pinned alert opens in the extension, its tap is
    /// verified and handed to the scene's queue, and only the request the
    /// watch delivers with the same computer, reference and expiry comes
    /// forward. The signed statement and the close identity are unchanged.
    @Test func alertThenTapThenWatchBringsOnlyTheMatchingRequestForward() async throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let shown = try Push.deliver(Push.alertRequest(envelope: Push.submit("send").envelope), marks: marks)
        let links = RootLinkQueue()
        _ = links.claim(Push.routing(shown))
        let tap = try #require(links.confirmation.value)
        links.confirmation.value = nil

        let computer = TapTestComputer()
        let rig = makeRig([computer])
        defer { rig.service.stop() }
        rig.service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Self.notice(id: "unrelated", reference: Self.unrelatedRef)))
        try #require(await WatchTestSupport.eventually { rig.service.current?.request.id == "unrelated" })
        rig.service.expect(tap)
        let matching = try Self.notice(id: "tapped")
        watch.send(.notice(matching))
        try #require(await WatchTestSupport.eventually { rig.service.current?.request.id == "tapped" })

        guard case .request(let plain) = try JSONDecoder().decode(OperatorPresenceNotice.self, from: matching) else {
            Issue.record("The matching notice did not decode as a request")
            return
        }
        let prompt = try #require(rig.service.current)
        let request = try #require(prompt.request.legacy)
        #expect(request.statement == plain.statement)
        #expect(request.dismissalID(from: Push.computer) == plain.dismissalID(from: Push.computer))
        #expect(request.expiresAtMs == Push.expiry)
        // Matched: no status read, ever.
        await passTime(rig, seconds: 30)
        #expect(await computer.statusReads.isEmpty)
        #expect(rig.toasts.messages.isEmpty)
        await expectNoAnswer(rig, [computer])
    }

    @Test func watchThenTapBringsTheQueuedMatchForward() async throws {
        let computer = TapTestComputer()
        let rig = makeRig([computer])
        defer { rig.service.stop() }
        rig.service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Self.notice(id: "unrelated", reference: Self.unrelatedRef)))
        watch.send(.notice(try Self.notice(id: "tapped")))
        try #require(await WatchTestSupport.eventually {
            rig.service.queuedRequestIDsForTesting == ["unrelated", "tapped"]
        })
        rig.service.expect(try Self.tap())
        #expect(rig.service.queuedRequestIDsForTesting == ["tapped", "unrelated"])
        await passTime(rig, seconds: 30)
        #expect(await computer.statusReads.isEmpty)
        // The unrelated request is still there, next in line.
        rig.service.perform(.close, on: try #require(rig.service.current))
        #expect(rig.service.current?.request.id == "unrelated")
        await expectNoAnswer(rig, [computer])
    }

    /// A request is matched on the exact computer, reference and expiry,
    /// never on being first or on an equal deadline.
    @Test func anUnrelatedRequestOrComputerIsNeverTakenForTheTap() async throws {
        let tapped = TapTestComputer()
        let other = TapTestComputer(id: "bb".repeated(32))
        let rig = makeRig([other, tapped])
        defer { rig.service.stop() }
        rig.service.setForeground(true)
        let otherWatch = try await openedWatch(other)
        let watch = try await openedWatch(tapped)
        rig.service.expect(try Self.tap())
        // Same reference and expiry, another computer.
        otherWatch.send(.notice(try Self.notice(id: "other-computer", computer: other.id)))
        try #require(await WatchTestSupport.eventually { rig.service.queuedRequestIDsForTesting == ["other-computer"] })
        // Same computer and deadline, another reference.
        watch.send(.notice(try Self.notice(id: "equal-deadline", reference: Self.unrelatedRef)))
        // Same computer and reference, another expiry.
        watch.send(.notice(try Self.notice(id: "other-expiry", expiry: Push.expiry - 1)))
        let unmatched = ["other-computer", "equal-deadline", "other-expiry"]
        try #require(await WatchTestSupport.eventually { rig.service.queuedRequestIDsForTesting == unmatched })
        watch.send(.notice(try Self.notice(id: "tapped")))
        // The others keep their order behind it.
        try #require(await WatchTestSupport.eventually {
            rig.service.queuedRequestIDsForTesting == ["tapped"] + unmatched
        })
        #expect(await tapped.statusReads.isEmpty)
        #expect(await other.statusReads.isEmpty)
        await expectNoAnswer(rig, [tapped, other])
    }

    /// A prompt already shown, or one answering, never changes under a
    /// finger: the tapped request comes next instead.
    @Test func aPromptAlreadyVisibleStaysAndTheTappedRequestComesNext() async throws {
        for visible in [true, false] {
            let computer = TapTestComputer()
            let rig = makeRig([computer])
            defer { rig.service.stop() }
            rig.service.setForeground(true)
            let watch = try await openedWatch(computer)
            watch.send(.notice(try Self.notice(id: "visible", reference: Self.unrelatedRef)))
            watch.send(.notice(try Self.notice(id: "middle", reference: "ab".repeated(16))))
            watch.send(.notice(try Self.notice(id: "tapped")))
            try #require(await WatchTestSupport.eventually {
                rig.service.queuedRequestIDsForTesting == ["visible", "middle", "tapped"]
            })
            let first = try #require(rig.service.current)
            if visible { first.wasPresented = true } else { first.stage = .authenticating }
            rig.service.expect(try Self.tap())
            #expect(rig.service.current === first)
            #expect(first.stage == (visible ? .choosing : .authenticating))
            #expect(rig.service.queuedRequestIDsForTesting == ["visible", "tapped", "middle"])
            await expectNoAnswer(rig, [computer])
        }
    }

    // MARK: Before the scene

    /// A tap that reaches the scene's queue before the presenter exists is
    /// taken when it starts, and the presenter shows the tapped request
    /// before an unrelated replay that arrived ahead of it.
    @Test func aTapBeforeTheSceneIsPresentedFirst() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let root = AppearanceProbe()
        defer { window.isHidden = true; previous?.makeKey() }
        try await root.show(UIViewController(), in: window)
        let suite = "confirmation-tap.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let computer = TapTestComputer()
        let taps = PendingLink<ConfirmationTap>()
        taps.value = try Self.tap()
        let counter = ApprovalCounter()
        let presentation = OperatorPresencePresentation(root: root, approvals: counter.approvals, closedDefaults: defaults,
                                                        confirmationTaps: taps, computers: { [computer.computer()] })
        defer {
            presentation.stop()
            root.dismiss(animated: false)
        }
        #expect(taps.value == nil)
        presentation.updateState(.foregroundInactive)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Self.notice(id: "unrelated", reference: Self.unrelatedRef)))
        watch.send(.notice(try Self.notice(id: "tapped")))
        // The presenter can't show anything until the scene is active; give
        // the watch time to deliver both notices first.
        await WatchTestSupport.settle()
        try await Task.sleep(for: .milliseconds(200))
        presentation.updateState(.foregroundActive)
        try #require(await WatchTestSupport.eventually {
            (root.presentedViewController as? OperatorPresenceSheet)?.prompt.request.id == "tapped"
        })
        // The sheet names the computer; the alert never did.
        let sheet = try #require(root.presentedViewController as? OperatorPresenceSheet)
        #expect(sheet.prompt.computerName == "Studio")
        #expect(counter.signerRequests == 0)
        #expect(await computer.writes == 0)
        #expect(await computer.statusReads.isEmpty)
    }

    // MARK: Status read

    @Test func onlyAnAuthoritativeEndSaysTheRequestIsNoLongerWaiting() async throws {
        let cases: [(String, TapTestComputer.Status, [String])] = [
            ("ended", .reply(try Self.statusReply("ended")), [ConfirmationTapSettlement.endedMessage]),
            ("unknown", .reply(try Self.statusReply("unknown")), [ConfirmationTapSettlement.uncheckedMessage]),
            ("unable to connect", .failure(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)),
             [ConfirmationTapSettlement.uncheckedMessage]),
            ("an unrecognised state", .reply(Data(#"{"state":"approved"}"#.utf8)), [ConfirmationTapSettlement.uncheckedMessage]),
            ("open", .reply(try Self.statusReply("open")), []),
        ]
        for (name, status, expected) in cases {
            let computer = TapTestComputer()
            await computer.answerStatus(status)
            let rig = makeRig([computer])
            defer { rig.service.stop() }
            rig.service.setForeground(true)
            _ = try await openedWatch(computer)
            rig.service.expect(try Self.tap())
            await passTime(rig, seconds: 1)
            #expect(await computer.statusReads.isEmpty, "\(name): read before the watch could replay")
            await passTime(rig, seconds: 2)
            try #require(await WatchTestSupport.eventually { await computer.statusReads.count == 1 }, "\(name)")
            #expect(await computer.statusReads == [["request_ref": Push.reference]], "\(name)")
            try #require(await WatchTestSupport.eventually { rig.toasts.messages == expected || expected.isEmpty }, "\(name)")
            await passTime(rig, seconds: 30)
            // One read only, and a read never creates or restores a prompt.
            #expect(await computer.statusReads.count == 1, "\(name)")
            #expect(rig.toasts.messages == expected, "\(name)")
            #expect(rig.service.current == nil, "\(name)")
            await expectNoAnswer(rig, [computer])
        }
    }

    /// `open` keeps the tap until its expiry: a later replay still comes
    /// forward, and past the expiry nothing more is said.
    @Test func anOpenRequestStillComesForwardWhenTheWatchDeliversIt() async throws {
        let computer = TapTestComputer()
        await computer.answerStatus(.reply(try Self.statusReply("open")))
        let rig = makeRig([computer])
        defer { rig.service.stop() }
        rig.service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Self.notice(id: "unrelated", reference: Self.unrelatedRef)))
        rig.service.expect(try Self.tap())
        await passTime(rig, seconds: 3)
        try #require(await WatchTestSupport.eventually { await computer.statusReads.count == 1 })
        watch.send(.notice(try Self.notice(id: "tapped")))
        try #require(await WatchTestSupport.eventually { rig.service.current?.request.id == "tapped" })
        #expect(rig.toasts.messages.isEmpty)
        await expectNoAnswer(rig, [computer])
    }

    /// A watch that never opens is not waited on for ever: the read follows
    /// after the longer wait, and an unreachable computer can't be checked.
    @Test func aDisconnectedComputerCannotBeChecked() async throws {
        let computer = TapTestComputer(offered: false)
        await computer.answerStatus(.failure(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)))
        let rig = makeRig([computer])
        defer { rig.service.stop() }
        rig.service.setForeground(true)
        rig.service.expect(try Self.tap())
        await passTime(rig, seconds: 9)
        #expect(await computer.statusReads.isEmpty)
        await passTime(rig, seconds: 2)
        try #require(await WatchTestSupport.eventually { rig.toasts.messages == [ConfirmationTapSettlement.uncheckedMessage] })
        #expect(await computer.statusReads.count == 1)
        #expect(rig.service.current == nil)
        await expectNoAnswer(rig, [computer])
    }

    @Test func anExpiredTapReadsOnceAndCanNeverOpenTheRequest() async throws {
        for (state, expected) in [("ended", [ConfirmationTapSettlement.endedMessage]), ("open", [String]())] {
            let computer = TapTestComputer()
            await computer.answerStatus(.reply(try Self.statusReply(state)))
            let rig = makeRig([computer], at: Push.expiry + 1)
            defer { rig.service.stop() }
            rig.service.setForeground(true)
            let watch = try await openedWatch(computer)
            rig.service.expect(try Self.tap())
            try #require(await WatchTestSupport.eventually { await computer.statusReads.count == 1 }, "\(state)")
            try #require(await WatchTestSupport.eventually { rig.toasts.messages == expected || expected.isEmpty })
            // A late replay past the deadline opens nothing.
            watch.send(.notice(try Self.notice(id: "tapped")))
            await passTime(rig, seconds: 30)
            #expect(rig.service.current == nil, "\(state)")
            #expect(rig.toasts.messages == expected, "\(state)")
            #expect(await computer.statusReads.count == 1, "\(state)")
            await expectNoAnswer(rig, [computer])
        }
    }

    /// A tap still waiting at its expiry is forgotten without a word: time
    /// passing on the phone is not an outcome.
    @Test func aTapThatExpiresWhileWaitingSaysNothing() async throws {
        let computer = TapTestComputer(offered: false)
        await computer.answerStatus(.held)
        let rig = makeRig([computer], at: Push.expiry - 5_000)
        defer { rig.service.stop() }
        rig.service.setForeground(true)
        rig.service.expect(try Self.tap())
        await passTime(rig, seconds: 6)
        await passTime(rig, seconds: 6)
        #expect(await computer.statusReads.isEmpty)
        #expect(rig.toasts.messages.isEmpty)
        await expectNoAnswer(rig, [computer])
    }

    // MARK: Withdrawal, replacement and newer taps

    @Test func aWithdrawalDropsTheWaitingTapAndItsRead() async throws {
        let computer = TapTestComputer()
        await computer.answerStatus(.held)
        let rig = makeRig([computer])
        defer { rig.service.stop() }
        rig.service.setForeground(true)
        let watch = try await openedWatch(computer)
        rig.service.expect(try Self.tap())
        // Another request's withdrawal, or one from another computer, changes nothing.
        ConfirmationWithdrawals.shared.withdraw(computerID: Push.computer, requestRef: Self.unrelatedRef)
        ConfirmationWithdrawals.shared.withdraw(computerID: "bb".repeated(32), requestRef: Push.reference)
        await passTime(rig, seconds: 3)
        try #require(await WatchTestSupport.eventually { await computer.isHoldingRead })
        ConfirmationWithdrawals.shared.withdraw(computerID: Push.computer, requestRef: Push.reference)
        await computer.release(try Self.statusReply("ended"))
        // The request may still replay; it then waits its turn like any other.
        watch.send(.notice(try Self.notice(id: "unrelated", reference: Self.unrelatedRef)))
        watch.send(.notice(try Self.notice(id: "tapped")))
        try #require(await WatchTestSupport.eventually { rig.service.current?.request.id == "unrelated" })
        await passTime(rig, seconds: 30)
        #expect(rig.service.current?.request.id == "unrelated")
        #expect(rig.toasts.messages.isEmpty)
        #expect(await computer.statusReads.count == 1)
        await expectNoAnswer(rig, [computer])
    }

    /// A read that outlives a newer tap, a client replacement or the
    /// foreground says nothing when it finally returns.
    @Test func aLateOldReadIsDropped() async throws {
        for cause in ["newer tap", "client replacement", "leaving the foreground", "unpairing"] {
            let computer = TapTestComputer()
            await computer.answerStatus(.held)
            let rig = makeRig([computer])
            defer { rig.service.stop() }
            rig.service.setForeground(true)
            _ = try await openedWatch(computer)
            rig.service.expect(try Self.tap())
            await passTime(rig, seconds: 3)
            try #require(await WatchTestSupport.eventually { await computer.isHoldingRead }, "\(cause)")
            let replacement = TapTestComputer()
            switch cause {
            case "newer tap": rig.service.expect(try Self.tap(reference: Self.unrelatedRef))
            case "client replacement": rig.service.setComputers([replacement.computer()])
            case "leaving the foreground": rig.service.setForeground(false)
            default: rig.service.setComputers([])
            }
            await computer.release(try Self.statusReply("ended"))
            await passTime(rig, seconds: 0.1)
            #expect(rig.toasts.messages.isEmpty, "\(cause)")
            await replacement.answerStatus(.reply(try Self.statusReply("unknown")))
            await passTime(rig, seconds: 30)
            await passTime(rig, seconds: 30)
            switch cause {
            case "client replacement":
                // One status read per tap, counted when sent: the cancelled
                // read is not sent again on the new client, and the tap waits
                // silently for the watch or its expiry.
                let original = await computer.statusReads.count
                let replaced = await replacement.statusReads.count
                #expect(original + replaced == 1, "\(cause)")
                #expect(replaced == 0, "\(cause)")
                #expect(rig.toasts.messages.isEmpty, "\(cause)")
            case "newer tap":
                #expect(await computer.statusReads.count == 2, "\(cause)")
                #expect(await computer.statusReads.last == ["request_ref": Self.unrelatedRef], "\(cause)")
            default:
                #expect(rig.toasts.messages.isEmpty, "\(cause)")
                #expect(await computer.statusReads.count == 1, "\(cause)")
            }
            // Lets a read still parked by the test finish.
            if await computer.isHoldingRead { await computer.release(try Self.statusReply("open")) }
            await expectNoAnswer(rig, [computer, replacement])
        }
    }

    /// A tap on a computer this phone no longer pairs with, or one whose
    /// pairing was replaced, routes nowhere and reads nothing.
    @Test func aReplacedPairingRoutesNowhere() async throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let shown = try Push.deliver(Push.alertRequest(envelope: Push.submit("send").envelope), marks: marks)
        let replaced = Push.routing(shown, paired: ["cc".repeated(32)])
        #expect(replaced.claim == .nothing)
        let links = RootLinkQueue()
        _ = links.claim(replaced)
        #expect(links.confirmation.value == nil)

        let computer = TapTestComputer()
        let rig = makeRig([TapTestComputer(id: "cc".repeated(32))])
        defer { rig.service.stop() }
        rig.service.setForeground(true)
        // Even a tap that got through can't reach a computer with no client.
        rig.service.expect(try Self.tap())
        #expect(rig.toasts.messages == [ConfirmationTapSettlement.uncheckedMessage])
        await passTime(rig, seconds: 30)
        #expect(await computer.statusReads.isEmpty)
        await expectNoAnswer(rig, [computer])
    }

    // MARK: Close and relaunch

    /// A closed request stays closed across launch: neither the tap, the
    /// replay nor the status read brings it back.
    @Test func closeFollowedByColdLaunchKeepsTheRequestClosed() async throws {
        let suite = "confirmation-close.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let before = TapTestComputer()
        let first = makeRig([before], closedDefaults: defaults)
        first.service.setForeground(true)
        let watch = try await openedWatch(before)
        watch.send(.notice(try Self.notice(id: "tapped")))
        try #require(await WatchTestSupport.eventually { first.service.current?.request.id == "tapped" })
        first.service.perform(.close, on: try #require(first.service.current))
        #expect(first.service.current == nil)
        first.service.stop()

        let after = TapTestComputer()
        await after.answerStatus(.reply(try Self.statusReply("open")))
        let relaunched = makeRig([after], closedDefaults: defaults)
        defer { relaunched.service.stop() }
        relaunched.service.expect(try Self.tap())
        relaunched.service.setForeground(true)
        let replay = try await openedWatch(after)
        replay.send(.notice(try Self.notice(id: "tapped")))
        await passTime(relaunched, seconds: 3)
        try #require(await WatchTestSupport.eventually { await after.statusReads.count == 1 })
        await passTime(relaunched, seconds: 30)
        #expect(relaunched.service.current == nil)
        #expect(relaunched.toasts.messages.isEmpty)
        await expectNoAnswer(first, [before])
        await expectNoAnswer(relaunched, [after])
    }
}

extension ConfirmationTapSettlementTests {
    /// A withdrawal also clears a matching tap still waiting in the scene's
    /// link, before the presenter has taken it; another request's or another
    /// computer's withdrawal leaves it.
    @Test func aWithdrawalClearsAMatchingTapStillWaitingInTheScenesLink() throws {
        let taps = PendingLink<ConfirmationTap>()
        let counter = ApprovalCounter()
        let presentation = OperatorPresencePresentation(root: UIViewController(), approvals: counter.approvals,
                                                        confirmationTaps: taps, computers: { [] })
        defer { presentation.stop() }
        let tap = try ConfirmationTapSettlementTests.tapForLinkTest()
        // Set and withdrawn in one main-actor turn, before the presenter's
        // observer runs, as when the withdrawal lands right after the tap.
        taps.value = tap
        ConfirmationWithdrawals.shared.withdraw(computerID: ConfirmationPushFixture.computer,
                                                requestRef: "0123456789abcdef0123456789abcdef")
        ConfirmationWithdrawals.shared.withdraw(computerID: "bb".repeated(32), requestRef: ConfirmationPushFixture.reference)
        #expect(taps.value == tap)
        ConfirmationWithdrawals.shared.withdraw(computerID: ConfirmationPushFixture.computer,
                                                requestRef: ConfirmationPushFixture.reference)
        #expect(taps.value == nil)
        #expect(counter.signerRequests == 0)
    }

    fileprivate static func tapForLinkTest() throws -> ConfirmationTap {
        ConfirmationTap(computerID: ConfirmationPushFixture.computer,
                        reference: try #require(ConfirmationReference(ConfirmationPushFixture.reference)),
                        expiresAtMs: ConfirmationPushFixture.expiry)
    }
}
