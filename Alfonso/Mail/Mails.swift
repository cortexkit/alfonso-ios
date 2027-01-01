import Foundation
import SignedKit
import UIKit

/// Ties drivers to visits and to this account. Only a change with an outstanding outcome outlives its visits.
@MainActor
final class Mails {
    struct Peer: Sendable {
        let key: String
        let machine: String?
        let name: String
        let signsIn: Bool
        let client: (any MailConnection)?
        let isLive: @Sendable () -> Bool
    }

    private struct Following {
        var peer: Peer
        var task: Task<Void, Never>?
        var offers: MailOffers?
    }

    private struct Held {
        let driver: MailDriver
        var visits: Set<UUID>
    }

    private let hands: any MailHands
    private let clock: SendingClock
    private let languages: [String]
    private let tablet: Bool
    private var held: [String: Held] = [:]
    private var following: [String: Following] = [:]
    private var remembered: [String: [MailPage.Part]] = [:]
    private var names: [MailPage.Fonso] = []
    private var homes: [String: String] = [:]
    private var completeFleet: Set<String>?
    private var backgrounded: Int64?
    private var stopped = false
    private var foreground: Task<Void, Never>?
    private var background: Task<Void, Never>?

    init(hands: any MailHands, clock: SendingClock = .init(), languages: [String] = Bundle.main.preferredLocalizations,
         tablet: Bool = UIDevice.current.userInterfaceIdiom == .pad) {
        self.hands = hands
        self.clock = clock
        self.languages = languages
        self.tablet = tablet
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

    isolated deinit { endFollowing() }

    func visit(_ fonso: MailPage.Fonso, token: UUID) -> MailDriver? {
        guard !stopped else { return nil }
        if let driver = held[fonso.id]?.driver {
            held[fonso.id]?.visits.insert(token)
            return driver
        }
        guard let driver = try? MailDriver(fonso: fonso, hands: hands, languages: languages, tablet: tablet, clock: clock) else { return nil }
        held[fonso.id] = .init(driver: driver, visits: [token])
        driver.onIdle = { [weak self] in self?.releaseIdle(fonso.id) }
        driver.know(computers)
        driver.named(names)
        driver.homeIs(machine(for: homes[fonso.id]))
        return driver
    }

    func leave(_ fonso: String, token: UUID) {
        held[fonso]?.visits.remove(token)
        releaseIdle(fonso)
    }

    func fleet(_ fonsos: [MailPage.Fonso], homes: [String: String], complete: Bool) {
        guard !stopped else { return }
        names = fonsos.sorted { $0.id < $1.id }
        self.homes = homes
        let previous = completeFleet
        completeFleet = complete ? Set(names.map(\.id)) : nil
        if let completeFleet, completeFleet != previous { hands.retain(only: completeFleet) }
        for (id, one) in Array(held) {
            one.driver.named(names)
            one.driver.homeIs(machine(for: homes[id]))
        }
    }

    func know(_ peers: [Peer]) {
        guard !stopped else { return }
        let peers = Self.uniqueMachines(peers)
        let keys = Set(peers.map(\.key))
        for key in Array(following.keys) where !keys.contains(key) {
            following.removeValue(forKey: key)?.task?.cancel()
        }
        for peer in peers {
            if let old = following[peer.key], old.peer.client === peer.client {
                following[peer.key]?.peer = peer
                continue
            }
            following[peer.key]?.task?.cancel()
            let task = peer.client.map { client in
                Task { [weak self] in
                    for await _ in await client.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true) {
                        let offers = await client.mailOffers()
                        guard !Task.isCancelled else { break }
                        self?.read(offers, on: peer.key, client: client)
                    }
                }
            }
            following[peer.key] = .init(peer: peer, task: task, offers: nil)
        }
        publish()
    }

    static func uniqueMachines(_ peers: [Peer]) -> [Peer] {
        let known = peers.filter { $0.machine?.isEmpty == false }
        let grouped = Dictionary(grouping: known, by: \.machine)
        return known.filter { grouped[$0.machine]?.count == 1 }
    }

    func wentAway() { backgrounded = clock.steady() }

    func becameActive() {
        guard let backgrounded else { return }
        self.backgrounded = nil
        if clock.steady() - backgrounded > 30_000 {
            for one in Array(held.values) { one.driver.send(.online) }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        endFollowing()
        for one in held.values { one.driver.stop() }
        held.removeAll()
        remembered.removeAll()
        hands.clear()
    }

    private func endFollowing() {
        foreground?.cancel()
        background?.cancel()
        for one in following.values { one.task?.cancel() }
    }

    private func releaseIdle(_ fonso: String) {
        guard let one = held[fonso], one.visits.isEmpty, !one.driver.turn.isChanging || !one.driver.available else { return }
        held[fonso] = nil
        one.driver.stop()
        if let completeFleet, !completeFleet.contains(fonso) { hands.keep(nil, for: fonso) }
    }

    private func read(_ offers: MailOffers?, on key: String, client: any MailConnection) {
        guard !stopped, following[key]?.peer.client === client else { return }
        let installed = offers.flatMap { $0.session == client.presenceSessionSerial() ? $0 : nil }
        if let installed { remembered[key] = installed.parts }
        guard following[key]?.offers != installed else { return }
        following[key]?.offers = installed
        publish()
    }

    private func publish() {
        let input = computers
        for (id, one) in Array(held) {
            one.driver.know(input)
            one.driver.homeIs(machine(for: homes[id]))
        }
    }

    private var computers: [MailDriver.Computer] {
        following.values.compactMap { one in
            guard let machine = one.peer.machine else { return nil }
            return .init(key: one.peer.key, client: one.peer.client, offers: one.offers, isLive: one.peer.isLive,
                         page: .init(key: machine, name: one.peer.name, answers: one.offers != nil,
                                     parts: remembered[one.peer.key] ?? [], signsIn: one.peer.signsIn))
        }.sorted { $0.page.key < $1.page.key }
    }

    private func machine(for key: String?) -> String? { key.flatMap { following[$0]?.peer.machine } }
}
