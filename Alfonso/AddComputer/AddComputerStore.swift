import Foundation

/// What is kept of a new computer after the person's yes, so that a restart loses nothing. It has names and public keys, but no code and
/// nothing that opens anything.
struct AddComputerRecord: Codable, Equatable, Sendable {
    let request: String
    let account: String
    /// The shared rules' own text. Only they read it. Nil once they are done, while this phone still has to hear whether the computer joined.
    var text: String?
    /// The new computer's key and what it calls itself.
    let computer: String
    /// Its other key. The account's signed list has both.
    let ed25519: String
    let name: String
    /// The new computer's id, which its alerts carry.
    let machineID: String
    /// Under which the account's signed list has it once it has joined: this request, or an earlier one if it was in the account before.
    let enrollment: String
    /// The signed approval for the account. Nil when the computer is in the account already and only gets connected.
    var approval: Data?
    /// What the other computers get. It exists once the new computer has confirmed that it stored the yes.
    var statements: Data?
    /// The key of this phone's earlier entry for the same computer.
    var replaces: String?
    /// This phone had the computer before, so a connection with it isn't a new one.
    var wasPaired = false
    /// It stands in this phone's own list.
    var isTakenIn = false
    /// When it was taken in, by the phone's clock.
    var takenInAtMs: Int64?
    /// The person wants to take it back, and the service hasn't said yet what came of that.
    var isWantedBack = false

    var keys: AddComputerMember { .init(deviceKey: computer, ed25519: ed25519) }
}

/// One file for each new computer. A file that can't be read is deleted, which approves nothing.
struct AddComputerStore: Sendable {
    let folder: URL

    func load() -> [AddComputerRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { file in
            // Before the phone's first unlock the file is there and can't be opened. It stays for later.
            guard let data = try? Data(contentsOf: file) else { return nil }
            if let record = try? JSONDecoder().decode(AddComputerRecord.self, from: data) { return record }
            try? FileManager.default.removeItem(at: file)
            return nil
        }
    }

    func save(_ record: AddComputerRecord) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: file(record.request), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func load(_ request: String) -> AddComputerRecord? {
        (try? Data(contentsOf: file(request))).flatMap { try? JSONDecoder().decode(AddComputerRecord.self, from: $0) }
    }

    func edit(_ request: String, _ change: (inout AddComputerRecord) -> Void) {
        guard let before = load(request) else { return }
        var now = before
        change(&now)
        if now != before { try? save(now) }
    }

    /// The same computer can be added or paired once more while an earlier request about it is still open. What becomes of that one must not touch
    /// the new pairing. `request` is the one by which it was added now, or nil if it was paired in another way.
    func isPairedAnew(_ computer: String, by request: String?) {
        for record in load() where record.request != request {
            if record.computer == computer {
                if record.isTakenIn { remove(record.request) }
            } else if record.replaces == computer {
                edit(record.request) { $0.replaces = nil }
            }
        }
    }

    func remove(_ request: String) { try? FileManager.default.removeItem(at: file(request)) }

    func forget() { try? FileManager.default.removeItem(at: folder) }

    /// A request's id has only capital letters and digits.
    private func file(_ request: String) -> URL { folder.appendingPathComponent(request + ".json") }
}
