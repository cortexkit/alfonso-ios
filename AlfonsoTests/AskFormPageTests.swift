import Foundation
import Testing

/// Pins the branches that give a form its controls, draft and recorded answers.
struct AskFormPageTests {
    /// The file's text with every run of whitespace made one space, so a scan
    /// matches the code whatever its indentation.
    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return squashed(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8))
    }

    private static func squashed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// An open form takes the place of the options and the free-text answer:
    /// a typed answer to a form would be refused.
    @Test func anOpenFormReplacesTheOptionsAndTheTypedAnswer() throws {
        let page = try Self.source("Alfonso/Asks/AskDetailContent.swift")
        #expect(page.contains(Self.squashed("""
            if AskForm.isForm(ask) {
                sections.append((.form, formSection(ask)))
            } else {
                if let options = ask.options, !options.isEmpty { sections.append((.options, optionsSection(options, ask: ask))) }
                sections.append((.freeText, freeTextSection(ask)))
            }
            """)))
    }

    /// The draft follows the record on screen: started when the page shows the
    /// form, and moved onto a new round or revision as polls bring one.
    @Test func theDraftFollowsTheRecordOnScreen() throws {
        let page = try Self.source("Alfonso/Asks/AskDetailView.swift")
        #expect(page.contains("model.syncFormDraft(with: current) model.dropSentDraft(for: current) refreshContent()"))
        #expect(page.contains("if next.record != input?.record { model.syncFormDraft(with: next.record)"))
        #expect(page.contains("clearClarification(sent: model.dropSentDraft(for: current)) refreshContent()"))
    }

    /// A settled form lists each question's recorded answer instead of the
    /// summary text prefrontal writes for the agent.
    @Test func aSettledFormListsItsAnswersByQuestion() throws {
        let page = try Self.source("Alfonso/Asks/AskDetailContent.swift")
        #expect(page.contains(Self.squashed("""
            let rounds = AskDetailView.outcomeFormRounds(ask)
            if !rounds.isEmpty {
                children.append(AskFormAnswerList(rounds: rounds, project: project, mentions: mentions, linkScope: linkScope,
                                                  ownAnswer: recipient == nil ? String(localized: .Asks.ownWordsAnswer) : String(localized: .Asks.ownAnswerHeading)))
            } else if let label = AskDetailView.outcomeNoteLabel(ask), let answer = ask.answer {
            """)))
    }
}
