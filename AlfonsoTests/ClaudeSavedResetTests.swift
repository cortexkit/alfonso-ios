import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum ClaudeResetSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/quota-phone-v3.1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    }

    static func saved() throws -> QuotaSavedResets {
        try JSONDecoder().decode(QuotaSavedResets.self, from: data("usage-get-row-saved-resets"))
    }

    static func entry() throws -> QuotaEntry {
        // The recorded JSON is the savedResets member, not a whole usage row.
        let row = Data(#"{"provider":"claude","account":"synthetic-claude-account","savedResets":"#.utf8)
            + (try data("usage-get-row-saved-resets")) + Data("}".utf8)
        return try JSONDecoder().decode(QuotaEntry.self, from: row)
    }

    static func refusal(_ name: String) throws -> FedFailure {
        struct Body: Decodable {
            let code: String
            let message: String?
            let detail: FedJSONValue?
        }
        let body = try JSONDecoder().decode(Body.self, from: data(name))
        return .moduleError(code: body.code, message: body.message, detail: body.detail)
    }

    static func defaults() -> UserDefaults {
        UserDefaults(suiteName: "claude-reset-tests-\(UUID().uuidString)")!
    }
}

struct ClaudeSavedResetVectorTests {
    @Test func theSamplesMatchTheirPinnedDigests() throws {
        func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let sums = try Data(contentsOf: ClaudeResetSamples.folder.appendingPathComponent("SHA256SUMS"))
        #expect(digest(sums) == "18576574f5b36851da1e8a6503ac1d93513e4c71225a3c45058122df730a6982")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 8)
        for line in lines {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2)
            let data = try Data(contentsOf: ClaudeResetSamples.folder.appendingPathComponent(String(parts[1])))
            #expect(digest(data) == String(parts[0]))
        }
    }

    @Test func theServedMemberDecodesInsideAnAccountRow() throws {
        let saved = try #require(ClaudeResetSamples.entry().savedResets)
        #expect(saved.availableCount == 4 && saved.expiries.count == 4)
        #expect(saved.kinds.map(\.kind) == ["session", "weekly", "model_weekly"])
        #expect(saved.kinds.map(\.availableCount) == [1, 1, 2])
        #expect(saved.kinds.map(\.soonestExpiresAt) == [
            QuotaTime.parse("2099-01-01T00:00:00Z"), QuotaTime.parse("2099-02-01T00:00:00Z"),
            QuotaTime.parse("2099-03-01T00:00:00Z"),
        ])
    }

    @Test func theRequestBuilderMatchesEverySampleParamExactly() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: ClaudeResetSamples.data("use-saved-reset-request")) as? NSDictionary)
        let params = try #require(object["params"] as? [String: String])
        let request = SavedResetRequests.Request(id: try #require(params["request_id"]),
                                                kind: try #require(params["kind"]), sentAt: Date())
        let built = request.params(provider: try #require(params["provider"]), account: try #require(params["account"]))
        let wire = try FedManagementClient.wireParams(built, harness: "ck-app", sessionID: "s", callerDirectory: "/d",
                                                       method: FedOperation.usageUseSavedReset.rawValue)
        let sent = try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? NSDictionary)
        #expect(sent == params as NSDictionary)
        #expect(object["method"] as? String == FedOperation.usageUseSavedReset.rawValue)
    }

    @Test func recordedOutcomesUseLocalSentencesAndClaudeSettlement() throws {
        let reply = try FedManagementClient.decodeReply(body: ClaudeResetSamples.data("success-reset"),
                                                       method: FedOperation.usageUseSavedReset.rawValue)
        #expect(SavedResetOutcome(reply: reply) == .reset)
        #expect(SavedResetOutcome(reply: reply).settlesRequest)
        let utc = try #require(TimeZone(identifier: "UTC"))
        let locale = Locale(identifier: "en_GB")
        let cooldown = try SavedResetOutcome(failure: ClaudeResetSamples.refusal("error-recently_reset"))
        #expect(cooldown.message(locale: locale, timeZone: utc, provider: "claude")
                == "Saved resets for this account are cooling down until 05:00.")
        #expect(cooldown.message(locale: Locale(identifier: "en_US"), timeZone: utc, provider: "claude")
                == "Saved resets for this account are cooling down until 5:00\u{202F}AM.")
        let tier = try SavedResetOutcome(failure: ClaudeResetSamples.refusal("error-provider_refused"))
        #expect(tier.message(locale: locale, timeZone: utc, provider: "claude")
                == "Anthropic didn't allow this reset for this account's plan.")
        for name in ["error-recently_reset", "error-provider_refused", "error-invalid_request"] {
            #expect(try SavedResetOutcome(failure: ClaudeResetSamples.refusal(name)).settlesRequest)
        }
    }

    @Test func everyOutcomeHasAPlainSentenceWithoutServerText() throws {
        let cases: [(SavedResetOutcome, String)] = [
            (.reset, "Reset. This account's usage starts over now."),
            (.noCredit, "This account had no saved reset left, so nothing was used."),
            (.nothingToReset, "Nothing to reset: no limit was reached, so no saved reset was used."),
            (.unknownOutcome("secret-code"), "Studio answered with a result this version of Alfonso doesn't know. Check this account's saved resets."),
            (.recentlyReset(lastResetAt: nil), "This account was reset less than 30 minutes ago. Try again later."),
            (.providerRefused(said: "server text", result: "ineligible", reason: "other"), "Anthropic didn't allow this reset."),
            (.providerRefused(said: "server text", result: "other", reason: "tier"), "Anthropic refused the reset."),
            (.providerRefused(said: "server text"), "Anthropic refused the reset."),
            (.refused(code: "provider_refused"), "Anthropic refused the reset."),
            (.refused(code: "provider_unavailable"), "Anthropic isn't answering right now. Hold again to retry: a repeat can't use a second reset."),
            (.refused(code: "unknown_account"), "Studio no longer has a Claude login for this account."),
            (.refused(code: "forbidden"), "Only a paired phone can use saved resets."),
            (.refused(code: "unsupported_provider"), "This account's saved resets can't be used here."),
            (.refused(code: "secret-code"), "Studio refused the reset."),
            (.notSent, "Couldn't reach Studio. No saved reset was used."),
            (.unconfirmed, "The reply was lost, so the reset may have gone through. Hold again to find out: a repeat can't use a second reset."),
        ]
        for (outcome, expected) in cases {
            #expect(outcome.message(locale: Locale(identifier: "en_GB"), timeZone: .gmt,
                                    computerName: "Studio", provider: "claude") == expected)
        }
        for provider in ["codex", "claude"] {
            #expect(SavedResetOutcome.unknownOutcome("secret-code").message(locale: .current, timeZone: .current, provider: provider)
                == "The computer answered with a result this version of Alfonso doesn't know. Check this account's saved resets.")
            #expect(SavedResetOutcome.refused(code: "secret-code").message(locale: .current, timeZone: .current, provider: provider)
                == "The computer refused the reset.")
        }
    }

    @Test func kindsHaveExplicitNamesOrderAndNoUnknownHold() throws {
        let saved = QuotaSavedResets(availableCount: 6, kinds: [
            .init(kind: "future", availableCount: 2), .init(kind: "model_weekly", availableCount: 1),
            .init(kind: "full", availableCount: 1), .init(kind: "weekly", availableCount: 1),
            .init(kind: "session", availableCount: 1), .init(kind: "empty", availableCount: 0),
        ])
        #expect(saved.availableKinds.map(\.name) == ["5-hour reset", "Weekly reset", "5-hour and weekly reset", "Model weekly reset", "Another saved reset"])
        #expect(saved.availableKinds.map(\.isKnown) == [true, true, true, true, false])
        #expect(saved.availableKinds[3].explanation == "Resets one model's own weekly limit.")
        #expect(saved.availableKinds.last?.availableCount == 2)
    }
}

@MainActor @Suite(.serialized)
struct ClaudeSavedResetTests {
    private let key = ["a", "claude", "synthetic-claude-account"].joined(separator: "\u{1}")

    private func model(_ computer: ClaudeResetComputer, defaults: UserDefaults) -> QuotasModel {
        let model = QuotasModel(computers: [.init(id: "a", name: "Studio", client: computer)], defaults: defaults)
        model.now = { SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:30Z")! }
        return model
    }

    @Test func aTierRefusalFreesTheAccountForAnotherKindWithANewID() async throws {
        let computer = ClaudeResetComputer(replies: [
            .failure(try ClaudeResetSamples.refusal("error-provider_refused")), .success,
        ])
        let model = model(computer, defaults: ClaudeResetSamples.defaults())
        let entry = try ClaudeResetSamples.entry()
        await model.refresh()
        let refused = await model.useSavedReset(entry, computerID: "a", kind: "session")
        #expect(refused == .providerRefused(said: nil, result: "ineligible", reason: "tier"))
        #expect(model.canUseSavedReset(entry, computerID: "a", kind: "weekly"))
        #expect(await model.useSavedReset(entry, computerID: "a", kind: "weekly") == .reset)
        let sent = await computer.sent
        #expect(sent.compactMap { $0["kind"] as? String } == ["session", "weekly"])
        #expect(Set(sent.compactMap { $0["request_id"] as? String }).count == 2)
    }

    @Test func simultaneousHoldsCannotSendTwice() async throws {
        let computer = ClaudeResetComputer(replies: [.success], holdReply: true)
        let model = model(computer, defaults: ClaudeResetSamples.defaults())
        let entry = try ClaudeResetSamples.entry()
        await model.refresh()
        let first = Task { await model.useSavedReset(entry, computerID: "a", kind: "session") }
        await computer.waitForPress()
        #expect(!model.canUseSavedReset(entry, computerID: "a", kind: "weekly"))
        #expect(await model.useSavedReset(entry, computerID: "a", kind: "session") == .notSent)
        #expect(await model.useSavedReset(entry, computerID: "a", kind: "weekly") == .notSent)
        #expect(await computer.sent.count == 1)
        await computer.releaseReply()
        #expect(await first.value == .reset)
    }

    @Test func anUnsettledKindSurvivesRelaunchAndBlocksOtherKinds() throws {
        let defaults = ClaudeResetSamples.defaults()
        let ledger = SavedResetRequests(defaults: defaults)
        let first = try #require(ledger.request(for: key, kind: "weekly"))
        #expect(first.kind == "weekly")
        let relaunched = SavedResetRequests(defaults: defaults)
        #expect(relaunched.request(for: key, kind: "weekly") == first)
        #expect(relaunched.openRequest(for: key)?.kind == "weekly")
        #expect(relaunched.request(for: key, kind: "session") == nil)
        #expect(relaunched.request(for: key, kind: nil) == nil)
        relaunched.settle(key)
        let next = try #require(relaunched.request(for: key, kind: "session"))
        #expect(next.id != first.id && next.kind == "session")
    }

    @Test func aLostReplyResendsOnlyTheChosenKindAndID() async throws {
        let defaults = ClaudeResetSamples.defaults()
        let entry = try ClaudeResetSamples.entry()
        let first = ClaudeResetComputer(replies: [.failure(FedFailure.disconnected)])
        let original = model(first, defaults: defaults)
        await original.refresh()
        #expect(await original.useSavedReset(entry, computerID: "a", kind: "weekly") == .unconfirmed)
        let sent = try #require(await first.sent.first)
        let id = try #require(sent["request_id"] as? String)
        #expect(sent["kind"] as? String == "weekly")

        let computer = ClaudeResetComputer(replies: [.success, .success])
        let relaunched = model(computer, defaults: defaults)
        await relaunched.refresh()
        #expect(!relaunched.canUseSavedReset(entry, computerID: "a", kind: "session"))
        #expect(relaunched.canUseSavedReset(entry, computerID: "a", kind: "weekly"))
        #expect(await relaunched.useSavedReset(entry, computerID: "a", kind: "session") == .notSent)
        #expect(await computer.sent.isEmpty)
        #expect(await relaunched.useSavedReset(entry, computerID: "a", kind: "weekly") == .reset)
        #expect(await computer.sent.first?["request_id"] as? String == id)
        #expect(await computer.sent.first?["kind"] as? String == "weekly")
        #expect(relaunched.canUseSavedReset(entry, computerID: "a", kind: "session"))
        #expect(await relaunched.useSavedReset(entry, computerID: "a", kind: "session") == .reset)
        #expect(await computer.sent.last?["request_id"] as? String != id)
        #expect(await computer.sent.last?["kind"] as? String == "session")
    }

    @Test func recordedDefiniteRefusalsFreeTheAccountForANewRequest() async throws {
        let defaults = ClaudeResetSamples.defaults()
        let computer = ClaudeResetComputer(replies: [
            .failure(try ClaudeResetSamples.refusal("error-recently_reset")),
            .failure(try ClaudeResetSamples.refusal("error-provider_refused")), .success,
        ])
        let model = model(computer, defaults: defaults)
        await model.refresh()
        let entry = try ClaudeResetSamples.entry()
        for _ in 0..<2 {
            let outcome = await model.useSavedReset(entry, computerID: "a", kind: "model_weekly")
            #expect(outcome.settlesRequest)
            #expect(model.canUseSavedReset(entry, computerID: "a", kind: "weekly"))
        }
        #expect(await model.useSavedReset(entry, computerID: "a", kind: "model_weekly") == .reset)
        let sent = await computer.sent
        #expect(sent.count == 3)
        #expect(Set(sent.compactMap { $0["request_id"] as? String }).count == 3)
        #expect(sent.compactMap { $0["kind"] as? String } == ["model_weekly", "model_weekly", "model_weekly"])
        #expect(SavedResetRequests(defaults: defaults).openRequest(for: key) == nil)
    }

    @Test func providerUnavailableRetainsItsIDAndKind() async throws {
        let defaults = ClaudeResetSamples.defaults()
        let computer = ClaudeResetComputer(replies: [
            .failure(FedFailure.moduleError(code: "provider_unavailable")), .success,
        ])
        let model = model(computer, defaults: defaults)
        let entry = try ClaudeResetSamples.entry()
        await model.refresh()
        #expect(await model.useSavedReset(entry, computerID: "a", kind: "session") == .refused(code: "provider_unavailable"))
        #expect(model.openSavedResetKind(entry, computerID: "a") == "session")
        #expect(!model.canUseSavedReset(entry, computerID: "a", kind: "weekly"))
        #expect(await model.useSavedReset(entry, computerID: "a", kind: "weekly") == .notSent)
        #expect(await model.useSavedReset(entry, computerID: "a", kind: "session") == .reset)
        let sent = await computer.sent
        #expect(sent.compactMap { $0["kind"] as? String } == ["session", "session"])
        #expect(Set(sent.compactMap { $0["request_id"] as? String }).count == 1)
        #expect(model.openSavedResetKind(entry, computerID: "a") == nil)
    }

    @Test func onlyUncertainOrProviderUnavailableOutcomesKeepTheRequestOpen() {
        let open: [SavedResetOutcome] = [.notSent, .unconfirmed, .refused(code: "provider_unavailable")]
        for outcome in open { #expect(!outcome.settlesRequest) }
        let settled: [SavedResetOutcome] = [
            .reset, .nothingToReset, .noCredit, .unknownOutcome("future"), .recentlyReset(lastResetAt: nil),
            .providerRefused(said: nil, result: "ineligible", reason: "tier"),
            .refused(code: "invalid_request"), .refused(code: "forbidden"), .refused(code: "unknown_account"),
        ]
        for outcome in settled { #expect(outcome.settlesRequest) }
    }

    @Test func blockedKindsAreNotCheckingAndOutcomesStayWithTheirKind() throws {
        let active = ClaudeSavedResetRows.controlState(kind: "session", checkingKind: "session", workingKind: nil, canUse: false)
        #expect(active.checking && !active.blocked)
        let other = ClaudeSavedResetRows.controlState(kind: "weekly", checkingKind: "session", workingKind: nil, canUse: false)
        #expect(!other.checking && other.blocked)
        let workingOther = ClaudeSavedResetRows.controlState(kind: "weekly", checkingKind: nil, workingKind: "session", canUse: true)
        #expect(!workingOther.checking && workingOther.blocked)
        let free = ClaudeSavedResetRows.controlState(kind: "weekly", checkingKind: nil, workingKind: nil, canUse: true)
        #expect(!free.checking && !free.blocked)

        let refused = SavedResetOutcome.providerRefused(said: nil, result: "ineligible", reason: "tier")
        let saved = QuotaSavedResets(availableCount: 1, kinds: [.init(kind: "weekly", availableCount: 1)])
        let sheet = QuotaAccountSheet(entry: .init(provider: "claude", savedResets: saved), computer: "Studio",
                                      useClaudeSavedReset: { _ in .reset }, canUseClaudeSavedReset: { _ in true },
                                      initialClaudeResetOutcomes: ["session": refused])
        func labels(in view: UIView) -> [String] {
            if view.isAccessibilityElement, let label = view.accessibilityLabel { return [label] }
            return view.subviews.flatMap { labels(in: $0) }
        }
        let text = sheet.render(width: 360, category: .large).flatMap { labels(in: $0.make()) }
        let session = try #require(text.firstIndex(of: "5-hour reset"))
        let weekly = try #require(text.firstIndex(of: "Weekly reset"))
        let message = try #require(text.firstIndex(of: refused.message(locale: .current, timeZone: .current, computerName: "Studio", provider: "claude")))
        #expect(session < message && message < weekly)
        #expect(ClaudeSavedResetRows.footnote == "Each hold uses one saved reset of that kind. This can't be undone.")
    }

    @Test func claudeNeverDefaultsAKindAndRequiresTheServedOperation() async throws {
        let computer = ClaudeResetComputer(replies: [])
        let model = model(computer, defaults: ClaudeResetSamples.defaults())
        let entry = try ClaudeResetSamples.entry()
        #expect(!model.offersSavedReset(entry, computerID: "a"))
        await model.refresh()
        #expect(model.offersSavedReset(entry, computerID: "a"))
        #expect(await model.useSavedReset(entry, computerID: "a") == .notSent)
        #expect(await model.useSavedReset(entry, computerID: "a", kind: "future") == .notSent)
        #expect(await model.useSavedReset(entry, computerID: "a", kind: "full") == .notSent)
        #expect(await computer.sent.isEmpty)
        let unknown = QuotaEntry(provider: "claude", account: "x", savedResets: .init(availableCount: 1, kinds: [.init(kind: "future", availableCount: 1)]))
        #expect(!model.offersSavedReset(unknown, computerID: "a"))
        let other = self.model(ClaudeResetComputer(replies: [], offersReset: false), defaults: ClaudeResetSamples.defaults())
        await other.refresh()
        #expect(!other.offersSavedReset(entry, computerID: "a"))
        #expect(await other.useSavedReset(entry, computerID: "a", kind: "session") == .notSent)
    }

    @Test func undatedCodexLedgerIDsExpireWithoutChangingTheWireOrSheetCopy() throws {
        let defaults = ClaudeResetSamples.defaults()
        let bytes = try PropertyListSerialization.data(fromPropertyList: ["codex-account": "ckios-old-id"], format: .binary, options: 0)
        defaults.set(try PropertyListSerialization.propertyList(from: bytes, format: nil), forKey: SavedResetRequests.defaultsKey)
        let request = try #require(SavedResetRequests(defaults: defaults).request(for: "codex-account", kind: nil))
        #expect(request.id != "ckios-old-id" && request.kind == nil)
        let params = request.params(provider: "codex", account: "codex-account")
        #expect(NSDictionary(dictionary: params) == ["provider": "codex", "account": "codex-account", "request_id": request.id] as NSDictionary)
        #expect(SavedResetControl.footnote(remaining: 2) == "Resets this Codex account's usage limit now, using 1 of your 2 saved resets. This can't be undone.")
        #expect(SavedResetOutcome.refused(code: "provider_unavailable").message == "OpenAI isn't answering right now. Hold again to retry: a repeat can't use a second reset.")
        #expect(SavedResetOutcome.refused(code: "unknown_account").message == "The computer no longer has a Codex login for this account.")
        let sheet = QuotaAccountSheet(entry: .init(provider: "codex", account: "x", savedResets: .init(availableCount: 2)), computer: "Studio", useSavedReset: { .reset })
        #expect(sheet.useSavedReset != nil && sheet.useClaudeSavedReset == nil)
    }
}

private actor ClaudeResetComputer: ManagementClient {
    enum Reply: Sendable { case success, failure(any Error) }
    private var replies: [Reply]
    private let offersReset: Bool
    private let holdReply: Bool
    private var heldReply: CheckedContinuation<Void, Never>?
    private var pressWaiter: CheckedContinuation<Void, Never>?
    private(set) var sent: [[String: any Sendable]] = []

    init(replies: [Reply], offersReset: Bool = true, holdReply: Bool = false) {
        self.replies = replies
        self.offersReset = offersReset
        self.holdReply = holdReply
    }

    func waitForPress() async {
        if heldReply != nil { return }
        await withCheckedContinuation { pressWaiter = $0 }
    }

    func releaseReply() { heldReply?.resume(); heldReply = nil }

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.usageUseSavedReset.rawValue || offersReset
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.usageGet.rawValue {
            return Data("[]".utf8)
        }
        sent.append(params)
        if holdReply {
            await withCheckedContinuation {
                heldReply = $0
                pressWaiter?.resume()
                pressWaiter = nil
            }
        }
        guard !replies.isEmpty else { throw FedFailure.disconnected }
        switch replies.removeFirst() {
        case .success:
            return try FedManagementClient.decodeReply(body: ClaudeResetSamples.data("success-reset"), method: method)
        case let .failure(error): throw error
        }
    }
}

/// Opt-in exports of the shipped sheet, at a phone's 393-point width.
@MainActor @Suite(.serialized)
struct ClaudeSavedResetRenderTests {
    @Test func theSampleSheetInBothAppearances() throws {
        try render(name: "claude-account", checking: false)
    }

    @Test func anOpenRowBesideBlockedKindsInBothAppearances() throws {
        try render(name: "claude-account-open", checking: true)
    }

    private func render(name: String, checking: Bool) throws {
        guard let path = ProcessInfo.processInfo.environment["CLAUDE_RESETS_RENDER_DIR"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let entry = try ClaudeResetSamples.entry()
        let outcome: SavedResetOutcome = checking ? .unconfirmed
            : try SavedResetOutcome(failure: ClaudeResetSamples.refusal("error-provider_refused"))
        for style in [UIUserInterfaceStyle.light, .dark] {
            let host = QuotaAccountSheet(entry: entry, computer: "Studio",
                                          hasSavedResetToCheck: checking,
                                          checkSavedReset: {
                try? await Task.sleep(for: .seconds(60))
                return .unconfirmed
            },
                                          useClaudeSavedReset: { _ in .reset },
                                          canUseClaudeSavedReset: { !checking || $0 == "session" },
                                          openClaudeSavedResetKind: checking ? "session" : nil,
                                          initialClaudeResetOutcomes: ["session": outcome])
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 1150)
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
            let file = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
            try data.write(to: file, options: .atomic)
            #expect(data.count > 10_000)
            print("Claude saved reset render: \(file.path)")
        }
    }
}
