import Foundation
import SubcFed

/// A management-surface call failure the UI can present. Wraps transport and
/// decode errors uniformly so views don't branch on transport internals.
package struct ManagementCallError: LocalizedError {
    package let message: String
    /// Whether retrying this call could ever produce a different answer.
    ///
    /// A refusal the daemon will repeat identically — this device is not granted
    /// the operation, or is not a member of the room — is not a transient
    /// failure, and a poll loop that cannot tell the two apart retries the
    /// hopeless case forever. Defaults to retryable so an unclassified failure
    /// keeps today's behaviour rather than silently giving up.
    package var isPermanent: Bool = false
    /// The daemon's own error code, when the reply carried one.
    ///
    /// Kept as a value rather than folded into `message`, because a caller deciding
    /// what to DO needs to compare an identifier while the message is presentation
    /// the producer may reword. A caller that matches rendered text stops matching
    /// silently when the wording changes, which is worse than a compile error.
    package var code: String?
    /// Whether the evaluated session supports transcript claims and delta reads.
    package var routeHint: ManagementRouteHint? = nil
    package var attachmentCounts: AttachmentCountRefusal? = nil
    package var detail: FedJSONValue? = nil
    package var moduleSource: ManagementModuleSource? = nil
    package var malformedReply = false
    /// Whether the computer refused because somebody is putting a backup back on it. That can take hours, and then it answers again.
    package var computerIsComingBack = false
    package var errorDescription: String? { message }

    package static func decodeDetail(_ object: Any?) -> FedJSONValue? {
        guard let object,
              let data = try? JSONSerialization.data(withJSONObject: object, options: .fragmentsAllowed) else { return nil }
        return try? JSONDecoder().decode(FedJSONValue.self, from: data)
    }

    package init(message: String, isPermanent: Bool = false, code: String? = nil, routeHint: ManagementRouteHint? = nil, attachmentCounts: AttachmentCountRefusal? = nil, detail: FedJSONValue? = nil, moduleSource: ManagementModuleSource? = nil, malformedReply: Bool = false, computerIsComingBack: Bool = false) {
        self.message = message
        self.isPermanent = isPermanent
        self.code = code
        self.routeHint = routeHint
        self.attachmentCounts = attachmentCounts
        self.detail = detail
        self.moduleSource = moduleSource
        self.malformedReply = malformedReply
        self.computerIsComingBack = computerIsComingBack
    }
}

/// A service's route hint is not a route proof. Only a fresh directory lookup
/// can authorize dispatch through a different service.
package enum ManagementRouteHint: Sendable, Equatable {
    case runner(String?)

    package static func decode(_ raw: Any?) -> ManagementRouteHint? {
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
package struct UndispatchedCallError: LocalizedError {
    package let underlying: Error

    /// Wraps once: a failure already known to be undispatched is not nested again.
    package init(_ error: Error) {
        underlying = (error as? UndispatchedCallError)?.underlying ?? error
    }

    package var errorDescription: String? { underlying.reasonSentence }
    /// The daemon's code, when the wrapped error carried one.
    package var code: String? { (underlying as? ManagementCallError)?.code }
}

/// A computer's refusal that a part of the app keeps as an error of its own,
/// with the code and the route hint that came with it.
package protocol CodedRefusal: Error {
    var code: String { get }
    var routeHint: ManagementRouteHint? { get }
}

/// Derived from the call's route, not from fields the error reply supplied.
package struct ManagementModuleSource: Sendable, Equatable {
    package let moduleID: String
    package let prefrontalModuleID: String

    package var isPrefrontal: Bool { moduleID == prefrontalModuleID }

    package func attributing(_ error: any Error) -> any Error {
        if var call = error as? ManagementCallError, call.code != nil {
            call.moduleSource = self
            return call
        }
        guard let failure = error as? FedFailure, case .moduleError = failure else { return error }
        return SourcedFedModuleError(failure: failure, source: self)
    }

    package init(moduleID: String, prefrontalModuleID: String) {
        self.moduleID = moduleID
        self.prefrontalModuleID = prefrontalModuleID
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
    package var managementModuleSource: ManagementModuleSource? {
        let error = unwrappingUndispatched
        if let call = error as? ManagementCallError { return call.moduleSource }
        if let watch = error as? ManagementWatchEnd { return watch.moduleSource }
        return (error as? SourcedFedModuleError)?.source
    }

    package var managementFedFailure: FedFailure? {
        (self as? SourcedFedModuleError)?.failure ?? self as? FedFailure
    }

    package var attachmentCountRefusal: AttachmentCountRefusal? {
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

    package var managementRouteHint: ManagementRouteHint? {
        if let refused = unwrappingUndispatched as? any CodedRefusal { return refused.routeHint }
        if let call = unwrappingUndispatched as? ManagementCallError { return call.routeHint }
        guard case .object(let detail)? = managementDetail, let runner = detail["runner"] else { return nil }
        switch runner {
        case .null: return .runner(nil)
        case .string(let runner): return .runner(runner)
        default: return nil
        }
    }
    /// Module refusals retain their code across both management and Fed seams.
    package var managementCode: String? {
        let error = unwrappingUndispatched
        if let refused = error as? any CodedRefusal { return refused.code }
        if let call = error as? ManagementCallError { return call.code }
        if case let .moduleError(code, _, _, _) = error.managementFedFailure { return code }
        return nil
    }
    /// A module refusal's structured detail, such as when an account was last
    /// reset, when the computer sent one.
    package var managementDetail: FedJSONValue? {
        if let call = unwrappingUndispatched as? ManagementCallError { return call.detail }
        if case let .moduleError(_, _, _, detail) = unwrappingUndispatched.managementFedFailure { return detail }
        return nil
    }
    /// Whether the call provably never ran: it failed before it left the
    /// phone, or the computer settled it as not sent. Sending it again can't
    /// repeat it.
    package var provedNotSent: Bool {
        if storeBusyRetryDelay != nil { return true }
        if self is UndispatchedCallError { return true }
        if case .mutationNotSent? = unwrappingUndispatched as? FedFailure { return true }
        return false
    }
    /// The error a call actually failed with, looking through the marker that
    /// says it failed before being sent.
    package var unwrappingUndispatched: Error {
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
    package var reasonSentence: String {
        if let described = (self as? LocalizedError)?.errorDescription { return described }
        return String(describing: self)
    }

    /// Whether an operation ended only because its owning task was superseded.
    ///
    /// Swift concurrency and URLSession use different concrete values for the
    /// same control-flow event. Matching both values here keeps every status
    /// surface from independently turning routine cancellation into a failure.
    package var isCancellation: Bool {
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
    package static let permanentModuleCodes: Set<String> = ["unknown_member", "unauthorized", "forbidden"]

    /// Classifies a transport failure as permanently refused or worth retrying.
    ///
    /// Matches the failure's CASE rather than its rendered text: the description
    /// is presentation the SDK may reword without notice, and a classifier that
    /// reads prose stops matching silently when it changes.
    package static func isPermanentRefusal(_ error: Error) -> Bool {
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
package protocol ManagementClient: Sendable {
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

    /// Whether a module on this computer says that it can do something for which its operations have no name of their own, such as a smaller
    /// answer to a known request. False until the computer has said so, because an older module refuses what it doesn't know.
    func moduleProvides(_ capability: String, module: String) async -> Bool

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
    /// (`ComputerFingerprint.vaultMember(computerID:)`). Nil when the key isn't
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

package enum UploadWriteInterruption: LocalizedError, Sendable {
    case fencedLocally, ownEffectUnknown

    package var errorDescription: String? { String(describing: FedFailure.indeterminateMutation) }
}

/// What `ManagementClient.callTracked` returns.
package struct ManagementTrackedReply: Sendable {
    /// The reply, exactly as `call` returns it.
    package let body: Data
    /// The mutation's effect id as saved text (`FedEffectID.persistentString`),
    /// or nil when the transport gave it none.
    package let effect: String?

    package init(body: Data, effect: String?) {
        self.body = body
        self.effect = effect
    }
}

/// A caller's last-write check refused a request before any frame was written.
package struct ManagementDispatchVeto: Error {
    package init() {}
}

/// What `ManagementClient.callTracked` throws: the error `call` would have
/// thrown, and the mutation's effect id when it was given one. Without an id
/// there is nothing to read back later.
package struct ManagementTrackedCallError: Error {
    package let effect: String?
    package let underlying: any Error

    /// The effect id to read a lost reply back by, or nil when there is
    /// nothing to read back: the transport gave the call no id, or the
    /// computer's refusal came back carrying its code, which is the answer
    /// itself rather than a lost one.
    package var lostReplyEffect: String? {
        underlying.managementCode == nil ? effect : nil
    }

    package init(effect: String?, underlying: any Error) {
        self.effect = effect
        self.underlying = underlying
    }
}

/// What the transport recorded for a mutation whose reply was lost, read by
/// the effect id `callTracked` gave it (`ManagementClient.settledMutation`).
package enum SettledMutation {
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
    package static let lookupTimeout: Duration = .seconds(20)

    /// Sorts the error a settled-outcome lookup threw. Reconciliation's own
    /// verdicts (not sent, possibly delivered), a recorded refusal, and a
    /// lookup that can never answer differently (`unknownEffect`,
    /// `resultNotRetained`) are final. Only a lookup that timed out or found
    /// the store closed, or an error this can't sort, leaves the outcome
    /// unknown. Every `mutationNotSent` code counts as not sent.
    package init(failure error: any Error) {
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
    package func uploadCall(method: String, params: [String: any Sendable], payload: Data?) async throws -> Data {
        try await uploadCall(method: method, params: params, payload: payload, dispatchAllowed: nil)
    }

    package func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        throw UndispatchedCallError(ManagementCallError(message: "Project uploads are unavailable."))
    }

    package func uploadPayloadLimit() async throws -> Int {
        throw UndispatchedCallError(ManagementCallError(message: "Project uploads are unavailable."))
    }
    /// The transport's recorded outcome of a mutation sent with `callTracked`
    /// whose reply was lost, sorted (`SettledMutation`). Sends nothing.
    package func settledMutation(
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
    package func listsOperation(_ method: String) async -> Bool? { nil }

    package func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        return try await callTracked(method: method, params: params)
    }

    /// Clients without a transport store (fixtures, doubles) send the call
    /// untracked: there is no effect id, so nothing can be read back.
    package func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: nil)
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    /// Clients without a transport store keep no outcomes.
    package func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        throw FedSettledOutcomeError.unknownEffect
    }
}

extension ManagementClient {
    /// Clients without framed calls (fixtures, doubles) take no raw bytes.
    package func payloadLimit(for method: String) async throws -> Int? { nil }

    package func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data {
        throw UndispatchedCallError(ManagementCallError(message: "\(method): raw bytes are unavailable."))
    }

    /// Clients with no catalog (fixtures, doubles) serve everything they
    /// implement.
    package func isOperationAvailable(_ method: String) async -> Bool { true }

    package func moduleProvides(_ capability: String, module: String) async -> Bool { false }

    package func hasQuantumSafeLink() async -> Bool { false }

    /// Clients without live subscriptions (fixtures, doubles) refuse every
    /// watch, so whatever reads through them keeps polling.
    package func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
    }

    package var computerID: String? { nil }

    package var ownProofReading: OwnProofAnswer.Reading? { nil }

    package var vaultMemberID: String? { ComputerFingerprint.vaultMember(computerID: computerID) }
}

// MARK: - Replies as values

extension ManagementClient {
    /// Parses the JSON result bytes back into a value tree on the caller's side
    /// of the concurrency boundary. `.fragmentsAllowed` because `ask.get` can
    /// legitimately return a bare `null`.
    package func callValue(method: String, params: [String: any Sendable]) async throws -> Any {
        let data = try await call(method: method, params: params)
        return try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }

    /// A reply as a keyed object, for callers reading named fields rather than
    /// decoding a model.
    ///
    /// A reply that is not an object yields an empty one rather than throwing: an
    /// operation whose result is an acknowledgement can legitimately return nothing
    /// addressable, and each caller states which fields it actually requires.
    package func callJSON(method: String, params: [String: any Sendable]) async throws -> [String: Any] {
        let data = try await call(method: method, params: params)
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        return (raw as? [String: Any]) ?? [:]
    }

    /// A model out of a part of such a tree.
    package static func decodeValue<T: Decodable>(_ type: T.Type, from any: Any) throws -> T {
        guard JSONSerialization.isValidJSONObject(any) || any is [Any] else {
            throw ManagementCallError(message: "reply was not decodable JSON")
        }
        let data = try JSONSerialization.data(withJSONObject: any)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
