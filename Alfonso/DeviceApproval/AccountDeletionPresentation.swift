import SubcFed
import UIKit

struct AccountDeletionPresentation: Equatable {
    static let cancelTitle = "Cancel deletion"
    static let cancelled = "Deletion cancelled."
    static let joinRefused = "This account is waiting to be deleted. No device can join it until the deletion is cancelled."

    static let unreachable = "Couldn't reach the account service. Nothing was deleted. Try again."
    static let refused = "The account service refused this. Nothing was deleted. Try again later."
    /// The page can't change the address, so it gives no advice about it.
    static let undeliverableEmail = "We can't send email to this address."
    /// For a request that may have been accepted although no answer came.
    static let unanswered = "The account service didn't answer. Your account may be waiting to be deleted. Try again, or look in Settings."

    static let cancelUnreachable = "Couldn't reach the account service. The deletion isn't cancelled. Try again."
    static let cancelRefused = "The account service refused this. The deletion isn't cancelled. Try again, or cancel it on another device."
    /// For a cancellation that may have been recorded although no answer came.
    static let cancelUnanswered = "The account service didn't answer. The deletion may be cancelled already. Try again."

    let starts: String
    let method: String
    let asked: String
    let isCancelling: Bool
    let failureSentence: String?

    init?(_ view: FedAccountDeletionView, isCancelling: Bool, failureSentence: String?, timeZone: TimeZone = .current) {
        guard let start = UInt64(view.executeAfterMS), let created = UInt64(view.createdAtMS) else { return nil }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_GB")
        date.timeZone = timeZone
        date.dateFormat = "EEE d MMM 'at' HH:mm"
        func time(_ milliseconds: UInt64) -> String {
            date.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
        }
        let suffix = view.automaticHold == nil ? "." : " at the earliest."
        starts = "Deletion starts \(time(start))\(suffix)"
        asked = time(created)
        method = switch view.requestedMethod {
        case .github: "GitHub"
        case .google: "Google"
        case .apple: "Apple"
        case .email: "Email code"
        case .passkey: "Passkey"
        }
        self.isCancelling = isCancelling
        self.failureSentence = failureSentence
    }

    @MainActor
    func approvalCard(width: CGFloat, cancel: @escaping () -> Void) -> MenuBox {
        let card = DeviceApprovalCardPresentation(
            title: "Your account will be deleted", deviceName: nil, code: nil,
            summary: "\(starts) Any device can cancel it.",
            rows: [.init(label: "Sign-in", value: method), .init(label: "Asked", value: asked)],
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
