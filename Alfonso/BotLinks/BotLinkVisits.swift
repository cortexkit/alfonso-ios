import Foundation
import Observation
import SignedKit
import UIKit

@MainActor @Observable
final class BotLinkVisits {
    struct Peer: Sendable {
        let key: String
        let name: String
        let client: any BotLinksConnection
        let isLive: @Sendable () -> Bool
    }

    private struct Key: Hashable {
        let fonso: String
        let computer: String
    }

    private struct Held {
        let driver: BotLinksDriver
        var visits: Set<UUID>
    }

    private(set) var homes: [String: String] = [:]
    private var held: [Key: Held] = [:]
    private var retiring: [UUID: BotLinksDriver] = [:]
    private var peers: [String: Peer] = [:]
    private let hands: any BotLinksHands
    private let clock: SendingClock
    private let languages: [String]
    private let account: RevocableLease
    private var stopped = false
    private var isInFront = true
    @ObservationIgnored private var foreground: Task<Void, Never>?
    @ObservationIgnored private var background: Task<Void, Never>?

    init(hands: any BotLinksHands, account: RevocableLease, clock: SendingClock = .init(),
         languages: [String] = Bundle.main.preferredLocalizations) {
        self.hands = hands
        self.clock = clock
        self.languages = languages
        self.account = account
        foreground = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.willEnterForegroundNotification) {
                self?.becameActive()
            }
        }
        background = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didEnterBackgroundNotification) {
                self?.wentAway()
            }
        }
    }

    isolated deinit { stop() }

    func know(_ peers: [Peer]) {
        guard !stopped else { return }
        let next = Dictionary(peers.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        self.peers = next
        for (key, one) in Array(held) where next[key.computer]?.client !== one.driver.client {
            held[key] = nil
            one.driver.stop()
        }
        for (id, one) in Array(retiring) where next[one.fonso.computer.id]?.client !== one.client {
            retiring[id] = nil
            one.stop()
        }
    }

    func fleet(_ places: [String: String]) {
        guard !stopped else { return }
        for (fonso, computer) in places where homes[fonso] != computer {
            homes[fonso] = computer
            for (key, value) in Array(held) where key.fonso == fonso && key.computer != computer {
                held[key] = nil
                let id = UUID()
                retiring[id] = value.driver
                value.driver.onIdle = { [weak self] in self?.releaseRetired(id) }
                value.driver.retireForMove()
            }
        }
    }

    func visit(fonso: String, name: String, computer: String, token: UUID) -> BotLinksDriver? {
        guard !stopped, account.isLive, let peer = peers[computer], peer.isLive(),
              homes[fonso].map({ $0 == computer }) != false else { return nil }
        let key = Key(fonso: fonso, computer: computer)
        if let one = held[key] {
            held[key]?.visits.insert(token)
            one.driver.visit(token)
            return one.driver
        }
        let turn = held.first { $0.key.fonso == fonso }?.value.driver.turn
            ?? retiring.values.first { $0.fonso.id == fonso }?.turn ?? BotLinksTurn()
        let identity = BotLinks.Fonso(id: fonso, name: name, computer: .init(id: peer.key, name: peer.name))
        guard let driver = try? BotLinksDriver(fonso: identity, client: peer.client, hands: hands, turn: turn,
                                               languages: languages, clock: clock, mayUsePairing: { [account] in
                                                   account.isLive && peer.isLive()
                                               }) else { return nil }
        held[key] = Held(driver: driver, visits: [token])
        driver.onIdle = { [weak self] in self?.releaseIdle(key) }
        driver.visit(token)
        if !isInFront { driver.wentAway() }
        return driver
    }

    func leave(_ driver: BotLinksDriver, token: UUID) {
        let key = Key(fonso: driver.fonso.id, computer: driver.fonso.computer.id)
        guard held[key]?.driver === driver else { return }
        held[key]?.visits.remove(token)
        driver.leave(token)
        releaseIdle(key)
    }

    func pairedPeer(_ key: String) -> Peer? {
        guard !stopped, account.isLive, let peer = peers[key], peer.isLive() else { return nil }
        return peer
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        foreground?.cancel()
        background?.cancel()
        for one in held.values { one.driver.stop() }
        for one in retiring.values { one.stop() }
        held.removeAll()
        retiring.removeAll()
        homes.removeAll()
        peers.removeAll()
    }

    func becameActive() {
        isInFront = true
        for one in held.values { one.driver.becameActive() }
        for one in retiring.values { one.becameActive() }
    }

    func wentAway() {
        isInFront = false
        for one in held.values { one.driver.wentAway() }
        for one in retiring.values { one.wentAway() }
    }

    private func releaseIdle(_ key: Key) {
        startLeftovers(for: key.fonso)
        guard let one = held[key], one.visits.isEmpty, !one.driver.isWorking, !one.driver.hasLeftovers else { return }
        held[key] = nil
        one.driver.stop()
    }

    private func releaseRetired(_ id: UUID) {
        guard let one = retiring[id] else { return }
        startLeftovers(for: one.fonso.id)
        guard !one.isWorking, !one.hasLeftovers else { return }
        retiring[id] = nil
        one.stop()
    }

    private func startLeftovers(for fonso: String) {
        let drivers = held.values.map(\.driver) + Array(retiring.values)
        for driver in drivers where driver.fonso.id == fonso && driver.hasLeftovers {
            if driver.startLeftovers() { break }
        }
    }
}
