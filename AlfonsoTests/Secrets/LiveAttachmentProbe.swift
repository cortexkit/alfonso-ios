import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

extension StoredFedSettingsTests {
    /// Sends real bytes to the live daemon and reports what happened.
    ///
    /// Every other test in this feature runs against a double. Doubles prove the client's
    /// logic and cannot prove the contract: a field name, a unit, or an encoding agreed in
    /// prose is only verified when the daemon itself answers. This is the one harness that
    /// asks it.
    ///
    /// Disabled by default: it needs a rostered device key and a reachable computer, so
    /// elsewhere it would fail for reasons that say nothing about the code. Enable for one
    /// run with `PROBE_LIVE_ATTACHMENT=1`.
    ///
    /// Reports through a deliberately failing expectation, because nothing printed inside
    /// the simulator reaches the host's test output.
    struct LiveAttachmentProbe {

        /// An enabled trait makes a disabled probe report SKIPPED rather than passing.
        /// An early return would let a run appear successful when no live upload was
        /// performed at all.
        @Test(.enabled(if: ProcessInfo.processInfo.environment["PROBE_LIVE_ATTACHMENT"] == "1"))
        func uploadsARealAttachment() async throws {
            let account = FedSettings.load()
            let computer = try #require(PairedComputerList.primary(of: PairedComputerList.load()))
            let client = try FedManagementClient(computer: computer, account: account)

            var lines: [String] = []

            // Availability first: an ungranted device must report false here rather than
            // failing mid-upload, and this is the only place that claim meets the real
            // catalog.
            let available = await AttachmentStagingClient.isAvailable(client)
            lines.append("staging available: \(available)")
            guard available else {
                Issue.record(Comment(rawValue: "LIVEATTACH\n" + lines.joined(separator: "\n")))
                return
            }

            // Deterministic content rather than random: a digest mismatch should be
            // reproducible, and the pattern makes a misplaced chunk visible as a shift
            // rather than as noise.
            let data = Data((0..<250_000).map { UInt8($0 % 251) })
            let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            lines.append("sending \(data.count) bytes, sha256 \(expected.prefix(16))…")

            let staging = AttachmentStagingClient(client: client)
            do {
                let terms = try await staging.begin(
                    sha256: expected, size: data.count, mime: "image/png")
                lines.append("begin: id=\(terms.attachmentID) chunk=\(terms.chunkBytes)"
                    + " max=\(terms.maximumBytes)")
                // The expiry is the field most likely to be wrong in a way nothing
                // notices: read as seconds it lands centuries out and every check passes.
                let hoursOut = terms.expiresAt.timeIntervalSinceNow / 3600
                lines.append(String(format: "expires in %.1f hours", hoursOut))
                if hoursOut < 0 || hoursOut > 24 * 30 {
                    lines.append("EXPIRY IMPLAUSIBLE — unit is probably wrong")
                }

                let plan = AttachmentUploadPlan(totalBytes: data.count, chunkBytes: terms.chunkBytes)
                lines.append("plan: \(plan.allOffsets.count) chunks")

                let started = Date()
                let id = try await AttachmentUploader(staging: staging).upload(data, mime: "image/png")
                lines.append(String(format: "UPLOADED %@ in %.2fs", id, -started.timeIntervalSinceNow))
            } catch {
                lines.append("FAILED: \(error)")
            }

            Issue.record(Comment(rawValue: "LIVEATTACH\n" + lines.joined(separator: "\n")))
        }
    }
}
