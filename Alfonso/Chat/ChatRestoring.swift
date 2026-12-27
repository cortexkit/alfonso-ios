import Foundation
import SubcFed

/// Why a chat isn't back from its computer's backup yet. Chat Views names it
/// where the chat is read, and the chat's runner where a message is sent.
struct ChatRestoring: Equatable, Sendable {
    /// The `cause` of a refused read, and the `runnerCode` of a refused message.
    static let code = "session_restoring"

    /// Nil from a computer that doesn't say.
    let reason: String?
    /// The folder that the chat worked in, where somebody has to choose it anew.
    var path: String? = nil

    func sentence(computerName: String?) -> String {
        let words: LocalizedStringResource = switch reason {
        case "needs_folder": .Chat.restoreFolder(computer: computerName)
        case "still_used": .Chat.restoreStillUsed(computer: computerName)
        case "failing": .Chat.restoreFailing
        case "needs_owner": .Chat.restoreOwner(computer: computerName)
        default: .Chat.restoreUnderWay
        }
        guard reason == "needs_folder", let folder = path.flatMap({ PushPayloadReader.displayText($0, limit: 300) }) else {
            return String(localized: words)
        }
        return "\(String(localized: words)) \(String(localized: .Chat.restoreFolderWas(folder: folder)))"
    }
}
