import Foundation
import SignedKit

@MainActor
enum BotLinksListRead {
    enum Result: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        case notOffered, unavailable, said(String)

        var description: String { String(describing: Self.self) }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    static func read(on client: any BotLinksConnection, hands: any BotLinksHands, reach: Bool) async -> Result {
        guard !Task.isCancelled else { return .unavailable }
        if reach, client.presenceSessionSerial() == nil { await client.reach() }
        guard !Task.isCancelled, let offer = await hands.offers(on: client),
              client.presenceSessionSerial() == offer.session else { return .unavailable }
        guard offer.chats else { return .notOffered }
        let answer = await hands.read(.chatBotsList, fonso: "", on: client, session: offer.session)
        guard !Task.isCancelled, client.presenceSessionSerial() == offer.session,
              case .body(let body) = answer else { return .unavailable }
        return .said(body)
    }

    /// A computer that doesn't answer must not hold up the confirmation or discard other computers' answers.
    @MainActor final class Fleet {
        private var reply: CheckedContinuation<[Int: Result], Never>?
        private var answers: [Int: Result] = [:]
        private var tasks: [Task<Void, Never>] = []

        func read(_ peers: [BotLinkVisits.Peer], hands: any BotLinksHands, within limit: Duration) async -> [Int: Result] {
            guard !peers.isEmpty else { return [:] }
            return await withTaskCancellationHandler {
                await withCheckedContinuation { reply in
                    self.reply = reply
                    if Task.isCancelled { finish(); return }
                    for (index, peer) in peers.enumerated() {
                        tasks.append(Task { [weak self] in
                            let answer = peer.isLive() ? await BotLinksListRead.read(on: peer.client, hands: hands, reach: true) : .unavailable
                            guard let self, self.reply != nil, !Task.isCancelled else { return }
                            self.answers[index] = peer.isLive() ? answer : .unavailable
                            if self.answers.count == peers.count { self.finish() }
                        })
                    }
                    tasks.append(Task { [weak self] in
                        do { try await Task.sleep(for: limit) } catch { return }
                        self?.finish()
                    })
                }
            } onCancel: { [weak self] in
                Task { @MainActor in self?.finish() }
            }
        }

        private func finish() {
            guard let reply else { return }
            self.reply = nil
            for task in tasks { task.cancel() }
            tasks.removeAll()
            reply.resume(returning: answers)
            answers.removeAll()
        }
    }
}

@MainActor
struct BotLinksMoveNotice: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let fonso: BotLinks.Fonso
    private let client: any BotLinksConnection
    private let session: UInt64
    private let body: String

    nonisolated var description: String { String(describing: Self.self) }
    nonisolated var debugDescription: String { description }
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }

    static func read(fonso id: String, name: String, computerName: String, on client: any BotLinksConnection,
                     hands: any BotLinksHands = AppBotLinksHands()) async -> Self? {
        guard let key = client.computerID, let session = client.presenceSessionSerial(),
              case .said(let body) = await BotLinksListRead.read(on: client, hands: hands, reach: false),
              client.presenceSessionSerial() == session else { return nil }
        return Self(fonso: .init(id: id, name: name, computer: .init(id: key, name: computerName)),
                    client: client, session: session, body: body)
    }

    func sentence(to target: BotLinks.Computer, on source: any BotLinksConnection,
                  languages: [String] = Bundle.main.preferredLocalizations) -> SharedSentence? {
        guard source === client, source.presenceSessionSerial() == session else { return nil }
        return try? BotLinks.stayBehind(fonso, body: body, to: target, languages: languages)
    }
}

/// A confirmation uses the lists read for the credential being deleted, not the lists shown by an open Bot Links page.
@MainActor
final class BotLinksTokenDeletion: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    enum Preparation { case ordinary, prompt(BotLinksTokenDeletion), unavailable }
    enum Result { case proceed, notSent, keep([SharedSentence]) }

    let words: BotLinks.DeletingToken
    private let removal: BotLinks.Removal?
    private let recipient: BotLinkVisits.Peer?
    private let key: String
    private let hands: any BotLinksHands
    private let clock: SendingClock
    private var started = false

    nonisolated var description: String { String(describing: Self.self) }
    nonisolated var debugDescription: String { description }
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }

    private init(words: BotLinks.DeletingToken, removal: BotLinks.Removal?, recipient: BotLinkVisits.Peer?,
                 key: String, hands: any BotLinksHands, clock: SendingClock) {
        self.words = words
        self.removal = removal
        self.recipient = recipient
        self.key = key
        self.hands = hands
        self.clock = clock
    }

    static func canBeBotToken(_ provider: String) -> Bool {
        ["telegram-bot", "discord-bot", "slack-bot"].contains(provider)
    }

    static func prepare(provider: String, key: String, peers: [BotLinkVisits.Peer], isEveryonePaired: Bool,
                        names: [String: String], languages: [String] = Bundle.main.preferredLocalizations,
                        hands: any BotLinksHands = AppBotLinksHands(), clock: SendingClock = .init(),
                        readLimit: Duration = .seconds(10)) async -> Preparation {
        guard canBeBotToken(provider) else { return .ordinary }
        let readings = await BotLinksListRead.Fleet().read(peers, hands: hands, within: readLimit)
        guard !Task.isCancelled else { return .unavailable }
        var everyone = isEveryonePaired
        var lists: [BotLinks.Reading] = []
        for (index, peer) in peers.enumerated() {
            guard peer.isLive(), let answer = readings[index] else { everyone = false; continue }
            switch answer {
            case .said(let body): lists.append(.init(computer: .init(id: peer.key, name: peer.name), body: body))
            case .notOffered: break
            case .unavailable: everyone = false
            }
        }
        do {
            let (words, removal) = try BotLinks.deletingToken(provider: provider, credential: key, lists: lists,
                                                              isEveryone: everyone, names: names, languages: languages)
            guard let words else { return .ordinary }
            let recipient = words.remove.flatMap { request in peers.first { $0.key == request.computer } }
            if words.remove != nil, recipient == nil { return .unavailable }
            return .prompt(Self(words: words, removal: removal, recipient: recipient, key: key, hands: hands, clock: clock))
        } catch { return .unavailable }
    }

    func removeBot(mayLeave: @escaping @Sendable () -> Bool) async -> Result {
        guard !started, mayLeave(), !Task.isCancelled else { return .notSent }
        started = true
        guard let request = words.remove else { return .proceed }
        guard let removal, let recipient, request.part == "wernicke", request.operation == FedOperation.chatBotsRemove.rawValue,
              let send = Self.send(request) else { return .notSent }
        let live: @Sendable () -> Bool = { mayLeave() && recipient.isLive() && !Task.isCancelled }
        if recipient.client.presenceSessionSerial() == nil { await recipient.client.reach() }
        guard live(), let offer = await hands.offers(on: recipient.client), offer.chats, live() else { return .notSent }
        let start = clock.steady()
        guard let answer = await hands.sendIfDispatched(send, on: recipient.client, session: offer.session, mayLeave: live) else { return .notSent }
        var list: String?
        if case .lost = answer {
            let (deadline, overflow) = start.addingReportingOverflow(Int64(clamping: request.waitMs))
            guard !overflow, live() else { return .keep([]) }
            do { try await clock.sleep(until: deadline) } catch { return .keep([]) }
            guard live() else { return .keep([]) }
            if case .said(let body) = await BotLinksListRead.read(on: recipient.client, hands: hands, reach: true) { list = body }
        }
        guard live(), case .after(let result) = try? removal.answered(answer, at: clock.steady(), list: list) else { return .keep([]) }
        if result.after.delete == key || result.isGone == true { return .proceed }
        return .keep(result.after.sentences)
    }

    private static func send(_ request: BotLinks.DeletingToken.Request) -> BotLinks.Send? {
        // The continuation request has no page button and therefore no numbered press or auto-start check.
        struct Send: Encodable {
            let number: UInt64 = 0
            let part: String
            let operation: String
            let body: String
            let waitMs: UInt64
            let checks = false
        }
        guard let encoded = try? JSONEncoder().encode(Send(part: request.part, operation: request.operation,
                                                            body: request.body, waitMs: request.waitMs)) else { return nil }
        return try? JSONDecoder().decode(BotLinks.Send.self, from: encoded)
    }
}
