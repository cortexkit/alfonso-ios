import Foundation

/// The words for a computer that can't be reached, where "Not answering" alone wouldn't help.
enum ComputerAbsenceWords {
    /// In place of the computer's connection state.
    static let notInAccount = String(localized: .Computers.absentFromAccount)

    static func explanation(_ absence: ComputerAbsence, computer: String) -> String? {
        switch absence {
        case .silent: nil
        case .notInAccount: String(localized: .Computers.absentRemove)
        case .accountUnreachable: String(localized: .Computers.absentAccountAway(computer: computer))
        case .closesUnanswered: String(localized: .Computers.absentMaybeUnpaired)
        }
    }
}
