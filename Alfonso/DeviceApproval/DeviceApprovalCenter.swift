import CryptoKit
import Foundation
import SignedKit
import SubcFed

/// Who this phone is on the account, for checking that a challenge names
/// this phone as its actor.
struct DeviceApprovalIdentity: Equatable, Sendable {
    /// The account's ULID.
    let account: String
    /// This phone's rendezvous device id: its X25519 key in lowercase hex.
    let deviceID: String
}

/// What opening the rendezvous control socket told the center.
struct DeviceApprovalControlState: Equatable, Sendable {
    /// This phone's capabilities from the signed registry, or nil when the
    /// registry has no row for this phone.
    let capabilities: [String]?
    /// Whether the socket was opened with approval-notice handling. The
    /// phone opts in to notices only when it can record and present them.
    let noticesHandled: Bool
    /// The devices the signed registry lists, so a card can name the device
    /// an enrollment replaces.
    var registeredDevices: [DeviceApprovalRegisteredDevice] = []
}

/// How a card's action ended.
enum DeviceApprovalActionOutcome: Equatable, Sendable {
    /// The service recorded this phone's decision; the card is gone.
    case done
    /// The operation is no longer pending: another device or the timer
    /// decided it, or a decision whose answer was lost turned out to have
    /// landed. The card is gone; the resolved notice says how it ended.
    case settled
    /// This phone has no registered action key. No decision was signed or
    /// sent, so the same action may run once more after `setUpApprovals()`.
    case setupRequired
    /// The action stopped because this phone's action key couldn't be set up
    /// first. No decision was signed or sent.
    case setupFailed(DeviceApprovalSetupOutcome)
    /// Only the action key could remove this phone, and the phone has lost it. Another device has to do it.
    case onlyFromAnotherDevice
    /// The account holds an action key this phone no longer has. Offer
    /// successor enrollment.
    case successorRequired
    /// The operation changed since the card was shown (another version, a
    /// different predecessor, different keys). Nothing was signed; the card
    /// has been re-read and must be confirmed again.
    case cardChanged
    /// The answer to the decision was lost, also after sending it again, and
    /// re-reading the operation shows it still pending: the decision didn't
    /// land. The person may try again, which signs a fresh challenge.
    case notRecorded
    /// The answer was lost, also after sending the decision again, and the
    /// operation couldn't be re-read either. The next refresh shows how it ended.
    case outcomeUnknown
    /// The account has stored the removal but hasn't finished it.
    case removalStored
    /// Face ID or the passcode wasn't given, or the key couldn't sign.
    /// Nothing was sent.
    case notSigned
    /// The service refused.
    case refused(DeviceApprovalRefusal)
    /// The call failed before any decision could be sent.
    case failed(DeviceApprovalCallError)
}

/// How setting up approvals (registering the action key) ended.
enum DeviceApprovalSetupOutcome: Equatable, Sendable {
    case ready
    case successorRequired
    /// The registration challenge named another account or device.
    case contextMismatch
    case notSigned
    /// The registration's answer was lost twice; the next attempt retries.
    case outcomeUnknown
    /// The Secure Enclave couldn't make or keep a key.
    case keyUnavailable
    case refused(DeviceApprovalRefusal)
    case failed(DeviceApprovalCallError)
}

/// Runs the phone's device approvals: reads what is pending, signs and
/// sends decisions, registers the action key, opts in to notices and opens
/// tapped security pushes. Publishes everything to `DeviceApprovalModel`.
///
/// Every decision follows the same path: fetch a fresh challenge for the
/// card the person saw, let SubcFed check it against that card, sign it
/// (one Face ID or passcode prompt), and post it. A decision whose answer
/// was lost is posted once more, byte for byte: the service answers a repeat
/// with what it stored, so it can't decide twice. When that brings no answer
/// either, the operation is re-read.
@MainActor
final class DeviceApprovalCenter {
    let model: DeviceApprovalModel
    private let calls: DeviceApprovalCalls
    private let signer: any DeviceApprovalSigning
    private let keys: any DeviceApprovalActionKeyStoring
    private let identity: @Sendable () async throws -> DeviceApprovalIdentity
    private let connectControl: @Sendable () async throws -> DeviceApprovalControlState
    /// Asks the account whether this phone is no longer in it.
    private let confirmsRemoval: @Sendable () async -> Bool
    /// Has the app leave the account and delete everything of it.
    private let leaveAccount: @Sendable () async -> Void
    /// Deletes this phone's tap key (`TapKeyRegistry`). Required, so that a
    /// new caller can't leave the key behind without noticing.
    private let forgetTapKey: @MainActor () -> Void
    private let interactions: AgentInteractions

    /// A saved key whose registration is not yet confirmed, created or
    /// restored during this launch. Never register before saving its reference.
    private var unregisteredKey: DeviceApprovalActionKey?
    /// A signed registration whose answer was lost. See `submitRegistration`.
    private var unansweredRegistration: DeviceApprovalDecisionRequest?
    /// The set-up that is running, which every caller meanwhile waits for.
    private var runningSetup: Task<DeviceApprovalSetupOutcome, Never>?
    /// Whether the account knows the notice about an added computer. It refuses the whole update for a word that it doesn't know.
    private let knowsAddedComputers: @MainActor () -> Bool
    /// The notices that this launch has already asked for.
    private var optedInto: Set<String>?

    init(
        model: DeviceApprovalModel,
        calls: DeviceApprovalCalls,
        signer: any DeviceApprovalSigning,
        keys: any DeviceApprovalActionKeyStoring,
        identity: @escaping @Sendable () async throws -> DeviceApprovalIdentity,
        interactions: AgentInteractions = AgentInteractions(),
        confirmsRemoval: @escaping @Sendable () async -> Bool = { false },
        leaveAccount: @escaping @Sendable () async -> Void = {},
        knowsAddedComputers: @escaping @MainActor () -> Bool = { false },
        forgetTapKey: @escaping @MainActor () -> Void,
        connectControl: @escaping @Sendable () async throws -> DeviceApprovalControlState
    ) {
        self.model = model
        self.calls = calls
        self.signer = signer
        self.keys = keys
        self.identity = identity
        self.connectControl = connectControl
        self.confirmsRemoval = confirmsRemoval
        self.leaveAccount = leaveAccount
        self.knowsAddedComputers = knowsAddedComputers
        self.forgetTapKey = forgetTapKey
        self.interactions = interactions
    }

    /// The account's key of this phone, made and registered first if there is none yet.
    func actionKey(check: DeviceApprovalCheck) async -> (key: Data?, outcome: DeviceApprovalSetupOutcome) {
        let outcome = await setUpApprovals(check: check)
        return (outcome == .ready ? (try? keys.load())?.keyData : nil, outcome)
    }

    /// Whether the account knows this phone's key already.
    var hasActionKey: Bool { ((try? keys.load()) ?? nil).map { $0.phoneKeyID != nil && !$0.accountHoldsAnotherKey } ?? false }
    var accountHoldsAnotherKey: Bool { ((try? keys.load()) ?? nil)?.accountHoldsAnotherKey ?? false }

    /// Whether these are this phone and the key that the account has for it.
    func isThisPhone(device: DeviceApprovalValue, key: DeviceApprovalValue) async -> Bool {
        guard let installed = try? await identity(), let stored = try? keys.load(), !stored.accountHoldsAnotherKey else { return false }
        return device.rawValue == installed.deviceID && key.rawValue == stored.phoneKeyID
    }

    /// Makes this phone's key for the removal of a computer, or finds the one that it has by now. `again`: the account doesn't know that
    /// one, so it's registered once more.
    func keyForRemoval(check: DeviceApprovalCheck, again: Bool = false) async -> RemovalRules.Keyed {
        if again, var stored = try? keys.load(), stored.phoneKeyID != nil {
            stored.phoneKeyID = nil
            try? keys.save(stored)
        }
        return switch await setUpApprovals(check: check) {
        case .ready: .made
        case .notSigned: .stopped
        case .outcomeUnknown, .failed: .unreached
        case .refused(.retryLater): .tooMany
        case .refused(.notAuthenticated): .refused
        case .successorRequired, .contextMismatch, .keyUnavailable, .refused: .noKey
        }
    }

    /// Checks the removal challenge before the signer can show a system prompt. `check` is the one that has just made the key.
    func signRemoval(_ json: String, target: String, name: String, account: String, check: DeviceApprovalCheck? = nil) async -> RemovalRules.Signed {
        guard let installed = try? await identity(), installed.account == account,
              let challenge = try? RemovalChallenge(json: Data(json.utf8)),
              challenge.account.rawValue == installed.account,
              challenge.actor.deviceID.rawValue == installed.deviceID,
              challenge.action == .authorize, challenge.kind.rawValue == "revoke",
              challenge.target.roster == .rendezvous, challenge.target.deviceID.rawValue == target,
              target != installed.deviceID else { return .refused }
        guard let stored = try? keys.load(), !stored.accountHoldsAnotherKey,
              let phoneKeyID = stored.phoneKeyID else { return .noKey }
        guard challenge.actor.keyID.rawValue == phoneKeyID else { return .refused }
        do {
            let request = if let check {
                try await signer.sign(.removal(challenge), actionKeyData: stored.keyData, check: check)
            } else {
                try await signer.sign(.removal(challenge), actionKeyData: stored.keyData, reason: DeviceApprovalPromptReason.removeComputer(name))
            }
            guard let body = String(data: request.body, encoding: .utf8) else { return .refused }
            return .body(body: body)
        } catch {
            return .stopped
        }
    }

    // MARK: Refresh

    /// Brings the model up to date. Opens the control socket, which makes
    /// the service send every notice this phone hasn't acknowledged (SubcFed
    /// verifies each before the model sees it), opts in to notices if this
    /// phone hasn't, and reads the pending enrollments, the removals and the
    /// account's held merges. A failed merge read keeps the last cards and
    /// is tried again on the next refresh, never an empty list. Returns
    /// whether the lists were read.
    @discardableResult
    func refresh() async -> Bool {
        if let installed = try? await identity() {
            model.ownDeviceID = installed.deviceID
        }
        updateActionKeyStatus()
        if let control = try? await connectControl() {
            model.registeredDevices = control.registeredDevices
            await optInIfNeeded(control)
        }
        var complete = true
        let approvals = model.beginInventoryRead(.approval)
        do {
            let views = try await calls.pendingEnrollments()
            if model.isCurrentInventoryRead(approvals, for: .approval) { model.replaceEnrollments(views) }
            else { complete = false }
        } catch {
            complete = false
            noteRefusal(error)
        }
        let removals = model.beginInventoryRead(.removal)
        do {
            let views = try await calls.removals()
            if model.isCurrentInventoryRead(removals, for: .removal) { model.replaceRemovals(views) }
            else { complete = false }
        } catch {
            complete = false
            noteRefusal(error)
        }
        let merges = model.beginInventoryRead(.merge)
        do {
            let views = try await calls.mergeList()
            if model.isCurrentInventoryRead(merges, for: .merge) { model.replaceMerges(views) }
            else { complete = false }
        } catch {
            complete = false
            noteRefusal(error)
        }
        return complete
    }

    /// Opts in to security notices once per launch, preserving every other
    /// capability the registry holds for this phone. Once more when the
    /// account has learned a notice meanwhile.
    private func optInIfNeeded(_ control: DeviceApprovalControlState) async {
        guard control.noticesHandled, let current = control.capabilities else { return }
        guard let approvals = try? DeviceCapabilitiesUpdate.approvals(enabled: true, current: current),
              var update = try? DeviceCapabilitiesUpdate.accountDeletion(enabled: true, current: approvals.capabilities)
        else { return }
        if knowsAddedComputers() {
            guard let added = try? DeviceCapabilitiesUpdate.computerAdded(enabled: true, current: update.capabilities) else { return }
            update = added
        }
        let wanted = Set(update.capabilities)
        guard optedInto != wanted else { return }
        if Set(current) == wanted {
            optedInto = wanted
            return
        }
        do {
            try await calls.updateCapabilities(update)
            optedInto = wanted
        } catch {
            // Tried again on the next refresh. Until then the service keeps
            // its notices and sends them once this phone opts in.
        }
    }

    private func updateActionKeyStatus() {
        guard let stored = try? keys.load() else {
            if model.actionKey != .successorRequired { model.actionKey = .setupNeeded }
            return
        }
        if stored.accountHoldsAnotherKey {
            model.actionKey = .successorRequired
        } else if let phoneKeyID = stored.phoneKeyID {
            model.actionKey = .ready(phoneKeyID: phoneKeyID)
        } else {
            model.actionKey = .setupNeeded
        }
    }

    private func noteRefusal(_ error: Error) {
        if case .refused(.actionKeyRequired)? = error as? DeviceApprovalCallError {
            model.actionKey = .setupNeeded
        }
    }

    // MARK: Push

    /// Opens a tapped security push. The push names only a kind and a notice
    /// id, which proves nothing, so nothing is offered until the phone has
    /// fetched the signed notice over its control socket or the
    /// authenticated lists. `model.pushOpening` reports the progress; the
    /// model also completes it if the signed notice arrives afterwards.
    func open(_ push: DeviceApprovalPush) async {
        model.pushOpening = DeviceApprovalPushOpening(kind: push.kind, noticeID: push.noticeID, phase: .verifying)
        let read = await refresh()
        guard model.pushOpening?.noticeID == push.noticeID, model.pushOpening?.phase == .verifying else { return }
        if let cardID = model.cardID(forNotice: push.noticeID) {
            model.pushOpening?.phase = .verified(cardID: cardID)
        } else {
            model.pushOpening?.phase = read ? .verified(cardID: nil) : .unavailable
        }
    }

    // MARK: Enrollment actions

    func approve(_ card: DeviceApprovalEnrollmentCard) async -> DeviceApprovalActionOutcome {
        guard card.actions.contains(.approve) else { return .cardChanged }
        return await decideEnrollment(card, action: .approve, reason: DeviceApprovalPromptReason.approve)
    }

    func cancel(_ card: DeviceApprovalEnrollmentCard) async -> DeviceApprovalActionOutcome {
        guard card.actions.contains(.cancel) else { return .cardChanged }
        return await decideEnrollment(card, action: .cancel, reason: DeviceApprovalPromptReason.cancel)
    }

    private func decideEnrollment(
        _ card: DeviceApprovalEnrollmentCard, action: ActionChallenge.Action, reason: String
    ) async -> DeviceApprovalActionOutcome {
        let id = card.view.enrollmentID.rawValue
        let version = card.view.stateVersion
        return await decide(
            challenge: DeviceApprovalRequests.approvalChallenge(for: card.view, action: action),
            reason: reason,
            decision: { reply, actor in
                guard case let .action(challenge) = reply else { throw DeviceApprovalError(code: .invalidField, field: "challenge") }
                // The predecessor the card showed binds the signature: a
                // replacement can't swap which device it retires.
                try challenge.requirePresentedView(card.view)
                try Self.require(challenge.approver, is: actor)
                return .action(challenge)
            },
            reread: {
                let views = try await self.calls.pendingEnrollments()
                self.model.replaceEnrollments(views)
                let current = views.first { $0.enrollmentID.rawValue == id }
                return current.map { $0.state == "pending" && $0.stateVersion == version } ?? false
            },
            refreshCard: { [weak self] in
                guard let self else { return }
                if let views = try? await self.calls.pendingEnrollments() { self.model.replaceEnrollments(views) }
            },
            isListed: { self.model.enrollments.contains { $0.id == id } })
    }

    // MARK: Removal actions

    func authorizeRemoval(_ card: DeviceApprovalRemovalCard) async -> DeviceApprovalActionOutcome {
        guard card.actions.contains(.authorizeRemoval) else { return .cardChanged }
        let reason = card.kind == "rotate-token" ? DeviceApprovalPromptReason.replaceToken : DeviceApprovalPromptReason.authorizeRemoval
        return await decideRemoval(card, action: .authorize, reason: reason)
    }

    func cancelRemoval(_ card: DeviceApprovalRemovalCard) async -> DeviceApprovalActionOutcome {
        guard card.actions.contains(.cancelRemoval) else { return .cardChanged }
        return await decideRemoval(card, action: .cancel, reason: DeviceApprovalPromptReason.cancelRemoval)
    }

    private func decideRemoval(
        _ card: DeviceApprovalRemovalCard, action: RemovalChallenge.Action, reason: String
    ) async -> DeviceApprovalActionOutcome {
        let id = card.view.removalID.rawValue
        let version = card.view.stateVersion
        return await decide(
            challenge: DeviceApprovalRequests.removalChallenge(for: card.view, action: action),
            reason: reason,
            decision: { reply, actor in
                guard case let .removal(challenge) = reply else { throw DeviceApprovalError(code: .invalidField, field: "challenge") }
                try Self.require(challenge.actor, is: actor)
                return .removal(challenge)
            },
            reread: {
                let views = try await self.calls.removals()
                self.model.replaceRemovals(views)
                let current = views.first { $0.removalID.rawValue == id }
                return current.map { $0.state == "pending" && $0.stateVersion == version } ?? false
            },
            refreshCard: { [weak self] in
                guard let self else { return }
                if let views = try? await self.calls.removals() { self.model.replaceRemovals(views) }
            },
            isListed: { self.model.removals.contains { $0.id == id } })
    }

    // MARK: Merge veto

    func vetoMerge(_ card: DeviceApprovalMergeCard) async -> DeviceApprovalActionOutcome {
        guard card.actions.contains(.vetoMerge) else { return .cardChanged }
        let id = card.view.mergeID.rawValue
        let version = card.view.stateVersion
        let outcome = await decide(
            challenge: DeviceApprovalRequests.mergeChallenge(for: card.view),
            reason: DeviceApprovalPromptReason.vetoMerge,
            decision: { reply, actor in
                guard case let .merge(challenge) = reply else { throw DeviceApprovalError(code: .invalidField, field: "challenge") }
                try Self.require(challenge.actor, is: actor)
                return .merge(challenge)
            },
            reread: {
                let view = try await self.calls.merge(id: id)
                self.model.applyMerge(view)
                return view.state == "pending" && view.stateVersion == version
            },
            refreshCard: { [weak self] in _ = await self?.rereadMerge(id: id) })
        return outcome
    }

    /// Re-reads one merge into the model, forgetting it once it is no longer
    /// pending or the service no longer knows it. Returns whether it was read.
    @discardableResult
    private func rereadMerge(id: String) async -> Bool {
        do {
            let view = try await calls.merge(id: id)
            model.applyMerge(view)
            return true
        } catch DeviceApprovalCallError.refused(.operationNotFound) {
            model.forgetMerge(id: id)
            return true
        } catch {
            noteRefusal(error)
            return false
        }
    }

    // MARK: Removing this phone

    /// Removes this phone from the account at once with its own signature
    /// (the self-revoke case of D). Needs no other device and no device
    /// token, so it works for a phone whose token has expired. On success
    /// the action key's reference is deleted: the account has fenced the key.
    ///
    /// A phone that never had an action key leaves with the key it joined with. It makes no action key only to leave.
    func removeThisPhone() async -> DeviceApprovalActionOutcome {
        let stored: DeviceApprovalStoredActionKey?
        do { stored = try keys.load() } catch {
            // It isn't known whether there's a key.
            model.actionKey = .setupNeeded
            return .setupRequired
        }
        if stored?.accountHoldsAnotherKey == true { return .onlyFromAnotherDevice }
        if let stored, stored.phoneKeyID == nil {
            // The account may have this key already. Registering it again tells.
            model.actionKey = .setupNeeded
            return .setupRequired
        }
        let installed: DeviceApprovalIdentity
        do {
            installed = try await identity()
        } catch {
            return .failed(.notSignedIn)
        }
        let request: DeviceApprovalChallengeRequest
        do {
            request = try DeviceApprovalRequests.selfRevokeChallenge(
                account: installed.account, deviceID: installed.deviceID, actorKeyID: stored?.phoneKeyID)
        } catch {
            return .failed(.malformedReply("self_revoke"))
        }
        let outcome = await decide(
            challenge: request,
            reason: DeviceApprovalPromptReason.removeThisPhone,
            decision: { reply, actor in
                guard case let .removal(challenge) = reply else { throw DeviceApprovalError(code: .invalidField, field: "challenge") }
                try Self.require(challenge.actor, is: actor)
                return .selfRevoke(challenge)
            },
            reread: {
                // A removed phone's token stops working. The refused read
                // doesn't say why; only the token's renewal does.
                let views: [DeviceApprovalRemovalView]
                do {
                    views = try await self.calls.removals()
                } catch DeviceApprovalCallError.refused(.notAuthenticated) {
                    if await self.confirmsRemoval() { return false }
                    throw DeviceApprovalCallError.outcomeUnknown
                }
                self.model.replaceRemovals(views)
                let decided = views.contains { view in
                    view.target.roster == .rendezvous && view.target.deviceID.rawValue == installed.deviceID
                        && view.kind.rawValue == "revoke" && ["retiring", "removed"].contains(view.state)
                }
                return !decided
            },
            refreshCard: {},
            notFound: { await self.whyThisPhoneWasNotFound() },
            byDeviceKey: stored == nil)
        if outcome == .done || outcome == .settled { await forgetThisPhone() }
        return outcome
    }

    /// The account finds no phone to remove when it's gone already, and just as well when it knows an action key that this phone doesn't have.
    /// Only a phone that is in the account can still read its removals.
    private func whyThisPhoneWasNotFound() async -> DeviceApprovalActionOutcome {
        do {
            _ = try await calls.removals()
            return .onlyFromAnotherDevice
        } catch DeviceApprovalCallError.refused(.notAuthenticated) {
            return await confirmsRemoval() ? .settled : .refused(.notAuthenticated)
        } catch let DeviceApprovalCallError.refused(refusal) {
            return .refused(refusal)
        } catch let error as DeviceApprovalCallError {
            return .failed(error)
        } catch {
            return .failed(.unreachable)
        }
    }

    /// Whether nobody could approve a new device any more once this phone has left. Says no when the account can't be asked:
    /// the sheet then has no warning, and the removal goes on as before.
    func isLastApprover() async -> Bool {
        guard let stored = try? keys.load(), let phoneKeyID = stored.phoneKeyID, !stored.accountHoldsAnotherKey,
              let installed = try? await identity(),
              let request = try? DeviceApprovalRequests.selfRevokeChallenge(
                  account: installed.account, deviceID: installed.deviceID, actorKeyID: phoneKeyID) else { return false }
        return await calls.transport.challengeNamesLastApprover(path: request.path, body: request.body)
    }

    /// Whether a removal of this phone counted whose answer was lost.
    func thisPhoneWasRemoved() async -> Bool {
        guard await confirmsRemoval() else { return false }
        await forgetThisPhone()
        return true
    }

    private func forgetThisPhone() async {
        forgetTapKey()
        try? keys.delete()
        model.actionKey = .unknown
        interactions.deleteAll()
        await leaveAccount()
    }

    // MARK: The shared decision path

    private func decide(
        challenge request: DeviceApprovalChallengeRequest,
        reason: String,
        decision: (DeviceApprovalChallengeReply, DeviceApprovalActorCheck) throws -> DeviceApprovalDecision,
        reread: @escaping () async throws -> Bool,
        refreshCard: @escaping () async -> Void,
        isListed: () -> Bool = { true },
        notFound: () async -> DeviceApprovalActionOutcome = { .settled },
        byDeviceKey: Bool = false
    ) async -> DeviceApprovalActionOutcome {
        let actionKeyData: Data?, phoneKeyID: String
        if byDeviceKey {
            (actionKeyData, phoneKeyID) = (nil, "-")
        } else {
            guard let stored = try? keys.load(), !stored.accountHoldsAnotherKey else {
                updateActionKeyStatus()
                return model.actionKey == .successorRequired ? .successorRequired : .setupRequired
            }
            guard let id = stored.phoneKeyID else {
                model.actionKey = .setupNeeded
                return .setupRequired
            }
            (actionKeyData, phoneKeyID) = (stored.keyData, id)
        }
        let installed: DeviceApprovalIdentity
        do {
            installed = try await identity()
        } catch {
            return .failed(.notSignedIn)
        }

        let reply: DeviceApprovalChallengeReply
        do {
            reply = try await calls.challenge(request)
        } catch DeviceApprovalCallError.malformedReply {
            // SubcFed refused the challenge: it names another version,
            // predecessor or target than the card, or breaks the route's
            // contract. Nothing is signed; the card is re-read and has to be
            // confirmed again.
            await refreshCard()
            return .cardChanged
        } catch let error as DeviceApprovalCallError {
            return await outcome(for: error, refreshCard: refreshCard, isListed: isListed, notFound: notFound)
        } catch {
            return .failed(.unreachable)
        }

        let checked: DeviceApprovalDecision
        do {
            checked = try decision(reply, DeviceApprovalActorCheck(deviceID: installed.deviceID, keyID: phoneKeyID))
        } catch {
            // The challenge doesn't match the card the person confirmed, or
            // doesn't name this phone and its key. Nothing is signed.
            await refreshCard()
            return .cardChanged
        }

        let signed: DeviceApprovalDecisionRequest
        do {
            signed = if let actionKeyData {
                try await signer.sign(checked, actionKeyData: actionKeyData, reason: reason)
            } else {
                try await signer.signWithDeviceKey(checked, reason: reason)
            }
        } catch let error as DeviceApprovalError where error.code == .predecessorMismatch {
            await refreshCard()
            return .cardChanged
        } catch {
            return .notSigned
        }

        do {
            switch try await post(signed) {
            case let .decided(success):
                model.applyDecision(success)
                return .done
            case .unanswered:
                // The decision may have landed. Reading the operation tells.
                do {
                    return try await reread() ? .notRecorded : .settled
                } catch {
                    return .outcomeUnknown
                }
            case .removalStored:
                return (try? await reread()) == false ? .settled : .removalStored
            }
        } catch DeviceApprovalCallError.refused(.actionKeyRequired) {
            // The decision was sent, so this isn't `setupRequired`, after which
            // the caller may run the action again.
            model.actionKey = .setupNeeded
            return .refused(.actionKeyRequired)
        } catch let error as DeviceApprovalCallError {
            return await outcome(for: error, refreshCard: refreshCard, isListed: isListed, notFound: notFound)
        } catch {
            return .outcomeUnknown
        }
    }

    /// What posting a signed decision led to, short of a refusal.
    private enum Posted {
        case decided(DeviceApprovalSuccess)
        /// The decision may have landed, but not even a repeat was answered.
        case unanswered
        /// The service stored the removal, and a repeat didn't finish it.
        case removalStored
    }

    /// Posts a signed decision, and the same bytes once more when its answer
    /// was lost or when the service says that it stored a removal without
    /// finishing it. A repeat gets the stored answer, even after its challenge
    /// expired, so nothing is decided twice and nobody has to sign again.
    private func post(_ signed: DeviceApprovalDecisionRequest) async throws -> Posted {
        var open: Posted?
        for _ in 0..<2 {
            do {
                return .decided(try await calls.decide(signed))
            } catch DeviceApprovalCallError.outcomeUnknown {
                open = open ?? .unanswered
            } catch DeviceApprovalCallError.refused(.operationChanged)
                where signed.route == .removalAuthorize || signed.route == .selfRevoke {
                open = .removalStored
            } catch let error as DeviceApprovalCallError {
                guard let open else { throw error }
                switch error {
                // The repeat didn't leave the phone, or was refused unread,
                // so the first post stays open.
                case .unreachable, .notSignedIn, .appTooOld: return open
                // The one repeat that isn't answered from the store: this
                // phone's own removal, once its challenge expired.
                case .refused(.challengeExpired) where signed.route == .selfRevoke: return open
                default: throw error
                }
            }
        }
        return open ?? .unanswered
    }

    private func outcome(
        for error: DeviceApprovalCallError, refreshCard: () async -> Void, isListed: () -> Bool,
        notFound: () async -> DeviceApprovalActionOutcome
    ) async -> DeviceApprovalActionOutcome {
        guard case let .refused(refusal) = error else { return .failed(error) }
        switch refusal {
        case .actionKeyRequired:
            // The service has no action key registered for this phone, and
            // said so before a decision was sent: `decide` handles the same
            // refusal of a sent decision itself.
            model.actionKey = .setupNeeded
            return .setupRequired
        case .actionKeyConflict:
            markAccountHoldsAnotherKey()
            return .successorRequired
        case .alreadyDecided:
            await refreshCard()
            return .settled
        case .operationNotFound:
            await refreshCard()
            return await notFound()
        case .operationChanged:
            // Also what the service says when another device decided first;
            // then the card is gone.
            await refreshCard()
            return isListed() ? .cardChanged : .settled
        default:
            return .refused(refusal)
        }
    }

    private static func require(_ actor: DeviceApprovalActor, is expected: DeviceApprovalActorCheck) throws {
        guard actor.deviceID.rawValue == expected.deviceID, actor.keyID.rawValue == expected.keyID else {
            throw DeviceApprovalError(code: .keyMismatch, field: "actor")
        }
    }

    // MARK: Setting up approvals

    /// Creates the action key if this phone has none and registers it with
    /// the account (R: one proof by the enrolled Ed25519 key, one by the new
    /// key under Face ID).
    ///
    /// A refusal with `phone_action_key_conflict` means the account already
    /// holds a key this phone doesn't have. That is recorded and reported,
    /// and no other key is ever registered in its place: only successor
    /// enrollment, which another device approves or which waits 48 hours,
    /// can replace it.
    ///
    /// Calls that overlap share one attempt and its outcome, so two cards
    /// answered one after the other never register two keys.
    ///
    /// With `check` the person isn't asked for the set-up by itself: one look covers it and what comes after it.
    func setUpApprovals(check: DeviceApprovalCheck? = nil) async -> DeviceApprovalSetupOutcome {
        if let runningSetup { return await runningSetup.value }
        let setup = Task {
            let outcome = await registerActionKey(check: check)
            runningSetup = nil
            return outcome
        }
        runningSetup = setup
        return await setup.value
    }

    private func registerActionKey(check: DeviceApprovalCheck?) async -> DeviceApprovalSetupOutcome {
        let installed: DeviceApprovalIdentity
        do {
            installed = try await identity()
        } catch {
            return .failed(.notSignedIn)
        }
        let stored: DeviceApprovalStoredActionKey?
        do {
            stored = try keys.load()
        } catch {
            // An unreadable reference may belong to a registered key. Replacing
            // it would leave the phone unable to use the account's action key.
            return .keyUnavailable
        }
        if let stored, stored.accountHoldsAnotherKey {
            model.actionKey = .successorRequired
            return .successorRequired
        }
        if let phoneKeyID = stored?.phoneKeyID {
            model.actionKey = .ready(phoneKeyID: phoneKeyID)
            return .ready
        }
        if let unanswered = unansweredRegistration, let key = unregisteredKey {
            return await submitRegistration(unanswered, key: key, retryingLostAnswer: true)
        }

        let key: DeviceApprovalActionKey
        if let unregisteredKey, unregisteredKey.p256PublicKeyHex == stored?.publicKeyHex {
            key = unregisteredKey
        } else {
            do {
                if let stored {
                    key = try signer.restoreActionKey(dataRepresentation: stored.keyData)
                    guard key.p256PublicKeyHex == stored.publicKeyHex else { return .keyUnavailable }
                } else {
                    key = try signer.createActionKey()
                    try keys.save(DeviceApprovalStoredActionKey(
                        keyData: key.dataRepresentation, publicKeyHex: key.p256PublicKeyHex))
                }
            } catch {
                return .keyUnavailable
            }
            unregisteredKey = key
        }

        let challenge: RegistrationChallenge
        do {
            guard case let .registration(issued) = try await calls.challenge(
                DeviceApprovalRequests.registrationChallenge(for: key))
            else { return .failed(.malformedReply("registration")) }
            challenge = issued
        } catch let error as DeviceApprovalCallError {
            return setupOutcome(for: error)
        } catch {
            return .failed(.unreachable)
        }
        guard challenge.account.rawValue == installed.account, challenge.deviceID.rawValue == installed.deviceID else {
            return .contextMismatch
        }

        let signed: DeviceApprovalDecisionRequest
        do {
            signed = if let check {
                try await signer.sign(.registration(challenge), actionKeyData: key.dataRepresentation, check: check)
            } else {
                try await signer.sign(.registration(challenge), actionKeyData: key.dataRepresentation, reason: DeviceApprovalPromptReason.register)
            }
        } catch {
            return .notSigned
        }
        return await submitRegistration(signed, key: key, retryingLostAnswer: false)
    }

    /// Posts a signed registration.
    ///
    /// There is no route that reads a phone's registration back, so a lost
    /// answer is settled the one way the design gives: the identical signed
    /// request again, which the service answers with the registration it
    /// already committed for that challenge rather than registering anything
    /// new (§5). It is the same bytes, not a new signature or a new key.
    private func submitRegistration(
        _ signed: DeviceApprovalDecisionRequest, key: DeviceApprovalActionKey, retryingLostAnswer: Bool
    ) async -> DeviceApprovalSetupOutcome {
        do {
            guard case let .registration(registration) = try await calls.decide(signed),
                  registration.p256PublicKey.rawValue == key.p256PublicKeyHex
            else {
                unansweredRegistration = nil
                return .failed(.malformedReply("registration"))
            }
            unansweredRegistration = nil
            unregisteredKey = nil
            do {
                try keys.save(DeviceApprovalStoredActionKey(
                    keyData: key.dataRepresentation, publicKeyHex: key.p256PublicKeyHex,
                    phoneKeyID: registration.phoneKeyID.rawValue))
            } catch {
                return .keyUnavailable
            }
            model.actionKey = .ready(phoneKeyID: registration.phoneKeyID.rawValue)
            return .ready
        } catch DeviceApprovalCallError.outcomeUnknown {
            unansweredRegistration = signed
            if retryingLostAnswer { return .outcomeUnknown }
            return await submitRegistration(signed, key: key, retryingLostAnswer: true)
        } catch let error as DeviceApprovalCallError {
            unansweredRegistration = nil
            return setupOutcome(for: error)
        } catch {
            unansweredRegistration = nil
            return .failed(.unreachable)
        }
    }

    private func setupOutcome(for error: DeviceApprovalCallError) -> DeviceApprovalSetupOutcome {
        guard case let .refused(refusal) = error else { return .failed(error) }
        if refusal == .actionKeyConflict {
            markAccountHoldsAnotherKey()
            return .successorRequired
        }
        return .refused(refusal)
    }

    private func markAccountHoldsAnotherKey() {
        if var stored = try? keys.load() {
            stored.accountHoldsAnotherKey = true
            try? keys.save(stored)
        }
        unregisteredKey = nil
        unansweredRegistration = nil
        model.actionKey = .successorRequired
    }
}

/// The phone and key a challenge must name as its actor.
struct DeviceApprovalActorCheck: Sendable {
    let deviceID: String
    let keyID: String
}

// MARK: - Production wiring

extension DeviceApprovalCenter {
    /// The center for the live app, over the phone's shared rendezvous link.
    static func live(link: @escaping @Sendable () async -> PhoneLink) -> DeviceApprovalCenter {
        let stores = AppStores.current
        return DeviceApprovalCenter(
            model: .shared,
            calls: DeviceApprovalCalls(),
            signer: SecureEnclaveDeviceApprovalSigner(),
            keys: KeychainDeviceApprovalActionKeyStore(),
            identity: { try await installedIdentity(in: stores) },
            confirmsRemoval: { await stores.tokenRenewal.confirmsRemoval(askedHere: true) },
            leaveAccount: { await stores.tokenRenewal.phoneWasRemoved() },
            knowsAddedComputers: { stores.accountRemovalOffers.canAddComputers(in: AccountClient().removalScope) },
            forgetTapKey: { try? stores.configConsentKeys.tapKeys?.forget() },
            connectControl: { try await openControlSocket(link: await link()) })
    }

    /// The account and device id from the stored device token and the
    /// phone's X25519 key.
    static func installedIdentity(in stores: AppStores = .current) async throws -> DeviceApprovalIdentity {
        guard let token = DeviceTokenStore(in: stores).load() else { throw DeviceApprovalCallError.notSignedIn }
        let claims = try WanMaterial.claims(fromDeviceToken: token)
        let x25519 = try await DeviceKeys.x25519PrivateKey(in: stores.keychain)
        return DeviceApprovalIdentity(
            account: claims.accountId, deviceID: HexEncoding.encode(x25519.publicKey.rawRepresentation))
    }

    /// Opens (or reuses) the phone's rendezvous control socket, which carries
    /// approval handling whenever the store could be opened, and reads this
    /// phone's capabilities from the signed registry.
    static func openControlSocket(link: PhoneLink) async throws -> DeviceApprovalControlState {
        let account = FedSettings.load(preferences: link.stores.sharedPreferences)
        let rows = try await FedManagementClient.accountDevices(account: account, link: link)
        let x25519 = try await DeviceKeys.x25519PrivateKey(in: link.stores.keychain)
        let ownID = HexEncoding.encode(x25519.publicKey.rawRepresentation)
        let handled = await link.deviceApprovalHandling(localPublicKey: x25519.publicKey.rawRepresentation) != nil
        return DeviceApprovalControlState(
            capabilities: rows.first { $0.x25519PubkeyHex == ownID }?.capabilities, noticesHandled: handled,
            registeredDevices: rows.map {
                DeviceApprovalRegisteredDevice(x25519Hex: $0.x25519PubkeyHex, ed25519Hex: $0.ed25519PubkeyHex, name: $0.name, isOnline: $0.online)
            })
    }
}
