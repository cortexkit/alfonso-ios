import UIKit

final class PhoneOperationsPage: MenuScrollPage {
    enum Level {
        case modules
        case module(PhoneOperationModuleRoute)
        case group(PhoneOperationGroupRoute)
    }

    private let visit: PhoneOperationsVisit
    private let level: Level
    private let navigator: ScreenNavigator

    init(visit: PhoneOperationsVisit, level: Level, navigator: ScreenNavigator) {
        self.visit = visit
        self.level = level
        self.navigator = navigator
        super.init()
        close = navigator.close
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }
    override var sides: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 16
        setBar(barTitle)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visit.appear(self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visit.disappear(self)
    }

    private var barTitle: String {
        switch level {
        case .modules:
            return ""
        case let .module(route):
            return visit.answer?.modules.first { $0.id == route.moduleID }?.displayName ?? route.title
        case let .group(route):
            let module = visit.answer?.modules.first { $0.id == route.moduleID }
            return module?.groups.first { $0.id == route.groupID }?.title ?? route.title
        }
    }

    private var status: String? {
        PhoneOperationsCopy.answerStatus(failed: visit.failed, checkedAt: visit.checkedAt, computer: visit.computerName)
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(Copy(answer: visit.answer, status: status))
    }

    private struct Copy: Equatable {
        let answer: PhoneOperations?
        let status: String?
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        setBar(barTitle)
        let noteFont = PaperText.font(.caption1, category: category)
        func note(_ text: String, width: CGFloat) -> MenuBox {
            PhoneOperationsListLayout.text(.init(text), font: noteFont, color: PaperPalette.inkSoft, width: width)
        }

        var boxes: [MenuBox] = []
        if case .modules = level {
            let title = PhoneOperationsListLayout.text(.init(String(localized: .DeviceAccess.reachTitleOn(computer: visit.computerName))),
                font: PaperText.font(.title2, category: category, weight: .semibold, design: .rounded),
                color: PaperPalette.ink, width: width, header: true)
            let heading = [title] + (status.map { [note($0, width: width)] } ?? [])
            boxes.append(.column(heading, gap: 5, width: width))
        } else if let status {
            boxes.append(note(status, width: width))
        }
        if let answer = visit.answer {
            for entries in entries(in: answer) where !entries.isEmpty {
                boxes.append(PhoneOperationsListLayout.group(entries, width: width, category: category))
            }
        }
        if case .modules = level {
            let inset = PhoneOperationsListLayout.inset
            boxes.append(note(PhoneOperationsCopy.footer, width: max(1, width - 2 * inset)).inset(x: inset))
        }
        return boxes
    }

    private func entries(in answer: PhoneOperations) -> [[PhoneOperationsListLayout.Entry]] {
        typealias Entry = PhoneOperationsListLayout.Entry
        switch level {
        case .modules:
            return [answer.modules.map { module in
                let route = PhoneOperationModuleRoute(visit: visit, moduleID: module.id, title: module.displayName)
                return Entry(row: PhoneOperationsCopy.module(module)) { [navigator] in navigator.open(.phoneOperationModule(route)) }
            }]
        case let .module(route):
            guard let module = answer.modules.first(where: { $0.id == route.moduleID }) else { return [] }
            let presentation = PhoneOperationsCopy.Operations(answer)
            return [module.groups.map { group in
                let route = PhoneOperationGroupRoute(visit: visit, moduleID: module.id, groupID: group.id, title: group.title)
                return Entry(row: PhoneOperationsCopy.group(group)) { [navigator] in navigator.open(.phoneOperationGroup(route)) }
            }, module.operations.map { Entry(row: presentation.row($0, in: module)) }]
        case let .group(route):
            guard let module = answer.modules.first(where: { $0.id == route.moduleID }),
                  let group = module.groups.first(where: { $0.id == route.groupID }) else { return [] }
            let presentation = PhoneOperationsCopy.Operations(answer)
            return [group.operations.map { Entry(row: presentation.row($0, in: module)) }]
        }
    }
}
