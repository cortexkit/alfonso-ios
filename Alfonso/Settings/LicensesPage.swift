import UIKit

@MainActor
final class LicensesPage: SettingsMenuSurfacePage {
    private enum State {
        case loading, loaded([LicenseNotice]), failed
    }

    private let navigator: ScreenNavigator
    private let read: @Sendable () async throws -> [LicenseNotice]
    private var state: State = .loading
    private var reading: Task<Void, Never>?

    init(navigator: ScreenNavigator, read: @escaping @Sendable () async throws -> [LicenseNotice] = {
        try await Task.detached(priority: .userInitiated) { try LicenseNotice.readBundled() }.value
    }) {
        self.navigator = navigator
        self.read = read
        super.init(title: String(localized: .Settings.setLicenses), onBack: navigator.close)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The controller survives a trip to a project page, so Back never reloads the file.
        reading = Task { [weak self, read] in
            let result: State
            do { result = .loaded(try await read()) }
            catch { result = .failed }
            guard !Task.isCancelled, let self else { return }
            state = result
            refresh()
        }
    }

    deinit { reading?.cancel() }

    override func renderToken() -> MenuRenderToken {
        // The list is immutable after loading; keep its mounted rows on return.
        switch state {
        case .loading: MenuRenderToken(0)
        case .loaded: MenuRenderToken(1)
        case .failed: MenuRenderToken(2)
        }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        switch state {
        case .loading:
            // The menu's spinner refuses a label of its own, so the view around it carries the words for VoiceOver.
            let spinner = MenuBox.spinner(category: category)
            let labelled = MenuBox(size: spinner.size) {
                let wheel = spinner.make()
                wheel.isAccessibilityElement = false
                wheel.frame = CGRect(origin: .zero, size: spinner.size)
                let view = UIView()
                view.addSubview(wheel)
                return view
            }.combined(String(localized: .Settings.licensesLoading), traits: .updatesFrequently)
            return [labelled.inset(top: 8, width: width, centered: true)]
        case .failed:
            return [note(String(localized: .Settings.licFailed), width: width, category: category)]
        case let .loaded(projects):
            let rows = projects.map { row($0, width: width, category: category) }
            return [note(String(localized: .Settings.licText), width: width, category: category),
                    .empty(16), SettingsRows.group(rows, width: width, ruleInset: SettingsRows.inset)]
        }
    }

    private func note(_ text: String, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        MenuBox.text(text, SettingsRows.valueFont(category), PaperPalette.inkSoft, width: width - 8)
            .inset(x: 4, width: width)
    }

    private func row(_ notice: LicenseNotice, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let detail = [notice.version, notice.rowLicense].filter { !$0.isEmpty }.joined(separator: " · ")
        let arrow = MenuBox.icon("chevron.forward", size: 12, weight: .semibold)
        let inset = SettingsRows.inset
        let labelsWidth = width - 2 * inset - arrow.size.width - 12
        let title = MenuBox.text(notice.name, SettingsRows.titleFont(category), PaperPalette.ink, width: labelsWidth)
        let subtitle = MenuBox.text(detail, SettingsRows.detailFont(category), PaperPalette.inkSoft, width: labelsWidth)
        let labels = MenuBox.column([title, subtitle], gap: 2, width: labelsWidth)
        let height = max(52, labels.size.height + 16)
        return MenuBox.positioned([
            (labels, CGPoint(x: inset, y: (height - labels.size.height) / 2)),
            (arrow, CGPoint(x: width - inset - arrow.size.width, y: (height - arrow.size.height) / 2)),
        ], width: width, height: height).action(notice.name, value: detail) { [weak self] in
            self?.navigator.open(.settings(.license(notice)))
        }
    }
}
