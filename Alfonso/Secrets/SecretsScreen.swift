import Observation
import SignedKit
import UIKit

/// The list uses only the resolved vault session. Until the home is known,
/// it shows the computers' answers but does not offer changes.
final class SecretsScreen: MenuScrollPage {
    override var reusesTextMeasurements: Bool { true }
    private typealias Palette = AgentPagePalette.UIColors
    private let model: SecretsViewModel
    private let flows: FlowsModel?
    private let directory: AgentCreatureDirectory
    private let onAddActionChanged: ((() -> Void)?) -> Void
    private let onEdit: ((SecretListEntry, SecretsViewModel) -> Void)?
    private let observesScene: Bool
    private var sceneState: UIScene.ActivationState
    private var activationRead: Task<Void, Never>?
    /// Reads what other computers keep alone. The page's own list never waits for it.
    private var othersRead: Task<Void, Never>?
    private var shown = false
    private var lastCanAdd: Bool?
    private var query: String
    private var loadingFlowID: String?
    private var flowNotices: [String: String] = [:]
    private var confirmingDelete: SecretListEntry?
    private var confirmingRevoke: SecretGrantSummary?
    private let search = PaperSearchRow(prompt: String(localized: .Secrets.secretsSearch))
    private let retainedCards = SecretInventoryCards()

    init(model: SecretsViewModel, confirmingDelete: SecretListEntry? = nil, confirmingRevoke: SecretGrantSummary? = nil,
         query: String = "", onAddActionChanged: @escaping ((() -> Void)?) -> Void = { _ in },
         flows: FlowsModel? = nil, directory: AgentCreatureDirectory = .shared,
         sceneState: UIScene.ActivationState = .foregroundActive, clock: MenuPageClock = MenuPageClock(), observesScene: Bool = true,
         onEdit: ((SecretListEntry, SecretsViewModel) -> Void)? = nil) {
        self.model = model
        self.confirmingDelete = confirmingDelete
        self.confirmingRevoke = confirmingRevoke
        self.query = query
        self.onAddActionChanged = onAddActionChanged
        self.onEdit = onEdit
        self.flows = flows
        self.directory = directory
        self.sceneState = sceneState
        self.observesScene = observesScene
        super.init(clock: clock, cadence: .periodic(30))
        navigationItem.title = String(localized: .Secrets.secretsTitle)
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 40 }

    static func navigation(_ page: SecretsScreen) -> UINavigationController {
        let navigation = UINavigationController(rootViewController: page)
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = Palette.paper
        appearance.shadowColor = .clear
        navigation.navigationBar.standardAppearance = appearance
        navigation.navigationBar.scrollEdgeAppearance = appearance
        navigation.view.backgroundColor = Palette.paper
        return navigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 18
        scroll.keyboardDismissMode = .interactive
        let refreshControl = UIRefreshControl()
        refreshControl.addAction(UIAction { [weak self, weak refreshControl] _ in
            guard let model = self?.model else { return }
            Task {
                await model.reload()
                refreshControl?.endRefreshing()
                await model.oneComputer.readAll()
            }
        }, for: .valueChanged)
        scroll.refreshControl = refreshControl
        search.onQuery = { [weak self] query in
            guard let self, self.query != query else { return }
            self.query = query
            refresh()
        }
        if observesScene {
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
            center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        shown = true
        startActivationRead()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let confirmingDelete {
            self.confirmingDelete = nil
            confirmDelete(.own(confirmingDelete), in: model, on: model.session)
        } else if let confirmingRevoke {
            self.confirmingRevoke = nil
            confirmRevoke(confirmingRevoke, in: model, on: model.session)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        shown = false
        stopActivationRead()
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard notification.object as? UIScene === view.window?.windowScene else { return }
        updateSceneState(.foregroundActive)
    }

    @objc private func sceneWillDeactivate(_ notification: Notification) {
        guard notification.object as? UIScene === view.window?.windowScene else { return }
        updateSceneState(.foregroundInactive)
    }

    private func updateSceneState(_ state: UIScene.ActivationState) {
        guard sceneState != state else { return }
        sceneState = state
        if state == .foregroundActive { startActivationRead() }
        else { stopActivationRead() }
    }

    private func stopActivationRead() {
        activationRead?.cancel()
        activationRead = nil
        othersRead?.cancel()
        othersRead = nil
    }

    private func startActivationRead() {
        guard shown, sceneState == .foregroundActive, activationRead == nil else { return }
        // A check of its own asks every computer; without one, somebody has to
        // ask those that didn't answer the last check.
        let asksSilent = model.home.phase != .checking
        othersRead = Task { [model] in await model.oneComputer.follow(asksSilent: asksSilent) }
        activationRead = Task { [model] in
            if case .checking = model.home.phase { await model.reload() }
            else { await model.refresh() }
            for await session in Observations({ @MainActor in model.home.home == nil ? nil : model.session }) {
                guard !Task.isCancelled else { break }
                if let session { await model.readIfMissing(on: session) }
            }
        }
    }

    private var canAdd: Bool {
        guard case .found = model.home.phase else { return false }
        return model.canChange
    }

    private func publishAddAction() {
        let allowed = canAdd
        guard lastCanAdd != allowed else { return }
        lastCanAdd = allowed
        onAddActionChanged(allowed ? { [weak self] in self?.addSecret() } : nil)
    }

    private func addSecret() {
        guard canAdd, let session = model.session, presentedViewController == nil else { return }
        let entry = SecretEntryScreen(model: SecretEntryModel(session: session, computerName: model.home.homeName,
            existingNames: Set(model.entries.map(\.name)), takesRulePorts: model.takesRulePorts), onStored: { [model] in Task { await model.reload() } })
        present(entry, animated: true)
    }

    func revokeMessage(_ grant: SecretGrantSummary) -> String {
        let agent = SecretPresentation.agent(grant) { directory.entry(agentID: $0) }
        if case .unnamed = grant.agentID { return String(localized: .Secrets.secretAskAgainUnnamed) }
        return SecretPresentation.mustAskAgain(grant, agent: agent)
    }

    static func deleteQuestion(computer: String) -> String {
        String(localized: .Secrets.secretDeleteTextHere(computer: SecretsViewModel.capitalized(computer))) + " " + VerificationWords.phoneAsks
    }

    /// The confirmation sheet's title for the statement the home issued: a
    /// synced name (`v2`) is deleted on every computer, and the title says so.
    /// For a password of another computer it names that computer, by its member
    /// id through `place`.
    static func deleteTitle(_ proposal: SecretDeleteProposal, place: (String) -> SecretsOnOneComputer.ProgramPlace) -> String {
        switch proposal.subject {
        case let .own(entry, statement):
            guard statement.syncedItems != nil else { return String(localized: .Secrets.secretDeleteAsk(name: entry.name)) }
            return String(localized: .Secrets.secretDeleteAskAll(name: entry.name))
        case let .elsewhere(password):
            return switch place(password.memberID) {
            case let .paired(computer): String(localized: .Secrets.secretDeletePasswordAsk(name: password.name, computer: computer))
            case let .unpaired(digits): String(localized: .Secrets.secretDeletePasswordAskUnpaired(name: password.name, digits: digits))
            }
        }
    }

    /// The confirmation sheet's message for the statement the home issued.
    /// For a synced name it says that every computer removes it, and, when
    /// several computers saved the same value, how many did; the versions
    /// themselves are never listed. `computer` is the one whose vault issued
    /// the statement.
    static func deleteMessage(
        _ proposal: SecretDeleteProposal, computer: String, place: (String) -> SecretsOnOneComputer.ProgramPlace
    ) -> String {
        switch proposal.subject {
        case let .own(_, statement):
            guard let items = statement.syncedItems else { return deleteQuestion(computer: computer) }
            let copies = items.count >= 2 ? [String(localized: .Secrets.secretDeleteSameValue(count: items.count))] : []
            return (copies + [String(localized: .Secrets.secretDeleteTextEvery), VerificationWords.phoneAsks]).joined(separator: " ")
        case let .elsewhere(password):
            let removal: LocalizedStringResource = switch place(password.memberID) {
            case let .paired(name): .Secrets.secretVersionRemoved(computer: name)
            case .unpaired: .Secrets.secretVersionRemovedUnpairedComputer
            }
            return [String(localized: removal), String(localized: .Secrets.secretLoginPasswordStays), VerificationWords.phoneAsks]
                .joined(separator: " ")
        }
    }

    /// `session` is the vault whose list showed the grant: a grant on this
    /// computer, a fleet vault's own permission, or its copy of another
    /// computer's. The revoke goes only to that vault.
    private func confirmRevoke(_ grant: SecretGrantSummary, in model: SecretsViewModel, on session: SecretVaultSession?) {
        guard model.canChange, model.session === session, presentedViewController == nil else { return }
        let secretName = model.entries.first { entry in
            entry.grants.contains { $0.grantID == grant.grantID } || entry.fleetGrants.contains { $0.grantID == grant.grantID }
        }?.name ?? model.fleetPage?.secretName(ofCopy: grant.grantID)
        let title = String(localized: .Secrets.secretRevokeAsk(name: secretName))
        let prompt = PaperConfirmationContent.Prompt(title: title, message: revokeMessage(grant),
            confirmTitle: String(localized: .Secrets.secretRevoke))
        PaperConfirmationController(prompt, regularForm: Self.confirmationForm) { [oneComputer = self.model.oneComputer] in
            oneComputer.clearNotice()
            Task { await model.revoke(grant, on: session) }
        }.present(from: self)
    }

    private func confirmRevoke(_ report: SecretReportedGrant, in model: SecretsViewModel, on session: SecretVaultSession?) {
        guard model.canChange, model.session === session, presentedViewController == nil else { return }
        let place = model.reports.first { $0.memberID == report.reference.memberID }
        let prompt = SecretReport.question(report, by: place, here: model.computerLabel,
            hasOwnSecret: model.entries.contains { $0.name == report.secretName }) { directory.entry(agentID: $0) }
        PaperConfirmationController(prompt, regularForm: Self.confirmationForm) { [oneComputer = self.model.oneComputer] in
            oneComputer.clearNotice()
            Task { await model.revoke(report, on: session) }
        }.present(from: self)
    }

    /// Asks the home for the delete statement first, so the sheet can say
    /// what the delete reaches; the card's button reads "Checking…" meanwhile.
    /// When the request is refused, the page's notice says why and no sheet
    /// shows. `session` is the vault whose list showed the target: the
    /// statement is asked for only there, and the review keeps that session.
    private func confirmDelete(_ target: SecretDeleteTarget, in model: SecretsViewModel, on session: SecretVaultSession?) {
        guard model.canChange, model.session === session, presentedViewController == nil else { return }
        switch target {
        case let .own(entry):
            guard !self.model.oneComputer.isOldCopy(entry, on: model.home.home?.computerKey) else { return }
        case .elsewhere:
            // Only a secret that can move between computers leaves an old copy.
            break
        }
        self.model.oneComputer.clearNotice()
        Task { [weak self] in
            guard let review = await model.reviewDelete(target, on: session) else { return }
            self?.presentDelete(review, in: model)
        }
    }

    /// "Keep only on …", "Keep on one computer…" or "Share with all your
    /// computers". The vault asks the person itself, so nothing is asked here
    /// but which computer, where several can keep the secret.
    private func press(_ offer: SecretsOnOneComputer.Offer, for entry: SecretListEntry) {
        let oneComputer = model.oneComputer
        guard presentedViewController == nil else { return }
        switch offer {
        case let .keep(place): Task { await oneComputer.keep(entry, on: place) }
        case let .share(place): Task { await oneComputer.share(entry, on: place) }
        case .chooseKeeper:
            guard let choice = oneComputer.chooseKeeper(for: entry) else { return }
            present(SecretKeeperSheet(choice: choice) { Task { await oneComputer.keep(choice) } }, animated: true)
            Task { await oneComputer.fill(choice) }
        }
    }

    /// Cancel sends nothing: the issued statement simply expires at the
    /// vault. Confirm signs it with the owner check and sends it once, and
    /// only while the vault that issued it is still current.
    private func presentDelete(_ review: SecretsViewModel.DeleteReview, in model: SecretsViewModel) {
        guard view.window != nil, presentedViewController == nil else { return }
        let oneComputer = self.model.oneComputer
        let prompt = PaperConfirmationContent.Prompt(
            title: Self.deleteTitle(review.proposal, place: { oneComputer.programPlace($0) }),
            message: Self.deleteMessage(review.proposal, computer: model.computerLabel, place: { oneComputer.programPlace($0) }),
            confirmTitle: VerificationWords.delete, confirmSymbol: model.ownerCheck.symbol, multilineTextSpacing: 2)
        PaperConfirmationController(prompt, regularForm: Self.confirmationForm) {
            Task { await model.confirmDelete(review) }
        }.present(from: self)
    }

    private struct RenderToken: Equatable {
        let session: ObjectIdentifier?
        let home: SecretsHomeModel.Phase
        let phase: SecretsViewModel.Phase
        let unasked: String?
        let homeNotice: String?
        let notice: TroubleNote?
        let canChange: Bool
        let keys: [SecretSSHKeySummary]
        let unreadableKeys: Int
        let hasUnreadReports: Bool
        let hasUnknownRevokes: Bool
        let fleet: SecretFleetPage?
        let stale: Bool
        let query: String
        let revoking: Set<String>
        let revokedElsewhere: Set<String>
        let reports: [SecretReport]
        let revokedReports: Set<String>
        let deleting: SecretDeleteTarget.ID?
        let checkingDelete: SecretDeleteTarget.ID?
        let loadingFlowID: String?
        let flowNotices: [String: String]
        let oneComputer: SecretsOnOneComputer.Drawing
        let edits: [KeyEditRules.Card?]
        let ages: [String]
    }

    override func renderToken() -> MenuRenderToken {
        publishAddAction()
        let entries = model.entries
        let fleet = model.fleetPage
        let oneComputer = model.oneComputer.drawing
        let otherCards = model.oneComputer.cards
        let copies: [SecretFleetGrant] = (entries.map(\.name) + (fleet?.onlyElsewhere ?? [])).flatMap { name in
            (fleet?.groups(for: name) ?? []).flatMap(\.copies.grants)
        }
        var ages: [String] = entries.flatMap { entry -> [String] in
            entry.grants.map { SecretPresentation.grantDetails($0, now: now) } +
                entry.flowGrants.map { SecretPresentation.flowGrantDetails($0, now: now) }
        }
        ages += entries.flatMap(\.fleetGrants).map { SecretFleetPresentation.details($0, now: now) }
        ages += model.sshKeys.flatMap(\.grants).map { SecretPresentation.grantDetails($0, now: now) }
        ages += model.sshKeys.flatMap(\.fleetGrants).map { SecretFleetPresentation.details($0, now: now) }
        ages += copies.map { SecretFleetPresentation.details($0, now: now) }
        let reports = model.reports
        ages += reports.flatMap(\.secrets).flatMap(\.grants).map { SecretReport.details($0, now: now) }
        for card in otherCards {
            let copies = card.model.fleetPage?.groups(for: card.entry.name).flatMap(\.copies.grants) ?? []
            ages += (card.entry.fleetGrants + copies).map { SecretFleetPresentation.details($0, now: now) }
        }
        return MenuRenderToken(RenderToken(session: model.session.map(ObjectIdentifier.init),
            home: model.home.phase, phase: model.phase, unasked: model.home.unaskedLine,
            homeNotice: model.home.notice, notice: model.notice, canChange: model.canChange,
            keys: model.sshKeys, unreadableKeys: model.unreadableSSHKeyCount, hasUnreadReports: model.hasUnreadReports, hasUnknownRevokes: model.hasUnknownRevokes, fleet: fleet, stale: model.isShowingStale, query: query,
            revoking: model.revoking, revokedElsewhere: model.revokedElsewhere, reports: reports,
            revokedReports: model.revokedReports, deleting: model.deleting,
            checkingDelete: model.checkingDelete, loadingFlowID: loadingFlowID, flowNotices: flowNotices,
            oneComputer: oneComputer, edits: entries.map(model.editCard) + otherCards.map { $0.model.editCard(for: $0.entry) }, ages: ages))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        retainedCards.prune()
        let layout = SecretLayout(category: category)
        let wide = max(1, width - 24)
        func label(_ text: String, font: SecretTypography = .body) -> MenuBox {
            layout.text(text, font, Palette.inkSoft, width: wide, alignment: .center)
        }
        func placeholder(_ rows: [MenuBox]) -> MenuBox {
            MenuBox.column(rows, gap: 12, centered: true, width: width).inset(top: 100, width: width)
        }
        func tryAgain() -> MenuBox {
            layout.button(String(localized: .Secrets.tryAgain), .secondary, width: wide) { [model] in Task { await model.reload() } }
        }
        func symbol(_ name: String) -> MenuBox {
            let size = PaperText.font(.largeTitle, category: category).pointSize
            return layout.icon(name, size: size, color: Palette.inkFaint, weight: .light)
        }
        func report(_ heading: String, _ lines: [SecretHome.Line], retries: Bool) -> MenuBox {
            let reports = lines.map { line in
                line.note.box(.caption1, Palette.ink, weight: .medium, width: wide - 28, category: category) {
                    layout.text($0, .meta, width: wide - 28)
                }
            }
            let card = MenuBox.column(reports, gap: 8, width: wide - 28).inset(x: 14, top: 14, bottom: 14)
                .card(.warm(radius: 16))
            return placeholder([symbol("questionmark.folder"), label(heading), card] + (retries ? [tryAgain()] : []))
        }
        switch model.home.phase {
        case .checking:
            return [placeholder([.spinner(category: category), label(String(localized: .Secrets.secretsFinding), font: .meta)])]
        case .noVault:
            return [placeholder([symbol("key.slash"), label(SecretHome.noVaultLine)])]
        case let .vaultHeld(holds, phone):
            return [placeholder([symbol("key.slash")] + holds.map {
                RemotePairingVaultHoldNotice.box($0, fingerprint: phone, width: wide - 28, category: category)
                    .inset(x: 14, top: 14, bottom: 14, width: wide).card(.warm(radius: 16))
            } + [tryAgain()])]
        case let .disagreement(lines):
            return [report(SecretHome.disagreementHeading, lines, retries: false)]
        case let .incomplete(lines):
            return [report(SecretHome.incompleteHeading, lines, retries: true)]
        case let .homeUnreachable(home, lines):
            return [report(String(localized: .Secrets.secretsHomeUnreachable(computer: home.displayName)),
                           lines, retries: true)]
        case .found: break
        }
        var rows: [MenuBox] = [layout.text(SecretPresentation.introduction(computer: model.computerLabel,
                                                                          onEveryComputer: model.fleet != nil), .body,
            Palette.inkSoft, width: width - 4).inset(x: 2, top: 18, width: width)]
        func note(_ text: String) -> MenuBox {
            layout.text(text, .meta, Palette.inkFaint, width: width - 4).inset(x: 2, width: width)
        }
        if let unasked = model.home.unaskedLine { rows.append(note(unasked)) }
        if let notice = model.home.notice { rows.append(note(notice)) }
        for notice in (model.canChange ? [model.notice].compactMap { $0 } : []) + model.oneComputer.notices {
            rows.append(layout.noted("info.circle", notice, color: Palette.inkSoft, width: width - 28)
                .inset(x: 14, top: 14, bottom: 14, width: width).card(.warm(radius: 16)))
        }
        switch model.phase {
        case .loading:
            rows.append(placeholder([.spinner(category: category), label(String(localized: .Secrets.secretsReading(computer: model.computerLabel)), font: .meta)]))
        case let .cannot(line): rows.append(placeholder([symbol("lock.slash"), label(line)]))
        case let .failed(note):
            let words = note.box(.subheadline, Palette.inkSoft, isCentered: true, width: wide, category: category) { label($0) }
            rows.append(placeholder([words, tryAgain()]))
        case .needsRetry: rows.append(tryAgain())
        case .loaded:
            let entries = model.oneComputer.homeEntries
            let oneComputer = model.oneComputer
            let kept = oneComputer.cards
            let fleet = model.fleetPage?.leavingOut(oneComputer.keptNames)
            let computer = model.computerLabel
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let elsewhere = (fleet?.onlyElsewhere ?? []).filter { trimmed.isEmpty || $0.localizedCaseInsensitiveContains(trimmed) }
            let allReports = model.reports
            let reports = allReports.compactMap { $0.matching(query) }
            let allPrograms = oneComputer.programCards
            let programs = allPrograms.filter { trimmed.isEmpty || $0.program.name.localizedCaseInsensitiveContains(trimmed) }
            if let fleet, !fleet.catchUpComplete { rows.append(note(SecretFleetPresentation.catchUpLine(computer))) }
            let hasSearch = !entries.isEmpty || !kept.isEmpty || !model.sshKeys.isEmpty || !(fleet?.onlyElsewhere.isEmpty ?? true)
                || !allPrograms.isEmpty || !allReports.isEmpty
            if hasSearch {
                search.configure(query: query, category: category)
                rows.append(MenuBox(size: CGSize(width: width, height: PaperSearchRow.height(category)), make: { [search] in search })
                    .retainingView(for: "search"))
            }
            if model.isShowingStale { rows.append(note(SecretsViewModel.staleNotice)) }
            if !hasSearch && model.unreadableSSHKeyCount == 0 { rows.append(note(model.emptyLine)) }
            if model.unreadableSSHKeyCount > 0 { rows.append(note(SecretPresentation.unreadableSSHKeysLine(model.unreadableSSHKeyCount))) }
            let matches = SecretPresentation.filter(entries, query: query)
            let keptMatches = kept.filter { !SecretPresentation.filter([$0.entry], query: query).isEmpty }
            let keys = model.sshKeys.filter { key in
                query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || ([key.credentialID, key.fingerprint] + key.grants.compactMap(\.localUse?.line))
                        .contains { $0.localizedCaseInsensitiveContains(query) }
            }
            if hasSearch, matches.isEmpty, keptMatches.isEmpty, keys.isEmpty, elsewhere.isEmpty, programs.isEmpty, reports.isEmpty {
                rows.append(PaperSearchRow.emptyResult(String(localized: .Secrets.secretsNoMatch(query: query)), width: width, category: category))
            }
            let cards = SecretListCards(layout: layout, width: width, now: now, revoking: model.revoking,
                revokedElsewhere: model.revokedElsewhere, deleting: model.deleting, checkingDelete: model.checkingDelete,
                loadingFlowID: loadingFlowID, flowNotices: flowNotices, directory: directory, retainedCards: retainedCards,
                fleet: fleet, computer: computer,
                keeper: { $0.sharing.isKeptOnOneComputer ? oneComputer.home?.name ?? computer : nil },
                offer: { oneComputer.offer(for: $0) },
                press: { [weak self] in self?.press($0, for: $1) },
                isChanging: { entry in
                    guard let target = oneComputer.sending, target.name == entry.name else { return false }
                    // The same name on another computer's card is that card's change.
                    return !kept.contains { $0.place.key == target.key && $0.entry.name == target.name }
                },
                hasChangeUnderWay: oneComputer.sending != nil,
                offersDelete: { !oneComputer.isOldCopy($0, on: oneComputer.home?.key) },
                editCard: model.editCard,
                offerEdit: { [weak self] in !oneComputer.isOldCopy($0, on: oneComputer.home?.key) && self?.onEdit != nil },
                edit: { [weak self, model] in self?.onEdit?($0, model) },
                revoke: { [weak self, model, session = model.session] in self?.confirmRevoke($0, in: model, on: session) },
                delete: { [weak self, model, session = model.session] in self?.confirmDelete($0, in: model, on: session) },
                openFlow: { [weak self, model, session = model.session] grant, name in
                    Task { await self?.openFlow(grant, secretName: name, in: model, on: session) }
                })
            // One list in the order of the names, whichever computer a card belongs to.
            let secrets = matches.map { ($0.name, cards.secret($0)) }
                + keptMatches.map { ($0.entry.name, keptCard($0, layout: layout, width: width)) }
            rows += secrets.enumerated().sorted { first, second in
                switch first.element.0.localizedStandardCompare(second.element.0) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: first.offset < second.offset
                }
            }.map(\.element.1)
            rows += keys.map(cards.sshKey)
            if !elsewhere.isEmpty || !programs.isEmpty {
                rows.append(layout.text(SecretFleetPresentation.onlyElsewhereHeading, .row, Palette.ink, width: width - 4, header: true)
                    .inset(x: 2, top: 6, width: width))
                rows += elsewhere.map(cards.elsewhere)
                rows += programs.map(cards.program)
            }
            let reported = SecretReportCards(layout: layout, width: width, now: now, computer: computer, revoking: model.revoking,
                revoked: model.revokedReports, directory: directory, retainedCards: retainedCards,
                revoke: { [weak self, model, session = model.session] in self?.confirmRevoke($0, in: model, on: session) })
            rows += reports.flatMap(reported.rows)
            if model.hasUnknownRevokes, trimmed.isEmpty { rows.append(note(String(localized: .Secrets.secretRevokesUnknown))) }
            if model.hasUnreadReports, trimmed.isEmpty { rows.append(note(String(localized: .Secrets.secretReportedUnread))) }
        }
        return rows
    }

    /// A secret that another computer keeps alone. Everything on the card goes
    /// to that computer: its model is bound to that computer's session.
    private func keptCard(_ card: SecretsOnOneComputer.Card, layout: SecretLayout, width: CGFloat) -> MenuBox {
        let oneComputer = model.oneComputer
        let model = card.model
        let session = model.session
        let name = card.entry.name
        let notice = flowNotices[Self.flowNotice(name, on: card.place.key)]
        return SecretListCards(layout: layout, width: width, now: now, revoking: model.revoking,
            revokedElsewhere: model.revokedElsewhere, deleting: model.deleting, checkingDelete: model.checkingDelete,
            loadingFlowID: loadingFlowID, flowNotices: notice.map { [name: $0] } ?? [:], directory: directory, retainedCards: retainedCards,
            fleet: model.fleetPage, computer: card.place.name,
            keeper: { $0.isForAProgram || $0.sharing.isKeptOnOneComputer ? card.place.name : nil },
            offer: { _ in oneComputer.offer(for: card) },
            press: { [weak self] in self?.press($0, for: $1) },
            isChanging: { _ in oneComputer.sending == .init(key: card.place.key, name: name) },
            hasChangeUnderWay: oneComputer.sending != nil,
            offersDelete: { !oneComputer.isOldCopy($0, on: card.place.key) },
            offersActions: card.answers, otherComputerKey: card.place.key,
            editCard: model.editCard,
            offerEdit: { [weak self] in !oneComputer.isOldCopy($0, on: card.place.key) && self?.onEdit != nil },
            edit: { [weak self, model] in self?.onEdit?($0, model) },
            revoke: { [weak self] in self?.confirmRevoke($0, in: model, on: session) },
            delete: { [weak self] in self?.confirmDelete($0, in: model, on: session) },
            openFlow: { [weak self] grant, name in Task { await self?.openFlow(grant, secretName: name, in: model, on: session) } }
        ).secret(card.entry)
    }

    private static func flowNotice(_ secretName: String, on key: String) -> String { "\(key)/\(secretName)" }

    private func openFlow(_ grant: SecretFlowGrantSummary, secretName name: String, in model: SecretsViewModel,
                          on session: SecretVaultSession?) async {
        guard loadingFlowID == nil, model.canChange, model.session === session else { return }
        let secretName = model === self.model ? name : Self.flowNotice(name, on: model.home.home?.computerKey ?? "")
        loadingFlowID = grant.grantID
        flowNotices[secretName] = nil
        refresh()
        defer { loadingFlowID = nil; refresh() }
        guard let flows, let computerID = model.home.home?.computerKey else {
            flowNotices[secretName] = String(localized: .Secrets.secretFlowUnread)
            return
        }
        do {
            let selection = try await flows.installedFlow(flowID: grant.flowID, version: grant.version, computerID: computerID)
            guard model.session === session, model.canChange else { return }
            guard let selection else {
                flowNotices[secretName] = String(localized: .Secrets.secretFlowNotInstalled(computer: model.computerLabel))
                return
            }
            guard view.window != nil, presentedViewController == nil else { return }
            let flow = selection.flow
            let id = selection.computer.id
            let sheet = FlowSheet(flow: flow, audience: FlowPresentation.audienceLabel(of: flow, agentName: {
                AgentCreatureDirectory.shared.entry(agentID: $0)?.name
            }), computerName: selection.computer.name, showsComputer: flows.computers.count > 1,
                creature: { AgentCreatureDirectory.creature(of: $0) },
                loadDetails: { try await flows.details(flowID: flow.flowId, computerID: id) },
                uninstall: { await flows.uninstall(flowID: flow.flowId, computerID: id) })
            sheet.controls = flows.controls(flowID: flow.flowId, computerID: id, serves: selection.serves)
            PaperSheetStyle.apply(to: sheet, detents: [.large()])
            sheet.onDismiss = { [model] in Task { await model.reload() } }
            present(sheet, animated: true)
        } catch {
            guard model.session === session else { return }
            flowNotices[secretName] = String(localized: .Secrets.secretFlowUnread)
        }
    }

}
