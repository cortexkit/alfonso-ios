import UIKit

/// Draw only the typed plan the model can verify. The model owns the signing
/// ceremony and its fresh-read checks, including every reason to refuse approval.
final class ConfigPlanCardView: ApprovalCardBody {
    private typealias Palette = AgentPagePalette.UIColors
    private let store: ElicitationStore
    private let fixtureComputerName: String?
    private var computer: String? { store.displayComputerName(at: record.computer, fixtureName: fixtureComputerName) }
    private let directory: AgentCreatureDirectory
    private let clock: (() -> Date)?
    private var registration: Task<Void, Never>?
    private var lastTiming: Timing?
    private var exactValuesShown = false
    private var model: ConfigPlanCardModel { store.configPlanModel(for: record) }

    init(store: ElicitationStore, record: ElicitationRecord, computerName: String? = nil,
         directory: AgentCreatureDirectory = .shared, clock: (() -> Date)? = nil) {
        self.store = store
        fixtureComputerName = computerName
        self.directory = directory
        self.clock = clock
        super.init(record: record)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func appeared() {
        guard store.configConsent.isEnabled, record.isPending else { return }
        registration = Task { [store, record] in _ = await store.currentConfigPlanRegistration(record) }
    }

    override func disappeared() {
        registration?.cancel()
        registration = nil
    }

    private struct Timing: Equatable { let expiry: String?; let expired: Bool }

    private func timing() -> Timing {
        let now = Int64((clock?() ?? Date()).timeIntervalSince1970 * 1_000)
        return Timing(expiry: record.isPending ? ElicitationCardPresentation.expiryLine(expiresAtMs: record.expiresAtMs, nowMs: now) : nil,
                      expired: record.expiresAtMs.map { now >= $0 } ?? false)
    }

    override func secondDidChange() {
        if record.isPending, lastTiming != timing() { refreshContent() }
    }

    override func rows() -> [UIView] {
        let model = model
        let timing = timing()
        lastTiming = timing
        var heading: [UIView] = [ApprovalUI.title(ConfigPlanCard.heading(computer: computer), traits: traitCollection)]
        if let expiry = timing.expiry { heading.append(ApprovalUI.expiry(expiry)) }
        var rows: [UIView] = [ApprovalUI.header(heading)]
        if let unverified = ElicitationUnverifiedLine.view(record) { rows.append(unverified) }
        if let plan = record.configPlan {
            for block in ConfigPlanCard.leadingBlocks(plan.sections, computer: computer) {
                rows.append(ApprovalUI.block(block.label, block.rows.map { ConfigPlanSectionRow(row: $0).view(traits: traitCollection) }))
            }
            if !plan.changes.isEmpty { rows += changes(plan) }
            for block in ConfigPlanCard.sectionBlocks(plan.sections, computer: computer, project: {
                ConfigPlanCard.projectName($0, directory: directory)
            }, workspace: { id in
                directory.workspaceNames[id].flatMap { ConfigPlanCard.isPlain($0, limit: ConfigPlanCard.idLimit) ? $0 : nil }
            }) {
                rows.append(ApprovalUI.block(block.label, block.rows.map {
                    ConfigPlanSectionRow(row: $0).view(traits: traitCollection)
                }, gap: 16))
            }
        } else {
            rows.append(ApprovalUI.block(nil, [ApprovalUI.warning(ConfigPlanCard.unreadable)]))
        }
        if let text = ConfigPlanCard.status(record, store: store) { rows.append(ApprovalUI.text(text)) }
        switch model.stage {
        case .approving: rows.append(ApprovalUI.progress(VerificationWords.waiting))
        case .answering: rows.append(ApprovalUI.progress(String(localized: .Elicitations.settingsSending)))
        case .choosing: break
        }
        if let notice = model.notice { rows.append(ApprovalUI.text(notice, AskPageFonts.body, Palette.brick)) }
        if let failure = store.failure, failure.cardKey == record.id {
            rows.append(ApprovalUI.text(failure.text, AskPageFonts.body, Palette.brick))
        }
        if record.isPending, store.canAnswer(record), model.stage == .choosing, !timing.expired {
            let blocker = model.approveBlocker(record, store: store, computer: computer)
            var actions: [UIView] = []
            if let blocker {
                actions.append(ApprovalUI.padded(ApprovalUI.text(blocker, AskPageFonts.meta, Palette.inkSoft), horizontally: 4))
            } else if model.offersApprove(record, store: store) {
                actions.append(ApprovalUI.capsule(String(localized: .Elicitations.actApprove), ownerCheck: model.ownerCheck,
                                                  traits: traitCollection, kind: .primary) { [model, record, store, computer] in
                    Task { await model.approve(record, store: store, computer: computer) }
                })
            }
            if model.offersDecline {
                actions.append(ApprovalUI.capsule(String(localized: .Elicitations.actDecline), symbol: "xmark.circle", traits: traitCollection,
                                                  kind: blocker == nil ? .secondary : .primary) { [store, record] in
                    Task { await store.declineConfigPlan(record) }
                })
            }
            if !actions.isEmpty { rows.append(ApprovalUI.column(actions)) }
        }
        return rows
    }

    /// The changes in words, each module in a box of its own, with the exact
    /// paths and values behind one tap. Without words they show at once.
    private func changes(_ plan: ConfigPlanCard.Plan) -> [UIView] {
        let heading = String(localized: .Elicitations.settingsChanges(count: plan.changes.count))
        let texts = record.configPlanTexts, traits = traitCollection
        let loosening = texts?.loosening ?? []
        let exact = { [computer, directory] in
            ConfigPlanTexts.first(Array(plan.changes.enumerated())) { loosening.contains($0.offset) }.map { index, change in
                ConfigPlanChangeRow(change: change, computer: computer, apply: plan.sections.apply, directory: directory,
                                    loosens: loosening.contains(index)).view(traits: traits)
            }
        }
        guard let modules = texts?.modules, !modules.isEmpty else { return [ApprovalUI.block(heading, exact(), gap: 16)] }
        let boxes = modules.map { module in
            AskPageCard(ApprovalUI.column([ApprovalUI.text(module.name, AskPageFonts.meta, Palette.inkSoft)]
                + module.rows.map { ConfigPlanTextRow(row: $0, directory: directory).view() }, gap: 14), radius: 18)
        }
        let toggle = ApprovalUI.disclosure(ConfigPlanTexts.exactValues, expanded: exactValuesShown, gap: 12, makeBody: { open in
            open ? ApprovalUI.column(exact(), gap: 16) : nil
        }, didToggle: { [weak self] in self?.exactValuesShown = $0 }, relayout: { [weak self] in self?.layoutDisclosure($0) })
        return [AskPageColumn([.init(view: AskPageUI.section(heading), inset: 2, fillsWidth: false),
                               .init(view: ApprovalUI.column(boxes + [AskPageCard(toggle, radius: 18)]), before: 8)])]
    }
}

/// One change in words, read as one sentence by VoiceOver.
@MainActor struct ConfigPlanTextRow {
    let row: ConfigPlanTexts.Row
    let directory: AgentCreatureDirectory

    func view() -> UIView {
        var views: [UIView] = [ApprovalUI.text(row.title, AskPageFonts.option), ApprovalUI.text("\(row.old) → \(row.new)")]
        var spoken = [String(localized: .Elicitations.settingsChangeSpoken(title: row.title, old: row.old, new: row.new))]
        if let project = row.projectID {
            let name = ConfigPlanCard.isPlain(project, limit: ConfigPlanCard.idLimit)
                ? ConfigPlanCard.projectName(project, directory: directory) : ConfigPlanCard.hiddenText
            let only = String(localized: .Elicitations.settingsOnlyIn(project: name))
            views.append(ApprovalUI.text(only, AskPageFonts.meta, ApprovalUI.Palette.inkSoft))
            spoken.append(only)
        }
        if row.loosens {
            views.append(Self.warning())
            spoken.append(ConfigPlanTexts.loosens)
        }
        return ApprovalAXGroup(ApprovalUI.column(views, gap: 3), spoken: spoken.joined(separator: ". "))
    }

    static func warning() -> UIView {
        AskPageUI.caption(ConfigPlanTexts.loosens, symbol: "exclamationmark.triangle", color: ApprovalUI.Palette.amber)
    }
}

/// Keep the value as a literal string; punctuation and Markdown syntax can
/// be part of the exact computer setting the reader is approving.
@MainActor struct ConfigPlanChangeRow {
    let change: ConfigPlanCard.Change
    let computer: String?
    /// The plan's "How it applies" facts, which can hold a live setting
    /// until its module restarts.
    var apply: ConfigPlanCard.Apply? = nil
    var directory: AgentCreatureDirectory = .shared
    var loosens = false

    var inlineValueText: String { "\(ConfigPlanCard.words(change.old)) → \(ConfigPlanCard.words(change.new))" }

    func view(traits: UITraitCollection) -> UIView {
        let module = ConfigPlanCard.moduleName(change.moduleID)
        var rows: [UIView] = [ApprovalUI.text(module, AskPageFonts.option)]
        if let project = change.projectID {
            let name = ConfigPlanCard.isPlain(project, limit: ConfigPlanCard.idLimit)
                ? ConfigPlanCard.projectName(project, directory: directory) : ConfigPlanCard.hiddenText
            rows.append(meta(String(localized: .Elicitations.settingsProject(project: name))))
        }
        let path = ConfigPlanCard.isPlain(change.path, limit: ConfigPlanCard.pathLimit) ? change.path : ConfigPlanCard.hiddenText
        let code = ApprovalUI.scaledFont(.callout, traits, monospaced: true)
        rows.append(settingsCode(path, font: code, expandedType: traits.preferredContentSizeCategory.isAccessibilityCategory))
        if change.old.isBoxed || change.new.isBoxed {
            rows.append(ConfigPlanValueBoxes(old: change.old, new: change.new).view(code: code))
        } else {
            rows.append(ApprovalUI.text(inlineValueText))
        }
        if let from = ConfigPlanCard.sourceWords(change.oldSource), let to = ConfigPlanCard.sourceWords(change.newSource) {
            rows.append(meta("\(from) → \(to)"))
        }
        if loosens { rows.append(ConfigPlanTextRow.warning()) }
        if let line = ConfigPlanCard.applyWords(for: change, in: apply, computer: computer) { rows.append(meta(line)) }
        return ApprovalUI.column(rows, gap: 4)
    }

    private func meta(_ value: String) -> UIView {
        ApprovalUI.text(value, AskPageFonts.meta, ApprovalUI.Palette.inkSoft)
    }
}

@MainActor private struct ConfigPlanValueBoxes {
    let old: ConfigPlanCard.Value
    let new: ConfigPlanCard.Value
    private static let oldLabel = String(localized: .Elicitations.settingsValueOld)
    private static let newLabel = String(localized: .Elicitations.settingsValueNew)

    func view(code: UIFont) -> UIView {
        ApprovalUI.column([box(Self.oldLabel, value: old, code: code), box(Self.newLabel, value: new, code: code)], gap: 8)
    }

    private static func text(_ value: ConfigPlanCard.Value) -> String {
        value == ConfigPlanCard.notSet ? String(localized: .Elicitations.settingsValueNone) : ConfigPlanCard.words(value)
    }

    static func spoken(old: ConfigPlanCard.Value, new: ConfigPlanCard.Value) -> String {
        "\(oldLabel): \(text(old))\n\(newLabel): \(text(new))"
    }

    private func box(_ title: String, value: ConfigPlanCard.Value, code: UIFont) -> UIView {
        let label = ApprovalUI.text(title, AskPageFonts.meta, ApprovalUI.Palette.inkSoft)
        let text: UIView = value == ConfigPlanCard.notSet ? ApprovalUI.text(Self.text(value)) :
            AskPageCard(ApprovalUI.selectable(Self.text(value), code), radius: 10, fill: ApprovalUI.Palette.paper, inset: 10)
        return ApprovalUI.column([label, text], gap: 4)
    }
}

@MainActor struct ConfigPlanSectionRow {
    let row: ConfigPlanCard.Row

    /// Joins the root that begins a path to the name after it, so a line never
    /// ends in a lone "/", "C:" or "\\". The joiners draw nothing, and the row speaks the
    /// text without them.
    static func keepingRoots(_ sentence: String) -> String {
        sentence.replacingOccurrences(of: " /", with: " /\u{2060}")
            .replacing(/\ ([A-Za-z]):([\\\/])/) { " \($0.1)\u{2060}:\u{2060}\($0.2)\u{2060}" }
            .replacingOccurrences(of: #" \\"#, with: " \\\u{2060}\\\u{2060}")
    }

    func view(traits: UITraitCollection) -> UIView {
        let code = ApprovalUI.scaledFont(.callout, traits, monospaced: true)
        var views: [UIView] = row.title.map { [ApprovalUI.text($0, AskPageFonts.option)] } ?? []
        var spoken = [row.title].compactMap { $0 }
        for line in row.lines {
            spoken.append(line.text)
            switch line.style {
            case .value: views.append(ApprovalUI.text(Self.keepingRoots(line.text)))
            case .detail: views.append(ApprovalUI.text(line.text, AskPageFonts.meta, ApprovalUI.Palette.inkSoft))
            case .code: views.append(settingsCode(line.text, font: code, expandedType: traits.preferredContentSizeCategory.isAccessibilityCategory))
            case let .valuePair(old, new):
                views.append(ApprovalUI.text(line.text))
                views.append(ConfigPlanValueBoxes(old: old, new: new).view(code: code))
                spoken.append(ConfigPlanValueBoxes.spoken(old: old, new: new))
            }
        }
        return ApprovalAXGroup(ApprovalUI.column(views, gap: 4), spoken: row.accessibilityText ?? spoken.joined(separator: "\n"))
    }
}

@MainActor private func settingsCode(_ text: String, font: UIFont, expandedType: Bool) -> ApprovalLiteralText {
    let view = ApprovalUI.selectable(text, font)
    let paragraph = NSMutableParagraphStyle()
    // Do not draw any character that is not part of the reviewed identifier.
    paragraph.lineBreakMode = .byCharWrapping
    paragraph.hyphenationFactor = 0
    paragraph.lineSpacing = expandedType ? 0 : 2
    view.textContainer.lineBreakMode = .byCharWrapping
    view.attributedText = NSAttributedString(string: text, attributes: [
        .font: font, .foregroundColor: ApprovalUI.Palette.ink, .paragraphStyle: paragraph,
    ])
    return view
}
