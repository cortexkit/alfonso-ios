import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// The line that says from where on another model works in a chat.
@MainActor
struct ModelNowLineTests {
    private static func step(_ message: Int, by model: String?, _ facts: [String: Any] = [:]) -> ChatListSample {
        var step = facts
        if let model { step["model"] = ["provider": "example", "model": model] }
        return .passage("Reply \(message)", message: message).with(["step": step])
    }

    private static func lines(_ samples: [ChatListSample]) -> [String] {
        ChatListRows.pieces(ChatListSample.read(samples)).compactMap {
            guard case let .modelNow(id, model) = $0.entry else { return nil }
            return "\(model) before \(id)"
        }
    }

    @Test func itStandsBeforeTheFirstEntryOfAStepWithAnotherModel() {
        let ends = Self.step(2, by: "b"), second = ChatListSample.call("bash", message: 3).with(["step": ends.content["step"] ?? [:]])
        #expect(Self.lines([Self.step(1, by: "a"), .person("Go on", message: 2), Self.step(3, by: "b"), second])
            == ["example/b before e:passage:m3#0:model"])
        // Back again is another change.
        #expect(Self.lines([Self.step(1, by: "a"), Self.step(2, by: "b"), Self.step(3, by: "a")]).count == 2)
        #expect(Self.lines([Self.step(1, by: "a"), Self.step(2, by: "a")]).isEmpty)
        let effort = Self.step(2, by: "a").with(["step": ["model": ["provider": "example", "model": "a", "variant": "high"]]])
        #expect(Self.lines([Self.step(1, by: "a"), effort]).isEmpty)
        let elsewhere = Self.step(2, by: "a").with(["step": ["model": ["provider": "another", "model": "a"]]])
        #expect(Self.lines([Self.step(1, by: "a"), elsewhere]).isEmpty)
    }

    /// Chat Views' own answer for a chat with five replies: Sonnet 5, one from before models were named, Opus 5, GPT-5.6, and one that was
    /// asked of Fable 5.1, where Opus 4.8 stood in.
    @Test func theRecordedChatHasALineBeforeEachKnownChange() throws {
        let data = try Data(contentsOf: TestFolders.fixtures.appendingPathComponent("chat-list-model-pretag/model-preview.json"))
        let entries = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["entries"] as? [[String: Any]])
        let models = ChatListRows.pieces(entries.compactMap(ChatListEntry.init)).compactMap { piece -> String? in
            if case let .modelNow(_, model) = piece.entry { model } else { nil }
        }
        #expect(models == ["openai/gpt-5.6", "anthropic/claude-fable-5-1"])
    }

    /// Chat Views' own answers for chats that the programs were recorded with, while their model was changed in the middle of a turn. Pi asked
    /// a model that refused, and went on with the one before: nothing on the screen is from the other one, so there's no line.
    @Test func aRecordedChangeInTheMiddleOfATurnHasItsLine() throws {
        let data = try Data(contentsOf: TestFolders.fixtures.appendingPathComponent("chat-list-model-reads-pretag/reads.json"))
        let chats = try #require(try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        #expect(chats.count == 12)
        let lines = try chats.compactMapValues { chat -> [String]? in
            let entries = try #require(chat["entries"] as? [[String: Any]])
            let models = ChatListRows.pieces(entries.compactMap(ChatListEntry.init)).compactMap { piece -> String? in
                if case let .modelNow(_, model) = piece.entry { model } else { nil }
            }
            return models.isEmpty ? nil : models.map { String($0.split(separator: "/").last ?? "") }
        }
        #expect(lines == [
            "real_antigravity_takes_a_picked_model_at_its_next_request": ["antigravity-gemini-4-hydrogen"],
            "real_claude_code_takes_a_picked_model_at_its_next_request": ["claude-opus-4-5"],
            "real_opencode2_takes_a_picked_model_at_its_next_request": ["wide"],
            "real_pi_takes_a_picked_model_at_its_next_request": ["probe-alt"],
            // The recording's second model stands for a thinking level.
            "real_pi_takes_another_thinking_level_at_its_next_request": ["probe-think"],
        ])
    }

    @Test func nothingIsSaidOfAStepWhoseModelNobodyKnows() {
        #expect(Self.lines([Self.step(1, by: nil), Self.step(2, by: "a")]).isEmpty)
        #expect(Self.lines([Self.step(1, by: "a"), Self.step(2, by: nil), Self.step(3, by: "b")]).isEmpty)
    }

    /// A model that answered in place of the asked one has its own note, which names both.
    @Test func aModelThatOnlyStoodInIsNoChange() {
        let fallback: [String: Any] = ["modelFallback": ["requested": "example/a", "answered": "example/b"]]
        #expect(Self.lines([Self.step(1, by: "a"), Self.step(2, by: "b", fallback), Self.step(3, by: "a")]).isEmpty)
    }

    /// The recorded chat as it stands on the screen. The line fits between the replies in every style, and is cut nowhere.
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func theRecordedChatIsDrawn(_ style: UIUserInterfaceStyle) async throws {
        let data = try Data(contentsOf: TestFolders.fixtures.appendingPathComponent("chat-list-model-pretag/model-preview.json"))
        let entries = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["entries"] as? [[String: Any]])
        var fold = ChatListFold()
        let rows = fold.update(ChatListShown(entries.compactMap(ChatListEntry.init).filter { $0.kind != .chat }), changedFrom: 0, chat: nil,
                               input: .init(table: ChatLevelsTable.load(), values: ChatTranscriptFixture.everything)).rows
        let column = UIView(), width: CGFloat = 370
        var y: CGFloat = 60
        for entry in rows {
            let height = TranscriptRowView.height(entry: entry, width: width)
            let row = TranscriptRowView(frame: CGRect(x: 16, y: y, width: width, height: height))
            row.render(entry: entry) { _ in }
            column.addSubview(row)
            y += height
        }
        let page = UIViewController(), scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        page.view.backgroundColor = PaperPalette.paper
        page.view.addSubview(column)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: max(874, y + 40))
        window.overrideUserInterfaceStyle = style
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        let lines = Set(UIKitComparison.visibleTexts(in: window).filter { $0.hasPrefix("Now ") })
        #expect(lines == ["Now GPT-5.6", "Now Claude Fable 5.1"])
        #expect(UIKitComparison.truncations(in: window).filter { $0.text.hasPrefix("Now ") }.isEmpty)
        if let folder = try TestRenders.folder("model-now") {
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png,
                                                                                  named: style == .dark ? "dark" : "light")
        }
    }

    /// Older entries are folded once and kept. The line must not depend on where that happens.
    @Test func itStaysWhereItIsWhileTheChatGrows() throws {
        let table = try #require(ChatLevelsTable.load())
        var fold = ChatListFold()
        for count in stride(from: 10, through: 200, by: 10) {
            let samples = (1...count).map { Self.step($0, by: $0 <= 90 ? "a" : "b") }
            let entries = ChatListSample.read(samples)
            let input = ChatFoldApplier.Inputs(table: table, values: ChatTranscriptFixture.everything)
            let rows = fold.update(ChatListShown(entries), changedFrom: max(0, count - 10), chat: nil, input: input).rows
            let lines = rows.indices.filter { if case .modelNow = rows[$0] { true } else { false } }
            #expect(lines.count == (count > 90 ? 1 : 0), "\(count) entries")
            if let line = lines.first { #expect(rows[line + 1].id == "e:passage:m91#0") }
        }
    }

    @Test(arguments: [402, 320], ["example/b", "example/a-model-with-a-name-that-is-much-longer-than-one-line-of-a-small-phone"])
    func theRowIsAsTallAsItsLine(width: CGFloat, model: String) throws {
        let entry = AlfonChatEntry.modelNow(id: "m2:model", model: model)
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
        row.render(entry: entry) { _ in }
        row.layoutIfNeeded()
        let drawn = row.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(promised - drawn) < 1)
        func labels(_ view: UIView) -> [UILabel] { view.subviews.flatMap { ($0 as? UILabel).map { [$0] } ?? labels($0) } }
        let words = try #require(labels(row).first { $0.accessibilityIdentifier == "transcript-model-now" })
        #expect(words.text?.hasPrefix("Now ") == true && words.text?.contains("/") == false && words.frame.width > 0)
        #expect(words.sizeThatFits(CGSize(width: words.bounds.width, height: .greatestFiniteMagnitude)).height <= words.bounds.height + 1)
    }
}
