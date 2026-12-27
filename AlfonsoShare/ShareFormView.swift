import UIKit

/// Keeps the input controls alive while status, results and filtered rows change.
final class ShareFormView: UIView, UITextViewDelegate {
    let scroll = UIScrollView()
    private let picture: (String) -> UIImage?
    private let onPick: (String) -> Void
    private let onNote: (String) -> Void
    private let onSearch: (String) -> Void
    private let onDraft: (String) -> Void
    private var previews: [(card: PaperSurface, view: SharePreview)] = []
    private let note = ShareNoteTextView(emptyValue: String(localized: .AlfonsoShare.shareNote))
    private let draft = ShareNoteTextView(emptyValue: String(localized: .AlfonsoShare.shareText))
    private let placeholder = PaperText.label(String(localized: .AlfonsoShare.shareNote), color: .placeholderText)
    private var draftPlaceholder: UILabel?
    private lazy var noteCard = PaperSurface(style: .warm(radius: 18), content: note)
    private lazy var draftCard = PaperSurface(style: .warm(radius: 18), content: draft)
    private let progress = PaperText.label("", color: PaperPalette.inkSoft)
    private let tooLong = PaperText.label(String(localized: .AlfonsoShare.shareTooLong), color: PaperPalette.brick)
    private let attachmentError = PaperText.label("", color: PaperPalette.brick)
    private let restriction = PaperText.label("", color: PaperPalette.inkSoft)
    private let search = UITextField()
    private let searchContainer = UIView()
    private let searchIcon = ShareSearchIcon()
    private let agents = ShareTargetSection(String(localized: .AlfonsoShare.shareHeadingFonsos))
    private let rooms = ShareTargetSection(String(localized: .AlfonsoShare.shareHeadingRooms))
    private let empty = PaperText.label("", color: PaperPalette.inkSoft)
    private let unlistedTitle = PaperText.label(String(localized: .AlfonsoShare.shareOpenOnce))
    private let unlistedExplanation = PaperText.label(String(localized: .AlfonsoShare.shareOpenOnceWhy), color: PaperPalette.inkSoft)
    private let limit = PaperText.label(String(localized: .AlfonsoShare.shareTargetLimit(count: ShareSheetModel.targetLimit)), color: PaperPalette.inkSoft)
    private var rowCache: [String: ShareTargetRow] = [:]

    init(content: SharedContent, picture: @escaping (String) -> UIImage?, onPick: @escaping (String) -> Void,
         onNote: @escaping (String) -> Void, onSearch: @escaping (String) -> Void, onDraft: @escaping (String) -> Void) {
        self.picture = picture
        self.onPick = onPick
        self.onNote = onNote
        self.onSearch = onSearch
        self.onDraft = onDraft
        super.init(frame: .zero)
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        scroll.contentInsetAdjustmentBehavior = .always
        addSubview(scroll)
        buildPreviews(content)
        for field in [note, draft] {
            field.delegate = self
            field.backgroundColor = .clear
            field.textColor = PaperPalette.ink
            field.tintColor = PaperPalette.ink
            field.textContainer.lineFragmentPadding = 0
            field.textContainerInset = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
            field.isScrollEnabled = false
        }
        note.accessibilityIdentifier = "share-note"
        draft.textContainerInset.top = 14
        draft.textContainerInset.bottom = 14
        note.addSubview(placeholder)
        placeholder.isAccessibilityElement = false
        unlistedTitle.font = PaperText.font(16, weight: .semibold, design: .rounded)
        for label in [empty, unlistedTitle, unlistedExplanation, limit] { label.textAlignment = .center }
        searchContainer.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.7)
        searchContainer.addSubview(searchIcon)
        searchContainer.addSubview(search)
        search.placeholder = String(localized: .AlfonsoShare.shareSearch)
        search.accessibilityIdentifier = "share-search"
        search.textColor = PaperPalette.ink
        search.tintColor = PaperPalette.ink
        search.autocapitalizationType = .none
        search.autocorrectionType = .no
        search.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onSearch(self.search.text ?? "")
        }, for: .editingChanged)
        for view in [progress, noteCard, tooLong, attachmentError, restriction, draftCard,
                     unlistedTitle, unlistedExplanation, searchContainer, empty, agents, rooms, limit] {
            scroll.addSubview(view)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func buildPreviews(_ content: SharedContent) {
        func append(_ preview: SharePreview) {
            let card = PaperSurface(style: .warm(radius: 18), content: preview)
            scroll.addSubview(card)
            previews.append((card, preview))
        }
        if !content.photos.isEmpty || content.link != nil || content.text != nil || !content.includesFiles {
            let symbol = !content.photos.isEmpty ? "photo" : (content.link == nil ? "text.quote" : "link")
            let title: String
            if !content.photos.isEmpty { title = content.photoSummary }
            else if let namedTitle = content.title { title = namedTitle }
            else if let link = content.link { title = link.host() ?? link.absoluteString }
            else { title = content.text ?? "" }
            let detail = content.link.map { content.title == nil ? $0.absoluteString : ($0.host() ?? $0.absoluteString) }
            append(SharePreview(symbol: symbol, title: title, detail: detail))
        }
        for file in content.files {
            let size = ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file)
            append(SharePreview(symbol: "doc", title: "\(file.name) · \(size)", isFile: true))
        }
    }

    func apply(_ model: ShareSheetModel) {
        if note.text != model.note { note.text = model.note }
        if search.text != model.query { search.text = model.query }
        let draftText = model.refusedDraft ?? ""
        if draft.text != draftText { draft.text = draftText }
        placeholder.isHidden = !model.note.isEmpty
        progress.isHidden = !model.isSending
        if model.isSending { progress.text = model.sendingLine }
        noteCard.isHidden = model.refusedDraft != nil
        draftCard.isHidden = model.refusedDraft == nil
        tooLong.isHidden = noteCard.isHidden || !model.isTooLong
        attachmentError.text = model.attachmentError
        attachmentError.isHidden = noteCard.isHidden || attachmentError.text == nil
        restriction.text = model.roomRestriction
        restriction.isHidden = noteCard.isHidden || restriction.text == nil
        let unlisted = model.targets == nil
        unlistedTitle.isHidden = !unlisted
        unlistedExplanation.isHidden = !unlisted
        searchContainer.isHidden = unlisted
        let agentList = model.agents
        let roomList = model.rooms
        empty.isHidden = unlisted || !agentList.isEmpty || !roomList.isEmpty
        if !empty.isHidden {
            empty.text = model.query.isEmpty ? String(localized: .AlfonsoShare.shareNoFonsos)
                : String(localized: .AlfonsoShare.shareNoMatch(query: model.query))
        }
        limit.isHidden = unlisted || (agentList.isEmpty && roomList.isEmpty) || !model.isAtTargetLimit

        func row(id: String, title: String, detail: String?, agentID: String?) -> ShareTargetRow {
            let result = model.results[id]
            let picked = model.isPicked(id)
            let row: ShareTargetRow
            if let cached = rowCache[id] {
                row = cached
            } else {
                row = ShareTargetRow(title: title, image: agentID.flatMap(picture), room: agentID == nil)
                row.addAction(UIAction { [weak self] _ in self?.onPick(id) }, for: .touchUpInside)
                rowCache[id] = row
            }
            row.apply(.init(id: id, title: title, detail: model.resultLine(for: id) ?? detail, result: result,
                            picked: picked, canPick: model.canPick(id), dimmed: !picked && model.isAtTargetLimit))
            return row
        }
        agents.apply(agentList.map { agent in
            row(id: agent.id, title: agent.name, detail: model.namesComputers ? agent.computerName : nil, agentID: agent.agentId)
        })
        let channel = String(localized: .AlfonsoShare.roomChannel)
        rooms.apply(roomList.map { room in
            row(id: room.id, title: room.title, detail: model.namesComputers ? "\(channel) · \(room.computerName)" : channel, agentID: nil)
        })
        setNeedsLayout()
    }

    func setKeyboardInset(_ inset: CGFloat) {
        guard abs(scroll.contentInset.bottom - inset) > 0.5 else { return }
        scroll.contentInset.bottom = inset
        scroll.verticalScrollIndicatorInsets.bottom = inset
        if inset > 0 {
            let focused = [note, draft, search].first { $0.isFirstResponder }
            if let focused { scroll.scrollRectToVisible(focused.convert(focused.bounds, to: scroll), animated: false) }
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        if textView === note {
            placeholder.isHidden = textView.hasText
            onNote(textView.text)
        } else {
            onDraft(textView.text)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        let width = max(1, bounds.width - 32)
        let category = traitCollection.preferredContentSizeCategory
        let body = PaperText.font(.body, category: category)
        let bodyLineHeight = ceil(body.lineHeight + (body.pointSize < 25 ? 1 : 0))
        let subheadline = PaperText.font(.subheadline, category: category)
        let footnote = PaperText.font(.footnote, category: category)
        var y: CGFloat = 12

        func place(_ child: UIView, height: CGFloat, spacing: CGFloat = 18) {
            child.frame = CGRect(x: 16, y: y, width: width, height: height)
            y += height + spacing
        }

        func placeLabel(_ label: UILabel, font: UIFont, padding: CGFloat = 0, spacing: CGFloat = 18,
                        wholeLines: Bool = false) {
            guard !label.isHidden else { return }
            label.font = font
            var size = ShareLayout.textSize(label, width: width - 2 * padding)
            if wholeLines { size.height = ShareLayout.wholeLineHeight(size.height, font: font) }
            let x = label.textAlignment == .center ? (bounds.width - size.width) / 2 : 16 + padding
            label.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            y += size.height + spacing
        }

        for preview in previews { place(preview.card, height: preview.view.height(width: width, category: category)) }
        placeLabel(progress, font: PaperText.font(.callout, category: category))
        if !draftCard.isHidden {
            draft.font = body
            let fitted = draft.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height - 28
            place(draftCard, height: max(1, (fitted / body.lineHeight).rounded()) * bodyLineHeight + 28)
            layoutDraftPlaceholder(font: body, width: width - 28)
        } else {
            note.font = body
            placeholder.font = body
            let fitted = note.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height - 24
            let ideal = max(1, (fitted / body.lineHeight).rounded()) * bodyLineHeight + 24
            let maximum = bodyLineHeight * 6 + 24
            if note.isScrollEnabled != (ideal > maximum) { note.isScrollEnabled = ideal > maximum }
            place(noteCard, height: min(maximum, ideal), spacing: 6)
            let hints = [tooLong, attachmentError, restriction].filter { !$0.isHidden }
            for label in hints {
                placeLabel(label, font: footnote, padding: label === tooLong ? 4 : 0, spacing: 6, wholeLines: true)
            }
            y += 12
            let placeholderSize = ShareLayout.textSize(placeholder, width: width - 28)
            placeholder.frame = CGRect(x: 14, y: 12, width: placeholderSize.width, height: placeholderSize.height)
        }
        if !unlistedTitle.isHidden {
            y += 24
            placeLabel(unlistedTitle, font: unlistedTitle.font, spacing: 6)
            placeLabel(unlistedExplanation, font: subheadline, wholeLines: true)
        } else {
            search.font = body
            let height = bodyLineHeight + 20
            place(searchContainer, height: height)
            searchContainer.layer.cornerRadius = height / 2
            let scale = max(1, traitCollection.displayScale)
            let iconWidth = ((body.pointSize * 1.16 + 0.6) * scale).rounded() / scale
            searchIcon.apply(size: body.pointSize)
            searchIcon.frame = CGRect(x: 14, y: 10, width: iconWidth, height: height - 20)
            search.frame = CGRect(x: 22 + iconWidth, y: 10, width: width - 36 - iconWidth, height: height - 20)
            if !empty.isHidden {
                y += 12
                placeLabel(empty, font: subheadline)
            }
            for section in [agents, rooms] where !section.isHidden {
                place(section, height: section.height(width: width, category: category))
            }
            placeLabel(limit, font: footnote)
        }
        scroll.contentSize = CGSize(width: bounds.width, height: y - 18 + 12)
    }

    private func layoutDraftPlaceholder(font: UIFont, width: CGFloat) {
        guard !draft.hasText else { draftPlaceholder?.isHidden = true; return }
        let label: UILabel
        if let draftPlaceholder {
            label = draftPlaceholder
        } else {
            label = PaperText.label(String(localized: .AlfonsoShare.shareText), color: .placeholderText)
            label.isAccessibilityElement = false
            draft.addSubview(label)
            draftPlaceholder = label
        }
        label.isHidden = false
        label.font = font
        label.frame = CGRect(origin: CGPoint(x: 14, y: 14), size: ShareLayout.textSize(label, width: width))
    }
}

private final class ShareNoteTextView: UITextView {
    private let emptyValue: String

    init(emptyValue: String) {
        self.emptyValue = emptyValue
        super.init(frame: .zero, textContainer: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var accessibilityValue: String? {
        get { hasText ? text : emptyValue }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityFrame: CGRect {
        get {
            let drawnText = bounds.inset(by: textContainerInset)
            if let window, !window.bounds.intersects(convert(drawnText, to: window)) { return .null }
            return UIAccessibility.convertToScreenCoordinates(drawnText, in: self)
        }
        set { super.accessibilityFrame = newValue }
    }
}

private final class ShareSearchIcon: UIView {
    private let image = ShareLayout.icon("magnifyingglass", size: 17, weight: .regular, color: PaperPalette.inkSoft)
    private var symbolSize: CGFloat = 17

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        addSubview(image)
        image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isAccessibilityElement = true
        accessibilityLabel = String(localized: .AlfonsoShare.shareSearchIcon)
        accessibilityTraits = .image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func apply(size: CGFloat) {
        guard size != symbolSize else { return }
        symbolSize = size
        ShareLayout.setIcon(image, "magnifyingglass", size: size, weight: .regular)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        image.frame = bounds
    }

    override var accessibilityFrame: CGRect {
        get {
            let inset = symbolSize < 25 ? 0.667 : 1.667
            let ink = CGSize(width: symbolSize - inset, height: symbolSize - inset + 0.333)
            return UIAccessibility.convertToScreenCoordinates(
                CGRect(x: bounds.midX - ink.width / 2, y: bounds.midY - ink.height / 2,
                       width: ink.width, height: ink.height), in: self)
        }
        set { super.accessibilityFrame = newValue }
    }
}

private final class ShareTargetSection: UIView {
    private let title: String
    private let header: PaperSectionHeader
    private let card = PaperSurface(style: .warm(radius: 18))
    private var rows: [ShareTargetRow] = []

    init(_ title: String) {
        self.title = title
        header = PaperSectionHeader(title)
        super.init(frame: .zero)
        isHidden = true
        addSubview(header)
        addSubview(card)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func apply(_ newRows: [ShareTargetRow]) {
        guard rows != newRows else { return }
        let next = Set(newRows.map(ObjectIdentifier.init))
        for row in rows where !next.contains(ObjectIdentifier(row)) { row.removeFromSuperview() }
        rows = newRows
        isHidden = rows.isEmpty
        card.content.accessibilityElements = rows
        setNeedsLayout()
    }

    func height(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        PaperSectionHeader.height(for: title, width: width - 4, category: category) + 8
            + rows.reduce(0) { $0 + $1.height(width: width, category: category) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let width = bounds.width
        let size = PaperSectionHeader.size(for: title, width: width - 4, category: category)
        header.frame = CGRect(x: 4, y: 0, width: ShareLayout.textSize(header, width: width - 4).width, height: size.height)
        card.frame = CGRect(x: 0, y: size.height + 8, width: width, height: bounds.height - size.height - 8)
        var y: CGFloat = 0
        for row in rows {
            let height = row.height(width: width, category: category)
            row.frame = CGRect(x: 0, y: y, width: width, height: height)
            if row.superview == nil { card.content.addSubview(row) }
            y += height
        }
    }
}
