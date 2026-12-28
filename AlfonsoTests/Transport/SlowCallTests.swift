import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The phone's own record of calls slow enough to be felt.
struct SlowCallTests {

    @Test func aCallUnderASecondIsNotRecorded() {
        let calls = SlowCall.recording(method: "ask.get", elapsed: .milliseconds(999), in: [])
        #expect(calls.isEmpty)
    }

    @Test func aCallOfASecondOrMoreIsRecordedWithItsDuration() {
        let calls = SlowCall.recording(
            method: "ask.persist_answer", elapsed: .milliseconds(7_228), in: [])
        #expect(calls.map(\.method) == ["ask.persist_answer"])
        #expect(calls.first?.milliseconds == 7_228)
    }

    @Test func onlyTheNewestAreKept() {
        var calls: [SlowCall] = []
        for index in 0..<(SlowCall.limit + 3) {
            calls = SlowCall.recording(method: "op\(index)", elapsed: .seconds(2), in: calls)
        }
        #expect(calls.count == SlowCall.limit)
        #expect(calls.first?.method == "op3")
        #expect(calls.last?.method == "op\(SlowCall.limit + 2)")
    }

    /// Each phase is shown under its own name, so a 7 s round trip cannot be
    /// read as local handling or the other way round. The reply's kind and
    /// size follow, so a reply that ended a call oddly is visible too.
    @Test func theTimingReportKeepsEachPhaseApart() {
        let change = FedCallTimings(
            method: "ask.persist_answer", isMutation: true, admitMs: 40,
            roundTripMs: 7_100, queuedMs: 2, terminalMs: 90, totalMs: 7_232,
            reply: FedReplyFacts(kind: "response", errorCode: nil, bodyOmitted: false, bodyBytes: 512))
        let report = SlowCall.timingReport(change: change, read: nil)
        #expect(report.contains(
            "Last change sent (ask.persist_answer): 7232 ms total = admit 40, "
                + "round trip 7100, waiting 2, handling 90; reply response, 512 bytes"))
        #expect(report.contains("Last read: none yet on this connection"))
    }

    /// An error reply names its code; a reply whose body was left out says so
    /// rather than claiming zero bytes.
    @Test func theTimingReportNamesAnErrorReplyAndAnOmittedBody() {
        let read = FedCallTimings(
            method: "upload.status", isMutation: false, admitMs: 1,
            roundTripMs: 30, queuedMs: 0, terminalMs: 1, totalMs: 32,
            reply: FedReplyFacts(kind: "error", errorCode: "store_busy", bodyOmitted: true, bodyBytes: 0))
        let report = SlowCall.timingReport(change: nil, read: read)
        #expect(report.contains("handling 1; reply error store_busy, body omitted"))
        #expect(report.contains("Last change sent: none yet on this connection"))
    }

    /// The features line names what the session settled on, in the transport's
    /// order, and never shows a list when no session is ready: an old list
    /// would attach a reading to a wire it wasn't taken over.
    @Test func theFeaturesLineNamesTheSettledWireOrSaysNotConnected() {
        #expect(SlowCall.featuresLine(["effects-v1", "effects-v2", "mgmt-v1"])
            == "Connection features: effects-v1, effects-v2, mgmt-v1")
        #expect(SlowCall.featuresLine(nil) == "Connection features: not connected")
    }

    @Test func theReportNamesEachSlowCallNewestFirst() throws {
        let calls = [
            SlowCall(method: "ask.get", milliseconds: 1_200, finishedAt: Date()),
            SlowCall(method: "ask.persist_answer", milliseconds: 7_228, finishedAt: Date()),
        ]
        let report = SlowCall.report(calls, stateFiles: [
            TransportStateFile(
                name: "fed-state.sqlite", bytes: 2_048,
                protection: .completeUntilFirstUserAuthentication),
        ])
        let persist = try #require(report.range(of: "ask.persist_answer 7228 ms"))
        let get = try #require(report.range(of: "ask.get 1200 ms"))
        #expect(persist.lowerBound < get.lowerBound)
        #expect(report.contains("Connection state saved on this phone: 2 KB"))
    }

    /// The total counts every file the transport keeps, the database's journal
    /// included, since the journal can hold most of the state between
    /// checkpoints.
    @Test func theTotalCountsTheDatabaseAndItsJournal() {
        let report = SlowCall.report([], stateFiles: [
            TransportStateFile(
                name: "fed-state.sqlite", bytes: 4_096,
                protection: .completeUntilFirstUserAuthentication),
            TransportStateFile(
                name: "fed-state.sqlite-wal", bytes: 4_096,
                protection: .completeUntilFirstUserAuthentication),
        ])
        #expect(report.contains("Connection state saved on this phone: 8 KB"))
        #expect(report.contains("fed-state.sqlite-wal 4 KB · protected until first unlock"))
    }

    /// Read from real files: the database and its journal are found wherever the
    /// transport nests them, and each carries the class the file system reports.
    ///
    /// The class is compared with what the file system reports for that path,
    /// not with the class that was set: a simulator has no data protection and
    /// keeps none, so only a device shows the class a file actually got.
    @Test func stateFilesAreReadFromDiskWithTheirProtection() throws {
        let fileManager = FileManager.default
        let root = try #require(fileManager.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("SubcFed", isDirectory: true)
            .appendingPathComponent("test-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let database = root.appendingPathComponent("fed-state.sqlite")
        try Data(count: 1_000).write(to: database)
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: database.path)

        let files = try #require(SlowCall.transportStateFiles(fileManager: fileManager))
        let found = try #require(files.first { $0.name == "fed-state.sqlite" && $0.bytes == 1_000 })
        let reported = try fileManager.attributesOfItem(atPath: database.path)[.protectionKey]
            as? FileProtectionType
        #expect(found.protection == reported)
        #expect(!files.contains { $0.name == root.lastPathComponent }, "a folder was listed as a file")
    }
}
