import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// `SecretHome`'s rules, one test per rule, fed from the vault's own samples
/// where a sample has the shape a computer's answer takes.
///
/// A wrong resolution is the page writing to a vault that doesn't keep the
/// secrets, so every rule is checked here on its own rather than only through
/// the page.
@Suite struct SecretHomeTests {
    // MARK: The computers these tests pair

    static let alphaKey = String(repeating: "a", count: 64)
    static let betaKey = String(repeating: "b", count: 64)
    static let gammaKey = String(repeating: "c", count: 64)
    static let alphaMember = "fed-computer:\(String(repeating: "1", count: 32))"
    static let betaMember = "fed-computer:\(String(repeating: "2", count: 32))"
    static let gammaMember = "fed-computer:\(String(repeating: "3", count: 32))"
    /// A computer no pairing of this phone has.
    static let strangerMember = "fed-computer:\(String(repeating: "9", count: 32))"

    // MARK: Answers, from the vault's samples where one has the shape

    /// The `{home: true, home_member_id: <its own id>}` answer, the shape the
    /// vault's `home.self.named` sample carries.
    static func selfNamed(_ member: String) -> SecretHomeAnswer {
        SecretHomeAnswer(isHome: true, namedMemberID: member)
    }

    /// The `{home: false, home_member_id: <the home>}` answer, the shape the
    /// vault's `home.remote.named` sample carries.
    static func remote(naming member: String) -> SecretHomeAnswer {
        SecretHomeAnswer(isHome: false, namedMemberID: member)
    }

    /// The `{home: true, home_member_id: null}` answer, the shape the vault's
    /// `home.unset.single` sample carries: a computer that never joined a
    /// federation.
    static var alone: SecretHomeAnswer { SecretHomeAnswer(isHome: true, namedMemberID: nil) }

    /// The `{home: true, home_member_id: null, mode: "fleet"}` answer a vault
    /// gives once it has switched to fleet permissions.
    static var fleet: SecretHomeAnswer {
        SecretHomeAnswer(isHome: true, namedMemberID: nil, mode: SecretHomeAnswer.fleetMode)
    }

    static func report(
        _ key: String, _ name: String?, _ memberID: String?, _ answer: SecretHomeAnswer
    ) -> SecretHome.Report {
        SecretHome.Report(computerKey: key, computerName: name, memberID: memberID, result: .answer(answer))
    }

    static func refused(
        _ key: String, _ name: String?, _ memberID: String?, code: String, remedy: String? = nil
    ) -> SecretHome.Report {
        SecretHome.Report(
            computerKey: key, computerName: name, memberID: memberID,
            result: .refused(SecretRefusal(code: code, sentClass: "permanent", remedyMemberID: remedy)))
    }

    static func dropout(_ key: String, _ name: String?) -> SecretHome.Dropout {
        SecretHome.Dropout(computerKey: key, computerName: name)
    }

    /// The pairing's member ids, in the order the paired computers were saved.
    static func members(_ ids: [String?]) -> SecretVaultMembers { SecretVaultMembers(memberIDs: ids) }

    static func resolve(
        _ reports: [SecretHome.Report], dropouts: [SecretHome.Dropout] = [],
        members ids: [String?] = [alphaMember, betaMember, gammaMember],
        previous: SecretHome.Home? = nil, held: SecretHome.Home? = nil
    ) -> SecretHome.Resolution {
        SecretHome.resolve(
            reports: reports, dropouts: dropouts, unoffered: [],
            pairedMemberIDs: members(ids), previous: previous.map(SecretHome.Snapshot.init),
            held: held.map(SecretHome.Snapshot.init))
    }

    // MARK: The single home

    @Test func oneHomeEveryOtherComputerNamesIsFound() throws {
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.selfNamed(Self.alphaMember)),
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.alphaMember)),
        ])
        let home = try #require(try homeOf(resolution))
        #expect(home.computerKey == Self.alphaKey)
        #expect(home.computerName == "home-mac")
        #expect(home.memberID == Self.alphaMember)
        #expect(home.displayName == "home-mac")
        #expect(home.keptLine == "Kept on home-mac")
    }

    /// A home that never joined a federation says so without an id, and keeps
    /// its own secrets: the id is the one its own vault goes by.
    @Test func aHomeThatNamedNothingIsItself() throws {
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.alone),
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.alphaMember)),
        ])
        #expect(try homeOf(resolution)?.memberID == Self.alphaMember)
    }

    /// A computer whose home answer names its own id, and a remote that names
    /// the same computer, still resolve to that one computer.
    @Test func aRemoteNamingTheHomeAgrees() throws {
        let resolution = Self.resolve([
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.alphaMember)),
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.alone),
        ])
        #expect(try homeOf(resolution)?.computerKey == Self.alphaKey)
    }

    // MARK: No vault

    @Test func noComputerOfferingTheQueryMeansNoVault() {
        #expect(Self.resolve([]) == .noVault)
    }

    @Test func aClosedPhoneRouteAloneProvesNeitherAHomeNorTheAbsenceOfAVault() {
        let previous = SecretHome.Home(computerKey: Self.alphaKey, computerName: "home-mac", memberID: Self.alphaMember)
        let resolution = Self.resolve([
            Self.refused(Self.alphaKey, "home-mac", Self.alphaMember, code: "not_found"),
        ], previous: previous)
        #expect(resolution == .incomplete(previous: nil, lines: [
            SecretHome.Line(computerName: "home-mac", sentence: "couldn't be asked."),
        ]))
    }

    @Test(arguments: ["phone_not_registered", "remote_setup_incomplete", "unknown_refusal"])
    func aRefusedHomeQueryIsNotTreatedAsNoVault(_ code: String) {
        let resolution = Self.resolve([Self.refused(Self.alphaKey, "home-mac", Self.alphaMember, code: code)])
        guard case let .disagreement(lines) = resolution else {
            Issue.record("a refused home query resolved to \(resolution)")
            return
        }
        #expect(lines.map(\.computerName) == ["home-mac"])
    }

    // MARK: Disagreement

    @Test func aClosedPhoneRouteDoesNotOverrideOtherReportsOrMakeAnAmbiguousMemberUnique() {
        let home = Self.report(Self.alphaKey, "desk", Self.alphaMember, Self.selfNamed(Self.alphaMember))
        let closed = Self.refused(Self.betaKey, "studio", Self.betaMember, code: "not_found")
        let other = Self.gammaMember
        for conflict in [
            Self.report(Self.gammaKey, "third", other, Self.selfNamed(other)),
            Self.report(Self.gammaKey, "third", other, Self.remote(naming: Self.betaMember)),
            Self.refused(Self.gammaKey, "third", other, code: "remote_setup_incomplete"),
            Self.refused(Self.gammaKey, "third", other, code: "unknown_refusal"),
        ] {
            guard case .disagreement = Self.resolve([closed, home, conflict]) else {
                Issue.record("a conflicting answer was ignored: \(conflict)")
                continue
            }
        }
        let duplicate = Self.refused(Self.betaKey, "studio", Self.alphaMember, code: "not_found")
        guard case .disagreement = Self.resolve([home, duplicate], members: [Self.alphaMember, Self.alphaMember]) else {
            Issue.record("a repeated member id no longer blocked the lookup")
            return
        }
    }

    @Test func twoHomesAreADisagreement() {
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.selfNamed(Self.alphaMember)),
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.selfNamed(Self.betaMember)),
        ])
        guard case let .disagreement(lines) = resolution else {
            Issue.record("two homes resolved to \(resolution)")
            return
        }
        #expect(lines.map(\.text) == [
            "home-mac: says it keeps the secrets, and so does another computer.",
            "studio: says it keeps the secrets, and so does another computer.",
        ])
        // Neither computer is chosen: nothing may be written.
        #expect(!lines.isEmpty)
    }

    /// A remote pointing at a computer that isn't the home must not be sent
    /// there.
    @Test func aRemotePointingAtAnotherComputerIsADisagreement() {
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.selfNamed(Self.alphaMember)),
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.gammaMember)),
        ])
        guard case let .disagreement(lines) = resolution else {
            Issue.record("a conflicting pointer resolved to \(resolution)")
            return
        }
        // Computers are named, never shown by member id.
        #expect(lines.map(\.text) == [
            "studio: says the secrets are kept on another paired computer, not on home-mac.",
        ])
    }

    /// A remote pointing at a computer this phone hasn't paired: the home can't
    /// be reached from here, whatever the other computer says.
    @Test func aRemotePointingAtAnUnpairedComputerIsADisagreement() {
        let resolution = Self.resolve([
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.strangerMember)),
        ])
        guard case let .disagreement(lines) = resolution else {
            Issue.record("an unpaired pointer resolved to \(resolution)")
            return
        }
        #expect(lines.map(\.text) == [
            "studio: says the secrets are kept on a computer that isn't paired with this phone.",
        ])
    }

    /// A home naming a computer the phone hasn't paired can't be written to,
    /// even though it says it keeps the secrets itself.
    @Test func aHomeNamingAnUnpairedComputerIsADisagreement() {
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.remote(naming: Self.strangerMember)),
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.strangerMember)),
        ])
        guard case let .disagreement(lines) = resolution else {
            Issue.record("an unpaired home resolved to \(resolution)")
            return
        }
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { $0.text.hasSuffix("a computer that isn't paired with this phone.") })
        #expect(lines.allSatisfy { !$0.text.contains("fed-computer:") })
    }

    /// `remote_setup_incomplete` from any computer leaves the home unplaceable,
    /// whatever the other computers said.
    @Test func anIncompleteSetupIsADisagreement() {
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.selfNamed(Self.alphaMember)),
            Self.refused(
                Self.betaKey, "studio", Self.betaMember, code: "remote_setup_incomplete",
                remedy: Self.alphaMember),
        ])
        guard case let .disagreement(lines) = resolution else {
            Issue.record("an incomplete setup resolved to \(resolution)")
            return
        }
        #expect(lines == [SecretHome.Line(
            computerName: "studio", sentence: "can't tell which computer keeps the secrets.")])
    }

    /// A computer that says it is the home without an id, and one that points
    /// nowhere, are both reported, each by its own name.
    @Test func homesAndPointersThatSayNothingAreReportedByName() {
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", nil, Self.alone),
            Self.report(Self.betaKey, "studio", Self.betaMember, SecretHomeAnswer(isHome: false, namedMemberID: nil)),
        ])
        guard case let .disagreement(lines) = resolution else {
            Issue.record("unplaceable answers resolved to \(resolution)")
            return
        }
        #expect(lines.map(\.text) == [
            "home-mac: says it keeps the secrets, but this phone doesn't know its member id.",
            "studio: says the secrets are kept on another computer, but doesn't say which.",
        ])
    }

    // MARK: A computer that didn't answer

    /// The kept home stands while another computer couldn't be asked.
    @Test func anUnreachableOtherComputerKeepsTheKnownHome() {
        let known = SecretHome.Home(computerKey: Self.alphaKey, computerName: "home-mac", memberID: Self.alphaMember)
        let resolution = Self.resolve(
            [Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.selfNamed(Self.alphaMember))],
            dropouts: [Self.dropout(Self.betaKey, "studio")], previous: known)
        #expect(resolution == .found(known, unasked: [Self.dropout(Self.betaKey, "studio")]))
    }

    /// The home itself not answering means the secrets can't be read or
    /// changed, so no old answer is kept.
    @Test func anUnreachableHomeIsNotKept() {
        let known = SecretHome.Home(computerKey: Self.alphaKey, computerName: "home-mac", memberID: Self.alphaMember)
        let resolution = Self.resolve(
            [Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.alphaMember))],
            dropouts: [Self.dropout(Self.alphaKey, "home-mac")], previous: known)
        guard case let .incomplete(previous, lines) = resolution else {
            Issue.record("an unreachable home resolved to \(resolution)")
            return
        }
        #expect(previous == nil, "a home that didn't answer was kept")
        #expect(lines.map(\.text) == ["home-mac: couldn't be asked."])
    }

    /// An answering home is usable even on the first check with another computer offline.
    @Test func anAnsweredHomeIsFoundWithoutARememberedHomeWhenAnotherComputerDrops() throws {
        let resolution = Self.resolve(
            [Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.selfNamed(Self.alphaMember))],
            dropouts: [Self.dropout(Self.betaKey, "studio")])
        #expect(try homeOf(resolution) == SecretHome.Home(
            computerKey: Self.alphaKey, computerName: "home-mac", memberID: Self.alphaMember))
        #expect(resolution == .found(SecretHome.Home(
            computerKey: Self.alphaKey, computerName: "home-mac", memberID: Self.alphaMember),
            unasked: [Self.dropout(Self.betaKey, "studio")]))
    }

    @Test func twoAnsweringHomesStillDisagreeWhenAnotherComputerDrops() {
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.selfNamed(Self.alphaMember)),
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.selfNamed(Self.betaMember)),
        ], dropouts: [Self.dropout(Self.gammaKey, "Test VM")])
        #expect(resolution == .disagreement([
            SecretHome.Line(computerName: "home-mac", sentence: "says it keeps the secrets, and so does another computer."),
            SecretHome.Line(computerName: "studio", sentence: "says it keeps the secrets, and so does another computer."),
            SecretHome.Line(computerName: "Test VM", sentence: "couldn't be asked."),
        ]))
    }

    @Test(arguments: [false, true])
    func aContradictoryPointerStillDisagreesWhenAnotherComputerDrops(refused: Bool) {
        let closed = Self.refused(Self.gammaKey, "Test VM", Self.gammaMember, code: "not_found")
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.selfNamed(Self.alphaMember)),
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.gammaMember)),
        ] + (refused ? [closed] : []), dropouts: refused ? [] : [Self.dropout(Self.gammaKey, "Test VM")])
        #expect(resolution == .disagreement([
            SecretHome.Line(computerName: "studio", sentence: "says the secrets are kept on another paired computer, not on home-mac."),
            SecretHome.Line(computerName: "Test VM", sentence: "couldn't be asked."),
        ]))
    }

    @Test func aRefusalStillDisagreesWithoutAHomeWhenAnotherComputerDrops() {
        let resolution = Self.resolve([
            Self.refused(Self.alphaKey, "home-mac", Self.alphaMember, code: "remote_setup_incomplete"),
        ], dropouts: [Self.dropout(Self.betaKey, "studio")])
        #expect(resolution == .disagreement([
            SecretHome.Line(computerName: "home-mac", sentence: "can't tell which computer keeps the secrets."),
            SecretHome.Line(computerName: "studio", sentence: "couldn't be asked."),
        ]))
    }

    @Test func anUnplaceableHomeStillDisagreesWhenAnotherComputerDrops() {
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", nil, Self.alone),
        ], dropouts: [Self.dropout(Self.betaKey, "studio")])
        #expect(resolution == .disagreement([
            SecretHome.Line(computerName: "home-mac", sentence: "says it keeps the secrets, but this phone doesn't know its member id."),
            SecretHome.Line(computerName: "studio", sentence: "couldn't be asked."),
        ]))
    }

    @Test func onlyAnAnsweringPreviousHomeIsKeptWhenPointersLocateNoHome() {
        let known = SecretHome.Home(computerKey: Self.alphaKey, computerName: "home-mac", memberID: Self.alphaMember)
        let dropout = Self.dropout(Self.gammaKey, "Test VM")
        let lines = [SecretHome.Line(computerName: "Test VM", sentence: "couldn't be asked.")]
        let pointer = Self.report(Self.alphaKey, "home-mac", Self.alphaMember, Self.remote(naming: Self.gammaMember))
        #expect(Self.resolve([pointer], dropouts: [dropout], previous: known) == .incomplete(previous: known, lines: lines))
        #expect(Self.resolve([], dropouts: [dropout], previous: known) == .incomplete(previous: nil, lines: lines))
    }

    // MARK: Vaults switched to fleet permissions

    static let alphaHome = SecretHome.Home(computerKey: alphaKey, computerName: "home-mac", memberID: alphaMember)
    static let betaHome = SecretHome.Home(computerKey: betaKey, computerName: "studio", memberID: betaMember)

    static var alphaFleet: SecretHome.Report { report(alphaKey, "home-mac", alphaMember, fleet) }
    static var betaFleet: SecretHome.Report { report(betaKey, "studio", betaMember, fleet) }

    /// Only `mode: "fleet"` is fleet mode. A mode this build doesn't know, or
    /// none, is kept as sent and read as a vault that still forwards.
    @Test func theHomeAnswerKeepsItsMode() throws {
        func read(_ json: String) throws -> SecretHomeAnswer { try SecretReply.home(from: Data(json.utf8)) }
        let switched = try read(#"{"home":true,"home_member_id":null,"mode":"fleet"}"#)
        #expect(switched == Self.fleet)
        #expect(switched.isFleetHome)
        let unknown = try read(#"{"home":true,"home_member_id":null,"mode":"fleet-v2"}"#)
        #expect(unknown.mode == "fleet-v2")
        #expect(!unknown.isFleetHome)
        let forwarded = try read(#"{"home":true,"home_member_id":null,"mode":"forwarded"}"#)
        #expect(!forwarded.isFleetHome)
        #expect(try read(#"{"home":true,"home_member_id":null}"#) == Self.alone)
        #expect(try read(#"{"home":true,"home_member_id":null,"mode":null}"#) == Self.alone)
        // A pointer in fleet mode still points: only a home is a candidate.
        let pointer = try read(#"{"home":false,"home_member_id":"\#(Self.alphaMember)","mode":"fleet"}"#)
        #expect(!pointer.isFleetHome)
        #expect(throws: SecretReplyFault.malformed("mode")) {
            try read(#"{"home":true,"home_member_id":null,"mode":1}"#)
        }
    }

    /// Two switched vaults are not a disagreement; the remembered one stays
    /// the home, even when it is later in the pairing's order.
    @Test func twoSwitchedVaultsKeepTheRememberedHome() {
        let resolution = Self.resolve([Self.alphaFleet, Self.betaFleet], previous: Self.betaHome)
        #expect(resolution == .found(Self.betaHome))
    }

    /// With nothing remembered or found earlier, the first switched vault in
    /// the pairing's order is the home, whatever order the answers came in.
    @Test(arguments: [false, true]) func twoSwitchedVaultsPickTheFirstPairedComputer(reversed: Bool) {
        let reports = reversed ? [Self.betaFleet, Self.alphaFleet] : [Self.alphaFleet, Self.betaFleet]
        #expect(Self.resolve(reports) == .found(Self.alphaHome))
        // A remembered home that isn't a switched vault doesn't change that.
        let gamma = SecretHome.Home(computerKey: Self.gammaKey, computerName: "mini", memberID: Self.gammaMember)
        #expect(Self.resolve(reports, previous: gamma) == .found(Self.alphaHome))
    }

    /// Within one check the switched vault found first stays the home: a
    /// later switched answer, even from the remembered home, doesn't move it.
    @Test func theSwitchedVaultFoundFirstInACheckStaysTheHome() {
        // studio answers first while home-mac, the remembered home, is still
        // being asked: studio is the home now, without waiting.
        let first = Self.resolve(
            [Self.betaFleet], dropouts: [Self.dropout(Self.alphaKey, "home-mac")], previous: Self.alphaHome)
        #expect(first == .found(Self.betaHome, unasked: [Self.dropout(Self.alphaKey, "home-mac")]))
        let second = Self.resolve([Self.betaFleet, Self.alphaFleet], previous: Self.alphaHome, held: Self.betaHome)
        #expect(second == .found(Self.betaHome))
    }

    /// A remembered home that answers first is the home, and the other
    /// switched vault answering later doesn't move it.
    @Test func aRememberedSwitchedVaultThatAnswersFirstStaysTheHome() {
        let first = Self.resolve(
            [Self.alphaFleet], dropouts: [Self.dropout(Self.betaKey, "studio")], previous: Self.alphaHome)
        #expect(first == .found(Self.alphaHome, unasked: [Self.dropout(Self.betaKey, "studio")]))
        let second = Self.resolve([Self.alphaFleet, Self.betaFleet], previous: Self.alphaHome, held: Self.alphaHome)
        #expect(second == .found(Self.alphaHome))
    }

    /// A vault that still forwards agrees when it names a switched vault,
    /// the one picked or another.
    @Test func aForwardingVaultNamingASwitchedVaultAgrees() {
        let naming = Self.resolve([
            Self.alphaFleet,
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.alphaMember)),
        ])
        #expect(naming == .found(Self.alphaHome))
        let namingAnother = Self.resolve([
            Self.alphaFleet,
            Self.report(Self.gammaKey, "mini", Self.gammaMember, Self.remote(naming: Self.betaMember)),
            Self.betaFleet,
        ])
        #expect(namingAnother == .found(Self.alphaHome))
    }

    /// A vault that still forwards and names a computer that isn't a switched
    /// vault disagrees, as it does with a single home.
    @Test func aForwardingVaultNamingAnotherComputerDisagreesWithASwitchedVault() {
        let resolution = Self.resolve([
            Self.alphaFleet,
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.remote(naming: Self.gammaMember)),
        ])
        #expect(resolution == .disagreement([SecretHome.Line(
            computerName: "studio", sentence: "says the secrets are kept on another paired computer, not on home-mac.")]))
    }

    /// A vault that still forwards and says it keeps the secrets itself
    /// contradicts a switched vault.
    @Test func aForwardedHomeDisagreesWithASwitchedVault() {
        let resolution = Self.resolve([
            Self.alphaFleet,
            Self.report(Self.betaKey, "studio", Self.betaMember, Self.selfNamed(Self.betaMember)),
        ])
        #expect(resolution == .disagreement([SecretHome.Line(
            computerName: "studio", sentence: "says it keeps the secrets, and so does another computer.")]))
    }

    /// Two homes in a mode this build doesn't know are two forwarded homes,
    /// and so still a disagreement.
    @Test func twoHomesInAnUnknownModeStillDisagree() {
        let unknown = SecretHomeAnswer(isHome: true, namedMemberID: nil, mode: "fleet-v2")
        let resolution = Self.resolve([
            Self.report(Self.alphaKey, "home-mac", Self.alphaMember, unknown),
            Self.report(Self.betaKey, "studio", Self.betaMember, unknown),
        ])
        #expect(resolution == .disagreement([
            SecretHome.Line(computerName: "home-mac", sentence: "says it keeps the secrets, and so does another computer."),
            SecretHome.Line(computerName: "studio", sentence: "says it keeps the secrets, and so does another computer."),
        ]))
    }

    // MARK: Helpers

    private func homeOf(_ resolution: SecretHome.Resolution) throws -> SecretHome.Home? {
        guard case let .found(home, _) = resolution else { return nil }
        return home
    }
}
