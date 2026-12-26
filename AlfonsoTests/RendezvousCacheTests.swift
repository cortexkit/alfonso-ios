import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The rendezvous control socket is held across dials rather than rebuilt per
/// dial, and which states count as reusable decides whether that is a saving or
/// a source of silent failures.
struct RendezvousReuseTests {

    /// Only a ready socket may be reused.
    ///
    /// Every other state is either still becoming ready or already finished. The
    /// dangerous one is `resyncing`: it is re-establishing itself, so a relay
    /// open sent into it goes to a socket being replaced and is simply lost —
    /// no error, no reply, just a dial that never completes.
    @Test func onlyAReadySocketIsReused() {
        #expect(FedManagementClient.isRendezvousUsable(.ready))

        for state: FedRendezvousState in [
            .disconnected, .connecting, .awaitingHelloChallenge,
            .awaitingBarrier, .resyncing, .failed("boom"),
        ] {
            #expect(FedManagementClient.isRendezvousUsable(state) == false,
                    "\(state) must not be reused")
        }
    }

    /// A locked-out socket is never reused.
    ///
    /// Lockout means the server rejected a signature, so the socket will not
    /// serve anything — reusing it would turn a trust failure into a hang.
    @Test func aLockedOutSocketIsNotReused() {
        #expect(FedManagementClient.isRendezvousUsable(
            .lockout(.invalidSignature)) == false)
    }
}

/// The socket's rules must be INVOKED, not merely correct.
///
/// Reuse, one open for concurrent callers, closing a socket before replacing
/// it, and closing only the socket a caller used are `SharedSocket`'s rules,
/// run with stand-in sockets in `SharedSocketTests`. What can't run without
/// the Keychain, a device token and a reachable server is the wiring: the
/// client gets its socket through the shared holder and refreshes it through
/// `invalidate`, and the holder reuses only a ready socket and closes what it
/// replaces. This reads the source instead. Each check first runs on a sample
/// holding every piece, which must pass, and on one missing a piece, which
/// must fail, so a check that matches nothing can't pass.
struct RendezvousCacheCallSiteTests {

    @Test func theClientUsesTheSharedSocketsRules() throws {
        func wired(client: String, link: String) -> Bool {
            client.contains("let (socket, reused) = try await link.rendezvous.socket {")
                && client.contains("await link.rendezvous.invalidate(used)")
                && link.contains("isUsable: { FedManagementClient.isRendezvousUsable(await $0.state) }")
                && link.contains("close: { await $0.disconnect() })")
        }
        let goodClient = """
            let (socket, reused) = try await link.rendezvous.socket {
            await link.rendezvous.invalidate(used)
            """
        let goodLink = """
            isUsable: { FedManagementClient.isRendezvousUsable(await $0.state) },
            close: { await $0.disconnect() })
            """
        #expect(wired(client: goodClient, link: goodLink))
        #expect(!wired(
            client: goodClient.replacingOccurrences(of: "await link.rendezvous.invalidate(used)", with: ""),
            link: goodLink), "the check passes a refresh that forgets the socket it used")
        #expect(!wired(client: goodClient, link: "isUsable: { _ in true },\nclose: { await $0.disconnect() })"),
                "the check passes a holder that reuses a socket in any state")

        #expect(wired(client: try clientSource(), link: try source("Alfonso/Fed/PhoneLink.swift")), """
            the client doesn't get its rendezvous socket through the shared \
            holder, or the holder isn't built to reuse only a ready socket and \
            close what it replaces
            """)
    }

    /// The scan must be reading the real file, or every check above passes over
    /// an empty string.
    @Test func theScanReachesTheClientSource() throws {
        let source = try clientSource()
        #expect(source.count > 5_000, "expected the client source, read \(source.count) characters")
        #expect(source.contains("actor FedManagementClient"))
        #expect(source.contains("private func ensureRendezvous("))
    }

    private func clientSource() throws -> String {
        try source("Alfonso/Fed/FedManagementClient.swift")
    }

    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }
}

/// Every paired computer's client shares one `PhoneLink`, and a change that
/// leaves the rendezvous socket stale for every computer reaches every client
/// and closes the shared socket once.
@MainActor
struct SharedLinkTests {
    @Test func everyComputersClientSharesOneLink() throws {
        let studio = PairedComputer(peerPublicKeyHex: String(repeating: "ab", count: 32), name: "studio")
        let vm = PairedComputer(peerPublicKeyHex: String(repeating: "cd", count: 32), name: "vm")
        let typing = PairedComputer(peerPublicKeyHex: "abab", name: "typing")
        let again = PairedComputer(peerPublicKeyHex: String(repeating: "AB", count: 32), name: "studio again")
        let transport = AppEnvironment.transport(
            account: FedSettings(), computers: [typing, studio, vm, again])

        #expect(transport.computers.map(\.computer.name) == ["studio", "vm"],
                "a half-typed key or a second copy of a key got a client")
        let link = try #require(transport.link)
        // Identity comparisons are made outside `#expect`: its expansion of
        // `===` on an actor reference crashes the compiler.
        let sharesOneLink = transport.computers.allSatisfy { $0.client.link === link }
        #expect(sharesOneLink, "a computer's client has its own link")
        let readsFirst = transport.computers.first.map { (transport.client as AnyObject) === $0.client } ?? false
        #expect(readsFirst, "the fallback client isn't the first computer's")
        // Each client names the computer it reaches, which an unsent message
        // records so it is sent to that computer after a restart.
        #expect(transport.computers.map { $0.client.computerID } == [studio.id, vm.id],
                "a client doesn't name the computer it reaches")
    }

    @Test func noCompleteComputerMeansFixtures() {
        let transport = AppEnvironment.transport(
            account: FedSettings(), computers: [PairedComputer(peerPublicKeyHex: "abab", name: "typing")])
        #expect(transport.client is FixtureManagementClient)
        #expect(transport.computers.isEmpty)
    }

    /// A new transport keeps the previous one's link, and with it the one
    /// transport state store, while the identity namespace is the same, even
    /// through a transport with no computer. SubcFed locks a store's folder,
    /// so a second store for it would be refused while a screen still holds
    /// a client of the previous transport.
    @Test func aNewTransportKeepsTheLinkOfTheSameNamespace() throws {
        let studio = PairedComputer(peerPublicKeyHex: String(repeating: "ab", count: 32), name: "studio")
        let vm = PairedComputer(peerPublicKeyHex: String(repeating: "cd", count: 32), name: "vm")
        var home = FedSettings()
        home.stateStoreNamespace = "home"
        let first = try #require(AppEnvironment.transport(account: home, computers: [studio]).link)

        let paired = try #require(
            AppEnvironment.transport(account: home, computers: [studio, vm], reusing: first).link)
        let none = try #require(AppEnvironment.transport(account: home, computers: [], reusing: paired).link)
        let again = try #require(AppEnvironment.transport(account: home, computers: [vm], reusing: none).link)
        // Identity comparisons are made outside `#expect`: its expansion of
        // `===` on an actor reference crashes the compiler.
        let keptWhenPairing = paired === first
        let keptWithNoComputer = none === first
        let keptAfter = again === first
        #expect(keptWhenPairing, "a second computer got a new link, so a second store for the same folder")
        #expect(keptWithNoComputer, "a transport with no computer dropped the link")
        #expect(keptAfter, "pairing after a transport with no computer got a new link")

        var other = FedSettings()
        other.stateStoreNamespace = "studio"
        let moved = try #require(AppEnvironment.transport(account: other, computers: [studio], reusing: again).link)
        let keptAcrossNamespaces = moved === again
        #expect(!keptAcrossNamespaces, "another identity namespace reused the previous folder's link")
        #expect(moved.stateStoreNamespace == "studio")
    }

    /// A network hop, a new credential or edited settings reach every
    /// computer's client and close the shared socket once. These run only
    /// against live transport, so the source is read. Each check first runs on
    /// a sample holding every piece and on one missing a piece.
    @Test func phoneWideChangesReachEveryClient() throws {
        func fansOut(_ source: String) -> Bool {
            source.contains("for computer in computerClients { await computer.client.networkPathDidChange() }")
                && source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    .contains("for computer in computerClients { await computer.client.disconnect(initiator: .enrollment, cause: .enrollmentChanged) }")
                && source.components(separatedBy: "await link?.dropRendezvous()").count - 1 >= 3
                && source.contains("await computer.client.acknowledgeReenrollment(enrollmentID: enrollmentID)")
        }
        let good = """
            for computer in computerClients { await computer.client.networkPathDidChange() }
            await link?.dropRendezvous()
            for computer in computerClients {
                await computer.client.disconnect(initiator: .enrollment, cause: .enrollmentChanged)
            }
            await link?.dropRendezvous()
            await link?.dropRendezvous()
            await computer.client.acknowledgeReenrollment(enrollmentID: enrollmentID)
            """
        #expect(fansOut(good))
        #expect(!fansOut(good.replacingOccurrences(
            of: "for computer in computerClients { await computer.client.networkPathDidChange() }", with: "")),
                "the check passes a network hop that reaches no client")
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/AppEnvironment.swift"),
            encoding: .utf8)
        #expect(fansOut(source))
    }
}


/// The relay is built only when learned and discovered local addresses cannot serve.
///
/// Minting a relay grant is not free preparation: it sends the peer to wait at a
/// relay pipe until the grant expires. Building one on every connect meant that
/// at home the phone connected locally in under a second while the computer sat at a
/// meeting point nobody attended. The session then could not settle until the
/// relay grant's full lifetime elapsed.
struct LazyRelayCallSiteTests {
    @Test func theLocalRungIsTriedWithoutBuildingTheRelay() throws {
        let source = try clientSource()
        #expect(source.contains("if wanAttempt == nil && !hasLocal {"), """
            relay construction is not gated on the absence of all direct candidates, \
            so a home connection can park the peer at an unattended pipe
            """)
    }

    @Test func aFailedLocalAttemptFallsBackToTheRelay() throws {
        let source = try clientSource()
        #expect(source.contains("let canAttemptRelayFallback = includeRelay && (hasLocal || wanAttempt != nil)"))
        #expect(source.contains("guard canAttemptRelayFallback, generation == dialGeneration,"))
        #expect(source.contains("candidates = [FedPeerCandidate.relay(relay)]"), """
            a failed direct attempt must reach a relay-only fallback
            """)
    }

    @Test func theAwayCaseSkipsStraightToTheRelay() throws {
        let source = try clientSource()
        #expect(source.contains("for address in localPlan.addresses {"))
        #expect(source.contains("let hasLocal = !candidates.isEmpty"), """
            relay laziness must be decided from the admitted local candidates
            """)
        #expect(source.contains("if wanAttempt == nil && !hasLocal {"))
    }

    @Test func theScanReachesTheClientSource() throws {
        let source = try clientSource()
        #expect(source.count > 5_000, "expected the client source, read \(source.count) characters")
        #expect(source.contains("private func connectPreferringLocal("))
    }

    private func clientSource() throws -> String {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift")
        return try String(contentsOf: path, encoding: .utf8)
    }
}
