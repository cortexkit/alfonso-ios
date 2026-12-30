import Foundation
import SignedKit

extension AutomationReview {
    /// Nil when this computer has no review and nothing to say about the last one.
    init?(_ page: Rules.Page, on computerID: String, text: CauseText = CauseText()) {
        guard page.card != nil || page.notice != nil else { return nil }
        // The pressed button shows that a choice is on its way, so nothing around it has to move.
        let isSending = page.card?.sending != nil
        self.init(computerID: computerID, card: page.card.map { Card($0, text: text) },
                  notice: page.notice.flatMap { isSending && $0.kind == .waiting ? nil : Notice($0, text: text) })
    }
}

private extension AutomationReview.Notice {
    init(_ notice: AutomationReviewRules.Notice, text: CauseText) {
        let isCaution = switch notice.kind {
        case .waiting, .confirmed: false
        case .changed, .unknown, .notSent, .refused, .other: true
        }
        self.init(text: notice.words.string(text), isCaution: isCaution, checkAgain: notice.checkAgain.map(text.string))
    }
}

private extension AutomationReview.Card {
    init(_ card: AutomationReviewRules.Card, text: CauseText) {
        func row(_ link: AutomationReviewRules.Link) -> AutomationReview.Row? {
            link.count == 0 ? nil : .init(title: text.string(link.label), count: link.count, key: link.key)
        }
        self.init(heading: text.string(card.heading), lead: card.intro.map(text.string),
                  canGoOn: row(card.canGoOn), toCheck: row(card.reminders),
                  buttons: card.buttons.enumerated().map {
                      .init(title: text.string($1.label), key: $1.key, choice: $1.choice, isPrimary: $0 == 0, isWorking: $1.choice == card.sending)
                  },
                  canPress: card.canPress, footnote: card.advice.map(text.string), detail: card.detail.flatMap { .init($0, text: text) })
    }
}

private extension AutomationReview.Detail {
    init?(_ detail: AutomationReviewRules.Detail, text: CauseText) {
        switch detail {
        case let .canGoOn(words): self.init(part: .canGoOn, lead: text.string(words.intro), count: words.count)
        case let .reminders(list):
            self.init(part: .toCheck, lead: text.string(list.intro), reminders: list.rows.map { .init($0, text: text) },
                      incomplete: list.incomplete.map(text.string))
        case .other: return nil
        }
    }
}

private extension AutomationReview.Reminder {
    init(_ row: AutomationReviewRules.Reminder, text: CauseText) {
        // The words of the reminder itself come before the title that somebody has given it.
        self.init(agentID: row.agentID, title: row.heading.map(text.string), note: (row.note ?? row.title).map(text.string),
                  outcome: text.string(row.outcome))
    }
}

extension AutomationReview.Held {
    init(_ row: AutomationReviewRules.Row, text: CauseText = CauseText()) {
        let reason = row.causes.map { $0.string(text) }.joined(separator: " ")
        self.init(canGoOn: row.canGoOn, label: row.label.map(text.string), reason: reason.isEmpty ? nil : reason)
    }
}
