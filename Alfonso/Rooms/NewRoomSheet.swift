import Observation
import UIKit

final class NewRoomSheet: UIViewController, UITextViewDelegate, GuardedPageDismissal {
    private typealias Ink = AgentPagePalette.UIColors
    private static let placeholder = String(localized: .Rooms.newRoomTitleHint)
    private let model: RoomsViewModel
    private let candidates: ((Int) -> [RoomsViewModel.InviteCandidate])?
    private let openRoom: (RoomRoute) -> Void
    private var draft: NewRoomDraft
    /// The person's own title and joining choice. They outlast a visit to a
    /// computer whose pending creation fills the form instead.
    private var typed: NewRoomDraft
    private var computer: Int
    private var search = ""
    private var failure: String?
    private var validates: Bool
    private var isSubmitting = false
    /// A room whose creation isn't confirmed yet is kept outside this sheet.
    private lazy var unsaved = UnsavedForm(self) { [weak self] in
        guard let self, !model.hasPendingCreation(draft, computer: computer) else { return false }
        return !draft.trimmedTitle.isEmpty || !draft.invitees.isEmpty
    }

    private let header = UIView()
    private let heading = RoomsUI.label(String(localized: .Rooms.newRoom), font: UIFont.systemFont(ofSize: 22))
    private lazy var close = RoomsUI.iconButton(String(localized: .Rooms.roomPageClose), symbol: "xmark") { [weak self] in self?.unsaved.close() }
    private let form = UIView()
    private let titleCaption = PaperSectionHeader(String(localized: .Rooms.newRoomCaptionTitle))
    private let titleInput = UITextView()
    private let keyboardEdge = KeyboardEdge()
    private let titleHint = UILabel()
    private let titleCard = PaperSurface(style: .warm(radius: 18))
    private let titleCount = UILabel()
    private let titleFailure = UILabel()
    private let joinCaption = PaperSectionHeader(String(localized: .Rooms.newRoomCaptionJoining))
    private let joinHint = UILabel()
    private let inviteCaption = PaperSectionHeader(String(localized: .Rooms.newRoomCaptionInvite))
    private let inviteCount = UILabel()
    private let computerCaption = PaperSectionHeader(String(localized: .Rooms.newRoomCaptionComputer))
    private let computerStrip = UIScrollView()
    private var computerButtons: [PaperButton] = []
    private var computerKey: [String] = []
    private var policyButtons: [PaperButton] = []
    private var policyKey: String?
    private var action: PaperButton?
    private var actionKey: String?
    private let progress = UIActivityIndicatorView(style: .medium)
    private var currentCandidates: [RoomsViewModel.InviteCandidate] = []
    private lazy var picker = RoomAgentPicker(header: form, search: search, didSearch: { [weak self] search in
        self?.search = search
        self?.render()
    }, choose: { [weak self] id in self?.choose(id) })

    var snapshotsApplied: Int { picker.snapshotsApplied }
    var viewsConfigured: Int { picker.viewsConfigured }

    init(model: RoomsViewModel, draft: NewRoomDraft? = nil, failure: String? = nil,
         candidates: ((Int) -> [RoomsViewModel.InviteCandidate])? = nil, validatesTitle: Bool = false,
         openRoom: @escaping (RoomRoute) -> Void = { _ in }) {
        self.model = model
        self.candidates = candidates
        self.openRoom = openRoom
        let pendingComputer = model.roomComputerChoices.indices.first { model.pendingCreation(computer: $0) != nil } ?? 0
        computer = pendingComputer
        self.draft = draft ?? model.pendingCreation(computer: pendingComputer) ?? NewRoomDraft()
        typed = draft ?? NewRoomDraft()
        self.failure = failure
        validates = validatesTitle
        super.init(nibName: nil, bundle: nil)
        PaperSheetStyle.apply(to: self)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Ink.paper
        view.tintColor = Ink.ink
        view.addSubview(header)
        header.addSubview(heading)
        header.addSubview(close)
        view.addSubview(picker.view)
        keyboardEdge.follow(in: view)
        [computerCaption, computerStrip, titleCaption, titleCard, titleFailure, titleCount, joinCaption, joinHint,
         inviteCaption, inviteCount].forEach(form.addSubview)
        [titleInput, titleHint].forEach(titleCard.content.addSubview)
        titleInput.delegate = self
        titleInput.text = draft.title
        titleInput.accessibilityLabel = String(localized: .Rooms.newRoomTitleField)
        titleInput.accessibilityValue = draft.title.isEmpty ? Self.placeholder : draft.title
        titleInput.backgroundColor = .clear
        titleInput.textColor = Ink.ink
        titleInput.textContainerInset = .zero
        titleInput.textContainer.lineFragmentPadding = 0
        titleInput.accessibilityTraits = []
        titleHint.text = Self.placeholder
        titleHint.textColor = Ink.inkFaint
        titleHint.isUserInteractionEnabled = false
        titleHint.isAccessibilityElement = false
        titleCount.textColor = Ink.inkFaint
        titleFailure.textColor = Ink.ink
        titleFailure.numberOfLines = 0
        joinHint.textColor = Ink.inkSoft
        joinHint.numberOfLines = 0
        inviteCount.textColor = Ink.inkSoft
        progress.color = Ink.paper
        progress.isUserInteractionEnabled = false
        view.addSubview(progress)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in controller.render() }
        observe()
    }

    private func observe() {
        withObservationTracking { render() } onChange: { [weak self] in Task { @MainActor in self?.observe() } }
    }

    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); render() }

    func attemptedGuardedDismissal() { unsaved.close() }

    func render() {
        let choices = model.roomComputerChoices
        let pending = model.hasPendingCreation(draft, computer: computer)
        let waiting = model.isCreateWaiting(draft, computer: computer)
        let hubNotReady = model.isCreateHubNotReady(draft, computer: computer)
        let running = isSubmitting
        currentCandidates = candidates?(computer) ?? model.creationCandidates
        unsaved.update(busy: running)
        guard isViewLoaded else { return }
        let category = traitCollection.preferredContentSizeCategory
        let closeFont = PaperText.font(.body, category: category)
        close.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(font: closeFont), forImageIn: .normal)
        let safe = view.safeAreaLayoutGuide.layoutFrame
        guard safe.width > 40 else { return }
        let width = safe.width - 40
        let headingSize = RoomsUI.textSize(String(localized: .Rooms.newRoom), font: RoomFormFont.title(category), width: width - 44)
        heading.font = RoomFormFont.title(category)
        let headingHeight = max(44, headingSize.height)
        header.frame = CGRect(x: safe.minX, y: safe.minY + 16, width: safe.width, height: headingHeight)
        heading.frame = RoomsUI.place(headingSize, x: 20, y: (headingHeight - headingSize.height) / 2)
        close.frame = CGRect(x: header.bounds.width - 64, y: (headingHeight - 44) / 2, width: 44, height: 44)
        close.isEnabled = !running
        updateButtons(choices: choices, pending: pending, running: running, waiting: waiting)
        guard let action else { return }
        let actionHeight = action.measuredSize(width: width, category: category).height
        let bottom = min(safe.maxY, keyboardEdge.top)
        action.frame = CGRect(x: safe.minX + 20, y: bottom - 14 - actionHeight, width: width, height: actionHeight)
        progress.center = CGPoint(x: action.frame.midX - 57, y: action.frame.midY)
        if running { progress.startAnimating() } else { progress.stopAnimating() }
        picker.view.frame = CGRect(x: safe.minX, y: header.frame.maxY, width: safe.width,
                                   height: max(0, action.frame.minY - header.frame.maxY - 14))
        let formHeight = layoutForm(width: width, category: category, running: running, choices: choices)
        var footer: [(String, Bool)] = []
        if hubNotReady {
            // The computer said this create doesn't exist yet, whether or not this
            // sheet saw the refusal, so it is never shown as unconfirmed.
            footer.append((RoomLifecycleWording.hubNotReady(model.lifecycleComputerName(computer)), true))
        } else {
            if let failure { footer.append((failure, true)) }
            if pending && failure == nil { footer.append((RoomLifecycleWording.pendingCreation(title: draft.trimmedTitle), false)) }
        }
        picker.render(width: safe.width, category: category, headerHeight: formHeight, candidates: currentCandidates,
                      search: search, selected: Set(draft.invitees.map(\.agentID)), enabled: !running, footer: footer)
        view.accessibilityElements = [header, picker.view, action]
    }

    private func updateButtons(choices: [String], pending: Bool, running: Bool, waiting: Bool) {
        let key = choices + [String(computer)]
        if key != computerKey {
            computerKey = key
            computerButtons.forEach { $0.removeFromSuperview() }
            computerButtons = choices.enumerated().map { index, name in
                let button = PaperButton(name, style: .init(kind: computer == index ? .primary : .quiet, compact: true)) { [weak self] in
                    guard let self, index != computer else { return }
                    computer = index
                    // Only the invited Fonsos belong to the computer left behind.
                    typed.invitees = []
                    draft = model.pendingCreation(computer: index) ?? typed
                    titleInput.text = draft.title
                    failure = nil
                    render()
                }
                if computer == index { button.accessibilityTraits.insert(.selected) }
                computerStrip.addSubview(button)
                return button
            }
        }
        for button in computerButtons { button.isEnabled = !running }
        if policyKey != draft.joinPolicy {
            policyKey = draft.joinPolicy
            policyButtons.forEach { $0.removeFromSuperview() }
            policyButtons = [(String(localized: .Rooms.newRoomInvited), "invite_only"), (String(localized: .Rooms.newRoomOpen), "open")].map { title, policy in
                let button = PaperButton(title, style: .init(kind: draft.joinPolicy == policy ? .primary : .quiet, compact: true)) { [weak self] in
                    guard let self else { return }
                    draft.joinPolicy = policy
                    typed = draft
                    render()
                }
                if draft.joinPolicy == policy { button.accessibilityTraits.insert(.selected) }
                form.addSubview(button)
                return button
            }
        }
        for button in policyButtons { button.isEnabled = !running }
        let label = running ? SharedRoomWording.creating : pending ? String(localized: .Rooms.tryAgain) : String(localized: .Rooms.newRoomCreate)
        if label != actionKey {
            actionKey = label
            action?.removeFromSuperview()
            let button = PaperButton(label, style: .init(kind: .primary)) { [weak self] in self?.create() }
            view.insertSubview(button, belowSubview: progress)
            action = button
        }
        // A create the hub wasn't ready for stays disabled until its delay passes.
        action?.isEnabled = !running && !waiting
    }

    private func layoutForm(width: CGFloat, category: UIContentSizeCategory, running: Bool, choices: [String]) -> CGFloat {
        var y: CGFloat = 0
        func size(_ label: UILabel, _ text: String, _ font: UIFont, _ maximum: CGFloat) -> CGSize {
            label.text = text
            label.font = font
            var measured = RoomsUI.textSize(text, font: font, width: maximum, lines: label.numberOfLines)
            if label.numberOfLines != 1 && measured.height > PaperText.lineHeight(font) {
                // Keep the measured width, but size wrapped text from the
                // configured label. Rounding a line stack down can hide a line.
                let native = label.sizeThatFits(CGSize(width: measured.width, height: .greatestFiniteMagnitude))
                measured.height = max(measured.height, native.height)
            }
            return measured
        }
        func caption(_ label: PaperSectionHeader, _ text: String) {
            let size = PaperSectionHeader.size(for: text, width: width, category: category)
            label.frame = RoomsUI.place(size, x: 0, y: y)
            y += size.height
        }
        computerCaption.isHidden = choices.count < 2
        computerStrip.isHidden = choices.count < 2
        if choices.count >= 2 {
            caption(computerCaption, String(localized: .Rooms.newRoomCaptionComputer))
            y += 20
            var x: CGFloat = 0
            var height: CGFloat = 0
            for button in computerButtons {
                let size = button.measuredSize(width: width, category: category)
                button.frame = RoomsUI.place(size, x: x, y: 0)
                x += size.width + 8
                height = max(height, size.height)
            }
            computerStrip.frame = CGRect(x: 0, y: y, width: width, height: height)
            computerStrip.contentSize = CGSize(width: max(0, x - 8), height: height)
            computerStrip.showsHorizontalScrollIndicator = false
            y += height + 20
        }
        caption(titleCaption, String(localized: .Rooms.newRoomCaptionTitle))
        y += 10
        let inputFont = RoomFormFont.cardTitle(category)
        let line = RoomsUI.textSize(draft.title.isEmpty ? " " : draft.title, font: inputFont, width: width - 32, lines: 3)
        titleInput.font = inputFont
        titleInput.frame = CGRect(x: 16, y: 16, width: width - 32, height: line.height)
        titleInput.isEditable = !running
        titleInput.isScrollEnabled = true
        titleInput.accessibilityValue = draft.title.isEmpty ? Self.placeholder : draft.title
        titleHint.font = inputFont
        titleHint.frame = titleInput.frame
        titleHint.isHidden = !draft.title.isEmpty
        titleCard.frame = CGRect(x: 0, y: y, width: width, height: line.height + 32)
        y += titleCard.frame.height + 11
        let footnote = RoomFormFont.footnote(category)
        let count = size(titleCount, "\(draft.trimmedTitle.unicodeScalars.count)/120", footnote, width)
        let refusal = validates ? draft.titleRefusal : nil
        let refusalSize = refusal.map { size(titleFailure, $0, footnote, width - count.width - 8) } ?? .zero
        titleFailure.isHidden = refusal == nil
        titleFailure.frame = RoomsUI.place(refusalSize, x: 0, y: y)
        titleCount.frame = RoomsUI.place(count, x: width - count.width, y: y)
        y += max(count.height, refusalSize.height) + 20
        caption(joinCaption, String(localized: .Rooms.newRoomCaptionJoining))
        y += 10
        var x: CGFloat = 0
        var height: CGFloat = 0
        for button in policyButtons {
            let size = button.measuredSize(width: (width - 8) / 2, category: category)
            button.frame = RoomsUI.place(size, x: x, y: y)
            x += size.width + 8
            height = max(height, size.height)
        }
        y += height + 10.67
        let hint = size(joinHint, draft.joinPolicy == "open" ? String(localized: .Rooms.newRoomOpenExplained) : String(localized: .Rooms.newRoomInvitedSays), footnote, width)
        joinHint.frame = RoomsUI.place(hint, x: 0, y: y)
        y += hint.height + 20
        let inviteHeading = PaperSectionHeader.size(for: String(localized: .Rooms.newRoomCaptionInvite), width: width, category: category)
        let s = size(inviteCount, String(localized: .Rooms.newRoomSelectedCount(count: draft.invitees.count)), footnote, width)
        let inviteHeight = max(inviteHeading.height, s.height)
        inviteCaption.frame = RoomsUI.place(inviteHeading, x: 0, y: y + (inviteHeight - inviteHeading.height) / 2)
        inviteCount.frame = RoomsUI.place(s, x: width - s.width, y: y + (inviteHeight - s.height) / 2)
        for label in [titleCaption, titleCount, titleFailure, joinCaption, joinHint] {
            if running { label.accessibilityTraits.insert(.notEnabled) }
            else { label.accessibilityTraits.remove(.notEnabled) }
        }
        form.accessibilityElements = [computerCaption, computerStrip, titleCaption, titleInput, titleFailure, titleCount,
                                      joinCaption] + policyButtons + [joinHint, inviteCaption, inviteCount]
        return y + inviteHeight + 12
    }

    func textViewDidChange(_ textView: UITextView) {
        draft.title = textView.text
        typed = draft
        render()
    }

    private func choose(_ id: String) {
        guard let candidate = currentCandidates.first(where: { $0.agentID == id }), !isSubmitting else { return }
        if draft.invitees.contains(where: { $0.agentID == id }) { draft.invitees.removeAll { $0.agentID == id } }
        else { draft.invitees.append(.init(agentID: id, name: candidate.name)) }
        render()
    }

    private func create() {
        validates = true
        render()
        guard draft.titleRefusal == nil, !isSubmitting, !model.isCreateWaiting(draft, computer: computer) else { return }
        let submittedDraft = draft, submittedComputer = computer
        isSubmitting = true
        render()
        Task {
            do {
                let roomId = try await model.createRoom(submittedDraft, computer: submittedComputer)
                dismiss(animated: true) { [openRoom, model] in
                    if model.rooms.contains(where: { $0.id == roomId }) { openRoom(RoomRoute(roomID: roomId)) }
                }
            } catch {
                failure = RoomLifecycleWording.createFailure(error, computer: model.lifecycleComputerName(submittedComputer))
            }
            isSubmitting = false
            render()
        }
    }
}
