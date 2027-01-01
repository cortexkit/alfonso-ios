import Foundation
import Observation
import SubcFed

/// A computer that another device of the person added to the account. The bell keeps it until the person puts it away, because it's the only
/// place that says who allowed it.
struct AddedComputer: Codable, Hashable, Sendable, Identifiable {
    /// The request by which it was added. A later notice about the same computer has the same one.
    let id: String
    let account: String
    /// Its connection key, under which the account's list has it.
    let device: String
    let name: String
    /// What the device calls itself on which somebody said yes. It can be empty.
    let allowedOn: String
    /// The person wants to take it back, and nobody has said yet what came of that.
    var isWantedBack = false

    init(_ add: DeviceAddView) {
        id = add.requestID.rawValue
        account = add.account.rawValue
        device = add.deviceID.rawValue
        name = add.name
        allowedOn = add.approverName
    }

    init(id: String, account: String, device: String, name: String, allowedOn: String) {
        (self.id, self.account, self.device, self.name, self.allowedOn) = (id, account, device, name, allowedOn)
    }
}

/// Keeps the notices about added computers on disk, newest first.
///
/// The connection library hands a notice over from its own thread and confirms it to the account only when `accept` returns, so a notice is
/// written before that. One that couldn't be written comes again.
struct AddedComputerInbox: Sendable {
    private static let custody = NSLock()
    static let most = 20
    let file: URL
    let changed: @MainActor @Sendable () -> Void
    /// Somebody has taken the approval back. It may be one that this phone gave.
    var takenBack: @MainActor @Sendable (_ request: String) -> Void = { _ in }

    /// `ownDevice` is this phone's key at the account. What the person allowed here, they know.
    func accept(_ notice: FedComputerAddedNotice, ownDevice: String) throws {
        let isCancelled = notice.add.state == "cancelled", isOver = isCancelled || notice.add.state == "expired"
        let request = notice.add.requestID.rawValue
        try change { kept in
            let isWantedBack = kept.contains { $0.id == request && $0.isWantedBack }
            kept.removeAll { $0.id == request }
            if !isOver, notice.add.approverDeviceID.rawValue != ownDevice {
                var new = AddedComputer(notice.add)
                new.isWantedBack = isWantedBack
                kept.insert(new, at: 0)
            }
        }
        Task { @MainActor in
            changed()
            if isCancelled { takenBack(request) }
        }
    }

    func load() -> [AddedComputer] { Self.custody.withLock { (try? Self.read(file)) ?? [] } }

    func remove(where isOver: (AddedComputer) -> Bool) { try? change { $0.removeAll(where: isOver) } }

    func setWanted(_ isWanted: Bool, _ request: String) {
        try? change { kept in
            if let place = kept.firstIndex(where: { $0.id == request }) { kept[place].isWantedBack = isWanted }
        }
    }

    func forget() { Self.custody.withLock { try? FileManager.default.removeItem(at: file) } }

    private func change(_ edit: (inout [AddedComputer]) -> Void) throws {
        try Self.custody.withLock {
            var kept = try Self.read(file)
            let before = kept
            edit(&kept)
            guard kept != before else { return }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Array(kept.prefix(Self.most))).write(to: file, options: .atomic)
        }
    }

    /// Fails when the file is there and can't be opened, as before the phone's first unlock. Writing then would lose what it has.
    private static func read(_ file: URL) throws -> [AddedComputer] {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return [] }
        let data = try Data(contentsOf: file)
        return (try? JSONDecoder().decode([AddedComputer].self, from: data)) ?? []
    }
}

/// The added computers that the bell shows, for the account in which this phone is now.
@MainActor @Observable
final class AddedComputers {
    private(set) var all: [AddedComputer] = []
    @ObservationIgnored private let inbox: AddedComputerInbox
    @ObservationIgnored private let account: () -> String?
    @ObservationIgnored var takenBack: (_ request: String) -> Void = { _ in }

    init(file: URL, account: @escaping () -> String?) {
        inbox = AddedComputerInbox(file: file, changed: {})
        self.account = account
        reload()
    }

    func reload() {
        let now = account(), kept = inbox.load().filter { $0.account == now }
        if kept != all { all = kept }
    }

    /// `states`: how each request stands in the account's own list. No notice comes when nobody presses “Continue” for a day, or when the device
    /// that allowed it leaves the account. A notice whose request isn't in the list
    /// stays, because the list only has those of the last week.
    func correct(by states: [String: String]) {
        inbox.remove { ["cancelled", "expired"].contains(states[$0.id]) }
        reload()
    }

    func setWanted(_ isWanted: Bool, _ id: AddedComputer.ID) {
        inbox.setWanted(isWanted, id)
        reload()
    }

    /// The person has seen it, or the computer is gone.
    func putAway(_ id: AddedComputer.ID) {
        inbox.remove { $0.id == id }
        reload()
    }

    func forget() {
        inbox.forget()
        all = []
    }
}

extension AddedComputerInbox {
    static func live(in stores: AppStores = .current) -> Self {
        Self(file: stores.places.addedComputers, changed: { stores.addedComputers.reload() }, takenBack: { stores.addedComputers.takenBack($0) })
    }
}

extension AppStores {
    @MainActor var addedComputers: AddedComputers {
        mainStore {
            AddedComputers(file: places.addedComputers) { [weak self] in
                self.flatMap { DeviceTokenStore(in: $0).load() }.flatMap { try? WanMaterial.claims(fromDeviceToken: $0) }?.accountId
            }
        }
    }
}
