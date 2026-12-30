import UIKit

final class StoragePage: MenuScrollPage {
    private struct Sizes: Equatable {
        var counts: [StorageRow: Int64] = [:]
        var withoutRow: Int64?
        var isClearing = false

        var total: Int64? {
            guard counts.count == StorageRow.allCases.count, let withoutRow else { return nil }
            return counts.values.reduce(withoutRow, +)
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
        setBar(String(localized: .Storage.setStorage))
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
            self?.sizes.withoutRow = await Task.detached { usage.bytesWithoutRow() }.value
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
            title: String(localized: .Storage.storeAskAll),
            message: String(localized: .Storage.storeAskAllText),
            confirmTitle: String(localized: .Storage.storeClearAll))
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
            .text(String(localized: .Storage.storeKept), body, PaperPalette.inkSoft, width: inner, bodyLeading: true),
        ], gap: 4).inset(x: inset, top: 16, bottom: 15, width: width).card(.warm(radius: 18))

        let rows = StorageRow.allCases.enumerated().map { index, row in
            storageRow(row, width: inner, category: category, separated: index > 0)
                .inset(x: inset, width: width)
        }
        let clearAll = MenuBox.capsule(String(localized: .Storage.storeClearAll), font: button, width: width, destructive: true,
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
            let clear = MenuBox.capsule(String(localized: .Storage.storeClear), font: button, width: width, compact: true,
                                         destructive: true, enabled: !sizes.isClearing) { [weak self] in
                self?.clear([row])
            }
            content.append(MenuBox(size: clear.size) {
                let view = clear.make()
                view.accessibilityLabel = row.clearLabel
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
        bytes.map(StorageUsage.format) ?? String(localized: .Storage.storeCounting)
    }
}

private extension StorageRow {
    var title: String {
        switch self {
        case .chats: String(localized: .Storage.storeChats)
        case .sentPhotos: String(localized: .Storage.storeSentPhotos)
        case .previews: String(localized: .Storage.storePreviews)
        case .roomsAndBoards: String(localized: .Storage.storeRooms)
        case .creatures: String(localized: .Storage.storeCreatures)
        case .waiting: String(localized: .Storage.storeWaiting)
        case .logs: String(localized: .Storage.storeLogs)
        }
    }

    /// What VoiceOver calls the row's button. Waiting to send has none.
    var clearLabel: String? {
        switch self {
        case .chats: String(localized: .Storage.storeChatsClear)
        case .sentPhotos: String(localized: .Storage.storeSentPhotosClear)
        case .previews: String(localized: .Storage.storePreviewsClear)
        case .roomsAndBoards: String(localized: .Storage.storeRoomsClear)
        case .creatures: String(localized: .Storage.storeCreaturesClear)
        case .waiting: nil
        case .logs: String(localized: .Storage.storeLogsClear)
        }
    }

    var detail: String {
        switch self {
        case .chats: String(localized: .Storage.storeChatsDetail)
        case .sentPhotos: String(localized: .Storage.storeSentPhotosDetail)
        case .previews: String(localized: .Storage.storePreviewsDetail)
        case .roomsAndBoards: String(localized: .Storage.storeRoomsDetail)
        case .creatures: String(localized: .Storage.storeCreaturesDetail)
        case .waiting: String(localized: .Storage.storeWaitingDetail)
        case .logs: String(localized: .Storage.storeLogsText)
        }
    }

    var aftermath: String? {
        switch self {
        case .chats: String(localized: .Storage.storeChatsAfter)
        case .sentPhotos: String(localized: .Storage.storeSentPhotosAfter)
        case .previews: String(localized: .Storage.storePreviewsAfter)
        case .roomsAndBoards: String(localized: .Storage.storeRoomsAfter)
        case .creatures: String(localized: .Storage.storeCreaturesAfter)
        case .waiting: String(localized: .Storage.storeWaitingAfter)
        case .logs: nil
        }
    }
}
