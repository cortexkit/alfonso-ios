import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Reading the extension's stage marker back off a delivered notification.
struct DeliveredNotificationReportTests {

    /// An empty screen says so, rather than rendering nothing.
    ///
    /// Nothing on screen is a real answer and a common one \u2014 a dismissed
    /// notification cannot be read back \u2014 so it has to be distinguishable from a
    /// control that did not run.
    @Test func anEmptyScreenIsReported() {
        let lines = DeliveredNotificationReport.lines(entries: [])

        #expect(lines.count == 1)
        #expect(lines[0].contains("nothing on screen"))
    }

    /// A missing marker is reported as missing, not omitted.
    ///
    /// Absent is the most informative value this report carries: it means the
    /// extension never ran, which points at the notification's shape or the
    /// registration rather than at anything about keys. A line that simply left it
    /// out would read as a notification with nothing to say about it.
    @Test func aMissingMarkerIsNamed() {
        let lines = DeliveredNotificationReport.lines(
            entries: [(stage: nil, askID: nil, title: "Alfonso #1")])

        #expect(lines.count == 1)
        #expect(lines[0].contains("no marker"), "a missing stage marker was not named")
        #expect(lines[0].contains("absent"), "a missing ask id was not named")
    }

    /// A stage and an ask id are both reported.
    @Test func aStageAndAskAreReported() {
        let lines = DeliveredNotificationReport.lines(
            entries: [
                (stage: PushExtensionStage.opened, askID: "ask_1", title: "Alfonso #2"),
                (stage: PushExtensionStage.decryptFailed, askID: nil, title: "Alfonso #3"),
            ])

        #expect(lines.count == 2)
        #expect(lines[0].contains("opened"))
        #expect(lines[0].contains("present"))
        #expect(lines[1].contains("decrypt-failed"))
        #expect(lines[1].contains("absent"))
    }

    /// The ask id is described, never printed.
    ///
    /// This report is read aloud and screenshotted, and an ask id identifies a
    /// question. Presence is the whole diagnostic value; the id itself adds none.
    @Test func theAskIDIsNotPrinted() {
        let lines = DeliveredNotificationReport.lines(
            entries: [(stage: PushExtensionStage.opened, askID: "ask_secret", title: "t")])

        #expect(!lines[0].contains("ask_secret"), "the report printed an ask id")
    }
}
