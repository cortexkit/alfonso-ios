import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct HeldSendRenderTests {
    private static var window: UIWindow?

    private func entry(_ state: String) -> AlfonChatEntry {
        let sent = SentMessage(id: "render-held-send", text: "Could you check the release notes?")
        switch state {
        case "unsent": return .heldSend(sent, .init(.init(title: "Didn't reach Ada",
            buttons: [.init(command: .sendAgain, title: "Send again")], isStopped: true)))
        default: return .turn(AgentTranscriptMessage(ordinal: 1, role: "user", clientMessageID: sent.id, text: sent.text, blockSummaries: []))
        }
    }

    @Test(arguments: ["unsent", "delivered"])
    func bubbleRendersInLightAndDark(_ state: String) throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let entry = entry(state)
            let width: CGFloat = 390
            let height = TranscriptRowView.height(entry: entry, width: width)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 20, width: width, height: height))
            row.render(entry: entry) { _ in }
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = style
            window.frame = CGRect(x: 0, y: 0, width: width, height: height + 40)
            let controller = UIViewController()
            controller.view.backgroundColor = AgentPagePalette.UIColors.paper
            window.rootViewController = controller
            controller.view.addSubview(row)
            window.isHidden = false
            Self.window = window
            controller.view.layoutIfNeeded()
            row.layoutIfNeeded()
            row.layoutIfNeeded()
            let fitting = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(height - fitting) < 0.5)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(bounds: controller.view.bounds, format: format).image { _ in
                controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
            }
            let bytes = try #require(image.pngData())
            let name = "\(state)-\(style == .dark ? "dark" : "light").png"
            let shared = URL(fileURLWithPath: "/private/tmp/held-sends-renders", isDirectory: true)
            try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
            try bytes.write(to: shared.appendingPathComponent(name))
            print("held-send render: \(shared.appendingPathComponent(name).path)")
            window.isHidden = true
        }
    }

    @Test(arguments: [CGFloat(170), 320, 390])
    func wrappedReceiptLinesDrawAtTheirMeasuredHeightAndOnlyTapActs(_ width: CGFloat) {
        let sent = SentMessage(text: "Please check this")
        for unsent in [true] {
            let presentation = HeldSendPresentation(.init(title: "Didn't reach A very long agent name that wraps",
                buttons: [.init(command: .sendAgain, title: "Send again")], isStopped: unsent))
            let entry = AlfonChatEntry.heldSend(sent, presentation)
            let promised = TranscriptRowView.height(entry: entry, width: width)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
            var choices = 0
            row.render(entry: entry, onSelectTrouble: { _, _ in choices += 1 }, onSelectCall: { _ in })
            row.layoutIfNeeded()
            row.layoutIfNeeded()
            let actual = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(promised - actual) < 0.5)
            let descendants = descendants(row)
            let label = descendants.compactMap { $0 as? UILabel }.first { $0.text == presentation.text }
            #expect(label != nil)
            if let label {
                let textHeight = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height
                #expect(abs(ceil(textHeight) - label.bounds.height) < 1)
                #expect(label.textColor == (unsent ? .systemRed : AgentPagePalette.UIColors.inkSoft))
            }
            #expect(choices == 0)
            let button = descendants.compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "held-send-again" }
            #expect((button != nil) == unsent)
            button?.sendActions(for: .touchUpInside)
            #expect(choices == (unsent ? 1 : 0))
            #expect(entry.id == AlfonChatEntry.sent(sent).id)
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
}
