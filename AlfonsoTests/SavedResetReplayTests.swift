import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct SavedResetReplayTests {
    @Test func aPinnedReplaySettlesTheHoldWithoutClaimingAFreshReset() async throws {
        let defaults = UserDefaults(suiteName: "saved-reset-replay-\(UUID().uuidString)")!
        let computer = ReplayResetComputer(samples: ["success-replay", "success-reset"])
        let model = QuotasModel(computers: [.init(id: "a", name: "Studio", client: computer)], defaults: defaults)
        model.now = { SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:30Z")! }
        let entry = QuotaEntry(provider: "codex", account: "synthetic-account", savedResets: .init(availableCount: 2))
        let outcome = await model.useSavedReset(entry, computerID: "a")
        #expect(outcome == .replayedReset(redeemedAt: SavedResetOutcome.date(rfc3339: "2026-07-01T12:00:05Z")!))
        #expect(outcome != .reset)
        #expect(outcome.settlesRequest)
        #expect(outcome.allowsAnotherPress)
        #expect(defaults.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == true)
        #expect(await computer.ids.count == 1, "A replay must not automatically send another reset")
        _ = await model.useSavedReset(entry, computerID: "a")
        let ids = await computer.ids
        #expect(ids.count == 2 && ids[0] != ids[1])
    }

    @Test(arguments: [0.0, 119.0, 120.0, -30.0])
    func thePinnedFreshResetStaysFreshWithinClockSkew(delay: TimeInterval) async throws {
        let defaults = UserDefaults(suiteName: "saved-reset-fresh-\(UUID().uuidString)")!
        let computer = ReplayResetComputer(samples: ["success-reset"])
        let model = QuotasModel(computers: [.init(id: "a", name: "Studio", client: computer)], defaults: defaults)
        let redeemedAt = try #require(SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:00Z"))
        model.now = { redeemedAt.addingTimeInterval(delay) }
        let entry = QuotaEntry(provider: "codex", account: "synthetic-account", savedResets: .init(availableCount: 2))
        #expect(await model.useSavedReset(entry, computerID: "a") == .reset)
    }

    @Test func theSkewWindowEndsStrictlyAfterTwoMinutes() throws {
        let body = try FedManagementClient.decodeReply(body: ClaudeResetSamples.data("success-reset"),
                                                      method: FedOperation.usageUseSavedReset.rawValue)
        let redeemedAt = try #require(SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:00Z"))
        #expect(SavedResetOutcome(reply: body, sentAt: redeemedAt.addingTimeInterval(120.01))
                == .replayedReset(redeemedAt: redeemedAt))
    }

    @Test(arguments: [#""unreadable""#, "null", "42", #""2026-07-01T12:00:05.000000000+00:00 trailing""#])
    func unreadableDecisionTimesKeepTheLegacyOutcome(value: String) {
        let body = Data("{\"outcome\":\"reset\",\"redeemedAt\":\(value)}".utf8)
        #expect(SavedResetOutcome(reply: body, sentAt: Date(timeIntervalSince1970: 2_000_000_000)) == .reset)
    }

    @Test func absentDecisionTimeAndNonResetOutcomesKeepTheirMeaning() throws {
        let legacy = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/quota-phone-v2.2/success-reset.json")
        let body = try FedManagementClient.decodeReply(body: Data(contentsOf: legacy),
                                                      method: FedOperation.usageUseSavedReset.rawValue)
        #expect(SavedResetOutcome(reply: body, sentAt: Date(timeIntervalSince1970: 2_000_000_000)) == .reset)
        let noCredit = Data(#"{"outcome":"no_credit","redeemedAt":"2026-07-01T12:00:05.000000000+00:00"}"#.utf8)
        #expect(SavedResetOutcome(reply: noCredit, sentAt: Date(timeIntervalSince1970: 2_000_000_000)) == .noCredit)
    }

    @Test func replayMessageUsesTheReadersLocaleAndTimeZone() throws {
        let date = try #require(SavedResetOutcome.date(rfc3339: "2026-11-06T00:30:00Z"))
        let outcome = SavedResetOutcome.replayedReset(redeemedAt: date)
        let utc = try #require(TimeZone(identifier: "UTC"))
        #expect(outcome.message(locale: Locale(identifier: "en_GB"), timeZone: utc)
                == "An earlier reset from 6 Nov finished. No saved reset was used now. Hold again to use one.")
        #expect(outcome.message(locale: Locale(identifier: "en_US"), timeZone: utc)
                == "An earlier reset from Nov 6 finished. No saved reset was used now. Hold again to use one.")
        let west = try #require(TimeZone(identifier: "America/Los_Angeles"))
        #expect(outcome.message(locale: Locale(identifier: "en_US"), timeZone: west)
                == "An earlier reset from Nov 5 finished. No saved reset was used now. Hold again to use one.")
    }

    @Test func aLostReplyRecordUsesTheSameHoldTime() async throws {
        let defaults = UserDefaults(suiteName: "saved-reset-lost-replay-\(UUID().uuidString)")!
        let computer = ReplayResetComputer(samples: [], loseReply: true, record: "success-replay")
        let model = QuotasModel(computers: [.init(id: "a", name: "Studio", client: computer)], defaults: defaults)
        model.now = { SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:30Z")! }
        let entry = QuotaEntry(provider: "codex", account: "synthetic-account", savedResets: .init(availableCount: 2))
        #expect(await model.useSavedReset(entry, computerID: "a")
                == .replayedReset(redeemedAt: SavedResetOutcome.date(rfc3339: "2026-07-01T12:00:05Z")!))
        #expect(defaults.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == true)
        #expect(defaults.dictionary(forKey: SavedResetRequests.effectsKey)?.isEmpty == true)
        #expect(await computer.ids.count == 1)
    }

    @Test(arguments: ["success-reset", "success-replay"])
    func aRelaunchedRecordUsesThePersistedHoldTimeNotTheCheckTime(sample: String) async throws {
        let defaults = UserDefaults(suiteName: "saved-reset-record-\(UUID().uuidString)")!
        let computer = ReplayResetComputer(samples: [], loseReply: true)
        let first = QuotasModel(computers: [.init(id: "a", name: "Studio", client: computer)], defaults: defaults)
        let sentAt = try #require(SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:30Z"))
        first.now = { sentAt }
        let entry = QuotaEntry(provider: "codex", account: "synthetic-account", savedResets: .init(availableCount: 2))
        #expect(await first.useSavedReset(entry, computerID: "a") == .unconfirmed)
        let ledger = SavedResetRequests(defaults: defaults, now: { sentAt })
        let key = ["a", "codex", "synthetic-account"].joined(separator: "\u{1}")
        #expect(ledger.openRequest(for: key)?.sentAt == sentAt)

        await computer.setRecord(sample)
        let relaunched = QuotasModel(computers: [.init(id: "a", name: "Studio", client: computer)], defaults: defaults)
        relaunched.now = { sentAt.addingTimeInterval(24 * 60 * 60 - 1) }
        let expected: SavedResetOutcome = sample == "success-reset" ? .reset
            : .replayedReset(redeemedAt: SavedResetOutcome.date(rfc3339: "2026-07-01T12:00:05Z")!)
        #expect(await relaunched.checkSavedReset(entry, computerID: "a") == expected)
        #expect(ledger.openRequest(for: key) == nil)
        #expect(ledger.effect(for: key) == nil)
        #expect(await computer.ids.count == 1)
    }

    @Test func anotherHoldUpdatesTheTimeButRetainsTheUnsettledID() async throws {
        let defaults = UserDefaults(suiteName: "saved-reset-repeat-\(UUID().uuidString)")!
        let computer = ReplayResetComputer(samples: [], loseReply: true)
        let model = QuotasModel(computers: [.init(id: "a", name: "Studio", client: computer)], defaults: defaults)
        let entry = QuotaEntry(provider: "codex", account: "synthetic-account", savedResets: .init(availableCount: 2))
        let firstTime = try #require(SavedResetOutcome.date(rfc3339: "2026-07-01T12:00:05Z"))
        model.now = { firstTime }
        #expect(await model.useSavedReset(entry, computerID: "a") == .unconfirmed)
        let secondTime = firstTime.addingTimeInterval(24 * 60 * 60 - 1)
        var clockReads = 0
        model.now = { clockReads += 1; return secondTime }
        #expect(await model.useSavedReset(entry, computerID: "a") == .unconfirmed)
        #expect(clockReads == 1)
        let key = ["a", "codex", "synthetic-account"].joined(separator: "\u{1}")
        #expect(SavedResetRequests(defaults: defaults, now: { secondTime }).openRequest(for: key)?.sentAt == secondTime)
        let ids = await computer.ids
        #expect(ids.count == 2 && ids[0] == ids[1])
    }

    @Test(arguments: [nil, "unreadable", "nan", "inf"] as [String?])
    func missingOrUnreadableStoredTimesDropTheRequestAndItsEffect(time: String?) async throws {
        let defaults = UserDefaults(suiteName: "saved-reset-old-time-\(UUID().uuidString)")!
        let key = ["a", "codex", "synthetic-account"].joined(separator: "\u{1}")
        var record = ["id": "ckios-old-request"]
        record["sentAt"] = time
        defaults.set([key: record], forKey: SavedResetRequests.defaultsKey)
        let ledger = SavedResetRequests(defaults: defaults)
        ledger.rememberEffect("e1", for: key)
        let computer = ReplayResetComputer(samples: [], record: "success-replay")
        let model = QuotasModel(computers: [.init(id: "a", name: "Studio", client: computer)], defaults: defaults)
        let entry = QuotaEntry(provider: "codex", account: "synthetic-account", savedResets: .init(availableCount: 2))
        #expect(await model.checkSavedReset(entry, computerID: "a") == nil)
        #expect(ledger.openRequest(for: key) == nil)
        #expect(defaults.dictionary(forKey: SavedResetRequests.effectsKey)?.isEmpty == true)
        #expect(await computer.lookedUpEffects.isEmpty)
        #expect(await computer.ids.isEmpty)
    }

    @Test func aNonTextStoredTimeDropsTheRequest() {
        let defaults = UserDefaults(suiteName: "saved-reset-time-type-\(UUID().uuidString)")!
        defaults.set(["account": ["id": "ckios-old-request", "kind": "weekly", "sentAt": 42]],
                     forKey: SavedResetRequests.defaultsKey)
        let request = SavedResetRequests(defaults: defaults).openRequest(for: "account")
        #expect(request == nil)
    }

    @Test func aFutureStoredTimeStillKeepsTheRequestOpen() throws {
        let defaults = UserDefaults(suiteName: "saved-reset-future-time-\(UUID().uuidString)")!
        let time = Date(timeIntervalSince1970: 2_000_000_000)
        let ledger = SavedResetRequests(defaults: defaults, now: { time })
        let future = time.addingTimeInterval(2 * 24 * 60 * 60)
        let request = try #require(ledger.request(for: "account", kind: nil, sendingAt: future))
        #expect(ledger.openRequest(for: "account") == request)
    }

    private final class FeedbackRecording {
        var events: [Haptics.Recorded] = []
    }

    @Test func replayFeedbackIsWarningRatherThanSuccess() {
        let defaults = UserDefaults(suiteName: "saved-reset-feedback-\(UUID().uuidString)")!
        let preferences = SharedPreferences(shared: defaults, legacy: defaults)
        let recording = FeedbackRecording()
        SharedPreferences.$injected.withValue(preferences) {
            Haptics.$recordingSink.withValue({ recording.events.append($0) }) {
                SavedResetControl.playFeedback(.replayedReset(redeemedAt: Date(timeIntervalSince1970: 0)))
                SavedResetControl.playFeedback(.reset)
            }
        }
        #expect(recording.events == [.pattern(.warning), .pattern(.success)])
    }
}

private actor ReplayResetComputer: ManagementClient {
    private var samples: [String]
    private let loseReply: Bool
    private var record: String?
    private(set) var ids: [String] = []
    private(set) var lookedUpEffects: [String] = []

    init(samples: [String], loseReply: Bool = false, record: String? = nil) {
        self.samples = samples
        self.loseReply = loseReply
        self.record = record
    }

    func setRecord(_ sample: String) { record = sample }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        do {
            return try await ManagementTrackedReply(body: call(method: method, params: params), effect: "e1")
        } catch {
            throw ManagementTrackedCallError(effect: "e1", underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookedUpEffects.append(effect)
        guard let record else { throw FedSettledOutcomeError.unknownEffect }
        return try FedManagementClient.decodeReply(body: ClaudeResetSamples.data(record), method: method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.usageUseSavedReset.rawValue else { return Data("[]".utf8) }
        ids.append(params["request_id"] as? String ?? "")
        if loseReply { throw FedFailure.disconnected }
        return try FedManagementClient.decodeReply(body: ClaudeResetSamples.data(samples.removeFirst()), method: method)
    }
}

/// Renders the replay message in the shipped account sheet, light and dark,
/// for review. Runs only when `SAVED_RESET_REPLAY_RENDER_DIR` names the
/// folder to write the images to; otherwise it passes without drawing.
@MainActor @Suite(.serialized)
struct SavedResetReplayRenderTests {
    @Test func replayUnderTheResetRowInBothAppearances() throws {
        guard let path = ProcessInfo.processInfo.environment["SAVED_RESET_REPLAY_RENDER_DIR"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let row = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/quota-phone-v2.2/usage-get-row-before.json")
        let entry = try JSONDecoder().decode(QuotaEntry.self, from: Data(contentsOf: row))
        let reply = try FedManagementClient.decodeReply(body: ClaudeResetSamples.data("success-replay"),
                                                       method: FedOperation.usageUseSavedReset.rawValue)
        let outcome = SavedResetOutcome(reply: reply,
                                       sentAt: SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:30Z"))
        #expect(outcome != .reset && outcome.allowsAnotherPress)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let host = QuotaAccountSheet(entry: entry, computer: "Studio", useSavedReset: { .reset },
                                         initialSavedResetOutcome: outcome)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 1000)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            window.isHidden = true
            let file = folder.appendingPathComponent("saved-reset-replay-\(style == .dark ? "dark" : "light").png")
            try data.write(to: file, options: .atomic)
            #expect(data.count > 10_000)
            print("Saved reset replay render: \(file.path)")
        }
    }
}
