import Foundation

/// Which paired computer keeps the phone's agent secrets, worked out from what
/// paired computers whose live operation list offers `secret.home` answered.
///
/// The person keeps one set of agent secrets, on one home computer. Agents on
/// the other computers ask their own vault, which forwards the request to the
/// home, so this phone has to know the home before it writes anything, and
/// before it can say which computer holds a grant. The answer made here is the
/// one source for the Secrets page: the page reads and writes only through the
/// computer found here.
///
/// A home must identify itself and its member id must match exactly one
/// paired computer. Two homes, an answer naming a different home, or a setup
/// refusal block further reads and changes.
///
/// A vault that switched to fleet permissions (`mode: "fleet"`) has no single
/// home behind it: every switched vault lists the same fleet permissions and
/// takes the same changes. Several of them answering is normal, so the page
/// uses one of them as its home, and only vaults that still forward can
/// disagree, with each other or by naming a computer that isn't a switched
/// vault.
///
/// An unanswered computer doesn't hide a home that answered without any
/// contradictions: every read and write goes directly to the vault that says
/// it keeps the secrets. A later check can reveal a second home when it answers.
/// Without an answering home, unanswered computers leave the question open.
enum SecretHome {
    /// One paired computer's answer, whatever it was.
    struct Report: Equatable, Sendable {
        /// The paired computer's key (`PairedComputer.id`).
        let computerKey: String
        /// The name the person saved for it, for the page's words.
        let computerName: String?
        /// Its member id as its own vault names its computer
        /// (`ManagementClient.vaultMemberID`). A `secret.home` answer from a
        /// computer that never joined a federation omits it, and this is where
        /// that computer's own id comes from.
        let memberID: String?
        /// `.answer` for a reply to `secret.home`, `.refused` for a refusal of
        /// it.
        let result: Result

        enum Result: Equatable, Sendable {
            case answer(SecretHomeAnswer)
            case refused(SecretRefusal)
        }

        /// On secret.home alone, the vault returns not_found before reading
        /// its role. This is neither a home claim nor a conflict.
        var declinedLookup: Bool {
            if case let .refused(refusal) = result { return refusal.known == .notFound }
            return false
        }
    }

    /// A paired computer that offered `secret.home` but couldn't tell the
    /// phone where secrets live, including one that didn't admit the query.
    struct Dropout: Equatable, Sendable {
        let computerKey: String
        let computerName: String?
    }

    /// The computer that keeps the secrets.
    struct Home: Equatable, Sendable {
        /// The paired computer's key (`PairedComputer.id`).
        let computerKey: String
        let computerName: String?
        /// The home's member id, as the statements this phone reads name it.
        let memberID: String

        /// The name to use in a sentence. A computer the phone has no name for
        /// is named by the id its vault goes by.
        var displayName: String { computerName ?? memberID }

        /// The page's one quiet line under its title: "Kept on home-mac".
        var keptLine: String { String(localized: .Secrets.secretsKeptOn(computer: displayName)) }
    }

    /// Where the secrets are, or why that can't be said.
    enum Resolution: Equatable, Sendable {
        /// `home` keeps the secrets; `unasked` didn't answer this check.
        case found(Home, unasked: [Dropout] = [])
        /// No paired computer offers `secret.home`, so none of them keeps
        /// agent secrets for this phone yet.
        case noVault
        /// The computers disagree, or a home can't be placed. `lines` explain
        /// why using selected reports, with a name or id for each computer.
        case disagreement([Line])
        /// No home answered and some computers couldn't be asked. `previous`
        /// keeps the earlier home only if it answered this check. `lines`
        /// identify the unanswered computers.
        case incomplete(previous: Home?, lines: [Line])
    }

    /// What one computer reported, as the page says it: `<name>: <sentence>`.
    struct Line: Equatable, Sendable {
        let computerName: String
        let sentence: String
        /// Why the computer couldn't say where the secrets are.
        var reason: TroubleNote.Reason? = nil

        var text: String { "\(computerName): \(sentence)" }
        var note: TroubleNote { TroubleNote(text, reason) }
    }

    /// What is remembered between checks: the home the phone resolved.
    struct Snapshot: Equatable, Sendable {
        let computerKey: String
        let computerName: String?
        let memberID: String

        init(_ home: Home) {
            computerKey = home.computerKey
            computerName = home.computerName
            memberID = home.memberID
        }

        var home: Home { Home(computerKey: computerKey, computerName: computerName, memberID: memberID) }
    }

    // MARK: Words

    /// The page's sentences. All fixed, so no computer's text reaches the page
    /// through one. A computer's reason comes as a code, and the shared words
    /// have the sentence for it. Computers use their saved name when available,
    /// otherwise the home's member id or, in report lines, the paired
    /// computer's key.
    static let noVaultLine = String(localized: .Secrets.secretsNowhere)
    static let disagreementHeading =
        String(localized: .Secrets.secretsDisagree)
    static let incompleteHeading =
        String(localized: .Secrets.secretsSomeNotAsked)
    /// What the list says when it is read before any home is known.
    static let noHomeLine = String(localized: .Secrets.secretsNotFound)

    // MARK: Resolving

    /// Works out where the secrets are, from replies to `secret.home`.
    ///
    /// `reports` is one report per paired computer that offered `secret.home`
    /// and answered, refusals included; `dropouts` are those that offered it
    /// and didn't answer; `unoffered` are the paired computers whose live
    /// operation list doesn't offer it at all. `pairedMemberIDs` maps every
    /// paired computer's member id back to that computer, including those that
    /// didn't answer or offer the query (`SecretVaultMembers.computer(named:)`).
    /// `previous` is the home resolved before this check, if any. `held` is the
    /// home an earlier reading of this same check already found.
    ///
    /// Among switched vaults the home is the one this check already found, so
    /// the page never moves between equivalent vaults partway through a check;
    /// then the remembered home; then the first in the order of the paired
    /// computers.
    static func resolve(
        reports: [Report], dropouts: [Dropout], unoffered _: [Dropout],
        pairedMemberIDs: SecretVaultMembers, previous: Snapshot?, held: Snapshot? = nil
    ) -> Resolution {
        // Keep the full pairing map, even for vaults that couldn't answer.
        let unasked = dropouts + reports.compactMap { report in
            report.declinedLookup ? Dropout(computerKey: report.computerKey, computerName: report.computerName) : nil
        }
        let reports = reports.filter { !$0.declinedLookup }
        var lines: [Line] = []
        // Vaults that still forward and say they keep the secrets themselves.
        var homes: [Claim] = []
        // Vaults that switched to fleet permissions: candidates for the home,
        // never rivals of each other.
        var fleet: [Claim] = []
        // Each answer that doesn't say it is the home: where it points, if it
        // points anywhere at all.
        var pointers: [(report: Report, target: String)] = []
        for report in reports {
            switch report.result {
            case let .refused(refusal):
                lines.append(Line(computerName: label(report), sentence: refusalSentence(refusal, computer: report.computerName),
                                  reason: refusalReason(refusal, label: label(report), computer: report.computerName)))
            case let .answer(answer):
                if answer.isHome {
                    if let memberID = report.memberID, answer.memberID(of: memberID) == memberID {
                        if answer.isFleetHome {
                            fleet.append((report.computerKey, report.computerName, memberID))
                        } else {
                            homes.append((report.computerKey, report.computerName, memberID))
                        }
                    } else {
                        lines.append(Line(
                            computerName: label(report),
                            sentence: String(localized: .Secrets.secretsLineIdUnknown)))
                    }
                } else if let target = answer.namedMemberID {
                    pointers.append((report, target))
                } else {
                    lines.append(Line(
                        computerName: label(report),
                        sentence: String(localized: .Secrets.secretsLineElsewhere)))
                }
            }
        }

        let dropoutLines = unasked.map {
            Line(computerName: name($0.computerName, $0.computerKey), sentence: String(localized: .Secrets.secretsLineNotAsked))
        }
        let home: Claim
        // The member ids a forwarding vault may name without disagreeing.
        let agreeing: Set<String>
        if let pick = fleetHome(fleet, held: held, previous: previous, paired: pairedMemberIDs) {
            // A vault that still forwards yet says it keeps the secrets itself
            // contradicts the switched vaults.
            for other in homes {
                lines.append(Line(
                    computerName: name(other.name, other.key),
                    sentence: String(localized: .Secrets.secretsLineTwoKeep)))
            }
            home = pick
            agreeing = Set(fleet.map { $0.memberID })
        } else {
            if homes.count > 1 {
                for claim in homes {
                    lines.append(Line(
                        computerName: name(claim.name, claim.key),
                        sentence: String(localized: .Secrets.secretsLineTwoKeep)))
                }
                return .disagreement(sorted(lines + dropoutLines))
            }
            guard let only = homes.first else {
                // A pointer alone can't locate a home that may be among the
                // unanswered computers. Refusals and unplaceable home claims
                // still disagree, even without a usable home.
                if !unasked.isEmpty, lines.isEmpty {
                    let kept = previous.flatMap { previous in
                        reports.contains(where: { $0.computerKey == previous.computerKey }) ? previous.home : nil
                    }
                    return .incomplete(previous: kept, lines: sorted(dropoutLines))
                }
                // With no unanswered computers and no contradictory reports,
                // nothing keeps agent secrets. Otherwise explain the
                // disagreement.
                if lines.isEmpty, pointers.isEmpty { return .noVault }
                return .disagreement(sorted(
                    lines + unresolvedPointerLines(pointers, reports: reports, paired: pairedMemberIDs)
                        + dropoutLines))
            }
            home = only
            agreeing = [only.memberID]
        }
        guard let homeIndex = pairedMemberIDs.computer(named: home.memberID), homeIndex >= 0 else {
            lines.append(Line(
                computerName: name(home.name, home.key),
                sentence: String(localized: .Secrets.secretsLineUnmatched)))
            return .disagreement(sorted(lines + dropoutLines))
        }
        for pointer in pointers where !agreeing.contains(pointer.target) {
            let kept = name(home.name, home.key)
            let sentence = switch member(pointer.target, reports: reports, paired: pairedMemberIDs) {
            case let .named(target): String(localized: .Secrets.secretsLineOther(computer: target, home: kept))
            case .paired: String(localized: .Secrets.secretsLineOtherAnotherPaired(home: kept))
            case .unpaired: String(localized: .Secrets.secretsLineOtherUnpaired(home: kept))
            }
            lines.append(Line(computerName: label(pointer.report), sentence: sentence))
        }
        guard lines.isEmpty else { return .disagreement(sorted(lines + dropoutLines)) }
        return .found(Home(
            computerKey: home.key, computerName: home.name, memberID: home.memberID), unasked: unasked)
    }

    /// Resolves from what one check read, keeping the home a check before this
    /// one found. This is the call the page's model makes. `held` is the home
    /// an earlier reading of the same check found.
    static func resolve(
        reports: [Report], dropouts: [Dropout], unoffered: [Dropout],
        pairedMemberIDs: SecretVaultMembers, remembered: Home?, held: Home? = nil
    ) -> Resolution {
        resolve(
            reports: reports, dropouts: dropouts, unoffered: unoffered,
            pairedMemberIDs: pairedMemberIDs, previous: remembered.map(Snapshot.init),
            held: held.map(Snapshot.init))
    }

    // MARK: Helpers

    /// A computer that says it keeps the secrets: its key, saved name and
    /// member id.
    private typealias Claim = (key: String, name: String?, memberID: String)

    /// Which switched vault the page uses as its home, or nil when none
    /// answered as one. Every switched vault is equivalent, so the pick only
    /// has to be steady: the one this check already found, then the one
    /// remembered from an earlier check, then the first in the order of the
    /// paired computers, whatever order the answers arrived in.
    private static func fleetHome(
        _ fleet: [Claim], held: Snapshot?, previous: Snapshot?, paired: SecretVaultMembers
    ) -> Claim? {
        for kept in [held, previous].compactMap({ $0 }) {
            if let claim = fleet.first(where: { $0.key == kept.computerKey }) { return claim }
        }
        // A vault this phone can't match to one paired computer goes last;
        // the order the reports came in breaks any remaining tie.
        return fleet.enumerated().min { lhs, rhs in
            let left = paired.computer(named: lhs.element.memberID) ?? Int.max
            let right = paired.computer(named: rhs.element.memberID) ?? Int.max
            return (left, lhs.offset) < (right, rhs.offset)
        }?.element
    }

    private static func name(_ computerName: String?, _ computerKey: String) -> String {
        computerName ?? computerKey
    }

    private static func label(_ report: Report) -> String {
        name(report.computerName, report.computerKey)
    }

    /// What the page can say about the computer a member id stands for. A
    /// member id is never shown.
    private enum Member {
        /// It answered, so its saved name stands in the sentence.
        case named(String)
        /// It's paired but didn't answer.
        case paired
        /// No paired computer has that id.
        case unpaired
    }

    private static func member(
        _ memberID: String, reports: [Report], paired: SecretVaultMembers
    ) -> Member {
        if let report = reports.first(where: { $0.memberID == memberID }) { return .named(label(report)) }
        return paired.computer(named: memberID) == nil ? .unpaired : .paired
    }

    /// What a refusal means for the page, said without the computer's own
    /// words. A refusal this app has no sentence for is named by its code.
    static func refusalSentence(_ refusal: SecretRefusal, computer: String? = nil) -> String {
        switch refusal.known {
        case .secretHomeElsewhere, .remoteSetupIncomplete:
            return String(localized: .Secrets.secretsLineCantTell)
        default:
            return refusal.sentence(computer: computer)
        }
    }

    /// Why the vault refused. Nil when it gave no reason, and for the two codes whose sentence here says where the secrets are or what
    /// the person has to finish first.
    private static func refusalReason(_ refusal: SecretRefusal, label: String, computer: String?) -> TroubleNote.Reason? {
        switch refusal.known {
        case .secretHomeElsewhere, .remoteSetupIncomplete: nil
        default: refusal.note("", after: "\(label):", changes: false, on: computer).reason
        }
    }

    /// Lines for computers pointing at an id no paired computer has, when no
    /// computer said it is the home.
    private static func unresolvedPointerLines(
        _ pointers: [(report: Report, target: String)], reports: [Report], paired: SecretVaultMembers
    ) -> [Line] {
        pointers.map { pointer in
            let sentence = switch member(pointer.target, reports: reports, paired: paired) {
            case let .named(target): String(localized: .Secrets.secretsLineSilent(computer: target))
            case .paired: String(localized: .Secrets.secretsLineSilentAnotherPaired)
            case .unpaired: String(localized: .Secrets.secretsLineUnpaired)
            }
            return Line(computerName: label(pointer.report), sentence: sentence)
        }
    }

    private static func sorted(_ lines: [Line]) -> [Line] {
        lines.sorted { $0.text.localizedStandardCompare($1.text) == .orderedAscending }
    }
}
