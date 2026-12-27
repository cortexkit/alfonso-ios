import CryptoKit
import Foundation

/// A saved inventory and its server-issued version, sent as `since_version` on the next read.
struct SavedPermissionsInventory: Codable, Sendable {
    let version: String
    let modules: [PermissionModuleReading]
    let checkedAt: Date
    let agentNames: [String: String]
    var requiresFullRead: Bool? = nil
    /// The build of the app that read this inventory.
    var readByBuild: String? = nil
    var wentBack: PermissionsWentBack? = nil

    fileprivate func withoutSensitiveGrants() -> (inventory: Self, removedEmailRows: Bool) {
        var omitted = false
        var removedEmailRows = false
        let kept = modules.map { reading in
            let safe = reading.grants.filter {
                // Older readers didn't know about email scope, but the row's labels could still hold an address.
                if $0.scope == "email_send" || $0.scope == "email_reply" || $0.emailScope != nil {
                    removedEmailRows = true
                    return false
                }
                return !$0.isPlexusRule
            }
            guard safe.count != reading.grants.count else { return reading }
            omitted = true
            let missing = reading.unreadableRows + reading.grants.count - safe.count
            let state: PermissionModuleReading.State = if case let .lastRead(_, _, atMs) = reading.state {
                .lastRead(grants: safe, unreadableRows: missing, atMs: atMs)
            } else {
                .listed(grants: safe, unreadableRows: missing)
            }
            return PermissionModuleReading(module: reading.module, state: state, incomplete: reading.incomplete, reasons: reading.reasons)
        }
        guard omitted else { return (self, false) }
        return (Self(version: version, modules: kept, checkedAt: checkedAt, agentNames: agentNames,
                     requiresFullRead: true, readByBuild: readByBuild, wentBack: wentBack), removedEmailRows)
    }
}

actor PermissionsCache {
    static var shared: PermissionsCache { AppStores.current.permissions }

    private let directory: URL
    private let build: String?

    init(directory: URL, build: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) {
        self.directory = directory
        self.build = build
    }

    func read(computerID: String) -> SavedPermissionsInventory? {
        let url = file(for: computerID)
        guard let data = try? Data(contentsOf: url),
              var saved = try? JSONDecoder().decode(SavedPermissionsInventory.self, from: data) else { return nil }
        // An older build may have left out what it couldn't read. The computer
        // would answer "unchanged" to that inventory's version, and what is
        // missing would never come.
        if saved.readByBuild != build { saved.requiresFullRead = true }
        let sanitized = saved.withoutSensitiveGrants()
        if sanitized.removedEmailRows { store(sanitized.inventory, at: url) }
        return sanitized.inventory
    }

    func write(_ inventory: SavedPermissionsInventory, computerID: String) {
        // An older page can finish its name lookup after a newly opened page has checked again.
        if let current = read(computerID: computerID), current.checkedAt > inventory.checkedAt { return }
        var inventory = inventory.withoutSensitiveGrants().inventory
        inventory.readByBuild = build
        store(inventory, at: file(for: computerID))
    }

    func clear() { try? FileManager.default.removeItem(at: directory) }

    private func store(_ inventory: SavedPermissionsInventory, at url: URL) {
        guard let data = try? JSONEncoder().encode(inventory) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func file(for computerID: String) -> URL {
        let name = SHA256.hash(data: Data(computerID.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(name).json", directoryHint: .notDirectory)
    }
}
