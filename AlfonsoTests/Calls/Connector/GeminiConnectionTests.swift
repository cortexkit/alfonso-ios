import Foundation
import Synchronization
import Testing
import WebRTC
@testable import Alfonso

/// The Google connector with synthetic inputs only: a stand-in offer poster,
/// a manual clock and timer, stand-in events channels and a second local
/// WebRTC peer that writes the answer. Nothing reaches the network or a vendor.
@MainActor
@Suite(.serialized)
struct GeminiConnectionTests {
    nonisolated static let interactionID = "example-gemini-interaction"
    /// A synthetic address in the reserved `.invalid` domain; it is never resolved.
    nonisolated static let url = URL(string: "https://live.example.invalid/v1/connect?pass=synthetic-pass")!
    nonisolated static let connected = Data(#"{"event_type":"interaction.connected"}"#.utf8)

    // MARK: Stand-ins

    /// A value behind a lock that escaping closures can share.
    final class Locked<Value: Sendable>: Sendable {
        // The standard library's, not the app's own `Mutex`.
        private let mutex: Synchronization.Mutex<Value>
        init(_ value: Value) { mutex = Synchronization.Mutex(value) }
        var value: Value { mutex.withLock { $0 } }
        func set(_ value: Value) { mutex.withLock { $0 = value } }
    }

    /// Records each offer request and answers it with `reply`.
    final class StandInPoster: GeminiOfferPosting {
        typealias Reply = @Sendable (URLRequest) async throws -> (Data, URLResponse)
        private let reply: Reply
        private let log = Mutex<[URLRequest]>([])

        init(_ reply: @escaping Reply) { self.reply = reply }

        var requests: [URLRequest] { log.withLock { $0 } }

        func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
            log.withLock { $0.append(request) }
            return try await reply(request)
        }
    }

    /// A wait that ignores task cancellation until the test releases it, like
    /// a request whose transport does not cooperate.
    final class Gate: Sendable {
        private struct State {
            var released = false
            var waiters: [CheckedContinuation<Void, Never>] = []
        }
        private let state = Mutex(State())

        func wait() async {
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { state in
                    if state.released { return true }
                    state.waiters.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        func release() {
            let waiters = state.withLock { state in
                state.released = true
                defer { state.waiters = [] }
                return state.waiters
            }
            waiters.forEach { $0.resume() }
        }
    }

    /// A monotonic clock the test moves by hand.
    final class ManualClock: Sendable {
        let start = ContinuousClock.now
        private let offset = Mutex(Duration.zero)

        var now: ContinuousClock.Instant { start + offset.withLock { $0 } }
        func advance(by duration: Duration) { offset.withLock { $0 += duration } }
    }

    /// Records each requested deadline and sleeps until the test fires it.
    final class ManualTimer: Sendable {
        private struct State {
            var deadlines: [ContinuousClock.Instant] = []
            var fired = false
        }
        private let state = Mutex(State())

        var deadlines: [ContinuousClock.Instant] { state.withLock { $0.deadlines } }
        func fire() { state.withLock { $0.fired = true } }

        func sleep(until deadline: ContinuousClock.Instant) async throws {
            state.withLock { $0.deadlines.append(deadline) }
            while !state.withLock({ $0.fired }) { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    /// Stands in for Google's remotely opened events channel.
    final class FakeEventsChannel: GeminiEventsChannel {
        var accepts = true
        var bufferedAmount: UInt64 = 0
        private(set) var sent: [Data] = []
        private(set) var binarySends = 0
        private(set) var closes = 0

        func sendData(_ data: RTCDataBuffer) -> Bool {
            guard accepts else { return false }
            if data.isBinary { binarySends += 1 }
            sent.append(data.data)
            return true
        }

        func close() { closes += 1 }
    }

    /// A flag a test's task sets on the main actor.
    @MainActor final class Flag {
        var value = false
    }

    /// Collects the connection's deliveries on the main actor.
    @MainActor final class Collected {
        var items: [GeminiChannelDelivery] = []
        var finished = false

        var messages: [GeminiRawMessage] {
            items.compactMap { item -> GeminiRawMessage? in
                guard case let .message(message) = item else { return nil }
                return message
            }
        }
    }

    struct Harness {
        let connection: GeminiConnection
        let poster: StandInPoster
        let clock: ManualClock
        let timer: ManualTimer
        let budget: CallPayloadBudget
        let collected: Collected
    }

    private func makeHarness(budget: CallPayloadBudget = CallPayloadBudget(),
                             reply: @escaping StandInPoster.Reply = { try await GeminiConnectionTests.answerReply($0) })
        -> Harness {
        let poster = StandInPoster(reply)
        let clock = ManualClock()
        let timer = ManualTimer()
        var environment = GeminiConnectionEnvironment()
        environment.exchange = GeminiOfferExchange(poster: poster)
        environment.now = { clock.now }
        environment.sleep = { try await timer.sleep(until: $0) }
        let connection = GeminiConnection(interactionID: Self.interactionID, budget: budget, environment: environment)
        let collected = Collected()
        Task { @MainActor in
            for await item in connection.messages { collected.items.append(item) }
            collected.finished = true
        }
        return Harness(connection: connection, poster: poster, clock: clock, timer: timer, budget: budget,
                       collected: collected)
    }

    /// WebRTC is told to leave the device's audio alone while a test applies
    /// an answer, as the call coordinator does before a call's audio starts.
    private func quietAudio() -> () -> Void {
        let audio = RTCAudioSession.sharedInstance()
        let manual = audio.useManualAudio
        let enabled = audio.isAudioEnabled
        audio.useManualAudio = true
        audio.isAudioEnabled = false
        return {
            audio.useManualAudio = manual
            audio.isAudioEnabled = enabled
        }
    }

    // MARK: Synthetic replies

    nonisolated static func response(_ status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    nonisolated static func offer(in request: URLRequest) -> String {
        let object = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
        return object?["offer_sdp"] as? String ?? ""
    }

    /// A 200 reply whose `answer_sdp` a second local peer wrote for the
    /// offer, with an extra member the phone must tolerate.
    nonisolated static func answerReply(_ request: URLRequest, candidate: String? = nil) async throws
        -> (Data, URLResponse) {
        let answer = try await AnswerWriter.answer(for: offer(in: request), candidate: candidate)
        let body = try JSONSerialization.data(withJSONObject: ["answer_sdp": answer, "ttl": 1.5])
        return (body, response(200))
    }

    @MainActor
    enum AnswerWriter {
        static func answer(for offer: String, candidate: String?) async throws -> String {
            let configuration = RTCConfiguration()
            configuration.sdpSemantics = .unifiedPlan
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            let answerer = try #require(WebRTCShared.factory.peerConnection(
                with: configuration, constraints: constraints, delegate: nil))
            defer { answerer.close() }
            try await WebRTCShared.setRemote(answerer, RTCSessionDescription(type: .offer, sdp: offer),
                                             failure: GeminiConnectionError.answerRejected)
            var sdp: String = try await withCheckedThrowingContinuation { continuation in
                answerer.answer(for: constraints) { description, error in
                    if let description, error == nil { continuation.resume(returning: description.sdp) }
                    else { continuation.resume(throwing: GeminiConnectionError.answerRejected) }
                }
            }
            if let candidate {
                // Google's answers carry an empty ICE foundation; place one in
                // the first media section, the way the vendor's SDP has it.
                var lines = sdp.components(separatedBy: "\r\n")
                let mid = try #require(lines.firstIndex { $0.hasPrefix("a=mid:") })
                lines.insert(candidate, at: mid + 1)
                sdp = lines.joined(separator: "\r\n")
            }
            return sdp
        }
    }

    /// The other end of a call as a live peer: it answers with its network addresses in the answer, opens the
    /// `events` channel itself, announces the connection on it, and decodes only VP8.
    @MainActor
    final class VendorPeer {
        private final class VP8Only: NSObject, RTCVideoDecoderFactory {
            private let all = RTCDefaultVideoDecoderFactory()
            func createDecoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoDecoder)? { all.createDecoder(info) }
            func supportedCodecs() -> [RTCVideoCodecInfo] { all.supportedCodecs().filter { $0.name == kRTCVideoCodecVp8Name } }
        }

        private let factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: VP8Only())
        private let peer: RTCPeerConnection
        private let channel: RTCDataChannel

        init() throws {
            let configuration = RTCConfiguration()
            configuration.sdpSemantics = .unifiedPlan
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            peer = try #require(factory.peerConnection(with: configuration, constraints: constraints, delegate: nil))
            channel = try #require(peer.dataChannel(forLabel: GeminiConnection.eventsLabel, configuration: RTCDataChannelConfiguration()))
        }

        func reply(to request: URLRequest) async throws -> (Data, URLResponse) {
            let failure = GeminiConnectionError.answerRejected
            try await WebRTCShared.setRemote(peer, RTCSessionDescription(type: .offer, sdp: GeminiConnectionTests.offer(in: request)), failure: failure)
            let answer: String = try await withCheckedThrowingContinuation { continuation in
                peer.answer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)) { description, _ in
                    if let description { continuation.resume(returning: description.sdp) } else { continuation.resume(throwing: failure) }
                }
            }
            try await WebRTCShared.setLocal(peer, RTCSessionDescription(type: .answer, sdp: answer), failure: failure)
            for _ in 0..<500 where peer.iceGatheringState != .complete { try await Task.sleep(for: .milliseconds(10)) }
            Task {
                for _ in 0..<1_000 where channel.readyState != .open { try await Task.sleep(for: .milliseconds(10)) }
                channel.sendData(RTCDataBuffer(data: Data(#"{"event_type":"interaction.connected"}"#.utf8), isBinary: false))
            }
            let complete = try #require(peer.localDescription?.sdp)
            return (try JSONSerialization.data(withJSONObject: ["answer_sdp": complete]), GeminiConnectionTests.response(200))
        }

        func framesDecoded() async -> Int {
            await withCheckedContinuation { continuation in
                peer.statistics { report in
                    let video = report.statistics.values.first { $0.type == "inbound-rtp" && ($0.values["kind"] as? String) == "video" }
                    continuation.resume(returning: (video?.values["framesDecoded"] as? NSNumber)?.intValue ?? 0)
                }
            }
        }

        func close() { peer.close() }
    }

    // MARK: Waiting

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Gives already enqueued main-actor hops time to run, before asserting
    /// that something did not happen.
    private func settle() async {
        for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Opens until the answer is applied and returns the running open.
    private func openToAnswer(_ harness: Harness) async throws -> Task<Void, any Error> {
        let connection = harness.connection
        let task = Task { try await connection.open(url: Self.url) }
        #expect(await eventually { connection.appliedAnswer != nil })
        return task
    }

    /// Opens fully: answer, peer, Google's channel and `interaction.connected`.
    @discardableResult
    private func openReady(_ harness: Harness) async throws -> FakeEventsChannel {
        let task = try await openToAnswer(harness)
        let connection = harness.connection
        let peer = try #require(connection.peerIdentity)
        let channel = FakeEventsChannel()
        connection.delegate.peerStateChanged(.connected, peer: peer)
        connection.delegate.channelOpened(.init(channel: channel), id: ObjectIdentifier(channel),
                                          label: "events", state: .open, peer: peer)
        connection.delegate.received(Self.connected, from: ObjectIdentifier(channel))
        try await task.value
        return channel
    }
}

// MARK: Offer and answer

extension GeminiConnectionTests {
    @Test func theOfferIsOneJSONPostToTheAddressUnchangedWithoutCredentials() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness { _ in (Data(#"{"answer_sdp":"v=0"}"#.utf8), Self.response(500)) }
        await #expect(throws: GeminiConnectionError.vendorRefused(status: 500)) {
            try await harness.connection.open(url: Self.url)
        }
        let request = try #require(harness.poster.requests.first)
        #expect(harness.poster.requests.count == 1)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == Self.url.absoluteString)
        #expect(request.allHTTPHeaderFields == ["Content-Type": "application/json"])
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!request.httpShouldHandleCookies)
        #expect(request.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(Array(body.keys) == ["offer_sdp"])

        // Audio, one empty send-only video slot and the data channel.
        let offer = Self.offer(in: request)
        let sections = offer.components(separatedBy: "\r\nm=").dropFirst()
        #expect(sections.map { $0.prefix(while: { $0 != " " }) } == ["audio", "video", "application"])
        let video = try #require(sections.first { $0.hasPrefix("video") })
        #expect(video.contains("a=sendonly"))
        #expect(harness.connection.appliedAnswer == nil)
        #expect(await eventually { harness.collected.finished })
    }

    enum AnswerFailure: String, CaseIterable, Sendable {
        case redirectWithAnswer, serverErrorWithAnswer, emptyAnswer, missingAnswer, repeatedAnswer, notJSON, notHTTP
    }

    @Test(arguments: AnswerFailure.allCases)
    func aFailedAnswerPostsOnceAndAppliesNothing(_ failure: AnswerFailure) async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness { request in
            let answer = try await AnswerWriter.answer(for: Self.offer(in: request), candidate: nil)
            let json = try JSONSerialization.data(withJSONObject: ["answer_sdp": answer])
            switch failure {
            case .redirectWithAnswer:
                return (json, Self.response(302, headers: ["Location": "https://elsewhere.example.invalid/"]))
            case .serverErrorWithAnswer: return (json, Self.response(503))
            case .emptyAnswer: return (Data(#"{"answer_sdp":""}"#.utf8), Self.response(200))
            case .missingAnswer: return (Data(#"{"sdp":"v=0"}"#.utf8), Self.response(200))
            case .repeatedAnswer:
                return (Data(#"{"answer_sdp":"v=0","answer_s\u0064p":"v=1"}"#.utf8), Self.response(200))
            case .notJSON: return (Data(answer.utf8), Self.response(200))
            case .notHTTP:
                return (json, URLResponse(url: Self.url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
            }
        }
        let expected: GeminiConnectionError = switch failure {
        case .redirectWithAnswer: .vendorRefused(status: 302)
        case .serverErrorWithAnswer: .vendorRefused(status: 503)
        case .notHTTP: .network
        default: .unreadableAnswer
        }
        var thrown: (any Error)?
        do { try await harness.connection.open(url: Self.url) } catch { thrown = error }
        #expect(thrown as? GeminiConnectionError == expected)
        #expect(harness.poster.requests.count == 1)
        #expect(harness.connection.appliedAnswer == nil)
        #expect(harness.connection.peerIdentity == nil)
        let text = "\(String(describing: thrown)) \(String(reflecting: thrown))"
        for secret in ["example.invalid", "synthetic-pass", "v=0", "answer_sdp", "Location"] {
            #expect(!text.contains(secret))
        }
    }

    @Test func aTransportFailureIsReportedWithoutItsText() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness { _ in throw URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: Self.url]) }
        await #expect(throws: GeminiConnectionError.network) { try await harness.connection.open(url: Self.url) }
        #expect(harness.poster.requests.count == 1)
    }

    @Test func theAnswerIsReadExactlyAndOtherMembersAreTolerated() throws {
        let body = Data(#"{"extra":{"nested":[1.0,true]},"answer_sdp":"v=0\r\na=x:1\r\n","count":2}"#.utf8)
        #expect(try GeminiOfferExchange.answerSDP(body: body, response: Self.response(201)) == "v=0\r\na=x:1\r\n")
        #expect(throws: GeminiConnectionError.unreadableAnswer) {
            try GeminiOfferExchange.answerSDP(body: Data(#"{"answer_sdp":5}"#.utf8), response: Self.response(200))
        }
        #expect(throws: GeminiConnectionError.unreadableAnswer) {
            try GeminiOfferExchange.answerSDP(body: Data(#"["v=0"]"#.utf8), response: Self.response(200))
        }
    }

    @Test(arguments: [
        "http://live.example.invalid/connect", "https:///connect", "https://user@live.example.invalid/connect",
        "https://live.example.invalid/connect#part", "https://live.example.invalid/" + String(repeating: "a", count: 2048),
    ])
    func anAddressThatIsNotFullHTTPSPostsNothing(_ address: String) async throws {
        let harness = makeHarness()
        let url = try #require(URL(string: address))
        await #expect(throws: GeminiConnectionError.invalidAddress) { try await harness.connection.open(url: url) }
        #expect(harness.poster.requests.isEmpty)
        #expect(harness.connection.peerIdentity == nil)
    }

    @Test func theProductionPosterDeclinesRedirectsOnAnEphemeralSession() async throws {
        let delegate = GeminiOfferTaskDelegate()
        let session = GeminiOfferSession.ephemeralSession()
        defer { session.invalidateAndCancel() }
        // Created, never resumed: no request leaves.
        let task = session.dataTask(with: URLRequest(url: Self.url))
        let next = await delegate.urlSession(session, task: task, willPerformHTTPRedirection: Self.response(307),
                                             newRequest: URLRequest(url: Self.url))
        #expect(next == nil)
        #expect(session.configuration.httpCookieStorage == nil)
        #expect(session.configuration.urlCredentialStorage == nil)
        #expect(session.configuration.urlCache == nil)
    }

    /// Google's answers carry an empty ICE foundation (`a=candidate: 1 udp`).
    /// WebRTC must take that SDP exactly as it came; the phone never edits it.
    @Test func anAnswerWithAnEmptyICEFoundationIsAppliedUnchanged() async throws {
        let restore = quietAudio()
        defer { restore() }
        let candidate = "a=candidate: 1 udp 2122260223 127.0.0.1 9 typ host"
        let sent = Locked<String?>(nil)
        let harness = makeHarness { request in
            let reply = try await Self.answerReply(request, candidate: candidate)
            let object = try JSONSerialization.jsonObject(with: reply.0) as? [String: Any]
            sent.set(object?["answer_sdp"] as? String)
            return reply
        }
        let task = try await openToAnswer(harness)
        let answer = try #require(sent.value)
        #expect(answer.contains("\r\n" + candidate + "\r\n"))
        #expect(harness.connection.appliedAnswer == answer)
        #expect(harness.connection.remoteDescriptionSDP?.contains("127.0.0.1") == true)
        harness.connection.close()
        await #expect(throws: GeminiConnectionError.closed) { try await task.value }
        #expect(harness.poster.requests.count == 1)
    }
}

// MARK: Readiness and the one deadline

extension GeminiConnectionTests {
    @Test func openingWaitsForPeerChannelAndConnectedUnderOneDeadline() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        let connection = harness.connection
        let done = Flag()
        var finished: Bool { done.value }
        let task = Task {
            try await connection.open(url: Self.url)
            done.value = true
        }
        #expect(await eventually { connection.appliedAnswer != nil })
        #expect(harness.timer.deadlines == [harness.clock.start + .seconds(15)])
        let peer = try #require(connection.peerIdentity)
        let channel = FakeEventsChannel()

        harness.clock.advance(by: .seconds(5))
        connection.delegate.peerStateChanged(.connected, peer: peer)
        await settle()
        #expect(!finished)
        connection.delegate.channelOpened(.init(channel: channel), id: ObjectIdentifier(channel),
                                          label: "events", state: .connecting, peer: peer)
        connection.delegate.channelStateChanged(.open, id: ObjectIdentifier(channel))
        await settle()
        #expect(!finished)
        #expect(!connection.isOpen)
        connection.delegate.received(Self.connected, from: ObjectIdentifier(channel))
        try await task.value
        #expect(finished)
        #expect(connection.isOpen)
        // No signal set a second deadline or moved the first.
        #expect(harness.timer.deadlines == [harness.clock.start + .seconds(15)])
        connection.close()
    }

    @Test func theDeadlineIsSetBeforeTheOfferIsPosted() async throws {
        let restore = quietAudio()
        defer { restore() }
        let seen = Locked<[ContinuousClock.Instant]?>(nil)
        let timer = Locked<ManualTimer?>(nil)
        let harness = makeHarness { _ in
            seen.set(timer.value?.deadlines)
            return (Data(), Self.response(500))
        }
        timer.set(harness.timer)
        await #expect(throws: GeminiConnectionError.vendorRefused(status: 500)) {
            try await harness.connection.open(url: Self.url)
        }
        #expect(seen.value == [harness.clock.start + .seconds(15)])
    }

    @Test func aHangingPostEndsAtTheDeadlineAndItsLateAnswerIsNeverApplied() async throws {
        let restore = quietAudio()
        defer { restore() }
        let gate = Gate()
        let harness = makeHarness { request in
            await gate.wait()
            return try await Self.answerReply(request)
        }
        let connection = harness.connection
        let task = Task { try await connection.open(url: Self.url) }
        #expect(await eventually { harness.poster.requests.count == 1 })
        harness.timer.fire()
        await #expect(throws: GeminiConnectionError.openTimedOut) { try await task.value }
        gate.release()
        await settle()
        #expect(connection.appliedAnswer == nil)
        #expect(connection.peerIdentity == nil)
        #expect(harness.poster.requests.count == 1)
        #expect(await eventually { harness.collected.finished })
    }

    @Test func missingConnectedAtTheDeadlineFailsTheOpen() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        let task = try await openToAnswer(harness)
        let connection = harness.connection
        let peer = try #require(connection.peerIdentity)
        let channel = FakeEventsChannel()
        connection.delegate.peerStateChanged(.connected, peer: peer)
        connection.delegate.channelOpened(.init(channel: channel), id: ObjectIdentifier(channel),
                                          label: "events", state: .open, peer: peer)
        // Connected for another interaction is not readiness.
        connection.delegate.received(Data(#"{"event_type":"interaction.connected","interaction_id":"other"}"#.utf8),
                                     from: ObjectIdentifier(channel))
        await settle()
        harness.timer.fire()
        await #expect(throws: GeminiConnectionError.openTimedOut) { try await task.value }
        #expect(channel.closes == 1)
        #expect(!connection.isOpen)
    }

    @Test(arguments: [
        (#"{"event_type":"interaction.connected"}"#, true),
        (#"{"event_type":"interaction.connected","interaction_id":"example-gemini-interaction"}"#, true),
        (#"{"event_type":"interaction.connected","extension":1.0}"#, true),
        (#"{"event_type":"interaction.connected","interaction_id":"other"}"#, false),
        (#"{"event_type":"interaction.connected","interaction_id":7}"#, false),
        (#"{"event_type":"interaction.connected","usage":{}}"#, false),
        (#"{"event_type":"interaction.connected","event_type":"interaction.connected"}"#, false),
        (#"{"event_type":"interaction.status_update"}"#, false),
        (#"["interaction.connected"]"#, false),
    ])
    func onlyAConnectedForThisInteractionCountsAsReady(_ json: String, _ ready: Bool) {
        #expect(GeminiConnection.Inbox.announcesConnection(Data(json.utf8), interactionID: Self.interactionID) == ready)
    }

    @Test(arguments: ["peer", "channel"])
    func aFailureWhileOpeningEndsTheOpenWithoutAVendorLoss(_ source: String) async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        var losses = 0
        harness.connection.setVendorLossHandler { _, _ in losses += 1 }
        let task = try await openToAnswer(harness)
        let connection = harness.connection
        let peer = try #require(connection.peerIdentity)
        let channel = FakeEventsChannel()
        connection.delegate.channelOpened(.init(channel: channel), id: ObjectIdentifier(channel),
                                          label: "events", state: .open, peer: peer)
        if source == "peer" {
            connection.delegate.peerStateChanged(.failed, peer: peer)
            await #expect(throws: GeminiConnectionError.peerFailed) { try await task.value }
        } else {
            connection.delegate.channelStateChanged(.closing, id: ObjectIdentifier(channel))
            await #expect(throws: GeminiConnectionError.eventsChannelClosed) { try await task.value }
        }
        await settle()
        #expect(losses == 0)
    }
}

// MARK: Google's events channel

extension GeminiConnectionTests {
    @Test func onlyTheFirstRemoteEventsChannelOfThisPeerIsAccepted() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        let task = try await openToAnswer(harness)
        let connection = harness.connection
        let delegate = connection.delegate
        let peer = try #require(connection.peerIdentity)
        let local = try #require(connection.localChannelIdentity)
        let wrongName = FakeEventsChannel()
        let otherPeer = FakeEventsChannel()
        let remote = FakeEventsChannel()
        let second = FakeEventsChannel()

        // The phone's own negotiation channel has the same name and is refused.
        #expect(!delegate.channelOpened(.init(channel: FakeEventsChannel()), id: local, label: "events",
                                        state: .open, peer: peer))
        #expect(!delegate.channelOpened(.init(channel: wrongName), id: ObjectIdentifier(wrongName),
                                        label: "oai-events", state: .open, peer: peer))
        #expect(!delegate.channelOpened(.init(channel: otherPeer), id: ObjectIdentifier(otherPeer),
                                        label: "events", state: .open, peer: ObjectIdentifier(otherPeer)))
        #expect(delegate.channelOpened(.init(channel: remote), id: ObjectIdentifier(remote),
                                       label: "events", state: .open, peer: peer))
        #expect(!delegate.channelOpened(.init(channel: second), id: ObjectIdentifier(second),
                                        label: "events", state: .open, peer: peer))

        // Messages count only from the accepted channel.
        delegate.received(Self.connected, from: local)
        delegate.received(Self.connected, from: ObjectIdentifier(second))
        await settle()
        #expect(harness.collected.items.isEmpty)
        delegate.peerStateChanged(.connected, peer: peer)
        delegate.received(Self.connected, from: ObjectIdentifier(remote))
        try await task.value

        #expect(connection.send(Data(#"{"event_type":"interaction.complete"}"#.utf8)) == .enqueued)
        #expect(remote.sent == [Data(#"{"event_type":"interaction.complete"}"#.utf8)])
        #expect(remote.binarySends == 0)
        #expect(second.sent.isEmpty && wrongName.sent.isEmpty && otherPeer.sent.isEmpty)
        connection.close()
    }

    @Test func messagesAreCapturedInOrderFromTheFirstCallbackBeforeReadiness() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        let task = try await openToAnswer(harness)
        let connection = harness.connection
        let peer = try #require(connection.peerIdentity)
        let channel = FakeEventsChannel()
        let id = ObjectIdentifier(channel)
        let delegate = connection.delegate
        delegate.channelOpened(.init(channel: channel), id: id, label: "events", state: .open, peer: peer)

        // Delivered from WebRTC-like background threads, before the peer is ready.
        let events = [
            #"{"event_type":"interaction.connected"}"#,
            #"{"event_type":"usage_update","interaction_id":"example-gemini-interaction","usage":{"total_tokens":3}}"#,
            #"{"event_type":"function_call","call_id":"example-call","name":"ask","arguments":{"question":"Which day?"}}"#,
        ]
        for json in events {
            harness.clock.advance(by: .seconds(1))
            await Task.detached { delegate.received(Data(json.utf8), from: id) }.value
        }
        #expect(await eventually { harness.collected.messages.count == 3 })
        let messages = harness.collected.messages
        #expect(messages.map(\.bytes) == events.map { Data($0.utf8) })
        #expect(messages.map(\.receivedAt) == [1, 2, 3].map { harness.clock.start + .seconds($0) })
        #expect(harness.budget.used(by: .rawMessages).bytes == events.reduce(0) { $0 + $1.utf8.count })

        // The connected already captured counts once the peer is ready.
        delegate.peerStateChanged(.connected, peer: peer)
        try await task.value
        #expect(connection.isOpen)
        connection.close()
    }

    @Test func aMessageOverTheBudgetIsReportedOnceAndNothingAfterItIsCaptured() async throws {
        let restore = quietAudio()
        defer { restore() }
        let budget = CallPayloadBudget(limit: CallPayloadAmount(bytes: 64, batches: 1, ledgerEntries: 1))
        let harness = makeHarness(budget: budget)
        let task = try await openToAnswer(harness)
        let connection = harness.connection
        let peer = try #require(connection.peerIdentity)
        let channel = FakeEventsChannel()
        let id = ObjectIdentifier(channel)
        connection.delegate.channelOpened(.init(channel: channel), id: id, label: "events", state: .open, peer: peer)
        connection.delegate.received(Self.connected, from: id)
        connection.delegate.received(Data(String(repeating: " ", count: 64).utf8), from: id)
        connection.delegate.received(Data(#"{"event_type":"output.audio.start"}"#.utf8), from: id)
        #expect(await eventually { harness.collected.items.count == 2 })
        await settle()
        #expect(harness.collected.items.count == 2)
        guard case .oversized = harness.collected.items.last else {
            Issue.record("Expected the oversized delivery last")
            return
        }
        #expect(harness.collected.messages.map(\.bytes) == [Self.connected])
        connection.close()
        await #expect(throws: GeminiConnectionError.closed) { try await task.value }
    }
}

// MARK: Loss, writable signal and sending

extension GeminiConnectionTests {
    @Test func aFailedPeerAfterOpeningIsOneVendorLossAndADisconnectionIsNone() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        let channel = try await openReady(harness)
        let connection = harness.connection
        let peer = try #require(connection.peerIdentity)
        var losses: [(GeminiOutboundChannelID, GeminiVendorLoss)] = []
        connection.setVendorLossHandler { losses.append(($0, $1)) }

        connection.delegate.peerStateChanged(.disconnected, peer: peer)
        connection.delegate.peerStateChanged(.connected, peer: peer)
        await settle()
        #expect(losses.isEmpty)
        #expect(connection.isOpen)

        connection.delegate.peerStateChanged(.failed, peer: peer)
        connection.delegate.peerStateChanged(.failed, peer: peer)
        connection.delegate.channelStateChanged(.closed, id: ObjectIdentifier(channel))
        #expect(await eventually { !losses.isEmpty })
        await settle()
        #expect(losses.count == 1)
        #expect(losses.first?.0 == connection.outboundChannelID)
        #expect(losses.first?.1 == .peerFailed)
        #expect(!connection.isOpen)
        #expect(connection.send(Data("{}".utf8)) == .rejected)
        connection.close()
    }

    @Test(arguments: ["closing", "closed"])
    func theEventsChannelClosingIsVendorLossButACleanCloseIsNot(_ stateName: String) async throws {
        let state: RTCDataChannelState = stateName == "closing" ? .closing : .closed
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        let channel = try await openReady(harness)
        let connection = harness.connection
        var losses: [GeminiVendorLoss] = []
        connection.setVendorLossHandler { losses.append($1) }
        connection.delegate.channelStateChanged(state, id: ObjectIdentifier(channel))
        #expect(await eventually { losses == [.eventsChannelClosed] })

        let clean = makeHarness()
        let cleanChannel = try await openReady(clean)
        var cleanLosses = 0
        clean.connection.setVendorLossHandler { _, _ in cleanLosses += 1 }
        clean.connection.close()
        clean.connection.delegate.channelStateChanged(.closed, id: ObjectIdentifier(cleanChannel))
        await settle()
        #expect(cleanLosses == 0)
        #expect(cleanChannel.closes == 1)
        connection.close()
    }

    @Test func theWritableSignalFollowsABufferDecreaseOrAStateChange() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        let channel = try await openReady(harness)
        let connection = harness.connection
        let id = ObjectIdentifier(channel)
        var signals = 0
        connection.setWritableHandler { signals += 1 }

        channel.bufferedAmount = 50
        #expect(connection.send(Data("{}".utf8)) == .enqueued)
        connection.delegate.bufferedAmountChanged(to: 60, id: id)
        await settle()
        #expect(signals == 0)
        connection.delegate.bufferedAmountChanged(to: 20, id: id)
        #expect(await eventually { signals == 1 })
        connection.delegate.channelStateChanged(.open, id: id)
        #expect(await eventually { signals == 2 })

        connection.close()
        connection.delegate.bufferedAmountChanged(to: 0, id: id)
        connection.delegate.channelStateChanged(.closed, id: id)
        await settle()
        #expect(signals == 2)
    }

    @Test func sendingNeedsTheOpenEventsChannelAndARefusalStaysARefusal() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        let event = Data(#"{"event_type":"input","content":[{"type":"text","text":"Thursday."}]}"#.utf8)
        #expect(harness.connection.send(event) == .rejected)
        let channel = try await openReady(harness)
        let connection = harness.connection
        #expect(connection.interactionID == Self.interactionID)
        channel.accepts = false
        #expect(connection.send(event) == .rejected)
        channel.accepts = true
        #expect(connection.send(event) == .enqueued)
        #expect(channel.sent == [event])
        connection.close()
        connection.close()
        #expect(connection.send(event) == .rejected)
        #expect(channel.sent == [event])
        #expect(channel.closes == 1)
    }
}

// MARK: Media, teardown and what errors say

extension GeminiConnectionTests {
    @Test func audioMuteAndStoppedMediaAreSeparateSwitches() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        try await openReady(harness)
        let connection = harness.connection
        #expect(!connection.isMicrophoneSending && !connection.isRemoteAudioPlaying)

        connection.setAudioEnabled(true)
        #expect(connection.isMicrophoneSending && connection.isRemoteAudioPlaying)
        connection.setMicrophoneMuted(true)
        #expect(!connection.isMicrophoneSending && connection.isRemoteAudioPlaying)
        connection.setMicrophoneMuted(false)
        #expect(connection.isMicrophoneSending)
        connection.setAudioEnabled(false)
        #expect(!connection.isMicrophoneSending && !connection.isRemoteAudioPlaying)

        // Hang-up: media stops for good while the channel stays for the last usage.
        connection.setAudioEnabled(true)
        connection.stopMedia()
        connection.setAudioEnabled(true)
        #expect(!connection.isMicrophoneSending && !connection.isRemoteAudioPlaying)
        #expect(connection.isOpen)
        #expect(connection.send(Data(#"{"event_type":"interaction.complete"}"#.utf8)) == .enqueued)
        connection.close()
        #expect(await connection.level() == 0)
        #expect(await connection.remoteLevel() == 0)
    }

    /// Two real connections on this device. The other side stands in for a vendor that decodes only VP8.
    @Test func theCameraReachesAVendorThatTakesOnlyVP8() async throws {
        let restore = quietAudio()
        defer { restore() }
        let vendor = try VendorPeer()
        defer { vendor.close() }
        let harness = makeHarness { try await vendor.reply(to: $0) }
        let connection = harness.connection
        defer { connection.close() }
        try await connection.open(url: Self.url)
        #expect(connection.videoNegotiated)
        let output = WebRTCCallVideoOutput()
        #expect(connection.attachVideo(output.track))
        let deadline = ContinuousClock.now + .seconds(15)
        var decoded = 0
        // One picture a second, as a call sends them.
        while decoded < 2, ContinuousClock.now < deadline {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, CallFrameShaper.width, CallFrameShaper.height, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()] as CFDictionary, &buffer)
            let time = Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
            output.feed(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: try #require(buffer)), rotation: ._0, timeStampNs: time))
            try await Task.sleep(for: .seconds(1))
            decoded = await vendor.framesDecoded()
        }
        #expect(decoded >= 2)
    }

    /// Google may answer without taking video. The camera then must not seem to work.
    @Test func aDeclinedVideoLineTakesNoCamera() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness { request in
            let answer = try await AnswerWriter.answer(for: Self.offer(in: request), candidate: nil)
            let parts = answer.components(separatedBy: "\r\nm=video")
            try #require(parts.count == 2)
            // Google's way to decline: port 0 with the direction still `recvonly`, and the line outside the bundle.
            let mid = try #require(parts[1].components(separatedBy: "\r\n").first { $0.hasPrefix("a=mid:") }).dropFirst(6)
            let bundle = try #require(parts[0].components(separatedBy: "\r\n").first { $0.hasPrefix("a=group:BUNDLE") })
            let kept = bundle.split(separator: " ").filter { $0 != mid }.joined(separator: " ")
            let port = try #require(parts[1].split(separator: " ").first)
            let declined = parts[0].replacingOccurrences(of: bundle, with: kept) + "\r\nm=video 0" + parts[1].dropFirst(1 + port.count)
            #expect(declined.contains("a=recvonly"))
            return (try JSONSerialization.data(withJSONObject: ["answer_sdp": declined]), Self.response(200))
        }
        try await openReady(harness)
        #expect(harness.connection.hasVideoSlot && !harness.connection.videoNegotiated)
        #expect(!harness.connection.attachVideo(WebRTCCallVideoOutput().track))
        #expect(harness.connection.attachedVideoTrack == nil)
        harness.connection.close()
    }

    @Test func aVideoTrackFillsTheNegotiatedSlotOnlyWhileOpen() async throws {
        let restore = quietAudio()
        defer { restore() }
        let harness = makeHarness()
        let factory = WebRTCShared.factory
        let track = factory.videoTrack(with: factory.videoSource(), trackId: "test-camera")
        #expect(!harness.connection.attachVideo(track))
        try await openReady(harness)
        let connection = harness.connection
        #expect(connection.hasVideoSlot)
        #expect(connection.attachedVideoTrack == nil)
        #expect(connection.attachVideo(track))
        #expect(connection.attachedVideoTrack?.trackId == "test-camera")
        connection.detachVideo()
        #expect(connection.attachedVideoTrack == nil)
        connection.attachVideo(track)
        connection.stopMedia()
        #expect(connection.attachedVideoTrack == nil)
        #expect(!connection.attachVideo(track))
        connection.close()
    }

    @Test func closingDuringTheOfferPostEndsTheOpenAndIgnoresEverythingLate() async throws {
        let restore = quietAudio()
        defer { restore() }
        let gate = Gate()
        let harness = makeHarness { request in
            await gate.wait()
            return try await Self.answerReply(request)
        }
        let connection = harness.connection
        var losses = 0
        var signals = 0
        connection.setVendorLossHandler { _, _ in losses += 1 }
        connection.setWritableHandler { signals += 1 }
        let task = Task { try await connection.open(url: Self.url) }
        #expect(await eventually { harness.poster.requests.count == 1 })
        let peer = try #require(connection.peerIdentity)
        let channel = FakeEventsChannel()
        connection.close()
        await #expect(throws: GeminiConnectionError.closed) { try await task.value }

        gate.release()
        #expect(!connection.delegate.channelOpened(.init(channel: channel), id: ObjectIdentifier(channel),
                                                   label: "events", state: .open, peer: peer))
        connection.delegate.peerStateChanged(.failed, peer: peer)
        connection.delegate.received(Self.connected, from: ObjectIdentifier(channel))
        await settle()
        connection.close()
        #expect(connection.appliedAnswer == nil)
        #expect(harness.poster.requests.count == 1)
        #expect(harness.collected.items.isEmpty)
        #expect(harness.collected.finished)
        #expect(losses == 0 && signals == 0)
        await #expect(throws: GeminiConnectionError.closed) { try await connection.open(url: Self.url) }
        #expect(harness.poster.requests.count == 1)
    }

    @Test func cancellingTheOpenClosesTheConnection() async throws {
        let restore = quietAudio()
        defer { restore() }
        let gate = Gate()
        let harness = makeHarness { request in
            await gate.wait()
            return try await Self.answerReply(request)
        }
        let connection = harness.connection
        let task = Task { try await connection.open(url: Self.url) }
        #expect(await eventually { harness.poster.requests.count == 1 })
        task.cancel()
        await #expect(throws: GeminiConnectionError.closed) { try await task.value }
        gate.release()
        await settle()
        #expect(connection.appliedAnswer == nil)
        #expect(!connection.isOpen)
    }

    @Test func eachConnectionHasItsOwnIdentity() {
        let first = GeminiConnection(interactionID: Self.interactionID, budget: CallPayloadBudget())
        let second = GeminiConnection(interactionID: Self.interactionID, budget: CallPayloadBudget())
        #expect(first.outboundChannelID != second.outboundChannelID)
        first.close()
        second.close()
    }

    @Test func errorsSayOnlyTheirKind() {
        let errors: [GeminiConnectionError] = [
            .invalidAddress, .offerFailed, .network, .vendorRefused(status: 302), .unreadableAnswer, .answerRejected,
            .openTimedOut, .peerFailed, .eventsChannelClosed, .closed,
        ]
        for error in errors {
            let text = "\(error) \(String(reflecting: error)) \(error.localizedDescription)"
            #expect(text.hasPrefix("Gemini connection: "))
            for secret in ["example.invalid", "synthetic-pass", "v=0", "offer_sdp", "answer_sdp"] {
                #expect(!text.contains(secret))
            }
        }
    }

    /// WebRTC is one exact release, so resolving packages never brings in an
    /// untested build.
    @Test func webRTCIsPinnedToOneRelease() throws {
        let project = try String(contentsOf: UserFacingCopyTests.repositoryRoot.appendingPathComponent("project.yml"),
                                 encoding: .utf8)
        #expect(project.contains("exactVersion: 157.0.0"))
    }
}
