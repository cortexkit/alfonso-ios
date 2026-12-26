import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@Suite(.serialized) @MainActor
struct MagicContextChatViewsTests {
    @Test func theSamplesMatchThePublishedTag() throws {
        #expect(try MagicContextViewSamples.digest("SHA256SUMS") ==
                "46716f8810b4a4325a2ed0fe128ace8ff7038e6e449d92d9ac32a249ea9cd0ec")
        #expect(try MagicContextViewSamples.digest("README.md") ==
                "e67dd8213b5bf9b558c05e6b42625130b58fcfe55ffa9d21b5c99cb5dd8f5fa9")
        let manifest = String(decoding: try MagicContextViewSamples.data("SHA256SUMS"), as: UTF8.self)
        let lines = manifest.split(separator: "\n")
        #expect(lines.count == 72)
        var files: Set<String> = ["SHA256SUMS", "README.md"]
        for line in lines {
            let fields = line.split(separator: " ")
            try #require(fields.count == 2)
            let file = String(fields[1])
            #expect(files.insert(file).inserted, "Duplicate manifest entry: \(file)")
            #expect(try MagicContextViewSamples.digest(file) == String(fields[0]), "\(file)")
        }
        #expect(files == Set(try MagicContextViewSamples.files()))
    }

    @Test func allTwentyOneCallsDrawFourteenServedRowsAndSevenLegacyChips() async throws {
        let replay = try await LoadedReplay()
        defer { replay.display.setOnScreen(false) }
        let calls = replay.messages.flatMap(\.toolCalls)
        try #require(calls.count == 21)
        #expect(calls.compactMap(\.callKey).sorted() == Self.rowTitles.keys.sorted())
        #expect(replay.display.cache.views.count == 7)
        #expect(Set(replay.display.cache.records.keys) == Set(Self.rowTitles.keys))
        let allowedDetails = ["ctx_keep-0-green", "ctx_memory-0-green", "ctx_note-0-green",
                              "ctx_note-1-green", "ctx_reduce-0-green", "ctx_search-0-green"]
        #expect(replay.display.cache.detailsAvailable == Set(allowedDetails))
        #expect(await replay.client.replayed == Set(["02-views"] + Array(replay.templates.values)))

        let rows = await replay.prepareRows()
        var legacy: [String: String] = [:]
        for message in replay.messages {
            let call = try #require(message.toolCalls.first)
            try #require(message.toolCalls.count == 1, "Expected one call per served message")
            let (transcript, prepared) = replay.draw(message, using: rows)
            if let key = call.callKey {
                try? checkServedRow(call, key: key, replay: replay, transcript: transcript, prepared: prepared[call.index])
            } else {
                let id = try #require(call.callID)
                legacy[id] = call.name
                #expect(call.schemaPin == nil && prepared.isEmpty, "\(id) \(call.name): legacy should have no template")
                #expect(ToolRowSamples.descendants(transcript, ToolTemplateRowView.self).isEmpty, "\(id) \(call.name)")
                let chips = ToolRowSamples.descendants(transcript, ToolChipFlowView.self).flatMap(\.chips)
                #expect(chips.count == 1 && chips.first?.call == call, "\(id) \(call.name): expected one legacy chip")
            }
        }
        #expect(legacy == Self.legacyCalls)

        // These two designs have no page, but the transcript reader can still fetch their detail.
        for key in ["ctx_keep-0-green", "ctx_reduce-0-green"] {
            let call = try replay.call(key)
            #expect(await replay.display.detail(for: call)?.detail != nil, "\(key): served detail did not decode")
        }
    }

    @Test func historyRowNamesTheReturnedMessageRange() async throws {
        let replay = try await LoadedReplay()
        defer { replay.display.setOnScreen(false) }
        let key = "ctx_expand-0-green"
        let message = try #require(replay.messages.first { $0.toolCalls.first?.callKey == key })
        let (transcript, _) = replay.draw(message, using: await replay.prepareRows())
        let title = try #require(headerTitle(in: transcript), "\(key): missing the drawn history title")
        #expect(title == "Opened earlier history · messages 120 to 121", "\(key): drew \(title)")
        #expect(!title.contains("245"), "\(key): the row named the requested range")
    }

    @Test func everyExactStoredResultSuppliesAnAnsweredPhaseAndPreservesErrors() async throws {
        let replay = try await LoadedReplay()
        defer { replay.display.setOnScreen(false) }
        for key in Self.rowTitles.keys.sorted() {
            let row = try replay.call(key)
            try? await checkExactStoredResult(row, key: key, replay: replay)
        }
        let replies = await replay.client.replayed.filter { $0.hasPrefix("07-call-") }
        #expect(Set(replies) == Set(Self.rowTitles.keys.map { "07-call-\($0)" }))
    }

    private func checkExactStoredResult(_ row: AgentToolCall, key: String, replay: LoadedReplay) async throws {
        let exact = try #require(await replay.chat.wholeCall(for: row), "\(key): missing the exact stored reply")
        #expect(exact.phase == nil, "\(key): expected no stored phase on the wire")
        #expect(exact.output?.isEmpty == false, "\(key): exact read lost the stored result text")
        let error = key.hasSuffix("-red")
        #expect(exact.isError == error, "\(key): exact read lost the recorded outcome")
        let input = try #require(ToolCallTemplateInput.page(for: row, wholeCall: exact))
        let view = try #require(ToolCallJSON.decode(input.view) as? [String: Any])
        let call = try #require(view["call"] as? [String: Any])
        #expect(call["phase"] as? String == "answered", "\(key): recorded result must supply an answered phase")
        #expect(call["isError"] as? Bool == error, "\(key): template input lost the recorded outcome")
    }

    @Test
    func detachedMeaningOnlySearchHitDrawsWithoutHighlight() async throws {
        let replay = try await LoadedReplay()
        defer { replay.display.setOnScreen(false) }
        let key = "ctx_search-0-green"
        let open = try await replay.openPage(key)
        defer { open.close() }
        try #require(await ChatScreenSupport.eventually(seconds: 15) {
            open.words.contains("Earlier work") && open.words.contains("Showing 6 of 8")
        }, "\(key): did not draw the returned match groups; drew \(open.words)")
        #expect(await replay.client.replayed.contains("04-detail-\(key)"))
        print("\(key): drawn page\n\(open.drawnTree)")

        let hit = try open.searchSnippet(after: "Earlier work", key: key)
        #expect(hit.string == "A brief menu update")
        #expect(highlights(in: hit).isEmpty, "\(key): detached meaning-only hit drew a highlight")
        let wordHit = try open.searchSnippet(after: "Memory 7", key: key)
        #expect(wordHit.string == "éclair and notes")
        #expect(highlights(in: wordHit) == [NSRange(location: 0, length: 6)],
                "\(key): the word hit should still highlight éclair")
    }

    @Test
    func missingCurrentItemKeepsTheStoredToolReply() async throws {
        let replay = try await LoadedReplay()
        defer { replay.display.setOnScreen(false) }
        for (key, read, currentText, missingID, storedReply) in [
            ("ctx_memory-0-green", "memories", "Current memory text.", "8", "Merged the stored memories."),
            ("ctx_note-0-green", "notes", "Current note text.", "10", "The stored note reply."),
            ("ctx_note-1-green", "notes", "Current note text.", "10", "The stored note reply."),
        ] {
            try? await checkMissingItem(key, read: read, currentText: currentText, missingID: missingID,
                                        storedReply: storedReply, replay: replay)
        }
    }

    private func checkMissingItem(_ key: String, read: String, currentText: String, missingID: String,
                                  storedReply: String, replay: LoadedReplay) async throws {
        let open = try await replay.openPage(key)
        defer { open.close() }
        let missing = "Item \(missingID) is not available now."
        #expect(await ChatScreenSupport.eventually(seconds: 15) {
            open.words.contains(currentText) && open.words.contains(missing) && open.page.detail?.detail != nil
        }, "\(key): expected \(currentText) and \(missing) after reading detail; drew \(open.words)")
        #expect(open.words.contains("Stored tool reply"), "\(key): stored reply label was lost")
        #expect(open.words.contains(storedReply), "\(key): did not draw the recorded stored reply; drew \(open.words)")
        #expect(!open.words.contains("No tool reply is available."), "\(key): drew a missing-reply placeholder")
        let replies = await replay.client.replayed
        #expect(["04-detail-\(key)", "05-read-\(key)-\(read)", "07-call-\(key)"].allSatisfy(replies.contains),
                "\(key): expected the served detail, current-item read and exact call; read \(replies.sorted())")
    }

    private func highlights(in text: NSAttributedString) -> [NSRange] {
        var ranges: [NSRange] = []
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { mark, range, _ in
            if mark != nil { ranges.append(range) }
        }
        return ranges
    }

    private func checkServedRow(_ call: AgentToolCall, key: String, replay: LoadedReplay, transcript: UIView,
                                prepared: ToolRowPrepared?) throws {
        let chips = ToolRowSamples.descendants(transcript, ToolChipFlowView.self).flatMap(\.chips)
        #expect(chips.isEmpty, "\(key): drew a bare \(call.name) chip")
        let pin = try #require(call.schemaPin, "\(key): 01-page lost the schema pin")
        let view = try #require(replay.display.view(for: pin), "\(key): 02-views did not supply a usable view")
        #expect(view.provider == "magic-context" && view.revision == 1, "\(key): unexpected view provider or revision")
        let row = try #require(view.row, "\(key): view has no row digest")
        #expect(replay.templates[row] == "06-template-\(call.name)-row-1", "\(key): unexpected row template \(row)")
        if call.name == "ctx_keep" || call.name == "ctx_reduce" {
            #expect(view.page == nil, "\(key): expected a row-only design")
        } else {
            let page = try #require(view.page, "\(key): view has no page digest")
            #expect(replay.templates[page] == "06-template-\(call.name)-page-1", "\(key): unexpected page template \(page)")
            #expect(replay.display.admittedTemplate(for: page, profile: .page) != nil, "\(key): phone refused page template")
        }
        let prepared = try #require(prepared, "\(key): row template did not evaluate or measure")
        #expect(!prepared.timing.fillFailed, "\(key): row fell back after a failed fill")
        #expect(ToolRowSamples.descendants(transcript, ToolTemplateRowView.self).count == 1, "\(key): no drawn template row")
        let expected = try #require(Self.rowTitles[key], "\(key): unexpected keyed call")
        let title = headerTitle(in: transcript)
        #expect(title == expected, "\(key): drew \(title ?? "no title"); expected \(expected)")
        #expect(call.isError == key.hasSuffix("-red"), "\(key): stored outcome was lost")
    }

    private func headerTitle(in view: UIView) -> String? {
        guard let header = ToolRowSamples.descendants(view, ToolHeaderView.self).first else { return nil }
        return ToolRowSamples.descendants(header, RichTextView.self).first { $0.spec.style == .headline }?.spec.text
    }

    // Expected words from the served designs, independent of the renderer's output.
    private static let rowTitles = [
        "ctx_expand-0-green": "Opened earlier history · messages 120 to 121",
        "ctx_expand-0-red": "Requested earlier history · messages 120 to 245",
        "ctx_keep-0-green": "Kept 2 items · 2 skipped",
        "ctx_keep-0-red": "Requested context retention",
        "ctx_memory-0-green": "Merged memories",
        "ctx_memory-0-red": "Requested a memory operation",
        "ctx_note-0-green": "Read notes",
        "ctx_note-0-red": "Requested a note operation",
        "ctx_note-1-green": "Read notes",
        "ctx_note-1-red": "Requested a note operation",
        "ctx_reduce-0-green": "Stamped 3 items · 1 from this call · 4 skipped",
        "ctx_reduce-0-red": "Requested stamping",
        "ctx_search-0-green": "Searched the archive · 6 results",
        "ctx_search-0-red": "Requested an archive search",
    ]

    private static let legacyCalls = [
        "call_2": "ctx_expand", "call_5": "ctx_keep", "call_8": "ctx_memory",
        "call_11": "ctx_note", "call_14": "ctx_note", "call_17": "ctx_reduce", "call_20": "ctx_search",
    ]
}

@MainActor
private struct LoadedReplay {
    static let harness = "broca"
    static let session = "alfonso:head"
    static let width: CGFloat = 402
    static let contentWidth = width - 2 * TranscriptRowView.horizontalPadding

    let templates: [String: String]
    let client: MagicContextViewReplay
    let chat: AlfonChatViewController
    let messages: [AgentTranscriptMessage]
    var display: ToolDisplayStore { chat.toolDisplay }

    init() async throws {
        templates = try MagicContextViewSamples.templatesByDigest()
        try #require(templates.count == 10)
        let stored = AgentTranscriptDecoder.decode(try MagicContextViewSamples.result("01-page")).messages
        messages = stored.filter { !$0.toolCalls.isEmpty }
        try #require(!messages.isEmpty, "01-page: the stored transcript contained no decoded tool calls")
        let records = try #require(MagicContextViewSamples.result("03-records")["calls"] as? [String: [String: Any]])
        let samples = ChatListSample.page(stored).map { sample in
            let key = sample.content["callKey"] as? String
            return sample.with(state: sample.raw["state"] as? String, key.flatMap { records[$0] } ?? [:])
        }
        client = MagicContextViewReplay(templates: templates, exactCalls: try MagicContextViewSamples.exactCallsByOrdinal(),
                                        chat: ChatListComputer(samples))
        chat = AlfonChatViewController(agentLabel: "Fixture", session: Self.session,
            sender: LiveAlfonChatSender(client: client, session: Self.session), client: client, harness: Self.harness,
            levelWiring: .fixture(),
            designs: ToolDesignCopies(file: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")),
            isForeground: { false }, sessionRoute: nil)
        await chat.list.catchUp(at: .full)
        try #require(chat.heldMessages.contains { !$0.toolCalls.isEmpty })
        display.updateShownCalls(messages.flatMap(\.toolCalls))
        display.setOnScreen(true)
        await display.refresh()
        display.receive(records: ToolCallRecordsReply.decode(try MagicContextViewSamples.result("03-records")).calls)
    }

    func call(_ key: String) throws -> AgentToolCall {
        try #require(messages.flatMap(\.toolCalls).first { $0.callKey == key }, "01-page: missing \(key)")
    }

    func openPage(_ key: String) async throws -> MountedToolPage {
        let call = try call(key)
        var sheet: ToolCallDetailViewController?
        let present = chat.toolPagePresent
        chat.toolPagePresent = { if case .sheet(let opened) = $0 { sheet = opened } }
        defer { chat.toolPagePresent = present }
        await chat.openToolCall(call)
        return try MountedToolPage(sheet: #require(sheet, "\(key): no tool sheet opened"), key: key)
    }

    func prepareRows() async -> ToolRowStore {
        let rows = ToolRowStore()
        rows.zone = "UTC"
        rows.textSize = "large"
        rows.beginDraw(0)
        await rows.prepare(messages.map(AlfonChatEntry.turn), width: Self.contentWidth, display: display)
        return rows
    }

    func draw(_ message: AgentTranscriptMessage, using rows: ToolRowStore) -> (UIView, [Int: ToolRowPrepared]) {
        let entry = AlfonChatEntry.turn(message)
        let prepared = rows.rows(for: entry, width: Self.contentWidth)
        let view = ToolRowPreviewTranscriptView(entry: entry, width: Self.width, prepared: prepared, onSelect: { _ in })
        view.frame = CGRect(x: 0, y: 0, width: Self.width,
                            height: ToolRowPreviewTranscriptView.height(entry: entry, width: Self.width, store: rows))
        view.layoutIfNeeded()
        return (view, prepared)
    }
}

@MainActor
private struct MountedToolPage {
    let page: ToolPageViewController
    private let window: UIWindow
    private let previous: UIWindow?

    init(sheet: ToolCallDetailViewController, key: String) throws {
        page = try #require(sheet.templatePage, "\(key): opened a plain page instead of the served template")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 800)
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = sheet
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        #expect(sheet.selectedTab == .view && !page.view.isHidden, "\(key): served View tab was hidden")
    }

    var words: [String] {
        ToolRowSamples.descendants(page.view, RichTextView.self).map(\.spec.text)
    }

    var drawnTree: String { Self.viewTree(page.view).joined(separator: "\n") }

    func searchSnippet(after title: String, key: String) throws -> NSAttributedString {
        let views = Self.allViews(page.view)
        let heading = try #require(views.firstIndex { ($0 as? RichTextView)?.spec.text == title },
                                   "\(key): missing hit title \(title)\n\(drawnTree)")
        let group = views.dropFirst(heading + 1).prefix { ($0 as? RichTextView)?.spec.style != .headline }
        let source = try #require(group.first { $0 is ToolPageSourceView },
                                  "\(key): missing drawn snippet for \(title)")
        let label = try #require(ToolRowSamples.descendants(source, UILabel.self).first)
        return try #require(label.attributedText, "\(key): missing attributed text for \(title)")
    }

    private static func allViews(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { allViews($0) }
    }

    private static func viewTree(_ view: UIView, indent: String = "") -> [String] {
        let text = (view as? RichTextView)?.spec.text ?? (view as? UILabel)?.text
        let label = text.map { " \(String(reflecting: $0))" } ?? ""
        return ["\(indent)\(type(of: view))\(label)"]
            + view.subviews.flatMap { viewTree($0, indent: indent + "  ") }
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
    }
}

private enum MagicContextViewSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-mc-tool-views-v1")

    static func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func digest(_ name: String) throws -> String {
        SHA256.hash(data: try data(name)).map { String(format: "%02x", $0) }.joined()
    }

    static func request(_ name: String) throws -> [String: Any] {
        try ToolDisplayWire.object(data(name + ".request.json"))
    }

    static func result(_ name: String) throws -> [String: Any] {
        try #require(try ToolDisplayWire.object(data(name + ".json"))["result"] as? [String: Any], "\(name): missing result")
    }

    static func templatesByDigest() throws -> [String: String] {
        let suffix = ".request.json"
        var templates: [String: String] = [:]
        for file in try files() where file.hasPrefix("06-template-") && file.hasSuffix(suffix) {
            let name = String(file.dropLast(suffix.count))
            let params = try #require(request(name)["params"] as? [String: Any])
            let digest = try #require(params["digest"] as? String)
            try #require(templates.updateValue(name, forKey: digest) == nil, "\(file): duplicate digest \(digest)")
        }
        return templates
    }

    static func exactCallsByOrdinal() throws -> [Int64: String] {
        let suffix = ".request.json"
        var exactCalls: [Int64: String] = [:]
        for file in try files() where file.hasPrefix("07-call-") && file.hasSuffix(suffix) {
            let name = String(file.dropLast(suffix.count))
            let params = try #require(request(name)["params"] as? [String: Any])
            let ordinal = try #require(params["messageOrdinal"] as? Int64)
            try #require(exactCalls.updateValue(name, forKey: ordinal) == nil, "\(file): duplicate ordinal \(ordinal)")
        }
        return exactCalls
    }
}

/// Stands in for transport only: the production clients build requests and decode reply bytes.
private actor MagicContextViewReplay: ManagementClient {
    let templates: [String: String]
    let exactCalls: [Int64: String]
    private let chat: ChatListComputer
    private(set) var replayed: Set<String> = []

    init(templates: [String: String], exactCalls: [Int64: String], chat: ChatListComputer) {
        self.templates = templates
        self.exactCalls = exactCalls
        self.chat = chat
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        try await chat.watch(method: method, params: params)
    }

    func isOperationAvailable(_ method: String) async -> Bool { Self.operation(method) != nil }

    private static func operation(_ method: String) -> FedOperation? {
        switch FedOperation(rawValue: method) {
        case .sessionTranscriptPage: .sessionTranscriptPage
        case .displayViews: .displayViews
        case .sessionToolDetail: .sessionToolDetail
        case .sessionViewRead: .sessionViewRead
        case .displayTemplate: .displayTemplate
        default: nil
        }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.sessionChatRead.rawValue { return try await chat.call(method: method, params: params) }
        let operation = try #require(Self.operation(method), "Unexpected replay operation \(method)")
        let name: String
        switch operation {
        case .sessionTranscriptPage:
            let ordinal = try #require(params["messageOrdinal"] as? Int64)
            name = try #require(exactCalls[ordinal], "No exact-call sample for message ordinal \(ordinal)")
        case .displayViews: name = "02-views"
        case .displayTemplate:
            let digest = try #require(params["digest"] as? String)
            name = try #require(templates[digest], "No display.template sample for \(digest)")
        case .sessionToolDetail:
            let key = try #require(params["callKey"] as? String)
            name = "04-detail-\(key)"
        case .sessionViewRead:
            let key = try #require(params["callKey"] as? String)
            let read = try #require(params["read"] as? String)
            name = "05-read-\(key)-\(read)"
        default: throw ManagementCallError(message: "Unexpected replay operation \(method)")
        }

        var request = try MagicContextViewSamples.request(name)
        var expected = try #require(request["params"] as? [String: Any])
        var sent: [String: Any] = params
        switch operation {
        case .displayViews:
            // The phone asks for views by pin, without chat context, in first-seen order.
            #expect(expected.removeValue(forKey: "harness") as? String == "broca")
            #expect(expected.removeValue(forKey: "session") as? String == "alfonso:head")
            let pins = try #require(sent["pins"] as? [String])
            sent["pins"] = pins.sorted()
            // The saved request has no held views. A later refresh can revalidate
            // the same pins against the revision 1 views the fixture supplied.
            if replayed.contains(name), let held = sent.removeValue(forKey: "held") {
                let revisions = Dictionary(uniqueKeysWithValues: Set(pins).map { ($0, Int64(1)) })
                #expect(held as? [String: Int64] == revisions)
            }
        default: break
        }
        request["params"] = expected
        let wanted = try #require(ToolCallJSON.encode(request))
        let actual = try #require(ToolCallJSON.encode(["method": method, "params": sent]))
        #expect(actual == wanted, "\(name): phone request \(actual) differs from \(wanted)")

        do {
            let body = try MagicContextViewSamples.data(name + ".json")
            let decoded = try FedManagementClient.decodeReply(body: body, method: method)
            replayed.insert(name)
            return decoded
        } catch {
            Issue.record("\(name): \(method) could not decode the pre-tag reply: \(error)")
            throw error
        }
    }
}
