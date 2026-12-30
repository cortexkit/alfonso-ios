import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct AnswerHistoryPageTests: AsyncPredicateTestWaits {
    private typealias Computer = AnswerHistoryComputer
    nonisolated private static let sizes: [UIContentSizeCategory] = [.large, .accessibilityExtraExtraExtraLarge]
    private static let time = Computer.servedAt
    private static let now = Date(timeIntervalSince1970: Double(time) / 1_000)
    private static let title = "Send a reminder to Waterlily"

    private final class Opened { var routes: [ScreenRoute] = [] }

    @MainActor private struct Stage {
        let window: UIWindow
        let screen: PermissionsScreen
        let history: HistoryDriver
        let opened: Opened

        func button(_ words: String) -> UIButton? { AnswerHistoryPageTests.button(words, in: window) }
        func label(_ words: String) -> UILabel? { AnswerHistoryPageTests.views(UILabel.self, in: window).first { $0.text == words } }
    }

    private static func views<V: UIView>(_ type: V.Type, in view: UIView) -> [V] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    private static func button(_ words: String, in view: UIView) -> UIButton? {
        views(UIButton.self, in: view).first { spoken($0)?.contains(words) == true }
    }

    private static func spoken(_ button: UIButton) -> String? {
        button.accessibilityAttributedLabel?.string ?? button.accessibilityLabel ?? button.title(for: .normal)
    }

    private static func window(_ category: UIContentSizeCategory, showing controller: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private static func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private static func stage(_ computers: [Computer], category: UIContentSizeCategory = .large, clock: HistoryTestClock = .init()) throws -> Stage {
        let fleet = PermissionsFleetContext()
        fleet.publish(["cedar": .init(name: "Cedar", computerID: "studio", creature: UIImage(systemName: "hare"))])
        let history = HistoryFixture.driver(computers, clock: clock), opened = Opened()
        let screen = PermissionsScreen(driver: PermissionDriver(computers: [], hands: PretendPermissions()), fleet: fleet,
                                       sceneState: .foregroundInactive, navigator: .init(open: { opened.routes.append($0) }, close: {}),
                                       clock: .init(now: { now }), history: history)
        history.tell(.fonsos(fonsos: [.init(id: "cedar", name: "Cedar", on: "studio")]))
        history.tell(.ownDevice(id: "this-phone"))
        let window = try window(category, showing: screen)
        return Stage(window: window, screen: screen, history: history, opened: opened)
    }

    @Test(arguments: Self.sizes)
    func theTimelineAndItsFiltersFit(_ category: UIContentSizeCategory) async throws {
        let phone = ["answeredBy": ["kind": "person", "device": "this-phone"]]
        let studio = Computer("studio", [Computer.entry("one", at: Self.time, title: Self.title, extra: phone)])
        let stage = try Self.stage([studio], category: category)
        defer { Self.close(stage.window) }
        stage.screen.choose(.history)
        try #require(await eventually { stage.button(Self.title) != nil })
        stage.window.layoutIfNeeded()
        #expect(stage.button("Answered by")?.accessibilityAttributedValue?.string == "You")
        #expect(stage.button("Fonso")?.accessibilityAttributedValue?.string == "All Fonsos")
        let row = try #require(stage.button(Self.title))
        let title = try #require(Self.views(UILabel.self, in: row).first { $0.text == Self.title })
        let time = HistoryTime.row(Self.time, language: "en").text
        let clock = try #require(Self.views(UILabel.self, in: row).first { $0.text == time })
        let words = title.convert(title.bounds, to: row), moment = clock.convert(clock.bounds, to: row)
        #expect(row.bounds.contains(words) && row.bounds.contains(moment))
        #expect(category.isAccessibilityCategory ? moment.minY >= words.maxY : moment.minX >= words.maxX)
        #expect(UIKitComparison.truncations(in: stage.window).filter { cut in !PermissionsScreen.Part.allCases.contains { $0.title == cut.text } }.isEmpty)
        row.sendActions(for: .touchUpInside)
        guard case let .answeredRequest(route)? = stage.opened.routes.first else { Issue.record("no answer opened"); return }
        #expect(route.key == stage.history.page()?.rows.first?.key)
        #expect(await studio.questions.count == 1)
    }

    @Test func emptyAndFilteredHistorySayDifferentThingsAndTheFilterCanBeReset() async throws {
        let stage = try Self.stage([Computer("studio", [])])
        defer { Self.close(stage.window) }
        let says = PermissionSays(now: Self.now)
        stage.screen.choose(.history)
        try #require(await eventually { stage.history.page()?.isReading == false })
        let first = try #require(stage.history.page()?.empty)
        try #require(await eventually { stage.label(says(first.words).text) != nil })
        #expect(first.reset == nil)
        stage.history.choose(fonso: "cedar")
        try #require(await eventually { stage.history.page()?.empty?.reset != nil })
        let filtered = try #require(stage.history.page()?.empty)
        let reset = try #require(filtered.reset)
        #expect(first.words != filtered.words)
        try #require(await eventually { stage.label(says(filtered.words).text) != nil })
        let button = try #require(stage.button(says(reset).text))
        button.sendActions(for: .touchUpInside)
        try #require(await eventually { stage.history.page()?.selectedFonso == nil && stage.history.page()?.by == .everybody })
    }

    @Test func anUnreadHistoryIsNotShownAsEmpty() async throws {
        let studio = Computer("studio", [])
        await studio.setOffline(true)
        let stage = try Self.stage([studio])
        defer { Self.close(stage.window) }
        stage.screen.choose(.history)
        try #require(await eventually { stage.history.page()?.notes.isEmpty == false && stage.history.page()?.isReading == false })
        let note = try #require(stage.history.page()?.notes.first)
        let words = PermissionSays(now: Self.now)(note.title).text
        #expect(words.contains("Studio"))
        try #require(await eventually { stage.label(words) != nil })
    }

    @Test func withoutAnOfferingComputerTheHistoryTabDisappearsWithoutReading() async throws {
        let old = Computer("orchard", [], offers: false)
        let stage = try Self.stage([old])
        defer { Self.close(stage.window) }
        stage.history.follow([PermissionsComputer(id: "orchard", name: "Orchard", client: old)], fingerprint: { nil })
        try #require(await eventually { !stage.history.isOffered && stage.button("History") == nil })
        #expect(await old.questions.isEmpty)
    }

    @Test func lateRowsKeepTheFirstVisibleAnswerAtItsPlace() async throws {
        let gate = SecretTestGate(), clock = HistoryTestClock()
        let home = Computer("orchard", (0..<40).map { Computer.entry("\($0)", at: Self.time - Int64($0) * 1_000, title: "Orchard \($0).") })
        let studio = Computer("studio", (0..<4).map { Computer.entry("\($0)", at: Self.time - Int64($0) * 1_000 - 500, title: "Studio \($0).") })
        await studio.hold(on: gate)
        let stage = try Self.stage([home, studio], clock: clock)
        defer { Self.close(stage.window) }
        stage.screen.choose(.history)
        await gate.waitUntilEntered()
        clock.advance(5_001)
        try #require(await eventually { stage.button("Orchard 0.") != nil })
        let scroll = stage.screen.scroll
        scroll.contentOffset.y = 900
        stage.window.layoutIfNeeded()
        let rows = Self.views(UIButton.self, in: scroll).filter { Self.spoken($0)?.hasPrefix("Orchard ") == true }
        let read = try #require(rows.sorted { $0.convert($0.bounds, to: scroll).minY < $1.convert($1.bounds, to: scroll).minY }
            .first { $0.convert($0.bounds, to: scroll).maxY > scroll.contentOffset.y })
        let words = try #require(Self.spoken(read))
        let top = read.convert(read.bounds, to: stage.window).minY
        await gate.release()
        try #require(await eventually { stage.history.page()?.rows.count == 44 && scroll.contentOffset.y != 900 })
        stage.window.layoutIfNeeded()
        let after = try #require(stage.button(words))
        #expect(abs(after.convert(after.bounds, to: stage.window).minY - top) < 1)
    }

    @Test(arguments: Self.sizes)
    func theOpenedAnswerFitsLongTitleAndKeepsFiledTextSelectable(_ category: UIContentSizeCategory) async throws {
        let title = "Send a newsletter to the community garden before next month's first meeting"
        let command = "inspect " + String(repeating: "/garden/weekend-notes", count: 6) + "\nprint\u{200B} summary"
        let entry = Computer.entry("long", at: Self.time, title: title, answer: "Allowed for this run", extra: [
            "choice": ["id": "allow_run", "label": "Allow for this run", "answer": "Allowed for this run", "effect": "grant", "standing": true] as [String: any Sendable],
            "answeredBy": ["kind": "person", "device": "this-phone", "verified": true] as [String: any Sendable],
            "facts": [["label": "Command", "value": command, "code": true] as [String: any Sendable]],
            "picked": ["Orchard", "Waterlily"],
        ])
        let stage = try Self.stage([Computer("studio", [entry])])
        defer { Self.close(stage.window) }
        stage.screen.choose(.history)
        try #require(await eventually { stage.button(title) != nil })
        try #require(stage.button(title)).sendActions(for: .touchUpInside)
        guard case let .answeredRequest(route)? = stage.opened.routes.first else { Issue.record("no answer opened"); return }
        let page = AnsweredRequestPage(route: route, driver: stage.history,
                                       navigator: .init(open: { stage.opened.routes.append($0) }, close: {}), creature: { _ in nil })
        let window = try Self.window(category, showing: page)
        defer { Self.close(window) }
        let labels = Self.views(UILabel.self, in: window)
        let request = try #require(labels.first { $0.text == title })
        #expect(request.numberOfLines == 0)
        #expect(UIKitComparison.truncations(in: window).isEmpty)
        let values = Self.views(UITextView.self, in: window)
        let code = try #require(values.first { $0.text.hasPrefix("inspect ") })
        let marker = "\\u200b"
        #expect(code.text == command.replacingOccurrences(of: "\u{200B}", with: marker))
        #expect(code.isSelectable && !code.isScrollEnabled)
        let font = code.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        #expect(font?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true)
        let spoken = try #require(code.accessibilityAttributedLabel)
        #expect(spoken.attribute(.accessibilitySpeechLanguage, at: 0, effectiveRange: nil) as? String == "en")
        #expect(values.contains { $0.text == "Allowed for this run\nOrchard\nWaterlily" })
        #expect(values.contains { $0.text == HistoryTime.answer(Self.time, language: "en").text })
        let answer = try #require(stage.history.answer())
        #expect(answer.verified != nil)
        let link = try #require(answer.permissions.first)
        let label = PermissionSays(now: Self.now)(link.words).text
        try #require(Self.button(label, in: window)).sendActions(for: .touchUpInside)
        #expect(stage.opened.routes.last == .permissions(.holder(.fonso(id: "cedar"))))
    }

    @Test func aFiledLookalikeIsUnderlinedWithoutChangingTheTextToCopy() throws {
        let data = Data(#"{"parts":[{"words":{"text":"app "}},{"lookalike":{"text":"а"}},{"code":{"text":"\\u200b"}}]}"#.utf8)
        let paragraph = try JSONDecoder().decode(HistoryRules.Paragraph.self, from: data)
        let layout = AnswerHistoryLayout(width: 350, category: .large, says: PermissionSays(now: Self.now))
        let text = try #require(layout.prompt([paragraph], instead: nil).make() as? UITextView)
        #expect(text.text == #"app а\u200b"# && text.isSelectable)
        let plain = text.attributedText.attribute(.underlineStyle, at: 0, effectiveRange: nil)
        let lookalike = text.attributedText.attribute(.underlineStyle, at: 4, effectiveRange: nil) as? Int
        let code = text.attributedText.attribute(.font, at: 5, effectiveRange: nil) as? UIFont
        #expect(plain == nil && lookalike == NSUnderlineStyle.single.rawValue)
        #expect(code?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true)
    }
}
