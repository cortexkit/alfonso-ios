import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("Tool pages", .serialized)
@MainActor
struct ToolPageTests {
    @MainActor
    private final class Recorder {
        var presentations: [ToolPagePresentation] = []
        var chipSelections: [AgentToolCall] = []

        func install(on chat: AlfonChatViewController) {
            chat.toolPagePresent = { [weak self] in self?.presentations.append($0) }
        }
    }

    @MainActor
    private final class Gate {
        private var open = false
        private(set) var entered = false
        private var waiter: CheckedContinuation<Void, Never>?

        func wait() async {
            entered = true
            guard !open else { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func release() {
            open = true
            waiter?.resume()
            waiter = nil
        }
    }

    private struct FixtureTemplate {
        let json: String
        let digest: String
        let template: ToolRowTemplate
    }

    private func fixtureTemplate(
        _ source: String, profile: OccipitalToolTemplateProfile = .page
    ) throws -> FixtureTemplate {
        let version = try #require(PushAppDelegate.richUIVersion)
        let catalog = try #require(version.toolCatalog)
        let catalogDigest = "sha256:\(catalog.digest)"
        let object: [String: Any] = [
            "schema": "occipital.template/1",
            "profile": profile == .page ? "tool_page" : "tool_row",
            "executionDialect": version.executionDialect,
            "catalog": ["version": catalog.version, "digest": catalogDigest],
            "reads": [],
            "source": source,
        ]
        let json = try #require(ToolCallJSON.encode(object))
        let decoded = try #require(ToolCallJSON.decode(json) as? [String: Any])
        let canonical = try #require(ToolCallJSON.encode(decoded))
        #expect(canonical == json)
        #expect(version.acceptsToolDigest(catalogDigest))
        let digest = ToolDisplayCache.digest(json)
        #expect(ToolDisplayCache.digest(canonical) == digest)
        let template = try #require(ToolRowTemplate.admit(
            json: json, digest: digest, version: version, profile: profile))
        return FixtureTemplate(json: json, digest: digest, template: template)
    }

    private func call(
        name: String = "edit", phase: ToolCallPhase? = .answered, output: String? = nil
    ) -> AgentToolCall {
        var call = AgentToolCall(
            name: name, argumentsJSON: "{}", argumentsTruncated: false,
            outputBytes: output.map { Int64($0.utf8.count) }, index: 0)
        call.input = "{}"
        call.schemaPin = "pin"
        call.callKey = "key"
        call.callID = "call"
        call.messageOrdinal = 2
        call.phase = phase
        call.startedAtMs = 1
        call.finishedAtMs = phase == .running ? nil : 2
        call.output = output
        return call
    }

    /// Designs of one test, so that no other chat draws with them.
    private static func designs() -> ToolDesignCopies {
        ToolDesignCopies(file: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json"))
    }

    private func makeChat(
        call: AgentToolCall, source: String?, client: (any ManagementClient)? = nil,
        detailsAvailable: Bool = false, session: String = "session"
    ) throws -> AlfonChatViewController {
        let chat = AlfonChatViewController(
            agentLabel: "ALE", session: session,
            client: client ?? ToolDisplayFake(), harness: "opencode2", levelWiring: .fixture(), store: .scratch(), outbox: .scratch(), copies: .scratch,
            designs: Self.designs(), isForeground: { true })
        let view: ToolDisplayView
        var templates: [String: String] = [:]
        if let source {
            let fixture = try fixtureTemplate(source)
            view = ToolDisplayView(json: try #require(ToolCallJSON.encode(["page": fixture.digest])), revision: 0)
            templates[fixture.digest] = fixture.json
        } else {
            view = ToolDisplayView(json: "{}", revision: 0)
        }
        let cache = ToolDisplayCache(
            views: ["pin": view], templates: templates,
            detailsAvailable: detailsAvailable ? ["key"] : [])
        chat.toolDisplay.restore(cache)
        chat.toolPageWholeCall = { _ in call }
        return chat
    }

    private func preparePage(
        _ template: ToolRowTemplate, _ original: AgentToolCall, _ whole: AgentToolCall,
        _ records: ToolCallRecordsReply = .init(), _ detail: ToolCallDetailReply? = nil,
        width: CGFloat, preparer: ToolRowPreparer
    ) async throws -> ToolRowMeasurement {
        let input = try #require(ToolCallTemplateInput.page(
            for: original, wholeCall: whole, records: records, detail: detail))
        let prepared = await preparer.preparePage(
            template: template, input: input, width: width,
            textSize: RichTextStyleTable.contentSizeCategory)
        guard case .content(let measurement) = prepared else {
            Issue.record("Expected drawable page content")
            throw ToolPageTestError.noContent
        }
        return measurement
    }

    private func descendants<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
        root.subviews.flatMap { child in
            let own = (child as? T).map { [$0] } ?? []
            return own + descendants(type, in: child)
        }
    }

    private func texts(in root: UIView) -> [String] {
        descendants(RichTextView.self, in: root).map(\.spec.text)
            + descendants(UILabel.self, in: root).compactMap(\.text)
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        // Long enough for a loaded build machine; a passing condition returns at once.
        await ChatScreenSupport.eventually(seconds: 30, condition)
    }

    private enum ToolPageTestError: Error { case noContent }

    @Test func templateRowTapEvaluatesItsPageBeforePresentingAndOpensIt() async throws {
        let selected = call()
        let chat = try makeChat(call: selected, source: #"<ToolText text="The edit page" />"#)
        let recorder = Recorder()
        recorder.install(on: chat)
        let gate = Gate()
        chat.toolPagePrepare = { template, input, width, textSize, page in
            await gate.wait()
            return await ToolRowPreparer.shared.preparePage(
                template: template, input: input, width: width, textSize: textSize, page: page)
        }

        let rowFixture = try fixtureTemplate(#"<ToolHeader icon="edit" title="Edit row" />"#, profile: .row)
        let rowInput = try #require(ToolCallTemplateInput.row(for: selected))
        let measurement = try #require(await ToolRowPreparer.shared.prepare(
            template: rowFixture.template, input: rowInput, width: 320,
            textSize: RichTextStyleTable.contentSizeCategory))
        let prepared = ToolRowPrepared(measurement: measurement, timing: ToolSlotTiming())
        let rows = ToolCallRowsView(
            names: [selected.name], calls: [selected], rows: [0: prepared], context: ToolComponentContext(),
            onSelectTemplate: { [weak chat] in chat?.selectToolCall($0) },
            onSelect: { [weak recorder] in recorder?.chipSelections.append($0) })
        rows.frame = CGRect(x: 0, y: 0, width: 320, height: measurement.height)
        rows.layoutIfNeeded()
        let row = try #require(descendants(ToolTemplateRowView.self, in: rows).first)
        row.sendActions(for: .touchUpInside)

        #expect(await eventually { gate.entered })
        #expect(recorder.presentations.isEmpty)
        gate.release()
        await chat.toolPageOpenTask?.value
        #expect(recorder.chipSelections.isEmpty)
        let presentation = try #require(recorder.presentations.first)
        guard case .sheet(let page) = presentation else {
            Issue.record("The template row did not open the call sheet")
            return
        }
        page.loadViewIfNeeded()
        let navigation = UINavigationController(rootViewController: page)
        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        #expect(navigation.isNavigationBarHidden)
        let heading = try #require(descendants(UILabel.self, in: page.view)
            .first { $0.accessibilityIdentifier == "call-page-title" })
        #expect(heading.text == "edit")
        #expect(page.selectedTab == .view)
        let content = try #require(page.templatePage)
        #expect(content.parent === page)
        #expect(descendants(ToolReaderBar.self, in: page.view).isEmpty)
        #expect(texts(in: content.view).contains("The edit page"))
    }

    @Test func appPageIDsNameTheirFourApplicationDestinations() throws {
        #expect(AppPageTarget(id: "ask_00000001") == .ask(requestID: "ask_00000001"))
        #expect(AppPageTarget(id: "peer:agent_other") == .peer(agentID: "agent_other"))
        #expect(AppPageTarget(id: "wi_1234abcd") == .workItem(id: "wi_1234abcd"))
        #expect(AppPageTarget(id: "art_12ab34cd") == .artifact(id: "art_12ab34cd"))
        #expect(AppPageTarget(id: "") == nil)
        #expect(AppPageTarget(id: "peer:") == nil)
        #expect(AppPageTarget(id: "unknown") == nil)
    }

    @Test func appPageActionsOpenAskPeerWorkItemAndArtifact() async throws {
        let chat = try makeChat(call: call(), source: nil)
        let links = ChatLinks()
        var openedAsks: [String] = []
        links.openAsk = { openedAsks.append($0) }
        links.setWaitingAsks(["ask_00000001"])
        chat.toolPageLinks = links
        let askAction = try #require(chat.toolAppPageAction(for: .ask(requestID: "ask_00000001")))
        askAction()
        #expect(openedAsks == ["ask_00000001"])

        let directory = AgentCreatureDirectory()
        directory.update([.init(
            agentID: "agent_other", name: "BROOK", harness: "opencode2", session: "other", creature: nil)])
        chat.toolPageDirectory = directory
        chat.linkScope.reviewTarget = ReviewTarget(agentID: "agent_own", agentName: "ALE")
        var threads: [PeerThreadRoute] = []
        chat.pushPeerThread = { threads.append($0) }
        let peerAction = try #require(chat.toolAppPageAction(for: .peer(agentID: "agent_other")))
        peerAction()
        let route = try #require(threads.first)
        #expect(route.agentID == "agent_own" && route.otherAgentID == "agent_other")
        #expect(route.otherName == "BROOK" && route.messageID.isEmpty)

        var work: [String] = []
        chat.linkScope.openWakeWorkItem = { work.append($0) }
        let workAction = try #require(chat.toolAppPageAction(for: .workItem(id: "wi_1234abcd")))
        workAction()
        #expect(work == ["wi_1234abcd"])

        let artifactID = "art_12ab34cd"
        let summary = ArtifactSummary(
            id: artifactID, title: "Report", kind: "file", mime: "text/plain", byteCount: 3, url: nil)
        let computer = LinkComputer(artifacts: [artifactID: summary])
        let artifactChat = try makeChat(call: call(), source: nil, client: computer)
        var documents: [ChatDocument] = []
        artifactChat.linkScope.openDocument = { document, _ in documents.append(document) }
        #expect(await artifactChat.linkScope.confirmAndOpen(.artifact(id: artifactID), from: nil))
        documents = []
        let artifactAction = try #require(artifactChat.toolAppPageAction(for: .artifact(id: artifactID)))
        artifactAction()
        #expect(documents == [.artifact(summary)])
    }

    @Test func missingFailedEmptyAndUnknownPagesOpenTheTappedCallsSheet() async throws {
        let cases: [(String, String?)] = [
            ("no page template", nil),
            ("failed evaluation", "<NotACatalogComponent />"),
            ("empty id", #"<AppPage id="" />"#),
            ("unknown id", #"<AppPage id="unknown" />"#),
        ]
        for (name, source) in cases {
            let selected = call()
            let chat = try makeChat(call: selected, source: source)
            chat.callViewShown = { _ in nil }
            let recorder = Recorder()
            recorder.install(on: chat)
            await chat.openToolCall(selected)
            let presentation = try #require(recorder.presentations.first, "\(name)")
            guard case .sheet(let sheetCall) = presentation else {
                Issue.record("\(name) did not use the detail sheet")
                continue
            }
            #expect(sheetCall.call.callKey == selected.callKey, "\(name)")
            #expect(sheetCall.selectedTab == .view, "\(name)")
            #expect(sheetCall.templatePage == nil, "\(name)")
        }
    }

    @Test func unopenableApplicationTargetsOpenTheTappedCallsSheet() async throws {
        let sources = [
            #"<AppPage id="ask_00000001" />"#,
            #"<AppPage id="art_12ab34cd" />"#,
            #"<AppPage id="wi_1234abcd" />"#,
            #"<AppPage id="peer:agent_missing" />"#,
        ]
        for source in sources {
            let selected = call()
            let chat = try makeChat(call: selected, source: source)
            chat.toolPageLinks = ChatLinks()
            chat.linkScope.reviewTarget = ReviewTarget(agentID: "agent_own", agentName: "ALE")
            chat.pushPeerThread = { _ in }
            let recorder = Recorder()
            recorder.install(on: chat)
            await chat.openToolCall(selected)
            let presentation = try #require(recorder.presentations.first, "\(source)")
            guard case .sheet(let sheetCall) = presentation else {
                Issue.record("An unopenable target did not use the detail sheet: \(source)")
                continue
            }
            #expect(sheetCall.call.callKey == selected.callKey)
            #expect(sheetCall.selectedTab == .view)
            #expect(sheetCall.templatePage == nil)
        }
    }

    @Test func aPictureCannotSubstituteADocumentOrAnUnrelatedImage() throws {
        let id = String(repeating: "a", count: 64)
        let file = try #require(ToolResultFile(["type": "file", "mime": "image/png", "sha256": id]))
        let document = try #require(ToolResultFile(["type": "file", "mime": "application/pdf", "sha256": id]))
        let other = try #require(ToolResultFile(["type": "file", "mime": "image/png", "sha256": String(repeating: "b", count: 64)]))
        let node = RichJSON.object([("c", .string("Picture")), ("p", .object([("media", .string(id))]))])
        func draw(_ files: [ToolResultFile]) -> ToolPageBlockView {
            let block = ToolPageBlock.measure(.picture, node: node, path: "/0", width: 280, page: .init(resultFiles: files))
            return ToolPageBlockView(box: .init(width: 280, height: block.height), block: block, context: .init())
        }
        for files in [[document], [other], [file, document], []] {
            let view = draw(files)
            #expect(descendants(ToolPagePictureView.self, in: view).isEmpty)
            #expect(texts(in: view) == ["No picture is available for this call."])
        }
        let view = draw([other, file])
        #expect(descendants(ToolPagePictureView.self, in: view).map(\.file) == [file])
        #expect(texts(in: view).contains("PNG"))
    }

    /// The page that the module of `read` sends holds only a line of text about
    /// a picture. The picture itself still shows, above that line, and opens in full.
    @Test func aPictureThatItsPageDoesNotNameIsShownAndOpens() async throws {
        let folder = TestFolders.fixtures
        let aft = folder.appendingPathComponent("phone-reader-aft-read-side-v2")
        let recorded = try #require(RichJSON.parse(String(contentsOf: aft.appendingPathComponent("04-template-read-page-1.json"), encoding: .utf8)))
        let source = try #require(recorded["result"]?["template"]?["source"]?.string)
        let thumbnail = try String(contentsOf: folder.appendingPathComponent("phone-reader-tool-picture-v1/08-media-thumb.json"), encoding: .utf8)
        let client = ToolDisplayFake()
        await client.enqueueBody(thumbnail, for: .sessionMedia)
        let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: store) }
        let id = "f4b14dc3efbbd0c41251d797f465de371efbb9476778e6fb13e1838b6f80af67"
        var picture = AgentToolCall(name: "read", argumentsJSON: #"{"path":"docs/shot.png"}"#, argumentsTruncated: false,
                                    outputBytes: 51, index: 0, schemaPin: "pin", callKey: "read-picture")
        picture.output = "Read image attachment (image/png, 48×24, 284 bytes)."
        picture.resultFiles = [try #require(ToolResultFile(["type": "file", "mime": "image/png", "sha256": id, "width": 48, "height": 24]))]
        let chat = try makeChat(call: picture, source: source, client: client)
        chat.toolPageThumbnailStore = OccipitalThumbnailStore(directory: store)
        chat.view.frame = CGRect(x: 0, y: 0, width: 360, height: 700)
        let recorder = Recorder()
        recorder.install(on: chat)
        let page = try await presentedPage(chat, recorder, picture)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        guard case .sheet(let sheet)? = recorder.presentations.last else { Issue.record("no page opened"); return }
        window.rootViewController = sheet
        window.isHidden = false
        defer { window.isHidden = true }
        sheet.view.layoutIfNeeded()

        // The sheet's width lays the page out anew, so the picture is looked up each time.
        try #require(await eventually { descendants(ToolPagePictureView.self, in: page.view).first?.thumbnail != nil })
        let shown = try #require(descendants(ToolPagePictureView.self, in: page.view).first)
        #expect(shown.file.id == id && descendants(ToolPagePictureView.self, in: page.view).count == 1)
        let kinds = page.measurement.nodes.compactMap { $0.node["c"]?.string }
        #expect(kinds.firstIndex(of: "Picture") ?? .max < kinds.firstIndex(of: "CodeBlock") ?? .max)
        #expect(shown.accessibilityActivate())
        #expect(sheet.presentedViewController is TranscriptImageViewerViewController)
    }

    /// AFT's next page of `read` draws the picture itself. It then stands there once, without the line of text about it.
    /// A call recorded without its picture keeps that line.
    @Test(arguments: ["read-picture", "read-picture-without-media"])
    func aPageThatDrawsThePictureItselfShowsItOnce(_ name: String) async throws {
        let folder = TestFolders.fixtures
            .appendingPathComponent("aft-provider-views-read-picture-v1")
        func read(_ path: String) throws -> Any {
            try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(path)), options: .fragmentsAllowed)
        }
        let file = try #require(FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("tool-views").path).first)
        let views = try #require((read("tool-views/" + file) as? [String: Any])?["views"] as? [String: [String: Any]])
        let (pin, served) = try #require(views.first)
        let source = try #require(((served["template"] as? [String: Any])?["page"] as? [String: Any])?["source"] as? String)
        let arguments = try #require((read("calls/\(name)/001-record.json") as? [String: Any])?["arguments"] as? [String: Any])
        let body = try #require(arguments["body"])
        #expect(arguments["schema_pin"] as? String == pin)
        let media = try #require(read("calls/\(name)/media.json") as? [[String: Any]])
        let words = try String(contentsOf: folder.appendingPathComponent("calls/\(name)/reply.txt"), encoding: .utf8)
        var call = AgentToolCall(name: "read", argumentsJSON: try #require(ToolCallJSON.encode(read("calls/\(name)/input.json"))),
                                 argumentsTruncated: false, outputBytes: Int64(words.utf8.count), index: 0, schemaPin: pin, callKey: name)
        call.output = words
        call.resultFiles = try media.map { item in
            var item = item
            item["type"] = "file"
            item["sha256"] = item["id"]
            return try #require(ToolResultFile(item))
        }
        let page = try await preparePage(
            ToolRowTemplate(digest: name, source: Data(source.utf8), dialect: "1.0"), call, call,
            ToolCallRecordsReply(calls: [name: ToolCallRecord(record: ToolCallJSON.encode(body), completion: nil, hasDetail: false)]),
            width: 360, preparer: .shared)
        let kinds = page.nodes.compactMap { $0.node["c"]?.string }
        #expect(kinds.filter { $0 == "Picture" }.count == media.count, "\(kinds)")
        #expect(kinds.contains("CodeBlock") == media.isEmpty, "\(kinds)")
    }

    @Test func aPictureIsReadOnlyForTheVisibleCallThatReturnedIt() async throws {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-reader-tool-picture-v1")
        func sample(_ file: String) throws -> Data {
            try Data(contentsOf: folder.appendingPathComponent(file + ".json"))
        }
        func body(_ file: String, _ method: FedOperation) throws -> Data {
            try FedManagementClient.decodeReply(body: sample(file), method: method.rawValue)
        }
        let rows = try ToolDisplayWire.object(body("01-page", .sessionTranscriptPage))
        let calls = AgentTranscriptDecoder.decode(rows).messages.flatMap(\.toolCalls)
        try #require(calls.compactMap(\.callKey) == ["call-shot", "call-none"] && calls.count == 2)
        let pin = try #require(calls[0].schemaPin)
        try #require(calls[1].schemaPin == pin && calls.allSatisfy { $0.resultFiles.isEmpty })
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(body("02-views", .displayViews), requested: [pin])
        let view = try #require(cache.views[pin])
        try cache.insertTemplate(body("03-template-row", .displayTemplate), digest: #require(view.row))
        try cache.insertTemplate(body("04-template-page", .displayTemplate), digest: #require(view.page))
        let records = try ToolDisplayWire.object(body("05-records", .recordedObjects))
        cache.mergeRecords(.decode(records), requested: ["call-shot", "call-none"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = ToolDisplayFake()
        let chat = AlfonChatViewController(agentLabel: "Alfonso", session: "alfonso:head",
            client: client, harness: "broca", levelWiring: .fixture(), store: .scratch(), outbox: .scratch(),
            copies: ChatListCopies(directory: directory.appendingPathComponent("chat")),
            isForeground: { false })
        chat.toolPageThumbnailStore = OccipitalThumbnailStore(directory: directory)
        // Measure the initial page at the same width as the sheet. Resizing
        // a picture to fit a narrower sheet is distinct from loading its bytes.
        let frame = CGRect(x: 0, y: 0, width: 360, height: 360)
        chat.view.frame = frame
        chat.toolDisplay.restore(cache)
        let thumb = try sample("08-media-thumb")
        await client.enqueueBody(String(decoding: thumb, as: UTF8.self), for: .sessionMedia)
        let sampleNames = ["06-exact-read-picture", "07-exact-read-no-picture"]
        for (index, call) in calls.enumerated() {
            let recorder = Recorder()
            recorder.install(on: chat)
            let exact = try sample(sampleNames[index])
            await client.enqueueBody(String(decoding: exact, as: UTF8.self), for: .sessionTranscriptPage)
            let page = try await presentedPage(chat, recorder, call)
            page.setTabShown(false)
            page.view.frame = frame
            page.view.layoutIfNeeded()
            setAppearance(page, visible: true)
            defer { setAppearance(page, visible: false) }
            try #require(page.measurement.nodes.first?.frame.width == frame.width - 40)
            #expect(await client.count(.sessionMedia) == index)
            let height = page.measurement.height
            page.setTabShown(true)
            if index == 0 {
                try #require(await eventually {
                    descendants(ToolPagePictureView.self, in: page.view).first?.preview.image != nil
                })
                let picture = try #require(descendants(ToolPagePictureView.self, in: page.view).first)
                #expect(picture.preview.image?.size == CGSize(width: 48, height: 24))
                #expect(picture.file.id == "f4b14dc3efbbd0c41251d797f465de371efbb9476778e6fb13e1838b6f80af67")
                #expect(texts(in: page.view).contains("PNG · 48 × 24 · 284 B"))
                #expect(page.wholeCall?.files(for: calls[1]) == [])
                #expect(!texts(in: page.view).contains("No picture is available for this call."))
            } else {
                #expect(descendants(ToolPagePictureView.self, in: page.view).isEmpty)
                #expect(texts(in: page.view).contains("No picture is available for this call."))
            }
            #expect(page.measurement.height == height)
            if let output = try TestRenders.folder("tool-picture"), let key = call.callKey {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    page.view.overrideUserInterfaceStyle = style
                    page.view.updateTraitsIfNeeded()
                    try #require(page.view.traitCollection.userInterfaceStyle == style)
                    page.view.layoutIfNeeded()
                    var image: Data?
                    page.view.traitCollection.performAsCurrent {
                        image = UIGraphicsImageRenderer(bounds: page.view.bounds).pngData { page.view.layer.render(in: $0.cgContext) }
                    }
                    let data = try #require(image)
                    try data.write(to: output.appendingPathComponent("\(key)-\(style == .light ? "light" : "dark").png"))
                }
            }
        }
        let requests = await client.requests.filter { $0.operation == FedOperation.sessionMedia.rawValue }
        try #require(requests.count == 1)
        let actual = try ToolDisplayWire.object(requests[0].bytes)
        let expected = try ToolDisplayWire.object(sample("08-media-thumb.request"))
        #expect(NSDictionary(dictionary: actual).isEqual(to: expected))
    }

    @Test func exactCallReadUsesOnlyMessageOrdinal() async throws {
        let fake = ToolDisplayFake()
        let calls = try ToolDisplaySamples.calls()
        let sample = try #require(calls.first { $0.name == "edit" })
        await fake.enqueueBody(
            String(decoding: try ToolDisplaySamples.data("01-page-with-call-keys.json"), as: UTF8.self),
            for: .sessionTranscriptPage)
        let chat = try makeChat(call: sample, source: nil, client: fake)
        let whole = try #require(await chat.wholeCall(for: sample))
        #expect(whole.callKey == sample.callKey)
        let request = try #require(await fake.requests.last)
        #expect((request.params["messageOrdinal"] as? NSNumber)?.int64Value == sample.messageOrdinal)
        #expect(Set(request.params.keys) == ["harness", "session", "messageOrdinal"])
    }

    /// The computer can't give the whole of a call before its step is stored.
    /// What the chat says of a running command is enough for its page when
    /// nothing was cut from what the command was given.
    @Test func aRunningCommandThatIsNotStoredYetFollowsItsShellOutput() async throws {
        let computer = ChatListComputer([.chat(isWorking: true)])
        let chat = try makeRecordedBashChat(ToolDisplayFake(chat: computer))
        let call = try await receiveRecordedBash("03-watch-notice", from: computer, in: chat)
        #expect(call.argumentsTruncated && call.phase == .running)
        let shellClient = ToolPageShellTestClient()
        let shells = ShellsTabModel(agentID: "agent-alf", client: shellClient)
        chat.toolShellsModel = shells
        chat.toolShellsAction = {}
        chat.toolPageWholeCall = { _ in nil }

        let sheet = try await openRunningBash(call, in: chat)
        let page = try #require(sheet.templatePage, "The running row should open the bash template")
        #expect(page.wholeCall?.argumentsJSON == call.input && page.wholeCall?.argumentsTruncated == false)
        try await assertFollowingShell(page, in: sheet, call: call, session: chat.session, client: shellClient)
    }

    /// Without its module's page a running command gets the shared one. The
    /// plain page stays for one whose input is cut, because it says so.
    @Test func aRunningCommandWithoutCompletePinnedInputKeepsThePlainPage() async throws {
        let computer = ChatListComputer([.chat(isWorking: true)])
        let (chat, pin) = try makeRunningBashChat(ToolDisplayFake(chat: computer))
        chat.toolPageWholeCall = { _ in nil }
        chat.callViewShown = { _ in #"{"show":"view","view":{"parts":[{"kind":"output","text":"cargo test"}]}}"# }
        for (entryPin, cut, missing) in [(nil as String?, false, false), (pin, true, false), (pin, false, true)] {
            var facts = try runningBash()
            facts["schemaPin"] = entryPin
            if cut {
                facts["input"] = ["command": "cargo te…"]
                facts["inputTruncatedFields"] = ["/command"]
            }
            if missing { facts["input"] = nil }
            let call = try await receiveBash(facts, from: computer, in: chat)
            let sheet = try await openRunningBash(call, in: chat)
            sheet.loadViewIfNeeded()
            if cut || missing {
                #expect(await eventually { texts(in: sheet.view).contains("Arguments (shortened)") })
                #expect(sheet.templatePage == nil)
            } else {
                #expect(await eventually { sheet.templatePage != nil })
            }
        }
    }

    enum HeldBash: String, CaseIterable { case running, runningWithoutKey, notRunning }

    /// The whole call can be read without a word on whether it still runs. The
    /// chat's own entry says so, and the page follows the output only then.
    @Test(arguments: HeldBash.allCases)
    func aStoredCommandsPageRunsWhileTheChatSaysSo(_ held: HeldBash) async throws {
        let computer = ChatListComputer([.chat(isWorking: true)])
        let client = ToolDisplayFake(chat: computer)
        let chat: AlfonChatViewController
        let body: Data
        let call: AgentToolCall
        switch held {
        case .running, .notRunning:
            chat = try makeRecordedBashChat(client)
            body = try recordedBashData("04-page-step-stored-call-running")
            call = try await receiveRecordedBash("03-watch-notice", from: computer, in: chat, isRunning: held == .running)
        case .runningWithoutKey:
            let (syntheticChat, pin) = try makeRunningBashChat(client)
            chat = syntheticChat
            body = Data(try storedRunningBashReply(pin: pin, hasKey: false).utf8)
            let stored = try decodeStoredBash(body)
            var facts = try runningBash()
            facts["schemaPin"] = pin
            facts["callKey"] = nil
            facts["callId"] = stored.callID
            call = try await receiveBash(facts, message: #require(stored.messageOrdinal), from: computer, in: chat)
        }
        let whole = try decodeStoredBash(body)
        #expect(whole.phase == nil && whole.finishedAtMs == nil && whole.output == nil && whole.outputBytes == nil)
        #expect(call.messageOrdinal == whole.messageOrdinal && call.callID == whole.callID && call.callKey == whole.callKey)
        await client.enqueueBody(String(decoding: body, as: UTF8.self), for: .sessionTranscriptPage)

        let shellClient = ToolPageShellTestClient()
        let shells = ShellsTabModel(agentID: "agent-alf", client: shellClient)
        chat.toolShellsModel = shells
        chat.toolShellsAction = {}
        let sheet = try await openRunningBash(call, in: chat)
        let page = try #require(sheet.templatePage, "The stored row should open the bash template")
        if held == .notRunning {
            page.loadViewIfNeeded()
            #expect(page.wholeCall?.phase == nil)
            #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)
        } else {
            #expect(page.wholeCall?.phase == .running)
            try await assertFollowingShell(page, in: sheet, call: call, session: chat.session, client: shellClient)
        }
    }

    @Test func recordedBashPageShowsTheAnsweredCallAfterTheRunEnds() async throws {
        let computer = ChatListComputer([.chat(isWorking: true)])
        let client = ToolDisplayFake(chat: computer)
        let chat = try makeRecordedBashChat(client)
        // The chat's own screen says which calls have ended.
        chat.loadViewIfNeeded()
        let running = try await receiveRecordedBash("03-watch-notice", from: computer, in: chat)
        let answered = try await receiveRecordedBash("06-watch-notice", from: computer, in: chat, isRunning: false)
        #expect(answered.callKey == running.callKey)
        #expect(answered.outputBytes == 35)
        let finishedAtMs = try #require(answered.finishedAtMs)
        let body = try recordedBashData("07-page-call-answered-run-ended")
        await client.enqueueBody(String(decoding: body, as: UTF8.self), for: .sessionTranscriptPage)

        // A row still held from before completion must open the finished call.
        let sheet = try await openRunningBash(running, in: chat)
        let page = try #require(sheet.templatePage)
        let whole = try #require(page.wholeCall)
        #expect(whole.callKey == answered.callKey && whole.finishedAtMs == finishedAtMs && whole.outputBytes == 35)
        #expect(whole.phase != .running)
        page.loadViewIfNeeded()
        #expect(texts(in: page.view).contains("Command"))
        #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)
    }

    @Test func recordedBashPageUsesTheExactFinishWhenOnlyTheTappedRowStillSaysRunning() async throws {
        let client = ToolDisplayFake()
        let chat = AlfonChatViewController(agentLabel: "ALE", session: "alfonso:head",
            client: client, harness: "broca", levelWiring: .fixture(), store: .scratch(), outbox: .scratch(), isForeground: { false })
        var selected = try decodeStoredBash(recordedBashData("04-page-step-stored-call-running"))
        selected.phase = .running
        let pin = try #require(selected.schemaPin)
        let cache = try providerBashCache()
        let view = try #require(cache.views.values.first)
        chat.toolDisplay.restore(.init(views: [pin: view], templates: cache.templates))

        let body = try recordedBashData("07-page-call-answered-run-ended")
        let exact = try decodeStoredBash(body)
        try #require(exact.callKey == selected.callKey && exact.phase == nil && exact.finishedAtMs != nil)
        chat.toolDisplay.updateShownCalls([exact])
        await client.enqueueBody(String(decoding: body, as: UTF8.self), for: .sessionTranscriptPage)

        let sheet = try await openRunningBash(selected, in: chat)
        let page = try #require(sheet.templatePage)
        page.loadViewIfNeeded()
        #expect(texts(in: page.view).contains("No output was kept."))
        #expect(!texts(in: page.view).contains("Waiting for output…"))
    }

    private func presentedPage(
        _ chat: AlfonChatViewController, _ recorder: Recorder, _ selected: AgentToolCall
    ) async throws -> ToolPageViewController {
        await chat.openToolCall(selected)
        return try recordedPage(recorder)
    }

    @Test func recordedFailedBashShowsStoredResultWithoutShellOutput() async throws {
        let client = ToolDisplayFake()
        let (chat, selected) = try await providerBash("bash-failed", client: client)
        let sheet = try await openRunningBash(selected, in: chat)
        let page = try #require(sheet.templatePage)
        page.loadViewIfNeeded()

        let shown = texts(in: page.view)
        #expect(shown.contains("Exit 23"))
        #expect(shown.contains("synthetic background failure"))
        #expect(shown.contains("synthetic failure stderr"))
        #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)
    }

    @Test func recordedForegroundBashKeepsItsStatusAcrossWidthsAndReopenUntilOutputConnects() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let computer = ChatListComputer([.chat(isWorking: true)])
        let client = ToolDisplayFake(chat: computer)
        let chat = AlfonChatViewController(agentLabel: "ALE", session: "alfonso:head",
            client: client, harness: "broca", levelWiring: .fixture(), store: .scratch(), outbox: .scratch(),
            copies: ChatListCopies(directory: directory), designs: Self.designs(), isForeground: { false })
        chat.loadViewIfNeeded()
        let call = try await receiveRecordedBash("03-watch-notice", from: computer, in: chat)
        let stored = String(decoding: try recordedBashData("04-page-step-stored-call-running"), as: UTF8.self)
        let pin = try #require(call.schemaPin)
        let cache = try providerBashCache()
        let view = try #require(cache.views.values.first)
        chat.toolDisplay.restore(.init(views: [pin: view], templates: cache.templates))
        let shellClient = ToolPageShellTestClient()
        let shells = ShellsTabModel(agentID: "agent-alf", client: shellClient)
        defer { withExtendedLifetime(shells) {} }
        chat.toolShellsModel = shells
        chat.toolShellsAction = {}

        await client.enqueueBody(stored, for: .sessionTranscriptPage)
        let first = try await openRunningBash(call, in: chat)
        let firstPage = try #require(first.templatePage)
        for width in [CGFloat(360), 820] {
            firstPage.view.frame = CGRect(x: 0, y: 0, width: width, height: 600)
            firstPage.view.setNeedsLayout()
            firstPage.view.layoutIfNeeded()
            firstPage.viewDidLayoutSubviews()
            try #require(await eventually {
                firstPage.measurement.nodes.first { $0.node["c"]?.string == "ShellOutput" }?.frame.width == width - 40
            })
            #expect(texts(in: firstPage.view).contains("Waiting for output…"))
            #expect(descendants(ToolPageShellOutputView.self, in: firstPage.view).isEmpty)
        }

        await client.enqueueBody(stored, for: .sessionTranscriptPage)
        let reopened = try await openRunningBash(call, in: chat)
        let page = try #require(reopened.templatePage)
        page.loadViewIfNeeded()
        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        let row = ShellOutputTestData.rowBody(session: chat.session, callID: call.callID,
            start: try #require(call.startedAtMs), end: nil, code: nil)
        shellClient.rows.send(WatchTestSupport.notice(["type": "upsert", "row": row, "cursor": "first"]))
        try #require(await eventually { !page.shellsLink.isHidden })
        #expect(texts(in: page.view).contains("Waiting for output…"))
        #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)

        shellClient.output.send(ShellOutputTestData.start())
        try #require(await eventually {
            self.texts(in: page.view).contains("Nothing printed yet. The output shows here while the command runs and after it ends.")
        })
        shellClient.output.send(ShellOutputTestData.chunk("Output from the foreground command\n"))
        try #require(await eventually { self.texts(in: page.view).contains("Output from the foreground command") })
        #expect(!texts(in: page.view).contains("Waiting for output…"))
        #expect(!texts(in: page.view).contains { $0.hasPrefix("Nothing printed yet.") })
    }

    @Test func recordedBackgroundBashIgnoresAnotherTaskAndHandsOverToMatchingOutput() async throws {
        let client = ToolDisplayFake()
        let shellClient = ToolPageShellTestClient()
        let (chat, call) = try await providerBash("bash-running", client: client)
        let shells = ShellsTabModel(agentID: "agent-alf", client: shellClient)
        defer { withExtendedLifetime(shells) {} }
        chat.toolShellsModel = shells
        chat.toolShellsAction = {}
        let sheet = try await openRunningBash(call, in: chat)
        let page = try #require(sheet.templatePage)
        page.loadViewIfNeeded()
        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        let key = try #require(call.callKey)
        let record = try #require(page.records.calls[key]?.record)
        let fields = try ToolDisplayWire.object(Data(record.utf8))
        let task = try #require(fields["taskId"] as? String)
        let start = try #require(call.startedAtMs)
        let other = ShellOutputTestData.rowBody(session: chat.session, callID: call.callID, taskID: "other-task",
                                               start: start, end: nil, code: nil, background: true)
        shellClient.rows.send(WatchTestSupport.notice(["type": "upsert", "row": other, "cursor": "first"]))
        try #require(await WatchTestSupport.eventually { await !shellClient.requests.isEmpty })
        #expect(page.shellsLink.isHidden)
        #expect(texts(in: page.view).contains("Running in the background."))
        #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)

        let match = ShellOutputTestData.rowBody(session: chat.session, callID: nil, taskID: task,
                                               start: start, end: nil, code: nil, background: true)
        shellClient.rows.send(WatchTestSupport.notice(["type": "upsert", "row": match, "cursor": "second"]))
        try #require(await WatchTestSupport.eventually { await shellClient.requests.contains { $0.contains(task) } })
        shellClient.output.send(ShellOutputTestData.chunk("Output from the matching task\n"))
        try #require(await eventually { self.texts(in: page.view).contains("Output from the matching task") })
        #expect(await !shellClient.requests.contains { $0.contains("other-task") })
        #expect(texts(in: page.view).filter { $0 == "Running in the background." }.count == 1)
    }

    @Test func recordedBackgroundBashHandsOverToItsSavedResultWhenItFinishesWithoutAFeed() async throws {
        let client = ToolDisplayFake()
        let key = "bash-finished"
        let (chat, call) = try await providerBash(key, client: client)
        let store = chat.toolDisplay
        let finished = store.cache
        var running = finished
        running.completions[key] = nil
        running.detailsAvailable.remove(key)
        store.restore(running)
        let sheet = try await openRunningBash(call, in: chat)
        let page = try #require(sheet.templatePage)
        page.loadViewIfNeeded()
        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        #expect(texts(in: page.view).contains("Running in the background."))

        await client.enqueueBody(String(decoding: try providerBashSample("01-page"), as: UTF8.self), for: .sessionTranscriptPage)
        await client.enqueueBody(String(decoding: try providerBashSample("04-detail-bash-finished"), as: UTF8.self), for: .sessionToolDetail)
        store.restore(finished)
        try #require(await eventually {
            let shown = self.texts(in: page.view)
            return shown.contains("Exit 0") && shown.contains("synthetic success stderr")
        })
        #expect(!texts(in: page.view).contains("Running in the background."))
        #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)
    }

    @Test func aReopenedBackgroundCommandCanReceiveItsFirstOutput() async throws {
        let client = ToolDisplayFake()
        let shellClient = ToolPageShellTestClient()
        let (chat, call) = try await providerBash("bash-running", client: client)
        let shells = ShellsTabModel(agentID: "agent-alf", client: shellClient)
        defer { withExtendedLifetime(shells) {} }
        chat.toolShellsModel = shells
        let sheet = try await openRunningBash(call, in: chat)
        let page = try #require(sheet.templatePage)
        let key = try #require(call.callKey)
        let record = try #require(page.records.calls[key]?.record)
        let fields = try ToolDisplayWire.object(Data(record.utf8))
        let task = try #require(fields["taskId"] as? String)
        try #require(page.measurement.shellOutputTasks == [task])
        let row = ShellOutputTestData.rowBody(session: chat.session, callID: nil, taskID: task,
            start: try #require(call.startedAtMs), end: nil, code: nil, background: true)
        let upsert = WatchTestSupport.notice(["type": "upsert", "row": row, "cursor": "first"])
        page.loadViewIfNeeded()
        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        shellClient.rows.send(upsert)
        try #require(await WatchTestSupport.eventually { await shellClient.requests.contains { $0.contains(task) } })
        // Close before the first output event. Neither cancelled stream may
        // be used for the next visit, even though the task ID is unchanged.
        setAppearance(page, visible: false)
        try #require(await eventually { shellClient.rows.readerStopped && shellClient.output.readerStopped })
        setAppearance(page, visible: true)
        try #require(await WatchTestSupport.eventually {
            await shellClient.requests.filter { $0.hasPrefix("shells.watch ") }.count >= 2
        })
        shellClient.rows.send(upsert)
        try #require(await WatchTestSupport.eventually {
            await shellClient.requests.filter { $0.contains(task) }.count == 2
        })
        shellClient.output.send(ShellOutputTestData.start(taskID: task))
        try #require(await eventually { self.texts(in: page.view).contains { $0.hasPrefix("Nothing printed yet.") } })
        shellClient.output.send(ShellOutputTestData.chunk("First line on return\n"))
        #expect(await eventually { self.texts(in: page.view).contains("First line on return") })
    }

    enum BashFeedTransition: String, CaseIterable {
        case emptyDisconnect, partialDisconnect, emptyEnd, completedOutput, reopenEmpty, reopenPartial

        var sendsLines: Bool { self == .partialDisconnect || self == .completedOutput || self == .reopenPartial }
    }

    @Test(arguments: BashFeedTransition.allCases)
    func recordedBackgroundBashKeepsOnlyCompleteNativeOutputAtCompletion(_ transition: BashFeedTransition) async throws {
        let client = ToolDisplayFake()
        let shellClient = ToolPageShellTestClient()
        let key = "bash-failed"
        let (chat, call) = try await providerBash(key, client: client)
        let store = chat.toolDisplay
        let finished = store.cache
        var running = finished
        running.completions[key] = nil
        running.detailsAvailable.remove(key)
        store.restore(running)
        let shells = ShellsTabModel(agentID: "agent-alf", client: shellClient)
        defer { withExtendedLifetime(shells) {} }
        chat.toolShellsModel = shells
        let sheet = try await openRunningBash(call, in: chat)
        let page = try #require(sheet.templatePage)
        let record = try #require(running.records[key])
        let fields = try ToolDisplayWire.object(Data(record.utf8))
        let task = try #require(fields["taskId"] as? String)
        let start = try #require(call.startedAtMs)
        try #require(page.records.calls[key]?.record == record)
        try #require(page.measurement.shellOutputTasks == [task])
        let row = ShellOutputTestData.rowBody(session: chat.session, callID: nil, taskID: task,
                                             start: start, end: nil, code: nil, background: true)
        let line = "Output from the subscription"
        page.loadViewIfNeeded()
        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        try #require(await WatchTestSupport.eventually {
            await shellClient.requests.contains { $0.hasPrefix("shells.watch ") }
        })
        shellClient.rows.send(WatchTestSupport.notice(["type": "upsert", "row": row, "cursor": "first"]))
        try #require(await WatchTestSupport.eventually { await shellClient.requests.contains { $0.contains(task) } })
        shellClient.output.send(ShellOutputTestData.start(taskID: task))
        try #require(await eventually {
            self.texts(in: page.view).contains { $0.hasPrefix("Nothing printed yet.") }
        })
        if transition.sendsLines {
            shellClient.output.send(ShellOutputTestData.chunk(line + "\n"))
            try #require(await eventually { self.texts(in: page.view).contains(line) })
        }

        switch transition {
        case .emptyDisconnect, .partialDisconnect:
            shellClient.output.send(WatchTestSupport.ended(ManagementWatchEnd.sessionLost))
            if transition == .emptyDisconnect {
                try #require(await eventually { self.descendants(ToolPageShellOutputView.self, in: page.view).isEmpty })
                #expect(texts(in: page.view).contains("Running in the background."))
            } else {
                try #require(await WatchTestSupport.eventually(seconds: 30) {
                    await shellClient.requests.contains { $0.contains("from_offset") }
                })
                #expect(texts(in: page.view).contains(line))
            }
        case .emptyEnd, .completedOutput:
            let ended = ShellOutputTestData.rowBody(session: chat.session, callID: nil, taskID: task,
                                                   start: start, end: start + 500, code: 23, background: true)
            shellClient.output.send(WatchTestSupport.notice(["type": "end", "row": ended]))
            if transition == .emptyEnd {
                try #require(await eventually { self.descendants(ToolPageShellOutputView.self, in: page.view).isEmpty })
            } else {
                try #require(await eventually { self.texts(in: page.view).contains("1 line · Exit 23") })
            }
        case .reopenEmpty, .reopenPartial:
            setAppearance(page, visible: false)
            try #require(await eventually { shellClient.rows.readerStopped && shellClient.output.readerStopped })
            setAppearance(page, visible: true)
            if transition == .reopenEmpty {
                try #require(await eventually { self.descendants(ToolPageShellOutputView.self, in: page.view).isEmpty })
                #expect(texts(in: page.view).contains("Running in the background."))
            } else {
                #expect(texts(in: page.view).contains(line))
            }
        }

        await client.enqueueBody(String(decoding: try providerBashSample("01-page"), as: UTF8.self), for: .sessionTranscriptPage)
        await client.enqueueBody(String(decoding: try providerBashSample("04-detail-bash-failed"), as: UTF8.self), for: .sessionToolDetail)
        store.restore(finished)
        try #require(await eventually { self.texts(in: page.view).contains("Exit 23") })
        if transition == .completedOutput {
            #expect(texts(in: page.view).contains(line))
            #expect(!texts(in: page.view).contains("synthetic failure stderr"))
        } else {
            try #require(await eventually { self.texts(in: page.view).contains("synthetic failure stderr") })
            #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)
            #expect(!texts(in: page.view).contains(line))
        }
    }

    private func providerBashSample(_ file: String) throws -> Data {
        let url = TestFolders.fixtures
            .appendingPathComponent("phone-reader-provider-views-v1/\(file).json")
        return try Data(contentsOf: url)
    }

    private func providerBashCache() throws -> ToolDisplayCache {
        let request = try ToolDisplayWire.object(providerBashSample("05-template-bash-page-1.request"))
        let digest = try #require((request["params"] as? [String: String])?["digest"])
        let views = try FedManagementClient.decodeReply(body: providerBashSample("02-views"), method: FedOperation.displayViews.rawValue)
        let entries = try #require(try ToolDisplayWire.object(views)["views"] as? [String: [String: Any]])
        let pin = try #require(entries.first { $0.value["page"] as? String == digest }?.key)
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(views, requested: [pin])
        let template = try FedManagementClient.decodeReply(body: providerBashSample("05-template-bash-page-1"),
                                                           method: FedOperation.displayTemplate.rawValue)
        try cache.insertTemplate(template, digest: digest)
        let records = try FedManagementClient.decodeReply(body: providerBashSample("03-records"), method: FedOperation.recordedObjects.rawValue)
        let reply = try ToolCallRecordsReply.decode(ToolDisplayWire.object(records))
        cache.mergeRecords(reply, requested: Set(reply.calls.keys))
        return cache
    }

    private static let providerBashSession = "provider-bash"

    private func providerBash(_ key: String, client: ToolDisplayFake)
        async throws -> (AlfonChatViewController, AgentToolCall) {
        let data = try providerBashSample("01-page")
        let body = try FedManagementClient.decodeReply(body: data, method: FedOperation.sessionTranscriptPage.rawValue)
        let transcript = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(body))
        let call = try #require(transcript.messages.flatMap(\.toolCalls).first { $0.callKey == key })
        let chat = AlfonChatViewController(agentLabel: "ALE", session: Self.providerBashSession,
            client: client, harness: "opencode2", levelWiring: .fixture(), store: .scratch(), outbox: .scratch(), copies: .scratch, designs: Self.designs(),
            isForeground: { false })
        chat.loadViewIfNeeded()
        chat.toolDisplay.restore(try providerBashCache())
        await client.enqueueBody(String(decoding: data, as: UTF8.self), for: .sessionTranscriptPage)
        return (chat, call)
    }

    private func recordedPage(_ recorder: Recorder) throws -> ToolPageViewController {
        let presentation = try #require(recorder.presentations.first)
        guard case .sheet(let page) = presentation else {
            Issue.record("Expected the call sheet")
            throw ToolPageTestError.noContent
        }
        return try #require(page.templatePage)
    }

    private func liveIDSample(_ file: String) throws -> [String: Any] {
        let url = TestFolders.fixtures
            .appendingPathComponent("phone-reader-live-ids-v3/\(file).json")
        return try ToolDisplayWire.object(Data(contentsOf: url))
    }

    private func recordedBashData(_ file: String) throws -> Data {
        let url = TestFolders.fixtures
            .appendingPathComponent("phone-reader-running-call-v1/\(file).json")
        return try Data(contentsOf: url)
    }

    private func makeRecordedBashChat(_ client: ToolDisplayFake) throws -> AlfonChatViewController {
        let chat = AlfonChatViewController(agentLabel: "ALE", session: "alfonso:head",
            client: client, harness: "broca", levelWiring: .fixture(), store: .scratch(), outbox: .scratch(), copies: .scratch, designs: Self.designs(),
            isForeground: { false })
        // The recording does not include a template, so admit the ShellOutput test page for its pin.
        let pin = "tp2:bash:fece043c76d6486032df9f269966407e71193edcbcfd98012d037f2aee526eb4:2"
        let page = try bashShellTemplate()
        let view = try #require(ToolDisplayView.decode(["page": page.digest]))
        chat.toolDisplay.restore(.init(views: [pin: view], templates: [page.digest: page.json]))
        return chat
    }

    /// Puts the recorded command into the chat, as it was while it ran or when
    /// it was over, and answers the call as the chat then holds it.
    private func receiveRecordedBash(_ file: String, from computer: ChatListComputer, in chat: AlfonChatViewController,
                                     isRunning: Bool = true) async throws -> AgentToolCall {
        let notice = try ToolDisplayWire.object(recordedBashData(file))
        let facts = try #require(recordedTool(in: notice))
        return try await receiveBash(facts, isRunning: isRunning, from: computer, in: chat)
    }

    private func recordedTool(in notice: [String: Any]) -> [String: Any]? {
        let frames = (notice["frames"] as? [[String: Any]])?.compactMap { $0["frame"] as? [String: Any] }
        return frames?.first { $0["kind"] as? String == "tool" }
    }

    /// The recorded facts of a command that has just begun.
    private func runningBash() throws -> [String: Any] {
        try #require(recordedTool(in: liveIDSample("08-watch-notice")))
    }

    /// An entry says that its call runs in its own state, and holds the rest
    /// of these facts as they are. It has no arguments as text while it runs.
    private func receiveBash(_ facts: [String: Any], message: Int64 = 3, isRunning: Bool = true, from computer: ChatListComputer,
                             in chat: AlfonChatViewController) async throws -> AgentToolCall {
        let members = ["tool", "callId", "callKey", "schemaPin", "input", "inputTruncatedFields",
                       "startedAtMs", "finishedAtMs", "outputBytes"]
        var entry = ChatListSample.call("bash", message: Int(message), part: 1, state: isRunning ? "running" : nil)
        entry.raw["message"] = facts["messageID"]
        // What a step says of itself stands on each of its entries.
        let step = entry.content["step"]
        entry.content = facts.filter { members.contains($0.key) }
        entry.content["step"] = step
        computer.put(entry)
        await chat.list.catchUp(at: .full)
        return try #require(chat.heldMessages.flatMap(\.toolCalls).last)
    }

    private func decodeStoredBash(_ body: Data) throws -> AgentToolCall {
        let data = try FedManagementClient.decodeReply(body: body, method: FedOperation.sessionTranscriptPage.rawValue)
        let page = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(data))
        return try #require(page.messages.flatMap(\.toolCalls).first { $0.name == "bash" })
    }

    private func makeRunningBashChat(_ client: ToolDisplayFake) throws -> (AlfonChatViewController, String) {
        let chat = AlfonChatViewController(agentLabel: "ALE", session: "ses_head",
            client: client, harness: "opencode2", levelWiring: .fixture(), store: .scratch(), outbox: .scratch(), copies: .scratch, designs: Self.designs(),
            isForeground: { false })
        let bash = try #require(ToolDisplaySamples.calls().first { $0.name == "bash" })
        let pin = try #require(bash.schemaPin)
        let views = try ToolDisplayWire.object(ToolDisplaySamples.reply("02-views", .displayViews))
        var view = try #require((views["views"] as? [String: Any])?[pin] as? [String: Any])
        let rowDigest = try #require(view["row"] as? String)
        let row = try ToolDisplayWire.object(ToolDisplaySamples.reply("04-template", .displayTemplate))
        let rowTemplate = try #require(row["template"] as? [String: Any])
        let rowJSON = try #require(ToolCallJSON.encode(rowTemplate))
        // The pinned sample includes the bash row document but only the digest of its page.
        let page = try bashShellTemplate()
        view["page"] = page.digest
        chat.toolDisplay.restore(.init(views: [pin: try #require(ToolDisplayView.decode(view))],
            templates: [rowDigest: rowJSON, page.digest: page.json]))
        try #require(chat.toolDisplay.admittedTemplate(for: rowDigest) != nil)
        try #require(chat.toolDisplay.admittedTemplate(for: page.digest, profile: .page) != nil)
        return (chat, pin)
    }

    private func storedRunningBashReply(pin: String, hasKey: Bool) throws -> String {
        let fixture = try liveIDSample("04-page-step-stored-call-running")
        var reply = try #require(fixture["result"] as? [String: Any])
        let messages = try #require(reply["messages"] as? [[String: Any]])
        var message = try #require(messages.last)
        var parts = try #require(message["parts"] as? [[String: Any]])
        let lastPart = parts.popLast()
        var tool = try #require(lastPart)
        let arguments = #"{"command":"cargo test"}"#
        tool["tool"] = "bash"
        tool["schemaPin"] = pin
        tool["input"] = ["command": "cargo test"]
        tool["arguments"] = arguments
        if !hasKey { tool["callKey"] = nil }
        parts.append(tool)
        message["parts"] = parts
        message["toolCalls"] = [["name": "bash", "callId": try #require(tool["callId"] as? String),
                                 "arguments": arguments, "argumentsTruncated": false]]
        reply["messages"] = [message]
        return try #require(ToolCallJSON.encode(["result": reply]))
    }

    private func openRunningBash(_ call: AgentToolCall, in chat: AlfonChatViewController) async throws
        -> ToolCallDetailViewController {
        let recorder = Recorder()
        recorder.install(on: chat)
        await chat.openToolCall(call)
        guard case .sheet(let sheet) = try #require(recorder.presentations.first) else {
            Issue.record("Expected the running bash call sheet")
            throw ToolPageTestError.noContent
        }
        return sheet
    }

    private func assertFollowingShell(_ page: ToolPageViewController, in sheet: ToolCallDetailViewController,
                                      call: AgentToolCall, session: String, client: ToolPageShellTestClient) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let formerKeyWindow = scene.keyWindow
        let host = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            host.dismiss(animated: false)
            window.isHidden = true
            formerKeyWindow?.makeKey()
        }
        let navigation = UINavigationController(rootViewController: sheet)
        await withCheckedContinuation { continuation in
            host.present(navigation, animated: false) { continuation.resume() }
        }
        try #require(page.view.window === window)
        let row = ShellOutputTestData.rowBody(session: session, callID: call.callID,
            start: try #require(call.startedAtMs), end: nil, code: nil)
        client.rows.send(WatchTestSupport.notice(["type": "upsert", "row": row, "cursor": "first"]))
        try #require(await eventually { !page.shellsLink.isHidden })
        // What is sent before the page listens can go to a watch that it closes again.
        try #require(await WatchTestSupport.eventually { await client.requests.contains { $0.contains(FedOperation.shellsOutput.rawValue) } })
        await WatchTestSupport.settle()
        client.output.send(ShellOutputTestData.chunk("Output before the command ends\n"))
        try #require(await eventually {
            self.descendants(ToolPageShellOutputView.self, in: page.view).contains {
                self.texts(in: $0).contains("Output before the command ends")
            }
        })
    }

    private func makePage(
        selected: AgentToolCall, whole: AgentToolCall? = nil, source: String,
        records: ToolCallRecordsReply = .init(),
        width: CGFloat = 320,
        loadWholeCall: ToolPageViewController.LoadCall? = nil,
        loadDetail: ToolPageViewController.LoadDetail? = nil,
        openShells: (() -> Void)? = nil,
        display: ToolDisplayStore? = nil,
        onPrepare: (@MainActor () -> Void)? = nil
    ) async throws -> ToolPageViewController {
        let whole = whole ?? selected
        let fixture = try fixtureTemplate(source)
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let preparer = ToolRowPreparer(engine: engine)
        let measurement = try await preparePage(
            fixture.template, selected, whole, records, width: width, preparer: preparer)
        var context = ToolComponentContext()
        context.reduceMotion = { true }
        return ToolPageViewController(
            call: selected, wholeCall: whole,
            records: records, measurement: measurement,
            context: context, contentWidth: width, display: display,
            loadWholeCall: loadWholeCall ?? { whole },
            loadDetail: loadDetail ?? { nil },
            prepare: { original, current, nextRecords, detail, nextWidth in
                onPrepare?()
                guard let input = ToolCallTemplateInput.page(
                    for: original, wholeCall: current, records: nextRecords, detail: detail)
                else { return nil }
                return await preparer.preparePage(
                    template: fixture.template, input: input, width: nextWidth,
                    textSize: RichTextStyleTable.contentSizeCategory)
            }, openShells: openShells)
    }

    @Test(arguments: [CGFloat(353), CGFloat(780)])
    func aToolPageSpeaksTheOutcomeAndReasonButNotTheRawResult(_ width: CGFloat) async throws {
        let selected = call(name: "ability_use", output: "Not part of this view")
        let source = #"""
            <Card appearance="clear" gap="xs">
            <TextContent text="Outcome: Refused" size="small" />
            <TextContent text="This ability is off for this Alfonso." size="small" />
            </Card>
            """#
        let page = try await makePage(selected: selected, source: source, width: width)
        page.view.frame = CGRect(x: 0, y: 0, width: width + 40, height: 430)
        page.view.layoutIfNeeded()
        let expected = ["Outcome: Refused", "This ability is off for this Alfonso."]
        let drawn = descendants(RichTextView.self, in: page.view)
        try #require(drawn.map(\.spec.text) == expected)
        let spoken = drawn.filter(\.isAccessibilityElement).compactMap(\.accessibilityLabel)
        #expect(spoken == expected)

        // The transcript announces the same content as a single button.
        let row = ToolTemplateRowView(prepared: .init(measurement: page.measurement, timing: .init()),
                                      context: .init(), action: {})
        #expect(row.isAccessibilityElement && row.accessibilityTraits.contains(.button))
        #expect(row.accessibilityLabel == expected.joined(separator: " "))
        let rowText = descendants(RichTextView.self, in: row)
        try #require(rowText.map(\.spec.text) == expected)
        #expect(rowText.filter(\.isAccessibilityElement).isEmpty)
    }

    @Test(arguments: [false, true])
    func aLateDetailReachesTheTappedPageEvenWhileItIsOpening(duringPreparation: Bool) async throws {
        let entry = ChatListSample.call("edit", message: 2, ["callId": "call", "callKey": "key", "schemaPin": "pin",
                                                             "startedAtMs": 1, "finishedAtMs": 2])
        let client = ToolDisplayFake(chat: ChatListComputer([entry, .chat(isWorking: false)]))
        let selected = call()
        let chat = try makeChat(call: selected, source: #"<ToolText text={view.detail.message ?? "Waiting"} />"#,
                                client: client, session: UUID().uuidString)
        // Every redraw indexes the chat's calls again, so the call must be in
        // the chat itself, not just in the display's initial index.
        let templates = chat.toolDisplay.cache
        chat.loadViewIfNeeded()
        await chat.list.catchUp(at: .full)
        try #require(chat.heldMessages.flatMap(\.toolCalls).compactMap(\.callKey) == ["key"])
        let store = chat.toolDisplay
        store.restore(templates)
        for _ in 0..<2 { await client.enqueueBody(#"{"result":{"views":{}}}"#, for: .displayViews) }
        func record(hasDetail: Bool) -> [String: ToolCallRecord] {
            ["key": ToolCallRecord(["record": [String: Any](), "completion": [String: Any](), "detail": hasDetail])]
        }
        store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        store.receive(records: record(hasDetail: false))
        try #require(store.cache.completions["key"] != nil)
        let recorder = Recorder()
        recorder.install(on: chat)
        let gate = Gate()
        chat.toolPagePrepare = { template, input, width, size, layout in
            if duringPreparation { await gate.wait() }
            return await ToolRowPreparer.shared.preparePage(template: template, input: input, width: width, textSize: size, page: layout)
        }
        let opening = Task { await chat.openToolCall(selected) }
        defer { gate.release(); opening.cancel() }
        if duringPreparation {
            try #require(await eventually { gate.entered })
        } else {
            await opening.value
            let page = try recordedPage(recorder)
            page.loadViewIfNeeded()
            page.start()
            #expect(texts(in: page.view).contains("Waiting"))
        }
        #expect(await client.count(.sessionToolDetail) == 0)
        await client.enqueueBody(#"{"result":{"detail":{"message":"Final details"}}}"#, for: .sessionToolDetail)
        store.receive(records: record(hasDetail: true))
        try #require(store.cache.detailsAvailable.contains("key"))
        gate.release()
        await opening.value
        let page = try recordedPage(recorder)
        page.loadViewIfNeeded()
        page.start()
        try #require(await eventually { self.texts(in: page.view).contains("Final details") },
                     "The sheet ended in \(page.detailState) with \(self.texts(in: page.view))")
        store.receive(records: record(hasDetail: true))
        await WatchTestSupport.settle()
        #expect(await client.count(.sessionToolDetail) == 1)
        #expect(page.detail?.callKey == selected.callKey)
        #expect(!texts(in: page.view).contains("Waiting"))
    }

    @Test func detailDoesNotSupersedeTheExactReadOfTheFinalOutput() async throws {
        let gate = Gate()
        let finished = call(name: "bash", output: "Final output")
        let page = try await makePage(
            selected: call(name: "bash", phase: .running),
            source: #"<ToolText text={view.output ?? "Waiting"} />"#,
            loadWholeCall: { await gate.wait(); return finished },
            loadDetail: { ToolCallDetailReply(callKey: "key", detail: "{}") })
        page.loadViewIfNeeded()
        page.start()
        let update = Task { await page.updateRecords(.init(calls: [
            "key": .init(record: "{}", completion: "{}", hasDetail: true),
        ])) }
        defer { gate.release(); update.cancel() }
        try #require(await eventually { gate.entered && page.detailState == .filled })
        gate.release()
        await update.value
        #expect(page.wholeCall?.output == "Final output")
        #expect(texts(in: page.view).contains("Final output"))
    }

    @Test func anOpenPagePicksUpALateDetailOnlyForItsCall() async throws {
        let selected = call()
        var reads = 0
        let page = try await makePage(
            selected: selected, source: #"<ToolText text={view.detail.message ?? "Waiting"} />"#,
            loadDetail: {
                reads += 1
                return ToolCallDetailReply(callKey: "key", detail: #"{"message":"The last output"}"#)
            })
        page.loadViewIfNeeded()
        page.start()
        var next = ToolCallRecordsReply(calls: [
            "key": .init(record: "{}", completion: "{}", hasDetail: false),
            "other": .init(record: "{}", completion: "{}", hasDetail: true),
        ])
        await page.updateRecords(next)
        #expect(reads == 0 && page.detailState == .notRequested)
        #expect(texts(in: page.view).contains("Waiting"))

        next.calls["key"]?.hasDetail = true
        await page.updateRecords(next)
        try #require(page.detailState != .notRequested)
        try #require(await eventually { self.texts(in: page.view).contains("The last output") })
        next.calls.removeValue(forKey: "other")
        await page.updateRecords(next)
        #expect(page.detailState == .filled && reads == 1)
    }

    @Test func aReadyPageSlotUsesItsWholeContentsAndMovesTheFollowingItem() async throws {
        let page = try await makePage(selected: call(), source: #"""
            <Slot width="fill" lines={1} needs={view.record}>
            <ToolText text={view.record.message} />
            </Slot>
            <TextContent text="After" />
            """#, width: 180)
        page.loadViewIfNeeded()
        let waiting = try #require(page.measurement.nodes.first)
        try #require(waiting.node["p"]?["waiting"] == .bool(true) && waiting.frame.height > 0)
        let before = page.measurement.height
        let words = (1...35).map { "Line \($0)" }.joined(separator: "\n")
        var records = ToolCallRecordsReply()
        let body = try #require(ToolCallJSON.encode(["message": words]))
        records.calls["key"] = ToolCallRecord(record: body, completion: nil, hasDetail: false)
        await page.updateRecords(records)
        try #require(page.measurement.nodes.count == 2)
        let slot = page.measurement.nodes[0], after = page.measurement.nodes[1]
        let full = RichTextMeasurer(typography: .tool).t(words, style: .body, width: slot.frame.width, maxLines: nil)
        #expect(slot.frame.height == full)
        #expect(page.measurement.height > before && after.frame.minY >= slot.frame.maxY)
        #expect(page.measurement.height == after.frame.maxY)
        let drawn = try #require(descendants(ToolSlotView.self, in: page.view).first)
        let text = try #require(descendants(RichTextView.self, in: drawn).first)
        drawn.layoutIfNeeded()
        text.layoutIfNeeded()
        #expect(drawn.look == .filled && drawn.bounds.height == full)
        #expect(text.spec.text == words && text.measurement.lineCount == 35 && !text.measurement.isTruncated)
    }

    @Test func pageSlotsFitNativePartsAndEmptyOnesLeaveNoGap() async throws {
        let hint = #"{"c":"Hint","p":{"text":"First line\nSecond line\nThird line\nFourth line"},"k":[]}"#
        let last = #"{"c":"Hint","p":{"text":"Last"},"k":[]}"#
        func measure(_ items: String) async throws -> ToolRowMeasurement {
            let tree = try #require(RichJSON.parse(#"{"m":"root","k":["# + items + "]}"))
            return try #require(await ToolRowPreparer.shared.remeasurePage(tree, width: 240, textSize: "large", page: .init()))
        }
        let unwrapped = try await measure("\(hint),\(last)")
        let wrapped = try await measure(#"""
        {"c":"Slot","p":{"width":"fill"},"k":[\#(hint)]},
        {"c":"Slot","p":{"width":"fill"},"k":[]},
        {"c":"Slot","p":{"width":"fill"},"k":[{"c":"Facts","p":{},"k":[]}]},
        \#(last)
        """#)
        try #require(unwrapped.nodes.count == 2)
        #expect(wrapped.nodes.map(\.frame) == unwrapped.nodes.map(\.frame))
        #expect(wrapped.height == unwrapped.height)
        let slot = try #require(wrapped.nodes.first)
        let content = try #require(slot.children.first)
        #expect(content.frame.height > 0 && content.frame.height == slot.frame.height)
        #expect(content.pageBlock != nil)
        let empty = try await measure(#"{"c":"Slot","p":{"width":"fill"},"k":[]}"#)
        #expect(empty.nodes.isEmpty && empty.height == 0)
    }

    @Test func pageTextAndCodeDoNotInheritTheReplyLineCaps() async throws {
        let words = (1...35).map { "Line \($0)" }.joined(separator: "\n")
        let file = (1...2_001).map { "Line \($0)" }.joined(separator: "\r\n") + "\r\n"
        let blocks: [[String: Any]] = [
            ["c": "TextContent", "p": ["text": words], "k": []],
            ["c": "ToolText", "p": ["text": words, "markdown": true] as [String: Any], "k": []],
            ["c": "CodeBlock", "p": ["codeString": words, "language": "swift"], "k": []],
            ["c": "FileContent", "p": ["path": "test.swift", "text": file], "k": []],
        ]
        let encoded = try #require(ToolCallJSON.encode(["m": "root", "k": blocks]))
        let tree = try #require(RichJSON.parse(encoded))
        let result = try #require(await ToolRowPreparer.shared.remeasurePage(tree, width: 240, textSize: "large", page: .init()))
        try #require(result.nodes.count == 4)
        var context = ToolComponentContext()
        context.profile = .page
        let views = result.nodes.map { ToolTemplateRowView.make($0, context: context, path: [], interactive: true) }
        let text = try #require(descendants(RichTextView.self, in: views[0]).first)
        text.layoutIfNeeded()
        #expect(text.measurement.lineCount == 35 && !text.measurement.isTruncated)
        let prose = try #require(result.nodes[1].prose)
        #expect(prose.maxLines == nil && prose.height > 24 * RichLayout.lineHeight(.body, typography: .tool))
        let scroll = try #require(descendants(UIScrollView.self, in: views[2]).first)
        #expect(scroll.frame.maxY + RichLayout.codePad == views[2].bounds.height)
        #expect(scroll.bounds.height == 35 * RichLayout.lineHeight(.mono))
        scroll.setNeedsLayout()
        scroll.layoutIfNeeded()
        #expect(texts(in: scroll).joined(separator: "\n") == words)
        let drawn = try #require(views[3] as? ToolFileContentView)
        #expect(drawn.file.lineCount == 2_001)
        #expect(drawn.file.text.hasSuffix("Line 2000\nLine 2001"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        let viewport = ToolPageScrollView(frame: CGRect(x: 0, y: 0, width: 240, height: 360))
        viewport.contentInsetAdjustmentBehavior = .never
        viewport.contentSize = drawn.bounds.size
        host.view.addSubview(viewport)
        viewport.addSubview(drawn)
        let previous = scene.keyWindow
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(host, in: window)
        let run = try #require(descendants(ToolSourceWindow.self, in: drawn).first)
        #expect(run.accessibilityLabel == drawn.file.text)
        let first = texts(in: run)
        #expect(first.count < 40 && first.contains("Line 1") && !first.contains("Line 2001"))
        viewport.contentOffset.y = viewport.contentSize.height - viewport.bounds.height
        viewport.layoutIfNeeded()
        let last = texts(in: run)
        #expect(last.count < 40 && !last.contains("Line 1") && last.contains("Line 2001"))
    }

    private func setAppearance(_ page: UIViewController, visible: Bool) {
        page.beginAppearanceTransition(visible, animated: false)
        page.endAppearanceTransition()
    }

    /// What an open page asked of its loaders: exact call reads, detail reads
    /// and template evaluations, which a hidden page must not start.
    @MainActor private final class PageCounters {
        var wholeReads = 0
        var detailLoads = 0
        var prepares = 0
    }

    private func liveRecords(_ sample: String) throws -> [String: ToolCallRecord] {
        ToolCallRecordsReply.decode(try ToolLiveSamples.reply(sample, .recordedObjects)).calls
    }

    private func liveCall() throws -> AgentToolCall {
        try #require(ToolLiveSamples.messages().flatMap(\.toolCalls).first)
    }

    /// A page for the recorded command, over a display store whose chat is open
    /// unless `chatOnScreen` is false. The command runs, or it `hasEnded` and its
    /// detail can be read. `loadWholeCall` replaces the default, which answers
    /// the call as it was opened; both loaders are counted.
    private func commandPage(
        _ client: ToolDisplayFake, counters: PageCounters = PageCounters(), chatOnScreen: Bool = true,
        hasEnded: Bool = false, loadWholeCall: ToolPageViewController.LoadCall? = nil
    ) async throws -> (ToolPageViewController, ToolDisplayStore) {
        var calls = try ToolLiveSamples.messages().flatMap(\.toolCalls)
        // The chat's entry says that the call runs.
        if !hasEnded { calls[0].phase = .running }
        let selected = try #require(calls.first)
        let store = ToolDisplayStore(client: client, harness: ToolLiveSamples.harness, session: ToolLiveSamples.session)
        store.updateShownCalls(calls, freshDraw: true)
        store.setOnScreen(chatOnScreen)
        store.receive(records: hasEnded ? Self.endedWithDetail : try liveRecords("05-records-running"))
        try #require(hasEnded || store.cache.starts["ck_test"] != nil)
        let whole = loadWholeCall ?? { selected }
        let page = try await makePage(
            selected: selected,
            source: #"<ToolText text={view.output ?? view.detail.output ?? view.start.description ?? "Waiting"} />"#,
            records: store.cache.recordsReply(for: "ck_test"),
            loadWholeCall: { counters.wholeReads += 1; return await whole() },
            loadDetail: { counters.detailLoads += 1; return await store.detail(for: selected) }, display: store,
            onPrepare: { counters.prepares += 1 })
        page.loadViewIfNeeded()
        return (page, store)
    }

    private func shows(_ page: ToolPageViewController, _ text: String) -> Bool {
        texts(in: page.view).contains { $0.contains(text) }
    }

    @Test func recordedTemplatesShowACommandWhileItRunsAndItsFinalOutput() async throws {
        let client = ToolDisplayFake()
        let call = try #require(ToolLiveSamples.messages().flatMap(\.toolCalls).first)
        let pin = try #require(call.schemaPin)
        let key = try #require(call.callKey)
        var cache = ToolDisplayCache()
        try await ToolLiveSamples.enqueue("02-views", for: .displayViews, on: client)
        let views = try await client.toolDisplayViews([pin])
        _ = try cache.mergeViews(views, requested: [pin])
        let view = try #require(cache.views[pin])
        let rowDigest = try #require(view.row)
        let pageDigest = try #require(view.page)
        for (file, digest) in [("12-template-row", rowDigest), ("13-template-page", pageDigest)] {
            try await ToolLiveSamples.enqueue(file, for: .displayTemplate, on: client)
            let bytes = try await client.toolDisplayTemplate(digest)
            let request = try #require(await client.requests.last)
            #expect(request.bytes == (try ToolLiveSamples.data(file + ".request")))
            try cache.insertTemplate(bytes, digest: digest)
        }
        let store = ToolRowSamples.display(cache)
        let row = try #require(store.admittedTemplate(for: rowDigest))
        let page = try #require(store.admittedTemplate(for: pageDigest, profile: .page))
        let preparer = ToolRowPreparer.shared
        let font = RichTextStyleTable.contentSizeCategory
        var previous: ToolRowMeasurement?
        for (recordsFile, outputFile, expected) in [
            ("05-records-running", nil, []),
            ("09-records-ended", "11-detail", ["running 12 tests\ntest a ... ok\ntest result: ok. 12 passed\n"]),
        ] as [(String, String?, [String])] {
            let records = ToolCallRecordsReply(calls: try liveRecords(recordsFile))
            var output: ToolCallDetailReply?
            if let outputFile {
                try await ToolLiveSamples.enqueue(outputFile, for: .sessionToolDetail, on: client)
                output = try await client.toolDetail(key, harness: ToolLiveSamples.harness, session: ToolLiveSamples.session)
                let request = try #require(await client.requests.last)
                #expect(request.bytes == (try ToolLiveSamples.data(outputFile + ".request")))
            }
            let rowInput = try #require(ToolCallTemplateInput.row(for: call, records: records))
            let measured = try #require(await preparer.prepare(template: row, input: rowInput, width: 320, textSize: font))
            if let previous { #expect(previous.fillingSlots(from: measured) != nil) }
            previous = measured
            let input = try #require(ToolCallTemplateInput.page(for: call, wholeCall: call, records: records, detail: output))
            guard case .content(let body) = await preparer.preparePage(template: page, input: input, width: 320, textSize: font)
            else { Issue.record("Missing command page for \(recordsFile)"); continue }
            let controller = ToolPageViewController(call: call, wholeCall: call, records: records, measurement: body,
                context: .init(), contentWidth: 320, display: nil, loadWholeCall: { nil }, loadDetail: { nil },
                prepare: { _, _, _, _, _ in nil }, openShells: nil)
            controller.view.frame = CGRect(x: 0, y: 0, width: 360, height: 600)
            controller.view.layoutIfNeeded()
            // The recorded template also names `view.live`, which is always empty.
            let visible = descendants(RichTextView.self, in: controller.view).map(\.spec.text).filter { !$0.isEmpty }
            #expect(visible == expected, "Wrong output for \(recordsFile)")
        }
    }

    /// A running command's output comes from its shell, so the page reads its
    /// detail only when the call's record says that there is one.
    @Test func anOpenPageReadsTheDetailOnceItsRecordAnnouncesIt() async throws {
        let client = ToolDisplayFake(), counters = PageCounters()
        let (page, store) = try await commandPage(client, counters: counters)
        defer { store.setOnScreen(false) }
        setAppearance(page, visible: true)
        await WatchTestSupport.settle()
        #expect(shows(page, "Run the module tests") && page.detailState == .notRequested)

        store.receive(records: try liveRecords("09-records-ended"))
        try #require(await eventually { counters.wholeReads == 1 })
        await WatchTestSupport.settle()
        #expect(store.cache.starts["ck_test"] == nil)
        #expect(counters.detailLoads == 0 && page.detailState == .notRequested)

        try await ToolLiveSamples.enqueue("11-detail", for: .sessionToolDetail, on: client)
        store.receive(records: Self.endedWithDetail)
        try #require(await eventually { page.detailState == .filled && self.shows(page, "12 passed") })
        let final = ToolCallDetailReply.decode(try ToolLiveSamples.reply("11-detail", .sessionToolDetail), callKey: "ck_test")
        #expect(page.detail == final)
        let read = try #require(await client.requests.last { $0.operation == FedOperation.sessionToolDetail.rawValue })
        #expect(read.bytes == (try ToolLiveSamples.data("11-detail.request")))

        // It never changes, so returning doesn't read it again.
        setAppearance(page, visible: false)
        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        await WatchTestSupport.settle()
        #expect(await client.count(.sessionToolDetail) == 1)
        #expect(page.detail == final && shows(page, "12 passed") && counters.wholeReads == 1)
    }

    /// A computer that records nothing about a call only says in the chat that
    /// it ended. The page then reads the call once, also when that brings no
    /// outcome either.
    @Test(arguments: ["Final output", nil])
    func anOpenPageReadsItsCallWholeOnceTheChatSaysThatItEnded(output: String?) async throws {
        let client = ToolDisplayFake(), counters = PageCounters()
        var ended = try liveCall()
        ended.phase = .answered
        ended.output = output
        let (page, store) = try await commandPage(client, counters: counters, loadWholeCall: { ended })
        defer { store.setOnScreen(false) }
        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        await WatchTestSupport.settle()
        #expect(counters.wholeReads == 0)

        store.updateShownCalls([ended])
        try #require(await eventually { page.wholeCall == ended })
        #expect(output == nil || shows(page, "Final output"))
        // The chat goes on with other calls.
        var other = ended
        for number in 1...3 {
            other.callKey = "ck_other_\(number)"
            store.updateShownCalls([ended, other])
            await WatchTestSupport.settle()
        }
        #expect(counters.wholeReads == 1 && counters.detailLoads == 0)
    }

    private static let endedWithDetail = ["ck_test": ToolCallRecord([
        "detail": true,
        "record": ["description": "Run the module tests", "durationMs": 61_200, "exitCode": 0, "outcome": "success"],
    ])]

    @Test func aHiddenPageLeavesTheOpenChatsRecordsAloneAndCatchesUpOnceOnReturn() async throws {
        let client = ToolDisplayFake()
        let counters = PageCounters()
        let (page, store) = try await commandPage(client, counters: counters)
        defer { store.setOnScreen(false) }
        setAppearance(page, visible: true)
        await WatchTestSupport.settle()
        let prepares = counters.prepares
        let opened = page.records
        setAppearance(page, visible: false)

        // The chat behind the page is still open and keeps the display
        // current: the call ends and has its detail.
        store.receive(records: Self.endedWithDetail)
        try #require(store.cache.detailsAvailable.contains("ck_test"))
        await WatchTestSupport.settle()
        #expect(await client.count(.sessionToolDetail) == 0)
        #expect(counters.wholeReads == 0 && counters.prepares == prepares)
        #expect(page.records == opened && page.detailState == .notRequested)
        #expect(shows(page, "Run the module tests"))

        // Returning takes the record with one exact read and the detail with one read.
        try await ToolLiveSamples.enqueue("11-detail", for: .sessionToolDetail, on: client)
        setAppearance(page, visible: true)
        try #require(await eventually { page.detailState == .filled && self.shows(page, "12 passed") })
        await WatchTestSupport.settle()
        #expect(await client.count(.sessionToolDetail) == 1)
        #expect(counters.wholeReads == 1)
        #expect(page.records == store.cache.recordsReply(for: "ck_test"))

        // With the final detail held, leaving and returning reads nothing.
        setAppearance(page, visible: false)
        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        await WatchTestSupport.settle()
        #expect(await client.count(.sessionToolDetail) == 1)
        #expect(counters.wholeReads == 1)
    }

    /// A loader that ignores cancellation answers after the page hid.
    @Test(arguments: [false, true])
    func aDetailThatAnswersAPageThatLeftIsReadAnew(showsBeforeItAnswers: Bool) async throws {
        let client = ToolDisplayFake(), counters = PageCounters()
        let (page, store) = try await commandPage(client, counters: counters, hasEnded: true)
        defer { store.setOnScreen(false) }
        await client.holdDetail()
        await client.enqueueBody(#"{"result":{"detail":{"output":"Too late"}}}"#, for: .sessionToolDetail)
        setAppearance(page, visible: true)
        try #require(await WatchTestSupport.eventually { await client.detailReadHeld })
        let prepares = counters.prepares

        setAppearance(page, visible: false)
        if showsBeforeItAnswers {
            // One read at a time: the page waits for the one it gave up.
            setAppearance(page, visible: true)
            await WatchTestSupport.settle()
            #expect(counters.detailLoads == 1)
            try await ToolLiveSamples.enqueue("11-detail", for: .sessionToolDetail, on: client)
            await client.releaseDetail()
        } else {
            await client.releaseDetail()
            await WatchTestSupport.settle()
            #expect(page.detail == nil && page.detailState == .waiting && counters.prepares == prepares)
            try await ToolLiveSamples.enqueue("11-detail", for: .sessionToolDetail, on: client)
            setAppearance(page, visible: true)
        }
        defer { setAppearance(page, visible: false) }
        try #require(await eventually { page.detailState == .filled && self.shows(page, "12 passed") })
        await WatchTestSupport.settle()
        #expect(counters.detailLoads == 2 && !shows(page, "Too late"))
    }

    private func selectTab(_ tab: ToolCallPageTab, in sheet: ToolCallDetailViewController) throws {
        let tabs = try #require(descendants(UISegmentedControl.self, in: sheet.view)
            .first { $0.accessibilityIdentifier == "call-page-tabs" })
        tabs.selectedSegmentIndex = tab.rawValue
        tabs.sendActions(for: .valueChanged)
    }

    @Test(arguments: [false, true])
    func anExactReadThatHidingCancelledIsReadOnceMoreForThePage(showsBeforeItUnwinds: Bool) async throws {
        let client = ToolDisplayFake()
        let counters = PageCounters()
        let gate = Gate()
        var finished = try liveCall()
        finished.phase = .answered
        finished.finishedAtMs = 1_793_500_062_200
        finished.output = "Final output of cargo test"
        // A cancelled read answers nil, as the chat's toolPageWholeCall does.
        // Only the first read waits, so a later one answers at once.
        let (page, store) = try await commandPage(client, counters: counters, loadWholeCall: {
            if counters.wholeReads == 1 { await gate.wait() }
            return Task.isCancelled ? nil : finished
        })
        defer { store.setOnScreen(false) }
        setAppearance(page, visible: true)
        await WatchTestSupport.settle()

        // The record lands, and the page asks for the exact call it ended as.
        store.receive(records: try liveRecords("09-records-ended"))
        try #require(await eventually { gate.entered })
        #expect(page.records.calls["ck_test"]?.record != nil)

        setAppearance(page, visible: false)
        if showsBeforeItUnwinds {
            setAppearance(page, visible: true)
            gate.release()
        } else {
            gate.release()
            await WatchTestSupport.settle()
            #expect(counters.wholeReads == 1 && !shows(page, "Final output"))
            setAppearance(page, visible: true)
        }
        defer { setAppearance(page, visible: false) }
        try #require(await eventually { self.shows(page, "Final output of cargo test") })
        await WatchTestSupport.settle()
        #expect(counters.wholeReads == 2)
        #expect(page.wholeCall?.output == finished.output)
    }

    @Test func aDetailReadCancelledBeforeItStartsSendsNothing() async throws {
        let client = ToolDisplayFake()
        let counters = PageCounters()
        let (page, store) = try await commandPage(client, counters: counters, hasEnded: true)
        defer { store.setOnScreen(false) }
        setAppearance(page, visible: true)
        setAppearance(page, visible: false)
        await WatchTestSupport.settle()
        #expect(counters.detailLoads == 0)
        #expect(await client.count(.sessionToolDetail) == 0)

        setAppearance(page, visible: true)
        defer { setAppearance(page, visible: false) }
        try #require(await eventually { counters.detailLoads == 1 })
        await WatchTestSupport.settle()
        #expect(counters.detailLoads == 1)
    }

    @Test func rawAndToolTabsSuspendTheViewPageUntilViewCatchesUpOnce() async throws {
        let client = ToolDisplayFake()
        let counters = PageCounters()
        let (page, store) = try await commandPage(client, counters: counters)
        defer { store.setOnScreen(false) }
        let selected = try liveCall()
        let sheet = ToolCallDetailViewController(call: selected, content: .init(exact: selected, template: page))
        sheet.loadViewIfNeeded()
        setAppearance(sheet, visible: true)
        defer { setAppearance(sheet, visible: false) }
        await WatchTestSupport.settle()
        let prepares = counters.prepares
        let held = page.records

        // Raw covers the page without appearance callbacks. The chat behind
        // it still hears that the call ended and has its detail.
        try selectTab(.raw, in: sheet)
        store.receive(records: Self.endedWithDetail)
        try #require(store.cache.detailsAvailable.contains("ck_test"))
        try selectTab(.tool, in: sheet)
        await WatchTestSupport.settle()
        #expect(counters.detailLoads == 0 && counters.wholeReads == 0 && counters.prepares == prepares)
        #expect(page.records == held && page.detailState == .notRequested)

        // View takes the record with one exact read and the detail with one read.
        try await ToolLiveSamples.enqueue("11-detail", for: .sessionToolDetail, on: client)
        try selectTab(.view, in: sheet)
        try #require(await eventually { page.detailState == .filled && self.shows(page, "12 passed") })
        await WatchTestSupport.settle()
        #expect(counters.detailLoads == 1 && counters.wholeReads == 1)
    }

    @Test func aPageMountedUnderRawReadsNothingUntilViewIsSelected() async throws {
        let client = ToolDisplayFake()
        let counters = PageCounters()
        let (page, store) = try await commandPage(client, counters: counters)
        defer { store.setOnScreen(false) }
        let selected = try liveCall()
        try #require(selected.messageOrdinal != nil)
        let gate = Gate()
        // The sheet reads the call itself, and mounts the page when that ends.
        let sheet = ToolCallDetailViewController(call: selected, prepare: { _, _, _ in
            await gate.wait()
            return .init(exact: selected, template: page)
        })
        sheet.loadViewIfNeeded()
        setAppearance(sheet, visible: true)
        defer { setAppearance(sheet, visible: false) }
        try selectTab(.raw, in: sheet)
        gate.release()
        try #require(await eventually { sheet.templatePage === page })
        store.receive(records: Self.endedWithDetail)
        try #require(store.cache.records["ck_test"] != nil)
        await WatchTestSupport.settle()
        #expect(counters.detailLoads == 0 && counters.wholeReads == 0 && counters.prepares == 0)

        try await ToolLiveSamples.enqueue("11-detail", for: .sessionToolDetail, on: client)
        try selectTab(.view, in: sheet)
        try #require(await eventually { page.detailState == .filled && self.shows(page, "12 passed") })
        await WatchTestSupport.settle()
        #expect(counters.detailLoads == 1 && counters.wholeReads == 1)
    }

    @Test func aSecondViewDidAppearFromACancelledDismissalCountsThePageOnce() async throws {
        let client = ToolDisplayFake()
        let (page, store) = try await commandPage(client, chatOnScreen: false)
        defer { store.setOnScreen(false) }
        let before = store.visibilityRevision
        setAppearance(page, visible: true)
        #expect(store.visibilityRevision == before + 1)
        // A swipe down that springs back appears again without disappearing.
        page.beginAppearanceTransition(false, animated: true)
        page.beginAppearanceTransition(true, animated: true)
        page.endAppearanceTransition()
        #expect(store.visibilityRevision == before + 1)
        setAppearance(page, visible: false)
        // The page was the only reason the display was on screen.
        #expect(store.visibilityRevision == before + 2)
    }

    @Test func openingWithDetailWaitsForTheDelayedRequestThenFillsItsSlot() async throws {
        let fake = ToolDisplayFake()
        try await fake.enqueue("06-detail", for: .sessionToolDetail)
        await fake.holdDetail()
        let selected = call()
        let chat = try makeChat(
            call: selected,
            source: #"""
                <Card appearance="clear">
                <Slot width="fill" needs={view.detail}>
                <ToolText text="Filled detail" />
                </Slot>
                </Card>
                """#,
            client: fake, detailsAvailable: true)
        let recorder = Recorder()
        recorder.install(on: chat)
        let page = try await presentedPage(chat, recorder, selected)
        page.loadViewIfNeeded()
        chat.toolDisplay.updateShownCalls([selected])
        chat.toolDisplay.setOnScreen(true)
        defer { chat.toolDisplay.setOnScreen(false) }
        page.start()

        var held = false
        for _ in 0..<100 {
            held = await fake.detailReadHeld
            if held { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(held)
        #expect(await fake.count(.sessionToolDetail) == 1)
        let waiting = try #require(descendants(ToolSlotView.self, in: page.view).first)
        #expect(waiting.look == .loading)
        await fake.releaseDetail()
        #expect(await eventually { page.detailState == .filled })
        let filled = try #require(descendants(ToolSlotView.self, in: page.view).first)
        #expect(filled.look == .filled)
        #expect(texts(in: page.view).contains("Filled detail"))
    }

    @Test(arguments: ["refused", "missing"])
    func refusedOrMissingDetailShowsTheEmptySlotState(_ answer: String) async throws {
        let fake = ToolDisplayFake()
        if answer == "refused" {
            await fake.enqueueBody(#"{"code":"not_permitted","message":"Not allowed"}"#, for: .sessionToolDetail)
        } else {
            await fake.enqueueBody(#"{"result":{}}"#, for: .sessionToolDetail)
        }
        let selected = call()
        let chat = try makeChat(
            call: selected,
            source: #"""
                <Card appearance="clear">
                <Slot width="fill" needs={view.detail}>
                <ToolText text="Filled detail" />
                </Slot>
                </Card>
                """#,
            client: fake, detailsAvailable: true)
        let recorder = Recorder()
        recorder.install(on: chat)
        let page = try await presentedPage(chat, recorder, selected)
        page.loadViewIfNeeded()
        chat.toolDisplay.updateShownCalls([selected])
        chat.toolDisplay.setOnScreen(true)
        defer { chat.toolDisplay.setOnScreen(false) }
        page.start()
        #expect(await eventually { page.detailState == .empty })
        // The slot is drawn again after the state changes, so wait for that draw
        // rather than reading the slot in the same turn.
        #expect(await eventually {
            descendants(ToolSlotView.self, in: page.view).first?.look == .notKept
        })
        #expect(!texts(in: page.view).contains("Filled detail"))
    }

    @Test(arguments: ["record", "completion"])
    func arrivingRecordOrCompletionReevaluatesAndRelaysOutTheOpenPage(_ field: String) async throws {
        let selected = call()
        let message = "A considerably longer arrived value that wraps onto more lines"
        let page = try await makePage(
            selected: selected,
            source: #"<TextContent text={view.record.message ?? view.completion.message ?? "Waiting"} />"#,
            width: 120)
        page.loadViewIfNeeded()
        let before = page.measurement.height
        var records = ToolCallRecordsReply()
        let json = try #require(ToolCallJSON.encode(["message": message]))
        records.calls["key"] = ToolCallRecord(
            record: field == "record" ? json : nil,
            completion: field == "completion" ? json : nil, hasDetail: false)
        await page.updateRecords(records)
        #expect(page.measurement.height > before)
        #expect(texts(in: page.view).contains(message))
    }

    @MainActor
    private final class CurrentCall {
        var value: AgentToolCall
        init(_ value: AgentToolCall) { self.value = value }
    }

    @Test func runningBashDismissesBeforeOpeningShellsAndEndingReplacesLinkWithOutput() async throws {
        let running = call(name: "bash", phase: .running)
        let ended = call(name: "bash", phase: .answered, output: "Finished output")
        let current = CurrentCall(running)
        var events: [String] = []
        let page = try await makePage(
            selected: running, whole: running,
            source: #"<ToolText text={view.output ?? "Running"} />"#,
            loadWholeCall: { current.value },
            openShells: { events.append("shells") })
        page.loadViewIfNeeded()
        #expect(!page.shellsLink.isHidden)
        let link = try #require(page.shellsLink.attributedTitle(for: .normal))
        #expect(link.string == "Open in Shells")
        #expect(link.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == AgentPagePalette.UIColors.ink)
        #expect(link.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        #expect(link.attribute(.font, at: 0, effectiveRange: nil) as? UIFont == .preferredFont(forTextStyle: .body))
        page.dismissBeforeOpening = { completion in
            events.append("dismiss")
            completion()
        }
        page.shellsLink.sendActions(for: .touchUpInside)
        #expect(events == ["dismiss", "shells"])

        current.value = ended
        var records = ToolCallRecordsReply()
        records.calls["key"] = ToolCallRecord(record: nil, completion: #"{"exitCode":0}"#, hasDetail: false)
        await page.updateRecords(records)
        #expect(page.shellsLink.isHidden)
        #expect(texts(in: page.view).contains("Finished output"))

        let noShells = try await makePage(
            selected: running, whole: running,
            source: #"<ToolText text={view.output ?? "Running"} />"#)
        noShells.loadViewIfNeeded()
        #expect(noShells.shellsLink.isHidden)
    }

    @Test(arguments: [true, false])
    func runningBashResolvesItsShellsLinkFromAnUnknownOffer(_ offered: Bool) async throws {
        let client = ShellsCatalogClient(available: offered ? [FedOperation.shellsList.rawValue] : [])
        let shells = ShellsTabModel(agentID: "agent-alf", client: client)
        let running = call(name: "bash", phase: .running)
        let chat = try makeChat(call: running, source: #"<ToolText text="Running" />"#, client: client)
        chat.toolShellsModel = shells
        var events: [String] = []
        chat.toolShellsAction = { events.append("shells") }
        let recorder = Recorder()
        recorder.install(on: chat)
        let page = try await presentedPage(chat, recorder, running)
        page.loadViewIfNeeded()
        page.dismissBeforeOpening = { completion in events.append("dismiss"); completion() }
        #expect(shells.offer == .unknown)
        #expect(page.shellsLink.isHidden)

        page.start()
        let expected: ShellsTabModel.Offer = offered ? .offered : .notOffered
        try #require(await eventually { shells.offer == expected && page.shellsLink.isHidden == !offered })
        page.shellsLink.sendActions(for: .touchUpInside)
        #expect(events == (offered ? ["dismiss", "shells"] : []))
        #expect(await client.requests.allSatisfy { !$0.hasPrefix("shells.list ") })
    }

    @Test func aVisiblePageKeepsReadingItsDesignAfterItsChatIsCovered() async throws {
        let fake = ToolDisplayFake()
        let selected = call()
        let store = ToolDisplayStore(client: fake, harness: "opencode2", session: "session")
        store.updateShownCalls([selected])
        store.setOnScreen(true)
        store.setPageOnScreen(true)
        store.setOnScreen(false)
        await store.refresh()
        let operations = await fake.requests.map(\.operation)
        #expect(operations.contains(FedOperation.displayViews.rawValue))
        store.setPageOnScreen(false)
    }

    @Test func shellOpenItemUsesTheListedTaskAndDismissesBeforeOpeningIt() async throws {
        let sample = try #require(try ShellsSamples.object("list.json") as? [String: Any])
        let list = try FedManagementClient.decodeReply(
            body: try ShellsSamples.bytes(["result": try #require(sample["reply"])]), method: FedOperation.shellsList.rawValue)
        let listed = try #require(try ShellsWire.decoder().decode(ShellListReply.self, from: list).rows.first { $0.agentID != nil })
        let client = ShellsStubClient(listReplies: [list])
        let shells = ShellsTabModel(agentID: "agent-alf", client: client)
        await shells.checkOffered()

        let selected = call()
        let chat = try makeChat(call: selected, source: """
            Open the <OpenItem id="shell:\(listed.taskId)" label="listed shell" /> for details.
            """)
        chat.toolShellsModel = shells
        var events: [String] = []
        chat.toolShellTaskAction = { taskID in
            events.append(taskID)
            #expect(shells.queueOpeningTask(taskID))
        }
        let recorder = Recorder()
        recorder.install(on: chat)
        let page = try await presentedPage(chat, recorder, selected)
        page.loadViewIfNeeded()
        page.dismissBeforeOpening = { completion in events.append("dismiss"); completion() }
        func textViews() -> [SelectableMarkdownTextView] { descendants(SelectableMarkdownTextView.self, in: page.view) }
        #expect(textViews().count == 1)
        #expect(textViews().allSatisfy { !($0.text ?? "").contains("shell") })

        page.start()
        try #require(await eventually { textViews().first?.text == "Open the listed shell for details." })
        let link = try #require(textViews().first)
        let range = (link.text as NSString).range(of: "listed shell")
        #expect(link.textStorage.attribute(.link, at: range.location, effectiveRange: nil) != nil)
        #expect(link.sizeThatFits(CGSize(width: link.frame.width, height: .greatestFiniteMagnitude)).height <= link.frame.height)
        #expect(textViews().count == 1)
        let open = try #require(link.toolItemPrimaryAction(at: range))
        open()
        #expect(events == ["dismiss", listed.taskId])
        #expect(shells.takePendingTask()?.taskId == listed.taskId)
        #expect(shells.takePendingTask() == nil)
        await shells.loadForToolPage(taskIDs: [listed.taskId])
        #expect(await client.requests == ["shells.list {\"agent_ids\":[\"agent-alf\"],\"include_workers\":false}"])
    }

    @Test(arguments: [CGFloat(280), CGFloat(720)], ["parts", "more-parts"])
    func recordedPagePartsReachNativeViewsAtTheMeasuredHeight(_ width: CGFloat, _ set: String) async throws {
        let request = try EngineFixtures.vector("template-call-page-\(set).json").toolTemplate()
        let template = try fixtureTemplate(String(decoding: request.source, as: UTF8.self), profile: .page).template
        let input = ToolCallTemplateInput(input: request.input, inputTruncatedFields: request.truncatedFields,
                                          view: request.view, nowMs: request.nowMs, zone: request.zone)
        var context = ToolComponentContext()
        context.profile = .page
        context.directory = AgentCreatureDirectory()
        context.directory.update([
            .init(agentID: "agent_a1", name: "Hazel", harness: "claude", session: "session-1", creature: nil),
            .init(agentID: "agent_b2", name: "Rowan", harness: "claude", session: "session-2", creature: nil),
        ])
        guard case .content(let page)? = await ToolRowPreparer.shared.preparePage(
            template: template, input: input, width: width, textSize: RichTextStyleTable.contentSizeCategory) else {
            Issue.record("Recorded tool page fell back to plain text")
            return
        }
        let expected = set == "parts" ? ["State", "Facts", "Output", "Matches", "Hint"]
            : ["FileChanges", "FileLines", "SparseLines", "Picture", "Fold", "Rows", "Parties", "Facts"]
        #expect(page.nodes.map { $0.node["c"]?.string ?? "" } == expected)
        let body = UIView(frame: CGRect(x: 0, y: 0, width: width, height: page.height))
        body.backgroundColor = RichPalette.paper
        var bottom: CGFloat = 0
        for (index, node) in page.nodes.enumerated() {
            let view = ToolTemplateRowView.make(node, context: context, path: [index], interactive: true)
            try #require(view is ToolPageBlockView && view.bounds.size == node.frame.size)
            view.frame = node.frame
            #expect(view.frame.minY >= bottom && view.bounds.height > 0)
            #expect(body.bounds.contains(view.frame))
            bottom = view.frame.maxY
            body.addSubview(view)
        }
        #expect(bottom == page.height)
        body.layoutIfNeeded()
        let words = texts(in: body)
        let visible = set == "parts"
            ? ["Finished", "crates/occipital-module", "slow, network", "Output · 194 lines · Exit 0",
               "A memory", "Showing 1 of 4", "No pictures came back."]
            : ["send.rs", "1  # Held messages", "Moved from src/send_old.rs", "Lines 40–42 of 212",
               "12  fn send(sent: Message)\n⋮\n88  fn hold(sent: Message)", "No picture is available for this call.",
               "Write the release notes", "Done", "Working", "Hazel", "Rowan", "Delivered", "App", "Finder", "com.apple.finder"]
        for part in visible {
            #expect(words.contains(part), "Missing: \(part)")
        }
        let buttons = descendants(UIButton.self, in: body)
        #expect(buttons.map(\.accessibilityLabel) == (set == "parts" ? ["Copy output"] : []))
        if set == "more-parts" {
            let facts = try #require(body.subviews.last)
            #expect(texts(in: facts) == ["App", "Finder", "com.apple.finder", "Flows", "nightly, weekly", "Held", "Yes",
                                         "Size", "2 KiB", "Calls", "3"])
            #expect(descendants(MarkdownProseView.self, in: body).count == 1)
            #expect(descendants(ToolDiffView.self, in: body).count == (width > 600 ? 2 : 1))
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            body.overrideUserInterfaceStyle = style
            body.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: body.bounds).pngData { body.layer.render(in: $0.cgContext) }
            try #require(!image.isEmpty)
            if let folder = try TestRenders.folder("page-parts") {
                try image.write(to: folder.appendingPathComponent("page-\(set)-\(Int(width))-\(style == .light ? "light" : "dark").png"))
            }
        }
    }

    @Test func sourceMarksUseUTF8BoundariesAndNeverInferMeaningHits() throws {
        let fields = try #require(RichJSON.parse(#"""
        {"text":"café: send(sent).await;","n":{"number":"12"},"spans":[
          {"record":{"start":7,"end":11}},{"record":{"start":4,"end":5}},
          {"record":{"start":7,"end":40}},{"record":{"start":11,"end":7}}]}
        """#))
        let hit = try #require(ToolPageSource.hit(fields))
        #expect(hit.number == 12)
        #expect(hit.marks == [NSRange(location: 6, length: 4)])
        let semantic = RichJSON.object((fields.members ?? []) + [("how", .string("meaning"))])
        #expect(ToolPageSource.hit(semantic)?.marks == [])
        let body = ToolPageSource([hit, .init(text: "Next", number: 16)], gaps: true)
        #expect(body.text == "12  café: send(sent).await;\n⋮\n16  Next")
        let mark = try #require(body.marks.first)
        #expect((body.text as NSString).substring(with: mark) == "send")
        let view = ToolPageSourceView(size: .init(width: 120, height: body.height), source: body)
        #expect(view.contentSize.width > view.bounds.width)
        let labels = view.subviews.compactMap { ($0 as? UILabel)?.attributedText }
        let text = try #require(labels.first)
        #expect(text.string == body.text)
        #expect(text.attribute(.backgroundColor, at: mark.location, effectiveRange: nil) != nil)
        #expect(text.attribute(.backgroundColor, at: NSMaxRange(mark), effectiveRange: nil) == nil)
        let lines = ToolPageSource.lines("first\r\n\nthird\n", start: 17)
        #expect(lines.map(\.text) == ["first", "", "third"])
        #expect(lines.map(\.number) == [17, 18, 19])
    }

    @Test func publishedGrepFilesOpenFromTheirHeadsAndNumberedLines() throws {
        let sample = try OpenFileSample("grep-three-files")
        let (body, taps) = try openFileBlock(sample, .matches)
        let buttons = descendants(UIButton.self, in: body)
        #expect(buttons.map(\.accessibilityLabel) == [
            "Open alder.txt, field-notes, 1 line", "Open birch.txt, field-notes, 1 line", "Open cypress.txt, field-notes, 1 line"
        ])
        #expect(descendants(UILabel.self, in: body).filter { $0.text == "Open" }.count == 3)
        for button in buttons { button.sendActions(for: .primaryActionTriggered) }
        let paths = ["alder.txt", "birch.txt", "cypress.txt"].map { "/sample/marsh-survey/field-notes/" + $0 }
        #expect(taps.files.map(\.path) == paths)
        #expect(taps.files.map(\.line) == [1, 1, 1])

        for source in descendants(ToolPageSourceView.self, in: body) {
            source.setNeedsLayout()
            source.layoutIfNeeded()
            let line = try #require(source.accessibilityElements?.first as? UIAccessibilityElement)
            #expect(line.accessibilityLabel == "1, waterline near the footpath")
            #expect(line.accessibilityTraits.contains(.button))
            #expect(line.accessibilityFrameInContainerSpace.width == source.bounds.width)
            #expect(line.accessibilityActivate())
        }
        #expect(taps.files.map(\.path) == paths + paths)
        #expect(taps.files.allSatisfy { $0.foundText == "waterline near the footpath" })

        let (multi, chosen) = try openFileBlock(OpenFileSample("grep"), .matches)
        let head = try #require(descendants(UIButton.self, in: multi).first)
        #expect(head.accessibilityLabel == "Open display.rs, src, 3 lines")
        head.sendActions(for: .primaryActionTriggered)
        let source = try #require(descendants(ToolPageSourceView.self, in: multi).first)
        let third = try #require(source.accessibilityElements?.last as? UIAccessibilityElement)
        #expect(third.accessibilityActivate())
        #expect(chosen.files.map(\.line) == [1, 3])
        #expect(chosen.files.map(\.foundText) == ["fn publish() {}", "fn retire() {}"])
    }

    @Test func fileRowsRespectComputerIdentityAndKeepTheNativePath() throws {
        let outside = try OpenFileSample("read-outside-project")
        let (body, opened) = try openFileBlock(outside, .rows)
        let button = try #require(descendants(UIButton.self, in: body).first)
        button.sendActions(for: .primaryActionTriggered)
        #expect(opened.files.map(\.path) == ["/sample/shared/field note # %:copy.txt"])
        #expect(opened.files.first?.line == nil)
        #expect(opened.files.first?.foundText == nil)

        let (outline, symbols) = try openFileBlock(OpenFileSample("outline"), .rows)
        for row in descendants(UIButton.self, in: outline) { row.sendActions(for: .primaryActionTriggered) }
        #expect(symbols.files.map(\.path) == Array(repeating: "/sample/marsh-survey/src/display.rs", count: 3))
        #expect(symbols.files.map(\.line) == [1, 2, 3])
        #expect(symbols.files.allSatisfy { $0.foundText == nil })

        let cases: [(OpenFileSample, ToolPageBlock.Kind, String)] = [
            (try OpenFileSample("read"), .rows, OpenFileSample.machine),
            (try OpenFileSample("grep-three-files"), .matches, "different-computer")
        ]
        for (sample, kind, machine) in cases {
            let (plain, taps) = try openFileBlock(sample, kind, machine: machine)
            #expect(descendants(UIButton.self, in: plain).isEmpty)
            #expect(!texts(in: plain).contains("Open"))
            #expect(descendants(ToolPageSourceView.self, in: plain).allSatisfy { $0.accessibilityElements == nil })
            #expect(taps.files.isEmpty)
        }
    }

    @Test func filePathUsesDetailBeforeRecordAndNeverLeavesItsRoot() throws {
        let sample = try OpenFileSample("grep")
        let details = ToolCallDetailReply(callKey: "sample", detail: #"{"root":"C:\\work\\marsh"}"#)
        let scope = try #require(sample.scope(detail: details))
        #expect(scope.file(id: #"file:src\io.rs"#)?.path == #"C:\work\marsh\src\io.rs"#)
        #expect(scope.file(id: "file:src/sub/../io.rs")?.path == #"C:\work\marsh\src\io.rs"#)
        #expect(scope.file(id: #"file:src\..\..\elsewhere.rs"#) == nil)
        #expect(scope.file(id: #"file:.. \elsewhere.rs"#) == nil)
        #expect(scope.file(id: #"file:\\server\share\src.rs"#) == nil)
        #expect(scope.file(id: "file:C:drive-relative.txt") == nil)
        let wrong = ToolCallDetailReply(callKey: "sample", detail: #"{"root_computer":"different-computer"}"#)
        #expect(sample.scope(detail: wrong) == nil)
        let late = ToolCallDetailReply(callKey: "another-call", detail: wrong.detail)
        #expect(sample.scope(detail: late)?.file(id: "file:src/io.rs")?.path == "/sample/marsh-survey/src/io.rs")
        #expect(sample.scope()?.file(id: "file:../outside.rs") == nil)
        #expect(sample.scope()?.file(id: #"file:\literal.txt"#)?.path == #"/sample/marsh-survey/\literal.txt"#)
        let combining = "\u{301}name.txt"
        let raw = sample.scope()?.file(id: "file:" + combining)?.path
        #expect(raw.map { Array($0.utf8) } == Array(("/sample/marsh-survey/" + combining).utf8))
    }

    @Test func foundLineEvidenceIsOnlyForWholeLines() throws {
        let sample = try OpenFileSample("grep")
        let view = try #require(RichJSON.parse(#"""
        {"show":"view","view":{"parts":[{"kind":"matches","files":[{"path":"src/display.rs","lines":[
          {"number":1,"text":"…cut on the left","cut":true},
          {"number":2,"text":"ends with an actual ellipsis…"},
          {"number":3}]}]}]}}
        """#).flatMap(CallView.init(shown:)))
        for tool in ["grep", "search"] {
            let plan = try #require(view.blocks(width: 350, page: ToolPageLayout(fileScope: sample.scope(tool: tool)),
                                                open: []).first?.block)
            let sources = plan.elements.compactMap { placement -> ToolPageSource? in
                if case let .source(source) = placement.element { return source }
                return nil
            }
            let hits = try #require(sources.first).hits
            #expect(hits.map { $0.file?.line } == [1, 2, 3])
            #expect(hits.map { $0.file?.foundText } == [nil, tool == "grep" ? "ends with an actual ellipsis…" : nil, nil])
            #expect(hits[0].file?.path == "/sample/marsh-survey/src/display.rs")
        }
        let fields = try #require(RichJSON.parse(#"{"n":22,"text":"cut at the end…","cut":true}"#))
        let hit = try #require(ToolPageSource.hit(fields))
        #expect(!hit.comparable)
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func openFileHeadsAndLinesFitTheLargestTextSize(_ style: UIUserInterfaceStyle) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 740)
        let category = UIContentSizeCategory.accessibilityExtraExtraExtraLarge
        window.traitOverrides.preferredContentSizeCategory = category
        window.overrideUserInterfaceStyle = style
        let previous = scene.keyWindow
        defer { window.isHidden = true; previous?.makeKey() }
        let host = UIViewController()
        try await AppearanceProbe().show(host, in: window)
        #expect(host.traitCollection.preferredContentSizeCategory == category)
        host.view.backgroundColor = RichPalette.paper
        let (body, _) = try openFileBlock(OpenFileSample("grep-three-files"), .matches, width: 353, category: category)
        body.frame.origin = CGPoint(x: 20, y: 100)
        host.view.addSubview(body)
        window.layoutIfNeeded()
        let truncations = UIKitComparison.truncations(in: window)
        #expect(truncations.isEmpty, "\(truncations.map(\.description))")
        if let folder = try TestRenders.folder("open-a-file") {
            let capture = try UIKitComparison.capture(window)
            let name = style == .light ? "matches-light" : "matches-dark"
            try capture.png.write(to: folder.appendingPathComponent("\(name).png"))
            try capture.writeAccessibility(to: folder, named: name)
        }
    }

    private struct OpenFileSample {
        static let machine = "0123456789abcdef0123456789abcdef"
        let sample: RichJSON
        let recordJSON: String?
        let detailJSON: String?

        init(_ file: String) throws {
            let url = TestFolders.fixtures.appendingPathComponent("file-pages-pretag/\(file).json")
            let text = try String(contentsOf: url, encoding: .utf8)
            sample = try #require(RichJSON.parse(text))
            let fields = try #require(ToolCallJSON.decode(text) as? [String: Any])
            recordJSON = fields["record"].flatMap(ToolCallJSON.encode)
            detailJSON = fields["detail"].flatMap(ToolCallJSON.encode)
        }

        func scope(machine: String = OpenFileSample.machine, detail: ToolCallDetailReply? = nil, tool: String? = nil) -> ToolPageFileScope? {
            let records = ToolCallRecordsReply(calls: ["sample": ToolCallRecord(record: recordJSON,
                completion: nil, hasDetail: detailJSON != nil)])
            let detail = detail ?? ToolCallDetailReply(callKey: "sample", detail: detailJSON)
            return ToolPageFileScope(callKey: "sample", tool: tool ?? sample["tool"]?.string ?? "",
                                     records: records, detail: detail, machineID: machine)
        }

        func node(_ kind: ToolPageBlock.Kind) throws -> RichJSON {
            let component = try #require(sample["page"]?.array?.first { $0["component"]?.string == kind.rawValue })
            let props = try #require(component["props"])
            return .object([("c", .string(kind.rawValue)), ("p", Self.templateValue(props))])
        }

        // The samples record the evaluated page. In the native tree, objects
        // in a component's list are boxed as template records.
        private static func templateValue(_ value: RichJSON) -> RichJSON {
            if let array = value.array {
                return .array(array.map { $0.members == nil ? templateValue($0) : .object([("record", templateValue($0))]) })
            }
            if let fields = value.members { return .object(fields.map { ($0.key, templateValue($0.value)) }) }
            return value
        }
    }

    private final class OpenFileTaps { var files: [ToolPageFile] = [] }

    private func openFileBlock(_ sample: OpenFileSample, _ kind: ToolPageBlock.Kind, machine: String = OpenFileSample.machine,
                               width: CGFloat = 350, category: UIContentSizeCategory = .large) throws -> (UIView, OpenFileTaps) {
        let page = ToolPageLayout(category: category, fileScope: sample.scope(machine: machine))
        let block = ToolPageBlock.measure(kind, node: try sample.node(kind), path: "/0", width: width, page: page)
        let taps = OpenFileTaps()
        var context = ToolComponentContext()
        context.openFile = { file, _ in taps.files.append(file) }
        return (ToolPageBlockView(box: CGSize(width: width, height: block.height), block: block, context: context), taps)
    }

    @Test func outputCopyNamesEveryGapAndKeepsErrorTextSeparate() throws {
        let node = try #require(RichJSON.parse(#"""
        {"c":"Output","p":{"lines":12,"exitCode":1,"streams":[
            {"record":{"name":"out","start":"first","end":"last\n","omittedLines":9,"omittedBytes":33}},
            {"record":{"name":"err","start":"warning\n"}}]},"k":[]}
        """#))
        let plan = ToolPageBlock.measure(.output, node: node, path: "/0", width: 310, page: .init())
        var context = ToolComponentContext()
        context.profile = .page
        var copied: [String] = []
        context.copyText = { copied.append($0) }
        let view = ToolPageBlockView(box: .init(width: 310, height: plan.height), block: plan, context: context)
        let sources = descendants(ToolPageSourceView.self, in: view)
        try #require(sources.count == 3)
        let labels = descendants(RichTextView.self, in: view).map(\.spec.text)
        #expect(labels == ["Output · 12 lines · Exit 1", "9 lines · 33 bytes omitted", "Error output"])
        #expect(sources[0].backgroundColor != sources[2].backgroundColor)
        let copy = try #require(descendants(UIButton.self, in: view).first)
        copy.sendActions(for: .primaryActionTriggered)
        #expect(copied == ["first\n[… 9 lines · 33 bytes omitted …]\nlast\nError output\nwarning\n"])
    }

    @Test(arguments: [CGFloat(280), CGFloat(720)])
    func changeColumnsFitThePageAndKeepContextAligned(_ width: CGFloat) throws {
        let node = try #require(RichJSON.parse(#"""
        {"c":"FileChanges","p":{"files":[{"record":{"path":"src/file.swift","hunks":[{"record":{
           "oldStart":10,"newStart":9,"lines":[{"record":{"kind":"delete","text":"old"}},
           {"record":{"kind":"add","text":"one"}},{"record":{"kind":"add","text":"two"}},
           {"record":{"kind":"context","text":"same"}}]}}]}}]},"k":[]}
        """#))
        let plan = ToolPageBlock.measure(.fileChanges, node: node, path: "/0", width: width, page: .init())
        let view = ToolPageBlockView(box: .init(width: width, height: plan.height), block: plan, context: .init())
        let columns = descendants(ToolDiffView.self, in: view)
        try #require(columns.count == (width > 600 ? 2 : 1))
        #expect(columns.allSatisfy { $0.frame.maxY == plan.height && view.bounds.contains($0.frame) })
        #expect(texts(in: view).contains("+2  −1"))
        let context = descendants(UILabel.self, in: view).filter { $0.text == "same" }
        #expect(context.count == columns.count)
        #expect(Set(context.map { $0.convert(.zero, to: view).y }).count == 1)
    }

    @Test(arguments: [CGFloat(280), CGFloat(720)])
    func pageFactsAndStateUseSharedWordingWithoutDuplicatingTheTitle(_ width: CGFloat) async throws {
        let tree = try #require(RichJSON.parse(#"""
        {"m":"root","k":[
            {"c":"Facts","p":{},"k":[{"c":"Fact","p":{"label":"Description","value":" Folder\n"},"k":[]},
                {"c":"Fact","p":{"label":"Missing","value":null},"k":[]}]},
            {"c":"State","p":{"text":"Delivered","kind":"ended","delivery":true},"k":[]},
            {"c":"Facts","p":{},"k":[{"c":"Fact","p":{"label":"Folder","value":"one"},"k":[]},
                {"c":"Fact","p":{"label":"Name","value":"Folder","detail":"src"},"k":[]},
                {"c":"Fact","p":{"label":"Shared","value":true},"k":[]},
                {"c":"Fact","p":{"label":"Ready","value":false},"k":[]},
                {"c":"Fact","p":{"label":"Tags","value":["blue","green"]},"k":[]},
                {"c":"Fact","p":{"label":"Count","value":{"number":"0"}},"k":[]}]},
            {"c":"Hint","p":{"text":"No files changed."},"k":[]}]}
        """#))
        let page = ToolPageLayout(title: "Folder")
        let measurement = try #require(await ToolRowPreparer.shared.remeasurePage(tree, width: width, textSize: "large", page: page))
        try #require(measurement.nodes.count == 3)
        #expect(measurement.nodes[0].frame.minY == 0)
        #expect(measurement.nodes[2].frame.maxY == measurement.height)
        var context = ToolComponentContext()
        context.profile = .page
        var spoken: [String] = []
        for node in measurement.nodes {
            let view = ToolTemplateRowView.make(node, context: context, path: [], interactive: true)
            #expect(view.bounds.size == node.frame.size)
            for child in view.subviews { #expect(view.bounds.contains(child.frame)) }
            spoken += descendants(RichTextView.self, in: view).compactMap(\.accessibilityLabel)
        }
        #expect(spoken == ["Delivered", "Folder", "one", "Name", "Folder", "src", "Shared", "Yes", "Ready", "No",
                           "Tags", "blue, green", "Count", "0", "No files changed."])
    }

    @Test func aFactRepeatingTheTitleUsesTheFormattedValueAndKeepsItsDetailAtLargeText() throws {
        let node = try #require(RichJSON.parse(#"""
            {"c":"Facts","k":[{"c":"Fact","p":{"label":"Shared","value":true}},
                {"c":"Fact","p":{"label":"Yes","value":false,"detail":"A code that needs a second line"}}]}
            """#))
        let plan = ToolPageBlock.measure(.facts, node: node, path: "/0", width: 145,
                                         page: .init(category: .accessibilityExtraLarge, title: "Yes"))
        let view = ToolPageBlockView(box: .init(width: 145, height: plan.height), block: plan, context: .init())
        let lines = descendants(RichTextView.self, in: view)
        try #require(lines.map(\.spec.text) == ["Yes", "No", "A code that needs a second line"])
        #expect(lines.allSatisfy { $0.frame.minX == 0 && view.bounds.contains($0.frame) })
        #expect(lines[1].frame.minY >= lines[0].frame.maxY)
        #expect(lines[2].frame.minY >= lines[1].frame.maxY)
    }

    @Test func pageRowsKeepTheWordsWhenATargetIsUnavailable() throws {
        let node = try #require(RichJSON.parse(#"""
        {"c":"Rows","p":{"rows":[{"record":{"label":"Short","state":{"record":{"kind":"future","text":"Ready"}},"open":"wi_one"}},
            {"record":{"label":"A long title that does not fit beside the result on a small screen","detail":"The second line","open":"unknown:two",
             "state":{"record":{"kind":"accepted","text":"Accepted"}}}}]},"k":[]}
        """#))
        let plan = ToolPageBlock.measure(.rows, node: node, path: "/0", width: 220, page: .init())
        var context = ToolComponentContext()
        context.profile = .page
        var opened: [String] = []
        context.workItemAction = { id in { opened.append(id) } }
        let view = ToolPageBlockView(box: CGSize(width: 220, height: plan.height), block: plan, context: context)
        let buttons = descendants(UIButton.self, in: view)
        try #require(buttons.count == 1)
        buttons[0].sendActions(for: .primaryActionTriggered)
        #expect(opened == ["wi_one"])
        let labels = descendants(RichTextView.self, in: view)
        try #require(labels.count == 5)
        #expect(labels[0].frame.maxX <= labels[1].frame.minX)
        #expect(labels[4].frame.minY >= labels[3].frame.maxY)
        #expect(labels[3].accessibilityLabel == "The second line" && !labels[3].accessibilityElementsHidden)
        #expect(descendants(UIImageView.self, in: view).count == 1)
        #expect(labels[4].frame.maxY == plan.height)
    }

    @Test func aPageFoldShowsAllOnlyWhenThePreviewLeavesSomethingOut() throws {
        for count in [7, 8, 9] {
            let words = (1...count).map { "Line \($0)" }.joined(separator: "\n")
            var plan = ToolPageBlock.Plan(width: 320)
            plan.fold(words, markdown: false, path: "/0", page: .init())
            let buttons = plan.parts.filter { if case .showAll = $0.element { true } else { false } }
            #expect(buttons.count == (count > 8 ? 1 : 0))
        }
    }

    @Test func aLongPageFoldOpensInPlaceWithoutReadingTheCallAgain() async throws {
        var selected = call()
        let words = (1...30).map { "Line \($0)" }.joined(separator: "\n")
        selected.argumentsJSON = try #require(ToolCallJSON.encode(["words": words]))
        var reads = 0
        let page = try await makePage(selected: selected, source: #"<Fold text={input.words} />"#,
                                      loadWholeCall: { reads += 1; return nil })
        page.loadViewIfNeeded()
        let initialHeight = page.measurement.height
        let title = try #require(descendants(UIButton.self, in: page.view).first { $0.currentTitle == "Show all" })
        title.sendActions(for: .primaryActionTriggered)
        try #require(await eventually { page.measurement.height > initialHeight })
        let body = try #require(descendants(RichTextView.self, in: page.view).first)
        #expect(body.spec.text == words && !body.measurement.isTruncated)
        let less = try #require(descendants(UIButton.self, in: page.view).first { $0.currentTitle == "Show less" })
        less.sendActions(for: .primaryActionTriggered)
        #expect(await eventually { page.measurement.height == initialHeight })
        #expect(reads == 0)
    }

    @Test func aMissingShellDoesNotLeaveAnEmptyParagraph() async throws {
        let page = try await makePage(selected: call(), source: #"""
            Shell details

            <OpenItem id="shell:missing" label="Missing shell" />
            """#)
        page.loadViewIfNeeded()
        let paragraphs = descendants(SelectableMarkdownTextView.self, in: page.view)
        #expect(paragraphs.map(\.text) == ["Shell details"])
        #expect(descendants(ToolOpenItemView.self, in: page.view).isEmpty)
        #expect(page.measurement.nodes.count == 1)
    }

    @Test func shellNoticeOpensTheListedTaskWithoutVisitingAgentDetails() async throws {
        let (list, taskID) = try listedShellFixture()
        let client = ShellsCatalogClient(available: [FedOperation.shellsList.rawValue], listReplies: [list])
        let shells = ShellsTabModel(agentID: "agent-alf", client: client)
        let chat = try makeChat(call: call(), source: nil, client: client)
        chat.toolShellsModel = shells
        var events: [String] = []
        chat.toolShellTaskAction = { taskID in
            events.append(taskID)
            #expect(shells.queueOpeningTask(taskID))
        }

        #expect(shells.offer == .unknown)
        let page = try await openShellNotice(taskID: taskID, on: chat)
        page.dismissBeforeOpening = { completion in events.append("dismiss"); completion() }
        #expect(descendants(ToolOpenItemView.self, in: page.view).isEmpty)
        #expect(page.measurement.height == 0)

        page.start()
        try #require(await eventually { !descendants(ToolOpenItemView.self, in: page.view).isEmpty })
        let item = try #require(descendants(ToolOpenItemView.self, in: page.view).first)
        #expect(item.shellTaskID == taskID)
        #expect(page.measurement.height > 0)
        try #require(item.button).sendActions(for: .touchUpInside)
        #expect(events == ["dismiss", taskID])
        #expect(shells.takePendingTask()?.taskId == taskID)
    }

    @Test func shellNoticeRefreshesTheHeldSnapshotOnlyWhenTheTabIsNotFollowing() async throws {
        let (list, taskID) = try listedShellFixture()
        let snapshot = Data(#"{"rows":[]}"#.utf8)
        let client = ShellsStubClient(listReplies: [snapshot, list])
        let betweenPolls = Gate()
        let shells = ShellsTabModel(agentID: "agent-alf", client: client, sleep: { _ in await betweenPolls.wait() })
        let following = Task { await shells.follow() }
        defer { following.cancel(); betweenPolls.release() }
        try #require(await eventually { betweenPolls.entered })
        #expect(shells.offer == .offered)
        #expect(shells.state.hasList)
        #expect(shells.state.rows[taskID] == nil)
        #expect(!shells.watchOpen)

        await shells.loadForToolPage(taskIDs: [taskID])
        #expect(await client.requests.filter { $0.hasPrefix("shells.list ") }.count == 1)
        following.cancel()
        betweenPolls.release()
        await following.value

        let chat = try makeChat(call: call(), source: nil, client: client)
        chat.toolShellsModel = shells
        chat.toolShellTaskAction = { #expect(shells.queueOpeningTask($0)) }
        let page = try await openShellNotice(taskID: taskID, on: chat)
        #expect(descendants(ToolOpenItemView.self, in: page.view).isEmpty)

        page.start()
        try #require(await eventually { descendants(ToolOpenItemView.self, in: page.view).first?.button != nil })
        #expect(await client.requests.filter { $0.hasPrefix("shells.list ") }.count == 2)
    }

    private func listedShellFixture() throws -> (list: Data, taskID: String) {
        let sample = try #require(try ShellsSamples.object("list.json") as? [String: Any])
        let list = try FedManagementClient.decodeReply(
            body: try ShellsSamples.bytes(["result": try #require(sample["reply"])]), method: FedOperation.shellsList.rawValue)
        let row = try #require(try ShellsWire.decoder().decode(ShellListReply.self, from: list).rows.first { $0.agentID != nil })
        return (list, row.taskId)
    }

    private func openShellNotice(taskID: String, on chat: AlfonChatViewController) async throws -> ToolPageViewController {
        let record = NoticeRecord(sender: "aft", view: "nv1:aft:bash_finished:1", key: nil, data: ["task_id": .string(taskID)])
        var source = NoticeCardSource(record: record, templates: nil)
        source.page = try fixtureTemplate(#"""
            <Card appearance="clear">
            <OpenItem id={"shell:" + input.task_id} label="Shell output" />
            </Card>
            """#).template
        let recorder = Recorder()
        recorder.install(on: chat)
        chat.selectNoticeCard(source)
        await chat.toolPageOpenTask?.value
        guard case .page(let page)? = recorder.presentations.first else { throw ToolPageTestError.noContent }
        page.loadViewIfNeeded()
        return page
    }
}

extension ToolPageTests {
    private static let longFileName = "inventoryConversationDeliveryConfiguration.swift"

    @Test(arguments: ["edit", "bash"])
    func readerHeaderCapsTextAndHeightAtTheLargestStandardSize(_ tool: String) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let fileTitle: ToolPageFileTitle? = tool == "edit"
            ? .init(name: Self.longFileName, folder: "/Users/Shared/Engineering/Projects/Configuration") : nil
        let fullTitle = fileTitle?.name ?? tool

        @MainActor func measure(_ category: UIContentSizeCategory) async throws -> (fonts: [CGFloat], height: CGFloat) {
            let window = UIWindow(windowScene: scene)
            window.traitOverrides.preferredContentSizeCategory = category
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 740)
            let host = UIViewController()
            let previous = scene.keyWindow
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(host, in: window)
            let bar = ToolReaderBar.install(in: host.view, title: tool, fileTitle: fileTitle) {}
            window.layoutIfNeeded()
            host.view.layoutIfNeeded()

            #expect(host.traitCollection.preferredContentSizeCategory == category)
            let labels = descendants(UILabel.self, in: bar)
            let heading = try #require(labels.first { $0.accessibilityTraits.contains(.header) })
            let done = try #require(bar.arrangedSubviews.last as? UIButton)
            let buttonLabel = try #require(done.titleLabel)
            var fonts = [heading.font.pointSize, buttonLabel.font.pointSize]
            #expect((heading.accessibilityLabel ?? heading.text) == fullTitle)
            if let folder = fileTitle?.folder {
                let subtitle = try #require(labels.first { $0.text == folder })
                #expect((subtitle.accessibilityLabel ?? subtitle.text) == folder)
                fonts.append(subtitle.font.pointSize)
            }
            if category.isAccessibilityCategory {
                #expect(heading.showsLargeContentViewer && heading.largeContentTitle == fullTitle)
                #expect(done.showsLargeContentViewer && done.largeContentTitle == "Done")
                #expect(bar.interactions.contains { $0 is UILargeContentViewerInteraction })
                let point = heading.convert(CGPoint(x: heading.bounds.midX, y: heading.bounds.midY), to: bar)
                #expect(bar.hitTest(point, with: nil) === heading)
            }
            let fitted = bar.systemLayoutSizeFitting(CGSize(width: bar.bounds.width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            #expect(abs(fitted.height - bar.bounds.height) < 1)
            return (fonts, fitted.height)
        }

        let standard = try await measure(.large)
        let capped = try await measure(.extraExtraExtraLarge)
        let largest = try await measure(.accessibilityExtraExtraExtraLarge)
        #expect(zip(standard.fonts, capped.fonts).allSatisfy { $0.0 < $0.1 })
        #expect(largest.fonts == capped.fonts)
        #expect(abs(largest.height - capped.height) < 1)
    }

    @Test(arguments: ["edit", "write", "patch", "bash"])
    func fileTitleAndDoneFitAboveThePageInEachAppearance(_ tool: String) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let engine = OccipitalEngine.isolatedForTesting()
        let preparer = ToolRowPreparer(engine: engine, budget: .seconds(2), textMetrics: OccipitalEngine.toolTextMetrics)
        let width: CGFloat = 353
        for (size, category) in [("default", UIContentSizeCategory.large), ("largest", .accessibilityExtraExtraExtraLarge)] {
            let (selected, measured, title, folder) = try await fileTitlePreview(tool, width: width, category: category,
                                                                                preparer: preparer)
            for (color, appearance) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
                let page = ToolPageViewController(call: selected, wholeCall: selected, records: .init(), measurement: measured,
                    context: .init(), contentWidth: width, display: nil,
                    loadWholeCall: { nil }, loadDetail: { nil }, prepare: { _, _, _, _, _ in nil }, openShells: nil)
                let window = UIWindow(windowScene: scene)
                window.overrideUserInterfaceStyle = appearance
                window.traitOverrides.preferredContentSizeCategory = category
                window.frame = CGRect(x: 0, y: 0, width: width + 40, height: 740)
                let previous = scene.keyWindow
                defer { window.isHidden = true; previous?.makeKey() }
                try await AppearanceProbe().show(page, in: window)
                page.view.layoutIfNeeded()

                #expect(page.view.traitCollection.userInterfaceStyle == appearance)
                #expect(page.view.traitCollection.preferredContentSizeCategory == category)
                #expect(page.title == title)
                let bar = try #require(descendants(ToolReaderBar.self, in: page.view).first)
                try expectFileTitleBar(bar, title: title, folder: folder, category: category)
                let scroll = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
                #expect(abs(scroll.frame.minY - bar.frame.maxY - 14) < 1)
                if let output = try TestRenders.folder("phone") {
                    let image = try pageImage(page)
                    try #require(image.pngData()).write(to: output.appendingPathComponent("\(tool)-\(size)-\(color).png"))
                }
            }
        }
    }

    @Test func fallbackDetailSheetUsesTheSameProjectedTitle() throws {
        var call = call(name: "write")
        call.input = #"{"path":"drafts/Outline.md"}"#
        call.argumentsJSON = #"{"path":"drafts/Outline.md"}"#
        let sheet = ToolCallDetailViewController(call: call)
        sheet.loadViewIfNeeded()
        #expect(sheet.title == "Outline.md")
        let tabs = try #require(descendants(UISegmentedControl.self, in: sheet.view).first)
        tabs.selectedSegmentIndex = ToolCallPageTab.view.rawValue
        tabs.sendActions(for: .valueChanged)
        #expect(descendants(UITextView.self, in: sheet.view).map(\.text)
            .contains { $0?.contains("drafts/Outline.md") == true })

        call.inputTruncatedFields = ["path"]
        let truncated = ToolCallDetailViewController(call: call)
        truncated.loadViewIfNeeded()
        #expect(truncated.title == "write")
    }

    private func fileTitlePreview(
        _ tool: String, width: CGFloat, category: UIContentSizeCategory, preparer: ToolRowPreparer
    ) async throws -> (AgentToolCall, ToolRowMeasurement, String, String?) {
        var selected: AgentToolCall
        let template: ToolRowTemplate
        let input: ToolCallTemplateInput
        let title: String
        let folder: String?
        if tool == "patch" || tool == "write" {
            let fixture = tool == "patch" ? "patch-page-two-files" : "write-page-code"
            let request = try EngineFixtures.vector("template-\(fixture).json").toolTemplate()
            template = ToolRowTemplate(digest: fixture, source: request.source, dialect: request.executionDialect)
            selected = call(name: tool)
            let arguments: String
            let view: String
            if tool == "patch" {
                arguments = try #require(ToolCallJSON.encode(["patchText": """
                    *** Begin Patch
                    *** Update File: src/send.rs
                    @@
                    -send(sent);
                    +send(sent).await;
                    *** Update File: src/docs/sending.md
                    @@
                     Sending waits.
                    +Held messages retry.
                    *** End Patch
                    """]))
                var body = try #require(ToolCallJSON.decode(request.view) as? [String: Any])
                var diffs = try #require(body["detail"] as? [String: Any])
                diffs["second"] = ["path": "src/docs/sending.md", "hunks": [["oldStart": 3, "newStart": 3, "lines": [
                    ["kind": "context", "text": "Sending waits."],
                    ["kind": "add", "text": "Held messages retry."],
                ]]]]
                body["detail"] = diffs
                view = try #require(ToolCallJSON.encode(body))
                title = "2 files"
            } else {
                arguments = request.input
                view = request.view
                title = "send.rs"
            }
            folder = "src"
            selected.input = arguments
            selected.argumentsJSON = arguments
            input = ToolCallTemplateInput(input: arguments, inputTruncatedFields: request.truncatedFields,
                view: view, nowMs: request.nowMs, zone: request.zone)
        } else {
            let provider: CapturedProvider = tool == "edit" ? .edit : .bash
            let (example, records, detail) = try providerCall(provider)
            selected = example
            let captured = try pageFixture(provider)
            if provider == .edit {
                title = Self.longFileName
                let directory = "/Users/Shared/Engineering/Projects/ConversationDelivery/Implementation/Configuration"
                folder = directory
                let original = try #require(selected.input)
                let arguments = original.replacingOccurrences(of: "src/a.swift", with: "\(directory)/\(title)")
                selected.input = arguments
                selected.argumentsJSON = arguments
                // Preview an edit template that leaves the file name and folder to the page bar.
                let source = String(decoding: captured.source, as: UTF8.self)
                    .replacingOccurrences(of: #"<ToolText size="large" text={FileName(input.path)} />"#, with: "")
                    .replacingOccurrences(of: #"<ToolText tone="muted" text={Folder(input.path)} />"#, with: "")
                template = try fixtureTemplate(source).template
            } else {
                title = "bash"
                folder = nil
                template = captured
            }
            input = try #require(ToolCallTemplateInput.page(for: selected, wholeCall: selected, records: records, detail: detail))
        }
        guard case .content(let measured)? = await preparer.preparePage(template: template, input: input,
            width: width, textSize: RichTextStyleTable.contentSizeCategory, page: .init(category: category)) else {
            Issue.record("Could not prepare the \(tool) preview")
            throw ToolPageTestError.noContent
        }
        return (selected, measured, title, folder)
    }

    private func expectFileTitleBar(_ bar: ToolReaderBar, title: String, folder: String?,
                                    category: UIContentSizeCategory) throws {
        let heading = try #require(descendants(UILabel.self, in: bar).first { $0.accessibilityTraits.contains(.header) })
        let done = try #require(bar.arrangedSubviews.last as? UIButton)
        #expect((heading.accessibilityLabel ?? heading.text) == title)
        if title == Self.longFileName {
            let shortened = try #require(heading.text)
            #expect(shortened.hasPrefix("i") && shortened.hasSuffix(".swift") && shortened.contains("…"))
        } else {
            #expect(heading.text == title)
        }
        #expect(done.configuration?.title == "Done")
        #expect((heading.font.pointSize > 22) == category.isAccessibilityCategory)
        let labels = descendants(UILabel.self, in: bar.arrangedSubviews[0])
        let titleFrame = heading.convert(heading.bounds, to: bar)
        #expect(titleFrame.maxX <= done.frame.minX - 11)
        #expect(bar.bounds.contains(titleFrame) && bar.bounds.contains(done.frame))
        if let folder {
            let subtitle = try #require(labels.first { $0.text == folder })
            let subtitleFrame = subtitle.convert(subtitle.bounds, to: bar)
            #expect(heading.numberOfLines == 1 && heading.lineBreakMode == .byTruncatingMiddle)
            #expect(subtitle.numberOfLines == 1 && subtitle.lineBreakMode == .byTruncatingMiddle)
            #expect((subtitle.font.pointSize > 16) == category.isAccessibilityCategory)
            #expect(subtitleFrame.minY >= titleFrame.maxY)
            #expect(subtitleFrame.maxX <= done.frame.minX - 11)
            #expect(bar.bounds.contains(subtitleFrame))
        } else {
            #expect(bar.arrangedSubviews.first === heading)
            #expect(heading.numberOfLines == 0)
        }
        let fitted = bar.systemLayoutSizeFitting(CGSize(width: bar.bounds.width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        #expect(abs(fitted.height - bar.bounds.height) < 1)
    }

    @Test func pinnedPatchAndWritePagesDrawAtTheirPreparedHeight() async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        let preparer = ToolRowPreparer(engine: engine, budget: .seconds(2), textMetrics: OccipitalEngine.toolTextMetrics)
        // A landscape-width phone viewport shows every sample line without
        // having to pan the independently scrolling diff and code hunks.
        let width: CGFloat = 600
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let names = ["patch-page-two-files", "write-page-markdown", "write-page-code", "write-page-plain", "write-page-all-lines"]
        for (size, category) in [("default", UIContentSizeCategory.large), ("largest", .accessibilityExtraExtraExtraLarge)] {
            for (color, appearance) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
                var images: [UIImage] = []
                for name in names {
                    // The catalog no longer allows a template to cut a file to three lines.
                    // Exercise the same five-line file through the published uncapped template.
                    let allLines = name == "write-page-all-lines"
                    let vectorName = allLines ? "write-page-code" : name
                    let request = try EngineFixtures.vector("template-\(vectorName).json").toolTemplate()
                    let template = ToolRowTemplate(digest: name, source: request.source, dialect: request.executionDialect)
                    let wholeFile = #"{"path":"src/send.rs","content":"fn send(sent: Message) {\n    queue.push(sent);\n    log(sent);\n    notify(sent);\n}\n"}"#
                    let input = ToolCallTemplateInput(input: allLines ? wholeFile : request.input, inputTruncatedFields: request.truncatedFields,
                        view: request.view, nowMs: request.nowMs, zone: request.zone)
                    guard case .content(let result)? = await preparer.preparePage(template: template, input: input,
                        width: width, textSize: RichTextStyleTable.contentSizeCategory, page: .init(category: category)) else {
                        Issue.record("Could not prepare \(name)")
                        continue
                    }
                    let selected = call(name: name.hasPrefix("patch") ? "Patch" : "Write")
                    var reads = 0
                    var evaluations = 0
                    let page = ToolPageViewController(call: selected, wholeCall: selected, records: .init(), measurement: result,
                        context: .init(), contentWidth: width, display: nil,
                        loadWholeCall: { reads += 1; return nil }, loadDetail: { reads += 1; return nil },
                        prepare: { _, _, _, _, _ in evaluations += 1; return nil }, openShells: nil)
                    let window = UIWindow(windowScene: scene)
                    window.overrideUserInterfaceStyle = appearance
                    window.traitOverrides.preferredContentSizeCategory = category
                    window.frame = CGRect(x: 0, y: 0, width: width + 40, height: 460)
                    let previous = scene.keyWindow
                    defer { window.isHidden = true; previous?.makeKey() }
                    try await AppearanceProbe().show(page, in: window)
                    page.view.layoutIfNeeded()
                    #expect(page.view.traitCollection.userInterfaceStyle == appearance)
                    #expect(page.view.traitCollection.preferredContentSizeCategory == category)
                    #expect(result.nodes.last?.frame.maxY == result.height)
                    if name.hasPrefix("patch") {
                        let diffs = descendants(ToolDiffView.self, in: page.view)
                        #expect(diffs.count == 2)
                        #expect(diffs.map(\.frame) == result.nodes.map(\.frame))
                        let heads = diffs.flatMap { descendants(ToolDiffHeadView.self, in: $0) }
                        #expect(heads.map(\.accessibilityLabel) == ["src/send.rs, +1, −1", "docs/sending.md, +1, −0"])
                        for diff in diffs {
                            let hunk = try #require(descendants(UIScrollView.self, in: diff).first)
                            #expect(hunk.frame.minY == RichLayout.lineHeight(.subheadline) + RichLayout.gapS)
                            #expect(hunk.frame.maxY == diff.bounds.height)
                            #expect(hunk.contentSize.width == hunk.bounds.width)
                        }
                        let viewport = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
                        let lastCard = try #require(diffs.last)
                        #expect(viewport.bounds.contains(lastCard.convert(lastCard.bounds, to: viewport)))
                        if category == .accessibilityExtraExtraExtraLarge, appearance == .dark {
                            try expectLastPatchCardCanScrollIntoView(page, window: window, viewport: viewport, card: lastCard)
                        }
                    } else {
                        let file = try #require(descendants(ToolFileContentView.self, in: page.view).first)
                        try expectFileGeometry(file, measured: result)
                        if name.hasSuffix("plain") {
                            #expect((file.bodyView as? RichTextView)?.spec.text == "Check the held messages.\nThen restart.")
                        } else if allLines {
                            #expect(file.file.lineCount == 5)
                            #expect(texts(in: file) == ["fn send(sent: Message) {\n    queue.push(sent);\n    log(sent);\n    notify(sent);\n}"])
                        } else if name.hasSuffix("markdown") {
                            #expect(file.bodyView is MarkdownProseView)
                            #expect(file.faceSwitch?.selectedSegmentIndex == 0)
                        } else {
                            #expect(file.file.kind == .code && file.file.lineCount == 3)
                        }
                    }
                    if TestRenders.isEnabled { images.append(try pageImage(page)) }
                    if name.hasSuffix("markdown") {
                        let file = try #require(descendants(ToolFileContentView.self, in: page.view).first)
                        let control = try #require(file.faceSwitch)
                        let y = control.convert(.zero, to: page.view).y
                        control.selectedSegmentIndex = 1
                        control.sendActions(for: .valueChanged)
                        try #require(await eventually {
                            descendants(ToolFileContentView.self, in: page.view).first?.file.showsSource == true
                        })
                        let source = try #require(descendants(ToolFileContentView.self, in: page.view).first)
                        let sourceY = try #require(source.faceSwitch).convert(.zero, to: page.view).y
                        let scale = page.view.traitCollection.displayScale
                        try expectFileGeometry(source, measured: page.measurement)
                        #expect(source.faceSwitch?.selectedSegmentIndex == 1)
                        #expect((sourceY * scale).rounded() == (y * scale).rounded())
                        #expect(page.measurement.pageTree == result.pageTree)
                        #expect(reads == 0 && evaluations == 0)
                        #expect(texts(in: source.bodyView) == [source.file.text])
                        #expect(source.file.text.components(separatedBy: "\n").first == "# Sending")
                        if TestRenders.isEnabled { images.append(try pageImage(page)) }
                    }
                }
                if let folder = try TestRenders.folder("tool-catalog-pages") {
                    let rowHeight = images.map(\.size.height).max() ?? 0
                    let stride = width + 40
                    let sheetSize = CGSize(width: 2 * stride, height: 3 * rowHeight)
                    let sheet = UIGraphicsImageRenderer(size: sheetSize).image { renderer in
                        UIColor.systemGray.setFill()
                        renderer.fill(CGRect(origin: .zero, size: sheetSize))
                        for (index, image) in images.enumerated() {
                            image.draw(at: CGPoint(x: CGFloat(index % 2) * stride, y: CGFloat(index / 2) * rowHeight))
                        }
                    }
                    try #require(sheet.pngData()).write(to: folder.appendingPathComponent("\(size)-\(color).png"))
                }
                #expect(!TestRenders.isEnabled || images.count == 6, "\(size) \(color)")
            }
        }
    }

    private func expectLastPatchCardCanScrollIntoView(
        _ page: ToolPageViewController, window: UIWindow, viewport: UIScrollView, card: ToolDiffView
    ) throws {
        let content = try #require(card.superview)
        let hunk = try #require(descendants(UIScrollView.self, in: card).last)
        let line = try #require(descendants(UILabel.self, in: hunk).first {
            $0.text == "A held message is sent again once it is back."
        })
        #expect(content.bounds.height == page.measurement.height)
        #expect(hunk.convert(hunk.bounds, to: content).maxY == content.bounds.maxY)
        #expect(hunk.bounds.contains(line.convert(line.bounds, to: hunk)))
        #expect(line.font.lineHeight <= line.bounds.height)

        let folder = try TestRenders.folder("tool-catalog-pages")
        func save(_ name: String) throws {
            guard let folder else { return }
            let image = try pageImage(page)
            try #require(image.pngData()).write(to: folder.appendingPathComponent(name + ".png"))
        }
        func resize(to frame: CGRect) {
            window.frame = frame
            page.view.frame = window.bounds
            window.layoutIfNeeded()
            page.view.layoutIfNeeded()
        }

        try save("patch-largest-dark-full-viewport")
        let fullFrame = window.frame
        let initialOffset = viewport.contentOffset
        defer {
            resize(to: fullFrame)
            viewport.setContentOffset(initialOffset, animated: false)
        }
        // Make the viewport short enough to clip the last diff line even with
        // a capped header. The drawing and its scroll range must stay intact.
        var shortFrame = fullFrame
        shortFrame.size.height = 330
        resize(to: shortFrame)
        let cutoff = line.convert(line.bounds, to: viewport).maxY - viewport.bounds.maxY
        try #require(cutoff > 0)
        #expect(viewport.isScrollEnabled)
        #expect(content.bounds.height == page.measurement.height)
        try save("patch-largest-dark-short-before-scroll")

        let bottom = viewport.contentSize.height - viewport.bounds.height + viewport.adjustedContentInset.bottom
        try #require(bottom > initialOffset.y)
        viewport.setContentOffset(CGPoint(x: initialOffset.x, y: bottom), animated: false)
        viewport.layoutIfNeeded()
        #expect(viewport.bounds.contains(card.convert(card.bounds, to: viewport)))
        #expect(viewport.bounds.contains(line.convert(line.bounds, to: viewport)))
        try save("patch-largest-dark-short-after-scroll")
        print("Largest Patch: prepared \(page.measurement.height) pt, drawn \(content.bounds.height) pt, "
            + "short viewport cuts \(cutoff) pt from the last line before scrolling \(bottom) pt to the end")
    }

    private func expectFileGeometry(_ view: ToolFileContentView, measured: ToolRowMeasurement) throws {
        let node = try #require(measured.nodes.first)
        #expect(view.frame == node.frame)
        #expect(view.bodyView.frame.maxY == view.bounds.height)
        if let formatted = view.bodyView as? MarkdownProseView {
            #expect(formatted.sizeThatFits(formatted.bounds.size).height == formatted.bounds.height)
        } else if let plain = view.bodyView as? RichTextView {
            #expect(plain.measurement.height == plain.bounds.height)
        } else if let scroll = descendants(UIScrollView.self, in: view).first {
            #expect(scroll.frame.maxY + RichLayout.codePad == view.bodyView.bounds.height)
        }
    }

    private func pageImage(_ page: ToolPageViewController) throws -> UIImage {
        let canvas = page.view!
        var image: UIImage?
        var drawn = false
        canvas.traitCollection.performAsCurrent {
            image = UIGraphicsImageRenderer(bounds: canvas.bounds).image { _ in
                drawn = canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
            }
        }
        try #require(drawn, "The attached page must render its UIKit controls")
        return try #require(image)
    }

    @Test(arguments: ["template-shell-page-task.json", "template-shell-page-no-task.json"])
    func shellOutputUsesTheCatalogPositionAndKeepsFallbackOnOtherSurfaces(_ name: String) async throws {
        let request = try EngineFixtures.vector(name).toolTemplate()
        let template = try fixtureTemplate(String(decoding: request.source, as: UTF8.self), profile: .page).template
        let input = ToolCallTemplateInput(input: request.input, inputTruncatedFields: request.truncatedFields,
                                          view: request.view, nowMs: 0, zone: "UTC")
        let engine = OccipitalEngine.isolatedForTesting()
        let preparer = ToolRowPreparer(engine: engine, budget: .seconds(2))
        guard case .content(let fallback)? = await preparer.preparePage(
            template: template, input: input, width: 320, textSize: "normal") else { throw ToolPageTestError.noContent }
        let shell = fallback.nodes[1]
        let task = name == "template-shell-page-task.json" ? "bg_7f3a" : nil
        #expect(ToolTemplateComponent(node: shell.node) == .shellOutput(task: task))
        #expect(fallback.height == 76 && shell.frame == CGRect(x: 0, y: 28, width: 320, height: 20))
        #expect(shell.children.map(\.frame.minY) == [0] && shell.shellOutput == nil)
        let fallbackView = ToolTemplateRowView.make(shell, context: .init(), path: [1])
        #expect(texts(in: fallbackView).contains("Waiting for output…"))

        let tree = try #require(fallback.pageTree)
        let unmatched = try #require(await preparer.remeasurePage(tree, width: 320, textSize: "normal", page: .init(shellOutputs: [:])))
        #expect(unmatched.shellOutputTasks == [task])
        #expect(unmatched.nodes.map(\.frame) == fallback.nodes.map(\.frame) && unmatched.height == fallback.height)
        #expect(unmatched.nodes[1].shellOutput == nil && unmatched.nodes[1].children.map(\.node) == shell.children.map(\.node))

        let row = try ShellOutputTestData.row()
        let output = ToolPageShellOutput(row: row, output: ShellOutputTestData.buffer("Live output\n"), taskID: task, now: .now)
        let native = try #require(await preparer.remeasurePage(tree, width: 320, textSize: "normal",
                                                             page: .init(shellOutputs: [task: output])))
        #expect(native.nodes[1].children.isEmpty)
        #expect(native.nodes[1].shellOutput == output)
        #expect(native.nodes[1].frame.minY == shell.frame.minY)
        #expect(native.nodes[2].frame.minY == native.nodes[1].frame.maxY + 8)
        #expect(native.height == native.nodes[2].frame.maxY && native.height > fallback.height)
    }

    @Test func shellOutputFallbackMeasuresOnlyAvailableLinksAndSkipsLinksUnderLiveOutput() async throws {
        // A page admits one OpenItem. Measure that same item with and
        // without a destination, then replace the fallback with live output.
        let source = #"""
            <ShellOutput task="task">
              <ToolText text="Saved information" />

              <OpenItem id="wi_visible" label="Open the work item" />
            </ShellOutput>
            """#
        let template = try fixtureTemplate(source).template
        let selected = call(name: "bash")
        let input = try #require(ToolCallTemplateInput.page(for: selected, wholeCall: selected))
        let preparer = ToolRowPreparer.shared
        var context = ToolComponentContext()
        context.profile = .page
        var opened: [String] = []
        context.workItemAction = { id in id == "wi_visible" ? { opened.append(id) } : nil }
        var layout = context.pageLayout(category: .large)
        layout.shellOutputs = [:]
        guard case .content(let fallback)? = await preparer.preparePage(
            template: template, input: input, width: 320, textSize: "normal", page: layout
        ) else { throw ToolPageTestError.noContent }
        #expect(fallback.openItems == ["wi_visible"])
        let node = try #require(fallback.nodes.first)
        #expect(node.children.flatMap { ToolRowPreparer.openItemIDs($0.node) } == ["wi_visible"])
        let view = ToolTemplateRowView.make(node, context: context, path: [0], interactive: true)
        let links = descendants(ToolOpenItemView.self, in: view)
        try #require(links.map(\.label.text) == ["Open the work item"])
        let button = try #require(links.first?.button)
        button.sendActions(for: .touchUpInside)
        #expect(opened == ["wi_visible"])

        let tree = try #require(fallback.pageTree)
        let unavailable = try #require(await preparer.remeasurePage(tree, width: 320, textSize: "normal",
            page: ToolPageLayout(shellOutputs: [:])))
        #expect(unavailable.openItems.isEmpty)
        let saved = try #require(unavailable.nodes.first)
        #expect(saved.children.flatMap { ToolRowPreparer.openItemIDs($0.node) }.isEmpty)
        #expect(saved.children.contains { $0.node["p"]?["text"]?.string == "Saved information" })
        #expect(unavailable.height < fallback.height)
        let row = try ShellOutputTestData.row()
        layout.shellOutputs = ["task": .init(row: row, output: ShellOutputTestData.buffer("Live output\n"), taskID: "task", now: .now)]
        let live = try #require(await preparer.remeasurePage(tree, width: 320, textSize: "normal", page: layout))
        #expect(live.openItems.isEmpty)
        #expect(live.nodes.first?.children.isEmpty == true && live.nodes.first?.shellOutput != nil)
    }

    @Test func bashPageFollowsOutputAndCancelsBothWatchesWhenClosed() async throws {
        let client = ToolPageShellTestClient()
        try await withBashShellPage(.running, client: client) { page, window, row in
            let scroll = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
            #expect(page.shellsLink.isHidden)
            #expect(texts(in: page.view).contains("Waiting for output…"))
            #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)
            client.rows.send(WatchTestSupport.notice(["type": "upsert", "row": row, "cursor": "first"]))
            client.output.send(ShellOutputTestData.start())
            try #require(await eventually {
                !page.shellsLink.isHidden && !self.descendants(ToolPageShellOutputView.self, in: page.view).isEmpty
            })
            let block = try #require(descendants(ToolPageShellOutputView.self, in: page.view).first)
            #expect(texts(in: block).contains("Nothing printed yet. The output shows here while the command runs and after it ends."))

            let initial = (1...80).map { "Test line \($0)\n" }.joined()
            client.output.send(ShellOutputTestData.chunk(initial))
            try #require(await eventually { self.texts(in: block).contains("Test line 80") })
            #expect(abs(scroll.bounds.maxY - scroll.contentSize.height) < 2)
            let labels = descendants(UILabel.self, in: block)
            #expect(labels.contains { $0.text == "OUTPUT" && $0.accessibilityTraits.contains(.header) })
            #expect(labels.contains { $0.text?.hasPrefix("80 lines so far · Running") == true && $0.isAccessibilityElement })
            #expect(labels.contains { $0.text == "Test line 80" && $0.isAccessibilityElement })

            scroll.setContentOffset(.zero, animated: false)
            client.output.send(ShellOutputTestData.chunk("A later line\n", offset: initial.utf8.count))
            try #require(await eventually { self.texts(in: block).contains("A later line") })
            #expect(scroll.contentOffset.y == 0)
            var ended = row
            ended["state"] = "ended"
            ended["revision"] = 2
            ended["exit"] = ["code": 0]
            ended["end_reason"] = "exited"
            client.rows.send(WatchTestSupport.notice(["type": "upsert", "row": ended, "cursor": "second"]))
            try #require(await eventually { self.texts(in: block).contains("81 lines · Exit 0") })
            #expect(texts(in: block).contains("A later line") && !page.shellsLink.isHidden)
            #expect(await client.requests.contains { $0.contains(#""ansi":"strip""#) })

            let host = try #require(window.rootViewController)
            let sheet = try #require(host.presentedViewController)
            await withCheckedContinuation { continuation in
                host.dismiss(animated: false) { continuation.resume() }
            }
            try #require(await eventually { client.rows.readerStopped && client.output.readerStopped })
            await page.updateRecords(.init(calls: ["ck_ls": .init(record: nil, completion: #"{"exitCode":0}"#, hasDetail: false)]))
            // A hidden page must wait until it returns to fetch the saved output.
            #expect(!texts(in: page.view).contains("Stored output"))
            await withCheckedContinuation { continuation in
                host.present(sheet, animated: false) { continuation.resume() }
            }
            try #require(await eventually { self.texts(in: page.view).contains("Stored output") })
            #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)
        }
    }

    @Test func bashPageWithAnUnmatchedTaskShowsTheTemplateFallback() async throws {
        let client = ToolPageShellTestClient()
        try await withBashShellPage(.backgroundEnded, client: client) { page, _, row in
            var other = row
            other["task_id"] = "another-task"
            client.rows.send(WatchTestSupport.notice(["type": "upsert", "row": other, "cursor": "first"]))
            try #require(await WatchTestSupport.eventually { await !client.requests.isEmpty })
            #expect(page.shellsLink.isHidden)
            #expect(descendants(ToolPageShellOutputView.self, in: page.view).isEmpty)
            #expect(texts(in: page.view).contains("Waiting for output…"))
        }
    }

    @Test func renderBashLiveOutputPictures() async throws {
        guard let folder = try TestRenders.folder(".") else { return }
        let pictures: [BashShellPicture] = [.running, .noShell, .backgroundEnded]
        for picture in pictures {
            let client = ToolPageShellTestClient(offered: picture != .noShell)
            try await withBashShellPage(picture, client: client) { page, window, row in
                if picture != .noShell {
                    client.rows.send(WatchTestSupport.notice(["type": "upsert", "row": row, "cursor": "first"]))
                    let lines = picture.lines
                    if !lines.isEmpty { client.output.send(ShellOutputTestData.chunk(lines.joined(separator: "\n") + "\n")) }
                    try #require(await eventually {
                        !page.shellsLink.isHidden && self.descendants(ToolPageShellOutputView.self, in: page.view).contains { block in
                            lines.last.map { self.texts(in: block).contains($0) } ?? true
                        }
                    })
                }
                try #require(window.bounds.size == CGSize(width: 402, height: 874), "Use a portrait iPhone 17 Pro simulator")
                let scroll = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
                window.layoutIfNeeded()
                page.view.layoutIfNeeded()
                if picture == .largest {
                    scroll.setContentOffset(.zero, animated: false)
                    #expect(scroll.contentSize.height > scroll.bounds.height)
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = window.traitCollection.displayScale
                var drawn = false
                let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try #require(drawn)
                try #require(image.pngData()).write(to: folder.appendingPathComponent(picture.rawValue + ".png"))
            }
        }
        print("Bash live output: \(pictures.count) uncropped iPhone 17 Pro pictures")
    }

    private func bashShellTemplate() throws -> FixtureTemplate {
        try fixtureTemplate(#"""
            <CardHeader title={input.description ?? input.command} />
            <ToolText text="Command" />
            <CodeBlock codeString={input.command} />
            {view.completion == null && (view.record.phase == "background_started" || view.call.phase == "running")
             ? <ShellOutput task={view.completion.taskId ?? view.record.taskId}>
                 <ToolText text="Waiting for output…" tone="muted" />
               </ShellOutput>
             : <ToolText text={view.output ?? ""} />}
            """#, profile: .page)
    }

    private func withBashShellPage(
        _ picture: BashShellPicture, client: ToolPageShellTestClient,
        check: @MainActor (ToolPageViewController, UIWindow, [String: Any]) async throws -> Void
    ) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let bounds = scene.screen.bounds
        let width = bounds.width - 40
        let category: UIContentSizeCategory = picture == .largest ? .accessibilityExtraExtraExtraLarge : .large
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let started = now - (picture == .backgroundEnded ? 120_000 : 12_000)
        let command = picture.background ? "npm run dev" : "swift test --filter ShellOutputTests"
        let description = picture.background ? "Start the development server" : "Run shell output tests"
        var call = try #require(ToolDisplaySamples.calls().first { $0.callKey == "ck_ls" })
        let arguments = try JSONSerialization.data(withJSONObject: [
            "command": command, "description": description, "cwd": "~/Work/Projects/app",
        ])
        call.argumentsJSON = String(decoding: arguments, as: UTF8.self)
        call.argumentsTruncated = false
        call.input = call.argumentsJSON
        call.inputTruncatedFields = []
        call.phase = picture.background ? .answered : .running
        call.startedAtMs = started
        call.finishedAtMs = picture.background ? started + 30 : nil
        call.resultIsError = false
        call.output = nil
        call.outputBytes = nil
        let records = picture.background ? ToolCallRecordsReply(calls: ["ck_ls": .init(
            record: #"{"phase":"background_started","taskId":"task"}"#, completion: nil, hasDetail: false)]) : .init()
        let template = try bashShellTemplate().template
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let preparer = ToolRowPreparer(engine: engine, budget: .seconds(2))
        let layout = ToolPageLayout(category: category, shellOutputs: [:])
        let input = try #require(ToolCallTemplateInput.page(for: call, wholeCall: call, records: records, nowMs: UInt64(now)))
        guard case .content(let measurement)? = await preparer.preparePage(
            template: template, input: input, width: width, textSize: RichTextStyleTable.contentSizeCategory,
            page: layout) else { throw ToolPageTestError.noContent }
        try #require(measurement.nodes.map { $0.node["c"]?.string } == ["CardHeader", "ToolText", "CodeBlock", "ShellOutput"])

        var context = ToolComponentContext()
        context.reduceMotion = { true }
        var stored = call
        stored.phase = .answered
        stored.finishedAtMs = now
        stored.output = "Stored output"
        let page = ToolPageViewController(call: call, wholeCall: call, records: records, measurement: measurement,
            context: context, contentWidth: width, display: nil,
            loadWholeCall: { stored }, loadDetail: { nil }, prepare: { original, whole, records, detail, nextWidth in
                guard let input = ToolCallTemplateInput.page(for: original, wholeCall: whole, records: records, detail: detail)
                else { return nil }
                return await preparer.preparePage(template: template, input: input, width: nextWidth,
                                                  textSize: RichTextStyleTable.contentSizeCategory, page: layout)
            }, openShells: {}, shells: ShellsTabModel(agentID: "agent-alf", client: client), session: "chat", embedded: true)
        let detail = ToolCallDetailViewController(call: call, content: .init(exact: call, template: page))
        let navigation = UINavigationController(rootViewController: detail)
        let host = UIViewController()
        host.view.backgroundColor = PaperPalette.paper
        let formerKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = bounds
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            host.dismiss(animated: false)
            window.isHidden = true
            formerKeyWindow?.makeKey()
        }
        await withCheckedContinuation { continuation in
            host.present(navigation, animated: false) { continuation.resume() }
        }
        try #require(page.view.window === window && page.traitCollection.preferredContentSizeCategory == category)
        let row = ShellOutputTestData.rowBody(callID: call.callID, start: started, end: picture.ended ? now : nil,
                                              code: picture.ended ? 0 : nil, background: picture.background)
        try await check(page, window, row)
    }

    private enum BashShellPicture: String, CaseIterable {
        case running = "02-running-output"
        case empty = "03-running-no-output"
        case noShell = "04-no-shell-to-follow"
        case success = "05-ended-exit-0"
        case backgroundRunning = "07-background-running"
        case backgroundEnded = "08-background-ended"
        case largest = "10-running-output-axxxl"

        var background: Bool { self == .backgroundRunning || self == .backgroundEnded }
        var ended: Bool { self == .success || self == .backgroundEnded }

        var lines: [String] {
            if self == .empty || self == .noShell { return [] }
            if background {
                let lines = ["> app@1.0.0 dev", "> vite --host 127.0.0.1", "",
                             "  VITE v7.2.2  ready in 382 ms", "", "  ➜  Local:   http://localhost:5173/",
                             "  ➜  press h + enter to show help"]
                return ended ? lines + ["[vite] Closing development server"] : lines
            }
            return [
                "[0/1] Planning build", "Building for debugging...", "[0/8] Write sources",
                "[1/8] Write swift-version--9F2C.txt", "[3/8] Emitting module AppCore",
                "[4/8] Compiling AppCore ShellOutput.swift", "[5/10] Emitting module AppCoreTests",
                "[6/10] Compiling AppCoreTests", "[7/10] Write Objects.LinkFileList", "[8/10] Linking AppPackageTests",
                "Build complete! (8.14s)", "◇ Test run started.", "↳ Testing Library Version: 1507",
                "◇ Suite ShellOutputTests started.", "◇ Test appendsChunks() started.", "✔ Test appendsChunks() passed (0.001s).",
                "◇ Test joinsChunks() started.", "✔ Test joinsChunks() passed (0.003s).", "◇ Test capsLines() started.",
                "✔ Test capsLines() passed (0.007s).", "◇ Test stripsColor() started.", "✔ Test stripsColor() passed (0.002s).",
                ended ? "✔ Test run with 4 tests passed (0.02s)." : "◇ Test resumesAtOffset() started.",
            ]
        }
    }

    enum CapturedProvider: String, CaseIterable {
        case plainBash, bash, edit, computerUse, write

        var files: (page: String, row: String) {
            switch self {
            case .plainBash: ("bash-page-2e308f42", "bash-row-91eb05f1")
            case .bash: ("bash-page-e6301d07", "bash-row-ad885d2a")
            case .edit: ("edit-page-806d5fc4", "edit-row-e83e055a")
            case .computerUse: ("computer_use-page-970089e8", "computer_use-row-a7dfe3b6")
            case .write: ("write-page-e6b011ce", "write-row-2999df7c")
            }
        }

        var headers: [[String]] {
            switch self {
            case .plainBash, .write: []
            case .bash: [["List project files"]]
            case .edit: [["Edit"]]
            case .computerUse: [["Type", "TextEdit"], ["Typed text"]]
            }
        }
    }

    private func capturedSource(_ name: String) throws -> String {
        let url = TestFolders.fixtures
            .appendingPathComponent("tool-page-templates/\(name).json")
        let captured = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try #require(captured?["source"] as? String)
    }

    private func pageFixture(_ provider: CapturedProvider) throws -> ToolRowTemplate {
        // The old edit and bash captures cap code at 40 lines. Exercise the
        // same layout and inputs without that now-illegal cut on a page.
        let source = try capturedSource(provider.files.page)
        let uncut = source.replacingOccurrences(of: " maxLines={40}", with: "")
        #expect((source != uncut) == (provider == .edit || provider == .bash))
        return try fixtureTemplate(uncut).template
    }

    @Test(arguments: CapturedProvider.allCases)
    func retiredRowShapesAndPageCutsAreRejected(_ provider: CapturedProvider) async throws {
        // The old rows omit the header, show two previews, or read a timer.
        // Rechecking the actual source tests the rule, not a digest mismatch.
        let engine = OccipitalEngine.isolatedForTesting()
        let row = try capturedSource(provider.files.row)
        let rejected = await engine.prepare(.toolTemplate(.init(
            source: Data(row.utf8), profile: .row, nowMs: 1_000, zone: "UTC")))
        #expect(rejected.legacyReason == .library(.rejected))
        if provider == .edit || provider == .bash {
            let page = try capturedSource(provider.files.page)
            let cut = await engine.prepare(.toolTemplate(.init(
                source: Data(page.utf8), profile: .page, nowMs: 1_000, zone: "UTC")))
            #expect(cut.legacyReason == .library(.rejected))
        }
    }

    private func providerCall(_ provider: CapturedProvider) throws -> (
        AgentToolCall, ToolCallRecordsReply, ToolCallDetailReply?
    ) {
        let samples = try ToolDisplaySamples.calls()
        let records = try ToolDisplaySamples.completedCalls()
        switch provider {
        case .bash, .plainBash:
            var bash = try #require(samples.first { $0.callKey == "ck_ls" })
            let input = #"{"command":"ls -1","description":"List project files"}"#
            bash.argumentsJSON = input
            bash.argumentsTruncated = false
            bash.input = input
            bash.inputTruncatedFields = []
            bash.output = "README.md\nSources\nTests\n"
            return (bash, records, nil)
        case .edit:
            var edit = try #require(samples.first { $0.callKey == "ck_edit" })
            let input = #"{"path":"src/a.swift","edits":[{"oldString":"let a = 1","newString":"let a = 2"}]}"#
            edit.argumentsJSON = input
            edit.argumentsTruncated = false
            edit.input = input
            var records = records
            records.calls["ck_edit"] = .init(
                record: #"{"outcome":"success","addedLines":1,"removedLines":1,"durationMs":12}"#,
                completion: nil, hasDetail: true)
            let detail = ToolCallDetailReply(callKey: "ck_edit", detail: #"""
                {"hunks":[{"oldStart":1,"newStart":1,"lines":[
                {"kind":"delete","text":"let a = 1"},{"kind":"add","text":"let a = 2"}]}]}
                """#)
            return (edit, records, detail)
        case .computerUse:
            var computer = call(name: "computer_use", output: "Text entered in TextEdit.")
            let input = #"{"action":"type","target":"TextEdit","text":"Hello from the tool page."}"#
            computer.argumentsJSON = input
            computer.input = input
            let record = ToolCallRecord(
                record: #"{"outcome":"success","durationMs":140,"postsReturned":1}"#,
                completion: nil, hasDetail: false)
            return (computer, .init(calls: ["key": record]), nil)
        case .write:
            var write = call(name: "write", output: "Wrote notes.txt.")
            let input = #"{"path":"notes.txt","content":"Project notes"}"#
            write.argumentsJSON = input
            write.input = input
            return (write, .init(calls: ["key": .init(record: #"{"outcome":"success"}"#,
                                                       completion: nil, hasDetail: false)]), nil)
        }
    }

    @Test(arguments: CapturedProvider.allCases)
    func currentHeadersAndUncutPagesDrawForEveryCapturedCall(_ provider: CapturedProvider) async throws {
        let (selected, records, detail) = try providerCall(provider)
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let preparer = ToolRowPreparer(engine: engine)
        let width: CGFloat = 353
        let header = switch provider {
        case .plainBash: #"<ToolHeader icon="terminal" title="AFT bash" />"#
        case .bash: #"<ToolHeader icon="terminal" title={input.description ?? input.command} />"#
        case .edit: #"<ToolHeader icon="edit" title={FileName(input.path)} subtitle={Folder(input.path)} />"#
        case .computerUse: #"<ToolHeader icon="window" title={input.action == "type" ? "Type" : "Read app"} subtitle={input.target} />"#
        case .write: #"<ToolHeader icon="edit" title="AFT write" />"#
        }
        let rowTemplate = try fixtureTemplate(header, profile: .row).template
        let rowInput = try #require(ToolCallTemplateInput.row(for: selected, records: records))
        let row = try #require(await preparer.prepare(template: rowTemplate, input: rowInput, width: width,
                                                     textSize: RichTextStyleTable.contentSizeCategory))
        let rowView = ToolTemplateRowView(prepared: .init(measurement: row, timing: .init()),
                                          context: .init(), action: {})
        rowView.frame.size = CGSize(width: width, height: row.height)
        rowView.layoutIfNeeded()
        #expect(rowView.subviews.map(\.frame) == row.nodes.map(\.frame))
        let rowTitle = switch provider {
        case .plainBash: "AFT bash"
        case .bash: "List project files"
        case .edit: "a.swift"
        case .computerUse: "Type"
        case .write: "AFT write"
        }
        #expect(descendants(RichTextView.self, in: rowView).contains {
            $0.spec.text == rowTitle && $0.measurement.laidOutGlyphCount > 0
        })

        let template = try pageFixture(provider)
        let measured = try await preparePage(template, selected, selected, records, detail,
                                             width: width, preparer: preparer)
        let headerNodes = measured.nodes.filter { $0.node["c"]?.string == "CardHeader" }
        #expect(headerNodes.count == provider.headers.count)

        for appearance: UIUserInterfaceStyle in [.light, .dark] {
            let controller = ToolPageViewController(
                call: selected, wholeCall: selected, records: records, measurement: measured,
                context: .init(), contentWidth: width, display: nil,
                loadWholeCall: { selected }, loadDetail: { nil }, prepare: { _, _, _, _, _ in nil }, openShells: nil)
            controller.overrideUserInterfaceStyle = appearance
            controller.view.frame = CGRect(x: 0, y: 0, width: width + 40, height: 430)
            controller.view.layoutIfNeeded()
            let views = descendants(ToolMeasuredView.self, in: controller.view)
            let headers = views.filter { $0.accessibilityIdentifier == "tool-page-CardHeader" }
            #expect(headers.count == provider.headers.count)
            for ((view, node), expected) in zip(zip(headers, headerNodes), provider.headers) {
                try expectHeader(view, node: node, text: expected)
            }
            let codeBlocks = views.filter { $0.accessibilityIdentifier == "tool-page-CodeBlock" }
            let expectedCode: [String] = switch provider {
            case .bash: ["ls -1", "README.md", "Sources", "Tests"]
            case .computerUse: ["Hello from the tool page."]
            default: []
            }
            let lines = codeBlocks.flatMap { texts(in: $0) }.flatMap { $0.components(separatedBy: "\n") }
            #expect(lines == expectedCode)
            #expect(codeBlocks.map(\.frame) == measured.nodes.filter { $0.node["c"]?.string == "CodeBlock" }.map(\.frame))
            if provider == .edit {
                let diff = try #require(views.compactMap { $0 as? ToolDiffView }.first)
                #expect(texts(in: diff).contains("let a = 2"))
            }
            if provider == .bash || provider == .computerUse {
                let canvas = controller.view!
                let image = UIGraphicsImageRenderer(bounds: canvas.bounds).image { renderer in
                    canvas.layer.render(in: renderer.cgContext)
                }
                let mode = appearance == .light ? "light" : "dark"
                let data = try #require(image.pngData())
                if let folder = try TestRenders.folder("cardheader-screenshots") {
                    try data.write(to: folder.appendingPathComponent("\(provider.rawValue)-\(mode).png"))
                }
            }
        }
    }

    private func expectHeader(_ view: UIView, node: ToolRowNode, text: [String]) throws {
        view.layoutIfNeeded()
        let runs = descendants(RichTextView.self, in: view)
        #expect(view.frame == node.frame)
        #expect(runs.map(\.spec.text) == text)
        #expect(view.isAccessibilityElement)
        #expect(view.accessibilityLabel == text.joined(separator: "\n"))
        let last = try #require(runs.last)
        #expect(abs(last.frame.minY + last.measurement.height - node.box.size.height) < 0.01)
        for (index, run) in runs.enumerated() {
            #expect(run.measurement.laidOutGlyphCount > 0)
            #expect(run.spec.style == (index == 0 ? .title3 : .subheadline))
            #expect(run.spec.maxLines == 2)
            #expect(abs(run.frame.height - run.measurement.height) < 0.01)
        }
    }

    @Test func cardHeaderCapsBothRunsAndCodeBlockScrollsWithoutWrapping() async throws {
        let title = "The title is long enough to keep wrapping past its second line."
        let subtitle = "The subtitle also keeps wrapping until its second line is full."
        let command = "echo \(String(repeating: "long ", count: 30))done"
        let source = #"""
            <CardHeader title={input.title} subtitle={input.subtitle} />
            <CodeBlock codeString={input.code} language="sh" />
            """#
        let template = try fixtureTemplate(source).template
        var selected = call(name: "bash")
        selected.argumentsJSON = try #require(ToolCallJSON.encode([
            "title": title, "subtitle": subtitle, "code": "\(command)\n\nlast\n",
        ]))
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let result = try await preparePage(template, selected, selected, width: 100,
                                           preparer: ToolRowPreparer(engine: engine))
        var context = ToolComponentContext()
        context.profile = .page
        let header = try #require(result.nodes.first)
        let headerView = ToolTemplateRowView.make(header, context: context, path: [], interactive: true)
        try expectHeader(headerView, node: header, text: [title, subtitle])
        #expect(descendants(RichTextView.self, in: headerView).map(\.measurement.lineCount) == [2, 2])
        #expect(descendants(RichTextView.self, in: headerView).map(\.measurement.isTruncated) == [true, true])

        let code = try #require(result.nodes.last)
        let block = ToolTemplateRowView.make(code, context: context, path: [], interactive: true)
        #expect(block.bounds.size == code.box.size)
        let scroll = try #require(descendants(UIScrollView.self, in: block).first)
        #expect(scroll.contentSize.width > scroll.bounds.width)
        #expect(texts(in: scroll) == [command + "\n\nlast"])
        #expect(scroll.bounds.height == 3 * RichLayout.lineHeight(.mono))
        #expect(scroll.frame.maxY + RichLayout.codePad == code.box.size.height)
    }
}
