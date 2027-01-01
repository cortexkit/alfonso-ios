import UIKit

final class ConnectionHistoryPage: ConnectionsPaperPage, UIScrollViewDelegate {
    let presentation: ConnectionPresentation
    private let openEntry: (ConnectionPresentation, ConnectionWire.AuditEntry) -> Void
    /// How many entries the page was last drawn with. Its height says nothing about later ones.
    private var drawnEntries = 0

    init(model: ConnectionsModel, presentation: ConnectionPresentation,
         openEntry: @escaping (ConnectionPresentation, ConnectionWire.AuditEntry) -> Void,
         close: @escaping () -> Void) {
        self.presentation = presentation
        self.openEntry = openEntry
        super.init(model: model, computerID: presentation.key.computerID, close: close)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: .Connections.connDoneHeading))
        scroll.delegate = self
    }

    override func viewWillAppear(_ animated: Bool) {
        model.showHistory(presentation)
        super.viewWillAppear(animated)
    }

    /// While a page is still coming in, UIKit can tell it on a slow device that it has left, and that closes the history.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        model.showHistory(presentation)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        loadNextIfNearEnd()
    }

    override func leave() {
        if model.isCurrentVisit(presentation) { model.closeHistory() }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { loadNextIfNearEnd() }

    private func loadNextIfNearEnd() {
        guard view.window != nil, scroll.bounds.height > 0, scroll.contentSize.height > 0,
              model.history.hasReadPage, model.history.nextCursor != nil, model.history.problem == nil,
              !model.history.isLoading, !model.history.finished, drawnEntries == model.history.entries.count,
              scroll.contentOffset.y + scroll.bounds.height >= scroll.contentSize.height - 60 else { return }
        model.loadMoreHistory(presentation)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = ConnectionPageLayout(width: width, category: category)
        guard model.presentation == presentation else {
            return unavailableHistory(layout, in: presentation, retryID: "connection-history-retry")
        }
        let history = model.history
        drawnEntries = history.entries.count
        if history.nextCursor != nil, history.problem == nil, !history.isLoading {
            // A short page may not fill the viewport enough to generate a scroll event.
            Task { @MainActor [weak self] in self?.loadNextIfNearEnd() }
        }
        let rows = ConnectionHistoryRows(layout: layout, model: model)
        return rows.list(history, entries: history.entries, prefix: "connection-history", full: true, open: { [weak self] entry in
            guard let self, self.model.accepts(self.presentation),
                  let current = self.model.history.entries.first(where: { $0.id == entry.id }) else { return }
            self.openEntry(self.presentation, current)
        }, retry: { [weak self] in self?.retry() })
    }

    private func retry() {
        guard model.accepts(presentation) else { return }
        if model.history.problem == .nonadvancingCursor {
            model.closeHistory()
            model.showHistory(presentation)
        } else {
            model.loadMoreHistory(presentation)
        }
    }
}

final class ConnectionEntryPage: ConnectionsPaperPage {
    private let presentation: ConnectionPresentation
    private let openedEntry: ConnectionWire.AuditEntry

    init(model: ConnectionsModel, presentation: ConnectionPresentation, entry: ConnectionWire.AuditEntry,
         close: @escaping () -> Void) {
        self.presentation = presentation
        self.openedEntry = entry
        super.init(model: model, computerID: presentation.key.computerID, close: close)
    }

    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = ConnectionPageLayout(width: width, category: category)
        guard let entry = model.latestEntry(openedEntry, in: presentation) else {
            setBar(String(localized: .Connections.connDoneHeading))
            return unavailableHistory(layout, in: presentation, retryID: "connection-entry-retry")
        }
        setBar(entry.title)
        let agent: AgentFleetAvatarRow? = if case .agent(let id) = entry.holder { model.agent(id) } else { nil }
        var facts: [(caption: String, value: String, color: UIColor, icon: MenuBox?)] = [
            (String(localized: .Connections.connEntryTime), entry.time(relativeTo: now), PaperPalette.ink, nil),
            (String(localized: .Connections.connLabelWho), model.holderName(entry.holder), PaperPalette.ink, layout.holderIcon(entry.holder, agent: agent)),
            (String(localized: .Connections.connEntryAction), entry.title, PaperPalette.ink, nil),
        ]
        for target in entry.targets {
            let value = target.value ?? String(localized: .Connections.connTargetUnavailable)
            facts.append((String(localized: .Connections.connLabelTo), target.ruleID == nil ? value : String(localized: .Connections.connTargetByRule(target: value)), PaperPalette.ink, nil))
        }
        facts.append((String(localized: .Connections.connEntryVerdict), entry.verdictTitle, entry.verdictColor, nil))
        facts.append((String(localized: .Connections.connEntryOutcome), entry.outcomeTitle, PaperPalette.ink, nil))
        if let reason = entry.refusalReason { facts.append((String(localized: .Connections.connEntryWhy), reason, PaperPalette.brick, nil)) }
        if entry.verdict == .refused, let code = entry.reasonCode { facts.append((String(localized: .Connections.connLabelCode), code, PaperPalette.ink, nil)) }
        return [layout.group(facts.enumerated().map { index, fact in
            layout.padded(layout.leading(fact.icon, width: layout.inside) { width in
                .column([layout.note(fact.caption, width: width), layout.body(fact.value, width: width, color: fact.color)], gap: 4)
            }, divider: index < facts.count - 1)
        })]
    }
}

private extension ConnectionsPaperPage {
    func unavailableHistory(_ layout: ConnectionPageLayout, in presentation: ConnectionPresentation,
                            retryID: String) -> [MenuBox] {
        guard let computer = pairedComputerName() else {
            return [layout.note(unpairedMessage)]
        }
        guard model.isCurrentVisit(presentation) else { return [layout.note(ConnectionPageCopy.missing)] }

        let message: String
        var causes: Trouble.Causes?
        switch model.detailState {
        case .loading: return [layout.spinner()]
        case .unpaired: return [layout.note(unpairedMessage)]
        case .missing, .ready: return [layout.note(ConnectionPageCopy.missing)]
        case .offline: message = ConnectionPageCopy.overviewOffline(computer)
        case .unreadable, .unavailable:
            (message, causes) = (ConnectionPageCopy.overviewUnreadable(computer), model.overviews[presentation.key.computerID]?.causes)
        }
        return [layout.note(ConnectionPageCopy.unread(causes, computer, message)), layout.link(String(localized: .Connections.tryAgain), id: retryID) { [weak self] in
            guard let self, self.model.isCurrentVisit(presentation), self.model.presentation == nil else { return }
            self.model.refresh()
        }.inset(top: 8)]
    }
}
