import SignedKit
import UIKit

/// "Confirm…", "Allow again…" and plugins that are turned on: every sentence that is signed, the computers, and one press that asks who it
/// is.
///
/// Everything about what is signed comes from the bytes themselves. The button stands below all of it and works only while
/// all of it is there. What the person has read is what they say yes to: if anything else comes, they're asked anew.
final class PermissionSigningSheet: MenuScrollPage {
    private let signing: RecordSigning
    private let names: () -> ComputerDisplayNames
    private let directory: AgentCreatureDirectory
    private let ownerCheck: DeviceOwnerCheck
    private var work: Task<Void, Never>?
    /// Waits for the moment at which it's too late to sign, because nothing else would draw the sheet again then.
    private var cutoff: Task<Void, Never>?
    private var measuredHeight: CGFloat = 400
    private var closing = false

    init(_ signing: RecordSigning, names: @escaping () -> ComputerDisplayNames, directory: AgentCreatureDirectory = .shared,
         ownerCheck: DeviceOwnerCheck = .current()) {
        self.signing = signing
        self.names = names
        self.directory = directory
        self.ownerCheck = ownerCheck
        super.init()
        signing.isShown = { [weak self] in self?.viewIfLoaded?.window != nil }
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 28 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    func present(from presenter: UIViewController) {
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 400 }])
        // A form in a regular width, where a sheet's own height doesn't count.
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: Self.confirmationForm.width, height: measuredHeight)
        presenter.present(self, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.alwaysBounceVertical = false
        // Records that are signed already aren't prepared a second time, nor are those that were read before the sheet came.
        if !signing.isUnsettled, signing.content == nil { run { await $0.prepare() } }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cutoff?.cancel()
        // What is signed is still settled, and what was sent is still read.
        if !signing.isUnsettled, !signing.isOver { work?.cancel() }
        signing.sheetIsGone()
    }

    /// `RecordSigning` does one step at a time and ignores a call that comes while another one runs. So a second tap is never queued.
    private func run(_ step: @escaping (RecordSigning) async -> Void) {
        work = Task { [signing] in await step(signing) }
    }

    private func followTime() {
        cutoff?.cancel()
        guard signing.stage == .ready, let end = signing.cutoffMs, signing.nowMs < end else { return }
        cutoff = Task { [weak self] in
            // In short steps, because somebody can set the phone's clock meanwhile.
            while let left = self.map({ end - $0.signing.nowMs }), left > 0 {
                do { try await Task.sleep(for: .milliseconds(min(left, 60_000))) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    override func refresh() {
        super.refresh()
        followTime()
        if signing.isOver, !closing {
            closing = true
            dismiss(animated: true)
        }
        let height = scroll.contentSize.height
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        preferredContentSize.height = height
        sheetPresentationController?.invalidateDetents()
    }

    // MARK: Drawing

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        isModalInPresentation = signing.isBusy
        let layout = Layout(width: width, category: category, directory: directory, names: names())
        let content = signing.content
        var boxes = [MenuBox.text(signing.title, PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width, header: true)]
        if let line = signing.savedLine { boxes.append(layout.soft(line).inset(top: 10)) }
        if let line = signing.changeLine { boxes.append(layout.problem(line)) }
        if let content { boxes += parts(content, layout) }
        if let rows, rows.changed > 0, signing.stage != .stopped(PermissionSigningWords.changed, again: nil) {
            boxes.append(layout.problem(PermissionSigningWords.someChanged(rows.changed)))
        }
        boxes += signing.notices.map(layout.problem)
        // It's closing, and there's nothing left to press.
        if signing.isOver { return boxes }
        switch signing.stage {
        case .reading:
            let reading = MenuBox.spinner(PaperPalette.inkSoft, category: category)
            boxes.append(.line([reading, layout.soft(PermissionSigningWords.reading, width: width - reading.size.width - 8)], gap: 8).inset(top: 16))
            boxes.append(cancel(layout, String(localized: .Permissions.cancel)))
        case .ready, .verifying, .sending:
            guard let content else { break }
            boxes += blocked(layout)
            boxes.append(yes(content, layout))
            boxes.append(cancel(layout, String(localized: .Permissions.cancel)))
        case let .stopped(line, again):
            boxes.append(layout.problem(line))
            if let again {
                boxes.append(layout.button(PermissionSigningWords.tryAgain, primary: true) { [weak self] in
                    self?.run { again == .prepare ? await $0.prepare() : await $0.sendAgain() }
                }.inset(top: 20))
            }
            boxes.append(cancel(layout, again == nil ? String(localized: .Permissions.verifyClose) : String(localized: .Permissions.cancel), top: again == nil ? 20 : 10))
        case .done: break
        }
        return boxes
    }

    /// The rows of the Permissions page, if it's about them.
    private var rows: PermissionSigning? { signing as? PermissionSigning }

    private func parts(_ content: RecordSigning.Content, _ layout: Layout) -> [MenuBox] {
        var boxes: [MenuBox] = []
        if signing.purpose == .confirm {
            boxes.append(layout.soft(PermissionSigningWords.confirmReason(content.count, computer: signing.computer.name, check: ownerCheck))
                .inset(top: 10))
        }
        // A permission for a plugin has no end, which the reader makes sure of, so there's nothing to say about it.
        boxes += layout.cards(content, showsEnd: signing.purpose != .turnOn)
        guard let rows else { return boxes }
        if content.belongsTogether {
            boxes.append(layout.soft(PermissionSigningWords.belongTogether(rows.action, content.count)).inset(top: 12))
        }
        if rows.action == .lift {
            let computers = content.parts.first?.computers.map(layout.computers)
            boxes.append(layout.soft(PermissionSigningWords.liftEffect(content.who, computers: computers)).inset(top: 12))
        }
        if rows.left > 0 { boxes.append(layout.soft(PermissionSigningWords.left(rows.left)).inset(top: 12)) }
        return boxes
    }

    private func blocked(_ layout: Layout) -> [MenuBox] {
        guard signing.stage == .ready else { return [] }
        guard let blocker = signing.blocker else { return [] }
        // The blocker's own sentence for this is about a card.
        let line = layout.problem(blocker == .unreadable ? PermissionSigningWords.unreadable : blocker.line(computer: signing.computer.name))
        guard blocker.canTryAgain else { return [line] }
        return [line, layout.link(PermissionSigningWords.tryAgain) { [weak self] in Task { await self?.signing.registerKey() } }]
    }

    private func yes(_ content: RecordSigning.Content, _ layout: Layout) -> MenuBox {
        let title: String
        switch signing.stage {
        case .verifying: title = VerificationWords.waiting
        case .sending: title = PermissionSigningWords.sending(signing.purpose)
        default: title = PermissionSigningWords.button(signing.purpose, check: ownerCheck)
        }
        let reason = signing.title
        return layout.button(title, primary: true, symbol: signing.isBusy ? nil : ownerCheck.symbol, enabled: signing.canSign) { [weak self] in
            // What was drawn with this button is what the person says yes to. The press is taken at once, so a second one does nothing.
            guard let self else { return }
            // Something that isn't observed is different now, such as the time. The sheet then says why it can't be signed.
            guard signing.take(content) else { return refresh() }
            run { await $0.sign(reason: reason) }
        }.inset(top: 20)
    }

    private func cancel(_ layout: Layout, _ title: String, top: CGFloat = 10) -> MenuBox {
        layout.button(title, enabled: !signing.isBusy) { [weak self] in self?.dismiss(animated: true) }.inset(top: top)
    }
}

private extension PermissionSigningSheet {
    @MainActor
    struct Layout {
        private static let padding: CGFloat = 16
        let width: CGFloat
        let category: UIContentSizeCategory
        let directory: AgentCreatureDirectory
        let names: ComputerDisplayNames
        private var inside: CGFloat { max(1, width - 2 * Self.padding) }
        private var words: ChoicePermissionLines {
            ChoicePermissionLines(traits: UITraitCollection(preferredContentSizeCategory: category), names: names, directory: directory)
        }

        func soft(_ text: String, width: CGFloat? = nil) -> MenuBox {
            .text(text, PaperText.font(.subheadline, category: category), PaperPalette.inkSoft, width: width ?? self.width)
        }

        func problem(_ text: String) -> MenuBox {
            MenuBox.text(text, PaperText.font(.subheadline, category: category, weight: .semibold), PaperPalette.brick, width: width).inset(top: 14)
        }

        func link(_ title: String, perform: @escaping () -> Void) -> MenuBox {
            let text = MenuBox.text(title, PaperText.font(.subheadline, category: category, weight: .semibold), PaperPalette.info, width: width)
            let vertical = max(6, ceil((44 - text.size.height) / 2))
            return text.inset(top: vertical, bottom: vertical).action(title, perform: perform)
        }

        func button(_ title: String, primary: Bool = false, symbol: String? = nil, enabled: Bool = true,
                    perform: @escaping () -> Void) -> MenuBox {
            let style = PaperButton.Style(kind: primary ? .primary : .quiet)
            let height = max(44, PaperButton.height(for: title, width: width, category: category, style: style, symbol: symbol))
            return MenuBox(size: CGSize(width: width, height: height)) {
                let button = PaperButton(title, symbol: symbol, style: style, action: perform)
                button.isEnabled = enabled
                return button
            }
        }

        func computers(_ computers: [SignedCard.Computer]) -> [String] { words.computers(computers) }

        /// One card for the sentences that have the same computers and the same end.
        func cards(_ content: RecordSigning.Content, showsEnd: Bool) -> [MenuBox] {
            var groups: [(sentences: [RecordSigning.Content.Sentence], ends: [String])] = []
            for part in content.parts {
                let ends = [part.computers.map { ChoicePermissionLines.on(computers($0)) } ?? String(localized: .Permissions.permOnAllComputers),
                            showsEnd ? part.lasts.map(ChoicePermissionLines.lasts) : nil,
                            // A confirmation always takes the place of the one that it confirms.
                            part.replaces > 1 ? ChoicePermissionLines.replaces(part.replaces) : nil].compactMap(\.self)
                if groups.last?.ends == ends { groups[groups.count - 1].sentences += part.sentences } else { groups.append((part.sentences, ends)) }
            }
            return groups.enumerated().map { index, group in
                let rows = group.sentences.enumerated().flatMap { index, sentence in
                    // The library has put an id behind each name that needs one, and says here what the sentence had no room for.
                    var rows = [self.sentence(sentence)] + sentence.line.leavesOut.map { small($0, folderOf: sentence.holder) }
                    // Sentences about the same thing that follow each other have its id once, below the last of them.
                    let next = group.sentences.indices.contains(index + 1) ? group.sentences[index + 1].exactID : nil
                    if let id = sentence.exactID, id != next { rows.append(exact(id)) }
                    return rows
                }
                return MenuBox.column(rows + group.ends.map(small), gap: 5, width: inside)
                    .inset(x: Self.padding, top: 14, bottom: 14, width: width).card(.paper).inset(top: index == 0 ? 16 : 10)
            }
        }

        private func small(_ text: String, folderOf holder: SignedCard.Holder?) -> MenuBox {
            let drawn = ChoicePermissionLines.breaking(text, folderOf: holder)
            let box = small(drawn)
            return drawn == text ? box : box.combined(text)
        }

        private func exact(_ id: String) -> MenuBox {
            let size = PaperText.font(.footnote, category: category).pointSize
            return .text(id, .monospacedSystemFont(ofSize: size, weight: .regular), PaperPalette.inkSoft, width: inside)
        }

        private func small(_ text: String) -> MenuBox {
            .text(text, PaperText.font(.footnote, category: category), PaperPalette.inkSoft, width: inside)
        }

        private func sentence(_ sentence: RecordSigning.Content.Sentence) -> MenuBox {
            let body = PaperText.font(.subheadline, category: category), text = sentence.line.text
            let drawn = ChoicePermissionLines.breaking(text, folderOf: sentence.holder)
            guard let name = sentence.holder?.name?.shown, text.hasPrefix(name) else {
                let box = MenuBox.text(drawn, body, PaperPalette.ink, width: inside)
                return drawn == text ? box : box.combined(text)
            }
            return AnswerHistoryLayout.runs([(name, PaperText.font(.subheadline, category: category, weight: .semibold), PaperPalette.ink),
                                             (String(text.dropFirst(name.count)), body, PaperPalette.ink)], width: inside)
        }
    }
}
