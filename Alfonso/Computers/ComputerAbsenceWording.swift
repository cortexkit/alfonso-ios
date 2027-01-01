import Foundation
import SignedKit

/// The words for a computer that can't be reached, where "Not answering" alone wouldn't help.
enum ComputerAbsenceWords {
    /// In place of the computer's connection state.
    static let notInAccount = String(localized: .Computers.absentFromAccount)

    /// In place of the computer's connection state. The words come from the page on which it was added.
    static var awaitsContinue: String {
        AddPage.pressContinueThere(languages: Bundle.main.preferredLocalizations).map { CauseText().string($0) } ?? String(localized: .Computers.foldersChecking)
    }

    static func explanation(_ absence: ComputerAbsence, computer: String) -> String? {
        switch absence {
        case .silent, .awaitsContinue: nil
        case .notInAccount: String(localized: .Computers.absentRemove)
        case .accountUnreachable: String(localized: .Computers.absentAccountAway(computer: computer))
        case .closesUnanswered: String(localized: .Computers.absentMaybeUnpaired)
        }
    }
}
