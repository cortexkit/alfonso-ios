import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The recorded calls of an upload in larger pieces, sent and read by the
/// production code.
///
/// Read from their source path, because their README.md would collide with
/// those of the bundled fixtures.
private enum PieceSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/attachment-upload-v1.1")

    struct Sample: Sendable {
        let method: String
        let params: Data
        let payload: Data?
        /// The handler's reply, wrapped as the computer sends a result, or nil
        /// when it refused the call.
        let result: Data?
        let refusal: String?
    }

    static func sample(_ name: String) throws -> Sample {
        let data = try Data(contentsOf: root.appendingPathComponent(name + ".json"))
        let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let request = try #require(raw["request"] as? [String: Any])
        let reply = try #require(raw["reply"] as? [String: Any])
        let refused = raw["outcome"] as? String == "error"
        return Sample(
            method: try #require(request["method"] as? String),
            params: try JSONSerialization.data(withJSONObject: #require(request["params"])),
            payload: try (raw["payload_base64"] as? String).map { try #require(Data(base64Encoded: $0)) },
            result: refused ? nil : try JSONSerialization.data(withJSONObject: ["result": reply]),
            refusal: refused ? try #require(reply["code"] as? String) : nil)
    }

    static func answer(_ sample: Sample) throws -> Data {
        if let refusal = sample.refusal {
            throw FedFailure.moduleError(code: refusal, message: "The code decides, not these words")
        }
        return try FedManagementClient.decodeReply(body: #require(sample.result), method: sample.method)
    }
}

/// Answers each call with the next recording, after checking that the call is
/// the recorded one.
private actor RecordedComputer: ManagementClient {
    private let limit: Int?
    private var names: [String]

    init(_ names: [String], limit: Int? = nil) {
        self.names = names
        self.limit = limit
    }

    var remaining: [String] { names }

    func payloadLimit(for method: String) async throws -> Int? {
        #expect(method == "attachment.append")
        return limit
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try answer(method, params, payload: nil)
    }

    func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data {
        try answer(method, params, payload: payload)
    }

    private func answer(_ method: String, _ params: [String: any Sendable], payload: Data?) throws -> Data {
        try #require(!names.isEmpty, "\(method) was called after the last recording")
        let name = names.removeFirst()
        let sample = try PieceSamples.sample(name)
        #expect(method == sample.method, "\(name)")
        let recorded = try #require(JSONSerialization.jsonObject(with: sample.params) as? [String: Any])
        #expect(NSDictionary(dictionary: params) == NSDictionary(dictionary: recorded), "\(name)")
        #expect(payload == sample.payload, "\(name)")
        return try PieceSamples.answer(sample)
    }
}

/// Gives every call the same recorded reply, for requests that the app can't make.
private struct RecordedReply: ManagementClient {
    let sample: PieceSamples.Sample
    let limit: Int?

    func payloadLimit(for method: String) async throws -> Int? { limit }
    func call(method: String, params: [String: any Sendable]) async throws -> Data { try PieceSamples.answer(sample) }
    func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data {
        try PieceSamples.answer(sample)
    }
}

struct AttachmentPieceSampleTests {
    private static let whole = ["01-begin", "02-status-before-append", "03-append", "04-status-after-append", "05-commit"]
    private static let gap = ["gap-begin", "refused-commit-gap", "refused-append-wrong-offset"]
    private static let mismatch = [
        "digest-mismatch-begin", "digest-mismatch-append", "refused-commit-digest-mismatch",
        "digest-mismatch-begin-again", "digest-mismatch-status", "digest-mismatch-append-again",
        "digest-mismatch-commit-again",
    ]
    private static let expired = ["expired-begin", "refused-append-expired", "expired-status"]
    private static let single = ["refused-begin-too-large", "refused-status-unknown"]
    private static let framed = ["framed-begin", "refused-framed-append-wrong-length", "framed-append"]
    /// The app never makes these requests: it asks for no size under the
    /// smallest, and sends a piece in exactly one form.
    private static let neverSent = ["refused-begin-small-chunk", "refused-append-no-bytes", "refused-framed-append-both-forms"]

    private static func digest(_ text: String) -> String { AttachmentUploadPlan.digestHex(of: Data(text.utf8)) }

    @Test func theSamplesAreCompleteAndEachOneIsReplayed() throws {
        let sums = try String(contentsOf: PieceSamples.root.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        var listed = Set<String>()
        for line in sums.split(separator: "\n") {
            let fields = line.split(separator: " ")
            let name = String(try #require(fields.last))
            let bytes = try Data(contentsOf: PieceSamples.root.appendingPathComponent(name))
            #expect(AttachmentUploadPlan.digestHex(of: bytes) == String(fields[0]), "\(name)")
            listed.insert(name)
        }
        let replayed = Self.whole + Self.gap + Self.mismatch + Self.expired + Self.single + Self.framed + Self.neverSent
        #expect(listed == Set(replayed.map { $0 + ".json" }))
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: PieceSamples.root.path))
            == listed.union(["README.md", "SHA256SUMS"]))
    }

    @Test func aWholeUploadMakesTheRecordedCalls() async throws {
        let computer = RecordedComputer(Self.whole)
        let id = try await AttachmentUploader(staging: AttachmentStagingClient(client: computer))
            .upload(Data("hello".utf8), mime: "text/plain")
        #expect(id == "att_0000000000000001")
        #expect(await computer.remaining.isEmpty)
    }

    @Test func aGapAndAWrongOffsetAreReadAsRecorded() async throws {
        let computer = RecordedComputer(Self.gap)
        let client = AttachmentStagingClient(client: computer)
        let terms = try await client.begin(sha256: Self.digest("gap!!"), size: 5, mime: "text/plain")
        await #expect(throws: AttachmentUploadError.incomplete(code: "attachment_incomplete", missingOffsets: [0])) {
            try await client.commit(attachmentID: terms.attachmentID)
        }
        let refusal = await #expect(throws: (any Error).self) {
            try await client.append(attachmentID: terms.attachmentID, offset: 1, bytes: Data("gap!!".utf8))
        }
        #expect(refusal?.managementCode == "invalid_request")
        #expect(await computer.remaining.isEmpty)
    }

    @Test func aMismatchedUploadStartsAgainUnderTheSameID() async throws {
        let computer = RecordedComputer(Self.mismatch)
        let client = AttachmentStagingClient(client: computer)
        let digest = Self.digest("hello")
        let first = try await client.begin(sha256: digest, size: 5, mime: "text/plain")
        try await client.append(attachmentID: first.attachmentID, offset: 0, bytes: Data("world".utf8))
        await #expect(throws: AttachmentUploadError.rejected("attachment_digest_mismatch")) {
            try await client.commit(attachmentID: first.attachmentID)
        }
        let again = try await client.begin(sha256: digest, size: 5, mime: "text/plain")
        #expect(again == first)
        #expect(try await client.status(attachmentID: again.attachmentID) == .staged(landedOffsets: []))
        try await client.append(attachmentID: again.attachmentID, offset: 0, bytes: Data("hello".utf8))
        try await client.commit(attachmentID: again.attachmentID)
        #expect(await computer.remaining.isEmpty)
    }

    @Test func anExpiredUploadIsReadAsRecorded() async throws {
        let computer = RecordedComputer(Self.expired)
        let client = AttachmentStagingClient(client: computer)
        let terms = try await client.begin(sha256: Self.digest("later"), size: 5, mime: "text/plain")
        #expect(terms.expiresAt == Date(timeIntervalSince1970: 1_800_086_400))
        let refusal = await #expect(throws: (any Error).self) {
            try await client.append(attachmentID: terms.attachmentID, offset: 0, bytes: Data("later".utf8))
        }
        #expect(refusal?.managementCode == "attachment_expired")
        #expect(try await client.status(attachmentID: terms.attachmentID) == .expired)
        #expect(await computer.remaining.isEmpty)
    }

    @Test func anOversizeFileAndAnUnknownIDAreRefusedByCode() async throws {
        let computer = RecordedComputer(Self.single)
        let client = AttachmentStagingClient(client: computer)
        let tooLarge = await #expect(throws: (any Error).self) {
            _ = try await client.begin(sha256: Self.digest("hello"), size: 20_971_521, mime: "text/plain")
        }
        #expect(tooLarge?.managementCode == "attachment_too_large")
        let unknown = await #expect(throws: (any Error).self) {
            _ = try await client.status(attachmentID: "att_ffffffffffffffff")
        }
        #expect(unknown?.managementCode == "attachment_unknown")
        #expect(await computer.remaining.isEmpty)
    }

    @Test func aRawPieceMakesTheRecordedCalls() async throws {
        let computer = RecordedComputer(Self.framed, limit: 1_048_576)
        let client = AttachmentStagingClient(client: computer)
        let bytes = Data([0x00, 0xff, 0x80, 0x7f])
        let terms = try await client.begin(sha256: AttachmentUploadPlan.digestHex(of: bytes), size: 4, mime: "image/jpeg")
        #expect(terms.chunkBytes == 1_048_576)
        let short = await #expect(throws: (any Error).self) {
            try await client.append(attachmentID: terms.attachmentID, offset: 0, bytes: bytes.prefix(3))
        }
        #expect(short?.managementCode == "invalid_request")
        try await client.append(attachmentID: terms.attachmentID, offset: 0, bytes: bytes)
        #expect(await computer.remaining.isEmpty)
    }

    @Test(arguments: neverSent)
    func aRefusalOfARequestTheAppNeverMakesIsStillReadByCode(name: String) async throws {
        let sample = try PieceSamples.sample(name)
        let client = AttachmentStagingClient(client: RecordedReply(sample: sample, limit: sample.payload == nil ? nil : 1_048_576))
        let refusal = await #expect(throws: (any Error).self) {
            if sample.method == "attachment.begin" {
                _ = try await client.begin(sha256: "digest", size: 4, mime: "image/jpeg")
            } else {
                try await client.append(attachmentID: "att_0000000000000005", offset: 0, bytes: Data([1]))
            }
        }
        #expect(refusal?.managementCode == "invalid_request")
    }
}

struct AttachmentPieceTests {
    /// A period that divides no piece size, so a piece in the wrong place changes the bytes.
    private static func photo(_ count: Int) -> Data { Data((0..<count).map { UInt8($0 % 251) }) }

    private static func upload(_ data: Data, to computer: PieceComputer) async throws -> String {
        try await AttachmentUploader(staging: AttachmentStagingClient(client: computer)).upload(data, mime: "image/jpeg")
    }

    @Test func aLargePhotoNeedsOnlyAFewCalls() async throws {
        let data = Self.photo(5_000_000)
        let computer = PieceComputer(limit: 1_048_576)
        _ = try await Self.upload(data, to: computer)
        #expect(await computer.asked == [1_048_576])
        #expect(await computer.rawPieces.count <= 6)
        #expect(await computer.encodedPieces.isEmpty)
        #expect(await computer.committed == data)
    }

    @Test func aPieceStaysWithinTheConnectionsLimit() async throws {
        let data = Self.photo(600_000)
        let computer = PieceComputer(limit: 100_000)
        _ = try await Self.upload(data, to: computer)
        #expect(await computer.asked == [100_000])
        #expect(await computer.rawPieces == Array(repeating: 100_000, count: 6))
        #expect(await computer.committed == data)
    }

    /// A limit under the smallest size can't be asked for, so such a computer
    /// is served like one that takes no raw bytes.
    @Test(arguments: [nil, 47_612])
    func aComputerWithoutRawPiecesGetsSmallOnesAsBase64(limit: Int?) async throws {
        let data = Self.photo(200_000)
        let computer = PieceComputer(limit: limit)
        _ = try await Self.upload(data, to: computer)
        #expect(await computer.asked == [nil])
        #expect(await computer.rawPieces.isEmpty)
        #expect(await computer.encodedPieces.sorted() == [200_000 - 4 * 47_613] + Array(repeating: 47_613, count: 4))
        #expect(await computer.committed == data)
    }

    @Test func aResumedUploadKeepsItsSmallerPieces() async throws {
        let data = Self.photo(300_000)
        let computer = PieceComputer(limit: 1_048_576)
        await computer.hold(data, pieceBytes: 65_536, landed: [0, 131_072])
        _ = try await Self.upload(data, to: computer)
        #expect(await computer.asked == [1_048_576])
        #expect(await computer.rawPieces.sorted() == [300_000 - 4 * 65_536, 65_536, 65_536])
        #expect(await computer.committed == data)
    }

    /// The computer allowed less after the upload began, as after a new connection.
    @Test func aPieceOverALoweredLimitIsNotSent() async throws {
        let data = Self.photo(200_000)
        let computer = PieceComputer(limit: 1_048_576)
        let client = AttachmentStagingClient(client: computer)
        let terms = try await client.begin(sha256: AttachmentUploadPlan.digestHex(of: data), size: data.count, mime: "image/jpeg")
        await computer.setLimit(100_000)
        let failure = await #expect(throws: (any Error).self) {
            try await client.append(attachmentID: terms.attachmentID, offset: 0, bytes: data)
        }
        #expect(failure?.provedNotSent == true)
        #expect(await computer.rawPieces.isEmpty)
        #expect(await computer.encodedPieces.isEmpty)
    }

    @Test func bytesDamagedOnTheWayAreAllSentAgainOnce() async throws {
        let data = Self.photo(2_500_000)
        let computer = PieceComputer(limit: 1_048_576, damagedUploads: 1)
        _ = try await Self.upload(data, to: computer)
        #expect(await computer.asked.count == 2)
        #expect(await computer.rawPieces.count == 6, "all three pieces must be sent a second time")
        #expect(await computer.committed == data)
    }

    @Test func aSecondMismatchFails() async throws {
        let computer = PieceComputer(limit: 1_048_576, damagedUploads: 2)
        await #expect(throws: AttachmentUploadError.rejected("attachment_digest_mismatch")) {
            _ = try await Self.upload(Self.photo(100_000), to: computer)
        }
        #expect(await computer.asked.count == 2)
        #expect(await computer.committed == nil)
    }

    @Test func aFileThatChangedOnThePhoneIsNotSentAgain() async throws {
        let file = ChangingFile(Self.photo(100_000))
        let computer = PieceComputer(limit: 1_048_576, damagedUploads: 1, onPiece: { file.change() })
        await #expect(throws: AttachmentUploadError.rejected("attachment_digest_mismatch")) {
            _ = try await Self.upload(file.data, to: computer)
        }
        #expect(await computer.asked.count == 1)
    }
}

/// Bytes that change under the `Data` reading them, as those of a mapped file do.
private final class ChangingFile: @unchecked Sendable {
    private let bytes: UnsafeMutableRawBufferPointer

    init(_ data: Data) {
        bytes = .allocate(byteCount: data.count, alignment: 1)
        data.copyBytes(to: bytes)
    }

    deinit { bytes.deallocate() }

    var data: Data { Data(bytesNoCopy: bytes.baseAddress!, count: bytes.count, deallocator: .none) }
    func change() { bytes[bytes.count - 1] ^= 0xff }
}

/// A computer that stages one upload by the recorded rules: it gives the size
/// that was asked for, takes only whole pieces at their offsets, and forgets
/// every piece when the digest doesn't match.
private actor PieceComputer: ManagementClient {
    /// The size each `attachment.begin` asked for.
    private(set) var asked: [Int?] = []
    /// The size of each piece that came as raw bytes, and of each that came as base64.
    private(set) var rawPieces: [Int] = []
    private(set) var encodedPieces: [Int] = []
    private(set) var committed: Data?

    private var limit: Int?
    private var damagedUploads: Int
    private let onPiece: (@Sendable () -> Void)?
    private var digest: String?
    private var size = 0
    private var pieceBytes = 0
    private var landed: [Int: Data] = [:]

    init(limit: Int?, damagedUploads: Int = 0, onPiece: (@Sendable () -> Void)? = nil) {
        self.limit = limit
        self.damagedUploads = damagedUploads
        self.onPiece = onPiece
    }

    func setLimit(_ limit: Int?) { self.limit = limit }

    /// Holds part of an earlier upload of `data`.
    func hold(_ data: Data, pieceBytes: Int, landed offsets: [Int]) {
        digest = AttachmentUploadPlan.digestHex(of: data)
        size = data.count
        self.pieceBytes = pieceBytes
        for offset in offsets { landed[offset] = data.subdata(in: offset..<min(offset + pieceBytes, data.count)) }
    }

    func payloadLimit(for method: String) async throws -> Int? {
        #expect(method == "attachment.append")
        return limit
    }

    func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data {
        #expect(method == "attachment.append")
        #expect(params["bytes_b64"] == nil)
        #expect(payload.count <= limit ?? 0)
        rawPieces.append(payload.count)
        return try land(payload, at: #require(params["offset"] as? Int))
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "attachment.begin":
            let wanted = params["max_chunk_bytes"] as? Int
            asked.append(wanted)
            if digest != params["sha256"] as? String {
                digest = params["sha256"] as? String
                size = try #require(params["size"] as? Int)
                pieceBytes = wanted ?? 47_613
                landed = [:]
            }
            return try json(["attachmentId": "att_1", "chunkBytes": pieceBytes, "maxBytes": 20_971_520,
                             "expiresAt": 4_000_000_000_000])
        case "attachment.append":
            let encoded = try #require(params["bytes_b64"] as? String)
            let bytes = try #require(Data(base64Encoded: encoded))
            encodedPieces.append(bytes.count)
            return try land(bytes, at: #require(params["offset"] as? Int))
        case "attachment.status":
            return try json(["state": "staging", "landedOffsets": landed.keys.sorted()])
        case "attachment.commit":
            let bytes = landed.sorted { $0.key < $1.key }.reduce(into: Data()) { $0.append($1.value) }
            guard AttachmentUploadPlan.digestHex(of: bytes) == digest else {
                landed = [:]
                throw FedFailure.moduleError(code: "attachment_digest_mismatch")
            }
            committed = bytes
            return try json(["committed": true])
        default:
            throw ManagementCallError(message: "unexpected method \(method)")
        }
    }

    private func land(_ bytes: Data, at offset: Int) throws -> Data {
        guard offset % pieceBytes == 0, bytes.count == min(pieceBytes, size - offset) else {
            throw FedFailure.moduleError(code: "invalid_request")
        }
        onPiece?()
        var stored = Data(bytes)
        if offset == 0, damagedUploads > 0 {
            damagedUploads -= 1
            stored[stored.startIndex] ^= 0xff
        }
        landed[offset] = stored
        return try json(["landedOffset": offset, "landedCount": landed.count])
    }

    private func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
}
