import Foundation
import SignedKit

/// How a message of the person's stands until its Fonso has it.
struct MessageStanding: Equatable, Sendable {
    var trouble: MessageTrouble?
    /// By the place of each file in the message.
    var progress: [Int: AttachmentUploadProgress] = [:]
}

struct AttachmentUploadProgress: Equatable, Sendable {
    let fraction: Double
    /// The size of the whole file.
    let bytes: Int
}

extension SendingRules.Limits {
    init(_ limits: ChatAttachmentLimits) {
        self.init(photos: UInt64(limits.maxImages), files: UInt64(limits.maxFiles), filesBytes: limits.filesBytes.map(UInt64.init(clamping:)),
                  photoBytes: limits.imageBytes.map(UInt64.init(clamping:)), photoSide: limits.imageLongEdgePx.map(UInt64.init(clamping:)))
    }
}

/// What a message says that waits or has stopped, and what can be done about it, in the words of the shared rules.
struct MessageTrouble: Equatable, Sendable {
    struct Button: Equatable, Sendable {
        let command: SendingRules.Command
        let title: String
    }

    var title: String
    var text: String
    /// The code behind it, for whoever reports it.
    var detail: String?
    var help: SendingRules.Help?
    var buttons: [Button]
    /// It doesn't go any more by itself.
    let isStopped: Bool
    var mayHaveArrived = false

    init(title: String, text: String = "", detail: String? = nil, help: SendingRules.Help? = nil, buttons: [Button] = [], isStopped: Bool) {
        self.title = title
        self.text = text
        self.detail = detail
        self.help = help
        self.buttons = buttons
        self.isStopped = isStopped
    }

    /// Nil when there is nothing to say.
    init?(_ says: SendingRules.Says, detail: String? = nil, isStopped: Bool, words: CauseText = CauseText()) {
        guard let title = says.title else { return nil }
        self.init(title: words.string(title), text: says.text.map(words.string) ?? "", detail: detail, help: says.help,
                  buttons: says.buttons.map { .init(command: $0.command, title: words.string($0.label)) }, isStopped: isStopped)
    }

    /// Below its own words in the chat.
    var line: String { [title, text].filter { !$0.isEmpty }.joined(separator: "\n") }

    func offers(_ command: SendingRules.Command) -> Bool { buttons.contains { $0.command == command } }
}

extension SendingRules.Message {
    /// It doesn't go any more by itself.
    var hasStopped: Bool { if case .stopped = state { true } else { false } }

    /// What the row says. Nothing as long as the message is on its way. Short waits count as that, too: the rules say only after a few
    /// seconds that a message waits.
    func trouble(words: CauseText = CauseText()) -> MessageTrouble? {
        var code: String?, isStopped = false
        switch state {
        // Its pictures and files take longer over a slow connection. They show how far they are, and nobody has to do anything.
        case .onItsWay, .waiting(what: .files, _, _): return nil
        case let .stopped(_, why, _): (code, isStopped) = (why, true)
        case .waiting, .taken, .other: break
        }
        let detail = [code, says.details].compactMap(\.self).joined(separator: "\n")
        var trouble = MessageTrouble(says, detail: detail.isEmpty ? nil : detail, isStopped: isStopped, words: words)
        if case .stopped(why: .mayHaveArrived, _, _) = state { trouble?.mayHaveArrived = true }
        return trouble
    }
}

/// The line below a message that its computer has, and that its Fonso doesn't have yet or won't get.
struct HeldSendPresentation: Equatable {
    let text: String
    var canSendAgain = false
    var isStopped = false
    /// What a tap on its mark opens, when more helps than sending it again.
    var trouble: MessageTrouble?

    static let takingBack = Self(text: String(localized: .Chat.queuedTakingBack))
    static let sendingAgain = Self(text: String(localized: .Chat.retrySending))

    init(text: String) { self.text = text }

    init(_ trouble: MessageTrouble) {
        text = trouble.line
        canSendAgain = trouble.offers(.sendAgain)
        isStopped = trouble.isStopped
        self.trouble = trouble.help != nil || trouble.offers(.agree) ? trouble : nil
    }
}
