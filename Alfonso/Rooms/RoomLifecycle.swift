import Foundation
import Observation
import OSLog

struct NewRoomDraft: Codable, Equatable {
    struct Invitee: Codable, Equatable {
        var agentID: String
        var name: String
    }
    var title = ""
    var joinPolicy = "invite_only"
    var invitees: [Invitee] = []

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var titleRefusal: String? {
        if trimmedTitle.isEmpty { return RoomLifecycleWording.refusal("title_empty") }
        if trimmedTitle.unicodeScalars.count > 120 { return RoomLifecycleWording.refusal("title_too_long") }
        return nil
    }
}

enum RoomLifecycleWording {
    private static let roomActionFailure = "The computer couldn't complete this room action."

    static func refusal(_ code: String?, computer: String = HiringWords.unnamedComputer) -> String {
        switch code {
        case "title_empty": "Give the room a title."
        case "title_too_long": "Keep the title to 120 characters or fewer."
        case "agent_unknown", "name_unknown": "\(computer) doesn't know that Fonso."
        case "invalid_invitee", "operator_cannot_invite_external": "Only your own Fonsos can be invited."
        case "terminal": "This room has already ended."
        case "not_a_member": "Join this room before changing its members."
        case "forbidden": "This action isn't available in this room."
        case "send_id_conflict": "The computer couldn't match this retry to the original action."
        case "signal_target_not_post": roomActionFailure
        default: roomActionFailure
        }
    }
    static func failure(_ error: Error, computer: String = HiringWords.unnamedComputer) -> String {
        if let unresolved = error as? RoomLifecycleUnresolved { return pending(unresolved.action, computer: computer) }
        if error.storeBusyRetryDelay != nil {
            return "The computer is busy. This isn't done yet. Try again to continue the same action."
        }
        if let code = error.managementCode { return refusal(code, computer: computer) }
        return "The result hasn't been confirmed. Try again to check the same action."
    }

    static func hubNotReady(_ computer: String) -> String {
        "Shared rooms aren't ready on \(computer) yet. Try again in a moment."
    }

    /// A create refused because the computer's hub link isn't ready yet gets
    /// its own line; every other outcome reads as `failure` says.
    static func createFailure(_ error: Error, computer: String = HiringWords.unnamedComputer) -> String {
        error.hubNotReadyRetryDelay != nil ? hubNotReady(computer) : failure(error, computer: computer)
    }

    static func pending(_ action: RoomLifecycleActions.Action?, computer: String = HiringWords.unnamedComputer) -> String {
        guard let action else { return "The result hasn't been confirmed. Try again to check the same action." }
        switch action.kind {
        case .create:
            if action.isHubNotReady { return hubNotReady(computer) }
            return pendingCreation(title: action.draft?.trimmedTitle ?? "this room")
        case .invite:
            return "Inviting \(action.agent ?? "this Fonso") isn't confirmed yet. Tap Try again in Invite Fonsos to check."
        case .leave:
            return "Leaving this room isn't confirmed yet. Tap Leave room again to check."
        case .adjourn:
            return "Adjourning this room isn't confirmed yet. Tap Adjourn room again to check."
        }
    }

    static func pendingCreation(title: String) -> String {
        "Creating “\(title)” isn't confirmed yet. Tap Try again in New room to check."
    }

    static func retryTitle(for kind: RoomLifecycleActions.Action.Kind) -> String {
        switch kind {
        case .leave: "Leave room"
        case .adjourn: "Adjourn room"
        case .create, .invite: "Try again"
        }
    }
}

struct RoomLifecycleUnresolved: Error {
    var action: RoomLifecycleActions.Action? = nil
}

/// Unanswered actions keep both their payload and id on disk. A create that
/// already returned a receipt stays here until the list includes the room or
/// the pending create entry.
@MainActor @Observable
final class RoomLifecycleActions {
    struct Action: Codable, Equatable {
        enum Kind: String, Codable { case create, invite, leave, adjourn }
        var kind: Kind
        var roomId: String? = nil
        var draft: NewRoomDraft? = nil
        var agent: String? = nil
        var sendId = UUID().uuidString
        var createReceipt: RoomWriteReceipt?
        /// Set when the computer last refused this create because its hub link
        /// wasn't ready yet, so the create is known not to exist. Saved with the
        /// action so it outlasts a relaunch; actions saved before this field
        /// existed decode with it absent.
        var hubNotReady: Bool? = nil

        var scope: String { roomId ?? "new-room" }
        var isHubNotReady: Bool { kind == .create && hubNotReady == true }
        func matches(_ other: Self) -> Bool {
            kind == other.kind && roomId == other.roomId && draft == other.draft && agent == other.agent
        }
    }
    enum Reply { case mutation(RoomsMutationResult), invite(RoomsMutationResult) }

    static var defaultURL: URL { AppStores.current.places.roomActions }
    private let storageURL: URL?
    private static let logger = Logger(subsystem: "io.cortexkit.alfonso", category: "room-actions")
    private(set) var pending: [String: Action]
    private var runningActions: [String: Action] = [:]
    /// Creates the computer refused because its hub link isn't ready yet, by
    /// sendId, until the delay it named has passed. Each value marks the
    /// newest refusal, so an older wait ending can't release a newer one.
    private var createWaits: [String: UUID] = [:]
    @ObservationIgnored private let sleep: @MainActor (Duration) async -> Void
    var isRunning: Bool { !runningActions.isEmpty }

    /// Whether this create was refused because the hub isn't ready and its
    /// delay hasn't passed yet. Nothing resends it; the person may retry it,
    /// under the same sendId, once this turns false.
    func isWaiting(_ action: Action) -> Bool {
        action.kind == .create && createWaits[action.sendId] != nil
    }

    private func wait(sendId: String, for delay: Duration) {
        let mark = UUID()
        createWaits[sendId] = mark
        Task { [weak self, sleep] in
            await sleep(delay)
            guard let self, createWaits[sendId] == mark else { return }
            createWaits[sendId] = nil
        }
    }

    func isRunning(_ action: Action, computer: String) -> Bool {
        let prefix = key(computer, action.scope) + "\u{1}"
        return runningActions.contains { $0.key.hasPrefix(prefix) && $0.value.matches(action) }
    }

    init(storageURL: URL? = nil, sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.storageURL = storageURL
        self.sleep = sleep
        defer { AppStores.current.storesElsewhere.add(self) }
        if let storageURL, FileManager.default.fileExists(atPath: storageURL.path) {
            do {
                pending = try JSONDecoder().decode([String: Action].self, from: Data(contentsOf: storageURL))
            } catch {
                Self.logger.debug("Discarding unreadable room action journal.")
                try? FileManager.default.removeItem(at: storageURL)
                pending = [:]
            }
        } else {
            pending = [:]
        }
    }

    func pendingActions(computer: String, roomId: String? = nil) -> [Action] {
        let prefix = key(computer, roomId ?? "new-room")
        return pending.sorted { $0.key < $1.key }.compactMap { key, action in
            guard (key == prefix || key.hasPrefix(prefix + "\u{1}")), action.createReceipt == nil else { return nil }
            return action
        }
    }

    func pendingAction(computer: String, roomId: String? = nil) -> Action? {
        pendingActions(computer: computer, roomId: roomId).first
    }

    func savedCreates(computer: String) -> [PendingRoomCreate] {
        let prefix = key(computer, "new-room")
        return pending.sorted { $0.key < $1.key }.compactMap { key, action in
            guard (key == prefix || key.hasPrefix(prefix + "\u{1}")), let receipt = action.createReceipt,
                  let draft = action.draft else { return nil }
            return PendingRoomCreate(roomId: receipt.roomId, eventId: receipt.eventId, title: draft.trimmedTitle,
                kind: "channel", state: receipt.state, reason: receipt.reason, sendId: action.sendId)
        }
    }

    func reconcileCreates(computer: String, rooms: [RoomsListRow], creates: [PendingRoomCreate]) {
        let visible = Set(rooms.map(\.id))
        let seen = Set(creates.compactMap(\.sendId))
        let seenEvents = Set(creates.map(\.eventId))
        settle(computer: computer) { action in
            guard action.kind == .create else { return false }
            return seen.contains(action.sendId) || action.createReceipt.map {
                visible.contains($0.roomId) || seenEvents.contains($0.eventId)
            } == true
        }
    }

    func reconcileWrites(computer: String, roomId: String, writes: [PendingRoomWrite]) {
        let seen = Set(writes.compactMap(\.sendId))
        settle(computer: computer) { $0.roomId == roomId && seen.contains($0.sendId) }
    }

    func dismissCreate(computer: String, sendId: String) {
        settle(computer: computer) { $0.kind == .create && $0.sendId == sendId }
    }

    private func settle(computer: String, matching: (Action) -> Bool) {
        let keys = pending.keys.filter { $0.hasPrefix(computer + "\u{1}") && pending[$0].map(matching) == true }
        guard !keys.isEmpty else { return }
        for key in keys { pending[key] = nil }
        try? save()
    }

    private func key(_ computer: String, _ scope: String) -> String {
        computer + "\u{1}" + scope
    }

    /// Every action no computer has confirmed. One that the computer refused
    /// for now is known not to have happened.
    var unanswered: [Action] { pending.values.filter { $0.createReceipt == nil && !$0.isHubNotReady } }

    func forgetAccount() {
        pending = [:]
        createWaits = [:]
        if let storageURL { try? FileManager.default.removeItem(at: storageURL) }
    }

    private func save() throws {
        guard let storageURL else { return }
        try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(pending).write(to: storageURL, options: .atomic)
    }

    func perform(_ proposed: Action, computer: String, client: any ManagementClient) async throws -> Reply {
        if proposed.kind == .create {
            guard let draft = proposed.draft, draft.titleRefusal == nil else { throw RoomLifecycleUnresolved() }
        } else {
            guard proposed.roomId != nil else { throw RoomLifecycleUnresolved() }
            if proposed.kind == .invite, proposed.agent == nil { throw RoomLifecycleUnresolved() }
        }
        let scopeKey = key(computer, proposed.scope)
        let sameScope = pending.filter { $0.key == scopeKey || $0.key.hasPrefix(scopeKey + "\u{1}") }
        if let reused = sameScope.values.first(where: { $0.sendId == proposed.sendId }), !reused.matches(proposed) {
            throw RoomLifecycleUnresolved(action: reused)
        }
        let prior = sameScope.first { $0.value.createReceipt == nil && $0.value.matches(proposed) }
        var action = prior?.value ?? proposed
        let key = prior?.key ?? scopeKey + "\u{1}" + action.sendId
        guard !isRunning(action, computer: computer) else { throw RoomLifecycleUnresolved(action: action) }
        // Sending again makes the outcome unknown until the computer answers.
        action.hubNotReady = nil
        pending[key] = action
        try save()
        let runningKey = scopeKey + "\u{1}" + action.sendId
        runningActions[runningKey] = action
        defer { runningActions[runningKey] = nil }
        do {
            let reply: Reply
            switch action.kind {
            case .create:
                guard let draft = action.draft, draft.titleRefusal == nil else { throw RoomLifecycleUnresolved() }
                var result = try await client.roomsCreate(title: draft.trimmedTitle, joinPolicy: draft.joinPolicy,
                    invitees: draft.invitees.map { ["agent_id": $0.agentID] }, sendId: action.sendId)
                result.requestSendId = action.sendId
                action.createReceipt = result.receipt
                reply = .mutation(result)
            case .invite:
                var result = try await client.roomsInvite(roomId: action.roomId!, agentName: action.agent!, sendId: action.sendId)
                result.requestSendId = action.sendId
                reply = .invite(result)
            case .leave:
                var result = try await client.roomsLeave(roomId: action.roomId!, sendId: action.sendId)
                result.requestSendId = action.sendId
                reply = .mutation(result)
            case .adjourn:
                reply = .mutation(try await client.roomsAdjourn(roomId: action.roomId!, sendId: action.sendId))
            }
            if pending[key] != nil {
                let original = pending[key]
                pending[key] = action.createReceipt == nil ? nil : action
                do { try save() }
                catch { pending[key] = original; throw error }
            }
            return reply
        } catch {
            // A stable refusal answers the action; overload and transport failures do not.
            // A create refused because the hub isn't ready yet created and saved
            // nothing, so it stays pending under its sendId for the person to retry.
            if action.kind == .create, let delay = error.hubNotReadyRetryDelay {
                if pending[key] != nil {
                    action.hubNotReady = true
                    pending[key] = action
                    // The refusal is what the caller needs to see; a failed save only
                    // loses the flag at the next launch, when the delay is long over.
                    try? save()
                }
                wait(sendId: action.sendId, for: delay)
            } else if error.managementCode != nil && error.storeBusyRetryDelay == nil {
                pending[key] = nil
                try save()
            }
            throw error
        }
    }
}
