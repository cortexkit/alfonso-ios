import UIKit

final class CatalogProjectPage: MenuScrollPage {
    private let route: CatalogProjectRoute
    private let model: CatalogProjectModel
    private let computerName: () -> String?
    private let creature: (String) -> UIImage?
    private let openAlfonso: (String) -> Void
    private let ownerCheck: () -> DeviceOwnerCheck
    private var sceneState: UIScene.ActivationState

    convenience init(route: CatalogProjectRoute, model: CatalogProjectModel, computerName: String?,
                     creature: @escaping (String) -> UIImage?, openAlfonso: @escaping (String) -> Void,
                     ownerCheck: @escaping () -> DeviceOwnerCheck = DeviceOwnerCheck.current,
                     onBack: @escaping () -> Void) {
        self.init(route: route, model: model, computerName: { computerName }, creature: creature,
                  openAlfonso: openAlfonso, ownerCheck: ownerCheck, onBack: onBack)
    }

    init(route: CatalogProjectRoute, model: CatalogProjectModel, computerName: @escaping () -> String?,
         creature: @escaping (String) -> UIImage?, openAlfonso: @escaping (String) -> Void,
         ownerCheck: @escaping () -> DeviceOwnerCheck = DeviceOwnerCheck.current,
         sceneState: UIScene.ActivationState = .foregroundActive,
         onBack: @escaping () -> Void) {
        self.route = route
        self.model = model
        self.computerName = computerName
        self.creature = creature
        self.openAlfonso = openAlfonso
        self.ownerCheck = ownerCheck
        self.sceneState = sceneState
        super.init()
        close = { [weak self] in
            self?.stop()
            onBack()
        }
    }

    required init?(coder: NSCoder) { nil }
    private static let reading = String(localized: .Catalog.projectReadingFacts)
    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 24 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(route.name ?? String(localized: .Catalog.programsProject))
        scroll.rowGap = 20
        model.start(on: route.computerKey)
    }

    override func viewWillAppear(_ animated: Bool) {
        model.start(on: route.computerKey)
        model.setFoldersVisible(sceneState != .background && sceneState != .unattached)
        super.viewWillAppear(animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // The confirmation may cover this page. Only leaving the route ends it.
        guard isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true else { return }
        if let coordinator = transitionCoordinator, coordinator.isInteractive {
            // A cancelled swipe returns to the same page, without reading again.
            coordinator.notifyWhenInteractionChanges { [weak self] transition in
                if !transition.isCancelled { self?.stop() }
            }
        } else {
            stop()
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { model.stop() }
    }

    func stop() { model.stop() }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        if state == .background || state == .unattached { model.setFoldersVisible(false) }
        else if state == .foregroundActive, viewIfLoaded?.window != nil { model.setFoldersVisible(true) }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = HiringLayout(width: width, category: category, scale: max(1, traitCollection.displayScale))
        var boxes: [MenuBox] = []
        let folders = FolderApprovalLayout(width: width, category: category)
        let computer = computerName()
        if let computer { boxes.append(folders.computer(computer)) }
        boxes.append(folderSection(folders, computer: computer ?? String(localized: .Catalog.projectComputer)))
        var facts: [MenuBox] = []
        let displayed = model.displayID
        let kindChoices = model.kindChoices
        let packChoices = model.packChoices
        if let kind = model.kindLine {
            if kindChoices != nil {
                let row = changeRow(layout) { layout.row(String(localized: .Catalog.projectKind), detail: kind, trailing: $0) }
                facts.append(row.action(String(localized: .Catalog.projectChangeKind), value: kind, enabled: !model.isBusy) { [weak self] in self?.openKinds() })
            } else {
                facts.append(layout.row(String(localized: .Catalog.projectKind), detail: kind))
            }
        } else if model.isReadingFacts {
            facts.append(layout.row(String(localized: .Catalog.projectKind), detail: Self.reading))
        }
        if let pack = model.packLine {
            let status = pack.status?.label(on: computer)
            if packChoices != nil {
                let row = changeRow(layout) { link in
                    layout.row(trailing: link) { packRow(pack, status: status, layout: layout, width: $0) }
                }
                facts.append(row.action(String(localized: .Catalog.projectChangePack), value: pack.name ?? status, enabled: !model.isBusy) {
                    [weak self] in self?.openPacks()
                })
            } else {
                facts.append(packRow(pack, status: status, layout: layout, width: layout.inside))
            }
        } else if model.isReadingFacts {
            facts.append(layout.row(String(localized: .Catalog.projectPack), detail: Self.reading))
        }
        if let back = model.backTo {
            let title = String(localized: .Catalog.projectReturnTo(pack: back.target == CatalogProjectAction.PackTarget.followDefault ? nil : back.title))
            facts.append(layout.words(title, width: layout.inside, color: PaperPalette.info).action(title) { [weak self] in
                guard let self else { return }
                model.returnToFormer(displayed: displayed)
                presentSheet()
            })
        }
        if model.sheetHidden, let step = model.step {
            let status = if case .sending = step { String(localized: .Catalog.projectStatusChecking) }
                else { String(localized: .Catalog.projectStatusEnded) }
            let row = layout.row(trailing: layout.words(String(localized: .Catalog.projectShow), width: layout.inside / 3, color: PaperPalette.info)) {
                layout.words(status, width: $0)
            }
            facts.append(row.action(status, value: String(localized: .Catalog.projectShow)) { [weak self] in
                self?.model.showSheet()
                self?.presentSheet()
            })
        }
        if !facts.isEmpty {
            var column = [layout.group(facts)]
            // Without a control the page stays read-only and says where changes are made.
            if kindChoices == nil && packChoices == nil && !model.isReadingFacts {
                column.append(layout.note(String(localized: .Catalog.projectOnlyThere)))
            }
            boxes.append(.column(column, gap: 6, width: width))
        }
        if !route.members.isEmpty {
            boxes.append(layout.section(String(localized: .Catalog.projectFonsos), route.members.map { member in
                let id = member.id
                let leading = id.map { layout.creature(creature($0), side: 24) }
                let row = layout.row(member.name, detail: member.detail, leading: leading,
                                     trailing: id.map { _ in layout.chevron() })
                guard let id else { return row }
                return row.action(member.name, value: member.detail) { [openAlfonso] in openAlfonso(id) }
            }))
        }
        return boxes
    }

    private func folderSection(_ layout: FolderApprovalLayout, computer: String) -> MenuBox {
        let approvals = model.folderApprovals.flatMap { $0.isPresented ? $0 : nil }
        let currentRows = approvals?.scopedProjectRows
        // While the folders are read, each known folder says so in the line
        // where its state appears, so nothing below it moves.
        let isReading = currentRows == nil && approvals.map { $0.state == .idle || $0.state == .reading } == true
        let presentation = approvals.map { FolderApprovalLayout.Presentation(model: $0, rows: currentRows ?? []) }
        var boxes = [layout.heading(String(localized: .Catalog.projectFolders))]
        if let currentRows, let presentation {
            if !currentRows.isEmpty {
                boxes.append(layout.group(presentation.entries(currentRows), computer: computer, placement: .belowPath))
            } else {
                boxes.append(layout.message(String(localized: .Catalog.projectNoFolders)))
            }
        } else if !route.roots.isEmpty {
            let entries = route.roots.map { root in
                let path = FolderApprovalPath(root)?.value
                let row = FolderApprovalRow(kind: .project, displayName: nil, displayPath: path, target: nil, status: .unverified)
                return FolderApprovalLayout.Entry(row: row, action: path == nil ? .unverified : .blocked, approve: nil,
                                                  isReading: isReading && path != nil)
            }
            boxes.append(layout.group(entries, computer: computer, placement: .belowPath))
        }
        boxes.append(layout.warning)

        // An unresolved attempt still belongs to the captured path, even if a
        // new listing loses that path or shows a different registration there.
        if let approvals, let presentation, !presentation.separate.isEmpty {
            boxes.append(layout.statuses(presentation.separate, computer: computer) { [weak approvals] status in
                Task { await approvals?.checkStatus(status) }
            })
        }
        if let notice = approvals?.notice { boxes.append(layout.message(notice.message)) }
        switch approvals?.state {
        case .idle, .reading:
            if isReading, route.roots.isEmpty { boxes.append(layout.message(String(localized: .Catalog.projectReadingFolders))) }
        case .unreadable, .loaded:
            if currentRows == nil {
                boxes.append(layout.message(FolderApprovalModel.unreadableMessage, action: String(localized: .Catalog.tryAgain)) { [weak model] in
                    model?.readFolders()
                })
            }
        default: break
        }
        return .column(boxes, gap: 6, width: layout.width)
    }

    private func changeRow(_ layout: HiringLayout, row: (MenuBox?) -> MenuBox) -> MenuBox {
        // Keep both rows aligned. At large text sizes a fixed trailing
        // column can split even “Change…” across lines.
        let link = layout.words(String(localized: .Catalog.projectChangeLink), width: layout.inside, color: PaperPalette.info)
        let heading = layout.words(String(localized: .Catalog.projectPack), width: layout.inside, weight: .semibold)
        if heading.size.width + layout.leadingGap + link.size.width > layout.inside {
            return .column([row(nil), link], gap: 6, width: layout.inside)
        }
        return row(link)
    }

    private func openKinds() {
        guard presentedViewController == nil, model.openKinds() else { return }
        presentSheet()
    }

    private func openPacks() {
        guard presentedViewController == nil, model.openPacks() else { return }
        presentSheet()
    }

    private func presentSheet() {
        guard model.step != nil, !model.sheetHidden, presentedViewController == nil else { return }
        present(CatalogProjectSheet(model: model, computerName: computerName, ownerCheck: ownerCheck), animated: true)
    }

    private func packRow(_ pack: CatalogProjectModel.Pack, status: String?, layout: HiringLayout, width: CGFloat) -> MenuBox {
        var lines = [layout.words(String(localized: .Catalog.projectPack), width: width, weight: .semibold)]
        if let name = pack.name {
            if let installed = pack.installed, installed.displayTitle != name {
                lines.append(layout.words(installed.displayTitle, width: width))
            }
            lines.append(.text(name, PaperText.font(.caption1, category: layout.category, design: .monospaced),
                               PaperPalette.inkSoft, width: width))
        }
        if let version = pack.version { lines.append(layout.note(String(localized: .Catalog.catVersionLabel(version: version)), width: width)) }
        if let status { lines.append(layout.note(status, width: width)) }
        if pack.installed?.isCertified == true {
            let seal = MenuBox.icon("checkmark.seal.fill", size: 14, color: PaperPalette.inkSoft)
            let label = String(localized: .Catalog.projectCertified)
            lines.append(.line([seal, layout.note(label, width: width - seal.size.width - 5)], gap: 5,
                               centered: false).combined(label))
        }
        return .column(lines, gap: 3, width: width)
    }
}
