import Foundation
import Observation
import SignedKit

/// One presented decision chain. The store owns a claimed decision even after
/// this model is closed and its pages have gone away.
@MainActor @Observable final class CatalogReviewDecisionModel {
    enum Failure: Equatable {
        case invalid(CatalogReview.ShapeError)
        case incomplete(CatalogReview)
        case refused(CatalogReviewRefusal)
        case read(CatalogReviewReadFailure)
        case unavailable
        case notSent
        case baselineChanged
    }

    enum Recovery: Equatable {
        case checkAgain, tryAgain, closeOnly

        init(refusal: CatalogReviewRefusal, otherwise fallback: Self) {
            switch refusal.kind {
            case .incomplete, .consumerContractViolation, .consumerUnavailable, .tooLarge: self = .tryAgain
            case .proposalBound, .reviewRequired, .approvalNotNeeded, .requiresNewerApp: self = .closeOnly
            default: self = fallback
            }
        }
    }

    struct Ready: Equatable {
        let review: CatalogReview
        let previous: CatalogReview?
        let offer: CatalogReviewOffer
    }

    enum State: Equatable {
        case closed
        case checking
        case ready(Ready)
        case failed(Failure, Recovery)
        case pending(CatalogReviewStore.Pending)
        case outcome(CatalogReviewStore.Notice)
    }

    private enum NextCheck {
        case plain
        case replaces(String)

        var replacing: String? {
            if case .replaces(let id) = self { return id }
            return nil
        }
    }

    let accountID: String
    let link: CatalogReviewStore.Link
    private let store: CatalogReviewStore
    private let accountLifetime: CatalogReviewLifetime
    private let browse: () -> CatalogBrowseResult?
    private let computerNames: () -> [String: String]
    private let reader: (CatalogReviewStore.Binding, CatalogReviewOffer.Support) -> CatalogReviewOffer.Reader
    private var presentation = State.closed
    private var authorization: CatalogReviewStore.Authorization?
    private var previousReview: CatalogReview?
    private var invalidatedIDs: Set<String> = []
    private var nextCheck = NextCheck.plain
    private var lastComputer: String?
    private var pairing: CatalogReviewLifetime?
    private var intendedChange: CatalogReviewRequest.Change?
    private var noticeLink: CatalogReviewStore.Link?
    private var showing = false
    private var operation = UUID()
    @ObservationIgnored private var readTask: Task<Void, Never>?
    private var keyPresentation = CatalogReviewLifetime()
    private var keySignIns: CatalogSignIns?
    private(set) var keySave: CatalogKeySave?
    private(set) var keyOutcome: CatalogKeyOutcome?
    private(set) var selections: [String: [String]] = [:]
    /// The updated flows whose new access the person ticked in this review. Another review starts without ticks.
    private(set) var flowAccess: Set<CatalogReview.PackageVersion> = []
    /// Capture this value when drawing each control, not when it fires. A
    /// computer can replace the review or its choices before a tap arrives.
    private(set) var displayID = UUID()
    /// What the ticks allow on all computers, and the one signature over it.
    let signing: CatalogReviewSigning
    /// The ticks of a review that has changed. They stay where the new one still offers the same Fonso in the same section.
    private var kept: (picks: [CatalogReview.PickSection], selections: [String: [String]])?

    init(accountID: String, link: CatalogReviewStore.Link, store: CatalogReviewStore,
         browse: @escaping () -> CatalogBrowseResult?,
         computerNames: @escaping () -> [String: String] = { [:] },
         reader: @escaping (CatalogReviewStore.Binding, CatalogReviewOffer.Support) -> CatalogReviewOffer.Reader,
         signingKeys: PermissionSigningKeys = .init(registry: .shared),
         ticksPause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.accountID = accountID
        self.link = link
        self.store = store
        accountLifetime = store.accountLifetime
        self.browse = browse
        self.computerNames = computerNames
        self.reader = reader
        signing = CatalogReviewSigning(keys: signingKeys, nowMs: { Int64(store.nowMilliseconds()) }, sleep: ticksPause)
    }

    isolated deinit {
        keySave?.close()
        keyOutcome?.close()
    }

    var state: State {
        guard showing, accountLifetime.isLive, store.accountLifetime === accountLifetime else { return .closed }
        if let pairing, let lastComputer {
            guard store.binding(accountID: accountID, computerKey: lastComputer)?.pairing === pairing else { return .closed }
        }
        if let pending = store.pending(for: link.package, accountID: accountID) { return .pending(pending) }
        if let notice = store.notice(for: link.package, accountID: accountID) { return .outcome(notice) }
        if case .ready(let ready) = presentation, let authorization {
            _ = store.baselineRevision
            guard store.binding(accountID: accountID, computerKey: authorization.binding.installed.computerKey) != nil,
                  authorization.binding.isLive else { return .failed(.unavailable, .closeOnly) }
            guard authorization.baseline.isCurrent else { return .failed(.baselineChanged, .checkAgain) }
            if let failure = store.keySaveReadFailure(ready.review.identity, on: authorization.binding) {
                return .failed(.read(failure), .checkAgain)
            }
            guard store.nowMilliseconds() < ready.review.identity.expiresAtMilliseconds else {
                return .failed(.invalid(.expired), .checkAgain)
            }
        }
        return presentation
    }

    var canApprove: Bool {
        guard case .ready(let ready) = state, let authorization, authorization.canStartRead,
               !store.hasActiveKeySave(for: authorization), ready.review.allowsFlowAccess(ticked: flowAccess),
               (try? ready.review.checkedSelections(selections)) != nil else { return false }
        switch permissionsToSign {
        case 0?: return true
        case nil: return false
        // Everything that is signed is on the page, and it can be signed now.
        default: return !signing.isVerifying && signingBlocker == nil && toSign.map { signing.review.showsAll(of: $0.picked) } == true
        }
    }

    /// To how many permissions for all computers the ticks lead. Nil if nobody can say, and then there's no yes.
    var permissionsToSign: Int? {
        guard case .ready(let ready) = state else { return nil }
        return try? ready.review.permissions(behind: selections)
    }

    /// What a yes signs as the page stands now. Nil as long as the computer hasn't answered for exactly these ticks.
    var toSign: ReviewToSign? {
        guard case .ready(let ready) = state, let count = permissionsToSign, count > 0, let picked = signing.review.picked,
              picked.review == ready.review.identity, picked.count == count,
              picked.selections == (try? ready.review.checkedSelections(selections)) else { return nil }
        return ReviewToSign(displayed: displayID, picked: picked)
    }

    /// Why the ticks can't be signed on this phone now. What the question to the computer has to say stands under the ticks.
    var signingBlocker: ChoiceBlocker? {
        guard case .ready = state, let authorization else { return nil }
        // Then the button is pale, and the page has to say why.
        guard let count = permissionsToSign else { return .unreadable }
        guard count > 0 else { return nil }
        // Then the computer isn't asked at all.
        guard count <= ChoiceGrants.mostPicked else { return .tooMany }
        return toSign.flatMap { signing.blocker($0.picked, computerID: authorization.binding.installed.computerKey) }
    }

    func incompleteDetails(for failure: Failure, computer: String?) -> [String] {
        switch failure {
        case .incomplete(let review):
            CatalogReviewIncompleteWarning.lines(review.incomplete, subject: review.subject, computer: computer)
        case .refused(let refusal) where refusal.kind == .incomplete:
            CatalogReviewIncompleteWarning.lines(refusal.incompleteChecks, subject: previousReview?.subject, computer: computer)
        default: []
        }
    }

    var displayedComputerKey: String? { lastComputer }
    var displayedChange: CatalogReviewRequest.Change? { sharedDisplay?.change ?? intendedChange }

    var displayedLink: CatalogReviewStore.Link {
        if let sharedDisplay { return sharedDisplay.link }
        if case .outcome = state, let noticeLink { return noticeLink }
        return link
    }

    private var sharedDisplay: (link: CatalogReviewStore.Link, change: CatalogReviewRequest.Change)? {
        switch state {
        case .pending, .outcome: store.sharedDisplay(for: link.package, accountID: accountID)
        default: nil
        }
    }

    var millisecondsUntilExpiry: Int? {
        guard case .ready(let ready) = state else { return nil }
        return max(0, ready.review.identity.expiresAtMilliseconds - max(0, store.nowMilliseconds()))
    }

    /// The same for what the ticks allow, which can be over before the review is.
    var millisecondsUntilTooLateToSign: Int? {
        guard let cutoff = toSign?.picked.cutoffMs else { return nil }
        let left = Int(clamping: cutoff) - max(0, store.nowMilliseconds())
        return left > 0 ? left : nil
    }

    var applyingReview: Ready? {
        // Even the same review ID on the same computer can belong to another visit.
        guard case .pending(.applying) = state, case .ready(let ready) = presentation, let authorization,
              store.ownsPendingReview(for: link.package, accountID: accountID, authorization: authorization) else { return nil }
        return ready
    }

    func setSelections(_ values: [String: [String]], displayed: UUID) {
        guard displayed == displayID, case .ready = state, values != selections else { return }
        resetKeyActions(clearSignIns: true)
        selections = values
        displayID = UUID()
        readTicks(after: CatalogReviewSigning.pause)
    }

    /// The tick on one updated flow's new access.
    func setFlowAccess(_ allowed: Bool, of flow: CatalogReview.PackageVersion, displayed: UUID) {
        guard displayed == displayID, case .ready(let ready) = state, ready.review.flowsGainingAccess?.contains(flow) == true,
              flowAccess.contains(flow) != allowed else { return }
        if allowed { flowAccess.insert(flow) } else { flowAccess.remove(flow) }
        displayID = UUID()
    }

    /// Asks the computer what the ticks allow, if anything stands behind them. It takes them only as it takes those of a yes.
    func readTicks(after pause: Duration? = nil) {
        signing.clear()
        guard case .ready(let ready) = state, let authorization, authorization.canStartRead, ready.review.flowsGainingAccess != nil,
              let count = permissionsToSign, (1...ChoiceGrants.mostPicked).contains(count),
              let checked = try? ready.review.checkedSelections(selections) else { return }
        signing.read(ready.review, selections: checked, after: pause, from: authorization.binding.client) { [weak self] refusal in
            guard let self, self.authorization === authorization, case .ready(let current) = presentation,
                  current.review.identity == ready.review.identity else { return }
            keepTicks(of: current.review)
            retire(current.review)
            if refusal.kind == .changed {
                changed(refusal, authorization: authorization)
            } else {
                checkAfterReadFailure(.refused(refusal), oldID: current.review.identity.id, mayGet: true, authorization: authorization)
            }
        }
    }

    /// Opening a pending record displays it without performing any read. A
    /// sheet can defer consuming an outcome until it has actually appeared.
    func openPending(consumeNotice: Bool = true) {
        guard accountLifetime.isLive, store.suppressesOffer(for: link.package) else { return }
        close()
        showing = true
        intendedChange = store.pendingChange(for: link.package, accountID: accountID)
        if consumeNotice { showNotice() }
    }

    @discardableResult
    func showNotice() -> Bool {
        guard showing, accountLifetime.isLive, let result = store.consumeNotice(for: link.package, accountID: accountID) else { return false }
        resetKeyActions(clearSignIns: true)
        lastComputer = result.notice.computerKey
        pairing = result.pairing
        intendedChange = result.target.change
        noticeLink = result.link
        presentation = .outcome(result.notice)
        authorization = nil
        nextCheck = .plain
        return true
    }

    @discardableResult
    func open(_ offer: CatalogReviewOffer) -> Task<Void, Never>? {
        guard accountLifetime.isLive, state == .closed, offer.package == link.package, readTask == nil, !store.suppressesOffer(for: link.package),
              let binding = store.binding(accountID: accountID, computerKey: offer.binding.computerKey),
              binding.installed == offer.binding else { return nil }
        close()
        showing = true
        invalidatedIDs = []
        pairing = binding.pairing
        intendedChange = offer.target.change
        nextCheck = .plain
        return prepare(on: binding, prior: offer, oldAuthorization: nil)
    }

    func close() {
        resetKeyActions(clearSignIns: true)
        showing = false
        operation = UUID()
        readTask?.cancel()
        readTask = nil
        clearReview()
        authorization?.endPresentation()
        authorization = nil
        lastComputer = nil
        intendedChange = nil
        noticeLink = nil
        pairing = nil
        presentation = .closed
    }

    @discardableResult
    func approve(displayed: UUID) -> Task<Void, Never>? {
        guard displayed == displayID, case .ready(let ready) = state, let authorization else { return nil }
        // Ticks that need a signature are never sent without one. The store refuses that, too.
        guard permissionsToSign == 0 else { return nil }
        return claim(ready.review, authorization: authorization, signed: nil)
    }

    /// One press on the button that signs. `shown` is what stood on the page when that button was drawn, and `isInFront` says whether
    /// the person still sees it.
    ///
    /// Nothing goes out before the signature is there. Only then the store has a pending installation, so a check that was cancelled
    /// leaves nothing behind. After the check everything is compared once more, and a page that says something else needs a new press.
    @discardableResult
    func approve(signing shown: ReviewToSign, reason: String, isInFront: @escaping @MainActor () -> Bool) -> Task<Void, Never>? {
        guard toSign == shown, canApprove, isInFront(), case .ready(let ready) = state, let authorization else { return nil }
        let operation = self.operation
        let binding = authorization.binding
        func stillAsks() -> Bool {
            self.operation == operation && self.authorization === authorization && authorization.canStartRead
                && toSign == shown && signingBlocker == nil
        }
        let review = ready.review
        return Task {
            let signed = await signing.sign(shown.picked, reason: reason, computerID: binding.installed.computerKey, client: binding.client,
                                            isInFront: isInFront, stillAsks: stillAsks)
            if let signed {
                if let write = claim(review, authorization: authorization, signed: signed) {
                    await write.value
                } else {
                    signing.say(PermissionSigningWords.changed)
                }
            } else if self.operation != operation, state == .closed {
                // What became of this press says nothing about another visit.
                signing.clear()
            }
        }
    }

    private func claim(_ review: CatalogReview, authorization: CatalogReviewStore.Authorization,
                       signed: CatalogReviewSigning.Signed?) -> Task<Void, Never>? {
        let operation = self.operation
        // Without a signature there's no key that could change.
        let isKeyCurrent: @Sendable () -> Bool = { signed?.isKeyCurrent() ?? true }
        return store.claim(review: review, selections: selections, flowAccess: flowAccess, signed: signed?.grants, isKeyCurrent: isKeyCurrent,
                           authorization: authorization) { [weak self, weak authorization] result in
            guard let self, let authorization, showing, self.operation == operation,
                  case .ready(let current) = presentation else { return false }
            return finished(result, review: current.review, authorization: authorization)
        }
    }

    /// Brings this phone's key to the computer again, because the person asks for it.
    func registerKey() async {
        guard case .ready = state, let binding = authorization?.binding else { return }
        await signing.registerKey(computerID: binding.installed.computerKey, client: binding.client)
    }

    @discardableResult
    func checkStatus() -> Task<Void, Never>? {
        guard case .pending = state else { return nil }
        return store.checkStatus(for: link.package, accountID: accountID)
    }

    @discardableResult
    func checkAgain() -> Task<Void, Never>? {
        switch state {
        case .failed(_, .checkAgain), .failed(_, .tryAgain): break
        case .outcome(let notice):
            guard case .refused = notice.outcome else { return nil }
            showNotice()
        default: return nil
        }
        guard readTask == nil, !store.suppressesOffer(for: link.package), let lastComputer,
              let binding = store.binding(accountID: accountID, computerKey: lastComputer),
              binding.pairing === pairing else { return nil }
        if case .ready(let ready) = presentation {
            retire(ready.review)
            if let authorization, let failure = store.keySaveReadFailure(ready.review.identity, on: authorization.binding) {
                checkAfterReadFailure(failure, oldID: ready.review.identity.id, mayGet: false, authorization: authorization)
            }
        }
        return prepare(on: binding, prior: authorization?.offer, oldAuthorization: authorization)
    }

    private func prepare(on binding: CatalogReviewStore.Binding, prior: CatalogReviewOffer?,
                         oldAuthorization: CatalogReviewStore.Authorization?) -> Task<Void, Never> {
        resetKeyActions(clearSignIns: true)
        noticeLink = nil
        lastComputer = binding.installed.computerKey
        presentation = .checking
        let operation = UUID()
        self.operation = operation
        let suggestedCheck = nextCheck
        let task = Task { [weak self] in
            let support = await CatalogReviewOffer.Support.probe(binding.client) { binding.isLive }
            guard let self else { return }
            defer { endRead(operation) }
            guard isReading(operation, binding: binding) else { return }
            guard support.canReview else { presentation = .failed(.unavailable, .closeOnly); return }
            let selected = reader(binding, support)
            let barrier = store.barrier(for: link.package)
            let offer: CatalogReviewOffer?
            let check: NextCheck
            if let prior, prior.binding == binding.installed {
                if let lease = oldAuthorization?.baseline, !lease.isCurrent {
                    offer = lease.checkAgain(reader: selected, browse: browse(), barrier: barrier)
                    check = .plain
                } else {
                    offer = prior.enter(reader: selected, browse: browse(), barrier: barrier)
                    check = suggestedCheck
                }
            } else {
                // The computer may have replaced the review before the connection
                // dropped. Retry with the same review ID if the package is unchanged.
                offer = CatalogReviewOffer.reselect(intendedChange, package: link.package, reader: selected,
                                                    browse: browse(), barrier: barrier)
                let unchanged = oldAuthorization?.baseline.isCurrent == true && offer?.target == prior?.target
                check = unchanged ? suggestedCheck : .plain
            }
            guard let offer, offer.target.change == intendedChange,
                  let newAuthorization = store.authorize(offer, on: binding) else { close(); return }
            oldAuthorization?.invalidate()
            authorization = newAuthorization
            nextCheck = check
            if let replaced = check.replacing { invalidatedIDs.insert(replaced) }
            let request = CatalogReviewRequest.prepare(offer.target.change, replacing: check.replacing)
            let result = await Self.read(request, on: binding)
            guard isReading(operation, binding: binding) else { return }
            receivePrepare(result, replacing: check, authorization: newAuthorization)
        }
        readTask = task
        return task
    }

    private func receivePrepare(_ result: Result<Data, any Error>, replacing check: NextCheck,
                                authorization: CatalogReviewStore.Authorization) {
        nextCheck = check
        switch result {
        case .success(let body):
            accept { try CatalogReview.decode(body) }
        case .failure(let error):
            guard let refusal = CatalogReviewRefusal(error) else {
                presentation = .failed(.unavailable, .tryAgain)
                return
            }
            switch refusal.kind {
            case .applying:
                if let original = check.replacing {
                    let label = CatalogReviewStore.Link(package: link.package, title: previousReview?.subject.title ?? link.title)
                    store.rememberApplyingReview(original, on: authorization.binding, link: label, target: authorization.offer.target)
                    presentation = .closed
                } else { presentation = .failed(.refused(refusal), .closeOnly) }
            case .replaced:
                getSuccessor(refusal, authorization: authorization)
            case .replaceMismatch, .expired:
                nextCheck = .plain
                presentation = .failed(.refused(refusal), .checkAgain)
            case .proposalBound, .reviewRequired, .approvalNotNeeded, .requiresNewerApp:
                presentation = .failed(.refused(refusal), .closeOnly)
            default:
                nextCheck = .plain
                presentation = .failed(.refused(refusal), .tryAgain)
            }
        }
    }

    private func accept(expectedID: String? = nil, decode: () throws -> CatalogReview) {
        guard let authorization, authorization.binding.isLive else { return }
        guard authorization.baseline.isCurrent else { presentation = .failed(.baselineChanged, .checkAgain); return }
        do {
            let review = try decode()
            guard expectedID == nil || review.identity.id == expectedID, !invalidatedIDs.contains(review.identity.id) else {
                throw CatalogReview.ShapeError.wrongBinding
            }
            try review.checkPresentationTarget(authorization.offer.target, nowMilliseconds: store.nowMilliseconds())
            // What its ticks promise has to come from the computer's own bytes.
            guard review.isReadWhole else { throw CatalogReview.ShapeError.invalid("picks.sections.grant") }
            guard review.complete else {
                // Show the warning without authorizing approval or changes to sign-in keys.
                presentation = .failed(.incomplete(review), .tryAgain)
                return
            }
            let keyGroups = CatalogKeyBinding.Group.inReview(review)
            guard let next = store.authorize(authorization.offer, on: authorization.binding, reviewIdentity: review.identity,
                                             keyGroups: keyGroups) else {
                throw CatalogReview.ShapeError.wrongBinding
            }
            authorization.invalidate()
            resetKeyActions(clearSignIns: true)
            self.authorization = next
            if let failure = store.keySaveReadFailure(review.identity, on: authorization.binding) {
                retire(review)
                checkAfterReadFailure(failure, oldID: review.identity.id, mayGet: false, authorization: next)
                return
            }
            // The same review once more has nothing that is new in it.
            let previous = previousReview?.identity == review.identity ? nil : previousReview
            let ready = Ready(review: review, previous: previous, offer: authorization.offer)
            selections = review.openingSelections.merging(keptTicks(in: review)) { $1 }
            flowAccess = []
            displayID = UUID()
            presentation = .ready(ready)
            previousReview = nil
            nextCheck = .plain
            let hasPromised = kept?.picks.contains(where: \.promisesGrants) == true
            kept = nil
            readTicks()
            if hasPromised { signing.say(PermissionSigningWords.changed) }
        } catch let error as CatalogReview.ShapeError {
            if error == .expired { nextCheck = .plain }
            let recovery: Recovery = switch error {
            case .incomplete: .tryAgain
            case .proposalBound: .closeOnly
            default: .checkAgain
            }
            presentation = .failed(.invalid(error), recovery)
        } catch {
            presentation = .failed(.invalid(.invalid("review")), .checkAgain)
        }
    }

    private func isReading(_ operation: UUID, binding: CatalogReviewStore.Binding) -> Bool {
        showing && self.operation == operation && !Task.isCancelled && binding.isLive && !store.suppressesOffer(for: link.package)
    }

    private func endRead(_ operation: UUID) {
        guard self.operation == operation else { return }
        readTask = nil
        if case .checking = presentation {
            presentation = .failed(.unavailable, nextCheck.replacing == nil ? .closeOnly : .checkAgain)
        }
    }

    private func keepTicks(of review: CatalogReview) { kept = (review.picks, selections) }

    /// The kept ticks for Fonsos, where the same section is about the same plugins and still offers the same Fonso.
    private func keptTicks(in review: CatalogReview) -> [String: [String]] {
        guard let kept else { return [:] }
        var ticks: [String: [String]] = [:]
        for section in review.picks where section.kind == .alfonso {
            guard kept.picks.contains(where: { old in
                old.key == section.key && old.kind == section.kind && old.packages.map(\.name) == section.packages.map(\.name)
            }) else { continue }
            let offered = Set(section.options.map(\.id))
            ticks[section.key] = (kept.selections[section.key] ?? []).filter(offered.contains)
        }
        return ticks
    }

    private func clearReview() {
        signing.clear()
        kept = nil
        previousReview = nil
        selections = [:]
        flowAccess = []
        displayID = UUID()
    }

    private func retire(_ review: CatalogReview) {
        authorization?.invalidate()
        invalidatedIDs.insert(review.identity.id)
        previousReview = review
        signing.clear()
        selections = [:]
        flowAccess = []
        displayID = UUID()
    }

    private func finished(_ result: CatalogReviewDispatch.Result, review: CatalogReview,
                          authorization: CatalogReviewStore.Authorization) -> Bool {
        guard self.authorization === authorization else { return false }
        if case .terminal(_, let refusal?) = result, [.changed, .containersMismatch].contains(refusal.kind) { keepTicks(of: review) }
        retire(review)
        nextCheck = .plain
        switch result {
        case .notSent:
            if let failure = authorization.latchedFailure {
                checkAfterReadFailure(failure, oldID: review.identity.id, mayGet: false, authorization: authorization)
            } else {
                presentation = .failed(authorization.baseline.isCurrent ? .notSent : .baselineChanged, .checkAgain)
            }
            return true
        case .terminal(let outcome, let refusal):
            if let refusal, authorization.binding.isLive {
                switch refusal.kind {
                case .changed:
                    // A changed approval reports the affected release, not a
                    // successor review. The next check must start from scratch.
                    if case .approveHere = authorization.offer.target.change {
                        presentation = .failed(.refused(refusal), .checkAgain)
                        return true
                    }
                    changed(refusal, authorization: authorization)
                    return true
                case .containersMismatch:
                    // The computer hasn't changed the review itself. What stands behind its ticks is read again with it.
                    invalidatedIDs.remove(review.identity.id)
                    readAgain(review.identity.id, after: refusal, authorization: authorization)
                    return true
                case .replaced:
                    getSuccessor(refusal, authorization: authorization)
                    return true
                case .incomplete, .consumerContractViolation, .consumerUnavailable, .tooLarge, .proposalBound, .reviewRequired, .approvalNotNeeded, .expired:
                    presentation = .failed(.refused(refusal), .init(refusal: refusal, otherwise: .checkAgain))
                    return true
                default: break
                }
            }
            presentation = .outcome(.init(computerKey: authorization.binding.installed.computerKey,
                                          outcome: outcome, origin: .ownKey))
            clearReview()
            return true
        case .ambiguous:
            return false
        }
    }

    /// The detail of `review_changed` has the new review. One whose ticks promise something is read from the computer all the same,
    /// because the detail isn't in its own bytes any more.
    private func changed(_ refusal: CatalogReviewRefusal, authorization: CatalogReviewStore.Authorization) {
        if let successor = try? refusal.successor(), !successor.isReadWhole {
            readAgain(successor.identity.id, after: refusal, authorization: authorization)
        } else {
            accept { try refusal.successor() }
        }
    }

    private func getSuccessor(_ refusal: CatalogReviewRefusal, authorization: CatalogReviewStore.Authorization) {
        nextCheck = .plain
        guard let id = refusal.replacementID else {
            presentation = .failed(.refused(refusal), .checkAgain)
            return
        }
        readAgain(id, after: refusal, authorization: authorization)
    }

    /// Reads this review once. If that fails after a change, the page says that the review changed and never shows the old one.
    private func readAgain(_ id: String, after refusal: CatalogReviewRefusal, authorization: CatalogReviewStore.Authorization) {
        nextCheck = .plain
        guard !invalidatedIDs.contains(id) else {
            presentation = .failed(.refused(refusal), .checkAgain)
            return
        }
        nextCheck = .replaces(id)
        let saysThatItChanged = refusal.kind != .replaced
        let binding = authorization.binding
        let now = store.nowMilliseconds()
        guard authorization.baseline.isCurrent, binding.isLive,
              previousReview.map({ now < $0.identity.expiresAtMilliseconds }) != false else {
            presentation = .failed(.refused(refusal), .checkAgain)
            return
        }
        presentation = .checking
        let operation = UUID()
        self.operation = operation
        readTask = Task { [weak self] in
            guard let self else { return }
            defer { endRead(operation) }
            guard isReading(operation, binding: binding), authorization.baseline.isCurrent,
                  previousReview.map({ store.nowMilliseconds() < $0.identity.expiresAtMilliseconds }) != false else {
                if self.operation == operation { presentation = .failed(.refused(refusal), .checkAgain) }
                return
            }
            let result = await Self.read(CatalogReviewRequest.get(id), on: binding)
            guard isReading(operation, binding: binding) else { return }
            guard previousReview.map({ store.nowMilliseconds() < $0.identity.expiresAtMilliseconds }) != false else {
                presentation = .failed(.refused(refusal), .checkAgain)
                return
            }
            // A failed get never starts another get or a prepare on its own.
            switch result {
            case .success(let body):
                accept(expectedID: id) { try CatalogReview.decode(body) }
            case .failure(let error):
                if saysThatItChanged {
                    if CatalogReviewRefusal(error)?.kind == .expired { nextCheck = .plain }
                    presentation = .failed(.refused(refusal), .checkAgain)
                } else if let failure = CatalogReviewRefusal(error) {
                    if failure.kind == .expired { nextCheck = .plain }
                    presentation = .failed(.refused(failure), .init(refusal: failure, otherwise: .checkAgain))
                } else {
                    presentation = .failed(.unavailable, .checkAgain)
                }
            }
        }
    }

    private func checkAfterReadFailure(_ failure: CatalogReviewReadFailure, oldID: String, mayGet: Bool,
                                       authorization: CatalogReviewStore.Authorization) {
        switch failure {
        case .expired:
            nextCheck = .plain
        case .refused(let refusal) where refusal.kind == .expired:
            nextCheck = .plain
        case .refused(let refusal) where refusal.kind == .replaced:
            if mayGet { getSuccessor(refusal, authorization: authorization); return }
            nextCheck = .plain
            if let id = refusal.replacementID, !invalidatedIDs.contains(id) { nextCheck = .replaces(id) }
        default:
            nextCheck = .replaces(oldID)
        }
        presentation = .failed(.read(failure), .checkAgain)
    }

    /// Connection readiness is local to the computer installing the package.
    /// A refusal here must never redirect this read to another computer.
    func signIns(displayed: UUID) async -> CatalogSignIns? {
        guard displayed == displayID, case .ready(let ready) = state, let authorization else { return nil }
        func current() -> Bool {
            guard !Task.isCancelled, self.authorization === authorization, authorization.canStartRead,
                  displayed == displayID, case .ready = state else { return false }
            return true
        }
        let client = authorization.binding.client
        let needs = ready.review.connections.map(\.need)
        let requests = CatalogSignIns.Request.batches(needs.compactMap(\.resource), providers: needs.map(\.provider))
        var result = CatalogSignIns()
        guard current(), !requests.isEmpty, await client.offersCatalogOperation(FedOperation.connectDescribe.rawValue) else {
            if current() { updateKeySignIns(nil) }
            return current() ? result : nil
        }
        for request in requests {
            guard current() else { return nil }
            do {
                let data = try await client.connectionStatus(request)
                try result.receive(data, for: request)
            } catch { break }
        }
        guard current() else { return nil }
        if result.providers.values.contains(where: { $0.keyForm != nil }),
           await client.offersCatalogOperation(FedOperation.keyDeposit.rawValue) {
            guard current() else { return nil }
            updateKeySignIns(result)
        } else {
            guard current() else { return nil }
            updateKeySignIns(nil)
        }
        return result
    }

    func keyBindings(displayed: UUID, signIns: CatalogSignIns) -> [CatalogKeyBinding] {
        guard displayed == displayID, case .ready(let ready) = state, let authorization, authorization.canStartRead,
              keySignIns == signIns,
              let name = CatalogKeyBinding.identifiableName(for: authorization.binding.installed.computerKey, in: computerNames())
        else { return [] }
        return CatalogKeyBinding.Group.inReview(ready.review).compactMap { group in
            let slot = group.slot(on: authorization.binding.installed.computerKey)
            guard let provider = signIns.providers[group.provider], let form = provider.keyForm,
                  let opening = store.availableKeySaveOpening(for: slot, authorization: authorization) else { return nil }
            return CatalogKeyBinding(displayID: displayed, authorization: authorization, review: ready.review.identity,
                                     computerName: name, group: group,
                                     originNames: CatalogReviewContent.keyOriginNames(group.packages, in: ready.review),
                                     provider: provider, form: form,
                                     opening: opening, presentation: keyPresentation, nowMilliseconds: store.nowMilliseconds)
        }
    }

    func keyOutcomeBindings(displayed: UUID) -> [CatalogKeyOutcomeBinding] {
        guard displayed == displayID, case .ready(let ready) = state, let authorization, authorization.canStartRead else { return [] }
        let peer = authorization.binding
        let computerKey = peer.installed.computerKey
        let name = CatalogUseNames(computers: computerNames()).computerName(computerKey)
        return CatalogKeyBinding.Group.inReview(ready.review).compactMap { group in
            guard let entry = store.keySaveReference(for: group.slot(on: computerKey), on: peer) else { return nil }
            return CatalogKeyOutcomeBinding(displayID: displayed, authorization: authorization, review: ready.review.identity,
                                            group: entry.group, computerName: name, presentation: keyPresentation, entry: entry,
                                            nowMilliseconds: store.nowMilliseconds)
        }
    }

    func openKeyOutcome(_ binding: CatalogKeyOutcomeBinding) -> CatalogKeyOutcome? {
        guard keyOutcome == nil, keySave == nil, binding.presentation === keyPresentation,
              binding.displayID == displayID, binding.authorization === authorization,
              case .ready(let ready) = state, ready.review.identity == binding.review,
              store.keySaveStatus(for: binding) != nil else { return nil }
        let outcome = CatalogKeyOutcome(binding: binding, store: store)
        keyOutcome = outcome
        return outcome
    }

    /// `formChanged` runs after this save finds that the computer no longer
    /// offers its form and this model has stopped offering the description.
    func openKeySave(_ binding: CatalogKeyBinding, dependencies: CatalogKeySave.Dependencies = .init(),
                     formChanged: @escaping () -> Void = {}) -> CatalogKeySave? {
        guard keySave == nil, keyOutcome == nil, binding.isCurrent, binding.presentation === keyPresentation,
              store.canOpenKeySave(binding),
              binding.displayID == displayID, binding.authorization === authorization,
              case .ready(let ready) = state, ready.review.identity == binding.review,
              CatalogKeyBinding.Group.inReview(ready.review).contains(binding.group), binding.provider.keyForm == binding.form,
              keySignIns?.providers[binding.group.provider] == binding.provider,
              let name = CatalogKeyBinding.identifiableName(for: binding.computerKey, in: computerNames()),
              name.utf8.elementsEqual(binding.computerName.utf8) else { return nil }
        let lease = CatalogKeyBinding.Lease(binding: binding)
        let save = CatalogKeySave(lease: lease, store: store, dependencies: dependencies, reviewFailed: { [weak self, weak store] failure in
            guard store?.invalidateFromKeySave(failure, for: lease) == true,
                  let self, self.authorization === binding.authorization,
                  case .ready(let current) = presentation, current.review.identity == binding.review else { return }
            retire(current.review)
            checkAfterReadFailure(failure, oldID: binding.review.id, mayGet: false, authorization: binding.authorization)
        }, formChanged: { [weak self] in
            // The description that offered this form is out of date. Offer
            // Add key again only after a new description read offers it.
            if let self, self.authorization === binding.authorization { keySignIns = nil }
            formChanged()
        })
        store.registerKeySave(save)
        keySave = save
        return save
    }

    func closeKeySave() {
        keyPresentation.revoke()
        keySave?.close()
        keySave = nil
        keyOutcome?.close()
        keyOutcome = nil
        keyPresentation = CatalogReviewLifetime()
    }

    // A real scene background event closes the form. Local authentication can leave
    // the scene temporarily inactive without putting it in the background.
    func backgroundKeySave() { resetKeyActions(clearSignIns: false) }

    func pairedNamesWillChange(to names: [String: String]) {
        guard let key = displayedComputerKey else { return }
        let old = CatalogKeyBinding.identifiableName(for: key, in: computerNames()).map { Data($0.utf8) }
        let new = CatalogKeyBinding.identifiableName(for: key, in: names).map { Data($0.utf8) }
        if old != new { resetKeyActions(clearSignIns: false) }
    }

    private func updateKeySignIns(_ result: CatalogSignIns?) {
        if keySignIns != result {
            resetKeyActions(clearSignIns: false)
            keySignIns = result
        }
    }

    private func resetKeyActions(clearSignIns: Bool) {
        closeKeySave()
        if clearSignIns { keySignIns = nil }
    }

    func childBinding(displayed: UUID, pageID: UUID, forSource: Bool) -> CatalogReviewChildBinding? {
        guard displayed == displayID, case .ready(let ready) = state, let authorization,
              forSource ? ready.offer.canReadSource : ready.offer.canCompare else { return nil }
        let tag = CatalogReviewReadTag(accountID: accountID, computerKey: authorization.binding.installed.computerKey,
                                       reviewID: ready.review.identity.id, pageID: pageID)
        return CatalogReviewChildBinding(tag: tag, review: ready.review, forSource: forSource, authorization: authorization,
                                         nowMilliseconds: store.nowMilliseconds) { [weak self] failure in
            guard let self, showing, self.authorization === authorization,
                  case .ready(let current) = presentation, current.review.identity.id == tag.reviewID else { return }
            retire(current.review)
            checkAfterReadFailure(failure, oldID: tag.reviewID, mayGet: true, authorization: authorization)
        }
    }

    private static func read(_ request: CatalogReviewRequest.Read, on binding: CatalogReviewStore.Binding) async -> Result<Data, any Error> {
        do { return .success(try await CatalogReviewClient(management: binding.client).read(request)) }
        catch { return .failure(error) }
    }
}
