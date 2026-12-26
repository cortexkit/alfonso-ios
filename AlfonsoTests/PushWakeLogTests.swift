import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// The record of what silent pushes did on this device.
///
/// A silent wake is invisible: nothing on screen, no debugger on a phone, and the
/// process is suspended moments later. Without a written record, a withdrawal that
/// failed and a withdrawal that was never sent produce identical evidence — and
/// they belong to different people.
struct PushWakeLogTests {

    private func freshLog() -> (PushWakeLog, URL) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("wake-\(UUID().uuidString)", isDirectory: true)
        return (PushWakeLog(directory: dir), dir)
    }

    /// An empty record says so plainly.
    ///
    /// This is the reading that separates "notifications are not reaching this
    /// phone" from "they arrive and do nothing" — the first is the sender's problem
    /// and the second is this app's, and a blank screen would not distinguish them.
    @Test func anemptyRecordStatesThatNothingArrived() async {
        let (log, dir) = freshLog()
        defer { try? FileManager.default.removeItem(at: dir) }
        let summary = await log.summary()
        #expect(summary == "No notification has reached this device.")
    }

    /// Outcomes are counted separately rather than as success and failure.
    ///
    /// Each names a different party: an unopenable payload is a key or version
    /// problem, a withdrawal matching nothing is the sender withdrawing something
    /// never displayed, and a removal is the working path.
    @Test func outcomesAreCountedSeparately() async {
        let (log, dir) = freshLog()
        defer { try? FileManager.default.removeItem(at: dir) }

        await log.record(.removed, askID: "ask_a", removed: 1)
        await log.record(.removed, askID: "ask_b", removed: 2)
        await log.record(.unopenable)

        let summary = await log.summary()
        #expect(summary.contains("2× removed"), "removals were not counted: \(summary)")
        #expect(summary.contains("1× unopenable"), "the unopenable payload was lost: \(summary)")
        #expect(summary.contains("3 wake(s)"))
    }

    /// A withdrawal that matched nothing is not recorded as a removal.
    ///
    /// The two look identical from the sender's side and mean opposite things here:
    /// one cleared a notification, the other found none to clear.
    @Test func amatchlessWithdrawalIsNotARemoval() async {
        let (log, dir) = freshLog()
        defer { try? FileManager.default.removeItem(at: dir) }

        await log.record(.noMatch, askID: "ask_gone", removed: 0)
        let entries = await log.all()

        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .noMatch)
        #expect(entries.first?.removed == 0)
    }

    /// The record survives the process that wrote it.
    ///
    /// A woken app is suspended moments later and iOS terminates backgrounded
    /// processes freely, so an in-memory record would be empty by the time anyone
    /// looked — and an empty record reads as "this never happened", which is the
    /// ambiguity the record exists to remove.
    @Test func therecordSurvivesTheProcess() async {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("wake-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        await PushWakeLog(directory: dir).record(.removed, askID: "ask_kept", removed: 1)

        // A separate instance, as a later launch would be.
        let reread = await PushWakeLog(directory: dir).all()
        #expect(reread.count == 1, "the record did not survive: a later reader sees nothing")
        #expect(reread.first?.askID == "ask_kept")
    }

    /// The record is bounded, so an unnoticed loop cannot grow it without limit.
    @Test func therecordIsBounded() async {
        let (log, dir) = freshLog()
        defer { try? FileManager.default.removeItem(at: dir) }

        for index in 0..<130 { await log.record(.removed, askID: "ask_\(index)", removed: 1) }
        let entries = await log.all()

        #expect(entries.count == 100, "the bound did not hold: \(entries.count) entries")
        #expect(entries.last?.askID == "ask_129", "the NEWEST wakes must be the ones kept")
    }
}

@MainActor
struct SilentLivePushTests {
    private let requestID = "ask_a"

    private var event: LiveEvent { .askAppeared(requestID: requestID, eventAtMs: 1_000) }

    @MainActor
    private struct Rig {
        let deadline = SecretTestGate()
        let bridge: LiveUpdateBridge
        let log: PushWakeLog
        let client: LiveUpdateTestClient
        let store: AskListViewModel
        let hub = LiveUpdateHub(toasts: ToastCenter())
        let logDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("live-wake-\(UUID().uuidString)")

        init(requestID: String, hasHub: Bool = true, hasStore: Bool = true) {
            let deadline = self.deadline
            bridge = LiveUpdateBridge(waitForTimeout: { await deadline.wait() })
            log = PushWakeLog(directory: logDirectory)
            client = LiveUpdateTestClient(recordJSON: LiveUpdateTestRecords.pending(id: requestID))
            store = AskListViewModel(client: client)
            if hasStore { hub.attach(store: store) }
            if hasHub { bridge.hub = hub }
        }

        func handle(_ event: LiveEvent, withdraw: (String) async -> Int = { _ in 0 }) async -> UIBackgroundFetchResult {
            await PushAppDelegate.handleLiveEvent(event, bridge: bridge, log: log, withdraw: withdraw)
        }

        func removeLog() {
            try? FileManager.default.removeItem(at: logDirectory)
        }
    }

    /// The retraction of the same ask can arrive after this and is then refused, so the settled ask's notification may
    /// not wait for it, nor for a connection.
    @Test func aSettledAskTakesItsNotificationAwayWithoutAConnection() async {
        let rig = Rig(requestID: requestID, hasHub: false)
        defer { rig.removeLog() }
        var withdrawn: [String] = []
        let settled = LiveEvent.askResolved(requestID: requestID, eventAtMs: 2_000)
        #expect(await rig.handle(settled) { withdrawn.append($0); return 1 } == .newData)
        #expect(withdrawn == [requestID])
        #expect(await rig.log.all().map(\.outcome) == [.removed, .liveEventUnavailable])

        #expect(await rig.handle(event) { withdrawn.append($0); return 1 } == .noData)
        #expect(await rig.handle(.askThreadAppended(requestID: requestID, eventAtMs: 3_000)) { withdrawn.append($0); return 1 } == .noData)
        #expect(withdrawn == [requestID], "an ask that is still open lost its notification")
        #expect(await rig.handle(settled) { _ in 0 } == .noData, "nothing was there to take away")
    }

    @Test func wakeDoesNotReturnUntilRefetchApplies() async {
        let rig = Rig(requestID: requestID)
        defer { rig.removeLog() }
        await rig.client.holdGets()

        let wake = Task {
            let result = await rig.handle(event)
            #expect(rig.store.liveRecord(for: requestID)?.isPending == true, "wake returned before the refetch applied")
            return result
        }
        await rig.client.waitForFirstGet()
        #expect(rig.store.liveRecord(for: requestID) == nil, "the read is still held open")
        await rig.client.releaseGets()
        #expect(await wake.value == .newData)
        await rig.deadline.release()
        await rig.hub.waitForFetches(requestID)
        let entries = await rig.log.all()
        #expect(entries.map(\.outcome) == [.liveEventFetched])
        #expect(entries.first?.askID == requestID)
    }

    @Test func timedOutWakeLeavesTheRefetchInFlight() async {
        let rig = Rig(requestID: requestID)
        defer { rig.removeLog() }
        await rig.client.holdGets()

        let wake = Task { await rig.handle(event) }
        await rig.client.waitForFirstGet()
        await rig.deadline.release()
        #expect(await wake.value == .failed)
        #expect(rig.store.liveRecord(for: requestID) == nil, "the deadline ran out while the read was held")
        #expect(await rig.log.all().map(\.outcome) == [.liveEventTimedOut])

        // The timed-out wake still owns its place in the fetch chain.
        #expect(await rig.handle(event) == .noData)
        await rig.client.releaseGets()
        await rig.hub.waitForFetches(requestID)
        #expect(await rig.client.getCalls == 1)
        #expect(rig.store.liveRecord(for: requestID)?.isPending == true)
    }

    @Test(arguments: [false, true])
    func unavailablePipelineReportsNoData(hasHub: Bool) async {
        let rig = Rig(requestID: requestID, hasHub: hasHub, hasStore: false)
        defer { rig.removeLog() }

        #expect(await rig.handle(event) == .noData)
        #expect(await rig.log.all().map(\.outcome) == [.liveEventUnavailable])
        #expect(await rig.client.getCalls == 0)
    }

    @Test func alreadyKnownEventReportsNoDataWithoutRefetching() async {
        let rig = Rig(requestID: requestID)
        defer { rig.removeLog() }
        await rig.hub.deliverAndWait(event)

        #expect(await rig.handle(event) == .noData)
        #expect(await rig.log.all().map(\.outcome) == [.liveEventAlreadyKnown])
        #expect(await rig.client.getCalls == 1)
    }

    @Test func failedReadReportsFailure() async {
        let rig = Rig(requestID: requestID)
        defer { rig.removeLog() }
        await rig.client.setFailGets(true)

        #expect(await rig.handle(event) == .failed)
        await rig.deadline.release()
        #expect(await rig.log.all().map(\.outcome) == [.liveEventReadFailed])
        #expect(await rig.client.getCalls == 1)
    }
}

/// The record is written from the wake path, not merely writable.
///
/// The handler lives in an app-delegate callback no unit test can invoke, so
/// nothing else binds the record to the moment it describes.
struct PushWakeWiringTests {

    private func read(_ relativePath: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(relativePath),
            encoding: .utf8)
    }

    /// Every exit from the wake handler records what happened.
    ///
    /// A path that returns without recording is the case that will be argued about
    /// later: silence would be read as "the push never arrived" when it arrived and
    /// took an unrecorded branch.
    @Test func everyWakePathIsRecorded() throws {
        let delegate = try read("Alfonso/Push/PushAppDelegate.swift")
        let body = try silentPushHandlerBody(delegate)

        for outcome in ["noPayload", "unopenable", "notActionable"] {
            #expect(body.contains("record(.\(outcome)"), """
                the \(outcome) path does not record, so that failure is invisible \
                on a device
                """)
        }
        #expect(body.contains("removed > 0 ? .removed : .noMatch"), """
            the removal path does not distinguish a cleared notification from a \
            withdrawal that matched nothing
            """)
    }

    /// An unproductive wake is reported as such to the system.
    ///
    /// iOS decides how willingly to wake an app from what it reports, so claiming
    /// new data for a wake that removed nothing spends the future deliveries this
    /// mechanism depends on.
    @Test func anunproductiveWakeIsReportedHonestly() throws {
        let body = try silentPushHandlerBody(read("Alfonso/Push/PushAppDelegate.swift"))
        #expect(body.contains("removed > 0 ? .newData : .noData"), """
            a wake that removed nothing is reported as productive, which spends \
            the wake budget the mechanism runs on
            """)
    }


    /// The body of the silent-push handler.
    ///
    /// Bounded by the next member's documentation rather than by a character
    /// count: a fixed window stops covering the code it checks the moment the
    /// handler grows, and the assertion then passes or fails on the length of
    /// something unrelated.
    func silentPushHandlerBody(_ delegate: String) throws -> String {
        let afterMarker = try #require(
            delegate.components(separatedBy: "didReceiveRemoteNotification userInfo:").last,
            "the handler is not present at all")
        // The next member starts at its own doc comment; the handler ends before it.
        guard let end = afterMarker.range(of: "\n    /// ") else { return afterMarker }
        return String(afterMarker[..<end.lowerBound])
    }

    /// The extraction stops at the handler, rather than returning the whole file.
    ///
    /// Every assertion above is a substring search, so an extractor that quietly
    /// returned everything would satisfy all of them while checking nothing. This
    /// names a marker that exists in the delegate but OUTSIDE the handler: finding
    /// it means the bound is not holding.
    @Test func theextractionStopsAtTheHandler() throws {
        let delegate = try read("Alfonso/Push/PushAppDelegate.swift")
        let body = try silentPushHandlerBody(delegate)

        #expect(delegate.contains("enqueueTap(routing)"), """
            the marker this bound is measured against is gone from the delegate, \
            so this test no longer proves anything
            """)
        #expect(body.contains("enqueueTap(routing)") == false, """
            the extraction ran past the handler into the tap handler, so every \
            scan above is searching the whole file
            """)
        #expect(body.count < delegate.count, "the extraction returned the entire file")
    }

    /// The record is readable without a debugger.
    @Test func therecordIsReadableOnDevice() throws {
        let facts = try read("Alfonso/Diagnostics/DiagnosticsLocalFacts.swift")
        let page = try read("Alfonso/Diagnostics/DiagnosticsNotificationsPage.swift")
        #expect(facts.contains("let withdrawn = await PushWakeLog.shared.all()"), """
            the record has no reader, so it is written on a device and never seen
            """)
        #expect(facts.contains("wakes: withdrawn"))
        #expect(page.contains(".withdrawn(snapshot.withdrawn)"))
    }
}

/// A tapped notification is the one case the delivered-notification report cannot
/// answer, because tapping removes it from the list it reads.
@Suite("Tapped notification evidence")
struct TappedNotificationEvidenceTests {

    private func freshLog() -> (PushWakeLog, URL) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("tap-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (PushWakeLog(directory: dir), dir)
    }

    /// The stage is the whole diagnostic when a tap carries no question: it says
    /// whether the extension ran at all, which decides whether the fault is in
    /// opening the payload or in what this app did with the result.
    @Test func atapWithoutAnAskKeepsTheStageThatExplainsIt() async {
        let (log, dir) = freshLog()
        defer { try? FileManager.default.removeItem(at: dir) }

        await log.record(.tapWithoutAsk, askID: nil, stage: "decrypt-failed")
        let summary = await log.summary()

        #expect(summary.contains("tapWithoutAsk"), "the outcome must be named")
        #expect(summary.contains("decrypt-failed"), """
            the stage must survive to the reading: without it a tap that carried             no question cannot be told from one whose extension never ran
            """)
    }

    /// A working tap records the question it opened, so a report of "the tap did
    /// nothing" can be checked against what the app actually received.
    @Test func aworkingTapNamesTheQuestionItOpened() async {
        let (log, dir) = freshLog()
        defer { try? FileManager.default.removeItem(at: dir) }

        await log.record(.tapOpened, askID: "ask_abc123", stage: "opened")
        let summary = await log.summary()

        #expect(summary.contains("ask_abc123"))
        #expect(summary.contains("tapOpened"))
    }
}
