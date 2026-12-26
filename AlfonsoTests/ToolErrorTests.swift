import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Tool outcomes recorded by Thalamus, copied byte for byte from the annotated
/// phone-reader-tool-error-v1 tag in the thalamus repository
/// (commit b8d8ff52acb48e9f6afaf18e47873cd964e50601).
@MainActor
@Suite(.serialized)
struct ToolErrorTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-tool-error-v1")

    private static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func page(_ name: String) throws -> AgentTranscriptPage {
        let body = try FedManagementClient.decodeReply(body: data(name), method: "session.read_transcript")
        let raw = try JSONSerialization.jsonObject(with: body)
        let object = try #require(raw as? [String: Any])
        return AgentTranscriptDecoder.decode(object)
    }

    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let sums = try Self.data("SHA256SUMS")
        #expect(Self.digest(sums) == "61ff72da0dd759e1605b7e4565a7b680ffb5fba3971075901f81175cffb8c664")
        #expect(Self.digest(try Self.data("README.md")) == "74ba0921b1503fcc3994acfd28878c7f1e0195ed293b8fc29e31cd1243782d00")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 21)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(Self.digest(try Self.data(String(fields[1]))) == String(fields[0]))
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
        #expect(Set(files) == Set(lines.map { String($0.split(separator: " ").last!) } + ["README.md", "SHA256SUMS"]))
    }

    @Test func recordedFailuresAndLookalikesDecodeThroughTheChatPath() throws {
        for (file, ordinal, tool, failed) in [
            ("04-head-newest-page.json", Int64(39), "read", true),
            ("05-head-exact-read.json", Int64(39), "read", true),
            ("10-broca-newest-page.json", Int64(6), "read", true),
            ("11-broca-exact-read.json", Int64(6), "read", true),
            ("06-broca-exact-ord2.json", Int64(2), "bash", false),
            ("08-head-exact-ord25.json", Int64(25), "read", false),
        ] {
            let page = try Self.page(file)
            let message = try #require(page.messages.first { $0.ordinal == ordinal })
            let call = try #require(message.toolCalls.first { $0.name == tool })
            #expect(call.isError == failed, "\(file) must reflect only its tool part's isError flag")
            let chip = ToolChipView(name: tool, call: call)
            #expect(chip.accessibilityLabel == chip.name + (failed ? ", failed" : ""))
        }
    }

    @Test func onlyBooleanTrueMarksACallAndPartsMatchByIdentity() throws {
        let flags: [(Any, Bool)] = [(true, true), (false, false), (NSNull(), false), ("true", false), (1, false), (0, false)]
        for (flag, expected) in flags {
            let raw: [String: Any] = ["messages": [[
                "ordinal": 1, "role": "assistant",
                "toolCalls": [
                    ["name": "read", "callId": "first"],
                    ["arguments": "{}", "callId": "dropped"],
                    ["name": "read", "callId": "last"],
                    ["name": "read", "isError": flag],
                    ["name": "read", "status": "error", "error": "file not found", "exitCode": 1],
                ],
                "parts": [
                    "unknown part", ["type": "reasoning", "text": "Kept reasoning."],
                    ["type": "tool", "callId": "last", "isError": flag],
                    ["type": "tool", "callId": "unrelated", "isError": true],
                    ["type": "tool", "callId": "first", "status": "error", "error": "failure"],
                ],
            ]]]
            // Round-trip through JSON so numeric 1 and Boolean true have their wire types.
            let wire = try JSONSerialization.data(withJSONObject: raw)
            let object = try #require(JSONSerialization.jsonObject(with: wire) as? [String: Any])
            let message = try #require(AgentTranscriptDecoder.decode(object).messages.first)
            #expect(message.toolCalls.map(\.index) == [0, 2, 3, 4])
            #expect(message.toolCalls.map(\.isError) == [false, expected, expected, false])
            #expect(message.reasoning == ["Kept reasoning."])
        }
    }

    private func host(_ view: UIView, width: CGFloat, height: CGFloat, style: UIUserInterfaceStyle) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(600, height))
        window.overrideUserInterfaceStyle = style
        let controller = UIViewController()
        controller.view.addSubview(view)
        window.rootViewController = controller
        window.isHidden = false
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        view.layoutIfNeeded()
        return window
    }

    @Test func failedAndNormalChipsRenderAtTheSameSizeAndRowHeight() throws {
        let normal = AgentToolCall(name: "read", argumentsJSON: #"{"filePath":"README.md"}"#,
                                   argumentsTruncated: false, outputBytes: nil, index: 0)
        var failed = normal
        failed.isError = true
        var second = normal
        second.index = 1
        let normalChip = ToolChipView(name: "read", call: normal)
        let failedChip = ToolChipView(name: "read", call: failed)
        #expect(normalChip.name == "read · README.md")
        #expect(failedChip.name == normalChip.name)
        #expect(failedChip.accessibilityLabel == "read · README.md, failed")
        #expect(normalChip.accessibilityLabel == "read · README.md")
        #expect(failedChip.intrinsicContentSize == normalChip.intrinsicContentSize)
        let errorIcon = try #require(failedChip.subviews.compactMap { $0 as? UIImageView }.first)
        #expect(errorIcon.tintColor == .systemRed)
        #expect(errorIcon.image == UIImage(systemName: "exclamationmark.circle.fill",
                                          withConfiguration: UIImage.SymbolConfiguration(pointSize: 11)))

        let flow = ToolChipFlowView()
        flow.configure(names: ["read", "read"], calls: [failed, second], onSelect: nil)
        let ordinary = ToolChipFlowView()
        ordinary.configure(names: ["read", "read"], calls: [normal, second], onSelect: nil)
        for width: CGFloat in [80, 160, 280, 500] {
            let promised = ToolChipFlowView.height(names: ["read", "read"], calls: [failed, second], width: width)
            #expect(promised == ordinary.height(for: width))
            #expect(promised == flow.height(for: width))
            let window = try host(flow, width: width, height: promised, style: .light)
            defer { window.isHidden = true }
            let realised = flow.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            // Transcript rows round the final measured height up to whole points.
            #expect(ceil(realised.height) == promised)
            let normalWindow = try host(ordinary, width: width, height: promised, style: .light)
            defer { normalWindow.isHidden = true }
            let normalSize = ordinary.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            #expect(realised.height == normalSize.height)
            #expect(flow.chips[0].bounds.height == flow.chips[1].bounds.height)
            #expect(flow.chips[0].bounds.width == flow.chips[1].bounds.width)
        }
    }

    @Test func exportsAChatWithFailedAndNormalChipsInLightAndDark() throws {
        let calls = [
            AgentToolCall(name: "read", argumentsJSON: #"{"filePath":"missing.swift"}"#,
                          argumentsTruncated: false, outputBytes: nil, index: 0, isError: true),
            AgentToolCall(name: "read", argumentsJSON: #"{"filePath":"README.md"}"#,
                          argumentsTruncated: false, outputBytes: nil, index: 1),
        ]
        let turns = [
            AgentTranscriptMessage(ordinal: 1, role: "user", text: "Check the two files.", blockSummaries: []),
            AgentTranscriptMessage(ordinal: 2, role: "assistant", text: "I read README.md, but the other call failed.",
                                   blockSummaries: ["read", "read"], toolCalls: calls),
        ]
        let entries = ChatTranscriptFixture.foldedRows(
            of: turns, values: ChatTranscriptFixture.everything)
        for (style, name): (UIUserInterfaceStyle, String) in [(.light, "light"), (.dark, "dark")] {
            let canvas = UIView()
            canvas.backgroundColor = AgentPagePalette.UIColors.paper
            let width: CGFloat = 390
            var y: CGFloat = 20
            for entry in entries {
                let height = TranscriptRowView.height(entry: entry, width: width)
                let cell = TranscriptRowCell(frame: CGRect(x: 0, y: y, width: width, height: height))
                cell.render(entry: entry) { _ in }
                canvas.addSubview(cell)
                y += height
            }
            let window = try host(canvas, width: width, height: y + 20, style: style)
            defer { window.isHidden = true }
            let renderer = UIGraphicsImageRenderer(bounds: canvas.bounds)
            var drawn = false
            let png = renderer.pngData { _ in
                drawn = canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
            }
            #expect(drawn)
            let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("failed-chip-renders")
            try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
            try png.write(to: sandbox.appendingPathComponent("\(name).png"))
            print("failed chip render: \(sandbox.appendingPathComponent("\(name).png").path)")
            let destination = URL(fileURLWithPath: "/private/tmp/failed-chip-renders")
            if (try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)) != nil {
                try png.write(to: destination.appendingPathComponent("\(name).png"))
            }
        }
    }
}
