import Foundation

/// Takes back messages of the person's: ones that were refused, ones that
/// nobody can say arrived, and ones that still wait for the Fonso. The chat's
/// list keeps such a message on every device until somebody does.
///
/// A message that was refused goes from this screen at once, and comes back if
/// the computer can't be reached. One that waits stays in sight until the
/// computer has answered, because the Fonso may get it first.
@MainActor
final class ChatTakeBack {
    /// Why a waiting message wasn't taken back.
    enum Stay: String {
        /// The Fonso has it.
        case delivered
        /// It goes on waiting, and the person can try again.
        case unavailable
        /// It goes on waiting: this program can't give a message back.
        case unsupported
        /// Nobody can say yet. The chat's list will.
        case unknown
    }

    /// The names that aren't drawn any more.
    private(set) var names: Set<String> = []
    /// The waiting messages whose answer is on its way.
    private(set) var asking: Set<String> = []
    /// The ones among them that take long enough to say so.
    private(set) var slow: Set<String> = []
    /// Waiting messages that aren't to be asked for again: the Fonso has them,
    /// its program can't give them back, or nobody can say yet.
    private(set) var stays: [String: Stay] = [:]
    var onChange: (() -> Void)?

    private let client: any ManagementClient
    private let session: String
    private let harness: String
    /// What was asked for since the list was opened. A failure isn't tried
    /// again with every change of the chat.
    private var asked: Set<String> = []
    private var tasks: [UUID: Task<Void, Never>] = [:]

    private struct Reply: Decodable {
        let gone: [String]
        /// A computer that only takes back refused messages gives no reasons.
        var stays: [String: String]?
    }
    /// The computer takes no more names than this in one question.
    private static let mostAtOnce = 100
    /// How long an answer may take before the message says that it's awaited.
    static let quietTime: Duration = .milliseconds(600)

    init(client: any ManagementClient, session: String, harness: String) {
        self.client = client
        self.session = session
        self.harness = harness
    }

    /// The person deleted these, or wrote them anew.
    func take(_ new: Set<String>) {
        guard !new.isEmpty else { return }
        names.formUnion(new)
        asked.formUnion(new)
        onChange?()
        let id = UUID()
        tasks[id] = Task { [weak self, client, session, harness] in
            var gone: Set<String> = []
            let sorted = new.sorted()
            for start in stride(from: 0, to: sorted.count, by: Self.mostAtOnce) {
                let reply = await Self.ask(for: Array(sorted[start...].prefix(Self.mostAtOnce)),
                                           client: client, session: session, harness: harness)
                gone.formUnion(reply?.gone ?? [])
            }
            guard let self, !Task.isCancelled else { return }
            tasks[id] = nil
            let left = new.subtracting(gone)
            guard !left.isEmpty else { return }
            names.subtract(left)
            onChange?()
        }
    }

    /// Asks for a message that waits. `answered` gets nil once the computer has
    /// taken it back, and otherwise why it stays.
    func takeWaiting(_ name: String, answered: @escaping (Stay?) -> Void) {
        guard stays[name] == nil, asking.insert(name).inserted else { return }
        let id = UUID()
        let quiet = Task { [weak self] in
            try? await Task.sleep(for: Self.quietTime)
            guard let self, !Task.isCancelled, asking.contains(name) else { return }
            slow.insert(name)
            onChange?()
        }
        tasks[id] = Task { [weak self, client, session, harness] in
            let reply = await Self.ask(for: [name], client: client, session: session, harness: harness)
            quiet.cancel()
            guard let self, !Task.isCancelled else { return }
            tasks[id] = nil
            asking.remove(name)
            slow.remove(name)
            if reply?.gone.contains(name) == true {
                names.insert(name)
                answered(nil)
            } else {
                // Without an answer, or with a reason this app doesn't know,
                // only the list can say what became of it.
                let stay = reply?.stays?[name].flatMap(Stay.init) ?? .unknown
                if stay != .unavailable { stays[name] = stay }
                answered(stay)
            }
            onChange?()
        }
    }

    /// Whether the person may ask for a waiting message now.
    func mayAsk(for name: String) -> Bool { stays[name] == nil && !asking.contains(name) }

    /// Whether the message says that its answer is awaited.
    func isAwaited(_ name: String) -> Bool { slow.contains(name) || stays[name] == .unknown }

    /// Only these messages still wait, so nothing is left to say of the others.
    func forgetStays(except waiting: Set<String>) {
        guard !stays.isEmpty else { return }
        stays = stays.filter { waiting.contains($0.key) }
    }

    /// Takes back what a newer message replaced, once for each opening of the
    /// chat: the app may have closed before the computer heard of it.
    func takeReplaced(_ replaced: Set<String>) { take(replaced.subtracting(asked)) }

    /// The computer said anew how the chat stands.
    func listOpened() { asked = names }

    func cancel() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        asking.removeAll()
        slow.removeAll()
    }

    /// The answer is the same when it's asked for again, so a lost one is.
    private static func ask(for names: [String], client: any ManagementClient, session: String, harness: String) async -> Reply? {
        for attempt in 0...2 {
            do {
                let data = try await client.call(method: FedOperation.sessionChatTakeBack.rawValue, params: [
                    "session": session, "harness": harness, "ids": names,
                ])
                return try JSONDecoder().decode(Reply.self, from: data)
            } catch {
                guard !Task.isCancelled, error.managementCode == nil, attempt < 2 else { return nil }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return nil
    }
}

extension ChatTakeBack.Stay {
    /// What the person is told, unless the message itself says it.
    func words(agentName: String) -> String? {
        switch self {
        case .delivered: String(localized: .Chat.takeBackLate(name: agentName))
        case .unavailable: String(localized: .Chat.takeBackFailed)
        case .unsupported: String(localized: .Chat.takeBackUnsupported(name: agentName))
        case .unknown: nil
        }
    }
}
