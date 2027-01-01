import Observation
import UIKit

/// Words the review screens share.
enum ReviewNotesPresentation {
    static func label(for mark: ReviewMark, status: String? = nil) -> String {
        var parts = [String(localized: .Reviews.noteSays(number: mark.number)), mark.kind.title]
        if let status { parts.append(status) }
        else if mark.isDraft { parts.append(String(localized: .Reviews.noteNew)) } else if !mark.isOpen { parts.append(String(localized: .Reviews.noteClosed)) }
        if mark.isOutdated { parts.append(String(localized: .Reviews.noteElsewhere)) }
        return parts.joined(separator: ", ")
    }

    /// Who wrote a note or reply: "You", or the agent by name.
    static func author(_ author: ReviewAuthor, agentName: String?) -> String {
        author.kind == "user" ? String(localized: .Reviews.talkYou) : agentName ?? String(localized: .Reviews.theFonso)
    }

    /// Waiting edits count by kind; the open count still describes sent notes.
    static func barTitle(drafts: Int, replies: Int, marks: Int, open: Int, unplaced: Int, total: Int) -> String {
        let openNotes = String(localized: .Reviews.notesOpen(count: open))
        let changed = unplaced > 0 ? " · " + String(localized: .Reviews.notesOnChangedText(count: unplaced)) : ""
        if let unsent = waiting(drafts: drafts, replies: replies, marks: marks) {
            return unsent + (open > 0 ? " · " + openNotes + changed : "")
        }
        if open == 0 { return String(localized: .Reviews.noteCount(count: total)) }
        if unplaced > 0 { return openNotes + changed }
        return String(localized: .Reviews.notesOpenCount(count: open))
    }

    /// The notes, replies and marks that aren't sent yet, or nil when all are.
    /// One kind has a sentence of its own; several are listed.
    private static func waiting(drafts: Int, replies: Int, marks: Int) -> String? {
        switch (drafts > 0, replies > 0, marks > 0) {
        case (false, false, false): return nil
        case (true, false, false): return String(localized: .Reviews.noteWaits(count: drafts))
        case (false, true, false): return String(localized: .Reviews.repliesWait(count: replies))
        case (false, false, true): return String(localized: .Reviews.marksWait(count: marks))
        default:
            var kinds: [String] = []
            if drafts > 0 { kinds.append(String(localized: .Reviews.noteCount(count: drafts))) }
            if replies > 0 { kinds.append(String(localized: .Reviews.replyCount(count: replies))) }
            if marks > 0 { kinds.append(String(localized: .Reviews.markCount(count: marks))) }
            let list = kinds.count == 2
                ? String(localized: .Reviews.listTwo(first: kinds[0], second: kinds[1]))
                : String(localized: .Reviews.listThree(first: kinds[0], second: kinds[1], third: kinds[2]))
            return String(localized: .Reviews.notesNotSent(what: list))
        }
    }

    /// `agentName` is nil for a Fonso whose name isn't known.
    static func sendTitle(agentName: String?) -> String { String(localized: .Reviews.notesSendTo(name: agentName)) }

    /// How the answers and marks made in a thread leave the phone.
    static func threadHint(agentName: String?, goesWithAnswer: Bool) -> String {
        String(localized: goesWithAnswer ? .Reviews.noteGoesWithAnswer(name: agentName) : .Reviews.noteGoesAlong(name: agentName))
    }

    static func state(_ state: ReviewNoteState) -> String {
        switch state {
        case .open: String(localized: .Reviews.markOpen)
        case .done: String(localized: .Reviews.markDone)
        case .wontFix: String(localized: .Reviews.markWontFix)
        }
    }

    /// The line at the top of a sent note's thread: its state and how many
    /// answers it has. An answer still on this phone says so itself and isn't
    /// counted.
    static func threadStatus(_ note: ReviewNote) -> String {
        let answers = note.replies.count
        guard answers > 0 else { return state(note.state) }
        return state(note.state) + " · " + String(localized: .Reviews.notesAnswers(count: answers))
    }

    static func noteStatus(_ note: ReviewNote, waiting: ReviewNoteState?, draftedReplies: Int) -> String {
        var parts = [state(waiting ?? note.state)]
        if waiting != nil { parts.append(String(localized: .Reviews.markWaits)) }
        let total = note.replies.count + draftedReplies
        if total > 0 { parts.append(String(localized: .Reviews.replyCount(count: total))) }
        if draftedReplies > 0 { parts.append(String(localized: .Reviews.repliesNotSent(count: draftedReplies))) }
        return parts.joined(separator: " · ")
    }

    /// A quote shortened for a row: its first 160 characters.
    static func shortQuote(_ quote: String) -> String {
        let flat = quote.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 160 ? String(flat.prefix(159)) + "…" : flat
    }
}

/// The notes written on the document in reading order: the drafts, the sent
/// notes, then those whose passage isn't in the version shown.
final class ReviewNotesList: ReviewSheetController {
    let model: ReviewReaderModel
    private let openMark: (ReviewMark) -> Void
    private let close: () -> Void
    private let creature: (String) -> UIImage?
    private var input: Input?

    private struct Input: Equatable {
        let marks: [ReviewMark]
        let edits: ReviewThreadEdits
        let issue: ReviewDraftIssue?
        let creature: UIImage?
    }

    init(model: ReviewReaderModel, openMark: @escaping (ReviewMark) -> Void, close: @escaping () -> Void,
         creature: @escaping (String) -> UIImage? = { AgentCreatureDirectory.creature(of: $0) }) {
        self.model = model
        self.creature = creature
        self.openMark = openMark
        self.close = close
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        rows.rowInsets = UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        rows.paragraphSpacing = 12
        setBar(title: String(localized: .Reviews.notesTitle), trailing: .init(title: String(localized: .Reviews.sheetDone), style: .init(kind: .primary), perform: close))
        refresh()
    }

    private func refresh() {
        let current = withObservationTracking {
            Input(marks: model.listMarks, edits: model.threadEdits, issue: model.itemIssue,
                  creature: creature(model.target.agentID))
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        guard input != current else { return }
        input = current
        let placed = current.marks.filter { !$0.isOutdated }
        let drafts = placed.filter(\.isDraft)
        let sent = placed.filter { !$0.isDraft }
        let gone = current.marks.filter(\.isOutdated)
        var content: [ReviewRow] = []
        if !drafts.isEmpty { content += [section(String(localized: .Reviews.noteNotSent))] + drafts.map(row) }
        if !sent.isEmpty { content += [sentHeading(current.creature)] + sent.map(row) }
        if !gone.isEmpty { content += [section(String(localized: .Reviews.notesElsewhere))] + gone.map(row) }
        rows.install(content)
    }

    private func sentHeading(_ creature: UIImage?) -> ReviewRow {
        let title = AgentNameLine.write { names in
            String(localized: .Reviews.notesSentTo(name: model.target.agentName.map { names.mark($0, as: model.target.agentID) }))
        }
        guard let creature else { return section(title.text) }
        return .label(title, font: { PaperSectionHeader.font($0, scales: true) },
                      side: { InlineCreature.scaled(InlineCreature.side, .caption1, $0) }, color: PaperPalette.inkSoft,
                      tracking: PaperSectionHeader.tracking, header: true, creature: creature)
    }

    private func section(_ title: String) -> ReviewRow {
        ReviewRow { width, category in
            PaperSectionHeader.height(for: title, width: width, category: category, scales: true)
        } make: { width, category in
            let label = PaperSectionHeader(title, scales: true)
            label.frame.size = PaperSectionHeader.size(for: title, width: width, category: category, scales: true)
            label.accessibilityTraits.insert(.header)
            return label
        }
    }

    private func row(_ mark: ReviewMark) -> ReviewRow {
        let open = openMark
        var labels: [ReviewRow] = [.label(mark.kind.title, font: reviewMetaFont, color: PaperPalette.inkSoft)]
        if !mark.text.isEmpty { labels.append(.label(mark.text, font: .systemFont(ofSize: 16), lines: 3)) }
        if let quote = mark.quote {
            labels.append(.label(ReviewNotesPresentation.shortQuote(quote), font: .systemFont(ofSize: 14),
                                 color: PaperPalette.inkSoft, lines: 2))
        }
        var status: String?
        switch mark.source {
        case let .sent(note):
            let waiting = model.waitingMark(on: note.id)
            let replyCount = model.threadEdits.replies.filter { $0.note == note.id }.count
            let line = ReviewNotesPresentation.noteStatus(note, waiting: waiting, draftedReplies: replyCount)
            if waiting != nil || replyCount > 0 { status = line }
            labels.append(.label(line, font: reviewMetaFont, color: waiting == nil && note.state == .open ? PaperPalette.amber : PaperPalette.inkFaint))
        case let .draft(draft):
            if let issue = model.issue(for: .note(draft.clientNoteId)) {
                labels.append(.label(issue, font: reviewMetaFont, color: PaperPalette.brick))
                status = issue
            }
        }
        let accessibilityLabel = ReviewNotesPresentation.label(for: mark, status: status)
        let words = ReviewRow.column(labels, spacing: 3)
        return ReviewRow { width, category in
            32 + max(22, words.measure(width - 64, category))
        } make: { width, category in
            let height = 32 + max(22, words.measure(width - 64, category))
            let button = ReviewControl(label: accessibilityLabel) { open(mark) }
            button.frame.size = CGSize(width: width, height: height)
            let card = ReviewCard(radius: 18, border: 0.75)
            card.frame = button.bounds
            card.isUserInteractionEnabled = false
            button.addSubview(card)
            let dot = ReviewNoteDot(mark: mark, size: 22, row: true, action: {})
            dot.frame = CGRect(x: 16, y: 16, width: 22, height: 22)
            card.addSubview(dot)
            let body = words.make(width - 64, category)
            body.frame = CGRect(x: 48, y: 16, width: width - 64, height: height - 32)
            card.addSubview(body)
            return button
        }
    }
}

/// The reader's floating note count, send control and in-progress states.
final class ReviewNotesBar: UIView {
    private let list: ReviewControl
    private let trailing: UIView?
    private let title: UILabel
    private let trailingTitle: UILabel?
    private let symbol = UIImageView(image: UIImage(systemName: "text.bubble", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)))
    private let card = ReviewCard(radius: 21, border: 0.75)

    init(model: ReviewReaderModel, marks: [ReviewMark], sending: ReviewReaderModel.Sending, openList: @escaping () -> Void) {
        let drafts = marks.filter(\.isDraft).count
        let open = marks.filter { !$0.isDraft && $0.isOpen }.count
        let unplaced = marks.filter { !$0.isDraft && $0.isOpen && $0.isOutdated }.count
        let count = ReviewNotesPresentation.barTitle(drafts: drafts, replies: model.threadEdits.replies.count,
            marks: model.threadEdits.states.count, open: open, unplaced: unplaced, total: marks.count)
        let label: String
        if case let .refused(sentence) = sending { label = sentence } else { label = count }
        list = ReviewControl(label: label, action: openList)
        title = PaperText.label(label, color: label == count ? PaperPalette.ink : PaperPalette.brick)
        title.numberOfLines = 0
        title.isAccessibilityElement = false

        switch sending {
        case .sending:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            trailing = spinner
            trailingTitle = nil
        case .waiting, .uncertain:
            let status = String(localized: sending == .waiting ? .Reviews.journeyStepWaitsAway(a: model.computerName) : .Reviews.notesSendingAgain)
            let text = PaperText.label(status, color: PaperPalette.inkSoft)
            text.font = reviewMetaFont
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.transform = CGAffineTransform(scaleX: 0.60, y: 0.60)
            spinner.startAnimating()
            let group = UIStackView(arrangedSubviews: [spinner, text])
            group.spacing = 6
            trailing = group
            trailingTitle = nil
        case .refused, .idle where model.hasDrafts:
            let send = sending == .idle || model.itemIssue != nil
            let label = send ? ReviewNotesPresentation.sendTitle(agentName: model.target.agentName) : String(localized: .Reviews.notesEditRefused)
            trailing = ReviewControl(label: label) {
                if send { Task { await model.send() } }
                else { model.editRefused() }
            }
            let text = PaperText.label(label, color: send ? .white : PaperPalette.brick)
            text.numberOfLines = 0
            text.isAccessibilityElement = false
            text.textAlignment = .center
            trailingTitle = text
            if send { trailing?.backgroundColor = PaperPalette.amber }
        case .idle:
            trailing = nil
            trailingTitle = nil
        }
        super.init(frame: .zero)
        card.layer.shadowOpacity = 0.08
        card.layer.shadowRadius = 10
        card.layer.shadowOffset = CGSize(width: 0, height: 3)
        card.isUserInteractionEnabled = false
        addSubview(card)
        addSubview(list)
        list.addSubview(title)
        list.addSubview(symbol)
        symbol.tintColor = PaperPalette.ink
        if let trailing { addSubview(trailing) }
        if let trailingTitle { trailing?.addSubview(trailingTitle) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func height(at width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let sizes = measure(width: width, category: category)
        let minimum: CGFloat = trailing?.backgroundColor != nil ? 52 : 40
        return max(minimum, max(sizes.title.height, sizes.trailing.height) + (trailing?.backgroundColor != nil ? 20 : 16))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card.frame = bounds
        card.layer.cornerRadius = bounds.height / 2
        let sizes = measure(width: bounds.width, category: traitCollection.preferredContentSizeCategory)
        if let trailing {
            let size = sizes.trailing
            trailing.frame = CGRect(x: bounds.width - 16 - size.width, y: (bounds.height - size.height) / 2,
                                    width: size.width, height: size.height)
            trailing.layer.cornerRadius = size.height / 2
            if let trailingTitle {
                let inset: CGFloat = trailing.backgroundColor != nil ? 14 : 0
                trailingTitle.frame = trailing.bounds.insetBy(dx: inset, dy: 0)
            }
        }
        list.frame = CGRect(x: 16, y: 0, width: sizes.title.width + 26, height: bounds.height)
        list.accessibilityContentFrame = CGRect(x: 2, y: (bounds.height - sizes.title.height) / 2,
                                                width: sizes.title.width + 24, height: sizes.title.height)
        symbol.frame = CGRect(x: 0, y: (bounds.height - 18) / 2, width: 20, height: 18)
        symbol.contentMode = .scaleAspectFit
        title.frame = CGRect(x: 26, y: (bounds.height - sizes.title.height) / 2,
                             width: sizes.title.width, height: sizes.title.height)
    }

    private func measure(width: CGFloat, category: UIContentSizeCategory) -> (title: CGSize, trailing: CGSize) {
        let available = max(1, width - 32)
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold),
                                                                        compatibleWith: traits)
        title.font = font
        var action = CGSize.zero
        if let trailingTitle {
            trailingTitle.font = font
            let fill = trailing?.backgroundColor != nil
            let padding: CGFloat = fill ? 28 : 0
            let measured = trailingTitle.sizeThatFits(CGSize(width: max(1, floor(available * 0.55) - padding), height: .greatestFiniteMagnitude))
            action = CGSize(width: ceil(measured.width) + padding, height: ceil(measured.height) + (fill ? 12 : 0))
        } else if let trailing {
            action = trailing.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        }
        let textWidth = min(ceil(title.intrinsicContentSize.width), max(1, available - 26 - (trailing == nil ? 0 : action.width + 14)))
        let height = ceil(title.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
        return (CGSize(width: textWidth, height: height), action)
    }
}

/// Keeps editors mounted while their labels, help and errors change around them.
class ReviewFormSheetController: ReviewSheetController {
    let form = UIScrollView()
    let fields = UIView()
    private let keyboardEdge = KeyboardEdge()
    var spacing: CGFloat = 16
    var padding: CGFloat = 20
    override var readingView: UIView { form }
    private var items: [ReviewRow] = []
    private var elements: [UIView] = []
    private var layoutKey: LayoutKey?

    private struct LayoutKey: Equatable {
        let width: CGFloat
        let category: UIContentSizeCategory
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        rows.isHidden = true
        form.contentInsetAdjustmentBehavior = .never
        form.keyboardDismissMode = .interactive
        view.addSubview(form)
        form.addSubview(fields)
        keyboardEdge.follow(in: view)
    }

    func setFields(_ items: [ReviewRow]) {
        self.items = items
        layoutKey = nil
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        form.frame = rows.frame
        form.contentInset.bottom = max(view.safeAreaInsets.bottom, view.bounds.maxY - keyboardEdge.top)
        form.verticalScrollIndicatorInsets.bottom = form.contentInset.bottom
        let key = LayoutKey(width: max(1, form.bounds.width - 2 * padding), category: view.traitCollection.preferredContentSizeCategory)
        if layoutKey != key {
            layoutKey = key
            let new = items.map { $0.make(key.width, key.category) }
            let kept = Set(new.map(ObjectIdentifier.init))
            for item in elements where !kept.contains(ObjectIdentifier(item)) { item.removeFromSuperview() }
            elements = new
            for item in elements where item.superview == nil { fields.addSubview(item) }
            fields.accessibilityElements = elements
        }
        var y = padding
        for (index, item) in elements.enumerated() {
            let height = items[index].measure(key.width, key.category)
            let width = item is UILabel ? item.frame.width : key.width
            item.frame = CGRect(x: padding, y: y, width: width, height: height)
            y += height + spacing
        }
        fields.frame = CGRect(x: 0, y: 0, width: form.bounds.width, height: y - spacing + padding)
        form.contentSize = fields.bounds.size
    }
}

extension ReviewRow {
    static func existing(_ view: UIView, height: @escaping (CGFloat, UIContentSizeCategory) -> CGFloat) -> Self {
        Self(measure: height) { _, _ in view }
    }
}

/// The editor saves each change, even if the reader dismisses the sheet without pressing Done.
final class ReviewNoteComposer: ReviewFormSheetController {
    let model: ReviewReaderModel
    private var draft: ReviewNoteDraft
    private let close: () -> Void
    private var problem: String?
    private let editor: MentionTextBoxView
    private let replacement: ReviewPlainField
    private let editorCard = ReviewNoteFieldCard(radius: 12, border: 0.75)
    private let replacementCard = ReviewCard(radius: 12, border: 0.75)
    private lazy var noteVoice = makeVoiceInput(for: editor.editor, replacement: false)
    private lazy var replacementVoice = makeVoiceInput(for: replacement, replacement: true)
    private lazy var editorRow = VoiceInputEditorRow(editor: editor, voice: noteVoice) { [editor] width in
        editor.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }
    private lazy var replacementRow = VoiceInputEditorRow(editor: replacement, voice: replacementVoice) { [replacement] width in
        replacement.height(width)
    }

    init(model: ReviewReaderModel, draft: ReviewNoteDraft, close: @escaping () -> Void,
         mentionSource: MentionSuggestionSource? = nil) {
        self.model = model
        self.draft = draft
        self.close = close
        editor = MentionTextBoxView(placeholder: Self.textPlaceholder(draft.kind), text: draft.text ?? "",
                                    font: .systemFont(ofSize: 17), lines: 3...12, accessibilityIdentifier: "review-note-field",
                                    source: mentionSource)
        replacement = ReviewPlainField(String(localized: .Reviews.noteNewWording), text: draft.replacement ?? "", font: .systemFont(ofSize: 17), lines: 3...12)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(title: String(localized: .Reviews.noteTitle), leading: .init(title: String(localized: .Reviews.noteDiscard), style: .init(kind: .danger)) { [weak self] in
            guard let self else { return }
            try? model.discard(draft)
            close()
        }, trailing: .init(title: String(localized: .Reviews.sheetDone), style: .init(kind: .primary)) { [weak self] in self?.finish() })
        editorCard.addSubview(editorRow)
        replacementCard.addSubview(replacementRow)
        editor.onHeightChange = { [weak self] in self?.view.setNeedsLayout() }
        editor.onChange = { [weak self] text in self?.editWords(text, replacement: false) }
        replacement.onChange = { [weak self] text in self?.editWords(text, replacement: true) }
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        focus()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        try? model.finishSaving()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        editorRow.frame = editorCard.bounds.insetBy(dx: 12, dy: 12)
        replacementRow.frame = replacementCard.bounds.insetBy(dx: 12, dy: 12)
        if editor.editor.isFirstResponder {
            fields.bringSubviewToFront(editorCard)
            placeMentionSuggestions()
        }
    }

    private func makeVoiceInput(for field: UITextView, replacement: Bool) -> VoiceInputButton {
        let voice = VoiceInputButton(field: field, transport: model.voiceTransport, agentID: model.target.agentID)
        voice.visibleWords = { [weak self] in [self?.draft.anchor?.file?.exact].compactMap { $0 } }
        voice.onTextInserted = { [weak self] session in
            guard let self else { return }
            model.keepVoiceSession(session, noteID: draft.clientNoteId, replacement: replacement)
        }
        voice.onVisibilityChange = { [weak self] in self?.view.setNeedsLayout() }
        return voice
    }

    private func editWords(_ text: String, replacement: Bool) {
        (replacement ? replacementVoice : noteVoice).fieldDidChange()
        if replacement { draft.replacement = text }
        else { draft.text = text }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.clearVoiceSession(noteID: draft.clientNoteId, replacement: replacement)
        }
        save()
        view.setNeedsLayout()
    }

    private func placeMentionSuggestions() {
        editor.layoutIfNeeded()
        let picker = editor.suggestions
        guard !picker.isHidden, picker.bounds.height > 0 else { return }
        let viewport = form.bounds.inset(by: form.adjustedContentInset)
        let field = editor.convert(editor.bounds, to: form)
        let gap = MentionTextBoxView.listGap
        let above = field.minY - gap - picker.bounds.height
        let below = field.maxY + gap
        let y: CGFloat
        if above >= viewport.minY { y = above }
        else if below + picker.bounds.height <= viewport.maxY { y = below }
        else { y = max(viewport.minY, viewport.maxY - picker.bounds.height) }
        picker.frame.origin.y = y - field.minY
        // A picker that opens below the last input remains in the form's hit area.
        let bottom = picker.convert(picker.bounds, to: fields).maxY
        if bottom > fields.bounds.height {
            fields.frame.size.height = bottom
            form.contentSize = fields.bounds.size
        }
    }

    private func render() {
        noteVoice.setCanSend(model.canWrite)
        replacementVoice.setCanSend(model.canWrite && draft.kind == .change)
        var content: [ReviewRow] = []
        if let quote = draft.anchor?.file?.exact { content.append(quoted(quote)) }
        let kinds = ReviewNoteKind.written
        let choices = PaperChipGroup(label: String(localized: .Reviews.noteKind), chips: kinds.map { kind in
            PaperChip(kind.title, selected: kind == draft.kind) { [weak self] in self?.choose(kind) }
        })
        content.append(.existing(choices) { width, category in
            PaperChipGroup.height(titles: kinds.map(\.title), width: width, category: category)
        })
        let heading = PaperText.font(12, weight: .semibold, design: .rounded, monoDigits: true)
        if draft.kind == .change {
            content.append(.label(String(localized: .Reviews.noteReplaceHeading), font: heading, color: PaperPalette.inkSoft))
            content.append(.existing(replacementCard) { [replacementRow] width, _ in
                replacementRow.sizeThatFits(CGSize(width: width - 24, height: .greatestFiniteMagnitude)).height + 24
            })
            content.append(.label(String(localized: .Reviews.noteWordingHint), font: reviewMetaFont, color: PaperPalette.inkSoft))
            content.append(.label(String(localized: .Reviews.noteWhy), font: heading, color: PaperPalette.inkSoft))
        }
        content.append(.existing(editorCard) { [editorRow] width, _ in
            editorRow.sizeThatFits(CGSize(width: width - 24, height: .greatestFiniteMagnitude)).height + 24
        })
        if let problem { content.append(.label(problem, font: reviewMetaFont, color: PaperPalette.brick)) }
        if let issue = model.issue(for: .note(draft.clientNoteId)) {
            content.append(.label(issue, font: reviewMetaFont, color: PaperPalette.brick))
        }
        setFields(content)
    }

    private func choose(_ kind: ReviewNoteKind) {
        guard kind != draft.kind else { return }
        draft.kind = kind
        // A suggested change starts from the passage as it reads now.
        if kind == .change, draft.replacement == nil {
            draft.replacement = draft.anchor?.file?.exact
            replacement.text = draft.replacement ?? ""
            replacement.refreshPlaceholder()
        }
        let placeholder = Self.textPlaceholder(kind)
        editor.editor.placeholder = placeholder
        editor.editor.accessibilityLabel = placeholder
        editor.editor.refreshPlaceholder()
        save()
        render()
        view.layoutIfNeeded()
        focus()
    }

    private func focus() {
        if draft.kind == .change { replacement.becomeFirstResponder() }
        else { editor.editor.becomeFirstResponder() }
    }

    private func finish() {
        let empty = (draft.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if empty, draft.kind != .change { try? model.discard(draft) }
        else if problem == nil {
            // The last letters may still be on their way to disk. If they can't
            // be saved, say so before the sheet closes.
            do { try model.finishSaving() } catch { return showProblem(Self.notSaved) }
        }
        close()
    }

    static func textPlaceholder(_ kind: ReviewNoteKind) -> String {
        switch kind {
        case .question: String(localized: .Reviews.noteHintQuestion)
        case .change: String(localized: .Reviews.noteHintChange)
        case .comment, .finding: String(localized: .Reviews.noteHint)
        }
    }

    private static let notSaved = String(localized: .Reviews.notesNotSavedYet)

    private func save() {
        let issue = model.issue(for: .note(draft.clientNoteId))
        do {
            try model.save(draft) { [weak self] saved in self?.showProblem(saved ? nil : Self.notSaved) }
        } catch { showProblem(Self.notSaved) }
        if issue != model.issue(for: .note(draft.clientNoteId)) { render() }
    }

    private func showProblem(_ problem: String?) {
        guard self.problem != problem else { return }
        self.problem = problem
        render()
    }
}

@MainActor
private func quoted(_ quote: String) -> ReviewRow {
    .label(ReviewNotesPresentation.shortQuote(quote), font: .systemFont(ofSize: 15), color: PaperPalette.inkSoft)
        .inset(UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        .card(fill: PaperPalette.amberWash, radius: 12)
}

private final class ReviewNoteFieldCard: ReviewCard {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        // The shared mention picker opens above its editor, outside the card.
        return subviews.contains { $0.point(inside: $0.convert(point, from: self), with: event) }
    }
}

final class ReviewPlainField: UITextView, UITextViewDelegate {
    private let hint = UILabel()
    private let face: UIFont
    private let lines: ClosedRange<Int>
    var onChange: ((String) -> Void)?
    var onEndEditing: (() -> Void)?
    var canCancelEditing = false

    init(_ placeholder: String, text: String, font: UIFont, lines: ClosedRange<Int>) {
        face = font
        self.lines = lines
        super.init(frame: .zero, textContainer: nil)
        self.font = font
        self.text = text
        textColor = PaperPalette.ink
        tintColor = PaperPalette.ink
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        backgroundColor = .clear
        hint.text = placeholder
        hint.font = font
        hint.textColor = .placeholderText
        hint.isAccessibilityElement = false
        addSubview(hint)
        delegate = self
        refreshPlaceholder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var accessibilityLabel: String? { get { nil } set { } }
    override var accessibilityValue: String? { get { text.isEmpty ? hint.text : text } set { } }

    func height(_ width: CGFloat) -> CGFloat {
        max(ceil(face.lineHeight * CGFloat(lines.lowerBound)),
            min(ceil(face.lineHeight * CGFloat(lines.upperBound)), PaperText.size(text, font: face, width: width).height))
    }

    func refreshPlaceholder() { hint.isHidden = !text.isEmpty }
    func textViewDidChange(_ textView: UITextView) { refreshPlaceholder(); onChange?(text) }
    func textViewDidEndEditing(_ textView: UITextView) { onEndEditing?() }

    override var keyCommands: [UIKeyCommand]? {
        guard canCancelEditing else { return super.keyCommands }
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelEditing))
        escape.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [escape]
    }

    @objc private func cancelEditing() { resignFirstResponder() }

    override func layoutSubviews() {
        super.layoutSubviews()
        hint.frame = CGRect(x: 0, y: 0, width: bounds.width, height: ceil(face.lineHeight))
        isScrollEnabled = PaperText.size(text, font: face, width: bounds.width).height > bounds.height + 0.5
    }
}

/// A sent note and its replies, with the original passage link and its open/done control.
final class ReviewNoteThread: ReviewFormSheetController {
    let model: ReviewReaderModel
    private let noteID: String
    private let close: () -> Void
    private let showOrigin: ((ReviewNoteOrigin) -> Void)?
    private let creature: (String) -> UIImage?
    private let answer = ReviewPlainField(String(localized: .Reviews.noteAnswer), text: "", font: .systemFont(ofSize: 16), lines: 1...6)
    private lazy var voiceInput = VoiceInputButton(field: answer, transport: model.voiceTransport, agentID: model.target.agentID)
    private var composer: ReviewAnswerView?
    private var input: Input?
    private var answerEdit: (draft: ReviewReplyDraft, previous: String)?

    private struct Input: Equatable {
        let note: ReviewNote?
        let history: ReviewHistory?
        let problem: String?
        let replies: [ReviewReplyDraft]
        let mark: ReviewNoteState?
        let issue: ReviewDraftIssue?
        let canEdit: Bool
        let isLive: Bool
        let creature: UIImage?
    }

    init(model: ReviewReaderModel, noteID: String, close: @escaping () -> Void,
         showOrigin: ((ReviewNoteOrigin) -> Void)? = nil,
         creature: @escaping (String) -> UIImage? = { AgentCreatureDirectory.creature(of: $0) }) {
        self.model = model
        self.creature = creature
        self.noteID = noteID
        self.close = close
        self.showOrigin = showOrigin
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        spacing = 14
        answer.onChange = { [weak self] _ in self?.refreshAnswerButton(); self?.view.setNeedsLayout() }
        answer.onEndEditing = { [weak self] in self?.finishEdit() }
        voiceInput.onVisibilityChange = { [weak self] in self?.view.setNeedsLayout() }
        // The quoted text and what the Fonso has written. The person's own words stay out.
        voiceInput.visibleWords = { [weak self] in
            guard let self, let note = model.threadNote(noteID) else { return [] }
            return [note.anchor?.file?.exact].compactMap { $0 } + note.replies.filter { $0.author.kind != "user" }.map(\.text)
        }
        refresh()
    }

    private func refresh() {
        let next = withObservationTracking {
            Input(note: model.threadNote(noteID), history: model.history, problem: model.actionProblem,
                  replies: model.threadEdits.replies.filter { $0.note == noteID }, mark: model.waitingMark(on: noteID),
                  issue: model.itemIssue, canEdit: model.canEditThreads,
                  isLive: model.review?.notes.contains { $0.id == noteID } ?? false,
                  creature: creature(model.target.agentID))
        } onChange: { [weak self] in Task { @MainActor in self?.refresh() } }
        guard input != next else { return }
        let previous = input
        input = next
        if previous == nil || previous?.note?.kind != next.note?.kind || previous?.note?.state != next.note?.state
            || previous?.mark != next.mark || previous?.canEdit != next.canEdit || previous?.isLive != next.isLive {
            let done: PaperSheetBarView.Action?
            if let note = next.note, next.mark == nil, next.canEdit, next.isLive {
                done = .init(title: note.state == .open ? String(localized: .Reviews.noteMarkDone) : String(localized: .Reviews.noteReopen), style: .init(kind: .primary)) { [weak self] in
                    guard let self, let current = input?.note else { return }
                    model.setState(of: current, to: current.state == .open ? .done : .open)
                }
            } else { done = nil }
            setBar(title: next.note?.kind.title ?? String(localized: .Reviews.noteTitle), leading: .init(title: String(localized: .Reviews.reviewPageClose), perform: close), trailing: done)
        }
        guard let note = next.note else {
            setFields([ReviewRow.label(String(localized: .Reviews.noteDeletedThere(computer: model.computerName)),
                font: .systemFont(ofSize: 16), color: PaperPalette.inkSoft, centered: true)
                .inset(UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))])
            return
        }
        var content = [header(note)]
        content += note.replies.map { bubble(author: $0.author, text: $0.text) }
        content += next.replies.map(draftedReply)
        if let problem = next.problem { content.append(.label(problem, font: reviewMetaFont, color: PaperPalette.brick)) }
        let composer = self.composer ?? ReviewAnswerView(answer: answer, voice: voiceInput) { [weak self] in self?.saveAnswer() }
        self.composer = composer
        content.append(.existing(composer) { width, _ in
            composer.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        })
        content.append(.label(ReviewNotesPresentation.threadHint(agentName: model.target.agentName, goesWithAnswer: model.goesWithAnswer),
                              font: reviewMetaFont, color: PaperPalette.inkSoft))
        setFields(content)
        refreshAnswerButton()
    }

    private func header(_ note: ReviewNote) -> ReviewRow {
        var content: [ReviewRow] = []
        if let quote = note.anchor?.file?.exact { content.append(quoted(quote)) }
        if let showOrigin, let origin = model.history?.whereThisWas(note, shown: model.file) {
            content.append(ReviewActionRow.inline(String(localized: .Reviews.noteShowWhere), symbol: "clock.arrow.circlepath", font: PaperText.font(14, weight: .semibold, design: .rounded),
                                                   color: PaperPalette.amber) { showOrigin(origin) })
        }
        content += stateRows(note)
        content.append(bubble(author: note.author, text: note.text))
        if note.kind == .change {
            let replacement = note.replacement.map { $0.isEmpty ? String(localized: .Reviews.noteDeletes) : String(localized: .Reviews.noteSuggestsWording(words: $0)) } ?? ""
            if !replacement.isEmpty { content.append(.label(replacement, font: .systemFont(ofSize: 15))) }
        }
        return .column(content, spacing: 10)
    }

    /// The note's state, once, above its first words, or the mark waiting to
    /// change it.
    private func stateRows(_ note: ReviewNote) -> [ReviewRow] {
        var content: [ReviewRow] = []
        if let waiting = input?.mark {
            let label = String(localized: .Reviews.markNotSent(mark: ReviewNotesPresentation.state(waiting)))
            let status = ReviewRow.label(label, font: reviewMetaFont, color: PaperPalette.inkFaint)
            if input?.canEdit == true {
                let undo = ReviewActionRow.inline(String(localized: .Reviews.noteUndo), font: Self.actionFont, color: PaperPalette.amber) { [weak self] in
                    self?.model.undoState(on: note.id)
                }
                let width = PaperText.size(label, font: reviewMetaFont, width: .greatestFiniteMagnitude, wraps: false).width
                content.append(Self.inline(status, width: width, undo, gap: 10))
            } else { content.append(status) }
            if let issue = model.issue(for: .state(note.id)) {
                content.append(.label(issue, font: reviewMetaFont, color: PaperPalette.brick))
            }
        } else {
            content.append(.label(ReviewNotesPresentation.threadStatus(note), font: reviewMetaFont,
                                  color: note.state == .open ? PaperPalette.amber : PaperPalette.inkFaint))
        }
        return content
    }

    private func bubble(author: ReviewAuthor, text: String, drafted: Bool = false) -> ReviewRow {
        let name = drafted ? String(localized: .Reviews.answerNotSent) : ReviewNotesPresentation.author(author, agentName: model.target.agentName)
        var heading = ReviewRow.label(name, font: reviewMetaFont, color: PaperPalette.inkSoft)
        if !drafted, author.kind != "user", let creature = input?.creature {
            // The name keeps its size at every text size, so the creature does too.
            heading = .label(AgentNameLine(name: name, agentID: model.target.agentID), font: { _ in reviewMetaFont },
                             side: { _ in InlineCreature.side }, color: PaperPalette.inkSoft, creature: creature)
        }
        return .column([
            heading,
            .selectable(text, font: .systemFont(ofSize: 16)),
        ], spacing: 4)
        .inset(UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        .card(fill: author.kind == "user" ? PaperPalette.card : PaperPalette.ink.withAlphaComponent(0.05), radius: 14)
    }

    private func draftedReply(_ reply: ReviewReplyDraft) -> ReviewRow {
        var rows = [bubble(author: ReviewAuthor(kind: "user", id: nil), text: reply.text, drafted: true)]
        let inset = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        if let issue = model.issue(for: .reply(reply.id)) {
            rows.append(ReviewRow.label(issue, font: reviewMetaFont, color: PaperPalette.brick).inset(inset))
        }
        if input?.canEdit == true {
            let edit = ReviewActionRow.inline(String(localized: .Reviews.replyEdit), font: Self.actionFont, color: PaperPalette.amber) { [weak self] in self?.edit(reply) }
            let delete = ReviewActionRow.inline(String(localized: .Reviews.replyDelete), font: Self.actionFont, color: PaperPalette.brick) { [weak self] in
                guard let self else { return }
                if answerEdit?.draft.id == reply.id { finishEdit(); answer.resignFirstResponder() }
                model.deleteReply(reply)
            }
            let width = PaperText.size(String(localized: .Reviews.replyEdit), font: Self.actionFont, width: .greatestFiniteMagnitude, wraps: false).width
            rows.append(Self.inline(edit, width: width, delete, gap: 18).inset(inset))
        }
        return .column(rows, spacing: 6)
    }

    private static let actionFont = UIFont.systemFont(ofSize: 14, weight: .medium)

    private static func inline(_ first: ReviewRow, width firstWidth: CGFloat, _ second: ReviewRow, gap: CGFloat) -> ReviewRow {
        ReviewRow { width, category in
            max(first.measure(firstWidth, category), second.measure(max(1, width - firstWidth - gap), category))
        } make: { width, category in
            let row = UIView()
            let left = first.make(firstWidth, category)
            let right = second.make(max(1, width - firstWidth - gap), category)
            let height = max(left.frame.height, right.frame.height)
            left.frame.origin.y = (height - left.frame.height) / 2
            right.frame.origin = CGPoint(x: firstWidth + gap, y: (height - right.frame.height) / 2)
            row.addSubview(left)
            row.addSubview(right)
            row.accessibilityElements = [left, right]
            return row
        }
    }

    private func refreshAnswerButton() {
        let empty = answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let allowed = input?.canEdit == true && (answerEdit != nil || input?.isLive == true)
        answer.isEditable = allowed
        voiceInput.setCanSend(allowed)
        composer?.setStatus(editing: answerEdit != nil, enabled: allowed && !empty)
    }

    private func edit(_ reply: ReviewReplyDraft) {
        answerEdit = (reply, answerEdit?.previous ?? answer.text)
        answer.canCancelEditing = true
        setAnswer(reply.text)
        answer.becomeFirstResponder()
    }

    private func finishEdit() {
        guard let answerEdit else { return }
        self.answerEdit = nil
        answer.canCancelEditing = false
        setAnswer(answerEdit.previous)
    }

    private func setAnswer(_ text: String) {
        answer.text = text
        voiceInput.fieldDidChange()
        answer.refreshPlaceholder()
        refreshAnswerButton()
        view.setNeedsLayout()
    }

    private func saveAnswer() {
        guard let note = input?.note, answerEdit != nil || input?.isLive == true,
               model.saveReply(to: note, text: answer.text, editing: answerEdit?.draft) else { return }
        voiceInput.textDiscarded()
        if answerEdit != nil { finishEdit(); answer.resignFirstResponder() }
        else { setAnswer("") }
    }
}

private final class ReviewAnswerView: UIView {
    private let card = ReviewCard(radius: 12)
    private let answer: ReviewPlainField
    private let send: ReviewControl
    private let voice: VoiceInputButton
    private let image = UIImageView()

    init(answer: ReviewPlainField, voice: VoiceInputButton, send: @escaping () -> Void) {
        self.answer = answer
        self.voice = voice
        self.send = ReviewControl(label: String(localized: .Reviews.replyAdd), action: send)
        super.init(frame: .zero)
        addSubview(card)
        card.addSubview(answer)
        addSubview(voice)
        addSubview(self.send)
        self.send.addSubview(image)
        image.tintColor = PaperPalette.amber
    }

    private var voiceWidth: CGFloat { voice.isHidden ? 0 : VoiceInputButton.size }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: max(34, voiceWidth, answer.height(max(1, size.width - 61 - voiceWidth)) + 20))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setStatus(editing: Bool, enabled: Bool) {
        send.accessibilityLabel = editing ? String(localized: .Reviews.sheetDone) : String(localized: .Reviews.replyAdd)
        image.image = UIImage(systemName: editing ? "checkmark.circle.fill" : "plus.circle.fill",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 28))
        send.isEnabled = enabled
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - 41 - voiceWidth), height: bounds.height)
        answer.frame = card.bounds.insetBy(dx: 10, dy: 10)
        voice.frame = CGRect(x: bounds.width - 36 - voiceWidth, y: bounds.height - voiceWidth, width: voiceWidth, height: voiceWidth)
        send.frame = CGRect(x: bounds.width - 33, y: bounds.height - 32, width: 33, height: 32)
        image.frame = send.bounds
        image.contentMode = .scaleAspectFit
    }
}
