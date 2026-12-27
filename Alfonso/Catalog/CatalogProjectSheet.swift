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
            boxes = [title(String(localized: .Catalog.projectKind), layout), layout.group(choices.map { kindRow($0, layout: layout, displayed: displayed) },
                                                         ruleStart: layout.cardInset),
                     layout.note(String(localized: .Catalog.projectPick)), content.capsule(String(localized: .Catalog.pkgCancel), perform: dismiss)]
        case .packs(let choices):
            boxes = [title(String(localized: .Catalog.projectPacks), layout), layout.group(choices.map { packRow($0, content: content, displayed: displayed) },
                                                                 ruleStart: layout.cardInset),
                     layout.note(String(localized: .Catalog.projectPick)), content.capsule(String(localized: .Catalog.pkgCancel), perform: dismiss)]
        case .checking(let subject):
            boxes = [title(Self.question(subject), layout)] + self.subject(subject, content: content)
                + [busy(String(localized: .Catalog.projectChecking), layout), content.capsule(String(localized: .Catalog.pkgCancel), perform: dismiss)]
        case .review(let review):
            boxes = [title(Self.question(review.subject), layout)] + subject(review.subject, content: content)
                + effect(review.effect, content: content)
            boxes.append(content.capsule(Self.confirmTitle(review.subject), symbol: ownerCheck().symbol, primary: true,
                                         enabled: model.canConfirm) { [weak model] in
                model?.confirm(displayed: displayed)
            })
            boxes.append(content.capsule(String(localized: .Catalog.pkgCancel), perform: dismiss))
        case .sending(let review, let checkingLostReply):
            let status = checkingLostReply ? String(localized: .Catalog.projectLooking)
                : String(localized: .Catalog.pairingWaiting(computer: computerName()))
            boxes = [title(Self.question(review.subject), layout)] + subject(review.subject, content: content)
                + [busy(status, layout), content.capsule(String(localized: .Catalog.pkgClose), perform: dismiss)]
        case .finished(let finish, let subject):
            boxes = [title(Self.question(subject), layout)] + self.subject(subject, content: content)
            boxes += finished(finish, content: content, displayed: displayed)
            boxes.append(content.capsule(String(localized: .Catalog.pkgClose), perform: dismiss))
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
                lines.append(layout.note(choice.isCurrent ? String(localized: .Catalog.projectFollows) : String(localized: .Catalog.projectFollow),
                                         width: width))
            }
            if choice.isCertified { lines.append(seal(layout, width: width)) }
            if choice.isCurrent { lines.append(layout.note(String(localized: .Catalog.projectInUse), width: width)) }
            return .column(lines, gap: 3, width: width)
        }
        let row = layout.row(trailing: check) { _ in body }
        let label = [choice.title, choice.name, choice.version.map { String(localized: .Catalog.catVersionLabel(version: $0)) }].compactMap { $0 }.joined(separator: ", ")
        guard !choice.isCurrent else { return row.combined(label, traits: [.staticText, .selected]) }
        return row.action(label) { [weak model] in model?.choosePack(choice, displayed: displayed) }
    }

    private func seal(_ layout: HiringLayout, width: CGFloat) -> MenuBox {
        let seal = MenuBox.icon("checkmark.seal.fill", size: 14, color: PaperPalette.inkSoft)
        let label = String(localized: .Catalog.projectCertified)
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
                         layout.note(String(localized: .Catalog.catVersionLabel(version: chosen.package.version)), width: width),
                         layout.note(chosen.selectedBy == .domainDefault ? String(localized: .Catalog.projectDefaultKind) : String(localized: .Catalog.projectDefaultBuiltIn),
                                     width: width)], gap: 4, width: width)
            }]
        }
    }

    private func effect(_ effect: Action.Effect, content: CatalogReviewContent) -> [MenuBox] {
        let layout = content.layout
        switch effect {
        case .kind(.keepsPack(let pack)):
            var lines = [layout.words(String(localized: .Catalog.projectPackStays), width: layout.width)]
            if let name = pack.name { lines.append(content.code(name, width: layout.width)) }
            if let version = pack.version { lines.append(layout.note(String(localized: .Catalog.catVersionLabel(version: version)))) }
            if let status = pack.status?.label(on: computerName()) { lines.append(layout.note(status)) }
            return [.column(lines, gap: 4, width: layout.width)]
        case .kind(.uses(let package, let affected)):
            var boxes: [MenuBox] = [.column([
                layout.words(String(localized: .Catalog.projectNewDefault), width: layout.width),
                content.code(package.name, width: layout.width), layout.note(String(localized: .Catalog.catVersionLabel(version: package.version))),
            ], gap: 4, width: layout.width)]
            if affected > 0 { boxes.append(content.warning(Self.leftBehind(affected))) }
            return boxes
        case .kind(.stopsSaving):
            return [content.warning(Self.stopsSaving)]
        case .kind(.unknown):
            return [content.warning(Self.uncheckedKind)]
        case .count(.affected(let affected)):
            guard affected > 0 else {
                return [layout.words(String(localized: .Catalog.projectNoneOutside), width: layout.width)]
            }
            return [content.warning(Self.leftBehind(affected))]
        case .count(.unavailable):
            return [content.warning(String(localized: .Catalog.projectLeftUncounted))]
        }
    }

    private func finished(_ finish: Action.Finish, content: CatalogReviewContent, displayed: UUID) -> [MenuBox] {
        let layout = content.layout
        switch finish {
        case .declined:
            return [layout.words("\(String(localized: .Catalog.projectFormerStays)) \(VerificationWords.incomplete)", width: layout.width)]
        case .stale:
            return [content.warning(String(localized: .Catalog.projectChangedThere))]
        case .refused:
            // The refusal code is never shown; the sentence says what happened.
            return [content.warning(String(localized: .Catalog.projectRefused))]
        case .notSent:
            return [content.warning(String(localized: .Catalog.projectNotSent))]
        case .unknown(let canCheck):
            var boxes = [content.warning(String(localized: .Catalog.projectReplyLost))]
            if canCheck {
                boxes.append(content.capsule(String(localized: .Catalog.pkgCheckStatus), primary: true) { [weak model] in
                    model?.checkStatus(displayed: displayed)
                })
            }
            return boxes
        case .unconfirmed:
            return [content.warning(String(localized: .Catalog.projectUnconfirmed))]
        case .notChecked:
            return [content.warning(String(localized: .Catalog.projectCantCheck)),
                    content.capsule(String(localized: .Catalog.pkgCheckAgain), primary: true) { [weak model] in model?.checkAgain(displayed: displayed) }]
        case .noReplacement:
            return [content.warning(String(localized: .Catalog.projectNoReplacement))]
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
    static let stopsSaving = String(localized: .Catalog.projectStopsSaving)
    static let uncheckedKind = String(localized: .Catalog.projectNotCheckedKind)

    static func leftBehind(_ count: Int) -> String {
        String(localized: .Catalog.projectLeftBehind(total: String(count), count: count))
    }

    static func question(_ subject: Action.Subject?) -> String {
        switch subject {
        case .kind(nil, _)?: String(localized: .Catalog.projectAskClear)
        case .kind(_, let title)?: String(localized: .Catalog.projectQuestionKind(kind: title))
        case .pack?: String(localized: .Catalog.projectAskPack)
        case .followDefault?, nil: String(localized: .Catalog.projectAskDefault)
        }
    }

    static func confirmTitle(_ subject: Action.Subject) -> String {
        switch subject {
        case .kind(nil, _): VerificationWords.after(String(localized: .Catalog.projectClearKind))
        case .kind: VerificationWords.after(String(localized: .Catalog.projectChangeKind))
        case .pack(_, let title, _, _): VerificationWords.after(String(localized: .Catalog.makeupUse(choice: title)))
        case .followDefault: VerificationWords.after(String(localized: .Catalog.projectUseDefault))
        }
    }

    static func versionLine(scope: String?, version: String?) -> String {
        [scope, version.map { String(localized: .Catalog.catVersionLabel(version: $0)) }].compactMap { $0 }.joined(separator: " · ")
    }
}
