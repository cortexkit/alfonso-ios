import SignedKit
import UIKit

// What the page of a review says about its ticks: which of them count on one computer alone, what the others allow on all of
// them, and what the button that signs does.

enum CatalogReviewTicksWords {
    static let title = "What you allow"

    /// Below a ticked Fonso for whom the review has no permission for all computers. `computer` is the one that installs.
    static func onlyOn(_ computer: String) -> String { "Only on \(computer)" }

    /// Above the button that signs, as long as the end of "What you allow" hasn't been in sight.
    static let scrollToEnd = "Scroll to the end to see what you allow."

    /// Above what an updated flow gets more access to.
    static func canDoMore(_ flow: String) -> String { "\(flow) can do more after this update" }

    /// The tick below it.
    static func allowAccess(_ flow: String) -> String { "Allow more access for \(flow)" }

    /// Above the button, as long as a flow's new access has no tick.
    static let accessFirst = "Allow the new access above first."

    /// Nobody knows whether the installation arrived, and the computer can't be asked now.
    static func unknownWhileAway(_ computer: String) -> String {
        "We haven’t heard back yet, and \(computer) isn’t connected. Check the status when it is."
    }

    static func button(_ verb: String, check: DeviceOwnerCheck) -> String { "\(verb) with \(check.name)" }

    /// Below the button, when the computer checks once more who the person is.
    static func asksOnceMore(_ computer: String) -> String {
        "\(computer) then asks once more, because not all of this comes from CortexKit."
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
