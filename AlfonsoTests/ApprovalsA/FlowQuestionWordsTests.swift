import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The words of Automations' questions. They stand on the page as they came, and the page adds nothing that isn't so.
@MainActor @Suite(.serialized)
struct FlowQuestionWordsTests {
    private static func asks(_ path: String) throws -> [String: Any] {
        let file = SignedSample.fixtures.appendingPathComponent(path)
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    /// The page in a window, and all of its texts.
    private static func drawn(_ record: ElicitationRecord, height: CGFloat, picture: String) async throws -> (window: UIWindow, texts: [String]) {
        let now = Date(timeIntervalSince1970: 11)
        let store = ElicitationStore(clients: [FlowCardStructureReplayClient(Data())], now: { now })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        #expect(store.canAnswer(record))
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { now }, sceneState: .foregroundInactive)
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
        try await AppearanceProbe().show(screen, in: window)
        try await UIKitComparison.waitForApprovalDetails(in: window)
        if let folder = try TestRenders.folder("flow-questions") {
            // A window much taller than the screen can't always be drawn, and the words don't depend on the picture.
            try (try? UIKitComparison.capture(window))?.png.write(to: folder.appendingPathComponent("\(picture).png"))
        }
        return (window, UIKitComparison.visibleTexts(in: window))
    }

    private static func enabled(in view: UIView) -> [String] {
        func controls(_ view: UIView) -> [UIControl] { ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap(controls) }
        return controls(view).filter(\.isEnabled).compactMap(\.accessibilityLabel)
    }

    /// For whom an automation works, whom it writes to and why the person is asked.
    @Test(arguments: ["works-for-agent", "works-for-workspace", "works-for-everyone", "operator-recipient", "moved", "removed"],
          ["basal-flow-install-cards-v1.16", "basal-flow-install-cards-v1.17-pretag"])
    func aNewAutomationSaysForWhomItWorks(_ name: String, cards: String) async throws {
        let asks = try #require(try Self.asks("\(cards)/\(name).json")["params"] as? [String: Any])
        let record = try ElicitationRecord(wire: FiledRequest.card(asks, module: "basal", name: "Automations"))
        #expect(!record.inputsUnreadable && !record.optionsIncomplete)
        let (window, texts) = try await Self.drawn(record, height: 3_000, picture: "\(cards)-\(name)")
        defer { window.isHidden = true }
        let facts = try #require(asks["facts"] as? [[String: String]]).filter { !["Code hash", "Automation", "Version"].contains($0["label"]) }
        #expect(!facts.isEmpty)
        for text in facts.flatMap({ [$0["label"], $0["value"]] }) {
            let text = try #require(text)
            #expect(texts.contains { $0.contains(text) }, "\(text)")
        }
        // A reason to hesitate stands open, not behind the details.
        for warning in asks["warnings"] as? [String] ?? [] {
            #expect(texts.contains { $0.contains(warning) } && !facts.contains { $0["value"] == warning }, "\(warning)")
        }
        let enabled = Self.enabled(in: window)
        #expect(enabled.contains { $0.hasPrefix("Approve") } && enabled.contains("Decline"))
    }

    /// A question that was asked before its computer was updated keeps the earlier label, and both can be answered.
    @Test(arguments: ["Re-enable the automation", "Re-enable the flow"])
    func anAutomationThatRanTooOftenCanBeStartedAgain(_ label: String) async throws {
        var asks = try Self.asks("flow-decision-phone-v1.7-pretag/decision-reenable-request.json")
        var options = try #require(asks["options"] as? [[String: Any]])
        let index = try #require(options.firstIndex { $0["id"] as? String == "reenable" })
        #expect(options[index]["label"] as? String == "Re-enable the automation")
        options[index]["label"] = label
        asks["options"] = options
        let record = try ElicitationRecord(wire: FiledRequest.card(asks, module: "basal", name: "Automations"))
        #expect(!record.inputsUnreadable && !record.optionsIncomplete)
        let (window, _) = try await Self.drawn(record, height: 2_000, picture: label)
        defer { window.isHidden = true }
        let enabled = Self.enabled(in: window)
        for option in options { #expect(enabled.contains { $0.hasPrefix(option["label"] as? String ?? "-") }, "\(option)") }
    }

    /// Whether a Fonso may start an automation again that the person has removed. It's a decision like the one about an automation that
    /// ran too often, but it has none of that one's limits, and its settings can hold a long note.
    @Test(arguments: ["file", "file-changed-condition", "git-long-note", "github"])
    func everySettingCanBeReadAndBothAnswersWork(_ name: String) async throws {
        let asks = try Self.asks("flow-decision-phone-v1.6/decision-resume-\(name)-request.json")
        let record = try ElicitationRecord(wire: FiledRequest.card(asks, module: "basal", name: "Automations"))
        #expect(!record.inputsUnreadable && !record.optionsIncomplete)
        #expect(record.options.map(\.id) == ["reenable", "keep"] && record.options.map(\.label) == ["Resume", "Keep it off"])
        #expect(record.requiresPresence(for: record.options[0]) && !record.requiresPresence(for: record.options[1]))

        let (window, texts) = try await Self.drawn(record, height: name == "git-long-note" ? 6_000 : 1_400, picture: "resume-\(name)")
        defer { window.isHidden = true }

        // The note of 4,096 bytes stands there whole, like every other setting.
        let facts = try #require(asks["facts"] as? [[String: String]])
        for text in facts.flatMap({ [$0["label"], $0["value"]] }) + [asks["title"] as? String, asks["prompt"] as? String] {
            let text = try #require(text)
            #expect(texts.contains { $0.contains(text) }, "\(text.prefix(60))")
        }
        #expect(!texts.contains { $0.localizedCaseInsensitiveContains("limit") || $0.localizedCaseInsensitiveContains("too often") })

        let enabled = Self.enabled(in: window)
        #expect(enabled.contains { $0.hasPrefix("Resume") } && enabled.contains("Keep it off"))
    }
}
