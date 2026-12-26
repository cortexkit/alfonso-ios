import Foundation
import Observation
import SubcChatAskSupport

/// The single event pipeline for live updates.
///
/// One place receives domain events and one place applies them. APNs payloads,
/// poll results, and later a stream all normalise to `LiveEvent` before
/// arriving here; nothing downstream branches on how an event arrived.
///
/// Two properties are structural rather than best-effort:
///
/// - IDEMPOTENT. The same change arrives twice routinely — push and poll both
///   see it. Events merge on the producer's per-ask stamp, and an event whose
///   stamp is not newer than what is already known for that ask does nothing,
///   so applying twice equals applying once.
/// - ORDER-TOLERANT. The sources race. An event never carries state: it
///   triggers a REFETCH of its entity, and the fetched state wins. Refetches
///   for one ask are serialised, and records merge on their own stamp, so an
///   older truth arriving late cannot overwrite a newer one.
@MainActor
@Observable
final class LiveUpdateHub {
    private let toasts: ToastCenter

    /// A new activation separates live changes from news received while away.
    private(set) var activation: UInt64 = 0
    private(set) var isActive = false

    var activeActivation: UInt64? { isActive ? activation : nil }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active { activation += 1 }
    }

    /// The store the pipeline reads asks through and applies into, attached
    /// once the fleet model exists; weak because the environment owns the
    /// pipeline, not the model.
    private weak var store: AskListViewModel?

    /// The ask whose detail is on screen, if any. Set and cleared by the
    /// detail screen itself; the reaction rule reads it.
    private(set) var focusedRequestID: String?
    private var focusedAskOpenedPending = false

    /// The newest stamp known per ask. The merge rule: an event older than
    /// this is stale news and is dropped before it can move anything.
    ///
    /// Raised only once a fetch has SUCCEEDED and been applied. Raising it when
    /// the event arrived meant a fetch that then failed left the stamp advanced,
    /// and the other source's report of the same change — the poll and the push
    /// carry the same stamp — was dropped as already known, so the change was
    /// never announced at all.
    private var watermark: [String: Int64] = [:]
    /// The fetch chain running per ask. Every read of an ask goes through this
    /// one chain, one fetch at a time: two concurrent fetches for one ask could
    /// complete in the wrong order, while one-at-a-time reads the server in the
    /// order it fetches it.
    private var inFlight: [String: Task<Void, Never>] = [:]
    /// The stamp the running fetch was started for, so the same change reported
    /// again while that fetch is under way does not queue a second read.
    private var fetchingStamp: [String: Int64] = [:]
    /// Work that arrived while a fetch was running: that fetch may have read
    /// the server before the change landed, so one more read follows it.
    private var dirty: [String: PendingFetch] = [:]
    /// Resolutions announced recently, so the list poll's own observation of
    /// the same settle — arriving seconds later — does not announce it again.
    private var recentlyResolved: [String: Date] = [:]
    /// The gone-toast last shown, so a preserved draft can extend THAT toast
    /// rather than racing it with a second one.
    private var goneToast: (requestID: String, id: UUID)?

    init(toasts: ToastCenter) {
        self.toasts = toasts
    }

    func attach(store: AskListViewModel) {
        self.store = store
    }

    // MARK: One door

    /// Receives one event from any source. The event's only effect is a
    /// refetch of its entity; its contents are never applied as state.
    ///
    /// Returns whether the pipeline can act on events at all: false while no
    /// store is attached, because then nothing will be applied or announced and
    /// a caller relying on the pipeline to tell the reader must do so itself.
    @discardableResult
    func deliver(_ event: LiveEvent) -> Bool {
        if admit(event) {
            _ = enqueueFetch(event.requestID, trigger: event)
        }
        return store != nil
    }

    enum RefetchOutcome: Sendable {
        case fetched, unavailable, alreadyKnown, failed, timedOut
    }

    private typealias RefetchWaiter = AsyncStream<RefetchOutcome>.Continuation

    /// Waits for the read covering this event, not for newer work on the same ask.
    @discardableResult
    func deliverAndWait(
        _ event: LiveEvent, waitForTimeout: (@MainActor () async -> Void)? = nil
    ) async -> RefetchOutcome {
        guard store != nil else { return .unavailable }
        guard admit(event) else { return .alreadyKnown }

        // The read and the timer can each finish the stream. The first to do so
        // releases the waiter without cancelling the ask's shared fetch chain.
        let (results, waiter) = AsyncStream<RefetchOutcome>.makeStream()
        _ = enqueueFetch(event.requestID, trigger: event, waiter: waiter)
        let timer = waitForTimeout.map { wait in
            Task {
                await wait()
                guard !Task.isCancelled else { return }
                waiter.yield(.timedOut)
                waiter.finish()
            }
        }
        defer { timer?.cancel() }
        var iterator = results.makeAsyncIterator()
        return await iterator.next() ?? .failed
    }

    /// The merge rule. Equal stamps are dropped too: push and poll seeing the
    /// SAME change is the common case, and the first one already set the
    /// refetch in motion — or, when that fetch already succeeded, applied it.
    private func admit(_ event: LiveEvent) -> Bool {
        let requestID = event.requestID
        let stamp = event.eventAtMs
        if let known = watermark[requestID], stamp <= known { return false }
        if let fetching = fetchingStamp[requestID], stamp <= fetching { return false }
        if let queued = dirty[requestID]?.stamp, stamp <= queued { return false }
        return true
    }

    // MARK: Focus

    /// The ask's page is on screen. A notice about the ask goes: the reader
    /// is now where its news is, and it would cover the question. That
    /// includes a notice that arrived after the reader tapped to open the ask
    /// but before its page appeared.
    func focus(_ requestID: String, openedPending: Bool = true) {
        focusedRequestID = requestID
        focusedAskOpenedPending = openedPending
        store?.pinLiveRecord(requestID)
        toasts.dismiss(aboutAsk: requestID)
    }

    func defocus(_ requestID: String) {
        guard focusedRequestID == requestID else { return }
        focusedRequestID = nil
        store?.pinLiveRecord(nil)
        // A gone signal nobody is looking at any more has served its purpose;
        // leaving it set would fire on whichever detail opened next.
        store?.acknowledgeGone(requestID: requestID)
    }

    /// One tick of the open-detail poll floor. Guarded by focus so a tick
    /// outliving its screen — the defect the floor's structured task exists
    /// to prevent — has nothing to poll.
    ///
    /// Goes through the same one-at-a-time chain as events. While a fetch for
    /// this ask is running, the tick queues one more read after it and waits
    /// for that, rather than reading concurrently.
    func pollFocusedAsk(_ requestID: String) async {
        guard focusedRequestID == requestID else { return }
        await enqueueFetch(requestID, trigger: nil).value
    }

    /// Waits until no fetch for the ask is running or queued.
    func waitForFetches(_ requestID: String) async {
        await inFlight[requestID]?.value
    }

    /// The focused screen reports it preserved a part-typed draft while
    /// leaving. The explanation toast is extended to say so — extended rather
    /// than followed, so the reader gets one notice, not two: the same ask,
    /// with a line under its question.
    func noteDraftPreserved(for requestID: String) {
        guard let goneToast, goneToast.requestID == requestID,
              let current = toasts.current, current.id == goneToast.id
        else { return }
        var subject = current.subject
        subject?.note = LiveUpdateWording.draftKeptNote
        let extended = toasts.show(current.text + LiveUpdateWording.draftPreservedSuffix, subject: subject)
        self.goneToast = (requestID, extended)
    }

    // MARK: Refetch and apply

    /// A read of one ask still to be made, and what asked for it.
    private struct PendingFetch {
        /// The event the announcement is worded from, or nil for a poll tick.
        var trigger: LiveEvent?
        /// The newest event stamp this read answers for, or nil for a poll tick.
        var stamp: Int64?
        /// Nil for work received while inactive; otherwise the trigger's activation.
        var activation: UInt64?
        /// The callers waiting for this read, including events merged into it.
        var waiters: [RefetchWaiter] = []

        /// Folds a later request into this one. The newer event is kept, so the
        /// read that follows is announced as what most recently happened.
        mutating func merge(trigger newTrigger: LiveEvent?, activation: UInt64?) {
            guard let newTrigger else { return }
            if let stamp, newTrigger.eventAtMs <= stamp { return }
            trigger = newTrigger
            stamp = newTrigger.eventAtMs
            self.activation = activation
        }
    }

    /// Queues a read of the ask and returns the chain that will make it.
    ///
    /// If a fetch is already running, the read is queued behind it; one
    /// already on the way may have read the server before this request's
    /// change landed, and a second concurrent fetch would only race it.
    private func enqueueFetch(
        _ requestID: String, trigger: LiveEvent?, waiter: RefetchWaiter? = nil
    ) -> Task<Void, Never> {
        var pending = dirty[requestID] ?? PendingFetch(activation: activeActivation)
        pending.merge(trigger: trigger, activation: activeActivation)
        if let waiter { pending.waiters.append(waiter) }
        dirty[requestID] = pending
        if let running = inFlight[requestID] { return running }
        let chain = Task { await self.drain(requestID) }
        inFlight[requestID] = chain
        return chain
    }

    /// Makes the queued reads for one ask, one at a time, until none is left.
    ///
    /// A failed read does not end the chain: work queued behind it arrived
    /// after it started, and still gets its own read.
    private func drain(_ requestID: String) async {
        while let next = dirty.removeValue(forKey: requestID) {
            fetchingStamp[requestID] = next.stamp
            let outcome = await fetchOnce(requestID, pending: next)
            fetchingStamp[requestID] = nil
            for waiter in next.waiters {
                waiter.yield(outcome)
                waiter.finish()
            }
        }
        // No suspension between the empty queue above and this line, so a
        // request arriving now starts a new chain rather than joining this one.
        inFlight[requestID] = nil
    }

    private func fetchOnce(_ requestID: String, pending: PendingFetch) async -> RefetchOutcome {
        // Read through `store`, the shared ask engine: it reads the ask from
        // the computer that listed it, then from the other paired computers,
        // and reports it gone only when none of them has it.
        guard let store else { return .unavailable }
        let record: AskRequest?
        do {
            record = try await ManagementReadPriority.withBackground {
                try await store.lookUpRecord(requestID: requestID)
            }
        } catch {
            // A failed read says nothing about the ask: it may be pending,
            // settled, or gone. State stands as it was, and the watermark is
            // NOT raised, so the next report of the same change from either
            // source tries again. Treating a blip as a settle is how a reader
            // gets taken off a live screen.
            return .failed
        }
        guard self.store != nil else { return .unavailable }
        // A question that lies with another Fonso is no news for the person. An
        // open page shows its copy, and nothing is announced. The watermark
        // stays too, or the question would be known already, and so silent,
        // when that Fonso passes it on to the person.
        guard store.recipient(of: requestID) == nil else {
            if let record { store.applyLiveRecord(record, acceptsParkingMark: true) }
            return .fetched
        }
        let announce = pending.activation != nil && pending.activation == activeActivation
        apply(record, requestID: requestID, trigger: pending.trigger, announce: announce)
        if let stamp = pending.stamp { raiseWatermark(requestID, to: stamp) }
        return .fetched
    }

    /// Applies one FETCHED record — the only thing this pipeline ever applies.
    private func apply(_ record: AskRequest?, requestID: String, trigger: LiveEvent?, announce: Bool) {
        guard let store else { return }
        let focused = focusedRequestID == requestID
        // A fetched record can report an ask finished while the stored record
        // has a newer, open revision. Check the merged record before leaving.
        if let record { store.applyLiveRecord(record, acceptsParkingMark: true) }
        let record = record == nil ? nil : store.liveRecord(for: requestID)

        guard let record, record.isPending else {
            applyResolution(record, requestID: requestID, focused: focused, trigger: trigger, announce: announce)
            return
        }

        store.applyLiveRecord(record)
        raiseWatermark(requestID, to: LiveEventStamp.of(record))
        // Looking at it and it still exists: the record just refreshed the
        // screen in place. No toast — the reader is already where the news is.
        guard !focused, announce else { return }
        announceElsewhere(record, trigger: trigger)
    }

    /// Shows the toast for a change to an ask the reader isn't looking at,
    /// if there is anything to say about it.
    private func announceElsewhere(_ record: AskRequest, trigger: LiveEvent?) {
        guard let announcement = LiveUpdateWording.elsewhereAnnouncement(for: record, trigger: trigger),
              let headline = LiveUpdateWording.headline(for: record, trigger: trigger)
        else { return }
        toasts.show(
            announcement, route: route(for: record),
            subject: ToastSubject(record, headline: headline),
            tone: LiveUpdateWording.tone(for: record))
    }

    private func applyResolution(
        _ record: AskRequest?, requestID: String, focused: Bool, trigger: LiveEvent?, announce: Bool
    ) {
        guard let store else { return }
        // Settled BY THIS DEVICE: the answer or dismissal's own feedback is
        // already on screen, and the pipeline announcing the same settle would
        // read as something happening elsewhere when it happened here.
        guard !store.isLocallyCompleted(requestID) else { return }
        // Clear an earlier notice about an answered ask the reader isn't viewing,
        // even when a recent settle suppresses another announcement.
        if !focused, record?.answeredAt != nil {
            toasts.dismiss(aboutAsk: requestID)
        }
        // The phone's last copy of the ask: the record just read, else the
        // copy the ask's page or the pending list held. A notice names the ask
        // from this copy even when the read found nothing, so it is looked up
        // before the settle below removes the ask from the pending list.
        let known = record ?? store.liveRecord(for: requestID) ?? store.asks.first { $0.requestID == requestID }
        // The same settle can arrive twice — the push and the list poll's own
        // observation of it. The first announcement wins; the repeat is silent.
        if let announcedAt = recentlyResolved[requestID],
           Date().timeIntervalSince(announcedAt) < 60 {
            store.applyLiveResolution(requestID: requestID, record: record)
            return
        }
        recentlyResolved[requestID] = Date()

        store.applyLiveResolution(requestID: requestID, record: record)
        if let record { raiseWatermark(requestID, to: LiveEventStamp.of(record)) }

        if focused {
            // A page opened on a closed record is already showing its outcome.
            // Keep the refreshed record there without closing the page or showing a toast.
            guard focusedAskOpenedPending else { return }
            // The reader is on this ask's page and the ask has ended: the page
            // closes, and a notice says why. The notice names the agent and the
            // question, as every notice about an ask does, so the reader sees
            // which ask left.
            let explanation = LiveUpdateWording.goneExplanation(for: record)
            store.markFocusedAskGone(requestID: requestID, explanation: explanation)
            // A page still being read explains its departure even if the
            // trigger arrived while away; an inactive page needs no toast.
            guard isActive else { return }
            let subject = known.map { ToastSubject($0, headline: LiveUpdateWording.goneHeadline(for: record)) }
            goneToast = (requestID, toasts.show(explanation, subject: subject))
        } else if announce, let record {
            announceElsewhere(record, trigger: trigger)
        }
    }

    private func raiseWatermark(_ requestID: String, to stamp: Int64) {
        watermark[requestID] = max(watermark[requestID] ?? .min, stamp)
    }

    private func route(for record: AskRequest) -> ToastRoute? {
        ToastRoute.forRecord(record)
    }
}

/// The bridge between the push delegate and the pipeline.
///
/// The delegate is created by UIKit and has no path to the app's environment,
/// while the pipeline is owned by the environment and rebuilt with the
/// transport. A shared hand-off — the same shape as the push registration
/// report — joins them without either owning the other.
@MainActor
final class LiveUpdateBridge {
    static let shared = LiveUpdateBridge()
    weak var hub: LiveUpdateHub?

    private let waitForTimeout: @MainActor () async -> Void

    // Leave room in the silent wake's roughly 30-second allowance for opening
    // the payload and recording the outcome.
    init(waitForTimeout: @escaping @MainActor () async -> Void = {
        try? await Task.sleep(for: .seconds(20))
    }) {
        self.waitForTimeout = waitForTimeout
    }

    /// Hands the event to the pipeline and reports whether the pipeline took it.
    ///
    /// False when there is no pipeline yet (it is created the first time a
    /// surface needs it, so pairing runs without one) or when it has no store to
    /// apply into. Either way nothing in the app will tell the reader about this
    /// event, so a caller that would otherwise stay quiet must not.
    @discardableResult
    func deliver(_ event: LiveEvent) -> Bool {
        hub?.deliver(event) ?? false
    }

    func deliverAndWait(_ event: LiveEvent) async -> LiveUpdateHub.RefetchOutcome {
        await hub?.deliverAndWait(event, waitForTimeout: waitForTimeout) ?? .unavailable
    }
}
