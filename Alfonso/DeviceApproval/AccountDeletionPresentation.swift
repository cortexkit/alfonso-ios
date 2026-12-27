import SubcFed
import UIKit

struct AccountDeletionPresentation: Equatable {
    static let cancelTitle = String(localized: .DeviceApproval.delCancel)
    static let cancelled = String(localized: .DeviceApproval.delCancelled)
    static let joinRefused = String(localized: .DeviceApproval.refusalDeletionPending)

    static let unreachable = String(localized: .DeviceApproval.delUnreachable)
    static let refused = String(localized: .DeviceApproval.delRefused)
    /// The page can't change the address, so it gives no advice about it.
    static let undeliverableEmail = String(localized: .DeviceApproval.emailUndeliverable)
    /// For a request that may have been accepted although no answer came.
    static let unanswered = String(localized: .DeviceApproval.deletionUnsure)

    static let cancelUnreachable = String(localized: .DeviceApproval.delCancelUnreachable)
    static let cancelRefused = String(localized: .DeviceApproval.delCancelRefused)
    /// For a cancellation that may have been recorded although no answer came.
    static let cancelUnanswered = String(localized: .DeviceApproval.deletionCancelUnsure)

    let starts: String
    /// The same with a second sentence, for the card that offers to cancel it.
    let summary: String
    let method: String
    let asked: String
    let isCancelling: Bool
    let failureSentence: String?

    init?(_ view: FedAccountDeletionView, isCancelling: Bool, failureSentence: String?, timeZone: TimeZone = .current,
          locale: Locale = .current) {
        guard let start = UInt64(view.executeAfterMS), let created = UInt64(view.createdAtMS) else { return nil }
        let values = SentenceValues(locale: locale, timeZone: timeZone)
        func time(_ milliseconds: UInt64) -> String {
            values.dayAndTime(Date(timeIntervalSince1970: Double(milliseconds) / 1_000), weekday: true, year: .never)
        }
        let starting = time(start)
        if view.automaticHold == nil {
            starts = String(localized: .DeviceApproval.deletionStarts(time: starting))
            summary = String(localized: .DeviceApproval.delStarts(time: starting))
        } else {
            starts = String(localized: .DeviceApproval.deletionStartsEarliest(time: starting))
            summary = String(localized: .DeviceApproval.delStartsEarliest(time: starting))
        }
        asked = time(created)
        method = switch view.requestedMethod {
        case .github: "GitHub"
        case .google: "Google"
        case .apple: "Apple"
        case .email: String(localized: .DeviceApproval.delWayEmail)
        case .passkey: String(localized: .DeviceApproval.signInWayPasskey)
        }
        self.isCancelling = isCancelling
        self.failureSentence = failureSentence
    }

    @MainActor
    func approvalCard(width: CGFloat, cancel: @escaping () -> Void) -> MenuBox {
        let card = DeviceApprovalCardPresentation(
            title: String(localized: .DeviceApproval.accountWillBeDeleted), deviceName: nil, code: nil,
            summary: summary,
            rows: [.init(label: String(localized: .DeviceApproval.signInLabel), value: method), .init(label: String(localized: .DeviceApproval.delAsked), value: asked)],
            deadline: nil, holdNote: nil, predecessor: nil, note: nil, notice: failureSentence, resolved: nil,
            actions: [.init(button: .cancel, title: Self.cancelTitle)])
        return DeviceApprovalCardContent(presentation: card, isWorking: isCancelling,
                                         pendingSymbol: "checkmark.shield", tap: { _ in cancel() }).box(width: width)
    }
}

extension AccountDeletionCenter {
    var presentation: AccountDeletionPresentation? {
        pending.flatMap { AccountDeletionPresentation($0, isCancelling: isCancelling, failureSentence: failureSentence) }
    }
}
