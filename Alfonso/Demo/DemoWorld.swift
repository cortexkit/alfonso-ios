import Foundation
import SubcFed

/// The time a demo runs in. It counts milliseconds from the moment the world
/// was loaded, so all its computers share one start.
struct DemoClock: Sendable {
    /// The present moment at the start, in Unix milliseconds.
    let startedAt: Int64
    /// How long the world has been running, in milliseconds.
    let elapsed: @Sendable () -> Int64
    /// Returns once `elapsed` has reached this many milliseconds, or throws
    /// when its task is cancelled.
    let sleep: @Sendable (_ until: Int64) async throws -> Void

    /// Starts now. `ContinuousClock` also counts while the phone is asleep.
    static func live() -> DemoClock {
        let start = ContinuousClock.now
        return DemoClock(
            startedAt: Int64(Date.now.timeIntervalSince1970 * 1_000),
            elapsed: {
                let (seconds, attoseconds) = (ContinuousClock.now - start).components
                return seconds * 1_000 + attoseconds / 1_000_000_000_000_000
            },
            sleep: { try await Task.sleep(until: start + .milliseconds($0), clock: .continuous) })
    }
}

/// A mistake in a world's folder: what is wrong, and where.
struct DemoWorldMistake: LocalizedError, Equatable {
    let place: String
    let what: String
    var errorDescription: String? { "\(place): \(what)" }
}

/// An invented world of computers whose answers are files, for showing the app
/// to somebody who has no computer with CortexKit. `demo-world/README.md`
/// describes the folder's format.
///
/// Loading checks the whole index, so a mistake shows here and never while a
/// person uses the demo. What a file means is known only to the app's readers.
struct DemoWorld: Sendable {
    static let mark = "alfonso-demo-world-v1"
    static let format: UInt64 = 3

    struct Computer: Sendable, Equatable {
        let id: String
        let key: String
        let name: String
        let box: String
    }

    /// What a step, a change or an entry of `then` does. Each kind allows only
    /// some of these members; the others stay empty.
    struct Effects: Sendable {
        var makes: [String] = []
        var ends: [String] = []
        var adds: [String: [String]] = [:]
        var answers: [String: String] = [:]
        var opens: [String: [String]] = [:]
        var notices: [String: [String]] = [:]
        var tells: [String] = []

        var isEmpty: Bool {
            makes.isEmpty && ends.isEmpty && adds.isEmpty && answers.isEmpty && opens.isEmpty
                && notices.isEmpty && tells.isEmpty
        }
    }

    struct Step: Sendable {
        let at: Int64
        let computer: String
        let reachable: Bool?
        let restarts: Bool
        let effects: Effects
    }

    struct Later: Sendable {
        let after: Int64
        let effects: Effects
    }

    struct Change: Sendable {
        let computer: String
        let call: String
        let when: [String: FedJSONValue]
        let nth: Int?
        /// Nil: the service isn't ready, and nothing else happens.
        let reply: String?
        let effects: Effects
        let then: [Later]
    }

    struct Post: Sendable, Equatable {
        let computer: String
        let room: String
        let text: String
    }

    let clock: DemoClock
    /// The moment at which the story begins, in Unix milliseconds: the index's
    /// own, or the present one.
    let startsAt: Int64
    let stillAt: Int64
    let delay: Int64
    let computers: [Computer]
    let steps: [Step]
    let changes: [Change]
    let posts: [Post]
    /// By computer and list, the files whose values stand in it at the start.
    let lists: [String: [String: [String]]]
    /// The parameter with which each operation names one thing.
    let names: [String: String]
    /// For each file, the facts and the files that take its place, in the order
    /// in which they are tried.
    let instead: [String: [(fact: String, file: String)]]
    private let bodies: [String: DemoBody]

    func body(_ file: String) -> DemoBody? { bodies[file] }

    /// Every operation that this computer answers or lets watch at some moment.
    func operations(of computer: String) -> Set<String> {
        var calls: Set<String> = []
        func add(_ effects: Effects) {
            calls.formUnion(effects.answers.keys)
            calls.formUnion(effects.opens.keys)
        }
        for step in steps where step.computer == computer { add(step.effects) }
        for change in changes where change.computer == computer {
            calls.insert(change.call)
            change.then.forEach { add($0.effects) }
        }
        return Set(calls.map(Self.operation))
    }

    static func operation(in call: String) -> String {
        String(call.prefix { $0 != " " })
    }

    /// The order in which a player goes through the names of an object: by
    /// their UTF-8 bytes, so that every language agrees.
    static func inOrder(_ names: some Sequence<String>) -> [String] {
        names.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }
}

// MARK: - Loading

extension DemoWorld {
    static func load(from folder: URL, clock: DemoClock = .live()) throws -> DemoWorld {
        // The folder's own list of names, not a look at each path: the
        // simulator's disk also finds a name written with other capitals, the
        // phone's doesn't.
        let names = FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []
        return try DemoWorld(files: Set(names), clock: clock) {
            try Data(contentsOf: folder.appendingPathComponent($0))
        }
    }

    init(files: Set<String>, clock: DemoClock, read: (String) throws -> Data) throws {
        let indexName = "index.json"
        guard files.contains(indexName) else {
            throw DemoWorldMistake(place: indexName, what: "the folder doesn't have it")
        }
        let value: FedJSONValue
        do {
            value = try FedJSONValue(any: JSONSerialization.jsonObject(with: read(indexName), options: .fragmentsAllowed))
        } catch {
            throw DemoWorldMistake(place: indexName, what: "it can't be read as JSON (\(error))")
        }
        let index = try DemoIndexEntry(value, at: indexName).members()

        // First of all: another format has other members, and complaining about
        // those would hide the reason.
        let mark = try index.required("mark")
        guard try mark.text() == Self.mark else { throw mark.mistake("it must be \(Self.mark)") }
        let format = try index.required("format")
        guard case .integer(Self.format) = format.value else { throw format.mistake("this player plays format \(Self.format)") }
        try index.allow(["mark", "format", "starts_at", "still_at", "delay", "clock", "moments", "names", "computers",
                         "lists", "steps", "changes", "instead", "posts"])

        self.clock = clock
        let written = try index.required("starts_at").whole()
        let clockEntry = try index.required("clock")
        let distance: Int64?
        switch try clockEntry.text() {
        case "own": (startsAt, distance) = (written, nil)
        case "now": (startsAt, distance) = (clock.startedAt, clock.startedAt - written)
        default: throw clockEntry.mistake("it must be \"own\" or \"now\"")
        }
        stillAt = try index.required("still_at").whole()
        delay = try index.required("delay").whole()
        names = try index.required("names").object().mapValues { try $0.text() }

        computers = try index.required("computers").array().map { entry in
            let its = try entry.members()
            try its.allow(["id", "key", "name", "box"])
            return try Computer(id: its.required("id").text(), key: its.required("key").text(),
                                name: its.required("name").text(), box: its.required("box").text())
        }
        var known = DemoIndexNames(files: files, names: names)
        for computer in computers {
            guard known.lists.updateValue([], forKey: computer.id) == nil else {
                throw DemoWorldMistake(place: "\(indexName), computers", what: "two of them have the id \(computer.id)")
            }
        }

        var lists: [String: [String: [String]]] = [:]
        for (computer, entry) in try index.optional("lists")?.inOrder() ?? [] {
            try known.checkComputer(computer, entry)
            for (name, files) in try entry.inOrder() {
                guard DemoBody.isOneName(name) else {
                    throw files.mistake("a list's name has only letters, digits, _ and -")
                }
                known.lists[computer, default: []].insert(name)
                lists[computer, default: [:]][name] = try files.array().map {
                    try known.file($0, use: .startsList, computer: computer)
                }
            }
        }
        self.lists = lists

        var last: Int64 = 0
        steps = try index.required("steps").array().map { entry in
            let its = try entry.members()
            try its.allow(["at", "computer", "reachable", "restarts", "answers", "opens", "notices"])
            let at = try its.required("at")
            let moment = try at.whole()
            guard moment >= last else { throw at.mistake("the steps must stand in the order of time") }
            last = moment
            let computer = try known.computer(its.required("computer"))
            let reachable = try its.optional("reachable")?.flag()
            let restarts = try its.optional("restarts")
            if try restarts?.flag() == true, reachable != false {
                throw entry.mistake("restarts goes only with \"reachable\": false")
            }
            return try Step(at: moment, computer: computer, reachable: reachable, restarts: restarts?.flag() ?? false,
                            effects: known.effects(its, computer: computer))
        }

        changes = try index.required("changes").array().map { entry in
            let its = try entry.members()
            try its.allow(["computer", "call", "when", "nth", "reply", "makes", "ends", "tells", "adds", "then"])
            let computer = try known.computer(its.required("computer"))
            let nth = try its.optional("nth")
            let count = try nth?.whole()
            if let nth, let count, count < 1 { throw nth.mistake("it counts from 1") }
            let replyEntry = try its.required("reply")
            let reply = replyEntry.value == .null ? nil : try known.file(replyEntry, use: .sent, computer: computer)
            var before: Int64 = 0
            let then: [Later] = try its.optional("then")?.array().map { entry in
                let its = try entry.members()
                try its.allow(["after", "adds", "answers", "opens", "notices", "makes", "ends", "tells"])
                let after = try its.required("after")
                let moment = try after.whole()
                guard moment >= before else { throw after.mistake("the entries of then must stand in the order of time") }
                before = moment
                return try Later(after: moment, effects: known.effects(its, computer: computer))
            } ?? []
            let effects = try known.effects(its, computer: computer)
            if reply == nil, !effects.isEmpty || !then.isEmpty {
                throw entry.mistake("with \"reply\": null nothing else happens, so it can't have other effects")
            }
            return try Change(computer: computer, call: known.call(its.required("call")),
                              when: its.optional("when")?.object().mapValues(\.value) ?? [:],
                              nth: count.map(Int.init), reply: reply, effects: effects, then: then)
        }

        var instead: [String: [(fact: String, file: String)]] = [:]
        for (file, entry) in try index.required("instead").inOrder() {
            try known.checkFile(file, entry)
            instead[file] = try entry.inOrder().map { fact, other in
                (fact, try known.file(other, use: nil, computer: nil))
            }
        }
        self.instead = instead
        try Self.checkForCircles(instead, place: "\(indexName), instead")

        posts = try index.required("posts").array().map { entry in
            let its = try entry.members()
            try its.allow(["computer", "room", "text"])
            return try Post(computer: known.computer(its.required("computer")),
                            room: its.required("room").text(), text: its.required("text").text())
        }

        let momentEntries = try index.required("moments").array()
        let moments = try Set(momentEntries.map { try $0.text() })
        var bodies: [String: DemoBody] = [:]
        var found: Set<String> = []
        for file in Self.inOrder(known.used) {
            bodies[file] = try DemoBody(read(file), file: file, moments: moments, moveBy: distance, found: &found)
        }
        self.bodies = bodies
        for entry in momentEntries where try !found.contains(entry.text()) {
            throw entry.mistake("no file has a member with this name")
        }
        try Self.check(known.uses, bodies: bodies, instead: instead, lists: known.lists)
    }

    private static func checkForCircles(_ instead: [String: [(fact: String, file: String)]], place: String) throws {
        var done: Set<String> = []
        func visit(_ file: String, after path: [String]) throws {
            guard !path.contains(file) else {
                throw DemoWorldMistake(place: place, what: "\(file) takes its own place in the end")
            }
            guard !done.contains(file) else { return }
            for other in instead[file] ?? [] { try visit(other.file, after: path + [file]) }
            done.insert(file)
        }
        for file in inOrder(instead.keys) { try visit(file, after: []) }
    }

    /// Whether each file fits where the index uses it, and with it every file
    /// that can take its place there.
    private static func check(_ uses: [DemoIndexNames.Use], bodies: [String: DemoBody],
                              instead: [String: [(fact: String, file: String)]], lists: [String: Set<String>]) throws {
        for use in uses {
            var files = [use.file]
            // Values of a list are taken as they are, without a look into `instead`.
            var next = use.kind == .sent ? 0 : 1
            while next < files.count {
                files += (instead[files[next]] ?? []).map(\.file).filter { !files.contains($0) }
                next += 1
            }
            for file in files {
                guard let body = bodies[file] else { continue }
                if use.kind != .sent, !body.isJSON {
                    throw DemoWorldMistake(place: use.place, what: "\(file) isn't JSON, and a list has only JSON values")
                }
                for list in body.lists {
                    if use.kind == .startsList {
                        throw DemoWorldMistake(place: use.place, what: "\(file) names the list \(list), but no list is there before the start")
                    }
                    guard lists[use.computer]?.contains(list) == true else {
                        throw DemoWorldMistake(place: use.place, what: "\(file) names the list \(list), and \(use.computer) has no such list")
                    }
                }
            }
        }
    }
}

/// What the index has named so far, to check each further name against.
private struct DemoIndexNames {
    struct Use {
        enum Kind { case sent, added, startsList }
        let file: String
        let kind: Kind
        let computer: String
        let place: String
    }

    let files: Set<String>
    let names: [String: String]
    /// By computer. A computer without lists has an empty set.
    var lists: [String: Set<String>] = [:]
    private(set) var used: Set<String> = []
    private(set) var uses: [Use] = []

    init(files: Set<String>, names: [String: String]) {
        self.files = files
        self.names = names
    }

    func checkComputer(_ id: String, _ entry: DemoIndexEntry) throws {
        guard lists[id] != nil else { throw entry.mistake("there's no computer \(id)") }
    }

    func computer(_ entry: DemoIndexEntry) throws -> String {
        let id = try entry.text()
        try checkComputer(id, entry)
        return id
    }

    mutating func checkFile(_ name: String, _ entry: DemoIndexEntry) throws {
        guard files.contains(name) else { throw entry.mistake("there's no file \(name)") }
        used.insert(name)
    }

    mutating func file(_ entry: DemoIndexEntry, use: Use.Kind?, computer: String?) throws -> String {
        let name = try entry.text()
        try checkFile(name, entry)
        if let use, let computer { uses.append(Use(file: name, kind: use, computer: computer, place: entry.place)) }
        return name
    }

    /// `ask.get` or `ask.get ask_soup`. The second fits only if `names` says
    /// which parameter of the operation has the thing.
    func checkCall(_ call: String, _ entry: DemoIndexEntry) throws {
        let operation = DemoWorld.operation(in: call)
        guard !operation.isEmpty else { throw entry.mistake("it doesn't name an operation") }
        guard operation == call || names[operation] != nil else {
            throw entry.mistake("\(call) is for one thing, and names doesn't say which parameter of \(operation) has it")
        }
    }

    func call(_ entry: DemoIndexEntry) throws -> String {
        let call = try entry.text()
        try checkCall(call, entry)
        return call
    }

    /// The members that say what happens. Which of them may be there, the
    /// caller has checked.
    mutating func effects(_ its: DemoIndexMembers, computer: String) throws -> DemoWorld.Effects {
        var effects = DemoWorld.Effects()
        effects.makes = try its.optional("makes")?.array().map { try $0.text() } ?? []
        effects.ends = try its.optional("ends")?.array().map { try $0.text() } ?? []
        effects.tells = try its.optional("tells")?.array().map { try call($0) } ?? []
        for (list, files) in try its.optional("adds")?.inOrder() ?? [] {
            guard lists[computer]?.contains(list) == true else { throw files.mistake("\(computer) has no list \(list)") }
            effects.adds[list] = try files.array().map { try file($0, use: .added, computer: computer) }
        }
        for (call, answer) in try its.optional("answers")?.inOrder() ?? [] {
            try checkCall(call, answer)
            effects.answers[call] = try file(answer, use: .sent, computer: computer)
        }
        for (call, files) in try its.optional("opens")?.inOrder() ?? [] {
            try checkCall(call, files)
            effects.opens[call] = try files.array().map { try file($0, use: .sent, computer: computer) }
        }
        for (call, files) in try its.optional("notices")?.inOrder() ?? [] {
            try checkCall(call, files)
            effects.notices[call] = try files.array().map { try file($0, use: .sent, computer: computer) }
        }
        return effects
    }
}

/// One value of the index and where it stands.
private struct DemoIndexEntry {
    let value: FedJSONValue
    let place: String

    init(_ value: FedJSONValue, at place: String) {
        self.value = value
        self.place = place
    }

    func mistake(_ what: String) -> DemoWorldMistake { DemoWorldMistake(place: place, what: what) }

    func text() throws -> String {
        guard case let .string(text) = value else { throw mistake("it must be a text") }
        return text
    }

    func flag() throws -> Bool {
        guard case let .boolean(flag) = value else { throw mistake("it must be true or false") }
        return flag
    }

    func whole() throws -> Int64 {
        guard case let .integer(number) = value, let number = Int64(exactly: number) else {
            throw mistake("it must be a whole number, not below zero")
        }
        return number
    }

    func array() throws -> [DemoIndexEntry] {
        guard case let .array(values) = value else { throw mistake("it must be a list") }
        return values.enumerated().map { DemoIndexEntry($1, at: "\(place)[\($0)]") }
    }

    func object() throws -> [String: DemoIndexEntry] {
        guard case let .object(values) = value else { throw mistake("it must be an object") }
        let separator = place.contains(",") ? "." : ", "
        return Dictionary(uniqueKeysWithValues: values.dictionary.map { name, value in
            (name, DemoIndexEntry(value, at: "\(place)\(separator)\(name)"))
        })
    }

    func inOrder() throws -> [(name: String, entry: DemoIndexEntry)] {
        let values = try object()
        return DemoWorld.inOrder(values.keys).compactMap { name in values[name].map { (name, $0) } }
    }

    func members() throws -> DemoIndexMembers { DemoIndexMembers(entry: self, members: try object()) }
}

private struct DemoIndexMembers {
    let entry: DemoIndexEntry
    let members: [String: DemoIndexEntry]

    func allow(_ names: Set<String>) throws {
        guard let other = DemoWorld.inOrder(members.keys).first(where: { !names.contains($0) }) else { return }
        throw entry.mistake("a member \(other) isn't known here")
    }

    func required(_ name: String) throws -> DemoIndexEntry {
        guard let member = members[name] else { throw entry.mistake("the member \(name) is missing") }
        return member
    }

    func optional(_ name: String) throws -> DemoIndexEntry? { members[name] }
}

// MARK: - Bodies

/// The bytes of one file, cut where a mark stands, with its moments already
/// moved. A player only puts the pieces together.
struct DemoBody: Sendable {
    enum Piece: Sendable, Equatable {
        case bytes(Data)
        /// The names after the `@`, which were separated by dots.
        case mark([String])
    }

    let pieces: [Piece]
    /// Whether it's JSON. Any other file is passed on byte for byte.
    let isJSON: Bool

    /// The lists whose values this file shows.
    var lists: [String] {
        pieces.compactMap { if case let .mark(names) = $0 { Self.list(in: names) } else { nil } }
    }

    func has(_ mark: String) -> Bool { pieces.contains(.mark([mark])) }

    /// `list.oak` names a list, `list` alone would be a parameter.
    static func list(in mark: [String]) -> String? {
        mark.count > 1 && mark[0] == "list" ? mark.dropFirst().joined(separator: ".") : nil
    }

    static func isOneName(_ text: String) -> Bool { !text.isEmpty && text.utf8.allSatisfy(isInName) }

    private static func isInName(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"): true
        default: false
        }
    }

    /// `text` is what stands between the quotation marks.
    private static func mark(in text: ArraySlice<UInt8>) -> [String]? {
        guard text.first == UInt8(ascii: "@") else { return nil }
        let names = text.dropFirst().split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard names.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isInName) }) else { return nil }
        return names.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Without a distance the moments stay as they are written. `found`
    /// collects the names of `moments` that the file has.
    init(_ data: Data, file: String, moments: Set<String>, moveBy distance: Int64?, found: inout Set<String>) throws {
        isJSON = file.hasSuffix(".json")
        guard isJSON else {
            pieces = [.bytes(data)]
            return
        }
        do {
            _ = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        } catch {
            throw DemoWorldMistake(place: file, what: "it isn't JSON (\(error.localizedDescription))")
        }
        guard String(data: data, encoding: .utf8) != nil, !data.starts(with: [0xEF, 0xBB, 0xBF]) else {
            throw DemoWorldMistake(place: file, what: "it must be UTF-8 without a mark at its beginning")
        }

        /// An object or a list that is open where the reader stands. `name` is
        /// the member whose value comes next, or the one whose list this is.
        struct Level { let isObject: Bool; var name: String?; var awaitsName: Bool }
        let bytes = [UInt8](data)
        var pieces: [Piece] = []
        var kept: [UInt8] = []
        var levels: [Level] = []
        var at = 0

        func notAMoment(_ name: String) -> DemoWorldMistake {
            DemoWorldMistake(place: file, what: "\(name) is one of the moments, but its value isn't a moment")
        }
        // The syntax is known to be good, so it's enough to tell the tokens apart.
        while at < bytes.count {
            let byte = bytes[at]
            let begin = at
            let name = levels.last?.name
            let momentName = name.flatMap { moments.contains($0) ? $0 : nil }
            switch byte {
            case UInt8(ascii: "{"):
                levels.append(Level(isObject: true, name: nil, awaitsName: true))
                kept.append(byte)
                at += 1
            case UInt8(ascii: "["):
                // Its values belong to the same member, but a list in a list doesn't.
                let isDirect = levels.last?.isObject == true
                levels.append(Level(isObject: false, name: isDirect ? name : nil, awaitsName: false))
                kept.append(byte)
                at += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                _ = levels.popLast()
                kept.append(byte)
                at += 1
            case UInt8(ascii: ","):
                if levels.last?.isObject == true {
                    levels[levels.count - 1].awaitsName = true
                    levels[levels.count - 1].name = nil
                }
                kept.append(byte)
                at += 1
            case UInt8(ascii: "\""):
                at += 1
                while at < bytes.count, bytes[at] != UInt8(ascii: "\"") { at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1 }
                at = min(at + 1, bytes.count)
                let token = bytes[begin..<at]
                let inner = token.dropFirst().dropLast()
                if levels.last?.awaitsName == true {
                    let name = (try? JSONDecoder().decode(String.self, from: Data(token))) ?? String(decoding: inner, as: UTF8.self)
                    levels[levels.count - 1].awaitsName = false
                    levels[levels.count - 1].name = name
                    if moments.contains(name) { found.insert(name) }
                    kept += token
                } else if let mark = Self.mark(in: inner) {
                    pieces += [.bytes(Data(kept)), .mark(mark)]
                    kept = []
                } else if let momentName {
                    let text = String(decoding: inner, as: UTF8.self)
                    guard let moved = DemoMoment.moved(text, by: distance ?? 0) else { throw notAMoment(momentName) }
                    kept += distance == nil ? Array(token) : Array("\"\(moved)\"".utf8)
                } else {
                    kept += token
                }
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "a")...UInt8(ascii: "z"):
                while at < bytes.count, Self.isInName(bytes[at]) || bytes[at] == UInt8(ascii: ".") || bytes[at] == UInt8(ascii: "+") {
                    at += 1
                }
                let token = bytes[begin..<at]
                let text = String(decoding: token, as: UTF8.self)
                if let momentName, text != "null" {
                    guard let number = Int64(text) else { throw notAMoment(momentName) }
                    let (moved, isTooFar) = number.addingReportingOverflow(distance ?? 0)
                    guard !isTooFar else { throw notAMoment(momentName) }
                    kept += Array(String(moved).utf8)
                } else {
                    kept += token
                }
            default:
                kept.append(byte)
                at += 1
            }
        }
        self.pieces = pieces + [.bytes(Data(kept))]
    }
}

/// A moment as RFC 3339 text.
enum DemoMoment {
    /// The moment this many milliseconds later, in UTC, with as many digits
    /// after the seconds as `text` has. The app's readers care whether there
    /// are any. Nil when `text` isn't such a moment.
    static func moved(_ text: String, by milliseconds: Int64) -> String? {
        guard let match = text.wholeMatch(
            of: /([0-9]{4})-([0-9]{2})-([0-9]{2})[Tt]([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.([0-9]+))?(?:[Zz]|([+-])([0-9]{2}):([0-9]{2}))/)
        else { return nil }
        let parts = match.output
        guard let year = Int64(parts.1), let month = Int64(parts.2), let day = Int64(parts.3),
              let hour = Int64(parts.4), let minute = Int64(parts.5), let second = Int64(parts.6),
              (1...12).contains(month), day >= 1, day <= days(in: month, of: year), hour < 24, minute < 60, second < 60
        else { return nil }
        var zone: Int64 = 0
        if let sign = parts.8, let hours = parts.9.flatMap({ Int64($0) }), let minutes = parts.10.flatMap({ Int64($0) }) {
            guard hours < 24, minutes < 60 else { return nil }
            zone = (hours * 60 + minutes) * (sign == "-" ? -60 : 60)
        }
        let digits = parts.7.map(String.init) ?? ""
        let thousandths = Int64((digits + "000").prefix(3)) ?? 0
        let seconds = daysSince1970(year, month, day) * 86_400 + hour * 3_600 + minute * 60 + second - zone
        let (total, isTooFar) = (seconds * 1_000 + thousandths).addingReportingOverflow(milliseconds)
        guard !isTooFar else { return nil }

        let (whole, rest) = divided(total, by: 1_000)
        let (dayNumber, time) = divided(whole, by: 86_400)
        let date = date(ofDay: dayNumber)
        guard (0...9_999).contains(date.year) else { return nil }
        func padded(_ number: Int64, _ width: Int) -> String {
            let text = String(number)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        // Whole milliseconds don't touch the digits behind them.
        let fraction = String((padded(rest, 3) + digits.dropFirst(3)).prefix(digits.count))
        return "\(padded(date.year, 4))-\(padded(date.month, 2))-\(padded(date.day, 2))T"
            + "\(padded(time / 3_600, 2)):\(padded(time / 60 % 60, 2)):\(padded(time % 60, 2))"
            + (fraction.isEmpty ? "Z" : ".\(fraction)Z")
    }

    /// Rounded down, also below zero.
    private static func divided(_ number: Int64, by divisor: Int64) -> (Int64, Int64) {
        let (quotient, rest) = number.quotientAndRemainder(dividingBy: divisor)
        return rest < 0 ? (quotient - 1, rest + divisor) : (quotient, rest)
    }

    private static func days(in month: Int64, of year: Int64) -> Int64 {
        switch month {
        case 2: year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    // Both count in years that begin in March, so that a leap day is the last
    // day of its year, and in spans of 400 years, which all have 146,097 days.
    private static func daysSince1970(_ year: Int64, _ month: Int64, _ day: Int64) -> Int64 {
        let (span, yearInSpan) = divided(month <= 2 ? year - 1 : year, by: 400)
        let dayInYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        return span * 146_097 + yearInSpan * 365 + yearInSpan / 4 - yearInSpan / 100 + dayInYear - 719_468
    }

    private static func date(ofDay number: Int64) -> (year: Int64, month: Int64, day: Int64) {
        let (span, day) = divided(number + 719_468, by: 146_097)
        let yearInSpan = (day - day / 1_460 + day / 36_524 - day / 146_096) / 365
        let dayInYear = day - (365 * yearInSpan + yearInSpan / 4 - yearInSpan / 100)
        let shifted = (5 * dayInYear + 2) / 153
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        return (span * 400 + yearInSpan + (month <= 2 ? 1 : 0), month, dayInYear - (153 * shifted + 2) / 5 + 1)
    }
}
