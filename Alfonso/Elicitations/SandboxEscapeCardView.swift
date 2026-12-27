import UIKit

final class SandboxEscapeCardView: ApprovalCardBody {
    private typealias Palette = AgentPagePalette.UIColors
    private let store: ElicitationStore
    private let clock: (() -> Date)?
    private let fixtureComputerName: String?
    private let ownerCheck: DeviceOwnerCheck
    private let appAttestSupported: Bool
    private let loadPhoneFingerprint: () async -> String?
    private var answerTask: Task<Void, Never>?
    private var fingerprintTask: Task<Void, Never>?
    private var fingerprint: String?
    private var lastTiming: Timing?
    private var includesWorktrees = false
    private var alwaysProgramsArmed: Bool {
        store.isArmed(choiceID: SandboxEscapeCard.Choice.alwaysPrograms.rawValue, cardKey: record.id)
    }

    init(store: ElicitationStore, record: ElicitationRecord, clock: (() -> Date)? = nil,
         computerName: String? = nil, ownerCheck: DeviceOwnerCheck = .current(),
         appAttestSupported: Bool = AppleAppAttestService().isSupported,
         loadPhoneFingerprint: @escaping () async -> String? = { await QRPairingModel.phoneFingerprint() }) {
        self.store = store
        self.clock = clock
        fixtureComputerName = computerName
        self.ownerCheck = ownerCheck
        self.appAttestSupported = appAttestSupported
        self.loadPhoneFingerprint = loadPhoneFingerprint
        super.init(record: record)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override var rowSpacing: CGFloat { 18 }

    override func disappeared() {
        answerTask?.cancel()
        fingerprintTask?.cancel()
        fingerprintTask = nil
        disarmAlwaysPrograms()
    }

    override func recordDidChange(from previous: ElicitationRecord) {
        disarmAlwaysPrograms()
        includesWorktrees = false
    }

    private func disarmAlwaysPrograms() {
        if alwaysProgramsArmed { store.disarm() }
    }

    private struct Timing: Equatable {
        let expiry: String?
        let status: String?
        let choices: [SandboxEscapeCard.Choice]
    }

    private func timing() -> Timing {
        let now = clock?() ?? Date()
        let ms = Int64(now.timeIntervalSince1970 * 1_000)
        let local = store.localState(id: record.id)
        return Timing(expiry: SandboxEscapeCard.expiryLine(record, now: now),
                      status: SandboxEscapeCard.status(record, local: local, nowMs: ms),
                      choices: store.sandboxEscapeChoices(record, nowMs: ms))
    }

    override func secondDidChange() {
        let current = timing()
        if !current.choices.contains(.alwaysPrograms) { disarmAlwaysPrograms() }
        if lastTiming != current { refreshContent() }
    }

    override func rows() -> [UIView] {
        let timing = timing()
        lastTiming = timing
        let choices = buttonChoices(timing)
        let title = ApprovalUI.title(SandboxEscapeCard.title, traits: traitCollection)
        title.accessibilityTraits.insert(.header)
        var header: [UIView] = [title]
        if let worker = ElicitationCardPresentation.workerLine(record.subject) { header.append(ApprovalUI.text(worker)) }
        header.append(ApprovalUI.text(record.sandboxEscape?.warning ?? "The phone can't read this request."))
        var rows: [UIView] = [ApprovalUI.header(header)]
        if let request = record.sandboxEscape {
            let alwaysPrograms = request.alwaysPrograms
            let answeredAlways = record.state == ElicitationWireKeys.stateAnswered
                && record.answeredChoiceID == SandboxEscapeCard.Choice.alwaysPrograms.rawValue
            let showsOffer = timing.choices.contains(.alwaysPrograms) || alwaysPrograms?.isFaithful == false
            rows += details(request, alwaysPrograms: (showsOffer || answeredAlways) ? alwaysPrograms : nil,
                            answeredAlways: answeredAlways, choices: choices)
        }
        if let expiry = timing.expiry { rows.append(AskPageUI.caption(expiry, symbol: "clock", color: Palette.inkSoft)) }
        rows += answerArea(timing, choices: choices)
        return rows
    }

    private func details(_ request: SandboxEscapeCard.Request, alwaysPrograms: SandboxEscapeCard.AlwaysPrograms?,
                         answeredAlways: Bool, choices: [SandboxEscapeCard.Choice]) -> [UIView] {
        let command = request.codeCommand
        let folder = request.codeFolder
        let shell = request.codeShell
        var commandRows: [UIView] = [captioned(SandboxEscapeCard.commandLabel, ApprovalUI.block(nil, [commandBlock(command)]))]
        if let note = record.commandNote { commandRows.append(ApprovalUI.text(note, AskPageFonts.body, Palette.inkSoft)) }
        var rows: [UIView] = [ApprovalUI.column(commandRows, gap: 8),
            ApprovalUI.block(nil, [captioned(SandboxEscapeCard.folderLabel, SandboxEscapeCodeText(text: folder, speaksValue: true)),
                                   captioned(SandboxEscapeCard.shellLabel, SandboxEscapeCodeText(text: shell, speaksValue: true))], gap: 12)]
        let alwaysOffered = choices.contains(.alwaysPrograms)
        var reviewedText = command + [folder, shell]
        if let alwaysPrograms {
            let refusal = alwaysPrograms.refusalNote
            let project = [alwaysPrograms.projectRoot]
            let captionFont = scaled(AskPageFonts.meta, for: .footnote)
            var paths = [captioned(SandboxEscapeCard.projectLabel, pathList(project), font: captionFont),
                         captioned(SandboxEscapeCard.programsLabel, pathList(alwaysPrograms.programs), font: captionFont)]
            reviewedText += (project + alwaysPrograms.programs).map { .init($0) }
            let showsWorktreesInDetails = answeredAlways ? record.includeWorktrees == true : refusal != nil
            if let worktrees = alwaysPrograms.worktrees, alwaysOffered || showsWorktreesInDetails {
                reviewedText += worktrees.map { .init($0) }
                if showsWorktreesInDetails {
                    paths.append(captioned(SandboxEscapeCard.otherWorktreesLabel, pathList(worktrees), font: captionFont))
                }
            }
            rows.append(ApprovalUI.block(nil, paths, gap: 12))
            if let refusal, !answeredAlways {
                rows.append(ApprovalUI.text(refusal, AskPageFonts.body, Palette.inkSoft))
            }
        }
        if reviewedText.contains(where: \.hasUnderlines) {
            let note = SandboxEscapeCard.lookalikeNote(runOnceOffered: choices.contains(.runOnce), alwaysProgramsOffered: alwaysOffered)
            rows.append(ApprovalUI.text(note, AskPageFonts.body, Palette.inkSoft))
        }
        if let note = request.backgroundNote { rows.append(ApprovalUI.text(note)) }
        rows.append(ApprovalUI.block(nil, [captioned(SandboxEscapeCard.reasonLabel, reason(request.reason))]))
        return rows
    }

    private func captioned(_ title: String, _ content: UIView, font: UIFont = AskPageFonts.meta) -> UIView {
        ApprovalUI.column([ApprovalUI.text(title, font, Palette.inkSoft), content], gap: 6)
    }

    private func scaled(_ font: UIFont, for style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: font, compatibleWith: traitCollection)
    }

    private func pathList(_ paths: [String]) -> UIView {
        let font = scaled(SandboxEscapeCodeText.font, for: .body)
        return ApprovalUI.column(paths.map {
            SandboxEscapeCodeText(text: .init($0), speaksValue: true, font: font, continuationIndent: 2)
        }, gap: 2)
    }

    private func commandBlock(_ lines: [SandboxEscapeCard.CodeText]) -> UIView {
        let gutter = ceil(SandboxEscapeCodeText.columnWidth * CGFloat(String(lines.count).count))
        return ApprovalUI.column(lines.enumerated().map { index, shown in
            SandboxEscapeCodeRow(number: index + 1, shown: shown, gutter: gutter)
        }, gap: 0)
    }

    private func reason(_ text: String) -> UIView {
        let shown = NSMutableAttributedString(string: "")
        for part in SandboxEscapeCard.MarkedText(text).parts {
            shown.append(NSAttributedString(string: part.text, attributes: [
                .font: AskPageFonts.body, .foregroundColor: part.isMarker ? Palette.brick : Palette.ink,
            ]))
        }
        let label = ApprovalUI.text(shown.string)
        label.attributedText = shown
        return label
    }

    /// The choices the card draws as buttons: none while the owner check runs,
    /// or when this phone can't answer the card.
    private func buttonChoices(_ timing: Timing) -> [SandboxEscapeCard.Choice] {
        let unlocking = store.localState(id: record.id) != .settling && store.unlockingSandboxEscapeID == record.id
        return !unlocking && store.canAnswer(record) ? timing.choices : []
    }

    private func answerArea(_ timing: Timing, choices: [SandboxEscapeCard.Choice]) -> [UIView] {
        let local = store.localState(id: record.id)
        var rows: [UIView] = []
        if let status = timing.status {
            rows.append(local == .settling ? ApprovalUI.progress(status) : ApprovalUI.text(status))
        }
        if let result = ElicitationCardPresentation.executionLine(record) {
            rows.append(AskPageUI.caption(result, symbol: ElicitationCardPresentation.executionSymbol(record), font: AskPageFonts.body, color: Palette.ink))
        }
        if let failure = store.failure, failure.cardKey == record.id {
            rows.append(failureNote(failure))
        }
        if local != .settling, store.unlockingSandboxEscapeID == record.id {
            rows.append(ApprovalUI.progress(VerificationWords.waiting))
        } else if !choices.isEmpty {
            if record.sandboxEscape?.isFaithful == false {
                rows.append(ApprovalUI.text(SandboxEscapeCard.cannotShow, AskPageFonts.body, Palette.inkSoft))
            }
            let buttons: [UIView] = choices.compactMap { choice in
                if choice == .alwaysPrograms {
                    guard let details = record.sandboxEscape?.alwaysPrograms,
                          let option = record.option(id: choice.rawValue) else { return nil }
                    return alwaysProgramsRows(details, option: option)
                }
                if choice == .runOnce, record.isTapEnough, let option = record.option(id: choice.rawValue) {
                    return runOnceRows(option)
                }
                return ApprovalUI.capsule(choice.label, symbol: choice.requiresOwnerCheck ? nil : "xmark.circle",
                    ownerCheck: choice.requiresOwnerCheck ? ownerCheck : nil,
                    traits: traitCollection, kind: choice == .decline ? .primary : .secondary, enabled: answerTask == nil) { [weak self, record] in
                    self?.startAnswer(choice, on: record)
                }
            }
            rows.append(ApprovalUI.column(buttons))
        }
        return rows
    }

    private func startAnswer(_ choice: SandboxEscapeCard.Choice, on reviewed: ElicitationRecord, includeWorktrees: Bool? = nil) {
        guard answerTask == nil else { return }
        if choice != .alwaysPrograms { disarmAlwaysPrograms() }
        answerTask = Task { [weak self, store] in
            await store.answerSandboxEscape(choice, on: reviewed, includeWorktrees: includeWorktrees)
            self?.answerTask = nil
            if self?.isPresentingCard == true { self?.refreshContent() }
        }
        refreshContent()
    }

    /// "Run once" with a second tap to confirm instead of Face ID.
    private func runOnceRows(_ option: ElicitationRecord.Option) -> UIView {
        let choice = SandboxEscapeCard.Choice.runOnce
        let armed = store.isArmed(choiceID: choice.rawValue, cardKey: record.id)
        let button = ApprovalUI.capsule(choice.label, traits: traitCollection, enabled: answerTask == nil, armed: armed) { [weak self, record] in
            guard let self, answerTask == nil else { return }
            if armed {
                startAnswer(choice, on: record)
            } else {
                store.armSandboxEscapeRunOnce(on: record)
                refreshContent()
            }
        }
        guard armed else { return button }
        let hint = SandboxEscapeCard.runOnceHint
        button.accessibilityHint = hint
        return ApprovalUI.column([button, AskPageUI.caption(hint, symbol: "hand.tap.fill", font: scaled(AskPageFonts.body, for: .body), color: Palette.amber)], gap: 8)
    }

    private func alwaysProgramsRows(_ details: SandboxEscapeCard.AlwaysPrograms, option: ElicitationRecord.Option) -> UIView {
        let scope = details.worktrees.map { _ in includesWorktrees }
        let armed = store.isSandboxEscapeAlwaysArmed(on: record, includeWorktrees: scope)
        let button = ApprovalUI.capsule(SandboxEscapeCard.Choice.alwaysPrograms.label, ownerCheck: record.isTapEnough ? nil : ownerCheck,
            traits: traitCollection, enabled: answerTask == nil, armed: armed, longLabel: true) { [weak self, record] in
                guard let self, answerTask == nil else { return }
                if armed {
                    // Ignore a fast tap even if the answer task would have started after the pause.
                    guard store.canConfirmSandboxEscapeAlways(on: record, includeWorktrees: scope) else { return }
                    startAnswer(.alwaysPrograms, on: record, includeWorktrees: scope)
                } else {
                    store.armSandboxEscapeAlways(on: record, includeWorktrees: scope)
                    refreshContent()
                }
            }
        let font = scaled(AskPageFonts.body, for: .body)
        var rows: [UIView] = [button]
        if armed {
            var danger = option
            danger.group = ElicitationWireKeys.groupDanger
            let hint = ElicitationCardPresentation.armedHint(danger)
            button.accessibilityHint = hint
            rows.append(AskPageUI.caption(hint, symbol: "hand.tap.fill", font: font, color: Palette.amber))
        }
        rows.append(ApprovalUI.text(SandboxEscapeCard.alwaysProgramsWarning, font, Palette.brick))
        if let worktrees = details.worktrees {
            rows += [worktreesToggle(font: font), pathList(worktrees)]
        }
        return ApprovalUI.column(rows, gap: 8)
    }

    private func worktreesToggle(font: UIFont) -> UIView {
        let title = SandboxEscapeCard.otherWorktreesLabel
        let image = AskPageUI.symbol(includesWorktrees ? "checkmark.square.fill" : "square", font: font, color: Palette.ink)
        let mark = AskPageFixedView(image, width: font.lineHeight, height: font.lineHeight)
        let row = AskPageLine(leading: mark, body: ApprovalUI.text(title, font), topAligned: true)
        let content = ApprovalOffsetRow(row, top: 11, bottom: 11)
        return AskPageButton(title, content: content, enabled: answerTask == nil, traits: includesWorktrees ? .selected : []) { [weak self] in
            guard let self, answerTask == nil else { return }
            includesWorktrees.toggle()
            disarmAlwaysPrograms()
            refreshContent()
        }
    }

    private func failureNote(_ failure: ElicitationFailure) -> UIView {
        let computerName = store.displayComputerName(at: record.computer, fixtureName: fixtureComputerName)
        let note = Self.failureLine(failure, computerName: computerName, appAttestSupported: appAttestSupported, fingerprint: fingerprint)
        guard failure.requiresProductionPhone && appAttestSupported else {
            fingerprintTask?.cancel()
            fingerprintTask = nil
            return ApprovalUI.text(note.string, AskPageFonts.body, Palette.brick)
        }
        if fingerprintTask == nil {
            fingerprintTask = Task { [weak self, loadPhoneFingerprint] in
                let value = await loadPhoneFingerprint()
                guard let self, !Task.isCancelled else { return }
                fingerprint = value
                refreshContent()
            }
        }
        let literal = ApprovalUI.selectable(note.string, AskPageFonts.body, Palette.brick)
        literal.attributedText = note
        return literal
    }

    static func failureLine(_ failure: ElicitationFailure, computerName: String?,
                            appAttestSupported: Bool, fingerprint: String?) -> NSAttributedString {
        let body: [NSAttributedString.Key: Any] = [.font: AskPageFonts.body, .foregroundColor: Palette.brick]
        guard failure.requiresProductionPhone && appAttestSupported else { return NSAttributedString(string: failure.text, attributes: body) }
        let computer = computerName ?? "the computer"
        let note = NSMutableAttributedString(string: "\(computer) runs this command only after this phone proves it runs the official Alfonso app. On \(computer), run ", attributes: body)
        var code = body
        code[.font] = UIFont.monospacedSystemFont(ofSize: AskPageFonts.body.pointSize, weight: .regular)
        note.append(NSAttributedString(string: QRPairingModel.attestCommand(fingerprint), attributes: code))
        note.append(NSAttributedString(string: " and scan the code. You can still decline.", attributes: body))
        return note
    }
}

private final class SandboxEscapeCodeRow: UIView {
    private let number: UILabel
    private let code: SandboxEscapeCodeText
    private let gutter: CGFloat

    init(number: Int, shown: SandboxEscapeCard.CodeText, gutter: CGFloat) {
        self.gutter = gutter
        self.number = ApprovalUI.text(String(number), SandboxEscapeCodeText.font, ApprovalUI.Palette.inkFaint)
        self.number.textAlignment = .right
        code = SandboxEscapeCodeText(text: shown)
        super.init(frame: .zero)
        addSubview(self.number)
        addSubview(code)
        isAccessibilityElement = true
        accessibilityTraits = []
        accessibilityLabel = "\(number): \(shown.string)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: code.sizeThatFits(CGSize(width: max(0, size.width - gutter - 12), height: size.height)).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        number.frame = CGRect(x: 0, y: 0, width: gutter, height: SandboxEscapeCodeText.font.lineHeight)
        code.frame = CGRect(x: gutter + 12, y: 0, width: max(0, bounds.width - gutter - 12), height: bounds.height)
    }
}

/// Lays out the review copy of one real line. Explicit soft breaks keep
/// markers together and leave continuation rows without a gutter number.
final class SandboxEscapeCodeText: UITextView {
    typealias Code = SandboxEscapeCard.CodeText
    private let code: Code
    private let speaksValue: Bool
    private let codeFont: UIFont
    private let continuationIndent: Int
    private var drawnWidth: CGFloat?

    init(text: Code, speaksValue: Bool = false, font: UIFont? = nil, continuationIndent: Int = 0) {
        code = text
        self.speaksValue = speaksValue
        codeFont = font ?? Self.font
        self.continuationIndent = continuationIndent
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byClipping
        // Review punctuation and invisible characters in the marked drawing;
        // do not turn command lines into links or editable fields.
        // The numbered command row speaks its own content. Standalone code
        // follows its caption and speaks the full value without soft breaks.
        isAccessibilityElement = speaksValue
        if speaksValue { accessibilityTraits = .staticText }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override var accessibilityValue: String? {
        get { speaksValue ? code.string : super.accessibilityValue }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityFrame: CGRect {
        get {
            guard speaksValue, let attributedText else { return super.accessibilityFrame }
            let ink = attributedText.boundingRect(with: bounds.size, options: .usesLineFragmentOrigin, context: nil)
            return UIAccessibility.convertToScreenCoordinates(ink, in: self)
        }
        set { super.accessibilityFrame = newValue }
    }

    static var font: UIFont {
        .monospacedSystemFont(ofSize: AskPageFonts.body.pointSize, weight: .regular)
    }

    static var columnWidth: CGFloat { columnWidth(font) }

    private static func columnWidth(_ font: UIFont) -> CGFloat {
        (" " as NSString).size(withAttributes: [.font: font]).width
    }

    static func attributed(_ text: Code) -> NSAttributedString {
        attributed([text.tokens], font: font)
    }

    private static func attributed(_ rows: [[Code.Token]], font: UIFont, continuationIndent: CGFloat = 0) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        paragraph.baseWritingDirection = .leftToRight
        let override = NSWritingDirection.leftToRight.rawValue | NSWritingDirectionFormatType.override.rawValue
        let base: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: paragraph, .ligature: 0,
            .writingDirection: [NSNumber(value: override)], .foregroundColor: AgentPagePalette.UIColors.ink,
        ]
        // Indent the displayed rows without adding spaces to the text people can select.
        var continuation = base
        if continuationIndent > 0 {
            let indented = NSMutableParagraphStyle()
            indented.setParagraphStyle(paragraph)
            indented.firstLineHeadIndent = continuationIndent
            indented.headIndent = continuationIndent
            continuation[.paragraphStyle] = indented
        }
        let result = NSMutableAttributedString()
        for (index, row) in rows.enumerated() {
            let rowAttributes = index == 0 ? base : continuation
            for token in row {
                var attributes = rowAttributes
                switch token.style {
                case .marker: attributes[.foregroundColor] = AgentPagePalette.UIColors.brick
                case .underline:
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    attributes[.underlineColor] = AgentPagePalette.UIColors.amber
                case .visibleWhitespace: attributes[.foregroundColor] = AgentPagePalette.UIColors.inkSoft
                default: break
                }
                result.append(NSAttributedString(string: token.text, attributes: attributes))
            }
            if index < rows.count - 1 { result.append(NSAttributedString(string: "\n", attributes: rowAttributes)) }
        }
        return result
    }

    private static func wrapped(_ text: Code, width: CGFloat, font: UIFont, continuationIndent: Int) -> NSAttributedString {
        let pitch = columnWidth(font)
        let widths = text.tokens.map { token in
            switch token.style {
            case .marker, .underline:
                let measured = (token.text as NSString).size(withAttributes: [.font: font]).width
                return max(1, Int(ceil(measured / pitch - 0.0001)))
            default: return 1
            }
        }
        let minimumColumns = (widths.max() ?? 1) + continuationIndent
        let columns = max(minimumColumns, Int(min(width / pitch, CGFloat(Int32.max)).rounded(.down)))
        // Even after the indent, a narrow row must fit one complete token.
        let scale = min(1, width / (CGFloat(minimumColumns) * pitch))
        let rows = wrappedRows(text.tokens, widths: widths, columns: columns, continuationIndent: continuationIndent)
        let drawnFont = scale < 1 ? font.withSize(font.pointSize * scale) : font
        return attributed(rows, font: drawnFont, continuationIndent: CGFloat(continuationIndent) * columnWidth(drawnFont))
    }

    private static func wrappedRows(_ tokens: [Code.Token], widths: [Int], columns: Int, continuationIndent: Int) -> [[Code.Token]] {
        var rows: [[Code.Token]] = [[]]
        var rowColumn = 0
        var realColumn = 0
        func append(_ token: Code.Token, width: Int) {
            if rowColumn + width > columns {
                rows.append([])
                rowColumn = continuationIndent
            }
            rows[rows.count - 1].append(token)
            rowColumn += width
            realColumn += width
        }

        for (token, width) in zip(tokens, widths) {
            if token.style == .tab {
                let advance = 8 - realColumn % 8
                append(.init(text: "→", style: .visibleWhitespace), width: 1)
                for _ in 1..<advance { append(.init(text: " ", style: .padding), width: 1) }
            } else {
                append(token, width: width)
            }
        }

        for index in rows.indices {
            let positions = Array(rows[index].indices)
            if index > 0 { markEdgeSpaces(in: &rows[index], from: positions) }
            markEdgeSpaces(in: &rows[index], from: positions.reversed())
        }
        return rows
    }

    private static func markEdgeSpaces(in row: inout [Code.Token], from positions: some Sequence<Int>) {
        for index in positions {
            switch row[index].style {
            case .space: row[index] = .init(text: "·", style: .visibleWhitespace)
            case .padding: continue
            case .visibleWhitespace:
                if row[index].text == "→" { continue }
            default: return
            }
        }
    }

    private func drawText(width: CGFloat) {
        guard width.isFinite, width > 0, drawnWidth != width else { return }
        drawnWidth = width
        attributedText = Self.wrapped(code, width: width, font: codeFont, continuationIndent: continuationIndent)
    }

    override func layoutSubviews() {
        drawText(width: bounds.width)
        super.layoutSubviews()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        Self.proposedSize(width: size.width, lineHeight: codeFont.lineHeight) { width in
            drawText(width: width)
            return super.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        } ?? .zero
    }

    static func proposedSize(width: CGFloat?, lineHeight: CGFloat = font.lineHeight, measure: (CGFloat) -> CGFloat) -> CGSize? {
        guard let width, width.isFinite, width >= 0 else { return nil }
        return CGSize(width: width, height: ceil(max(measure(width), lineHeight)))
    }
}
