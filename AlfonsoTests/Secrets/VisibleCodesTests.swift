import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Names and summaries that other devices or computers send can carry
/// invisible characters that start a new line or reverse the reading order,
/// so one name can pass for another. Their display copies show each such
/// character as a visible code, while the bytes that are signed, compared or
/// sent stay exactly as they arrived.
@MainActor @Suite(.serialized)
struct VisibleCodesTests {
    /// Every character the rule shows as a code, by range.
    private static let shownRanges: [ClosedRange<UInt32>] = [
        0x0000...0x001F, 0x007F...0x009F, 0x061C...0x061C, 0x200E...0x200F,
        0x2028...0x2029, 0x202A...0x202E, 0x2066...0x2069,
    ]

    /// A device approval card's quoted device name is one of the display
    /// copies, so it carries the rule's cases here.
    private func shown(_ name: String) -> String {
        let quoted = DeviceApprovalCardPresentation.quoted(name)
        guard quoted.hasPrefix("\u{201C}"), quoted.hasSuffix("\u{201D}") else { return quoted }
        // The system sets a name that reads from right to left apart from the sentence, with a pair of marks around it.
        let name = quoted.dropFirst().dropLast()
        return String(name.first == "\u{2068}" && name.last == "\u{2069}" ? name.dropFirst().dropLast() : name)
    }

    // MARK: The rule

    @Test func everyCharacterInEachRangeShowsAsAnUppercaseFourDigitCode() throws {
        for range in Self.shownRanges {
            for value in range {
                let scalar = try #require(Unicode.Scalar(value))
                let code = String(format: "\\u{%04X}", value)
                #expect(shown("a\(Character(scalar))b") == "a\(code)b", "U+\(String(format: "%04X", value))")
            }
        }
        #expect(shown("\u{0}") == #"\u{0000}"#)
        #expect(shown("\u{9}") == #"\u{0009}"#)
        #expect(shown("\u{7F}") == #"\u{007F}"#)
        #expect(shown("\u{9F}") == #"\u{009F}"#)
        #expect(shown("\u{61C}") == #"\u{061C}"#)
        #expect(shown("\u{202E}") == #"\u{202E}"#)
        #expect(shown("\u{2069}") == #"\u{2069}"#)
    }

    @Test func charactersJustOutsideEachRangeStayUnchanged() throws {
        for value: UInt32 in [0x0020, 0x007E, 0x00A0, 0x061B, 0x061D, 0x200D, 0x2010, 0x2027, 0x202F, 0x2065, 0x206A] {
            let scalar = try #require(Unicode.Scalar(value))
            let text = "a\(Character(scalar))b"
            #expect(shown(text) == text, "U+\(String(format: "%04X", value))")
        }
        for text in ["Kate's  iPhone", "👩‍💻 Studio", "🇹🇷 Ofis", "Δοκιμή", "مكتب", "Studio Mac"] {
            #expect(shown(text) == text)
        }
    }

    @Test func aBackslashRunIsDoubledOnlyBeforeACodeOrCodeText() {
        // A name that already reads like a code can't pass for one.
        #expect(shown(#"\u{202E}"#) == #"\\u{202E}"#)
        #expect(shown(#"a\\u{41}"#) == #"a\\\\u{41}"#)
        // A run before a real control keeps its own length readable.
        #expect(shown("a\\\n") == #"a\\\u{000A}"#)
        #expect(shown("path\\\\\u{202E}gpj") == #"path\\\\\u{202E}gpj"#)
        // Other backslashes, such as a Windows path, stay as they are.
        for text in [#"C:\Users\u\Desktop"#, #"C:\{x}"#, #"end\"#, #"\u"#, #"\\server\share"#, "u{202E}"] {
            #expect(shown(text) == text)
        }
        #expect(shown("\u{202E}\\x") == #"\u{202E}\x"#)
    }

    // MARK: Shared confirmation

    private static let summary = "Ship it\u{2028}\u{2066}now\u{2069}"
    private static let summaryHash = "d9d6f98a20bf9fd1e1ab48c739abf738b2859ba17f73082518d46895600f5aa2"
    private static let asker = "deploy-bot\u{202E}txt.exe"
    private static let broadcastName = "Studio\u{200F}Mac"
    private static let computerID = String(repeating: "01", count: 32)

    private struct StubClient: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data { Data("{}".utf8) }
    }

    private static func sharedPrompt() throws -> OperatorPresencePrompt {
        let notice: [String: Any] = [
            "request_id": "visible-codes", "asked_by": asker, "summary": summary,
            "summary_sha256": "sha256:\(summaryHash)", "computer": computerID,
            "expires_at_ms": "4102444800000", "device_fingerprint": "75877bb41d393b5fb8455ce60ecd8dda",
            "pairing_id": "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:1", "any_device": true, "computer_name": broadcastName,
        ]
        let request = try JSONDecoder().decode(OperatorPresenceRequest.self,
                                               from: JSONSerialization.data(withJSONObject: notice))
        // No paired name, so the sheet names the computer the broadcast named.
        let computer = OperatorPresenceService.Computer(id: computerID, name: "", identity: ObjectIdentifier(StubClient.self),
            client: StubClient(), availability: { .notOffered }, changes: { AsyncStream { $0.finish() } },
            openWatch: { throw ManagementCallError(message: "A render never opens a presence watch") }, liveSession: { 1 })
        let prompt = OperatorPresencePrompt(request, computer: computer, session: 1)
        prompt.setup = .ready
        return prompt
    }

    private func sheetTexts(_ prompt: OperatorPresencePrompt) -> [String] {
        let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { _ in }
        return sheet.render(width: 350, category: .large).flatMap { UIKitComparison.visibleTexts(in: $0.make()) }
    }

    @Test func theSharedConfirmationShowsCodesInItsRequesterComputerAndSummary() throws {
        let prompt = try Self.sharedPrompt()
        #expect(prompt.request.isShared)
        let texts = sheetTexts(prompt)
        #expect(texts.contains(#"deploy-bot\u{202E}txt.exe on Studio\u{200F}Mac asks:"#))
        #expect(texts.contains(#"Ship it\u{2028}\u{2066}now\u{2069}"#))
        let hidden: Set<Unicode.Scalar> = ["\u{202E}", "\u{200F}", "\u{2028}", "\u{2066}", "\u{2069}"]
        #expect(!texts.contains { $0.unicodeScalars.contains(where: hidden.contains) })

        prompt.setup = .missing
        #expect(sheetTexts(prompt).contains(#"This phone couldn't confirm approval setup on Studio\u{200F}Mac."#))
        prompt.setup = .ready
        prompt.refusal = .badStatement
        #expect(sheetTexts(prompt).contains { $0.contains(#"Studio\u{200F}Mac couldn't check this phone's answer."#) })
    }

    @Test func theSharedConfirmationSignsAndKeepsTheBytesItReceived() throws {
        let prompt = try Self.sharedPrompt()
        _ = sheetTexts(prompt)
        prompt.refusal = .badStatement
        _ = sheetTexts(prompt)
        let request = try #require(prompt.request.legacy)
        #expect(request.askedBy == Self.asker)
        #expect(request.summary == Self.summary)
        #expect(request.broadcastComputerName == Self.broadcastName)
        #expect(prompt.computerName == Self.broadcastName)
        #expect(request.summaryMatchesHash)
        let statement = "{\"answer\":\"approve\",\"computer\":\"\(Self.computerID)\","
            + "\"device_fingerprint\":\"75877bb41d393b5fb8455ce60ecd8dda\",\"expires_at_ms\":\"4102444800000\","
            + "\"pairing_id\":\"0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:1\",\"request_id\":\"visible-codes\","
            + "\"summary_sha256\":\"sha256:\(Self.summaryHash)\",\"v\":\"cortexkit-operator-presence-any-v1\"}"
        #expect(request.statement == Data(statement.utf8))
    }

    // MARK: Device approval

    @Test func aDeviceApprovalCardShowsCodesInTheDeviceNameButChecksTheSameCode() throws {
        typealias S = DeviceApprovalScreenSamples
        let raw = "Kate\u{202E}s iPhone"
        let visible = "\u{201C}" + #"Kate\u{202E}s iPhone"# + "\u{201D}"
        let join = try S.enrollment { $0["device_name"] = raw }
        guard case let .enrollment(card) = join else { throw DeviceApprovalVectors.VectorMissing(name: "card") }
        #expect(card.deviceName == raw)
        #expect(S.present(join).deviceName == visible)
        #expect(S.present(join, resolution: .decidedHere(.approve)).deviceName == visible)

        let check = try #require(DeviceApprovalConfirmation.make(join, action: .approve))
        #expect(check.lead == "Type the code shown on \(visible).")
        #expect(check.deviceName == visible)
        #expect(check.matches(card.comparisonCode))
        let wrong = card.comparisonCode.contains("9") ? "000000000000" : "999999999999"
        #expect(check.mismatchMessage(for: wrong) == "The code doesn't match. Check the code shown on \(visible).")

        let removal = try S.removal { $0["device_name"] = raw }
        guard case let .removal(removalCard) = removal else { throw DeviceApprovalVectors.VectorMissing(name: "card") }
        #expect(removalCard.deviceName == raw)
        #expect(S.present(removal).deviceName == visible)
        let remove = try #require(DeviceApprovalConfirmation.make(removal, action: .authorizeRemoval))
        #expect(remove.lead == "Retype the code below for \(visible).")
        #expect(remove.code == removalCard.comparisonCode)
        #expect(remove.matches(removalCard.comparisonCode))
    }

    // MARK: Pairing

    @Test func batchPairingTargetNamesShowCodes() throws {
        func target(_ name: String?, offered: String? = nil, _ state: PairingBatchSnapshot.Target.State) -> PairingBatchSnapshot.Target {
            .init(key: Data(repeating: UInt8(state == .mismatch ? 2 : 1), count: 32), fingerprint: "83bfe29e",
                  name: name, offeredName: offered, state: state)
        }
        let raw = "office\u{2066}linux"
        let visible = #"office\u{2066}linux"#
        #expect(PairingBatchCopy.detail(target(raw, .resultUnknown), confirmer: "mac-studio") == "\(visible)'s answer didn't arrive.")
        #expect(PairingBatchCopy.detail(target(raw, .refused("fed_target_unavailable")), confirmer: "mac-studio")
            == "mac-studio couldn't reach \(visible).")

        let snapshot = PairingBatchSnapshot(id: "batch", phase: .finished, targets: [
            target(raw, .resultUnknown), target(raw, .mismatch),
            .init(key: Data(repeating: 3, count: 32), fingerprint: "5e6f7a8b", name: nil, offeredName: "studio\u{202E}pc", state: .keyDisagrees),
        ], offerEndsBy: Date(timeIntervalSince1970: 0))
        let copy = PairingBatchCopy(snapshot: snapshot, confirmer: "mac-studio")
        #expect(copy.alarms == ["The connection to \(visible) may have been intercepted. It wasn't paired. Don't pair with it until you know why."])
        #expect(copy.leftOut == [#"mac-studio offered “studio\u{202E}pc” (key 5e6f7a8b), but your account's list doesn't show that key, so it was left out."#])
        #expect(copy.rows.map(\.name) == [raw, raw])

        let sheet = PairingBatchSheet(copy: copy) { _ in }
        sheet.loadViewIfNeeded()
        let texts = UIKitComparison.visibleTexts(in: sheet.view)
        #expect(texts.contains { $0.hasPrefix(visible) })
        #expect(!texts.contains { $0.unicodeScalars.contains("\u{2066}") || $0.unicodeScalars.contains("\u{202E}") })
    }

    private static let accountName = "Studio\u{202E}cod"
    private static let accountLabel = #"Studio\u{202E}cod, Online"#

    private static func accountComputers() -> PairingComputerList.Fixture {
        func row(_ name: String, key: String) -> RdvRegistryRow {
            RdvRegistryRow(x25519PubkeyHex: String(repeating: key, count: 64), ed25519PubkeyHex: String(repeating: "f", count: 64),
                name: name, platform: "linux", candidates: [], lastSeenMs: "1", online: true,
                reenrolledAfterTombstone: false, capabilities: ["fed-serve"])
        }
        // The page only lists computers when another one could confirm the pairing.
        let rows = [row(accountName, key: "3"), row("Workshop", key: "4")]
        return .init(account: AddComputerModel { rows },
                     remotePairing: PairingLaunchFixture.remote(.remoteEmpty))
    }

    @Test func theAccountComputerListWhilePairingShowsCodes() async throws {
        let environment = PairingLaunchFixture.environment()
        let page = PairComputerController(model: PairingLaunchFixture.flow(.pairComputer, environment: environment),
                                          environment: environment, fixtureComputers: Self.accountComputers())
        try await withWindow(UINavigationController(rootViewController: page)) { _ in
            let listed = await WatchTestSupport.eventually {
                UIKitComparison.visibleTexts(in: page.view).contains(Self.accountLabel)
            }
            #expect(listed)
            let texts = UIKitComparison.visibleTexts(in: page.view)
            #expect(texts.contains(#"Studio\u{202E}cod"#))
            #expect(!texts.contains { $0.unicodeScalars.contains("\u{202E}") })
        }

        let sheet = AddComputerSheet(environment: environment, fixtureComputers: Self.accountComputers())
        try await withWindow(sheet) { _ in
            let table = try #require((sheet.topViewController as? UITableViewController)?.tableView)
            let listed = await WatchTestSupport.eventually {
                table.layoutIfNeeded()
                return table.visibleCells.contains { $0.accessibilityLabel == Self.accountLabel }
            }
            #expect(listed)
            let cell = try #require(table.visibleCells.first { $0.accessibilityLabel == Self.accountLabel })
            #expect((cell.contentConfiguration as? UIListContentConfiguration)?.text == #"Studio\u{202E}cod"#)
        }
    }

    /// Shows `root` in a window of its own. Swapping the root of the app's
    /// key window instead makes UIKit warn about unbalanced appearance calls
    /// on the app's own root screen.
    private func withWindow(_ root: UIViewController, _ body: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        try await Task.sleep(for: .milliseconds(180))
        try await body(window)
    }
}
