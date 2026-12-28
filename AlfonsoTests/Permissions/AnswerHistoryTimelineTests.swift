import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Several computers' histories in one list. What stands in it never moves.
struct AnswerHistoryTimelineTests {
    private typealias Timeline = AnswerHistoryTimeline

    private static func page(_ entries: [(String, Int64)], next: String? = nil) -> AnswerHistoryPage {
        AnswerHistoryPage(entries: entries.map { AnswerHistoryEntry(id: $0.0, answeredAtMs: $0.1, kind: "", summary: $0.0, title: $0.0) },
                          nextBefore: next, names: [:])
    }

    private enum Step {
        case page(String, [(String, Int64)], next: String?)
        case leftOut(String, Timeline.Absence)
        case late(String, [(String, Int64)], next: String?)
    }

    /// Each step and the whole list after it.
    @Test func theListGrowsOnlyAtItsEnd() {
        let cases: [(String, [String], [(Step, [String])])] = [
            ("one computer", ["a"], [
                (.page("a", [("1", 9), ("2", 7)], next: "x"), ["a1", "a2"]),
                (.page("a", [("3", 5)], next: nil), ["a1", "a2", "a3"]),
            ]),
            ("interleaved: rows wait until the other computer is read that far", ["a", "b"], [
                (.page("a", [("1", 90), ("2", 70)], next: "x"), []),
                (.page("b", [("1", 80), ("2", 10)], next: nil), ["a1", "b1", "a2"]),
                (.page("a", [("3", 60), ("4", 5)], next: nil), ["a1", "b1", "a2", "a3", "b2", "a4"]),
            ]),
            ("the same millisecond: the order the computers are paired in", ["a", "b"], [
                (.page("b", [("1", 50), ("2", 50)], next: nil), []),
                (.page("a", [("1", 50)], next: "x"), ["a1"]),
                (.page("a", [("2", 50), ("3", 50)], next: nil), ["a1", "a2", "a3", "b1", "b2"]),
            ]),
            ("the same millisecond: a later computer may still have more, which go below", ["a", "b"], [
                (.page("b", [("1", 50)], next: "x"), []),
                (.page("a", [("1", 50), ("2", 40)], next: nil), ["a1", "b1"]),
                (.page("b", [("2", 45)], next: nil), ["a1", "b1", "b2", "a2"]),
            ]),
            ("one that doesn't answer doesn't hold back the others", ["a", "b"], [
                (.page("a", [("1", 90), ("2", 70)], next: nil), []),
                (.leftOut("b", .noAnswer), ["a1", "a2"]),
                (.page("b", [("1", 80)], next: nil), ["a1", "a2"]),
            ]),
            ("one that stops answering keeps what it served", ["a", "b"], [
                (.page("a", [("1", 90)], next: "x"), []),
                (.page("b", [("1", 80), ("2", 20)], next: nil), ["a1"]),
                (.leftOut("a", .noAnswer), ["a1", "b1", "b2"]),
                (.page("a", [("2", 85)], next: nil), ["a1", "b1", "b2"]),
            ]),
            ("a slow one's late answer goes where it belongs", ["a", "b"], [
                (.page("a", [("1", 90), ("2", 70), ("3", 50)], next: "x"), []),
                (.leftOut("b", .noAnswer), ["a1", "a2", "a3"]),
                (.late("b", [("1", 95), ("2", 70), ("3", 40)], next: nil), ["b1", "a1", "a2", "b2", "a3"]),
                (.page("a", [("4", 45), ("5", 30)], next: nil), ["b1", "a1", "a2", "b2", "a3", "a4", "b3", "a5"]),
            ]),
            ("a late one is read down to the end before the list goes on", ["a", "b"], [
                (.page("a", [("1", 90), ("2", 50)], next: "x"), []),
                (.leftOut("b", .noAnswer), ["a1", "a2"]),
                (.late("b", [("1", 80)], next: "y"), ["a1", "b1", "a2"]),
                (.page("a", [("3", 45)], next: nil), ["a1", "b1", "a2"]),
                (.page("b", [("2", 60), ("3", 48)], next: "z"), ["a1", "b1", "b2", "a2", "b3"]),
                (.page("b", [("4", 10)], next: nil), ["a1", "b1", "b2", "a2", "b3", "a3", "b4"]),
            ]),
            ("only a slow one comes in late", ["a", "b"], [
                (.page("a", [("1", 90)], next: nil), []),
                (.leftOut("b", .notOffered), ["a1"]),
                (.late("b", [("1", 95)], next: nil), ["a1"]),
            ]),
            ("a page without entries can have a next one", ["a", "b"], [
                (.page("a", [], next: "x"), []),
                (.page("b", [("1", 80)], next: nil), []),
                (.page("a", [("1", 90)], next: nil), ["a1", "b1"]),
            ]),
            ("a clock that was set back changes no order", ["a"], [
                (.page("a", [("1", 50), ("2", 90), ("3", 40)], next: nil), ["a1", "a2", "a3"]),
            ]),
            ("an entry served twice stands once", ["a"], [
                (.page("a", [("1", 50), ("2", 40)], next: "x"), ["a1", "a2"]),
                (.page("a", [("2", 40), ("3", 30)], next: nil), ["a1", "a2", "a3"]),
            ]),
            ("the same place again ends the reading", ["a"], [
                (.page("a", [("1", 50)], next: "x"), ["a1"]),
                (.page("a", [("2", 40)], next: "x"), ["a1", "a2"]),
                (.page("a", [("3", 30)], next: nil), ["a1", "a2"]),
            ]),
        ]
        for (name, computers, steps) in cases {
            var timeline = Timeline(computerIDs: computers)
            for (index, (step, expected)) in steps.enumerated() {
                switch step {
                case let .page(computer, entries, next): timeline.receive(Self.page(entries, next: next), from: computer)
                case let .leftOut(computer, reason): timeline.leaveOut(computer, because: reason)
                case let .late(computer, entries, next): timeline.receiveLate(Self.page(entries, next: next), from: computer)
                }
                #expect(timeline.shown.map { $0.computerID + $0.entry.id } == expected, "\(name), step \(index + 1)")
            }
        }
    }

    @Test func onlyComputersThatCanStillAddSomethingAreRead() {
        var timeline = Timeline(computerIDs: ["a", "b", "c"])
        #expect(timeline.nextReads.map(\.computerID) == ["a", "b", "c"] && timeline.nextReads.allSatisfy { $0.before == nil })
        timeline.receive(Self.page((0..<50).map { ("\($0)", Int64(1_000 - $0)) }, next: "older"), from: "a")
        timeline.leaveOut("b", because: .notOffered)
        #expect(!timeline.hasFirstAnswers && timeline.nextReads.map(\.computerID) == ["c"], "a has a full page left to merge")
        timeline.receive(Self.page([("1", 1)]), from: "c")
        #expect(timeline.hasFirstAnswers && timeline.nextReads.map(\.computerID) == ["a"])
        #expect(timeline.nextReads.first?.before == "older")
        #expect(timeline.shown.count == 50 && !timeline.isComplete)
        #expect(timeline.absences.map(\.computerID) == ["b"] && timeline.absences.first?.isPartlyShown == false)
        timeline.receive(Self.page([]), from: "a")
        #expect(timeline.isComplete && timeline.shown.last?.computerID == "c")
    }

    @Test func aLateComputerIsReadUntilItReachesTheEnd() {
        var timeline = Timeline(computerIDs: ["a", "b"])
        timeline.receive(Self.page([("1", 90), ("2", 50)]), from: "a")
        timeline.leaveOut("b", because: .noAnswer)
        #expect(!timeline.isCatchingUp && timeline.isComplete)
        timeline.receiveLate(Self.page([("1", 80)], next: "y"), from: "b")
        #expect(timeline.catchUpReads.map(\.before) == ["y"] && timeline.absences.isEmpty)
        timeline.receive(Self.page([("2", 40)], next: "z"), from: "b")
        #expect(!timeline.isCatchingUp && timeline.shown.count == 4 && timeline.nextReads.map(\.before) == ["z"])
    }

    /// Up to four computers with many equal times, pages of any length in any
    /// order, and computers that stop answering. After every step the list
    /// begins with what it was, and nothing that a computer can still serve
    /// belongs above its end.
    @Test func nothingJumpsInAboveInARandomWorld() {
        for seed in 1...400 {
            var random = SeededRandom(seed: UInt64(seed))
            let computers = (0..<Int.random(in: 1...4, using: &random)).map { "c\($0)" }
            let histories = computers.map { _ in
                let times = (0..<Int.random(in: 0...40, using: &random)).map { _ in Int64.random(in: 1...30, using: &random) }
                return times.sorted(by: >).enumerated().map { ("\($0.offset)", $0.element) }
            }
            var served = computers.map { _ in 0 }
            var open = Set(computers.indices)
            var timeline = Timeline(computerIDs: computers)
            var before: [LocatedAnswer] = []
            while let index = open.randomElement(using: &random) {
                if Int.random(in: 0..<25, using: &random) == 0 {
                    timeline.leaveOut(computers[index], because: .noAnswer)
                    open.remove(index)
                } else {
                    let end = min(histories[index].count, served[index] + Int.random(in: 0...7, using: &random))
                    let isLast = end == histories[index].count
                    // A page's place is new each time, even when the page is empty.
                    timeline.receive(Self.page(Array(histories[index][served[index]..<end]), next: isLast ? nil : "\(UUID())"),
                                     from: computers[index])
                    served[index] = end
                    if isLast { open.remove(index) }
                }
                let shown = timeline.shown
                guard Array(shown.prefix(before.count)) == before else {
                    Issue.record("seed \(seed): the list changed above its end"); return
                }
                before = shown
                func place(_ answer: LocatedAnswer) -> (Int64, Int) {
                    (-answer.entry.answeredAtMs, computers.firstIndex(of: answer.computerID) ?? 0)
                }
                guard zip(shown, shown.dropFirst()).allSatisfy({ place($0) <= place($1) }) else {
                    Issue.record("seed \(seed): out of order"); return
                }
                guard let last = shown.last.map(place) else { continue }
                for other in open where served[other] < histories[other].count {
                    let next = histories[other][served[other]]
                    guard last <= (-next.1, other) else {
                        Issue.record("seed \(seed): \(computers[other]) can still serve an entry above the end"); return
                    }
                }
            }
            #expect(timeline.isComplete)
            // Everything that was served is in the list, each computer's entries in its own order.
            for (index, computer) in computers.enumerated() {
                let own = timeline.shown.filter { $0.computerID == computer }.map(\.entry.id)
                #expect(own == histories[index].prefix(served[index]).map(\.0), "seed \(seed)")
            }
        }
    }
}
