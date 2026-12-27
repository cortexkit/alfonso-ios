import Observation
import UIKit

@MainActor
final class PersonalizationPage: UIViewController {
    enum Content {
        case profile(openExpertise: () -> Void)
        case expertise(knownProjects: () -> [ProfileScope])

        var title: String {
            switch self {
            case .profile: String(localized: .Personalization.profileTitle)
            case .expertise: String(localized: .Personalization.profileKnows)
            }
        }

        var detail: String {
            switch self {
            case .profile: String(localized: .Personalization.profileNote)
            case .expertise: String(localized: .Personalization.profileKnowsNote)
            }
        }
    }

    private let store: UserProfileStore
    private let navigator: ScreenNavigator
    private let content: Content
    private let scroll = UIScrollView()
    private let intro = ProfileStyle.label(color: PaperPalette.inkSoft)
    private let offlineLine = ProfileStyle.label(color: PaperPalette.inkSoft)
    private let card = ProfileStyle.surface(radius: 18)
    private var rows: [ProfileRow] = []
    private var separators: [UIView] = []
    private lazy var bar = PaperPageTopBar(title: content.title) { [weak self] in self?.navigator.close() }

    init(store: UserProfileStore, navigator: ScreenNavigator, content: Content) {
        self.store = store
        self.navigator = navigator
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)
        scroll.addSubview(intro)
        scroll.addSubview(offlineLine)
        scroll.addSubview(card)
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.045
        card.layer.shadowRadius = 13
        card.layer.shadowOffset = CGSize(width: 0, height: 5)
        view.addSubview(bar)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: Self, _) in page.view.setNeedsLayout() }
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if case .expertise = content { store.refreshInventory() }
        if store.profile == nil { store.refresh() }
    }

    private func observe() {
        withObservationTracking {
            rebuild()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        separators.forEach { $0.removeFromSuperview() }
        offlineLine.isHidden = !store.showsUnavailable
        switch content {
        case let .profile(openExpertise):
            rows = ProfileCopy.rows.map { field, title, detail in
                if field == .expertise {
                    return ProfileRow(title: title, detail: detail,
                                      value: ProfileCopy.expertiseCount(store.profile?.expertise.count ?? 0), action: openExpertise)
                }
                let edit = ProfileEdit(field: field)
                return makeRow(title: title, detail: detail, edit: edit)
            }
        case let .expertise(knownProjects):
            rows = ProfileCopy.scopes(saved: store.profile?.expertise ?? [], inventory: store.inventory,
                                     knownProjects: knownProjects()).map { scope in
                makeRow(title: scope.name ?? scope.id, detail: nil,
                        edit: ProfileEdit(field: .expertise, scope: scope), titleInCode: scope.name == nil)
            }
        }
        card.isHidden = rows.isEmpty
        separators = rows.dropFirst().map { _ in
            let line = UIView()
            line.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.65)
            line.isAccessibilityElement = false
            return line
        }
        separators.forEach(card.addSubview)
        rows.forEach(card.addSubview)
        card.accessibilityElements = rows
        view.setNeedsLayout()
    }

    private func makeRow(title: String, detail: String?, edit: ProfileEdit, titleInCode: Bool = false) -> ProfileRow {
        let value = ProfileCopy.label(for: store.value(for: edit), field: edit.field)
        let saving = store.pending?.edit == edit
        let action: (() -> Void)? = store.canEdit ? { [weak self] in self?.edit(edit, title: title) } : nil
        return ProfileRow(title: title, detail: detail ?? value, value: detail == nil ? nil : value,
                          saving: saving, titleInCode: titleInCode, action: action)
    }

    private func edit(_ edit: ProfileEdit, title: String) {
        guard store.canEdit, presentedViewController == nil else { return }
        let sheet = ProfileEditSheet(edit: edit, title: title, initial: store.value(for: edit)) { [store] value in
            await store.save(edit, value: value)
        }
        present(sheet, animated: true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let category = traitCollection.preferredContentSizeCategory
        let barHeight = PaperPageTopBar.height(category: category)
        bar.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: barHeight)
        bar.paperExtensionAbove = safe.minY
        scroll.setFrameKeepingBounce(CGRect(x: safe.minX, y: bar.frame.maxY, width: safe.width, height: max(0, safe.maxY - bar.frame.maxY)))
        let width = min(max(1, safe.width - 32), 600)
        let x = (safe.width - width) / 2
        let introFont = PaperText.font(.footnote, category: category)
        var y: CGFloat = 16
        y += ProfileStyle.place(intro, text: content.detail, font: introFont, x: x, y: y, width: width)
        if !offlineLine.isHidden {
            y += 8
            y += ProfileStyle.place(offlineLine, text: ProfileCopy.offline, font: introFont, x: x, y: y, width: width)
        }
        y += 24
        var rowY: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if index > 0 {
                separators[index - 1].frame = CGRect(x: 16, y: rowY, width: max(1, width - 32), height: 1 / max(1, traitCollection.displayScale))
            }
            let height = row.arrange(width: width, category: category)
            row.frame = CGRect(x: 0, y: rowY, width: width, height: height)
            rowY += height
        }
        card.frame = CGRect(x: x, y: y, width: width, height: rowY)
        card.layer.shadowPath = UIBezierPath(roundedRect: card.bounds, cornerRadius: 18).cgPath
        scroll.contentSize = CGSize(width: safe.width, height: y + rowY + 24)
    }
}
