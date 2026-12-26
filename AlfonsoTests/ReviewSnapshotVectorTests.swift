import CryptoKit
import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

/// Prefrontal's review-history samples, `review-snapshots-v1`, and the reads behind
/// an earlier version's text.
enum SnapshotVectors {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/review-snapshots-v1")
    static let firstSha = "d2725e79a450c49dd540b513b0ef9065b20c27edeeea273280494edbcd84ad88"
    static let revisedSha = "ab10d762e6b32a27e192a82f9a58bfa21740feb5d86d71dbed70745131205832"
    static let oversizedSha = "c443bedc371a412937057335440b956ef28441394e67a3743cf66cc7072d8573"
    static let missingSha = "82d0cf20313a1403e7dfb77cede36b4e0b74eb648918d505f252cc6bc456429e"
    /// snapshot.bin as text: a CRLF after the heading and a NUL before the
    /// final LF.
    static let firstText = "# Reviewed document\r\nExact bytes, including NUL: \u{0}\n"

    static func data(_ file: String, _ path: [String] = []) throws -> Data {
        var value = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent(file)))
        for key in path { value = try #require((value as? [String: Any])?[key]) }
        return try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }

    static func review() throws -> DocumentReview {
        try JSONDecoder().decode(DocumentReview.self, from: data("review-get.json", ["reply"]))
    }

    static var snapshotBytes: Data {
        get throws { try Data(contentsOf: directory.appendingPathComponent("snapshot.bin")) }
    }

    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// An `artifact.stat` reply for `bytes`.
    static func stat(_ bytes: Data, sha256: String? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "size": bytes.count, "sealed": true, "sha256": sha256 ?? hex(bytes),
            "mime": "application/octet-stream", "title": "review file snapshot",
        ])
    }

    /// A version whose copy is stored as `artifact`, holding `bytes`.
    static func version(_ bytes: Data, artifact: String = "<copy>", round: Int = 1) -> ReviewHistory.Version {
        ReviewHistory.Version(sha256: hex(bytes), rounds: [round], createdAtMs: .milliseconds(Int64(round)),
                              snapshot: .stored(artifactId: artifact, sha256: hex(bytes), sizeBytes: bytes.count),
                              notes: [])
    }
}

@MainActor
struct ReviewSnapshotVectorTests {
    // MARK: Provenance

    @Test func snapshotSamplesArePinnedToTheirManifest() throws {
        let digests = [
            "README.md": "ff4c9fc8bc713780972abc8de39e590e710cd76eb5c866c8b1a42a4a0a303278",
            "SHA256SUMS": "7f1e9bc1f03cd34e13c4e16cae014be9b9733fa08e973d1d813a671a6a015b3f",
            "artifact-read-range.json": "4ba9e5f14359a2f25184685226cb0e41efb1825721abb318d091e4ae4ba647f8",
            "artifact-stat.json": "b7d833f1b0edbc11314a92814823c1916aee9e5b48131222a953703d2b0627bc",
            "review-get.json": "c1e7a6d6d08106af1a8e648a27e37d855c10e5814bbc10917e305692a42b0bfa",
            "snapshot.bin": "d2725e79a450c49dd540b513b0ef9065b20c27edeeea273280494edbcd84ad88",
        ]
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: SnapshotVectors.directory.path)) == Set(digests.keys),
                "review-snapshots-v1 holds a file that isn't pinned, or lacks one that is")
        for (name, expected) in digests {
            let data = try Data(contentsOf: SnapshotVectors.directory.appendingPathComponent(name))
            #expect(SnapshotVectors.hex(data) == expected, "\(name) changed")
        }
        let manifest = try String(contentsOf: SnapshotVectors.directory.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = manifest.split(separator: "\n")
        // Every file except the README and the manifest itself is listed.
        #expect(lines.count == 4)
        for line in lines {
            let fields = line.split(whereSeparator: \.isWhitespace)
            #expect(fields.count == 2)
            #expect(digests[String(fields[1])] == String(fields[0]))
        }
    }

    // MARK: Decoding

    /// The five rounds of prefrontal's history sample decode as a stored copy, the
    /// same copy reused, a changed version's copy, one too large to keep, and
    /// one unavailable because the file couldn't be read.
    @Test func eachRoundsCopyDecodesFromCoresHistorySample() throws {
        let rounds = try SnapshotVectors.review().rounds
        #expect(rounds.map { $0.snapshot?.copy } == [
            .stored(artifactId: "<snapshot-artifact-1>", sha256: SnapshotVectors.firstSha, sizeBytes: 51),
            .stored(artifactId: "<snapshot-artifact-1>", sha256: SnapshotVectors.firstSha, sizeBytes: 51),
            .stored(artifactId: "<snapshot-artifact-2>", sha256: SnapshotVectors.revisedSha, sizeBytes: 46),
            .tooLarge(sizeBytes: 20_971_521),
            .unavailable(.fileUnreadable),
        ])
        for round in rounds {
            if case let .stored(_, sha256, _)? = round.snapshot?.copy {
                #expect(round.hasSnapshot)
                #expect(sha256 == round.version)
            } else {
                #expect(!round.hasSnapshot)
            }
        }
    }

    /// The attachment, file and diff review samples' rounds decode with their
    /// copies; the diff sample's copy has marker values for its size and
    /// checksum, and so reads as no copy.
    @Test func everyReviewSamplesRoundsCarryTheirCopy() throws {
        let attachment = try ReviewVectors.decode(DocumentReview.self, "artifact-get.json", ["reply"])
        #expect(attachment.rounds.map { $0.snapshot?.copy } == [
            .stored(artifactId: "<artifact-1>", sha256: AttachmentVectors.firstSha, sizeBytes: 47_613),
            .stored(artifactId: "<artifact-1>", sha256: AttachmentVectors.laterSha, sizeBytes: 47_628),
        ])
        let file = try ReviewVectors.decode(DocumentReview.self, "second-round.json", ["round", "reply", "review"])
        #expect(file.rounds.map { $0.snapshot?.copy } == [.unavailable(.fileUnreadable), .unavailable(.fileUnreadable)])
        let diff = try ReviewVectors.decode(ReviewRoundReceipt.self, "diff-review.json", ["create", "reply"])
        let diffCopy = try #require(diff.review.rounds.first?.snapshot)
        #expect(diffCopy.state == "stored" && diffCopy.artifactId == "<diff-snapshot-artifact>")
        #expect(diffCopy.sizeBytes == nil)
        #expect(diffCopy.copy == .none)
    }

    /// A state this app doesn't know is no copy; a reason it doesn't know is
    /// still unavailable, for an unnamed reason.
    @Test func unknownStatesAndReasonsReadCautiously() throws {
        func copy(_ json: String) throws -> ReviewSnapshotCopy {
            try JSONDecoder().decode(ReviewSnapshot.self, from: Data(json.utf8)).copy
        }
        #expect(try copy(#"{"state":"archived","artifactId":"a","sha256":"b","sizeBytes":1}"#) == .none)
        #expect(try copy(#"{"state":"unavailable","reason":"disk_full"}"#) == .unavailable(.other("disk_full")))
        #expect(try copy(#"{"state":"unavailable"}"#) == .unavailable(.other(nil)))
        #expect(try copy(#"{"state":"unavailable","reason":"remote_computer"}"#) == .unavailable(.remoteComputer))
        #expect(try copy(#"{"state":"unavailable","reason":"version_mismatch"}"#) == .unavailable(.versionMismatch))
        #expect(try copy(#"{"state":"unavailable","reason":"not_captured"}"#) == .unavailable(.notCaptured))
        #expect(try copy(#"{"state":"stored","sha256":"b","sizeBytes":1}"#) == .none)
        #expect(try copy(#"{"state":"too_large"}"#) == .tooLarge(sizeBytes: nil))
    }

    // MARK: History

    /// Prefrontal's history sample makes four versions: rounds 1 and 2 name one
    /// version and share its copy, then a changed version, one too large to
    /// keep and one that couldn't be read, which is the current version.
    @Test func coresHistorySampleMakesFourVersions() throws {
        let review = try SnapshotVectors.review()
        let history = ReviewHistory(review: review)
        #expect(history.versions.map(\.rounds) == [[1, 2], [3], [4], [5]])
        #expect(history.versions.map(\.sha256) == [SnapshotVectors.firstSha, SnapshotVectors.revisedSha,
                                                    SnapshotVectors.oversizedSha, SnapshotVectors.missingSha])
        #expect(history.versions.map(\.snapshot) == [
            .stored(artifactId: "<snapshot-artifact-1>", sha256: SnapshotVectors.firstSha, sizeBytes: 51),
            .stored(artifactId: "<snapshot-artifact-2>", sha256: SnapshotVectors.revisedSha, sizeBytes: 46),
            .tooLarge(sizeBytes: 20_971_521),
            .unavailable(.fileUnreadable),
        ])
        #expect(history.versions.map(\.createdAtMs) == Array(repeating: .marker("<served-at>"), count: 4))
        #expect(history.current?.sha256 == review.subject.sha256)
        #expect(history.current?.rounds == [5])
        #expect(history.versions.allSatisfy { $0.notes.isEmpty })
    }

    // MARK: Reading a version

    /// The first version reads through prefrontal's own stat and range samples:
    /// the requests match theirs, and the text keeps the copy's CRLF and NUL
    /// byte for byte. A second read of it comes from memory.
    @Test func theFirstVersionReadsThroughCoresStatAndRangeSamples() async throws {
        let client = ReviewTestClient([
            .data(try SnapshotVectors.data("artifact-stat.json", ["reply", "result"])),
            .data(try SnapshotVectors.snapshotBytes),
        ])
        let texts = ReviewVersionTexts(computer: ReviewVectors.computer, client: client)
        let first = try #require(ReviewHistory(review: try SnapshotVectors.review()).versions.first)
        let text = try await texts.text(of: first)
        #expect(text == SnapshotVectors.firstText)
        #expect(Data(text.utf8) == (try SnapshotVectors.snapshotBytes))
        #expect(try await texts.text(of: first) == text)
        let calls = await client.calls
        #expect(calls.count == 2)
        try ReviewVectors.expectSnapshotRequest(calls[0], file: "artifact-stat.json")
        try ReviewVectors.expectSnapshotRequest(calls[1], file: "artifact-read-range.json")
    }

    /// A version with no copy is refused before anything is asked for, each
    /// state and reason in its own plain sentence that names no code and no
    /// kind of computer.
    @Test func versionsWithoutACopyAreRefusedInTheirOwnSentences() async throws {
        let client = ReviewTestClient([])
        let texts = ReviewVersionTexts(computer: ReviewVectors.computer, client: client)
        let history = ReviewHistory(review: try SnapshotVectors.review())
        for version in history.versions.suffix(2) {
            await #expect(throws: ReviewVersionTextError.noCopy(version.snapshot)) {
                _ = try await texts.text(of: version)
            }
        }
        #expect(await client.calls.isEmpty)
        let refusals: [ReviewVersionTextError] = [
            .noCopy(.tooLarge(sizeBytes: 20_971_521)), .noCopy(.unavailable(.fileUnreadable)),
            .noCopy(.unavailable(.remoteComputer)), .noCopy(.unavailable(.versionMismatch)),
            .noCopy(.unavailable(.notCaptured)), .noCopy(.unavailable(.other("disk_full"))), .noCopy(.none),
            .mismatch, .notText, .unreachable, .refused(code: "artifact_unknown"), .refused(code: "forbidden"),
            .refused(code: "something_new"), .interrupted,
        ]
        let sentences = refusals.map(\.sentence)
        #expect(Set(sentences.prefix(7)).count == 7)
        for sentence in sentences {
            #expect(!sentence.contains("Mac"), "\(sentence)")
            #expect(!sentence.contains("_"), "\(sentence)")
            #expect(sentence.hasSuffix("."), "\(sentence)")
        }
    }

    /// Bytes that aren't the version are refused: a record naming another
    /// version, a size other than the record's, and bytes whose checksum
    /// isn't the version's even though the computer's own checksum agrees.
    @Test func aCopyThatIsntTheVersionIsRefused() async throws {
        let bytes = try SnapshotVectors.snapshotBytes
        let first = SnapshotVectors.version(bytes, artifact: "<snapshot-artifact-1>")
        let otherVersion = ReviewHistory.Version(sha256: SnapshotVectors.revisedSha, rounds: [1], createdAtMs: .milliseconds(1),
                                                 snapshot: first.snapshot, notes: [])
        let quiet = ReviewTestClient([])
        await #expect(throws: ReviewVersionTextError.mismatch) {
            _ = try await ReviewVersionTexts(computer: ReviewVectors.computer, client: quiet).text(of: otherVersion)
        }
        #expect(await quiet.calls.isEmpty)

        let shorter = ReviewHistory.Version(sha256: first.sha256, rounds: [1], createdAtMs: .milliseconds(1),
                                            snapshot: .stored(artifactId: "<snapshot-artifact-1>", sha256: first.sha256, sizeBytes: 50),
                                            notes: [])
        let sized = ReviewTestClient([.data(try SnapshotVectors.stat(bytes)), .data(bytes)])
        await #expect(throws: ReviewVersionTextError.mismatch) {
            _ = try await ReviewVersionTexts(computer: ReviewVectors.computer, client: sized).text(of: shorter)
        }

        var altered = bytes
        altered[0] = UInt8(ascii: "!")
        let tampered = ReviewTestClient([.data(try SnapshotVectors.stat(altered)), .data(altered)])
        await #expect(throws: ReviewVersionTextError.mismatch) {
            _ = try await ReviewVersionTexts(computer: ReviewVectors.computer, client: tampered).text(of: first)
        }
    }

    /// Bytes that aren't UTF-8 are refused as not text; a NUL is text.
    @Test func onlyUTF8TextIsShown() async throws {
        let invalid = Data([0x23, 0x20, 0xFF, 0xFE, 0x0A])
        let client = ReviewTestClient([.data(try SnapshotVectors.stat(invalid)), .data(invalid)])
        await #expect(throws: ReviewVersionTextError.notText) {
            _ = try await ReviewVersionTexts(computer: ReviewVectors.computer, client: client)
                .text(of: SnapshotVectors.version(invalid))
        }
        #expect(throws: ReviewVersionTextError.notText) { _ = try ReviewVersionTexts.text(Data([0xC3])) }
        #expect(try ReviewVersionTexts.text(Data([0x61, 0x00, 0x0D, 0x0A])) == "a\u{0}\r\n")
        #expect(try ReviewVersionTexts.text(Data([0xEF, 0xBB, 0xBF, 0x61])).utf8.count == 4)
    }

    /// The computer's refusal and silence are each said plainly.
    @Test func readFailuresBecomePlainReasons() async throws {
        let bytes = Data("text\n".utf8)
        let refused = ReviewTestClient([.failure(.moduleError(code: "artifact_unknown", message: "gone", detail: nil))])
        await #expect(throws: ReviewVersionTextError.refused(code: "artifact_unknown")) {
            _ = try await ReviewVersionTexts(computer: ReviewVectors.computer, client: refused).text(of: SnapshotVectors.version(bytes))
        }
        let dropped = ReviewTestClient([.data(try SnapshotVectors.stat(bytes)), .lost])
        await #expect(throws: ReviewVersionTextError.interrupted) {
            _ = try await ReviewVersionTexts(computer: ReviewVectors.computer, client: dropped).text(of: SnapshotVectors.version(bytes))
        }
    }

    /// A question's attachment keeps one artifact id while its bytes change,
    /// as prefrontal's attachment samples show. Text read for one version is never
    /// given for another version under the same id; that id's current bytes
    /// are read again and refused for the older version.
    @Test func oneArtifactIDsTextIsCachedOnlyForItsOwnVersion() async throws {
        let older = Data("First phase.\n".utf8)
        let newer = Data("First phase.\nSecond phase.\n".utf8)
        let client = ReviewTestClient([
            .data(try SnapshotVectors.stat(newer)), .data(newer),
            .data(try SnapshotVectors.stat(newer)), .data(newer),
        ])
        let texts = ReviewVersionTexts(computer: ReviewVectors.computer, client: client)
        let later = SnapshotVectors.version(newer, artifact: "<artifact-1>", round: 2)
        #expect(try await texts.text(of: later) == "First phase.\nSecond phase.\n")
        await #expect(throws: ReviewVersionTextError.mismatch) {
            _ = try await texts.text(of: SnapshotVectors.version(older, artifact: "<artifact-1>", round: 1))
        }
        #expect(await client.calls.count == 4)
        #expect(try await texts.text(of: later) == "First phase.\nSecond phase.\n")
        #expect(await client.calls.count == 4)
    }
}

extension ReviewVectors {
    /// Checks a call against a review-snapshots-v1 sample's request.
    static func expectSnapshotRequest(_ call: ReviewTestClient.Call, file: String) throws {
        let request = try JSONDecoder().decode(JSONValue.self, from: SnapshotVectors.data(file, ["request"]))
        #expect(JSONValue.object(["method": .string(call.method), "params": try json(call.params)]) == request)
    }
}
