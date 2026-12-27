import UIKit

@MainActor
final class HiringPlacesSheet: HiringSheet {
    struct Entry {
        let place: HiringPlace
        var computerName: String
        var otherLocations: [String] = []
        let open: (HiringPlacesSheet, String) -> Void
    }
    private var entries: [Entry]
    private var locationReads: [Task<Void, Never>] = []

    init(entries: [Entry]) {
        self.entries = entries
        super.init(title: String(localized: .Hiring.hireAFonsoTitle))
    }

    deinit { locationReads.forEach { $0.cancel() } }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A form can cover the picker without dismissing it.
        if isBeingDismissed || presentingViewController?.isBeingDismissed != false {
            locationReads.forEach { $0.cancel() }
            locationReads.removeAll()
        }
    }

    func readLocations(on connections: [(Int, HiringConnection)],
                       apply: @escaping @MainActor (HiringPlacesSheet, Int, HiringWire.ProjectComputers) -> Void) {
        locationReads = connections.map { index, connection in
            Task { [weak self] in
                guard let reply = await connection.projectComputers(), !Task.isCancelled,
                      let self, !self.isBeingDismissed, self.presentingViewController?.isBeingDismissed == false else { return }
                apply(self, index, reply)
            }
        }
    }

    func updateLocations(_ labels: (Int) -> (name: String, other: [String])) {
        var changed = false
        for index in entries.indices {
            let location = labels(index)
            if entries[index].computerName != location.name || entries[index].otherLocations != location.other {
                entries[index].computerName = location.name
                entries[index].otherLocations = location.other
                changed = true
            }
        }
        if changed { redraw() }
    }

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        let rows = entries.enumerated().map { index, entry in
            let place = entry.place
            let detail = [String(localized: .Hiring.connOnComputer(computer: entry.computerName))] + entry.otherLocations + (place.enabled ? [] : [HiringWords.folderSetup])
            let symbol = place.isWorkspace ? "person.crop.circle.badge.plus" : "folder"
            return layout.row(place.title, detail: detail.joined(separator: "\n"), leading: .icon(symbol, size: 19),
                              trailing: place.enabled ? layout.chevron() : nil)
                .action(place.title, value: detail.joined(separator: ", "), enabled: place.enabled) { [weak self] in
                    if let self { entry.open(self, entries[index].computerName) }
                }
        }
        return (layout.group(rows, ruleStart: layout.cardInset), layout.button(String(localized: .Hiring.cancel)) { [weak self] in self?.dismiss(animated: true) })
    }
}

@MainActor
final class HiringChoiceSheet: HiringSheet {
    struct Choice {
        let title: String
        var summary: String? = nil
        var note: String? = nil
        var image: UIImage? = nil
        var isPerson = false
        var isYou = false
        var selected = false
        var selectable = true
        let choose: () -> Void
    }

    private let choices: [Choice]
    private let personRows: Bool

    init(title: String, choices: [Choice], personRows: Bool = false) {
        self.choices = choices
        self.personRows = personRows
        super.init(title: title)
    }

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        let rows = choices.map { choice in
            let leading: MenuBox? = if choice.isYou {
                MenuBox(size: CGSize(width: 36, height: 36)) {
                    let image = UIImage(systemName: "person.crop.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24))
                    let view = UIImageView(image: image)
                    view.contentMode = .center
                    view.tintColor = PaperPalette.inkSoft
                    return view
                }
            } else if choice.isPerson { layout.creature(choice.image, side: 36) } else { nil }
            let mark: MenuBox? = choice.selected ? .icon("checkmark", size: 14, color: PaperPalette.info) : nil
            return layout.row(leading: leading, trailing: mark) { width in
                .column([layout.words(choice.title, width: width, weight: .semibold)]
                        + (choice.summary.map { [layout.words($0, width: width)] } ?? [])
                        + (choice.note.map { [layout.note($0, width: width)] } ?? []), gap: 4)
            }.action(choice.title, value: [choice.summary, choice.note].compactMap { $0 }.joined(separator: " · "),
                     enabled: choice.selectable) { [weak self] in
                choice.choose()
                self?.dismiss(animated: true)
            }
        }
        return (layout.group(rows, ruleStart: layout.cardInset + (personRows ? 36 + layout.leadingGap : 0)),
                layout.button(String(localized: .Hiring.hireBack)) { [weak self] in self?.dismiss(animated: true) })
    }
}
