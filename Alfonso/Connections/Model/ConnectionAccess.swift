import Foundation

/// The person's last press on "Ask me when a Fonso needs more access".
struct ConnectionAccessChange: Equatable {
    let id = UUID()
    let isOn: Bool
    var feedback: ConnectionMutationFeedback = .saving

    var isUnderWay: Bool { feedback == .saving }
}

extension ConnectionsModel {
    /// What the switch shows: the person's press while it is being saved, and
    /// otherwise what the computer said.
    func asksForAccess(in presentation: ConnectionPresentation) -> Bool? {
        guard self.presentation == presentation, let served = selectedConnection?.asksForAccess else { return nil }
        guard let change = accessChanges[presentation.key], change.isUnderWay else { return served }
        return change.isOn
    }

    func canSetAskForAccess(in presentation: ConnectionPresentation) -> Bool {
        accepts(presentation) && operations.contains(.connectionsAskForAccessSet)
            && accessChanges[presentation.key]?.isUnderWay != true
    }

    @discardableResult
    func setAskForAccess(_ on: Bool, in presentation: ConnectionPresentation) -> Task<Void, Never>? {
        let key = presentation.key
        guard canSetAskForAccess(in: presentation), let context = context(for: key),
              let source = source(for: key) else { return nil }
        let change = ConnectionAccessChange(isOn: on)
        accessChanges[key] = change
        let request = ConnectionWire.Request.setAskForAccess(connectionID: key.connectionID, on: on)
        let mayDispatch: @Sendable () -> Bool = { [gate = context.gate] in gate.allows && source.isCurrentRuleSource }
        return Task {
            do {
                let reply = try await source.client.callTracked(method: request.method, params: request.checkedParams(),
                                                                dispatchAllowed: mayDispatch)
                let saved = try JSONDecoder().decode(ConnectionWire.AskForAccessReply.self, from: reply.body)
                guard saved.connectionID.utf8.elementsEqual(key.connectionID.utf8), saved.isOn == on else {
                    await checkAskForAccess(change, for: key)
                    return
                }
                guard accessChanges[key]?.id == change.id else { return }
                accessChanges[key] = nil
                updateConnection(key) {
                    $0.asksForAccess = on
                    // Switching it off also takes the open question back.
                    if !on { $0.accessRequest = nil }
                }
            } catch {
                let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
                if let refusal = ConnectionWire.Refusal(cause) {
                    guard accessChanges[key]?.id == change.id else { return }
                    if refusal.code == "unknown_connection" { connectionWasRefused(key) }
                    else { accessChanges[key]?.feedback = .failed(code: refusal.code, field: refusal.field,
                                                                               causes: Trouble.Causes(refusal: cause)) }
                } else if cause.provedNotSent {
                    guard accessChanges[key]?.id == change.id else { return }
                    accessChanges[key]?.feedback = .failed(code: nil, field: nil)
                } else {
                    await checkAskForAccess(change, for: key)
                }
            }
        }
    }

    /// The answer was lost, so the computer's list says what the switch is now.
    private func checkAskForAccess(_ change: ConnectionAccessChange, for key: ConnectionKey) async {
        let read = await rereadAccess(for: key)
        guard accessChanges[key]?.id == change.id else { return }
        switch read {
        case .sameRow where selectedConnection?.asksForAccess == change.isOn: accessChanges[key] = nil
        case .sameRow: accessChanges[key]?.feedback = .failed(code: nil, field: nil)
        case .otherRow, .noAnswer: accessChanges[key]?.feedback = .unconfirmed
        }
    }

    enum AccessReread { case sameRow, otherRow, noAnswer }

    /// Reads what the list says about access again, and leaves the rest of the
    /// open page as it is.
    func rereadAccess(for key: ConnectionKey) async -> AccessReread {
        guard presentation?.key == key, let source = source(for: key) else { return .noAnswer }
        let overview = await Self.readOverview(id: key.computerID, client: source.client)
        guard presentation?.key == key, case .answered(let rows, _) = overview else { return .noAnswer }
        guard let row = rows.first(where: { $0.id == key }), row.listing == context(for: key)?.listing,
              row.connection.state == selectedConnection?.state else { return .otherRow }
        updateConnection(key) { $0 = row.connection }
        return .sameRow
    }

    /// The person comes back from the approval card, which may have changed
    /// the sign-in, too.
    func returnedFromAccessCard(in presentation: ConnectionPresentation) async {
        guard accepts(presentation) else { return }
        if await rereadAccess(for: presentation.key) == .otherRow, accepts(presentation) { refresh() }
    }
}
