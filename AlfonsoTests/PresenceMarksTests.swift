import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Requests that carry the time left on the computer's clock, and the mark
/// after the requests that were already open. The recorded notices come from
/// Connected Devices (`Fixtures/presence-marks-v1`).
@MainActor @Suite(.serialized)
struct PresenceMarksTests {
    private typealias Object = [String: Any]

    private struct Recorded {
        let notice: Object
        /// The computer's clock when it sent the notice.
        let sentAt: Date

        var id: String? { notice["request_id"] as? String }
        func bytes() throws -> Data { try JSONSerialization.data(withJSONObject: notice) }
    }

    /// The positions of the recorded requests in the `watch` case.
    private enum Position { static let targeted = 0, shared = 1, review = 2, later = 4 }

    private static let remaining: Duration = .milliseconds(277_655)
    private static let day: Int64 = 86_400_000

    private static func object(_ path: String...) throws -> Object {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/presence-marks-v1/cases.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        try #require(object["version"] as? String == "presence-marks-v1")
        for key in path { object = try #require(object[key] as? Object) }
        return object
    }

    private static func notices(_ watch: String = "watch") throws -> [Recorded] {
        try #require(object(watch)["notices"] as? [Object]).map {
            let milliseconds = try #require($0["computer_time_ms"] as? Double)
            return Recorded(notice: try #require($0["notice"] as? Object), sentAt: Date(timeIntervalSince1970: milliseconds / 1_000))
        }
    }

    /// A recorded request with some members replaced, or removed with nil.
    private static func request(_ position: Int, changing changes: [String: Any?] = [:]) throws -> Data {
        var notice = try notices()[position].notice
        for (name, value) in changes { notice[name] = value }
        return try JSONSerialization.data(withJSONObject: notice)
    }

    /// Another request, sent last to prove that the ones before it were read.
    private static let lastID = "000000000000000000000000000000ff"
    private static func last() throws -> Data { try request(Position.targeted, changing: ["request_id": lastID]) }

    @MainActor private final class Rig {
        let computer: PresenceTestComputer
        let clock: PresenceTestClock
        let service: OperatorPresenceService
        private(set) var toasts: [String] = []

        /// `minutesOff` is how far the phone's date is ahead of the computer's.
        init(minutesOff: Double = 0, signer: (any SecretApprovalSigner)? = nil) throws {
            let sentAt = try #require(PresenceMarksTests.notices().first).sentAt
            clock = PresenceTestClock(now: sentAt.addingTimeInterval(minutesOff * 60))
            computer = PresenceTestComputer(features: [1: [try #require(PresenceMarksTests.object()["hello_feature"] as? String)]])
            let facts = PresenceWireFixture.facts
            let registration = ConfigConsentKeyRegistry.Registration(facts: facts, keyFingerprint: "test", session: 1)
            var toast: (String) -> Void = { _ in }
            service = OperatorPresenceService(
                approvals: .init(current: { _ in registration }, facts: { _, _ in facts }, signer: { _ in signer }, setUp: { _ in }),
                timing: clock.timing, toast: { toast($0) })
            toast = { [weak self] in self?.toasts.append($0) }
            service.setComputers([computer.computer()])
            service.setForeground(true)
        }

        func watch(_ number: Int = 1) async throws -> ScriptedWatch {
            try #require(await WatchTestSupport.eventually(seconds: 5) { await self.computer.watches.count >= number })
            return await computer.watches[number - 1]
        }

        func shown(_ notice: Data, on watch: ScriptedWatch) async throws -> OperatorPresencePrompt {
            watch.send(.notice(notice))
            try #require(await WatchTestSupport.eventually { self.service.current?.setup == .ready })
            return try #require(service.current)
        }

        func left(_ prompt: OperatorPresencePrompt) -> Duration {
            prompt.lifetime.deadline.remaining(at: clock.timing.moment)
        }
    }

    // MARK: The recorded watches

    @Test func theRecordedWatchReachesTheQueueInOrder() async throws {
        let recorded = try Self.notices()
        try #require(recorded.count == 6)
        let rig = try Rig()
        defer { rig.service.stop() }
        let watch = try await rig.watch()

        let open = recorded.prefix(3).compactMap(\.id)
        try #require(open.count == 3)
        for item in recorded.prefix(4) { watch.send(.notice(try item.bytes())) }
        try #require(await WatchTestSupport.eventually { rig.service.queuedRequestIDsForTesting == open })

        let later = try #require(recorded[Position.later].id)
        watch.send(.notice(try recorded[Position.later].bytes()))
        try #require(await WatchTestSupport.eventually { rig.service.queuedRequestIDsForTesting == open + [later] })
        watch.send(.notice(try recorded[5].bytes()))
        try #require(await WatchTestSupport.eventually { rig.service.queuedRequestIDsForTesting == open })
        #expect(rig.service.unreadableNotices == 0)
        #expect(rig.toasts.isEmpty)
        #expect(!watch.cancelCalled)
        #expect(await rig.computer.watches.count == 1)
    }

    @Test func theRecordedNoticesAreReadAsWhatTheyAre() throws {
        let verbatim = FedManagementClient.verbatimReplyOperations.contains(FedOperation.presenceWatch.rawValue)
        let moment = OperatorPresenceMoment.now
        func read(_ item: Recorded) throws -> OperatorPresenceNotice {
            try .decode(FedManagementWatch.normalised(item.bytes(), verbatim: verbatim), receivedAt: moment)
        }
        let recorded = try Self.notices()
        for position in [Position.targeted, Position.shared, Position.later] {
            guard case .request(let request) = try read(recorded[position]) else { Issue.record("Expected a request"); return }
            #expect(request.id == recorded[position].id)
            #expect(request.isShared == (position == Position.shared))
            let milliseconds = try #require(recorded[position].notice["remaining_ms"] as? Int64)
            #expect(request.deadline.countdown == moment.monotonic + .milliseconds(milliseconds))
            #expect(request.deadline.wall == nil)
        }
        guard case .review(let review) = try read(recorded[Position.review]) else { Issue.record("Expected a review"); return }
        #expect(review.deadline.countdown == moment.monotonic + Self.remaining)
        #expect(try read(recorded[3]) == .replayed)
        #expect(try read(recorded[5]) == .ended(id: #require(recorded[5].id), reason: "answered"))
        #expect(try Self.notices("nothing_to_replay").map(read) == [.replayed])
        // Only the mark itself is known. Anything like it stays unreadable.
        for other in [#"{"replayed":false}"#, #"{"replayed":"true"}"#, "{}"] {
            #expect(throws: DecodingError.self) { try OperatorPresenceNotice.decode(Data(other.utf8)) }
        }
    }

    @Test func aMarkWithoutRequestsShowsNothingAndKeepsTheWatchOpen() async throws {
        let rig = try Rig()
        defer { rig.service.stop() }
        let watch = try await rig.watch()
        for item in try Self.notices("nothing_to_replay") { watch.send(.notice(try item.bytes())) }
        watch.send(.notice(try Self.last()))
        try #require(await WatchTestSupport.eventually { rig.service.queuedRequestIDsForTesting == [Self.lastID] })
        #expect(rig.service.unreadableNotices == 0)
        #expect(rig.toasts.isEmpty)
        #expect(!watch.cancelCalled)
    }

    // MARK: Opening the watch

    @Test func onlyAComputerThatListsMarksInThisSessionsHelloIsAskedForThem() async throws {
        let feature = try #require(Self.object()["hello_feature"] as? String)
        let asked = try #require(Self.object("watch", "request")["params"] as? [String: Bool])
        #expect(OperatorPresenceSubscription.openingParameters(peerAdvertisedFeatures: [feature])
                == asked.filter { $0.key != "reviews" })
        for features: Set<String> in [[], ["presence-marks-v2"], ["presence-review-v1"]] {
            #expect(OperatorPresenceSubscription.openingParameters(peerAdvertisedFeatures: features) == ["any_device": true])
        }

        // The second session's hello no longer lists the feature.
        let computer = PresenceTestComputer(features: [1: [feature, "presence-review-v1"], 2: ["presence-review-v1"]])
        let link = computer.computer()
        for asks in [["any_device", "marks"], ["any_device"]] {
            let opened = try await link.openWatch()
            await opened.watch.cancel()
            #expect(await computer.opens.last?.keys == asks)
            await computer.reconnect()
        }
        #expect(await computer.opens.count == 2)
    }

    // MARK: The phone's date

    @Test(arguments: [Position.targeted, Position.shared, Position.review], [-20.0, 0, 20])
    func aWrongDateOnThePhoneChangesNoCountdown(_ position: Int, _ minutesOff: Double) async throws {
        let rig = try Rig(minutesOff: minutesOff)
        defer { rig.service.stop() }
        let watch = try await rig.watch()
        let prompt = try await rig.shown(Self.request(position), on: watch)
        #expect(prompt.canAnswer)
        #expect(rig.left(prompt) == Self.remaining)
        let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { _ in }
        #expect(texts(in: sheet).contains("Expires in 4:38."))

        rig.clock.count(Self.remaining - .milliseconds(1))
        #expect(prompt.canAnswer)
        rig.clock.count(.milliseconds(1))
        #expect(!prompt.canAnswer)
        try #require(await WatchTestSupport.eventually { prompt.pastDeadline })
        prompt.reviewEndSeen = true
        rig.service.perform(.approve, on: prompt)
        rig.service.perform(.decline, on: prompt)
        #expect(texts(in: sheet).contains("Expires in 0:00."))

        // The computer names more time for the same request after its end.
        rig.clock.count(.seconds(60))
        if position != Position.review {
            try #require(await WatchTestSupport.eventually { rig.service.current == nil })
        }
        watch.send(.notice(try Self.request(position, changing: ["remaining_ms": Self.day])))
        watch.send(.notice(try Self.last()))
        try #require(await WatchTestSupport.eventually { rig.service.queuedRequestIDsForTesting.last == Self.lastID })
        #expect(rig.service.queuedRequestIDsForTesting.count == (position == Position.review ? 2 : 1))
        #expect(!prompt.canAnswer)
        #expect(await rig.computer.attempts == 0)
    }

    @Test func aCountdownThatEndsDuringTheUnlockSendsNothing() async throws {
        let signer = try RecordingPresenceSigner(hold: true)
        let rig = try Rig(minutesOff: -20, signer: signer)
        defer { rig.service.stop(); Task { await signer.release() } }
        let prompt = try await rig.shown(Self.request(Position.targeted), on: rig.watch())
        rig.service.perform(.approve, on: prompt)
        try #require(await WatchTestSupport.eventually { await signer.signingIsHeld })
        rig.clock.count(Self.remaining)
        try #require(await WatchTestSupport.eventually { prompt.pastDeadline })
        await signer.release()
        try #require(await WatchTestSupport.eventually { await signer.finishedCancelled })
        #expect(await rig.computer.attempts == 0)
    }

    @Test func theTimeLeftIsNeitherSignedNorPartOfTheCloseIdentity() throws {
        let computer = PresenceWireFixture.computer
        func read(_ changes: [String: Any?]) throws -> OperatorPresenceRequest {
            guard case .request(let request) = try OperatorPresenceNotice.decode(Self.request(Position.shared, changing: changes))
            else { throw CancellationError() }
            return request
        }
        let with = try read([:])
        let without = try read(["remaining_ms": nil])
        #expect(with.statement == without.statement)
        #expect(with.dismissalID(from: computer) == without.dismissalID(from: computer))
        let signed = try #require(with.statement)
        let statement = try #require(JSONSerialization.jsonObject(with: signed) as? [String: String])
        #expect(statement["expires_at_ms"] == "1796687990000")
        #expect(statement["remaining_ms"] == nil)
    }

    // MARK: Without a usable time left

    private nonisolated static let unusable: [String] = ["missing", "null", "-1", "1.5", "\"277655\"", "true", "9007199254740992"]

    @Test(arguments: unusable)
    func withoutAUsableTimeLeftThePhonesDateDecides(_ value: String) async throws {
        let left: Any? = value == "missing" ? nil
            : try JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed)
        let end = Date(timeIntervalSince1970: 1_796_687_990)
        let bytes = try Self.request(Position.targeted, changing: ["remaining_ms": left])
        guard case .request(let request) = try OperatorPresenceNotice.decode(bytes) else { Issue.record("Expected a request"); return }
        #expect(request.deadline.countdown == nil && request.deadline.wall == end)

        let rig = try Rig()
        defer { rig.service.stop() }
        let prompt = try await rig.shown(bytes, on: rig.watch())
        rig.clock.count(.seconds(3_600))
        #expect(prompt.canAnswer)
        rig.clock.set(end)
        #expect(!prompt.canAnswer)
        try #require(await WatchTestSupport.eventually { prompt.pastDeadline })
        rig.service.perform(.decline, on: prompt)
        #expect(await rig.computer.attempts == 0)
    }

    @Test func withoutATimeLeftAPhoneWhoseDateIsAheadStillDropsTheRequest() async throws {
        let rig = try Rig(minutesOff: 20)
        defer { rig.service.stop() }
        let watch = try await rig.watch()
        watch.send(.notice(try Self.request(Position.targeted, changing: ["remaining_ms": nil])))
        watch.send(.notice(try Self.request(Position.shared, changing: ["remaining_ms": nil])))
        watch.send(.notice(try Self.last()))
        try #require(await WatchTestSupport.eventually { rig.service.current != nil })
        #expect(rig.service.queuedRequestIDsForTesting == [Self.lastID])
    }

    // MARK: Repeated requests

    @Test(arguments: [Position.targeted, Position.shared, Position.review])
    func aRepeatedRequestCanOnlyLoseTime(_ position: Int) async throws {
        let rig = try Rig()
        defer { rig.service.stop() }
        let watch = try await rig.watch()
        let prompt = try await rig.shown(Self.request(position), on: watch)
        // More time, and no time at all, which would leave only the date.
        watch.send(.notice(try Self.request(position, changing: ["remaining_ms": Self.day])))
        if position != Position.review { watch.send(.notice(try Self.request(position, changing: ["remaining_ms": nil]))) }
        watch.send(.notice(try Self.last()))
        try #require(await WatchTestSupport.eventually { rig.service.queuedRequestIDsForTesting.last == Self.lastID })
        #expect(rig.service.current === prompt)
        // The date alone means the same moment, and is less exact than a duration.
        let left = rig.left(prompt)
        #expect(left <= Self.remaining && Self.remaining - left < .milliseconds(1))

        watch.send(.notice(try Self.request(position, changing: ["remaining_ms": 60_000])))
        try #require(await WatchTestSupport.eventually { rig.left(prompt) == .seconds(60) })
        #expect(rig.service.current === prompt)
        rig.clock.count(.seconds(60))
        #expect(!prompt.canAnswer)
        #expect(await rig.computer.attempts == 0)
    }

    @Test(arguments: [Position.targeted, Position.shared, Position.review])
    func aReopenedWatchDoesNotStartTheCountdownAgain(_ position: Int) async throws {
        let rig = try Rig()
        defer { rig.service.stop() }
        let first = try await rig.watch()
        let before = try await rig.shown(Self.request(position), on: first)
        first.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)))
        try #require(await WatchTestSupport.eventually { rig.service.current == nil })
        rig.clock.count(.seconds(10))
        let after = try await rig.shown(Self.request(position, changing: ["remaining_ms": Self.day]), on: rig.watch(2))
        #expect(after !== before)
        #expect(after.request.id == before.request.id)
        #expect(rig.left(after) == Self.remaining - .seconds(10))
        rig.clock.count(Self.remaining - .seconds(10))
        #expect(!after.canAnswer)
    }

    @Test(arguments: [true, false])
    func aRequestThatIsOverNeverComesBack(refusedAsExpired: Bool) async throws {
        let rig = try Rig()
        defer { rig.service.stop() }
        let watch = try await rig.watch()
        let prompt = try await rig.shown(Self.request(Position.targeted), on: watch)
        if refusedAsExpired {
            // The computer has the last word, whatever this phone's countdown says.
            await rig.computer.respond(.failure(FedFailure.moduleError(code: "fed_presence_expired", message: "not for display")))
            rig.service.perform(.decline, on: prompt)
        } else {
            watch.send(.notice(try PresenceWireFixture.ended(id: prompt.request.id, reason: "expired")))
        }
        try #require(await WatchTestSupport.eventually { rig.service.current == nil })
        #expect(rig.toasts == [refusedAsExpired ? "The request expired before your answer arrived." : "The request expired."])

        rig.clock.count(.seconds(3_600))
        watch.send(.notice(try Self.request(Position.targeted, changing: ["remaining_ms": Self.day])))
        watch.send(.notice(try Self.last()))
        try #require(await WatchTestSupport.eventually { rig.service.current != nil })
        #expect(rig.service.queuedRequestIDsForTesting == [Self.lastID])
        rig.service.perform(.decline, on: prompt)
        #expect(await rig.computer.attempts == (refusedAsExpired ? 1 : 0))
    }

    @Test func theMemoryOfOneComputerIsBoundedAndForgetsFinishedRequestsFirst() throws {
        let moment = OperatorPresenceMoment.now
        let short = OperatorPresenceDeadline(receivedAt: moment, remainingMs: 1_000, expiresAtMs: 0)
        let long = OperatorPresenceDeadline(receivedAt: moment, remainingMs: 9_000, expiresAtMs: 0)
        var known = OperatorPresenceKnownDeadlines()
        #expect(known.tighten(short, request: "open", computer: "a", at: moment) == short)
        known.end(request: "over", computer: "b", at: moment)
        for number in 0..<OperatorPresenceKnownDeadlines.limit { known.end(request: "\(number)", computer: "a", at: moment) }

        // The oldest finished request made room; the open one, older still, did not.
        #expect(known.tighten(long, request: "open", computer: "a", at: moment) == short)
        #expect(known.tighten(long, request: "1", computer: "a", at: moment) == nil)
        #expect(known.tighten(long, request: "0", computer: "a", at: moment) == long)
        #expect(known.tighten(long, request: "over", computer: "b", at: moment) == nil)
    }

    private func texts(in sheet: OperatorPresenceSheet) -> [String] {
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        return sheet.render(width: 350, category: .large).flatMap { descendants($0.make()) }.compactMap { ($0 as? UILabel)?.text }
    }
}
