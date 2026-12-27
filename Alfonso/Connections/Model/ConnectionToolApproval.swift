import Foundation

/// The tools of one connection that wait for the person, as its page shows them.
struct ConnectionToolReview {
    enum Status {
        /// Nothing waits, so nothing was read.
        case idle
        case loading, loaded, failed, unavailable
        /// The computer hasn't got a whole list from the server yet.
        case listing
    }

    var status: Status = .idle
    private(set) var tools: [ConnectionWire.WaitingTool] = []
    private(set) var unshown = 0
    /// The list on the screen may no longer be what waits, so it has to be read
    /// again before anyone can say yes to it.
    private(set) var isOutdated = false
    /// False for a moment after the list has changed under the person's finger.
    fileprivate(set) var isArmed = true
    fileprivate var revision = UUID()
    private var hasShownTools = false

    /// What the page lists and one yes approves.
    var shown: [ConnectionWire.WaitingTool] { Array(tools.prefix(ConnectionWire.WaitingTool.mostAtOnce)) }
    var later: Int { tools.count - shown.count }

    fileprivate mutating func distrust() { isOutdated = true }

    /// Returns whether this took the place of another list on the screen.
    fileprivate mutating func show(_ list: ConnectionWire.ToolList) -> Bool {
        status = .loaded
        isOutdated = false
        guard list.waiting != tools || list.unshown != unshown else { return false }
        let replaces = hasShownTools
        tools = list.waiting
        unshown = list.unshown
        revision = UUID()
        hasShownTools = replaces || !tools.isEmpty
        return replaces
    }

    fileprivate mutating func clear(_ status: Status) {
        let hadShownTools = hasShownTools
        self = ConnectionToolReview()
        self.status = status
        hasShownTools = hadShownTools
    }

    fileprivate mutating func remove(_ approved: [ConnectionWire.WaitingTool]) {
        tools.removeAll { tool in approved.contains(tool) }
        revision = UUID()
    }
}

/// A yes to the tools that were on the screen when it was offered.
struct ConnectionToolDecision {
    fileprivate let presentation: ConnectionPresentation
    fileprivate let revision: UUID
    let tools: [ConnectionWire.WaitingTool]
}

extension ConnectionPendingMutation {
    /// An approval whose fate, or whose effect, the next list of tools tells.
    var isApprovalAwaitingList: Bool {
        guard case .approve = edit else { return false }
        return switch phase {
        case .readback, .unconfirmed: true
        case .sending, .lookup: false
        }
    }
}

extension ConnectionsModel {
    /// Whether the open connection's computer takes this approval from a phone.
    var offersToolApproval: Bool {
        operations.contains(.connectionsToolsApprove) && selectedConnection?.programChanged == false
    }

    func toolDecision(in presentation: ConnectionPresentation) -> ConnectionToolDecision? {
        guard offersToolApproval, canSend(.connectionsToolsApprove, in: presentation), !toolReview.shown.isEmpty,
              toolReview.isArmed, !toolReview.isOutdated else { return nil }
        return .init(presentation: presentation, revision: toolReview.revision, tools: toolReview.shown)
    }

    @discardableResult
    func submit(_ decision: ConnectionToolDecision) -> Bool {
        guard let current = toolDecision(in: decision.presentation), current.revision == decision.revision,
              current.tools == decision.tools else { return false }
        return begin(.approve(decision.tools), in: decision.presentation)
    }

    func toolsWereApproved(_ tools: [ConnectionWire.WaitingTool], key: ConnectionKey, id: UUID) {
        if case .answered(let rows, _)? = overviews[key.computerID], let row = rows.first(where: { $0.id == key }) {
            recordWaitingTools(max(0, row.connection.waitingTools - tools.count), for: key)
        }
        guard presentation?.key == key else {
            finish(.saved, key: key, id: id)
            return
        }
        toolReview.remove(tools)
        startReadback(.confirmed(ruleID: nil, unchanged: false), key: key)
    }

    /// Nothing was approved. Some refusals also say that the list is no longer
    /// what waits, or that only the computer itself takes this approval.
    func approvalWasRefused(_ result: ConnectionMutationFeedback, key: ConnectionKey, id: UUID) {
        var result = result
        var listChanged = result == .toolsChanged
        if case .failed(let code, _, _) = result {
            switch code {
            case "tool_revision_changed":
                result = .toolsChanged
                listChanged = true
            case "unknown_tool", "tool_not_held", "credential_returning_tool": listChanged = true
            case "caller_not_allowed", "local_server_needs_this_computer":
                if selectedKey == key { operations.remove(.connectionsToolsApprove) }
            default: break
            }
        }
        finish(result, key: key, id: id)
        guard listChanged, presentation?.key == key else { return }
        toolReview.distrust()
        reloadTools(for: key, evenIfNoneWait: true)
    }

    func didReadTools(_ result: ConnectionRead<ConnectionWire.ToolList>, for key: ConnectionKey, settling: UUID?) {
        var read: ConnectionWire.ToolList?
        switch result {
        case .loaded(let list) where list.listing == .listed:
            read = list
            if toolReview.show(list) { rearmTools() }
            recordWaitingTools(list.waiting.count + list.unshown, for: key)
        case .loaded(let list) where list.listing == .pending: toolReview.clear(.listing)
        case .unavailable: toolReview.clear(.unavailable)
        case .loading, .failed, .loaded:
            toolReview.status = .failed
            toolReview.distrust()
        }
        revalidateQueuedEdit(for: key)
        settleApproval(settling, with: read, key: key)
    }

    /// After a lost answer the list decides: a tool that no longer waits was approved.
    private func settleApproval(_ id: UUID?, with list: ConnectionWire.ToolList?, key: ConnectionKey) {
        guard let id, let mutation = pending[key], mutation.id == id, mutation.isApprovalAwaitingList,
              case .approve(let sent) = mutation.edit else { return }
        if case .readback(_, .confirmed) = mutation.phase {
            finish(list == nil ? .savedRefreshUnavailable : .saved, key: key, id: id)
            return
        }
        guard let list else {
            // A computer that no longer offers the list can't settle this later either.
            if toolReview.status == .unavailable { finish(.unconfirmed, key: key, id: id) } else { pending[key]?.phase = .unconfirmed }
            return
        }
        // A row that can't be read may be one of the tools that were sent.
        let waits = list.unshown > 0 || sent.contains { tool in
            list.waiting.contains { $0.name.utf8.elementsEqual(tool.name.utf8) }
        }
        finish(waits ? .toolsStillWaiting : .saved, key: key, id: id)
    }

    /// The second press of a double press, or one meant for the list before,
    /// can land right after a new list took its place.
    private func rearmTools() {
        toolReview.isArmed = false
        let revision = toolReview.revision
        Task { [weak self, toolRearmDelay] in
            try? await Task.sleep(for: toolRearmDelay)
            guard let self, self.toolReview.revision == revision else { return }
            self.toolReview.isArmed = true
        }
    }
}
