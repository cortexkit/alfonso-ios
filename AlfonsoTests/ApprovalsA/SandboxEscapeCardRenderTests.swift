import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct SandboxEscapeCardRenderTests {
    typealias F = SandboxEscapeSamples

    @Test func codeUsesALeftToRightOverrideAndUnderlinesNonASCII() throws {
        let raw = "א > ב https://exаmple.test ‘x’"
        let tokens = raw.map { SandboxEscapeCard.CodeText.Token(text: String($0), style: $0.isASCII ? .plain : .underline) }
        let view = SandboxEscapeCodeText(text: .init(tokens: tokens))
        _ = view.sizeThatFits(.init(width: 402, height: CGFloat.greatestFiniteMagnitude))
        let source = try #require(view.attributedText)
        #expect(source.string == raw)
        let paragraph = try #require(source.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.baseWritingDirection == .leftToRight)
        let writing = try #require(source.attribute(.writingDirection, at: 0, effectiveRange: nil) as? [NSNumber])
        #expect(writing == [NSNumber(value: NSWritingDirectionFormatType.override.rawValue)])
        for scalar in ["א", "ב", "а", "‘", "’"] {
            let index = (raw as NSString).range(of: scalar).location
            #expect(source.attribute(.underlineStyle, at: index, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        }
    }

    @Test func aNonfiniteWidthNeverReachesNativeLayout() {
        for width in [CGFloat.infinity, .nan] {
            #expect(SandboxEscapeCodeText.proposedSize(width: width) { _ in
                Issue.record("A non-finite width reached native measurement")
                return 0
            } == nil)
        }
    }

    @Test func thePageSaysInItsOwnWordsWhereTheCommandRuns() async throws {
        let client = ScriptedConsentClient()
        await client.setGet(try F.reply("phone-get"))
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        #expect(record.prompt == "Runs outside the “Standard” sandbox, with full access to your logins and files.")

        let (window, _, restore) = try await present(record: record)
        defer { restore() }
        #expect(UIKitComparison.accessibility(in: window).contains { $0.label == "Runs outside the sandbox, with full access to your logins and files." })
    }

    /// What the computer has to say about a command stands between the command and its folder: that Code Tools couldn't read all of it, or
    /// that only one program in it runs outside.
    @Test(arguments: [
        ("sandbox-escape-v1/partly-read", "End", "AFT couldn't read every part of this command, so it may use files that aren't shown here."),
        ("sandbox-escape-v1/command-note", "s3", "Only this program runs outside the sandbox. The rest of the command stays inside."),
    ])
    func aSentenceAboutTheCommandStandsRightUnderIt(_ file: String, inTheLastLine: String, sentence: String) async throws {
        let sample = TestFolders.fixtures.appendingPathComponent("\(file).json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sample)) as? [String: [String: Any]])
        let client = ScriptedConsentClient()
        await client.setGet(try F.decode(#require(cases["phone-get"])))
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let (window, _, restore) = try await present(record: record)
        defer { restore() }
        let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
        let note = try #require(labels.firstIndex(of: sentence))
        let command = try #require(labels.lastIndex { $0.contains(inTheLastLine) })
        let folder = try #require(labels.firstIndex { $0.hasPrefix(SandboxEscapeCard.folderLabel) })
        #expect(command < note && note < folder)
    }

    @Test func voiceOverReadsFolderAndShellBeforeRunOnce() async throws {
        for marked in [false, true] {
            var wire = try F.pending()
            if marked {
                var body = try #require(wire["sandboxEscape"] as? [String: Any])
                body["cwd"] = "/example/orchard\u{202E}"
                body["shell"] = "/example/bin/\u{200B}sh"
                wire["sandboxEscape"] = body
            }
            let record = try ElicitationRecord(wire: wire)
            let (window, _, restore) = try await present(record: record)
            defer { restore() }

            let values = textViews(in: window).suffix(2)
            #expect(values.count == 2 && values.allSatisfy(\.isAccessibilityElement))
            let elements = UIKitComparison.accessibility(in: window)
            let folder = try #require(elements.firstIndex { $0.label == "Folder" })
            let shell = try #require(elements.firstIndex { $0.label == "Shell" })
            try #require(folder + 1 < shell && shell + 1 < elements.count)
            #expect(elements[folder + 1].value == (marked ? "/example/orchard\\u202e" : "/example/orchard"))
            #expect(elements[shell + 1].value == (marked ? "/example/bin/\\u200bsh" : "/example/bin/sh"))
            if !marked {
                let run = try #require(elements.firstIndex { $0.label?.hasPrefix(runOnceLabel) == true })
                #expect(shell + 1 < run)
            }
        }
    }

    @Test func wrapAtARealSpaceDoesNotLoseItsColumn() async throws {
        let width = SandboxEscapeCodeText.columnWidth * 4 + 0.01
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 200)
        let controller = UIViewController()
        var y: CGFloat = 0
        for (raw, rowWidth, allowsTab) in [("abc de", width, false), ("abcd e", width, false), ("x\\ ", width, false),
             ("abc\tz", width * 4, true), ("abc\u{FE0F}z", SandboxEscapeCodeText.columnWidth * 10 + 0.01, false)] {
            let tokens = raw.unicodeScalars.map { scalar -> SandboxEscapeCard.CodeText.Token in
                switch scalar {
                case " ": .init(text: " ", style: .space)
                case "\t" where allowsTab: .init(text: "\t", style: .tab)
                case "\u{FE0F}": .init(text: "⟨U+FE0F⟩", style: .marker)
                default: .init(text: String(scalar), style: .plain)
                }
            }
            let view = SandboxEscapeCodeText(text: .init(tokens: tokens))
            let size = view.sizeThatFits(CGSize(width: rowWidth, height: .greatestFiniteMagnitude))
            view.frame = CGRect(origin: CGPoint(x: 0, y: y), size: size)
            controller.view.addSubview(view)
            y += size.height
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))
        window.layoutIfNeeded()
        let views = textViews(in: window)
        #expect(views.map(\.text) == ["abc·\nde", "abcd\n·e", "x\\·", "abc→    z", "abc\n⟨U+FE0F⟩z"])
        let first = try #require(views.first)
        #expect(first.bounds.height >= SandboxEscapeCodeText.font.lineHeight * 2)
    }

    private var runOnceLabel: String { "Run once" }

    private func present(record: ElicitationRecord) async throws
        -> (UIWindow, ApprovalPageView, () -> Void) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let phone = try ApprovalPageTestsHelpers.Phone(record, at: F.nowMs)
        try await AppearanceProbe().show(ApprovalCardTestHost(phone.view), in: window)
        window.layoutIfNeeded()
        return (phone.view.window ?? window, phone.view, {
            withExtendedLifetime(phone) { window.isHidden = true; previous?.makeKey() }
        })
    }

    private func textViews(in view: UIView) -> [UITextView] {
        if let text = view as? SandboxEscapeCodeText { return [text] }
        return view.subviews.flatMap { textViews(in: $0) }
    }
}
