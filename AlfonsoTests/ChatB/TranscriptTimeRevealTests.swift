import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Dragging the conversation left slides every row and brings each message's
/// time in from the right edge, without changing any row's height, and only a
/// leftward, sideways drag takes it.
@MainActor
struct TranscriptTimeRevealTests {
    private static let madrid: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return calendar
    }()

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        madrid.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// The stamp, with the narrow space iOS puts before AM and PM read as a
    /// plain space.
    private static func stamp(_ date: Date, now: Date) -> String {
        TranscriptTimeStamp.text(for: date, now: now, calendar: madrid, locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: "\u{202F}", with: " ")
    }

    @Test func todayShowsTheTimeAndEarlierDaysAddTheDate() {
        let now = Self.date(2026, 10, 18, 21, 5)
        #expect(Self.stamp(Self.date(2026, 10, 18, 9, 41), now: now) == "9:41 AM")
        #expect(Self.stamp(Self.date(2026, 10, 17, 14, 32), now: now) == "Oct 17\n2:32 PM")
        #expect(Self.stamp(Self.date(2025, 9, 30, 8, 7), now: now) == "9/30/25\n8:07 AM")
    }

    /// "Today" is the reader's day in the calendar's own time zone: a message
    /// a minute before midnight is yesterday's two minutes later.
    @Test func midnightStartsANewDay() {
        let lateLastNight = Self.date(2026, 10, 17, 23, 59)
        #expect(Self.stamp(lateLastNight, now: Self.date(2026, 10, 17, 23, 59)) == "11:59 PM")
        #expect(Self.stamp(lateLastNight, now: Self.date(2026, 10, 18, 0, 1)) == "Oct 17\n11:59 PM")
    }

    @Test func theRowsFollowTheFingerThenResist() {
        let width = TranscriptTimeReveal.width
        #expect(TranscriptTimeReveal.offset(forDrag: -20) == 0, "a drag to the right slid the rows")
        #expect(TranscriptTimeReveal.offset(forDrag: 30) == 30)
        #expect(TranscriptTimeReveal.offset(forDrag: width) == width)
        #expect(TranscriptTimeReveal.offset(forDrag: width + 30) == width + 10)
    }

    @Test func onlyALeftwardSidewaysDragTakesTheReveal() {
        #expect(TranscriptTimeReveal.takesDrag(velocity: CGPoint(x: -300, y: 40)))
        #expect(!TranscriptTimeReveal.takesDrag(velocity: CGPoint(x: 300, y: 40)), "a drag to the right")
        #expect(!TranscriptTimeReveal.takesDrag(velocity: CGPoint(x: -100, y: -400)), "a drag mostly up")
    }

    /// A drag that starts on a code block wider than its row scrolls the code.
    @Test func aDragOnAWideCodeBlockScrollsTheCode() {
        let transcript = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 800))
        let code = UIScrollView(frame: CGRect(x: 16, y: 100, width: 370, height: 60))
        code.contentSize = CGSize(width: 900, height: 60)
        let line = UIView(frame: CGRect(x: 0, y: 0, width: 900, height: 20))
        code.addSubview(line)
        transcript.addSubview(code)
        let narrow = UIScrollView(frame: CGRect(x: 16, y: 200, width: 370, height: 60))
        narrow.contentSize = CGSize(width: 370, height: 60)
        let shortLine = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 20))
        narrow.addSubview(shortLine)
        transcript.addSubview(narrow)
        let plain = UIView(frame: CGRect(x: 0, y: 300, width: 402, height: 40))
        transcript.addSubview(plain)

        #expect(TranscriptTimeReveal.startsInSideScroller(line, within: transcript))
        #expect(!TranscriptTimeReveal.startsInSideScroller(shortLine, within: transcript),
                "a scroller that fits its row took the drag from the reveal")
        #expect(!TranscriptTimeReveal.startsInSideScroller(plain, within: transcript))
    }

    /// The transcript's own scrolling and the scroll view around it (the home
    /// screen's pager) wait for the reveal to fail; a scroll view inside a row
    /// doesn't, and nor does a pan that isn't a scroll view's.
    @Test func theTranscriptAndItsPagerWaitForTheReveal() {
        let pager = UIScrollView(frame: CGRect(x: 0, y: 0, width: 804, height: 800))
        let collection = UICollectionView(
            frame: CGRect(x: 402, y: 0, width: 402, height: 800),
            collectionViewLayout: UICollectionViewFlowLayout())
        pager.addSubview(collection)
        let inner = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 40))
        collection.addSubview(inner)
        // A pan on a plain view, as the home screen's edge swipes are.
        let edge = UIPanGestureRecognizer()
        let holder = UIView()
        holder.addGestureRecognizer(edge)
        let reveal = TranscriptTimeReveal()
        reveal.install(on: collection)

        #expect(reveal.gestureRecognizer(reveal.pan, shouldBeRequiredToFailBy: collection.panGestureRecognizer))
        #expect(reveal.gestureRecognizer(reveal.pan, shouldBeRequiredToFailBy: pager.panGestureRecognizer))
        #expect(!reveal.gestureRecognizer(reveal.pan, shouldBeRequiredToFailBy: inner.panGestureRecognizer),
                "a scroll view inside a row waits for the reveal")
        #expect(!reveal.gestureRecognizer(reveal.pan, shouldBeRequiredToFailBy: edge),
                "a pan that isn't a scroll view's waits for the reveal")
    }

    /// A row slid all the way shows its whole time between its slid message
    /// and the screen's edge, keeps its height, and slides back to hide it.
    @Test func aSlidRowShowsItsTimeBesideItsMessage() throws {
        var turn = AgentTranscriptMessage(
            ordinal: 1, role: "user", messageID: "msg_1", text: "Is the build out?", blockSummaries: [])
        let sent = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date())!
        turn.createdAtMs = Int64(sent.timeIntervalSince1970 * 1000)
        let entry = AlfonChatEntry.turn(turn)
        let width: CGFloat = 402
        let height = TranscriptRowView.height(entry: entry, width: width)
        let screen = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 200))
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        screen.addSubview(row)
        row.render(entry: entry) { _ in }
        row.layoutIfNeeded()
        let bubble = try #require(row.sendMorphBubble, "the row draws no bubble")

        row.setTimeReveal(TranscriptTimeReveal.width, now: Date())
        row.layoutIfNeeded()
        let label = try #require(row.subviews.compactMap { $0 as? UILabel }.first,
                                 "the slid row has no time label outside its stack")
        let shown = row.convert(label.frame, to: screen)
        let message = row.convert(bubble.frame, to: screen)
        #expect(label.text?.isEmpty == false, "a slid row shows no time")
        #expect(label.isHidden == false)
        #expect(shown.minX >= message.maxX, "the time overlaps the slid message: \(shown) vs \(message)")
        #expect(shown.maxX <= width - TranscriptTimeReveal.gap + 0.5, "the time runs past the screen: \(shown)")
        #expect(row.bounds.height == height, "sliding changed the row's height")

        row.setTimeReveal(0, now: Date())
        let hidden = row.convert(label.frame, to: screen)
        #expect(hidden.minX >= width, "the time stays on screen once the row slides back: \(hidden)")
    }

    /// A row that is no message, such as the line saying older messages are
    /// loading, slides with the others and shows no time.
    @Test func aRowWithoutAMessageShowsNoTime() throws {
        let cell = TranscriptPagingIndicatorCell(frame: CGRect(x: 0, y: 0, width: 402, height: 36))
        let indicator = try #require(cell.contentView.subviews.first { $0 is TranscriptPagingIndicatorView })
        cell.setTimeReveal(TranscriptTimeReveal.width, now: Date())
        #expect(!cell.contentView.subviews.contains { $0 is UILabel && !$0.isHidden },
                "a row without a message shows a time")
        #expect(indicator.transform.tx == -TranscriptTimeReveal.width, "a row without a message didn't slide")
    }

    /// The words are written for the day of the drag: a message from this
    /// morning reads as a time today, and with the date once the day is over.
    @Test func aLaterDayWritesTheDateIn() throws {
        let calendar = Calendar.current
        let morning = calendar.date(bySettingHour: 9, minute: 41, second: 0, of: Date())!
        var turn = AgentTranscriptMessage(
            ordinal: 1, role: "assistant", messageID: "msg_2", text: "Done.", blockSummaries: [])
        turn.createdAtMs = Int64(morning.timeIntervalSince1970 * 1000)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 402, height: 44))
        row.render(entry: .turn(turn)) { _ in }

        row.setTimeReveal(30, now: calendar.date(bySettingHour: 23, minute: 59, second: 0, of: morning)!)
        let label = try #require(row.subviews.compactMap { $0 as? UILabel }.first)
        #expect(label.text?.contains("\n") == false, "this morning's message read with a date the same day")
        row.setTimeReveal(0, now: Date())
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: morning)!
        row.setTimeReveal(30, now: tomorrow)
        #expect(label.text?.contains("\n") == true, "yesterday's message still reads as today's")
    }

    /// A row coming on screen mid-drag, such as a message that just arrived,
    /// stands where the others stand.
    @Test func aRowComingOnScreenMidDragSlidesWithTheOthers() throws {
        let reveal = TranscriptTimeReveal()
        reveal.apply(30)
        let cell = TranscriptPagingIndicatorCell(frame: CGRect(x: 0, y: 0, width: 402, height: 36))
        let indicator = try #require(cell.contentView.subviews.first { $0 is TranscriptPagingIndicatorView })
        reveal.prepare(cell)
        #expect(indicator.transform.tx == -30)
        reveal.apply(0)
        reveal.prepare(cell)
        #expect(indicator.transform == .identity, "a row came on screen slid after the drag ended")
    }
}
