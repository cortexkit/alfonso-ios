import Observation
import UIKit

/// The sheet's invite stack belongs to the sheet, not to the room behind it.
final class RoomMembersSheet: UIViewController {
    enum Route { case members, invite }

    let navigation = UINavigationController()
    private let model: RoomsViewModel
    private let notice: String?
    private let failure: String?
    private let inviteSearch: String
    private let inviteFailure: String?
    private lazy var members = RoomMembersController(model: model, notice: notice, failure: failure,
        invite: { [weak self] in self?.open(.invite) }, close: { [weak self] in self?.dismiss(animated: true) })
    var snapshotsApplied: Int { members.snapshotsApplied }
    var viewsConfigured: Int { members.viewsConfigured }

    init(model: RoomsViewModel, notice: String? = nil, failure: String? = nil,
         initialRoute: Route = .members, inviteSearch: String = "", inviteFailure: String? = nil) {
        self.model = model
        self.notice = notice
        self.failure = failure
        self.inviteSearch = inviteSearch
        self.inviteFailure = inviteFailure
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        navigation.setViewControllers([members], animated: false)
        if initialRoute == .invite { open(.invite, animated: false) }
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = RoomsUI.Ink.paper
        navigation.view.tintColor = RoomsUI.Ink.ink
        navigation.navigationBar.tintColor = RoomsUI.Ink.ink
        addChild(navigation)
        navigation.view.frame = view.bounds
        navigation.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigation.view)
        navigation.didMove(toParent: self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { model.forgetMemberNews() }
    }

    func open(_ route: Route, animated: Bool = true) {
        switch route {
        case .members: navigation.popToRootViewController(animated: animated)
        case .invite:
            guard navigation.topViewController === members else { return }
            let invite = RoomAddMemberList(model: model, search: inviteSearch, failure: inviteFailure) { [weak self] note in
                guard let self else { return }
                members.showNotice(note)
                open(.members)
            }
            navigation.pushViewController(invite, animated: animated)
        }
    }

    static func removalConfirmation(name: String, room: String?, confirm: @escaping () -> Void = {}) -> PaperConfirmationController {
        PaperConfirmationController(.init(title: String(localized: .Rooms.memberRemoveTitle(name: name, room: room)),
            message: String(localized: .Rooms.memberRemoveText(name: name.isEmpty ? nil : name)),
            confirmTitle: String(localized: .Rooms.memberRemoveYes(name: name)), multilineTextSpacing: 2.2),
            regularForm: RoomLifecycleControls.confirmationForm, onConfirm: confirm)
    }

    /// Whether `row` offers Remove; see `offersRemove(canRemove:takesMembers:isRemoving:removable:)`.
    static func offersRemove(_ row: RoomsViewModel.MemberRow, model: RoomsViewModel) -> Bool {
        offersRemove(canRemove: model.canRemove, takesMembers: model.takesMembers,
                     isRemoving: model.isRemoving, removable: row.removableName != nil && row.removalStatus == nil)
    }

    /// A member offers Remove when the computer serves removal to this
    /// device, the room still takes members, no removal is on its way, and
    /// the member is an agent the app can name that isn't the chair.
    static func offersRemove(canRemove: Bool, takesMembers: Bool, isRemoving: Bool, removable: Bool) -> Bool {
        canRemove && takesMembers && !isRemoving && removable
    }

    /// The line under a member's name: "Chair", and where their invitation
    /// stands when it isn't accepted ("Invited" or "Declined").
    static func detail(_ row: RoomsViewModel.MemberRow) -> String? {
        let parts = [row.isChair ? String(localized: .Rooms.memberChair) : nil, row.invitation].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

@MainActor
private final class RoomMembersController: UIViewController {
    private enum Row: Equatable {
        case line(String, footnote: Bool)
        case empty
        case member(RoomMemberCard.Content)
        case refusal(RoomPendingRefusal)
        case actionsTitle
        case pending(String, RoomLifecycleControls.Kind, running: Bool)
        case actions(RoomLifecycleControls.State)

        @MainActor func height(width: CGFloat, category: UIContentSizeCategory, scale: CGFloat) -> CGFloat {
            let inside = width - 32
            switch self {
            case let .line(text, footnote):
                return RoomSheetCard.textHeight(text,
                    font: footnote ? RoomFormFont.footnote(category) : RoomFormFont.body(category), width: inside)
            case .empty:
                return 32 + RoomMemberEmpty.height(width: inside, category: category)
            case let .member(data):
                return RoomMemberCard.height(data, width: width, category: category, scale: scale)
            case let .refusal(row):
                return RoomWriteRefusalCard.height(row, width: width, category: category)
            case .actionsTitle:
                return 12 + PaperSectionHeader.height(for: String(localized: .Rooms.membersCaptionActions), width: width, category: category)
            case let .pending(text, kind, _):
                return 44 + RoomsUI.textSize(text, font: RoomFormFont.body(category), width: inside).height
                    + PaperButton.height(for: RoomLifecycleWording.retryTitle(for: kind), width: inside, category: category)
            case let .actions(state):
                return 32 + RoomLifecycleActionsView.metrics(state, width: inside, category: category).height
            }
        }
    }

    private let model: RoomsViewModel
    private let invite: () -> Void
    private let close: () -> Void
    private var notice: String?
    private var failure: String?
    private var memberRows: [String: RoomsViewModel.MemberRow] = [:]
    private lazy var lifecycle = RoomLifecycleControls(model: model, changed: { [weak self] in self?.render() })
    private lazy var rows = RoomsCollection<Row> { [weak self] row in self?.make(row) ?? UIView() }
    private lazy var closeItem = RoomMembersBarControl.item(String(localized: .Rooms.roomPageClose), symbol: "xmark", drawnWidth: 26.67) { [weak self] in self?.close() }
    private lazy var inviteItem = RoomMembersBarControl.item(String(localized: .Rooms.memberAdd), symbol: "person.badge.plus", drawnWidth: 28,
        identifier: "room-add-member") { [weak self] in self?.invite() }
    var snapshotsApplied: Int { rows.snapshotsApplied }
    var viewsConfigured: Int { rows.viewsConfigured }

    init(model: RoomsViewModel, notice: String?, failure: String?, invite: @escaping () -> Void, close: @escaping () -> Void) {
        self.model = model
        self.notice = notice
        self.failure = failure
        self.invite = invite
        self.close = close
        super.init(nibName: nil, bundle: nil)
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.backButtonDisplayMode = .minimal
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = RoomsUI.Ink.paper
        navigationItem.rightBarButtonItem = closeItem
        view.addSubview(rows.view)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in controller.render() }
        observe()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        RoomsUI.placeSheetList(rows.view, in: view)
        render()
    }

    private func observe() {
        withObservationTracking { render() } onChange: { [weak self] in Task { @MainActor in self?.observe() } }
    }

    /// Nil when a row of the list says it instead.
    func showNotice(_ text: String?) {
        notice = text
        failure = nil
        render()
    }

    private func render() {
        guard isViewLoaded else { return }
        let members = model.memberRows
        memberRows = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })
        let title = String(localized: .Rooms.memberCount(count: members.count))
        if navigationItem.title != title { navigationItem.title = title }
        let offersInvite = (model.canInvite && model.takesMembers) || !model.unansweredInvites.isEmpty
        if (navigationItem.leftBarButtonItem != nil) != offersInvite {
            navigationItem.leftBarButtonItem = offersInvite ? inviteItem : nil
        }
        let state = lifecycle.state
        var items: [RoomsCollection<Row>.Item] = []
        func add(_ id: String, _ row: Row) { items.append(.init(id: id, row: row)) }
        // What a read of the room showed is newer than this page's own line,
        // which each new action replaces.
        if let line = model.memberNews ?? failure ?? notice { add("notice", .line(line, footnote: true)) }
        for row in model.invitingMembers {
            add("inviting-\(row.id)", .member(.init(id: row.id, author: row.author, detail: nil, canRemove: false, invitingStatus: row.status)))
        }
        for row in model.pendingLifecycleRefusals { add("refusal-\(row.id)", .refusal(row)) }
        if let line = model.pendingLeaveStatus { add("pending-leave", .line(line, footnote: true)) }
        if members.isEmpty { add("empty", .empty) }
        for row in members {
            let canRemove = RoomMembersSheet.offersRemove(row, model: model)
            add("member-\(row.id)", .member(.init(id: row.id, author: row.author, detail: RoomMembersSheet.detail(row), canRemove: canRemove,
                                                   invitingStatus: row.removalStatus)))
        }
        for action in model.pendingRoomActions where action.kind == .leave || action.kind == .adjourn {
            add("pending-\(action.sendId)", .pending(RoomLifecycleWording.pending(action), action.kind,
                running: model.isFinishingRoom(action.kind)))
        }
        if state.canLeave || state.canAdjourn {
            add("actionsTitle", .actionsTitle); add("actions", .actions(state))
        }
        if let line = state.result { add("result", .line(line, footnote: false)) }
        let width = rows.view.bounds.width - 40
        guard width > 0 else { return }
        let category = traitCollection.preferredContentSizeCategory
        for item in [closeItem, inviteItem] {
            (item.customView as? RoomMembersBarControl)?.usesAccessibilityWidth = category.isAccessibilityCategory
        }
        var y: CGFloat = 20
        let frames = items.map { item in
            let height = item.row.height(width: width, category: category, scale: traitCollection.displayScale)
            defer { y += height + 12 }
            return CGRect(x: 20, y: y, width: width, height: height)
        }
        rows.render(items, frames: frames, size: CGSize(width: width + 40, height: y + 8))
    }

    private func make(_ row: Row) -> UIView {
        let category = traitCollection.preferredContentSizeCategory
        switch row {
        case let .line(text, footnote):
            let font = footnote ? RoomFormFont.footnote(category) : RoomFormFont.body(category)
            return RoomSheetCard.text(text, font: font, color: footnote ? RoomsUI.Ink.inkSoft : RoomsUI.Ink.ink)
        case .empty:
            return RoomSheetCard.wrap(RoomMemberEmpty())
        case let .member(content):
            return RoomMemberCard(content) { [weak self] in self?.confirmRemoval(content.id) }
        case let .refusal(row):
            return RoomWriteRefusalCard(row) { [weak self] in
                guard let self else { return }
                Task { await model.dismissLifecycleRefusal(row) }
            }
        case .actionsTitle:
            let header = PaperSectionHeader(String(localized: .Rooms.membersCaptionActions))
            return RoomMemberHeading(header: header)
        case let .pending(text, kind, running):
            return RoomSheetCard.wrap(RoomPendingActionView(text: text, title: RoomLifecycleWording.retryTitle(for: kind), enabled: !running) { [weak self] in self?.lifecycle.complete(kind) })
        case let .actions(state):
            return RoomSheetCard.wrap(RoomLifecycleActionsView(state: state) { [weak self] kind in self?.confirm(kind) })
        }
    }

    private func confirm(_ kind: RoomLifecycleControls.Kind) {
        let sheet = RoomLifecycleControls.confirmation(kind: kind, title: model.snapshot?.room.title) { [weak self] in
            self?.lifecycle.complete(kind)
        }
        sheet.present(from: self)
    }

    private func confirmRemoval(_ id: String) {
        guard let row = memberRows[id], RoomMembersSheet.offersRemove(row, model: model) else { return }
        let sheet = RoomMembersSheet.removalConfirmation(name: row.removableName ?? "", room: model.snapshot?.room.title) { [weak self] in
            guard let self else { return }
            Task {
                guard let outcome = await model.remove(row) else { return }
                switch outcome {
                case let .removed(text): notice = text; failure = nil
                case .onItsWay: notice = nil; failure = nil
                case let .failed(text): failure = text
                }
                render()
            }
        }
        sheet.present(from: self)
    }

}

private final class RoomMembersBarControl: UIButton {
    private var drawnWidth: CGFloat = 36
    var usesAccessibilityWidth = false {
        didSet { if oldValue != usesAccessibilityWidth { updateSymbol() } }
    }

    static func item(_ label: String, symbol: String, drawnWidth: CGFloat, identifier: String? = nil,
                     perform: @escaping () -> Void) -> UIBarButtonItem {
        let button = RoomMembersBarControl(type: .system, primaryAction: UIAction { _ in perform() })
        button.drawnWidth = drawnWidth
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.updateSymbol()
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.frame.size = CGSize(width: 36, height: 36)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 36),
            button.heightAnchor.constraint(equalToConstant: 36),
        ])
        return UIBarButtonItem(customView: button)
    }

    private func updateSymbol() {
        // The navigation bar enlarges its symbols without applying the full
        // body-font accessibility multiplier used by the form's Close button.
        let pointSize: CGFloat = usesAccessibilityWidth ? 26.5 : 21.5
        setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold), forImageIn: .normal)
    }

    override var accessibilityFrame: CGRect {
        get {
            let width = drawnWidth + (usesAccessibilityWidth ? 5.5 : 0)
            return UIAccessibility.convertToScreenCoordinates(bounds.insetBy(dx: (bounds.width - width) / 2, dy: 0), in: self)
        }
        set { super.accessibilityFrame = newValue }
    }
}

final class RoomAddMemberList: UIViewController {
    private let model: RoomsViewModel
    private let onAdded: (String?) -> Void
    private var search: String
    private var failure: String?
    private var candidates: [RoomsViewModel.InviteCandidate] = []
    private let header = UIView()
    private var headerState: HeaderState?
    private let spinner = UIActivityIndicatorView(style: .medium)
    private lazy var picker = RoomAgentPicker(header: header, search: search, didSearch: { [weak self] text in
        self?.search = text
        self?.render()
    }, choose: { [weak self] id in self?.choose(id) })

    private struct HeaderState: Equatable {
        struct Invite: Equatable {
            let agentID: String
            let name: String
            let busy: Bool
        }
        let pending: [Invite]
        let refusals: [RoomPendingRefusal]
        let failure: String?
        let width: CGFloat
        let category: UIContentSizeCategory
    }

    init(model: RoomsViewModel, search: String = "", failure: String? = nil, onAdded: @escaping (String?) -> Void) {
        self.model = model
        self.search = search
        self.failure = failure
        self.onAdded = onAdded
        super.init(nibName: nil, bundle: nil)
        navigationItem.title = String(localized: .Rooms.invitePageTitle)
        navigationItem.largeTitleDisplayMode = .never
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = RoomsUI.Ink.paper
        view.tintColor = RoomsUI.Ink.ink
        view.addSubview(picker.view)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in controller.render() }
        observe()
    }

    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); render() }

    private func observe() {
        withObservationTracking { render() } onChange: { [weak self] in Task { @MainActor in self?.observe() } }
    }

    private func render() {
        candidates = model.inviteCandidates
        let pending = model.unansweredInvites.map { HeaderState.Invite(agentID: $0.agentID, name: $0.name, busy: model.isInviting($0.agentID)) }
        let busy = model.isInviting
        if (navigationItem.rightBarButtonItem != nil) != busy {
            if busy { spinner.startAnimating(); navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner) }
            else { spinner.stopAnimating(); navigationItem.rightBarButtonItem = nil }
        }
        RoomsUI.placeSheetList(picker.view, in: view)
        let width = picker.view.bounds.width
        let category = traitCollection.preferredContentSizeCategory
        guard width > 40 else { return }
        let state = HeaderState(pending: pending, refusals: model.pendingLifecycleRefusals,
            failure: failure, width: width - 40, category: category)
        let headerHeight = updateHeader(state)
        picker.render(width: width, category: category, headerHeight: headerHeight, candidates: candidates,
                      emptyText: model.nobodyToInvite, search: search, selected: [], enabled: true, footer: [])
    }

    private func updateHeader(_ state: HeaderState) -> CGFloat {
        if state == headerState { return header.subviews.last.map { $0.frame.maxY + 12 } ?? 0 }
        headerState = state
        header.subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        for pending in state.pending {
            let text = RoomLifecycleWording.pending(.init(kind: .invite, agent: pending.name))
            let content = RoomPendingActionView(text: text, title: String(localized: .Rooms.tryAgain), enabled: !pending.busy) { [weak self] in
                guard let self, let candidate = model.unansweredInvites.first(where: { $0.agentID == pending.agentID }) else { return }
                add(candidate)
            }
            let size = content.size(width: state.width - 32, category: state.category)
            let card = RoomSheetCard.wrap(content)
            card.frame = CGRect(x: 0, y: y, width: state.width, height: size.height + 32)
            header.addSubview(card)
            y = card.frame.maxY + 12
        }
        if let text = state.failure {
            let font = RoomFormFont.footnote(state.category)
            let card = RoomSheetCard.text(text, font: font, color: RoomsUI.Ink.inkSoft)
            card.frame = CGRect(x: 0, y: y, width: state.width,
                height: 32 + RoomsUI.textSize(text, font: font, width: state.width - 32).height)
            header.addSubview(card)
            y = card.frame.maxY + 12
        }
        for row in state.refusals {
            let card = RoomWriteRefusalCard(row) { [weak self] in
                guard let self else { return }
                Task { await model.dismissLifecycleRefusal(row) }
            }
            card.frame = CGRect(x: 0, y: y, width: state.width,
                height: RoomWriteRefusalCard.height(row, width: state.width, category: state.category))
            header.addSubview(card)
            y = card.frame.maxY + 12
        }
        return y
    }

    private func choose(_ id: String) {
        guard let candidate = candidates.first(where: { $0.id == id }) else { return }
        let sheet = Self.confirmation(name: candidate.name, room: model.snapshot?.room.title) { [weak self] in
            self?.add(candidate)
        }
        sheet.present(from: self)
    }

    static func confirmation(name: String, room: String?, confirm: @escaping () -> Void = {}) -> PaperConfirmationController {
        PaperConfirmationController(.init(title: String(localized: .Rooms.inviteTitle(name: name, room: room)), confirmTitle: String(localized: .Rooms.inviteYes(name: name)), kind: .primary,
            multilineTextSpacing: 2.2), regularForm: RoomLifecycleControls.confirmationForm, onConfirm: confirm)
    }

    private func add(_ candidate: RoomsViewModel.InviteCandidate) {
        Task {
            guard let outcome = await model.invite(candidate) else { return }
            switch outcome {
            case let .added(text): onAdded(text)
            case .onItsWay: onAdded(nil)
            case let .failed(text): failure = text; render()
            }
        }
    }

    static func filtered(_ candidates: [RoomsViewModel.InviteCandidate], search: String) -> [RoomsViewModel.InviteCandidate] {
        RoomAgentPicker.filtered(candidates, search: search)
    }
}
