import SignedKit
import UIKit

/// A permission that is given for good, with one sentence for each of its rows.
protocol LastingPermission: Sendable {
    var permission: SignedCard.Permission { get }
    var lines: [ChoiceGrants.Line] { get }
    var lasts: SignedCard.Lasts { get }
}

extension ChoiceGrants.Grant: LastingPermission {}
extension ApprovalMachine.ForGood: LastingPermission {}

/// What an ordinary card shows of the permissions behind its choices: the library's own sentences, each made from the bytes
/// that get signed, and below them what else the signature covers: the computers on which they count, how long they last,
/// and whether earlier permissions end with them.
@MainActor
struct ChoicePermissionLines {
    static let limitUnderTicks = 6

    let traits: UITraitCollection
    let names: ComputerDisplayNames?
    let directory: AgentCreatureDirectory

    static func count(_ grants: [any LastingPermission]) -> Int { grants.map(\.lines.count).reduce(0, +) }
    static func showAll(_ grants: [any LastingPermission]) -> String { String(localized: .Elicitations.permissionsShowAll(count: count(grants))) }

    /// One permission after another. Those with the same lines below them share these lines.
    /// `said` has the sentences of the shared rules for where each one counts and what it replaces, which know the person's own names for
    /// their computers.
    private func groups(_ grants: [any LastingPermission], limit: Int?, said: [(computers: String?, replaces: String?)]?) -> [(lines: [(ChoiceGrants.Line, SignedCard.Row)], ends: [String])] {
        var left = limit ?? .max
        var groups: [(lines: [(ChoiceGrants.Line, SignedCard.Row)], ends: [String])] = []
        for (index, grant) in grants.enumerated() where left > 0 {
            let lines = Array(zip(grant.lines, grant.permission.rows).prefix(left))
            left -= lines.count
            let said = said.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                ?? (Self.on(computers(grant.permission.computers)), Self.replaces(grant.permission.replaces.count))
            let ends = [said.computers, Self.lasts(grant.lasts), said.replaces].compactMap { $0 }
            if groups.last?.ends == ends { groups[groups.count - 1].lines += lines } else { groups.append((lines, ends)) }
        }
        return groups
    }

    func views(_ grants: [any LastingPermission], limit: Int?, said: [(computers: String?, replaces: String?)]? = nil) -> [UIView] {
        groups(grants, limit: limit, said: said).map { group in
            let rows = group.lines.indices.flatMap { index -> [UIView] in
                let (line, row) = group.lines[index]
                return [sentence(line, row)] + details(line, row).map { detail in
                    let label = text(Self.breaking(detail, folderOf: row.holder), .footnote, soft: true)
                    label.accessibilityLabel = detail
                    return label
                } + (Self.pluginID(below: index, of: group.lines.map(\.1)).map { [pluginLine($0)] } ?? [])
            }
            return ApprovalUI.column(rows + group.ends.map { text($0, .footnote, soft: true) }, gap: 5)
        }
    }

    /// Everything that the views say, for VoiceOver on a button.
    func spoken(_ grants: [any LastingPermission], limit: Int?, said: [(computers: String?, replaces: String?)]? = nil) -> String {
        groups(grants, limit: limit, said: said).flatMap { group in
            group.lines.indices.flatMap { index in
                let (line, row) = group.lines[index]
                return [line.text] + details(line, row) + (Self.pluginID(below: index, of: group.lines.map(\.1)).map { [$0] } ?? [])
            } + group.ends
        }.joined(separator: " ")
    }

    /// A plugin's name comes from whoever made it, and two can have the same. So its exact id always stands below, once for
    /// neighbouring sentences about the same plugin.
    static func pluginID(below index: Int, of rows: [SignedCard.Row]) -> String? {
        let subject = rows[index].subject
        guard subject.kind == .package else { return nil }
        let next = rows.indices.contains(index + 1) ? rows[index + 1].subject : nil
        return next?.kind == .package && next?.name.id == subject.name.id ? nil : subject.name.id
    }

    private func pluginLine(_ id: String) -> UILabel {
        let label = ApprovalUI.text(VisibleCodes.breakingAtSlashes(id), ApprovalUI.scaledFont(.footnote, traits, monospaced: true),
                                    ApprovalUI.Palette.inkSoft)
        label.accessibilityLabel = id
        return label
    }

    /// What the sentence can't say by itself: which Fonso or thing it is if its name isn't enough, and what it leaves out.
    ///
    /// The library puts the id into the sentence itself for a folder and where two things on the card have one name. Then it isn't said
    /// again, unless this phone has another name for that Fonso.
    private func details(_ line: ChoiceGrants.Line, _ row: SignedCard.Row) -> [String] {
        func isSaid(_ named: SignedCard.Named) -> Bool { line.text.contains("‹\(named.id)›") || line.leavesOut.contains(named.id) }
        var details: [String] = []
        if let name = row.holder.name, let holder = row.holder.nameWithID(directory),
           !isSaid(name) || holder != "\(name.shown) ‹\(name.id)›" { details.append(holder) }
        if row.subject.kind != .package, row.subject.name.needsIDBesideName, !isSaid(row.subject.name) { details.append("\(row.subject.shownName) ‹\(row.subject.name.id)›") }
        if !line.leavesOut.isEmpty { details.append(line.leavesOut.joined(separator: ", ")) }
        return details
    }

    /// Always said. The button's label comes from whoever filed the card and could promise an hour.
    static func lasts(_ lasts: SignedCard.Lasts) -> String {
        switch lasts {
        case .once: return String(localized: .Elicitations.lastsOnce)
        case .day: return String(localized: .Elicitations.lastsDay)
        case .hourFromNow: return String(localized: .Elicitations.lastsHour)
        case .whileInstalled: return String(localized: .Elicitations.lastsWhileInstalled)
        case .untilRevoked: return String(localized: .Elicitations.lastsRevoked)
        case let .hour(endsAtMs), let .until(endsAtMs):
            let end = Date(timeIntervalSince1970: Double(endsAtMs) / 1_000)
            return String(localized: .Elicitations.permissionExpires(date: end.formatted(date: .long, time: .shortened)))
        }
    }

    static func replaces(_ count: Int) -> String? {
        count == 0 ? nil : String(localized: .Elicitations.replacesEarlier(count: count))
    }

    /// This phone's own name for a computer it's paired with. Any other name comes from the computer that sent the card, which
    /// could call a computer like one of the person's own. So its short id always stands beside it.
    func computers(_ computers: [SignedCard.Computer]) -> [String] {
        let shown = computers.map { computer -> String in
            if case let .paired(key) = names?.match(machineID: computer.machineID), let label = names?.label(for: key) {
                return DisplayLiteral.text(label)
            }
            return computer.label
        }
        // Two paired computers can have the same name, too.
        return zip(shown, computers).map { name, computer in
            shown.filter { $0 == name }.count > 1 ? "\(name) ‹\(computer.shortID)›" : name
        }
    }

    static func on(_ computers: [String]) -> String {
        guard let last = computers.last, computers.count > 1 else { return String(localized: .Elicitations.approvalOn(computer: computers.first ?? "")) }
        return String(localized: .Elicitations.approvalOnSeveral(computers: computers.dropLast().joined(separator: ", "), last: last))
    }

    /// `text` for a label that breaks a holder's folder after its slashes.
    static func breaking(_ text: String, folderOf holder: SignedCard.Holder?) -> String {
        guard case let .project(folder) = holder else { return text }
        return text.replacingOccurrences(of: folder.id, with: VisibleCodes.breakingAtSlashes(folder.id))
    }

    private func sentence(_ line: ChoiceGrants.Line, _ row: SignedCard.Row) -> UILabel {
        let label = text(ApprovalUI.breakingLongAddresses(Self.breaking(line.text, folderOf: row.holder), traits: traits), .subheadline)
        label.accessibilityLabel = line.text
        if let name = row.holder.name?.shown, line.text.hasPrefix(name), let drawn = label.text, let range = drawn.range(of: name) {
            let styled = NSMutableAttributedString(string: drawn, attributes: [.font: label.font as Any, .foregroundColor: ApprovalUI.Palette.ink])
            styled.addAttribute(.font, value: ApprovalUI.scaledFont(.subheadline, traits, weight: .semibold), range: NSRange(range, in: drawn))
            label.attributedText = styled
        }
        return label
    }

    func text(_ value: String, _ style: UIFont.TextStyle, soft: Bool = false) -> UILabel {
        ApprovalUI.text(value, ApprovalUI.scaledFont(style, traits), soft ? ApprovalUI.Palette.inkSoft : ApprovalUI.Palette.ink)
    }

    /// The rows of "What you allow": what the ticks give for good, or how far the question about them is. Nil if there's nothing to say.
    /// `unreadable` stands there when it can't be signed.
    func ticks<Picked>(_ review: TicksReview<Picked>, unreadable: String, tryAgain: @escaping () -> Void,
                       open: @escaping ([ChoiceGrants.Grant]) -> Void) -> [UIView]? {
        switch review.ticks {
        case .nothing: return nil
        case .reading:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            spinner.isAccessibilityElement = true
            spinner.accessibilityTraits = .updatesFrequently
            return [AskPageColumn([.init(view: spinner, fillsWidth: false)])]
        case .failed: return [text(ChoiceBlocker.ticksFailedLine, .subheadline), link(String(localized: .Elicitations.tryAgain), action: tryAgain)]
        case .unreadable: return [text(unreadable, .subheadline)]
        case let .read(picked):
            let grants = picked.grants.all.compactMap(\.grant)
            guard !grants.isEmpty else { return nil }
            let isWhole = review.showsAll(of: picked)
            return views(grants, limit: isWhole ? nil : Self.limitUnderTicks) + (isWhole ? [] : [link(Self.showAll(grants)) { open(grants) }])
        }
    }

    /// A line of its own that can be tapped, such as "Show all 9" or "Try again".
    func link(_ title: String, action: @escaping () -> Void) -> UIView {
        let label = ApprovalUI.text(title, ApprovalUI.scaledFont(.subheadline, traits, weight: .semibold))
        return AskPageButton(title, content: ApprovalOffsetRow(label, top: 8, bottom: 8), action: action)
    }
}

/// What stands behind the ticks of an open page, and which lists the person has opened. It belongs to one page and ends
/// with it.
struct TicksReview<Picked: BehindTicks> {
    enum Ticks: Equatable {
        /// Nothing can stand behind what is ticked now.
        case nothing
        /// The computer is asked, or will be in a moment.
        case reading
        case read(Picked)
        case failed
        case unreadable
    }

    var ticks: Ticks = .nothing
    /// The lists that were opened, each by what stood on it. Another permission is another list.
    private var opened: [[ChoiceGrants.Grant]] = []

    var picked: Picked? {
        if case let .read(picked) = ticks { return picked }
        return nil
    }

    mutating func open(_ grants: [ChoiceGrants.Grant]) { if !opened.contains(grants) { opened.append(grants) } }
    func isOpen(_ grants: [ChoiceGrants.Grant]) -> Bool { opened.contains(grants) }

    /// Whether every sentence is on the page.
    @MainActor func shows(_ grants: [ChoiceGrants.Grant], limit: Int) -> Bool {
        ChoicePermissionLines.count(grants) <= limit || isOpen(grants)
    }

    /// Whether everything behind the ticks is on the page.
    @MainActor func showsAll(of picked: Picked) -> Bool {
        shows(picked.grants.all.compactMap(\.grant), limit: ChoicePermissionLines.limitUnderTicks)
    }
}
