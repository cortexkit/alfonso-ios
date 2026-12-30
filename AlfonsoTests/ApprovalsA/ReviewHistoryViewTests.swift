import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the document history shows: version names, numbered lines, folded
/// changes and where notes are marked.
@MainActor
struct ReviewHistoryViewTests {
    private static let london: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()
    private static let locale = Locale(identifier: "en_GB")

    private func version(_ id: Int, at ms: Int64) -> ReviewHistory.Version {
        ReviewHistory(rounds: [ReviewRound(
            number: id, version: "v\(id)", sender: ReviewAuthor(kind: "user", id: nil),
            createdAtMs: .milliseconds(ms), sendId: "s\(id)", hasSnapshot: false, delivery: nil)],
            notes: []).versions[0]
    }

    /// A page often holds its pictures as one line of hundreds of kilobytes.
    @Test func aPictureInsideAPageShowsAsItsSizeAndDigest() throws {
        func page(_ picture: Data) -> String {
            "<p>Map</p>\n<img alt=\"Pier\" src=\"data:image/png;base64,\(picture.base64EncodedString())\" width=\"40\">\n<p>End</p>"
        }
        let rows = try #require(ReviewHistoryPresentation.changes(from: page(Data(repeating: 1, count: 82_001)), to: page(Data(repeating: 2, count: 82_001))))
        let lines = rows.compactMap { if case let .line(kind, _, text) = $0, kind != .unchanged { text } else { nil } }
        #expect(lines.count == 2 && lines[0] != lines[1])
        for line in lines {
            #expect(line.hasPrefix("<img alt=\"Pier\" src=\"data:image/png;base64,…(82 KB, ") && line.hasSuffix(")\" width=\"40\">"), "\(line)")
        }
        let words = "A long line of plain words stays as it is. " + String(repeating: "word ", count: 80)
        #expect(ReviewHistoryPresentation.shortened(words) == words)
        let tiny = String(repeating: "x", count: 200) + "url(data:image/gif;base64,R0lGODlhAQABAAAAACw=)"
        #expect(ReviewHistoryPresentation.shortened(tiny) == tiny)
    }

    @Test func versionsAreNamedByWhenTheirNotesWereSent() {
        // 24 Oct 2026, 17:16 in London (BST).
        let sent: Int64 = 1_792_858_560_000
        let sameDay = Date(timeIntervalSince1970: 1_792_872_000)
        let nextDay = Date(timeIntervalSince1970: 1_792_958_400)
        let earlier = version(2, at: sent)
        #expect(ReviewHistoryPresentation.label(earlier, isCurrent: true, now: sameDay) == "Now")
        #expect(ReviewHistoryPresentation.label(
            earlier, isCurrent: false, now: sameDay, calendar: Self.london, locale: Self.locale) == "Your notes · 17:16")
        #expect(ReviewHistoryPresentation.label(
            earlier, isCurrent: false, now: nextDay, calendar: Self.london, locale: Self.locale)
            == "Your notes · 24 Oct at 17:16")
        let marked = ReviewHistory(rounds: [ReviewRound(
            number: 3, version: "v3", sender: ReviewAuthor(kind: "user", id: nil), createdAtMs: .marker("<t>"),
            sendId: "s3", hasSnapshot: false, delivery: nil)], notes: []).versions[0]
        #expect(ReviewHistoryPresentation.label(marked, isCurrent: false, now: sameDay) == "Round 3")
    }

    /// A version's lines are numbered the way notes count them, from 1.
    @Test func aVersionsTextIsNumberedFromOne() {
        #expect(ReviewHistoryPresentation.lines(of: "a\nb\r\nc") == [
            .line(kind: .unchanged, number: 1, text: "a"),
            .line(kind: .unchanged, number: 2, text: "b"),
            .line(kind: .unchanged, number: 3, text: "c"),
        ])
    }

    /// Unchanged stretches keep three lines beside each change and fold the
    /// rest; a removed line carries its older line number.
    @Test func changesFoldLongUnchangedStretches() throws {
        let older = (1...12).map { "line \($0)" }.joined(separator: "\n")
        var lines = (1...12).map { "line \($0)" }
        lines[9] = "line ten"
        let rows = try #require(ReviewHistoryPresentation.changes(from: older, to: lines.joined(separator: "\n")))
        #expect(rows == [
            .folded(first: 1, count: 6),
            .line(kind: .unchanged, number: 7, text: "line 7"),
            .line(kind: .unchanged, number: 8, text: "line 8"),
            .line(kind: .unchanged, number: 9, text: "line 9"),
            .line(kind: .removed, number: 10, text: "line 10"),
            .line(kind: .added, number: 10, text: "line ten"),
            .line(kind: .unchanged, number: 11, text: "line 11"),
            .line(kind: .unchanged, number: 12, text: "line 12"),
        ])
    }

    /// A short unchanged stretch between changes isn't folded into a row that
    /// would hide fewer lines than it takes.
    @Test func shortStretchesStayWhole() throws {
        let rows = try #require(ReviewHistoryPresentation.changes(from: "a\nb\nc\nd", to: "A\nb\nc\nD"))
        #expect(!rows.contains { if case .folded = $0 { true } else { false } })
        #expect(rows.count == 6)
    }

    @Test func identicalTextsHaveOnlyUnchangedRows() throws {
        let rows = try #require(ReviewHistoryPresentation.changes(from: "a\nb", to: "a\nb"))
        #expect(!ReviewHistoryPresentation.hasChanges(rows))
        // One line stays a line rather than a fold, so this checks that an
        // unchanged line isn't counted as a change.
        let single = try #require(ReviewHistoryPresentation.changes(from: "a", to: "a"))
        #expect(single == [.line(kind: .unchanged, number: 1, text: "a")])
        #expect(!ReviewHistoryPresentation.hasChanges(single))
        let changed = try #require(ReviewHistoryPresentation.changes(from: "a\nb", to: "a\nc"))
        #expect(ReviewHistoryPresentation.hasChanges(changed))
    }

    /// Each placed note is numbered in the history's order on its first line,
    /// and every line it covers is marked.
    @Test func placedNotesAreNumberedOnTheirFirstLine() throws {
        let note = try ReviewHistoryTestsHelpers.note("n1", round: 1)
        let notes = [
            ReviewVersionNote(note: note, placement: .placed(byteRange: 0..<3, lines: 2...3)),
            ReviewVersionNote(note: note, placement: .wholeDocument),
            ReviewVersionNote(note: note, placement: .placed(byteRange: 4..<5, lines: 2...2)),
        ]
        #expect(ReviewHistoryPresentation.markers(notes) == [2: [1, 3]])
        #expect(ReviewHistoryPresentation.notedLines(notes) == [2, 3])
    }

    /// A version whose text can't be shown still lists the notes written on
    /// it, each at the lines its anchor recorded; a note with no passage is
    /// on the whole file, and recorded lines that make no sense aren't used.
    @Test func aVersionWithoutACopyListsItsNotesAsRecorded() throws {
        let a = String(repeating: "a", count: 64)
        let b = String(repeating: "b", count: 64)
        let onLines = MarkdownAnchor(exact: "A list", prefix: "", suffix: "", start: 40, end: 46, startLine: 11, endLine: 12)
        let broken = MarkdownAnchor(exact: "x", prefix: "", suffix: "", start: 0, end: 1, startLine: 0, endLine: 0)
        let history = ReviewHistory(
            rounds: [ReviewHistoryTestsHelpers.round(1, a), ReviewHistoryTestsHelpers.round(2, b)],
            notes: [try ReviewHistoryTestsHelpers.note("n1", round: 1, anchor: onLines),
                    try ReviewHistoryTestsHelpers.note("n2", round: 1),
                    try ReviewHistoryTestsHelpers.note("n3", round: 1, anchor: broken),
                    try ReviewHistoryTestsHelpers.note("n4", round: 2, anchor: onLines)])
        let first = try #require(history.versions.first)
        #expect(history.notesAsRecorded(on: first).map(\.placement) == [
            .asRecorded(lines: 11...12), .wholeDocument, .notFoundOnItsVersion,
        ])
        // Recorded lines are never washed or marked: no text is drawn.
        let notes = history.notesAsRecorded(on: first)
        #expect(ReviewHistoryPresentation.markers(notes).isEmpty)
        #expect(ReviewHistoryPresentation.notedLines(notes).isEmpty)
    }

    /// Only `unreachable` and `interrupted` offer Try again; no usable copy,
    /// bytes that aren't the version's text and a refusal by code don't.
    @Test func onlyAPassingProblemOffersTryAgain() {
        #expect(ReviewVersionTextError.unreachable.canRetry)
        #expect(ReviewVersionTextError.interrupted.canRetry)
        #expect(!ReviewVersionTextError.noCopy(.none).canRetry)
        #expect(!ReviewVersionTextError.noCopy(.unavailable(.notCaptured)).canRetry)
        #expect(!ReviewVersionTextError.noCopy(.tooLarge(sizeBytes: nil)).canRetry)
        #expect(!ReviewVersionTextError.mismatch.canRetry)
        #expect(!ReviewVersionTextError.notText.canRetry)
        #expect(!ReviewVersionTextError.refused(code: "artifact_unknown").canRetry)
    }

    /// The strip fades a version with no kept copy, and the page offers Try
    /// again only when it could help.
    @Test func theStripAndPageTellAVersionWithoutACopy() throws {
        let a = String(repeating: "a", count: 64)
        let stored = ReviewHistory(rounds: [ReviewHistoryTestsHelpers.round(1, a, ReviewHistoryTestsHelpers.stored("art_1", a))],
                                   notes: []).versions[0]
        let missing = ReviewHistory(rounds: [ReviewHistoryTestsHelpers.round(1, a)], notes: []).versions[0]
        #expect(ReviewHistoryPresentation.hasCopy(stored))
        #expect(!ReviewHistoryPresentation.hasCopy(missing))
        let views = try Self.source("Alfonso/Reviews/ReviewHistoryViews.swift")
        #expect(views.contains("problem.canRetry ? { [weak self] in self?.startLoad() } : nil"))
        #expect(views.contains("problem.sentence(computerName: model.computerName), retry: retry"))
        #expect(views.contains("let notes = model.history?.notesAsRecorded(on: version) ?? []"))
    }

    /// The reader offers history only when there's more than one version,
    /// and a note on changed text offers the way back to where it was.
    @Test func theReaderOffersHistoryAndTheWayBack() throws {
        let surface = try Self.source("Alfonso/Reviews/ReviewReaderSurface.swift")
        #expect(surface.contains("history: model.history"))
        #expect(surface.contains("if let history, history.versions.count > 1 {"))
        let thread = try Self.source("Alfonso/Reviews/ReviewNotesViews.swift")
        #expect(thread.contains("if let showOrigin, let origin = model.history?.whereThisWas(note, shown: model.file) {"))
    }

    @Test func versionChipsRedrawAtWallClockMinuteBoundariesOnly() async throws {
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let opened = midnight.addingTimeInterval(-43)
        let author = ReviewAuthor(kind: "user", id: nil)
        let rounds = (1...2).map { number in
            ReviewRound(number: number, version: "v\(number)", sender: author,
                createdAtMs: .milliseconds(Int64(opened.timeIntervalSince1970 * 1000) - Int64(10_000 / number)),
                sendId: "s\(number)", hasSnapshot: false, delivery: nil)
        }
        let history = ReviewHistory(rounds: rounds, notes: [])
        let gate = MinuteGate(now: opened)
        let strip = ReviewVersionStrip(clock: ReviewMinuteClock(now: { gate.now }, sleep: { await gate.wait($0) })) { _ in }
        func earlierTitle() -> String? {
            strip.subviews.compactMap { ($0 as? ReviewControl)?.accessibilityLabel }.first { $0 != "Now" }
        }
        strip.apply(history)
        strip.start()
        defer { strip.stop(); gate.tick() }
        for _ in 0..<100 where gate.intervals.isEmpty { await Task.yield() }
        try #require(gate.intervals == [.seconds(43)])
        let before = try #require(earlierTitle())
        let configurations = strip.configurations
        gate.now = midnight.addingTimeInterval(-1)
        strip.apply(history)
        await Task.yield()
        #expect(strip.minuteDraws == 0)
        #expect(strip.configurations == configurations)
        #expect(earlierTitle() == before)
        gate.now = midnight
        gate.tick()
        for _ in 0..<100 where gate.intervals.count < 2 { await Task.yield() }
        #expect(gate.intervals == [.seconds(43), .seconds(60)])
        #expect(strip.minuteDraws == 1)
        #expect(strip.configurations == configurations + 1)
        #expect(earlierTitle() != before)
    }

    @MainActor private final class MinuteGate {
        var now: Date
        private(set) var intervals: [Duration] = []
        private var sleeper: CheckedContinuation<Void, Never>?

        init(now: Date) { self.now = now }

        func wait(_ duration: Duration) async {
            intervals.append(duration)
            await withCheckedContinuation { sleeper = $0 }
        }

        func tick() {
            let next = sleeper
            sleeper = nil
            next?.resume()
        }
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: TestFolders.repository.appendingPathComponent(path), encoding: .utf8)
    }
}
