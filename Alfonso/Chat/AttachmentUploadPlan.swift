import CryptoKit
import Foundation

/// Splits an attachment into offset-addressed chunks and works out which of them
/// still need sending.
///
/// One call carries only so many bytes: about 64 KiB when they are part of its JSON,
/// and as many as the operation declares when they travel raw behind it. So an
/// attachment crosses as several calls. Chunks are addressed by byte offset rather than by index: offsets survive a resume
/// against a host that landed them in a different order, and an index would have to
/// be reinterpreted against a chunk size that is negotiated per upload.
///
/// Pure by design. The wire calls are a thin layer above this, so the ordering and
/// resume rules can be proved without a daemon.
struct AttachmentUploadPlan: Equatable {

    /// Total bytes of the attachment, as declared when the upload begins.
    let totalBytes: Int

    /// Bytes per chunk, as the host answered them. An upload that is resumed keeps
    /// the size it began with, whatever is asked for now.
    let chunkBytes: Int

    /// Every offset this attachment is made of, ascending.
    ///
    /// The final chunk is short whenever the size is not a whole multiple, which is
    /// the usual case — a plan that assumed equal chunks would either truncate the
    /// tail or send padding the digest does not cover.
    var allOffsets: [Int] {
        guard totalBytes > 0, chunkBytes > 0 else { return [] }
        return stride(from: 0, to: totalBytes, by: chunkBytes).map { $0 }
    }

    /// The byte range a chunk covers, clamped to the declared size.
    func range(at offset: Int) -> Range<Int>? {
        guard chunkBytes > 0, offset >= 0, offset < totalBytes, offset % chunkBytes == 0 else {
            return nil
        }
        return offset..<min(offset + chunkBytes, totalBytes)
    }

    /// Offsets still to send, given what the host reports as already landed.
    ///
    /// Driven by the PLAN's own offsets rather than by the reported set, which is what
    /// makes a misaligned or out-of-range report harmless: such an entry matches no
    /// chunk, so it can neither mark one covered nor introduce one that does not
    /// exist. Filtering the reported set instead would let a bad entry stand in for a
    /// real chunk, leaving a hole that surfaces only as a digest failure at commit,
    /// far from its cause.
    func remainingOffsets(landed: Set<Int>) -> [Int] {
        allOffsets.filter { !landed.contains($0) }
    }

    /// Whether every chunk has landed, so a commit can be attempted.
    ///
    /// A commit with a hole is refused by the host, so asking here keeps a doomed
    /// call off the wire — but this is a convenience, not the authority: the host
    /// verifies the digest and owns the verdict.
    func isComplete(landed: Set<Int>) -> Bool {
        remainingOffsets(landed: landed).isEmpty
    }
}

extension AttachmentUploadPlan {

    /// The digest declared when an upload begins, computed over the exact bytes that
    /// will be sent.
    ///
    /// Computed locally and up front so the host's check at commit compares two
    /// independently derived values. A digest taken from anything other than the
    /// bytes actually chunked would verify the wrong thing and pass.
    static func digestHex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
