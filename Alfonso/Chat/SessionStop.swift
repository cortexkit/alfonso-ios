import Foundation

/// One chat's sender grant and one tap's idempotent stop request. Transcript
/// reads, not a stop acknowledgement, remain the authority for run outcomes.
@MainActor
final class SessionStop {
    static let unavailableMessage = String(localized: .Chat.stopNotFromPhone)
    private let client: any ManagementClient
    private let route: SessionRoute?
    private let session: String
    private let harness: String
    private let makeRequestID: () -> String
    private var interrupt = false
    private var refused = false
    private var opened = false
    private var detailsTask: Task<Void, Never>?
    #if DEBUG
    // ChatNotReadableTests joins the details read that carries the refusal.
    var detailsReadTaskForTesting: Task<Void, Never>? { detailsTask }
    #endif
    private var stopTask: Task<Void, Never>?
    private var transcriptRun: TranscriptLastRun?
    private var detailsReadForRun: String?
    private var detailsNeedRefresh = false
    private var detailsReadsEnded = false
    private var lastDetailsRead: ContinuousClock.Instant?
    private(set) var attachmentLimits: ChatAttachmentLimits = .fallback
    // A stop acknowledgement hides Stop for that run while transcript reads
    // catch up; it does not replace the run's recorded outcome.
    private var acknowledgedRunID: String?
    private(set) var lastRun: TranscriptLastRun? {
        didSet {
            if let runID = lastRun?.runID, runID != acknowledgedRunID {
                acknowledgedRunID = nil
            }
            if ["completed", "error", "cancelled", "interrupted"].contains(lastRun?.state ?? "") {
                acknowledgedRunID = nil
            }
        }
    }
    private(set) var isStopping = false
    private(set) var message: String?
    var onChange: (() -> Void)?
    /// The session as the commands contract names it, from the latest details
    /// reply, or nil when the reply carries none.
    private(set) var commandSubject: UserCommandSubject?
    /// Called when a details reply names a different command subject.
    var onCommandSubject: ((UserCommandSubject?) -> Void)?
    var onMessageTool: ((String?) -> Void)?

    init(client: any ManagementClient, route: SessionRoute?, session: String, harness: String,
         makeRequestID: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.client = client
        self.route = route
        self.session = session
        self.harness = harness
        self.makeRequestID = makeRequestID
    }

    var offered: Bool {
        route == .occipital && interrupt && !refused && Self.canStop(lastRun)
            && lastRun?.runID != nil && lastRun?.runID != acknowledgedRunID
    }

    /// A paused reply keeps the model and account it began with, and the chat
    /// takes no other work meanwhile. Someone who would rather go on with
    /// another model than wait can only stop it, so every known pause offers
    /// Stop.
    private static let stoppablePauses: Set<String> = [
        "tool_held", "restart", "auth_required", "spend_limit", "account_limit", "concurrency_full",
        SpendingCheck.unanswered.rawValue, SpendingCheck.unsettled.rawValue,
    ]

    static func canStop(_ run: TranscriptLastRun?) -> Bool {
        run?.state == "active" || (run?.state == "paused" && stoppablePauses.contains(run?.reason ?? ""))
    }

    func open() {
        guard route == .occipital, !opened else { return }
        opened = true
        readDetails()
    }

    func observe(_ run: TranscriptLastRun?) {
        guard run != transcriptRun else { return }
        transcriptRun = run
        lastRun = run
        if run?.state == "active", detailsReadForRun != run?.runID {
            readDetails()
        }
    }

    struct Details: Decodable {
        struct Sender: Decodable { let interrupt: Bool? }
        struct Run: Decodable {
            let runId: String?
            let state: String?
            let reason: String?
            let error: TranscriptLastRun.RunError?
            var transcript: TranscriptLastRun {
                TranscriptLastRun(runID: runId, state: state, reason: reason, error: error)
            }
        }
        let sender: Sender?
        let lastRun: Run?
        let attachments: ChatAttachmentLimits?
        let messageTool: String?
    }

    private struct StopReply: Decodable { let state: String }

    func refreshDetails() {
        guard !detailsReadsEnded else { return }
        guard route == .occipital else { return }
        if detailsTask != nil {
            // A refusal may arrive while an older details read is in flight.
            detailsNeedRefresh = true
        } else {
            readDetails()
        }
    }

    /// The chat's details request. `commandSubject` asks Occipital to name
    /// the session the way the commands contract does (`UserCommandSubject`).
    static func detailsParams(session: String, harness: String) -> [String: any Sendable] {
        ["session": session, "harness": harness, "attachmentLimits": true, "commandSubject": true, "messageTool": true]
    }

    private func readDetails() {
        guard !detailsReadsEnded else { return }
        guard route == .occipital, detailsTask == nil else { return }
        let observedAtStart = transcriptRun
        lastDetailsRead = .now
        let lifetime = (client as? SessionRouteClient)?.lifetime
        let headRevision = lifetime?.readPresentation.headRevision
        detailsReadForRun = lastRun?.runID
        detailsTask = Task { [weak self] in
            guard let self else { return }
            defer {
                detailsTask = nil
                if !Task.isCancelled, detailsNeedRefresh {
                    detailsNeedRefresh = false
                    readDetails()
                }
                if !Task.isCancelled, lastRun?.state == "active", detailsReadForRun != lastRun?.runID {
                    readDetails()
                }
            }
            do {
                let data = try await client.call(method: FedOperation.sessionDetails.rawValue,
                                                params: Self.detailsParams(session: session, harness: harness))
                let details = try JSONDecoder().decode(Details.self, from: data)
                guard !Task.isCancelled else { return }
                let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                if let fields, let lifetime, lifetime.permitsReads, let headRevision {
                    lifetime.readPresentation.acceptHead(ModelFallbackRound.decode(fields["fallback"]),
                                                         ifUnchangedSince: headRevision)
                }
                let subject = (fields?["subject"] as? [String: Any]).flatMap(UserCommandSubject.init(json:))
                if subject != commandSubject {
                    commandSubject = subject
                    onCommandSubject?(subject)
                }
                interrupt = details.sender?.interrupt == true
                onMessageTool?(details.messageTool)
                attachmentLimits = details.attachments ?? .fallback
                await ChatAttachmentLimitsStore.shared.set(
                    attachmentLimits, computer: client.computerID, session: session, harness: harness)
                refused = false
                message = nil
                // An older details reply must not resurrect a run a newer
                // transcript read has already ended.
                if transcriptRun == nil, observedAtStart == nil {
                    lastRun = details.lastRun?.transcript ?? lastRun
                    detailsReadForRun = lastRun?.runID
                }
                onChange?()
            } catch { }
        }
    }

    func stop() {
        guard offered, !isStopping, let runID = lastRun?.runID else { return }
        let requestID = makeRequestID()
        isStopping = true
        onChange?()
        stopTask = Task { [weak self] in
            guard let self else { return }
            defer {
                isStopping = false
                stopTask = nil
                onChange?()
            }
            // A lost answer can be retried only under the original tap's id.
            for attempt in 0...2 {
                guard !Task.isCancelled else { return }
                do {
                    let data = try await client.call(method: FedOperation.sessionStop.rawValue, params: [
                        "session": session, "harness": harness,
                        "runId": runID, "clientRequestId": requestID,
                    ])
                    let reply = try JSONDecoder().decode(StopReply.self, from: data)
                    if ["stopped", "not_active"].contains(reply.state),
                       lastRun?.runID == runID, Self.canStop(lastRun) {
                        acknowledgedRunID = runID
                    }
                    return
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    if error.managementCode == "unsupported" || error.managementCode == "enqueue_not_authorized" {
                        refused = true
                        message = Self.unavailableMessage
                        return
                    }
                    guard error.managementCode == nil, attempt < 2 else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
        }
    }

    func cancel() {
        detailsTask?.cancel()
        stopTask?.cancel()
    }

    func endDetailsReads() {
        detailsReadsEnded = true
        detailsTask?.cancel()
        interrupt = false
        commandSubject = nil
        onCommandSubject?(nil)
    }
}
