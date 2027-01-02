import Foundation
import SignedKit

/// Why a Fonso's chat hasn't started or takes no messages: a line, what more there is to say, and where the person can do
/// something about it.
struct ChatStartWords: Equatable, Sendable {
    /// The computer that the Fonso works on, by the name that this phone has for it and by its key.
    struct Computer: Equatable, Sendable {
        var name: String?
        var key: String?
    }

    struct Way: Equatable, Sendable {
        let place: TroublePlace
        let title: String
    }

    let title: String
    let text: String
    private(set) var way: Way?

    init(_ status: AgentChatStartStatus, on computer: Computer = .init()) {
        let trouble = Trouble(status.causes, module: "prefrontal", on: computer.name).flatMap { $0.first.isKnown ? $0 : nil }
        guard let reason = status.admissionReason else {
            title = switch status.state {
            case .failed: String(localized: .Projects.chatStartFailed)
            case .waiting: status.waitsForAPermission ? String(localized: .Projects.chatStartPermission) : String(localized: .Projects.chatStarting)
            }
            text = trouble.map(Self.sentences) ?? status.text
            if let chat = status.needsAnotherModel, let key = computer.key {
                way = .init(place: .importedChat(computerKey: key, chat), title: String(localized: .Projects.chatChooseModelForImport))
            }
            return
        }
        guard let trouble else {
            // `CauseText` has no sentence for a reason that is newer than this app. Then the card can only say that the chat takes no messages.
            title = String(localized: status.state == .failed ? .Home.standingNoMessages : .Home.standingNoMessagesYet)
            text = ""
            return
        }
        title = CauseText().string(trouble.first.says)
        text = trouble.first.help.map { CauseText().string($0) } ?? ""
        way = switch reason {
        case "folder_not_approved": computer.key.map { .init(place: .folderApprovals(computerKey: $0), title: String(localized: .FolderApprovals.folderApprovalsTitle)) }
        case "computer_replaced": .init(place: .computers, title: String(localized: .Home.menuComputers))
        default: nil
        }
    }

    private static func sentences(_ trouble: Trouble) -> String {
        [trouble.first.says, trouble.first.help].compactMap(\.self).map { CauseText().string($0) }.joined(separator: " ")
    }
}
