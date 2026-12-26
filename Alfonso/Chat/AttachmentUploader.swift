import Foundation

/// The host side of an attachment upload, as the client needs it.
///
/// A seam rather than a direct call so the driver's ordering, resume and failure
/// rules can be proved without a daemon — the same shape the rest of the app uses for
/// management calls.
protocol AttachmentStaging: Sendable {

    /// Declares an upload and gets back the terms: the id to address chunks to, the
    /// chunk size to use, and when the staged bytes expire if never committed.
    ///
    /// The host has the last word on the chunk size. What fits in one call depends on
    /// how the bytes travel, raw or as base64, and an upload that is resumed keeps the
    /// size it began with. A client guessing it can produce chunks that look valid
    /// locally and exceed the call's ceiling in transit, which fails at the framing
    /// layer rather than as a rejected call.
    func begin(sha256: String, size: Int, mime: String) async throws -> AttachmentTerms

    /// Sends one chunk. Accepted in any order; a gap is not an error.
    func append(attachmentID: String, offset: Int, bytes: Data) async throws

    /// What the host holds, used to resume without re-sending landed chunks.
    func status(attachmentID: String) async throws -> AttachmentProgress

    /// Seals the upload. The host verifies the declared digest and refuses a hole.
    func commit(attachmentID: String) async throws
}

/// The terms the host sets when an upload begins.
struct AttachmentTerms: Equatable, Sendable {
    let attachmentID: String
    let chunkBytes: Int
    /// The largest attachment this host accepts, so the client stops guessing.
    let maximumBytes: Int
    /// When staged bytes are reclaimed if the upload is never committed.
    let expiresAt: Date
}

/// What the host currently holds for an upload.
enum AttachmentProgress: Equatable, Sendable {
    /// Offsets that have landed. May contain holes while appends are in flight.
    case staged(landedOffsets: Set<Int>)
    /// The staging was reclaimed. Resuming is not possible; the upload restarts.
    case expired
}

/// Why an upload could not be completed.
///
/// Carries a sentence for each case, because these reach the reader directly: the
/// composer renders whatever a send throws, and an enum without one renders as its
/// own source text — `incomplete(code:missingOffsets:)` and a list of byte offsets,
/// in place of an explanation.
enum AttachmentUploadError: Error, Equatable, LocalizedError {
    /// The attachment is larger than this host accepts. Carries the host's ceiling
    /// so the message can name it rather than saying "too large".
    case tooLarge(size: Int, maximum: Int)
    /// Staging expired mid-upload. The caller may retry from the beginning.
    case expired
    /// The host rejected the commit. Its reason is carried verbatim: the host owns
    /// the verdict, and a digest mismatch means the assembled bytes are not the ones
    /// that were declared.
    case rejected(String)
    /// The host holds an incomplete upload and named the gaps.
    ///
    /// Distinct from a rejection because it is RECOVERABLE and the reply already says
    /// how: the missing offsets can be re-sent without another round trip to ask which
    /// they are.
    case incomplete(code: String, missingOffsets: [Int])

    var errorDescription: String? {
        errorDescription(computerName: nil)
    }

    func errorDescription(computerName: String?) -> String? {
        switch self {
        case let .tooLarge(size, maximum):
            // Both numbers, so the reader can tell how far over they are rather than
            // guessing at a smaller photograph and trying again.
            return "That file is \(Self.megabytes(size)) and the limit is "
                + "\(Self.megabytes(maximum))."
        case .expired:
            // Says what to do, because the remedy is simply to repeat the action:
            // the staged copy was cleared and a fresh attempt starts over.
            return "The upload took too long and was cleared. Try sending it again."
        case .incomplete:
            // The offsets are omitted deliberately. Which byte ranges are missing is
            // a fact for a log, and the reader's only action is the same either way.
            return "Some of the file did not arrive. Try sending it again."
        case let .rejected(reason):
            return Self.sentence(forCode: reason, computerName: computerName)
        }
    }

    /// A sentence for a daemon refusal code.
    ///
    /// An unrecognised code is reported as itself rather than as a generic failure:
    /// it is the only clue anyone will have, and hiding it behind "could not send"
    /// costs the one piece of information a report could carry.
    private static func sentence(forCode code: String, computerName: String?) -> String {
        switch code {
        case "attachment_digest_mismatch":
            return "The file arrived damaged. Try sending it again."
        case "attachment_expired":
            return "The upload took too long and was cleared. Try sending it again."
        case "attachment_unknown":
            return "\(computerName ?? "The computer") no longer has this upload. Try sending it again."
        case "attachment_too_large":
            return "\(computerName ?? "The computer") refused the file as too large."
        default:
            return code.isEmpty
                ? "\(computerName ?? "The computer") refused the file."
                : "\(computerName ?? "The computer") refused the file (\(code))."
        }
    }

    /// A byte count in a unit that stays meaningful below a megabyte.
    private static func megabytes(_ bytes: Int) -> String {
        bytes >= 1_000_000
            ? String(format: "%.1f MB", Double(bytes) / 1_000_000)
            : "\(max(1, bytes / 1_000)) KB"
    }
}

/// Drives an attachment upload: chunk, send concurrently, resume what is missing,
/// commit.
///
/// Concurrency is not an optimisation here. Chunks are round-trip bound rather than
/// bandwidth bound — on a measured relay link a large attachment is dozens of calls
/// at a fifth of a second each — so sending them one at a time turns a few seconds
/// into tens of seconds of progress bar.
struct AttachmentUploader {

    /// How many appends are in flight at once.
    ///
    /// Bounded rather than unlimited: every chunk in flight holds its bytes in
    /// memory, and the transport multiplexes one session, so beyond a small number
    /// the calls queue anyway while the memory cost keeps rising.
    static let concurrentAppends = 8

    let staging: any AttachmentStaging

    /// Uploads `data` and returns the id to reference it by.
    ///
    /// Resumes rather than restarts: the host is asked what it already holds before
    /// anything is sent, so an upload interrupted by a lost connection continues from
    /// where it stopped. That matters most on the attachments that take longest,
    /// which are exactly the ones a phone is likely to interrupt.
    ///
    /// When the bytes that arrived don't match the declared digest, the computer has
    /// dropped them all, so everything is sent once more under the same declaration.
    /// That helps only while the bytes here still are the declared ones: a file that
    /// changed on the phone meanwhile would fail the same way again.
    func upload(_ data: Data, mime: String) async throws -> String {
        let digest = AttachmentUploadPlan.digestHex(of: data)
        do {
            return try await send(data, digest: digest, mime: mime)
        } catch AttachmentUploadError.rejected(AttachmentStagingClient.digestMismatchCode)
            where AttachmentUploadPlan.digestHex(of: data) == digest {
            return try await send(data, digest: digest, mime: mime)
        }
    }

    private func send(_ data: Data, digest: String, mime: String) async throws -> String {
        let terms = try await staging.begin(sha256: digest, size: data.count, mime: mime)
        guard data.count <= terms.maximumBytes else {
            throw AttachmentUploadError.tooLarge(size: data.count, maximum: terms.maximumBytes)
        }

        let plan = AttachmentUploadPlan(totalBytes: data.count, chunkBytes: terms.chunkBytes)
        // Asked before sending, not only after a failure: begin may have resumed an
        // earlier attempt at the same digest, in which case some chunks already
        // exist and re-sending them is wasted round trips on the slowest link.
        let landed = try await landedOffsets(attachmentID: terms.attachmentID)
        try await send(plan.remainingOffsets(landed: landed), of: data, plan: plan, terms: terms)

        // Verified against the host rather than assumed from local success: an append
        // that returned without error still has to be present, and the difference
        // shows up here rather than as a digest failure at commit.
        let after = try await landedOffsets(attachmentID: terms.attachmentID)
        let stillMissing = plan.remainingOffsets(landed: after)
        if stillMissing.isEmpty == false {
            try await send(stillMissing, of: data, plan: plan, terms: terms)
        }

        do {
            try await staging.commit(attachmentID: terms.attachmentID)
        } catch let AttachmentUploadError.incomplete(_, missingOffsets) where missingOffsets.isEmpty == false {
            // The refusal names the gaps, so they can be filled directly rather than
            // asking again which they are. One retry only: a second incomplete means
            // chunks are not sticking, and repeating would loop against a host that
            // keeps giving the same answer.
            try await send(missingOffsets, of: data, plan: plan, terms: terms)
            try await staging.commit(attachmentID: terms.attachmentID)
        } catch let error as AttachmentUploadError {
            throw error
        } catch {
            // Only the computer's refusal is a rejection, named by its code. Any
            // other failure, such as a commit the computer settled as never run
            // or a dropped connection, is passed on for the send to classify:
            // turning it into a rejection would hold a message that can be sent
            // again.
            if error.storeBusyRetryDelay != nil { throw error }
            if let code = error.managementCode { throw AttachmentUploadError.rejected(code) }
            throw error
        }
        return terms.attachmentID
    }

    private func landedOffsets(attachmentID: String) async throws -> Set<Int> {
        switch try await staging.status(attachmentID: attachmentID) {
        case let .staged(offsets):
            return offsets
        case .expired:
            throw AttachmentUploadError.expired
        }
    }

    /// Sends the given offsets with bounded concurrency.
    ///
    /// A throwing task group cancels its siblings on the first failure, so a lost
    /// connection stops the upload rather than letting the remaining chunks pile up
    /// against a dead session — and what did land is recoverable, because the host
    /// tracks offsets rather than a stream position.
    private func send(
        _ offsets: [Int],
        of data: Data,
        plan: AttachmentUploadPlan,
        terms: AttachmentTerms
    ) async throws {
        guard offsets.isEmpty == false else { return }
        var pending = offsets[...]

        try await withThrowingTaskGroup(of: Void.self) { group in
            var inFlight = 0
            while inFlight < Self.concurrentAppends, let offset = pending.popFirst() {
                addAppend(offset, to: &group, data: data, plan: plan, terms: terms)
                inFlight += 1
            }
            // One completion admits one more, so the window stays full rather than
            // draining to empty between batches.
            while try await group.next() != nil {
                if let offset = pending.popFirst() {
                    addAppend(offset, to: &group, data: data, plan: plan, terms: terms)
                }
            }
        }
    }

    private func addAppend(
        _ offset: Int,
        to group: inout ThrowingTaskGroup<Void, any Error>,
        data: Data,
        plan: AttachmentUploadPlan,
        terms: AttachmentTerms
    ) {
        guard let range = plan.range(at: offset) else { return }
        let slice = Data(data[range])
        let staging = staging
        let id = terms.attachmentID
        group.addTask {
            try await staging.append(attachmentID: id, offset: offset, bytes: slice)
        }
    }
}
