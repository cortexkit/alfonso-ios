import UIKit

@MainActor enum ElicitationUnverifiedLine {
    static let message = String(localized: .Elicitations.approvalUnverified)

    static func view(_ record: ElicitationRecord) -> UIView? {
        record.unverified.map { _ in ApprovalUI.text(message, AskPageFonts.meta, ApprovalUI.Palette.inkSoft) }
    }
}
