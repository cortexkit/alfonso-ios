import UIKit

extension ConfigurationPage {
    func showSkillSource(_ key: Wire.ItemKey) {
        guard let item = model.skillInventory?.item(key), item.source.reference != nil else { return }
        let page = ConfigurationChildPage(title: item.title)
        let draw = { [weak model, weak page] in
            guard let page else { return }
            page.traitCollection.performAsCurrent {
                guard let source = model?.skillInventory?.item(key)?.source,
                      let reference = source.reference else {
                    page.show([V.paragraph(W.skillsUnavailable)], footer: nil)
                    return
                }
                page.show([V.section(String(localized: .Configuration.makeupSkillFrom), rows: [V.row(source.label, lines: [reference])])], footer: nil)
            }
        }
        page.onVisible = { [weak model] in model?.onChildChange = draw; draw() }
        page.onHidden = { [weak model] in model?.onChildChange = nil }
        navigationController?.pushViewController(page, animated: true)
    }

    func showCapability(_ key: Wire.ItemKey) {
        guard let item = model.snapshot?.allCapabilities.first(where: { $0.key == key }) else { return }
        let page = ConfigurationChildPage(title: item.title)
        let draw = { [weak self, weak page] in
            guard let self, let page else { return }
            page.traitCollection.performAsCurrent {
                let rows = saveBarContent(from: page)
                page.show(capabilityDetails(key), footer: rows.isEmpty ? nil : V.stack(rows, gap: 5))
            }
        }
        page.onVisible = { [weak model] in model?.onChildChange = draw; draw() }
        page.onHidden = { [weak model] in model?.onChildChange = nil }
        navigationController?.pushViewController(page, animated: true)
    }

    private func capabilityDetails(_ key: Wire.ItemKey) -> [UIView] {
        guard let item = model.snapshot?.allCapabilities.first(where: { $0.key == key }) else { return [] }
        var content: [UIView] = []
        if let summary = item.summary { content.append(V.label(summary, style: .footnote, color: PaperPalette.inkSoft)) }
        if item.catalogUnavailable, !model.readOnly {
            content.append(V.label(W.toolListUnavailable, style: .footnote, color: PaperPalette.inkSoft))
            return content
        }
        let edit = model.draft.items[key]
        let locked = item.locked || item.need == "mandatory"
        let canEdit = item.editable && !model.readOnly && !model.unreachable && model.takesEdits
        let current = edit?.delivery ?? item.delivery
        if locked {
            // A mandatory tool that can't be served here isn't in the tool list, so say why instead.
            let line = capabilityState(item) ?? String(localized: .Configuration.makeupAlways)
            content.append(V.label(line, style: .footnote, color: PaperPalette.inkSoft))
        } else if let delivery = Wire.Delivery(rawValue: current) {
            let explanation: String
            switch delivery {
            case .direct: explanation = String(localized: .Configuration.makeupDirectDoes)
            case .pinned: explanation = String(localized: .Configuration.makeupPinnedDoes(name: model.agent?.name))
            case .search: explanation = String(localized: .Configuration.makeupSearchDoes)
            }
            let deliveries = item.deliveries.compactMap(Wire.Delivery.init(rawValue:))
            if canEdit, !deliveries.isEmpty {
                let control = UISegmentedControl(items: deliveries.map(\.title))
                control.selectedSegmentIndex = deliveries.firstIndex(of: delivery) ?? UISegmentedControl.noSegment
                control.backgroundColor = PaperPalette.card
                control.selectedSegmentTintColor = PaperPalette.amberWash
                let title = String(localized: .Configuration.makeupHow(name: model.agent?.name))
                control.accessibilityLabel = title
                control.addAction(UIAction { [weak model, weak control] _ in
                    guard let index = control?.selectedSegmentIndex, deliveries.indices.contains(index) else { return }
                    model?.change(key) { $0.delivery = deliveries[index].rawValue }
                }, for: .valueChanged)
                content.append(V.section(title, rows: [control]))
            } else {
                content.append(V.label(delivery.title, style: .footnote, weight: .semibold))
            }
            content.append(V.label(explanation, style: .footnote, color: PaperPalette.inkSoft))
        } else {
            content.append(V.label(W.plain(current), style: .footnote, color: PaperPalette.inkSoft))
        }

        if !locked, item.candidates.count > 1 {
            let selected = edit?.servedBy ?? item.served_by
            let rows = item.candidates.map { candidate in
                V.row(ModuleNames.name(for: candidate), checked: candidate == selected, round: true, disabled: !canEdit,
                      toggle: canEdit ? { [weak model] in
                    model?.change(key) {
                        if candidate != selected {
                            $0.servedBy = candidate
                            $0.untickedTools = nil
                        }
                    }
                } : nil)
            }
            content.append(V.section(String(localized: .Configuration.makeupServedBy), rows: rows))
        }
        // After a Served by change these are the new module's tools, all
        // checked until the person unticks one; switching back shows the saved ones.
        if let tools = item.tools(servedBy: edit?.servedBy), !tools.isEmpty {
            let unticked = edit?.untickedTools ?? tools.filter(\.unticked).map(\.name)
            let rows = tools.map { tool in
                let checked = !unticked.contains(tool.name)
                let known = Wire.Delivery(rawValue: current) != nil && Wire.ItemState(rawValue: item.state) != nil
                return V.row(tool.name, lines: checked ? [] : [String(localized: .Configuration.makeupToolUnchecked)], checked: locked || !known ? nil : checked,
                             disabled: !canEdit && !locked, toggle: canEdit ? { [weak model] in
                    model?.change(key) {
                        var tools = Set(unticked)
                        if checked { tools.insert(tool.name) } else { tools.remove(tool.name) }
                        $0.untickedTools = tools.sorted()
                    }
                } : nil)
            }
            content.append(V.section(String(localized: .Configuration.makeupTabTools), rows: rows))
        }
        if let clash = model.nameClash, clash.keys.contains(key) {
            content.append(V.paragraph(clash.detail, color: PaperPalette.brick))
        }
        return content
    }
}

@MainActor
private final class ConfigurationChildPage: UIViewController {
    typealias V = ConfigurationViews
    private let heading: String
    private let body = V.stack([], gap: 16)
    private let bar = V.stack([])
    /// The save bar under the content, shown only while it has something to say.
    private lazy var barBox = V.inset(bar, .init(top: 8, left: 16, bottom: 8, right: 16))
    var onVisible: (() -> Void)?
    var onHidden: (() -> Void)?

    init(title: String) {
        heading = title
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        let header = V.inset(ConfigurationPage.header(heading) { [weak self] in
            self?.navigationController?.popViewController(animated: true)
        }, .init(top: 5, left: 16, bottom: 8, right: 16))
        let scroll = UIScrollView()
        let box = V.inset(body, .init(top: 12, left: 16, bottom: 24, right: 16))
        box.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(box)
        // The content takes every point the header and the save bar leave. Without this the stack could
        // give the room to the bar's empty wrapper and leave the scroll view no height at all.
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
        barBox.isHidden = true
        let layout = V.stack([header, scroll, barBox])
        layout.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(layout)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            layout.topAnchor.constraint(equalTo: safe.topAnchor), layout.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            layout.trailingAnchor.constraint(equalTo: safe.trailingAnchor), layout.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            box.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            box.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            box.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            box.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
    }

    override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); onVisible?() }
    override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); onHidden?() }

    func show(_ parts: [UIView], footer: UIView?) {
        for view in body.arrangedSubviews { view.removeFromSuperview() }
        for view in bar.arrangedSubviews { view.removeFromSuperview() }
        for view in parts { body.addArrangedSubview(view) }
        if let footer { bar.addArrangedSubview(footer) }
        barBox.isHidden = footer == nil
    }
}
