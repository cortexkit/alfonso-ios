import Foundation

/// Whether this device may send to an alfonso.
enum AlfonChatAvailability: Equatable {
    case unknown
    case available
    /// The daemon does not offer the operation to this device — either it does
    /// not serve it, or it has not granted it here. Deliberately one case: from
    /// the phone they are the same fact, and claiming to distinguish them would
    /// mean guessing which.
    case notPermitted

    var canSend: Bool { self != .notPermitted }

    /// Names the situation without implying a cause the phone cannot know.
    var explanation: String? {
        explanation(computerName: nil)
    }

    func explanation(computerName: String?) -> String? {
        self == .notPermitted
            ? String(localized: .Projects.chatSendNotPermitted(computer: computerName))
            : nil
    }
}

@MainActor
final class ChatCompositionCache {
    struct Composition {
        var draft = ""
        var quoteDocument: [ChatComposerPart]?
        var attachments: [MessageAttachment] = []
        /// Retains prepared staged photos' source pixels and edit state across a screen rebuild.
        var stagedAttachments: [StagedComposerAttachment]?
    }

    /// Two computers can serve the same session id. The computer is nil only
    /// for fixtures, whose drafts are never saved.
    private struct Key: Hashable {
        let session: String
        let computer: String?

        var saved: UnsentDraftStore.Key? {
            computer.map { UnsentDraftStore.Key(computer: $0, place: .chat, id: session) }
        }
    }

    static var shared: ChatCompositionCache { AppStores.current.compositions }
    private let savedDrafts: UnsentDraftStore?
    private var compositions: [Key: Composition] = [:]

    init(savedDrafts: UnsentDraftStore? = nil) {
        self.savedDrafts = savedDrafts
        // Words came back into a chat that isn't open, so the copy here is old.
        savedDrafts?.draftChanged = { [weak self] key in
            if key.place == .chat { self?.compositions[Key(session: key.id, computer: key.computer)] = nil }
        }
    }

    /// `field` shows this chat's draft now, and takes in what comes back into it.
    func open(_ session: String, on computer: String?, field: AnyObject,
              takesBack: @escaping (UnsentDraftStore.ComesBack) -> Void) {
        guard let key = Key(session: session, computer: computer).saved else { return }
        savedDrafts?.open(key, on: field, takesBack: takesBack)
    }

    func composition(for session: String, on computer: String? = nil) -> Composition {
        composition(for: Key(session: session, computer: computer))
    }

    /// What an earlier run of the app saved stands in until something is
    /// written here.
    private func composition(for key: Key) -> Composition {
        if let known = compositions[key] { return known }
        guard let savedDrafts, let saved = key.saved else { return Composition() }
        let stages = savedDrafts.attachments(for: saved)
        return Composition(draft: savedDrafts.text(for: saved), attachments: stages.compactMap(\.preparedAttachment),
                           stagedAttachments: stages.isEmpty ? nil : stages)
    }

    /// Whether a photo or file of this chat's saved draft couldn't be brought
    /// back, and the person hasn't been told yet.
    func hasLostAttachments(for session: String, on computer: String?) -> Bool {
        guard let savedDrafts, let key = Key(session: session, computer: computer).saved else { return false }
        return savedDrafts.hasLostAttachments(for: key)
    }

    func forgetLostAttachments(for session: String, on computer: String?) {
        guard let key = Key(session: session, computer: computer).saved else { return }
        savedDrafts?.forgetLostAttachments(for: key)
    }

    func setDraft(_ draft: String, for session: String, on computer: String? = nil) {
        let key = Key(session: session, computer: computer)
        var composition = composition(for: key)
        composition.draft = draft
        composition.quoteDocument = nil
        store(composition, for: key)
    }

    func setAttachments(_ attachments: [MessageAttachment], for session: String, on computer: String? = nil) {
        let key = Key(session: session, computer: computer)
        var composition = composition(for: key)
        composition.attachments = attachments
        composition.stagedAttachments = nil
        store(composition, for: key)
    }

    func setQuoteDocument(_ parts: [ChatComposerPart]?, for session: String, on computer: String? = nil) {
        let key = Key(session: session, computer: computer)
        var composition = composition(for: key)
        composition.quoteDocument = parts
        store(composition, for: key)
    }

    func setStagedAttachments(_ stages: [StagedComposerAttachment], for session: String, on computer: String? = nil) {
        let key = Key(session: session, computer: computer)
        var composition = composition(for: key)
        let ready = stages.filter { $0.preparedAttachment != nil }
        composition.attachments = ready.compactMap(\.preparedAttachment)
        composition.stagedAttachments = ready
        store(composition, for: key)
    }

    /// Where a Fonso's chat is written: its session, and the computer it runs on.
    typealias Place = (session: String, computer: String?)

    /// Moves everything not yet sent in one conversation to the one that
    /// replaced it. A conversation with something written in it already keeps
    /// that, and the older text stays where it was.
    func moveComposition(from old: Place, to new: Place) {
        let source = Key(session: old.session, computer: old.computer)
        let target = Key(session: new.session, computer: new.computer)
        guard source != target, compositions[target] == nil else { return }
        if let savedDrafts, let from = source.saved, let to = target.saved {
            guard savedDrafts.move(from: from, to: to) else { return }
        }
        if let moved = compositions.removeValue(forKey: source) { compositions[target] = moved }
    }

    /// Remembers which Fonso a chat belongs to, so a session it gets while
    /// the app is closed can still take over its saved draft.
    func noteAgent(_ agent: String, for session: String, on computer: String?) {
        guard let key = Key(session: session, computer: computer).saved else { return }
        savedDrafts?.noteAgent(agent, for: key)
    }

    /// The session of the last draft saved for a Fonso on this computer.
    func lastSession(ofAgent agent: String, on computer: String?) -> String? {
        computer.flatMap { savedDrafts?.lastChat(ofAgent: agent, on: $0)?.id }
    }

    /// Keeps a sent message's words and files on disk, though not in the
    /// field, until the message is stored. Closing the app before that puts
    /// them back in the field at the next launch.
    func holdSending(
        _ message: String, id: String, with stages: [StagedComposerAttachment], for session: String, on computer: String?
    ) {
        guard let key = Key(session: session, computer: computer).saved else { return }
        savedDrafts?.holdSending(message, id: id, attachments: stages, for: key)
    }

    /// Photos of a held message can get ready after the tap on Send.
    func updateSending(_ stages: [StagedComposerAttachment]) { savedDrafts?.updateSending(stages) }

    func finishSending(_ id: String) { savedDrafts?.finishSending(id) }

    /// Forgets everything written for a computer that is no longer paired.
    func forget(computer: String) async {
        compositions = compositions.filter { $0.key.computer != computer }
        await savedDrafts?.forget(computer: computer)
    }

    /// Forgets everything written in any chat, also where no computer is known.
    func forgetEverything() async {
        compositions = [:]
        await savedDrafts?.forgetAll()
    }

    private func store(_ composition: Composition, for key: Key) {
        if composition.draft.isEmpty, composition.attachments.isEmpty, composition.quoteDocument == nil {
            compositions.removeValue(forKey: key)
        } else {
            compositions[key] = composition
        }
        guard let savedDrafts, let saved = key.saved else { return }
        // Quote cards can't be saved. Their text is, the way Send writes it.
        savedDrafts.setDraft(
            composition.quoteDocument.map(ChatQuotes.message(parts:)) ?? composition.draft,
            attachments: composition.stagedAttachments
                ?? composition.attachments.map { StagedComposerAttachment(attachment: $0) },
            for: saved)
    }
}

/// The expensive half of photo staging, injectable so send/preparation ordering can
/// be exercised without making tests depend on image encoding speed.
typealias PhotoAttachmentPreparation = @Sendable (
    _ data: Data,
    _ filename: String,
    _ capability: AttachmentCapability
) async -> MessageAttachment?

enum ConversationHarness {
    static let chat = "opencode"
}
