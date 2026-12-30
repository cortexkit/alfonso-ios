import Foundation
import Observation

struct SharedRoomOrigin: Hashable {
    var computer: Int
    var roomId: String
}

struct RoomPendingPost: Identifiable, Equatable {
    var write: PendingRoomWrite
    /// What the mark beside it opens.
    var trouble: MessageTrouble? = nil
    /// What stands below it instead of the ordinary words.
    var line: String? = nil
    /// It was sent from this phone, and the outbox has it.
    var local = false
    var id: String { write.eventId }
    var statusLine: String {
        line ?? (write.state == .rejected ? SharedRoomWording.refusedPost : SharedRoomWording.pendingLine(waiting: write.waiting))
    }
}

struct RoomPendingCreation: Identifiable, Equatable {
    var create: PendingRoomCreate
    var computer: Int
    var reasonLine: String?
    var removalFailure: String?
    var id: String { create.eventId }
    var statusLine: String {
        create.state == .rejected ? SharedRoomWording.refusedCreate
            : SharedRoomWording.pendingLine(waiting: create.waiting, otherwise: SharedRoomWording.creating)
    }
}

struct RoomPendingRefusal: Identifiable, Equatable {
    var write: PendingRoomWrite
    /// The headline above the reason, or nil when the reason line alone says it.
    var status: String?
    var reasonLine: String
    var removalFailure: String?
    var id: String { write.eventId }
}

@MainActor @Observable
final class SharedRoomActivity {
    private var readWrites: [SharedRoomOrigin: [PendingRoomWrite]] = [:]
    private var receiptedWrites: [SharedRoomOrigin: [PendingRoomWrite]] = [:]
    var readCreates: [Int: [PendingRoomCreate]] = [:]
    var pinnedComputers: [String: Int] = [:]

    struct Dismissal: Hashable {
        var origin: SharedRoomOrigin
        var eventId: String
    }
    private(set) var dismissing: Set<Dismissal> = []
    private var dismissed: Set<Dismissal> = []
    private var dismissalErrors: [Dismissal: String] = [:]

    func isHidden(_ id: String, origin: SharedRoomOrigin) -> Bool {
        let key = Dismissal(origin: origin, eventId: id)
        return dismissing.contains(key) || dismissed.contains(key)
    }

    func removalFailure(_ id: String, origin: SharedRoomOrigin) -> String? {
        dismissalErrors[Dismissal(origin: origin, eventId: id)]
    }

    func beginDismissal(_ id: String, origin: SharedRoomOrigin) -> Bool {
        let key = Dismissal(origin: origin, eventId: id)
        guard !isHidden(id, origin: origin) else { return false }
        dismissalErrors[key] = nil
        return dismissing.insert(key).inserted
    }

    func endDismissal(_ id: String, origin: SharedRoomOrigin, failure: String?) {
        let key = Dismissal(origin: origin, eventId: id)
        dismissing.remove(key)
        dismissalErrors[key] = failure
        if failure == nil {
            dismissed.insert(key)
            receiptedWrites[origin]?.removeAll { $0.eventId == id }
        }
    }

    func add(_ write: PendingRoomWrite, origin: SharedRoomOrigin) {
        guard !isHidden(write.eventId, origin: origin),
              readWrites[origin]?.contains(where: { $0.eventId == write.eventId }) != true else { return }
        receiptedWrites[origin, default: []].removeAll { $0.eventId == write.eventId }
        receiptedWrites[origin, default: []].append(write)
    }

    func received(_ writes: [PendingRoomWrite], origin: SharedRoomOrigin, committed: Set<String>) {
        let seen = Set(writes.map(\.eventId)).union(committed)
        let seenSendIds = Set(writes.compactMap(\.sendId))
        receiptedWrites[origin]?.removeAll { write in
            seen.contains(write.eventId) || write.sendId.map { seenSendIds.contains($0) } == true
        }
        readWrites[origin] = writes
        let stillListed = Set(writes.map(\.eventId))
        dismissed = dismissed.filter { $0.origin != origin || stillListed.contains($0.eventId) }
        let local = Set(receiptedWrites[origin]?.map(\.eventId) ?? [])
        dismissalErrors = dismissalErrors.filter { key, _ in
            key.origin != origin || stillListed.contains(key.eventId) || local.contains(key.eventId)
        }
    }

    func writes(origin: SharedRoomOrigin, committed: Set<String>) -> [PendingRoomWrite] {
        ((readWrites[origin] ?? []) + (receiptedWrites[origin] ?? []))
            .filter { !committed.contains($0.eventId) && !isHidden($0.eventId, origin: origin) }
            .sorted { ($0.createdAt ?? 0, $0.eventId) < ($1.createdAt ?? 0, $1.eventId) }
    }

    func retireOptimisticWrites(origin: SharedRoomOrigin, where reflectsWrite: (PendingRoomWrite) -> Bool) {
        receiptedWrites[origin]?.removeAll(where: reflectsWrite)
    }
}
