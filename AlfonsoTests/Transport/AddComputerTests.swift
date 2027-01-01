import Foundation
import Observation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Which account computers are offered for pairing, and how the app saves a pairing.
@MainActor
struct AddComputerTests {
    // MARK: Which computers are offered

    private static let phone = String(repeating: "1", count: 64)
    private static let paired = String(repeating: "2", count: 64)
    private static let studio = String(repeating: "3", count: 64)
    private static let attic = String(repeating: "4", count: 64)

    private static func row(
        _ key: String, name: String, serves: Bool = true, online: Bool = true, vouches: Bool = false
    ) -> RdvRegistryRow {
        RdvRegistryRow(
            x25519PubkeyHex: key, ed25519PubkeyHex: String(repeating: "f", count: 64), name: name,
            platform: "macos", candidates: [], lastSeenMs: "1", online: online,
            reenrolledAfterTombstone: false, capabilities: (vouches ? ["added-vouch-v1"] : []) + (serves ? ["fed-serve"] : []))
    }

    /// Only devices that accept phone sessions are offered, never this phone
    /// itself and never a computer already paired, whatever case the keys
    /// are written in. The rest are listed by name.
    @Test func onlyUnpairedServingComputersAreOffered() {
        let offered = AccountComputers.unpaired(
            rows: [
                Self.row(Self.studio, name: "Studio", online: false),
                Self.row(Self.phone.uppercased(), name: "Robin's iPhone"),
                Self.row(Self.paired, name: "home-mac"),
                Self.row(String(repeating: "5", count: 64), name: "Another phone", serves: false),
                Self.row(Self.attic, name: "attic"),
            ],
            paired: [PairedComputer(peerPublicKeyHex: Self.paired.uppercased(), name: "home-mac")],
            phoneKeyHex: Self.phone)
        #expect(offered == [
            AccountComputer(key: Self.attic, name: "attic", online: true),
            AccountComputer(key: Self.studio, name: "Studio", online: false),
        ])
    }

    /// A row with an empty name is still offered, under a plain label.
    @Test func aComputerWithoutANameIsStillOffered() {
        let offered = AccountComputers.unpaired(
            rows: [Self.row(Self.studio, name: "  ")], paired: [], phoneKeyHex: nil)
        #expect(offered.map(\.name) == ["Unnamed computer"])
    }

    // MARK: Adding a computer by its code

    /// The service offers it only to an app that says it can do it, and the phone only once a computer in the account has `added-vouch-v1`.
    @Test func aCodeIsOfferedOnlyWhenOneOfTheAccountsComputersCanFinishIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "adding-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = EnrollFlowStub.newHost(), stores = AppStores(temporaryFolder: folder)
        let token = Data(#"{"account_id":"01ARZ3NDEKTSV4RRFFQ69G5FAV"}"#.utf8).base64EncodedString() + ".signature"
        var client = AccountClient()
        client.rendezvousBaseURL = URL(string: "https://\(host)")!
        client.session = EnrollFlowStub.session()
        client.installedDeviceBearer = { token }
        client.deletionGate = AccountDeletionGate(defaults: MemorySettings())
        client.removalOfferStores = stores
        let scope = try #require(client.removalScope), offers = stores.accountRemovalOffers
        func ask(features: String?) async throws {
            EnrollFlowStub.script(host, [.init(name: "record", method: "GET", path: "/v1/device/record", authorization: nil, requestBody: nil,
                status: 200, headers: features.map { ["CK-Account-Features": $0] } ?? [:], body: Data("{}".utf8))])
            _ = try await client.deviceExchangeRenewing(method: "GET", path: "/v1/device/record", body: nil, scope: scope)
        }

        try await ask(features: "removals-other")
        #expect(offers.canAddComputers(in: scope) == false)
        try await ask(features: "removals-other, add-computer")
        #expect(EnrollFlowStub.deviceFeatures(host) == ["add-computer", "add-computer"])
        #expect(offers.knowsAdding(in: scope))
        #expect(offers.canAddComputers(in: scope) == nil)

        let studio = Self.row(Self.studio, name: "Studio"), attic = Self.row(Self.attic, name: "attic", vouches: true)
        offers.read([studio, Self.row(Self.phone, name: "Phone", serves: false, vouches: true)], in: scope)
        #expect(offers.canAddComputers(in: scope) == false)
        #expect(offers.knowsAdding(in: scope))
        offers.read([studio, attic], in: scope)
        #expect(offers.canAddComputers(in: scope) == true)
        #expect(offers.canAddComputers(in: .init(account: scope.account, generation: UUID())) == false)
        // An account's first computer has no others whose keys it would need.
        offers.read([Self.row(Self.phone, name: "Phone", serves: false)], in: scope)
        #expect(offers.canAddComputers(in: scope) == true)
    }

    // MARK: Names a computer gave itself

    /// A paired computer that renamed itself takes its new name from the
    /// account's signed list, matched by key in any case, and keeps the rest
    /// of what the phone knows about it.
    @Test func aPairedComputerTakesTheNameItGaveItselfInTheAccountList() throws {
        let paired = [
            PairedComputer(peerPublicKeyHex: Self.paired, name: "home-mac", confirmedOn: "attic"),
            PairedComputer(peerPublicKeyHex: Self.studio, name: "Studio"),
        ]
        let renamed = try #require(AccountComputers.renamed(paired: paired, rows: [
            Self.row(Self.paired.uppercased(), name: "mac-studio"),
            Self.row(Self.studio, name: "Studio"),
        ]))
        #expect(renamed == [
            PairedComputer(peerPublicKeyHex: Self.paired, name: "mac-studio", confirmedOn: "attic"),
            PairedComputer(peerPublicKeyHex: Self.studio, name: "Studio"),
        ])
        #expect(AccountComputers.renamed(paired: renamed, rows: [Self.row(Self.paired, name: "mac-studio")]) == nil,
                "a name that is already the one shown changes nothing")
    }

    /// A listed name the account's rules refuse, or one that would break a
    /// line or reorder the text beside what a person approves, leaves the
    /// name the computer was paired with.
    @Test(arguments: [
        "", "   ", String(repeating: "a", count: 65), "home|mac", "bell\u{7}", "c1\u{85}mac",
        "two\u{2028}lines", "mac\u{202E}gpj.exe", "\u{2066}mac\u{2069}", "rtl\u{200F}mark",
    ])
    func aNameTheListMayNotShowLeavesTheOldOne(_ name: String) {
        let paired = [PairedComputer(peerPublicKeyHex: Self.paired, name: "home-mac")]
        #expect(AccountComputers.renamed(paired: paired, rows: [Self.row(Self.paired, name: name)]) == nil)
    }

    // MARK: Reading the account

    /// Five servers from one image had the same name, and nothing told them apart. One like a paired computer is marked, too.
    @Test func computersWithOneNameAreMarkedInTheList() async {
        let rows = [Self.row(Self.studio, name: "server"), Self.row(Self.attic, name: "Server"), Self.row(Self.paired, name: "home-mac")]
        let model = AddComputerModel(load: { rows })
        await model.refresh()
        let names = model.offered(paired: [], phoneKeyHex: Self.phone).map(\.listName)
        #expect(Set(names) == ["server · Key \(Self.studio.prefix(8))", "Server · Key \(Self.attic.prefix(8))", "home-mac"])
        #expect(model.offered(paired: [PairedComputer(peerPublicKeyHex: Self.attic, name: "Server")], phoneKeyHex: Self.phone)
            .first { $0.key == Self.studio }?.listName == "server · Key \(Self.studio.prefix(8))")
        #expect(model.offered(paired: [PairedComputer(peerPublicKeyHex: Self.attic, name: "attic")], phoneKeyHex: Self.phone)
            .first { $0.key == Self.studio }?.listName == "server")
    }

    /// The page reads the list again and again while it waits for a computer, and an unchanged list draws nothing anew.
    @Test func readingTheSameListAgainChangesNothing() async {
        let rows = [Self.row(Self.studio, name: "Studio")]
        let reads = AccountReads(results: [.success(rows), .success(rows), .success(rows + [Self.row(Self.attic, name: "attic")])])
        let model = AddComputerModel(load: { try await reads.next() })
        await model.refresh()
        let studio = AccountComputer(key: Self.studio, name: "Studio", online: true)
        #expect(!model.hasConfirmer(for: studio, phoneKeyHex: Self.phone))
        for changes in [false, true] {
            let changed = LockedValue(false)
            withObservationTracking { _ = (model.rows, model.readState) } onChange: { changed.withLock { $0 = true } }
            await model.refresh()
            #expect(changed.withLock { $0 } == changes)
        }
        #expect(model.hasConfirmer(for: studio, phoneKeyHex: Self.phone))
    }

    /// A failed read keeps the computers the last read offered, and says it
    /// failed, so one failed check doesn't hide a computer already listed.
    @Test func aFailedReadKeepsTheLastComputers() async {
        let reads = AccountReads(results: [
            .success([Self.row(Self.studio, name: "Studio")]),
            .failure(URLError(.notConnectedToInternet)),
        ])
        let model = AddComputerModel(load: { try await reads.next() })
        #expect(model.readState == .notRead)
        await model.refresh()
        #expect(model.readState == .read)
        await model.refresh()
        #expect(model.readState == .failed)
        #expect(model.offered(paired: [], phoneKeyHex: Self.phone).map(\.key) == [Self.studio])
    }

    @Test(arguments: [false, true]) func pairingAndRemovalPublishPinsBeforeReconnectingAndKeepAnInterleavedGrant(removing: Bool) async throws {
        try await withPairingPreferences {
            let first = PairingBatchTestsHelpers.computer(1)
            let other = PairingBatchTestsHelpers.computer(2)
            let granted = PairingBatchTestsHelpers.computer(3)
            let start = removing ? [first, other] : [first]
            PairedComputerList.save(start)
            let environment = makePairingEnvironment(account: { "token-account" }, paired: start)
            let link = environment.linkForPairing()
            let pins = try #require(link.pairingPins.provider(accountID: "token-account"))
            let gate = BatchTestGate()
            environment.beforeReadingPairedListForTesting = { await gate.wait() }
            let keys = MemoryPhoneAppAttestKeys()
            let operation = Task {
                await PhoneAppAttestKeys.$injected.withValue(keys) {
                    if removing { return await environment.removePairedComputer(key: other.id) }
                    return await environment.addPairedComputer(other)
                }
            }
            defer { Task { await gate.open() } }
            try #require(await WatchTestSupport.eventually { await gate.waiting })
            let expected = removing ? [first] : [first, other]
            #expect(PairedComputerList.load() == expected)
            #expect(pins() == Set(expected.compactMap { HexEncoding.decode($0.id) }))
            #expect(environment.savePairingGrant(granted, accountID: "token-account"))
            await gate.open()
            #expect(await operation.value == expected + [granted])
            #expect(environment.computerClients.map(\.computer) == expected + [granted])
            #expect(pins() == Set((expected + [granted]).compactMap { HexEncoding.decode($0.id) }))
        }
    }

    @Test func aNewPairingGrantReachesConnectionsWithoutRebuildingTheTransport() async throws {
        try await withPairingPreferences {
            let first = PairingBatchTestsHelpers.computer(1)
            let second = PairingBatchTestsHelpers.computer(2)
            PairedComputerList.save([first])
            let environment = makePairingEnvironment(account: { "signed-in" }, paired: [first])
            try #require(environment.connections.computerIDs == [first.id])
            try #require(environment.savePairingGrant(second, accountID: "signed-in"))
            try #require(environment.computerClients.map(\.computer) == [first, second])
            #expect(environment.connections.computerIDs == [first.id, second.id])
            #expect(environment.connections.computerNames[second.id] == second.name)
        }
    }

    @Test func aCredentialForAnotherAccountRetiresTheOldConnectionSources() async throws {
        try await withPairingPreferences {
            let first = PairingBatchTestsHelpers.computer(1)
            var account = "first-account"
            PairedComputerList.save([first])
            let environment = makePairingEnvironment(account: { account }, paired: [first])
            let original = environment.connections.accountVisit
            await environment.credentialDidChange()
            try #require(environment.connections.computerIDs == [first.id])
            #expect(environment.connections.accountVisit === original)
            account = "second-account"
            await environment.credentialDidChange()
            #expect(environment.connections.computerIDs.isEmpty)
            #expect(environment.connections.accountVisit !== original)
        }
    }

    @Test func aPairingLeaseEndsBeforeItsPinIsRemoved() async throws {
        try await withPairingPreferences {
            let first = PairingBatchTestsHelpers.computer(1), other = PairingBatchTestsHelpers.computer(2)
            PairedComputerList.save([first, other])
            let environment = makePairingEnvironment(account: { "signed-in" }, paired: [first, other])
            let store = environment.pairingLeases
            let kept = try #require(store.lease(accountID: "signed-in", computerKey: first.id))
            let removed = try #require(store.lease(accountID: "signed-in", computerKey: other.id))
            let save = PairedListSaves()
            environment.beforeSavingPairedListForTesting = {
                save.seen.append((PairedComputerList.load().map(\.id), kept.isLive, removed.isLive))
            }
            let gate = BatchTestGate()
            environment.beforeReadingPairedListForTesting = { await gate.wait() }
            let operation = Task {
                await PhoneAppAttestKeys.$injected.withValue(MemoryPhoneAppAttestKeys()) {
                    await environment.removePairedComputer(key: other.id)
                }
            }
            defer { Task { await gate.open() } }
            try #require(await WatchTestSupport.eventually { await gate.waiting })
            #expect(save.seen.first?.pins == [first.id, other.id])
            #expect(save.seen.first?.kept == true)
            #expect(save.seen.first?.removed == false)
            #expect(environment.pairingLeases === store)
            #expect(environment.connections.computerIDs == [first.id])
            #expect(store.lease(accountID: "signed-in", computerKey: other.id) == nil)
            #expect(store.lease(accountID: "signed-in", computerKey: first.id)?.identity == kept.identity)
            await gate.open()
            #expect(await operation.value == [first])
            #expect(environment.connections.computerIDs == [first.id])
            #expect(store.lease(accountID: "signed-in", computerKey: first.id) != nil)
            #expect(store.lease(accountID: "signed-in", computerKey: other.id) == nil)
        }
    }

    @Test func pairingLeasesFollowAnAddedComputerAndTheAccountWithoutWaitingForObservation() async throws {
        try await withPairingPreferences {
            let first = PairingBatchTestsHelpers.computer(1), second = PairingBatchTestsHelpers.computer(2)
            var account = "signed-in"
            PairedComputerList.save([first])
            let environment = makePairingEnvironment(account: { account }, paired: [first])
            let store = environment.pairingLeases
            let original = try #require(store.lease(accountID: "signed-in", computerKey: first.id))
            try #require(environment.savePairingGrant(second, accountID: account))
            #expect(environment.connections.computerIDs == [first.id, second.id])
            let added = try #require(store.lease(accountID: "signed-in", computerKey: second.id))
            #expect(original.isLive && added.isLive)
            #expect(store.lease(accountID: "signed-in", computerKey: first.id)?.identity == original.identity)
            account = "another-account"
            await environment.credentialDidChange()
            #expect(environment.connections.computerIDs.isEmpty)
            #expect(!original.isLive && !added.isLive)
            #expect(store.accountID == "another-account")
            #expect(store.lease(accountID: "another-account", computerKey: first.id) == nil)
        }
    }

    /// Connections retires the account's removal coordinator when its account
    /// changes. The environment immediately revokes the account's pairing leases,
    /// with no router open and before the paired list is published again.
    @Test func aRetiredRemovalCoordinatorRevokesPairingLeasesWithoutARouter() async throws {
        try await withPairingPreferences {
            let first = PairingBatchTestsHelpers.computer(1)
            PairedComputerList.save([first])
            let environment = makePairingEnvironment(account: { "signed-in" }, paired: [first])
            let store = environment.pairingLeases
            let binding = try #require(store.lease(accountID: "signed-in", computerKey: first.id))
            let original = environment.connections.accountVisit
            environment.connections.updateComputers([], accountID: "another-account")
            try #require(environment.connections.accountVisit !== original)
            #expect(!binding.isLive)
            #expect(store.lease(accountID: "signed-in", computerKey: first.id) == nil)
        }
    }

    @MainActor private final class PairedListSaves {
        var seen: [(pins: [String], kept: Bool, removed: Bool)] = []
    }

    @Test func aGrantDoesNotCrossAccountsAndTheTokenAccountWinsOverSavedSettings() async throws {
        let tokenClaims = Data("""
            {"account_id":"token-account","token_id":"test","token_version":"1"}
            """.utf8).base64EncodedString()
        var settings = FedSettings()
        settings.accountULID = "old-settings-account"
        let tokenAccount = RemotePairingScope.accountID(account: settings, token: tokenClaims + ".opaque")
        #expect(tokenAccount == "token-account")
        try await withPairingPreferences {
            var current = "other-account"
            let environment = makePairingEnvironment(account: { current }, paired: [])
            let computer = PairingBatchTestsHelpers.computer(3)
            #expect(!environment.savePairingGrant(computer, accountID: tokenAccount))
            #expect(PairedComputerList.load().isEmpty)
            current = tokenAccount
            #expect(environment.savePairingGrant(computer, accountID: tokenAccount))
            #expect(PairedComputerList.load() == [computer])
        }
    }

    private func makePairingEnvironment(account: @escaping @MainActor () -> String, paired: [PairedComputer]) -> AppEnvironment {
        let transport = AppEnvironment.transport(account: FedSettings(), computers: paired)
        let environment = AppEnvironment(managementClient: transport.client, transportDescription: "Pairing fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true),
            computerClients: transport.computers, link: transport.link, pairingAccount: account)
        environment.clearCopies = {}
        return environment
    }
}

/// Replies to successive account reads, in order.
private actor AccountReads {
    private var results: [Result<[RdvRegistryRow], any Error>]

    init(results: [Result<[RdvRegistryRow], any Error>]) { self.results = results }

    func next() throws -> [RdvRegistryRow] {
        try results.removeFirst().get()
    }
}
