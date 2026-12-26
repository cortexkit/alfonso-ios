import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Replies to the phone's file and artifact reads, copied byte for byte from
/// the prefrontal repository at tags `operator-file-read-v1` and
/// `artifact-reader-v1.1`, and pinned by the digest of each set's SHA256SUMS.
/// Pinning means the app's decoders are
/// tested against what the service really sends, and a sample changed on
/// either side fails these tests instead of drifting. The artifact tag also holds the earlier
/// `artifact-reader-v1` set unchanged, which has the link, paging and refusal
/// cases. Each sample holds the request prefrontal was sent and the
/// exact reply it served; the replies are decoded here the way the app's live
/// client decodes them (`FedManagementClient.decodeReply`).
///
/// File paths in the samples start with the placeholder `$FIXTURE_ROOT`,
/// which stands for the scratch folder the producer's test created,
/// whose path differs on every run. These tests send paths that start with
/// the same placeholder, so an app request can be compared with the
/// sample's recorded request as it is, without rewriting any path.
@MainActor
struct DocumentReadVectorTests {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    /// The fields `FedManagementClient` adds to every call from the app
    /// (`harness`, `session`, `sessionId` and `callerDirectory`), which
    /// prefrontal accepts and ignores. They are removed from a sample's
    /// request before it is compared with the app's.
    private static let ambientKeys: Set<String> = ["harness", "session", "sessionId", "callerDirectory"]

    private struct Sample {
        let method: String
        let params: [String: Any]
        let reply: String
    }

    private static func sample(_ set: String, _ name: String) throws -> Sample {
        let data = try Data(contentsOf: fixtures.appendingPathComponent("\(set)/\(name).json"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let request = try #require(object["request"] as? [String: Any])
        return Sample(
            method: try #require(request["method"] as? String),
            params: (request["params"] as? [String: Any] ?? [:]).filter { !ambientKeys.contains($0.key) },
            reply: try #require(object["reply"] as? String))
    }

    private static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Provenance

    @Test(arguments: [
        ("operator-file-read-v1", "f53cc7582fddcc7786ba12a9d4b18aaa4d556d5b3837469cc4adeb6f8a3a15db"),
        ("artifact-reader-v1.1", "3453d88471bf1cbcbe87fe7e79fca9903d5ccc1e3bd5ca91ffaea1aa9e3e948b"),
        ("artifact-reader-v1", "02e28e602e0094c3067e918f8ea7ef95faa66ff0d295293db89f7f8d7fddc5c0"),
    ])
    func everySampleMatchesItsPinnedList(set: String, sumsDigest: String) throws {
        let folder = Self.fixtures.appendingPathComponent(set)
        let sums = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        #expect(Self.hex(sums) == sumsDigest, "\(set)'s SHA256SUMS changed")
        let lines = try #require(String(data: sums, encoding: .utf8)).split(whereSeparator: \.isNewline)
        #expect(!lines.isEmpty)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            let name = String(try #require(fields.last))
            let file = try Data(contentsOf: folder.appendingPathComponent(name))
            #expect(Self.hex(file) == String(fields[0]), "\(set)/\(name) doesn't match SHA256SUMS")
        }
    }

    // MARK: Files

    @Test func statusesListEveryKindInTheOrderAsked() async throws {
        let sample = try Self.sample("operator-file-read-v1", "status-mixed")
        let client = SampleReplies([sample.reply])
        let paths = try #require(sample.params["paths"] as? [String])
        let statuses = try await client.fileStatuses(paths: paths)
        #expect(statuses == [
            .exists(size: 3, modifiedAtMs: 1_700_000_000_000), .missing, .notARegularFile,
            .refused(code: "path_not_absolute"),
        ])
        #expect(await client.methods == [sample.method])
        #expect(await client.requests.first?["paths"] as? [String] == paths)
    }

    @Test func aSmallFileIsReadInOnePage() async throws {
        let sample = try Self.sample("operator-file-read-v1", "read-small")
        let client = SampleReplies([sample.reply])
        let path = try #require(sample.params["path"] as? String)
        let file = try await DocumentRead.file(at: path, held: nil, client: client)
        #expect(file.data == Data("abc".utf8))
        #expect(file.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(await client.requests.count == 1)
        #expect(await client.requests.first?.keys.sorted() == sample.params.keys.sorted())
    }

    /// Prefrontal sends at most 32 KiB per reply (one page), even when
    /// the sample's request asks for 1 MiB, and gives the byte offset where
    /// the next page starts (`nextOffset`). The app's request for the second
    /// page, built from the first reply's `nextOffset`, has exactly the
    /// sample's parameters.
    @Test func aLargerFileIsReadAcrossPages() async throws {
        let first = try Self.sample("operator-file-read-v1", "read-paged-1")
        let second = try Self.sample("operator-file-read-v1", "read-paged-2")
        let client = SampleReplies([first.reply, second.reply])
        let path = try #require(first.params["path"] as? String)
        let file = try await DocumentRead.file(at: path, held: nil, client: client)
        #expect(file.data.count == 32781)
        #expect(file.data.enumerated().allSatisfy { Int($0.element) == $0.offset % 251 },
                "the pages weren't joined in order")
        let requests = await client.requests
        #expect(requests.count == 2)
        #expect(requests.last?["offset"] as? Int == second.params["offset"] as? Int)
        #expect(requests.last?["path"] as? String == second.params["path"] as? String)
        #expect(requests.last?.keys.sorted() == second.params.keys.sorted())
    }

    @Test func aFileThatHasntChangedIsntDownloadedAgain() async throws {
        let sample = try Self.sample("operator-file-read-v1", "read-unchanged")
        let client = SampleReplies([sample.reply])
        let path = try #require(sample.params["path"] as? String)
        let digest = try #require(sample.params["ifUnchangedSha256"] as? String)
        let held = DocumentRead.HeldFile(data: Data("abc".utf8), sha256: digest)
        let file = try await DocumentRead.file(at: path, held: held, client: client)
        #expect(file == held)
        #expect(await client.requests.first?["ifUnchangedSha256"] as? String == digest)
        #expect(await client.requests.first?.keys.sorted() == sample.params.keys.sorted())
    }

    @Test func aFileThatChangedIsDownloadedAgain() async throws {
        let sample = try Self.sample("operator-file-read-v1", "read-changed")
        let client = SampleReplies([sample.reply])
        let path = try #require(sample.params["path"] as? String)
        let stale = try #require(sample.params["ifUnchangedSha256"] as? String)
        let file = try await DocumentRead.file(
            at: path, held: DocumentRead.HeldFile(data: Data("old".utf8), sha256: stale), client: client)
        #expect(file.data == Data("abc".utf8))
        #expect(file.sha256 != stale)
    }

    @Test(arguments: [
        ("refusal-file-missing", "file_missing"),
        ("refusal-not-a-regular-file", "not_a_regular_file"),
        ("refusal-path-not-absolute", "path_not_absolute"),
        ("refusal-range-invalid", "range_invalid"),
        ("refusal-file-too-large", "file_too_large"),
        ("refusal-path-denied", "path_denied"),
        ("refusal-caller-not-phone", "caller_not_phone"),
        ("sim-refused", "caller_not_phone"),
        ("refusal-unknown-field", "invalid_params"),
    ])
    func fileRefusalsKeepTheirCodes(name: String, code: String) async throws {
        let sample = try Self.sample("operator-file-read-v1", name)
        let client = SampleReplies([sample.reply])
        let path = try #require(sample.params["path"] as? String)
        let offset = sample.params["offset"] as? Int ?? 0
        do {
            _ = try await client.fileReadPage(path: path, offset: offset)
            Issue.record("\(name) was read as a page")
        } catch let error as ManagementCallError {
            #expect(error.code == code)
        }
    }

    // MARK: Artifacts

    @Test func aFileArtifactIsDescribedBeforeItsBytes() async throws {
        let sample = try Self.sample("artifact-reader-v1", "get-file")
        let client = SampleReplies([sample.reply])
        let id = try #require(sample.params["artifact_id"] as? String)
        let summary = try await client.artifactSummary(id: id)
        #expect(summary.id == id)
        #expect(summary.kind == "file")
        #expect(summary.byteCount == 22)
        #expect(summary.url == nil)
        #expect(await client.requests.first?.keys.sorted() == sample.params.keys.sorted())
    }

    @Test func aLinkArtifactNamesItsURL() async throws {
        let sample = try Self.sample("artifact-reader-v1", "get-link")
        let client = SampleReplies([sample.reply])
        let summary = try await client.artifactSummary(id: try #require(sample.params["artifact_id"] as? String))
        #expect(summary.kind == "link")
        #expect(summary.byteCount == nil)
        #expect(summary.url?.scheme == "https")
    }

    /// The paired phone can read an artifact saved in any agent's project.
    /// The phone's connection belongs to no project, so prefrontal
    /// doesn't limit it to one (`get-agent-project-phone.json` and
    /// `read-agent-project-phone.json`); a simulator's connection is refused
    /// instead (`artifactRefusalsKeepTheirCodes`).
    @Test func thePhoneReadsAnotherProjectsArtifact() async throws {
        let get = try Self.sample("artifact-reader-v1.1", "get-agent-project-phone")
        let read = try Self.sample("artifact-reader-v1.1", "read-agent-project-phone")
        let client = SampleReplies([get.reply, read.reply])
        let id = try #require(get.params["artifact_id"] as? String)
        let summary = try await client.artifactSummary(id: id)
        #expect(summary.kind == "file")
        let bytes = try await DocumentRead.artifact(id: id, client: client)
        #expect(String(data: bytes, encoding: .utf8) == "report from the chat agent project\n")
        let requests = await client.requests
        #expect(requests.last?.keys.sorted() == read.params.keys.sorted())
    }

    @Test func aLargerArtifactIsReadAcrossPages() async throws {
        let first = try Self.sample("artifact-reader-v1", "read-paged-1")
        let second = try Self.sample("artifact-reader-v1", "read-paged-2")
        let client = SampleReplies([first.reply, second.reply])
        let id = try #require(first.params["artifact_id"] as? String)
        let bytes = try await DocumentRead.artifact(id: id, client: client)
        #expect(bytes.count == 32781)
        #expect(bytes.enumerated().allSatisfy { Int($0.element) == $0.offset % 251 })
        #expect(await client.requests.last?["offset"] as? Int == second.params["offset"] as? Int)
    }

    @Test(arguments: [
        ("artifact-reader-v1", "refusal-not-byte-backed", "artifact_not_byte_backed"),
        ("artifact-reader-v1", "refusal-unknown-id", "artifact_unknown"),
        ("artifact-reader-v1", "refusal-other-project", "artifact_foreign_project"),
        ("artifact-reader-v1.1", "get-agent-project-sim-unbound", "artifact_foreign_project"),
        ("artifact-reader-v1.1", "get-agent-project-sim-unregistered", "artifact_identity_required"),
    ])
    func artifactRefusalsKeepTheirCodes(set: String, name: String, code: String) async throws {
        let sample = try Self.sample(set, name)
        let client = SampleReplies([sample.reply])
        let id = try #require(sample.params["artifact_id"] as? String)
        do {
            if sample.method == FedOperation.artifactRead.rawValue {
                _ = try await client.artifactReadPage(id: id, offset: sample.params["offset"] as? Int ?? 0)
            } else {
                _ = try await client.artifactSummary(id: id)
            }
            Issue.record("\(name) wasn't refused")
        } catch let error as ManagementCallError {
            #expect(error.code == code)
        }
    }
}

/// Reads of a whole file or artifact through `DocumentRead`, in cases
/// the producer's samples don't include: a file that changes between pages
/// of one read, and a document larger than `DocumentRead.largestShown`, whose
/// read stops after the first page.
struct DocumentWholeReadTests {
    /// One `operator.file_read` reply, as the live client hands it over.
    private static func page(
        _ text: String, offset: Int, size: Int, eof: Bool, sha: String
    ) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "bytesB64": Data(text.utf8).base64EncodedString(), "offset": offset,
            "nextOffset": offset + text.utf8.count, "eof": eof, "size": size, "sha256": sha,
        ])
    }

    /// Each page reports the SHA-256 digest of the whole file. When a later
    /// page reports a different digest than the first, the file changed
    /// mid-read, so `DocumentRead` reads it again from the start, once; the
    /// bytes returned come from that second read, whose pages all report one
    /// digest.
    @Test func aFileThatChangesMidReadIsReadAgain() async throws {
        let client = ObjectReplies([
            Self.page("ab", offset: 0, size: 4, eof: false, sha: "one"),
            Self.page("XY", offset: 2, size: 4, eof: true, sha: "two"),
            Self.page("ab", offset: 0, size: 4, eof: false, sha: "two"),
            Self.page("cd", offset: 2, size: 4, eof: true, sha: "two"),
        ])
        let file = try await DocumentRead.file(at: "/f", held: nil, client: client)
        #expect(file.data == Data("abcd".utf8))
        #expect(file.sha256 == "two")
    }

    private static let threeAndAHalfPieces = Data((0..<(3 << 20) + (1 << 19)).map { UInt8($0 % 251) })

    /// A computer that serves large pieces is asked once for the first page,
    /// and for the rest in pieces of a mebibyte.
    @Test func aLargeFileComesInLargePieces() async throws {
        let computer = PiecewiseFile(Self.threeAndAHalfPieces)
        let file = try await DocumentRead.file(at: "/f", held: nil, client: computer)
        #expect(file.data == Self.threeAndAHalfPieces)
        #expect(await computer.pages == 1)
        let pieces = await computer.pieces.sorted { $0.lowerBound < $1.lowerBound }
        #expect(pieces.map(\.count) == [1 << 20, 1 << 20, 1 << 20, (1 << 19) - 32_768])
        #expect(pieces.first?.lowerBound == 32_768 && pieces.last?.upperBound == file.data.count)
    }

    @Test func aFileThatChangesBetweenItsPiecesIsReadAgain() async throws {
        var changed = Self.threeAndAHalfPieces
        changed[0] ^= 1
        let computer = PiecewiseFile(Self.threeAndAHalfPieces, piecesUntilItChanges: 2)
        let file = try await DocumentRead.file(at: "/f", held: nil, client: computer)
        #expect(file.data == changed)
        #expect(await computer.pages == 2)
    }

    @Test func aFileThatKeepsChangingIsGivenUpOn() async throws {
        let client = ObjectReplies([
            Self.page("ab", offset: 0, size: 4, eof: false, sha: "one"),
            Self.page("cd", offset: 2, size: 4, eof: true, sha: "two"),
            Self.page("ab", offset: 0, size: 4, eof: false, sha: "three"),
            Self.page("cd", offset: 2, size: 4, eof: true, sha: "four"),
        ])
        await #expect(throws: DocumentRead.Stop.keptChanging) {
            _ = try await DocumentRead.file(at: "/f", held: nil, client: client)
        }
    }

    @Test func aFileTooLargeToShowStopsAfterTheFirstPage() async throws {
        let size = DocumentRead.largestShown + 1
        let client = ObjectReplies([Self.page("ab", offset: 0, size: size, eof: false, sha: "big")])
        await #expect(throws: DocumentRead.Stop.tooLarge(size: size)) {
            _ = try await DocumentRead.file(at: "/f", held: nil, client: client)
        }
        #expect(await client.calls == 1)
    }

    @Test func aPageThatDoesntMoveForwardStops() async throws {
        let client = ObjectReplies([
            Self.page("ab", offset: 0, size: 6, eof: false, sha: "s"),
            Self.page("", offset: 2, size: 6, eof: false, sha: "s"),
        ])
        await #expect(throws: DocumentRead.Stop.stalled) {
            _ = try await DocumentRead.file(at: "/f", held: nil, client: client)
        }
    }
}

/// Answers each call with the next sample reply, decoded the way the live
/// client decodes it, and records each call's method and params. It's a
/// computer that doesn't serve large pieces yet.
private actor SampleReplies: ManagementClient {
    func isOperationAvailable(_ method: String) async -> Bool {
        ![FedOperation.artifactReadRange, .operatorFileReadRange].map(\.rawValue).contains(method)
    }
    private var replies: [String]
    private(set) var methods: [String] = []
    private(set) var requests: [[String: any Sendable]] = []

    init(_ replies: [String]) {
        self.replies = replies
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        methods.append(method)
        requests.append(params)
        guard !replies.isEmpty else { throw ManagementCallError(message: "no sample reply left") }
        return try FedManagementClient.decodeReply(body: Data(replies.removeFirst().utf8), method: method)
    }
}

/// A computer that serves one file, whole pieces of it included. After
/// `piecesUntilItChanges` pieces the file has other words.
private actor PiecewiseFile: ManagementClient {
    private var content: Data
    private var piecesUntilItChanges: Int?
    private(set) var pages = 0
    private(set) var pieces: [Range<Int>] = []

    init(_ content: Data, piecesUntilItChanges: Int? = nil) {
        self.content = content
        self.piecesUntilItChanges = piecesUntilItChanges
    }

    private var sha256: String { SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined() }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let offset = params["offset"] as? Int ?? 0
        guard method == FedOperation.operatorFileReadRange.rawValue else {
            pages += 1
            let page = content[offset..<min(offset + 32_768, content.count)]
            return try JSONSerialization.data(withJSONObject: [
                "bytesB64": page.base64EncodedString(), "offset": offset, "nextOffset": page.endIndex,
                "eof": page.endIndex == content.count, "size": content.count, "sha256": sha256,
            ] as [String: Any])
        }
        if let left = piecesUntilItChanges {
            piecesUntilItChanges = left > 0 ? left - 1 : nil
            if left == 0 { content[0] ^= 1 }
        }
        guard params["sha256"] as? String == sha256 else {
            throw ManagementCallError(message: "The file has changed.", code: "file_changed")
        }
        let range = offset..<min(offset + (params["length"] as? Int ?? 0), content.count)
        pieces.append(range)
        return content[range]
    }
}

/// Answers each call with the next reply.
private actor ObjectReplies: ManagementClient {
    func isOperationAvailable(_ method: String) async -> Bool { method != FedOperation.operatorFileReadRange.rawValue }
    private var results: [Data]
    private(set) var calls = 0

    init(_ results: [Data]) {
        self.results = results
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls += 1
        guard !results.isEmpty else { throw ManagementCallError(message: "no reply left") }
        return results.removeFirst()
    }
}
