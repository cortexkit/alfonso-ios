import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A running call says for how long, and a wait names the command it waits for.
@MainActor
struct ChatRunningCallTests {
    private typealias Sample = ChatListSample
    private static let began: Int64 = 1_797_249_600_000

    /// The same table as Alfonso's (`rows/running.rs`).
    @Test func aRunningCallCountsFromItsThirdSecondOn() {
        let table: [(Int64, String?)] = [
            (-5_000, nil), (0, nil), (2_999, nil), (3_000, "3 s"), (12_900, "12 s"), (59_999, "59 s"), (60_000, "1 m 00 s"),
            (200_000, "3 m 20 s"), (3_599_999, "59 m 59 s"), (3_900_000, "1 h 05 m"), (90_000_000, "25 h 00 m"),
        ]
        for (ms, words) in table {
            #expect(ChatRunningTime.soFar(began: Self.began, now: Self.began + ms) == words, "after \(ms) ms")
        }
        #expect(ChatRunningTime.soFar(began: 0, now: Self.began) == nil, "nobody knows when it began")
        #expect(ChatRunningTime.changes(began: 0, now: Self.began) == nil)
        #expect(ChatRunningTime.changes(began: Self.began, now: Self.began - 1) == nil, "another clock")
        for ms: Int64 in [0, 2_999, 3_000, 12_345, 59_999, 61_001, 3_599_500, 3_600_000, 3_723_456] {
            let wait = Int64(ChatRunningTime.changes(began: Self.began, now: Self.began + ms)! / .milliseconds(1))
            func words(_ after: Int64) -> String? { ChatRunningTime.soFar(began: Self.began, now: Self.began + after) }
            #expect(words(ms) != words(ms + wait) && words(ms) == words(ms + wait - 1), "\(wait) ms after \(ms)")
        }
    }

    private static func row(began: Int64?, duration: String? = nil) -> ChatFoldLine {
        var line = ChatFoldLine(id: "c", style: .call, title: "Checking the order page in three browsers", symbol: "terminal",
                                facts: .init(messageID: nil, showsTime: true, duration: duration, began: began, showsTokens: true, showsSeal: false))
        line.trailing = duration == nil ? .running : nil
        return line
    }

    private static func parts(of view: ChatCallLineView) throws -> (time: UILabel, spinner: WorkingSpinner?) {
        view.layoutIfNeeded()
        return (try #require(view.subviews.first { $0.accessibilityIdentifier == "chat-fold-call-time" } as? UILabel),
                view.subviews.compactMap { $0 as? WorkingSpinner }.first)
    }

    /// The number counts in the place where the whole time stands at the end, and the row isn't made again for it.
    @Test func theNumberCountsInTheTimesPlace() async throws {
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.isHidden = false
        defer { window.isHidden = true }
        let row = Self.row(began: ChatRunningTime.now - 55_000)
        let view = ChatCallLineView(row, toolDetails: nil) {}
        view.frame = CGRect(x: 0, y: 0, width: 360, height: ChatCallLineView.height(for: row, width: 360, size: .large))
        window.addSubview(view)
        let (time, spinner) = try Self.parts(of: view)
        let first = try #require(time.text)
        #expect((55...59).map { "\($0) s" }.contains(first) && view.accessibilityValue == first)
        #expect(view.accessibilityLabel?.contains(first) == false, "VoiceOver would read the label anew every second")
        let place = time.frame, ring = try #require(spinner).frame
        #expect(ring.maxX < place.maxX - 10 && ring.midY == place.midY)
        #expect(await ChatScreenSupport.eventually { time.text?.hasPrefix("1 m 0") == true })
        #expect(try #require(spinner).frame.minX < ring.minX, "a longer number needs the ring further left")
        #expect(view.bounds.height == ChatCallLineView.height(for: row, width: 360, size: .large))

        view.configure(Self.row(began: nil, duration: "1 m 02 s"), toolDetails: nil) {}
        let ended = try Self.parts(of: view)
        #expect(ended.time.text == "1 m 02 s" && ended.time.frame == place && ended.spinner == nil && view.accessibilityValue == nil)
    }

    /// Before the third second, and without a start time, only the ring stands there, as before.
    @Test(arguments: [false, true]) func aCallWithoutANumberKeepsItsRingInTheTimesPlace(_ justBegan: Bool) throws {
        let view = ChatCallLineView(Self.row(began: justBegan ? ChatRunningTime.now : nil), toolDetails: nil) {}
        view.frame = CGRect(x: 0, y: 0, width: 360, height: 60)
        let (time, spinner) = try Self.parts(of: view)
        #expect(time.text == nil && view.accessibilityValue == nil)
        #expect(try #require(spinner).frame.maxX == time.frame.maxX)
    }

    /// The bash call's reply gave the task's id. Whatever is about that task is named by what the Fonso called the command.
    @Test func aWaitNamesTheCommandItWaitsFor() async throws {
        let entries: [Sample] = [
            .call("bash", message: 1, input: ["command": "make test", "description": "Running the eleven tests"],
                  ["record": ["taskId": "bash-2f9", "status": "running"]]),
            .call("bash", message: 1, part: 1, input: ["command": "ls"], ["record": ["exitCode": 0]]),
            .call("bash_status", message: 2, input: ["taskId": "bash-2f9"]),
            .call("bash_watch", message: 2, part: 1, input: ["taskId": "bash-other"]),
            .call("bash_watch", message: 3, input: ["taskId": "bash-2f9"], state: "running"),
        ]
        let values = try ChatFoldFixtures.values("everything", in: ChatFoldFixtures.table())
        let rows = await Sample.drawing(entries + [.chat(isWorking: true)], values: values).rows.compactMap { entry in
            if case .fold(let line) = entry, line.style == .call { line } else { nil }
        }
        #expect(rows.map(\.subtitle).suffix(3) == ["Running the eleven tests", "bash-other", "Running the eleven tests"])
        #expect(rows.last?.title == "Wait for a background command")
        #expect(rows.last?.trailing == .running && rows.last?.facts?.began == rows.last?.call?.startedAtMs)
        #expect(rows.first?.facts?.began == nil)
    }
}
