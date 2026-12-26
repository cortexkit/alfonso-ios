import CryptoKit
import Foundation
import LocalAuthentication
import Observation
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso

enum PresenceWireFixture {
    static let id = "00000000000000000000000000000010"
    static let computer = String(repeating: "01", count: 32)
    static let fingerprint = "75877bb41d393b5fb8455ce60ecd8dda"
    static let pairing = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:1"
    static let expiry: UInt64 = 4_102_444_800_000
    static let facts = ConfigConsentComputerFacts(computer: computer, deviceFingerprint: fingerprint, pairingID: pairing)
    static let asker = "example-module"
    static let summary = "Confirm this action ✓"

    static func cases() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/callosum-presence-v1/cases.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    static func request(id: String? = nil, summary: String? = nil, expiryText: String? = nil) throws -> Data {
        var notice = try #require(cases()["notice"] as? [String: Any])
        if let id { notice["request_id"] = id }
        if let summary { notice["summary"] = summary }
        if let expiryText { notice["expires_at_ms"] = expiryText }
        return try JSONSerialization.data(withJSONObject: notice)
    }

    static func ended(id: String? = nil, reason: String? = nil) throws -> Data {
        var notice = try #require(cases()["end_notice"] as? [String: Any])
        if let id { notice["request_id"] = id }
        if let reason { notice["ended"] = reason }
        return try JSONSerialization.data(withJSONObject: notice)
    }

    static func replay() throws -> [Data] {
        let opened = try #require(cases()["reopened_watch"] as? [String: Any])
        let notices = try #require(opened["notices"] as? [[String: Any]])
        return try notices.map { try JSONSerialization.data(withJSONObject: $0) }
    }

    static func answer(_ name: String) throws -> [String: String] {
        try #require(cases()[name] as? [String: String])
    }

    /// A refusal as SubcFed delivers one: Connected Devices answers a
    /// refused operation it serves itself with an error frame, which SubcFed
    /// throws as a module error before any body, keeping the frame's detail.
    struct Refusal {
        let error: FedFailure
        let code: String
        let sentence: String
        let message: String
        let reason: String?
    }

    static func refusals() throws -> [Refusal] {
        let cases = try #require(cases()["answer_refusals"] as? [String: [String: Any]])
        #expect(Set(cases.keys) == ["canonical", "expired", "members", "signature", "unknown", "value"])
        let published: [Refusal] = try cases.keys.sorted().map { name in
            let frame = try #require(cases[name]?["error"] as? [String: Any])
            let code = try #require(frame["code"] as? String)
            let message = try #require(frame["message"] as? String)
            let detail = try frame["detail"].map {
                try JSONDecoder().decode(FedJSONValue.self, from: JSONSerialization.data(withJSONObject: $0))
            }
            let error = FedFailure.moduleError(code: code, message: message, detail: detail)
            switch name {
            case "expired":
                return Refusal(error: error, code: "fed_presence_expired", sentence: "The request expired before your answer arrived.",
                               message: message, reason: nil)
            case "unknown":
                return Refusal(error: error, code: "fed_presence_unknown", sentence: "This request was already answered or withdrawn.",
                               message: message, reason: nil)
            default:
                return Refusal(error: error, code: "fed_presence_bad_statement", sentence: "Studio couldn't check this phone's answer.",
                               message: message, reason: name)
            }
        }
        return published + [Refusal(error: .moduleError(code: "fed_busy", message: "server words must not be used"),
                                    code: "fed_busy", sentence: "Couldn't send your answer.",
                                    message: "server words must not be used", reason: nil)]
    }
}

private enum SharedPresenceFixture {
    typealias Object = [String: Any]

    static func cases() throws -> Object {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/callosum-presence-any-v1/cases.json")
        let result = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        try #require(result["version"] as? String == "presence-any-v1")
        return result
    }

    static func object(_ path: String...) throws -> Object {
        var object = try cases()
        for key in path { object = try #require(object[key] as? Object) }
        return object
    }

    static func notices(_ scenario: String = "opt_in_and_approve") throws -> [Data] {
        let key = scenario == "opt_in_and_approve" ? "notices" : "phone_notices"
        let parent = try scenario == "opt_in_and_approve" ? object(scenario, "phone_watch") : object(scenario)
        let raw = try #require(parent[key] as? [Object])
        try #require(raw.count == 2)
        return try raw.map { try JSONSerialization.data(withJSONObject: $0) }
    }
}

actor PresenceTestComputer: ManagementClient {
    struct Call: Equatable {
        let method: String
        let keys: [String]
        let text: [String: String]
    }

    private let updates = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private let session = Synchronization.Mutex<UInt64?>(1)
    /// What this computer lists in its hello on each session.
    private let features: [UInt64: Set<String>]
    private var offered: Bool
    private var refusals: [FedSubscriptionFailure] = []
    private let opener = PresenceWatchOpener()
    // Connected Devices answers `presence.answer` with the bare object.
    private var answer: Result<Data, any Error> = .success(Data("{}".utf8))
    private var outcomes: [Result<Data, any Error>] = []
    private var replacementAtDispatch: UInt64?
    private(set) var catalogChecks = 0
    private(set) var watches: [ScriptedWatch] = []
    private(set) var opens: [Call] = []
    private(set) var writes: [Call] = []
    private(set) var attempts = 0
    private(set) var lookups: [String] = []
    private(set) var dispatchVetoes = 0
    private(set) var untrackedCalls = 0

    init(offered: Bool = true, features: [UInt64: Set<String>] = [:]) {
        self.offered = offered
        self.features = features
    }

    func setOffered(_ offered: Bool) {
        self.offered = offered
        updates.continuation.yield()
    }

    private func availability() -> OperatorPresenceWatchAvailability {
        catalogChecks += 1
        return offered ? .offered : .notOffered
    }

    nonisolated func computer(id: String = PresenceWireFixture.computer, name: String = "Studio") -> OperatorPresenceService.Computer {
        .init(id: id, name: name, identity: ObjectIdentifier(self), client: self,
              availability: { await self.availability() }, changes: { self.updates.stream },
              openWatch: { try await self.openPresenceWatch() }, liveSession: { self.liveSession() })
    }

    nonisolated func liveSession() -> UInt64? { session.withLock { $0 } }

    func refuseOpens(_ errors: [FedSubscriptionFailure]) { refusals = errors }
    func reconnect() { session.withLock { $0 = 2 } }

    private func openPresenceWatch() async throws -> OperatorPresenceSubscription {
        guard let session = liveSession() else { throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost) }
        return try await opener.open(session: session, peerFeatures: features[session] ?? [],
                                     current: { self.liveSession() }) { params in
            try await self.watch(method: FedOperation.presenceWatch.rawValue, params: params)
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        opens.append(Call(method: method, keys: params.keys.sorted(), text: params.compactMapValues { $0 as? String }))
        if !refusals.isEmpty { throw refusals.removeFirst() }
        let watch = ScriptedWatch()
        watches.append(watch)
        return watch
    }

    private var statusReply: Data?
    private(set) var statusReads: [Call] = []
    func expectStatus(_ reply: Data) { statusReply = reply }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        untrackedCalls += 1
        if let statusReply, method == FedOperation.presenceRequestStatus.rawValue {
            self.statusReply = nil
            statusReads.append(Call(method: method, keys: params.keys.sorted(), text: params.compactMapValues { $0 as? String }))
            return try FedManagementClient.decodeReply(body: statusReply, method: method)
        }
        throw ManagementCallError(message: "Unexpected untracked call")
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        attempts += 1
        if let replacementAtDispatch { session.withLock { $0 = replacementAtDispatch } }
        guard dispatchAllowed?() == true else {
            dispatchVetoes += 1
            throw UndispatchedCallError(ManagementDispatchVeto())
        }
        if case .failure(let error) = answer,
           ((error as? ManagementTrackedCallError)?.underlying ?? error).provedNotSent { throw error }
        writes.append(Call(method: method, keys: params.keys.sorted(), text: params.compactMapValues { $0 as? String }))
        let body = try FedManagementClient.decodeReply(body: answer.get(), method: method)
        return ManagementTrackedReply(body: body, effect: nil)
    }

    func settle(_ outcomes: [Result<Data, any Error>]) { self.outcomes = outcomes }
    func respond(_ answer: Result<Data, any Error>) { self.answer = answer }
    func replaceSessionAtDispatch() { replacementAtDispatch = 2 }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups.append(effect)
        guard !outcomes.isEmpty else { throw FedFailure.indeterminateMutation }
        return try outcomes.removeFirst().get()
    }
}

@MainActor @Suite(.serialized)
struct OperatorPresenceTests {
    private typealias Fixture = PresenceWireFixture
    private typealias Shared = SharedPresenceFixture

    private static func approvals(signer: (any SecretApprovalSigner)? = nil, setUp: Bool = true,
                                  facts: ConfigConsentComputerFacts = Fixture.facts) -> OperatorPresenceService.Approvals {
        let registration = ConfigConsentKeyRegistry.Registration(facts: Fixture.facts, keyFingerprint: "test", session: 1)
        return .init(current: { _ in setUp ? registration : nil }, facts: { _, _ in facts },
                     signer: { _ in signer }, setUp: { _ in })
    }

    private func decode(_ bytes: Data) throws -> OperatorPresenceNotice {
        let method = FedOperation.presenceWatch.rawValue
        return try JSONDecoder().decode(OperatorPresenceNotice.self, from: FedManagementWatch.normalised(
            bytes, verbatim: FedManagementClient.verbatimReplyOperations.contains(method)))
    }

    @Test func delayedConfirmationKeepsTheSignedStatementAndCloseIdentity() throws {
        let pending = try heldRequests()
        let example = try #require(pending["answered_by_late_watch"] as? Shared.Object)
        let watch = try #require(example["watch"] as? Shared.Object)
        #expect(watch["params"] as? [String: Bool] == OperatorPresenceSubscription.parameters)
        let notices = try #require(watch["notices"] as? [Shared.Object])
        try #require(notices.count == 2)
        let start = notices[0]
        let reference = try #require(start["request_ref"] as? String)
        let control = start.filter { $0.key != "request_ref" }
        guard case .request(let request) = try decode(JSONSerialization.data(withJSONObject: start)),
              case .request(let prior) = try decode(JSONSerialization.data(withJSONObject: control)) else {
            Issue.record("Expected the delayed request with and without its notification reference")
            return
        }
        #expect(request.isShared && request.summaryMatchesHash)
        #expect(try #require(request.confirmationReference).parameters == ["request_ref": reference])
        #expect(prior.confirmationReference == nil)
        #expect(request.dismissalID(from: request.facts.computer) == prior.dismissalID(from: request.facts.computer))
        #expect(request.statement == prior.statement)
        let answer = try #require(example["answer"] as? Shared.Object)
        let sent = try #require(answer["request"] as? Shared.Object)
        let params = try #require(sent["params"] as? [String: String])
        #expect(params["request_id"] == request.id)
        let statement = try #require(request.statement)
        #expect(String(decoding: statement, as: UTF8.self) == params["statement"])
        let signature = try #require(params["signature"].flatMap { Data(base64Encoded: $0) })
        let publicHex = try #require(pending["phone_public_key_sec1_hex"] as? String)
        let publicKey = try #require(Hex.data(publicHex, length: 130))
        #expect(SecretSignature.isValid(signature, for: statement, publicKey: publicKey))
        #expect(notices[1]["request_ref"] as? String == reference)
        #expect(try decode(JSONSerialization.data(withJSONObject: notices[1])) == .ended(id: request.id, reason: "answered"))
    }

    @Test func onlyTheRecordedStatusReadCanSayTheRequestEnded() async throws {
        let pending = try heldRequests()
        let status = try #require(pending["status"] as? [Shared.Object])
        try #require(status.count == 3)
        let repaired = try #require(pending["repaired_device_not_replayed"] as? Shared.Object)
        let afterRepair = try #require(repaired["status"] as? Shared.Object)
        let computer = PresenceTestComputer()
        let expected: [ConfirmationReference.Status] = [.open, .ended, .unknown, .unknown]
        var calls: [PresenceTestComputer.Call] = []
        for (index, record) in (status + [afterRepair]).enumerated() {
            let query = try #require(record["request"] as? Shared.Object)
            let method = try #require(query["method"] as? String)
            let params = try #require(query["params"] as? [String: String])
            let raw = try #require(params["request_ref"])
            let reference = try #require(ConfirmationReference(raw))
            let reply = try #require(record["reply"] as? Shared.Object)
            await computer.expectStatus(try JSONSerialization.data(withJSONObject: reply))
            #expect(try await reference.status(on: computer) == expected[index])
            calls.append(.init(method: method, keys: ["request_ref"], text: params))
        }
        #expect(await computer.statusReads == calls)
        #expect(calls[0].text == calls[1].text)
        #expect(calls[0].text != calls[2].text)
        let reference = try #require(calls[0].text["request_ref"].flatMap(ConfirmationReference.init))
        await computer.expectStatus(Data(#"{"state":"approved"}"#.utf8))
        #expect(try await reference.status(on: computer) == .unknown)
        for bad in ["", String(repeating: "0", count: 31), String(repeating: "0", count: 33),
                    String(repeating: "A", count: 32), String(repeating: "g", count: 32)] {
            #expect(ConfirmationReference(bad) == nil)
        }
        #expect(await computer.untrackedCalls == 5)
        #expect(await computer.attempts == 0)
        #expect(await computer.writes.isEmpty)
    }

    private func heldRequests() throws -> Shared.Object {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/callosum-presence-any-v1.1/cases.json")
        let recorded = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Shared.Object)
        try #require(recorded["version"] as? String == "presence-any-v1.1")
        return recorded
    }

    @Test func theBroadcastAndTargetedPurposesNeverSubstituteForOneAnother() throws {
        let opt = try Shared.object("opt_in_and_approve", "phone_watch")
        #expect(opt["params"] as? [String: Bool] == ["any_device": true])
        let legacy = try Shared.object("opt_in_and_approve", "legacy_phone_watch")
        #expect((legacy["notices"] as? [Shared.Object])?.isEmpty == true)
        let notices = try Shared.notices()
        guard case let .request(request) = try decode(notices[0]) else { throw CancellationError() }
        #expect(request.summaryMatchesHash)
        #expect(request.facts == Fixture.facts)
        let approve = try Shared.object("opt_in_and_approve", "approve", "request", "params")
        let expected = try #require(approve["statement"] as? String)
        let signatureText = try #require(approve["signature"] as? String)
        let signature = try #require(Data(base64Encoded: signatureText))
        let publicHex = try #require(Shared.cases()["phone_public_key_sec1_hex"] as? String)
        let key = try #require(Hex.data(publicHex, length: 130))
        #expect(SecretSignature.isValid(signature, for: Data(expected.utf8), publicKey: key))
        #expect(request.statement == Data(expected.utf8))
        #expect(try decode(notices[1]) == .ended(id: request.id, reason: "answered"))
        for (caseName, field) in [("targeted", "notice"), ("group", "desktop_notice")] {
            let raw = try Shared.object("purpose_mismatch", caseName, field)
            let params = try Shared.object("purpose_mismatch", caseName, "params")
            let rejected = try #require(params["statement"] as? String)
            guard case let .request(other) = try decode(JSONSerialization.data(withJSONObject: raw)) else { throw CancellationError() }
            let actual = try #require(other.statement)
            #expect(actual != Data(rejected.utf8))
        }
    }

    @Test func aSharedPromptCanCloseWhileReadyWithoutDecliningOnTheOtherDevices() async throws {
        let computer = PresenceTestComputer()
        let defaultsName = "presence-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let notices = try Shared.notices("cancel_and_reconnect")
        let shared = OperatorPresenceService(approvals: Self.approvals(), closedDefaults: defaults, toast: { _ in })
        defer { shared.stop() }
        shared.setComputers([computer.computer()])
        shared.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(notices[0]))
        try #require(await WatchTestSupport.eventually { shared.current?.setup == .ready })
        let prompt = try #require(shared.current)
        let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { shared.perform($0, on: prompt) }
        let views = sheetViews(sheet)
        let labels = views.compactMap { ($0 as? UILabel)?.text }
        #expect(!labels.contains("Only this phone can answer this request."))
        #expect(labels.contains { $0.contains("Studio") && $0.contains(Fixture.asker) })
        let buttons = views.compactMap { $0 as? PaperButton }
        #expect(buttons.contains { $0.title == "Decline" && $0.isEnabled })
        let close = try #require(buttons.first { $0.title == "Close without answering" && $0.isEnabled })
        close.sendActions(for: .touchUpInside)
        #expect(shared.current == nil)
        #expect(await computer.attempts == 0)
        shared.stop()

        let next = PresenceTestComputer()
        let service = OperatorPresenceService(approvals: Self.approvals(), closedDefaults: defaults, toast: { _ in })
        defer { service.stop() }
        service.setComputers([next.computer()])
        service.setForeground(true)
        let replacement = try await openedWatch(next)
        let replay = try #require(Shared.object("cancel_and_reconnect")["replayed"] as? [Shared.Object])
        try #require(replay.count == 1)
        replacement.send(.notice(try JSONSerialization.data(withJSONObject: replay[0])))
        // The same fields on a direct prompt have a different signing purpose.
        replacement.send(.notice(try Fixture.request(id: prompt.request.id)))
        try #require(await WatchTestSupport.eventually { service.current != nil })
        let targeted = try #require(service.current)
        #expect(targeted.request.id == prompt.request.id)
        #expect(targeted.request.legacy != prompt.request.legacy)
        #expect(!targeted.canClose)
        #expect(await next.attempts == 0)
    }

    @Test func aSharedApprovalSignsThePhonesExactRequestAndNeverTheDesktopCopy() async throws {
        let signer = try RecordingPresenceSigner()
        let computer = PresenceTestComputer()
        let (service, prompt, _) = try await offer(computer, approvals: Self.approvals(signer: signer),
                                                    notice: Shared.notices()[0])
        defer { service.stop() }
        service.perform(.approve, on: prompt)
        try #require(await WatchTestSupport.eventually { service.current == nil })
        let expected = try #require(Shared.object("opt_in_and_approve", "approve", "request", "params")["statement"] as? String)
        let recorded = await signer.signed
        try #require(recorded.count == 1)
        #expect(recorded[0].statement == Data(expected.utf8))
        let payload = ["statement": expected, "request_id": prompt.request.id, "signature": recorded[0].signature.base64EncodedString()]
        #expect(await computer.writes == [.init(method: "callosum.presence_answer", keys: payload.keys.sorted(), text: payload)])
        #expect(await computer.untrackedCalls == 0)
    }

    @Test func sharedDeclineIsAnExplicitUnsignedAnswer() async throws {
        let computer = PresenceTestComputer()
        let signer = try RecordingPresenceSigner()
        let (service, prompt, _) = try await offer(computer, approvals: Self.approvals(signer: signer),
                                                    notice: Shared.notices("decline")[0])
        defer { service.stop() }
        service.perform(.decline, on: prompt)
        try #require(await WatchTestSupport.eventually { service.current == nil })
        let expected = try #require(Shared.object("decline", "answer", "request", "params") as? [String: String])
        #expect(expected["request_id"] == prompt.request.id)
        #expect(await computer.writes == [.init(method: "callosum.presence_answer", keys: ["answer", "request_id"], text: expected)])
        #expect(await signer.signed.isEmpty)
    }

    @Test(arguments: ["rsa_approve", "decline", "cancel_and_reconnect", "expiry"])
    func aSharedEndNoticeWhileUnlockingSendsNothing(_ scenario: String) async throws {
        let computer = PresenceTestComputer()
        let signer = try RecordingPresenceSigner(hold: true)
        let frames = try Shared.notices(scenario)
        let (service, prompt, watch) = try await offer(computer, approvals: Self.approvals(signer: signer), notice: frames[0])
        defer { service.stop(); Task { await signer.release() } }
        service.perform(.approve, on: prompt)
        try #require(await WatchTestSupport.eventually { await signer.signingIsHeld })
        watch.send(.notice(frames[1]))
        try #require(await WatchTestSupport.eventually { service.current == nil })
        await signer.release()
        try #require(await WatchTestSupport.eventually { await signer.finishedCancelled })
        #expect(await computer.attempts == 0)
    }

    @Test func aRefusedSharedSignatureStillOffersDeclineAndClose() async throws {
        let scenario = "bad_statement_then_decline"
        let refusal = try Shared.object(scenario, "bad_answer", "error")
        let code = try #require(refusal["code"] as? String)
        let refused = try Shared.object(scenario, "bad_answer", "request", "params")
        let decline = try #require(Shared.object(scenario, "decline", "request", "params") as? [String: String])
        let signer = try RecordingPresenceSigner()
        let computer = PresenceTestComputer()
        await computer.respond(.failure(FedFailure.moduleError(code: code, message: "internal text")))
        let frames = try Shared.notices(scenario)
        let (service, prompt, _) = try await offer(computer, approvals: Self.approvals(signer: signer), notice: frames[0])
        defer { service.stop() }
        service.perform(.approve, on: prompt)
        try #require(await WatchTestSupport.eventually { prompt.stage == .choosing && prompt.refusal == .badStatement })
        try #require(service.current === prompt)
        #expect(await computer.writes.first?.text["statement"] == (refused["statement"] as? String))
        let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { service.perform($0, on: prompt) }
        let buttons = sheetViews(sheet).compactMap { $0 as? PaperButton }
        #expect(buttons.filter(\.isEnabled).map(\.title) == ["Decline", "Close without answering"])
        await computer.respond(.success(Data("{}".utf8)))
        service.perform(.approve, on: prompt)
        try #require(buttons.first { $0.title == "Decline" }).sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually { service.current == nil })
        let calls = await computer.writes
        try #require(calls.count == 2)
        #expect(calls[1].text == decline)
        #expect(calls[1].keys == ["answer", "request_id"])
        #expect(await signer.signed.count == 1)
        #expect(try decode(frames[1]) == .ended(id: prompt.request.id, reason: "answered"))
    }

    @Test(arguments: ["fed_presence_already_answered", "fed_presence_unknown", "fed_presence_expired"])
    func theLosingSharedPhoneCannotAnswerAgain(_ code: String) async throws {
        let computer = PresenceTestComputer()
        await computer.respond(.failure(FedFailure.moduleError(code: code, message: "internal text")))
        var toasts: [String] = []
        let notices = try Shared.notices()
        let (service, prompt, watch) = try await offer(computer, notice: notices[0], toast: { toasts.append($0) })
        defer { service.stop() }
        service.perform(.decline, on: prompt)
        try #require(await WatchTestSupport.eventually { service.current == nil })
        try #require(toasts.count == 1)
        #expect(!toasts[0].contains("internal text"))
        watch.send(.notice(notices[0]))
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current?.request.id == Fixture.id })
        service.perform(.decline, on: prompt)
        #expect(await computer.attempts == 1)
    }

    @Test func aBrokenNewBroadcastLeavesTheTargetedCheckAndItsWatchInPlace() async throws {
        let computer = PresenceTestComputer()
        let (service, targeted, watch) = try await offer(computer)
        defer { service.stop() }
        var broken = try #require(JSONSerialization.jsonObject(with: Shared.notices()[0]) as? Shared.Object)
        broken["computer_name"] = "  "
        watch.send(.notice(try JSONSerialization.data(withJSONObject: broken)))
        try #require(await WatchTestSupport.eventually { service.unreadableNotices == 1 })
        try #require(service.current === targeted && !watch.cancelCalled)
        let next = try Shared.notices("decline")
        watch.send(.notice(next[0]))
        watch.send(.notice(try Fixture.ended()))
        guard case .request(let request) = try decode(next[0]) else { throw CancellationError() }
        try #require(await WatchTestSupport.eventually { service.current?.request.legacy == request })
        #expect(await computer.watches.count == 1)
        #expect(await computer.attempts == 0)
    }

    @Test func sharedExpiryDuringUnlockReleasesTheNextCheckWithoutWaitingForTheGracePeriod() async throws {
        let signer = try RecordingPresenceSigner(hold: true)
        let computer = PresenceTestComputer()
        let deadline = Date(timeIntervalSince1970: Double(Fixture.expiry) / 1000)
        let clock = PresenceTestClock(now: deadline.addingTimeInterval(-1))
        let (service, first, watch) = try await offer(computer, approvals: Self.approvals(signer: signer),
            timing: clock.timing, notice: Shared.notices()[0])
        defer { service.stop(); Task { await signer.release() } }
        service.perform(.approve, on: first)
        try #require(await WatchTestSupport.eventually { await signer.signingIsHeld })
        let next = try Fixture.request(expiryText: String(Fixture.expiry + 60_000))
        watch.send(.notice(next))
        clock.set(deadline)
        try #require(await WatchTestSupport.eventually { first.pastDeadline })
        await signer.release()
        try #require(await WatchTestSupport.eventually { await signer.finishedCancelled })
        try #require(await WatchTestSupport.eventually { service.current?.request.id == Fixture.id })
        #expect(service.current?.canAnswer == true)
        #expect(await computer.attempts == 0)
    }

    @Test func aReviewUsesReviewModeNotTheSummaryOnlySheet() async throws {
        let computer = PresenceTestComputer()
        let receipt = PresenceReviewFixture.receipt
        let timing = OperatorPresenceService.Timing(now: { receipt.wall }, monotonicNow: { receipt.monotonic })
        let (service, targeted, watch) = try await offer(computer, timing: timing)
        defer { service.stop() }
        let review = try PresenceReviewFixture.object("any_approve", "notice")
        let id = try #require(review["request_id"] as? String)
        watch.send(.notice(try PresenceReviewFixture.bytes(review)))
        let nextID = "00000000000000000000000000000011"
        watch.send(.notice(try Fixture.request(id: nextID)))
        try #require(await WatchTestSupport.eventually { service.queuedRequestIDsForTesting.last == nextID })
        #expect(service.queuedRequestIDsForTesting == [targeted.request.id, id, nextID])
        watch.send(.notice(try Fixture.ended()))
        try #require(await WatchTestSupport.eventually { service.current?.request.review?.id == id })
        #expect(service.current?.request.legacy == nil)
        #expect(service.unreadableNotices == 0)
        #expect(await computer.attempts == 0)
    }

    @Test func reviewApprovalDoesNotUseASignatureReturnedAfterTheDeadline() async throws {
        let clock = PresenceTestClock(now: PresenceReviewFixture.receipt.wall)
        let receipt = clock.timing.moment
        let notice = try PresenceReviewFixture.object("expired", "notice")
        let remaining = try #require(notice["remaining_ms"] as? Int64)
        let review = try PresenceReviewFixture.review(notice, receivedAt: receipt)
        let computer = PresenceTestComputer().computer()
        let signer = try RecordingPresenceSigner(hold: true)
        defer { Task { await signer.release() } }
        func now() -> OperatorPresenceMoment { clock.timing.moment }

        let answer = Task {
            try await review.approve(on: computer, session: 1, approvals: Self.approvals(signer: signer),
                                     context: ApprovalAuthenticationContext(reason: VerificationWords.title),
                                     isCurrent: { true }, now: now)
        }
        try #require(await WatchTestSupport.eventually { await signer.signingIsHeld })
        clock.count(.milliseconds(remaining))
        await signer.release()
        #expect(try await answer.value == nil)
        #expect(await signer.signed.count == 1)

        let lateSigner = try RecordingPresenceSigner()
        let late = try await review.approve(on: computer, session: 1, approvals: Self.approvals(signer: lateSigner),
                                            context: ApprovalAuthenticationContext(reason: VerificationWords.title),
                                            isCurrent: { true }, now: now)
        #expect(late == nil)
        #expect(await lateSigner.signed.isEmpty)
    }

    @Test(arguments: ["device_fingerprint", "pairing_id"])
    func anotherDevicesCopyOnTheSameComputerCannotSignOrDecline(_ field: String) async throws {
        let signer = try RecordingPresenceSigner()
        let computer = PresenceTestComputer()
        var wrong = try #require(JSONSerialization.jsonObject(with: Shared.notices()[0]) as? Shared.Object)
        let desktop = try Shared.object("purpose_mismatch", "group", "desktop_notice")
        let other = try #require(desktop[field] as? String)
        try #require(wrong[field] as? String != other)
        wrong[field] = other
        let (service, prompt, _) = try await offer(computer, approvals: Self.approvals(signer: signer),
            notice: JSONSerialization.data(withJSONObject: wrong))
        defer { service.stop() }
        for action in [OperatorPresenceService.Action.approve, .decline] {
            prompt.refusal = nil
            service.perform(action, on: prompt)
            try #require(await WatchTestSupport.eventually { prompt.stage == .choosing && prompt.refusal == .notVerified })
        }
        #expect(await signer.signed.isEmpty)
        #expect(await computer.attempts == 0)
    }

    @Test(arguments: [false, true])
    func sharedRefusalsFollowTheCallThroughReadBackAndReconnection(answeredElsewhere: Bool) async throws {
        let computer = PresenceTestComputer()
        let signer = try RecordingPresenceSigner()
        let code = answeredElsewhere ? "fed_presence_already_answered" : "fed_presence_bad_statement"
        let source = ManagementModuleSource(moduleID: "callosum", prefrontalModuleID: "prefrontal")
        let failure = FedFailure.moduleError(code: code, message: "not for display")
        let attributed = source.attributing(FedManagementClient.hostRefusalError(failure) ?? failure)
        await computer.respond(.failure(ManagementTrackedCallError(effect: "first", underlying: URLError(.timedOut))))
        await computer.settle([.failure(attributed)])
        let notice = try Shared.notices()[0]
        let (service, prompt, _) = try await offer(computer, approvals: Self.approvals(signer: signer), notice: notice)
        defer { service.stop() }
        service.perform(.approve, on: prompt)
        try #require(await WatchTestSupport.eventually {
            answeredElsewhere ? service.current == nil : (prompt.stage == .choosing && prompt.refusal == .badStatement)
        })
        #expect(await computer.lookups == ["first"])
        service.setForeground(false)
        service.setForeground(true)
        try #require(await WatchTestSupport.eventually { await computer.watches.count == 2 })
        let second = try #require(await computer.watches.last)
        second.send(.notice(notice))
        second.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current?.setup == .ready })
        let shown = try #require(service.current)
        if !answeredElsewhere {
            try #require(shown.request.legacy == prompt.request.legacy)
            let sheet = OperatorPresenceSheet(prompt: shown, category: .large) { service.perform($0, on: shown) }
            let buttons = sheetViews(sheet).compactMap { $0 as? PaperButton }
            #expect(buttons.filter(\.isEnabled).map(\.title) == ["Decline", "Close without answering"])
            service.perform(.approve, on: shown)
            service.perform(.close, on: shown)
        }
        try #require(await WatchTestSupport.eventually { service.current?.request.id == Fixture.id })
        #expect(await signer.signed.count == 1)
        #expect(await computer.attempts == 1)
    }

    @Test func aMalformedBroadcastIsNeverReinterpretedAsTargeted() throws {
        let raw = try #require(JSONSerialization.jsonObject(with: Shared.notices()[0]) as? Shared.Object)
        for marker in [nil, NSNull(), false, "true", 1] as [Any?] {
            var input = raw
            input["any_device"] = marker
            let bytes = try JSONSerialization.data(withJSONObject: input)
            #expect(throws: DecodingError.self) { try decode(bytes) }
        }
        for name in [nil, NSNull(), true, "", " \n"] as [Any?] {
            var input = raw
            input["computer_name"] = name
            let bytes = try JSONSerialization.data(withJSONObject: input)
            #expect(throws: DecodingError.self) { try decode(bytes) }
        }
    }

    @Test func aDifferentPairedComputerCannotPresentTheBroadcast() async throws {
        let computer = PresenceTestComputer()
        let signer = try RecordingPresenceSigner()
        let service = OperatorPresenceService(approvals: Self.approvals(signer: signer), toast: { _ in })
        defer { service.stop() }
        service.setComputers([computer.computer()])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        var other = try #require(JSONSerialization.jsonObject(with: Shared.notices()[0]) as? Shared.Object)
        other["computer"] = String(repeating: "02", count: 32)
        watch.send(.notice(try JSONSerialization.data(withJSONObject: other)))
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current != nil })
        #expect(service.current?.request.id == Fixture.id)
        #expect(await computer.attempts == 0)
        #expect(await signer.signed.isEmpty)
    }

    @Test func cancellingTheOwnerCheckLeavesTheSharedRequestToOtherDevices() async throws {
        let maker = SoftwareApprovalKeyMaker()
        let key = try maker.makeKey()
        maker.signingRefusal = .authenticationRefused
        let signer = maker.signer(keyData: key.keyData, publicKey: key.publicKey)
        let computer = PresenceTestComputer()
        let (service, prompt, _) = try await offer(computer, approvals: Self.approvals(signer: signer),
                                                    notice: Shared.notices()[0])
        defer { service.stop() }
        service.perform(.approve, on: prompt)
        try #require(await WatchTestSupport.eventually { service.current == nil })
        #expect(maker.signatures == 0)
        #expect(await computer.attempts == 0)
    }

    @Test func noticeShapesAndStatementBytes() throws {
        let statement = try #require(Fixture.answer("approve")["statement"])
        for expiry in [nil, String(Fixture.expiry)] {
            guard case .request(let request) = try decode(Fixture.request(expiryText: expiry)) else {
                Issue.record("Expected a request notice")
                continue
            }
            #expect(request.id == Fixture.id)
            #expect(request.askedBy == Fixture.asker)
            #expect(request.summary == Fixture.summary)
            #expect(request.summaryMatchesHash)
            #expect(request.facts == Fixture.facts)
            #expect(request.expiresAtMs == Fixture.expiry)
            #expect(request.statement == Data(statement.utf8))
        }
        #expect(try decode(Fixture.ended()) == .ended(id: Fixture.id, reason: "answered"))
        for reason in ["expired", "withdrawn", "unrecognized"] {
            #expect(try decode(Fixture.ended(reason: reason)) == .ended(id: Fixture.id, reason: reason))
        }
    }

    @Test func refusalsUseOnlyTheirCodes() throws {
        for sample in try Fixture.refusals() {
            let error: any Error = sample.error
            let tracked = ManagementTrackedCallError(effect: nil, underlying: error)
            let refusal = try #require(OperatorPresenceRefusal(error: tracked))
            #expect(refusal.code == sample.code)
            #expect(refusal.sentence(computer: "Studio") == sample.sentence)
            if let reason = sample.reason {
                guard case .object(let detail)? = error.managementDetail else {
                    Issue.record("Expected refusal detail for \(reason)"); continue
                }
                #expect(detail["reason"] == .string(reason))
            } else {
                #expect(error.managementDetail == nil)
            }
        }
    }

    @Test func aRolledBackComputerKeepsTargetedPromptsUntilReconnect() async throws {
        let computer = PresenceTestComputer()
        let link = computer.computer()
        let refusal = FedSubscriptionFailure(reason: .init(rawValue: "fed_bad_request"), source: .peer)
        await computer.refuseOpens([refusal])
        let first = try await link.openWatch()
        #expect(first.session == 1)
        #expect(await computer.opens.map(\.keys) == [["any_device"], []])
        await first.watch.cancel()
        let second = try await link.openWatch()
        #expect(second.session == 1)
        #expect(await computer.opens.map(\.keys) == [["any_device"], [], []])
        await second.watch.cancel()
        await computer.reconnect()
        let third = try await link.openWatch()
        #expect(third.session == 2)
        #expect(await computer.opens.map(\.keys) == [["any_device"], [], [], ["any_device"]])
        await third.watch.cancel()
        #expect(await computer.attempts == 0)
    }

    @Test func targetedOnlyWatchStillPresentsItsOwnRequestsAndIgnoresSharedOnes() async throws {
        let computer = PresenceTestComputer()
        await computer.refuseOpens([.init(reason: .init(rawValue: "fed_bad_request"), source: .peer)])
        let service = OperatorPresenceService(approvals: Self.approvals(), toast: { _ in })
        defer { service.stop() }
        service.setComputers([computer.computer()])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Shared.notices()[0]))
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current != nil })
        #expect(service.current?.request.id == Fixture.id)
        #expect(service.current?.request.isShared == false)
        #expect(await computer.watches.count == 1)
        #expect(await computer.opens.map(\.keys) == [["any_device"], []])
        #expect(await computer.attempts == 0)
    }

    @Test func onlyThePeerOpeningRefusalCanSelectATargetedWatch() async throws {
        let computer = PresenceTestComputer()
        let link = computer.computer()
        let refusal = FedSubscriptionFailure(reason: .init(rawValue: "fed_bad_request"), source: .peer)
        for error in [FedSubscriptionFailure(reason: refusal.reason),
                      .init(reason: .init(rawValue: "fed_not_exposed"), source: .peer),
                      .init(reason: .init(rawValue: "fed_subscription_limit"), source: .peer)] {
            await computer.refuseOpens([error])
            await #expect(throws: ManagementWatchEnd(reason: error.reason.rawValue)) { try await link.openWatch() }
        }
        #expect(await computer.watches.isEmpty)
        #expect(await computer.opens.map(\.keys) == Array(repeating: ["any_device"], count: 3))
        await computer.refuseOpens([refusal, refusal])
        await #expect(throws: ManagementWatchEnd(reason: "fed_bad_request")) { try await link.openWatch() }
        #expect(await computer.watches.isEmpty)
        let next = try await link.openWatch()
        #expect(!next.includesShared)
        #expect(await computer.opens.map(\.keys) == Array(repeating: ["any_device"], count: 4) + [[], []])
        await next.watch.cancel()
        #expect(await computer.attempts == 0)
    }

    @Test func anEndAfterAcceptanceCannotChangeTheNextOpen() async throws {
        let computer = PresenceTestComputer()
        let link = computer.computer()
        let opened = try await link.openWatch()
        let watch = try await openedWatch(computer)
        let end = ManagementWatchEnd(reason: ManagementWatchEnd.moduleError, moduleErrorCode: "fed_bad_request")
        watch.send(.ended(end))
        var iterator = opened.watch.events.makeAsyncIterator()
        guard case .ended(let actual) = await iterator.next() else { Issue.record("Missing end"); return }
        #expect(actual == end)
        let next = try await link.openWatch()
        #expect(next.includesShared)
        #expect(await computer.opens.map(\.keys) == [["any_device"], ["any_device"]])
        await next.watch.cancel()
    }

    @Test func losingTheConnectionDuringOpenNeverRetriesOnItsReplacement() async throws {
        let opener = PresenceWatchOpener()
        let computer = PresenceTestComputer()
        let current: @Sendable () -> UInt64? = { computer.liveSession() }
        let lost = ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
        let attempts = Mutex(0)
        await #expect(throws: lost) {
            try await opener.open(session: 1, peerFeatures: [], current: current) { _ in
                attempts.withLock { $0 += 1 }
                await computer.reconnect()
                throw FedSubscriptionFailure(reason: .init(rawValue: "fed_bad_request"), source: .peer)
            }
        }
        #expect(attempts.withLock { $0 } == 1)
        let next = try await opener.open(session: 2, peerFeatures: [], current: current) { params in
            try await computer.watch(method: FedOperation.presenceWatch.rawValue, params: params)
        }
        #expect(next.includesShared)
        #expect(await computer.opens.map(\.keys) == [["any_device"]])
        await next.watch.cancel()
    }

    @Test func cancellingDuringTheRefusalDoesNotReopenOrRememberTheOldChoice() async throws {
        let opener = PresenceWatchOpener()
        let attempts = Mutex(0)
        let task = Task {
            try await opener.open(session: 1, peerFeatures: [], current: { 1 }) { _ in
                attempts.withLock { $0 += 1 }
                withUnsafeCurrentTask { $0?.cancel() }
                throw FedSubscriptionFailure(reason: .init(rawValue: "fed_bad_request"), source: .peer)
            }
        }
        await #expect(throws: ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)) { try await task.value }
        #expect(attempts.withLock { $0 } == 1)
        let next = try await opener.open(session: 1, peerFeatures: [], current: { 1 }) { params in
            #expect(params == ["any_device": true])
            return ScriptedWatch()
        }
        await next.watch.cancel()
    }

    @Test func aTargetedOpenThatOutlivesItsConnectionIsCancelled() async throws {
        let opener = PresenceWatchOpener()
        let computer = PresenceTestComputer()
        let stale = ScriptedWatch()
        await #expect(throws: ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)) {
            try await opener.open(session: 1, peerFeatures: [], current: { computer.liveSession() }) { params in
                if !params.isEmpty {
                    throw FedSubscriptionFailure(reason: .init(rawValue: "fed_bad_request"), source: .peer)
                }
                await computer.reconnect()
                return stale
            }
        }
        #expect(stale.cancelCalled)
        #expect(await computer.attempts == 0)
    }

    @Test func callosumRoutingPreservesExactParameterSets() throws {
        let watch = try Shared.object("opt_in_and_approve", "phone_watch")
        #expect(OperatorPresenceSubscription.parameters == (watch["params"] as? [String: Bool]))
        let shapes: [(FedOperation, [String: any Sendable])] = [
            (.presenceWatch, [:]), (.presenceWatch, OperatorPresenceSubscription.parameters),
            (.presenceRequestStatus, ["request_ref": String(repeating: "a", count: 32)]),
            (.presenceAnswer, try Fixture.answer("approve")),
            (.presenceAnswer, try Fixture.answer("unsigned_decline")),
        ]
        for (method, params) in shapes {
            #expect(FedManagementClient.moduleOverrides[method.rawValue] == "callosum")
            #expect(FedManagementClient.verbatimReplyOperations.contains(method.rawValue))
            let actual = try FedManagementClient.wireParams(params, harness: "ambient", sessionID: "ambient",
                                                             callerDirectory: "ambient", method: method.rawValue)
            #expect(try actual == .snapshot(params))
        }
        #expect(FedOperation.presenceAnswer.isMutation)
        #expect(!FedOperation.presenceWatch.isMutation)
        #expect(!FedOperation.presenceRequestStatus.isMutation)
    }

    @Test func publishedApproveAndSignedDeclineAreCanonicalAndVerifyWithThePublishedKey() throws {
        let cases = try Fixture.cases()
        #expect(cases["version"] as? String == "presence-v1")
        let publicHex = try #require(cases["approval_public_key_sec1_hex"] as? String)
        let publicKey = try #require(Hex.data(publicHex, length: 130))
        let approve = try Fixture.answer("approve")
        let decline = try #require(cases["signed_decline"] as? [String: Any])
        let declineNotice = try #require(decline["notice"] as? [String: Any])
        let declineParams = try #require(decline["params"] as? [String: String])
        for (params, notice, answer) in [(approve, try Fixture.request(), "approve"),
                                         (declineParams, try JSONSerialization.data(withJSONObject: declineNotice), "decline")] {
            guard case .request(let request) = try decode(notice) else { Issue.record("Expected a request"); return }
            let statement = try #require(params["statement"])
            let signatureText = try #require(params["signature"])
            let signature = try #require(Data(base64Encoded: signatureText))
            #expect(params["request_id"] == request.id)
            #expect(SecretSignature.isValid(signature, for: Data(statement.utf8), publicKey: publicKey))
            let approval = try #require(request.statement)
            if answer == "approve" {
                #expect(approval == Data(statement.utf8))
            } else {
                // Verify the server's signed decline format without teaching
                // the phone to sign declines: the phone always sends them unsigned.
                var fields = try #require(JSONSerialization.jsonObject(with: approval) as? [String: Any])
                fields["answer"] = "decline"
                #expect(SecretCanonicalJSON.encode(fields) == Data(statement.utf8))
            }
        }
    }

    @Test func mismatchDoesNotSignOrSendAndDeclineHasNoSignatureOrStatement() async throws {
        let computer = PresenceTestComputer()
        let signer = try RecordingPresenceSigner()
        let service = OperatorPresenceService(approvals: Self.approvals(signer: signer), toast: { _ in })
        defer { service.stop() }
        service.setComputers([computer.computer()])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Fixture.request(summary: "tampered")))
        try #require(await WatchTestSupport.eventually { service.current?.setup == .ready })
        let first = try #require(service.current)
        service.perform(.approve, on: first)
        try #require(await WatchTestSupport.eventually { first.refusal == .notVerified })
        #expect(await computer.writes.isEmpty)
        #expect(await signer.signed.isEmpty)
        #expect(service.current === first)

        service.perform(.decline, on: first)
        try #require(await WatchTestSupport.eventually { service.current == nil })
        #expect(await computer.writes == [.init(method: "callosum.presence_answer", keys: ["answer", "request_id"],
                                                text: ["answer": "decline", "request_id": Fixture.id])])
        #expect(await signer.signed.isEmpty)
        #expect(await computer.untrackedCalls == 0)
    }

    @Test func approveSendsExactStatementAndBase64DERFromTheFakeSigner() async throws {
        let computer = PresenceTestComputer()
        let signer = try RecordingPresenceSigner()
        let service = OperatorPresenceService(approvals: Self.approvals(signer: signer), toast: { _ in })
        defer { service.stop() }
        service.setComputers([computer.computer()])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current?.setup == .ready })
        service.perform(.approve, on: try #require(service.current))
        try #require(await WatchTestSupport.eventually { service.current == nil })
        let call = try #require(await computer.writes.first)
        #expect(call.method == "callosum.presence_answer")
        #expect(call.keys == ["request_id", "signature", "statement"])
        #expect(call.text["request_id"] == Fixture.id)
        let expected = try #require(Fixture.answer("approve")["statement"])
        #expect(call.text["statement"] == expected)
        let signed = try #require(await signer.signed.first)
        #expect(signed.statement == Data(expected.utf8))
        #expect(call.text["signature"] == signed.signature.base64EncodedString())
        #expect(await computer.untrackedCalls == 0)
    }

    @Test func foregroundOpensOnlyOfferedWatchesReopensAfterLossAndClosesOnBackground() async throws {
        let offered = PresenceTestComputer()
        let absent = PresenceTestComputer(offered: false)
        let service = OperatorPresenceService(approvals: Self.approvals(), toast: { _ in })
        defer { service.stop() }
        service.setComputers([offered.computer(), absent.computer(id: "other-computer")])
        #expect(await offered.catalogChecks == 0)
        service.setForeground(true)
        let first = try await openedWatch(offered)
        try #require(await WatchTestSupport.eventually { await absent.catalogChecks > 0 })
        #expect(await absent.opens.isEmpty)
        #expect(await offered.opens == [.init(method: "callosum.presence_watch", keys: ["any_device"], text: [:])])

        await absent.setOffered(true)
        let nowOffered = try await openedWatch(absent)
        first.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)))
        try #require(await WatchTestSupport.eventually(seconds: 5) { await offered.opens.count == 2 })
        let replacement = try #require(await offered.watches.last)
        #expect(first.cancelCalled)
        service.setForeground(false)
        #expect(await WatchTestSupport.eventually { replacement.cancelCalled && nowOffered.cancelCalled })
    }

    @Test func watchLossDropsAllOfItsPromptsWithoutToastAndAllowsReplay() async throws {
        let computer = PresenceTestComputer()
        let other = PresenceTestComputer()
        var toasts: [String] = []
        let service = OperatorPresenceService(approvals: Self.approvals(), toast: { toasts.append($0) })
        defer { service.stop() }
        service.setComputers([computer.computer(), other.computer(id: "other-computer")])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        let otherWatch = try await openedWatch(other)
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current?.request.id == Fixture.id })
        let stale = try #require(service.current)
        watch.send(.notice(try Fixture.request(id: "also-lost")))
        otherWatch.send(.notice(try Fixture.request(id: "still-watched")))
        watch.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)))
        try #require(await WatchTestSupport.eventually { service.current?.request.id == "still-watched" })
        #expect(toasts.isEmpty)
        try #require(await WatchTestSupport.eventually(seconds: 5) { await computer.watches.count == 2 })
        let reopened = try #require(await computer.watches.last)
        otherWatch.send(.notice(try Fixture.ended(id: "still-watched")))
        try #require(await WatchTestSupport.eventually { service.current == nil })
        let replay = try Fixture.replay()
        #expect(replay.count == 1)
        for notice in replay { reopened.send(.notice(notice)) }
        try #require(await WatchTestSupport.eventually { service.current?.request.id == Fixture.id })
        #expect(service.current !== stale)
        #expect(!otherWatch.cancelCalled)
    }

    @Test func changingOneComputerKeepsTheOtherWatchOpenAndMalformedNoticeEndsOnlyItsWatch() async throws {
        let first = PresenceTestComputer()
        let changed = PresenceTestComputer()
        let unchanged = PresenceTestComputer()
        let service = OperatorPresenceService(approvals: Self.approvals(), toast: { _ in })
        defer { service.stop() }
        service.setComputers([first.computer(), unchanged.computer(id: "unchanged")])
        service.setForeground(true)
        let oldWatch = try await openedWatch(first)
        let keptWatch = try await openedWatch(unchanged)
        service.setComputers([changed.computer(), unchanged.computer(id: "unchanged")])
        let changedWatch = try await openedWatch(changed)
        #expect(oldWatch.cancelCalled)
        #expect(!keptWatch.cancelCalled)
        #expect(await unchanged.watches.count == 1)

        changedWatch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current?.request.id == Fixture.id })
        changedWatch.send(.notice(Data(#"{"request_id":"unreadable"}"#.utf8)))
        try #require(await WatchTestSupport.eventually { changedWatch.cancelCalled })
        #expect(service.unreadableNotices == 1)
        #expect(service.current == nil)
        try #require(await WatchTestSupport.eventually(seconds: 5) { await changed.watches.count == 2 })
        #expect(await unchanged.watches.count == 1)
        let replacement = try #require(await changed.watches.last)
        service.stop()
        #expect(await WatchTestSupport.eventually { replacement.cancelCalled && keptWatch.cancelCalled })
    }

    @Test func terminalRefusalsToastAndInlineRefusalsShowOnlyTheirSentence() async throws {
        for sample in try Fixture.refusals() {
            let computer = PresenceTestComputer()
            await computer.respond(.failure(sample.error))
            var toasts: [String] = []
            let (service, prompt, _) = try await offer(computer, toast: { toasts.append($0) })
            defer { service.stop() }
            service.perform(.decline, on: prompt)
            if sample.code == "fed_presence_unknown" || sample.code == "fed_presence_expired" {
                #expect(await WatchTestSupport.eventually { service.current == nil })
                #expect(toasts == [sample.sentence])
            } else {
                try #require(await WatchTestSupport.eventually { prompt.refusal != nil && prompt.stage == .choosing })
                #expect(service.current === prompt)
                let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { _ in }
                let views = sheetViews(sheet)
                let copy = views.compactMap { ($0 as? UILabel)?.text }
                #expect(!copy.contains { $0.contains(sample.code) })
                #expect(!views.contains { $0.accessibilityLabel == "Details" })
                #expect(copy.contains(sample.sentence))
                #expect(!copy.contains(sample.message))
                if let reason = sample.reason { #expect(!copy.contains(reason)) }
                #expect(toasts.isEmpty)
            }
        }
    }

    @Test func lostReplyReadsOnlyTheSameEffectUntilSuccess() async throws {
        let computer = PresenceTestComputer()
        await computer.respond(.failure(ManagementTrackedCallError(effect: "effect", underlying: URLError(.networkConnectionLost))))
        await computer.settle([.failure(FedFailure.indeterminateMutation), .failure(URLError(.timedOut)),
                               .success(Data("{}".utf8))])
        let (service, prompt, _) = try await offer(computer, timing: .init(readBackDelay: .milliseconds(5)))
        defer { service.stop() }
        service.perform(.decline, on: prompt)
        #expect(await WatchTestSupport.eventually { service.current == nil })
        #expect(await computer.lookups == ["effect", "effect", "effect"])
        #expect(await computer.writes.count == 1)
    }

    @Test func readBackNotSentLetsThePersonChooseAndReadBackRefusalCloses() async throws {
        for terminal in [false, true] {
            let computer = PresenceTestComputer()
            let code = "fed_presence_unknown"
            await computer.respond(.failure(ManagementTrackedCallError(effect: "effect", underlying: URLError(.networkConnectionLost))))
            let outcome: any Error = terminal ? ManagementCallError(message: "unused", code: code)
                : FedFailure.mutationNotSent(code: "not_sent")
            await computer.settle([.failure(outcome)])
            var toasts: [String] = []
            let (service, prompt, _) = try await offer(computer, toast: { toasts.append($0) })
            defer { service.stop() }
            service.perform(.decline, on: prompt)
            if terminal {
                #expect(await WatchTestSupport.eventually { service.current == nil })
                #expect(toasts == ["This request was already answered or withdrawn."])
            } else {
                try #require(await WatchTestSupport.eventually { await computer.lookups.count == 1 })
                #expect(await WatchTestSupport.eventually { prompt.stage == .choosing })
                #expect(service.current === prompt)
                #expect(toasts.isEmpty)
            }
            #expect(await computer.writes.count == 1)
        }
    }

    @Test func absentEffectIsNotPermissionToAnswerAgainButUndispatchedIs() async throws {
        for undispatched in [false, true] {
            let computer = PresenceTestComputer()
            let cause: any Error = undispatched ? UndispatchedCallError(ManagementDispatchVeto()) : URLError(.networkConnectionLost)
            await computer.respond(.failure(ManagementTrackedCallError(effect: nil, underlying: cause)))
            let (service, prompt, _) = try await offer(computer)
            defer { service.stop() }
            service.perform(.decline, on: prompt)
            if undispatched {
                try #require(await WatchTestSupport.eventually { await computer.attempts == 1 })
                #expect(await WatchTestSupport.eventually { prompt.canAnswer })
                #expect(await computer.writes.isEmpty)
            } else {
                try #require(await WatchTestSupport.eventually { prompt.stage == .awaitingEnd })
                #expect(!prompt.canAnswer)
                service.perform(.decline, on: prompt)
                #expect(await computer.writes.count == 1)
            }
            #expect(await computer.lookups.isEmpty)
        }
    }

    @Test func aFailedDeclineHasAnExitThatSendsNoAnswer() async throws {
        let computer = PresenceTestComputer()
        let approvals = OperatorPresenceService.Approvals(current: { _ in nil }, facts: { _, _ in nil },
            signer: { _ in Issue.record("Unexpected signing attempt"); return nil }, setUp: { _ in })
        let (service, prompt, _) = try await offer(computer, approvals: approvals)
        defer { service.stop() }
        let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { service.perform($0, on: prompt) }
        func button(_ title: String) throws -> PaperButton {
            try #require(sheetViews(sheet).compactMap { $0 as? PaperButton }.first { $0.title == title })
        }
        try button("Decline").sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually { prompt.refusal != nil && prompt.stage == .choosing })
        #expect(await computer.attempts == 0)
        let exit = try button("Close without answering")
        #expect(exit.isEnabled)
        exit.sendActions(for: .touchUpInside)
        #expect(service.current == nil)
        #expect(await computer.attempts == 0)
        #expect(await computer.writes.isEmpty)
    }

    @Test func aFailedOwnerCheckAlsoHasAnExitWithoutSending() async throws {
        let maker = SoftwareApprovalKeyMaker()
        let key = try maker.makeKey()
        maker.signingRefusal = .authenticationRefused
        let signer = maker.signer(keyData: key.keyData, publicKey: key.publicKey)
        let registration = ConfigConsentKeyRegistry.Registration(facts: Fixture.facts, keyFingerprint: "test", session: 1)
        var requested = false
        let approvals = OperatorPresenceService.Approvals(current: { _ in registration }, facts: { _, _ in Fixture.facts },
            signer: { _ in requested = true; return signer }, setUp: { _ in })
        let computer = PresenceTestComputer()
        let (service, prompt, _) = try await offer(computer, approvals: approvals)
        defer { service.stop() }
        service.perform(.approve, on: prompt)
        try #require(await WatchTestSupport.eventually { requested && prompt.stage == .choosing })
        #expect(maker.signatures == 0)
        #expect(await computer.attempts == 0)
        let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { service.perform($0, on: prompt) }
        let labels = sheetViews(sheet).compactMap { ($0 as? UILabel)?.text }
        #expect(labels.contains("Nothing was approved. Verifying it’s you didn’t complete."))
        let buttons = sheetViews(sheet).compactMap { $0 as? PaperButton }
        let exit = try #require(buttons.first { $0.title == "Close without answering" })
        exit.sendActions(for: .touchUpInside)
        #expect(service.current == nil)
        #expect(await computer.attempts == 0)
    }

    @Test func theSheetDistinguishesVerificationFromSending() async throws {
        let (service, prompt, _) = try await offer(PresenceTestComputer(), approvals: Self.approvals(setUp: true))
        defer { service.stop() }
        let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { _ in }
        func lines(_ stage: OperatorPresencePrompt.Stage) -> [String] {
            prompt.stage = stage
            sheet.refresh()
            return sheetViews(sheet).compactMap { ($0 as? UILabel)?.text }
        }
        #expect(lines(.authenticating).contains("Waiting for you to verify it’s you…"))
        let sending = lines(.approving)
        #expect(sending.contains("Approving…"))
        #expect(!sending.contains("Waiting for you to verify it’s you…"))
    }

    @Test func theVaultsRecordedConfirmationSummariesReachVerifyItsYou() throws {
        // The vault records its request to the confirmation service, not the
        // service's notice to the phone. Use a recorded targeted notice as the envelope.
        let template = try #require(try Fixture.cases()["notice"] as? [String: Any])
        let cases = try ManageSamples.cases().filter { $0.confirm != nil }
        #expect(cases.count == 30)
        let source = PresenceTestComputer().computer(name: "Work MacBook")
        for recorded in cases {
            let confirm = try #require(recorded.confirm)
            let summary = try #require(confirm["summary"] as? String)
            #expect(confirm["op"] as? String == "operator.confirm")
            #expect(confirm["operation"] as? String == recorded.operation)
            var notice = template
            notice["summary"] = summary
            notice["summary_sha256"] = "sha256:" + SHA256.hash(data: Data(summary.utf8)).map { String(format: "%02x", $0) }.joined()
            guard case let .request(request) = try OperatorPresenceNotice.decode(ManageSamples.json(notice)) else {
                Issue.record("Expected a targeted notice for \(recorded.operation) \(recorded.name)")
                continue
            }
            #expect(request.summary == summary && request.summaryMatchesHash && !request.isShared)

            let prompt = OperatorPresencePrompt(request, computer: source, session: 1)
            prompt.setup = .ready
            let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { _ in }
            let views = sheetViews(sheet)
            let labels = views.compactMap { ($0 as? UILabel)?.text }
            #expect(labels.contains("Verify it’s you"))
            #expect(labels.contains(summary), "\(recorded.operation) \(recorded.name)")
            let approve = try #require(views.compactMap { $0 as? PaperButton }.first { $0.title == "Verify it’s you to approve" })
            #expect(approve.isEnabled)
        }
    }

    @Test func noKeySheetKeepsTheSummaryAndDeclineAndSendsNoSignature() async throws {
        let computer = PresenceTestComputer()
        let expected = try Fixture.answer("unsigned_decline")
        let id = try #require(expected["request_id"])
        let (service, prompt, _) = try await offer(computer, approvals: Self.approvals(setUp: false), requestID: id)
        defer { service.stop() }
        #expect(prompt.setup == .missing)
        let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { _ in }
        let views = sheetViews(sheet)
        let text = views.compactMap { ($0 as? UILabel)?.text }
        let buttons = views.compactMap { $0 as? PaperButton }
        #expect(text.contains("\(Fixture.asker) on Studio asks:"))
        #expect(text.contains(Fixture.summary))
        #expect(buttons.map(\.accessibilityLabel) == ["Set up approvals", "Decline", "Close without answering"])
        #expect(buttons.map(\.isEnabled) == [true, true, true])

        service.perform(.decline, on: prompt)
        #expect(await WatchTestSupport.eventually { service.current == nil })
        #expect(await computer.writes.first?.text == expected)
    }

    @Test func closingOnlyHidesTheExactFailedPromptAcrossRelaunchUntilItExpires() async throws {
        let suite = "closed-prompt.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let deadline = Date(timeIntervalSince1970: Double(Fixture.expiry) / 1000)
        let clock = PresenceTestClock(now: deadline.addingTimeInterval(-60))
        let approvals = OperatorPresenceService.Approvals(current: { _ in nil }, facts: { _, _ in nil },
            signer: { _ in nil }, setUp: { _ in })
        let first = PresenceTestComputer()
        let service = OperatorPresenceService(approvals: approvals, timing: clock.timing, closedDefaults: defaults, toast: { _ in })
        defer { service.stop() }
        service.setComputers([first.computer()])
        service.setForeground(true)
        let watch = try await openedWatch(first)
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current?.setup == .missing })
        let request = try #require(service.current)
        service.perform(.decline, on: request)
        try #require(await WatchTestSupport.eventually { request.refusal == .notVerified && request.stage == .choosing })
        let sheet = OperatorPresenceSheet(prompt: request, category: .large) { service.perform($0, on: request) }
        let views = sheetViews(sheet)
        let labels = views.compactMap { ($0 as? UILabel)?.text }
        #expect(labels.contains("This phone couldn't verify the request. No answer was sent."))
        #expect(!labels.contains("fed_presence_bad_statement"))
        let close = try #require(views.compactMap { $0 as? PaperButton }.first { $0.title == "Close without answering" })
        close.sendActions(for: .touchUpInside)
        #expect(service.current == nil)
        #expect(await first.attempts == 0)
        service.stop()

        let restored = try #require(UserDefaults(suiteName: suite))
        let stored = try #require(restored.persistentDomain(forName: suite))
        try #require(stored.count == 1)
        let entries = try #require(stored.values.first as? [String: Date])
        try #require(entries.count == 1)
        let legacy = try #require(request.request.legacy)
        let digest = legacy.dismissalID(from: Fixture.computer)
        #expect(digest.utf8.count == 64)
        #expect(digest != legacy.dismissalID(from: "other-computer"))
        #expect(entries == [digest: request.hardEnd])

        let next = PresenceTestComputer()
        let reopened = OperatorPresenceService(approvals: approvals, timing: clock.timing, closedDefaults: restored, toast: { _ in })
        defer { reopened.stop() }
        reopened.setComputers([next.computer()])
        reopened.setForeground(true)
        let replay = try await openedWatch(next)
        replay.send(.notice(try #require(Fixture.replay().first)))
        replay.send(.notice(try Fixture.request(id: "next-request")))
        try #require(await WatchTestSupport.eventually { reopened.current?.request.id == "next-request" })
        close.sendActions(for: .touchUpInside)
        #expect(reopened.current?.request.id == "next-request")
        replay.send(.notice(try Fixture.ended(id: "next-request")))
        replay.send(.notice(try Fixture.request(expiryText: String(Fixture.expiry + 60_000))))
        try #require(await WatchTestSupport.eventually { reopened.current?.request.legacy?.expiresAtMs == Fixture.expiry + 60_000 })
        clock.set(request.hardEnd)
        #expect(await WatchTestSupport.eventually { restored.persistentDomain(forName: suite)?.isEmpty != false })
        // A repeat can't give a request more time, whatever date it names.
        #expect(await WatchTestSupport.eventually { reopened.current == nil })
        #expect(await next.attempts == 0)
    }

    @Test func localCloseCannotDismissAnOrdinaryConfirmationOrRepeatAnUncertainAnswer() async throws {
        let computer = PresenceTestComputer()
        await computer.respond(.failure(ManagementTrackedCallError(effect: nil, underlying: URLError(.networkConnectionLost))))
        let (service, prompt, _) = try await offer(computer)
        defer { service.stop() }
        let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { service.perform($0, on: prompt) }
        #expect(!prompt.canClose)
        service.perform(.close, on: prompt)
        #expect(service.current === prompt)
        service.perform(.decline, on: prompt)
        try #require(await WatchTestSupport.eventually { prompt.stage == .awaitingEnd })
        let buttons = sheetViews(sheet).compactMap { $0 as? PaperButton }
        #expect(buttons.filter(\.isEnabled).map(\.title) == ["Close"])
        try #require(buttons.first { $0.title == "Close" }).sendActions(for: .touchUpInside)
        #expect(service.current == nil)
        service.perform(.approve, on: prompt)
        service.perform(.decline, on: prompt)
        #expect(await computer.attempts == 1)
        #expect(await computer.writes.count == 1)
    }

    @Test func checksRegistrationBeforeCallingAFreshSessionNotSetUp() async throws {
        let computer = PresenceTestComputer()
        let release = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        var refreshes = 0
        var registered = false
        let registration = ConfigConsentKeyRegistry.Registration(facts: Fixture.facts, keyFingerprint: "test", session: 1)
        let approvals = OperatorPresenceService.Approvals(current: { _ in registered ? registration : nil }, facts: { _, _ in Fixture.facts },
                                                          signer: { _ in nil }, setUp: { _ in
            refreshes += 1
            for await _ in release.stream { registered = true; break }
        })
        let service = OperatorPresenceService(approvals: approvals, toast: { _ in })
        defer { release.continuation.finish(); service.stop() }
        service.setComputers([computer.computer()])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { refreshes == 1 })
        let prompt = try #require(service.current)
        #expect(prompt.setup == .checking)
        release.continuation.yield()
        #expect(await WatchTestSupport.eventually { prompt.setup == .ready })
        #expect(refreshes == 1)
    }

    @Test func declineMustMatchVerifiedPairingEvenWithNoKey() async throws {
        let wrongPairing = ConfigConsentComputerFacts(computer: Fixture.computer, deviceFingerprint: Fixture.fingerprint,
                                                      pairingID: "another-pairing:1")
        let computer = PresenceTestComputer()
        let (service, prompt, _) = try await offer(computer, approvals: Self.approvals(setUp: false, facts: wrongPairing))
        defer { service.stop() }
        service.perform(.decline, on: prompt)
        #expect(await WatchTestSupport.eventually { prompt.refusal == .notVerified })
        #expect(prompt.refusal?.code == nil)
        #expect(await computer.attempts == 0)
    }

    @Test func declineAfterReopeningUsesTheRegisteredPairingEvenBeforeSetupFinishes() async throws {
        // A reopened watch can replay the request before the registration check
        // completes. Decline verifies the pairing independently of the signing key.
        let files = try ConfigConsentSamples.json(ConfigConsentSamples.keyStatus, "key-operations.json")
        let cases = try #require(files["cases"] as? [[String: Any]])
        let registered = try #require(cases.first { $0["name"] as? String == "status_registered" })
        let reply = try #require(registered["reply"] as? [String: Any])
        let (registry, keys) = try ConfigConsentKeyTests.registry()
        let status = ConfigConsentClient()
        await status.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(reply)))
        let computer = PresenceTestComputer()
        let setup = AsyncStream.makeStream(of: Void.self)
        let approvals = OperatorPresenceService.Approvals(current: { _ in nil }, facts: { source, session in
            await registry.currentFacts(computerID: source.id, client: status, session: session)
        }, signer: { _ in Issue.record("Decline requested a signer"); return nil }, setUp: { _ in
            for await _ in setup.stream { break }
        })
        let service = OperatorPresenceService(approvals: approvals, toast: { _ in })
        defer { service.stop(); setup.continuation.finish() }
        service.setComputers([computer.computer()])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        let replay = try #require(Fixture.replay().first)
        watch.send(.notice(replay))
        try #require(await WatchTestSupport.eventually { service.current != nil })
        let prompt = try #require(service.current)
        #expect(prompt.setup == .checking)
        service.perform(.decline, on: prompt)
        try #require(await WatchTestSupport.eventually { service.current == nil || prompt.refusal != nil })
        #expect(service.current == nil)
        #expect(prompt.refusal == nil)
        #expect(await computer.writes == [.init(method: FedOperation.presenceAnswer.rawValue,
            keys: ["answer", "request_id"], text: ["answer": "decline", "request_id": prompt.request.id])])
        #expect(await status.calls(.consentKeyStatus).count == 1)
        #expect(await status.calls(.consentKeyRegister).isEmpty)
        #expect(keys.keysMade == 0)
        #expect(keys.signatures == 0)
    }

    @Test func declineFactsComeFromStatusWithoutReadingOrMakingAnApprovalKey() async throws {
        let (registry, keys) = try ConfigConsentKeyTests.registry()
        let client = ConfigConsentClient()
        let computer = ConfigConsentKeyTests.computer
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_none"))
        let verified = await registry.currentFacts(computerID: computer, client: client, session: 1)
        #expect(verified == (try ConfigConsentKeyTests.facts("status_none")))
        #expect(keys.keysMade == 0)
        #expect(keys.signatures == 0)
        #expect(await client.calls(.consentKeyRegister).isEmpty)
        await client.setSession(2)
        #expect(await registry.currentFacts(computerID: computer, client: client, session: 1) == nil)
        #expect(await client.calls(.consentKeyStatus).count == 1)
    }

    @Test func bothAnswersAreVetoedIfTheSessionChangesJustBeforeDispatch() async throws {
        for action: OperatorPresenceService.Action in [.approve, .decline] {
            let computer = PresenceTestComputer()
            let signer = try RecordingPresenceSigner()
            let (service, prompt, _) = try await offer(computer, approvals: Self.approvals(signer: signer))
            defer { service.stop() }
            #expect(prompt.session == 1)
            await computer.replaceSessionAtDispatch()
            service.perform(action, on: prompt)
            #expect(await WatchTestSupport.eventually { await computer.dispatchVetoes == 1 })
            #expect(computer.liveSession() == 2)
            #expect(await computer.writes.isEmpty)
        }
    }

    @Test func endingAPromptDuringFaceIDDiscardsALateSignature() async throws {
        let computer = PresenceTestComputer()
        let signer = try RecordingPresenceSigner(hold: true)
        let (service, prompt, watch) = try await offer(computer, approvals: Self.approvals(signer: signer))
        defer { service.stop(); Task { await signer.release() } }
        service.perform(.approve, on: prompt)
        try #require(await WatchTestSupport.eventually { await signer.signingIsHeld })
        watch.send(.notice(try Fixture.ended(reason: "withdrawn")))
        try #require(await WatchTestSupport.eventually { service.current == nil })
        await signer.release()
        #expect(await WatchTestSupport.eventually { await signer.finishedCancelled })
        #expect(await computer.attempts == 0)
    }

    @Test func backgroundCancelsPendingOutcomeReadsAndDropsTheSheet() async throws {
        let computer = PresenceTestComputer()
        let clock = PresenceTestClock(now: Date())
        await computer.respond(.failure(ManagementTrackedCallError(effect: "effect", underlying: URLError(.networkConnectionLost))))
        let (service, prompt, watch) = try await offer(computer, timing: clock.timing)
        defer { service.stop() }
        service.perform(.decline, on: prompt)
        try #require(await WatchTestSupport.eventually { await computer.lookups.count == 1 })
        service.setForeground(false)
        try #require(await WatchTestSupport.eventually { watch.cancelCalled })
        clock.set(clock.now().addingTimeInterval(30))
        await WatchTestSupport.settle()
        #expect(service.current == nil)
        #expect(await computer.lookups == ["effect"])
    }

    @Test func indeterminateReadBackStopsAtTheHardEndWithoutAnotherAnswer() async throws {
        let computer = PresenceTestComputer()
        let deadline = Date(timeIntervalSince1970: Double(Fixture.expiry) / 1000)
        let clock = PresenceTestClock(now: deadline.addingTimeInterval(-1))
        var toasts: [String] = []
        await computer.respond(.failure(ManagementTrackedCallError(effect: "effect", underlying: URLError(.networkConnectionLost))))
        let (service, prompt, _) = try await offer(computer, timing: clock.timing, toast: { toasts.append($0) })
        defer { service.stop() }
        service.perform(.decline, on: prompt)
        try #require(await WatchTestSupport.eventually { await computer.lookups.count == 1 })
        clock.set(deadline.addingTimeInterval(10))
        #expect(await WatchTestSupport.eventually { service.current == nil })
        #expect(toasts == ["The request expired."])
        #expect(await computer.lookups == ["effect"])
        #expect(await computer.writes.count == 1)
    }

    @Test func deadlineDisablesBothAnswersAndHardEndClosesEvenOnLiveWatch() async throws {
        let computer = PresenceTestComputer()
        var toasts: [String] = []
        let deadline = Date(timeIntervalSince1970: Double(Fixture.expiry) / 1000)
        let clock = PresenceTestClock(now: deadline.addingTimeInterval(-1))
        let service = OperatorPresenceService(approvals: Self.approvals(), timing: clock.timing, toast: { toasts.append($0) })
        defer { service.stop() }
        service.setComputers([computer.computer()])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current?.setup == .ready })
        let first = try #require(service.current)
        #expect(first.canAnswer)
        clock.set(deadline)
        try #require(await WatchTestSupport.eventually { first.pastDeadline })
        #expect(!first.canAnswer)
        service.perform(.approve, on: first)
        service.perform(.decline, on: first)
        #expect(await computer.writes.isEmpty)
        clock.set(deadline.addingTimeInterval(9))
        #expect(service.current === first)
        #expect(toasts.isEmpty)
        clock.set(deadline.addingTimeInterval(10))
        #expect(await WatchTestSupport.eventually { service.current == nil })
        #expect(toasts == ["The request expired."])
        #expect(!watch.cancelCalled)
    }

    /// The hard end is a fixed time. A sleeper that starts only after the clock
    /// has passed it must still wake at once, not a full wait later.
    @Test func hardEndClosesEvenWhenItsSleeperStartsLate() async throws {
        let computer = PresenceTestComputer()
        var toasts: [String] = []
        let deadline = Date(timeIntervalSince1970: Double(Fixture.expiry) / 1000)
        let clock = PresenceTestClock(now: deadline.addingTimeInterval(-1))
        let service = OperatorPresenceService(approvals: Self.approvals(), timing: clock.timing, toast: { toasts.append($0) })
        defer { service.stop(); clock.releaseSleepers() }
        service.setComputers([computer.computer()])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current?.setup == .ready })
        let first = try #require(service.current)
        clock.holdSleepers()
        clock.set(deadline)
        try #require(await WatchTestSupport.eventually { first.pastDeadline })
        // The hard-end sleeper is parked before it has read the clock.
        try #require(await WatchTestSupport.eventually { clock.parkedSleepers == 1 })
        clock.set(first.hardEnd)
        clock.releaseSleepers()
        #expect(await WatchTestSupport.eventually { service.current == nil })
        #expect(toasts == ["The request expired."])
    }

    @Test(arguments: [false, true])
    func sharedPromptReturnsToThePresentedScreenAfterUnlock(cancelled: Bool) async throws {
        let suite = "shared-confirmation.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let maker = SoftwareApprovalKeyMaker()
        let key = try maker.makeKey()
        if cancelled { maker.signingRefusal = .authenticationRefused }
        let signer = maker.signer(keyData: key.keyData, publicKey: key.publicKey)
        let notice = try Shared.notices("bad_statement_then_decline")[0]
        try await AppearanceProbe.withWindow(in: scene, style: .light, make: { UIViewController() }) { window, home in
            let root = try #require(window.rootViewController)
            let computer = PresenceTestComputer()
            let error = FedFailure.moduleError(code: "fed_presence_bad_statement", message: "not for display")
            let source = ManagementModuleSource(moduleID: "callosum", prefrontalModuleID: "prefrontal")
            await computer.respond(.failure(ManagementTrackedCallError(effect: nil, underlying: source.attributing(error))))
            let presentation = OperatorPresencePresentation(root: root, approvals: Self.approvals(signer: signer),
                closedDefaults: defaults, computers: { [computer.computer()] })
            defer { presentation.stop() }
            presentation.updateState(.foregroundActive)
            let watch = try await openedWatch(computer)
            watch.send(.notice(notice))
            @MainActor func buttons(in view: UIView) -> [PaperButton] {
                if let button = view as? PaperButton { return [button] }
                return view.subviews.flatMap(buttons)
            }
            try await readTestProgress("The shared request did not open") {
                guard let page = root.presentedViewController as? OperatorPresenceSheet else { return false }
                window.layoutIfNeeded()
                return page.viewIfLoaded?.window === window && page.transitionCoordinator == nil
                    && buttons(in: page.view).contains { $0.title.hasPrefix("Verify it’s you to approve") && $0.isEnabled }
            }
            let page = try #require(root.presentedViewController as? OperatorPresenceSheet)
            let approve = try #require(buttons(in: page.view).first { $0.title.hasPrefix("Verify it’s you to approve") })
            approve.sendActions(for: .touchUpInside)
            if !cancelled {
                try await readTestProgress("The refusal did not release Decline and Close") {
                    window.layoutIfNeeded()
                    return page.prompt.refusal == .badStatement && buttons(in: page.view).filter(\.isEnabled).map(\.title)
                        == ["Decline", "Close without answering"]
                }
                if let folder = try TestRenders.folder("presence-close") {
                    try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("shared-refusal.png"))
                }
                let close = try #require(buttons(in: page.view).first { $0.title == "Close without answering" })
                close.sendActions(for: .touchUpInside)
            }
            try await readTestProgress("The shared prompt did not close") {
                root.presentedViewController == nil && root.transitionCoordinator == nil
            }
            #expect(home.view.window === window)
            presentation.updateState(.background)
            presentation.updateState(.foregroundActive)
            try #require(await WatchTestSupport.eventually { await computer.watches.count == 2 })
            let reopened = try #require(await computer.watches.last)
            reopened.send(.notice(notice))
            reopened.send(.notice(try Fixture.request()))
            try await readTestProgress("The phone-specific prompt was hidden by a replay") {
                guard let next = root.presentedViewController as? OperatorPresenceSheet else { return false }
                return next.prompt.request.id == Fixture.id && next.transitionCoordinator == nil
            }
            #expect(await computer.attempts == (cancelled ? 0 : 1))
            #expect(maker.signatures == (cancelled ? 0 : 1))
        }
    }

    @Test func aSameClientRenameUpdatesTheOpenSheetWithoutRestartingTheWatch() async throws {
        let names = PresenceComputerNames()
        let first = PresenceTestComputer()
        let offline = PresenceTestComputer(offered: false)
        let offlineKey = String(repeating: "02", count: 32)
        let summary = String(repeating: "Confirm this exact synthetic summary. ", count: 45).trimmingCharacters(in: .whitespaces)
        let suite = "presence-rename.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let keys = PushSenderKeyStore(service: suite, accessGroup: nil)
        defer {
            try? keys.retain(only: [])
            defaults.removePersistentDomain(forName: suite)
        }
        let firstID = String(repeating: "01020304", count: 4)
        try #require(ComputerMachineIDs.record(firstID, forComputer: Fixture.computer, defaults: defaults, senderKeys: keys))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)

        try await AppearanceProbe.withWindow(in: scene, style: .light, make: { UIViewController() }) { window, _ in
            let root = try #require(window.rootViewController)
            let presentation = OperatorPresencePresentation(root: root, approvals: Self.approvals(), closedDefaults: defaults,
                machineIDs: { ComputerMachineIDs.load(defaults) }, computers: {
                    [first.computer(name: names.first), offline.computer(id: offlineKey, name: names.second)]
                })
            defer { presentation.stop() }
            presentation.updateState(.foregroundActive)
            let watch = try await openedWatch(first)
            watch.send(.notice(try Fixture.request(summary: summary)))
            @MainActor func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
            try await readTestProgress("The distinct computer name was not rendered") {
                guard let page = root.presentedViewController as? OperatorPresenceSheet, page.transitionCoordinator == nil else { return false }
                window.layoutIfNeeded()
                return views(page.view).compactMap { $0 as? UILabel }.contains { $0.text?.contains("Studio · Key 01010101") == true }
            }
            let page = try #require(root.presentedViewController as? OperatorPresenceSheet)
            let prompt = page.prompt
            #expect(prompt.request.legacy?.summary == summary)
            try #require(page.scroll.contentSize.height > page.scroll.bounds.height + 70)
            page.scroll.contentOffset.y = 70

            // A first connection changes the saved IDs, not the paired computers or their names.
            try #require(ComputerMachineIDs.record(String(repeating: "05060708", count: 4), forComputer: offlineKey,
                                                   defaults: defaults, senderKeys: keys))
            try await readTestProgress("The open confirmation kept the pairing key after the first connection") {
                window.layoutIfNeeded()
                let labels = views(page.view).compactMap { ($0 as? UILabel)?.text }
                return labels.contains { $0.contains("Studio · 01020304") } && !labels.contains { $0.contains("Studio · Key") }
            }
            #expect(root.presentedViewController === page)
            #expect(page.prompt === prompt)
            #expect(page.scroll.contentOffset.y == 70)
            #expect(await first.writes.isEmpty)
            #expect(await offline.writes.isEmpty)

            // Paired anew, the second computer has the first one's ID, as one restored from its backup does.
            ComputerMachineIDs.retain(only: [Fixture.computer], defaults: defaults, senderKeys: keys)
            try #require(ComputerMachineIDs.record(firstID, forComputer: offlineKey, defaults: defaults, senderKeys: keys))
            try await readTestProgress("The new ID made both names ambiguous but the sheet kept the old mark") {
                window.layoutIfNeeded()
                return views(page.view).compactMap { $0 as? UILabel }.contains { $0.text?.contains("Studio · Key 01010101") == true }
            }
            #expect(page.prompt === prompt)
            #expect(prompt.request.legacy?.summary == summary)
            #expect(page.scroll.contentOffset.y == 70)
            names.first = "Workbench"
            try await readTestProgress("The already-presented sheet kept the old name") {
                window.layoutIfNeeded()
                return views(page.view).compactMap { $0 as? UILabel }.contains { $0.text == "\(Fixture.asker) on Workbench asks:" }
            }
            #expect(root.presentedViewController === page)
            #expect(page.prompt === prompt)
            #expect(prompt.computer.id == Fixture.computer)
            #expect(prompt.request.legacy?.summary == summary)
            #expect(page.scroll.contentOffset.y == 70)
            #expect(!watch.cancelCalled)
            #expect(await first.opens.count == 1)

            let decline = try #require(views(page.view).compactMap { $0 as? PaperButton }.first { $0.title == "Decline" })
            decline.sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { await first.writes.count == 1 })
            #expect(await first.writes.first?.text["request_id"] == Fixture.id)
            #expect(await offline.writes.isEmpty)
        }
    }

    @Test func aSharedPromptWithoutASavedNameStillIdentifiesItsPairedComputer() async throws {
        let computer = PresenceTestComputer()
        let service = OperatorPresenceService(approvals: Self.approvals(), machineIDs: { [:] }, toast: { _ in })
        defer { service.stop() }
        service.setComputers([computer.computer(name: " \n")])
        service.setForeground(true)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Shared.notices()[0]))
        try #require(await WatchTestSupport.eventually { service.current != nil })
        let prompt = try #require(service.current)
        #expect(prompt.request.isShared)
        #expect(prompt.computerName == "Computer · Key 01010101")
    }

    @Test func aReplayedCheckCannotBlockHomeAfterClosingTheFailedSheet() async throws {
        let suite = "presence-window.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let replay = try #require(Fixture.replay().first)
        let missing = OperatorPresenceService.Approvals(current: { _ in nil }, facts: { _, _ in nil },
            signer: { _ in nil }, setUp: { _ in })
        for reopening in [false, true] {
            try await AppearanceProbe.withWindow(in: scene, style: .light, make: { UIViewController() }) { window, home in
                let root = try #require(window.rootViewController)
                let client = PresenceTestComputer()
                let presentation = OperatorPresencePresentation(root: root, approvals: missing, closedDefaults: defaults,
                                                               computers: { [client.computer()] })
                defer { presentation.stop() }
                presentation.updateState(.foregroundActive)
                let watch = try await openedWatch(client)
                watch.send(.notice(replay))
                // A second notice ordered after the replay proves the watch
                // processed it, rather than passing on a temporarily empty page.
                if reopening { watch.send(.notice(try Fixture.request(id: "next-check"))) }
                let expected = reopening ? "next-check" : Fixture.id
                try await readTestProgress("The expected confirmation did not appear") {
                    guard let page = root.presentedViewController as? OperatorPresenceSheet else { return false }
                    return page.prompt.request.id == expected && page.transitionCoordinator == nil
                        && page.viewIfLoaded?.window === window && page.prompt.setup == .missing
                }
                let sheet = try #require(root.presentedViewController as? OperatorPresenceSheet)
                @MainActor func findButton(_ title: String, in view: UIView) -> PaperButton? {
                    if let button = view as? PaperButton, button.title == title { return button }
                    for child in view.subviews { if let match = findButton(title, in: child) { return match } }
                    return nil
                }
                window.layoutIfNeeded()
                if !reopening {
                    try #require(findButton("Decline", in: sheet.view)).sendActions(for: .touchUpInside)
                    try await readTestProgress("Decline didn't show the local verification failure") {
                        UIKitComparison.visibleTexts(in: sheet.view).contains("This phone couldn't verify the request. No answer was sent.")
                    }
                    if let folder = try TestRenders.folder("presence-close") {
                        try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("failed.png"))
                    }
                }
                let exit = try #require(findButton("Close without answering", in: sheet.view))
                let center = exit.convert(CGPoint(x: exit.bounds.midX, y: exit.bounds.midY), to: window)
                let hit = try #require(window.hitTest(center, with: nil))
                try #require(hit === exit || hit.isDescendant(of: exit))
                exit.sendActions(for: .touchUpInside)
                try await readTestProgress("Closing the check did not release the underlying screen") {
                    root.presentedViewController == nil && root.transitionCoordinator == nil
                }
                #expect(home.view.window === window)
                #expect(await client.attempts == 0)
            }
        }
    }

    @Test func endedClosesThePresentedSheetAndShowsTheNextRequestAboveTheExistingModal() async throws {
        let computer = PresenceTestComputer()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let root = AppearanceProbe()
        defer { window.isHidden = true; previous?.makeKey() }
        try await root.show(UIViewController(), in: window)
        let modal = UIViewController()
        modal.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { continuation in
            root.present(modal, animated: false) { continuation.resume() }
        }
        let presentation = OperatorPresencePresentation(root: root, approvals: Self.approvals(), computers: { [computer.computer()] })
        defer {
            presentation.stop()
            root.dismiss(animated: false)
        }
        presentation.updateState(.foregroundActive)
        let watch = try await openedWatch(computer)
        watch.send(.notice(try Fixture.request()))
        watch.send(.notice(try Fixture.request(id: "request-2")))
        try #require(await WatchTestSupport.eventually {
            (modal.presentedViewController as? OperatorPresenceSheet)?.prompt.request.id == Fixture.id
        })
        let first = try #require(modal.presentedViewController)
        watch.send(.notice(try Fixture.ended()))
        try #require(await WatchTestSupport.eventually {
            (modal.presentedViewController as? OperatorPresenceSheet)?.prompt.request.id == "request-2"
        })
        #expect(first.presentingViewController == nil)
        watch.send(.notice(try Fixture.ended(id: "request-2", reason: "unrecognized")))
        #expect(await WatchTestSupport.eventually { modal.presentedViewController == nil })
        #expect(root.presentedViewController === modal)
        #expect(await computer.untrackedCalls == 0)
    }

    private func openedWatch(_ computer: PresenceTestComputer) async throws -> ScriptedWatch {
        try #require(await WatchTestSupport.eventually { await computer.watches.first != nil })
        return try #require(await computer.watches.first)
    }

    private func offer(_ computer: PresenceTestComputer, approvals: OperatorPresenceService.Approvals? = nil,
                       timing: OperatorPresenceService.Timing = .init(), requestID: String? = nil,
                       notice: Data? = nil,
                       toast: @escaping (String) -> Void = { _ in })
        async throws -> (OperatorPresenceService, OperatorPresencePrompt, ScriptedWatch) {
        let service = OperatorPresenceService(approvals: approvals ?? Self.approvals(), timing: timing, toast: toast)
        service.setComputers([computer.computer()])
        service.setForeground(true)
        do {
            let watch = try await openedWatch(computer)
            watch.send(.notice(try notice ?? Fixture.request(id: requestID)))
            try #require(await WatchTestSupport.eventually { service.current.map { $0.setup != .checking } == true })
            return (service, try #require(service.current), watch)
        } catch {
            service.stop()
            throw error
        }
    }

    private func sheetViews(_ sheet: OperatorPresenceSheet) -> [UIView] {
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        return sheet.render(width: 350, category: .large).flatMap { descendants($0.make()) }
    }
}

@MainActor @Observable private final class PresenceComputerNames {
    var first = "Studio"
    var second = "Studio"
}

/// The phone's date and its monotonic clock, each moved by hand and without
/// moving the other.
final class PresenceTestClock: Sendable {
    private let date: Synchronization.Mutex<Date>
    private let monotonic = Synchronization.Mutex(ContinuousClock.now)
    /// Sleepers parked before they read the clock, while `holdSleepers()` is on.
    private let parked = Synchronization.Mutex<[CheckedContinuation<Void, Never>]?>(nil)

    init(now: Date) { date = .init(now) }
    func now() -> Date { date.withLock { $0 } }
    func set(_ now: Date) { date.withLock { $0 = now } }
    func count(_ time: Duration) { monotonic.withLock { $0 += time } }

    /// Makes every later sleeper wait before it reads the clock, as one that
    /// starts late on a busy machine does.
    func holdSleepers() { parked.withLock { $0 = [] } }
    var parkedSleepers: Int { parked.withLock { $0?.count ?? 0 } }
    func releaseSleepers() {
        let waiting = parked.withLock { list -> [CheckedContinuation<Void, Never>] in
            defer { list = nil }
            return list ?? []
        }
        for sleeper in waiting { sleeper.resume() }
    }

    private func waitIfHeld() async {
        await withCheckedContinuation { continuation in
            let held = parked.withLock { list -> Bool in
                guard list != nil else { return false }
                list?.append(continuation)
                return true
            }
            if !held { continuation.resume() }
        }
    }

    var timing: OperatorPresenceService.Timing {
        .init(now: { self.now() }, monotonicNow: { self.monotonic.withLock { $0 } }, sleepUntilCountdown: { end in
            while self.monotonic.withLock({ $0 }) < end { try await Task.sleep(for: .milliseconds(5)) }
        }, sleep: { duration in
            await self.waitIfHeld()
            let parts = duration.components
            let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
            let wake = self.now().addingTimeInterval(seconds)
            while self.now() < wake { try await Task.sleep(for: .milliseconds(5)) }
        }, sleepUntil: { date in
            await self.waitIfHeld()
            while self.now() < date { try await Task.sleep(for: .milliseconds(5)) }
        })
    }
}

actor RecordingPresenceSigner: ContextualApprovalSigner {
    private let signer: SecretSoftwareSigner
    private let hold: Bool
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var signed: [(statement: Data, signature: Data)] = []
    private(set) var finishedCancelled = false
    private(set) var reviewContext: ApprovalAuthenticationContext?
    var signingIsHeld: Bool { waiting != nil }

    init(hold: Bool = false) throws {
        signer = try SecretSoftwareSigner(seed: Data(repeating: 1, count: 32))
        self.hold = hold
    }

    nonisolated func publicKeyX963() throws(SecretFault) -> Data { try signer.publicKeyX963() }

    func sign(_ bytes: Data, context: ApprovalAuthenticationContext) async throws(SecretFault) -> Data {
        reviewContext = context
        return try await sign(bytes, reason: context.value.localizedReason)
    }

    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        if hold { await withCheckedContinuation { waiting = $0 } }
        let signature = try await signer.sign(bytes, reason: reason)
        finishedCancelled = Task.isCancelled
        signed.append((bytes, signature))
        return signature
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}
