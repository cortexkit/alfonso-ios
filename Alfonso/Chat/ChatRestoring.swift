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
        let computer = computerName ?? "the computer"
        return switch reason {
        case "needs_folder":
            "This chat comes back once its folder is chosen on \(computer)."
                + (path.flatMap { PushPayloadReader.displayText($0, limit: 300) }.map { " It was \($0)." } ?? "")
        case "still_used":
            "The computer that the backup is from still uses this chat. "
                + "It comes back on \(computer) a few minutes after CortexKit stops there."
        case "failing": "This chat couldn't be brought back from the backup yet. CortexKit keeps trying."
        case "needs_owner": "You can read this chat, but it takes no messages: nobody on \(computer) answers for its account yet."
        default: "This chat is being brought back from the backup."
        }
    }
}
