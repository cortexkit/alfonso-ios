import UIKit

/// How the limits on the Budgets page work. It says what stood on the page at the moment of the tap.
final class BudgetsHelpSheet: MenuScrollPage {
    struct Section: Equatable {
        let title: String
        let sentences: [String]
    }

    let sections: [Section]
    private var measuredHeight: CGFloat = 600

    init(_ sections: [Section]) {
        self.sections = sections
        super.init()
        PaperSheetStyle.applyFittedForm(to: self, width: Self.confirmationForm.width) { [weak self] in self?.measuredHeight ?? 600 }
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 22 }
    override var bottomPadding: CGFloat { 24 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.alwaysBounceVertical = false
        view.accessibilityIdentifier = "budgets-help"
    }

    override func refresh() {
        super.refresh()
        let height = scroll.contentSize.height
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        preferredContentSize.height = height
        sheetPresentationController?.invalidateDetents()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let side = PaperPageTopBar.buttonSide
        let close = MenuBox(size: CGSize(width: side, height: side)) { [weak self] in
            var look = UIButton.Configuration.glass()
            look.cornerStyle = .capsule
            look.baseForegroundColor = PaperPalette.ink
            look.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
            let button = UIButton(configuration: look, primaryAction: UIAction { _ in self?.dismiss(animated: true) })
            button.accessibilityLabel = String(localized: .Budgets.verifyClose)
            return button
        }
        let title = MenuBox.text(String(localized: .Budgets.budgetHow), PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width - side - 12, header: true)
        let height = max(side, title.size.height)
        let heading = PaperText.font(.subheadline, category: category, weight: .semibold), body = PaperText.font(.subheadline, category: category)
        return [MenuBox.positioned([(title, CGPoint(x: 0, y: (height - title.size.height) / 2)), (close, CGPoint(x: width - side, y: 0))],
                                   width: width, height: height)]
            + sections.flatMap { section in
                [MenuBox.text(section.title, heading, PaperPalette.ink, width: width, header: true).inset(top: 16)]
                    + section.sentences.map { .text($0, body, PaperPalette.inkSoft, width: width).inset(top: 3) }
            }
    }
}

extension BudgetsPresentation {
    /// Everything that explains the page's numbers and rules.
    var explanations: [BudgetsHelpSheet.Section] {
        let computer = reading.computer.name, status = reading.status
        var sections = [
            BudgetsHelpSheet.Section(title: String(localized: .Budgets.budgetWhatCounts), sentences: [String(localized: .Budgets.budgetWhatCountsText)]
                + (status.countsPaidExtras ? [String(localized: .Budgets.budgetWhatCountsExtras)] : [])),
            .init(title: String(localized: .Budgets.budgetWhose), sentences: [String(localized: .Budgets.budgetsApplyOn(computer: computer)), zoneSentence]),
        ]
        if asksFirst {
            sections.append(.init(title: String(localized: .Budgets.budgetAtLimit),
                                  sentences: [String(localized: .Budgets.budgetAsksHow), String(localized: .Budgets.budgetAsksExtra)]))
        } else if status.atLimit == "refuse" {
            sections.append(.init(title: String(localized: .Budgets.budgetAtLimit), sentences: [String(localized: .Budgets.budgetRefusesText)]))
        }
        if !computerRows.isEmpty {
            if stopPaidWork {
                sections.append(.init(title: String(localized: .Budgets.budgetOutOfContact),
                    sentences: [String(localized: .Budgets.budgetStopsText(computer: computer, again: computer))]
                        + (status.media?.countsAcrossComputers == true ? [String(localized: .Budgets.budgetStopsMedia)] : [])))
            } else if status.whenUnreachable == "keep_going" {
                sections.append(.init(title: String(localized: .Budgets.budgetOutOfContact), sentences: [String(localized: .Budgets.budgetGoesOnText)]))
            }
        }
        sections.append(.init(title: String(localized: .Budgets.budgetWhyChanges), sentences: [String(localized: .Budgets.budgetWhyChangesText)]))
        if !differences.isEmpty {
            sections.append(.init(title: String(localized: .Budgets.budgetDifferences), sentences: differences))
        }
        if let media = status.media {
            let counted: String? = switch media.countsAcrossComputers {
            case true: String(localized: .Budgets.budgetsMediaShared)
            case false: String(localized: .Budgets.budgetsMediaAlone(computer: computer))
            case nil: nil
            }
            sections.append(.init(title: String(localized: .Budgets.budgetsMedia),
                                  sentences: [counted, String(localized: .Budgets.budgetsMediaNotCounted)].compactMap(\.self)))
        }
        sections.append(.init(title: String(localized: .Budgets.budgetChanging), sentences: [String(localized: .Budgets.budgetChangingText(computer: computer))]))
        return sections
    }
}
