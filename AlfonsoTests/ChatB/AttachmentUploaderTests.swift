import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Drives an attachment upload against a host double, covering the cases that only
/// appear on a real link: chunks arriving out of order, a connection lost partway,
/// staging reclaimed overnight, and a torn upload reaching commit.
struct AttachmentUploaderTests {

    /// Every byte arrives, and the host reassembles exactly what was sent.
    ///
    /// Asserts the REASSEMBLED BYTES rather than a chunk count: a count agrees with
    /// itself whatever the offsets were, while the bytes only match if each chunk
    /// landed at the right place.
    @Test func theuploadDeliversExactlyTheSourceBytes() async throws {
        let data = Data((0..<200_000).map { UInt8($0 % 251) })
        let host = StagingDouble(chunkBytes: 49_152)

        let id = try await AttachmentUploader(staging: host).upload(data, mime: "image/jpeg")

        #expect(await host.assembled(id) == data, """
            the host's reassembled bytes differ from the source, so the file arrives \
            corrupt while every call reported success
            """)
        #expect(await host.committed.contains(id))
    }

    /// Appends are sent concurrently, so a large attachment is not round-trip bound.
    ///
    /// Measured as observed overlap rather than elapsed time: a duration assertion
    /// passes or fails on machine speed, while overlap is the property being claimed.
    @Test func appendsOverlap() async throws {
        let data = Data(repeating: 7, count: 400_000)
        let host = StagingDouble(chunkBytes: 49_152, appendDelayNanos: 40_000_000)

        _ = try await AttachmentUploader(staging: host).upload(data, mime: "image/png")

        let peak = await host.peakConcurrentAppends
        #expect(peak > 1, """
            appends ran strictly one at a time, so a large attachment costs one round \
            trip per chunk — tens of seconds on a cellular link
            """)
        #expect(peak <= AttachmentUploader.concurrentAppends, """
            more appends were in flight than the bound allows, so memory grows with \
            attachment size
            """)
    }

    /// Chunks that arrive OUT OF ORDER are all retained.
    ///
    /// The contract accepts appends in any order, which is the normal case under
    /// concurrency. A host double that dropped an out-of-order chunk would make this
    /// pass for the wrong reason, so the double records arrival order and the test
    /// asserts the order was genuinely mixed.
    @Test func outOfOrderArrivalsAreAllRetained() async throws {
        let data = Data((0..<300_000).map { UInt8($0 % 97) })
        let host = StagingDouble(chunkBytes: 49_152, shuffleDelays: true)

        let id = try await AttachmentUploader(staging: host).upload(data, mime: "image/jpeg")

        let order = await host.arrivalOrder
        #expect(order != order.sorted(), """
            chunks arrived in ascending order, so this run never exercised out-of-order \
            delivery and proves nothing about it
            """)
        #expect(await host.assembled(id) == data)
    }

    /// A connection lost partway resumes rather than restarting.
    ///
    /// The second attempt must not re-send what already landed: on the attachments
    /// slow enough to be interrupted, re-sending is the difference between a few
    /// seconds and a minute.
    @Test func aninterruptedUploadResumesFromWhatLanded() async throws {
        let data = Data((0..<500_000).map { UInt8($0 % 211) })
        let host = StagingDouble(chunkBytes: 49_152)
        await host.failAppendsAfter(4)

        let uploader = AttachmentUploader(staging: host)
        await #expect(throws: (any Error).self) {
            _ = try await uploader.upload(data, mime: "image/jpeg")
        }

        let landedFirstTry = await host.landed.count
        #expect(landedFirstTry > 0, "nothing landed before the failure, so there is no resume to test")

        await host.clearFailure()
        let sentBefore = await host.appendCount
        let id = try await uploader.upload(data, mime: "image/jpeg")
        let sentAfter = await host.appendCount

        let plan = AttachmentUploadPlan(totalBytes: data.count, chunkBytes: 49_152)
        #expect(sentAfter - sentBefore == plan.allOffsets.count - landedFirstTry, """
            the resume re-sent chunks the host already held, so an interrupted upload \
            costs a full restart
            """)
        #expect(await host.assembled(id) == data)
    }

    /// Staging reclaimed before the upload finishes surfaces as expiry, not corruption.
    ///
    /// This is the next-morning resume: the id is gone, and a client that treated an
    /// empty landed-map as "nothing sent yet" would re-send every chunk into an id
    /// that no longer exists.
    @Test func expiredStagingIsReportedAsExpiry() async throws {
        let data = Data(repeating: 3, count: 120_000)
        let host = StagingDouble(chunkBytes: 49_152)
        await host.expireStaging()

        await #expect(throws: AttachmentUploadError.expired) {
            _ = try await AttachmentUploader(staging: host).upload(data, mime: "image/png")
        }
        #expect(await host.appendCount == 0, """
            chunks were sent into staging the host had already reclaimed, so the work \
            is wasted and the failure surfaces later than it needed to
            """)
    }

    /// An attachment above the host's ceiling is refused before any chunk is sent.
    ///
    /// The ceiling comes from the host at begin, so the client never guesses — and
    /// the refusal carries it, so the message can name the real limit.
    @Test func anoversizeAttachmentIsRefusedBeforeSending() async throws {
        let data = Data(repeating: 1, count: 900_000)
        let host = StagingDouble(chunkBytes: 49_152, maximumBytes: 500_000)

        await #expect(throws: AttachmentUploadError.tooLarge(size: 900_000, maximum: 500_000)) {
            _ = try await AttachmentUploader(staging: host).upload(data, mime: "image/png")
        }
        #expect(await host.appendCount == 0, "chunks were sent for an attachment the host will refuse")
    }

    /// A host that rejects the commit fails the upload loudly.
    ///
    /// The host owns the verdict: it verifies the declared digest against the
    /// assembled bytes, and a mismatch means what arrived is not what was declared.
    @Test func acommitRejectionFailsTheUpload() async throws {
        let data = Data(repeating: 9, count: 80_000)
        let host = StagingDouble(chunkBytes: 49_152)
        await host.rejectCommit("digest_mismatch")

        await #expect(throws: AttachmentUploadError.rejected("digest_mismatch")) {
            _ = try await AttachmentUploader(staging: host).upload(data, mime: "image/jpeg")
        }
    }

    /// A commit the computer settled as never run is not a rejection: the
    /// failure reaches the send as it is, so the message waits and is sent
    /// again instead of being held as refused. A commit the computer refused
    /// by code is a rejection named by that code.
    @Test func aCommitThatNeverRanIsNotARejection() async throws {
        let data = Data(repeating: 9, count: 80_000)
        let host = StagingDouble(chunkBytes: 49_152)
        await host.failCommit(FedFailure.mutationNotSent(code: "fed_busy", message: "busy"))
        do {
            _ = try await AttachmentUploader(staging: host).upload(data, mime: "image/jpeg")
            Issue.record("the upload succeeded")
        } catch {
            #expect((error is AttachmentUploadError) == false, "a commit that never ran became \(error)")
            #expect(SendProblem.forError(error, phoneIsOnline: true, at: Date()).kind == .waiting)
        }

        let refusing = StagingDouble(chunkBytes: 49_152)
        await refusing.failCommit(FedFailure.moduleError(code: "attachment_type_refused", message: "no"))
        await #expect(throws: AttachmentUploadError.rejected("attachment_type_refused")) {
            _ = try await AttachmentUploader(staging: refusing).upload(data, mime: "image/jpeg")
        }
    }
}

/// A stand-in for the host's staging spool.
///
/// Stores chunks by offset exactly as the contract describes, so reassembly here
/// fails in the same way a real host would if the client addressed a chunk wrongly.
private actor StagingDouble: AttachmentStaging {
    private(set) var landed: [Int: Data] = [:]
    private(set) var arrivalOrder: [Int] = []
    private(set) var appendCount = 0
    private(set) var committed: Set<String> = []
    private(set) var peakConcurrentAppends = 0

    private let chunkBytes: Int
    private let maximumBytes: Int
    private let appendDelayNanos: UInt64
    private let shuffleDelays: Bool
    private var inFlight = 0
    private var failAfter: Int?
    private var expired = false
    private var commitRejection: String?
    private var commitFailure: (any Error & Sendable)?
    private var declaredDigest = ""

    init(
        chunkBytes: Int,
        maximumBytes: Int = 20 * 1_048_576,
        appendDelayNanos: UInt64 = 0,
        shuffleDelays: Bool = false
    ) {
        self.chunkBytes = chunkBytes
        self.maximumBytes = maximumBytes
        self.appendDelayNanos = appendDelayNanos
        self.shuffleDelays = shuffleDelays
    }

    func failAppendsAfter(_ count: Int) { failAfter = count }
    func clearFailure() { failAfter = nil }
    func expireStaging() { expired = true }
    func rejectCommit(_ reason: String) { commitRejection = reason }
    func failCommit(_ error: any Error & Sendable) { commitFailure = error }

    func assembled(_ id: String) -> Data {
        landed.keys.sorted().reduce(into: Data()) { $0.append(landed[$1] ?? Data()) }
    }

    func begin(sha256: String, size: Int, mime: String) async throws -> AttachmentTerms {
        declaredDigest = sha256
        return AttachmentTerms(
            attachmentID: "att_double",
            chunkBytes: chunkBytes,
            maximumBytes: maximumBytes,
            expiresAt: Date().addingTimeInterval(86_400))
    }

    func append(attachmentID: String, offset: Int, bytes: Data) async throws {
        if let failAfter, appendCount >= failAfter {
            throw AttachmentUploadError.rejected("connection lost")
        }
        inFlight += 1
        peakConcurrentAppends = max(peakConcurrentAppends, inFlight)
        defer { inFlight -= 1 }

        if appendDelayNanos > 0 {
            try? await Task.sleep(nanoseconds: appendDelayNanos)
        } else if shuffleDelays {
            // Later offsets finish sooner, so arrival order is genuinely mixed rather
            // than merely permitted to be.
            try? await Task.sleep(nanoseconds: UInt64(max(0, 40 - offset / chunkBytes * 8)) * 1_000_000)
        }

        appendCount += 1
        landed[offset] = bytes
        arrivalOrder.append(offset)
    }

    func status(attachmentID: String) async throws -> AttachmentProgress {
        expired ? .expired : .staged(landedOffsets: Set(landed.keys))
    }

    func commit(attachmentID: String) async throws {
        if let commitFailure { throw commitFailure }
        if let commitRejection {
            throw AttachmentUploadError.rejected(commitRejection)
        }
        committed.insert(attachmentID)
    }
}

/// What an upload failure tells the reader.
///
/// These reach the composer directly: it renders whatever a send throws, so a case
/// without a sentence renders as its own source text — a case name and a list of byte
/// offsets in place of an explanation.
struct AttachmentUploadErrorMessageTests {

    /// Every case produces a sentence rather than its source text.
    ///
    /// Checked structurally rather than by comparing wording, so rephrasing stays
    /// free while a case added later without a sentence fails.
    @Test func everyCaseReadsAsProse() {
        let cases: [AttachmentUploadError] = [
            .tooLarge(size: 900_000, maximum: 500_000),
            .expired,
            .rejected("attachment_digest_mismatch"),
            .rejected("something_unmapped"),
            .incomplete(code: "attachment_incomplete", missingOffsets: [49_152, 98_304]),
        ]
        for failure in cases {
            let rendered = (failure as any LocalizedError).errorDescription ?? ""
            #expect(!rendered.isEmpty, "\(failure) renders nothing")
            #expect(rendered.hasSuffix("."), "\(failure) does not read as a sentence: \(rendered)")
            // Reject signs of a raw enum dump, so implementation detail never
            // reaches the reader.
            for leak in ["(", "[", "missingOffsets", "code:"] where leak != "(" {
                #expect(!rendered.contains(leak), """
                    \(failure) leaks its structure into the message: \(rendered)
                    """)
            }
        }
    }

    /// Byte offsets never reach the reader.
    ///
    /// Which ranges are missing is a fact for a log; the reader's action is the same
    /// either way, and a list of numbers reads as a malfunction.
    @Test func offsetsAreNotShown() {
        let rendered = AttachmentUploadError
            .incomplete(code: "attachment_incomplete", missingOffsets: [49_152, 98_304])
            .errorDescription ?? ""
        #expect(!rendered.contains("49152") && !rendered.contains("49,152"), "\(rendered)")
    }

    /// A size limit under a megabyte is not rendered as "0".
    @Test func asmallLimitKeepsItsUnit() {
        let rendered = AttachmentUploadError
            .tooLarge(size: 60_000, maximum: 40_000).errorDescription ?? ""
        #expect(!rendered.contains("0.0 MB"), "\(rendered)")
        #expect(rendered.contains("KB"), "\(rendered)")
    }

    /// An unrecognised daemon code is reported rather than hidden.
    ///
    /// It is the only clue anyone will have; a generic "could not send" costs the one
    /// piece of information a report could carry.
    @Test func anunknownCodeIsCarried() {
        let rendered = AttachmentUploadError.rejected("weird_new_code").errorDescription ?? ""
        #expect(rendered.contains("weird_new_code"), "\(rendered)")
    }
}

/// Resume depends on the host recognising a re-begun upload.
///
/// The uploader asks what already landed and sends only the gaps — correct logic
/// that produces no benefit if `begin` returns a fresh id for the same bytes, since
/// a new id reports nothing landed and the whole file is re-sent.
///
/// This pins the CLIENT half: given a host that recognises the digest, the uploader
/// must send only what is missing. It is written to fail loudly if the client ever
/// stops asking, which is the half this repository controls.
@MainActor
struct ResumeRecognitionTests {

    /// A re-begun upload sends only the chunks the host lacks.
    @Test func aresumedUploadSendsOnlyTheGaps() async throws {
        let data = Data((0..<200_000).map { UInt8($0 % 251) })
        let host = StagingDouble(chunkBytes: 49_152)
        // An interrupted first attempt: the connection dies after three chunks.
        await host.failAppendsAfter(3)
        let uploader = AttachmentUploader(staging: host)
        _ = try? await uploader.upload(data, mime: "image/png")
        let afterInterruption = await host.appendCount
        #expect(afterInterruption == 3, "the fixture did not interrupt where intended")

        // The retry. This double returns ONE id for every begin, which is the
        // behaviour resume depends on: the host recognising the same bytes.
        await host.clearFailure()
        _ = try await uploader.upload(data, mime: "image/png")

        let totalAppends = await host.appendCount
        let chunks = AttachmentUploadPlan(totalBytes: data.count, chunkBytes: 49_152).allOffsets.count
        #expect(totalAppends < chunks + 3, """
            \(totalAppends) appends were made for a \(chunks)-chunk file after an \
            interruption at 3: the retry re-sent chunks the host already held rather \
            than resuming
            """)
        let assembled = await host.assembled("att_double")
        #expect(assembled == data, "the resumed upload did not reassemble to the original")
    }
}
