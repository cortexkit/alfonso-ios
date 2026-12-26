import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The vault's `phone-fleet-mixed-v1` samples, copied byte for byte from the
/// tag into `Fixtures/phone-fleet-mixed-v1`.
///
/// Two computers' vaults answer the phone while one has switched to fleet
/// permissions and the other still forwards to the desk. Each case is a list
/// of steps in the order the vault ran them; a step names its vault, its route
/// (`phone`, or `admin` for a switch attempt the phone never makes), the
/// request and the reply. Every phone reply is the route's `result` body.
enum MixedFleetSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-fleet-mixed-v1")
    /// The SHA-256 of `SHA256SUMS` itself, which lists `cases.json`.
    static let sumsSHA256 = "4e4dbd2c412342ad92afe88d222753994d40d8315b9e2183962bbda43bc021c7"

    /// The member ids the samples' rig gives its computers. The studio has no
    /// vault in the rig: it appears only as the computer of a grant copy.
    static let desk = "fed-computer:de5c0000000000000000000000000001"
    static let laptop = "fed-computer:1a970000000000000000000000000002"
    static let studio = "fed-computer:57d10000000000000000000000000003"
    static let vaults = ["desk", "laptop"]

    static let caseNames = [
        "1_laptop_first_refused", "2_desk_switched_catch_up_pending", "3_desk_switched_laptop_forwarded",
        "4_studio_unpaired", "5_laptop_switched_after_unpair",
    ]

    static func memberID(_ vault: String) -> String {
        vault == "desk" ? desk : laptop
    }

    static func other(_ vault: String) -> String {
        vault == "desk" ? "laptop" : "desk"
    }

    /// One recorded step.
    struct Step {
        let vault: String
        let route: String
        let request: [String: Any]
        let reply: [String: Any]

        /// `secret.home`, `secret.list` or `secret.delete` for a phone step,
        /// and the signed op's name for an admin step.
        var operation: String {
            if route == "admin" { return (request["op_body"] as? [String: Any])?["op"] as? String ?? "" }
            return request["method"] as? String ?? ""
        }

        /// The phone route's `result` body.
        func result() throws -> [String: Any] {
            try #require(reply["result"] as? [String: Any], "\(vault) \(operation): no result")
        }

        func body() throws -> Data {
            try JSONSerialization.data(withJSONObject: try result(), options: [.sortedKeys])
        }

        func text() throws -> String {
            String(decoding: try body(), as: UTF8.self)
        }
    }

    static func root() throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func steps(_ name: String) throws -> [Step] {
        let cases = try #require(try root()["cases"] as? [String: Any])
        let named = try #require(cases[name] as? [String: Any], "\(name): no such case")
        let rows = try #require(named["steps"] as? [[String: Any]], "\(name): no steps")
        return try rows.map { row in
            Step(vault: try #require(row["vault"] as? String), route: try #require(row["route"] as? String),
                 request: try #require(row["request"] as? [String: Any]), reply: try #require(row["reply"] as? [String: Any]))
        }
    }

    // MARK: What the samples say

    /// Each case's steps, in order, as `<vault> <operation>`.
    static let recordedSteps: [String: [String]] = {
        let both = ["desk secret.home", "desk secret.list", "desk secret.delete",
                    "laptop secret.home", "laptop secret.list", "laptop secret.delete"]
        return [
            "1_laptop_first_refused": ["laptop admin.secret_switch_start"] + both,
            "2_desk_switched_catch_up_pending": both,
            "3_desk_switched_laptop_forwarded": both + ["laptop admin.secret_switch_start"],
            "4_studio_unpaired": both,
            "5_laptop_switched_after_unpair": Array(both[3...]) + Array(both[..<3]),
        ]
    }()

    /// What each `secret.home` reply says, per case and vault: whether that
    /// vault keeps the secrets, and the member id it names.
    static func homeAnswer(_ name: String, vault: String) -> SecretHomeAnswer {
        switch (name, vault) {
        // Before any switch the desk answers as the forwarded home, naming itself.
        case ("1_laptop_first_refused", "desk"): SecretHomeAnswer(isHome: true, namedMemberID: desk)
        // A switched vault gives the fleet form: home, with no member id, in
        // fleet mode.
        case (_, "desk"), ("5_laptop_switched_after_unpair", "laptop"):
            SecretHomeAnswer(isHome: true, namedMemberID: nil, mode: SecretHomeAnswer.fleetMode)
        // A forwarding laptop names the desk.
        default: SecretHomeAnswer(isHome: false, namedMemberID: desk)
        }
    }

    /// The vaults that serve `secret.list` and the delete statement in each
    /// case. Every other vault refuses both with `secret_home_elsewhere`.
    static func serving(_ name: String) -> Set<String> {
        name == "5_laptop_switched_after_unpair" ? ["desk", "laptop"] : ["desk"]
    }

    /// The vault the phone must treat as the home once both vaults answered
    /// `secret.home` in the order the samples recorded. Once both vaults have
    /// switched, each serves the same fleet list and changes, so neither is a
    /// rival of the other: the laptop, which answered first, stays the home
    /// for the rest of that check.
    static func home(_ name: String) -> String {
        name == "5_laptop_switched_after_unpair" ? "laptop" : "desk"
    }

    /// The vault that answered `secret.home` first in the case's recording.
    static func firstToAnswer(_ name: String) throws -> String {
        try #require(try steps(name).first { $0.operation == "secret.home" }?.vault, "\(name): no secret.home")
    }

    /// The refusal a vault that doesn't serve the call answers with.
    static let elsewhere = SecretRefusal(code: "secret_home_elsewhere", sentClass: "permanent", remedyMemberID: desk)

    /// What a served `secret.list` reply must decode to.
    static func inventory(_ name: String, vault: String) -> SecretInventory {
        typealias Page = SecretsPageFleetSamples
        let key = Page.deployKey()
        if vault == "laptop" {
            // The laptop serves only after its own switch: its own secret, and
            // no copies of anyone's grants.
            return SecretInventory(secrets: [key], sshKeys: [], fleet: Page.fleet([]))
        }
        switch name {
        case "1_laptop_first_refused":
            return SecretInventory(secrets: [key], sshKeys: [])
        case "2_desk_switched_catch_up_pending":
            return SecretInventory(secrets: [key], sshKeys: [], fleet: Page.fleet([], complete: false))
        default:
            // The copies the desk keeps for grants on the laptop and on the
            // studio. No computer answers the grant-state request in the rig,
            // so both are unconfirmed, and neither computer has reported how it
            // holds the name.
            return SecretInventory(secrets: [key], sshKeys: [], fleet: Page.fleet([
                Page.copies(laptop, "deploy-key", fresh: false, [
                    Page.copy("10101010101010101010101010101010",
                              digest: "418709d4b76ad81d9a2fe770f89f1c70f19e720ce847dd06dc169ae826cd7778", state: .unconfirmed),
                ]),
                Page.copies(studio, "deploy-key", fresh: false, [
                    Page.copy("11111111111111111111111111111111",
                              digest: "27ab5d44a28a4d0c93e45500b06d5d06b6905e37e7582fe3a296ea1795ae03e3", state: .unconfirmed),
                ]),
            ]))
        }
    }

    /// The name-only `secret.delete` as the phone's fake vault records it.
    static let deleteCall = SecretFakeVault.Call(
        method: "secret.delete", params: ["name": "deploy-key"], keys: ["name"])
}

/// The phone, paired with the desk and the laptop, each vault answering the
/// phone calls a case recorded for it exactly as recorded.
@MainActor
struct MixedFleetRig {
    /// The paired computers' keys (`PairedComputer.id`). The samples' member
    /// ids are made up, so no key hashes to them: each fake vault states its
    /// own member id instead (`SecretFakeVault.vaultMemberID`).
    static func key(_ vault: String) -> String {
        String(repeating: vault == "desk" ? "d" : "e", count: 64)
    }

    static func name(_ vault: String) -> String {
        vault == "desk" ? "Desk" : "Laptop"
    }

    static func home(_ vault: String) -> SecretHome.Home {
        SecretHome.Home(computerKey: key(vault), computerName: name(vault), memberID: MixedFleetSamples.memberID(vault))
    }

    let desk = MixedFleetRig.makeVault("desk")
    let laptop = MixedFleetRig.makeVault("laptop")
    let fixture = SecretSessionFixture()

    /// A fake vault going by the rig's member id for `vault`. The samples
    /// don't record `secret.deposit_keys`, which the phone reads before it
    /// asks for a delete statement to learn which vault it is talking to, so
    /// that one answer is the fake's usual key under this vault's member id.
    private static func makeVault(_ vault: String) -> SecretFakeVault {
        let memberID = MixedFleetSamples.memberID(vault)
        let depositKey = "57db4b359f23ae5e146e4e2512056704722506348c150c14753d0c933d04d421"
        let keys = #"{"member_id":"\#(memberID)","keys":[{"state":"current","key_id":"0123456789abcdef","pub":"\#(depositKey)"}]}"#
        return SecretFakeVault(computerID: Self.key(vault), memberID: memberID,
                               standingReplies: ["secret.deposit_keys": .body(keys)])
    }

    func vault(_ name: String) -> SecretFakeVault {
        name == "desk" ? desk : laptop
    }

    var computers: [SecretHomeComputer] {
        MixedFleetSamples.vaults.map { SecretHomeComputer(key: Self.key($0), name: Self.name($0), client: vault($0)) }
    }

    var pairings: [(key: String, name: String?)] {
        computers.map { (key: $0.key, name: $0.name) }
    }

    /// Answers every phone call `name` recorded with its recorded reply, on
    /// the vault that gave it. No vault answers the same call twice in a case.
    func play(_ name: String) async throws {
        for step in try MixedFleetSamples.steps(name) where step.route == "phone" {
            let operation = try #require(FedOperation(rawValue: step.operation), "\(step.operation): not a phone call")
            let text = try step.text()
            await vault(step.vault).always(operation, .body(text))
        }
    }

    /// Reloads `page` with `first` answering `secret.home` before the other
    /// vault: the other's answer is held until the page has found its home in
    /// `first`'s answer alone, so the order the answers arrive in is fixed.
    func reload(_ page: SecretsViewModel, firstAnswering first: String) async throws {
        let gate = SecretTestGate()
        await vault(MixedFleetSamples.other(first)).hold(.secretHome, on: gate)
        let asked = await vault(first).calls(.secretHome).count
        let reload = Task { await page.reload() }
        // Bounded only so a broken test ends. Once `first` has been asked, the
        // check has cleared any earlier home, so a home on the page now is
        // the one `first`'s answer alone found.
        for _ in 0..<500 {
            if await vault(first).calls(.secretHome).count > asked, page.home.home != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let early = page.home.home
        await gate.release()
        await reload.value
        #expect(early == Self.home(first), "\(first) answered alone, yet the page found \(String(describing: early))")
    }

    /// The Secrets page as the app builds it: it asks both computers where
    /// the secrets are and reads and writes through the home it finds.
    func page() -> SecretsViewModel {
        let fixture = fixture
        return SecretsViewModel(home: SecretsHomeModel(computers: computers, makeSession: { client in
            fixture.session(over: client as? SecretFakeVault)
        }))
    }

    /// A page whose home is already settled on `vault`, as a page opened from
    /// an approval card is: it reads and writes only there. With `entries`,
    /// that list is already on screen.
    func settledPage(on vault: String, entries: [SecretListEntry]? = nil) -> SecretsViewModel {
        let home = SecretsHomeModel(computers: computers, session: fixture.session(over: self.vault(vault)),
                                    home: Self.home(vault))
        guard let entries else { return SecretsViewModel(home: home) }
        return SecretsViewModel(fixtureHome: home, entries: entries)
    }

    /// How many calls of each phone operation `vault` received.
    func sent(to vault: String) async -> [String: Int] {
        var counts: [String: Int] = [:]
        for operation in [FedOperation.secretHome, .secretList, .secretDelete, .secretRevokeGrant, .secretDepositKeys] {
            counts[operation.rawValue] = await self.vault(vault).calls(operation).count
        }
        return counts
    }
}

@MainActor
struct SecretsMixedFleetReplayTests {
    private typealias Samples = MixedFleetSamples
    private typealias Rig = MixedFleetRig

    nonisolated static let caseNames = MixedFleetSamples.caseNames

    @Test func theSamplesAreTheRecordedOnes() throws {
        let sums = try Data(contentsOf: Samples.folder.appendingPathComponent("SHA256SUMS"))
        #expect(Hex.lowercase(Data(SHA256.hash(data: sums))) == Samples.sumsSHA256)
        // Every file `SHA256SUMS` lists has the digest it records, as
        // `shasum -c` checks it.
        var listed: [String] = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: " ")
            try #require(fields.count == 2, "an unreadable line in SHA256SUMS: \(line)")
            let file = String(fields[1])
            listed.append(file)
            let data = try Data(contentsOf: Samples.folder.appendingPathComponent(file))
            #expect(Hex.lowercase(Data(SHA256.hash(data: data))) == String(fields[0]), "\(file)")
        }
        #expect(listed == ["cases.json"])
    }

    /// Every case and step the samples record is one these tests read, so a
    /// step added to the samples can't go unread.
    @Test func everyRecordedStepIsReadHere() throws {
        let root = try Samples.root()
        let cases = try #require(root["cases"] as? [String: Any])
        #expect(Set(cases.keys) == Set(Samples.caseNames))
        for name in Samples.caseNames {
            let steps = try Samples.steps(name)
            #expect(steps.map { "\($0.vault) \($0.operation)" } == Samples.recordedSteps[name], "\(name)")
            #expect(steps.allSatisfy { $0.route == (($0.operation.hasPrefix("admin.")) ? "admin" : "phone") }, "\(name)")
            // A switch attempt goes over the local operator's signed admin
            // route, and its `home_not_switched` refusal is that route's error
            // frame. The phone never makes that call and has no reader for its
            // answer, so these steps are only counted here.
            for step in steps where step.route == "admin" {
                #expect(step.reply["code"] as? String == "admin_refused", "\(name)")
            }
        }
        let rig = try #require(root["rig"] as? [String: Any])
        let vaults = try #require(rig["vaults"] as? [String: [String: Any]])
        #expect(vaults["desk"]?["member_id"] as? String == Samples.desk)
        #expect(vaults["laptop"]?["member_id"] as? String == Samples.laptop)
    }

    // MARK: The home

    /// Which vault the phone treats as the home after each `secret.home`
    /// answer, in the order the vaults gave them, with the vault not yet
    /// answered still being asked. As in a check the app runs, each answer is
    /// resolved with the home the answers before it found.
    @Test(arguments: caseNames) func theHomeAfterEachAnswer(_ name: String) throws {
        let paired = SecretVaultMembers(memberIDs: Samples.vaults.map(Samples.memberID))
        var reports: [SecretHome.Report] = []
        var held: SecretHome.Home?
        for step in try Samples.steps(name) where step.operation == "secret.home" {
            let answer = try SecretReply.home(from: step.body())
            #expect(answer == Samples.homeAnswer(name, vault: step.vault), "\(name): \(step.vault)")
            reports.append(SecretHome.Report(
                computerKey: Rig.key(step.vault), computerName: Rig.name(step.vault),
                memberID: Samples.memberID(step.vault), result: .answer(answer)))
            let answered = Set(reports.map(\.computerKey))
            let asking = Samples.vaults.filter { !answered.contains(Rig.key($0)) }
                .map { SecretHome.Dropout(computerKey: Rig.key($0), computerName: Rig.name($0)) }
            let resolution = SecretHome.resolve(
                reports: reports, dropouts: asking, unoffered: [], pairedMemberIDs: paired, previous: nil,
                held: held.map(SecretHome.Snapshot.init))
            // The first vault to answer says it keeps the secrets, and
            // nothing yet contradicts it. In the last case both vaults have
            // switched: the desk's later fleet answer is not a rival, and the
            // laptop found first stays the home.
            let home = reports.count == 1 ? step.vault : Samples.home(name)
            #expect(resolution == .found(Rig.home(home), unasked: asking), "\(name): after \(step.vault)")
            held = Self.found(resolution) ?? held
        }
        guard name == "5_laptop_switched_after_unpair" else { return }
        // Both switched answers read at once, with no home found or
        // remembered before: the first paired computer, the desk, is the home.
        let together = SecretHome.resolve(
            reports: reports, dropouts: [], unoffered: [], pairedMemberIDs: paired, previous: nil)
        #expect(together == .found(Rig.home("desk"), unasked: []))
    }

    private static func found(_ resolution: SecretHome.Resolution) -> SecretHome.Home? {
        if case let .found(home, _) = resolution { return home }
        return nil
    }

    /// The page as the app runs it: it asks both vaults where the secrets are,
    /// in the order the samples recorded their answers, reads the list only
    /// from the home it finds, and sends a delete or a revoke only to that
    /// same vault.
    @Test(arguments: caseNames) func thePageReadsAndChangesOnlyThroughTheHome(_ name: String) async throws {
        let rig = Rig()
        try await rig.play(name)
        let page = rig.page()
        try await rig.reload(page, firstAnswering: Samples.firstToAnswer(name))
        let found = page.home.home
        #expect(found != nil, "\(name): both vaults answered, yet the page has no home: \(page.home.phase)")
        guard let found else { return }
        let vault = try #require(Samples.vaults.first { Rig.key($0) == found.computerKey })
        let other = Samples.other(vault)
        #expect(vault == Samples.home(name), "\(name)")
        #expect(found == Rig.home(vault))
        #expect(page.canChange)
        #expect(await rig.vault(vault).calls(.secretList).count == 1, "\(name)")
        #expect(await rig.vault(other).calls(.secretList).isEmpty, "\(name): the list was read from \(other)")

        let expected = Samples.inventory(name, vault: vault)
        #expect(page.phase == .loaded(expected.secrets), "\(name)")
        #expect(page.fleet == expected.fleet, "\(name)")
        if let fleet = expected.fleet {
            let fleetPage = try #require(page.fleetPage)
            #expect(fleetPage.catchUpComplete == fleet.catchUpComplete)
            // While the vault catches up the page shows no copy, though the
            // vault keeps them.
            let shown = fleet.catchUpComplete ? fleet.otherComputers.map(\.memberID) : []
            #expect(fleetPage.groups(for: "deploy-key").map(\.memberID) == shown, "\(name)")
            #expect(fleetPage.onlyElsewhere.isEmpty)
        } else {
            #expect(page.fleetPage == nil)
        }

        // The delete statement comes from the home, names it, and asking for
        // it sends nothing else.
        let session = try #require(page.session)
        let entry = try #require(page.entries.first)
        let proposal = try await session.proposeDelete(of: entry)
        #expect(try SecretDeleteStatement(bytes: proposal.request.statement).memberID == found.memberID)
        #expect(await rig.vault(vault).calls(.secretDelete) == [Samples.deleteCall], "\(name)")
        #expect(await rig.vault(other).calls(.secretDelete).isEmpty, "\(name): a delete went to \(other)")

        // Revoke on a copy goes to the home too. The samples record no
        // revoke, so its answer is the fake vault's standing `revoked`.
        if let copy = page.fleetPage?.groups(for: "deploy-key").first?.copies.grants.first {
            let grant = try #require(copy.agentSummary)
            await page.revoke(grant, on: page.session)
            let revoke = SecretFakeVault.Call(
                method: "secret.revoke_grant", params: ["grant_id": copy.grantID], keys: ["grant_id"])
            #expect(await rig.vault(vault).calls(.secretRevokeGrant) == [revoke], "\(name)")
            #expect(await rig.vault(other).calls(.secretRevokeGrant).isEmpty, "\(name): a revoke went to \(other)")
        }
    }
}

extension SecretsMixedFleetReplayTests {
    // MARK: Lists

    /// Every recorded `secret.list` reply, through the phone's readers: a
    /// served list decodes to its rows, copies and catch-up flag exactly as
    /// the vault sent them, and a refused one is read as the refusal it is.
    @Test(arguments: caseNames) func everyRecordedListReadsAsTheVaultSentIt(_ name: String) async throws {
        for step in try Samples.steps(name) where step.operation == "secret.list" {
            let rig = Rig()
            try await rig.play(name)
            let body = try step.body()
            guard Samples.serving(name).contains(step.vault) else {
                #expect(SecretRefusal(reply: body) == Samples.elsewhere, "\(name): \(step.vault)")
                let client = rig.vault(step.vault)
                await #expect(throws: SecretCallFailure.refused(Samples.elsewhere)) {
                    try await client.secretInventory()
                }
                await refusedListLeavesNoList(rig, vault: step.vault, name: name)
                continue
            }
            let expected = Samples.inventory(name, vault: step.vault)
            #expect(SecretRefusal(reply: body) == nil)
            #expect(try SecretReply.inventory(from: body) == expected, "\(name): \(step.vault)")
            #expect(try SecretReply.list(from: body) == expected.secrets, "\(name): \(step.vault)")
            #expect(try await rig.vault(step.vault).secretInventory() == expected, "\(name): \(step.vault)")
            guard let fleet = expected.fleet else { continue }
            let page = SecretFleetPage(listing: fleet, heldNames: Set(expected.secrets.map(\.name))) {
                SecretFleetPresentation.computerName($0, pairings: rig.pairings)
            }
            let groups = page.groups(for: "deploy-key")
            switch (name, step.vault) {
            case ("2_desk_switched_catch_up_pending", _), (_, "laptop"):
                // Catching up, the desk shows no copy; the switched laptop
                // keeps none, and never mentions the unpaired studio.
                #expect(groups.isEmpty, "\(name): \(step.vault)")
            default:
                // The desk keeps both copies after the studio is unpaired. The
                // samples' member ids are made up, so neither matches a
                // pairing's key and both are drawn under the heading for a
                // computer that isn't paired here.
                #expect(groups.map(\.memberID) == [Samples.laptop, Samples.studio], "\(name)")
                #expect(groups.map(\.computer) == [nil, nil], "\(name)")
                for group in groups {
                    #expect(group.copies.grants.map(\.state) == [.unconfirmed], "\(name)")
                    let everyCopyOffersRevoke = group.copies.grants.allSatisfy(\.offersRevoke)
                    #expect(everyCopyOffersRevoke)
                    #expect(SecretFleetPresentation.copyStateLine(.unconfirmed, computer: group.computer)?.0
                        == "Not confirmed by a computer that isn't paired here")
                }
            }
            #expect(page.onlyElsewhere.isEmpty)
        }
    }

    /// A page settled on a vault that refuses its list with
    /// `secret_home_elsewhere` shows no list, asks the vault nothing more,
    /// and says the sentence it uses for a wrong vault today.
    private func refusedListLeavesNoList(_ rig: Rig, vault: String, name: String) async {
        let page = rig.settledPage(on: vault)
        // The caller has just read this vault's list itself, so count only
        // what the page asks for.
        let before = await rig.vault(vault).calls(.secretList).count
        await page.reload()
        // A settled page has no other vault to look for, so it asks the person
        // to try again instead of loading in silence.
        #expect(page.phase == .needsRetry, "\(name): \(vault)")
        #expect(page.entries.isEmpty)
        #expect(page.fleet == nil)
        #expect(await rig.vault(vault).calls(.secretList).count == before + 1, "\(name): the refused list was asked for again")
        #expect(page.home.notice == String(format: SecretsHomeModel.wrongVaultLine, Rig.name(vault)), "\(name)")
    }

    // MARK: Deletes

    /// Every recorded `secret.delete {name}` reply. A served one is a
    /// statement naming the vault that served it, which the phone accepts
    /// only from that vault. A refused one is read as a refusal, never as a
    /// statement.
    @Test(arguments: caseNames) func everyRecordedDeleteReplyIsReadAsTheVaultMeantIt(_ name: String) async throws {
        let entry = SecretsPageFleetSamples.deployKey()
        var served: Set<String> = []
        for step in try Samples.steps(name) where step.operation == "secret.delete" {
            // The phone asks with the request the vault recorded.
            #expect(step.request["params"] as? [String: String] == Samples.deleteCall.params, "\(name)")
            let body = try step.body()
            if let refusal = SecretRefusal(reply: body) {
                #expect(refusal == Samples.elsewhere, "\(name): \(step.vault)")
                #expect(refusal.known == .secretHomeElsewhere)
                #expect(refusal.codeClass == .permanent)
                #expect(!refusal.isRetryable)
                #expect(refusal.sentence == "The secrets are kept on another computer.")
                #expect(throws: SecretReplyFault.unexpectedStatus("none")) { try SecretReply.deleteRequest(from: body) }
                continue
            }
            served.insert(step.vault)
            let request = try SecretReply.deleteRequest(from: body)
            let statement = try SecretDeleteStatement(bytes: request.statement)
            #expect(statement.memberID == Samples.memberID(step.vault), "\(name): \(step.vault)")
            #expect(statement.requestID == request.requestID)
            #expect(statement.secret.name == entry.name)
            #expect(statement.secret.incarnation == entry.incarnation)

            // From the vault that served it, the statement is the proposal,
            // and asking for it sent nothing but the one request.
            let rig = Rig()
            try await rig.play(name)
            let proposal = try await rig.fixture.session(over: rig.vault(step.vault)).proposeDelete(of: entry)
            #expect(proposal.request.statement == request.statement)
            #expect(await rig.vault(step.vault).calls(.secretDelete) == [Samples.deleteCall], "\(name): \(step.vault)")

            // The same statement from the other vault names a vault this
            // session isn't talking to, so it is refused before anything is
            // signed.
            let other = Samples.other(step.vault)
            let stray = Rig()
            let text = try step.text()
            await stray.vault(other).always(.secretDelete, .body(text))
            let straySession = stray.fixture.session(over: stray.vault(other))
            await #expect(throws: SecretCallFailure.local(.deleteStatementMismatch)) {
                try await straySession.proposeDelete(of: entry)
            }
        }
        #expect(served == Samples.serving(name), "\(name)")
    }

    /// A delete refused with `secret_home_elsewhere`, from a page settled on
    /// the refusing vault: the phone signs and sends nothing more, doesn't say
    /// the secret was deleted, and shows its wrong-vault sentence. A settled
    /// page never asks the computers again, so that sentence names the page's
    /// own computer; the refusal's `remedy_member` is kept but not shown.
    @Test(arguments: caseNames) func aRefusedDeleteKeepsTheSecretAndSendsNothingMore(_ name: String) async throws {
        let refusing = try Samples.steps(name)
            .filter { $0.operation == "secret.delete" && !Samples.serving(name).contains($0.vault) }.map(\.vault)
        #expect(refusing == (name == "5_laptop_switched_after_unpair" ? [] : ["laptop"]), "\(name)")
        for vault in refusing {
            let rig = Rig()
            try await rig.play(name)
            let entry = SecretsPageFleetSamples.deployKey()
            let page = rig.settledPage(on: vault, entries: [entry])
            #expect(page.canChange)
            await page.delete(entry, on: page.session)
            #expect(await rig.vault(vault).calls(.secretDelete) == [Samples.deleteCall], "\(name): sent again or signed")
            #expect(await rig.sent(to: vault) == [
                "secret.home": 0, "secret.list": 0, "secret.delete": 1, "secret.revoke_grant": 0, "secret.deposit_keys": 1,
            ], "\(name)")
            #expect(await rig.sent(to: Samples.other(vault)).values.allSatisfy { $0 == 0 }, "\(name)")
            #expect(page.notice == nil, "\(name): \(page.notice ?? "")")
            #expect(page.deleting == nil)
            // The list leaves the screen until the person reads it again.
            #expect(page.phase == .needsRetry)
            #expect(page.home.notice == String(format: SecretsHomeModel.wrongVaultLine, Rig.name(vault)))
        }
    }
}

extension SecretsMixedFleetReplayTests {
    // MARK: Two switched vaults

    /// With both vaults switched, whichever answers first is the home for the
    /// whole check: the other's later fleet answer doesn't move the page, so
    /// the list is read from the first vault alone and the delete goes only
    /// there.
    @Test(arguments: ["desk", "laptop"]) func theFirstSwitchedVaultToAnswerStaysTheHome(_ first: String) async throws {
        let name = "5_laptop_switched_after_unpair"
        let rig = Rig()
        try await rig.play(name)
        let page = rig.page()
        try await rig.reload(page, firstAnswering: first)
        let other = Samples.other(first)
        #expect(page.home.home == Rig.home(first), "\(page.home.phase)")
        #expect(page.home.remembered == Rig.home(first))
        #expect(page.canChange)
        #expect(await rig.vault(other).calls(.secretHome).count == 1, "the other vault was not asked")
        #expect(await rig.vault(first).calls(.secretList).count == 1)
        #expect(await rig.vault(other).calls(.secretList).isEmpty, "the list was read from \(other)")
        #expect(page.phase == .loaded(Samples.inventory(name, vault: first).secrets))

        let session = try #require(page.session)
        let entry = try #require(page.entries.first)
        let proposal = try await session.proposeDelete(of: entry)
        #expect(try SecretDeleteStatement(bytes: proposal.request.statement).memberID == Samples.memberID(first))
        #expect(await rig.vault(first).calls(.secretDelete) == [Samples.deleteCall])
        #expect(await rig.vault(other).calls(.secretDelete).isEmpty, "a delete went to \(other)")
    }

    /// A remembered desk that answers before the laptop is the home again on
    /// the next check, and the laptop's later answer doesn't move it.
    @Test func aRememberedSwitchedVaultThatAnswersFirstStaysTheHome() async throws {
        let rig = Rig()
        try await rig.play("5_laptop_switched_after_unpair")
        let page = rig.page()
        try await rig.reload(page, firstAnswering: "desk")
        #expect(page.home.remembered == Rig.home("desk"))
        try await rig.reload(page, firstAnswering: "desk")
        #expect(page.home.home == Rig.home("desk"), "\(page.home.phase)")
        #expect(page.home.remembered == Rig.home("desk"))
        #expect(await rig.vault("laptop").calls(.secretHome).count == 2)
        #expect(await rig.vault("laptop").calls(.secretList).isEmpty, "the list was read from the laptop")
    }
}
