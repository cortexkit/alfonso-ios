import UIKit

/// The Project page's one change sheet: a choice, its review, and the
/// computer's answer. The computer asks for the device check itself, through
/// the phone's operator presence sheet, after the person confirms here.
final class CatalogProjectSheet: MenuScrollPage, UIAdaptivePresentationControllerDelegate {
    typealias Action = CatalogProjectAction

    private let model: CatalogProjectModel
    private let computerName: () -> String?
    private let ownerCheck: () -> DeviceOwnerCheck
    private var measuredHeight: CGFloat = 320
    private var closing = false

    convenience init(model: CatalogProjectModel, computerName: String?, ownerCheck: @escaping () -> DeviceOwnerCheck) {
        self.init(model: model, computerName: { computerName }, ownerCheck: ownerCheck)
    }

    init(model: CatalogProjectModel, computerName: @escaping () -> String?, ownerCheck: @escaping () -> DeviceOwnerCheck) {
        self.model = model
        self.computerName = computerName
        self.ownerCheck = ownerCheck
        super.init()
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 320 }])
        sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
    }

    required init?(coder: NSCoder) { nil }

    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 28 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 16
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        presentationController?.delegate = self
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        model.dismissSheet()
    }

    override func accessibilityPerformEscape() -> Bool {
        model.dismissSheet()
        return true
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let step = model.step, !model.sheetHidden else {
            closeSoon()
            return []
        }
        let layout = HiringLayout(width: width, category: category, scale: max(1, traitCollection.displayScale))
        let content = CatalogReviewContent(layout: layout, names: .init())
        let displayed = model.displayID
        let dismiss: () -> Void = { [weak model] in model?.dismissSheet() }
        var boxes: [MenuBox]
        switch step {
        case .kinds(let choices):
            boxes = [title("Kind", layout), layout.group(choices.map { kindRow($0, layout: layout, displayed: displayed) },
                                                         ruleStart: layout.cardInset),
                     layout.note("Pick one to review the change before you verify it’s you."), content.capsule("Cancel", perform: dismiss)]
        case .packs(let choices):
            boxes = [title("Memory packs", layout), layout.group(choices.map { packRow($0, content: content, displayed: displayed) },
                                                                 ruleStart: layout.cardInset),
                     layout.note("Pick one to review the change before you verify it’s you."), content.capsule("Cancel", perform: dismiss)]
        case .checking(let subject):
            boxes = [title(Self.question(subject), layout)] + self.subject(subject, content: content)
                + [busy("Checking with the computer…", layout), content.capsule("Cancel", perform: dismiss)]
        case .review(let review):
            boxes = [title(Self.question(review.subject), layout)] + subject(review.subject, content: content)
                + effect(review.effect, content: content)
            boxes.append(content.capsule(Self.confirmTitle(review.subject), symbol: ownerCheck().symbol, primary: true,
                                         enabled: model.canConfirm) { [weak model] in
                model?.confirm(displayed: displayed)
            })
            boxes.append(content.capsule("Cancel", perform: dismiss))
        case .sending(let review, let checkingLostReply):
            let status = checkingLostReply ? "Checking whether the computer saved the change…"
                : "Waiting for \(computerName() ?? "the computer")…"
            boxes = [title(Self.question(review.subject), layout)] + subject(review.subject, content: content)
                + [busy(status, layout), content.capsule("Close", perform: dismiss)]
        case .finished(let finish, let subject):
            boxes = [title(Self.question(subject), layout)] + self.subject(subject, content: content)
            boxes += finished(finish, content: content, displayed: displayed)
            boxes.append(content.capsule("Close", perform: dismiss))
        }
        measure(boxes)
        return boxes
    }

    private func title(_ text: String, _ layout: HiringLayout) -> MenuBox {
        .text(text, PaperSheetStyle.titleFont(layout.category), PaperPalette.ink, width: layout.width, header: true)
    }

    private func busy(_ status: String, _ layout: HiringLayout) -> MenuBox {
        let spinner = MenuBox.spinner(category: layout.category)
        return .line([spinner, layout.words(status, width: layout.width - spinner.size.width - 10)], gap: 10)
            .combined(status, traits: [.staticText, .updatesFrequently])
    }

    private func checkmark() -> MenuBox { .icon("checkmark", size: 15, weight: .semibold, color: PaperPalette.info) }

    private func kindRow(_ choice: Action.KindChoice, layout: HiringLayout, displayed: UUID) -> MenuBox {
        let row = layout.row(choice.title, trailing: choice.isCurrent ? checkmark() : nil)
        // Choosing the current kind does nothing, so it isn't a button.
        guard !choice.isCurrent else { return row.combined(choice.title, traits: [.staticText, .selected]) }
        return row.action(choice.title) { [weak model] in model?.chooseKind(choice, displayed: displayed) }
    }

    private func packRow(_ choice: Action.PackChoice, content: CatalogReviewContent, displayed: UUID) -> MenuBox {
        let layout = content.layout
        let check = choice.isCurrent ? checkmark() : nil
        let width = layout.inside - (check.map { $0.size.width + layout.leadingGap } ?? 0)
        let body = content.leading("brain", width: width) { width in
            var lines = [layout.words(choice.title, width: width, weight: .semibold)]
            if let name = choice.name {
                lines.append(layout.note(Self.versionLine(scope: choice.scope, version: choice.version), width: width))
                lines.append(content.code(name, width: width))
            } else {
                lines.append(layout.note(choice.isCurrent ? "Follows the kind’s default" : "Follow the kind’s default",
                                         width: width))
            }
            if choice.isCertified { lines.append(seal(layout, width: width)) }
            if choice.isCurrent { lines.append(layout.note("In use", width: width)) }
            return .column(lines, gap: 3, width: width)
        }
        let row = layout.row(trailing: check) { _ in body }
        let label = [choice.title, choice.name, choice.version.map { "Version \($0)" }].compactMap { $0 }.joined(separator: ", ")
        guard !choice.isCurrent else { return row.combined(label, traits: [.staticText, .selected]) }
        return row.action(label) { [weak model] in model?.choosePack(choice, displayed: displayed) }
    }

    private func seal(_ layout: HiringLayout, width: CGFloat) -> MenuBox {
        let seal = MenuBox.icon("checkmark.seal.fill", size: 14, color: PaperPalette.inkSoft)
        let label = "Verified first-party version"
        return .line([seal, layout.note(label, width: width - seal.size.width - 5)], gap: 5, centered: false).combined(label)
    }

    private func subject(_ subject: Action.Subject?, content: CatalogReviewContent) -> [MenuBox] {
        let layout = content.layout
        switch subject {
        case nil, .kind?:
            return []
        case let .pack(package, title, scope, isCertified)?:
            return [content.leading("brain", width: layout.width) { width in
                var lines = [layout.words(title, width: width, style: .headline),
                             layout.note(Self.versionLine(scope: scope, version: package.version), width: width),
                             content.code(package.name, width: width)]
                if isCertified { lines.append(seal(layout, width: width)) }
                return .column(lines, gap: 4, width: width)
            }]
        case .followDefault(let chosen)?:
            return [content.leading("brain", width: layout.width) { width in
                .column([content.code(chosen.package.name, width: width),
                         layout.note("Version \(chosen.package.version)", width: width),
                         layout.note(chosen.selectedBy == .domainDefault ? "The default for this kind" : "The built-in default",
                                     width: width)], gap: 4, width: width)
            }]
        }
    }

    private func effect(_ effect: Action.Effect, content: CatalogReviewContent) -> [MenuBox] {
        let layout = content.layout
        switch effect {
        case .kind(.keepsPack(let pack)):
            var lines = [layout.words("The memory pack stays the same.", width: layout.width)]
            if let name = pack.name { lines.append(content.code(name, width: layout.width)) }
            if let version = pack.version { lines.append(layout.note("Version \(version)")) }
            if let status = pack.status?.label(on: computerName()) { lines.append(layout.note(status)) }
            return [.column(lines, gap: 4, width: layout.width)]
        case .kind(.uses(let package, let affected)):
            var boxes: [MenuBox] = [.column([
                layout.words("New memories will use the default pack for this kind.", width: layout.width),
                content.code(package.name, width: layout.width), layout.note("Version \(package.version)"),
            ], gap: 4, width: layout.width)]
            if affected > 0 { boxes.append(content.warning(Self.leftBehind(affected))) }
            return boxes
        case .kind(.stopsSaving):
            return [content.warning(Self.stopsSaving)]
        case .kind(.unknown):
            return [content.warning(Self.uncheckedKind)]
        case .count(.affected(let affected)):
            guard affected > 0 else {
                return [layout.words("None of this project’s memories are in categories that pack doesn’t have.", width: layout.width)]
            }
            return [content.warning(Self.leftBehind(affected))]
        case .count(.unavailable):
            return [content.warning("The number of memories this leaves behind can’t be read right now. "
                                    + "Memories in categories that pack doesn’t have stay stored, but nightly upkeep will skip them.")]
        }
    }

    private func finished(_ finish: Action.Finish, content: CatalogReviewContent, displayed: UUID) -> [MenuBox] {
        let layout = content.layout
        switch finish {
        case .declined:
            return [layout.words("The former choice stays. \(VerificationWords.incomplete)", width: layout.width)]
        case .stale:
            return [content.warning("The project changed on the computer. The page shows its current state. "
                                    + "Choose again if you still want this change.")]
        case .refused:
            // The refusal code is never shown; the sentence says what happened.
            return [content.warning("The computer refused this change.")]
        case .notSent:
            return [content.warning("The change wasn’t sent.")]
        case .unknown(let canCheck):
            var boxes = [content.warning("The computer’s reply was lost. It isn’t known yet whether the change was saved.")]
            if canCheck {
                boxes.append(content.capsule("Check status", primary: true) { [weak model] in
                    model?.checkStatus(displayed: displayed)
                })
            }
            return boxes
        case .unconfirmed:
            return [content.warning("The computer’s reply didn’t confirm this change. The page shows what the computer reports now.")]
        case .notChecked:
            return [content.warning("This change couldn’t be checked."),
                    content.capsule("Check again", primary: true) { [weak model] in model?.checkAgain(displayed: displayed) }]
        case .noReplacement:
            return [content.warning("The computer couldn’t name the pack this project would follow instead.")]
        }
    }

    private func measure(_ boxes: [MenuBox]) {
        let content = boxes.map(\.size.height).reduce(0, +) + CGFloat(max(0, boxes.count - 1)) * scroll.rowGap
        let height = ceil(topPadding + content + bottomPadding)
        guard abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        Task { @MainActor [weak self] in self?.sheetPresentationController?.invalidateDetents() }
    }

    private func closeSoon() {
        guard !closing else { return }
        closing = true
        Task { @MainActor [weak self] in
            guard let self, presentingViewController != nil, !isBeingDismissed else { return }
            dismiss(animated: true)
        }
    }
}

extension CatalogProjectSheet {
    static let stopsSaving = "This project will stop saving new memories. Existing memories stay stored. "
        + "Pick a memory pack or change the kind back to resume saving."
    static let uncheckedKind = "We couldn’t check whether this project will keep saving memories."

    static func leftBehind(_ count: Int) -> String {
        let verb = count == 1 ? "is" : "are"
        return "\(count) of this project’s memories \(verb) in categories that pack doesn’t have. "
            + "These memories stay stored, but nightly upkeep will skip them."
    }

    static func question(_ subject: Action.Subject?) -> String {
        switch subject {
        case .kind(nil, _)?: "Clear the project kind?"
        case .kind(_, let title)?: "Change the kind to \(title)?"
        case .pack?: "Use this memory pack?"
        case .followDefault?, nil: "Use the default memory pack?"
        }
    }

    static func confirmTitle(_ subject: Action.Subject) -> String {
        switch subject {
        case .kind(nil, _): VerificationWords.after("Clear kind")
        case .kind: VerificationWords.after("Change kind")
        case .pack(_, let title, _, _): VerificationWords.after("Use \(title)")
        case .followDefault: VerificationWords.after("Use the default")
        }
    }

    static func versionLine(scope: String?, version: String?) -> String {
        [scope, version.map { "Version \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }
}
