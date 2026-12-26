import CryptoKit
import Testing
import UIKit
@testable import Alfonso

private enum UnreadablePartSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-unreadable-part-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func body(_ name: String) throws -> Data {
        try FedManagementClient.decodeReply(body: data(name), method: "session.transcript_page")
    }

    static func page(_ name: String = "01-newest-page.json") throws -> AgentTranscriptPage {
        let raw = try JSONSerialization.jsonObject(with: body(name))
        return AgentTranscriptDecoder.decode(
            try #require(TranscriptJSONNormalizer.camelize(raw) as? [String: Any]))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
@Suite(.serialized)
struct UnreadablePartTranscriptTests {
    private let markerText = "One part couldn't be read."

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private func drawnStrings(_ view: UIView) -> [String] {
        ([view] + descendants(view)).flatMap {
            [($0 as? UILabel)?.text, ($0 as? UITextView)?.text, $0.accessibilityLabel].compactMap { $0 }
        }
    }

    private func host(_ view: UIView, width: CGFloat, height: CGFloat,
                      style: UIUserInterfaceStyle = .light) throws -> UIWindow {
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
        let manifest = try UnreadablePartSamples.data("SHA256SUMS")
        #expect(UnreadablePartSamples.digest(manifest) == "0d90444d713dbadecc172c91b7636cfd25cd1ed2ec0d3d1e7344c4abf9d6d02b")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 4)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(UnreadablePartSamples.digest(try UnreadablePartSamples.data(String(fields[1]))) == String(fields[0]))
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: UnreadablePartSamples.folder.path)
        #expect(Set(files) == Set(lines.map { String($0.split(separator: " ").last!) } + ["README.md", "SHA256SUMS"]))
    }

    @Test func onlyTheMessageWithTheUnreadablePhotoIsMarked() async throws {
        let messages = try UnreadablePartSamples.page().messages
        #expect(messages.map(\.unreadable) == [false, false])
        #expect(messages.map(\.unreadableParts) == [1, 0])
        #expect(messages.map(\.text) == ["Here is the screenshot.", "The screenshot shows the error."])
        var asked = ChatListSample.person(messages[0].text, message: 1)
        asked.content["parts"] = [["type": "text", "text": messages[0].text], ["type": "unreadable"]]
        let entries = await ChatListSample.drawing([
            asked, .call("read", message: 2, part: 0, input: ["path": "shot.png"]),
                .passage(messages[1].text, message: 2, part: 1),
        ]).rows
        let rows = entries.map { entry in
            let row = TranscriptRowView()
            row.render(entry: entry) { _ in }
            return row
        }
        let photoRow = try #require(entries.firstIndex { $0.replyTurn?.ordinal == 1 })
        #expect(drawnStrings(rows[photoRow]).contains { $0.contains("Here is the screenshot.") })
        #expect(rows.indices.filter { drawnStrings(rows[$0]).contains(markerText) } == [photoRow])
        #expect(!rows.flatMap(drawnStrings).contains { $0.contains("[Unreadable part]") })
    }

    @Test func measuredHeightMatchesDrawingWithAndWithoutTheLineOnBothSides() throws {
        let original = try #require(UnreadablePartSamples.page().messages.first)
        for role in ["user", "assistant"] {
            for count in [0, 1, 3] {
                var message = original
                message.role = role
                message.unreadableParts = count
                for width: CGFloat in [320, 393] {
                    let entry = AlfonChatEntry.turn(message)
                    let promised = TranscriptRowView.height(entry: entry, width: width)
                    let row = TranscriptRowView()
                    row.render(entry: entry) { _ in }
                    let window = try host(row, width: width, height: promised)
                    defer { window.isHidden = true }
                    let fitting = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
                    #expect(abs(ceil(fitting) - promised) < 1)
                    let markers = descendants(row).compactMap { $0 as? TranscriptUnreadablePartsView }
                    #expect(markers.count == (count == 0 ? 0 : 1))
                    if count > 0 {
                        let label = try #require(markers.first)
                        let text = count == 1 ? markerText : "3 parts couldn't be read."
                        #expect(label.text == text)
                        #expect(label.isAccessibilityElement && label.accessibilityLabel == text)
                        let wholeRowMarker = TranscriptUnreadableRowView()
                        #expect(label.font == wholeRowMarker.font && label.textColor == wholeRowMarker.textColor)
                        let frame = label.convert(label.bounds, to: row)
                        #expect(abs(frame.maxY - (promised - TranscriptRowView.outerVerticalPadding(for: entry))) < 1)
                        if role == "user" {
                            #expect(abs(frame.maxX - (width - TranscriptRowView.horizontalPadding)) < 1)
                        } else {
                            #expect(abs(frame.minX - TranscriptRowView.horizontalPadding) < 1)
                        }
                        var complete = message
                        complete.unreadableParts = 0
                        let without = TranscriptRowView.height(entry: .turn(complete), width: width)
                        #expect(promised - without == ceil(label.font.lineHeight) + TranscriptRowView.stackSpacing)
                    }
                    #expect(!drawnStrings(row).contains { $0.contains("[Unreadable part]") })
                }
            }
        }
    }

    @Test func aPartOnlyMessageStaysVisibleWithoutInventingAFile() async throws {
        var sent = ChatListSample.person("", message: 1)
        sent.content["parts"] = [["type": "unreadable", "text": "[Unreadable part]"]]
        let entries = await ChatListSample.drawing([sent], values: ChatTranscriptFixture.messagesOnly).rows
        #expect(entries.first?.replyTurn?.unreadableParts == 1)
        let row = TranscriptRowView()
        row.render(entry: try #require(entries.first)) { _ in }
        #expect(drawnStrings(row).contains(markerText))
        #expect(!drawnStrings(row).contains { $0.contains("Sent a file") || $0.contains("[Unreadable part]") })
    }

    @Test func wholeUnreadableRowsNeverAddAPartLineAndMissingPartsDefaultToZero() throws {
        var message = try #require(UnreadablePartSamples.page().messages.first)
        message.unreadable = true
        let row = TranscriptRowView()
        row.render(entry: .turn(message)) { _ in }
        #expect(drawnStrings(row).contains("One entry couldn't be read."))
        #expect(!drawnStrings(row).contains(markerText))
        for width: CGFloat in [320, 393] {
            #expect(TranscriptRowView.height(entry: .turn(message), width: width)
                == TranscriptUnreadableRowView.contentHeight + TranscriptRowView.verticalPadding * 2)
        }
        let old = try #require(AgentTranscriptDecoder.decode(["messages": [["ordinal": 1, "text": "hello"]]]).messages.first)
        #expect(old.unreadableParts == 0)
    }

    @Test func rendersThePersonsMessageInLightAndDark() throws {
        let message = try #require(UnreadablePartSamples.page().messages.first)
        let directory = URL(fileURLWithPath: "/private/tmp/unreadable-part-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let height = TranscriptRowView.height(entry: .turn(message), width: 393)
            let row = TranscriptRowView()
            row.backgroundColor = AgentPagePalette.UIColors.paper
            row.render(entry: .turn(message)) { _ in }
            let window = try host(row, width: 393, height: height, style: style)
            defer { window.isHidden = true }
            #expect(drawnStrings(row).contains(markerText))
            #expect(!drawnStrings(row).contains { $0.contains("[Unreadable part]") })
            let png = UIGraphicsImageRenderer(bounds: row.bounds).pngData { context in
                row.layer.render(in: context.cgContext)
            }
            let name = style == .light ? "light" : "dark"
            try png.write(to: directory.appendingPathComponent("\(name)-393.png"))
        }
    }
}
