import Foundation
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

/// A computer that serves the recorded details, list and previews, and
/// answers runs from a script, keeping every request it was sent.
actor CommandHost: ManagementClient {
    enum Run: Sendable {
        /// The module's reply body (`RunReply`).
        case reply(String)
        /// A refusal carrying `code`.
        case refuse(String)
        case argumentRefusal(Data)
        /// The reply is lost on the way back; the connection holds the call
        /// under an effect id.
        case lost
        /// The module holds the call open, as while it waits for approval.
        case hang
    }

    enum Settled: Sendable {
        case reply(String)
        case indeterminate
        case notSent
    }

    struct Sent: @unchecked Sendable {
        let method: String
        let params: [String: Any]
        var requestID: String? { params["request_id"] as? String }
        var previewVersion: String? { params["preview_version"] as? String }
    }

    private var runs: [Run]
    private var settled: [Settled]
    private var previews: [Data]
    private let previewRefusals: [Int: Data]
    private let previewDelay: Duration
    private let details: Data
    private let list: Data
    /// The reply to every other read, such as the transcript page.
    private let other: Data?
    private(set) var sent: [Sent] = []
    private(set) var lookups = 0

    init(details: Data? = nil, list: Data? = nil, previews: [Data], runs: [Run] = [], settled: [Settled] = [],
         other: Data? = nil, previewRefusals: [Int: Data] = [:], previewDelay: Duration = .zero) throws {
        self.details = try details ?? PhoneCommandSamples.reply("phone-01-details", method: .sessionDetails)
        self.list = try list ?? PhoneCommandSamples.reply("phone-02-list", method: .commandsList)
        self.previews = previews
        self.runs = runs
        self.settled = settled
        self.other = other
        self.previewRefusals = previewRefusals
        self.previewDelay = previewDelay
    }

    var runRequests: [Sent] { sent.filter { $0.method == FedOperation.commandsRun.rawValue } }
    var previewRequests: [Sent] { sent.filter { $0.method == FedOperation.commandsPreview.rawValue } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let object = try JSONSerialization.jsonObject(with: FedJSONObject.snapshot(params).jsonData())
        sent.append(Sent(method: method, params: object as? [String: Any] ?? [:]))
        switch method {
        case FedOperation.sessionDetails.rawValue: return details
        case FedOperation.commandsList.rawValue: return list
        case FedOperation.commandsPreview.rawValue:
            let refusal = previewRefusals[previewRequests.count]
            if previewDelay > .zero { try await Task.sleep(for: previewDelay) }
            if let refusal { return try FedManagementClient.decodeReply(body: refusal, method: method) }
            guard !previews.isEmpty else { throw FedFailure.disconnected }
            return previews.count > 1 ? previews.removeFirst() : previews[0]
        case FedOperation.commandsRun.rawValue:
            guard !runs.isEmpty else { throw FedFailure.disconnected }
            switch runs.removeFirst() {
            case .reply(let body): return Data(body.utf8)
            case .refuse(let code): throw FedFailure.moduleError(code: code)
            case .argumentRefusal(let body): return try FedManagementClient.decodeReply(body: body, method: method)
            case .lost: throw LostReply()
            case .hang:
                try await Task.sleep(for: .seconds(600))
                throw CancellationError()
            }
        default:
            if let other { return other }
            throw FedFailure.catalogTargetUnavailable
        }
    }

    struct LostReply: Error {}

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: "effect-1")
        } catch is LostReply {
            throw ManagementTrackedCallError(effect: "effect-1", underlying: FedFailure.disconnected)
        } catch {
            throw ManagementTrackedCallError(effect: "effect-1", underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups += 1
        guard !settled.isEmpty else { throw FedSettledOutcomeError.timedOut }
        switch settled.removeFirst() {
        case .reply(let body): return Data(body.utf8)
        case .indeterminate: throw FedFailure.indeterminateMutation
        case .notSent: throw FedFailure.mutationNotSent(code: "session_lost_before_write")
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }
}

/// `CommandHost` on a slow link: each preview's reply waits until the test
/// lets it through.
actor SlowPreviewHost: ManagementClient {
    let host: CommandHost
    private(set) var asked = 0
    private var held: [CheckedContinuation<Void, Never>] = []

    init(_ host: CommandHost) { self.host = host }

    var waiting: Int { held.count }

    func letReplyThrough() {
        guard !held.isEmpty else { return }
        held.removeFirst().resume()
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.commandsPreview.rawValue {
            asked += 1
            await withCheckedContinuation { held.append($0) }
        }
        return try await host.call(method: method, params: params)
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }
}

/// Hands out "id-1", "id-2", … so a test sees exactly how many ids a press made.
final class RequestIDs: @unchecked Sendable {
    private(set) var made = 0
    func next() -> String {
        made += 1
        return "id-\(made)"
    }
}

@MainActor
@Suite("User command runs", .serialized)
struct UserCommandRunTests {
    static let flushAvailable = #"{"version":"flush-v1","available":true,"effect":"Lands queued drops","facts":[{"label":"Queued drops","value":3.0,"noun":"parts"}]}"#
    static let flushAvailableAgain = #"{"version":"flush-v2","available":true,"effect":"Lands queued drops","facts":[{"label":"Queued drops","value":4.0,"noun":"parts"}]}"#
    static let scheduled = #"{"outcome":"scheduled","facts":[{"label":"Dropped","value":3.0,"noun":"parts"}]}"#

    /// A palette over `host`, with the recorded subject, its command list
    /// loaded and Flush context picked with its preview on screen.
    private func flushPicked(
        _ host: CommandHost, ids: RequestIDs, confirmOwner: @escaping (String) async -> Bool = { _ in true },
        pick title: String = "Flush context"
    ) async throws -> CommandPalette {
        let palette = CommandPalette(
            client: host, computerName: "home-mac", makeRequestID: ids.next, confirmOwner: confirmOwner,
            runner: CommandRunner(client: host, sleep: { _ in }))
        palette.setSubject(try PhoneCommandSamples.subject)
        await palette.listLoaded()
        let command = try #require(palette.commands.first { $0.title == title })
        palette.pick(command)
        await palette.previewLoaded()
        return palette
    }

    /// Occipital's recorded flush: the available preview, then the run under
    /// its version, answered `scheduled` with its facts.
    @Test func aHeldRunSendsTheShownPreviewsVersionAndShowsTheResult() async throws {
        let scheduled = try PhoneCommandSamples.reply("11-run-flush-scheduled", method: .commandsRun)
        let host = try CommandHost(
            previews: [try PhoneCommandSamples.reply("10-preview-flush-available", method: .commandsPreview)],
            runs: [.reply(String(decoding: scheduled, as: UTF8.self))])
        let ids = RequestIDs()
        let palette = try await flushPicked(host, ids: ids)
        let version = "acf4e9d7a93559f8416cb9484ec68a7e49b395d52cf56298c6b53a09ca97bd2c"
        #expect(palette.runnablePreview?.version == version)

        // Flush is reversible and changes context: a tap alone sends nothing.
        await palette.run(held: false)
        #expect(await host.runRequests.isEmpty)
        #expect(ids.made == 0)

        await palette.run(held: true)
        let runs = await host.runRequests
        #expect(runs.count == 1)
        #expect(runs.first?.previewVersion == version)
        #expect(runs.first?.requestID == "id-1")
        let result = try #require(palette.result)
        #expect(result.sentence == "Takes effect on the Fonso's next request.")
        #expect(result.facts.map(\.text) == [
            "125 parts", "about 121k tokens", "about 246k tokens", "26 views",
        ])
        #expect(result.succeeded)
        #expect(palette.picked == nil)
    }

    /// The rule that matters most: a repeat of a press whose fate is unsure
    /// goes out under that press's id. A retry that minted a new id would
    /// show "id-2" here.
    @Test func retriesNeverMintANewRequestID() async throws {
        let host = try CommandHost(
            previews: [Data(Self.flushAvailable.utf8)],
            runs: [.refuse("unavailable"), .refuse("command_unavailable"), .refuse("command_outcome_unknown"),
                   .reply(Self.scheduled)])
        let ids = RequestIDs()
        let palette = try await flushPicked(host, ids: ids)
        await palette.run(held: true)
        let runs = await host.runRequests
        #expect(runs.count == 4)
        #expect(runs.map(\.requestID) == ["id-1", "id-1", "id-1", "id-1"])
        #expect(Set(runs.map { NSDictionary(dictionary: $0.params) }).count == 1)
        #expect(ids.made == 1)
        #expect(palette.result?.sentence == "Takes effect on the Fonso's next request.")
    }

    @Test func aLostReplySettlesFromTheConnectionsRecordWithoutSendingAgain() async throws {
        let host = try CommandHost(
            previews: [Data(Self.flushAvailable.utf8)], runs: [.lost], settled: [.reply(Self.scheduled)])
        let ids = RequestIDs()
        let palette = try await flushPicked(host, ids: ids)
        await palette.run(held: true)
        #expect(await host.runRequests.count == 1)
        #expect(await host.lookups == 1)
        #expect(palette.result?.sentence == "Takes effect on the Fonso's next request.")
    }

    @Test func aRunTheConnectionCantSettleRepeatsUnderTheSameID() async throws {
        let host = try CommandHost(
            previews: [Data(Self.flushAvailable.utf8)], runs: [.lost, .lost, .reply(Self.scheduled)],
            settled: [.indeterminate, .notSent])
        let ids = RequestIDs()
        let palette = try await flushPicked(host, ids: ids)
        await palette.run(held: true)
        let runs = await host.runRequests
        #expect(runs.map(\.requestID) == ["id-1", "id-1", "id-1"])
        #expect(ids.made == 1)
        #expect(palette.result?.sentence == "Takes effect on the Fonso's next request.")
    }

    @Test func aModuleThatStaysUnavailableGetsAPlainSentenceAndNothingRan() async throws {
        let host = try CommandHost(
            previews: [Data(Self.flushAvailable.utf8)],
            runs: [.refuse("unavailable"), .refuse("unavailable"), .refuse("unavailable"), .refuse("unavailable")])
        let ids = RequestIDs()
        let palette = try await flushPicked(host, ids: ids)
        await palette.run(held: true)
        #expect(await host.runRequests.map(\.requestID) == ["id-1", "id-1", "id-1", "id-1"])
        #expect(palette.notice == "Couldn't reach Context and Memory Manager on home-mac. Try again.")
        #expect(palette.result == nil)
        #expect(palette.picked != nil)
        #expect(palette.phase == .idle)
    }

    @Test func aRunThePhoneIsntGrantedSaysSo() async throws {
        let host = try CommandHost(previews: [Data(Self.flushAvailable.utf8)], runs: [.refuse("not_exposed")])
        let palette = try await flushPicked(host, ids: RequestIDs())
        await palette.run(held: true)
        #expect(palette.notice == "This phone isn't allowed to run commands on home-mac.")
        #expect(await host.runRequests.count == 1)
    }

    @Test func unpickingACanceledRefreshDoesNotBlockLaterPreviews() async throws {
        let host = try CommandHost(previews: [Data(Self.flushAvailable.utf8), Data(Self.flushAvailable.utf8),
                                              Data(Self.flushAvailableAgain.utf8)])
        let palette = try await flushPicked(host, ids: RequestIDs())
        let command = try #require(palette.picked)
        palette.conversationChanged()
        palette.unpick()
        palette.pick(command)
        await palette.previewLoaded()
        try #require(palette.runnablePreview?.version == "flush-v1")
        palette.conversationChanged()
        let deadline = ContinuousClock.now + .seconds(2)
        while palette.runnablePreview?.version != "flush-v2", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(palette.runnablePreview?.version == "flush-v2")
    }

    /// While the reply is being written, every change to it reaches the
    /// palette. A preview slower than the refresh interval still arrives, and
    /// all the changes made meanwhile bring exactly one more.
    @Test func aSlowPreviewArrivesWhileTheConversationKeepsChanging() async throws {
        let host = SlowPreviewHost(try CommandHost(
            previews: [Data(Self.flushAvailable.utf8), Data(Self.flushAvailableAgain.utf8)]))
        let palette = CommandPalette(client: host, computerName: "home-mac")
        palette.setSubject(try PhoneCommandSamples.subject)
        await palette.listLoaded()
        palette.pick(try #require(palette.commands.first { $0.title == "Flush context" }))
        try #require(await WatchTestSupport.eventually { await host.waiting == 1 })

        // Longer than two refresh intervals.
        let deadline = ContinuousClock.now + CommandPalette.refreshInterval * 2 + .milliseconds(200)
        while ContinuousClock.now < deadline {
            palette.conversationChanged()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await host.asked == 1, "a conversation change replaced a preview still on its way")

        await host.letReplyThrough()
        #expect(await WatchTestSupport.eventually { palette.runnablePreview?.version == "flush-v1" })
        #expect(await WatchTestSupport.eventually { await host.asked == 2 }, "the changes were never looked at")
        while await host.waiting > 0 { await host.letReplyThrough() }
        #expect(await WatchTestSupport.eventually { palette.runnablePreview?.version == "flush-v2" })
        try await Task.sleep(for: CommandPalette.refreshInterval + .milliseconds(200))
        #expect(await host.asked == 2, "one round of changes asked for more than one preview")
        while await host.waiting > 0 { await host.letReplyThrough() }
    }

    @Test func conversationRefreshKeepsArgumentPreviewAndRunEnabled() async throws {
        let list = try CommandSettingsSamples.list(args: #"""
        [{"key":"count","kind":"number","label":"Count"}]
        """#)
        let host = try CommandHost(list: list,
                                   previews: [Data(Self.flushAvailable.utf8), Data(Self.flushAvailableAgain.utf8)])
        let palette = try await flushPicked(host, ids: RequestIDs(), pick: "Settings")
        palette.setArgument(.text("12"), for: "count")
        await palette.previewLoaded()
        let shown = try #require(palette.runSnapshot)
        #expect(shown.args == ["count": .number(12)])

        var previews: [CommandPalette.PreviewState?] = []
        var runSnapshots: [CommandPalette.RunSnapshot?] = []
        palette.onChange = { [weak palette] in
            previews.append(palette?.preview)
            runSnapshots.append(palette?.runSnapshot)
        }
        palette.conversationChanged()
        let deadline = ContinuousClock.now + .seconds(2)
        while await host.previewRequests.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let refresh = try #require(await host.previewRequests.dropFirst().first)
        #expect(refresh.params["args"] as? [String: Double] == ["count": 12])
        await palette.previewLoaded()

        let updated = try #require(palette.runSnapshot)
        #expect(updated.preview.version == "flush-v2")
        #expect(updated.args == shown.args)
        #expect(previews.last == .some(.loaded(updated.preview)))
        #expect(previews.allSatisfy { $0 == .loaded(shown.preview) || $0 == .loaded(updated.preview) })
        #expect(runSnapshots.allSatisfy { $0 == shown || $0 == updated })
    }

    /// `preview_stale`: nothing ran. The fresh preview replaces the old one,
    /// and only a new press runs, against the new version and with a new id.
    @Test func aStalePreviewVoidsThePress() async throws {
        let host = try CommandHost(
            previews: [Data(Self.flushAvailable.utf8), Data(Self.flushAvailableAgain.utf8)],
            runs: [.reply(String(decoding: try PhoneCommandSamples.reply("08-run-flush-stale", method: .commandsRun),
                                 as: UTF8.self)),
                   .reply(Self.scheduled)])
        let ids = RequestIDs()
        let palette = try await flushPicked(host, ids: ids)
        await palette.run(held: true)
        await palette.previewLoaded()
        #expect(palette.result == nil)
        #expect(palette.picked?.title == "Flush context")
        #expect(palette.runnablePreview?.version == "flush-v2")
        #expect(palette.notice == CommandWording.outcome("preview_stale"))
        #expect(await host.runRequests.count == 1)

        await palette.run(held: true)
        let runs = await host.runRequests
        #expect(runs.map(\.previewVersion) == ["flush-v1", "flush-v2"])
        #expect(runs.map(\.requestID) == ["id-1", "id-2"])
    }

    /// `not_ready`: nothing ran, so the command stays open with its preview
    /// read again, and the next press runs it.
    @Test func aRunThatWasNotReadyStaysOpenToRunAgain() async throws {
        let notReady = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/mc-user-commands-samples-v8/wrapup-run-not-ready.json")
        let host = try CommandHost(
            previews: [Data(Self.flushAvailable.utf8), Data(Self.flushAvailableAgain.utf8)],
            runs: [.reply(String(decoding: try Data(contentsOf: notReady), as: UTF8.self)), .reply(Self.scheduled)])
        let palette = try await flushPicked(host, ids: RequestIDs())
        await palette.run(held: true)
        await palette.previewLoaded()
        #expect(palette.result == nil)
        #expect(palette.notice == "Not ready yet. Try again in a moment.")
        #expect(palette.runnablePreview?.version == "flush-v2")
        await palette.run(held: true)
        #expect(await host.runRequests.count == 2)
    }

    @Test func anUnavailablePreviewOffersNoRun() async throws {
        let host = try CommandHost(previews: [
            try PhoneCommandSamples.reply("phone-03-preview-flush", method: .commandsPreview),
        ])
        let palette = try await flushPicked(host, ids: RequestIDs())
        #expect(palette.runnablePreview == nil)
        await palette.run(held: true)
        #expect(await host.runRequests.isEmpty)
        guard case .preview(let card) = CommandOverlayLayout.content(of: palette) else {
            Issue.record("no preview card")
            return
        }
        #expect(card.body == .unavailable(
            "The queued drops are all in the Fonso's recent work, so nothing can be flushed yet."))
    }

    @Test func aReadCommandsPreviewIsTheAnswer() async throws {
        let host = try CommandHost(previews: [
            try PhoneCommandSamples.reply("phone-04-preview-status", method: .commandsPreview),
        ])
        let palette = try await flushPicked(host, ids: RequestIDs(), pick: "Context status")
        #expect(palette.picked?.confirmation == .previewOnly)
        #expect(palette.runnablePreview == nil)
        await palette.run(held: true)
        #expect(await host.runRequests.isEmpty)
    }

    @Test func buildingThePaletteDoesNotAskForVerification() throws {
        let host = try CommandHost(previews: [])
        let reads = Mutex(0)
        let palette = CommandPalette(client: host, computerName: nil, confirmOwner: { _ in
            reads.withLock { $0 += 1 }
            return false
        })
        #expect(palette.picked == nil)
        #expect(reads.withLock { $0 } == 0)
    }

    @Test func theOwnerCheckComesBeforeAnythingIsSent() async throws {
        let list = #"{"commands":[{"module":"example","command":{"id":"wipe","title":"Wipe cache","summary":"Deletes the cache.","subject":"session","args":[],"effects":["destroys"],"run":{}}}]}"#
        let host = try CommandHost(
            list: Data(list.utf8), previews: [Data(Self.flushAvailable.utf8)], runs: [.reply(Self.scheduled)])
        let ids = RequestIDs()
        let reads = Mutex(0)
        let palette = try await flushPicked(
            host, ids: ids, confirmOwner: { _ in
                reads.withLock { $0 += 1 }
                return false
            }, pick: "Wipe cache")
        #expect(palette.picked?.confirmation == .holdThenBiometric)
        #expect(reads.withLock { $0 } == 0)
        await palette.run(held: true)
        #expect(await host.runRequests.isEmpty)
        #expect(ids.made == 0)
        #expect(reads.withLock { $0 } == 1)
        #expect(palette.notice == "The command didn’t run. Verifying it’s you didn’t complete.")
    }

    // MARK: The bar

    @Test func aSlashOffersCommandsButTypedTextNeverBecomesOne() async throws {
        let host = try CommandHost(previews: [Data(Self.flushAvailable.utf8)])
        let palette = CommandPalette(client: host, computerName: nil)
        palette.setSubject(try PhoneCommandSamples.subject)
        await palette.listLoaded()

        palette.draftChanged("/")
        #expect(palette.suggestions.map(\.title) == ["Flush context", "Context status"])
        palette.draftChanged("/sta")
        #expect(palette.suggestions.map(\.title) == ["Context status"])
        palette.draftChanged("/foo")
        #expect(palette.suggestions.isEmpty)
        #expect(palette.picked == nil)
        palette.draftChanged("hello /flush")
        #expect(palette.suggestions.isEmpty)
        palette.draftChanged("/fl", hasOtherContent: true)
        #expect(palette.suggestions.isEmpty)

        palette.draftChanged("/fl")
        let flush = try #require(palette.suggestions.first)
        palette.pick(flush)
        #expect(palette.picked == flush)
        #expect(palette.suggestions.isEmpty)
        palette.unpick()
        #expect(palette.picked == nil)
    }

    @Test func aChatWithoutASubjectShowsNoCommands() async throws {
        let host = try CommandHost(previews: [])
        let palette = CommandPalette(client: host, computerName: nil)
        palette.setSubject(nil)
        palette.draftChanged("/")
        #expect(palette.commands.isEmpty)
        #expect(palette.suggestions.isEmpty)
        #expect(CommandOverlayLayout.content(of: palette) == .none)
        #expect(await host.sent.isEmpty)

        // An empty list offers none either.
        let empty = try CommandHost(list: Data(#"{"commands":[]}"#.utf8), previews: [])
        let emptyPalette = CommandPalette(client: empty, computerName: nil)
        emptyPalette.setSubject(try PhoneCommandSamples.subject)
        await emptyPalette.listLoaded()
        emptyPalette.draftChanged("/")
        #expect(emptyPalette.suggestions.isEmpty)
    }

    /// The chat's own details read hands the subject over; a chat without
    /// a readable route never reads details, so it never gets one.
    @Test func theChatsDetailsReadNamesTheSubject() async throws {
        let host = try CommandHost(previews: [])
        let stop = SessionStop(client: host, route: .occipital, session: "ses_ff62ce462ffe6w3gKG1wPcHK6N", harness: "opencode2")
        var handed: [UserCommandSubject?] = []
        stop.onCommandSubject = { handed.append($0) }
        stop.open()
        for _ in 0..<200 where handed.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(handed == [try PhoneCommandSamples.subject])
        let details = try #require(await host.sent.first)
        #expect(details.method == FedOperation.sessionDetails.rawValue)
        #expect(details.params["commandSubject"] as? Bool == true)
        #expect(details.params["harness"] as? String == "opencode2")

        let unavailable = try CommandHost(previews: [])
        let unavailableStop = SessionStop(client: unavailable, route: nil, session: "s", harness: "opencode")
        unavailableStop.onCommandSubject = { _ in Issue.record("a chat without a readable route got a subject") }
        unavailableStop.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await unavailable.sent.isEmpty)
    }

    @Test func overlayHeightsAreFixedPerState() async throws {
        let host = try CommandHost(previews: [Data(Self.flushAvailable.utf8)])
        let palette = try await flushPicked(host, ids: RequestIDs())
        let loaded = CommandOverlayLayout.height(of: CommandOverlayLayout.content(of: palette), width: 393)
        // A refresh that brings the same shape keeps the same height.
        palette.conversationChanged()
        try await Task.sleep(for: .milliseconds(20))
        await palette.previewLoaded()
        #expect(CommandOverlayLayout.height(of: CommandOverlayLayout.content(of: palette), width: 393) == loaded)
        #expect(loaded > 0)
    }

    @Test func editsDebouncePreviewAndRunUsesOnlyTheShownChangedArguments() async throws {
        let recording = PhoneCommandRecording.v3
        let available = try recording.reply("06-preview-wrapup-opencode2", method: .commandsPreview)
        let host = try CommandHost(list: recording.reply("01-list-opencode2", method: .commandsList),
                                   previews: [available, Data(Self.flushAvailableAgain.utf8)],
                                   runs: [.reply(Self.scheduled)], previewDelay: .milliseconds(200))
        let palette = try await flushPicked(host, ids: RequestIDs(), pick: "Summarize history")
        let initialHeight = CommandOverlayLayout.height(of: CommandOverlayLayout.content(of: palette), width: 402)
        let old = try #require(palette.runSnapshot)
        let defaults = await host.previewRequests.first?.params["args"] as? [String: Double]
        #expect(defaults == [:])

        palette.setArgument(.text("12"), for: "messages_to_keep")
        try await Task.sleep(for: .milliseconds(100))
        palette.setArgument(.text("0"), for: "messages_to_keep")
        #expect(palette.runSnapshot == nil)
        #expect(palette.preview == .loading)
        #expect(CommandOverlayLayout.height(of: CommandOverlayLayout.content(of: palette), width: 402) == initialHeight)
        await palette.run(held: true, snapshot: old)
        #expect(await host.runRequests.isEmpty)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await host.previewRequests.count == 1)

        let deadline = ContinuousClock.now + .seconds(2)
        while await host.previewRequests.count == 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await host.previewRequests.count == 2)
        #expect(palette.runSnapshot == nil, "Run must wait for the in-flight response, not just for dispatch")
        await palette.previewLoaded()
        let shown = try #require(palette.runSnapshot)
        #expect(shown.preview.version == "flush-v2")
        await palette.run(held: true, snapshot: shown)
        let previews = await host.previewRequests
        let runs = await host.runRequests
        #expect(previews.last?.params["args"] as? [String: Double] == ["messages_to_keep": 0])
        #expect(runs.count == 1)
        #expect(runs.first?.params["args"] as? [String: Double] == ["messages_to_keep": 0])
        #expect(runs.first?.previewVersion == "flush-v2")
        #expect(runs.first?.requestID == "id-1")
    }

    @Test func aMissingRequiredValueBlocksPreviewAndAnUnchangedRequiredSwitchSendsFalse() async throws {
        let list = try CommandSettingsSamples.list(args: #"""
        [{"key":"name","kind":"agent","label":"Name"},
         {"key":"pin","kind":"toggle","label":"Pin note"},
         {"key":"note","kind":"text","label":"Note","default":"Meeting notes"}]
        """#)
        let host = try CommandHost(list: list, previews: [Data(Self.flushAvailable.utf8)], runs: [.reply(Self.scheduled)])
        let palette = try await flushPicked(host, ids: RequestIDs(), pick: "Settings")
        #expect(palette.runSnapshot == nil)
        #expect(await host.previewRequests.isEmpty)
        palette.setArgument(.text("Alfonso"), for: "name")
        palette.setArgument(.text("Updated notes"), for: "note")
        palette.setArgument(.text("Meeting notes"), for: "note")
        await palette.previewLoaded()
        try #require(palette.runSnapshot != nil)
        await palette.run(held: false)
        let preview = try #require(await host.previewRequests.first?.params["args"] as? [String: Any])
        let run = try #require(await host.runRequests.first?.params["args"] as? [String: Any])
        for args in [preview, run] {
            #expect(Set(args.keys) == ["name", "pin"])
            #expect(args["name"] as? String == "Alfonso")
            let pin = try #require(args["pin"] as? NSNumber)
            #expect(CFGetTypeID(pin) == CFBooleanGetTypeID())
            #expect(!pin.boolValue)
        }
    }

    @Test func localAndModuleArgumentRefusalsBlockRunAndOnlyExactArgumentPathsMarkRows() async throws {
        let list = try CommandSettingsSamples.list(args: #"""
        [{"key":"count","kind":"number","label":"Count","default":20},
         {"key":"pin","kind":"toggle","label":"Pin note","default":false}]
        """#)
        let available = Data(Self.flushAvailable.utf8)
        let refusal = CommandSettingsSamples.refusal(field: "args.count")
        let host = try CommandHost(list: list, previews: [available], runs: [.argumentRefusal(refusal)],
                                   previewRefusals: [2: refusal, 4: CommandSettingsSamples.refusal(field: "count"),
                                                     5: CommandSettingsSamples.refusal(field: "args.count", code: "unknown_command")])
        let palette = try await flushPicked(host, ids: RequestIDs(), pick: "Settings")
        let args = try #require(palette.picked?.args)
        try #require(args.count == 2)
        palette.setArgument(.text("1e9999"), for: "count")
        #expect(palette.argumentIsRefused(args[0]))
        #expect(palette.runSnapshot == nil)
        #expect(await host.previewRequests.count == 1)

        palette.setArgument(.text("2.5"), for: "count")
        await palette.previewLoaded()
        #expect(palette.argumentIsRefused(args[0]))
        #expect(!palette.argumentIsRefused(args[1]))
        #expect(palette.runSnapshot == nil)
        #expect(palette.notice == nil)

        palette.setArgument(.text("2"), for: "count")
        await palette.previewLoaded()
        try #require(palette.runSnapshot != nil)
        await palette.run(held: false)
        #expect(palette.argumentIsRefused(args[0]))
        #expect(palette.runSnapshot == nil)
        #expect(palette.notice == nil)
        #expect(await host.runRequests.count == 1)

        for edit in ["3", "4"] {
            palette.setArgument(.text(edit), for: "count")
            await palette.previewLoaded()
            #expect(!palette.argumentIsRefused(args[0]))
            #expect(palette.preview == .failed)
            #expect(palette.runSnapshot == nil)
        }
    }
}
