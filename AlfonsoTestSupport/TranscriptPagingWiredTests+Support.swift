import Foundation
import Synchronization
import Testing
import UIKit
@testable import Alfonso

extension ChatScreenSupport {
    /// Closes a chat as its page does when somebody leaves it, and waits until
    /// its copy is on the phone.
    static func leave(_ screen: Screen, copies: ChatListCopies) async -> Bool {
        let chat = screen.controller
        chat.viewWillDisappear(false)
        screen.window.rootViewController = nil
        chat.viewDidDisappear(false)
        screen.window.isHidden = true
        chat.list.close()
        let key = ChatListCopies.Key(computer: chat.client.computerID, harness: ConversationHarness.chat, session: chat.session)
        for _ in 0..<400 {
            if await copies.has(key) { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }
}
