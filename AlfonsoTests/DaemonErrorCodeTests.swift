import Foundation
import Testing
@testable import Alfonso

/// The daemon's error code survives to the caller as a value.
///
/// A caller deciding what to do needs to compare an identifier: the message is
/// presentation the producer may reword, and a caller matching rendered text stops
/// matching silently when it changes. Folding the code into the sentence and
/// discarding it forces exactly that.
struct DaemonErrorCodeTests {

    /// Both envelope shapes carry the code out as a value.
    ///
    /// Scanned because the parsing lives inside an actor method that needs a live
    /// session to reach. Asserted per construction site rather than once, since one
    /// site preserving the code says nothing about the other.
    @Test func botherrorEnvelopesPreserveTheCode() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        // Counted on the argument alone: the two sites sit at different nesting
        // depths, so a match that includes leading whitespace finds one and reads as
        // the other having lost its code.
        let preserved = source.components(separatedBy: "code: code").count - 1
        #expect(preserved >= 2, """
            only \(preserved) of the two daemon error envelopes carries its code out as \
            a value; a caller reaching the other one can only match prose
            """)
    }

    /// The error type holds a code.
    @Test func theerrorCarriesCode() {
        let error = ManagementCallError(
            message: "attachment.commit: attachment_incomplete: missing 2 chunks",
            code: "attachment_incomplete")

        #expect(error.code == "attachment_incomplete")
    }

    /// An error with no code reads as nil rather than as an empty string.
    ///
    /// Nil means "the reply named no code"; an empty string is a code that compares
    /// equal to nothing and silently fails every branch.
    @Test func amissingCodeIsNil() {
        let error = ManagementCallError(message: "transport failed")
        #expect(error.code == nil)
    }

    /// Classification still works, so preserving the code did not change behaviour.
    @Test func permanentClassificationIsUnchanged() {
        let refused = ManagementCallError(message: "no", isPermanent: true, code: "unauthorized")
        #expect(ManagementCallError.isPermanentRefusal(refused))
        #expect(!ManagementCallError.isPermanentRefusal(
            ManagementCallError(message: "blip", code: "timeout")))
    }

    private static func read(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing at \(path)")
        return source
    }
}
