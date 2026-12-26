import UIKit

final class StoragePage: MenuScrollPage {
    private struct Sizes: Equatable {
        var counts: [StorageRow: Int64] = [:]
        var isClearing = false

        var total: Int64? {
            guard counts.count == StorageRow.allCases.count else { return nil }
            return counts.values.reduce(0, +)
        }
    }

    private let usage: StorageUsage
    private var sizes = Sizes()
    private var countTask: Task<Void, Never>?

    init(usage: StorageUsage = .live, close: @escaping () -> Void) {
        self.usage = usage
        super.init()
        self.close = close
    }

    required init?(coder: NSCoder) { nil }
    deinit { countTask?.cancel() }

    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }
    override var sides: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar("Storage")
        scroll.rowGap = 16
        countMissingRows()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refresh()
    }

    private func countMissingRows() {
        let rows = StorageRow.allCases.filter { sizes.counts[$0] == nil }
        countTask = Task { [weak self, usage] in
            await withTaskGroup(of: (StorageRow, Int64).self) { group in
                for row in rows {
                    group.addTask { (row, await usage.bytes(for: row)) }
                }
                for await (row, bytes) in group {
                    guard !Task.isCancelled, let self else { return }
                    self.sizes.counts[row] = bytes
                    // Counts that arrive in the same frame can all use one layout pass.
                    self.view.setNeedsLayout()
                }
            }
        }
    }

    private func clear(_ rows: [StorageRow]) {
        guard !sizes.isClearing else { return }
        countTask?.cancel()
        sizes.isClearing = true
        for row in rows where row.canClear { sizes.counts[row] = nil }
        refresh()
        Task { [weak self, usage] in
            await usage.clear(rows)
            guard let self else { return }
            sizes.isClearing = false
            refresh()
            countMissingRows()
        }
    }

    private func confirmClearAll() {
        guard presentedViewController == nil, !sizes.isClearing else { return }
        let prompt = PaperConfirmationContent.Prompt(
            title: "Clear all saved data?",
            message: "Everything here except Waiting to send is removed from this phone. Chats, rooms and pictures load again from paired computers.",
            confirmTitle: "Clear all")
        PaperConfirmationController(prompt, regularForm: Self.confirmationForm) { [weak self] in
            self?.clear(StorageRow.allCases)
        }.present(from: self)
    }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(sizes) }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let inset: CGFloat = 16
        let inner = max(1, width - 2 * inset)
        let totalFont = PaperText.font(.largeTitle, category: category, weight: .semibold, design: .rounded)
        let body = PaperText.font(.footnote, category: category)
        let button = PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded)
        let total = MenuBox.column([
            .text(sizeText(sizes.total), totalFont, PaperPalette.ink, width: inner),
            .text("Kept on this phone", body, PaperPalette.inkSoft, width: inner, bodyLeading: true),
        ], gap: 4).inset(x: inset, top: 16, bottom: 15, width: width).card(.warm(radius: 18))

        let rows = StorageRow.allCases.enumerated().map { index, row in
            storageRow(row, width: inner, category: category, separated: index > 0)
                .inset(x: inset, width: width)
        }
        let clearAll = MenuBox.capsule("Clear all", font: button, width: width, destructive: true,
                                       fullWidth: true, enabled: !sizes.isClearing) { [weak self] in
            self?.confirmClearAll()
        }
        return [total, .scrollGroup(rows, width: width, top: 0, style: .warm(radius: 18)), clearAll]
    }

    private func storageRow(_ row: StorageRow, width: CGFloat, category: UIContentSizeCategory, separated: Bool) -> MenuBox {
        let titleFont = PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
        let sizeFont = PaperText.font(.subheadline, category: category)
        let detail = PaperText.font(.footnote, category: category)
        let button = PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded)
        let title = MenuBox.text(row.title, titleFont, PaperPalette.ink, width: width, header: true)
        let size = MenuBox.text(sizeText(sizes.counts[row]), sizeFont, PaperPalette.ink, width: width)
        let heading: MenuBox
        if category.isAccessibilityCategory || title.size.width + size.size.width + 12 > width {
            heading = .column([title, size], gap: 4, width: width)
        } else {
            heading = .positioned([(title, .zero), (size, CGPoint(x: width - size.size.width, y: 0))],
                                  width: width, height: max(title.size.height, size.size.height))
        }
        var content = [heading, MenuBox.text(row.detail, detail, PaperPalette.inkSoft, width: width, bodyLeading: true)]
        if let aftermath = row.aftermath {
            content.append(.text(aftermath, detail, PaperPalette.inkSoft, width: width, bodyLeading: true))
        }
        if row.canClear {
            let clear = MenuBox.capsule("Clear", font: button, width: width, compact: true,
                                         destructive: true, enabled: !sizes.isClearing) { [weak self] in
                self?.clear([row])
            }
            content.append(MenuBox(size: clear.size) {
                let view = clear.make()
                view.accessibilityLabel = "Clear \(row.title)"
                return view
            })
        }
        let body = MenuBox.column(content, gap: 5).inset(top: 13, bottom: 13, width: width)
        guard separated else { return body }
        let divider = MenuBox(size: CGSize(width: width, height: 1 / max(1, traitCollection.displayScale))) {
            let view = UIView()
            view.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.65)
            return view
        }
        return .column([divider, body], gap: 0, width: width)
    }

    private func sizeText(_ bytes: Int64?) -> String {
        bytes.map(StorageUsage.format) ?? "Counting…"
    }
}

private extension StorageRow {
    var title: String {
        switch self {
        case .chats: "Saved chats"
        case .sentPhotos: "Photos you sent"
        case .previews: "Picture previews"
        case .roomsAndBoards: "Rooms and boards"
        case .creatures: "Creatures"
        case .waiting: "Waiting to send"
        case .logs: "Logs"
        }
    }

    var detail: String {
        switch self {
        case .chats: "Copies of your chats, so they open instantly"
        case .sentPhotos: "Full-size copies of photos you sent (up to 300 MB)"
        case .previews: "Small previews of pictures in chats (up to 64 MB)"
        case .roomsAndBoards: "The last copy of each room and board"
        case .creatures: "What draws each Fonso's creature"
        case .waiting: "Messages, photos, files, voice messages and shares not yet sent"
        case .logs: "The connection log and similar records"
        }
    }

    var aftermath: String? {
        switch self {
        case .chats: "Chats load again from paired computers when opened"
        case .sentPhotos: "The chat shows the computer's copy instead"
        case .previews: "They load again when shown"
        case .roomsAndBoards: "They load again when opened"
        case .creatures: "Loaded again from paired computers"
        case .waiting: "Never cleared here: they stay until they are sent or you delete them in their chat"
        case .logs: nil
        }
    }
}
