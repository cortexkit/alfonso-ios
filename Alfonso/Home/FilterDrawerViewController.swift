import Observation
import UIKit

/// The filter drawer on the right of the home screen: which agents the dock
/// shows. At the top, how many agents the filter keeps, with their faces;
/// below, one card per fact (workspace, harness, label, device, project) with
/// a chip per value. Every tap reports the new filter outward at once, so
/// the drawer never disagrees with the dock about what is filtered.
final class FilterDrawerViewController: MenuScrollPage, ClosableDrawer {
    let model: FilterDrawerModel
    private let titleFont = MenuFurnitureLayout.rounded(28, .bold)
    private let titleLabel = PaperText.label(String(localized: .Home.homeFilter), header: true)
    private let closeButton = UIButton(type: .custom)
    private let portraits = NSMapTable<NSString, UIImageView>(keyOptions: .strongMemory, valueOptions: .weakMemory)
    private var headerHeight: CGFloat { max(30, PaperText.lineHeight(titleFont)) + 36 }

    override var sides: CGFloat { 16 }
    override var topPadding: CGFloat { 4 }
    override var bottomPadding: CGFloat { 28 }

    /// Called with the new filter after every change.
    var onChange: ((FleetFilter) -> Void)? {
        get { model.onChange }
        set { model.onChange = newValue }
    }

    /// Closes the drawer. `HomeDrawerPresenter` sets it when it presents the
    /// drawer.
    var requestClose: (() -> Void)? {
        get { model.requestClose }
        set { model.requestClose = newValue }
    }

    init(filter: FleetFilter, rows: [FleetFilterRow], faces: [String: UIImage]) {
        model = FilterDrawerModel(filter: filter, rows: rows, faces: faces)
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        titleLabel.font = titleFont
        titleLabel.numberOfLines = 1
        let symbol = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: symbol), for: .normal)
        closeButton.tintColor = PaperPalette.ink
        closeButton.backgroundColor = PaperPalette.ink.withAlphaComponent(0.07)
        closeButton.layer.cornerRadius = 15
        closeButton.accessibilityLabel = String(localized: .Home.filterClose)
        closeButton.addAction(UIAction { [weak self] _ in self?.requestClose?() }, for: .touchUpInside)
        view.addSubview(titleLabel)
        view.addSubview(closeButton)
        view.accessibilityElements = [titleLabel, closeButton, scroll]
        scroll.showsVerticalScrollIndicator = false
        scroll.rowGap = 12
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let titleSize = PaperText.size(String(localized: .Home.homeFilter), font: titleFont, width: safe.width - 70, wraps: false)
        titleLabel.frame = CGRect(x: safe.minX + 24, y: safe.minY + 18,
                                  width: PaperText.drawingWidth(titleSize.width), height: titleSize.height)
        closeButton.frame = CGRect(x: safe.maxX - 46, y: safe.minY + (headerHeight - 30) / 2, width: 30, height: 30)
    }

    override func scrollFrame(in content: CGRect) -> CGRect {
        CGRect(x: content.minX, y: content.minY + headerHeight, width: content.width,
               height: max(0, content.height - headerHeight))
    }

    override func renderToken() -> MenuRenderToken? {
        MenuRenderToken([MenuRenderToken(model.filter), MenuRenderToken(model.unfolded)])
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        [summaryCard(width: width)] + model.sections.map { sectionCard($0, width: width) }
    }

    override func accessibilityPerformEscape() -> Bool {
        requestClose?()
        return true
    }

    func setFaceImages(_ faces: [String: UIImage]) {
        model.faces = faces
        for (id, image) in faces {
            if let portrait = portraits.object(forKey: id as NSString), portrait.image !== image { portrait.image = image }
        }
    }
}

/// The drawer's state: the filter it edits, and which long sections are
/// unfolded.
@MainActor
@Observable
final class FilterDrawerModel {
    private(set) var filter: FleetFilter
    let rows: [FleetFilterRow]
    var faces: [String: UIImage]
    private(set) var unfolded: Set<FleetFilterAxis> = []
    @ObservationIgnored var onChange: ((FleetFilter) -> Void)?
    @ObservationIgnored var requestClose: (() -> Void)?

    init(filter: FleetFilter, rows: [FleetFilterRow], faces: [String: UIImage]) {
        self.filter = filter
        self.rows = rows
        self.faces = faces
    }

    var sections: [FilterDrawerPresentation.Section] {
        FilterDrawerPresentation.sections(filter: filter, rows: rows, unfolded: unfolded)
    }

    var summary: String { FilterDrawerPresentation.summary(filter: filter, rows: rows) }

    /// The faces of the agents the filter keeps, in fleet order.
    var survivingFaces: [(String, UIImage)] {
        filter.apply(to: rows).compactMap { row in faces[row.agentID].map { (row.agentID, $0) } }
    }

    func toggle(_ value: String, on axis: FleetFilterAxis) {
        var selected = axis.selected(in: filter)
        if selected.contains(value) { selected.remove(value) } else { selected.insert(value) }
        axis.setSelected(selected, in: &filter)
        onChange?(filter)
    }

    func clear(_ axis: FleetFilterAxis) {
        axis.setSelected([], in: &filter)
        onChange?(filter)
    }

    func clearAll() {
        filter.clear()
        onChange?(filter)
    }

    func setUnfolded(_ axis: FleetFilterAxis, _ isUnfolded: Bool) {
        if isUnfolded { unfolded.insert(axis) } else { unfolded.remove(axis) }
    }
}

private extension FilterDrawerViewController {
    typealias Layout = MenuFurnitureLayout

    func summaryCard(width: CGFloat) -> MenuBox {
        let inside = width - 32
        let serif = PaperText.font(19, design: .serif)
        let clearFont = Layout.rounded(15, .semibold)
        let clear = MenuBox.text(String(localized: .Home.filterClearAll), clearFont, PaperPalette.amber, width: inside, lines: 1)
        let active = !model.filter.isEmpty
        let summary = MenuBox.text(model.summary, serif, PaperPalette.ink,
                                   width: inside - (active ? clear.size.width + 8 : 0))
        let header = active ? Layout.trailing(summary, font: serif,
            clear.action(String(localized: .Home.filterClearAll)) { [weak self] in self?.model.clearAll() }, rightFont: clearFont, width: inside) : summary
        var rows = [header]
        let faces = model.survivingFaces
        if !faces.isEmpty { rows.append(faceStack(faces, width: inside)) }
        return MenuBox.column(rows, gap: 12, width: inside)
            .inset(x: 16, top: 16, bottom: 16).card(.warm())
    }

    func faceStack(_ faces: [(String, UIImage)], width: CGFloat) -> MenuBox {
        let portraits = faces.prefix(9).map { id, image in
            let face = Layout.face(image, size: 30, fill: PaperPalette.paper)
            return MenuBox(size: face.size) { [weak self] in
                let view = face.make()
                if let view = view as? UIImageView { self?.portraits.setObject(view, forKey: id as NSString) }
                return view
            }.card(Layout.edge(2, radius: 15, fill: PaperPalette.paper, border: PaperPalette.card, shadow: false))
        }
        var parts = Array(portraits)
        if faces.count > portraits.count {
            let count = MenuBox.text("+\(faces.count - portraits.count)", Layout.meta, PaperPalette.inkSoft, width: width)
            let number = MenuBox.column([count], gap: 0, centered: true, width: max(30, count.size.width))
                .inset(x: 4, top: (30 - count.size.height) / 2, bottom: (30 - count.size.height) / 2)
            parts.append(number.card(Layout.edge(2, radius: 15, fill: PaperPalette.paper, border: PaperPalette.card, shadow: false)))
        }
        let stack = MenuBox.line(parts, gap: -8)
        return MenuBox(size: stack.size) {
            let view = stack.make()
            view.accessibilityElementsHidden = true
            return view
        }
    }

    func sectionCard(_ section: FilterDrawerPresentation.Section, width: CGFloat) -> MenuBox {
        let inside = width - 32
        let heading = MenuBox.section(section.axis.title.uppercased(), width: inside, header: true)
        let actionFont = Layout.rounded(13, .semibold)
        let header: MenuBox
        if section.selectedCount > 0 {
            let clear = MenuBox.text(String(localized: .Home.filterClear), actionFont, PaperPalette.amber, width: inside, lines: 1)
                .action(section.axis.clearLabel) { [weak self] in self?.model.clear(section.axis) }
            header = Layout.trailing(heading, font: Layout.rounded(12, .bold), clear, rightFont: actionFont, width: inside)
        } else {
            let any = MenuBox.text(String(localized: .Home.filterAny), Layout.meta, PaperPalette.inkFaint, width: inside, lines: 1)
            header = Layout.trailing(heading, font: Layout.rounded(12, .bold), any, rightFont: Layout.meta, width: inside)
        }
        var rows = [header, Layout.chipFlow(section.chips.map { chipButton($0, axis: section.axis, width: inside) }, width: inside, gap: 8)]
        let unfolded = model.unfolded.contains(section.axis)
        if section.hiddenCount > 0 || unfolded {
            let title = unfolded ? String(localized: .Home.boardShowFewer) : String(localized: .Home.filterShowAll(count: String(section.chips.count + section.hiddenCount)))
            let action = MenuBox.text(title, Layout.rounded(14, .semibold), PaperPalette.inkSoft, width: inside, lines: 1)
                .action(title) { [weak self] in
                    guard let self else { return }
                    UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                        self.model.setUnfolded(section.axis, !unfolded)
                        self.refresh()
                        self.scroll.layoutIfNeeded()
                    }
                }
            rows.append(action)
        }
        return MenuBox.column(rows, gap: 12, width: inside)
            .inset(x: 16, top: 16, bottom: 16).card(.warm())
    }

    func chipButton(_ chip: FilterDrawerPresentation.Chip, axis: FleetFilterAxis, width: CGFloat) -> MenuBox {
        let count = chip.count.map { MenuBox.text("\($0)", Layout.meta,
            chip.isSelected ? PaperPalette.paper.withAlphaComponent(0.65) : PaperPalette.inkFaint, width: width, lines: 1) }
        let font = Layout.rounded(15, .medium)
        let available = width - 26 - (count.map { $0.size.width + 6 } ?? 0)
        let title = MenuBox.text(chip.name, font, chip.isSelected ? PaperPalette.paper : PaperPalette.ink,
            width: Layout.middleTruncatedWidth(chip.name, font: font, limit: available), lines: 1, middle: true)
        let content = MenuBox.line([title] + (count.map { [$0] } ?? []), gap: 6).inset(x: 13, top: 8, bottom: 8)
        return content.card(Layout.edge(chip.isSelected ? 0 : 1, radius: content.size.height / 2,
            fill: chip.isSelected ? PaperPalette.ink : PaperPalette.paper, shadow: false))
            .action(FilterDrawerPresentation.spokenLabel(chip), selected: chip.isSelected) { [weak self] in
                self?.model.toggle(chip.value, on: axis)
            }
    }
}
