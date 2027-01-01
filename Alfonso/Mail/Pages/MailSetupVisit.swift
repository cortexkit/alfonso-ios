import Foundation
import SignedKit

@MainActor
final class MailSetupVisit {
    let driver: MailDriver
    let open: () -> Void
    private let mails: Mails
    private let token: UUID

    init?(_ mails: Mails, fonso: MailPage.Fonso, open: @escaping () -> Void) {
        let token = UUID()
        guard let driver = mails.visit(fonso, token: token) else { return nil }
        self.mails = mails
        self.token = token
        self.driver = driver
        self.open = open
    }

    isolated deinit { mails.leave(driver.fonso.id, token: token) }
}
