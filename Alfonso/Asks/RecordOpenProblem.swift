import Foundation

/// What a page opened by an id shows when it can't show its record: the
/// computer the record lives on isn't answering, hasn't confirmed this app, or
/// no longer has it. Shared by the ask page and the approval page.
///
/// They are told apart because they ask different things of the reader. A
/// computer that isn't answering is a connection problem: the page names the
/// computer and opens the record by itself once it answers. Calling the record
/// withdrawn then would be wrong, since the computer said nothing about it. One
/// that hasn't confirmed this app says nothing about its records either, and
/// trying again doesn't change that, so the page offers no button.
enum RecordOpenProblem {
    enum Problem: Equatable {
        case unreachable(computerName: String?)
        case unconfirmed(computerName: String?)
        case gone(computerName: String?)
        /// This version of the app can't show the record.
        case notShown(computerName: String?)

        var isUnreachable: Bool {
            if case .unreachable = self { return true }
            return false
        }
    }

    enum Record { case ask, approval }

    static func unreachableTitle(_ name: String?) -> String {
        String(localized: .Asks.cantReach(computer: name))
    }

    static func unreachableDetail(_ name: String?, _ record: Record) -> String {
        switch record {
        case .ask: String(localized: .Asks.askAway(computer: name))
        case .approval: String(localized: .Asks.approvalAway(computer: name))
        }
    }

    static func unconfirmedDetail(_ record: Record) -> String {
        switch record {
        case .ask: String(localized: .Asks.askUnconfirmed)
        case .approval: String(localized: .Asks.approvalUnconfirmed)
        }
    }

    static func notShownTitle(_ record: Record) -> String {
        record == .ask ? String(localized: .Asks.askNotShown) : String(localized: .Asks.approvalNotShown)
    }

    static func notShownDetail(_ name: String?) -> String { String(localized: .Asks.answerElsewhere(computer: name)) }

    static func goneTitle(_ record: Record) -> String {
        record == .ask ? String(localized: .Asks.askGone) : String(localized: .Asks.approvalGone)
    }

    static func goneDetail(_ name: String?, _ record: Record) -> String {
        switch (record, name) {
        case let (.ask, name?): String(localized: .Asks.askGoneFrom(computer: name))
        case (.ask, nil): String(localized: .Asks.askGoneEverywhere)
        case let (.approval, name?): String(localized: .Asks.approvalGoneFrom(computer: name))
        case (.approval, nil): String(localized: .Asks.approvalGoneEverywhere)
        }
    }

    /// A computer's name for these pages: its saved name, or nil when it has
    /// none or `computer` isn't one of the paired computers.
    static func name(_ computer: Int?, in names: [String]) -> String? {
        guard let computer, names.indices.contains(computer) else { return nil }
        let name = names[computer].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
