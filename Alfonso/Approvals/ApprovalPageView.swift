import SignedKit
import UIKit

/// The page of one approval. It draws what the shared rules say, and tells them what was tapped and on which version of the page. What a tap
/// may do, when a yes counts and every sentence are theirs, so there's one page for all requests that this phone answers without a vault.
///
/// Every part of the page is a block. A block whose words haven't changed keeps its view, so a new page neither closes the keyboard nor moves
/// VoiceOver.
final class ApprovalPageView: UIScrollView {
    typealias Rules = ApprovalMachine
    typealias Palette = AgentPagePalette.UIColors

    /// What the page can't do itself.
    struct Actions {
        var tell: (Rules.Event) -> Void
        var openRequest: (_ id: String) -> Void = { _ in }
        var openPermissions: () -> Void = {}
        var openComputer: () -> Void = {}
        var close: () -> Void = {}
        /// Shows everything that this answer allows, with the answer at its end.
        var showRows: (_ option: String) -> Void = { _ in }
    }

    /// Most of the time a whole request. A list that's too long for the page stands on a sheet, with the answer below it.
    enum Part: Equatable { case request, rows(option: String) }

    private let part: Part
    let actions: Actions
    private let now: () -> Rules.Now
    let directory: AgentCreatureDirectory
    private let fieldEntry: SealedTextEntry
    let ownerCheck: DeviceOwnerCheck

    private let column = AskPageColumn(padding: .init(top: 6, left: 18, bottom: 48, right: 18))
    private var showing = ApprovalDriver.Showing()
    private var kept: [String: (says: [String], view: UIView)] = [:]
    /// The lines with a countdown, each with what it says at a moment.
    private var clockLines: [(line: ApprovalClockLine, text: (ApprovalText) -> String)] = []
    private var ticking: Task<Void, Never>?
    var expanded: Set<String> = []
    /// The field, the views that stay around it as long as it's the same one, and what they stand in.
    private var field: (version: UInt64, view: SealedTextSecureField, heading: UILabel, inputCard: UIView,
                        box: AskPageColumn, question: AskPageColumn, card: UIView)?
    /// The ends that have to be on the screen before a yes counts, and those that have been.
    private var ends: [End: UIView] = [:]
    private var seen: Set<End> = []

    private enum End: Hashable { case text(UInt64), rows(UInt64) }

    init(part: Part = .request, actions: Actions, now: @escaping () -> Rules.Now, directory: AgentCreatureDirectory = .shared,
         fieldEntry: SealedTextEntry = SealedTextEntry(), ownerCheck: DeviceOwnerCheck = .current(), factsExpanded: Bool = false,
         notifications: NotificationCenter = .default) {
        self.part = part
        self.actions = actions
        self.now = now
        self.directory = directory
        self.fieldEntry = fieldEntry
        self.ownerCheck = ownerCheck
        if factsExpanded { expanded.insert("facts") }
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        keyboardDismissMode = .interactive
        showsVerticalScrollIndicator = false
        accessibilityElements = [column]
        addSubview(column)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.kept = [:]
            view.refresh()
        }
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification, UIScene.didActivateNotification] {
            notifications.addObserver(self, selector: #selector(sceneChanged), name: name, object: nil)
        }
    }

    /// Whether the text to read is out of sight. iOS takes its picture for the app switcher as soon as these notifications have been handled, so the
    /// rules, which drop the text in the background, would be too late.
    private var isTextCovered = false

    @objc private func sceneChanged(_ notification: Notification) {
        guard let window, notification.object as? UIScene === window.windowScene else { return }
        isTextCovered = notification.name != UIScene.didActivateNotification
        privateText?.isHidden = isTextCovered
    }

    private weak var privateText: UIView?

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func show(_ showing: ApprovalDriver.Showing) {
        if let shown = self.showing.page?.id, showing.page?.id != shown { (kept, expanded, seen) = ([:], [], []) }
        let before = self.showing.page
        self.showing = showing
        // The shared sentences can be in a different language from the iPhone's.
        accessibilityLanguage = showing.words?.head.place.language
        refresh()
        // Changed terms can't stay out of sight above the buttons. The rules say so in this line, and a new reading of the same card isn't one.
        if let before, let page = showing.page, before.version != page.version, before.state.isOpen, page.state.isOpen, page.line?.isAboutNewTerms == true {
            setContentOffset(CGPoint(x: contentOffset.x, y: -adjustedContentInset.top), animated: false)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let scene = window?.windowScene { isTextCovered = scene.activationState != .foregroundActive }
        privateText?.isHidden = isTextCovered
        ticking?.cancel()
        ticking = nil
        guard window != nil else { return }
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.tick()
            }
        }
        setNeedsLayout()
    }

    private func tick() {
        let text = ApprovalText(now: now())
        for (line, says) in clockLines where line.show(says(text)) { remeasure(around: line) }
        noticeEnds()
    }

    func remeasure(around view: UIView) {
        var above = view.superview
        while let one = above, one !== self {
            (one as? AskPageColumn)?.invalidateMeasurements()
            above = one.superview
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(0, bounds.width - safeAreaInsets.left - safeAreaInsets.right)
        let size = column.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        column.frame = CGRect(x: safeAreaInsets.left, y: 0, width: width, height: size.height)
        let whole = CGSize(width: bounds.width, height: size.height)
        if contentSize != whole { contentSize = whole }
        column.layoutIfNeeded()
        // Scrolling lays out, too, so this also runs while the person reads.
        noticeEnds()
    }

    // MARK: What has been read

    /// Whether the person can see the page: it's in the front window, and nothing stands over it.
    var isInSight: () -> Bool = { true }

    /// Says that the end of a text or list has been on the screen. The rules count only what's said here, so it's said only while the person
    /// can really see it.
    private func noticeEnds() {
        guard window != nil, isInSight() else { return }
        for (end, view) in ends where !seen.contains(end) && view.isDescendant(of: self) {
            let last = view.convert(view.bounds, to: self)
            let visible = bounds.inset(by: adjustedContentInset)
            guard last.height > 0, visible.maxY >= last.maxY - 1, visible.minY <= last.maxY else { continue }
            seen.insert(end)
            switch end {
            case let .text(number): actions.tell(.textWasRead(number: number))
            case let .rows(number): actions.tell(.rowsWereRead(number: number))
            }
        }
    }

    // MARK: The blocks

    struct Block {
        let id: String
        /// Everything that the block draws and what its buttons say to the rules. While it's the same, the view stays.
        let says: [String]
        let make: () -> UIView
    }

    func refresh() {
        // A request that ends takes its field along, and what stood in it must not outlive that.
        if let old = field, showing.page?.what?.field == nil {
            old.view.valueDidChange = nil
            fieldEntry.wipe()
            field = nil
        }
        let before = kept
        clockLines.removeAll { line, _ in !before.values.contains { line.isDescendant(of: $0.view) } }
        ends = [:]
        let blocks = showing.page.map { page in showing.words.map { self.blocks(page, $0) } ?? [] } ?? []
        kept = [:]
        for block in blocks {
            if let old = before[block.id], old.says == block.says { kept[block.id] = old } else { kept[block.id] = (block.says, block.make()) }
        }
        clockLines.removeAll { line, _ in !kept.values.contains { line.isDescendant(of: $0.view) } }
        findEnds()
        column.setRows(AskPageUI.rows(blocks.compactMap { kept[$0.id]?.view }, gap: 22))
        setNeedsLayout()
    }

    private func blocks(_ page: Rules.Page, _ words: ApprovalWords.Page) -> [Block] {
        if case let .rows(option) = part { return rowBlocks(page, words, option: option) }
        var blocks = [placeBlock(page, words)]
        if let state = stateBlock(page, words) { blocks.append(state) }
        blocks += [questionBlock(page, words)]
        if let line = words.line { blocks.append(noteBlock("news", line, color: Palette.amber)) }
        if let what = page.what { blocks += whatBlocks(what, words, isOver: page.state.isSettled) }
        if let text = textBlock(page, words) { blocks.append(text) }
        if let programs = programsBlock(page, words) { blocks.append(programs) }
        blocks += zip(page.sections, words.sections).map { sectionBlock($0, $1, page: page) }
        if let ticks = ticksBlock(page, words) { blocks.append(ticks) }
        blocks += signedBlocks(page, words)
        if let note = words.keyNote, page.keyNote != nil { blocks.append(keyNoteBlock(note)) }
        if case .open(without: .keyNotListed) = page.state {
            let close = String(localized: .Presence.verifyClose)
            blocks.append(Block(id: "key-close", says: [close]) { [unowned self] in
                ApprovalUI.capsule(close, traits: traitCollection, action: actions.close)
            })
            return blocks
        }
        // What a signature allows stands on the page, so its answers are plain buttons.
        blocks += page.signed.map { signedAnswers(page, $0, words) } ?? answerBlocks(page, words)
        return blocks
    }

    private func keyNoteBlock(_ words: ApprovalWords.KeyNote) -> Block {
        let title = Drawn(plain(words.note.title), language: words.note.title.language)
        let line = words.note.line.map { Drawn(plain($0), language: $0.language) }
        let link = words.openComputer.map { Drawn(plain($0), language: $0.language) }
        return Block(id: "key-note", says: [title.says, line?.says ?? "", link?.says ?? ""]) { [unowned self] in
            let heading = title.speaking(ApprovalUI.text(title.string, ApprovalUI.scaledFont(.subheadline, traitCollection, weight: .semibold), Palette.amber))
            heading.accessibilityTraits.insert(.header)
            let note = ApprovalUI.header(ApprovalUI.column([heading] + (line.map {
                [$0.speaking(ApprovalUI.text($0.string, valueFont))]
            } ?? []), gap: 5))
            note.accessibilityIdentifier = "approval.key-standing"
            guard let link else { return note }
            let label = ApprovalUI.text(link.string, ApprovalUI.scaledFont(.subheadline, traitCollection, weight: .semibold), tintColor)
            let button = AskPageButton(link.string, content: ApprovalUI.padded(label, horizontally: 5), traits: .link, action: actions.openComputer)
            return ApprovalUI.column([note, link.speaking(button)])
        }
    }

    func plain(_ sentence: SharedSentence) -> String { ApprovalText(now: now()).plain(sentence) }

    struct Drawn {
        let string: String
        let language: String?

        init(_ string: String, language: String? = nil) { (self.string, self.language) = (string, language) }

        var says: String { "\(language ?? "")\u{1}\(string)" }

        var spoken: NSAttributedString? {
            language.map { NSAttributedString(string: string, attributes: [.accessibilitySpeechLanguage: $0]) }
        }

        func spoken(in sentence: String) -> NSAttributedString? {
            guard let language, !string.isEmpty else { return nil }
            let range = (sentence as NSString).range(of: string, options: .literal)
            guard range.location != NSNotFound else { return nil }
            let spoken = NSMutableAttributedString(string: sentence)
            spoken.addAttribute(.accessibilitySpeechLanguage, value: language, range: range)
            return spoken
        }

        @MainActor func speaking<View: UIView>(_ view: View) -> View {
            if let spoken { view.accessibilityAttributedLabel = spoken }
            return view
        }

        static func speech(_ lines: [Drawn], separatedBy separator: String, first: NSAttributedString? = nil) -> NSAttributedString? {
            guard first != nil || lines.contains(where: { $0.language != nil }) else { return nil }
            let result = NSMutableAttributedString(string: "")
            for (index, line) in lines.enumerated() {
                if index > 0 { result.append(NSAttributedString(string: separator)) }
                result.append((index == 0 ? first : nil) ?? line.spoken ?? NSAttributedString(string: line.string))
            }
            return result
        }
    }

    /// Keep a filed value intact unless the rules supply the paragraphs for that exact place on the card.
    func draw(_ filed: Rules.CardText) -> Drawn {
        let card = showing.words?.card
        if case let .card(path) = filed.at, let paragraphs = card?[path] {
            let string = paragraphs.map { $0.map(plain).joined(separator: "\n") }.joined(separator: "\n\n")
            return Drawn(string, language: paragraphs.first?.first?.language)
        }
        if case .asWritten = filed.at { return Drawn(filed.text) }
        return Drawn(filed.text, language: card == nil ? "en" : nil)
    }

    private func text(_ sentence: SharedSentence, _ font: UIFont = AskPageFonts.body, _ color: UIColor = Palette.ink) -> UIView {
        ApprovalUI.text(plain(sentence), font, color)
    }

    private func noteBlock(_ id: String, _ sentence: SharedSentence, color: UIColor) -> Block {
        let says = plain(sentence)
        return Block(id: id, says: [says]) {
            ApprovalUI.padded(AskPageUI.caption(says, symbol: "exclamationmark.triangle", font: AskPageFonts.body, color: color), horizontally: 4)
        }
    }

    /// Where the answer counts and what a worker works on. What the request calls itself is left out: the heading names who really asks, and
    /// the request's own name can be the same one with its project behind it.
    private func placeBlock(_ page: Rules.Page, _ words: ApprovalWords.Page) -> Block {
        // Beside a name that this phone doesn't know, or that two Fonsos have, only the id says who it is.
        let id: String? = switch page.who {
        case let .fonso(fonso), let .worker(fonso, _): fonso.needsID ? fonso.id : nil
        case .quickSession, .program, .notNamed, nil: nil
        }
        let head = words.head
        let lines = [head.place, head.askedOn, head.work].compactMap { $0.map(plain) }
        return Block(id: "place", says: lines + [id ?? ""]) { [unowned self] in
            ApprovalUI.column((id.map { [exact($0)] } ?? []) + lines.map { ApprovalUI.text($0, AskPageFonts.meta, Palette.inkSoft) }, gap: 4)
        }
    }

    // MARK: How it stands

    private func stateBlock(_ page: Rules.Page, _ words: ApprovalWords.Page) -> Block? {
        guard let state = words.state else { return nil }
        let isUnderWay = page.state.isUnderWay
        var symbol: String?, lasting: [ChoiceGrants.Line] = [], newer: String?
        if case let .settled(settled) = page.state {
            (symbol, lasting, newer) = (settled.symbol, settled.lasting, settled.replacedBy)
        }
        let title = plain(state.title), line = state.line.map(plain)
        let always = words.settled?.alwaysAllowed.map(plain), at = words.settled?.at.map(plain), replaced = words.settled?.replaced.map(plain)
        let buttons = [words.settled?.openNewer.flatMap { sentence in newer.map { (plain(sentence), Go.request($0)) } },
                       words.tryAgain.map { (plain($0), Go.again) }, words.openPermissions.map { (plain($0), Go.permissions) }].compactMap { $0 }
        let says = [title, line, always, at, replaced, symbol, "\(isUnderWay)"].map { $0 ?? "" } + lasting.map(\.text) + buttons.map { "\($0)" }
        return Block(id: "state", says: says) { [unowned self] in
            var rows: [UIView] = [isUnderWay ? ApprovalUI.progress(title) : ApprovalUI.text(title, AskPageFonts.option)]
            if let line {
                rows.append(symbol.map { AskPageUI.caption(line, symbol: $0, font: AskPageFonts.body, color: Palette.ink) }
                    ?? ApprovalUI.text(line, AskPageFonts.body, Palette.inkSoft))
            }
            if let always { rows.append(ApprovalUI.column([ApprovalUI.text(always, AskPageFonts.action)] + lasting.map { ApprovalUI.text($0.text) }, gap: 4)) }
            rows += [replaced, at].compactMap { $0 }.map { ApprovalUI.text($0, AskPageFonts.meta, Palette.inkSoft) }
            rows += buttons.map { title, go in
                AskPageColumn([.init(view: ApprovalUI.capsule(title, traits: traitCollection, compact: true) { [weak self] in self?.go(go) }, fillsWidth: false)])
            }
            return ApprovalUI.block(nil, rows)
        }
    }

    private enum Go { case request(String), again, permissions }

    private func go(_ go: Go) {
        switch go {
        case let .request(id): actions.openRequest(id)
        case .again: actions.tell(.lookAgain)
        case .permissions: actions.openPermissions()
        }
    }

    // MARK: The question

    /// The question, what it's about, what is odd about it, the field, and how long there is.
    private func questionBlock(_ page: Rules.Page, _ words: ApprovalWords.Page) -> Block {
        let what = page.what
        let own = (words.question ?? words.signed?.question).map { (plain($0.title), $0.line.map(plain), $0.spoken.map(plain)) }
        // The filed title and prompt can be the same even if their phrases differ.
        let filedTitle = what?.title, filedPrompt = what?.prompt
        let title = filedTitle?.text == filedPrompt?.text ? nil : filedTitle.map(draw)
        let prompt = filedPrompt.map(draw), target = what?.target.flatMap { $0.isNamed ? nil : draw($0.label) }
        let warnings = (what?.warnings.map(draw) ?? []) + (words.signed?.askerNote.map { [Drawn(plain($0))] } ?? [])
        let isOpen = page.state.isOpen, isStructured = what?.isStructured == true
        let ends = isOpen ? [words.continueUntil.map { ($0, "pause.circle.fill") }, words.end.map { ($0, "clock") }].compactMap { $0 } : []
        let still = ends.filter { !ApprovalText.counts($0.0) }.map { plain($0.0) }
        let field = what?.field, fieldWords = words.field
        let spenders = words.spendsFor.map { SpendingCardScope.Line(title: plain($0.title), mark: spender(of: $0)) }
        let named = [own?.0, own?.1, own?.2, title?.says, prompt?.says, target?.says, what?.target?.kind].map { $0 ?? "" } + spenders.map(\.title)
        let fieldSays = ["\(field?.version ?? 0)", field?.state.rawValue ?? "", field.map { draw($0.label).says } ?? ""]
            + [fieldWords?.hint, fieldWords?.sealed, fieldWords?.note].map { $0.map(plain) ?? "" }
        let says = named + warnings.map(\.says) + still + fieldSays + ["\(isStructured)"] + ends.map { "\(ApprovalText.countsTo($0.0) ?? 0) \($0.1)" }
        return Block(id: "question", says: says) { [unowned self] in
            var rows: [UIView] = []
            if let own {
                let heading = ApprovalUI.title(own.0, traits: traitCollection)
                heading.accessibilityTraits.insert(.header)
                if let spoken = own.2 { heading.accessibilityLabel = spoken }
                rows.append(heading)
                if let line = own.1 { rows.append(ApprovalUI.text(line)) }
            } else if let prompt {
                let question = ApprovalQuestion(prompt: prompt.string, title: title?.string, isStructured: isStructured, isSealed: field != nil)
                rows.append(ApprovalPrompt(question, traits: traitCollection, showsTitleAsSection: isStructured,
                                           spokenTitle: title?.spoken, spokenPrompt: prompt.spoken))
            } else if let title {
                rows.append(title.speaking(ApprovalUI.title(title.string, traits: traitCollection)))
            }
            if let spenders = SpendingCardScope.view(spenders) { rows.append(spenders) }
            if let target, let kind = what?.target?.kind { rows.append(ApprovalUI.target(kind: kind, label: target.string, spoken: target.spoken)) }
            rows += warnings.map { $0.speaking(AskPageUI.caption($0.string, symbol: "exclamationmark.triangle", font: AskPageFonts.body, color: Palette.amber)) }
            if let field, let fieldWords { rows.append(fieldBox(field, fieldWords)) }
            if !ends.isEmpty { rows.append(ApprovalUI.column(ends.map { clockLine($0.0, symbol: $0.1) }, gap: 6)) }
            guard field != nil, let kept = self.field else { return ApprovalUI.header(rows) }
            kept.question.setRows(AskPageUI.rows(rows, gap: ApprovalUI.headerGap))
            return kept.card
        }
    }

    private func clockLine(_ sentence: SharedSentence, symbol: String) -> UIView {
        let color = symbol == "clock" ? Palette.amber : Palette.brick
        let line = ApprovalClockLine(plain(sentence)) { AskPageUI.caption($0, symbol: symbol, font: AskPageFonts.action, color: color) }
        if ApprovalText.counts(sentence) { clockLines.append((line, { $0.plain(sentence) })) }
        return line
    }

    // MARK: The field

    /// Scrolls the field that is being typed in, and what is said about it, above the keyboard.
    func revealField() {
        guard let field, field.view.isFirstResponder else { return }
        layoutIfNeeded()
        scrollRectToVisible(field.box.convert(field.box.bounds, to: self).insetBy(dx: 0, dy: -12), animated: false)
    }

    /// The same field for as long as the rules mean the same one, so what stands in it survives a new page, and nothing survives a new field.
    /// It never leaves its place meanwhile, not even for a moment, because it would lose the keyboard.
    private func fieldBox(_ field: Rules.Field, _ words: ApprovalWords.Field) -> UIView {
        let label = draw(field.label)
        let input: SealedTextSecureField
        if let old = self.field, old.version == field.version {
            input = old.view
        } else {
            // The rules know already that the old field is gone, so emptying it is no news to them.
            self.field?.view.valueDidChange = nil
            fieldEntry.wipe()
            input = SealedTextSecureField(title: label.string, entry: fieldEntry)
            input.valueDidChange = { [weak self, weak input] in
                self?.actions.tell(.fieldChanged(version: field.version, bytes: UInt(input?.text?.utf8.count ?? 0)))
            }
            let box = AskPageCard(AskPageColumn([.init(view: input)], padding: .init(top: 12, left: 14, bottom: 12, right: 14)), radius: 16, inset: 0)
            let heading = ApprovalUI.text(label.string, AskPageFonts.action)
            let question = AskPageColumn([])
            self.field = (field.version, input, heading, box, AskPageColumn([]), question, ApprovalUI.header(question))
        }
        input.placeholder = plain(words.hint)
        if field.cleared, input.text?.isEmpty == false { fieldEntry.wipe() }
        guard let kept = self.field else { return input }
        kept.heading.text = label.string
        let lines = [words.sealed, words.note].compactMap { $0 }.map { text($0, AskPageFonts.meta, Palette.inkSoft) }
        let controls: [UIView] = [kept.heading, input]
        for view in controls {
            if let spoken = label.spoken { view.accessibilityAttributedLabel = spoken }
            else { view.accessibilityLabel = label.string }
        }
        kept.box.setRows(AskPageUI.rows([kept.heading, kept.inputCard] + lines, gap: 6))
        return kept.box
    }

    // MARK: What it's about

    /// As long as there can be an answer, everything that a yes allows stands here unfolded: what isn't seen because it's folded up would be
    /// allowed by nobody. Only an automation's program is behind a row that opens it, because hundreds of its lines would push the answers
    /// and what it may do out of sight.
    private func whatBlocks(_ what: Rules.What, _ words: ApprovalWords.Page, isOver: Bool) -> [Block] {
        var blocks: [Block] = []
        if let leftOut = leftOutBlock(words.leftOut) { blocks.append(leftOut) }
        if let command = what.command { blocks.append(commandBlock(command, words)) }
        if let media = words.media { blocks += mediaBlocks(media) }
        if let comparison = what.comparison, let said = words.details.comparison { blocks.append(comparisonBlock(comparison, said)) }
        if !what.capabilities.isEmpty { blocks.append(factsBlock("capabilities", words.details.capabilities.map(plain), what.capabilities)) }
        if let changes = what.changes { blocks.append(labeledBlock("changes", changes)) }
        if let explanation = what.explanation, !isOver { blocks.append(labeledBlock("explanation", explanation)) }
        if let explanation = what.explanation, isOver {
            let label = draw(explanation.label), body = draw(explanation.text)
            blocks.append(Block(id: "explanation", says: [label.says, body.says]) { [unowned self] in
                let view = ApprovalExplanation(body.string, spoken: body.spoken, expanded: expanded.contains("explanation"),
                    didToggle: { [weak self] in self?.keep("explanation", open: $0) }, relayout: { [weak self] in self?.remeasure(around: $0) })
                return ApprovalUI.block(label.string, [view], spokenTitle: label.spoken)
            })
        }
        if let preview = what.preview { blocks.append(labeledBlock("preview", preview)) }
        if let trial = what.dryRun { blocks.append(trialBlock(trial, title: words.details.trial.map(plain))) }
        if let source = what.source { blocks.append(sourceBlock(source, title: words.details.source)) }
        if let note = noteBlock(what, title: words.details.inTheirWords.map(plain)) { blocks.append(note) }
        if !what.facts.isEmpty {
            // What an automation may do, or what its update changes, stands above already.
            let isSaidAbove = what.comparison != nil || !what.capabilities.isEmpty
            blocks.append(isOver || isSaidAbove ? foldedFacts(what.facts) : factsBlock("facts", String(localized: .Approvals.details), what.facts))
        }
        if let signIn = words.details.signIn { blocks.append(signInBlock(signIn)) }
        if let part = words.head.filedBy {
            let line = plain(part)
            blocks.append(Block(id: "filed-by", says: [line]) { ApprovalUI.text(line, AskPageFonts.meta, Palette.inkSoft) })
        }
        return blocks
    }

    /// What a yes would allow and no sentence of the page names, as it was filed. Nothing of it may be shortened.
    private func leftOutBlock(_ leftOut: ApprovalWords.LeftOut) -> Block? {
        // The lines of a command stay lines. In a path, the sign for a new line shows as a code.
        let command = leftOut.command.map { $0.components(separatedBy: "\n").map(VisibleCodes.display).joined(separator: "\n") }
        let lines = [command].compactMap { $0 } + (leftOut.paths + [leftOut.pattern].compactMap { $0 }).map(VisibleCodes.display)
        guard !lines.isEmpty else { return nil }
        let heading = leftOut.heading.map(plain)
        return Block(id: "left-out", says: [heading].compactMap { $0 } + lines) { [unowned self] in
            ApprovalUI.block(heading, lines.map { ApprovalLiteralText(exact: $0, font: valueFont, ink: Palette.ink) }, gap: 6)
        }
    }

    /// What a Fonso has written to a request that it passed on, unless a fact says it already.
    private func noteBlock(_ what: Rules.What, title: String?) -> Block? {
        guard let filed = what.note, !what.facts.contains(where: { $0.value.text == filed.text }) else { return nil }
        let note = draw(filed)
        return Block(id: "note", says: [title ?? "", note.says]) {
            ApprovalUI.block(title, [note.speaking(ApprovalUI.selectable(note.string))])
        }
    }

    func labeledBlock(_ id: String, _ one: Rules.Labeled) -> Block {
        let label = draw(one.label), body = draw(one.text)
        return Block(id: id, says: [label.says, body.says]) {
            ApprovalUI.block(label.string, [body.speaking(ApprovalUI.selectable(body.string))], spokenTitle: label.spoken)
        }
    }

    func factRow(_ label: Drawn, _ value: Drawn) -> UIView {
        ApprovalUI.column([label.speaking(ApprovalUI.text(label.string, noteFont, Palette.inkSoft)),
                           value.speaking(ApprovalUI.selectable(value.string, valueFont))], gap: 2)
    }

    func factsBlock(_ id: String, _ title: String?, _ facts: [Rules.Fact]) -> Block {
        let rows = facts.map { (draw($0.label), draw($0.value)) }
        return Block(id: id, says: [title ?? ""] + rows.flatMap { [$0.says, $1.says] }) { [unowned self] in ApprovalUI.block(title, rows.map(factRow)) }
    }

    private func foldedFacts(_ facts: [Rules.Fact]) -> Block {
        let rows = facts.map { (draw($0.label), draw($0.value)) }
        return foldedBlock("facts", String(localized: .Approvals.details), says: rows.flatMap { [$0.says, $1.says] }) { [unowned self] in
            ApprovalUI.column(rows.map(factRow))
        }
    }

    func foldedBlock(_ id: String, _ title: String, says: [String], body: @escaping () -> UIView) -> Block {
        Block(id: id, says: [title] + says) { [unowned self] in
            ApprovalUI.block(nil, [ApprovalUI.disclosure(title, expanded: expanded.contains(id), gap: 8, makeBody: { $0 ? body() : nil },
                didToggle: { [weak self] in self?.keep(id, open: $0) }, relayout: { [weak self] in self?.remeasure(around: $0) })])
        }
    }

    func keep(_ id: String, open: Bool) { if open { expanded.insert(id) } else { expanded.remove(id) } }

    func comparisonBlock(_ comparison: Rules.Comparison, _ words: ApprovalWords.Comparison) -> Block {
        let title = plain(words.title), rest = plain(words.rest), note = comparison.note.map(draw), against = draw(comparison.against)
        let drawn = comparison.rows.map { row in
            let label = draw(row.label)
            let change: String, before: Drawn?, after: [Drawn]
            switch row.change {
            case let .changed(old, new): (change, before, after) = ("changed", old.map(draw), [draw(new)])
            case let .added(text): (change, before, after) = ("added", nil, [draw(text)])
            case let .removed(text): (change, before, after) = ("removed", draw(text), [])
            case let .other(texts): (change, before, after) = ("", nil, texts.map(draw))
            }
            let view = ElicitationComparison.Row(label: label.string, change: change, before: before?.string,
                                                 after: after.isEmpty ? nil : after.map(\.string).joined(separator: " "))
            return (view, [label] + [before].compactMap { $0 } + after)
        }
        let spoken = words.rows.map { $0.map(plain) }
        let says = [title, rest, note?.says ?? "", against.says] + drawn.flatMap { ["\($0.0)"] + $0.1.map(\.says) } + spoken.map { $0 ?? "" }
        return Block(id: "comparison", says: says) {
            var rows: [UIView] = note.map { [$0.speaking(ApprovalUI.selectable($0.string))] } ?? []
            rows += zip(drawn, spoken).map { row, status in
                let view = ElicitationComparisonRow.view(row.0, spoken: status ?? row.0.accessibilityLabel)
                let parts = (status.map { [Drawn($0)] } ?? []) + row.1
                if let speech = Drawn.speech(parts, separatedBy: ", ") { view.accessibilityAttributedLabel = speech }
                return view
            }
            let restView = ApprovalUI.selectable(rest)
            if let speech = against.spoken(in: rest) { restView.accessibilityAttributedLabel = speech }
            rows.append(restView)
            return ApprovalUI.block(title, rows)
        }
    }

    func sourceBlock(_ source: Rules.Source, title: SharedSentence?) -> Block {
        foldedBlock("source", title.map(plain) ?? source.language, says: [source.text.text]) { ApprovalHorizontalSource(source.text.text) }
    }

    func trialBlock(_ trial: Rules.DryRun, title: String?) -> Block {
        let summary = draw(trial.summary), would = trial.would.map(draw), problems = trial.problems.map(draw)
        return Block(id: "trial", says: [title ?? "", summary.says] + would.map(\.says) + ["!"] + problems.map(\.says)) {
            var rows: [UIView] = [summary.speaking(ApprovalUI.text(summary.string))]
            rows += would.map { $0.speaking(AskPageUI.caption($0.string, symbol: "arrow.turn.down.right", font: AskPageFonts.body, color: Palette.inkSoft)) }
            rows += problems.map { $0.speaking(AskPageUI.caption($0.string, symbol: "exclamationmark.triangle.fill", font: AskPageFonts.body, color: Palette.amber)) }
            return ApprovalUI.block(title, rows)
        }
    }

    private func signInBlock(_ words: ApprovalWords.Heading) -> Block {
        let title = plain(words.title), line = words.line.map(plain)
        return Block(id: "sign-in", says: [title, line ?? ""]) { [unowned self] in
            let icon = AskPageUI.symbol("desktopcomputer", font: valueFont, color: Palette.ink)
            let lines = [ApprovalUI.text(title, valueFont)] + (line.map { [ApprovalUI.text($0, noteFont, Palette.inkSoft)] } ?? [])
            let row = ApprovalIconRow(icon, content: ApprovalUI.column(lines, gap: 2), width: icon.image?.size.width ?? valueFont.pointSize, gap: 8,
                                      iconHeight: valueFont.lineHeight)
            let group = ApprovalAXGroup(row, spoken: [title, line].compactMap { $0 }.joined(separator: ". "))
            group.accessibilityTraits = .staticText
            return ApprovalUI.block(nil, [group])
        }
    }

    private func mediaBlocks(_ media: ApprovalWords.Media) -> [Block] {
        let rows = [media.model, media.cost, media.project, media.askedBy].compactMap { $0 }.map { (Drawn(plain($0.label)), Drawn(plain($0.value))) }
        let kind = plain(media.kind)
        var blocks = [Block(id: "media", says: [kind] + rows.flatMap { [$0.says, $1.says] }) { [unowned self] in
            ApprovalUI.block(nil, [ApprovalUI.text(kind, AskPageFonts.option)] + rows.map(factRow))
        }]
        if let title = media.crossedTitle.map(plain) {
            let crossed = media.crossed.map { SpendingMediaCardWords.Row(name: plain($0.title), detail: plain($0.amounts), artwork: artwork(of: $0.covers)) }
            blocks.append(Block(id: "crossed", says: [title] + crossed.flatMap { [$0.name, $0.detail] }) { [unowned self] in
                ApprovalUI.column([ApprovalUI.padded(ApprovalUI.text(title, valueFont, Palette.amber), horizontally: 2), SpendingMediaRowsView(crossed)], gap: 10)
            })
        }
        return blocks
    }

    // MARK: A command

    private func commandBlock(_ command: Rules.Command, _ words: ApprovalWords.Page) -> Block {
        let details = words.details
        let lines = command.marked.lines.map(SandboxEscapeCard.CodeText.init), folder = SandboxEscapeCard.CodeText(command.marked.folder)
        let shell = SandboxEscapeCard.CodeText(command.marked.shell)
        let note = command.note.map(draw), reason = draw(command.reason)
        let lookalikes = words.lookalikes.map(plain), keepsRunning = details.keepsRunning.map(plain)
        let theirs = details.inTheirWords.map(plain) ?? ""
        let says = lines.map(\.string) + ["|", folder.string, shell.string, theirs, reason.says, note?.says ?? "", lookalikes ?? "", keepsRunning ?? ""]
        return Block(id: "command", says: says) { [unowned self] in
            var first: [UIView] = [captioned(SandboxEscapeCard.commandLabel, ApprovalUI.block(nil, [SandboxEscapeCodeRow.lines(lines)]))]
            if let note, !note.string.isEmpty { first.append(note.speaking(ApprovalUI.text(note.string, AskPageFonts.body, Palette.inkSoft))) }
            if let lookalikes, !lookalikes.isEmpty { first.append(ApprovalUI.text(lookalikes, AskPageFonts.body, Palette.inkSoft)) }
            var rows: [UIView] = [ApprovalUI.column(first, gap: 8),
                ApprovalUI.block(nil, [captioned(SandboxEscapeCard.folderLabel, SandboxEscapeCodeText(text: folder, speaksValue: true)),
                                       captioned(SandboxEscapeCard.shellLabel, SandboxEscapeCodeText(text: shell, speaksValue: true))], gap: 12)]
            if let keepsRunning, !keepsRunning.isEmpty { rows.append(ApprovalUI.text(keepsRunning)) }
            if !reason.string.isEmpty { rows.append(ApprovalUI.block(theirs.isEmpty ? nil : theirs, [reason.speaking(ApprovalUI.text(reason.string))])) }
            return ApprovalUI.column(rows, gap: 18)
        }
    }

    private func captioned(_ title: String, _ content: UIView) -> UIView {
        ApprovalUI.column([ApprovalUI.text(title, noteFont, Palette.inkSoft), content], gap: 6)
    }

    private func paths(_ paths: [Rules.Paragraph]) -> UIView {
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: SandboxEscapeCodeText.font, compatibleWith: traitCollection)
        return ApprovalUI.column(paths.map { SandboxEscapeCodeText(text: .init($0), speaksValue: true, font: font, continuationIndent: 2) }, gap: 2)
    }

    /// The programs that a yes can allow for good, with the box for the project's other folders.
    private func programsBlock(_ page: Rules.Page, _ words: ApprovalWords.Page) -> Block? {
        guard let programs = page.programs, let said = words.programs else { return nil }
        let labels = [said.title, said.project, said.programs].map(plain), worktrees = said.worktrees.map(plain), note = said.note.map(plain)
        let isOffered = programs.are == .offered, version = page.version
        let says = labels + [worktrees ?? "", note ?? "", "\(programs.worktrees?.isTicked == true)", "\(isOffered) \(version)"]
            + [programs.project.text] + programs.programs.map(\.text) + (programs.worktrees?.folders.map(\.text) ?? [])
        return Block(id: "programs", says: says) { [unowned self] in
            var rows: [UIView] = [captioned(labels[1], paths([programs.markedProject])), captioned(labels[2], paths(programs.markedPrograms))]
            if let trees = programs.worktrees, let worktrees {
                let list = paths(trees.markedFolders)
                rows.append(isOffered ? ApprovalUI.column([tickRow(worktrees, isOn: trees.isTicked, isRound: false, enabled: page.state.isOpen) { [weak self] in
                    self?.actions.tell(.worktrees(version: version, on: !trees.isTicked))
                }, list], gap: 4) : captioned(worktrees, list))
            }
            if let note { rows.append(ApprovalUI.text(note, AskPageFonts.body, isOffered ? Palette.brick : Palette.inkSoft)) }
            return ApprovalUI.block(labels[0], rows, gap: 12)
        }
    }

    // MARK: A text that has to be read

    private func textBlock(_ page: Rules.Page, _ words: ApprovalWords.Page) -> Block? {
        guard let toRead = page.text, let said = words.toRead else { return nil }
        let label = plain(said.label), status = said.status.map(plain), notes = said.notes.map(plain)
        // What a service says about the text stands above it, whether the text is there or not.
        func below(_ view: UIView) -> UIView {
            notes.isEmpty ? view : ApprovalUI.column(notes.map { ApprovalUI.text($0, AskPageFonts.body, Palette.ink) } + [view], gap: 12)
        }
        switch toRead.is {
        case let .here(number, _):
            guard let text = showing.text, text.number == number else { return nil }
            let whole = text.paragraphs.map(\.string).joined(separator: "\n")
            return Block(id: "text", says: [label, "\(number)"] + notes) { [unowned self] in
                let view = TransientPreviewTextView(whole, font: TransientPreviewTextView.font(traitCollection), ink: Palette.ink)
                view.isHidden = isTextCovered
                privateText = view
                return below(TransientPreviewBlock(label: label, text: view))
            }
        case .opening: return Block(id: "text", says: [label, "opening"] + notes) { below(ApprovalUI.block(label, [ApprovalUI.progress(status ?? "")])) }
        case .failed, .notOnThisPhone: return Block(id: "text", says: [label, status ?? ""] + notes) { below(ApprovalUI.block(label, [ApprovalUI.warning(status ?? "")])) }
        }
    }

    // MARK: Lists to tick in

    private func sectionBlock(_ choosing: Rules.Choosing, _ words: ApprovalWords.Section, page: Rules.Page) -> Block {
        let section = choosing.section, limit = plain(words.limit), missing = words.missing.map(plain), full = words.full.map(plain)
        let label = draw(section.label)
        let version = page.version, isOpen = page.state.isOpen
        let wholes = Set(section.options.compactMap(\.within))
        let things = zip(section.options, zip(choosing.rows, words.rows)).map { thing, row in
            let notes = [row.1.staysOut, row.1.more, row.1.noLongerFollows].compactMap { $0 }.map { Drawn(plain($0)) }
            return PickRow(thing: thing, ticked: row.0, title: draw(thing.title), lines: (thing.detail.map { [draw($0)] } ?? []) + notes,
                    unfolds: wholes.contains(thing.id) ? expanded.contains(Self.pickKey(section, thing.id)) : nil)
        }
        // What lies in another thing shows only while that one is unfolded.
        let shown = things.filter { row in row.thing.within.map { expanded.contains(Self.pickKey(section, $0)) } ?? true }
        let says = [label.says, limit, missing ?? "", full ?? "", "\(isOpen) \(version)"] + shown.map(\.says)
        return Block(id: "section \(section.key)", says: says) { [unowned self] in
            let title = label.speaking(ApprovalUI.text(label.string, AskPageFonts.option))
            title.accessibilityTraits.insert(.header)
            let hint = ApprovalUI.text(limit, AskPageFonts.meta, choosing.fits ? Palette.inkSoft : Palette.amber)
            let heading: UIView = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
                ? ApprovalUI.column([title, hint], gap: 2) : AskPageLine(body: title, trailing: hint, gap: 10, alignsTextBaseline: true)
            let rows = shown.map { row in
                pickRow(row, isRound: section.max == 1, enabled: isOpen && row.ticked.canChange, tick: { [weak self] in
                    self?.actions.tell(.pick(version: version, section: section.key, thing: row.thing.id, on: !row.ticked.mark.isOn))
                }, unfold: { [weak self] in
                    guard let self else { return }
                    keep(Self.pickKey(section, row.thing.id), open: row.unfolds == false)
                    refresh()
                    UIAccessibility.post(notification: .layoutChanged, argument: nil)
                })
            }
            var all: [UIView] = [heading, ApprovalUI.column(rows, gap: 0)]
            all += [full, missing].compactMap { $0 }.map { ApprovalUI.text($0, AskPageFonts.meta, Palette.inkSoft) }
            return AskPageCard(ApprovalUI.column(all, gap: 2), radius: 18, inset: 12)
        }
    }

    private static func pickKey(_ section: Rules.Section, _ id: String) -> String { "\(section.key)\u{1}\(id)" }

    /// One thing to tick, such as a mail account or a mailbox in it.
    private struct PickRow {
        let thing: Rules.Thing
        let ticked: Rules.Ticked
        let title: Drawn
        let lines: [Drawn]
        /// Whether the things in it show. Nil if there are none in it.
        let unfolds: Bool?

        var says: String {
            ([thing.id, title.says, ticked.mark.rawValue, "\(ticked.canChange)", unfolds.map { "\($0)" } ?? ""] + lines.map(\.says)).joined(separator: "\u{1}")
        }
    }

    /// The box ticks the thing with all that lies in it. The rest of the row unfolds it, or ticks it, too, if there's nothing in it.
    private func pickRow(_ row: PickRow, isRound: Bool, enabled: Bool, tick: @escaping () -> Void, unfold: @escaping () -> Void) -> UIView {
        let title = row.title, mark = row.ticked.mark
        guard row.thing.within != nil || row.unfolds != nil || !row.lines.isEmpty else {
            return title.speaking(tickRow(title.string, isOn: mark.isOn, isRound: isRound, enabled: enabled, tap: tick))
        }
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: AskPageFonts.body, compatibleWith: traitCollection)
        let symbol = mark == .partly ? "minus.square.fill" : isRound ? (mark.isOn ? "largecircle.fill.circle" : "circle") : mark.isOn ? "checkmark.square.fill" : "square"
        // Paler where the tick comes from the thing that this one lies in.
        let color = mark == .off ? Palette.inkFaint : mark == .through ? Palette.ink.withAlphaComponent(0.45) : Palette.ink
        let box = AskPageUI.symbol(symbol, font: font, color: color)
        let words = ApprovalUI.column([ApprovalUI.text(title.string, font)] + row.lines.map { ApprovalUI.text($0.string, noteFont, Palette.inkSoft) }, gap: 2)
        let all = [title] + row.lines, spoken = all.map(\.string).joined(separator: ", ")
        let speech = Drawn.speech(all, separatedBy: ", ")
        let side = max(ceil(font.pointSize), box.image?.size.width ?? 0)
        guard let isUnfolded = row.unfolds else {
            let content = ApprovalIconRow(box, content: words, width: side, gap: 8, iconHeight: ceil(font.lineHeight))
            let button = AskPageButton(spoken, content: ApprovalOffsetRow(content, top: 8, bottom: 8), enabled: enabled, traits: mark.isOn ? .selected : [], action: tick)
            if let speech { button.accessibilityAttributedLabel = speech }
            return AskPageColumn([.init(view: button)], padding: .init(top: 0, left: row.thing.within == nil ? 0 : side + 8, bottom: 0, right: 0))
        }
        let ticks = AskPageButton(title.string, content: ApprovalOffsetRow(box, top: 8, bottom: 8), size: CGSize(width: max(44, side), height: 44), enabled: enabled,
                                  traits: mark.isOn ? .selected : [], action: tick)
        _ = title.speaking(ticks)
        ticks.accessibilityValue = String(localized: mark == .partly ? .Approvals.tickPartly : mark.isOn ? .Approvals.tickOn : .Approvals.tickOff)
        let arrow = AskPageUI.symbol(isUnfolded ? "chevron.down" : "chevron.right", font: noteFont, color: Palette.inkFaint)
        let rest = AskPageButton(spoken, content: ApprovalOffsetRow(AskPageLine(body: words, trailing: arrow, gap: 8), top: 8, bottom: 8), action: unfold)
        if let speech { rest.accessibilityAttributedLabel = speech }
        rest.accessibilityValue = String(localized: isUnfolded ? .Approvals.rowExpanded : .Approvals.rowCollapsed)
        return ApprovalIconRow(ticks, content: rest, width: max(44, side), gap: 0, iconHeight: 44)
    }

    func tickRow(_ label: String, isOn: Bool, isRound: Bool, enabled: Bool, tap: @escaping () -> Void) -> UIView {
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: AskPageFonts.body, compatibleWith: traitCollection)
        let symbol = isRound ? (isOn ? "largecircle.fill.circle" : "circle") : (isOn ? "checkmark.square.fill" : "square")
        let mark = AskPageUI.symbol(symbol, font: font, color: isOn ? Palette.ink : Palette.inkFaint)
        let row = ApprovalIconRow(mark, content: ApprovalUI.text(label, font), width: max(ceil(font.pointSize), mark.image?.size.width ?? 0), gap: 8,
                                  iconHeight: ceil(font.lineHeight), centered: true)
        return AskPageButton(label, content: ApprovalOffsetRow(row, top: 8, bottom: 8), enabled: enabled, traits: isOn ? .selected : [], action: tap)
    }

    private var permissionLines: ChoicePermissionLines { .init(traits: traitCollection, names: nil, directory: directory) }

    private func said(_ words: [ApprovalWords.Permission]) -> [(computers: String?, replaces: String?)] {
        words.map { ($0.computers.map(plain), $0.replaces.map(plain)) }
    }

    /// What the ticks give for good.
    private func ticksBlock(_ page: Rules.Page, _ words: ApprovalWords.Page) -> Block? {
        guard let ticks = page.ticksAllow, let said = words.ticks else { return nil }
        let title = said.title.map(plain), reason = said.reason.map(plain)
        var permissions: [Rules.ForGood] = []
        if case let .these(these) = ticks { permissions = these }
        let isReading = if case .reading = ticks { true } else { false }
        let ends = self.said(said.permissions)
        let lines = permissions.isEmpty ? "" : permissionLines.spoken(permissions, limit: nil, said: ends)
        return Block(id: "ticks", says: [title ?? "", reason ?? "", lines, "\(isReading)"]) { [unowned self] in
            if isReading { return ApprovalUI.block(title, [ApprovalUI.progress(reason ?? "")]) }
            return ApprovalUI.block(title, permissionLines.views(permissions, limit: nil, said: ends) + (reason.map { [ApprovalUI.text($0)] } ?? []))
        }
    }

    // MARK: The answers

    private func answerBlocks(_ page: Rules.Page, _ words: ApprovalWords.Page) -> [Block] {
        var blocks: [Block] = []
        if let only = words.onlyDecline { blocks.append(noteBlock("only-decline", only, color: Palette.inkSoft)) }
        guard !page.options.isEmpty else { return blocks }
        let offers = Array(zip(page.options, words.options))
        let above = words.media?.mayCostMore.map(plain), below = [words.media?.onlyThisOne.map { Drawn(plain($0)) }, silence(page, words)].compactMap { $0 }
        let folders = words.folderChoice
        let regular = offers.filter { !$0.0.isDangerous || folders != nil && $0.1.inFolderChoice }
        let danger = offers.filter { $0.0.isDangerous && !(folders != nil && $0.1.inFolderChoice) }
        let folderSays = folders.map { says($0, page) } ?? []
        blocks.append(Block(id: "answers", says: [above ?? ""] + below.map(\.says) + ["|"] + regular.map { says($0, $1, page) } + ["|"] + folderSays) { [unowned self] in
            var rows: [UIView] = above.map { [ApprovalUI.padded(ApprovalUI.text($0, valueFont), horizontally: 4)] } ?? []
            var isGroupDrawn = false
            for (offer, said) in regular {
                guard let folders, said.inFolderChoice else { rows.append(optionButton(offer, said, page)); continue }
                // The group stands where the first of its options would.
                if !isGroupDrawn { rows += folderRows(folders, regular, page) }
                isGroupDrawn = true
            }
            rows += below.map { ApprovalUI.padded($0.speaking(ApprovalUI.text($0.string, noteFont, Palette.inkSoft)), horizontally: 4) }
            return ApprovalUI.column(rows, gap: 8)
        })
        if !danger.isEmpty, let heading = words.danger {
            let title = plain(heading.title), line = heading.line.map(plain)
            blocks.append(Block(id: "danger", says: [title, line ?? ""] + danger.map { says($0, $1, page) }) { [unowned self] in
                // It stays open while one of its answers waits for the second tap or is on its way.
                let isOpen = expanded.contains("danger") || danger.contains { $0.0.isArmed || page.state.isAbout($0.0.id) }
                let fold = ApprovalUI.disclosure(title, expanded: isOpen, gap: 8, color: Palette.brick, symbol: "exclamationmark.triangle.fill",
                    makeBody: { [unowned self] open in open ? ApprovalUI.column(danger.map { optionButton($0, $1, page) }, gap: 8) : nil },
                    didToggle: { [weak self] in self?.keep("danger", open: $0); if !$0 { self?.actions.tell(.folded) } }, relayout: { [weak self] in self?.remeasure(around: $0) })
                return ApprovalUI.column([fold] + (line.map { [ApprovalUI.text($0, AskPageFonts.meta, Palette.inkFaint)] } ?? []), gap: 8)
            })
        }
        return blocks
    }

    // MARK: The choice of a folder

    private func says(_ folders: ApprovalWords.FolderChoice, _ page: Rules.Page) -> [String] {
        [plain(folders.title), plain(folders.covers), plain(folders.button), folders.option, "\(canChooseFolder(page))"]
            + folders.parts.flatMap { [$0.name, $0.folder, $0.option ?? "", "\($0.isChosen) \($0.isOnPath)"] }
    }

    /// A tap on a folder answers nothing, so it can be chosen while the computer is away, too.
    private func canChooseFolder(_ page: Rules.Page) -> Bool {
        if case .away = page.state { true } else { page.state.isOpen }
    }

    /// The path with its folders, and below it the button that answers for the chosen one.
    private func folderRows(_ folders: ApprovalWords.FolderChoice, _ offers: [(Rules.Offer, ApprovalWords.Option)], _ page: Rules.Page) -> [UIView] {
        let isOn = canChooseFolder(page), version = page.version
        let parts = folders.parts.map { part in
            ApprovalFolderPart(part, isEnabled: isOn, font: ApprovalUI.scaledFont(.footnote, traitCollection, weight: part.isChosen ? .bold : .regular, monospaced: true)) { [weak self] option in
                self?.actions.tell(.chooseFolder(version: version, option: option))
            }
        }
        let title = ApprovalUI.text(plain(folders.title), UIFontMetrics(forTextStyle: .body).scaledFont(for: AskPageFonts.option, compatibleWith: traitCollection))
        let group = AskPageCard(ApprovalUI.column([title, ApprovalFolderPath(parts), text(folders.covers, valueFont, Palette.inkSoft)], gap: 10), radius: 16)
        let button = offers.first { $0.0.id == folders.option }.map { optionButton($0.0, $0.1, page, title: Drawn(plain(folders.button))) }
        return [group] + [button].compactMap { $0 }
    }

    /// What happens without an answer: the request's own words, or the app's.
    private func silence(_ page: Rules.Page, _ words: ApprovalWords.Page) -> Drawn? {
        guard page.state.isOpen else { return nil }
        if case let .words(text) = page.silence { return draw(text) }
        return words.silence.map { Drawn(plain($0)) }
    }

    func optionTitle(_ offer: Rules.Offer, _ words: ApprovalWords.Option) -> Drawn {
        words.title.map { Drawn(plain($0)) } ?? draw(offer.label)
    }

    private func says(_ offer: Rules.Offer, _ words: ApprovalWords.Option, _ page: Rules.Page) -> String {
        let sentences = [words.title, words.hint, words.pale, words.thenATap, words.waits].map { $0.map(plain) ?? "" }
        let signs = offer.signs?.choice.map { permissionLines.spoken([$0], limit: nil, said: words.permission.map { said([$0]) }) } ?? ""
        return ([offer.id, optionTitle(offer, words).says, offer.detail.map(draw)?.says ?? "", signs] + sentences + ["\(page.version) \(page.choices)", "\(page.state.isOpen) \(offer.isReady)",
            "\(offer.isArmed) \(offer.needsCheck)", "\(page.state.isAbout(offer.id)) \(offer.signs?.rows?.onASheet == true && offer.waitsForTheEnd)"]).joined(separator: "\u{1}")
    }

    private func optionButton(_ offer: Rules.Offer, _ words: ApprovalWords.Option, _ page: Rules.Page, title own: Drawn? = nil) -> UIView {
        let title = own ?? optionTitle(offer, words), detail = offer.detail.map(draw)
        let opensSheet = offer.signs?.rows?.onASheet == true && offer.waitsForTheEnd && part == .request
        let isDark = !offer.allows || offer.isDangerous
        let ink = isDark ? Palette.brick : Palette.ink
        let symbol = offer.isDangerous ? "exclamationmark.triangle" : offer.allows ? "checkmark.shield" : "xmark.circle"
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: offer.allows && !offer.isDangerous ? AskPageFonts.option : .systemFont(ofSize: 16),
                                                               compatibleWith: traitCollection)
        let shown = ApprovalUI.breakingLongAddresses(title.string, traits: traitCollection)
        var rows: [UIView] = []
        if !title.string.isEmpty {
            let label = AskPageUI.caption(shown, symbol: symbol, font: font, color: ink)
            rows.append(offer.needsCheck ? ApprovalUI.checkedChoice(label, check: ownerCheck, ink: ink, traits: traitCollection) : label)
        }
        let own = offer.signs?.choice.map { [$0] } ?? [], ends = words.permission.map { said([$0]) }
        rows += permissionLines.views(own, limit: nil, said: ends)
        if let detail { rows.append(ApprovalUI.text(detail.string, noteFont, Palette.inkSoft)) }
        let hint = words.hint.map(plain)
        if offer.isArmed, let hint { rows.append(AskPageUI.caption(hint, symbol: "hand.tap.fill", font: noteFont, color: Palette.amber)) }
        let card = AskPageCard(ApprovalUI.column(rows, gap: 6), radius: 16, fill: offer.isArmed ? Palette.amberWash : Palette.card,
            stroke: offer.isArmed ? Palette.amberLine : offer.isDangerous ? Palette.brick.withAlphaComponent(0.45) : Palette.hairline)
        let check = offer.needsCheck && !offer.isArmed
        let checked = check ? VerificationWords.after(title.string) : nil
        let permission = own.isEmpty ? nil : Drawn(permissionLines.spoken(own, limit: nil, said: ends))
        let spoken = [checked.map { Drawn($0) } ?? title, permission, detail, check ? nil : hint.map { Drawn($0) }]
            .compactMap { $0 }.filter { !$0.string.isEmpty }
        let tap = Rules.Tap(version: page.version, choices: page.choices, option: offer.id)
        let sendsField = page.what?.field != nil && offer.allows
        let button = AskPageButton(spoken.map(\.string).joined(separator: ", "), content: card, enabled: page.state.isOpen && (offer.isReady || opensSheet), disabledOpacity: 0.5) { [weak self] in
            guard let self else { return }
            if opensSheet { actions.showRows(offer.id) } else { actions.tell(sendsField && !(offer.takesTwoTaps && !offer.isArmed) ? .send(tap) : .tap(tap)) }
        }
        if let speech = Drawn.speech(spoken, separatedBy: ", ", first: checked.flatMap({ title.spoken(in: $0) })) {
            button.accessibilityAttributedLabel = speech
        }
        let above = words.waits.map { [ApprovalUI.text(plain($0), noteFont, Palette.inkSoft)] } ?? []
        let below = [words.pale, words.thenATap].compactMap { $0 }.map { text($0, noteFont, Palette.inkSoft) }
        return above.isEmpty && below.isEmpty ? button : ApprovalUI.column((above + [button] + below).map { $0 === button ? $0 : ApprovalUI.padded($0, horizontally: 4) }, gap: 6)
    }

    // MARK: A list on a sheet

    private func rowBlocks(_ page: Rules.Page, _ words: ApprovalWords.Page, option: String) -> [Block] {
        guard let (offer, said) = zip(page.options, words.options).first(where: { $0.0.id == option }) else { return [] }
        var permissions = offer.signs?.choice.map { [$0] } ?? []
        var ends = self.said(permissions.isEmpty ? [] : said.permission.map { [$0] } ?? [.init(computers: nil, replaces: nil)])
        if case let .these(these)? = page.ticksAllow {
            permissions += these
            ends += self.said(words.ticks?.permissions ?? [])
        }
        let lines = permissionLines.spoken(permissions, limit: nil, said: ends), title = words.ticks?.title.map(plain)
        return [Block(id: "ticks", says: [title ?? "", lines]) { [unowned self] in ApprovalUI.block(title, permissionLines.views(permissions, limit: nil, said: ends)) },
                Block(id: "answers", says: [says(offer, said, page)]) { [unowned self] in optionButton(offer, said, page) }]
    }

    private func findEnds() {
        if let page = showing.page, let text = page.text, case let .here(number, _) = text.is, let view = kept["text"]?.view { ends[.text(number)] = view }
        for offer in showing.page?.options ?? [] {
            // A sheet shows what one answer allows, so its end says nothing about the others'.
            if case let .rows(option) = part, offer.id != option { continue }
            guard let rows = offer.signs?.rows, rows.onASheet == (part != .request), let view = kept["ticks"]?.view else { continue }
            ends[.rows(rows.id)] = view
        }
    }

    // MARK: Looks

    var valueFont: UIFont { UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: AskPageFonts.body, compatibleWith: traitCollection) }
    var noteFont: UIFont { UIFontMetrics(forTextStyle: .caption1).scaledFont(for: AskPageFonts.meta, compatibleWith: traitCollection) }

    private func spender(of line: ApprovalWords.SpendsFor) -> SpendingCardScope.Line.Mark {
        switch line.covers {
        case let .fonso(id): return .creature(directory.entry(agentID: id)?.creature)
        case .signIn:
            for case let .name(_, .provider, id?) in line.title.pieces { return .provider(id) }
            return .folder
        default: return .folder
        }
    }

    private func artwork(of covers: ApprovalWords.Covers) -> SpendingMediaCardWords.Artwork {
        switch covers {
        case let .fonso(id): .creature(directory.entry(agentID: id)?.creature)
        case .project: .symbol("folder")
        case .workspace: .symbol("square.stack")
        case .signIn: .symbol("key")
        case .everyone: .symbol("person.2")
        }
    }
}

// MARK: What the page asks of the rules' own types

private extension ApprovalMachine.Line {
    var isAboutNewTerms: Bool {
        switch self {
        case .changed, .replaced: true
        default: false
        }
    }
}

extension ApprovalMachine.State {
    var isOpen: Bool { if case .open = self { true } else { false } }
    var isSettled: Bool { if case .settled = self { true } else { false } }

    /// Something is going on, so a spinner stands beside the words.
    var isUnderWay: Bool {
        switch self {
        case .looking, .sending, .signing: true
        case let .atTheVault(stage): stage == .asking || stage == .telling
        default: false
        }
    }

    /// Whether this answer is the one that's being checked or sent.
    func isAbout(_ option: String) -> Bool {
        switch self {
        case let .checking(about), let .sending(about): about == option
        default: false
        }
    }
}

private extension ApprovalMachine.Settled {
    var symbol: String {
        switch how {
        case .allowed, .accessAdded, .approvalRecorded: "checkmark.circle"
        case .declined, .withdrawn, .personStopped: "xmark.circle"
        case .expired: "clock"
        case .unclear: "questionmark.circle"
        }
    }
}

private extension ApprovalMachine.What {
    /// Sections of their own stand below the question, so it isn't the only thing on the page.
    var isStructured: Bool { !warnings.isEmpty || comparison != nil || !capabilities.isEmpty || changes != nil || explanation != nil || preview != nil }
}

extension ApprovalMachine.Paragraph {
    var string: String {
        parts.map { part in
            switch part {
            case let .words(text), let .code(text), let .lookalike(text): text
            }
        }.joined()
    }
}

private extension SandboxEscapeCard.CodeText {
    /// The line as the rules have marked it. What stands for a character that nobody could see stays in one piece, and so does what only
    /// looks like plain letters.
    init(_ line: ApprovalMachine.Paragraph) {
        self.init(tokens: line.parts.flatMap { part -> [Token] in
            switch part {
            case let .words(text): text.map { Token(text: String($0), style: $0 == "\t" ? .tab : $0 == " " ? .space : .plain) }
            case let .code(text): [Token(text: text, style: .marker)]
            case let .lookalike(text): text.map { Token(text: String($0), style: .underline) }
            }
        })
    }
}

/// A line whose words change with the time. It says whether its height has changed with them.
final class ApprovalClockLine: UIView {
    private let make: (String) -> UIView
    private var says: String
    private var content: UIView

    init(_ says: String, make: @escaping (String) -> UIView) {
        self.says = says
        self.make = make
        content = make(says)
        super.init(frame: .zero)
        addSubview(content)
        isAccessibilityElement = true
        accessibilityTraits = [.staticText, .updatesFrequently]
        accessibilityLabel = says
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func show(_ says: String) -> Bool {
        guard self.says != says else { return false }
        self.says = says
        let next = make(says), size = CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
        let isTaller = next.sizeThatFits(size).height != content.sizeThatFits(size).height
        content.removeFromSuperview()
        content = next
        addSubview(content)
        accessibilityLabel = says
        setNeedsLayout()
        return isTaller
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { content.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }
}
