import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

struct ArtifactRangeVectorTests {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/artifact-range-v1")

    private static let digests = [
        "README.md": "6fb36b26c150b4584a3736622a037d6c33a8e996c45da5be85c7a7e7d81b4077",
        "SHA256SUMS": "bcba3ebc7d920c6a5f2b38bafbc9261e0f3f22bda7c0b9d5667b4c0e99a266e9",
        "end-range.bin": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "end-range.json": "6c6324fb2ee571ec20ceeeb75ffb8e2d89d1ce2c842226e5d2e0fa9805045b85",
        "full-range.bin": "fbbab289f7f94b25736c58be46a994c441fd02552cc6022352e3d86d2fab7c83",
        "full-range.json": "9d47015a4f3e0d9ca1e8313496c1f46fe9787a8494c7f85f1c9974cd40be0dee",
        "last-range.bin": "f4d285f47a1e4959a445ea6528e5df3efab041fa15aad94db1e2600b3f395518",
        "last-range.json": "1113dbd6410c43decddf1cd9ffc51cc05ad71a05c5a797683fd23cb94c0ac513",
        "range-too-large.json": "a9c4d1056d4c033630cf5f68d7044ed895215f41ae418b9a92d7199bfabb1392",
        "stat-sealed.json": "d22d6d8b18771ab64d93cdf8d74a2eecf22bccd9009e4db6a136156c4517d886",
        "stat-unsealed.json": "44c896c88baa689fcade3c227fb054fdf693d4ff69f2f2c3b2cd917173e54384",
    ]

    @Test func artifactRangeSamplesMatchTheirPinsAndManifest() throws {
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: Self.directory.path)) == Set(Self.digests.keys))
        for (name, digest) in Self.digests {
            #expect(try rangeDigest(Data(contentsOf: Self.directory.appendingPathComponent(name))) == digest)
        }
        let manifest = try String(contentsOf: Self.directory.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let entries = manifest.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        #expect(entries.count == 9)
        for entry in entries {
            #expect(entry.count == 2)
            #expect(Self.digests[entry[1]] == entry[0])
        }
    }

    @Test func sealedAndUnsealedStatSamplesUseTheProductionDecoder() async throws {
        let sealed = try await RangeSampleClient("stat-sealed").artifactStat(.artifact("art_0000000000000001"))
        #expect(sealed.size == 1_048_613)
        #expect(sealed.sealed)
        #expect(sealed.sha256 == "e0ab1f1008d53ce20fa9136b001344ea28f6a64f59bb05da38823a236be0250f")
        #expect(sealed.mime == "application/octet-stream" && sealed.title == "range.bin")
        let unsealed = try await RangeSampleClient("stat-unsealed").artifactStat(.ask(requestID: "ask_range_unsealed", index: 0))
        #expect(unsealed.size == 13)
        #expect(!unsealed.sealed && unsealed.sha256 == nil)
    }

    @Test func binarySamplesStayVerbatimIncludingEOF() async throws {
        let full = try await RangeSampleClient("full-range").artifactReadRange(
            .artifact("art_0000000000000001"), offset: 0, length: 1_048_576)
        #expect(full.count == 1_048_576)
        #expect(full.prefix(256) == Data((0...255).map(UInt8.init)))
        let last = try await RangeSampleClient("last-range").artifactReadRange(
            .ask(requestID: "ask_range_sealed", index: 0), offset: 1_048_576, length: 1_048_576)
        #expect(last == Data((0..<37).map(UInt8.init)))
        let eof = try await RangeSampleClient("end-range").artifactReadRange(
            .artifact("art_0000000000000001"), offset: 1_048_613, length: 1_048_576)
        #expect(eof.isEmpty)
        let jsonLookingBytes = Data(#"{"result":"not an envelope"}"#.utf8)
        #expect(try FedManagementClient.decodeReply(
            body: jsonLookingBytes, method: FedOperation.artifactReadRange.rawValue) == jsonLookingBytes)
    }

    @Test func rangeTooLargeSampleKeepsCodeAndMaximum() async throws {
        do {
            _ = try await RangeSampleClient("range-too-large").artifactReadRange(
                .artifact("art_0000000000000001"), offset: 0, length: 1_048_577)
            Issue.record("the oversized request was not refused")
        } catch let error as ArtifactReadError {
            #expect(error == .refused(code: "range_too_large", maxLength: 1_048_576))
            #expect(error.isPermanent)
        }
    }

    @Test func rangeRequestsCarryOnlyDocumentedAddressAndRangeKeys() throws {
        for name in ["stat-sealed", "stat-unsealed", "full-range", "last-range", "end-range", "range-too-large"] {
            let sample = try RangeSampleClient.sample(name)
            let request = try #require(sample["request"] as? [String: Any])
            let method = try #require(request["method"] as? String)
            let expected = try #require(request["params"] as? [String: Any])
            let address: ArtifactAddress = expected["artifactId"].map { .artifact($0 as! String) }
                ?? .ask(requestID: expected["requestID"] as! String, index: expected["index"] as! Int)
            var params = address.params
            if let offset = expected["offset"] as? Int { params["offset"] = offset }
            if let length = expected["length"] as? Int { params["length"] = length }
            let wire = try FedManagementClient.wireParams(
                params, harness: "phone", sessionID: "phone", callerDirectory: "/phone", method: method)
            let actual = try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? NSDictionary)
            #expect(actual == expected as NSDictionary)
        }
    }
}

/// Replays a captured terminal frame through the same body decoder as live
/// calls. Error frames are thrown by SubcFed rather than passed as byte bodies.
private struct RangeSampleClient: ManagementClient {
    let name: String
    init(_ name: String) { self.name = name }

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf:
            ArtifactRangeVectorTests.directory.appendingPathComponent("\(name).json"))) as? [String: Any])
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let sample = try Self.sample(name)
        let request = try #require(sample["request"] as? [String: Any])
        #expect(request["method"] as? String == method)
        let expected = try #require(request["params"] as? NSDictionary)
        #expect(params as NSDictionary == expected)
        let frame = try #require(sample["frame"] as? [String: Any])
        if frame["type"] as? String == "error" {
            let reply = try #require(sample["reply"] as? [String: Any])
            throw FedFailure.moduleError(
                code: try #require(reply["code"] as? String), message: reply["message"] as? String,
                detail: try reply["detail"].map { try FedJSONValue(any: $0) })
        }
        let body: Data
        if frame["binary"] as? Bool == true {
            let description = try #require(sample["body"] as? [String: Any])
            let file = try #require(description["file"] as? String)
            body = try Data(contentsOf: ArtifactRangeVectorTests.directory.appendingPathComponent(file))
            #expect(body.count == description["size"] as? Int)
            #expect(rangeDigest(body) == description["sha256"] as? String)
        } else {
            body = try JSONSerialization.data(withJSONObject: try #require(sample["reply"]))
        }
        return try FedManagementClient.decodeReply(body: body, method: method)
    }
}

private func rangeDigest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

struct ArtifactRangeReaderTests {
    @Test func rangesAssembleInOrderWithAShortFinalRange() async throws {
        let client = RangeComputer(size: 2 * 1_048_576 + 37)
        let file = try await ArtifactRangeReader.read(.artifact("a"), client: client)
        #expect(file.data == client.bytes)
        let ranges = await client.ranges.sorted { $0.offset < $1.offset }
        #expect(ranges == [
            .init(offset: 0, length: 1_048_576), .init(offset: 1_048_576, length: 1_048_576),
            .init(offset: 2 * 1_048_576, length: 37),
        ])
    }

    @Test func aShortMiddleRangeFailsClosed() async {
        let client = RangeComputer(size: 2 * 1_048_576 + 37, shortAt: 1_048_576)
        await #expect(throws: ArtifactReadError.shortRange(offset: 1_048_576, expected: 1_048_576, actual: 1_048_575)) {
            _ = try await ArtifactRangeReader.read(.artifact("a"), client: client)
        }
    }

    @Test func aSizeMismatchFailsClosed() async {
        let client = RangeComputer(size: 1_048_613, shortAt: 1_048_576)
        await #expect(throws: ArtifactReadError.sizeMismatch(expected: 1_048_613, actual: 1_048_612)) {
            _ = try await ArtifactRangeReader.read(.artifact("a"), client: client)
        }
    }

    @Test func aDigestMismatchFailsClosed() async {
        let client = RangeComputer(size: 37, wrongDigest: true)
        await #expect(throws: ArtifactReadError.digestMismatch) {
            _ = try await ArtifactRangeReader.read(.artifact("a"), client: client)
        }
    }

    @Test func unsealedFilesAreStillBeingWrittenAndNeverRead() async {
        let client = RangeComputer(size: 37, sealed: false)
        await #expect(throws: ArtifactReadError.stillBeingWritten) {
            _ = try await ArtifactRangeReader.read(.artifact("a"), client: client)
        }
        #expect(await client.ranges.isEmpty)
    }

    @Test func filesOverTheMemoryLimitArePermanentlyRefusedBeforeReading() async {
        let size = 20 * 1_048_576 + 1
        let client = RangeComputer(size: 1, declaredSize: size)
        await #expect(throws: ArtifactReadError.tooLarge(size: size)) {
            _ = try await ArtifactRangeReader.read(.artifact("a"), client: client)
        }
        #expect(ArtifactReadError.tooLarge(size: size).isPermanent)
        #expect(await client.ranges.isEmpty)
    }

    @Test func noMoreThanSixRangeReadsAreInFlight() async throws {
        let client = RangeComputer(size: 8 * 1_048_576 + 37)
        _ = try await ArtifactRangeReader.read(.artifact("a"), client: client)
        #expect(await client.peak == 6)
        #expect(await client.ranges.count == 9)
    }

    @Test func anEmptySealedFileIsVerifiedWithoutReadingPastEOF() async throws {
        let client = RangeComputer(size: 0)
        let file = try await ArtifactRangeReader.read(.artifact("a"), client: client)
        #expect(file.data.isEmpty)
        #expect(await client.ranges.isEmpty)
    }

    @Test func accessRefusalsUseCodesNotMessages() async {
        for code in ["artifact_unauthorized", "artifact_foreign_project", "artifact_identity_required", "invalid_request"] {
            let client = RangeComputer(size: 1, refusal: code)
            await #expect(throws: ArtifactReadError.refused(code: code, maxLength: nil)) {
                _ = try await ArtifactRangeReader.read(.artifact("a"), client: client)
            }
            #expect(AskAttachmentFetchState.isPermanentRefusal(ArtifactReadError.refused(code: code, maxLength: nil)))
        }
        #expect(!ArtifactReadError.refused(code: "temporary", maxLength: nil).isPermanent)
    }
}

struct ArtifactResourcePlanTests {
    private func stat(size: Int = 2 * 1_048_576 + 37, sealed: Bool = true) -> ArtifactStat {
        ArtifactStat(size: size, sealed: sealed, sha256: String(repeating: "a", count: 64), mime: "video/mp4", title: "video")
    }

    @Test func plannerSplitsAndSlicesAtMiBBoundaries() throws {
        let plan = try ArtifactResourcePlan(stat: stat())
        #expect(try plan.reads(offset: 1_048_575, length: 3) == [
            .init(range: .init(offset: 0, length: 1_048_576), slice: 1_048_575..<1_048_576),
            .init(range: .init(offset: 1_048_576, length: 1_048_576), slice: 0..<2),
        ])
        #expect(try plan.reads(offset: 1_048_576, length: 1_048_576) == [
            .init(range: .init(offset: 1_048_576, length: 1_048_576), slice: 0..<1_048_576),
        ])
        let last = try plan.reads(offset: 2 * 1_048_576 + 7, length: Int.max)
        #expect(last == [.init(range: .init(offset: 2 * 1_048_576, length: 37), slice: 7..<37)])
        #expect(try last[0].bytes(from: Data(0..<37)) == Data(7..<37))
        #expect(try plan.reads(offset: 1_048_575, length: 0).isEmpty)
        #expect(try plan.reads(offset: 1_048_575, length: 0, toEnd: true).count == 3)
        #expect(try plan.reads(offset: 2 * 1_048_576 + 37, length: 1).isEmpty)
        #expect(try plan.reads(offset: Int.max, length: 1).isEmpty)
    }

    @Test func videoPlannerRefusesGrowingFiles() {
        #expect(throws: ArtifactReadError.stillBeingWritten) { try ArtifactResourcePlan(stat: stat(sealed: false)) }
    }

    @Test func plannerResumesAtThePlayersCurrentOffset() throws {
        let plan = try ArtifactResourcePlan(stat: stat(size: 37))
        #expect(try plan.reads(requestedOffset: 2, currentOffset: 5, requestedLength: 6, toEnd: false) == [
            .init(range: .init(offset: 0, length: 37), slice: 5..<8),
        ])
        #expect(try plan.reads(requestedOffset: 2, currentOffset: 5, requestedLength: 0, toEnd: true) == [
            .init(range: .init(offset: 0, length: 37), slice: 5..<37),
        ])
        #expect(throws: ArtifactReadError.invalidRange) {
            try plan.reads(requestedOffset: 2, currentOffset: 5, requestedLength: 2, toEnd: false)
        }
    }

    @Test func plannerRejectsInvalidRequestsAndTruncatedResponses() throws {
        let plan = try ArtifactResourcePlan(stat: stat(size: 37))
        #expect(throws: ArtifactReadError.invalidRange) { try plan.reads(offset: -1, length: 1) }
        #expect(throws: ArtifactReadError.invalidRange) { try plan.reads(offset: 0, length: -1) }
        let read = try #require(try plan.reads(offset: 2, length: 3).first)
        #expect(throws: ArtifactReadError.shortRange(offset: 0, expected: 37, actual: 4)) {
            try read.bytes(from: Data(repeating: 0, count: 4))
        }
    }
}

@MainActor
struct ArtifactRangeGatingTests {
    @Test func askAttachmentsUseRangesOnTheirOwnComputer() async throws {
        let client = RangeComputer(size: 37)
        let model = AskListViewModel(client: client)
        await model.fetchAttachment(requestID: "ask", ref: .inline(2))
        guard case let .loaded(payload) = model.attachmentFetchState(requestID: "ask", ref: .inline(2)) else {
            Issue.record("the verified file was not loaded")
            return
        }
        #expect(payload.data == client.bytes)
        #expect(payload.index == 2 && payload.requestID == "ask")
        #expect(await client.addressKeys == Set(["requestID", "index"]))
    }

    @Test func anOlderComputerKeepsThePagedAskAndArtifactPaths() async throws {
        let client = RangeComputer(size: 37, offersRanges: false)
        let model = AskListViewModel(client: client)
        await model.fetchAttachment(requestID: "ask", ref: .inline(2))
        guard case let .loaded(payload) = model.attachmentFetchState(requestID: "ask", ref: .inline(2)) else {
            Issue.record("the legacy ask attachment was not loaded")
            return
        }
        #expect(payload.data == client.bytes)
        #expect(try await DocumentRead.artifact(id: "a", client: client) == client.bytes)
        #expect(await client.rangeOperations == 0)
        #expect(await client.legacyOperations == 2)
    }

    @Test func anUnlistedDocumentSizeIsCheckedBeforeReadingAnyRange() async {
        let size = DocumentRead.largestShown + 1
        let client = RangeComputer(size: 1, declaredSize: size)
        await #expect(throws: DocumentRead.Stop.tooLarge(size: size)) {
            _ = try await DocumentRead.verifiedArtifact(id: "document", client: client)
        }
        #expect(await client.rangeOperations == 1, "Only the size and checksum should be requested")
        #expect(await client.ranges.isEmpty)
        #expect(await client.legacyOperations == 0)
    }

    @Test func chatArtifactLinksUseTheVerifiedRangePath() async throws {
        let client = RangeComputer(size: 37)
        #expect(try await DocumentRead.artifact(id: "a", client: client) == client.bytes)
        #expect(await client.rangeOperations == 2)
        #expect(await client.legacyOperations == 0)
        #expect(await client.addressKeys == Set(["artifactId"]))
    }

    @Test func theDocumentReaderExplainsAnOversizedArtifactEvenWithoutAListedSize() async {
        let size = DocumentRead.largestShown + 1
        let client = RangeComputer(size: 1, declaredSize: size)
        let summary = ArtifactSummary(id: "document", title: "Tables.pdf", kind: "file", mime: "application/pdf",
                                      byteCount: nil, url: nil)
        let scope = ChatLinkScope(client: client, links: ChatLinks())
        let model = ChatDocumentReaderModel(document: .artifact(summary), scope: scope)
        await model.load()
        #expect(model.reading == .refused("At \(AskDetailView.byteCountText(size)), it's too large to open on the phone."))
        #expect(await client.rangeOperations == 1)
        #expect(await client.ranges.isEmpty)
    }

    @Test func incompleteAskBytesNeverBecomeLoaded() async {
        let client = RangeComputer(size: 37, sealed: false)
        let model = AskListViewModel(client: client)
        await model.fetchAttachment(requestID: "ask", ref: .inline(0))
        #expect(model.attachmentFetchState(requestID: "ask", ref: .inline(0))?.isRetryable == true)
        #expect(await client.ranges.isEmpty)
    }

    @Test func fixtureScreensCanReadThroughTheRangePath() async throws {
        let client = FixtureManagementClient()
        let file = try await ArtifactRangeReader.read(.ask(requestID: "ask_fixture_release", index: 0), client: client)
        #expect(file.data == Data("diff --git a/Config.swift b/Config.swift\n+let retries = 3\n".utf8))
    }
}

/// Acts like one computer, with independently advertised capabilities. Delays
/// keep range reads overlapping and reverse completion order to expose an
/// assembly that accidentally uses arrival order.
private actor RangeComputer: ManagementClient {
    nonisolated let bytes: Data
    private let shortAt: Int?
    private let declaredSize: Int?
    private let wrongDigest: Bool
    private let sealed: Bool
    private let offersRanges: Bool
    private let refusal: String?
    private var inFlight = 0
    private(set) var peak = 0
    private(set) var ranges: [ArtifactByteRange] = []
    private(set) var rangeOperations = 0
    private(set) var legacyOperations = 0
    private(set) var addressKeys: Set<String> = []

    init(size: Int, shortAt: Int? = nil, declaredSize: Int? = nil, wrongDigest: Bool = false,
         sealed: Bool = true, offersRanges: Bool = true, refusal: String? = nil) {
        // Different MiB blocks must not compare equal when reads finish out of
        // order, even though each block contains all possible byte values.
        bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 20)) })
        self.shortAt = shortAt
        self.declaredSize = declaredSize
        self.wrongDigest = wrongDigest
        self.sealed = sealed
        self.offersRanges = offersRanges
        self.refusal = refusal
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.artifactReadRange.rawValue || offersRanges
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.artifactStat.rawValue:
            rangeOperations += 1
            addressKeys = Set(params.keys)
            if let refusal { throw FedFailure.moduleError(code: refusal, message: "wording can change") }
            var stat: [String: Any] = [
                "size": declaredSize ?? bytes.count, "sealed": sealed, "mime": "application/octet-stream", "title": "range.bin",
            ]
            if sealed { stat["sha256"] = wrongDigest ? String(repeating: "0", count: 64) : rangeDigest(bytes) }
            return try JSONSerialization.data(withJSONObject: stat)
        case FedOperation.artifactReadRange.rawValue:
            rangeOperations += 1
            let offset = try #require(params["offset"] as? Int)
            let length = try #require(params["length"] as? Int)
            #expect(length > 0 && length <= 1_048_576)
            #expect(Set(params.keys).subtracting(["offset", "length"]) == addressKeys)
            ranges.append(.init(offset: offset, length: length))
            inFlight += 1
            peak = max(peak, inFlight)
            defer { inFlight -= 1 }
            try await Task.sleep(for: .milliseconds(offset == 0 ? 40 : 20))
            let start = min(offset, bytes.count)
            let end = start + min(length, bytes.count - start)
            return bytes.subdata(in: start..<(offset == shortAt ? max(start, end - 1) : end))
        case FedOperation.askAttachmentContent.rawValue:
            legacyOperations += 1
            return try JSONSerialization.data(withJSONObject: [
                "requestID": params["requestID"] as? String ?? "", "index": params["index"] as? Int ?? 0,
                "title": "legacy", "mime": "text/plain", "byteCount": bytes.count,
                "contentB64": bytes.base64EncodedString(),
            ])
        case FedOperation.artifactRead.rawValue:
            legacyOperations += 1
            return try JSONSerialization.data(withJSONObject: [
                "contentB64": bytes.base64EncodedString(), "offset": 0, "nextOffset": bytes.count, "byteCount": bytes.count,
            ])
        default: throw ManagementCallError(message: "unexpected call \(method)")
        }
    }
}
