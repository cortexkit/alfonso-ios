import Foundation
import SubcChatAskSupport
import SubcFed

/// A management-surface call failure the UI can present. Wraps transport and
/// decode errors uniformly so views don't branch on transport internals.
struct ManagementCallError: LocalizedError {
    let message: String
    /// Whether retrying this call could ever produce a different answer.
    ///
    /// A refusal the daemon will repeat identically — this device is not granted
    /// the operation, or is not a member of the room — is not a transient
    /// failure, and a poll loop that cannot tell the two apart retries the
    /// hopeless case forever. Defaults to retryable so an unclassified failure
    /// keeps today's behaviour rather than silently giving up.
    var isPermanent: Bool = false
    /// The daemon's own error code, when the reply carried one.
    ///
    /// Kept as a value rather than folded into `message`, because a caller deciding
    /// what to DO needs to compare an identifier while the message is presentation
    /// the producer may reword. A caller that matches rendered text stops matching
    /// silently when the wording changes, which is worse than a compile error.
    var code: String?
    /// Whether the evaluated session supports transcript claims and delta reads.
    var routeHint: ManagementRouteHint? = nil
    var attachmentCounts: AttachmentCountRefusal? = nil
    var detail: FedJSONValue? = nil
    var moduleSource: ManagementModuleSource? = nil
    var malformedReply = false
    var errorDescription: String? { message }

    static func decodeDetail(_ object: Any?) -> FedJSONValue? {
        guard let object,
              let data = try? JSONSerialization.data(withJSONObject: object, options: .fragmentsAllowed) else { return nil }
        return try? JSONDecoder().decode(FedJSONValue.self, from: data)
    }
}

/// A service's route hint is not a route proof. Only a fresh directory lookup
/// can authorize dispatch through a different service.
enum ManagementRouteHint: Sendable, Equatable {
    case runner(String?)

    static func decode(_ raw: Any?) -> ManagementRouteHint? {
        guard let detail = raw as? [String: Any], let runner = detail["runner"] else { return nil }
        if runner is NSNull { return .runner(nil) }
        if let runner = runner as? String { return .runner(runner) }
        return nil
    }
}

/// A call that failed before anything was handed to the transport to send.
///
/// Exists so a caller can tell "this certainly did not reach the computer" apart from
/// "the connection went while waiting for the answer". The two otherwise arrive
/// as the same error types: a failed dial and an unreadable reply are both plain
/// `ManagementCallError`s, and an attachment upload fails with the same transport
/// errors as the message it belongs to. For a chat message the difference decides
/// whether it is safe to hand the words back for another try, or whether that
/// would deliver them twice.
///
/// Transparent to every other reader: the sentence and daemon code are the
/// wrapped error's own, and the classifiers that inspect error types look
/// through it via `unwrappingUndispatched`.
struct UndispatchedCallError: LocalizedError {
    let underlying: Error

    /// Wraps once: a failure already known to be undispatched is not nested again.
    init(_ error: Error) {
        underlying = (error as? UndispatchedCallError)?.underlying ?? error
    }

    var errorDescription: String? { underlying.reasonSentence }
    /// The daemon's code, when the wrapped error carried one.
    var code: String? { (underlying as? ManagementCallError)?.code }
}

/// Derived from the call's route, not from fields the error reply supplied.
struct ManagementModuleSource: Sendable, Equatable {
    let moduleID: String
    let prefrontalModuleID: String

    var isPrefrontal: Bool { moduleID == prefrontalModuleID }

    func attributing(_ error: any Error) -> any Error {
        if var call = error as? ManagementCallError, call.code != nil {
            call.moduleSource = self
            return call
        }
        guard let failure = error as? FedFailure, case .moduleError = failure else { return error }
        return SourcedFedModuleError(failure: failure, source: self)
    }
}

/// Retains the SDK's structured refusal without attributing local transport failures.
private struct SourcedFedModuleError: LocalizedError, CustomStringConvertible {
    let failure: FedFailure
    let source: ManagementModuleSource
    var description: String { String(describing: failure) }
    var errorDescription: String? { failure.reasonSentence }
}

extension Error {
    var managementModuleSource: ManagementModuleSource? {
        let error = unwrappingUndispatched
        if let call = error as? ManagementCallError { return call.moduleSource }
        if let watch = error as? ManagementWatchEnd { return watch.moduleSource }
        return (error as? SourcedFedModuleError)?.source
    }

    var managementFedFailure: FedFailure? {
        (self as? SourcedFedModuleError)?.failure ?? self as? FedFailure
    }

    var attachmentCountRefusal: AttachmentCountRefusal? {
        guard managementCode == "too_many_files" else { return nil }
        if let call = unwrappingUndispatched as? ManagementCallError { return call.attachmentCounts }
        guard case let .object(detail)? = managementDetail,
              case let .integer(images)? = detail["images"],
              case let .integer(files)? = detail["files"],
              case let .integer(maxImages)? = detail["maxImages"],
              case let .integer(maxFiles)? = detail["maxFiles"] else { return nil }
        return AttachmentCountRefusal(maxImages: Int(maxImages), maxFiles: Int(maxFiles),
                                      images: Int(images), files: Int(files))
    }

    var managementRouteHint: ManagementRouteHint? {
        if let upload = unwrappingUndispatched as? ChatUploadRefusal { return upload.routeHint }
        if let call = unwrappingUndispatched as? ManagementCallError { return call.routeHint }
        guard case .object(let detail)? = managementDetail, let runner = detail["runner"] else { return nil }
        switch runner {
        case .null: return .runner(nil)
        case .string(let runner): return .runner(runner)
        default: return nil
        }
    }
    /// Module refusals retain their code across both management and Fed seams.
    var managementCode: String? {
        let error = unwrappingUndispatched
        if let upload = error as? ChatUploadRefusal { return upload.code }
        if let call = error as? ManagementCallError { return call.code }
        if case let .moduleError(code, _, _, _) = error.managementFedFailure { return code }
        return nil
    }
    /// A module refusal's structured detail, such as when an account was last
    /// reset, when the computer sent one.
    var managementDetail: FedJSONValue? {
        if let call = unwrappingUndispatched as? ManagementCallError { return call.detail }
        if case let .moduleError(_, _, _, detail) = unwrappingUndispatched.managementFedFailure { return detail }
        return nil
    }
    /// Whether the call provably never ran: it failed before it left the
    /// phone, or the computer settled it as not sent. Sending it again can't
    /// repeat it.
    var provedNotSent: Bool {
        if storeBusyRetryDelay != nil { return true }
        if self is UndispatchedCallError { return true }
        if case .mutationNotSent? = unwrappingUndispatched as? FedFailure { return true }
        return false
    }
    /// The error a call actually failed with, looking through the marker that
    /// says it failed before being sent.
    var unwrappingUndispatched: Error {
        (self as? UndispatchedCallError)?.underlying ?? self
    }

    /// What this error SAYS, rather than what it is made of.
    ///
    /// Errors that reach a reader have already been given wording by whoever
    /// raised them. Describing the VALUE instead wraps that wording in the field
    /// names of a type: a refusal reading "target device is offline" reached the
    /// screen as `ManagementCallError(message: "...", isPermanent: false, code:
    /// nil)`, which is noise to every reader and buries the only part written
    /// for them. Conforming to LocalizedError is not enough on its own, because
    /// `String(describing:)` ignores it.
    ///
    /// Falls back to describing the value only when nothing better exists, so a
    /// type that never considered being read still yields something.
    var reasonSentence: String {
        if let described = (self as? LocalizedError)?.errorDescription { return described }
        return String(describing: self)
    }

    /// Whether an operation ended only because its owning task was superseded.
    ///
    /// Swift concurrency and URLSession use different concrete values for the
    /// same control-flow event. Matching both values here keeps every status
    /// surface from independently turning routine cancellation into a failure.
    var isCancellation: Bool {
        let unwrapped = unwrappingUndispatched
        if unwrapped is CancellationError { return true }
        if let urlError = unwrapped as? URLError, urlError.code == .cancelled { return true }
        let error = unwrapped as NSError
        return error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
    }
}

extension ManagementCallError {
    /// Module error codes that mean "this device may not do this", as opposed to
    /// "this did not work just now".
    ///
    /// Both are decided by the peer's grants and room membership, neither of
    /// which changes while a screen is open: a re-read a few seconds later gets
    /// the same refusal. A refused OPERATION can become available again, but
    /// only once a fresh session re-resolves the peer's catalog and grants —
    /// which is where a retry belongs, rather than in a poll loop that will ask
    /// again in two seconds and get the same answer.
    static let permanentModuleCodes: Set<String> = ["unknown_member", "unauthorized", "forbidden"]

    /// Classifies a transport failure as permanently refused or worth retrying.
    ///
    /// Matches the failure's CASE rather than its rendered text: the description
    /// is presentation the SDK may reword without notice, and a classifier that
    /// reads prose stops matching silently when it changes.
    static func isPermanentRefusal(_ error: Error) -> Bool {
        let error = error.unwrappingUndispatched
        // A dial held back for the computer's handshake limit ends by itself within
        // seconds, as tokens come back. Treating it as permanent would stop the
        // very poll that reconnects.
        if error is HandshakePacingError { return false }
        if let failure = error.managementFedFailure {
            switch failure {
            case let .moduleError(code, _, _, _):
                return permanentModuleCodes.contains(code)
            case .catalogTargetUnavailable:
                // The peer's catalog is resolved once per session, so a target
                // it does not serve stays unserved for this session's lifetime.
                // A new session re-resolves it, which is where a retry belongs.
                return true
            default:
                return false
            }
        }
        if let call = error as? ManagementCallError { return call.isPermanent }
        return false
    }
}

/// The single seam between the surfaces and the daemon. Implementations return
/// the `result` value of a management call, JSON-encoded. Most operations live
/// on the executive module; module-specific readers retain their wire spelling.
/// `Data` is Sendable, so the seam crosses actor boundaries
/// cleanly under Swift 6 (and matches SubcFedClient, which also hands back the
/// opaque result body as bytes).
/// `artifact.read_range` is the exception to JSON results: its successful body
/// is raw file bytes, including an empty body at EOF.
///
/// Conformers: `FixtureManagementClient` (canned data for UI development) now;
/// the LAN-direct fed client (SubcFed) replaces it without touching callers.
protocol ManagementClient: Sendable {
    /// Upload calls do not add ambient caller fields; chunks carry a raw framed body.
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data
    func uploadPayloadLimit() async throws -> Int
    /// Performs one management call. `params` carries only the operation's own
    /// fields: the identity every call needs (harness, session, caller
    /// directory) belongs to the implementation, so a caller cannot send a
    /// request under the wrong identity by forgetting to include it.
    func call(method: String, params: [String: any Sendable]) async throws -> Data

    /// `call` with raw bytes sent behind its JSON, so they aren't expanded to
    /// base64. Ask `payloadLimit(for:)` first: only an operation with a limit
    /// takes bytes this way, and never more of them than that.
    func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data

    /// The most raw bytes one call of `method` may carry on the current
    /// connection, or nil when the computer takes none with it. Throws when
    /// the computer can't be asked, which says nothing about what it takes.
    func payloadLimit(for method: String) async throws -> Int?

    /// Whether this device may call an operation, per the daemon's catalog for
    /// this peer. Lets a surface disable an action up front instead of offering
    /// it and failing on use. Only a definitive absence answers false: when
    /// availability cannot be determined the answer is true, so a transient
    /// disconnect never disables a feature that works.
    func isOperationAvailable(_ method: String) async -> Bool

    /// Whether the computer's own list of operations has this one: true or
    /// false once the computer has said so, and nil while it can't be asked.
    /// For an action that must not be offered on a guess, where
    /// `isOperationAvailable` answers true.
    func listsOperation(_ method: String) async -> Bool?

    /// Whether the open connection to the computer also withstands somebody who
    /// records it today and has a quantum computer later. False without an open
    /// connection, and if the phone or the computer can't do it.
    func hasQuantumSafeLink() async -> Bool

    /// Opens a live watch of `method` on this client's computer, with
    /// `params` built by the same rules as `call`'s. Throws a
    /// `ManagementWatchEnd` when this client, its session or the computer
    /// doesn't offer the watch, which tells the caller to keep polling the
    /// read the watch stands in for.
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch

    /// The paired computer this client reaches (`PairedComputer.id`), or nil
    /// when it reaches no named computer, as fixtures and test doubles don't.
    /// Records that must return to one computer, such as an unsent message,
    /// keep it.
    var computerID: String? { get }

    /// What the computer last said about this phone's proof that it runs the
    /// genuine Alfonso app. The live client asks once in each session; until
    /// the new session's answer is in, the previous one stands. Nil when
    /// nobody has asked, as with fixtures and test doubles.
    var ownProofReading: OwnProofAnswer.Reading? { get }

    /// The member id this client's computer's vault goes by
    /// (`fed-computer:<fingerprint>`), which approval statements name: by
    /// default derived from `computerID`, the computer's pinned key
    /// (`SecretVaultMembers.memberID(computerID:)`). Nil when the key isn't
    /// known.
    var vaultMemberID: String? { get }

    /// Performs one mutating call as `call` does, and also returns the effect
    /// id the transport gave the mutation, so that an answer lost on the way
    /// back can be read later with `settledOutcome(ofEffect:method:timeout:)`
    /// instead of sending the call again. Throws `ManagementTrackedCallError`,
    /// carrying the error `call` would have thrown and the effect id when one
    /// was assigned.
    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply
    /// The transport checks this again immediately before writing a frame,
    /// after connection preparation and admission-queue waits.
    func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply

    /// The outcome the computer recorded for a mutation sent with
    /// `callTracked`, read from this phone's transport store by the effect id
    /// that call returned (`ManagementTrackedReply.effect`). Returns the reply
    /// as `call` would have for `method`, or throws what that call would have
    /// thrown: a recorded refusal, `FedFailure.mutationNotSent` when the call
    /// provably never reached the computer, or
    /// `FedFailure.indeterminateMutation`. A lookup that can't return the
    /// outcome throws a `FedSettledOutcomeError` (`SettledMutation` says
    /// which of its cases are final). Waits at most `timeout` for the mutation to
    /// settle. Never sends the mutation again.
    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data
}

enum UploadWriteInterruption: LocalizedError, Sendable {
    case fencedLocally, ownEffectUnknown

    var errorDescription: String? { String(describing: FedFailure.indeterminateMutation) }
}

/// What `ManagementClient.callTracked` returns.
struct ManagementTrackedReply: Sendable {
    /// The reply, exactly as `call` returns it.
    let body: Data
    /// The mutation's effect id as saved text (`FedEffectID.persistentString`),
    /// or nil when the transport gave it none.
    let effect: String?
}

/// A caller's last-write check refused a request before any frame was written.
struct ManagementDispatchVeto: Error {}

/// What `ManagementClient.callTracked` throws: the error `call` would have
/// thrown, and the mutation's effect id when it was given one. Without an id
/// there is nothing to read back later.
struct ManagementTrackedCallError: Error {
    let effect: String?
    let underlying: any Error

    /// The effect id to read a lost reply back by, or nil when there is
    /// nothing to read back: the transport gave the call no id, or the
    /// computer's refusal came back carrying its code, which is the answer
    /// itself rather than a lost one.
    var lostReplyEffect: String? {
        underlying.managementCode == nil ? effect : nil
    }
}

/// What the transport recorded for a mutation whose reply was lost, read by
/// the effect id `callTracked` gave it (`ManagementClient.settledMutation`).
enum SettledMutation {
    /// The computer's reply, exactly as `call` would have returned it.
    case reply(Data)
    /// The computer refused the call. The error carries the refusal's code.
    case refused(any Error)
    /// The call provably never reached the computer, so sending it again
    /// can't repeat it.
    case notSent(any Error)
    /// Reconciliation settled the call as possibly delivered, or the
    /// transport can no longer say what became of a call it settled: it
    /// removed the outcome (`unknownEffect`), or didn't keep a result too
    /// large to store (`resultNotRetained`). Each is final: nothing remains
    /// in flight, so from then on the computer's own record says whether the
    /// call landed.
    case indeterminate(any Error)
    /// Not known yet: the lookup timed out before the transport settled the
    /// call, the transport's store was closed, or the lookup failed some
    /// other way. Asking again later may settle it.
    case unknown(any Error)

    /// How long a lost mutation's outcome is waited for in the transport
    /// store on each lookup.
    static let lookupTimeout: Duration = .seconds(20)

    /// Sorts the error a settled-outcome lookup threw. Reconciliation's own
    /// verdicts (not sent, possibly delivered), a recorded refusal, and a
    /// lookup that can never answer differently (`unknownEffect`,
    /// `resultNotRetained`) are final. Only a lookup that timed out or found
    /// the store closed, or an error this can't sort, leaves the outcome
    /// unknown. Every `mutationNotSent` code counts as not sent.
    init(failure error: any Error) {
        if error.storeBusyRetryDelay != nil {
            self = .notSent(error)
            return
        }
        // A retained response with a malformed body is final. Another lookup
        // will read the same bytes; only the affected record can settle it.
        if (error as? ManagementCallError)?.malformedReply == true {
            self = .indeterminate(error)
            return
        }
        if let lookup = error as? FedSettledOutcomeError {
            switch lookup {
            case .unknownEffect, .resultNotRetained: self = .indeterminate(error)
            case .storeClosed, .timedOut: self = .unknown(error)
            @unknown default: self = .unknown(error)
            }
            return
        }
        switch error as? FedFailure {
        case .mutationNotSent?:
            self = .notSent(error)
        case .indeterminateMutation?:
            self = .indeterminate(error)
        default:
            self = error.managementCode != nil ? .refused(error) : .unknown(error)
        }
    }
}

extension ManagementClient {
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?) async throws -> Data {
        try await uploadCall(method: method, params: params, payload: payload, dispatchAllowed: nil)
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        throw UndispatchedCallError(ManagementCallError(message: "Project uploads are unavailable."))
    }

    func uploadPayloadLimit() async throws -> Int {
        throw UndispatchedCallError(ManagementCallError(message: "Project uploads are unavailable."))
    }
    /// The transport's recorded outcome of a mutation sent with `callTracked`
    /// whose reply was lost, sorted (`SettledMutation`). Sends nothing.
    func settledMutation(
        effect: String, method: String, timeout: Duration = SettledMutation.lookupTimeout
    ) async -> SettledMutation {
        do {
            return .reply(try await settledOutcome(ofEffect: effect, method: method, timeout: timeout))
        } catch {
            return SettledMutation(failure: error)
        }
    }
}

extension ManagementClient {
    /// A client without a computer's list of operations can't say.
    func listsOperation(_ method: String) async -> Bool? { nil }

    func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        return try await callTracked(method: method, params: params)
    }

    /// Clients without a transport store (fixtures, doubles) send the call
    /// untracked: there is no effect id, so nothing can be read back.
    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: nil)
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    /// Clients without a transport store keep no outcomes.
    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        throw FedSettledOutcomeError.unknownEffect
    }
}

extension ManagementClient {
    /// Clients without framed calls (fixtures, doubles) take no raw bytes.
    func payloadLimit(for method: String) async throws -> Int? { nil }

    func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data {
        throw UndispatchedCallError(ManagementCallError(message: "\(method): raw bytes are unavailable."))
    }

    /// Clients with no catalog (fixtures, doubles) serve everything they
    /// implement.
    func isOperationAvailable(_ method: String) async -> Bool { true }

    func hasQuantumSafeLink() async -> Bool { false }

    /// Clients without live subscriptions (fixtures, doubles) refuse every
    /// watch, so whatever reads through them keeps polling.
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
    }

    var computerID: String? { nil }

    var ownProofReading: OwnProofAnswer.Reading? { nil }

    var vaultMemberID: String? { SecretVaultMembers.memberID(computerID: computerID) }
}

// MARK: - Typed ask operations

private struct AskClarificationReply: Decodable {
    let thread: [AskThreadEntry]
}

/// How one ask attachment is addressed on the wire.
///
/// Two shapes share the `attachments` key: an inline attachment is addressed by
/// its ordinal, which is also the join key thread entries use, while a CAS
/// artifact pointer is addressed by its id. They are deliberately NOT unified
/// into one ordinal — minting an index for a pointer would put it in the space
/// `attachmentIndexes` joins against, so a pointer and a later inline attachment
/// could both claim 0 and a thread entry would resolve to the wrong evidence.
enum AskAttachmentRef: Hashable, Sendable {
    case inline(Int)
    case artifact(String)

    /// Nil when the producer sent neither identity: the row is still rendered,
    /// but there is nothing to fetch and the UI says so rather than guessing.
    init?(_ attachment: AskAttachment) {
        if let index = attachment.index { self = .inline(index) }
        else if let artifactID = attachment.artifactID, !artifactID.isEmpty {
            self = .artifact(artifactID)
        } else { return nil }
    }

    /// The parameters that fetch this attachment's bytes.
    var params: [String: any Sendable] {
        switch self {
        case let .inline(index): return ["index": index]
        case let .artifact(artifactID): return ["artifactID": artifactID]
        }
    }
}

/// One ask row this build could not read.
///
/// Kept as a value rather than dropped, because an ask that vanishes silently is
/// worse than one that says it is unreadable: the reader has no way to learn that
/// something is waiting on them. The identity is salvaged from the raw row when it
/// carries one, so the row can name WHICH ask and a person can go find it.
struct UnreadableAskRow: Equatable, Sendable, Identifiable {
    let requestID: String?
    /// The asking session, when the row carried it.
    ///
    /// Salvaged so the notice can appear under the alfonso the ask belongs to,
    /// where the reader is already looking, rather than as a fleet-level count
    /// they must go hunting from. A failure is usually in one nested field, so
    /// the identifying ones are typically intact.
    let askerSessionID: String?
    /// The lead agent a worker's ask names, when the row carried it, so the
    /// notice appears under that agent, where a readable worker ask would.
    var headAgentID: String? = nil
    /// The ask's own words, when present: enough to recognise what is waiting.
    let question: String?
    /// The decode failure, kept for diagnosis. The reader is only told that
    /// the ask can't be read here.
    let reason: String
    var id: String { requestID ?? reason }
}

/// A pending-ask read: the rows this build understood, and the ones it did not.
///
/// The two travel together because a caller deciding what to show needs both in
/// the same breath — rendering the readable rows while staying silent about the
/// rest is the failure this type exists to prevent.
// AskRequest is not Sendable. The background decoder transfers a fresh page
// to its caller rather than sharing its rows across actors.
struct AskListPage: Equatable {
    var asks: [AskRequest]
    var unreadable: [UnreadableAskRow]

    /// The nonisolated async boundary keeps row decoding off the UI actor.
    /// No reference to the freshly decoded rows stays on the decoding executor.
    nonisolated static func decodeOffMain(
        reply data: Data, willDecode: (@Sendable () -> Void)? = nil
    ) async throws -> sending AskListPage {
        willDecode?()
        return try decode(reply: data)
    }

    /// The page an `ask.list_pending_for_user` reply carries, from the reply's
    /// bytes. `ManagementClient.pendingAsks()` decodes through this, and so does
    /// `AskListViewModel` when it reads several computers at once, so every
    /// computer's list is decoded by the same rules.
    ///
    /// Decoded ROW BY ROW rather than as one array. A producer may add a field,
    /// spell one differently, or serve a shape an older build never modelled;
    /// when the whole array is decoded at once, any one of those costs the
    /// reader every ask with nothing on screen to say why. One unreadable row
    /// now costs exactly that row, and the row is still reported.
    static func decode(reply data: Data) throws -> AskListPage {
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        // Replies wrap the rows in a keyed object (`{"asks": [...]}`); an older
        // reply shape is the bare array. Both are accepted.
        let rows: Any = (raw as? [String: Any]).flatMap { $0["asks"] } ?? raw
        // A reply that is not an array at all still throws: that is the
        // transport or the operation being wrong, not one row, and pretending
        // it is an empty list would hide a broken read behind "no asks".
        guard let rows = rows as? [Any] else {
            throw ManagementCallError(message: "ask list reply was not an array")
        }
        let decoder = JSONDecoder()
        var asks: [AskRequest] = []
        var unreadable: [UnreadableAskRow] = []
        for row in rows {
            do {
                let data = try JSONSerialization.data(withJSONObject: row)
                asks.append(try decoder.decode(AskRequest.self, from: data))
            } catch {
                unreadable.append(salvagedRow(from: row, reason: error.reasonSentence))
            }
        }
        return AskListPage(asks: asks, unreadable: unreadable)
    }

    /// What can still be read off a row the model refused.
    ///
    /// Reads the raw object directly rather than through a model, since the
    /// reason this row is here is that the model refused it. Each key is
    /// accepted in several spellings (`requestID`, `requestId`, `request_id`):
    /// `FedManagementClient` converts live reply keys to camelCase, but a row
    /// that reaches this decoder without that conversion keeps its original
    /// spelling, and a salvage that missed it would lose the very row it
    /// exists to report.
    private static func salvagedRow(from row: Any, reason: String) -> UnreadableAskRow {
        let object = row as? [String: Any]
        func text(_ keys: [String]) -> String? {
            guard let object else { return nil }
            for key in keys {
                if let value = object[key] as? String, !value.isEmpty { return value }
            }
            return nil
        }
        return UnreadableAskRow(
            requestID: text(["requestID", "requestId", "request_id"]),
            askerSessionID: text(["askerSessionID", "askerSessionId", "asker_session_id"]),
            headAgentID: text(["headAgentId", "headAgentID", "head_agent_id"]),
            question: text(["question"]),
            reason: reason)
    }
}

/// Parts of an ask that a computer sends only if the app names them in its request. An older computer doesn't know the
/// name, passes over it and answers without that part.
enum AskReadFeatures {
    /// The computer's name for each change that a proposed Fonso comes with.
    static let hireChangeTitles = "hire-change-titles"
    /// Lets the person read a question that a Fonso asked another Fonso, which
    /// the reply then names as its `recipient` (`AskRecipient`). Without it, or
    /// on an older computer, such a question reads as if there were none.
    static let withRecipient = "with_recipient"
    /// For the list and its watch.
    static var params: [String: any Sendable] { ["clientFeatures": [hireChangeTitles]] }
    /// For one question.
    static func params(requestID: String) -> [String: any Sendable] {
        params.merging(["requestID": requestID, withRecipient: true]) { $1 }
    }
}

/// The ask operations of the Asks surface, expressed over the raw call seam.
/// Mirrors the macOS AskViewModel worker: list → detail → answer → refresh.
extension ManagementClient {
    /// Fleet-wide pending asks. Intentionally unfiltered by recipient or session,
    /// matching the reference client. Decoded row by row (`AskListPage.decode`).
    func pendingAsks() async throws -> AskListPage {
        try AskListPage.decode(reply: try await call(
            method: FedOperation.askListPendingForUser.rawValue, params: AskReadFeatures.params))
    }

    /// One ask by identity; nil when the server reports it gone. Whether it
    /// lies with another Fonso, only `askWithHireDecision` tells.
    func ask(requestID: String) async throws -> AskRequest? {
        let raw = try await callValue(
            method: FedOperation.askGet.rawValue, params: AskReadFeatures.params(requestID: requestID))
        if raw is NSNull { return nil }
        return try Self.decode(AskRequest.self, from: raw)
    }

    /// One ask with the parts of the reply that `AskRequest` has no fields for:
    /// a hire proposal, and the Fonso that it lies with.
    func askWithHireDecision(requestID: String) async throws -> HireDecisionRead? {
        let raw = try await callValue(method: FedOperation.askGet.rawValue, params: AskReadFeatures.params(requestID: requestID))
        if raw is NSNull { return nil }
        return try Self.decode(HireDecisionRead.self, from: raw)
    }

    /// Submits an answer and parses the documented reply shapes. Conflicts and
    /// cancellations surface as outcomes, not thrown errors.
    ///
    /// Sent as a tracked call: a failed call throws `ManagementTrackedCallError`,
    /// which carries the transport's effect id when the transport assigned
    /// one, so a lost reply can then be read later with `settledMutation` and
    /// `AskReplies.answerOutcome` instead of being guessed at or sent again.
    func persistAnswer(
        requestID: String, expectedRevision: Int, answer: String, photos: [MessageAttachment] = [], answeredAt: Int64? = nil,
        replyText: String? = nil,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> AskPersistAnswerOutcome {
        let references = try await AskPhotos.upload(photos, client: self)
        var params: [String: any Sendable] = [
            "requestID": requestID, "expectedRevision": expectedRevision, "answer": answer,
        ]
        if let answeredAt { params["answeredAt"] = answeredAt }
        if let replyText { params["reply"] = replyText }
        if !references.isEmpty { params["attachments"] = references.map(\.params) }
        let reply = try await callAskChange(
            method: FedOperation.askPersistAnswer.rawValue,
            params: params, sleep: sleep)
        try AskPhotos.checkReply(reply.body, hasPhotos: !photos.isEmpty)
        return try AskReplies.answerOutcome(reply.body)
    }

    /// Answers the current round of a form ask: one value per question, keyed
    /// by question id, with `expectedRevision`, the revision of the form the
    /// person saw. Sent as a tracked call, as `persistAnswer` is, and its
    /// reply read by `AskReplies.formOutcome`.
    func persistFormAnswers(
        requestID: String, expectedRevision: Int, answers: [String: AskFormAnswerValue],
        photos: [MessageAttachment] = [],
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> AskPersistAnswerOutcome {
        let references = try await AskPhotos.upload(photos, client: self)
        var params: [String: any Sendable] = [
            "requestID": requestID,
            "answers": answers.mapValues(\.param),
            "expectedRevision": expectedRevision,
        ]
        if !references.isEmpty { params["attachments"] = references.map(\.params) }
        let reply = try await callAskChange(
            method: FedOperation.askPersistAnswer.rawValue,
            params: params, sleep: sleep)
        try AskPhotos.checkReply(reply.body, hasPhotos: !photos.isEmpty)
        return try AskReplies.formOutcome(reply.body)
    }

    /// Fetches the bytes for one evidence attachment after the reader explicitly
    /// opens it. Digests stay on the polled list path; only this detail action
    /// carries the attachment payload.
    ///
    /// The artifact arm is a ranged read: one call returns at most one page
    /// and names where the next begins. `offset` asks for that next page; the
    /// inline arm has no pages and ignores it, so it is only sent when non-zero.
    func askAttachmentContent(
        requestID: String, ref: AskAttachmentRef, offset: Int = 0
    ) async throws -> AskAttachmentPayload {
        var params: [String: any Sendable] = ["requestID": requestID, AskReadFeatures.withRecipient: true]
        params.merge(ref.params) { _, new in new }
        if offset > 0 { params["offset"] = offset }
        let raw = try await callValue(
            method: FedOperation.askAttachmentContent.rawValue, params: params)
        return try Self.decode(AskAttachmentPayload.self, from: raw)
    }

    /// Appends a reader question to an ask's clarification thread without
    /// answering or resolving the ask. The daemon returns the complete ordered
    /// thread, so callers can update their displayed copy without an extra read.
    func requestAskClarification(
        requestID: String,
        requestText: String,
        atMs: Int64? = nil,
        photos: [MessageAttachment] = [],
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> [AskThreadEntry] {
        let references = try await AskPhotos.upload(photos, client: self)
        var params: [String: any Sendable] = [
            "requestID": requestID,
            "requestText": requestText,
        ]
        if let atMs { params["atMs"] = atMs }
        if !references.isEmpty { params["attachments"] = references.map(\.params) }
        let reply = try await callAskChange(
            method: FedOperation.askRequestClarification.rawValue, params: params, sleep: sleep)
        try AskPhotos.checkReply(reply.body, hasPhotos: !photos.isEmpty)
        return try AskReplies.clarification(reply.body)
    }

    /// Dismisses a pending ask without answering it.
    ///
    /// Uses the resolve op rather than the blunt cancel: this one refuses when
    /// the ask was already answered and is scoped to the agent that asked, so a
    /// dismissal cannot erase an answer someone gave in the meantime or reach
    /// an ask belonging to a different session.
    ///
    /// `askerSessionID` is required by the daemon and is the ask's own field:
    /// passing the wrong one reads as not-found rather than dismissing the
    /// wrong record.
    ///
    /// Sent as a tracked call, as `persistAnswer` is, and its reply read by
    /// `AskReplies.dismissOutcome`.
    ///
    /// `expectedRevision` is the revision of the question the person saw (1
    /// for a question with no `revision`). The computer dismisses only that
    /// revision: if the agent changed the question since, nothing is
    /// dismissed and the reply carries the current question, thrown as
    /// `AskRevised`. A computer that doesn't offer the checked operation
    /// refuses it, and the phone then disables Dismiss rather than falling back
    /// to the unchecked one.
    func dismissAsk(requestID: String, askerSessionID: String, expectedRevision: Int,
                    sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws -> AskDismissOutcome {
        let reply = try await callAskChange(
            method: FedOperation.askResolveUserAskChecked.rawValue,
            params: [
                "requestID": requestID,
                "askerSessionID": askerSessionID,
                "resolution": "dismissed from the phone",
                "expectedRevision": expectedRevision,
            ], sleep: sleep)
        return try AskReplies.dismissOutcome(reply.body)
    }

    func changeAskParking(requestID: String, change: AskParkingChange,
                          sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws -> AskParkingReply {
        var params = change.params
        params["id"] = requestID
        let reply = try await callAskChange(method: FedOperation.askKeepForLater.rawValue, params: params, sleep: sleep)
        return try AskReplies.parking(reply.body, requestID: requestID)
    }
}

/// Reads the replies of ask mutations. Used both for a reply that
/// came back and for one the transport recorded after the connection lost it
/// (`ManagementClient.settledMutation`), so the two are read by the same rules.
enum AskReplies {
    static func parking(_ data: Data, requestID: String) throws -> AskParkingReply {
        let reply = try JSONDecoder().decode(AskParkingReply.self, from: data)
        guard reply.id == requestID else { throw ManagementCallError(message: "Ask parking reply named another ask") }
        return reply
    }

    static func clarification(_ data: Data) throws -> [AskThreadEntry] {
        try JSONDecoder().decode(AskClarificationReply.self, from: data).thread
    }

    /// Reads an `ask.persist_answer` reply to a one-question answer. A refusal
    /// because the chosen option was removed is thrown as
    /// `AskOptionRemovedError`.
    static func answerOutcome(_ data: Data) throws -> AskPersistAnswerOutcome {
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        try checkRevision(raw)
        if let reply = raw as? [String: Any], reply["ok"] as? Bool == false,
           reply["code"] as? String == "has_reports" {
            throw ManagementCallError(message: "The Fonso wasn't retired.", code: "has_reports",
                detail: ManagementCallError.decodeDetail(reply["detail"]))
        }
        if let reply = raw as? [String: Any],
           reply["ok"] as? Bool == false,
           reply["code"] as? String == "option_removed",
           let request = reply["request"] {
            let data = try JSONSerialization.data(withJSONObject: request)
            _ = try JSONDecoder().decode(AskRequest.self, from: data)
            throw AskOptionRemovedError(requestData: data)
        }
        return try AskPersistAnswerReplyParser.parse(raw)
    }

    /// Reads an `ask.persist_answer` reply to a form's answers. A refusal
    /// naming the answers prefrontal won't take is thrown as
    /// `AskFormAnswersRefused`, and a form that changed since it was read as
    /// `AskRevised`. Every other reply parses like a one-question answer.
    static func formOutcome(_ data: Data) throws -> AskPersistAnswerOutcome {
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        try checkRevision(raw)
        if let reply = raw as? [String: Any], reply["ok"] as? Bool == false,
           reply["code"] as? String == "invalid_answers" {
            throw AskFormAnswersRefused(reply: reply)
        }
        return try AskPersistAnswerReplyParser.parse(raw)
    }

    /// Older computers use `conflict` for revisions as well as recorded answers.
    /// Only a still-open record means the question changed, never its error text.
    private static func checkRevision(_ raw: Any, codes: Set<String> = ["ask_revised", "conflict"]) throws {
        guard let reply = raw as? [String: Any], reply["ok"] as? Bool == false,
              let code = reply["code"] as? String, codes.contains(code),
              let request = reply["request"] else { return }
        let data = try JSONSerialization.data(withJSONObject: request)
        let record = try JSONDecoder().decode(AskRequest.self, from: data)
        if record.isPending { throw AskRevised(requestData: data) }
    }

    /// Reads an `ask.resolve_user_ask_checked` reply (`AskDismissReplyParser`).
    /// A refusal because the question changed since it was shown is thrown as
    /// `AskRevised`; the checked operation names that only `ask_revised`.
    static func dismissOutcome(_ data: Data) throws -> AskDismissOutcome {
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        try checkRevision(raw, codes: ["ask_revised"])
        return AskDismissReplyParser.parse(raw)
    }
}

extension ManagementClient {
    /// Sends one attempt of a message to an agent's session, the same place a
    /// message typed at the desktop goes.
    ///
    /// The request carries the session, the text, the message id and any
    /// attachments. It carries nothing about the sender: the computer knows
    /// the sender from the connection.
    ///
    /// Attachments are uploaded first, each over several calls, because one
    /// call can't carry an image; the message then names the uploads. If an
    /// upload fails, nothing is sent, so the text never arrives without its
    /// photo.
    ///
    /// The computer's reply is read rather than assumed: a refusal comes back
    /// as a call that succeeded.
    ///
    /// `clientMessageID` is the same on every attempt to send this message. A
    /// computer that keeps message ids answers a repeated attempt with its
    /// first receipt and doesn't deliver the message again; its receipts have
    /// a `duplicate` field. Whether this receipt has it is recorded for the
    /// conversation in `dedupeEvidence`, which the outbox reads to decide
    /// whether it may resend a message whose connection dropped.
    func enqueueUserMessage(
        session: String, text: String, attachments: [MessageAttachment] = [],
        clientMessageID: String? = nil,
        photoStore: SentPhotoStore = .shared,
        dedupeEvidence: MessageDedupeEvidence = .shared,
        route: SessionRoute = .occipital,
        harness: String? = nil
    ) async throws -> EnqueueMessageOutcome {
        guard readsOccipitalTranscript, let harness, !harness.isEmpty else {
            throw UndispatchedCallError(SessionRoutePending())
        }
        if !attachments.isEmpty {
            return try await PromptUploadSend(client: self, photoStore: photoStore, dedupeEvidence: dedupeEvidence)
                .send(session: session, harness: harness, text: text, attachments: attachments,
                      messageID: clientMessageID ?? UUID().uuidString)
        }
        var params: [String: any Sendable] = ["session": session, "harness": harness, "text": text, "mode": "steer"]
        if let clientMessageID { params["clientMessageId"] = clientMessageID }
        let raw: Any
        do {
            raw = try await callValue(method: FedOperation.sessionEnqueueUserMessage.rawValue, params: params)
        } catch where error.managementCode == "provider_unavailable" {
            // Enqueue refuses this before handing the message to the runner.
            // Let the outbox retry at its usual cadence with the same id.
            return .notSent
        }
        let outcome = EnqueueMessageOutcome(reply: raw)
        if clientMessageID != nil, outcome == .delivered {
            await dedupeEvidence.note(
                receiptShowsRepeats: MessageDedupeEvidence.showsRepeats(raw), session: session,
                computer: computerID, route: route)
        }
        return outcome
    }

    // MARK: Decoding helpers

    /// Parses the JSON result bytes back into a value tree on the caller's side
    /// of the concurrency boundary. `.fragmentsAllowed` because `ask.get` can
    /// legitimately return a bare `null`.
    private func callValue(method: String, params: [String: any Sendable]) async throws -> Any {
        let data = try await call(method: method, params: params)
        return try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }

    /// A reply as a keyed object, for callers reading named fields rather than
    /// decoding a model.
    ///
    /// A reply that is not an object yields an empty one rather than throwing: an
    /// operation whose result is an acknowledgement can legitimately return nothing
    /// addressable, and each caller states which fields it actually requires.
    func callJSON(method: String, params: [String: any Sendable]) async throws -> [String: Any] {
        let data = try await call(method: method, params: params)
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        return (raw as? [String: Any]) ?? [:]
    }

    private static func decode<T: Decodable>(_ type: T.Type, from any: Any) throws -> T {
        guard JSONSerialization.isValidJSONObject(any) || any is [Any] else {
            throw ManagementCallError(message: "reply was not decodable JSON")
        }
        let data = try JSONSerialization.data(withJSONObject: any)
        return try JSONDecoder().decode(T.self, from: data)
    }
}



/// The server refused an answer because its option was removed. Unlike a
/// transport failure, this means the ask is still open. Store the reply's
/// current request as bytes so the error can cross concurrency boundaries.
struct AskOptionRemovedError: LocalizedError {
    let requestData: Data
    var errorDescription: String? {
        "The Fonso changed this question. Pick from the current options."
    }
}
