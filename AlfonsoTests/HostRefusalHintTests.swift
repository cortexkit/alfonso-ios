import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A call refused because a module on the computer could not answer yet is worded
/// for what it is — the computer starting up — rather than as an unreachable computer.
///
/// Driven by the relay's own vectors, decoded by the SDK's own accessor, so
/// the chain under test is the one a real refusal travels: host refusal, relay
/// body, SDK hint, app sentence. A hand-written body would test only this
/// file's idea of what the relay sends.
@MainActor
struct HostRefusalHintTests {

    /// Producer vectors copied byte-for-byte from callosum's tag
    /// `host-refusal-hint-vectors-v1.1`,
    /// `test-vectors/fed-wire/host-refusal-hint.jsonl` (fed-wire r6.4). The tag
    /// names the published revision this copy adopts; the digest proves the held
    /// copy was not edited here. A newer tag is adopted by copying its file and
    /// updating both values deliberately.
    static let sourceTag = "host-refusal-hint-vectors-v1.1"
    static let expectedSHA256 = "f41c9a2dc2f902021cbdc9b97de798f2e49ddd21844e6a7cb584bfa66a693f2e"

    struct Vector {
        let name: String
        /// Strings the relay must never let through to this device.
        let absent: [String]
        let body: Data
        let kind: String
    }

    static var heldURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("fed-host-refusal-hint-vectors.jsonl")
    }

    static func loadVectors() throws -> [Vector] {
        let data = try Data(contentsOf: heldURL)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSHA256 else {
            throw VectorError.digestMismatch(digest)
        }
        let text = try #require(String(data: data, encoding: .utf8))
        return try text.split(separator: "\n").compactMap { line -> Vector? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // The file opens with comment lines naming its provenance.
            guard !trimmed.isEmpty, !trimmed.hasPrefix("//") else { return nil }
            let object = try #require(
                JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any])
            let terminal = try #require(object["terminal"] as? [String: Any])
            let body = try JSONSerialization.data(withJSONObject: try #require(terminal["body"]))
            return Vector(
                name: try #require(object["name"] as? String),
                absent: object["absent"] as? [String] ?? [],
                body: body,
                kind: try #require(terminal["kind"] as? String))
        }
    }

    enum VectorError: Error {
        case digestMismatch(String)
    }

    /// The failure the SDK throws for this terminal frame, built the way its
    /// session engine builds it: code, message and hint read by the frame's own
    /// accessors.
    static func failure(for vector: Vector) -> FedFailure {
        let frame = FedFrame(
            type: "call_frame", fields: ["k": .string(vector.kind)], body: vector.body)
        return FedFailure.moduleError(
            code: frame.terminalCode ?? "unspecified",
            message: frame.terminalMessage,
            hostRefusal: frame.terminalHostRefusal)
    }

    @Test func theHeldVectorsAreTheProducersBytes() throws {
        let vectors = try Self.loadVectors()
        #expect(vectors.map(\.name) == [
            "warming_required_capability_unprovided",
            "warming_unknown_reason",
            "not_a_route_open_refusal",
            "restoring_from_a_backup",
        ], "the vector set changed shape; read the new file before adapting the expectations")
    }

    @Test func aHeldDependencyReadsAsTheMacStartingUp() throws {
        let vector = try #require(
            try Self.loadVectors().first { $0.name == "warming_required_capability_unprovided" })
        let reworded = try #require(
            FedManagementClient.hostRefusalError(Self.failure(for: vector)),
            "a module held while a dependency is missing must not read as an unreachable computer")

        #expect(reworded.message == "The computer is still starting up.")
        #expect(reworded.code == "fed_target_unavailable",
            "the code must travel unchanged so anything deciding on it still can")
        #expect(reworded.isPermanent == false,
            "a module that is starting will answer later; this must stay retryable")
        for secret in vector.absent {
            #expect(!reworded.message.contains(secret),
                "\(secret) is the computer's local detail and must never reach the reader")
        }
    }

    /// An unnamed reason still means the module is starting: the closed set
    /// hides WHY, not THAT, so the reader is still told the true thing.
    @Test func anUnknownReasonStillReadsAsStartingUp() throws {
        let vector = try #require(
            try Self.loadVectors().first { $0.name == "warming_unknown_reason" })
        let reworded = try #require(FedManagementClient.hostRefusalError(Self.failure(for: vector)))

        #expect(reworded.message == "The computer is still starting up.")
        for secret in vector.absent {
            #expect(!reworded.message.contains(secret))
        }
    }

    /// Bringing a computer back can take hours, so neither the page nor a waiting message calls it unreachable.
    @Test func aComputerThatIsBeingBroughtBackSaysSoAndKeepsTheMessage() throws {
        let vector = try #require(try Self.loadVectors().first { $0.name == "restoring_from_a_backup" })
        let failure = Self.failure(for: vector)
        #expect(FedManagementClient.hostRefusalError(failure)?.message == "The computer is being brought back from a backup.")
        let refused = try #require(FedManagementClient.hostRefusalError(failure, computerName: "Studio"))
        #expect(refused.message == "Studio is being brought back from a backup." && !refused.isPermanent)
        let problem = SendProblem.forError(refused, phoneIsOnline: true, at: Date(), computerName: "Studio")
        #expect(problem.kind == .waiting && problem.title == "Studio is being brought back")
        #expect(problem.explanation == "Your message goes out when that's done.")
        for local in vector.absent { #expect(!refused.message.contains(local)) }
    }

    /// Without a hint the refusal keeps the wording it has today, so nothing
    /// that was not a starting module can be mistaken for one.
    @Test func aRefusalWithoutAHintKeepsItsOwnWording() throws {
        let vector = try #require(
            try Self.loadVectors().first { $0.name == "not_a_route_open_refusal" })
        let failure = Self.failure(for: vector)

        guard case let .moduleError(code, _, hint, _) = failure else {
            Issue.record("the vector should decode as a module refusal, got \(failure)")
            return
        }
        #expect(code == "fed_target_unavailable")
        #expect(hint == nil)
        #expect(FedManagementClient.hostRefusalError(failure) == nil)
    }

    /// The rewording must sit on the live call path, not only exist.
    ///
    /// `call` is actor code that needs a connected session to exercise, so its
    /// wiring is fenced by reading the source: the management call's failures
    /// pass through the rewording before they leave the client.
    @Test func theCallPathRewordsHostRefusals() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift"), encoding: .utf8)
        // Every call, with or without an operator authorization, reaches the
        // wire through `callPrepared`.
        let start = try #require(source.range(of: "private func callPrepared("))
        // The function's own body: it ends at the first closing brace at the
        // type's member indent, so the fence neither stops short of a long
        // body nor reaches into the next member.
        let rest = source[start.upperBound...]
        let end = try #require(rest.range(of: "\n    }\n"), "callPrepared's closing brace")
        let body = rest[..<end.upperBound]
        let callSite = try #require(body.range(of: "client.callManagement("),
            "the management call moved; re-point this fence at it")
        let reword = try #require(body.range(of: "throw source.attributing(Self.hostRefusalError(error, computerName: computer.name) ?? error)"),
            "the management call's failures must pass through hostRefusalError")
        #expect(callSite.lowerBound < reword.lowerBound,
            "the rewording must catch the management call's failure, not something before it")
    }

    /// Only the passing states get their own sentence; the others, without a reason, are what
    /// "cannot reach the computer" already says.
    @Test func eachHostRefusalHasADeliberateWording() {
        #expect(FedManagementClient.hostRefusalSentence(
            FedHostRefusalHint(hostRefusal: .moduleWarming), computerName: "home-server")
            == "home-server is still starting up.")
        let expected: [FedHostRefusalHint.HostRefusal: String?] = [
            .moduleWarming: "The computer is still starting up.",
            .moduleReloading: "The computer is restarting a service.",
            .targetUnavailable: nil,
            .moduleTimeout: nil,
        ]
        for refusal in FedHostRefusalHint.HostRefusal.allCases {
            // A case this table does not list is a decision nobody made yet, and
            // a missing key must fail rather than read as "keeps the old wording".
            guard let wording = expected[refusal] else {
                Issue.record("\(refusal) has no stated wording; decide it rather than let it default")
                continue
            }
            let hint = FedHostRefusalHint(hostRefusal: refusal)
            #expect(FedManagementClient.hostRefusalSentence(hint) == wording)
        }
    }
}
