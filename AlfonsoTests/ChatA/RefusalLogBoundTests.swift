import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What recording a refusal does once the log is full.
///
/// The log keeps a bounded number of entries and survives between runs, so on any
/// device that has recorded enough refusals an append EVICTS rather than grows.
/// A caller reasoning "count went up by one" is right only until that day, and
/// wrong permanently afterwards — which is how the composer's refusal test became
/// a standing failure on one machine while passing on another, saying nothing
/// about the code either way.
///
/// Filling the log here rather than relying on whatever the device happens to
/// hold is what makes this deterministic: the condition under test is created by
/// the test.
@Suite("refusal log bound")
struct RefusalLogBoundTests {
    @Test func recordingAtTheBoundKeepsTheNewestAndDropsTheOldest() async {
        let log = AttachmentRefusalLog.shared
        let bound = AttachmentRefusalLog.entryLimit

        // Past the bound, so the log is certainly full however it started.
        for index in 0..<(bound + 5) {
            await log.record(
                .wrongType("image/png"), mime: "image/filler\(index)", acceptedTypes: ["image/png"])
        }
        let full = await log.all()
        #expect(full.count == bound, """
            the log did not settle at its bound: \(full.count) entries against \(bound)
            """)

        await log.record(.wrongType("image/png"), mime: "image/newest", acceptedTypes: ["image/png"])
        let after = await log.all()

        #expect(after.count == bound, """
            recording at the bound changed the count to \(after.count), so an append \
            is not evicting as the caller of this log is entitled to assume
            """)
        #expect(after.last?.mime == "image/newest", """
            the newest refusal is not the last entry, so a full log loses the very \
            record being made rather than the oldest one
            """)
        #expect(after.contains { $0.mime == "image/filler0" } == false, """
            the oldest entry survived an append at the bound
            """)
    }
}
