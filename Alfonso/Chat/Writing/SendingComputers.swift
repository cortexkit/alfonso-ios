import Foundation

/// What one session with a computer can do for messages that wait to be sent.
struct SendingSession: Equatable, Sendable {
    /// What a computer's chat service says when it wakes a sleeping Fonso itself.
    static let wakesSleeping = "wakes-sleeping/v1"
    /// What the service of the Fonsos says when it takes the age of a message, so that one from before a sleep doesn't end that sleep.
    static let takesAge = "person-wrote/v1"

    /// Another one for each session, also with the same computer.
    let serial: UInt64
    /// Whether the computer has said both `wakesSleeping` and `takesAge`. Otherwise this phone wakes the Fonso.
    var wakesSleeping = false
    /// The most bytes of one piece of a chat's file. Nil when the computer takes no files in a chat at the moment.
    var pieceBytes: Int? = nil
    /// Nil when the computer takes no photos for questions at the moment.
    var photos: Photos? = nil

    /// How a photo for a question goes.
    enum Photos: Equatable, Sendable { case asText, pieces(maxBytes: Int) }
}

/// A paired computer, as the rules for sending see it.
protocol SendingComputer: AnyObject, ManagementCatalogSource {
    /// Nil without a session. Never opens one.
    func sendingSession() async -> SendingSession?
    func reach() async
}

extension FedManagementClient: SendingComputer {}

/// Follows which of the paired computers can be reached, for the rules for sending.
@MainActor
final class SendingComputers {
    enum Standing: Equatable, Sendable {
        case here(SendingSession)
        case away
        /// Not paired any more, by either side.
        case notPaired
    }

    /// Told for each new session, for each change of what one can do, and when one ends.
    var onChange: (String, Standing) -> Void = { _, _ in }

    private let hasEnded: (String) -> Bool
    private var followed: [String: (client: any SendingComputer, task: Task<Void, Never>)] = [:]
    private var standings: [String: Standing] = [:]
    /// Whether `followed` are all paired computers there are.
    private var knowsAll = false

    init(hasEnded: @escaping (String) -> Bool = { EndedPairings.computers().contains($0) }) { self.hasEnded = hasEnded }

    isolated deinit { for (_, task) in followed.values { task.cancel() } }

    /// `areAll` is false when the phone couldn't read which computers it is paired with. A computer that is missing
    /// here may still be paired then, so the messages for it go on waiting.
    func follow(_ clients: [any SendingComputer], areAll: Bool = true) {
        knowsAll = areAll
        var now: [String: any SendingComputer] = [:]
        for client in clients { if let id = client.computerID { now[id] = client } }
        for (id, old) in followed where now[id].map({ ObjectIdentifier($0) != ObjectIdentifier(old.client) }) ?? true {
            old.task.cancel()
            followed[id] = nil
            if now[id] == nil { say(id, areAll ? .notPaired : .away) }
        }
        for (id, client) in now where followed[id] == nil {
            followed[id] = (client, Task { [weak self] in
                // The first one comes at once.
                for await _ in await client.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true) {
                    let session = await client.sendingSession()
                    guard !Task.isCancelled, let self else { return }
                    say(id, hasEnded(id) ? .notPaired : session.map(Standing.here) ?? .away)
                }
            })
        }
    }

    /// How a computer stands. One that was never paired, or not any more, is `notPaired`.
    func standing(of id: String) -> Standing { standings[id] ?? (knowsAll && followed[id] == nil ? .notPaired : .away) }

    var all: [String: Standing] { standings }

    func client(_ id: String) -> (any SendingComputer)? { followed[id]?.client }

    /// Something waits for this computer. In the front the pages' own reads keep the connections open; behind it, nobody else asks for one.
    func reach(_ id: String) {
        guard let client = followed[id]?.client else {
            // It was removed while the app was closed or about to be.
            if knowsAll { say(id, .notPaired) }
            return
        }
        guard standing(of: id) == .away else { return }
        Task { await client.reach() }
    }

    private func say(_ id: String, _ standing: Standing) {
        guard standings[id] != standing else { return }
        standings[id] = standing
        onChange(id, standing)
    }
}
