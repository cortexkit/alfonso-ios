import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ChatDetailSheetRenderTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/ChatDetailSheet")
    private static let canonicalSizes = ["402x874", "820x1180", "1180x820"]

    @Test func chatDetailAccessibilityAndRenderMatrix() async throws {
        let env = ProcessInfo.processInfo.environment
        let recording = env["ALFONSO_RECORD_CHAT_DETAIL"] == "1"
        let pictures = env["MOCK_RENDER_DIR"].map { UIKitComparison.ReviewArtifacts(folder: URL(fileURLWithPath: $0)) }
        for style in [UIUserInterfaceStyle.light, .dark] {
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                try await render(style: style, category: category, recording: recording, pictures: pictures)
            }
        }
    }

    private func render(style: UIUserInterfaceStyle, category: UIContentSizeCategory, recording: Bool,
                        pictures: UIKitComparison.ReviewArtifacts?) async throws {
        let fixture = try ChatDetailSheetFixture(style: style, category: category)
        defer { fixture.tearDown() }
        let geometry = "\(Int(fixture.window.bounds.width))x\(Int(fixture.window.bounds.height))"
        let theme = style == .light ? "light" : "dark"
        let size = category.isAccessibilityCategory ? "-axxxl" : ""
        let stem = "\(geometry)-\(theme)\(size)"
        let sheet = try await fixture.open()
        #expect(sheet.traitCollection.preferredContentSizeCategory == category)
        checkWholeWords("\(stem)-summary", in: sheet.view)
        try capture("\(stem)-summary", fixture: fixture, recording: recording, pictures: pictures)

        try await fixture.tap("level.work", in: sheet)
        try await fixture.expand(sheet)
        let scroll = try fixture.scroll(in: sheet)
        scroll.setContentOffset(.zero, animated: false)
        checkWholeWords("\(stem)-advanced", in: sheet.view)
        if geometry == "402x874" && category == .large {
            try checkDefaultKindLayout(fixture: fixture, sheet: sheet)
        } else if category.isAccessibilityCategory {
            let eye = try fixture.control("kind.thinking.show", in: sheet)
            let group = try fixture.control("kind.thinking.group", in: sheet)
            let eyeFrame = eye.convert(eye.bounds, to: sheet.view)
            let switchFrame = group.convert(group.bounds, to: sheet.view)
            #expect(switchFrame.minY >= eyeFrame.maxY)
            #expect(switchFrame.width > 48)
        }
        try capture("\(stem)-advanced", fixture: fixture, recording: recording, pictures: pictures)

        // Check the whole form, not just the first and last accessibility reference.
        let end = max(0, scroll.contentSize.height - scroll.bounds.height)
        let stride = max(1, floor(scroll.bounds.height * 0.75))
        var page = 1
        for offset in Swift.stride(from: stride, to: end, by: stride) {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            fixture.window.layoutIfNeeded()
            checkTruncation("\(stem)-advanced-\(page)", window: fixture.window)
            if let pictures {
                try pictures.writeReferencePNG(UIKitComparison.capture(fixture.window).png, named: "\(stem)-advanced-\(page)")
            }
            page += 1
        }
        scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
        try capture("\(stem)-switches", fixture: fixture, recording: recording, pictures: pictures)
        if style == .light && category == .large {
            try await fixture.tap("time", in: sheet)
            try await fixture.collapse(sheet)
            scroll.setContentOffset(.zero, animated: false)
            try capture("\(stem)-changed", fixture: fixture, recording: recording, pictures: pictures)
        }
        try await fixture.escape(sheet)
    }

    private func capture(_ name: String, fixture: ChatDetailSheetFixture, recording: Bool,
                         pictures: UIKitComparison.ReviewArtifacts?) throws {
        let window = fixture.window
        window.layoutIfNeeded()
        let canonical = Self.canonicalSizes.contains { name.hasPrefix("\($0)-") }
        let accessibility = UIKitComparison.accessibility(in: window)
        try #require(accessibility.contains { $0.accessibilityIdentifier == "chat-detail.title" }, "\(name): missing sheet title")
        #expect(!accessibility.contains { $0.label == "Close" }, "\(name): the sheet has no Close button")
        if recording || pictures != nil {
            let capture = try UIKitComparison.capture(window)
            try pictures?.writeReferencePNG(capture.png, named: name)
            if recording && canonical { try capture.writeAccessibility(to: Self.references, named: name) }
        }
        if canonical && !recording {
            let differences = try UIKitComparison.compare(window, referenceIn: Self.references, named: name)
            #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
        } else {
            checkTruncation(name, window: window)
        }
    }

    private func checkTruncation(_ name: String, window: UIWindow) {
        let issues = UIKitComparison.truncations(in: window)
        #expect(issues.isEmpty, "\(name): \(issues.map(\.description).joined(separator: "; "))")
    }

    private func checkDefaultKindLayout(fixture: ChatDetailSheetFixture, sheet: ChatDetailSheet) throws {
        let rows = ["reads", "arrivals", "rides"]
        for id in rows {
            let eye = try fixture.control("kind.\(id).show", in: sheet)
            let label = try #require(eye.superview?.subviews.compactMap { $0 as? UILabel }.first)
            let font = try #require(label.font)
            let ink = try #require(label.text) as NSString
            #expect(ink.size(withAttributes: [.font: font]).width <= label.bounds.width + 1, "\(ink) should fit on one line")
        }
        let group = try fixture.control("kind.thinking.group", in: sheet)
        let frame = group.convert(group.bounds, to: sheet.view)
        #expect(abs(frame.width - 48) < 1)
        #expect(abs(frame.height - 21) < 1)
        let first = try fixture.control("kind.thinking.show", in: sheet)
        let second = try fixture.control("kind.commentary.show", in: sheet)
        let stride = second.convert(.zero, to: sheet.view).y - first.convert(.zero, to: sheet.view).y
        #expect(abs(stride - 43) < 1)
    }

    // UILabel can wrap a too-wide word without registering it as clipped text.
    private func checkWholeWords(_ name: String, in view: UIView) {
        guard !view.isHidden else { return }
        if let label = view as? UILabel, let text = label.text, !text.isEmpty, label.bounds.width > 0 {
            let styled = label.attributedText ?? NSAttributedString(string: text, attributes: [.font: label.font as Any])
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { word, range, _, _ in
                let width = styled.attributedSubstring(from: NSRange(range, in: text)).size().width
                #expect(width <= label.bounds.width + 1, "\(name): \(word ?? text) is wider than its drawn label")
            }
        }
        for child in view.subviews { checkWholeWords(name, in: child) }
    }
}
