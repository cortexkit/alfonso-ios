import UIKit

/// The words and colours the Secrets page uses for a fleet vault's listing.
///
/// Holder names, faces and duration lines stay `SecretPresentation`'s; this
/// adds only the state lines, headings and notes the fleet listing needs.
enum SecretFleetPresentation {
    static func catchUpLine(_ computer: String) -> String {
        String(localized: .Secrets.secretsCatchingUp(computer: computer))
    }
    static let otherComputersHeading = String(localized: .Secrets.secretOnOthers)
    static let onlyElsewhereHeading = String(localized: .Secrets.secretOnlyElsewhere)
    /// The group heading for a computer none of this phone's pairings has the key of.
    static let unpairedHeading = String(localized: .Secrets.secretUnpairedFirst)
    /// Under a computer that hasn't recently said how it holds the name.
    static func mayDifferNote(_ computer: String) -> String { String(localized: .Secrets.secretMayDiffer(computer: computer)) }
    static let notActiveYet = String(localized: .Secrets.secretNotYet)
    static let removing = String(localized: .Secrets.secretRemoving)

    enum Tone: Equatable {
        case allowed, waiting, quiet
    }

    /// The last line of one of this computer's own rows, or nil when a row
    /// needs none (it serves, or its state is one this build doesn't know).
    static func ownStateLine(_ state: SecretFleetGrant.State) -> (String, Tone)? {
        switch state {
        case .held: (notActiveYet, .waiting)
        case .removed: (removing, .quiet)
        case .live, .unconfirmed, .other: nil
        }
    }

    /// The last line of a copy's row on `computer` (a paired computer's name,
    /// or nil for one this phone isn't paired with), or nil for a state this
    /// build doesn't know.
    static func copyStateLine(_ state: SecretFleetGrant.State, computer: String?) -> (String, Tone)? {
        switch state {
        case .live: (String(localized: .Secrets.secretAllowedOn(computer: computer)), .allowed)
        case .held: (String(localized: .Secrets.secretNotYetOn(computer: computer)), .waiting)
        case .removed: (String(localized: .Secrets.secretRemovedOn(computer: computer)), .quiet)
        case .unconfirmed: (String(localized: .Secrets.secretNotConfirmed(computer: computer)), .waiting)
        case .other: nil
        }
    }

    /// A copy the person has just revoked. Its computer goes on using it, and
    /// the vault goes on listing it, until that computer hears of the revoke.
    static func revokedCopyLine(computer: String?) -> (String, Tone) {
        (removing + " " + String(localized: .Secrets.secretStillCountsOn(computer: computer)), .waiting)
    }

    /// The paired computer whose static key `memberID` names, by the name the
    /// person saved for it; nil when no pairing has that key.
    ///
    /// `pairings` carries each pairing's key as `PairedComputer.id` does: the
    /// 32-byte X25519 static public key in hex.
    static func computerName(_ memberID: String, pairings: [(key: String, name: String?)]) -> String? {
        for pairing in pairings where ComputerFingerprint.vaultMember(computerID: pairing.key) == memberID {
            if let name = pairing.name, !name.isEmpty { return name }
        }
        return nil
    }

    /// The details line of a copy or own row, for the page's clock to notice
    /// when it changes.
    static func details(_ grant: SecretFleetGrant, now: Date) -> String {
        if let flow = grant.flowSummary { return SecretPresentation.flowGrantDetails(flow, now: now) }
        guard let summary = grant.agentSummary else { return "" }
        return SecretPresentation.grantDetails(summary, now: now)
    }
}

/// The page's colours for state lines. The paper palette's moss and amber are
/// too light to read as small text on a white card, so the light values are
/// deeper; the dark values are the palette's own.
@MainActor
enum SecretFleetColors {
    static let allowed = UIColor(light: UIColor(red: 0.282, green: 0.494, blue: 0.325, alpha: 1),
                                 dark: UIColor(red: 0.52, green: 0.74, blue: 0.40, alpha: 1))
    static let waiting = UIColor(light: UIColor(red: 0.651, green: 0.455, blue: 0.153, alpha: 1),
                                 dark: UIColor(red: 0.949, green: 0.639, blue: 0.302, alpha: 1))

    static func color(_ tone: SecretFleetPresentation.Tone) -> UIColor {
        switch tone {
        case .allowed: allowed
        case .waiting: waiting
        case .quiet: PaperPalette.inkSoft
        }
    }
}

/// A fleet listing arranged for the page: each secret's copies grouped by
/// computer, and the names held only on other computers.
struct SecretFleetPage: Equatable {
    /// One other computer's copies for one secret.
    struct Group: Equatable {
        let memberID: String
        /// The paired computer's name, or nil when this phone isn't paired with it.
        let computer: String?
        let copies: SecretFleetCopies
    }

    let catchUpComplete: Bool
    private var groups: [String: [Group]]
    /// Secret names this computer doesn't hold, in the page's order.
    private(set) var onlyElsewhere: [String]

    init(listing: SecretFleetListing, heldNames: Set<String>, computerName: (String) -> String?) {
        catchUpComplete = listing.catchUpComplete
        var groups: [String: [Group]] = [:]
        for other in listing.otherComputers {
            let name = computerName(other.memberID)
            for copies in other.secrets {
                groups[copies.name, default: []].append(Group(memberID: other.memberID, computer: name, copies: copies))
            }
        }
        // Nothing about permissions shows before the catch-up completes, so a
        // name known only from copies has nothing to show either.
        self.groups = listing.catchUpComplete ? groups : [:]
        onlyElsewhere = self.groups.keys.filter { !heldNames.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The copies of `name`'s permissions on other computers, in the vault's
    /// order of computers.
    func groups(for name: String) -> [Group] { groups[name] ?? [] }

    /// Without what other computers show as cards of their own: under "Only on
    /// other computers" such a card takes the place of that computer's line.
    /// `names` are the secrets each vault keeps alone, by its member id.
    func leavingOut(_ names: [String: Set<String>]) -> SecretFleetPage {
        var page = self
        for name in onlyElsewhere {
            page.groups[name] = groups(for: name).filter { names[$0.memberID]?.contains(name) != true }
        }
        page.onlyElsewhere = onlyElsewhere.filter { !page.groups(for: $0).isEmpty }
        return page
    }

    /// The name of the secret a copy with `grantID` belongs to, if any.
    func secretName(ofCopy grantID: String) -> String? {
        groups.first { $0.value.contains { $0.copies.grants.contains { $0.grantID == grantID } } }?.key
    }
}
