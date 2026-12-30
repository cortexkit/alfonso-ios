import UIKit

/// A permission for a secret that another computer says it allows, and that
/// this vault can't check because it doesn't know the app that allowed it
/// (`shown_grants` of `secret.list`). It never counts here. The name is the one
/// that the other computer uses: a secret of that name here may be another one.
struct SecretReportedGrant: Equatable, Sendable, Identifiable {
    /// What a revoke has to name, whole: the vault takes none of the three alone.
    struct Reference: Hashable, Sendable {
        /// The computer that reports it, as `SecretOtherComputer.memberID`.
        let memberID: String
        let grantID: String
        let recordDigest: String

        /// For the sets that also hold the ids of this vault's own permissions.
        var id: String { "\(memberID)/\(grantID)/\(recordDigest)" }

        /// The params of `secret.revoke_grant` for a reported permission.
        var revokeRequest: [String: any Sendable] {
            ["shown": ["computer": memberID, "grant_id": grantID, "record_digest": recordDigest]]
        }
    }

    let secretName: String
    let reference: Reference
    let grant: SecretFleetGrant
    let canRevoke: Bool
    /// Whether it lets the holder sign in to a website with a saved login.
    let isSignIn: Bool

    var id: String { reference.id }

    /// A row that can't be read is left out: it allows nothing here, and the
    /// permissions of this vault must still show. The page says that some are
    /// missing, because they still count on the other computer.
    static func list(_ value: Any?) -> (read: [SecretReportedGrant], unread: Int) {
        let rows = value as? [Any] ?? []
        let read = rows.compactMap(SecretReportedGrant.init(object:))
        return (read, rows.count - read.count)
    }

    private init?(object value: Any) {
        guard let row = value as? [String: Any], let name = row["name"] as? String, !name.isEmpty,
              let memberID = row["computer"] as? String, SecretRules.isMemberID(memberID),
              let object = row["grant"] as? [String: Any],
              let grant = try? SecretFleetGrant(object: object, field: "shown_grants"), let digest = grant.recordDigest
        else { return nil }
        secretName = name
        reference = .init(memberID: memberID, grantID: grant.grantID, recordDigest: digest)
        self.grant = grant
        canRevoke = row["can_revoke"] as? Bool == true
        isSignIn = object["sign_in"] as? Bool == true
    }
}

/// What one other computer reports, for its group on the page.
struct SecretReport: Equatable, Sendable {
    struct Secret: Equatable, Sendable {
        let name: String
        let grants: [SecretReportedGrant]
    }

    let memberID: String
    /// The paired computer's name, or nil when this phone isn't paired with it.
    let computer: String?
    /// The start of its id, when another one on the page is called the same.
    var mark: String?
    let secrets: [Secret]

    /// The computers in the order of their names, unpaired ones last, and each
    /// one's secrets by name. The permissions of one secret keep the vault's order.
    static func arrange(_ grants: [SecretReportedGrant], computerName: (String) -> String?) -> [SecretReport] {
        let members = Set(grants.map(\.reference.memberID))
        let names = Dictionary(grouping: members) { computerName($0) ?? "" }
        return Dictionary(grouping: grants, by: \.reference.memberID).map { memberID, grants in
            let secrets = Dictionary(grouping: grants, by: \.secretName).map(Secret.init(name:grants:))
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let computer = computerName(memberID)
            let isAlone = names[computer ?? ""]?.count == 1
            return SecretReport(memberID: memberID, computer: computer, mark: isAlone ? nil : shortID(memberID, among: members), secrets: secrets)
        }.sorted { first, second in
            switch (first.computer, second.computer) {
            case let (one?, other?):
                let order = one.localizedStandardCompare(other)
                return order == .orderedSame ? first.memberID < second.memberID : order == .orderedAscending
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return first.memberID < second.memberID
            }
        }
    }

    /// The first characters after the "fed-computer:" of every id, as many as it takes to tell them all apart.
    private static func shortID(_ memberID: String, among members: Set<String>) -> String {
        func start(_ id: String, _ length: Int) -> Substring { (id.split(separator: ":").last ?? "").prefix(length) }
        let length = (4...32).first { length in Set(members.map { start($0, length) }).count == members.count } ?? 32
        return String(start(memberID, length))
    }

    /// Only the secrets whose name has `query` in it; nil when none has.
    func matching(_ query: String) -> SecretReport? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = secrets.filter { trimmed.isEmpty || $0.name.localizedCaseInsensitiveContains(trimmed) }
        return found.isEmpty ? nil : SecretReport(memberID: memberID, computer: computer, mark: mark, secrets: found)
    }

    // MARK: Words

    var heading: String { String(localized: .Secrets.secretReportedBy(computer: computer)) + (mark.map { " · " + $0 } ?? "") }

    /// `here` is the computer whose vault can't check them.
    func explanation(here: String) -> String {
        String(localized: .Secrets.secretReportedWhy(computer: computer, here: here))
    }

    /// The details of one row. No last use: the other computer doesn't report one.
    static func details(_ report: SecretReportedGrant, now: Date) -> String {
        let grant = report.grant
        if let flow = grant.flowSummary { return SecretPresentation.flowGrantDetails(flow, now: now) }
        guard let summary = grant.agentSummary else { return "" }
        return [report.isSignIn ? String(localized: .Secrets.secretSignIn) : nil, SecretPresentation.durationLabel(summary.duration),
                SecretPresentation.expiryLine(summary, now: now)].compactMap(\.self).joined(separator: " · ")
    }

    /// A revoke that was started. The row goes when the other computer has
    /// reported it as applied, and until then the line promises nothing.
    static func endingLine(computer: String?) -> String {
        SecretFleetPresentation.removing + " " + String(localized: .Secrets.secretAccessMayWork(computer: computer))
    }

    /// The question before a revoke, which reaches every computer that has this
    /// permission. `hasOwnSecret`: this vault has a secret of the same name,
    /// which the revoke doesn't touch.
    static func question(_ report: SecretReportedGrant, by place: SecretReport?, here: String, hasOwnSecret: Bool,
                         lookup: (String) -> AgentCreatureDirectory.Entry?) -> PaperConfirmationContent.Prompt {
        let holder = report.grant.flowSummary?.flowID ?? report.grant.agentSummary.map {
            SecretPresentation.holder($0, agent: SecretPresentation.agent($0, lookup: lookup))
        } ?? ""
        let name = VisibleCodes.display(report.secretName)
        let own = hasOwnSecret ? " " + String(localized: .Secrets.secretSameNameStays(name: name, computer: here)) : ""
        // Two computers of one name differ only by the heading above their permissions.
        let which = place.flatMap { place in place.mark.map { _ in "\n\n" + place.heading } } ?? ""
        return .init(title: String(localized: .Secrets.secretRevokeAsk(name: name)),
                     message: String(localized: .Secrets.secretRevokeAsks(computer: place?.computer, holder: holder)) + own + which,
                     confirmTitle: String(localized: .Secrets.secretRevoke))
    }
}

/// The groups "Reported by …" at the end of the page.
@MainActor
struct SecretReportCards {
    private typealias Palette = AgentPagePalette.UIColors
    let layout: SecretLayout
    let width: CGFloat
    let now: Date
    /// The computer whose vault the page shows.
    let computer: String
    let revoking: Set<String>
    /// Revoked on this page, while the other computer may still use them.
    let revoked: Set<String>
    let directory: AgentCreatureDirectory
    let retainedCards: SecretInventoryCards
    let revoke: (SecretReportedGrant) -> Void

    func rows(_ report: SecretReport) -> [MenuBox] {
        let words = MenuBox.column([
            layout.text(report.heading, .row, Palette.ink, width: width - 4, header: true),
            layout.text(report.explanation(here: computer), .meta, Palette.inkSoft, width: width - 4),
        ], gap: 4, width: width - 4).inset(x: 2, top: 6, width: width)
        return [words] + report.secrets.map { card($0, of: report) }
    }

    private func card(_ secret: SecretReport.Secret, of report: SecretReport) -> MenuBox {
        var rows = [layout.text(VisibleCodes.display(secret.name), .cardTitle, width: max(1, width - 32), header: true, selectable: true)
                        .inset(x: 16, top: 16, bottom: 14, width: width)]
        for (index, grant) in secret.grants.enumerated() {
            rows.append(index == 0 ? layout.divider(width: width) : layout.divider(width: width - 16).inset(x: 16, width: width))
            rows.append(row(grant, computer: report.computer).retainingView(for: grant.id))
        }
        return retainedCards.box(for: .reported(by: report.memberID, name: secret.name), rows: rows, width: width, watermark: nil, gap: 0, padding: 0)
    }

    private func row(_ report: SecretReportedGrant, computer: String?) -> MenuBox {
        let agent = report.grant.agentSummary.flatMap { SecretPresentation.agent($0) { directory.entry(agentID: $0) } }
        let isEnding = report.grant.isBeingRemoved || revoked.contains(report.id)
        let state = isEnding ? (SecretReport.endingLine(computer: computer), .waiting) : SecretFleetPresentation.ownStateLine(report.grant.state)
        return SecretGrantRow(
            grant: report.grant.agentSummary, agent: agent, isRevoking: revoking.contains(report.id) && !isEnding, revoke: { revoke(report) },
            holder: report.grant.flowSummary.map(SecretPresentation.flowHolder), details: SecretReport.details(report, now: now),
            stateLine: state.map { (words: $0.0, color: SecretFleetColors.color($0.1)) }, offersRevoke: report.canRevoke && !isEnding)
            .box(width: width, category: layout.category, now: now, verticalPadding: 12, directory: directory)
    }
}
