import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The person chooses the folder that a lasting yes about a file counts for. Which folders there are and what they're called is tested in
/// `alfonso-rules`; here it's whether the page draws them, and whether a tap says the right thing back.
@MainActor @Suite(.serialized)
struct ApprovalFolderChoiceTests {
    private func phone(_ story: String = "phone-with", _ change: (inout [String: Any]) -> Void = { _ in }, languages: [String] = ["en"]) throws
        -> ApprovalPageTestsHelpers.Phone {
        let file = TestFolders.fixtures.appendingPathComponent("folder-choice-v1/cards.json")
        let stories = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let get = try #require((stories[story] as? [String: Any])?["get"] as? [String: Any])
        var card = try #require((get["reply"] as? [String: Any])?["result"] as? [String: Any])
        change(&card)
        return try .init(JSONSerialization.data(withJSONObject: card), languages: languages)
    }

    private func onScreen(_ phone: ApprovalPageTestsHelpers.Phone, category: UIContentSizeCategory = .large, dark: Bool = false,
                          _ body: @MainActor (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: category == .large ? 874 : 2_400)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.traitOverrides.preferredContentSizeCategory = category
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(ApprovalCardTestHost(phone.view), in: window)
        window.layoutIfNeeded()
        try await body(window)
    }

    private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) } }

    private func parts(_ phone: ApprovalPageTestsHelpers.Phone) -> [ApprovalFolderPart] { all(ApprovalFolderPart.self, in: phone.view) }

    private func buttons(_ phone: ApprovalPageTestsHelpers.Phone) -> [String] { all(AskPageButton.self, in: phone.view).compactMap(\.accessibilityLabel) }

    private func answered(_ phone: ApprovalPageTestsHelpers.Phone) throws -> [String] {
        try phone.asked.compactMap { action in
            guard case let .answer(_, call, _, _, _, _) = action else { return nil }
            return try #require(JSONSerialization.jsonObject(with: Data(call.params.utf8)) as? [String: Any])["choiceId"] as? String
        }
    }

    @Test func aTapOnAFolderChoosesItAndTheButtonBelowAnswers() async throws {
        let phone = try phone()
        try await onScreen(phone) { window in
            let names = parts(phone).map { $0.accessibilityLabel ?? "" }
            #expect(names == ["/Users/alice", "/Users/alice/Work", "/Users/alice/Work/orchard", "/Users/alice/Work/orchard/plans", "/Users/alice/Work/orchard/plans/2027",
                              "/Users/alice/Work/orchard/plans/2027/may", "/Users/alice/Work/orchard/plans/2027/may/week-two-inventory-archive"])
            #expect(parts(phone).map(\.isEnabled) == [false, true, true, true, true, true, true], "the home folder itself is never offered")
            #expect(parts(phone).firstIndex { $0.accessibilityTraits.contains(.selected) } == 2, "the project is chosen first")
            // Once, the button of the group, and no. The six lasting answers have no buttons of their own.
            #expect(buttons(phone).count == 3, "\(buttons(phone))")

            phone.advance(1_000)
            parts(phone)[1].sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
            #expect(try answered(phone).isEmpty, "choosing a folder answers nothing")
            #expect(parts(phone).firstIndex { $0.accessibilityTraits.contains(.selected) } == 1)
            #expect(phone.words?.folderChoice?.option == "allow_scope_6")

            phone.advance(1_000)
            let title = try #require(phone.words?.folderChoice.map { ApprovalText(now: phone.now).plain($0.button) })
            let button = try #require(all(AskPageButton.self, in: phone.view).first { $0.accessibilityLabel?.hasPrefix(title) == true })
            #expect(button.accessibilityActivate())
            #expect(try answered(phone) == ["allow_scope_6"])
        }
    }

    /// A name can end with a space. It mustn't look like the folder without one.
    @Test func aSpaceAtTheEndOfAFolderShows() async throws {
        let phone = try phone("phone-with") { card in
            func spaced(_ value: Any) -> Any {
                switch value {
                case let text as String: text.replacingOccurrences(of: "/orchard", with: "/orchard ")
                case let list as [Any]: list.map(spaced)
                case let members as [String: Any]: members.mapValues(spaced)
                default: value
                }
            }
            card = card.mapValues(spaced)
        }
        try await onScreen(phone) { _ in
            let drawn = parts(phone).flatMap { all(UILabel.self, in: $0) }.compactMap(\.text)
            #expect(drawn.contains("orchard\u{2420}"), "\(drawn)")
        }
    }

    /// Whatever a yes allows and no sentence names stands on the page as it was filed.
    @Test func whatNoSentenceNamesStandsBelowTheQuestion() async throws {
        let phone = try phone("phone-with") { $0["facts"] = [[String: Any]](); var words = $0["words"] as? [String: Any]; words?["facts"] = [[String: Any]](); $0["words"] = words }
        try await onScreen(phone) { window in
            #expect(phone.words?.leftOut.paths == ["/Users/alice/Work/orchard/plans/2027/may/week-two-inventory-archive/inventory.txt"])
            let drawn = all(ApprovalLiteralText.self, in: phone.view).compactMap(\.accessibilityLabel)
            #expect(drawn.contains("/Users/alice/Work/orchard/plans/2027/may/week-two-inventory-archive/inventory.txt"), "\(drawn)")
            // The question names the file without its folders, so the path isn't something further.
            #expect(phone.words?.leftOut.heading.map { ApprovalText(now: phone.now).plain($0) } == "This request covers")
            let labels = all(UILabel.self, in: phone.view).compactMap { $0.accessibilityLabel ?? $0.text }
            #expect(labels.contains("THIS REQUEST COVERS"), "\(labels)")
            if let folder = try TestRenders.folder("approval-folders") {
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: "left-out-en-large")
            }
        }
        #expect(try self.phone().words?.leftOut.paths == [], "the question and the folder name the file")
    }

    /// The folders of a path stand from left to right in the order of the path, also when one has a Hebrew name and on Windows.
    @Test(arguments: ["phone-with", "rtl-folder", "windows-drive", "windows-share"], [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func theGroupIsDrawnInFull(story: String, category: UIContentSizeCategory) async throws {
        for (language, dark) in [("en", false), ("tr", true)] {
            let phone = try phone(story, languages: [language])
            try await onScreen(phone, category: category, dark: dark) { window in
                let cut = UIKitComparison.truncations(in: window)
                #expect(cut.isEmpty, "\(cut.map(\.text))")
                #expect(!parts(phone).flatMap { all(UILabel.self, in: $0) }.contains { $0.text?.contains("\\u{") == true }, "no name shows a code")
                #expect(parts(phone).allSatisfy { $0.superview?.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0.frame) == true })
                let frames = parts(phone).map(\.frame)
                #expect(zip(frames, frames.dropFirst()).allSatisfy { $1.minY > $0.minY || $1.minX > $0.minX }, "\(story): the folders aren't in order")
                if let folder = try TestRenders.folder("approval-folders") {
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png,
                        named: "\(story)-\(language)-\(category == .large ? "large" : "xxxl")")
                }
            }
        }
    }
}
