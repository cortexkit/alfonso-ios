import CryptoKit
import Testing
import UIKit
@testable import Alfonso

private enum UnreadableSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-unreadable-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func body(_ name: String) throws -> Data {
        try FedManagementClient.decodeReply(body: data(name), method: "session.transcript_page")
    }

    static func object(_ name: String) throws -> [String: Any] {
        let raw = try JSONSerialization.jsonObject(with: body(name))
        return try #require(TranscriptJSONNormalizer.camelize(raw) as? [String: Any])
    }

    static func page(_ name: String = "01-newest-page.json") throws -> AgentTranscriptPage {
        AgentTranscriptDecoder.decode(try object(name))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
@Suite(.serialized)
struct UnreadableTranscriptTests {
    private let markerText = "One entry couldn't be read."

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private func drawnStrings(_ view: UIView) -> [String] {
        ([view] + descendants(view)).flatMap { view -> [String] in
            [ (view as? UILabel)?.text, (view as? UITextView)?.text,
              view.accessibilityLabel ].compactMap { $0 }
        }
    }

    private func host(_ view: UIView, width: CGFloat, height: CGFloat, style: UIUserInterfaceStyle = .light) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(height, 600))
        window.overrideUserInterfaceStyle = style
        let controller = UIViewController()
        controller.view.backgroundColor = AgentPagePalette.UIColors.paper
        window.rootViewController = controller
        controller.view.addSubview(view)
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.isHidden = false
        controller.view.layoutIfNeeded()
        view.layoutIfNeeded()
        return window
    }

    @Test func taggedSamplesMatchTheManifest() throws {
        let manifest = try UnreadableSamples.data("SHA256SUMS")
        #expect(UnreadableSamples.digest(manifest) == "1a1b0f0cc5b869b4218601d2d5fac471967e43e84a668585620dc3963df27fc4")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 4)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(UnreadableSamples.digest(try UnreadableSamples.data(String(fields[1]))) == String(fields[0]))
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: UnreadableSamples.folder.path)
        #expect(Set(files) == Set(lines.map { String($0.split(separator: " ").last!) } + ["README.md", "SHA256SUMS"]))
    }

    /// The recorded chat as entries: a message of the person's without any
    /// words, one that couldn't be read, and a reply.
    private func entries() throws -> [ChatListSample] {
        try #require(UnreadableSamples.object("01-newest-page.json")["messages"] as? [[String: Any]])
            .enumerated().map { index, row in
            var entry: ChatListSample = switch index {
            case 0: .person("", message: 1)
            case 1: .unreadable(message: 2)
            default: .step(row, message: 3)
            }
            if index < 2 { entry.content = row }
            return entry
        }
    }

    @Test(arguments: ["conversation", "everything"])
    func theMarkerStandsBetweenItsNeighbours(level: String) async throws {
        let entries = await ChatListSample.drawing(try entries(), values: ChatTranscriptFixture.level(level)).rows
            .filter { $0 != ChatFoldApplier.nowLine("") }
        #expect(entries.map(\.replyTurn?.ordinal) == [1, 2, 3])
        #expect(entries.map(\.replyTurn?.unreadable) == [false, true, false])
        try #require(entries.count == 3)
        let rows = entries.map { entry in
            let row = TranscriptRowView()
            row.render(entry: entry) { _ in Issue.record("No tool is drawn by this chat") }
            return row
        }
        #expect(drawnStrings(rows[0]).contains { $0.contains("Sent a file") })
        #expect(drawnStrings(rows[1]).contains(markerText))
        #expect(drawnStrings(rows[2]).contains { $0.contains("Here it is.") })
        #expect(!rows.flatMap(drawnStrings).contains { $0.contains("[Unreadable transcript entry]") })
    }

    @Test func missingFlagKeepsTheOldDecodeAndDoesNotRecognizeServerText() throws {
        var object = try UnreadableSamples.object("02-exact-read.json")
        var raw = try #require((object["messages"] as? [[String: Any]])?.first)
        raw.removeValue(forKey: "unreadable")
        object["messages"] = [raw]
        let decoded = try #require(AgentTranscriptDecoder.decode(object).messages.first)
        var expected = try #require(UnreadableSamples.page("02-exact-read.json").messages.first)
        expected.unreadable = false
        #expect(decoded == expected)
        let row = TranscriptRowView()
        row.render(entry: .turn(decoded)) { _ in }
        #expect(!drawnStrings(row).contains(markerText))
        #expect(descendants(row).contains { $0 is AgentTurnBodyView })
    }

    @Test func markerHeightMatchesTheDrawnLineAndSuppressesAllContent() throws {
        var marker = try #require(UnreadableSamples.page().messages.first { $0.ordinal == 2 })
        marker.reasoning = ["Server reasoning must not be drawn"]
        marker.blockSummaries = ["read", "bash"]
        marker.localPreviews = [UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).pngData { _ in }]
        for role in ["unknown", "assistant", "user", "system"] {
            marker.role = role
            for width: CGFloat in [320, 393] {
                let entry = AlfonChatEntry.turn(marker)
                let promised = TranscriptRowView.height(entry: entry, width: width)
                let row = TranscriptRowView()
                row.render(entry: entry, onRequestThumbnail: { _ in Issue.record("A marker must not fetch thumbnails") }) {
                    _ in Issue.record("A marker must not open tool details")
                }
                let window = try host(row, width: width, height: promised)
                defer { window.isHidden = true }
                let fitting = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
                #expect(ceil(fitting) == promised)
                let views = descendants(row)
                let label = try #require(views.compactMap { $0 as? UILabel }.first { $0.text == markerText })
                #expect(label.numberOfLines == 1)
                #expect(label.isAccessibilityElement && label.accessibilityLabel == markerText)
                #expect(abs(label.convert(label.bounds, to: row).minX - TranscriptRowView.horizontalPadding) < 0.5)
                #expect(ceil(label.bounds.height) + TranscriptRowView.verticalPadding * 2 == promised)
                #expect(!views.contains { $0 is UITextView || $0 is UIImageView || $0 is UIControl })
                #expect(!views.flatMap(\.interactions).contains { $0 is UIContextMenuInteraction })
                #expect(!drawnStrings(row).contains { $0.contains("[Unreadable transcript entry]") || $0.contains("Server reasoning") })
            }
        }
    }

    @Test func rendersTaggedChatInLightAndDark() async throws {
        let entries = await ChatListSample.drawing(try entries()).rows
        let directory = URL(fileURLWithPath: "/private/tmp/unreadable-marker-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let chat = UIView()
            chat.backgroundColor = AgentPagePalette.UIColors.paper
            var y: CGFloat = 12
            for entry in entries {
                let height = TranscriptRowView.height(entry: entry, width: 393)
                let row = TranscriptRowView(frame: CGRect(x: 0, y: y, width: 393, height: height))
                row.render(entry: entry) { _ in }
                chat.addSubview(row)
                y += height
            }
            let window = try host(chat, width: 393, height: y + 12, style: style)
            defer { window.isHidden = true }
            for row in chat.subviews { row.layoutIfNeeded() }
            #expect(!drawnStrings(chat).contains { $0.contains("[Unreadable transcript entry]") })
            let png = UIGraphicsImageRenderer(bounds: chat.bounds).pngData { context in
                chat.layer.render(in: context.cgContext)
            }
            let name = style == .light ? "light" : "dark"
            try png.write(to: directory.appendingPathComponent("\(name)-393.png"))
        }
    }
}
