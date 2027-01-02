import CryptoKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The tools that every Fonso has, on its page's first tab, from Agent Coordination's own samples of each case.
@MainActor
@Suite(.serialized)
struct ConfigurationAlwaysOnTests {
    private typealias S = ConfigurationSamples

    private static let cases = "agent-configuration-v1.13/always-on.json"
    private static let board = "Keeps a board of open work that the person and other Fonsos can see."

    @Test func theToolsEveryFonsoHasStandBeforeTheOtherToolsWithoutSwitches() async throws {
        let hosted = try await shown(["in_the_chat"])
        defer { hosted.close() }
        #expect(hosted.headings == ["Mandatory, 6", "Recommended, 7", "Optional, 1", "Always on, 1", "Other tools, 1"])
        for text in ["Every Fonso has these. They can't be switched off.", "Board", Self.board] {
            hosted.expectWhole(try #require(hosted.visibleLabel(text), "\(text)"))
        }
        #expect(hosted.check("Board") == nil && hosted.openControl("Board") == nil, "nothing there can be changed or opened")
        #expect(!hosted.visibleLabels.contains { $0.contains("missing") })
    }

    @Test(arguments: [
        ("before_the_chat_started", nil),
        ("missing_in_the_chat", "board is missing in this chat for now. If it doesn't come back by itself, update CortexKit."),
        ("one_of_two_missing", "room_wait is missing in this chat for now. If it doesn't come back by itself, update CortexKit."),
    ] as [(String, String?)])
    func aMissingToolIsNamedOnlyOnceTheChatHasStarted(_ name: String, warning: String?) async throws {
        let hosted = try await shown([name])
        defer { hosted.close() }
        #expect(hosted.visibleLabels.filter { $0.contains("missing in this chat") } == [warning].compactMap { $0 })
        if let warning { hosted.expectWhole(try #require(hosted.visibleLabel(warning))) }
    }

    @Test func severalMissingToolsStandInOneSentence() async throws {
        let hosted = try await shown(["one_of_two_missing"]) { rows in
            rows[0]["tools"] = [["name": "room", "in_chat": false], ["name": "room_wait", "in_chat": false]]
        }
        defer { hosted.close() }
        #expect(hosted.visibleLabels.contains(
            "room and room_wait are missing in this chat for now. If they don't come back by themselves, update CortexKit."))
    }

    /// Computers before Agent Coordination 0.1.23 send no list. One that can't be read takes nothing else from the page.
    @Test func withoutAListThatCanBeReadTheGroupIsMissing() async throws {
        for list in [nil, [["title": 1]] as Any, [Any]()] {
            let hosted = try await shown(snapshot(list))
            defer { hosted.close() }
            #expect(hosted.headings == ["Mandatory, 6", "Recommended, 7", "Optional, 1", "Other tools, 1"])
        }
    }

    @Test func theSamplesMatchTheirSum() throws {
        let sums = String(decoding: try S.data("agent-configuration-v1.13/ALWAYS-ON.SHA256SUMS"), as: UTF8.self)
        #expect(sums == "\(Hex.lowercase(Data(SHA256.hash(data: try S.data(Self.cases)))))  always-on.json\n")
    }

    @Test(.enabled(if: TestRenders.isEnabled)) func pictures() async throws {
        let folder = try #require(try TestRenders.folder("always-on"))
        for (suffix, category, style) in [("", UIContentSizeCategory.large, UIUserInterfaceStyle.light), ("-dark", .large, .dark),
                                          ("-large-text", .accessibilityExtraLarge, .light)] {
            let hosted = try await shown(["in_the_chat", "one_of_two_missing"], category: category, style: style)
            defer { hosted.close() }
            let heading = try #require(hosted.visible.first { $0.accessibilityLabel == "Always on, 2" }), scroll = try #require(hosted.scroll("tools"))
            scroll.contentOffset.y = max(0, heading.convert(heading.bounds, to: scroll).minY - 120)
            hosted.window.layoutIfNeeded()
            let picture = UIGraphicsImageRenderer(bounds: hosted.window.bounds).pngData { _ in
                hosted.window.drawHierarchy(in: hosted.window.bounds, afterScreenUpdates: true)
            }
            try picture.write(to: folder.appendingPathComponent("always-on\(suffix).png"))
        }
    }

    private func shown(_ names: [String], category: UIContentSizeCategory = .large, style: UIUserInterfaceStyle = .light,
                       change: (inout [[String: Any]]) -> Void = { _ in }) async throws -> Hosted {
        let cases = try S.dictionary(Self.cases)
        var rows = try names.flatMap { try #require(cases[$0] as? [[String: Any]], "\($0)") }
        change(&rows)
        return try await shown(snapshot(rows), category: category, style: style)
    }

    private func shown(_ snapshot: ConfigurationWire.Snapshot, category: UIContentSizeCategory = .large,
                       style: UIUserInterfaceStyle = .light) async throws -> Hosted {
        let model = ConfigurationModelTestsHelpers.makeModel(ConfigurationTestHost(), snapshot: snapshot)
        return try await Hosted(page: ConfigurationPage(model: model, startRead: false), category: category, style: style)
    }

    private func snapshot(_ list: Any?) throws -> ConfigurationWire.Snapshot {
        let reply = try #require(try S.configurationEntry("fresh")["reply"] as? [String: Any])
        var result = try #require(reply["result"] as? [String: Any])
        result["alwaysOn"] = list
        return try ConfigurationClient.decode(S.reply(["result": result], .agentConfiguration))
    }
}
