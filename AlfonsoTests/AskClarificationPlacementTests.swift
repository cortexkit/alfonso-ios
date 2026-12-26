import Foundation
import Testing

/// On the ask page, the questions already asked about an ask sit directly
/// above the box that asks the agent another one, after the answer controls,
/// so the conversation and the place to continue it read as one. The order
/// lives in the page's SwiftUI body, which no unit test renders, so the
/// body's source is checked, after the check is shown to catch the thread
/// above the outcome, where it used to be, and the thread below the box.
struct AskClarificationPlacementTests {
    /// The sections the page's body places, in the order they first appear
    /// between the body's opening line and its first scroll modifier.
    static func sectionOrder(_ source: String) -> [String]? {
        guard let start = source.range(of: "func makeRows("),
              let end = source.range(of: "return UI.rows(", range: start.upperBound..<source.endIndex)
        else { return nil }
        let body = source[start.upperBound..<end.lowerBound]
        let sections = [
            "AskOpeningSections", "attachmentsSection", "outcomeSection", "optionsSection",
            "freeTextSection", "clarificationThreadSection", "clarificationComposerSection",
            "dismissSection",
        ]
        return sections
            .compactMap { name in body.range(of: name).map { (name, $0.lowerBound) } }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// Whether the thread comes after the free-text answer and right before
    /// the box that asks another question.
    static func threadSitsAboveTheBox(_ source: String) -> Bool {
        guard let order = sectionOrder(source),
              let thread = order.firstIndex(of: "clarificationThreadSection"),
              let box = order.firstIndex(of: "clarificationComposerSection"),
              let freeText = order.firstIndex(of: "freeTextSection")
        else { return false }
        return thread > freeText && thread + 1 == box
    }

    private static func body(_ sections: String) -> String {
        "func makeRows() {\n" + sections + "\n    return UI.rows(sections, gap: 22)\n}"
    }

    @Test func theCheckTellsTheOrdersApart() {
        let placed = Self.body("""
            AskOpeningSections(ask: current)
            outcomeSection
            if answerable { optionsSection; freeTextSection }
            if Self.hasClarificationThread(current) { clarificationThreadSection }
            if answerable { clarificationComposerSection; dismissSection }
            """)
        #expect(Self.threadSitsAboveTheBox(placed))

        let aboveTheOutcome = Self.body("""
            AskOpeningSections(ask: current)
            if Self.hasClarificationThread(current) { clarificationThreadSection }
            outcomeSection
            if answerable { optionsSection; freeTextSection; clarificationComposerSection; dismissSection }
            """)
        #expect(!Self.threadSitsAboveTheBox(aboveTheOutcome), "the check passes the thread above the outcome")

        let belowTheBox = Self.body("""
            AskOpeningSections(ask: current)
            outcomeSection
            if answerable { optionsSection; freeTextSection; clarificationComposerSection }
            if Self.hasClarificationThread(current) { clarificationThreadSection }
            if answerable { dismissSection }
            """)
        #expect(!Self.threadSitsAboveTheBox(belowTheBox), "the check passes the thread below the box")
    }

    @Test func theAskPageSetsTheThreadAboveTheBox() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Asks/AskDetailContent.swift"), encoding: .utf8)
        let order = try #require(Self.sectionOrder(source), "the scan didn't find the ask page's body")
        #expect(order.contains("AskOpeningSections"), "the scan didn't reach the ask page's sections")
        #expect(Self.threadSitsAboveTheBox(source), """
            the clarification thread isn't directly above the box that asks another question: \(order)
            """)
    }
}
