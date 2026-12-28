import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Chunking and resume arithmetic for an attachment upload.
///
/// The transport cannot carry an attachment in one call, so the client sends it as
/// offset-addressed chunks and asks the host which of them landed before continuing.
/// The rules that matter are the boundary ones: a short final chunk, arrival in any
/// order, and a resume that neither skips nor repeats.
struct AttachmentUploadPlanTests {

    /// The final chunk is short when the size is not a whole multiple.
    ///
    /// Assumes nothing about the total being divisible: the common case is a
    /// remainder, and a plan that emitted equal chunks would either truncate the tail
    /// or send padding the declared digest does not cover.
    @Test func thefinalChunkIsShort() {
        let plan = AttachmentUploadPlan(totalBytes: 100_000, chunkBytes: 49_152)
        #expect(plan.allOffsets == [0, 49_152, 98_304])

        let last = plan.range(at: 98_304)
        #expect(last == 98_304..<100_000, "the final chunk runs past the declared size")
        #expect(last?.count == 1_696)
    }

    /// An exact multiple produces no empty trailing chunk.
    @Test func anexactMultipleHasNoEmptyTail() {
        let plan = AttachmentUploadPlan(totalBytes: 98_304, chunkBytes: 49_152)
        #expect(plan.allOffsets == [0, 49_152], """
            an exact multiple produced a trailing offset at the end of the data, which \
            is a zero-length chunk the host must then special-case
            """)
    }

    /// Chunks that landed OUT OF ORDER still count as coverage.
    ///
    /// Appends are sent concurrently and the host accepts them in any order, so a
    /// resume routinely sees a landed set with holes in the middle. Treating arrival
    /// order as meaningful would re-send chunks that are already there.
    @Test func outOfOrderLandingsCountAsCoverage() {
        let plan = AttachmentUploadPlan(totalBytes: 200_000, chunkBytes: 49_152)
        // Third and first landed; second and fourth did not.
        let landed: Set<Int> = [98_304, 0]
        #expect(plan.remainingOffsets(landed: landed) == [49_152, 147_456, 196_608], """
            resume ignored a landed chunk because an earlier one is missing, so \
            concurrent uploads re-send work that already arrived
            """)
    }

    /// A resume neither skips nor repeats: remaining plus landed is the whole file.
    @Test func aresumeCoversExactlyTheMissingChunks() {
        let plan = AttachmentUploadPlan(totalBytes: 3_857_267, chunkBytes: 49_152)
        let all = Set(plan.allOffsets)
        // A cellular drop partway through a concurrent upload: a ragged front.
        let landed = Set(plan.allOffsets.enumerated().compactMap { $0.offset % 3 == 0 ? $0.element : nil })
        let remaining = Set(plan.remainingOffsets(landed: landed))

        #expect(remaining.isDisjoint(with: landed), "a landed chunk is queued for re-sending")
        #expect(remaining.union(landed) == all, """
            landed and remaining together do not cover the file, so the commit will \
            fail on a hole the client believed it had filled
            """)
    }

    /// A landed offset that is not part of this plan is not trusted as coverage.
    ///
    /// The property comes from iterating the plan's offsets rather than the reported
    /// set: a misaligned or out-of-range entry matches no chunk, so it can neither
    /// mark one covered nor introduce one. Pinned because the natural rewrite —
    /// filtering the reported set — loses it, and the loss shows up only as a digest
    /// failure at commit.
    @Test func agarbageLandedOffsetDoesNotCoverAChunk() {
        let plan = AttachmentUploadPlan(totalBytes: 100_000, chunkBytes: 49_152)
        // Misaligned, and past the end.
        let landed: Set<Int> = [1, 49_153, 500_000]
        #expect(plan.remainingOffsets(landed: landed) == [0, 49_152, 98_304], """
            an offset outside the plan was accepted as coverage, so a real chunk is \
            never sent
            """)

        // The count is the plan's, not the report's: three bad entries cannot make a
        // three-chunk upload look larger or smaller than it is.
        #expect(plan.remainingOffsets(landed: []).count == plan.allOffsets.count)
        #expect(plan.remainingOffsets(landed: landed).allSatisfy { plan.range(at: $0) != nil }, """
            a returned offset does not name a real chunk of this attachment
            """)
    }

    /// Completeness is exactly full coverage.
    @Test func completenessRequiresEveryChunk() {
        let plan = AttachmentUploadPlan(totalBytes: 100_000, chunkBytes: 49_152)
        #expect(!plan.isComplete(landed: [0, 49_152]), """
            an upload missing its final short chunk reports complete, so the client \
            commits a torn file
            """)
        #expect(plan.isComplete(landed: [0, 49_152, 98_304]))
    }

    /// A zero-length or unsized plan produces no chunks rather than crashing.
    @Test func adegenerateePlanProducesNoChunks() {
        #expect(AttachmentUploadPlan(totalBytes: 0, chunkBytes: 49_152).allOffsets.isEmpty)
        #expect(AttachmentUploadPlan(totalBytes: 100, chunkBytes: 0).allOffsets.isEmpty)
        #expect(AttachmentUploadPlan(totalBytes: 100, chunkBytes: 0).range(at: 0) == nil)
    }

    /// The declared digest is taken over the bytes that will actually be sent.
    ///
    /// Compared against an independently computed value rather than against another
    /// call of the same function, which would agree with itself no matter what it
    /// hashed.
    @Test func thedigestCoversTheSentBytes() {
        let data = Data((0..<200_000).map { UInt8($0 % 251) })
        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(AttachmentUploadPlan.digestHex(of: data) == expected)

        // And the chunks reassemble to exactly those bytes.
        let plan = AttachmentUploadPlan(totalBytes: data.count, chunkBytes: 49_152)
        var rebuilt = Data()
        for offset in plan.allOffsets {
            let range = try! #require(plan.range(at: offset))
            rebuilt.append(data[range])
        }
        #expect(AttachmentUploadPlan.digestHex(of: rebuilt) == expected, """
            the chunks do not reassemble to the digested bytes, so the host's check at \
            commit will reject an upload the client sent correctly
            """)
    }
}
