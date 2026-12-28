import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// The sheet that asks from when another model counts, with the words of the shared rules. A run with `TEST_RUNNER_MOCK_RENDER_DIR` keeps
/// the pictures.
@MainActor @Suite(.serialized)
struct ModelChangeSheetTests {
    typealias Samples = ModelChangeSamples

    enum Moment: String, CaseIterable {
        case costs, reading, limit, unknown, ended, waiting, failed

        /// What the rules say at this moment, reached the way a person does.
        @MainActor func sheet(languages: [String] = ["en"]) throws -> ModelChoosing.Sheet {
            let rules = ModelChoosing()
            let facts = Samples.facts(self == .limit ? Samples.limited : Samples.running, languages: languages)
            func reads(_ turn: ModelChoosing.Turn?) throws -> UInt64 {
                guard case let .read(id)? = turn?.does else { throw CocoaError(.featureUnsupported) }
                return id
            }
            func answer(_ id: UInt64) throws -> ModelChoosing.Turn? {
                rules.handle(.costs(id: id, answer: .answer(body: try Samples.costs())))
            }
            switch self {
            case .waiting, .failed:
                let failed: [String: any Sendable]? = self == .failed ? ["atMs": 1_798_420_000_000, "causes": [[String: any Sendable]]()] : nil
                let change = try #require(WaitingModelChange(Samples.change(failed: failed)))
                return try #require(try answer(reads(rules.handle(.waiting(change: change.raw, facts: facts))))?.sheet)
            default:
                let id = try reads(rules.handle(.pick(facts: facts)))
                switch self {
                case .reading: return try #require(rules.handle(.slow)?.sheet)
                case .unknown: return try #require(rules.handle(.costs(id: id, answer: .lost))?.sheet)
                case .ended:
                    _ = try answer(id)
                    return try #require(rules.handle(.facts(facts: Samples.facts(.none, languages: languages)))?.sheet)
                default: return try #require(try answer(id)?.sheet)
                }
            }
        }
    }

    private func buttons(_ sheet: ModelChangeSheet) -> [PaperButton] { all(sheet.view) }
    private func all<V: UIView>(_ view: UIView) -> [V] { view.subviews.flatMap { (($0 as? V).map { [$0] } ?? []) + all($0) } }

    @Test(arguments: Moment.allCases, [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func everyMomentIsDrawnInFull(_ moment: Moment, category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("model-change")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (style, language) in [(UIUserInterfaceStyle.light, "en"), (.dark, "en"), (.light, "de")] {
            let content = try moment.sheet(languages: [language])
            let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            defer { window.isHidden = true; previous?.makeKey() }
            let sheet = ModelChangeSheet(content) { _ in }
            try await AppearanceProbe().show(sheet, in: window)
            for label in all(sheet.view) as [UILabel] where !label.isHidden && label.text?.isEmpty == false {
                let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                #expect(needed.height <= label.bounds.height + 1, "\(moment): \(label.text ?? "")")
            }
            let shown = buttons(sheet)
            #expect(shown.map(\.title) == content.buttons.map { CauseText().string($0.title) } && content.wayOut != nil)
            #expect(shown.count { $0.style.kind == .primary } == ([.waiting, .failed].contains(moment) ? 0 : 1))
            #expect(zip(shown, shown.dropFirst()).allSatisfy { $0.frame.maxY < $1.frame.minY })
            if let folder {
                let name = "\(moment.rawValue)-\(language)-\(style == .light ? "light" : "dark")-\(category == .large ? "normal" : "largest")"
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
            }
        }
    }

    /// The costs arrive while a finger may be on a button: what stays is the same button, and "Apply now" comes above it.
    @Test func theCostsArriveWithoutTakingAButtonAway() throws {
        var pressed: [ModelChoosing.Button.ID] = []
        let sheet = ModelChangeSheet(try Moment.reading.sheet()) { pressed.append($0) }
        sheet.loadViewIfNeeded()
        sheet.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        sheet.view.layoutIfNeeded()
        let end = try #require(buttons(sheet).first { $0.title == "Apply at the end of the turn" })
        sheet.show(try Moment.costs.sheet())
        sheet.view.layoutIfNeeded()
        let shown = buttons(sheet)
        #expect(shown.contains { $0 === end } && shown.count == 3)
        #expect(shown.first { $0.title == "Apply now" }.map { $0.frame.maxY < end.frame.minY } == true)
        end.sendActions(for: .touchUpInside)
        #expect(pressed == [.afterTurn])
        // The turn has ended meanwhile, so its two moments are gone.
        sheet.show(try Moment.ended.sheet())
        #expect(buttons(sheet).map(\.title).sorted() == ["Cancel", "Change to GPT-5.6"])
        #expect(sheet.accessibilityPerformEscape() && pressed.last == .cancel)
    }

    @Test func aButtonSaysItsNoteToo() {
        let button = PaperButton("Apply now") {}
        let alone = button.measuredSize(width: 300, category: .large)
        button.note = "The turn goes on at once with GPT-5.6"
        #expect(button.accessibilityLabel == "Apply now, The turn goes on at once with GPT-5.6")
        #expect(button.measuredSize(width: 300, category: .large).height > alone.height)
        button.note = nil
        #expect(button.accessibilityLabel == "Apply now" && button.measuredSize(width: 300, category: .large) == alone)
    }
}
