import Foundation
import MermaidKit
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct TranscriptSpokenMessageTests {
    private typealias Sample = ChatListSample

    private static let width: CGFloat = 402
    private static let image: [String: Any] = ["kind": "image", "artifact": "art_1234abcd", "mime": "image/png",
        "byteCount": 48211, "width": 1280, "height": 720]
    private static let quote: [String: Any] = ["messageId": "m118", "quote": "Did the build pass?", "verified": true]

    private static func message(_ text: String, index: Int = 3, in message: Int = 2, id: String = "m119",
                                extras: [String: Any] = [:]) -> Sample {
        var said = Sample.say(text, message: message, part: index,
                              ["callId": "say-\(index)", "callKey": "call-\(index)"].merging(extras) { $1 })
        said.raw["message"] = id
        return said
    }

    /// The rows of a chat, without the empty line at its end that keeps room
    /// for "Working".
    private static func entries(_ samples: [Sample],
        values: ChatLevelsTable.Values = ChatTranscriptFixture.everything) async -> [AlfonChatEntry] {
        await Sample.drawing(samples, values: values).rows.filter { $0 != ChatFoldApplier.nowLine("") }
    }

    /// The row of one message by itself.
    private static func row(of sample: Sample) throws -> AlfonChatEntry {
        try #require(ChatListRows.pieces(Sample.read([sample])).first?.entry)
    }

    @Test func aStoredMessageDrawsTheDiagramInsideItsMeasuredBubble() async throws {
        let code = "sequenceDiagram\n  Alice->>Bob: Hello\n  Bob-->>Alice: Hello again"
        let message = Self.message("The exchange:\n\n```mermaid\n\(code)\n```")
        let entries = await Self.entries([message])
        let entry = try #require(entries.first { if case .message = $0 { return true }; return false })
        let (controller, collection, _) = EngineTests.ReplyPreparationTests.controller(width: Self.width)
        defer { collection.delegate = nil }
        #expect(controller.needsRichRows(entries, width: Self.width))
        _ = await controller.prepareRichRows(entries, width: Self.width)
        #expect(!controller.needsRichRows(entries, width: Self.width))
        let prepared = try #require(controller.richPrepared(for: entry, width: Self.width))
        let height = TranscriptRowView.height(entry: entry, width: Self.width, store: controller.richReplies)
        let row = Self.row(entry, height: height, rich: prepared)
        let diagram = try #require(Self.elements(in: row).compactMap { $0 as? ChatDiagramView }.first)
        #expect(diagram.diagram.source == code)
        let area = diagram.convert(diagram.bounds, to: row)
        #expect(area.size == diagram.diagram.light.size && row.bounds.contains(area))
        if let folder = try TestRenders.folder("diagrams") {
            let image = ComponentSnapshots.render(row, style: .light, margin: 0, scale: 2)
            try #require(image.pngData()).write(to: folder.appendingPathComponent("message.png"))
        }
    }

    @Test func aMessageKeepsItsPlaceBetweenTools() async throws {
        let message = Self.message("Build passed. <Badge tone=\"success\">1,649 tests</Badge>", extras: [
            "replyTo": Self.quote, "media": [Self.image], "level": "new-level", "key": "tests", "done": true,
            "deliver": "phone", "futureField": [1, 2, 3], "richUi": ["dialect": "1.0", "catalogDigest": "sample-digest"],
        ])
        // The box's top and end are rows of their own; the calls and the
        // message keep their order between them.
        let entries = await Self.entries([
            .call("read", message: 2, part: 1), message, .call("write", message: 2, part: 4),
        ]).filter { entry in
            guard case .fold(let line) = entry else { return true }
            return line.style != .boxTop && line.style != .boxEnd
        }
        try #require(entries.count == 3, "\(entries.map(\.id))")
        guard case .fold(let before) = entries[0], case .message(_, let part) = entries[1],
              case .fold(let after) = entries[2] else { Issue.record("Expected a call, the message, then a call"); return }
        #expect(before.call?.name == "read" && after.call?.name == "write")
        #expect(entries[1].replyTurn?.text == "Build passed. <Badge tone=\"success\">1,649 tests</Badge>")
        #expect(entries[1].replyTurn?.richUi?.catalogDigest == "sample-digest")
        #expect(part.partKey == "3" && part.callID == "say-3" && part.callKey == "call-3")
        #expect(part.replyTo?.messageID == "m118")
        #expect(part.level == "new-level" && part.key == "tests" && part.done == true && part.deliver == "phone")
        #expect(part.media.first?.artifact == "art_1234abcd")
    }

    @Test(arguments: [("03-details", "say"), ("05-details-without-say", nil)] as [(String, String?)])
    func theDetailsNameTheToolTheFonsoSpeaksWith(_ name: String, tool: String?) throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-say-v5/\(name).json")
        let body = try FedManagementClient.decodeReply(body: Data(contentsOf: file), method: FedOperation.sessionDetails.rawValue)
        #expect(try JSONDecoder().decode(SessionStop.Details.self, from: body).messageTool == tool)
    }

    /// A chat that shows no work shows what the person wrote, what the Fonso
    /// says with its message tool, and why it waits.
    @Test func aChatWithoutItsWorkKeepsThePersonAndTheMessages() async throws {
        let entries = await Self.entries([
            .person("Did the build pass?", message: 1),
            .passage("Hidden prose with [run chart](https://example.com/chart).", message: 2, part: 0, final: false),
            .thinking("Hidden reasoning", message: 2, part: 1), .call("read", message: 2, part: 2),
            Self.message("Build passed."), Self.message("All tests are green.", index: 5),
            .arrival("Hidden wake", message: 3, sender: "agent"),
            .chat(isWorking: false, ["lastRun": ["runId": "held", "state": "paused", "reason": "account_limit"]]),
        ], values: ChatTranscriptFixture.messagesOnly)
        try #require(entries.count == 4)
        guard case .turn(let person) = entries[0], case .message(_, let first) = entries[1],
              case .message(_, let second) = entries[2], case .runOutcome(let wait) = entries[3] else {
            Issue.record("Expected a person, two messages and an account wait"); return
        }
        #expect(person.text == "Did the build pass?")
        #expect(first.text == "Build passed.")
        #expect(second.text == "All tests are green.")
        #expect(wait.reason == "account_limit")
    }

    @Test(arguments: ["01-newest-page", "02-exact-read"], [1, 2])
    func pinnedSayDiffsDecodeThroughTheProductionPath(_ name: String, _ version: Int) throws {
        let entries = try Self.diffSample(name, version: version)
        let (_, pr, commit) = try Self.pullRequest(in: entries)
        let prDiff = try #require(pr.diff)
        #expect(pr.artifact == "art_5e1f0a2b")
        #expect(prDiff.changes == .pullRequest(number: 512, head: String(repeating: "a", count: 40)))
        #expect(prDiff.repository.host == "github.com")
        #expect(prDiff.repository.owner == "cortexkit" && prDiff.repository.name == "occipital")
        #expect(prDiff.title == "Pull request #512 · cortexkit/occipital")
        #expect(prDiff.subtitle == "3 files · +45 −8")
        #expect(prDiff.spokenLabel == "Pull request 512 in cortexkit/occipital, 3 files, 45 lines added, 8 removed. Opens the changes.")
        #expect(prDiff.files == [
            .init(path: "crates/occipital-lang/src/geometry/layout.rs", from: nil, binary: false, added: 42, removed: 7),
            .init(path: "crates/occipital-registry/TEMPLATES.md", from: "crates/occipital-registry/ROWS.md", binary: false,
                  added: 3, removed: 1),
            .init(path: "ports/swift/OccipitalCore.xcframework/ios-arm64/liboccipital_ffi.a", from: nil, binary: true,
                  added: nil, removed: nil),
        ])
        let commitDiff = try #require(commit.diff)
        #expect(commit.artifact == "art_9c3d7e41")
        #expect(commitDiff.changes == .commit(String(repeating: "b", count: 40)))
        #expect(commitDiff.title == "Commit bbbbbbb · cortexkit/occipital")
        #expect(commitDiff.subtitle == "2 files · +12 −0")
        #expect(commitDiff.files.last == .init(path: "assets/icon.png", from: "assets/logo.png", binary: true, added: nil, removed: nil))

        let ranges = entries.flatMap { entry -> [TranscriptSpokenMessage.Media] in
            guard case .message(let turn, let part) = entry, turn.messageID == "m8" else { return [] }
            return part.media
        }
        if name == "01-newest-page" {
            let range = try #require(ranges.first)
            let diff = try #require(range.diff)
            #expect(range.artifact == "art_77aa0b19")
            #expect(diff.changes == .range(base: String(repeating: "c", count: 40), head: String(repeating: "d", count: 40)))
            #expect(diff.repository.host == nil && diff.repository.owner == nil)
            #expect(diff.title == "Changes in notes")
            #expect(diff.subtitle == "1 file · +2 −1")
        } else {
            #expect(ranges.isEmpty)
        }
    }

    @Test func sayDiffCardsHaveTheirHeightBeforeInsertionAndOpenTheirOwnArtifact() throws {
        let (entry, pr, commit) = try Self.pullRequest(in: Self.diffSample())
        guard case .message(let turn, let part) = entry else { return }
        let withoutMedia = try #require(TranscriptSpokenMessage(
            wire: ["type": "message", "text": part.text,
                "replyTo": ["messageId": "m1", "quote": "Did the build pass?", "verified": true]],
            position: 0, precedingToolCount: 0))
        let baseHeight = TranscriptRowView.height(entry: .message(turn, withoutMedia), width: Self.width)
        let height = TranscriptRowView.height(entry: entry, width: Self.width)
        let client = DiffClient(bytes: Data())
        let scope = ChatLinkScope(client: client)
        var opened: [String] = []
        scope.openSpokenDiff = { _, artifact in opened.append(artifact) }
        let row = Self.row(entry, height: height, scope: scope)
        let fitting = row.systemLayoutSizeFitting(CGSize(width: Self.width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let buttons = Self.elements(in: row).compactMap { $0 as? TranscriptChangeSetCard }
        #expect(buttons.count == 2)
        // A head, a rule, then a line per file up to four: the desktop's card.
        let prHeight = TranscriptChangeSetCard.height(for: try #require(pr.diff))
        let commitHeight = TranscriptChangeSetCard.height(for: try #require(commit.diff))
        #expect(prHeight == 30 + 1 + CGFloat(min(4, pr.diff?.files.count ?? 0)) * 18
            + ((pr.diff?.files.count ?? 0) > 4 ? 18 : 0) + 6)
        #expect(buttons.map { $0.bounds.height } == [prHeight, commitHeight])
        #expect(pr.height(at: 240) == prHeight && commit.height(at: 500) == commitHeight)
        #expect(height == baseHeight + prHeight + commitHeight + 2 * TranscriptRowView.stackSpacing)
        #expect(abs(fitting - height) < 0.5)
        let head = try #require(buttons.first?.subviews.compactMap { $0 as? UILabel }.first)
        #expect(head.text?.hasSuffix("\u{b7} Pull request #512") == true, "\(head.text ?? "")")
        #expect(buttons.first?.accessibilityLabel == pr.diff?.spokenLabel)
        for button in buttons { button.sendActions(for: .primaryActionTriggered) }
        #expect(opened == ["art_5e1f0a2b", "art_9c3d7e41"])
    }

    @Test func sayDiffWithoutKnownCountsShowsOnlyFileCount() throws {
        let entry = try Self.row(of: Self.message("Changes", extras: ["media": [[
            "kind": "diff", "artifact": "binary", "repo": ["name": "notes"], "range": ["base": "a", "head": "b"],
            "files": [["path": "image.png", "binary": true]],
        ] as [String: Any]]]))
        guard case .message(_, let part) = entry else { Issue.record("Expected a say row"); return }
        let diff = try #require(part.media.first?.diff)
        #expect(diff.subtitle == "1 file")
        #expect(diff.spokenLabel == "Changes in notes, 1 file. Opens the changes.")
    }

    private static func diffSample(_ name: String = "01-newest-page", version: Int = 1) throws -> [AlfonChatEntry] {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-say-diff-v\(version)")
        let bytes = try Data(contentsOf: folder.appendingPathComponent("\(name).json"))
        let body = try FedManagementClient.decodeReply(body: bytes, method: FedOperation.sessionTranscriptPage.rawValue)
        let object = try #require(TranscriptJSONNormalizer.camelize(JSONSerialization.jsonObject(with: body)) as? [String: Any])
        return try #require(object["messages"] as? [[String: Any]]).enumerated().flatMap { index, message in
            try (message["parts"] as? [[String: Any]] ?? []).enumerated()
                .filter { $1["type"] as? String == "message" }.map { place, part in
                let text = try #require(part["text"] as? String), id = try #require(message["messageId"] as? String)
                return try row(of: Self.message(text, index: place, in: index + 1, id: id, extras: part))
            }
        }
    }

    private static func pullRequest(in entries: [AlfonChatEntry]) throws
        -> (AlfonChatEntry, TranscriptSpokenMessage.Media, TranscriptSpokenMessage.Media) {
        let entry = try #require(entries.first { if case .message(let turn, _) = $0 { turn.messageID == "m2" } else { false } })
        guard case .message(_, let part) = entry, part.media.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        return (entry, part.media[0], part.media[1])
    }

    @Test func sayDiffPageFetchesAndRendersTheRenameAndBinaryFile() async throws {
        let (sample, pr, _) = try Self.pullRequest(in: Self.diffSample())
        guard case .message(var turn, let part) = sample else { throw CocoaError(.fileReadCorruptFile) }
        // Draw the sample's badge with the installed catalog; its pinned stamp may be older.
        turn.richUi = RichReplyStamp(dialect: "1.0", catalogDigest: try #require(PushAppDelegate.richUIVersion?.catalog.digest))
        let entry = AlfonChatEntry.message(turn, part)
        let store = RichReplyStore()
        _ = await store.prepare([entry], width: Self.width)
        let reply = try #require(entry.replyTurn)
        let rich = try #require(store.prepared(for: reply, entryID: entry.id, width: Self.width))
        let diff = try #require(pr.diff)
        let artifact = try #require(pr.artifact)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = URL(fileURLWithPath: "/private/tmp/say-diff-card", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for style in [UIUserInterfaceStyle.light, .dark] {
            let client = DiffClient(bytes: Data(Self.prPatch.utf8))
            let page = TranscriptSpokenDiffPage(diff: diff, artifact: artifact, client: client)
            let appearance = style == .dark ? "dark" : "light"
            let window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = style
            window.frame = CGRect(x: 0, y: 0, width: Self.width, height: 874)
            let controller = UIViewController()
            controller.view.backgroundColor = AgentPagePalette.UIColors.paper
            let previous = scene.keyWindow
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(controller, in: window)
            let height = TranscriptRowView.height(entry: entry, width: Self.width, store: store)
            let row = Self.row(entry, height: height, rich: rich, y: 86)
            controller.view.addSubview(row)
            #expect(await client.opened.isEmpty)
            try Self.export(controller.view, to: folder.appendingPathComponent("card-\(appearance).png"))

            page.loadViewIfNeeded()
            #expect(await client.opened.isEmpty)
            let nav = UINavigationController(rootViewController: page)
            window.isHidden = true
            let reader = UIWindow(windowScene: scene)
            reader.overrideUserInterfaceStyle = style
            reader.frame = window.frame
            defer { reader.isHidden = true }
            try await AppearanceProbe().show(nav, in: reader)
            for _ in 0..<100 where !Self.elements(in: page.view).contains(where: { $0 is ToolDiffView }) {
                try await Task.sleep(for: .milliseconds(10))
                nav.view.layoutIfNeeded()
                page.view.layoutIfNeeded()
            }
            #expect(await client.opened == ["art_5e1f0a2b"])
            let views = Self.elements(in: page.view)
            #expect(nav.isNavigationBarHidden)
            let bar = try #require(views.compactMap { $0 as? ToolReaderBar }.first)
            #expect((bar.arrangedSubviews.first as? UILabel)?.text == "Pull request #512 · cortexkit/occipital")
            let headings = views.compactMap { $0 as? UILabel }.filter { $0.accessibilityTraits.contains(.header) }
            let rename = try #require(headings.first { $0.accessibilityLabel == "crates/occipital-registry/ROWS.md → crates/occipital-registry/TEMPLATES.md" })
            #expect(rename.text?.replacingOccurrences(of: "\u{2060}", with: "")
                == "crates/\u{200B}occipital-registry/\u{200B}ROWS.md → crates/\u{200B}occipital-registry/\u{200B}TEMPLATES.md")
            #expect(rename.lineBreakMode == .byWordWrapping)
            let binary = try #require(headings.first { $0.accessibilityLabel == "ports/swift/OccipitalCore.xcframework/ios-arm64/liboccipital_ffi.a" })
            #expect(binary.text?.contains("s\u{2060}-\u{2060}a") == true)
            let labels = views.compactMap { ($0 as? UILabel)?.text }
            #expect(labels.contains("Binary file"))
            #expect(!labels.contains(where: { $0.contains("GIT binary patch") }))
            let toolDiffs = views.compactMap { $0 as? ToolDiffView }
            try #require(toolDiffs.count == 2)
            for box in toolDiffs {
                let scroll = try #require(box.subviews.compactMap { $0 as? UIScrollView }.first)
                #expect(scroll.contentSize.width > scroll.bounds.width)
                #expect(scroll.contentSize.height == box.bounds.height)
            }
            let renamed = Self.elements(in: toolDiffs[1]).compactMap { ($0 as? UILabel)?.text }
            #expect(renamed.contains("# Rows") && renamed.contains("# Templates"))
            #expect(renamed.contains("+") && renamed.contains("−"))
            try Self.export(nav.view, to: folder.appendingPathComponent("page-\(appearance).png"))
        }
        await store.close()
    }

    private static func export(_ view: UIView, to url: URL) throws {
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let bytes = UIGraphicsImageRenderer(bounds: view.bounds, format: format).pngData { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        try bytes.write(to: url)
        print("say diff render: \(url.path)")
    }

    @Test func sayDiffOffersTryAgainAfterAFailedArtifactRead() async throws {
        let (_, pr, _) = try Self.pullRequest(in: Self.diffSample())
        let diff = try #require(pr.diff)
        let artifact = try #require(pr.artifact)
        let client = DiffClient(bytes: Data(Self.prPatch.utf8), failFirst: true)
        let page = TranscriptSpokenDiffPage(diff: diff, artifact: artifact, client: client)
        page.loadViewIfNeeded()
        func labels() -> [String] { Self.elements(in: page.view).compactMap { ($0 as? UILabel)?.text } }
        #expect(labels().contains("Fetching from the computer"))
        page.beginAppearanceTransition(true, animated: false)
        page.endAppearanceTransition()
        defer {
            page.beginAppearanceTransition(false, animated: false)
            page.endAppearanceTransition()
        }
        #expect(await ChatScreenSupport.eventually(seconds: 3) { labels().contains("Couldn't fetch this file.") })
        let retry = try #require(Self.elements(in: page.view).compactMap { $0 as? UIButton }
            .first { $0.configuration?.title == "Try again" })
        retry.sendActions(for: .primaryActionTriggered)
        #expect(await ChatScreenSupport.eventually(seconds: 3) { labels().contains("Binary file") })
        #expect(await client.opened == [artifact, artifact])
    }

    @Test func aDiffReadRefusalShowsTheTitleWithoutTheComputersWords() async throws {
        let (_, pr, _) = try Self.pullRequest(in: Self.diffSample())
        let code = "artifact_unknown"
        let words = "COMPUTER WORDS"
        let client = ReaderFailureClient(error: ManagementCallError(message: words, code: code), offersRanges: false)
        let page = TranscriptSpokenDiffPage(diff: try #require(pr.diff), artifact: try #require(pr.artifact), client: client)
        page.loadViewIfNeeded()
        page.beginAppearanceTransition(true, animated: false)
        page.endAppearanceTransition()
        defer {
            page.beginAppearanceTransition(false, animated: false)
            page.endAppearanceTransition()
        }

        let title = "Couldn't fetch this file."
        try #require(await ChatScreenSupport.eventually(seconds: 3) { UIKitComparison.visibleTexts(in: page.view).contains(title) })
        #expect(!UIKitComparison.visibleTexts(in: page.view).contains { $0.contains(words) || $0.contains(code) })
    }

    /// The pinned phone-reader-say-diff-v1 reply has only the artifact ID; these
    /// patch excerpts stand in for the text/x-diff body returned by the artifact read.
    private static let prPatch = """
        diff --git a/crates/occipital-lang/src/geometry/layout.rs b/crates/occipital-lang/src/geometry/layout.rs
        --- a/crates/occipital-lang/src/geometry/layout.rs
        +++ b/crates/occipital-lang/src/geometry/layout.rs
        @@ -12,4 +12,5 @@ fn layout(node: &Node) -> Size {
         fn layout(node: &Node) -> Size {
        -    let width = node.width();
        +    let width = available_width(node);
        +    let padding = node.padding();
             Size::new(width, node.height())
         }
        diff --git a/crates/occipital-registry/ROWS.md b/crates/occipital-registry/TEMPLATES.md
        rename from crates/occipital-registry/ROWS.md
        rename to crates/occipital-registry/TEMPLATES.md
        --- a/crates/occipital-registry/ROWS.md
        +++ b/crates/occipital-registry/TEMPLATES.md
        @@ -1,2 +1,4 @@
        -# Rows
        +# Templates
         See the layout examples.
        +Rows and pages share the same components.
        +A page can show the complete diff.
        diff --git a/ports/swift/OccipitalCore.xcframework/ios-arm64/liboccipital_ffi.a b/ports/swift/OccipitalCore.xcframework/ios-arm64/liboccipital_ffi.a
        GIT binary patch
        literal 3
        KcmZQzVgLXD0000;
        """

    private actor DiffClient: ManagementClient {
        let bytes: Data
        let failFirst: Bool
        private(set) var opened: [String] = []

        init(bytes: Data, failFirst: Bool = false) {
            self.bytes = bytes
            self.failFirst = failFirst
        }

        func isOperationAvailable(_ method: String) async -> Bool {
            method == FedOperation.artifactRead.rawValue
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            guard method == FedOperation.artifactRead.rawValue, let id = params["artifact_id"] as? String,
                  params["offset"] as? Int == 0 else {
                throw ManagementCallError(message: "Unexpected artifact read: \(method)")
            }
            opened.append(id)
            if failFirst, opened.count == 1 { throw URLError(.networkConnectionLost) }
            return try JSONSerialization.data(withJSONObject: ["byteCount": bytes.count, "offset": 0,
                "nextOffset": bytes.count, "contentB64": bytes.base64EncodedString()])
        }
    }

    /// A tap on an alert goes to the message it told of. When the chat doesn't
    /// have that message, it goes to the newest one.
    @Test func anAlertOpensTheMessageItToldOf() async throws {
        let session = "alfonso:head"
        let lines = (1...80).map { $0 == 20 ? Self.message("Build passed.", in: 20, id: "m20",
            extras: ["callKey": "ck_say", "key": "build"])
                                             : Sample.person("line \($0)", message: $0) }
        let screen = try ChatScreenSupport.makeScreen(
            client: ChatListComputer(lines + [.chat(isWorking: false)], atOnce: 400), session: session)
        defer { screen.window.isHidden = true }
        func isInSight(_ words: String) -> Bool {
            let list: UICollectionView = screen.controller.collectionView
            return list.visibleCells.contains { cell in
                ChatScreenSupport.words(in: cell).contains { $0.contains(words) } && cell.frame.intersects(list.bounds)
            }
        }
        #expect(await ChatScreenSupport.eventually { isInSight("line 80") })
        #expect(!isInSight("Build passed."))
        screen.controller.openAgentMessage(.init(agentID: "head-a", callKey: "ck_say", sessionID: session))
        #expect(await ChatScreenSupport.eventually { isInSight("Build passed.") })
        // Neither the message's own key nor its call's id is the name it goes by.
        screen.controller.openAgentMessage(.init(agentID: "head-a", callKey: "build", sessionID: session))
        #expect(await ChatScreenSupport.eventually { isInSight("line 80") })
        screen.controller.openAgentMessage(.init(agentID: "head-a", callKey: "ck_say", sessionID: "another"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(isInSight("line 80"))
    }

    @Test func quoteControlSendsTheRepliedMessageIDAndRejectsUnverifiedWords() throws {
        let entries = try [
            Self.row(of: Self.message("Yes.", extras: ["replyTo": Self.quote])),
            Self.row(of: Self.message("No quote.", index: 4,
                                      extras: ["replyTo": ["messageId": "other",
                                          "quote": "Not verified", "verified": false] as [String: Any]])),
        ]
        let row = TranscriptRowView()
        let scope = ChatLinkScope(client: ImageClient(bytes: Data()))
        var opened: [String] = []
        scope.scrollToQuotedMessage = { opened.append($0) }
        row.render(entry: entries[0], linkScope: scope) { _ in }
        let quote = try #require(Self.elements(in: row).compactMap { $0 as? TranscriptSpokenQuoteView }.first)
        quote.sendActions(for: .primaryActionTriggered)
        #expect(opened == ["m118"])
        row.render(entry: entries[1], linkScope: scope) { _ in }
        #expect(Self.elements(in: row).allSatisfy { !($0 is TranscriptSpokenQuoteView) })
    }

    @Test(arguments: ["text", "quote", "image"])
    func measuredAndDrawnHeightsMatch(_ name: String) throws {
        let extras: [String: Any] = switch name {
        case "quote": ["replyTo": ["messageId": "m118", "quote": String(repeating: "Did the build pass? ", count: 15), "verified": true]]
        case "image": ["media": [Self.image]]
        default: [:]
        }
        let entry = try Self.row(of: Self.message("The build passed.", extras: extras))
        let height = TranscriptRowView.height(entry: entry, width: Self.width)
        let row = Self.row(entry, height: height)
        let fitting = row.systemLayoutSizeFitting(CGSize(width: Self.width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(fitting - height) < 0.5)
        if name == "image" {
            let image = try #require(Self.elements(in: row).compactMap { $0 as? TranscriptSpokenImageView }.first)
            #expect(image.bounds.height == 180)
            #expect(image.bounds.width == 370)
        }
    }

    /// One recycled row shows a picture, another message, then the picture
    /// again, as it does while the reader scrolls. The picture is fetched once,
    /// also when two rows want it at the same time.
    @Test func aPictureScrolledAwayAndBackIsDownloadedOnce() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 1_280, height: 720), format: format).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1_280, height: 720))
        }
        let reads = ArtifactReads(bytes: bytes)
        let scope = ChatLinkScope(client: reads)
        let photo = try Self.row(of: Self.message("Here's the preview.", extras: ["media": [Self.image]]))
        let text = try Self.row(of: Self.message("The build passed.", index: 4, in: 3, id: "text"))
        let height = TranscriptRowView.height(entry: photo, width: Self.width)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)

        try await AppearanceProbe.withWindow(in: scene, make: { UIViewController() }) { window, controller in
            let rows = [CGFloat.zero, height].map { TranscriptRowView(frame: CGRect(x: 0, y: $0, width: Self.width, height: height)) }
            rows.forEach(controller.view.addSubview)
            var opened: [Data] = []
            for pass in 1...3 {
                for row in rows {
                    row.render(entry: photo, linkScope: scope, onSelectImage: { source, _ in opened.append(source.bytes) }) { _ in }
                }
                window.layoutIfNeeded()
                window.layoutIfNeeded()
                let pictures = rows.flatMap(Self.elements(in:)).compactMap { $0 as? TranscriptSpokenImageView }
                try #require(pictures.count == 2)
                try #require(await WatchTestSupport.eventually { pictures.allSatisfy { $0.pictureView.image != nil } })
                for picture in pictures {
                    #expect(picture.bounds.height == 180, "the row's height changed")
                    let drawn = try #require(picture.pictureView.image?.cgImage)
                    #expect(CGFloat(drawn.width) <= picture.bounds.width * window.screen.scale + 1)
                    #expect(CGFloat(drawn.height) <= picture.bounds.height * window.screen.scale + 1)
                    picture.sendActions(for: .primaryActionTriggered)
                }
                #expect(opened.count == pass * 2 && opened.allSatisfy { $0 == bytes }, "the viewer opens the original")
                for row in rows { row.render(entry: text, linkScope: scope) { _ in } }
                window.layoutIfNeeded()
            }
        }
        #expect(await reads.count == 1)
    }

    @Test func exportsRendersWithAndWithoutTheWorkAt402Points() async throws {
        let digest = try #require(PushAppDelegate.richUIVersion?.catalog.digest)
        let rich = Self.message("""
            The build passed. <Badge tone="success">1,649 tests</Badge>

            <LinkCard href="https://example.com/results" title="Build results" />
            """, extras: ["richUi": ["dialect": "1.0", "catalogDigest": digest]])
        // Every say call has its own id, as a provider gives it: the chat
        // keys a message's row by it.
        let quote = Self.message("Yes, every check passed.", index: 6, in: 3, id: "quote", extras: ["replyTo": Self.quote])
        let photo = Self.message("Here's the preview.", index: 7, in: 4, id: "photo", extras: ["media": [Self.image]])
        let chips: [[String: Any]] = [
            ["kind": "video", "artifact": "video", "title": "Build recording"],
            ["kind": "file", "artifact": "file", "name": "results.txt"],
            ["kind": "link", "url": "https://example.com/results"],
            ["kind": "diff", "artifact": "diff", "repo": ["name": "reader"], "added": 12, "removed": 3,
             "range": ["base": "abc1234", "head": "def5678"],
             "files": [["path": "results.txt", "added": 12, "removed": 3]]],
        ]
        let attachments = Self.message("The build outputs:", index: 8, in: 5, id: "chips", extras: ["media": chips])
        var person = Sample.person("Did the build pass?", message: 1)
        person.raw["message"] = "m118"
        let image = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 360)).image { context in
            let colors = [UIColor.systemIndigo.cgColor, UIColor.systemTeal.cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) else { return }
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 640, y: 360), options: [])
            ("Build preview" as NSString).draw(at: CGPoint(x: 32, y: 280), withAttributes: [
                .font: UIFont.systemFont(ofSize: 44, weight: .semibold), .foregroundColor: UIColor.white,
            ])
        }
        let scope = ChatLinkScope(client: ImageClient(bytes: try #require(image.pngData())))
        let messages = [Self.message("The build passed."), Self.message("All 1,649 tests are green.", index: 4)]
        let prose = Sample.passage("This prose is work.", message: 2, part: 5, final: false)
        let folder = URL(fileURLWithPath: "/private/tmp/alfonso-say-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for style in [UIUserInterfaceStyle.light, .dark] {
            let appearance = style == .dark ? "dark" : "light"
            for (mode, values) in [("Full", ChatTranscriptFixture.everything), ("Simple", ChatTranscriptFixture.messagesOnly)] {
                let entries = await Self.entries([person, rich, quote, photo, attachments], values: values)
                let store = RichReplyStore()
                _ = await store.prepare(entries, width: Self.width)
                let richEntry = try #require(entries.first { $0.replyTurn?.richUi != nil })
                let turn = try #require(richEntry.replyTurn)
                let prepared = try #require(store.prepared(for: turn, entryID: richEntry.id, width: Self.width))
                #expect(prepared.height > 0 && !prepared.plainTextOnly)
                #expect(prepared.segments.contains { if case .block = $0 { return true }; return false })
                try await Self.render(entries, mode: mode, style: style, store: store, scope: scope,
                    to: folder.appendingPathComponent("\(mode.lowercased())-\(appearance).png"))
                await store.close()
            }
            let entries = await Self.entries([person] + messages + [prose], values: ChatTranscriptFixture.messagesOnly)
            #expect(entries.count == 3)
            try await Self.render(entries, mode: "Simple", style: style, store: nil, scope: scope,
                to: folder.appendingPathComponent("simple-chat-\(appearance).png"))
        }
    }

    private static func render(_ entries: [AlfonChatEntry], mode: String, style: UIUserInterfaceStyle,
                               store: RichReplyStore?, scope: ChatLinkScope, to file: URL) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        let controller = UIViewController()
        controller.view.backgroundColor = AgentPagePalette.UIColors.paper
        let previous = scene.keyWindow
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(controller, in: window)
        let heading = UILabel(frame: CGRect(x: 0, y: 45, width: width, height: 34))
        heading.text = mode
        heading.textAlignment = .center
        heading.textColor = AgentPagePalette.UIColors.ink
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        controller.view.addSubview(heading)
        var y: CGFloat = 86
        for entry in entries {
            let height = TranscriptRowView.height(entry: entry, width: width, store: store)
            let rich = entry.replyTurn.flatMap { store?.prepared(for: $0, entryID: entry.id, width: width) }
            controller.view.addSubview(row(entry, height: height, rich: rich, scope: scope, y: y))
            y += height
        }
        #expect(y < window.bounds.height)
        let images = elements(in: controller.view).compactMap { $0 as? TranscriptSpokenImageView }
        for _ in 0..<100 where images.contains(where: { $0.pictureView.image == nil }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(images.allSatisfy { $0.pictureView.image != nil })
        controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let bytes = UIGraphicsImageRenderer(bounds: controller.view.bounds, format: format).pngData { _ in
            controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        try bytes.write(to: file)
        print("say render: \(file.path)")
    }

    private static func row(_ entry: AlfonChatEntry, height: CGFloat, rich: RichReplyPrepared? = nil,
                            scope: ChatLinkScope? = nil, y: CGFloat = 0) -> TranscriptRowView {
        let row = TranscriptRowView(frame: CGRect(x: 0, y: y, width: width, height: height))
        row.render(entry: entry, linkScope: scope, rich: rich) { _ in }
        row.layoutIfNeeded()
        row.layoutIfNeeded()
        return row
    }

    private static func elements(in root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap(elements(in:))
    }

    private actor ArtifactReads: ManagementClient {
        nonisolated let computerID: String? = "studio"
        private let bytes: Data
        private(set) var count = 0

        init(bytes: Data) { self.bytes = bytes }

        func isOperationAvailable(_ method: String) async -> Bool {
            method == FedOperation.artifactRead.rawValue
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if method == FedOperation.artifactRead.rawValue { count += 1 }
            return try JSONSerialization.data(withJSONObject: ["byteCount": bytes.count, "offset": 0,
                "nextOffset": bytes.count, "contentB64": bytes.base64EncodedString()])
        }
    }

    private struct ImageClient: ManagementClient {
        let bytes: Data

        func isOperationAvailable(_ method: String) async -> Bool {
            method == FedOperation.artifactRead.rawValue
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try JSONSerialization.data(withJSONObject: ["byteCount": bytes.count, "offset": 0,
                "nextOffset": bytes.count, "contentB64": bytes.base64EncodedString()])
        }
    }
}
