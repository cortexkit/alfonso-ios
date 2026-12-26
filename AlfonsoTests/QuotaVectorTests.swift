import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// insula's quota samples, as its real handlers serve them, recorded in its
/// repository at the annotated tag `quota-phone-v1` and copied here byte for
/// byte. `usage-get.json` is one `usage.get` reply; the two `usage-watch-*`
/// files are notice bodies of `usage.watch`.
private enum QuotaSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/quota-phone-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// insula's samples for two people in one ChatGPT workspace, recorded in its
/// repository at the annotated tag `quota-wire-v4` and copied here byte for
/// byte. The two `usage-get-*` files are `usage.get` reply bodies, one row per
/// person and one merged row; the rest are one seat's saved-reset request,
/// its replies and its two refusals.
enum QuotaPersonSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/quota-wire-v4")
    static let workspace = "workspace-synthetic-shared"
    static let seatA = "person-synthetic-first"
    static let seatB = "person-synthetic-second"

    static func twoSeats() throws -> Data { try data("usage-get-seats.json") }
    static func personUnknown() throws -> Data { try data("usage-get-merged.json") }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    /// A `usage.get` sample as the live client hands it to the Quotas page,
    /// after lifting the reply's `result`.
    static func served(_ body: Data) throws -> Data {
        try FedManagementClient.decodeReply(body: body, method: FedOperation.usageGet.rawValue)
    }

    /// A recorded refusal as the phone's client throws it: insula's code,
    /// message and detail.
    static func refusal(_ name: String) throws -> FedFailure {
        struct Body: Decodable {
            let code: String
            let message: String?
            let detail: FedJSONValue?
        }
        let body = try JSONDecoder().decode(Body.self, from: data(name))
        return FedFailure.moduleError(code: body.code, message: body.message, detail: body.detail)
    }

    static func rows(_ data: Data) throws -> [[String: Any]] {
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(body["result"] as? [[String: Any]])
    }

    static func reply(_ rows: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["completeProviders": ["codex"], "result": rows])
    }
}

struct QuotaVectorTests {
    @Test func personIDBytesArePartOfTheDecodedEntry() throws {
        let decoder = JSONDecoder()
        let unknownReply = try QuotaPersonSamples.personUnknown()
        let unknown = try #require(try decoder.decode(QuotaReading.self, from: unknownReply).entries.first)
        let row = try #require(try QuotaPersonSamples.rows(unknownReply).first)
        let variants = [" seat-\u{E9} ", " seat-e\u{301} ", "seat-\u{E9}", " seat-\u{C9} ", ""]
        let reply = try QuotaPersonSamples.reply(variants.map { row.merging(["personId": $0]) { _, new in new } })
        let named = try decoder.decode(QuotaReading.self, from: reply).entries
        try #require(named.count == variants.count)
        #expect(named.allSatisfy { $0 != unknown })
        for (index, entry) in named.enumerated() {
            #expect(!named.dropFirst(index + 1).contains(entry))
        }
    }

    @Test func theSeatSamplesMatchTheirPinnedDigests() throws {
        let sums = try QuotaPersonSamples.data("SHA256SUMS")
        #expect(QuotaSamples.sha256(sums) == "8aa73727436a7d653f14e3689cbb082d60653f1407530f0609c8d07bf09caee3",
                "quota-wire-v4's SHA256SUMS changed")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 8, "SHA256SUMS no longer lists the eight files")
        for line in lines {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            #expect(QuotaSamples.sha256(try QuotaPersonSamples.data(String(parts[1]))) == String(parts[0]),
                    "\(parts[1]) differs from SHA256SUMS")
        }
    }

    /// Two people in one workspace arrive as two rows with the same account,
    /// each with its own person and allowance, after the live client's reply
    /// conversion.
    @Test func theSeatReplyDecodesAsTwoPeopleInOneWorkspace() throws {
        let served = try QuotaPersonSamples.served(QuotaPersonSamples.twoSeats())
        let reading = try JSONDecoder().decode(QuotaReading.self, from: served)
        #expect(reading.skipped.isEmpty)
        try #require(reading.entries.count == 2)
        #expect(reading.entries.map(\.provider) == ["codex", "codex"])
        #expect(reading.entries.map(\.account) == [QuotaPersonSamples.workspace, QuotaPersonSamples.workspace])
        #expect(reading.entries.map(\.personId) == [QuotaPersonSamples.seatA, QuotaPersonSamples.seatB])
        #expect(reading.entries.map(\.email) == ["first@example.com", "second@example.com"])
        #expect(reading.entries.map { $0.windows.map(\.usedPercent) } == [[40], [75]])
        #expect(reading.entries.map { $0.savedResets?.availableCount } == [1, 1])
        #expect(reading.entries[0] != reading.entries[1])
    }

    /// While one sign-in has no person, the workspace is one row with no
    /// person.
    @Test func theMergedReplyDecodesAsOneRowWithoutAPerson() throws {
        let served = try QuotaPersonSamples.served(QuotaPersonSamples.personUnknown())
        let reading = try JSONDecoder().decode(QuotaReading.self, from: served)
        #expect(reading.skipped.isEmpty)
        let entry = try #require(reading.entries.first)
        #expect(reading.entries.count == 1)
        #expect(entry.account == QuotaPersonSamples.workspace)
        #expect(entry.personId == nil)
        #expect(entry.windows.map(\.usedPercent) == [40])
        #expect(entry.savedResets?.availableCount == 1)
    }

    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let sums = try QuotaSamples.data("SHA256SUMS")
        #expect(QuotaSamples.sha256(sums) == "f900be079f327aee5508914f9414481b2422d6bf22f3d4a47fa437845e4b338f",
                "quota-phone-v1's SHA256SUMS changed")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 4, "SHA256SUMS no longer lists the four files")
        for line in lines {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            #expect(QuotaSamples.sha256(try QuotaSamples.data(String(parts[1]))) == String(parts[0]),
                    "\(parts[1]) differs from SHA256SUMS")
        }
    }

    /// The recorded reply decodes, and each case it covers (used up, saved
    /// resets and credit, an unreadable account, a stale reading, an overdrawn
    /// balance, named limits) gives the values the Quotas page draws from.
    @Test func theServedReplyDecodes() throws {
        let reading = try JSONDecoder().decode(QuotaReading.self, from: QuotaSamples.data("usage-get.json"))
        #expect(reading.completeProviders == ["codex", "claude", "deepseek", "antigravity"])
        #expect(reading.skipped.isEmpty)
        #expect(reading.entries.map(\.provider) == ["codex", "codex", "codex", "claude", "deepseek", "antigravity"])

        let exhausted = reading.entries[0]
        #expect(exhausted.windows.map(\.usedPercent) == [100, 62.5])
        #expect(QuotasPresentation.tone(of: exhausted) == .usedUp)
        #expect(QuotasPresentation.windowName(exhausted.windows[0]) == "5 hours",
                "a rolling five-hour window wasn't named by its length")

        let fresh = reading.entries[1]
        #expect(fresh.savedResets?.availableCount == 1)
        #expect(fresh.pools.map(\.funding) == ["subscription", "purchased"])
        #expect(fresh.pools[0].remaining?.value == Decimal(string: "55598.2418615"))
        #expect(fresh.pools[1].remaining?.value == Decimal(string: "25"))

        let unread = reading.entries[2]
        #expect(!unread.connected && unread.windows.isEmpty && unread.errorClass == "credential_rejected")

        let stale = reading.entries[3]
        #expect(stale.stale?.reason == "upstream_failed" && stale.stale?.since != nil)
        #expect(stale.windows.count == 2, "a stale row lost its last good usage")

        #expect(reading.entries[4].pools.first?.remaining?.value == Decimal(string: "-0.02"))

        let named = reading.entries[5]
        #expect(named.windows.map(\.id) == ["primary", "secondary", "extra:gemini-pro"])
        #expect(named.windows[2].title == "Gemini Pro")
    }

    /// Both notice bodies insula's watch serves are taken as a reason to read
    /// again, so neither is ever ignored.
    @MainActor
    @Test func eachSampleNoticeStartsARead() async throws {
        for name in ["usage-watch-read-now.json", "usage-watch-row-change.json"] {
            let notice = try QuotaSamples.data(name)
            let computer = QuotaSampleComputer()
            let model = QuotasModel(computers: [.init(id: "a", name: "home-mac", client: computer)], noticeGap: .zero)
            let held = QuotaSampleWaits()
            model.sleep = { await held.wait($0) }
            let follow = Task { await model.follow() }
            try await until { await computer.watchesOpened == 1 }
            #expect(await computer.reads == 1)
            await computer.notify(notice)
            try await until { await computer.reads == 2 }
            #expect(await computer.reads == 2, "\(name) didn't start a read")
            follow.cancel()
        }
    }

    @MainActor
    private func until(_ condition: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Serves the recorded `usage.get` reply and a watch the test drives.
private actor QuotaSampleComputer: ManagementClient {
    private(set) var reads = 0
    private(set) var watchesOpened = 0
    private var continuation: AsyncStream<ManagementWatchEvent>.Continuation?

    func notify(_ body: Data) { continuation?.yield(.notice(body)) }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        reads += 1
        return try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/quota-phone-v1/usage-get.json"))
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        watchesOpened += 1
        let (stream, continuation) = AsyncStream.makeStream(of: ManagementWatchEvent.self)
        self.continuation = continuation
        return QuotaSampleWatch(events: stream)
    }
}

private final class QuotaSampleWatch: ManagementWatch, @unchecked Sendable {
    let events: AsyncStream<ManagementWatchEvent>
    init(events: AsyncStream<ManagementWatchEvent>) { self.events = events }
    func cancel() async {}
}

private actor QuotaSampleWaits {
    private var held: [CheckedContinuation<Void, Never>] = []
    func wait(_ duration: Duration) async {
        await withCheckedContinuation { held.append($0) }
    }
}
