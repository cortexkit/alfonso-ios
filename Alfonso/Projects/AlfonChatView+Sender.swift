import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

/// Sends a message to one alfonso. Behind a protocol so the surface can be
/// driven without a daemon in tests.
protocol AlfonChatSender: Sendable {
    func routed(to route: SessionRoute, harness: String?) -> (any AlfonChatSender)?
    func resolvedSender() async -> ResolvedChatSender?
    /// Whether this device may send, asked before offering the action.
    func availability() async -> AlfonChatAvailability
    /// Sends one attempt of a message. `clientMessageID` names the message and
    /// is the same on every attempt, so a computer that already has it can
    /// answer with its first receipt instead of delivering it twice.
    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID: String
    ) async throws -> EnqueueMessageOutcome
}

struct ResolvedChatSender: Sendable {
    let route: SessionRoute
    let sender: any AlfonChatSender
}

extension AlfonChatSender {
    func routed(to route: SessionRoute, harness: String?) -> (any AlfonChatSender)? {
        self
    }

    func resolvedSender() async -> ResolvedChatSender? {
        ResolvedChatSender(route: .occipital, sender: self)
    }
}

extension AlfonChatSender {
    /// Sends a message that is never sent again: each call names a new message.
    func send(
        _ message: String, _ attachments: [MessageAttachment] = []
    ) async throws -> EnqueueMessageOutcome {
        try await send(message, attachments, clientMessageID: UUID().uuidString)
    }
}

/// Sends over the management surface, and reports up front whether this device
/// may send at all — read from the daemon's per-device catalog rather than
/// assumed, so the answer stays right as the daemon changes without needing a
/// new app build.
actor LiveAlfonChatSender: AlfonChatSender {
    static let operation = FedOperation.sessionEnqueueUserMessage.rawValue

    let client: any ManagementClient
    let session: String
    let route: SessionRoute?
    let harness: String?
    /// Whether this sender already has a message on its way to the agent.
    /// Checked here rather than only in the composer, because this is where a
    /// second copy would be sent: a computer running an older version ignores
    /// the message id and can't recognise a repeat.
    private var isSending = false

    init(client: any ManagementClient, session: String, route: SessionRoute? = nil, harness: String? = nil) {
        self.client = client
        self.session = session
        self.route = route
        self.harness = harness
    }

    nonisolated func routed(to route: SessionRoute, harness: String?) -> (any AlfonChatSender)? {
        guard let harness, !harness.isEmpty else { return nil }
        if self.route == .occipital, self.harness == harness { return self }
        let routedClient: any ManagementClient
        if self.route == .occipital {
            routedClient = client
        } else {
            guard let routed = ModuleRoutedClient.sessionSender(over: client) else { return nil }
            routedClient = routed
        }
        return LiveAlfonChatSender(client: routedClient, session: session, route: route, harness: harness)
    }

    func resolvedSender() async -> ResolvedChatSender? {
        guard let route else { return nil }
        return ResolvedChatSender(route: route, sender: self)
    }

    nonisolated func fencingUploads(with lifetime: SessionRouteLifetime) -> LiveAlfonChatSender {
        LiveAlfonChatSender(client: SessionRouteClient(
            base: client, lifetime: lifetime, computerID: client.computerID),
            session: session, route: route, harness: harness)
    }

    func availability() async -> AlfonChatAvailability {
        await client.isOperationAvailable(FedOperation.sessionEnqueueUserMessage.rawValue)
            ? .available : .notPermitted
    }

    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID: String
    ) async throws -> EnqueueMessageOutcome {
        // Both refusals live HERE, at the boundary where the call is made,
        // rather than only in the composer's disabled button. A disabled control
        // expresses a rule; this enforces it.
        //
        // They throw rather than returning an outcome because the outcomes
        // describe what the DAEMON did, and neither message reaches it.
        //
        // An attachment alone is a complete message, so emptiness is judged over both
        // — a photograph with no words says something, where nothing at all does not.
        guard message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                || !attachments.isEmpty else {
            // An empty message would wake an alfonso with nothing to answer.
            throw ManagementCallError(message: "an empty message is not sendable")
        }
        guard isSending == false else {
            // A second send while the first is in flight can deliver the same
            // words twice: a computer running an older version can't tell the
            // repeat from a new message. Marked as never sent, because it
            // wasn't: a later try may send it.
            throw UndispatchedCallError(
                ManagementCallError(message: "a message is already being sent"))
        }
        isSending = true
        defer { isSending = false }
        guard let route else { throw UndispatchedCallError(SessionRoutePending()) }
        return try await client.enqueueUserMessage(
            session: session, text: message, attachments: attachments,
            clientMessageID: clientMessageID, route: route, harness: harness)
    }
}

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
            ? "\(computerName ?? "The computer") is not set up to receive messages from this device."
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
    /// field, until the outbox has the message there. Closing the app before
    /// that puts them back in the field at the next launch.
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

    func removeComposition(for session: String, on computer: String? = nil) {
        store(Composition(), for: Key(session: session, computer: computer))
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
