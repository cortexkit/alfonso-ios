import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The player of the demo's invented computers, against the small world in
/// `demo-world/check` that the player of the Android app has to play alike,
/// and against worlds that each test makes for itself.
struct DemoComputerTests {
    // MARK: The check that both players run

    @Test func theCheckWorldIsPlayedAsExpected() async throws {
        let expected = try #require(try Self.json(Data(contentsOf: Self.check.appendingPathComponent("expected.json"))) as? [String: Any])
        let time = HandTime(startedAt: try #require(expected["now"] as? Int64))
        let world = try DemoWorld.load(from: Self.check, clock: time.clock)
        let computer = DemoComputer(world: world, computer: try #require(world.computers.first))
        var watches: [(name: String, method: String, gives: [Any], watch: any ManagementWatch)] = []

        let plays = try #require(expected["plays"] as? [[String: Any]])
        #expect(plays.count >= 30)
        for (number, play) in plays.enumerated() {
            let at = try #require(play["at"] as? Int64)
            let params = try Self.params(play["params"])
            time.set(at)
            if let method = play["watch"] as? String {
                let watch = try await computer.watch(method: method, params: params)
                watches.append(("play \(number), \(method)", method, try #require(play["gives"] as? [Any]), watch))
                continue
            }
            let method = try #require(play["call"] as? String)
            let name = "play \(number), \(method) at \(at)"
            let answer: Result<Data, any Error>
            do { answer = .success(try await computer.call(method: method, params: params)) } catch { answer = .failure(error) }
            switch (play["fails"] as? String, answer) {
            case let (nil, .success(body)):
                // A real computer's reply goes through this step as well.
                let wire = try JSONSerialization.data(withJSONObject: try #require(play["gives"]))
                try Self.expectSame(body, FedManagementClient.decodeReply(body: wire, method: method), name)
            case let ("not offered", .failure(error)):
                #expect(error as? FedFailure == .catalogTargetUnavailable, "\(name)")
            case let ("not ready", .failure(error)):
                #expect(error.provedNotSent, "\(name)")
                #expect(!ManagementCallError.isPermanentRefusal(error), "\(name)")
            default:
                Issue.record("\(name) came out as \(answer)")
            }
        }

        time.set(try #require(plays.last?["at"] as? Int64) + 60_000)
        _ = await computer.isOperationAvailable("fleet.status")
        await computer.stop()
        #expect(watches.count == 3)
        for (name, method, gives, watch) in watches {
            let (notices, end) = await Self.rest(of: watch)
            #expect(end?.reason == ManagementWatchEnd.sessionLost, "\(name)")
            #expect(notices.count == gives.count, "\(name)")
            for (notice, wire) in zip(notices, gives) {
                let isVerbatim = FedManagementClient.verbatimReplyOperations.contains(method)
                let wanted = FedManagementWatch.normalised(
                    try JSONSerialization.data(withJSONObject: wire), verbatim: isVerbatim)
                try Self.expectSame(notice, wanted, name)
            }
        }
    }

    // MARK: Mistakes

    struct Mistake: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let path: [String]
        let value: String
        let place: String
        let says: String
    }

    /// `value` takes the place of what stands at `path` in the check's index.
    private static let mistakes = [
        Mistake(testDescription: "another mark", path: ["mark"], value: #""alfonso-demo-world-v0""#,
                place: "index.json, mark", says: "alfonso-demo-world-v1"),
        Mistake(testDescription: "another format", path: ["format"], value: "2", place: "index.json, format", says: "format 3"),
        Mistake(testDescription: "an unknown member", path: ["momments"], value: "[]", place: "index.json", says: "momments"),
        Mistake(testDescription: "an unknown member of a step", path: ["steps", "1", "anwsers"], value: "{}",
                place: "index.json, steps[1]", says: "anwsers"),
        Mistake(testDescription: "an unknown member of then", path: ["changes", "0", "then", "0", "reply"], value: "null",
                place: "index.json, changes[0].then[0]", says: "reply"),
        Mistake(testDescription: "steps out of order", path: ["steps", "0", "at"], value: "4001",
                place: "index.json, steps[1].at", says: "order of time"),
        Mistake(testDescription: "then out of order", path: ["changes", "0", "then", "0", "after"], value: "901",
                place: "index.json, changes[0].then[1].after", says: "order of time"),
        Mistake(testDescription: "no such file", path: ["steps", "1", "answers", "fleet.status"], value: #""status/5.json""#,
                place: "index.json, steps[1].answers.fleet.status", says: "status/5.json"),
        Mistake(testDescription: "a file with other capitals", path: ["changes", "0", "reply"], value: #""oak/Accepted.json""#,
                place: "index.json, changes[0].reply", says: "oak/Accepted.json"),
        Mistake(testDescription: "no such file for a stand-in", path: ["instead", "gate/shut.json"], value: "{}",
                place: "index.json, instead.gate/shut.json", says: "gate/shut.json"),
        Mistake(testDescription: "no such list", path: ["changes", "0", "adds"], value: #"{"ash": ["oak/you.json"]}"#,
                place: "index.json, changes[0].adds.ash", says: "no list ash"),
        Mistake(testDescription: "no such computer", path: ["changes", "3", "computer"], value: #""attic""#,
                place: "index.json, changes[3].computer", says: "attic"),
        Mistake(testDescription: "no such moment", path: ["moments", "2"], value: #""seenAtt""#,
                place: "index.json, moments[2]", says: "no file"),
        Mistake(testDescription: "no moment", path: ["moments", "2"], value: #""text""#, place: "oak/", says: "isn't a moment"),
        Mistake(testDescription: "a thing without a name", path: ["names"], value: "{}",
                place: "index.json, steps[0].answers.", says: "names doesn't say"),
        Mistake(testDescription: "a circle", path: ["instead", "gate/answered.json"], value: #"{"gate shut": "gate/open.json"}"#,
                place: "index.json, instead", says: "its own place"),
        Mistake(testDescription: "effects without a reply", path: ["changes", "3", "makes"], value: #"["said"]"#,
                place: "index.json, changes[3]", says: "nothing else happens"),
    ]

    @Test(arguments: mistakes) func aMistakeNamesItsPlace(_ mistake: Mistake) throws {
        let index = try Self.json(Data(contentsOf: Self.check.appendingPathComponent("index.json")))
        let changed = try Self.replacing(mistake.path[...], in: index, with: Self.json(Data(mistake.value.utf8)))
        let data = try JSONSerialization.data(withJSONObject: changed)
        let files = Set(FileManager.default.enumerator(atPath: Self.check.path)?.compactMap { $0 as? String } ?? [])
        let error = #expect(throws: DemoWorldMistake.self) {
            try DemoWorld(files: files, clock: HandTime().clock) { name in
                name == "index.json" ? data : try Data(contentsOf: Self.check.appendingPathComponent(name))
            }
        }
        let sentence = error?.errorDescription ?? ""
        #expect(sentence.hasPrefix(mistake.place), "\(sentence)")
        #expect(sentence.contains(mistake.says), "\(sentence)")
    }

    @Test func aFileThatNamesAListOfNobodyIsRefused() throws {
        let error = #expect(throws: DemoWorldMistake.self) {
            try Self.world(steps: #"[{"at": 0, "computer": "barn", "answers": {"fleet.status": "a.json"}}]"#,
                           files: ["a.json": #"{"result": "@list.ash"}"#])
        }
        #expect(error?.place == "index.json, steps[0].answers.fleet.status")
        #expect(error?.what.contains("list ash") == true)
    }

    // MARK: Replies

    @Test func aReplyIsUnwrappedAndItsNamesReadLikeARealOne() async throws {
        let computer = try Self.computer(
            steps: """
            [{"at": 0, "computer": "barn", "reachable": true,
              "answers": {"rooms.list_for_user": "rooms.json", "artifact.read_range": "page.html"},
              "opens": {"rooms.watch_for_user": ["changed.json"]}}]
            """,
            files: ["rooms.json": #"{"result": {"head_seq": "@count"}}"#, "changed.json": #"{"head_seq": 1}"#,
                    "page.html": #"<p title="@count">"@count"</p>"#])
        try await Self.expectSame(computer.call(method: "rooms.list_for_user", params: [:]), Data(#"{"headSeq": 1}"#.utf8))
        #expect(try await computer.call(method: "artifact.read_range", params: [:]) == Data(#"<p title="@count">"@count"</p>"#.utf8))
        let watch = try await computer.watch(method: "rooms.watch_for_user", params: [:])
        var events = watch.events.makeAsyncIterator()
        guard case let .notice(notice)? = await events.next() else {
            Issue.record("the watch began without its notice")
            return
        }
        try Self.expectSame(notice, Data(#"{"headSeq": 1}"#.utf8))
    }

    @Test func theAppsOwnReadersReadWhatThePlayerServes() async throws {
        let fixtures = TestFolders.fixtures
        let room = try Self.json(Data(contentsOf: fixtures.appendingPathComponent("rooms-operator-read-v1/rooms-list-unread.json")))
        let rooms = try JSONSerialization.data(withJSONObject: ["result": ["rooms": [room]]])
        let computer = try Self.computer(
            steps: #"[{"at": 0, "computer": "barn", "reachable": true, "answers": {"rooms.list_for_user": "rooms.json"}}]"#,
            files: ["rooms.json": String(decoding: rooms, as: UTF8.self)])
        let row = try #require(try await computer.roomsList().first)
        #expect(row.room.title == "Release planning")
        #expect(row.unreadCount == 3)
    }

    @Test func callAndCallTrackedCountOnceEach() async throws {
        let computer = try Self.computer(
            steps: #"[{"at": 0, "computer": "barn", "reachable": true}]"#,
            changes: """
            [{"computer": "barn", "call": "rooms.post", "nth": 1, "reply": "first.json"},
             {"computer": "barn", "call": "rooms.post", "nth": 2, "reply": "second.json"},
             {"computer": "barn", "call": "rooms.post", "nth": 3, "reply": "first.json"},
             {"computer": "barn", "call": "rooms.post", "reply": null}]
            """,
            files: ["first.json": #"{"result": {"count": "@count", "text": "@text"}}"#,
                    "second.json": #"{"result": {"second": "@count", "text": "@text"}}"#])
        let params: [String: any Sendable] = ["text": "Hay"]
        let first = try await computer.call(method: "rooms.post", params: params)
        try Self.expectSame(first, Data(#"{"count": 2, "text": "Hay"}"#.utf8))
        let second = try await computer.callTracked(method: "rooms.post", params: params)
        try Self.expectSame(second.body, Data(#"{"second": 3, "text": "Hay"}"#.utf8))
        let third = try await computer.callTracked(method: "rooms.post", params: params, dispatchAllowed: { true })
        try Self.expectSame(third.body, Data(#"{"count": 4, "text": "Hay"}"#.utf8))

        let notReady = await #expect(throws: ManagementTrackedCallError.self) {
            try await computer.callTracked(method: "rooms.post", params: params)
        }
        #expect(notReady?.underlying.provedNotSent == true)
        #expect(notReady?.lostReplyEffect == nil)
        let notOffered = await #expect(throws: ManagementTrackedCallError.self) {
            try await computer.callTracked(method: "rooms.create", params: params)
        }
        #expect(notOffered?.underlying.unwrappingUndispatched as? FedFailure == .catalogTargetUnavailable)
        #expect(await computer.isOperationAvailable("rooms.post"))
        #expect(await !computer.isOperationAvailable("rooms.create"))
    }

    @Test func aReplyNeedsItsTimeToThePhone() async throws {
        let time = HandTime()
        let computer = try Self.computer(
            steps: """
            [{"at": 0, "computer": "barn", "reachable": true, "answers": {"fleet.status": "a.json"}},
             {"at": 10, "computer": "barn", "answers": {"fleet.status": "b.json"}}]
            """,
            files: ["a.json": #"{"result": "early"}"#, "b.json": #"{"result": "late"}"#], delay: 40, time: time)
        let call = Task { try await computer.call(method: "fleet.status", params: [:]) }
        await time.waitForSleepers(1)
        time.set(40)
        // It says what was true when it was asked.
        #expect(try await call.value == Data(#""early""#.utf8))
    }

    // MARK: What follows after a while

    private static let chat = (
        steps: """
        [{"at": 0, "computer": "barn", "reachable": true, "answers": {"rooms.read_for_user": "page.json"},
          "opens": {"rooms.watch_for_user": []}}]
        """,
        changes: """
        [{"computer": "barn", "call": "rooms.post", "reply": "ok.json",
          "then": [{"after": 100, "adds": {"said": ["one.json"]}, "notices": {"rooms.watch_for_user": ["one.json"]}},
                   {"after": 300, "adds": {"said": ["two.json"]}, "notices": {"rooms.watch_for_user": ["two.json"]}}]}]
        """,
        files: ["ok.json": #"{"result": {}}"#, "page.json": #"{"result": "@list.said"}"#,
                "one.json": #"["@text", 1, "@now"]"#, "two.json": #"["@text", 2, "@now"]"#])

    @Test func twoChangesInARowDontRunThroughEachOther() async throws {
        let time = HandTime()
        let computer = try Self.computer(
            steps: Self.chat.steps, changes: Self.chat.changes, files: Self.chat.files, lists: #"{"barn": {"said": []}}"#, time: time)
        let watch = try await computer.watch(method: "rooms.watch_for_user", params: [:])
        _ = try await computer.call(method: "rooms.post", params: ["text": "a"])
        time.set(50)
        _ = try await computer.call(method: "rooms.post", params: ["text": "b"])
        // Nobody calls any more: the open watch alone has to hear all of it.
        // The second begins at 300, when the first is over.
        var events = watch.events.makeAsyncIterator()
        for (at, wanted) in [(100, #"["a", 1, 1000100]"#), (300, #"["a", 2, 1000300]"#),
                             (400, #"["b", 1, 1000400]"#), (600, #"["b", 2, 1000600]"#)] {
            time.set(Int64(at))
            guard case let .notice(notice)? = await events.next() else {
                Issue.record("nothing came at \(at)")
                return
            }
            try Self.expectSame(notice, Data(wanted.utf8))
        }
    }

    @Test func itGoesOnWithoutAWatch() async throws {
        let time = HandTime()
        let computer = try Self.computer(
            steps: Self.chat.steps, changes: Self.chat.changes, files: Self.chat.files, lists: #"{"barn": {"said": []}}"#, time: time)
        _ = try await computer.call(method: "rooms.post", params: ["text": "a"])
        #expect(time.sleepers == 0, "without a watch nothing has to wake up")
        time.set(5_000)
        try await Self.expectSame(computer.call(method: "rooms.read_for_user", params: [:]),
                                  Data(#"[["a", 1, 1000100], ["a", 2, 1000300]]"#.utf8))
    }

    @Test func stopEndsWatchesAndWhatWasStillToCome() async throws {
        let time = HandTime()
        let computer = try Self.computer(
            steps: Self.chat.steps, changes: Self.chat.changes, files: Self.chat.files, lists: #"{"barn": {"said": []}}"#,
            delay: 40, time: time)
        let watch = try await computer.watch(method: "rooms.watch_for_user", params: [:])
        let call = Task { try await computer.call(method: "rooms.post", params: ["text": "a"]) }
        // The call's reply is on its way, and the timer waits for the first entry of `then`.
        await time.waitForSleepers(2)
        await computer.stop()
        await time.waitForSleepers(0)
        await #expect(throws: FedFailure.disconnected) { try await call.value }

        time.set(5_000)
        let (notices, end) = await Self.rest(of: watch)
        #expect(notices.isEmpty)
        #expect(end?.reason == ManagementWatchEnd.sessionLost)
        let error = await #expect(throws: UndispatchedCallError.self) {
            try await computer.call(method: "rooms.read_for_user", params: [:])
        }
        #expect(error?.underlying as? FedFailure == .disconnected)
        await #expect(throws: ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)) {
            _ = try await computer.watch(method: "rooms.watch_for_user", params: [:])
        }
        #expect(time.sleepers == 0)
    }

    @Test func aWatchEndsWithTheTaskThatReadsIt() async throws {
        let time = HandTime()
        let computer = try Self.computer(
            steps: Self.chat.steps, changes: Self.chat.changes, files: Self.chat.files, lists: #"{"barn": {"said": []}}"#, time: time)
        let watch = try await computer.watch(method: "rooms.watch_for_user", params: [:])
        _ = try await computer.call(method: "rooms.post", params: ["text": "a"])
        await time.waitForSleepers(1)
        let reader = Task { for await _ in watch.events {} }
        reader.cancel()
        await reader.value
        // Nobody listens, so the timer goes as well.
        await time.waitForSleepers(0)

        let other = try await computer.watch(method: "rooms.watch_for_user", params: [:])
        await other.cancel()
        #expect(await Self.rest(of: other).end?.reason == ManagementWatchEnd.unsubscribed)
        await #expect(throws: ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)) {
            _ = try await computer.watch(method: "fleet.status_watch", params: [:])
        }
    }

    @Test func aSilentComputerAnswersNothingUntilItsBack() async throws {
        let time = HandTime()
        let computer = try Self.computer(
            steps: """
            [{"at": 0, "computer": "barn", "reachable": true, "answers": {"fleet.status": "a.json"}, "opens": {"fleet.status_watch": []}},
             {"at": 100, "computer": "barn", "reachable": false, "restarts": true},
             {"at": 200, "computer": "barn", "reachable": true}]
            """, files: ["a.json": #"{"result": "@count"}"#], time: time)
        let watch = try await computer.watch(method: "fleet.status_watch", params: [:])
        time.set(100)
        #expect(await Self.rest(of: watch).end?.reason == ManagementWatchEnd.sessionLost)
        await #expect(throws: UndispatchedCallError.self) { try await computer.call(method: "fleet.status", params: [:]) }
        time.set(200)
        #expect(try await computer.call(method: "fleet.status", params: [:]) == Data("3".utf8))
    }

    // MARK: The clock

    @Test func aWorldWithItsOwnTimeKeepsItsMoments() async throws {
        let time = HandTime()
        let computer = try Self.computer(
            steps: #"[{"at": 0, "computer": "barn", "reachable": true, "answers": {"fleet.status": "a.json"}}]"#,
            files: ["a.json": #"{"result": {"now": "@now", "at": 7, "in": [{"at": "2027-01-15T09:00:00+02:00"}]}}"#],
            clock: "own", moments: #"["at"]"#, time: time)
        time.set(25)
        try await Self.expectSame(
            computer.call(method: "fleet.status", params: [:]),
            Data(#"{"now": 500025, "at": 7, "in": [{"at": "2027-01-15T09:00:00+02:00"}]}"#.utf8))
    }

    @Test(arguments: [
        ("2028-02-28T23:59:59.9Z", 100, "2028-02-29T00:00:00.0Z"),
        ("2027-02-28T23:59:59Z", 1_000, "2027-03-01T00:00:00Z"),
        ("2027-01-01T00:30:00+01:00", 0, "2026-12-31T23:30:00Z"),
        ("2027-01-01t00:00:00.1239z", -1_000, "2026-12-31T23:59:59.1239Z"),
        ("1969-12-31T23:59:59.500Z", 250, "1969-12-31T23:59:59.750Z"),
        ("2027-02-29T00:00:00Z", 0, nil), ("2027-01-01 00:00:00Z", 0, nil), ("2027-01-01T00:00:00", 0, nil), ("soon", 0, nil),
    ] as [(String, Int64, String?)]) func aMomentKeepsItsDigits(_ text: String, by distance: Int64, becomes wanted: String?) {
        #expect(DemoMoment.moved(text, by: distance) == wanted)
    }

    // MARK: Helpers

    private static let check = TestFolders.repository
        .appendingPathComponent("demo-world/check")

    private static func json(_ data: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }

    /// As JSON values: 1 and true are different, the order of members isn't.
    private static func expectSame(_ one: Data, _ other: Data, _ name: String = "",
                                   sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try FedJSONValue(any: json(one)) == FedJSONValue(any: json(other)), "\(name)", sourceLocation: sourceLocation)
    }

    /// Parsed JSON as the app would hand it to a client, in Swift's own types.
    private static func params(_ value: Any?) throws -> [String: any Sendable] {
        func sendable(_ value: Any) throws -> any Sendable {
            switch value {
            case let text as String: return text
            case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return number.boolValue
            case let number as NSNumber: return number.int64Value
            case let list as [Any]: return try list.map(sendable)
            case let object as [String: Any]: return try object.mapValues(sendable)
            default: throw DemoWorldMistake(place: "expected.json", what: "\(value) can't be a parameter here")
            }
        }
        return try #require(value as? [String: Any]).mapValues(sendable)
    }

    private static func replacing(_ path: ArraySlice<String>, in value: Any, with new: Any) throws -> Any {
        guard let first = path.first else { return new }
        if var list = value as? [Any] {
            let index = try #require(Int(first))
            list[index] = try replacing(path.dropFirst(), in: list[index], with: new)
            return list
        }
        var object = try #require(value as? [String: Any])
        object[first] = try replacing(path.dropFirst(), in: object[first] ?? [:] as [String: Any], with: new)
        return object
    }

    @Test func itIsConnectedOnThePhonesOwnNetworkWhileItCanBeReached() async throws {
        let time = HandTime()
        let computer = try Self.computer(
            steps: """
            [{"at": 0, "computer": "barn", "reachable": true, "answers": {"fleet.status": "a.json"}},
             {"at": 5000, "computer": "barn", "reachable": false}, {"at": 9000, "computer": "barn", "reachable": true}]
            """, files: ["a.json": "{}"], time: time)
        #expect(computer.presenceSessionSerial() == 1 && computer.reachabilitySnapshot.state == .ready)
        #expect(await computer.connectionSnapshot() == .init(isReady: true, connectedVia: .lanDirect))
        #expect(await computer.offersProfileOperation("fleet.status"))
        #expect(await !computer.offersProfileOperation("agent.hire"))

        var changes = await computer.reachabilityChanges().makeAsyncIterator()
        #expect(await changes.next() != nil)
        time.set(5_000)
        #expect(await changes.next() != nil)
        #expect(computer.presenceSessionSerial() == nil && computer.reachabilitySnapshot.state == .closed)
        #expect(await computer.connectionSnapshot() == .disconnected)
        #expect(await !computer.offersProfileOperation("fleet.status"))
        time.set(9_000)
        #expect(await changes.next() != nil)
        #expect(computer.presenceSessionSerial() == 2)

        await computer.stop()
        #expect(computer.presenceSessionSerial() == nil)
        while await changes.next() != nil {}
    }

    /// What was sent to a watch and not read yet, up to its end.
    private static func rest(of watch: any ManagementWatch) async -> (notices: [Data], end: ManagementWatchEnd?) {
        var notices: [Data] = []
        for await event in watch.events {
            switch event {
            case let .notice(body): notices.append(body)
            case let .ended(end): return (notices, end)
            }
        }
        return (notices, nil)
    }

    /// A world of one computer. Its story begins at 500,000, and it's played at 1,000,000.
    private static func world(steps: String, changes: String = "[]", files: [String: String], lists: String = "{}",
                              delay: Int = 0, clock: String = "now", moments: String = "[]",
                              time: HandTime = HandTime()) throws -> DemoWorld {
        let index = """
        {"mark": "alfonso-demo-world-v1", "format": 3, "starts_at": 500000, "still_at": 0, "delay": \(delay),
         "clock": "\(clock)", "moments": \(moments), "names": {}, "instead": {}, "posts": [],
         "computers": [{"id": "barn", "key": "ba", "name": "Barn", "box": "00"}],
         "lists": \(lists), "steps": \(steps), "changes": \(changes)}
        """
        let files = files.merging(["index.json": index]) { old, _ in old }
        return try DemoWorld(files: Set(files.keys), clock: time.clock) { Data((files[$0] ?? "").utf8) }
    }

    private static func computer(steps: String, changes: String = "[]", files: [String: String], lists: String = "{}",
                                 delay: Int = 0, clock: String = "now", moments: String = "[]",
                                 time: HandTime = HandTime()) throws -> DemoComputer {
        let world = try world(steps: steps, changes: changes, files: files, lists: lists, delay: delay, clock: clock,
                              moments: moments, time: time)
        return DemoComputer(world: world, computer: try #require(world.computers.first))
    }
}

/// A clock that only moves when a test says so.
private final class HandTime: Sendable {
    private struct Sleeper {
        let until: Int64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: Int64 = 0
        var sleepers: [UUID: Sleeper] = [:]
        var cancelled: Set<UUID> = []
    }

    private let startedAt: Int64
    private let state = LockedValue(State())

    init(startedAt: Int64 = 1_000_000) { self.startedAt = startedAt }

    var clock: DemoClock {
        DemoClock(startedAt: startedAt, elapsed: { self.state.withLock(\.now) }, sleep: { try await self.sleep(until: $0) })
    }

    var sleepers: Int { state.withLock { $0.sleepers.count } }

    func set(_ now: Int64) {
        let awake = state.withLock { state in
            state.now = now
            let due = state.sleepers.filter { $0.value.until <= now }
            due.keys.forEach { state.sleepers[$0] = nil }
            return due.values.map(\.continuation)
        }
        awake.forEach { $0.resume() }
    }

    /// Lets the other tasks run until so many of them sleep.
    func waitForSleepers(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        let limit = ContinuousClock.now + .seconds(30)
        while sleepers != count {
            guard ContinuousClock.now < limit else {
                Issue.record("\(sleepers) tasks sleep instead of \(count)", sourceLocation: sourceLocation)
                return
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    private func sleep(until: Int64) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let result: Result<Void, any Error>? = state.withLock { state in
                    if state.cancelled.remove(id) != nil { return .failure(CancellationError()) }
                    if until <= state.now { return .success(()) }
                    state.sleepers[id] = Sleeper(until: until, continuation: continuation)
                    return nil
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            let sleeper = state.withLock { state in
                // Cancelled before it has begun to sleep: the operation above looks here.
                if state.sleepers[id] == nil { state.cancelled.insert(id) }
                return state.sleepers.removeValue(forKey: id)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }
}
