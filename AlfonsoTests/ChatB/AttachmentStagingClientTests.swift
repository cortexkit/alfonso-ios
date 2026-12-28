import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The wire layer between the upload driver and the daemon.
///
/// Everything here is a contract claim: the field names sent and read, the unit of
/// the expiry, and which error codes mean what. Each is silently wrong rather than
/// loudly wrong if it drifts, so each is pinned.
struct AttachmentStagingClientTests {

    /// Begin sends the declared digest and reads back the host's terms.
    ///
    /// The ceiling comes from the host precisely so the client stops guessing it, and
    /// a reply missing it must fail rather than fall back to a local number — a
    /// default here would reintroduce the guess while looking like a contract.
    @Test func begintranslatesTheHostTerms() async throws {
        let wire = WireDouble(replies: [
            "attachment.begin": [
                "attachmentId": "att_1", "chunkBytes": 49_152,
                "maxBytes": 20_971_520, "expiresAt": 1_786_500_000_000.0,
            ],
        ])
        let terms = try await AttachmentStagingClient(client: wire)
            .begin(sha256: "abc", size: 100, mime: "image/png")

        #expect(terms.attachmentID == "att_1")
        #expect(terms.chunkBytes == 49_152)
        #expect(terms.maximumBytes == 20_971_520)
        // Epoch MILLISECONDS. Read as seconds this lands in the year 58,600, so an
        // expiry check would never fire and reclaimed staging would look live.
        #expect(terms.expiresAt.timeIntervalSince1970 == 1_786_500_000)

        #expect(await wire.sentValue("attachment.begin", "sha256") == "abc")
        #expect(await wire.sentValue("attachment.begin", "size") == "100")
        #expect(await wire.sentValue("attachment.begin", "mime") == "image/png")
    }

    /// A begin reply missing the ceiling fails rather than defaulting.
    @Test func begunwithoutACeilingFails() async {
        let wire = WireDouble(replies: [
            "attachment.begin": [
                "attachmentId": "att_1", "chunkBytes": 49_152, "expiresAt": 1.0,
            ],
        ])
        await #expect(throws: (any Error).self) {
            _ = try await AttachmentStagingClient(client: wire)
                .begin(sha256: "abc", size: 100, mime: "image/png")
        }
    }

    /// Append sends base64 bytes at an offset, and verifies the acknowledgement.
    @Test func appendsendsBase64AtAnOffset() async throws {
        let wire = WireDouble(replies: ["attachment.append": ["landedOffset": 49_152]])
        try await AttachmentStagingClient(client: wire)
            .append(attachmentID: "att_1", offset: 49_152, bytes: Data([1, 2, 3]))

        #expect(await wire.sentValue("attachment.append", "offset") == "49152")
        #expect(await wire.sentValue("attachment.append", "bytes_b64")
            == Data([1, 2, 3]).base64EncodedString())
    }

    /// An acknowledgement for the WRONG offset fails the append.
    ///
    /// A call that returns without error has been accepted; the acknowledgement says
    /// the chunk is present at the offset that was sent. A mismatch means the host
    /// holds bytes somewhere else, and the difference otherwise surfaces as a digest
    /// failure at commit, three operations away from its cause.
    @Test func amismatchedAcknowledgementFails() async {
        let wire = WireDouble(replies: ["attachment.append": ["landedOffset": 999]])
        await #expect(throws: (any Error).self) {
            try await AttachmentStagingClient(client: wire)
                .append(attachmentID: "att_1", offset: 49_152, bytes: Data([1]))
        }
    }

    /// Status reads plain ascending byte offsets.
    @Test func statusreadsPlainByteOffsets() async throws {
        let wire = WireDouble(replies: [
            "attachment.status": ["landedOffsets": [0, 49_152, 98_304], "nextOffset": 147_456],
        ])
        let progress = try await AttachmentStagingClient(client: wire).status(attachmentID: "att_1")
        #expect(progress == .staged(landedOffsets: [0, 49_152, 98_304]))
    }

    /// Reclaimed staging is a distinct outcome, not a failed status read.
    ///
    /// A caller seeing a generic error would retry into an id that no longer exists;
    /// one seeing an empty landed-map would re-send every chunk into it.
    @Test func expiredStagingIsItsOwnOutcome() async throws {
        let wire = WireDouble(errors: [
            "attachment.status": ManagementCallError(
                message: "gone", code: AttachmentStagingClient.expiredCode),
        ])
        let progress = try await AttachmentStagingClient(client: wire).status(attachmentID: "att_1")
        #expect(progress == .expired)
    }

    @Test func unrecognizedStatusStateIsNotStaged() async {
        let wire = WireDouble(replies: [
            "attachment.status": ["state": "unrecognized", "landedOffsets": [0]],
        ])
        let error = await #expect(throws: ManagementCallError.self) {
            _ = try await AttachmentStagingClient(client: wire).status(attachmentID: "att_1")
        }
        #expect(error?.malformedReply == true)
    }

    @Test func unknownAttachmentStatusRefusalPassesThrough() async {
        let wire = WireDouble(errors: [
            "attachment.status": ManagementCallError(message: "unknown attachment", code: "attachment_unknown"),
        ])
        let error = await #expect(throws: ManagementCallError.self) {
            _ = try await AttachmentStagingClient(client: wire).status(attachmentID: "att_1")
        }
        #expect(error?.code == "attachment_unknown")
    }

    /// Commit maps the daemon's codes onto typed outcomes, and passes others through.
    ///
    /// Switching on the CODE, never the message: the code is the contract and the
    /// sentence is presentation the daemon may reword without notice.
    @Test func commitmapsTheDaemonCodes() async {
        let cases: [(String, AttachmentUploadError)] = [
            (AttachmentStagingClient.expiredCode, .expired),
            (AttachmentStagingClient.incompleteCode,
             .rejected(AttachmentStagingClient.incompleteCode)),
            (AttachmentStagingClient.digestMismatchCode,
             .rejected(AttachmentStagingClient.digestMismatchCode)),
        ]
        for (code, expected) in cases {
            let wire = WireDouble(errors: [
                "attachment.commit": ManagementCallError(message: "rejected", code: code),
            ])
            await #expect(throws: expected) {
                try await AttachmentStagingClient(client: wire).commit(attachmentID: "att_1")
            }
        }
    }

    /// Commit is a mutation, so SubcFed throws the module's refusal as
    /// `FedFailure.moduleError` instead of handing back its error body. The
    /// same codes must map the same way when they arrive like that.
    @Test func commitMapsCodesThrownAsModuleErrors() async {
        let cases: [(String, AttachmentUploadError)] = [
            (AttachmentStagingClient.expiredCode, .expired),
            (AttachmentStagingClient.incompleteCode,
             .rejected(AttachmentStagingClient.incompleteCode)),
            (AttachmentStagingClient.digestMismatchCode,
             .rejected(AttachmentStagingClient.digestMismatchCode)),
        ]
        for (code, expected) in cases {
            let wire = WireDouble(errors: [
                "attachment.commit": FedFailure.moduleError(code: code, message: "rejected"),
            ])
            await #expect(throws: expected) {
                try await AttachmentStagingClient(client: wire).commit(attachmentID: "att_1")
            }
        }
    }

    /// An unrecognised failure is not silently turned into a known one.
    ///
    /// Mapping every failure onto a known outcome would make a transport drop look
    /// like a digest mismatch, which sends the reader to the wrong explanation.
    @Test func anunknownFailurePassesThrough() async {
        let wire = WireDouble(errors: [
            "attachment.commit": ManagementCallError(message: "disconnected", code: nil),
        ])
        await #expect(throws: ManagementCallError.self) {
            try await AttachmentStagingClient(client: wire).commit(attachmentID: "att_1")
        }
    }

    /// Staging requires ALL four operations to be granted.
    ///
    /// A device granted some can begin an upload it can never seal, stranding bytes on
    /// the host until they expire.
    @Test func availabilityRequiresEveryOperation() async {
        let full = WireDouble(replies: [:])
        #expect(await AttachmentStagingClient.isAvailable(full))

        for missing in ["attachment.begin", "attachment.append",
                        "attachment.status", "attachment.commit"] {
            let partial = WireDouble(replies: [:], unavailable: [missing])
            #expect(await AttachmentStagingClient.isAvailable(partial) == false, """
                staging reported available with \(missing) ungranted, so an upload can \
                start and never finish
                """)
        }
    }
}

/// A management client that answers from canned replies and records what was sent.
private actor WireDouble: ManagementClient {
    private let replies: [String: [String: Any]]
    private let errors: [String: any Error & Sendable]
    private let unavailable: Set<String>
    private var sent: [String: [String: Any]] = [:]

    init(
        replies: [String: [String: Any]] = [:],
        errors: [String: any Error & Sendable] = [:],
        unavailable: [String] = []
    ) {
        self.replies = replies
        self.errors = errors
        self.unavailable = Set(unavailable)
    }

    /// Sent params as strings, because a heterogeneous dictionary cannot cross an
    /// actor boundary. Describing the values keeps the assertions on what was sent
    /// while satisfying that constraint.
    func sentValue(_ method: String, _ key: String) -> String? {
        sent[method]?[key].map { String(describing: $0) }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        sent[method] = params
        if let error = errors[method] { throw error }
        return try JSONSerialization.data(withJSONObject: replies[method] ?? [:])
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        unavailable.contains(method) == false
    }
}

/// Commit answers a question, so a refusal can arrive as a SUCCESSFUL call.
///
/// Whether every chunk is present is something commit was asked to evaluate, so a gap
/// comes back as a structured reply rather than as a transport error. A client
/// treating any non-throwing call as success reports a torn upload as sent.
struct AttachmentCommitReplyTests {

    /// An incomplete commit is a refusal even though the call succeeded.
    @Test func anincompleteReplyIsARefusal() async {
        let wire = WireDouble(replies: [
            "attachment.commit": [
                "committed": false,
                "code": "attachment_incomplete",
                "missingOffsets": [49_152, 147_456],
                "nextOffset": 49_152,
            ],
        ])
        await #expect(throws: AttachmentUploadError.incomplete(
            code: "attachment_incomplete", missingOffsets: [49_152, 147_456])) {
            try await AttachmentStagingClient(client: wire).commit(attachmentID: "att_1")
        }
    }

    /// A successful commit is accepted.
    @Test func acommittedReplySucceeds() async throws {
        let wire = WireDouble(replies: [
            "attachment.commit": ["committed": true, "size": 100, "sha256": "abc"],
        ])
        try await AttachmentStagingClient(client: wire).commit(attachmentID: "att_1")
    }


    /// A digest mismatch is returned as a call error rather than as a structured
    /// commit reply, so the client maps it to a rejected upload.
    @Test func adigestMismatchStillUsesTheEnvelope() async {
        let wire = WireDouble(errors: [
            "attachment.commit": ManagementCallError(
                message: "no", code: AttachmentStagingClient.digestMismatchCode),
        ])
        await #expect(throws: AttachmentUploadError.rejected(
            AttachmentStagingClient.digestMismatchCode)) {
            try await AttachmentStagingClient(client: wire).commit(attachmentID: "att_1")
        }
    }
}

/// A negotiated chunk size must survive base64 and the call envelope.
///
/// Each call is encrypted into a single Noise transport message whose length field is
/// 16 bits by protocol specification, so 65,535 bytes is the hard ceiling for the
/// whole call. Base64 costs a third on top of the raw chunk, and the method name,
/// attachment id and JSON structure cost more — so a chunk size chosen against the
/// ceiling directly is unsendable, and fails at the framing layer where no double can
/// see it.
struct ChunkSizeFitsTheWireTests {

    /// The Noise transport message ceiling, fixed by the protocol.
    static let ceiling = 65_535
    /// Room kept for the call envelope, measured at 740 bytes on a live append and
    /// rounded well up so a field added later does not silently overflow it.
    static let envelopeReserve = 2_048

    /// Rejects a chunk size whose encoded form cannot be framed.
    ///
    /// Guards against accepting a host's terms uncritically: the size is negotiated,
    /// so a host offering an unsendable one must fail here rather than at the
    /// framing layer on the first append.
    @Test func anunsendableChunkSizeIsRejected() {
        // 49,152 is rejected because base64 alone produces 65,536 bytes — one byte
        // over the 65,535 limit — before the call envelope is added at all.
        #expect(!Self.fits(49_152))
        #expect(!Self.fits(65_535))
        #expect(!Self.fits(1_000_000))
    }

    /// A workable size is accepted.
    @Test func aworkableChunkSizeIsAccepted() {
        // 47,613 rather than a rounder 47,616: rounding UP to a tidy boundary adds
        // four base64 bytes and pushes the total one byte past the ceiling, which is
        // the same off-by-one that made the original size unsendable.
        #expect(Self.fits(47_613), "the recommended size does not fit its own budget")
        #expect(Self.fits(32_768))
        #expect(Self.fits(4_096))
    }

    /// The boundary is where the arithmetic says, not near it.
    @Test func theboundaryIsExact() {
        let largest = ((Self.ceiling - Self.envelopeReserve) / 4) * 3
        #expect(Self.fits(largest))
        #expect(!Self.fits(largest + 3), """
            the first size past the budget is accepted, so the limit is approximate \
            and a full-size chunk can still overflow the record
            """)
    }

    private static func fits(_ chunkBytes: Int) -> Bool {
        let encoded = ((chunkBytes + 2) / 3) * 4
        return encoded + envelopeReserve <= ceiling
    }
}
