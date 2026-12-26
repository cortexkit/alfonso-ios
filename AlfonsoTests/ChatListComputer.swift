import Foundation
import SubcFed
import Synchronization
@testable import Alfonso

/// An entry of a chat, as Chat Views writes it on the wire.
struct ChatListSample: @unchecked Sendable {
    /// JSON values only. A copy is made with every change, so nothing is shared.
    var raw: [String: Any]

    init(_ raw: [String: Any]) { self.raw = raw }

    var id: String { raw["id"] as? String ?? "" }
    var place: String { raw["place"] as? String ?? "" }

    var content: [String: Any] {
        get { raw["content"] as? [String: Any] ?? [:] }
        set { raw["content"] = newValue }
    }

    /// The same entry with other content or another state.
    func with(state: String? = nil, _ content: [String: Any] = [:]) -> Self {
        var copy = self
        copy.raw["state"] = state
        copy.content.merge(content) { $1 }
        return copy
    }

    /// Belongs to the turn that `id` began.
    func inTurn(_ id: String) -> Self {
        var copy = self
        copy.raw["turn"] = id
        return copy
    }

    static func place(_ message: Int, _ part: Int = 0) -> String { String(format: "%010d.%05d", message, part) }

    private static func entry(_ kind: String, _ id: String, message: Int, part: Int? = nil, state: String? = nil,
                              speaks: Bool = false, _ content: [String: Any]) -> Self {
        var content = content
        // A finished step says when it was finished. Without that, a reply an
        // hour old reads as one that never was.
        if ["passage", "thinking", "say", "call"].contains(kind), content["step"] == nil, state != "writing", state != "running" {
            content["step"] = ["completedAtMs": 1_797_940_800_500 + message * 1_000]
        }
        var raw: [String: Any] = [
            "id": id, "kind": kind, "place": place(message, part ?? 0), "message": "m\(message)", "ordinal": message,
            "atMs": 1_797_940_800_000 + message * 1_000, "turn": "run_1", "content": content,
        ]
        raw["part"] = part.map(String.init)
        raw["state"] = state
        if speaks { raw["simple"] = true }
        return Self(raw)
    }

    /// The person's message with the number `message`. `id` is the one it was
    /// sent under.
    static func person(_ text: String, message: Int, id: String? = nil, files: [[String: Any]] = []) -> Self {
        var content: [String: Any] = ["text": text, "parts": [["type": "text", "text": text, "partKey": "0"]]]
        if !files.isEmpty { content["files"] = files }
        return entry("person", id ?? "m\(message)", message: message, speaks: true, content)
    }

    /// A message of the person's that has no place in the chat yet.
    static func waiting(_ text: String, id: String, sentAtMs: Int = 1_797_940_800_000, state: String = "waiting",
                        _ facts: [String: Any] = [:]) -> Self {
        Self(["id": id, "kind": "person", "place": String(format: "~%015d", sentAtMs), "state": state, "simple": true, "atMs": sentAtMs,
              "content": ["text": text, "parts": [], "effectId": "app-\(id)", "acceptedAtMs": sentAtMs,
                          "state": state == "waiting" ? "queued" : "unsent"].merging(facts) { $1 }])
    }

    /// Words the Fonso writes. The ones that close its turn speak to the person.
    static func passage(_ text: String, message: Int, part: Int = 0, final: Bool = true, writing: Bool = false,
                        richUi: [String: Any]? = nil) -> Self {
        var content: [String: Any] = ["text": text]
        if final { content["final"] = true }
        content["richUi"] = richUi
        return entry("passage", "m\(message)#\(part)", message: message, part: part, state: writing ? "writing" : nil, speaks: final, content)
    }

    static func thinking(_ text: String, message: Int, part: Int = 0, writing: Bool = false) -> Self {
        entry("thinking", "m\(message)#\(part)", message: message, part: part, state: writing ? "writing" : nil, ["text": text])
    }

    /// A message the Fonso sends with its own tool.
    static func say(_ text: String, message: Int, part: Int = 0, _ facts: [String: Any] = [:]) -> Self {
        entry("say", "m\(message)#csay\(part)", message: message, part: part, speaks: true,
              ["text": text, "callId": "say\(part)", "callKey": "k\(message).\(part)", "level": "chat"].merging(facts) { $1 })
    }

    static func call(_ tool: String, message: Int, part: Int = 0, input: [String: Any] = [:], state: String? = nil,
                     _ facts: [String: Any] = [:]) -> Self {
        let arguments = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        var content: [String: Any] = [
            "tool": tool, "callId": "c\(part)", "callKey": "k\(message).\(part)", "input": input, "inputTruncatedFields": [],
            "arguments": arguments, "argumentsTruncated": false, "startedAtMs": 1_797_940_800_000 + message * 1_000,
        ]
        if state == nil { content["finishedAtMs"] = 1_797_940_800_500 + message * 1_000 }
        return entry("call", "m\(message)#cc\(part)", message: message, part: part, state: state, content.merging(facts) { $1 })
    }

    /// What reached the Fonso from others, with the record of what woke it.
    static func arrival(_ text: String, message: Int, sender: String = "prefrontal", wake: [String: Any]? = nil,
                        _ facts: [String: Any] = [:]) -> Self {
        var content: [String: Any] = ["text": text, "notice": ["deliveredAs": "idle_start", "sender": sender],
                                      "parts": [["type": "injected", "text": text, "partKey": "0"]]]
        content["wake"] = wake
        return entry("arrival", "m\(message)", message: message, content.merging(facts) { $1 })
    }

    static func unreadable(message: Int) -> Self {
        entry("unreadable", "m\(message)", message: message, speaks: true, ["unreadable": true])
    }

    /// The chat's own state.
    static func chat(isWorking: Bool, _ facts: [String: Any] = [:]) -> Self {
        Self(["id": "chat", "kind": "chat", "place": "~~", "simple": true, "content": [
            "activity": ["state": isWorking ? "busy" : "idle", "atMs": 1_797_940_800_000],
            "lastRun": ["runId": "run_1", "state": isWorking ? "active" : "completed"],
            "attachments": ["maxFiles": 4, "maxImages": 4], "harness": "broca",
        ].merging(facts) { $1 }])
    }
}

extension ChatListSample {
    /// Messages of a test that was written for whole messages, as the entries
    /// that Chat Views makes of them: one for each part, in their order.
    static func entries(_ messages: [AgentTranscriptMessage]) -> [Self] {
        messages.enumerated().flatMap { index, message in entries(message, message: index + 1) }
    }

    private static func entries(_ turn: AgentTranscriptMessage, message: Int) -> [Self] {
        func named(_ sample: Self, isWhole: Bool = false) -> Self {
            var sample = sample
            if let id = turn.messageID {
                sample.raw["message"] = id
                sample.raw["id"] = isWhole ? turn.clientMessageID ?? id : sample.id.replacingOccurrences(of: "m\(message)#", with: "\(id)#")
            }
            if let time = turn.createdAtMs { sample.raw["atMs"] = time }
            return sample
        }
        if turn.unreadable { return [named(.unreadable(message: message), isWhole: true)] }
        guard turn.role == "assistant" else {
            guard turn.isOwnMessage else {
                return [named(.arrival(turn.text, message: message, sender: turn.notice?.sender ?? "prefrontal"), isWhole: true)]
            }
            let files = turn.files.map { file -> [String: Any] in
                var raw: [String: Any] = [:]
                raw["filename"] = file.filename
                raw["mime"] = file.mime
                raw["byteCount"] = file.byteCount
                raw["sha256"] = file.sha256
                raw["width"] = file.width
                raw["height"] = file.height
                return raw
            }
            return [named(.person(turn.text, message: message, files: files), isWhole: true)]
        }
        let parts = turn.$text.parts ?? turn.reasoning.indices.map { .reasoning($0) }
            + (turn.text.isEmpty ? [] : [.text(turn.text)]) + turn.spokenMessages.indices.map { .said($0) }
            + turn.toolCalls.indices.map { .call($0) }
        let lastText = parts.lastIndex { if case .text = $0 { true } else { false } }
        return parts.enumerated().map { index, part in
            switch part {
            case .text(let words): named(.passage(words, message: message, part: index, final: index == lastText && index == parts.count - 1))
            case .reasoning(let at): named(.thinking(turn.reasoning[at], message: message, part: index))
            case .said(let at): named(.say(turn.spokenMessages[at].text, message: message, part: index))
            case .call(let at): named(call(turn.toolCalls[at], message: message, part: index))
            }
        }
    }

    private static func call(_ call: AgentToolCall, message: Int, part: Int) -> Self {
        let input = call.input.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        var facts: [String: Any] = [:]
        facts["schemaPin"] = call.schemaPin
        facts["callKey"] = call.callKey
        facts["callId"] = call.callID
        facts["outputBytes"] = call.outputBytes
        return .call(call.name, message: message, part: part, input: input,
                     state: call.phase == .running ? "running" : call.isError ? "failed" : nil, facts)
    }

    /// A notice that came with the result of the call at `part`. `notice` has
    /// its sender, its words, how it was delivered and its records.
    static func rode(_ notice: [String: Any], message: Int, part: Int = 0, number: Int = 0) -> Self {
        var facts = notice
        let sender = facts.removeValue(forKey: "sender") as? String ?? "prefrontal"
        facts["notice"] = ["sender": sender, "deliveredAs": facts.removeValue(forKey: "deliveredAs") ?? "tool_result"]
        facts["rode"] = "m\(message)#cc\(part)"
        var ride = arrival("", message: message, facts)
        ride.raw["id"] = "rode/m\(message)/\(part)/\(number)"
        ride.raw["place"] = "\(place(message, part)).\(number)"
        return ride
    }

    /// A reply that was recorded as a row of a transcript page, with words or
    /// with nothing at all. Its entry also says when the step was finished,
    /// what went wrong with it and which model answered instead.
    static func step(_ row: [String: Any], message: Int) -> Self {
        let text = row["text"] as? String ?? ""
        let step = row.filter { ["completedAtMs", "completion", "error", "modelFallback"].contains($0.key) }
        var reply = text.isEmpty ? entry("empty", "", message: message, [:]) : passage(text, message: message)
        reply.content["step"] = step
        reply.raw["message"] = row["messageId"]
        reply.raw["id"] = "\(row["messageId"] ?? "m\(message)")" + (text.isEmpty ? "" : "#0")
        reply.raw["atMs"] = row["createdAtMs"]
        return reply
    }

    /// The entries as the app reads them, without the chat's own state.
    static func read(_ samples: [Self]) -> [ChatListEntry] {
        samples.compactMap { ChatListEntry($0.raw) }.filter { $0.kind != .chat }
    }

    /// What the screen is given to draw for a chat that holds these entries and
    /// nothing else. A `chat` among them says how the chat stands. A test that
    /// draws one chat again and again passes the same `drawer`, and from which
    /// entry on they are others than the last time (nil: only the chat's state).
    static func drawing(_ samples: [Self], values: ChatLevelsTable.Values = ChatTranscriptFixture.everything,
                        changedFrom: Int? = 0, by drawer: ChatListDrawer = .init(table: ChatLevelsTable.load()),
                        settings adjust: @Sendable (inout ChatListDrawer.Settings) -> Void = { _ in }) async -> ChatListDrawer.Drawing {
        let entries = read(samples)
        var settings = ChatListDrawer.Settings(values: values)
        settings.agentName = "Sable"
        adjust(&settings)
        return await drawer.draw(.init(
            view: .full, entries: entries, runs: [.init(count: entries.count, from: nil, before: nil, entriesAbove: nil)],
            state: samples.last { $0.id == "chat" }.map { ChatListState($0.raw) }, changedFrom: changedFrom,
            trouble: nil, refused: nil, openings: 1), settings: settings)
    }
}

extension ChatListSample {
    /// The entries of recorded messages, with the numbers they have, and with
    /// what the recording says of each call: the name of its part, its times,
    /// its result and how it ended.
    static func page(_ messages: [AgentTranscriptMessage]) -> [Self] {
        // Chat Views puts a result with its call, so a tool's own message is no entry.
        let messages = messages.filter { $0.role != "tool" }
        var calls = messages.map { $0.toolCalls[...] }
        return entries(messages).map { sample in
            guard let number = sample.raw["ordinal"] as? Int else { return sample }
            var sample = sample
            let ordinal = Int(messages[number - 1].ordinal)
            sample.raw["ordinal"] = ordinal
            sample.raw["place"] = place(ordinal).prefix(10) + sample.place.dropFirst(10)
            guard sample.raw["kind"] as? String == "call", let call = calls[number - 1].popFirst() else { return sample }
            sample.raw["part"] = call.partKey ?? sample.raw["part"]
            sample.content["startedAtMs"] = call.startedAtMs
            sample.content["finishedAtMs"] = call.finishedAtMs
            sample.content["content"] = call.output
            sample.content["unanswered"] = call.unanswered
            if call.isError { sample.content["isError"] = true }
            return sample
        }
    }
}

/// A computer with one chat, which it serves the way Chat Views does: a watch
/// opens with the newest stretch and then brings what changes, and a read
/// brings another stretch. Any other call gets the answer in `answers`, or is
/// refused as one that the computer doesn't have.
final class ChatListComputer: ManagementClient {
    struct Call: Sendable {
        let method: String
        let members: [String: String]
    }

    private struct State {
        var number: UInt64 = 100
        var log = "log"
        var entries: [String: ChatListSample] = [:]
        var calls: [Call] = []
        var watches: [ScriptedWatch] = []
        var refusal: ManagementWatchEnd?
        var answers: [String: @Sendable ([String: any Sendable]) throws -> Data] = [:]
        var isSilent = false
        /// The computer's own time, in milliseconds.
        var clock: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    }

    private let state: Synchronization.Mutex<State>
    private let atOnce: Int

    /// Hands out at most `atOnce` entries in one answer.
    init(_ entries: [ChatListSample] = [.chat(isWorking: false)], atOnce: Int = 30) {
        self.atOnce = atOnce
        state = Synchronization.Mutex(State())
        put(entries)
    }

    /// `count` messages of the person's, `line 1` and so on.
    convenience init(lines count: Int, atOnce: Int = 30) {
        self.init((1...count).map { .person("line \($0)", message: $0) }, atOnce: atOnce)
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var watches: [ScriptedWatch] { state.withLock { $0.watches } }
    /// The chat's calls, without the ones about tools, details and so on.
    var chatCalls: [Call] {
        calls.filter { [FedOperation.sessionChatWatch.rawValue, FedOperation.sessionChatRead.rawValue].contains($0.method) }
    }

    // MARK: What happens in the chat

    /// Adds entries, or replaces the ones with their ids, and says so in one
    /// notice.
    func put(_ entries: [ChatListSample]) {
        tell { state in
            for entry in entries {
                var entry = entry
                entry.raw["rev"] = state.number
                state.entries[entry.id] = entry
            }
            return entries.compactMap { state.entries[$0.id]?.raw }
        }
    }

    func put(_ entries: ChatListSample...) { put(entries) }

    /// Changes one entry.
    func change(_ id: String, state new: String? = nil, _ content: [String: Any] = [:]) {
        guard let entry = state.withLock({ $0.entries[id] }) else { return }
        put(entry.with(state: new, content))
    }

    /// Takes entries out of the chat.
    func withdraw(_ ids: String...) { withdraw(ids) }

    func withdraw(_ ids: [String]) {
        tell { state in
            for id in ids { state.entries[id] = nil }
            return ids.map { ["id": $0, "rev": state.number, "kind": "other", "state": "withdrawn"] }
        }
    }

    /// The person's message `id`, which waited, gets its place in the chat.
    func store(_ id: String, message: Int) {
        guard let entry = state.withLock({ $0.entries[id] }) else { return }
        put(.person(entry.content["text"] as? String ?? "", message: message, id: id))
    }

    /// Changes the chat without a word to anybody who watches it.
    func loseNotices(_ change: () -> Void) {
        state.withLock { $0.isSilent = true }
        change()
        state.withLock { $0.isSilent = false }
    }

    private func tell(_ change: (inout State) -> [[String: Any]]) {
        state.withLock { state in
            let after = state.number
            state.number += 1
            let entries = change(&state)
            guard !state.isSilent else { return }
            let notice = WatchTestSupport.notice(["log": state.log, "asOf": state.number, "after": after, "entries": entries,
                                                  "atMs": state.clock()])
            for watch in state.watches { watch.send(notice) }
        }
    }

    // MARK: What happens to the computer

    /// Sets the computer's clock. Its answers say what time it is there.
    func setClock(_ clock: @escaping @Sendable () -> Int64) { state.withLock { $0.clock = clock } }

    /// Ends every watch, as a lost connection does.
    func loseConnection() {
        state.withLock { state in
            for watch in state.watches { watch.send(WatchTestSupport.ended(ManagementWatchEnd.sessionLost)) }
            state.watches = []
        }
    }

    /// Serves another history under another name, as after a rewrite.
    func startNewLog(_ entries: [ChatListSample]) {
        state.withLock { state in
            state.log += "'"
            state.entries = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        }
    }

    /// Refuses the chat with `code`, or serves it again.
    func refuse(_ code: String?) {
        state.withLock {
            $0.refusal = code.map { ManagementWatchEnd(reason: ManagementWatchEnd.moduleError, moduleErrorCode: $0) }
        }
    }

    /// Refuses the chat as a computer does to which this phone hasn't proved
    /// on this connection that it runs the genuine app.
    func refuseUnproven() {
        state.withLock { $0.refusal = ManagementWatchEnd(reason: ManagementWatchEnd.notExposed) }
    }

    /// Answers any other call.
    func answer(_ operation: FedOperation, with reply: @escaping @Sendable ([String: any Sendable]) throws -> Data) {
        state.withLock { $0.answers[operation.rawValue] = reply }
    }

    func answer(_ operation: FedOperation, _ reply: String) {
        answer(operation) { _ in Data(reply.utf8) }
    }

    // MARK: Serving

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let answer = state.withLock { state in
            state.calls.append(Call(method: method, members: params.mapValues { "\($0)" }))
            return state.answers[method]
        }
        if let answer { return try answer(params) }
        guard method == FedOperation.sessionChatRead.rawValue else {
            throw ManagementCallError(message: "\(method): not here", code: "unknown_operation")
        }
        return try state.withLock { state in
            if let refusal = state.refusal { throw ManagementCallError(message: "refused", code: refusal.moduleErrorCode) }
            let held = Self.placed(state)
            let around = params["around"] as? String
            let call = params["aroundCall"] as? String
            let shown: ArraySlice<ChatListSample>
            if let before = params["before"] as? String {
                shown = held.prefix { $0.place < before }.suffix(atOnce)
            } else if let after = params["after"] as? String {
                shown = held.drop { $0.place < after }.prefix(atOnce)
            } else if let name = around ?? call {
                guard let at = held.firstIndex(where: {
                    call == nil ? $0.id == name || $0.raw["message"] as? String == name : $0.content["callKey"] as? String == name
                }) else {
                    return Self.data(["log": state.log, "asOf": state.number, "neverSeen": [name]])
                }
                shown = held[max(0, at - atOnce / 2)..<min(held.count, at + atOnce / 2)]
            } else {
                shown = held.suffix(atOnce)
            }
            return Self.data(Self.answer(shown, of: held, state: state, view: params["view"] as? String))
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        try state.withLock { state in
            state.calls.append(Call(method: method, members: params.mapValues { "\($0)" }))
            guard method == FedOperation.sessionChatWatch.rawValue else { throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported) }
            if let refusal = state.refusal { throw refusal }
            let held = Self.placed(state)
            let watch = ScriptedWatch([WatchTestSupport.notice(
                Self.answer(held.suffix(atOnce), of: held, state: state, view: params["view"] as? String))])
            state.watches.append(watch)
            return watch
        }
    }

    /// The entries that stand in the chat, in order.
    private static func placed(_ state: State) -> [ChatListSample] {
        state.entries.values.filter { !$0.place.hasPrefix("~") }.sorted { $0.place < $1.place }
    }

    private static func answer(_ shown: ArraySlice<ChatListSample>, of held: [ChatListSample], state: State,
                               view: String?) -> [String: Any] {
        var stretch: [String: Any] = [:]
        if shown.startIndex > held.startIndex { stretch["from"] = shown.first?.place }
        if shown.endIndex < held.endIndex { stretch["before"] = held[shown.endIndex].place }
        var entries = shown.map(\.raw)
        if shown.endIndex == held.endIndex {
            entries += state.entries.values.filter { $0.place.hasPrefix("~") }.sorted { $0.place < $1.place }.map(\.raw)
        }
        if view == "simple" { entries.removeAll { $0["simple"] as? Bool != true } }
        return ["log": state.log, "asOf": state.number, "stretches": [stretch], "view": view ?? "full", "entries": entries,
                "atMs": state.clock()]
    }

    private static func data(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    /// Ends every watch with a refusal of the module's, and refuses the chat
    /// from then on.
    func endWatches(refusing code: String) {
        refuse(code)
        state.withLock { state in
            for watch in state.watches { watch.send(WatchTestSupport.ended(ManagementWatchEnd.moduleError, code: code)) }
            state.watches = []
        }
    }

    /// Refuses the chat with all that a module can say about it.
    func refuse(_ code: String, message: String, detail: FedJSONValue? = nil) {
        state.withLock {
            $0.refusal = ManagementWatchEnd(reason: ManagementWatchEnd.moduleError, moduleErrorCode: code,
                                            moduleErrorMessage: message, moduleErrorDetail: detail)
        }
    }
}

extension ChatListSample {
    /// A transcript page that a test was written with, as the chat's entries.
    static func entries(page: Data) throws -> [Self] {
        guard let object = TranscriptJSONNormalizer.camelize(try JSONSerialization.jsonObject(with: page)) as? [String: Any] else {
            throw ManagementCallError(message: "not a page")
        }
        return entries(AgentTranscriptDecoder.decode(object).messages)
    }
}

/// A computer whose chat is served by `chat` and everything else by `other`,
/// for tests that already have a computer for what they're about.
struct ChatListHost: ManagementClient {
    let chat: ChatListComputer
    let other: any ManagementClient

    var computerID: String? { other.computerID }

    private static func isOfTheChat(_ method: String) -> Bool {
        [FedOperation.sessionChatWatch.rawValue, FedOperation.sessionChatRead.rawValue].contains(method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await Self.isOfTheChat(method)
            ? chat.call(method: method, params: params) : other.call(method: method, params: params)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        try await Self.isOfTheChat(method)
            ? chat.watch(method: method, params: params) : other.watch(method: method, params: params)
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        if Self.isOfTheChat(method) { return true }
        return await other.isOperationAvailable(method)
    }

    func uploadPayloadLimit() async throws -> Int { try await other.uploadPayloadLimit() }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        try await other.uploadCall(method: method, params: params, payload: payload, dispatchAllowed: dispatchAllowed)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await other.callTracked(method: method, params: params)
    }
}
