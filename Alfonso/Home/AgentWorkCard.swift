import Observation
import SignedKit
import UIKit

/// Opens the same work card as the Work tab, using the current agent's history.
@MainActor
final class WakeWorkItemOpener {
    private let model: AgentDetailsModel
    private let show: (AgentWorkEntry) -> Void
    private let toast: (String) -> Void
    private var pending: Set<String> = []

    init(model: AgentDetailsModel, show: @escaping (AgentWorkEntry) -> Void, toast: @escaping (String) -> Void) {
        self.model = model
        self.show = show
        self.toast = toast
    }

    func open(_ id: String) {
        guard !pending.contains(id) else { return }
        if let entry = model.entry(id: id) {
            show(entry)
            return
        }
        pending.insert(id)
        Task { [weak self, model] in
            let succeeded = await model.refreshResult()
            guard let self else { return }
            pending.remove(id)
            if !succeeded {
                toast(String(localized: .Home.workNotLoaded))
            } else if let entry = model.entry(id: id) {
                show(entry)
            } else {
                toast(String(localized: .Home.workItemGone))
            }
        }
    }
}

/// The detail sheet for one entry, shared by the Work tab and work wake-ups.
@MainActor
final class AgentWorkCard: UIViewController {
    private let entryID: String
    private let entryKind: String?
    private let model: AgentDetailsModel
    private let tint: CreatureTint
    private let loadSessionDetails: (AgentWorkEntry) -> WorkSessionDetailsLoader?
    private let openTranscript: (AgentWorkEntry) -> (() -> Void)?
    private let now: () -> Date
    private let sleep: @MainActor (Duration) async -> Void
    private let scroll = UIScrollView()
    private let column = UIStackView()
    private lazy var missing = text(String(localized: .Home.workGone), font: Self.meta, color: Palette.inkFaint)
    private var details: WorkSessionDetails?
    private var detailsUnreadable = false
    private var expanded = false
    private var rendered: Content?
    private var observationArmed = false
    private var appeared = false
    private var read: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private let names: WorkerControlWords.Names
    private let timing: WorkerControl.Timing
    private let announce: (String) -> Void
    /// Pausing, resuming and stopping this work, while the card shows. Nil for work that can't be controlled.
    private(set) var control: WorkerControl?
    private var controlledClient = 0
    /// Whether the computer has offered such controls since the card opened.
    private var isControlled = false
    private var spokenState: String?
    private var spokenNotice: String?
    private var question: WorkerStopQuestion?
    private lazy var buttons: WorkerCardButtonsView = {
        let buttons = WorkerCardButtonsView(tint: tint.accentColor) { [timing] in timing.now() }
        buttons.openTranscript = { [weak self] in
            guard let self, let entry else { return }
            openTranscript(entry)?()
        }
        buttons.press = { [weak self] action, mark in self?.control?.press(action, drawnFor: mark) }
        return buttons
    }()

    static let detailsRefresh: Duration = .seconds(30)

    private var laidOutWidth: CGFloat = 0

    init(entryID: String, entryKind: String? = nil, model: AgentDetailsModel, tint: CreatureTint,
         loadSessionDetails: @escaping (AgentWorkEntry) -> WorkSessionDetailsLoader? = { _ in nil },
         openTranscript: @escaping (AgentWorkEntry) -> (() -> Void)? = { _ in nil },
         names: WorkerControlWords.Names = .init(), timing: WorkerControl.Timing = .steady,
         announce: @escaping (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) },
         now: @escaping () -> Date = Date.init,
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.entryID = entryID
        self.entryKind = entryKind
        self.model = model
        self.tint = tint
        self.loadSessionDetails = loadSessionDetails
        self.openTranscript = openTranscript
        self.names = names
        self.timing = timing
        self.announce = announce
        self.now = now
        self.sleep = sleep
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.detents = [.medium(), .large()]
        sheetPresentationController?.prefersGrabberVisible = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        scroll.showsVerticalScrollIndicator = false
        scroll.delaysContentTouches = false
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitDisplayScale.self]) { (view: Self, _) in
            view.rendered = nil
            view.refresh(buttonsAfresh: true)
        }
        column.spacing = 22
        column.axis = .vertical
        view.addSubview(scroll)
        view.addSubview(missing)
        scroll.addSubview(column)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        column.translatesAutoresizingMaskIntoConstraints = false
        missing.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 22),
            column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -22),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 28),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32),
            column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -44),
            missing.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            missing.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            missing.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -52),
        ])
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.width != laidOutWidth else { return }
        laidOutWidth = view.bounds.width
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !appeared else { return }
        appeared = true
        followControl()
        observe()
        refresh()
        read = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let load = self?.loader() else { return }
                do {
                    let details = try await load()
                    guard !Task.isCancelled else { return }
                    self?.showDetails(details)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.showReadFailure()
                }
                guard self?.entry.map(AgentHistoryPresentation.isRunning) == true else { return }
                await sleep(Self.detailsRefresh)
            }
        }
        clock = Task { [weak self, sleep] in
            while !Task.isCancelled {
                await sleep(Self.detailsRefresh)
                guard !Task.isCancelled, let self else { return }
                refresh()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        read?.cancel()
        read = nil
        clock?.cancel()
        clock = nil
        control?.close()
        control = nil
        question = nil
    }

    /// Follows what can be done with the worker, on the computer that the Fonso is on now.
    private func followControl() {
        guard appeared else { return }
        if control != nil, controlledClient != model.clientChanges {
            control?.close()
            control = nil
        }
        if control == nil, entry?.kind == "mason" {
            controlledClient = model.clientChanges
            control = WorkerControl(client: model.client, timing: timing) { [model] in await model.refreshAfterChange() }
            control?.open()
        }
        control?.show(entry)
    }

    private var entry: AgentWorkEntry? { model.entry(id: entryID, kind: entryKind) }
    private func loader() -> WorkSessionDetailsLoader? { entry.flatMap(loadSessionDetails) }

    private func showDetails(_ details: WorkSessionDetails) {
        self.details = details
        detailsUnreadable = false
        refresh()
    }

    private func showReadFailure() {
        // A later failure must not replace counts the sheet already showed.
        if details == nil { detailsUnreadable = true; refresh() }
    }

    private func observe() {
        guard appeared, !observationArmed else { return }
        observationArmed = true
        withObservationTracking {
            if let entry { _ = model.receivedAt[entry.key]; _ = openTranscript(entry) }
            _ = control?.view
            _ = control?.reading
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observationArmed = false
                self.followControl()
                self.observe()
                if self.appeared { self.refresh() }
            }
        }
    }

    private struct Content: Equatable {
        let entry: AgentWorkEntry?
        let details: WorkSessionDetails?
        let detailsUnreadable: Bool
        let hasButtons: Bool
        let state: WorkerControlWords.State?
        /// Why it's paused or hasn't started yet.
        let stillReason: String?
        let failure: TroubleNote?
        /// How wide the failure is drawn. Without one the card follows its width by itself.
        let failureWidth: CGFloat
        let expanded: Bool
        let times: [String]
    }

    private func refresh(buttonsAfresh: Bool = false) {
        let entry = entry
        let control = control?.view ?? WorkerRules.View()
        let open = entry.flatMap(openTranscript)
        let times = entry.map { timeRows($0, now: now()) } ?? []
        let state = entry.map { WorkerControlWords.state(of: $0, control: control.state, names: names) }
        let running = entry.map(AgentHistoryPresentation.isRunning) ?? false
        let choice = WorkerCardButtons(
            view: control, isAnswered: self.control?.reading == .answered, isPaused: state?.tone == .paused,
            opening: open == nil ? nil : entry.map { AgentHistoryPresentation.opening(of: $0, running: running || $0.status == "paused") },
            notice: control.notice.map { WorkerControlWords.notice($0, names: names) })
        buttons.show(choice, afresh: buttonsAfresh)
        showQuestion(control.question)
        speak(state?.word, notice: choice.notice)
        let failure = entry.flatMap { AgentHistoryPresentation.failure(of: $0, on: names.computer) }
        let content = Content(entry: entry, details: details, detailsUnreadable: detailsUnreadable, hasButtons: !choice.isEmpty,
                              state: state, stillReason: entry.flatMap {
                                  WorkerControlWords.pausedReason($0, control: control.state) ?? AgentHistoryPresentation.waitReason($0, on: names.computer, now: now())
                              },
                              failure: failure, failureWidth: failure == nil ? 0 : max(0, view.bounds.width - 44),
                              expanded: expanded, times: times.flatMap { [$0.0, $0.1] })
        guard content != rendered else { return }
        rendered = content
        for row in column.arrangedSubviews { row.removeFromSuperview() }
        missing.isHidden = entry != nil
        scroll.isHidden = entry == nil
        guard let entry, let state else { return }
        column.addArrangedSubview(header(entry, state: state))
        column.addArrangedSubview(selectable(AgentHistoryPresentation.title(of: entry),
                                             font: .systemFont(ofSize: 21, weight: .semibold)))
        if let failure, content.failureWidth > 0 { column.addArrangedSubview(reason(failure, width: content.failureWidth)) }
        if content.hasButtons { column.addArrangedSubview(buttons) }
        if let brief = AgentHistoryPresentation.prompt(of: entry) { column.addArrangedSubview(prompt(brief)) }
        if let reason = content.stillReason {
            let label = text(reason, font: Self.meta, color: AgentPagePalette.UIColors.inkSoft)
            label.numberOfLines = entry.wait == nil ? 2 : 0
            column.addArrangedSubview(stack(.vertical, spacing: 0, alignment: .leading, [label]))
        }
        if let name = AgentHistoryPresentation.modelName(entry)
            ?? details?.model.map(AgentHistoryPresentation.modelName) {
            facts(String(localized: .Home.workModel), rows: [name.provider.map { (String(localized: .Home.workProvider), $0) }, (String(localized: .Home.workModel), name.model),
                                 name.variant.map { (String(localized: .Home.workVariant), $0) }].compactMap { $0 })
        }
        if let usage = details?.usage {
            facts(AgentHistoryPresentation.tokensHeading, rows: AgentHistoryPresentation.tokenRows(usage))
        } else if detailsUnreadable {
            column.addArrangedSubview(note(String(localized: .Home.workTokensUnread)))
        }
        facts(String(localized: .Home.workTime), rows: times)
        column.addArrangedSubview(selectable(entry.id, font: .monospacedSystemFont(ofSize: 11, weight: .regular),
                                             color: AgentPagePalette.UIColors.inkFaint))
    }

    /// The question stands over the card for as long as the rules have one.
    private func showQuestion(_ asked: WorkerRules.Question?) {
        if let asked {
            if let question {
                question.show(asked)
            } else {
                let sheet = WorkerStopQuestion(asked, fonso: names.fonso, onStop: { [weak self] shown in self?.control?.confirm(shown) },
                                               onClose: { [weak self] in self?.control?.dismissQuestion() })
                question = sheet
                present(sheet, animated: true)
            }
        } else if let question {
            self.question = nil
            if question.presentingViewController != nil { question.dismiss(animated: true) }
        }
    }

    /// Tells VoiceOver once when the state or the notice is another one. While the computer is being asked again, the state can still
    /// become more exact ("Paused", then "Paused by you"), so it waits for that answer.
    private func speak(_ state: String?, notice: String?) {
        guard let control else { return }
        if control.view.reserves { isControlled = true }
        let isSettled = control.reading != .asked
        guard isControlled, let before = spokenState else {
            spokenState = state
            return
        }
        var news: [String] = []
        if isSettled, let state, state != before {
            spokenState = state
            news.append(state)
        }
        if notice != spokenNotice {
            spokenNotice = notice
            if let notice { news.append(notice) }
        }
        if !news.isEmpty { announce(news.joined(separator: ". ")) }
    }

    private static let meta = PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true)
    private typealias Palette = AgentPagePalette.UIColors

    private func header(_ entry: AgentWorkEntry, state: WorkerControlWords.State) -> UIView {
        // Open work whose run is paused shows the pause mark, not the live dot.
        let running = state.tone == .running
        let kind = AgentHistoryPresentation.kindName(entry.kind)
        let badge = UIView()
        let image = UIImageView(image: UIImage(systemName: AgentHistoryPresentation.kindSymbol(entry.kind),
                                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 18.4, weight: .semibold)))
        image.frame = CGRect(x: 0, y: 0, width: 46, height: 46)
        image.contentMode = .center
        image.tintColor = running ? tint.accentColor : Palette.inkSoft
        image.isAccessibilityElement = false
        badge.addSubview(image)
        badge.backgroundColor = running ? tint.accentColor.withAlphaComponent(0.15) : Palette.ink.withAlphaComponent(0.06)
        badge.layer.cornerRadius = 23
        badge.isAccessibilityElement = true
        badge.accessibilityLabel = kind
        badge.accessibilityTraits = .image
        badge.widthAnchor.constraint(equalToConstant: 46).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 46).isActive = true

        let tone = state.tone
        let color: UIColor = switch tone {
        case .running: tint.accentColor
        case .failed: Palette.brick
        case .succeeded, .paused, .other: Palette.inkSoft
        case .stopped: Palette.inkFaint
        }
        let mark: UIView
        if running {
            let dot = PulseHaloView()
            dot.backgroundColor = tint.accentColor
            dot.layer.cornerRadius = 3.5
            dot.configure(color: tint.accentColor, alpha: 0.3, scale: 2, animates: !UIAccessibility.isReduceMotionEnabled)
            dot.widthAnchor.constraint(equalToConstant: 7).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 7).isActive = true
            mark = dot
        } else {
            let symbol = AgentHistoryPresentation.toneSymbol(tone)
            let icon = WorkCardResultImage(image: UIImage(systemName: symbol,
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)))
            icon.tintColor = color
            icon.isAccessibilityElement = true
            let symbolLabel: String = switch tone {
            case .paused: String(localized: .Home.workSignPaused)
            case .succeeded: String(localized: .Home.workSignSucceeded)
            case .failed: String(localized: .Home.contextWarning)
            case .stopped: String(localized: .Home.workSignStopped)
            case .running, .other: symbol
            }
            icon.accessibilityLabel = symbolLabel
            icon.accessibilityTraits = tone == .succeeded ? [.image, .selected] : .image
            mark = icon
        }
        let result = stack(.horizontal, spacing: running ? 6 : 4, alignment: .center, [
            mark, text(state.word, font: Self.meta, color: color),
        ])
        let summary = stack(.vertical, spacing: 4, alignment: .leading, [
            text(kind, font: PaperText.font(13, weight: .semibold, design: .rounded), color: Palette.inkSoft), result,
        ])
        let spacer = UIView()
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true
        let row = stack(.horizontal, spacing: 12, alignment: .center, [badge, summary, spacer])
        row.setCustomSpacing(0, after: summary)
        if let score = entry.score {
            let amount = AgentHistoryPresentation.score(score)
            let scoreView = stack(.vertical, spacing: 2, alignment: .center, [
                text(amount, font: PaperText.font(26, weight: .bold, design: .rounded, monoDigits: true), color: tint.accentColor),
                heading(String(localized: .Home.workScoreLabel), color: Palette.inkFaint),
            ])
            scoreView.isAccessibilityElement = true
            scoreView.accessibilityLabel = String(localized: .Home.workScoreSpoken(score: amount))
            scoreView.accessibilityTraits = .staticText
            row.setCustomSpacing(0, after: spacer)
            row.addArrangedSubview(scoreView)
        }
        return row
    }

    /// Why the work failed, below its title.
    private func reason(_ failure: TroubleNote, width: CGFloat) -> UIView {
        let category = traitCollection.preferredContentSizeCategory, color = AgentPagePalette.UIColors.inkSoft
        let box = failure.box(.subheadline, color, width: width, category: category) {
            .text($0, PaperText.font(.subheadline, category: category), color, width: width)
        }
        let view = box.make()
        view.heightAnchor.constraint(equalToConstant: box.size.height).isActive = true
        view.widthAnchor.constraint(equalToConstant: box.size.width).isActive = true
        return stack(.vertical, spacing: 0, alignment: .leading, [view])
    }

    private func prompt(_ brief: String) -> UIView {
        let text = selectable(brief, font: .systemFont(ofSize: 15), lines: expanded ? 0 : AgentWorkPrompt.foldedLines)
        let box = stack(.vertical, spacing: 0, alignment: .fill, [text])
        setMargins(box, top: 14, horizontal: 14, bottom: 14)
        let section = stack(.vertical, spacing: 8, alignment: .fill, [headed(String(localized: .Home.workBrief)), card(box)])
        if !expanded, AgentWorkPrompt.isLong(brief) {
            let button = WorkCardMoreButton { [weak self] in
                self?.expanded = true
                self?.refresh()
            }
            section.addArrangedSubview(stack(.vertical, spacing: 0, alignment: .leading, [button]))
        }
        return section
    }

    private func facts(_ title: String, rows: [(String, String)]) {
        guard !rows.isEmpty else { return }
        let grid = stack(.vertical, spacing: 0, alignment: .fill, [])
        // A one-pixel divider at standard sizes becomes a full point at
        // accessibility sizes so the separators remain visible.
        let divider = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            ? 1 : 1 / max(1, traitCollection.displayScale)
        for (index, pair) in rows.enumerated() {
            if index > 0 {
                let line = UIView()
                line.backgroundColor = Palette.hairline
                line.heightAnchor.constraint(equalToConstant: divider).isActive = true
                grid.addArrangedSubview(line)
            }
            let value = selectable(pair.1, font: .systemFont(ofSize: 14, weight: .medium))
            value.textAlignment = .right
            let row = WorkCardFactRow(arrangedSubviews: [
                text(pair.0, font: PaperText.font(14, weight: .medium, design: .rounded), color: Palette.inkSoft),
                UIView(), value,
            ])
            row.axis = .horizontal
            row.spacing = 12
            row.alignment = .top
            row.setCustomSpacing(0, after: row.arrangedSubviews[1])
            setMargins(row, top: 11, horizontal: 14, bottom: 11)
            row.isAccessibilityElement = true
            row.accessibilityLabel = "\(pair.0), \(pair.1)"
            row.accessibilityTraits = .staticText
            grid.addArrangedSubview(row)
        }
        column.addArrangedSubview(stack(.vertical, spacing: 10, alignment: .fill, [headed(title), card(grid)]))
    }

    private func heading(_ title: String, color: UIColor = Palette.inkSoft) -> UILabel {
        let title = title.inCapitals
        let font = PaperText.font(12, weight: .bold, design: .rounded)
        let label = text(title, font: font, color: color)
        label.attributedText = NSAttributedString(string: title, attributes: PaperText.attributes(font: font, tracking: 1.1))
        return label
    }

    private func headed(_ title: String) -> UIView { insetLabel(heading(title)) }

    private func note(_ title: String) -> UIView { insetLabel(text(title, font: Self.meta, color: Palette.inkFaint)) }

    private func insetLabel(_ label: UILabel) -> UIView {
        let row = stack(.vertical, spacing: 0, alignment: .leading, [label])
        setMargins(row, top: 0, horizontal: 2, bottom: 0)
        return row
    }

    private func card(_ content: UIView) -> UIView {
        let surface = PaperSurface(style: .warm(radius: 16))
        surface.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            content.topAnchor.constraint(equalTo: surface.topAnchor),
            content.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
        ])
        return surface
    }

    private func text(_ string: String, font: UIFont, color: UIColor) -> UILabel {
        let label = PaperText.label(string, color: color)
        label.font = font
        return label
    }

    private func selectable(_ text: String, font: UIFont, color: UIColor = Palette.ink, lines: Int = 0) -> UITextView {
        let view = WorkCardCopyText()
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.maximumNumberOfLines = lines
        view.textContainer.lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
        view.font = font
        view.text = text
        view.textColor = color
        view.isAccessibilityElement = true
        view.accessibilityLabel = text
        view.accessibilityTraits = .staticText
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    private func stack(_ axis: NSLayoutConstraint.Axis, spacing: CGFloat, alignment: UIStackView.Alignment,
                       _ children: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: children)
        stack.axis = axis
        stack.spacing = spacing
        stack.alignment = alignment
        return stack
    }

    private func setMargins(_ stack: UIStackView, top: CGFloat, horizontal: CGFloat, bottom: CGFloat) {
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: top, leading: horizontal, bottom: bottom, trailing: horizontal)
    }

    /// When the work started and finished and how long it ran. Unknown times are omitted.
    private func timeRows(_ entry: AgentWorkEntry, now: Date) -> [(String, String)] {
        var rows: [(String, String)] = []
        if let start = entry.startedAtMs { rows.append((String(localized: .Home.workStarted), AgentHistoryPresentation.moment(start, now: now))) }
        if entry.status == "paused", let paused = entry.pausedAtMs {
            rows.append((String(localized: .Home.detailsPaused), AgentHistoryPresentation.moment(paused, now: now)))
        }
        if let end = entry.endedAtMs {
            rows.append((String(localized: .Home.workFinished), AgentHistoryPresentation.moment(end, now: now)))
        } else if AgentHistoryPresentation.isRunning(entry) {
            rows.append((String(localized: .Home.workFinished), String(localized: .Home.workStillRunning)))
        }
        if let duration = AgentHistoryPresentation.duration(of: entry, now: now, receivedAt: model.receivedAt[entry.key]) {
            rows.append((entry.endedAtMs == nil ? String(localized: .Home.workRunningFor) : String(localized: .Home.workRanFor), duration))
        }
        return rows
    }
}

private final class WorkCardResultImage: UIImageView {
    // The label describes the status mark; the symbol's asset name is not an identifier.
    override var accessibilityIdentifier: String? {
        get { nil }
        set { super.accessibilityIdentifier = newValue }
    }

    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds.insetBy(dx: 1, dy: 0.75), in: self) }
        set { super.accessibilityFrame = newValue }
    }
}

private final class WorkCardMoreButton: UIControl {
    private let title = PaperText.label(String(localized: .Home.workBriefAll), color: PaperPalette.inkSoft)

    init(action: @escaping () -> Void) {
        super.init(frame: .zero)
        title.font = PaperText.font(14, weight: .semibold, design: .rounded)
        title.isAccessibilityElement = false
        addSubview(title)
        isAccessibilityElement = true
        accessibilityLabel = title.text
        accessibilityTraits = .button
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not from a nib") }

    override var intrinsicContentSize: CGSize {
        let size = PaperText.size(title.text ?? "", font: title.font, width: .greatestFiniteMagnitude, wraps: false)
        return CGSize(width: PaperText.drawingWidth(size.width, scale: traitCollection.displayScale), height: size.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        title.frame = bounds
    }

    override var isHighlighted: Bool { didSet { title.alpha = isHighlighted ? 0.6 : 1 } }

    override func accessibilityActivate() -> Bool {
        sendActions(for: .touchUpInside)
        return true
    }
}

/// A selectable label with no independent scrolling. Measure at the width
/// supplied by the sheet so wrapped lines contribute to the sheet's scroll range.
private final class WorkCardCopyText: UITextView {
    private var measuredWidth: CGFloat = 0

    override var intrinsicContentSize: CGSize {
        guard let text, let font else { return .zero }
        let natural = PaperText.size(text, font: font, width: .greatestFiniteMagnitude).width
        let width = measuredWidth > 0 ? measuredWidth : max(1, natural)
        return CGSize(width: ceil(natural), height: sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if measuredWidth != bounds.width {
            measuredWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }

    override var accessibilityFrame: CGRect {
        get {
            guard let text, let font else { return super.accessibilityFrame }
            let size = PaperText.size(text, font: font, width: bounds.width)
            let frame = CGRect(x: 0, y: 0, width: size.width, height: min(bounds.height, size.height))
            return UIAccessibility.convertToScreenCoordinates(frame, in: self)
        }
        set { super.accessibilityFrame = newValue }
    }

    // Expose the static prose once, not as both a label and an editable value.
    override var accessibilityValue: String? {
        get { nil }
        set { super.accessibilityValue = newValue }
    }
}

private final class WorkCardFactRow: UIStackView {
    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds.inset(by: layoutMargins), in: self) }
        set { super.accessibilityFrame = newValue }
    }
}

/// The brief a piece of work was given, under its title on the card: the
/// first lines, with "Show all" when there's more.
enum AgentWorkPrompt {
    /// Lines shown before "Show all".
    static let foldedLines = 6

    /// Whether the text may run past the folded lines: an estimate from its
    /// line breaks and length, not a measure of the drawn lines, so a brief
    /// just under the limit can still be cut without the button.
    static func isLong(_ text: String) -> Bool {
        text.split(separator: "\n", omittingEmptySubsequences: false).count > foldedLines || text.count > 360
    }
}
