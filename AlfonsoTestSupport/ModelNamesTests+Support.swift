import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The model-name samples, copied byte for byte from the occipital repository
/// at tag `phone-reader-model-names-v1` (annotated tag object
/// `e0d7e3c1d5652602e8a79d6a6b1f5464eeed1b65`), which names commit
/// `f67814a0fffd50036f133b278c5264f139143c1b`
/// (`crates/occipital-app-reader/test-vectors/phone-reader-model-names-v1`).
///
/// Each `.json` file is the whole response body and each `.request.json` file
/// is the request's `{method, params}`, as Occipital's app reader served them.
/// The folder is read from its source path and is not bundled into the test
/// target (`project.yml` excludes it): its README and SHA256SUMS names would
/// collide with other sample folders' in the flat bundle.
enum ModelNameSamples {
    /// The digest of `SHA256SUMS` itself, so a file added to the folder and to
    /// the sums together is still caught.
    static let expectedSumsDigest = "aace1763f976f2ddc20dfb03c69c7466365d9ad8f834867cee32293d6e131b97"

    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-model-names-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// An answer as the transport seam hands it over: the `result` value of a
    /// management call, already unwrapped, which is what a client returns.
    static func served(_ models: String) -> Data { Data(models.utf8) }

    /// The answer a call through the fed client returns for a sample reply.
    /// Each sample file is the whole response body, `{result: {models: …}}`, so
    /// the transport's own reply decoding unwraps it exactly as it would a
    /// live answer.
    static func reply(_ name: String) throws -> Data {
        try FedManagementClient.decodeReply(
            body: data(name + ".json"), method: FedOperation.displayModelNames.rawValue)
    }

    /// The refusal a call throws for a sample error body: the computer's code,
    /// message and detail, as the transport carries a module refusal.
    static func refusal(_ name: String) throws -> any Error {
        do {
            _ = try FedManagementClient.decodeReply(body: data(name + ".json"), method: FedOperation.displayModelNames.rawValue)
        } catch { return error }
        throw ManagementCallError(message: "sample was not refused", code: "sample_not_refused")
    }

    /// The ids a sample request asks for.
    static func requestedIDs(_ name: String) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: data(name + ".request.json")) as? [String: Any]
        let params = try #require(object?["params"] as? [String: Any])
        return try #require(params["ids"] as? [String])
    }
}

/// A management client that answers `display.model_names` from scripts and
/// records every call as the bytes it would put on the wire.
final class ModelNamesFakeClient: ManagementClient, @unchecked Sendable {
    struct Call {
        let method: String
        let ids: [String]
        /// The whole request, encoded exactly as the transport frames it.
        let bytes: Data
    }

    enum Answer {
        case reply(Data)
        case refusal(any Error)
    }

    private let lock = NSLock()
    private var scripts: [Answer] = []
    private var recipes: [@Sendable () throws -> Answer] = []
    private var recorded: [Call] = []
    private var available = true

    func script(_ answers: [Answer]) { lock.withLock { scripts = answers } }
    func answer(_ answer: Answer) { script([answer]) }
    /// Replaces every scripted answer with one body, built when the call is
    /// made. The test writes it, so a body it writes with `served` is the body
    /// the call carries.
    func answering(_ recipe: @escaping @Sendable () throws -> Answer) {
        lock.withLock { scripts = []; recipes = [recipe] }
    }
    func unoffer() { lock.withLock { available = false } }
    func offer() { lock.withLock { available = true } }


    var calls: [Call] { lock.withLock { recorded } }
    var readCount: Int { calls.count }

    func isOperationAvailable(_ method: String) async -> Bool {
        lock.withLock { available }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let wire = try FedManagementClient.wireParams(
            params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method)
        let bytes = Data("{\"method\":\"\(method)\",\"params\":".utf8) + (try wire.jsonData()) + Data("}".utf8)
        let answer: Answer? = try lock.withLock {
            recorded.append(Call(method: method, ids: (params["ids"] as? [String]) ?? [], bytes: bytes))
            if !recipes.isEmpty { return try recipes.removeFirst()() }
            guard !scripts.isEmpty else { return nil }
            return scripts.removeFirst()
        }
        switch answer {
        case let .reply(data)?: return data
        case let .refusal(error)?: throw error
        case nil: throw ManagementCallError(message: "\(method) is not scripted", code: "not_scripted")
        }
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        throw UndispatchedCallError(ManagementCallError(message: "no uploads"))
    }
    func uploadPayloadLimit() async throws -> Int { 0 }
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)
    }
    let computerID: String?
    init(computerID: String = "computer-a") { self.computerID = computerID }
}
