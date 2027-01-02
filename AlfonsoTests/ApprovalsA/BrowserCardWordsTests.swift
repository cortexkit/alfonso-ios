import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Every card that Browser and Computer Use can file, in its own words, on the page where a person answers it.
@MainActor @Suite(.serialized)
struct BrowserCardWordsTests {
    /// The second folder has only the cards that are different after version 0.6.0, with Slack, Discord and Telegram.
    nonisolated private static let names = ["browser-calm-cards-v1-pretag", "browser-chat-cards-v1-pretag"].flatMap { folder in
        ((try? FileManager.default.contentsOfDirectory(atPath: SignedSample.fixtures.appendingPathComponent(folder).path)) ?? [])
            .filter { $0.hasSuffix(".json") }.sorted().map { "\(folder)/\($0)" }
    }

    /// Approvals hands a card on with the same members, whose names it writes in its own way.
    private static func served(_ value: Any) -> Any {
        if let list = value as? [Any] { return list.map(served) }
        guard let object = value as? [String: Any] else { return value }
        return Dictionary(uniqueKeysWithValues: object.map { key, value in
            let parts = key.split(separator: "_")
            return ((parts.prefix(1) + parts.dropFirst().map { Substring($0.capitalized) }).joined(), ["scope", "words"].contains(key) ? value : served(value))
        })
    }

    @Test func allOfThemAreThere() { #expect(Self.names.count == 81 + 22) }

    @Test(arguments: names) func saysAllThatTheCardSays(_ name: String) async throws {
        let asks = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: SignedSample.fixtures.appendingPathComponent(name))) as? [String: Any])
        var wire = try #require(Self.served(asks) as? [String: Any])
        // Of what will be changed, a list of cards says only how long it is. The words themselves are read for the open page.
        if var preview = wire["transientPreview"] as? [String: Any], let text = preview.removeValue(forKey: "text") as? String {
            preview["bytes"] = text.utf8.count
            wire["transientPreview"] = preview
        }
        wire.merge(["elicitationId": "el_1", "state": "pending", "createdAtMs": 10_000, "expiresAtMs": 1_810_000,
                    "subject": ["agentId": "agent-cedar", "headAgentId": "agent-cedar", "label": "Cedar"],
                    "requesterLabel": "reserved:cerebellum", "requesterName": "Browser and Computer Use"]) { $1 }
        let record = try ElicitationRecord(wire: wire)
        #expect(!record.inputsUnreadable && !record.optionsIncomplete)

        let now = Date(timeIntervalSince1970: 11)
        let store = ElicitationStore(clients: [FlowCardStructureReplayClient(Data())], now: { now })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        #expect(store.canAnswer(record))
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { now }, sceneState: .foregroundInactive)
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 1_400)
        defer { window.isHidden = true }
        try await AppearanceProbe().show(screen, in: window)
        let no = try #require((asks["options"] as? [[String: Any]])?.first { $0["effect"] as? String == "decline" }?["label"] as? String)
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return UIKitComparison.visibleTexts(in: window).contains { $0.contains(no) }
        })
        if (asks["facts"] as? [Any])?.isEmpty == false { try await UIKitComparison.waitForApprovalDetails(in: window) }
        if let folder = try TestRenders.folder("browser-cards") {
            try (try? UIKitComparison.capture(window))?.png.write(to: folder.appendingPathComponent("\((name as NSString).deletingPathExtension.replacingOccurrences(of: "/", with: "-")).png"))
        }

        // What allows much more stands folded under its own heading.
        func fold(in view: UIView) -> UIControl? {
            (view as? UIControl).flatMap { $0.accessibilityLabel == "Danger zone" ? $0 : nil } ?? view.subviews.lazy.compactMap(fold).first
        }
        let isDangerous = (asks["options"] as? [[String: Any]] ?? []).contains { $0["group"] as? String == "danger" }
        if isDangerous {
            let heading = try #require(fold(in: window))
            UIView.performWithoutAnimation {
                heading.sendActions(for: .touchUpInside)
                window.layoutIfNeeded()
            }
        }

        func plain(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        let page = plain(UIKitComparison.visibleTexts(in: window).joined(separator: "\n"))
        // Of a card that asks in its own words what will be changed, the title stands only in the lists.
        let question = asks["prompt"] as? String
        var says = [question?.hasSuffix("?") == true ? nil : asks["title"] as? String, question].compactMap { $0 }
        says += (asks["facts"] as? [[String: Any]] ?? []).flatMap { [$0["label"], $0["value"]] }.compactMap { $0 as? String }
        says += (asks["options"] as? [[String: Any]] ?? []).flatMap { [$0["label"], $0["detail"]] }.compactMap { $0 as? String }
        for text in says.flatMap({ $0.split(separator: "\n") }).map(String.init) where !page.contains(plain(text)) { Issue.record("\(text)") }
    }
}
