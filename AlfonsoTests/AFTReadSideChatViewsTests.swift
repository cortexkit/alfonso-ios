import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor struct AFTReadSideChatViewsTests {
    @Test(arguments: AFTReadSideChatViewsSamples.allCases)
    func theSamplesMatchTheirPin(_ samples: AFTReadSideChatViewsSamples) throws {
        #expect(try samples.digest("SHA256SUMS") == samples.sumsDigest)
        #expect(try samples.digest("README.md") == samples.readmeDigest)
        let sums = String(decoding: try samples.data("SHA256SUMS"), as: UTF8.self)
        let lines = sums.split(separator: "\n")
        #expect(lines.count == 42)
        for line in lines {
            let fields = line.split(separator: " ")
            try #require(fields.count == 2)
            #expect(try samples.digest(String(fields[1])) == String(fields[0]), "\(fields[1])")
        }
    }

    @Test(arguments: AFTReadSideChatViewsSamples.allCases)
    func allThirteenServedViewsDecodeUnderTheirRequestedPins(_ samples: AFTReadSideChatViewsSamples) async throws {
        let served = try #require(samples.servedResult("02-views")["views"] as? [String: Any])
        let pins = served.keys.sorted()
        try #require(pins.count == 13)
        let client = AFTReadSideChatViewsReplay(samples: samples, templates: [:])
        let reply = try await client.toolDisplayViews(pins)
        var cache = ToolDisplayCache()
        let unavailable = try cache.mergeViews(reply, requested: Set(pins))
        #expect(unavailable.isEmpty)
        #expect(Set(cache.views.keys) == Set(pins))
        #expect(cache.views.values.filter { $0.revision == 2 }.count == (samples == .v2 ? 7 : 0))
        for (pin, expected) in served {
            let json = try #require(ToolCallJSON.encode(expected), "\(pin): malformed served view")
            #expect(cache.views[pin]?.json == json, "\(pin): decoded view differs from the served view")
        }
    }

    @Test(arguments: AFTReadSideChatViewsSamples.allCases)
    func everyServedCallDrawsItsTemplateRow(_ samples: AFTReadSideChatViewsSamples) async throws {
        let templates = try samples.templatesByDigest()
        try #require(templates.count == 18)
        let pinsByCall = try samples.pagePinsByCall()
        let pagePins = Set(pinsByCall.values)
        // The views sample also serves alternate pins with no call on this page.
        try #require(pagePins.count == 9)
        let client = AFTReadSideChatViewsReplay(samples: samples, templates: templates, pagePins: pagePins)
        let harness = "broca", session = "alfonso:head"
        let messages = try samples.messagesWithCalls()
        let calls = messages.flatMap(\.toolCalls)
        let keys = calls.compactMap(\.callKey)
        try #require(calls.count == 32 && keys.sorted() == Self.expected.keys.sorted(),
                     "01-page: expected all 32 call keys; decoded \(keys)")

        let display = ToolDisplayStore(client: client, harness: harness, session: session)
        display.updateShownCalls(calls)
        display.setOnScreen(true)
        defer { display.setOnScreen(false) }
        await display.refresh()
        display.receive(records: try samples.records())
        #expect(await client.replayed == Set(["02-views"] + Array(templates.values)),
                "The production readers must consume every served reply")
        #expect(Set(display.cache.views.keys) == pagePins)
        #expect(display.cache.records.count == 32)
        #expect(Set(display.cache.completions.keys) == ["read-not-allowed"])
        #expect(display.cache.detailsAvailable.isEmpty)

        try await Self.checkRows(messages, display: display, rows: ToolRowStore(), samples: samples,
                                 templates: templates, pinsByCall: pinsByCall)
    }

    /// A chat that opens again asks for newer views than the ones it holds.
    @Test func aNewerViewReplacesTheHeldOneAndRewordsTheFold() async throws {
        let samples = AFTReadSideChatViewsSamples.v1
        let templates = try samples.templatesByDigest()
        let pinsByCall = try samples.pagePinsByCall()
        let harness = "broca", session = "alfonso:head"
        let client = AFTReadSideChatViewsReplay(samples: samples, templates: templates, pagePins: Set(pinsByCall.values))
        let messages = try samples.messagesWithCalls()
        let calls = messages.flatMap(\.toolCalls)
        let display = ToolDisplayStore(client: client, harness: harness, session: session)
        display.updateShownCalls(calls)
        display.setOnScreen(true)
        defer { display.setOnScreen(false) }
        await display.refresh()
        display.receive(records: try samples.records())

        let changedCalls = calls.filter { AFTReadSideChatViewsSamples.v2.revision(for: $0.name) == 2 }
        let changedPins = Set(changedCalls.compactMap(\.schemaPin))
        try #require(changedPins.count == 4)
        let held = try changedPins.sorted().map { pin in (pin, try #require(display.view(for: pin))) }
        try #require(held.allSatisfy { $0.1.revision == 1 })
        let rows = ToolRowStore()
        try await Self.checkRows(messages, display: display, rows: rows, samples: .v1,
                                 templates: templates, pinsByCall: pinsByCall)

        let cases = [
            ("bash-kill-not-stopped", "Stopped 1 command", "Tried to stop 1 command"),
            ("outline-files", "Read 1 file", "Listed 1 folder"),
            ("read-not-found", "Read 1 file", "Tried to read 1 file"),
            ("read-folder", "Read 1 file", "Listed 1 folder"),
            ("read-issue", "Read 1 file", "Read 1 issue"),
            ("read-pull-request", "Read 1 file", "Read 1 pull request"),
        ]
        let table = try ChatFoldFixtures.table()
        let values = try ChatFoldFixtures.values("work", in: table)
        let before = Self.wording(from: display)
        let folds = try cases.map { key, oldWords, _ in
            let call = try #require(changedCalls.first { $0.callKey == key })
            let item = ChatFold.Item.call(ChatFold.Call(id: key, source: call))
            let fold = ChatFold([item], values: values, table: table, wording: before)
            #expect(Self.phrases(in: fold) == [oldWords], "\(key): held revision")
            return (item, fold)
        }

        await client.serveUpgrade(pins: changedPins)
        display.updateShownCalls(changedCalls)
        await display.refresh()
        display.updateShownCalls(calls)
        for (pin, oldView) in held {
            let view = try #require(display.view(for: pin), "\(pin): the upgrade left no usable view")
            try #require(view.revision == 2, "\(pin): the store did not replace the held revision 1")
            #expect(view.row == oldView.row && view.page == oldView.page, "\(pin): the templates changed")
            let oldSchema = try #require((ToolCallJSON.decode(oldView.json) as? [String: Any])?["recordSchema"])
            let schema = try #require((ToolCallJSON.decode(view.json) as? [String: Any])?["recordSchema"])
            #expect(ToolCallJSON.encode(schema) == ToolCallJSON.encode(oldSchema), "\(pin): the record schema changed")
        }
        #expect(await client.replayed == ["02-views"], "Only the views are reread")
        // The records the upgraded views speak of come with the chat's entries.
        let changedKeys = Set(changedCalls.compactMap(\.callKey))
        display.receive(records: try AFTReadSideChatViewsSamples.v2.records().filter { changedKeys.contains($0.key) })

        let after = Self.wording(from: display)
        #expect(before.records["bash-kill-not-stopped"] == after.records["bash-kill-not-stopped"],
                "The failed stop should reword from the view alone")
        for ((key, _, newWords), (item, fold)) in zip(cases, folds) {
            #expect(!fold.wordsStillHold(under: after), "\(key): the chat must rebuild the held fold")
            let updated = ChatFold([item], values: values, table: table, wording: after)
            #expect(Self.phrases(in: updated) == [newWords], "\(key): upgraded revision")
        }
        try await Self.checkRows(messages, display: display, rows: rows, samples: .v2,
                                 templates: templates, pinsByCall: pinsByCall)
    }

    private static func wording(from display: ToolDisplayStore) -> ChatCallWording {
        ChatCallWording(summaries: display.callSummaries, records: display.cache.records, starts: display.cache.starts)
    }

    private static func phrases(in fold: ChatFold) -> [String] {
        fold.rows.flatMap { row -> [String] in
            if case .stretch(let stretch) = row { return stretch.summary.phrases }
            return []
        }
    }

    private static func checkRows(_ messages: [AgentTranscriptMessage], display: ToolDisplayStore,
                                  rows: ToolRowStore, samples: AFTReadSideChatViewsSamples,
                                  templates: [String: String], pinsByCall: [String: String]) async throws {
        let width: CGFloat = 402
        let contentWidth = width - 2 * TranscriptRowView.horizontalPadding
        rows.zone = "UTC"
        rows.textSize = "large"
        rows.beginDraw(display.drawGeneration)
        await rows.prepare(messages.map(AlfonChatEntry.turn), width: contentWidth, display: display)

        for message in messages {
            let entry = AlfonChatEntry.turn(message)
            let prepared = rows.rows(for: entry, width: contentWidth)
            let transcript = ToolRowPreviewTranscriptView(entry: entry, width: width, prepared: prepared, onSelect: { _ in })
            transcript.frame = CGRect(x: 0, y: 0, width: width,
                                      height: ToolRowPreviewTranscriptView.height(entry: entry, width: width, store: rows))
            transcript.layoutIfNeeded()
            for call in message.toolCalls {
                let key = try #require(call.callKey)
                #expect(call.schemaPin == pinsByCall[key], "\(key): the decoder changed the served pin")
                // A failed requirement names the call without hiding failures on other calls.
                try? Self.checkRow(key, call: call, display: display, samples: samples,
                                   templates: templates, prepared: prepared[call.index])
            }
            let names = message.toolCalls.compactMap(\.callKey)
            #expect(ToolRowSamples.descendants(transcript, ToolTemplateRowView.self).count == names.count,
                    "\(names): expected a drawn template row for every call")
            #expect(ToolRowSamples.descendants(transcript, ToolChipFlowView.self).isEmpty,
                    "\(names): the transcript drew a bare tool chip")
        }
    }

    private static func checkRow(_ key: String, call: AgentToolCall, display: ToolDisplayStore,
                                 samples: AFTReadSideChatViewsSamples, templates: [String: String],
                                 prepared: ToolRowPrepared?) throws {
        let pin = try #require(call.schemaPin, "\(key): 01-page lost the schema pin")
        let view = try #require(display.view(for: pin), "\(key): 02-views did not supply a usable view for \(pin)")
        #expect(view.provider == "aft")
        #expect(view.revision == samples.revision(for: call.name), "\(key): wrong served view revision")
        let row = try #require(view.row, "\(key): the view has no row digest")
        let page = try #require(view.page, "\(key): the view has no page digest")
        #expect(templates[row] == "04-template-\(call.name)-row-1", "\(key): unexpected row template \(row)")
        #expect(templates[page] == "04-template-\(call.name)-page-1", "\(key): unexpected page template \(page)")
        try #require(display.admittedTemplate(for: row) != nil, "\(key): the phone refused row template \(row)")
        #expect(display.admittedTemplate(for: page, profile: .page) != nil, "\(key): the phone refused page template \(page)")
        #expect(display.cache.records[key] != nil, "\(key): 03-records did not supply a record for the call")
        let prepared = try #require(prepared, "\(key): the admitted row template did not evaluate or measure")
        #expect(!prepared.timing.fillFailed, "\(key): the row's record fill failed")
        let header = try #require(flattened(prepared.measurement.nodes).first { $0.node["c"]?.string == "ToolHeader" },
                                  "\(key): the row drew no ToolHeader")
        let words = try #require(expected[key])
        #expect(header.node["p"]?["title"]?.string == words.title, "\(key): row title")
        #expect((header.node["p"]?["subtitle"]?.string ?? "") == words.second, "\(key): row second part")
        let end = flattened(header.children).compactMap { $0.node["p"]?["text"]?.string }
        #expect(end.contains(words.end), "\(key): row right end")
    }

    private static func flattened(_ nodes: [ToolRowNode]) -> [ToolRowNode] {
        nodes.flatMap { [$0] + flattened($0.children) }
    }

    // The title, second part and right end from the producer's case.json files.
    // Keep these independent of the reply so a different template cannot set its own expectations.
    private static let expected: [String: (title: String, second: String, end: String)] = [
        "bash-kill-already-finished": ("Finish a short synthetic command", "", "Already finished"),
        "bash-kill-not-stopped": ("Wait for a task whose outcome is unknown", "", "Not stopped"),
        "bash-kill-stopped": ("Wait in the background for the samples", "", "Stopped"),
        "bash-status-exit-0": ("Finish a short synthetic command", "", "Exit 0"),
        "bash-status-exit-101": ("Finish a short synthetic command", "", "Exit 101"),
        "bash-status-not-found": ("bash-0000000000000000", "", "Not found"),
        "bash-status-running": ("Wait in the background for the samples", "", "Running"),
        "bash-status-stopped": ("Wait in the background for the samples", "", "Stopped"),
        "bash-watch-exit-0": ("Finish after a short wait", "", "Exit 0"),
        "bash-watch-still-running": ("Print a line, then keep running", "", "Still running"),
        "bash-watch-timed-out": ("Wait in the background for the samples", "", "Timed out"),
        "glob-files": ("**/*.rs", "", "1 file"),
        "glob-no-files": ("**/*.zig", "", "0+ files"),
        "grep-matches": ("fn ", "src", "3 matches in 1 file"),
        "grep-no-matches": ("never_present_needle", "", "No matches"),
        "outline-file": ("display.rs", "src", "3 symbols"),
        "outline-files": ("src", "", "2 files"),
        "outline-folder": ("src", "", "1+ files"),
        "outline-not-found": ("missing.rs", "src", "Not found"),
        "read-failed": ("display.rs", "src", "Failed"),
        "read-file": ("display.rs", "src", "40 lines"),
        "read-folder": ("src", "", "2 entries"),
        "read-issue": ("Issue #1919", "cortexkit/aft", "12 comments"),
        "read-lines": ("display.rs", "src", "lines 10–20"),
        "read-not-allowed": ("notes.txt", "srv/shared", "Not allowed"),
        "read-not-found": ("missing.rs", "src", "Not found"),
        "read-one-line": ("display.rs", "src", "line 5"),
        "read-picture": ("shot.png", "docs", "4×3"),
        "read-pull-request": ("Pull request #1966", "cortexkit/aft", "1 comment"),
        "search-no-results": ("never_present_needle", "src", "0+ results"),
        "search-results": ("retire", "src", "1+ results"),
        "zoom-symbols": ("publish and 2 more", "display.rs", "3 symbols"),
    ]
}

enum AFTReadSideChatViewsSamples: String, CaseIterable, Sendable {
    case v1 = "phone-reader-aft-read-side-v1"
    case v2 = "phone-reader-aft-read-side-v2"

    var sumsDigest: String {
        switch self {
        case .v1: "e295c556f9a8436065bd13e217cb6b7b42b5a023d9f341a7461b5866401ec9e2"
        case .v2: "e0f7cbff75af1946f4e8df6259834db630b255cdc47472fa56ebfe136e80c329"
        }
    }

    var readmeDigest: String {
        switch self {
        case .v1: "fc2bc618ba4cf0964cd03a0ef9b4a7da00d07e6e18b7ed49ea0bf093dfe699fd"
        case .v2: "8797f3070b2ea2dd64e9f86465c63db5438359963b3bf8e1fd558079b6844b78"
        }
    }

    func revision(for tool: String) -> Int64 {
        self == .v2 && ["bash_kill", "outline", "read", "zoom"].contains(tool) ? 2 : 1
    }

    private var folder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(rawValue)")
    }

    func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    func digest(_ name: String) throws -> String {
        SHA256.hash(data: try data(name)).map { String(format: "%02x", $0) }.joined()
    }

    func request(_ name: String) throws -> [String: Any] {
        try ToolDisplayWire.object(data(name + ".request.json"))
    }

    // Read fixture expectations separately from the phone's decoding path.
    func servedResult(_ name: String) throws -> [String: Any] {
        let envelope = try ToolDisplayWire.object(data(name + ".json"))
        return try #require(envelope["result"] as? [String: Any], "\(name): missing served result")
    }

    func messagesWithCalls() throws -> [AgentTranscriptMessage] {
        try AgentTranscriptDecoder.decode(servedResult("01-page")).messages.filter { !$0.toolCalls.isEmpty }
    }

    func records() throws -> [String: ToolCallRecord] {
        try ToolCallRecordsReply.decode(servedResult("03-records")).calls
    }

    func pagePinsByCall() throws -> [String: String] {
        let messages = try #require(servedResult("01-page")["messages"] as? [[String: Any]])
        var pins: [String: String] = [:]
        for message in messages {
            let parts = try #require(message["parts"] as? [[String: Any]])
            for part in parts where part["type"] as? String == "tool" {
                let key = try #require(part["callKey"] as? String)
                let pin = try #require(part["schemaPin"] as? String, "\(key): no pin in the served page")
                try #require(pins.updateValue(pin, forKey: key) == nil, "\(key): duplicate call in the served page")
            }
        }
        return pins
    }

    func templatesByDigest() throws -> [String: String] {
        let suffix = ".request.json"
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var templates: [String: String] = [:]
        for file in files.sorted() where file.hasPrefix("04-template-") && file.hasSuffix(suffix) {
            let name = String(file.dropLast(suffix.count))
            let params = try #require(request(name)["params"] as? [String: Any])
            let digest = try #require(params["digest"] as? String)
            try #require(templates.updateValue(name, forKey: digest) == nil, "\(file): duplicate digest \(digest)")
        }
        return templates
    }
}

/// Stands in for transport only. The display store builds its own requests and
/// receives the producer's unmodified reply bytes.
private actor AFTReadSideChatViewsReplay: ManagementClient {
    private var samples: AFTReadSideChatViewsSamples
    let templates: [String: String]
    let pagePins: Set<String>?
    private var upgradedPins: Set<String>?
    private(set) var replayed: Set<String> = []

    init(samples: AFTReadSideChatViewsSamples, templates: [String: String], pagePins: Set<String>? = nil) {
        self.samples = samples
        self.templates = templates
        self.pagePins = pagePins
    }

    func serveUpgrade(pins: Set<String>) {
        samples = .v2
        upgradedPins = pins
        replayed.removeAll()
    }

    func isOperationAvailable(_ method: String) async -> Bool { Self.operation(method) != nil }

    private static func operation(_ method: String) -> FedOperation? {
        switch FedOperation(rawValue: method) {
        case .displayViews: .displayViews
        case .displayTemplate: .displayTemplate
        default: nil
        }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let operation = try #require(Self.operation(method), "Unexpected replay operation \(method)")
        let name: String
        switch operation {
        case .displayViews: name = "02-views"
        case .displayTemplate:
            let digest = try #require(params["digest"] as? String)
            name = try #require(templates[digest], "No display.template sample for \(digest)")
        default: throw ManagementCallError(message: "Unexpected replay operation \(method)")
        }

        var request = try samples.request(name)
        var expected = try #require(request["params"] as? [String: Any])
        var sent: [String: Any] = params
        switch operation {
        case .displayViews:
            // The producer sets the chat context; the phone reads views by pin alone.
            #expect(expected.removeValue(forKey: "harness") as? String == "broca")
            #expect(expected.removeValue(forKey: "session") as? String == "alfonso:head")
            if let requestedPins = upgradedPins ?? pagePins {
                // The phone asks for the pins of the calls it shows.
                let pins = try #require(expected["pins"] as? [String]).filter(requestedPins.contains)
                #expect(Set(pins) == requestedPins)
                expected["pins"] = pins
            }
            if let upgradedPins {
                // The store already holds revision 1 of these pins.
                expected["held"] = Dictionary(uniqueKeysWithValues: upgradedPins.map { ($0, Int64(1)) })
            }
            // The producer sorts pins; the store asks in first-seen call order.
            sent["pins"] = (try #require(sent["pins"] as? [String])).sorted()
        default: break
        }
        request["params"] = expected
        let wanted = try #require(ToolCallJSON.encode(request))
        let actual = try #require(ToolCallJSON.encode(["method": method, "params": sent]))
        #expect(actual == wanted, "\(name): phone request differs from the recorded sample")

        do {
            let body = try samples.data(name + ".json")
            let decoded = try FedManagementClient.decodeReply(body: body, method: method)
            #expect(replayed.insert(name).inserted, "\(name): reply replayed twice")
            return decoded
        } catch {
            Issue.record("\(name): \(method) could not decode the recorded reply: \(error)")
            throw error
        }
    }
}
