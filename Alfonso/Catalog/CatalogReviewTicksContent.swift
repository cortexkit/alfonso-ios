import SignedKit
import UIKit

// What the page of a review says about its ticks: which of them count on one computer alone, what the others allow on all of
// them, and what the button that signs does.

enum CatalogReviewTicksWords {
    static let title = String(localized: .Catalog.pkgAllowTitle)

    /// Below a ticked Fonso for whom the review has no permission for all computers. `computer` is the one that installs.
    static func onlyOn(_ computer: String) -> String { String(localized: .Catalog.signInOnlyOn(computer: computer)) }

    /// Above the button that signs, as long as the end of "What you allow" hasn't been in sight.
    static let scrollToEnd = String(localized: .Catalog.pkgScrollToTheEnd)

    /// Above what an updated flow gets more access to.
    static func canDoMore(_ flow: String) -> String { String(localized: .Catalog.pkgFlowCanMore(flow: flow)) }

    /// The tick below it.
    static func allowAccess(_ flow: String) -> String { String(localized: .Catalog.pkgFlowAllowMore(flow: flow)) }

    /// Above the button, as long as a flow's new access has no tick.
    static let accessFirst = String(localized: .Catalog.pkgFlowAllowFirst)

    /// Nobody knows whether the installation arrived, and the computer can't be asked now.
    static func unknownWhileAway(_ computer: String) -> String {
        String(localized: .Catalog.pkgReplyMissingAway(computer: computer))
    }

    static func button(_ verb: Verb, check: DeviceOwnerCheck) -> String {
        let name = check == .passcode ? nil : check.name
        return switch verb {
        case .install: String(localized: .Catalog.pkgYesInstallWith(check: name))
        case .update: String(localized: .Catalog.pkgYesUpdateWith(check: name))
        case .approve(let computer): String(localized: .Catalog.pkgYesApproveWith(computer: computer, check: name))
        }
    }

    /// What a press on the button of the page does.
    enum Verb {
        case install, update
        case approve(computer: String)

        var title: String {
            switch self {
            case .install: String(localized: .Catalog.pkgYesBaseInstall)
            case .update: String(localized: .Catalog.pkgYesBaseUpdate)
            case .approve(let computer): String(localized: .Catalog.pkgYesApprove(computer: computer))
            }
        }
    }

    /// Below the button, when the computer checks once more who the person is.
    static func asksOnceMore(_ computer: String) -> String {
        String(localized: .Catalog.pkgAsksOnceMore(computer: computer))
    }
}

extension CatalogReviewContent {
    /// "What you allow", with the rows that a card has under its ticks. Nil if these ticks lead to no permission for all computers.
    func whatYouAllow(_ review: TicksReview<PickedReviewGrants>, directory: AgentCreatureDirectory, tryAgain: @escaping () -> Void,
                      open: @escaping ([ChoiceGrants.Grant]) -> Void) -> MenuBox? {
        let lines = ChoicePermissionLines(traits: UITraitCollection(preferredContentSizeCategory: layout.category),
                                          names: ComputerDisplayNames(names: names.computers, machineIDs: names.machineIDs), directory: directory)
        guard let rows = lines.ticks(review, unreadable: PermissionSigningWords.unreadable, tryAgain: tryAgain, open: open) else { return nil }
        let column = ApprovalUI.column(rows)
        let height = ceil(column.sizeThatFits(CGSize(width: layout.inside, height: .greatestFiniteMagnitude)).height)
        return section(CatalogReviewTicksWords.title, [layout.box(column, width: layout.inside, height: height)])
    }

    /// What stands below the button that signs: why nothing was signed or can be, and whether the computer asks once more.
    func belowSigning(problem: String?, blocker: ChoiceBlocker?, computer: String, asksOnceMore: Bool, tryAgain: @escaping () -> Void) -> [MenuBox] {
        var rows = [problem].compactMap(\.self).map { layout.note($0, color: PaperPalette.brick) }
        if let blocker {
            rows.append(layout.note(blocker == .unreadable ? PermissionSigningWords.unreadable : blocker.line(computer: computer)))
            if blocker.canTryAgain {
                let title = PermissionSigningWords.tryAgain
                let text = layout.words(title, width: layout.width, weight: .semibold)
                let vertical = max(6, ceil((44 - text.size.height) / 2))
                rows.append(text.inset(top: vertical, bottom: vertical).action(title, perform: tryAgain))
            }
        }
        if asksOnceMore { rows.append(layout.note(CatalogReviewTicksWords.asksOnceMore(computer))) }
        return rows
    }
}
