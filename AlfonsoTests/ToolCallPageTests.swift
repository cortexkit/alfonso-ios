import Testing
import UIKit
@testable import Alfonso

@Suite(.serialized)
@MainActor
struct ToolCallPageTests {
    private func searchReply(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-search-views-v3/\(name).json")
        let reply = try ToolDisplayWire.object(Data(contentsOf: url))
        return try #require(reply["result"] as? [String: Any])
    }

    @Test func aResumedSearchNamesOnlyTheSelectedCall() async throws {
        let turns = AgentTranscriptDecoder.decode(try searchReply("00-page")).messages
        let calls = turns.flatMap(\.toolCalls)
        let pending = "sample-web-card-pending"
        let key = "sample-web-card-resume"
        let resumed = try #require(calls.first { $0.callKey == key })
        let query = "recent public library opening times"
        let reply = ToolCallRecordsReply.decode(try searchReply("03-records-finished"))
        var cache = ToolDisplayCache()
        cache.mergeRecords(reply, requested: [pending])
        let chat = makeChat(ToolDisplayFake())
        let display = chat.toolDisplay
        display.restore(cache)
        var sheet: ToolCallDetailViewController?
        chat.toolPagePresent = { if case .sheet(let opened) = $0 { sheet = opened } }
        await chat.openToolCall(resumed)
        let page = try #require(sheet)
        let window = try Window(root: page)
        defer { window.close() }
        #expect(page.title == "Web search")
        #expect(!rawText(on: page).contains { $0.contains("rsm_sample") || $0.contains(query) })
        let table = try #require(ChatLevelsTable.load())
        let values = try #require(table.levels.first { $0.id == "everything" }).values
        let entries = ChatTranscriptFixture.entries(of: turns)
        func lines() -> [ChatFoldLine] {
            var fold = ChatListFold()
            let result = fold.update(ChatListShown(entries), changedFrom: 0, chat: nil,
                input: .init(table: table, values: values, records: cache.records))
            return result.rows.compactMap { if case .fold(let row) = $0, row.style == .call { row } else { nil } }
        }
        let before = lines()
        let first = try #require(before.first { $0.call?.callKey == pending })
        #expect(first.title == query)
        let other = try #require(before.first { $0.call?.callKey == key })
        #expect(other.title == "Web search")
        #expect(first.id != other.id)
        cache.mergeRecords(reply, requested: [key])
        let after = try #require(lines().first { $0.call?.callKey == key })
        #expect(after.title == query && after.id == other.id && after.trailing == other.trailing)
        display.restore(cache)
        #expect(await wait { page.title == query })
        try choose(.raw, on: page)
        #expect(rawText(on: page).contains { $0.contains("rsm_sample") })
        try choose(.view, on: page)
        #expect(!rawText(on: page).contains { $0.contains("rsm_sample") })
    }

    @Test(arguments: ["conversation", "activity", "work", "everything"])
    func aRunningSearchKeepsItsPlaceWhenItsFinalRecordOmitsTheTerms(level: String) throws {
        let turns = AgentTranscriptDecoder.decode(try searchReply("00-page")).messages
        let key = "sample-web-card-resume"
        let table = try #require(ChatLevelsTable.load())
        let values = try #require(table.levels.first { $0.id == level }).values
        let selected = turns.filter { $0.role == "user" || $0.toolCalls.contains { $0.callKey == key } }
        let call = try #require(selected.flatMap(\.toolCalls).first)
        let running = ToolCallRecordsReply.decode(try searchReply("02-records-running"))
        let start = try #require(running.calls[key]?.start)
        var input = ChatFoldApplier.Inputs(table: table, values: values, searchStarts: [key: start])
        let entries = ChatTranscriptFixture.entries(of: selected)
        func lines(_ input: ChatFoldApplier.Inputs) -> [ChatFoldLine] {
            var fold = ChatListFold()
            return fold.update(ChatListShown(entries), changedFrom: 0, chat: nil, input: input).rows
                .compactMap { if case .fold(let row) = $0 { row } else { nil } }
        }
        let initial = lines(input)
        if level == "conversation" {
            #expect(initial.allSatisfy { $0.style == .now })
            #expect(!initial.contains { $0.title.contains("library") || $0.title.contains("rsm_sample") })
            return
        }
        for line in initial where line.style == .stretch { input.chosen[line.id] = true }
        let before = try #require(lines(input).first { $0.call?.callKey == key })
        #expect(before.title == "recent public library opening times")
        let long = String(repeating: "unicode café 🐚 ", count: 36) + "end"
        let record = try #require(ToolCallJSON.encode(["query": long]))
        input.records[key] = record
        let wide = try #require(lines(input).first { $0.call?.callKey == key })
        #expect(wide.title == long)
        // Even if a stale start is still in the snapshot, a final without a
        // query clears it. The next call's input never supplies the title.
        input.records[key] = #"{"outcome":"error","refusal":"invalid_query"}"#
        let after = try #require(lines(input).first { $0.call?.callKey == key })
        #expect(after.title == "Web search")
        #expect(after.id == before.id && after.call == before.call)
        let folder = try TestRenders.folder("resumed-search")
        let row = TranscriptRowView()
        for width in [CGFloat(320), 402] {
            let height = TranscriptRowView.height(entry: .fold(before), width: width)
            for (state, line) in [("start", before), ("long", wide), ("omitted", after)] {
                #expect(TranscriptRowView.height(entry: .fold(line), width: width) == height)
                row.frame = CGRect(x: 0, y: 0, width: width, height: height)
                row.backgroundColor = .systemBackground
                row.render(entry: .fold(line), onSelectCall: { _ in })
                row.layoutIfNeeded()
                let drawn = try #require(descendants(ChatCallLineView.self, in: row).first)
                #expect(drawn.accessibilityLabel?.contains(line.title) == true)
                #expect(drawn.accessibilityLabel?.contains("rsm_sample") == false)
                let label = try #require(labels(in: drawn).first { $0.text == line.title })
                #expect(label.frame.width > 0 && label.frame.maxX <= drawn.bounds.width + 0.5)
                if let folder {
                    let image = UIGraphicsImageRenderer(bounds: row.bounds).pngData { row.layer.render(in: $0.cgContext) }
                    try image.write(to: folder.appendingPathComponent("\(level)-\(Int(width))-\(state).png"))
                }
            }
        }
    }

    /// A resumed search says what it looks for as soon as its start says so,
    /// and its record has the last word.
    @Test func aResumedSearchIsNamedByWhatComesWithItsEntry() async throws {
        let id = "m2#cc0"
        let computer = ChatListComputer([
            .person("Go on.", message: 1),
            .call("web_search", message: 2, input: ["resume_id": "rsm_sample"], state: "running"), .chat(isWorking: true),
        ])
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        func title() -> String? {
            screen.controller.drawnRows.lazy.compactMap { row -> String? in
                guard case .fold(let line) = row, line.call?.name == "web_search" else { return nil }
                return line.title
            }.first
        }
        try #require(await wait { title() == "Web search" })
        computer.change(id, state: "running", ["start": ["query": "public library opening times"]])
        #expect(await wait { title() == "public library opening times" })
        computer.change(id, ["start": NSNull(), "record": ["query": "libraries [redacted]", "outcome": "success"]])
        #expect(await wait { title() == "libraries [redacted]" })
    }

    /// What a call says when it starts can decide the words that sum it up:
    /// "Read 1 file" for a command that reads one. So a start that comes after
    /// the row changes the row's words.
    @Test func aStartThatWordsARowInTheChatFoldsItAgain() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-view-summary-v1")
        func reply(_ name: String, _ operation: FedOperation) throws -> Data {
            try FedManagementClient.decodeReply(body: Data(contentsOf: folder.appendingPathComponent(name + ".json")),
                                                method: operation.rawValue)
        }
        let page = try ToolDisplayWire.object(reply("01-page", .sessionTranscriptPage))
        let messages = AgentTranscriptDecoder.decode(page).messages
        let call = try #require(messages.flatMap(\.toolCalls).first)
        try #require(call.callKey == "call-read")
        let samples = ChatListSample.page(messages.filter { $0.role == "user" || $0.toolCalls.first == call })
        let entry = try #require(samples.last)
        let computer = ChatListComputer(samples + [.chat(isWorking: false)])
        let views = try reply("02-views", .displayViews)
        computer.answer(.displayViews) { _ in views }
        let screen = try ChatScreenSupport.makeScreen(client: computer, values: ChatTranscriptFixture.level("activity"))
        defer { screen.window.isHidden = true }
        func stretch() -> String? {
            screen.controller.drawnRows.lazy.compactMap { row -> String? in
                guard case .fold(let line) = row, line.style == .stretch else { return nil }
                return line.title
            }.first
        }
        try #require(await wait { stretch() == "Ran" }, "\(String(describing: stretch())): \(screen.controller.toolDisplay.callSummaries) \(computer.calls.map(\.method))")
        let started = try ToolDisplayWire.object(reply("03-records-started", .recordedObjects))
        let start = try #require((started["calls"] as? [String: [String: Any]])?["call-read"]?["start"])
        computer.change(entry.id, ["start": start])
        #expect(await wait { stretch() == "Read 1 file" })
    }

    @Test func aResumedSearchTracksRedactionsWhileRawKeepsTheOriginalRequest() async throws {
        let key = "sample-web-card-resume"
        let query = "recent public library opening times"
        let messages = AgentTranscriptDecoder.decode(try searchReply("00-page")).messages
        let call = try #require(messages.flatMap(\.toolCalls).first { $0.callKey == key })
        let display = makeChat(ToolDisplayFake()).toolDisplay
        display.updateShownCalls([call])
        var cache = ToolDisplayCache()
        let running = ToolCallRecordsReply.decode(try searchReply("02-records-running"))
        cache.mergeRecords(running, requested: [key])
        display.restore(cache)
        var whole = call
        whole.callKey = nil
        whole.output = "Response text"
        let page = ToolCallDetailViewController(call: call, content: .init(exact: whole), display: display)
        let size = CGSize(width: 320, height: 720)
        let host = try Window(root: page, size: .accessibilityExtraExtraExtraLarge, geometry: size)
        defer { host.close() }
        try #require(await wait { page.title == query && rawText(on: page).contains(query) })
        let title = try #require(labels(in: page.view).first { $0.accessibilityIdentifier == "call-page-title" })
        #expect(!rawText(on: page).contains { $0.contains("rsm_sample") })
        #expect(ToolChipPresentation.text(name: call.name, call: call) == "Web search")
        let long = String(repeating: "Any public libraries? ", count: 30) + "here"
        let start = try #require(ToolCallJSON.encode(["query": long]))
        cache.starts[key] = start
        display.restore(cache)
        try #require(await wait { title.text == long && rawText(on: page).contains(long) })
        host.window.layoutIfNeeded()
        let field = try #require(descendants(UITextView.self, in: page.view).first { $0.text == long })
        #expect(title.numberOfLines == 1 && field.isSelectable)
        let viewport = try #require(descendants(UIScrollView.self, in: page.view).first {
            $0 !== field && field.isDescendant(of: $0) && !($0 is UITextView)
        })
        #expect(viewport.bounds.height > 0 && viewport.contentSize.height > viewport.bounds.height)
        #expect(rawText(on: page).contains("Response text"))
        try choose(.raw, on: page)
        let raw = rawText(on: page)
        try #require(raw.contains { $0.contains("rsm_sample") })
        display.receive(records: [key: ToolCallRecord(["record": ["query": "libraries [redacted]", "outcome": "error"]])])
        try #require(await wait { title.text == "libraries [redacted]" })
        #expect(rawText(on: page) == raw)
        #expect(title.largeContentTitle == title.text)
        try choose(.view, on: page)
        #expect(rawText(on: page).contains("libraries [redacted]"))
        #expect(!rawText(on: page).contains(long))
        var refused = ToolDisplayCache()
        refused.records[key] = #"{"outcome":"error"}"#
        display.restore(refused)
        try #require(await wait { title.text == "Web search" })
        #expect(!rawText(on: page).contains { $0.contains("redacted") || $0.contains("rsm_sample") })
    }

    @Test func theViewTabAloneFollowsTheStoredCallsNamedReads() async throws {
        let call = sampleCall(key: "selected", name: "edit", ordinal: 2)
        let pin = try #require(call.schemaPin)
        let client = ToolDisplayFake(chat: ChatListComputer([entry(call, in: "stored-message")]))
        let chat = makeChat(client)
        await chat.list.catchUp(at: .full)
        try install(#"<TextContent text={view.reads.output.value.status ?? "Waiting"} />"#, for: call, in: chat)
        let display = chat.toolDisplay
        var cache = display.cache
        let digest = try #require(cache.views[pin]?.page)
        let declared = try #require(ToolDisplayView.decode([
            "page": digest, "reads": [["name": "output", "op": "command.output"]],
        ]))
        cache.views[pin] = declared
        display.restore(cache)
        display.updateShownCalls([call])
        var presented: ToolCallDetailViewController?
        chat.toolPagePresent = { if case .sheet(let page) = $0 { presented = page } }
        await chat.openToolCall(call)
        let sheet = try #require(presented)
        let page = try #require(sheet.templatePage)
        func shows(_ word: String) -> Bool {
            descendants(RichTextView.self, in: page.view).contains { $0.spec.text == word }
        }
        sheet.loadViewIfNeeded()
        #expect(await client.count(.sessionViewRead) == 0)
        await client.enqueueBody(#"{"result":{"status":"First"}}"#, for: .sessionViewRead)
        sheet.beginAppearanceTransition(true, animated: false)
        sheet.endAppearanceTransition()
        defer { sheet.beginAppearanceTransition(false, animated: false); sheet.endAppearanceTransition() }
        try #require(await wait { shows("First") })
        let request = try #require(await client.requests.first { $0.operation == FedOperation.sessionViewRead.rawValue })
        #expect(request.params["messageId"] as? String == "stored-message")
        #expect(request.params["callKey"] as? String == "selected")
        #expect(request.params["read"] as? String == "output")
        func record(_ task: String) -> ToolCallRecord { ToolCallRecord(["completion": ["taskId": task]]) }
        display.receive(records: ["unrelated": record("first")])
        await WatchTestSupport.settle()
        #expect(await client.count(.sessionViewRead) == 1)
        await client.enqueueBody(#"{"result":{"status":"Updated"}}"#, for: .sessionViewRead)
        display.receive(records: ["selected": record("first")])
        try #require(await wait { shows("Updated") })
        try choose(.raw, on: sheet)
        display.receive(records: ["selected": record("second")])
        await WatchTestSupport.settle()
        #expect(await client.count(.sessionViewRead) == 2)
        await client.enqueueBody(#"{"result":{"status":"Returned"}}"#, for: .sessionViewRead)
        try choose(.view, on: sheet)
        try #require(await wait { shows("Returned") && !shows("Updated") })
        #expect(await client.count(.sessionViewRead) == 3)
        // The chat brings a call's record with its entry. Only a record that
        // says something new warrants a read.
        await client.enqueueBody(#"{"result":{"status":"Caught up"}}"#, for: .sessionViewRead)
        display.receive(records: ["selected": record("third")])
        try #require(display.cache.completions["selected"] != nil)
        try #require(await wait { shows("Caught up") })
        #expect(await client.count(.sessionViewRead) == 4)
        display.receive(records: ["selected": record("third")])
        await WatchTestSupport.settle()
        #expect(await client.count(.sessionViewRead) == 4)
    }

    @Test func aToolsOwnPageEndsWithTheWayToEverythingRecorded() async throws {
        let call = sampleCall(key: "selected", name: "edit", ordinal: 2)
        let chat = makeChat(ToolDisplayFake(chat: ChatListComputer([entry(call)])))
        await chat.list.catchUp(at: .full)
        try install(#"<TextContent text="The maker's page" />"#, for: call, in: chat)
        chat.toolDisplay.updateShownCalls([call])
        var presented: ToolCallDetailViewController?
        chat.toolPagePresent = { if case .sheet(let page) = $0 { presented = page } }
        await chat.openToolCall(call)
        let sheet = try #require(presented)
        let page = try #require(sheet.templatePage)
        sheet.loadViewIfNeeded()
        sheet.view.frame = CGRect(x: 0, y: 0, width: 402, height: 800)
        sheet.view.layoutIfNeeded()

        let details = try #require(control("call-page-details", on: sheet))
        #expect(!details.isHidden && details.isDescendant(of: page.view))
        let words = try #require(descendants(RichTextView.self, in: page.view).first)
        #expect(details.convert(details.bounds, to: sheet.view).minY >= words.convert(words.bounds, to: sheet.view).maxY)
        details.sendActions(for: .touchUpInside)
        #expect(sheet.selectedTab == .raw)
        #expect(descendants(UISegmentedControl.self, in: sheet.view).first?.selectedSegmentIndex == ToolCallPageTab.raw.rawValue)
        #expect(page.view.isHidden)
        #expect(labels(in: sheet.view).contains { $0.text == "Input" })
        try choose(.view, on: sheet)
        #expect(!page.view.isHidden)
    }

    @Test func tappingAnAskTemplateRowOpensTheAsk() async throws {
        let client = ToolDisplayFake()
        let chat = makeChat(client)
        let call = sampleCall(key: "ask", name: "ask", ordinal: 2)
        try install(#"<AppPage id="ask_1c9bc216" />"#, for: call, in: chat)
        let links = ChatLinks()
        let id = "ask_1c9bc216"
        var asks: [String] = []
        links.openAsk = { asks.append($0) }
        links.setWaitingAsks([id])
        chat.toolPageLinks = links

        try await tapCallRow(call, in: chat)
        #expect(asks == [id])
        #expect(chat.presentedViewController == nil)
    }

    @Test func tappingAnArtifactTemplateRowOpensTheArtifact() async throws {
        let id = "art_12ab34cd"
        let artifact = ArtifactSummary(id: id, title: "Report", kind: "file", mime: "text/plain", byteCount: 3, url: nil)
        let chat = makeChat(LinkComputer(artifacts: [id: artifact]))
        let call = sampleCall(key: "artifact", name: "artifact", ordinal: 2)
        try install(#"<AppPage id="art_12ab34cd" />"#, for: call, in: chat)
        var opened: [ChatDocument] = []
        chat.linkScope.openDocument = { opened.append($0); _ = $1 }
        try #require(await chat.linkScope.confirmAndOpen(.artifact(id: id), from: nil))
        opened.removeAll()

        try await tapCallRow(call, in: chat)
        #expect(opened == [.artifact(artifact)])
        #expect(chat.presentedViewController == nil)
    }

    @Test func tappingAWorkItemTemplateRowOpensTheWorkItem() async throws {
        let chat = makeChat(ToolDisplayFake())
        let call = sampleCall(key: "work", name: "work", ordinal: 2)
        try install(#"<AppPage id="wi_43c49510" />"#, for: call, in: chat)
        var work: [String] = []
        chat.linkScope.openWakeWorkItem = { work.append($0) }

        try await tapCallRow(call, in: chat)
        #expect(work == ["wi_43c49510"])
        #expect(chat.presentedViewController == nil)
    }

    @Test(arguments: ["wi_43c49510", "wi:ct_wg_campaign:0:s1v"])
    func aWorkLinkInTheOpenSheetLeavesTheChatFreeToPresentItsCard(_ id: String) async throws {
        let chat = makeChat(ToolDisplayFake())
        let window = try Window(root: chat)
        defer { window.close() }
        let call = sampleCall(key: "work", name: "work", ordinal: 2)
        try install("Open the <OpenItem id=\"\(id)\" label=\"work item\" />.", for: call, in: chat)
        var requests: [String] = []
        var couldPresent = false
        chat.linkScope.openWakeWorkItem = { [weak chat] key in
            requests.append(key)
            // The chat presents the work card, so it can't still be presenting the call.
            couldPresent = chat?.presentedViewController == nil && chat?.viewIfLoaded?.window != nil
        }
        try await tapCallRow(call, in: chat)
        let nav = try #require(chat.presentedViewController as? UINavigationController)
        let sheet = try #require(nav.topViewController as? ToolCallDetailViewController)
        try #require(await wait { sheet.viewIfLoaded?.window != nil && nav.transitionCoordinator == nil })
        let page = try #require(sheet.templatePage)
        let link = try #require(descendants(SelectableMarkdownTextView.self, in: page.view).first { $0.text.contains("work item") })
        let range = (link.text as NSString).range(of: "work item")
        let open = try #require(link.toolItemPrimaryAction(at: range))
        open()
        try #require(await wait { !requests.isEmpty })
        #expect(requests == [id])
        #expect(couldPresent)
    }

    @Test func aPlainRowOpensOneSheetAndItsRealCloseDismissesIt() async throws {
        let chat = makeChat(ToolDisplayFake())
        let window = try Window(root: chat)
        defer { window.close() }
        let call = sampleCall(key: "plain", name: "read", ordinal: 2)
        try await tapCallRow(call, in: chat)
        let nav = try #require(chat.presentedViewController as? UINavigationController)
        let sheet = try #require(nav.topViewController as? ToolCallDetailViewController)
        #expect(nav.viewControllers.count == 1)
        #expect(sheet.call.callKey == "plain")
        #expect(sheet.selectedTab == .view)
        let close = try #require(control("call-page-close", on: sheet))
        #expect(close.accessibilityLabel == "Close")
        try #require(await wait {
            window.window.layoutIfNeeded()
            let point = close.convert(CGPoint(x: close.bounds.midX, y: close.bounds.midY), to: window.window)
            let hit = window.window.hitTest(point, with: nil)
            return hit === close || hit?.isDescendant(of: close) == true
        })
        close.sendActions(for: .touchUpInside)
        #expect(await wait { chat.presentedViewController == nil })
    }

    /// Calls that come above and below the open one change the place it says
    /// it has, and leave it open.
    @Test func steppingKeepsAppPagesInsideTheSheetAndNewCallsDoNotMoveTheShownCall() async throws {
        let before = sampleCall(key: "before", name: "edit", ordinal: 1)
        let selected = sampleCall(key: "selected", name: "read", ordinal: 2)
        let peer = sampleCall(key: "peer", name: "peer_send", ordinal: 3)
        let after = sampleCall(key: "after", name: "work", ordinal: 4)
        let computer = ChatListComputer([before, selected, peer].map { entry($0) }, atOnce: 2)
        let chat = makeChat(ToolDisplayFake(chat: computer))
        // An open page hears of new calls from the chat's own screen.
        chat.loadViewIfNeeded()
        try install(#"<AppPage id="wi_43c49510" />"#, for: after, in: chat)
        var work: [String] = []
        chat.linkScope.openWakeWorkItem = { work.append($0) }
        await chat.list.catchUp(at: .full)
        func held() -> [String] { chat.heldMessages.flatMap(\.toolCalls).compactMap(\.callKey) }
        try #require(held() == ["selected", "peer"])

        var shown: ToolCallDetailViewController?
        chat.toolPagePresent = {
            if case .sheet(let page) = $0 { shown = page }
            if case .route(_, let action) = $0 { action() }
        }
        await chat.openToolCall(selected)
        let sheet = try #require(shown)
        sheet.loadViewIfNeeded()
        try #require(await wait { position(on: sheet) == "1 of 2" })
        // The chat comes on the screen and reads the calls above these two.
        chat.list.shows(.full, between: nil)
        chat.list.watches(true)
        try #require(await wait { held() == ["before", "selected", "peer"] })
        try #require(await wait { position(on: sheet) == "2 of 3" })
        #expect(sheet.call.callKey == "selected")
        #expect(sheet.selectedTab == .view)

        computer.put(entry(after))
        try #require(await wait { held() == ["before", "selected", "peer", "after"] })
        try #require(await wait { position(on: sheet) == "2 of 4" })
        #expect(sheet.call.callKey == "selected")

        let swipe = try #require(sheet.view.gestureRecognizers?.compactMap { $0 as? UISwipeGestureRecognizer }
            .first { $0.direction == .left })
        _ = sheet.perform(NSSelectorFromString("swipeCall:"), with: swipe)
        #expect(sheet.call.callKey == "peer")
        #expect(position(on: sheet) == "3 of 4")
        let next = try #require(control("call-page-next", on: sheet))
        let prepared = try #require(AppPageTarget(id: "wi_43c49510"))
        #expect(chat.toolAppPageAction(for: prepared) != nil)
        var evaluated = false
        chat.toolPagePrepare = { template, input, width, textSize, page in
            let result = await ToolRowPreparer.shared.preparePage(template: template, input: input, width: width,
                                                                  textSize: textSize, page: page)
            if case .appPage("wi_43c49510") = result { evaluated = true }
            return result
        }
        next.sendActions(for: .touchUpInside)
        try #require(await wait { evaluated })
        try choose(.view, on: sheet)
        #expect(sheet.call.callKey == "after")
        #expect(position(on: sheet) == "4 of 4")
        #expect(!next.isEnabled)
        // The call itself, not the screen that its own page would open.
        #expect(await wait { sheet.templatePage != nil })
        #expect(work.isEmpty)
    }

    /// A call with no template opens on View and shows its whole output once
    /// the exact read answers. The chat's pages carry none of a call's output,
    /// and View used to show only "3 KB kept on the computer" after the read.
    @Test func viewShowsTheWholeOutputFromTheExactRead() async throws {
        let chat = makeChat(ToolDisplayFake())
        chat.callViewShown = { _ in nil }
        var row = sampleCall(key: "r", name: "read", ordinal: 3, arguments: #"{"path":"Sources/Harbor/HarborPalette.swift"}"#)
        row.outputBytes = 3_072
        var exact = row
        exact.argumentsTruncated = false
        exact.output = "40: enum HarborPalette {"
        let whole = exact
        var shown: ToolCallDetailViewController?
        chat.toolPagePresent = { if case .sheet(let page) = $0 { shown = page } }
        chat.toolPageWholeCall = { _ in whole }
        func words(on sheet: ToolCallDetailViewController) -> [String] {
            rawText(on: sheet) + labels(in: sheet.view).compactMap(\.text)
        }
        try await tapCallRow(row, in: chat)
        let sheet = try #require(shown)
        sheet.loadViewIfNeeded()
        #expect(sheet.selectedTab == .view)
        try #require(await wait { words(on: sheet).contains("40: enum HarborPalette {") })
        #expect(!words(on: sheet).contains { $0.contains("kept on the computer") || $0.contains("Reading the whole call") })

        // A read that fails says so, and View keeps the size the computer holds.
        chat.toolPageWholeCall = { _ in nil }
        try await tapCallRow(row, in: chat)
        let failed = try #require(shown)
        failed.loadViewIfNeeded()
        try #require(await wait { words(on: failed).contains { $0.contains("couldn't be read") } })
        #expect(words(on: failed).contains { $0.contains("kept on the computer") })
        #expect(!words(on: failed).contains("40: enum HarborPalette {"))
    }

    /// The computer can't give the whole of a call that still runs. The sheet
    /// then draws what the chat holds, without a sentence that something
    /// couldn't be read, and reads the whole call once it's finished, as the
    /// desktop's call dialog does.
    @Test func aRunningCallIsReadWholeOnceItIsFinished() async throws {
        let arguments = #"{"path":"route.md"}"#
        let call = sampleCall(key: "running", name: "read", ordinal: 2, arguments: arguments)
        let computer = ChatListComputer([entry(sampleCall(key: "earlier", name: "edit", ordinal: 1)),
                                         entry(call, state: "running"), .chat(isWorking: true)])
        let chat = makeChat(ToolDisplayFake(chat: computer))
        // An open page hears from the chat's own screen that its call has ended.
        chat.loadViewIfNeeded()
        await chat.list.catchUp(at: .full)
        let running = try #require(chat.heldMessages.flatMap(\.toolCalls).last)
        try #require(running.callKey == "running" && running.phase == .running)
        var whole = running
        whole.phase = nil
        whole.output = "East entrance, then the lighthouse."
        let answer = whole
        var isFinished = false
        chat.toolPageWholeCall = { _ in isFinished ? answer : nil }
        var shown: ToolCallDetailViewController?
        chat.toolPagePresent = { if case .sheet(let page) = $0 { shown = page } }
        await chat.openToolCall(running)
        let sheet = try #require(shown)
        sheet.loadViewIfNeeded()
        func words() -> [String] { rawText(on: sheet) + labels(in: sheet.view).compactMap(\.text) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!words().contains { $0.contains("couldn't be read") || $0.contains("Reading the whole call") })

        isFinished = true
        computer.put(entry(call), .chat(isWorking: false))
        await chat.list.catchUp(at: .full)
        #expect(await wait { words().contains("East entrance, then the lighthouse.") })
    }

    @Test func rawUsesTheExactReadAndKeepsShortenedInputIfItCannotRead() async throws {
        let chat = makeChat(ToolDisplayFake())
        chat.callViewShown = { _ in nil }
        var row = sampleCall(key: "c", name: "write", ordinal: 2, arguments: #"{"path":"pré…"}"#)
        row.argumentsTruncated = true
        var exact = row
        exact.argumentsJSON = #"{"path":"préface"}"#
        exact.argumentsTruncated = false
        exact.output = "right\n\n"
        let whole = exact
        var shown: ToolCallDetailViewController?
        chat.toolPagePresent = { if case .sheet(let page) = $0 { shown = page } }
        chat.toolPageWholeCall = { _ in whole }
        try await tapCallRow(row, in: chat)
        let sheet = try #require(shown)
        sheet.loadViewIfNeeded()
        try #require(await wait { rawText(on: sheet).contains("right\n\n") })
        try choose(.raw, on: sheet)
        #expect(rawText(on: sheet).contains(#"{"path":"préface"}"#))
        #expect(!rawText(on: sheet).contains(#"{"path":"pré…"}"#))
        #expect(!labels(in: sheet.view).contains { $0.text?.contains("were shortened") == true })

        chat.toolPageWholeCall = { _ in nil }
        try await tapCallRow(row, in: chat)
        let bounded = try #require(shown)
        bounded.loadViewIfNeeded()
        try #require(await wait { labels(in: bounded.view).contains { $0.text?.contains("were shortened") == true } })
        try choose(.raw, on: bounded)
        #expect(rawText(on: bounded).contains(#"{"path":"pré…"}"#))
        #expect(!rawText(on: bounded).contains("right\n\n"))
    }

    /// Keep a provider's template preview separate from what tapping a chat
    /// row opens. Chat builds its own row and the sheet embeds the View body.
    @Test(arguments: ["browser_use", "computer_use"])
    func tappingARefusedActionShowsTheProviderInsideTheCallSheet(_ name: String) async throws {
        let output = try TestRenders.folder("provider-taps")
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-provider-views-v1")
        func bytes(_ file: String) throws -> Data {
            try Data(contentsOf: directory.appendingPathComponent(file + ".json"))
        }
        func body(_ file: String, _ operation: FedOperation) throws -> Data {
            try FedManagementClient.decodeReply(body: bytes(file), method: operation.rawValue)
        }
        let key = "synthetic-runner:\(name)-refused"
        let sample = try bytes("01-page")
        let messages = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(body("01-page", .sessionTranscriptPage))).messages
        let client = ToolDisplayFake(chat: ChatListComputer(ChatListSample.page(messages)))
        let chat = makeChat(client)
        let host = try Window(root: chat)
        defer { host.close() }
        let window = host.window
        await chat.list.catchUp(at: .full)
        let call = try #require(chat.heldMessages.flatMap(\.toolCalls).first { $0.callKey == key })
        let pin = try #require(call.schemaPin)
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(body("02-views", .displayViews), requested: [pin])
        let view = try #require(cache.views[pin])
        let digest = try #require(view.page)
        try cache.insertTemplate(body("05-template-\(name)-page-1", .displayTemplate), digest: digest)
        let records = ToolCallRecordsReply.decode(try ToolDisplayWire.object(body("03-records", .recordedObjects)))
        cache.mergeRecords(records, requested: [key])
        chat.toolDisplay.restore(cache)
        @MainActor func index() -> Int? {
            chat.collectionController.drawnEntriesForTesting.firstIndex { entry in
                guard case .fold(let row) = entry else { return false }
                return row.call?.callKey == key
            }
        }
        try #require(await wait { index() != nil && !chat.isPreparingRows })
        let path = IndexPath(item: try #require(index()), section: 0)
        let list = try #require(chat.collectionView as UICollectionView?)
        list.scrollToItem(at: path, at: .centeredVertically, animated: false)
        window.layoutIfNeeded()
        let cell = try #require(list.cellForItem(at: path))
        let control = try #require(descendants(ChatCallLineView.self, in: cell).first)
        let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        try #require(window.hitTest(point, with: nil) === control)
        func capture(_ state: String) throws {
            guard let output else { return }
            let picture = try UIKitComparison.capture(window)
            try picture.png.write(to: output.appendingPathComponent("\(name)-\(state).png"), options: .atomic)
            try picture.writeAccessibility(to: output, named: "\(name)-\(state)")
        }
        try capture("chat")
        await client.enqueueBody(String(decoding: sample, as: UTF8.self), for: .sessionTranscriptPage)
        control.sendActions(for: .touchUpInside)
        await chat.toolPageOpenTask?.value
        let nav = try #require(chat.presentedViewController as? UINavigationController)
        let sheet = try #require(nav.topViewController as? ToolCallDetailViewController)
        try #require(await wait { sheet.view.window === window && !nav.isBeingPresented && sheet.templatePage?.view.window === window })
        try #require(sheet.call.callKey == key && sheet.selectedTab == .view)
        let template = try #require(sheet.templatePage)
        let text = descendants(RichTextView.self, in: template.view).map(\.spec.text)
        #expect(text.contains("Refused"))
        #expect(!text.joined().contains("SYNTHETIC_PRIVATE"))
        #expect(self.control("call-page-close", on: sheet) != nil)
        #expect(descendants(ToolReaderBar.self, in: template.view).isEmpty)
        try capture("view")
        try choose(.raw, on: sheet)
        try #require(template.view.isHidden)
        if output != nil { try await Task.sleep(for: .milliseconds(350)) }
        try capture("raw")
    }

    @Test func mountedCallRendersEveryTabInLightDarkAndLargestText() async throws {
        let output = try TestRenders.folder("call-page")
        let arguments = """
            {
              "path": "Sources/Harbor/HarborPalette.swift",
              "startLine": 40,
              "endLine": 90
            }
            """
        var call = sampleCall(key: "palette", name: "read", ordinal: 246, arguments: arguments)
        call.startedAtMs = Int64(try #require(Calendar.current.date(bySettingHour: 10, minute: 42, second: 18,
                                                                 of: Date())).timeIntervalSince1970 * 1000)
        call.finishedAtMs = try #require(call.startedAtMs) + 84
        call.output = """
            40: enum HarborPalette {
            41:     static let evening = Palette(
            42:         sky: .warmGray,
            43:         water: .slate,
            44:         beam: .paleAmber,
            45:         marker: .coolWhite
            46:     )
            47: }
            """
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let sizes: [CGSize?] = isPad ? [CGSize(width: 820, height: 1180), CGSize(width: 1180, height: 820)] : [nil]
        for geometry in sizes {
            for theme in [UIUserInterfaceStyle.light, .dark] {
                for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                    try await render(call, theme: theme, size: size, geometry: geometry, folder: output)
                }
            }
        }
    }
}

private extension ToolCallPageTests {
    @MainActor
    final class Window {
        let window: UIWindow
        private weak var previous: UIWindow?

        init(root: UIViewController, theme: UIUserInterfaceStyle = .light, size: UIContentSizeCategory = .large,
             geometry: CGSize? = nil) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.keyWindow
            window = UIWindow(windowScene: scene)
            window.frame = scene.effectiveGeometry.coordinateSpace.bounds
            if let geometry { window.frame.size = geometry }
            window.overrideUserInterfaceStyle = theme
            window.traitOverrides.preferredContentSizeCategory = size
            window.rootViewController = root
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }

        func close() {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
    }

    func makeChat(_ client: any ManagementClient) -> AlfonChatViewController {
        let session = UUID().uuidString
        return AlfonChatViewController(agentLabel: "CKIOS", session: session,
            sender: LiveAlfonChatSender(client: client, session: session), client: client, harness: "opencode2", levelWiring: .fixture(),
            isForeground: { false })
    }

    func sampleCall(key: String, name: String, ordinal: Int64, arguments: String = "{}") -> AgentToolCall {
        AgentToolCall(name: name, argumentsJSON: arguments, argumentsTruncated: false, outputBytes: nil, index: 0,
                      schemaPin: key, input: arguments, callKey: key, partKey: key, messageOrdinal: ordinal)
    }

    /// The entry of `call` in a chat, in a message named after its key unless
    /// `message` says another name.
    func entry(_ call: AgentToolCall, in message: String? = nil, state: String? = nil) -> ChatListSample {
        var facts: [String: Any] = [:]
        facts["schemaPin"] = call.schemaPin
        facts["callKey"] = call.callKey
        facts["startedAtMs"] = call.startedAtMs
        facts["finishedAtMs"] = call.finishedAtMs
        let input = ToolCallJSON.decode(call.argumentsJSON) as? [String: Any] ?? [:]
        var entry = ChatListSample.call(call.name, message: Int(call.messageOrdinal ?? 0), input: input, state: state, facts)
        entry.raw["message"] = message ?? call.callKey
        entry.raw["part"] = call.partKey
        return entry
    }

    func render(_ call: AgentToolCall, theme: UIUserInterfaceStyle, size: UIContentSizeCategory,
                geometry: CGSize?, folder: URL?) async throws {
        let calls = (1...326).map { ordinal in
            ordinal == 246 ? call : sampleCall(key: "call-\(ordinal)", name: "edit", ordinal: Int64(ordinal))
        }
        let chat = makeChat(ToolDisplayFake(chat: ChatListComputer(calls.map { entry($0) }, atOnce: 400)))
        await chat.list.catchUp(at: .full)
        let key = try #require(call.callKey)
        let stamps = ToolContextStatesReply(state: "ready", version: "fixture", messages: [
            .init(messageID: key, items: [.init(kind: "tool", partRef: .init(partKey: key), state: "stamped", tokens: 816)]),
        ])
        chat.toolContextDetails.apply(stamps, requested: [key])

        let host = try Window(root: chat, theme: theme, size: size, geometry: geometry)
        defer { host.close() }
        let window = host.window
        try install(#"""
            <ToolText size="large" text={FileName(input.path)} />
            <ToolText tone="muted" text={Folder(input.path)} />
            <ToolText tone="muted" text="lines 40–90" />
            <FileContent path={input.path} text={view.output} />
            """#, for: call, in: chat)
        try await tapCallRow(call, in: chat)
        let nav = try #require(chat.presentedViewController as? UINavigationController)
        let sheet = try #require(nav.topViewController as? ToolCallDetailViewController)
        try #require(await wait { sheet.view.window === window && !nav.isBeingPresented && position(on: sheet) == "246 of 326" })
        if let geometry { #expect(window.bounds.size == geometry) }
        #expect(sheet.selectedTab == .view)
        #expect(sheet.traitCollection.preferredContentSizeCategory == size)
        #expect(sheet.traitCollection.userInterfaceStyle == theme)
        #expect(sheet.title == "HarborPalette.swift")
        #expect(labels(in: sheet.view).contains { $0.text == "10:42:18 · took 84 ms · CKIOS · 816 tokens" })
        #expect(labels(in: sheet.view).contains { $0.accessibilityLabel == "To be dropped" && !$0.isHidden })

        for tab in ToolCallPageTab.allCases {
            try choose(tab, on: sheet)
            window.layoutIfNeeded()
            let bounds = window.bounds
            let stem = "\(Int(bounds.width))x\(Int(bounds.height))-\(theme == .light ? "light" : "dark")-\(size == .large ? "default" : "axxxl")-\(tab.title.lowercased())"
            let truncations = UIKitComparison.truncations(in: window)
            #expect(truncations.isEmpty, "\(stem): \(truncations.map(\.description))")
            if let folder {
                // Capture the settled tab highlight, not its animation from the previous tab.
                try await Task.sleep(for: .milliseconds(350))
                let capture = try UIKitComparison.capture(window)
                try capture.png.write(to: folder.appendingPathComponent("\(stem).png"), options: .atomic)
                try capture.writeAccessibility(to: folder, named: stem)
            }
        }
    }

    func install(_ source: String, for call: AgentToolCall, in chat: AlfonChatViewController) throws {
        let version = try #require(PushAppDelegate.richUIVersion)
        let catalog = try #require(version.toolCatalog)
        let envelope: [String: Any] = [
            "schema": "occipital.template/1", "profile": "tool_page", "executionDialect": version.executionDialect,
            "catalog": ["version": catalog.version, "digest": "sha256:\(catalog.digest)"], "reads": [], "source": source,
        ]
        let json = try #require(ToolCallJSON.encode(envelope))
        let digest = ToolDisplayCache.digest(json)
        let view = ToolDisplayView(json: try #require(ToolCallJSON.encode(["page": digest])), revision: 0)
        let pin = try #require(call.schemaPin)
        chat.toolDisplay.restore(ToolDisplayCache(views: [pin: view], templates: [digest: json]))
        chat.toolPageWholeCall = { $0 }
    }

    func tapCallRow(_ call: AgentToolCall, in chat: AlfonChatViewController) async throws {
        chat.loadViewIfNeeded()
        let select = try #require(chat.collectionController.onSelectCall)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 340, height: 100))
        row.render(entry: .fold(.init(id: call.callKey ?? call.name, style: .call, title: call.name, call: call)),
                   onSelectCall: select)
        let control = try #require(descendants(UIControl.self, in: row).first { $0.accessibilityIdentifier == "chat-fold-call" })
        #expect(control.accessibilityTraits.contains(.button))
        control.sendActions(for: .touchUpInside)
        await chat.toolPageOpenTask?.value
    }

    func choose(_ tab: ToolCallPageTab, on sheet: ToolCallDetailViewController) throws {
        let control = try #require(descendants(UISegmentedControl.self, in: sheet.view).first)
        control.selectedSegmentIndex = tab.rawValue
        control.sendActions(for: .valueChanged)
        #expect(sheet.selectedTab == tab)
    }

    func wait(_ condition: @MainActor () -> Bool) async -> Bool {
        await ChatScreenSupport.eventually(seconds: 15, condition)
    }

    func labels(in view: UIView) -> [UILabel] { descendants(UILabel.self, in: view) }
    func rawText(on page: ToolCallDetailViewController) -> [String] {
        descendants(UITextView.self, in: page.view).compactMap(\.text)
    }
    func position(on page: ToolCallDetailViewController) -> String? {
        labels(in: page.view).first { $0.accessibilityIdentifier == "call-page-position" }?.text
    }
    func control(_ id: String, on page: ToolCallDetailViewController) -> UIControl? {
        descendants(UIControl.self, in: page.view).first { $0.accessibilityIdentifier == id }
    }
    func descendants<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
        root.subviews.flatMap { child in ((child as? T).map { [$0] } ?? []) + descendants(type, in: child) }
    }
}
