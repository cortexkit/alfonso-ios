import Foundation
import SubcFed
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct SheetRestyleTests {
    @Test func readersUsePaperCardsAndOwnBars() throws {
        // The call page draws its own header (close, title, facts and tabs), so
        // only the other two readers use the shared bar.
        let callPage = "Alfonso/Chat/ToolCallDetailView.swift"
        let barReaders = [
            "Alfonso/Chat/ToolPage.swift",
            "Alfonso/Chat/TranscriptSpokenDiffPage.swift",
        ]
        let toolReaders = [callPage] + barReaders
        let toolBar = "Alfonso/Chat/ToolReaderBar.swift"
        let notesPath = "Alfonso/Reviews/ReviewNotesViews.swift"
        let choicesPath = "Alfonso/Pages/PageContentView.swift"
        let paths = [
            "Alfonso/Chat/ChatHistorySearchScreen.swift",
            "Alfonso/Chat/SystemPromptRow.swift",
            notesPath,
            "Alfonso/Reviews/ReviewHistoryViews.swift",
            choicesPath,
        ] + toolReaders + [toolBar]
        let forbidden = #"\b(?:List|Form|NavigationLink|Picker)\s*[({]|\b(?:ToolbarItem|UIBarButtonItem)\b|\.pickerStyle\s*\(\s*\.segmented|\.(?:confirmationDialog|alert|searchable)\s*\(|style:\s*\.(?:insetGrouped|grouped)|design:\s*\.serif|\.navigationTitle\s*\("#
        let root = TestFolders.repository
        func read(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        for path in paths {
            let source = try read(path)
            try #require(!source.isEmpty, "Scanned no source at \(path)")
            #expect(source.range(of: forbidden, options: .regularExpression) == nil, "Stock sheet chrome in \(path)")
            #expect(!source.contains("Color(red:") && !source.contains("UIColor(red:"), "Use the adaptive palette in \(path)")
            if toolReaders.contains(path) || path == toolBar {
                #expect(!source.contains("UIHostingController") && !source.contains("UIHostingConfiguration"),
                        "Use UIKit for the tool reader in \(path)")
            }
            if barReaders.contains(path) {
                #expect(source.contains("ToolReaderBar.install(in: view, title:"), "Use the shared bar in \(path)")
            }
            if toolReaders.contains(path) {
                #expect(source.contains("navigationController?.setNavigationBarHidden(true, animated: false)"),
                        "Hide the navigation bar in \(path)")
            }
        }
        let bar = try read(toolBar)
        #expect(bar.contains("done.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)"))
        let tool = try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: root.appendingPathComponent(callPage))
        #expect(tool.contains("isSelectable = true"))
        #expect(tool.contains("pageButton(symbol: \"xmark\", name: \"Close\", action: #selector(closePage))"),
                "The call page closes from its own header")
        let choices = try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: root.appendingPathComponent(choicesPath))
        #expect(choices.contains("view.accessibilityLabel = \"View\""))
        #expect(choices.contains("config.cornerStyle = .capsule"))
        #expect(choices.contains("[.button, .selected]"))
        let notes = try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: root.appendingPathComponent(notesPath))
        #expect(notes.contains("section(\"Not sent\")"))
        #expect(notes.contains(".Reviews.notesSentTo(name: model.target.agentName.map { names.mark($0, as: model.target.agentID) })"))
        #expect(notes.contains("label.accessibilityTraits.insert(.header)"))
    }

    @Test func toolReaderBarInvokesDoneAndUsesAdaptiveInkAndPaper() throws {
        let parent = UIView()
        var dismissed = false
        let bar = ToolReaderBar.install(in: parent, title: "Patch") { dismissed = true }
        let heading = try #require(bar.arrangedSubviews.first as? UILabel)
        #expect(heading.text == "Patch")
        #expect(heading.accessibilityTraits.contains(.header))
        let done = try #require(bar.arrangedSubviews.last as? UIButton)
        #expect(done.configuration?.title == "Done")
        #expect(done.configuration?.cornerStyle == .capsule)
        #expect(done.configuration?.baseBackgroundColor == AgentPagePalette.UIColors.ink)
        #expect(done.configuration?.baseForegroundColor == AgentPagePalette.UIColors.paper)
        done.sendActions(for: .touchUpInside)
        #expect(dismissed)
    }

    @Test func lightAndDarkSheetRenders() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            try await searchRenders(style)
            try await reviewRenders(style)
            try await pageRenders(style)
        }
    }

    private func searchRenders(_ style: UIUserInterfaceStyle) async throws {
        let query = "lighthouse"
        let ready = MagicContextFakeClient()
        ready.script(.contextSearch, [.reply(try searchReply())])
        let empty = MagicContextFakeClient()
        empty.script(.contextSearch, [.reply(try ChatSearchSamples.reply("context.search/no-hits.json"))])
        let failed = MagicContextFakeClient()
        failed.script(.contextSearch, [.refusal(URLError(.networkConnectionLost))])
        let clients: [(String, any ManagementClient, String)] = [
            ("search-idle", ready, ""), ("search-results", ready, query),
            ("search-empty", empty, query), ("search-loading", SheetLoadingClient(), query),
            ("search-failed", failed, query),
        ]
        for (name, client, text) in clients {
            let model = ChatHistorySearch(client: client, runner: "pi", harness: "pi", session: "s", availability: ChatSearchAvailability())
            // The page takes its search with it when it goes, so the picture waits for the answer while the page stands.
            let answers = name != "search-idle" && name != "search-loading"
            try await draw(ChatHistorySearchScreen(search: model, agentName: "Alfonso", openNewest: {}, initialQuery: text),
                           name: name, style: style, when: { !answers || (model.state != .idle && model.state != .loading) })
            switch name {
            case "search-idle": #expect(model.state == .idle)
            case "search-results": #expect(model.state == .ready && model.hits.count == 2)
            case "search-empty": #expect(model.state == .ready && model.hits.isEmpty)
            case "search-loading": #expect(model.state == .loading)
            default: #expect(model.state == .failed)
            }
        }
    }

    private func searchReply() throws -> Data {
        var response = try #require(ChatSearchSamples.object("mc-app-read-samples-v2/context.search/hits.json")["response"] as? [String: Any])
        response["hits"] = [
            ["message_id": "m1", "role": "assistant", "at_ms": 1_793_490_000_000 as Int64,
             "snippet": "I kept the lighthouse notes beside the harbour sketches.", "match_ranges": [[11, 21]]],
            ["message_id": "m2", "role": "user", "at_ms": 1_793_400_000_000 as Int64,
             "snippet": "Can we keep the lighthouse a little warmer in the evening?", "match_ranges": [[16, 26]]],
        ].map { hit -> [String: Any] in
            var hit = hit
            hit["session"] = ["runner": "pi", "harness": "pi", "session": "s"]
            hit["source"] = "message"
            return hit
        }
        return try JSONSerialization.data(withJSONObject: response)
    }


    @Test func reviewAccessibilityAndRenderMatrix() async throws {
        for style: UIUserInterfaceStyle in [.light, .dark] {
            try await reviewRenders(style, reference: true)
        }
    }

    @Test func reviewsAtAccessibilityExtraLargeMatchTheirReferences() async throws {
        for style: UIUserInterfaceStyle in [.light, .dark] {
            try await reviewRenders(style, reference: true, category: .accessibilityExtraLarge)
        }
    }

    @Test func unchangedReviewDoesNotApplyOrReconfigure() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let (model, review) = try ReviewsLaunchFixture.fixture(automaticallyReadsReview: false)
        await model.open()
        let screen = try #require(model.screen)
        try #require(model.phase == .ready)
        let fixed = Date(timeIntervalSince1970: 1_800_000_043)
        let reader = ReviewReaderSurface(model: model, source: false, clock: ReviewMinuteClock(now: { fixed }))
        try await AppearanceProbe.withWindow(in: scene, make: { reader }) { window, _ in
            #expect(model.file.utf8.count == 60_000 && review.notes.count == 100 && review.rounds.count == 20)
            window.layoutIfNeeded()
            for _ in 0..<100 where !reader.markdownLayoutComplete { try await Task.sleep(for: .milliseconds(25)) }
            try #require(reader.markdownLayoutComplete)
            #expect(reader.markdownFirstRowsMeasured < model.blocks.count / 4)
            // Publish the first review after the unmarked document has laid out. The
            // observer's queued refresh cannot run until the main actor yields.
            try #require(model.review == nil)
            screen.adopt(review)
            try #require(model.review == review)
            // Measure the reader only after it has applied the review already in the model.
            reader.refresh()
            window.layoutIfNeeded()
            let (snapshots, cells, views) = (reader.snapshotsApplied, reader.cellsConfigured, reader.viewsConfigured)
            #expect(snapshots > 0 && cells > 0 && views > 0)
            screen.adopt(review)
            reader.refresh()
            window.layoutIfNeeded()
            #expect(reader.snapshotsApplied == snapshots)
            #expect(reader.cellsConfigured == cells)
            #expect(reader.viewsConfigured == views)
            let list = try #require(reader.view.subviews.compactMap { $0 as? ChatSideList }.first)
            #expect(list.frame.maxY == reader.view.bounds.maxY)
            list.scrollToEnd()
            window.layoutIfNeeded()
            #expect(WindowAccessibilityTree.elements(in: window).contains { $0.accessibilityValue?.contains("section 800.") == true })
        }
    }

    @Test func appendingMeasuredReviewRowsKeepsExistingCellsAndAccessibilityOrder() async throws {
        let list = ChatSideList()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIViewController()
        host.view = list
        try await AppearanceProbe.withWindow(in: scene, make: { host }) { window, _ in
            @MainActor func rows(_ range: Range<Int>) -> [ChatSideRow] {
                range.map { number in
                    ChatSideRow(id: "review-line-\(number)", height: 60) {
                        let label = UILabel()
                        label.text = "Review line \(number)"
                        return label
                    }
                }
            }
            list.replace(with: rows(0..<20))
            window.layoutIfNeeded()
            let path = IndexPath(item: 0, section: 0)
            let first = try #require(list.cellForItem(at: path))
            let frame = first.frame
            let configurations = list.rowsConfigured
            list.appendMeasuredRows(rows(20..<40))
            list.layoutIfNeeded()
            #expect(list.cellForItem(at: path) === first)
            #expect(first.frame == frame)
            #expect(list.rowsConfigured == configurations)
            #expect(list.numberOfItems(inSection: 0) == 40)
            #expect(list.accessibilityScroll(.down))
            let visible = WindowAccessibilityTree.elements(in: window).compactMap { element in
                element.accessibilityLabel?.split(separator: " ").last.flatMap { Int($0) }
            }
            #expect(!visible.isEmpty && visible == visible.sorted())
            list.scrollToEnd()
            list.layoutIfNeeded()
            #expect(WindowAccessibilityTree.elements(in: window).last?.accessibilityLabel == "Review line 39")
        }
    }

    @Test func anOpenReviewSheetRelaysOutTextWhenAccessibilitySizeChanges() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = try await reviewModel(sent: true)
        let controller = ReviewNotesList(model: model, openMark: { _ in }, close: {})
        try await AppearanceProbe.withWindow(in: scene, category: .large, make: { controller }) { window, _ in
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            let normal = try #require(UIKitComparison.accessibility(in: window).first { $0.label == "Notes" }?.frame)
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            let larger = try #require(UIKitComparison.accessibility(in: window).first { $0.label == "Notes" }?.frame)
            #expect(larger.height > normal.height)
            #expect(window.rootViewController?.children.first === controller)
            #expect(controller.view.window === window)
        }
    }

    private func reviewRenders(_ style: UIUserInterfaceStyle, reference: Bool = false,
                               category: UIContentSizeCategory = .large) async throws {
        func show(_ controller: UIViewController, name: String) async throws {
            if reference { try await captureReview(controller, name: name, style: style, category: category) }
            else { try await draw(controller, name: name, style: style) }
        }
        let empty = try await reviewModel(sent: false)
        try await show(ReviewNotesList(model: empty, openMark: { _ in }, close: {}), name: "notes-empty")
        if reference {
            try await show(ReviewReaderSurface(model: empty, source: false), name: "reader-empty")
            let unavailable = ReviewReaderModel(path: ReviewVectors.path, file: empty.file, sha256: empty.sha256,
                computerID: empty.computerID, target: empty.target, client: SheetLoadingClient(),
                services: ReviewServices(drafts: nil, reads: nil))
            try await show(ReviewReaderSurface(model: unavailable, source: false), name: "reader-unavailable")
            let stores = ReviewServices(drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")), reads: nil)
            let failures: [(String, any ManagementClient)] = [
                ("checking", SheetPendingReviewClient(reply: .checking)),
                ("failed", SheetPendingReviewClient(reply: .failed)),
                ("declined", SheetPendingReviewClient(reply: .declined)),
            ]
            for (state, client) in failures {
                let reader = ReviewReaderModel(document: .attachment(artifact: "art_fixture", ask: "ask_fixture"),
                    file: empty.file, sha256: empty.sha256, computerID: empty.computerID, target: empty.target,
                    client: client, computerName: "Studio", services: stores)
                try await show(ReviewReaderSurface(model: reader, source: false), name: "reader-\(state)")
            }
            let long = try ReviewsLaunchFixture.model()
            try await show(ReviewReaderSurface(model: long, source: false), name: "reader-history")
            try #require(long.review?.notes.count == 100)
            try #require(long.review?.rounds.count == 20)
            try await show(ReviewNotesList(model: long, openMark: { _ in }, close: {}), name: "notes-long")
        }
        let model = try await reviewModel(sent: true)
        try model.save(ReviewNoteDraft(kind: .comment, text: "Keep the harbour sketch beside the plan."))
        try await show(ReviewNotesList(model: model, openMark: { _ in }, close: {}), name: "notes")
        if reference {
            try await show(ReviewReaderSurface(model: model, source: false), name: "reader-markdown")
            try await show(DocumentReaderPage(title: "Report.html", mime: "text/html", digest: "HTML", noun: "file",
                reading: .source(model.file, line: nil), review: model), name: "document-page-review")
            let client = ReviewTestClient([.data(try AttachmentVectors.stat()), .data(AttachmentVectors.bytes), .data(AttachmentVectors.noReviews)])
            let ref = AskAttachmentRef.artifact(AttachmentVectors.artifact)
            let attachment = OpenAskAttachment(ref: ref, title: "Design notes.md", mime: "text/markdown", digest: "Markdown")
            let reader = AskAttachmentReaderState(model: AskListViewModel(clients: [client]), requestID: AttachmentVectors.ask,
                items: [attachment], opening: ref, reviewTarget: AttachmentVectors.target)
            try await show(AskAttachmentReaderController(reader: reader), name: "attachment-pager-review")
        }
        for kind in ReviewNoteKind.written {
            let draft = ReviewNoteDraft(kind: kind, anchor: try ReviewVectors.anchor(),
                                        text: kind == .change ? nil : "Could we keep this simpler?",
                                        replacement: kind == .change ? "two phases" : nil)
            try await show(ReviewNoteComposer(model: model, draft: draft, close: {}), name: "note-compose-\(kind.rawValue)")
        }
        try await show(ReviewNoteComposer(model: model, draft: ReviewNoteDraft(kind: .comment), close: {}), name: "note-compose-empty")
        try await show(ReviewNoteThread(model: model, noteID: "n2", close: {}), name: "note-thread")
        try await show(ReviewNoteThread(model: model, noteID: "missing", close: {}), name: "note-thread-missing")
        let note = try #require(model.review?.notes.first { $0.id == "n2" })
        #expect(model.saveReply(to: note, text: "Can we simplify it?"))
        await model.send()
        let draft = try #require(model.threadEdits.replies.first)
        #expect(model.issue(for: .reply(draft.id)) == "This note was removed, so the reply can't be sent.")
        try await show(ReviewNoteThread(model: model, noteID: "n2", close: {}), name: "note-thread-failed")

        let version = try #require(model.history?.versions.first)
        for mode in [ReviewVersionPage.Mode.asItWas, .changes] {
            try await show(ReviewVersionPage(model: model, versionID: version.id, focus: nil, close: {}, initialMode: mode),
                           name: mode == .asItWas ? "version" : "version-changes")
        }
        try await show(ReviewVersionPage(model: model, versionID: -1, focus: nil, close: {}), name: "version-missing")
        for state in ["loading", "failed"] {
            let pending = try await reviewModel(sent: true, snapshotState: state)
            let version = try #require(pending.history?.versions.first)
            try await show(ReviewVersionPage(model: pending, versionID: version.id, focus: nil, close: {}), name: "version-\(state)")
        }
    }

    private func captureReview(_ controller: UIViewController, name: String, style: UIUserInterfaceStyle,
                               category: UIContentSizeCategory) async throws {
        let scales = name.hasPrefix("note") || name.hasPrefix("version")
        let enlarged = category == .accessibilityExtraLarge
        let selected = ProcessInfo.processInfo.environment["ALFONSO_REVIEWS_STATES"]?.split(separator: ",").map(String.init)
        let capturesThisState = (!enlarged || scales) && (selected?.contains(name) ?? true)
        if !capturesThisState && name != "reader-history" { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let liveWindow = try #require(scene.keyWindow)
        let liveRoot = liveWindow.rootViewController
        try await AppearanceProbe.withWindow(in: scene, style: style, category: scales ? category : .large, make: { controller }) { window, _ in
            let expected = ProcessInfo.processInfo.environment["ALFONSO_REVIEWS_GEOMETRY"]
            @MainActor func geometry() -> String { "\(Int(window.bounds.width))x\(Int(window.bounds.height))" }
            if let expected {
                for _ in 0..<100 where geometry() != expected { try await Task.sleep(for: .milliseconds(50)) }
                try #require(geometry() == expected)
            }
            try await Task.sleep(for: .milliseconds(800))
            try #require(window !== liveWindow && liveWindow.rootViewController === liveRoot,
                         "A review picture replaced the live app screen")
            window.layoutIfNeeded()
            try compareReview(controller, in: window, geometry: geometry(), name: name, style: style,
                              category: category, enlarged: enlarged, capturesThisState: capturesThisState)
        }
        #expect(scene.keyWindow === liveWindow && liveWindow.rootViewController === liveRoot)
    }

    private func compareReview(_ controller: UIViewController, in window: UIWindow, geometry: String, name: String,
                               style: UIUserInterfaceStyle, category: UIContentSizeCategory, enlarged: Bool,
                               capturesThisState: Bool) throws {
        guard capturesThisState else { return }
        let stem = "\(name)-\(geometry)-\(style == .dark ? "dark" : "light")" + (enlarged ? "-axl" : "")
        let references = TestFolders.fixtures.appendingPathComponent("uikit-port/reviews")
        let artifacts = UIKitComparison.ReviewArtifacts(area: "reviews").folder
        let writing = ProcessInfo.processInfo.environment["ALFONSO_REVIEWS_CAPTURE"] == "after"
        let review = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("diff"),
            referencePNGFolder: writing ? artifacts.appendingPathComponent("before") : nil)
        let captured = try UIKitComparison.capture(window)
        try #require(!captured.accessibility.isEmpty, "No accessibility elements for \(stem)")
        if writing {
            let after = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("after"))
            try captured.writeAccessibility(to: after.folder, named: stem)
            try after.writeReferencePNG(captured.png, named: stem)
        }
        let viewport = window.bounds
        let wholeWordReflow = enlarged && geometry == "402x874"
            && (name.hasPrefix("note-compose-") || ["note-thread", "note-thread-failed"].contains(name))
        let select: (([UIKitComparison.Element]) -> [UIKitComparison.Element])?
        if wholeWordReflow {
            select = { elements in
                // The original narrow bar split the action titles inside words.
                // Compare all other fields and the unchanged body relative to the bar.
                let barBottom = elements.prefix(3).compactMap(\.frame?.maxY).max() ?? 0
                return elements.enumerated().map { index, original in
                    var element = original
                    element.frame = index < 3 ? nil : original.frame?.offsetBy(dx: 0, dy: -barBottom)
                    return element
                }
            }
        } else if ["notes-long", "reader-history"].contains(name) {
            select = { elements in
                // SwiftUI also exposes prefetched rows below the window. The history
                // strip's horizontally scrollable chips are part of the comparison.
                elements.filter { item in
                    item.frame.map { $0.maxY > viewport.minY && $0.minY < viewport.maxY } ?? true
                }.enumerated().map { index, original in
                    var item = original
                    item.readingOrder = index
                    return item
                }
            }
        } else { select = nil }
        let differences = try UIKitComparison.compare(window, referenceIn: references, named: stem, review: review,
            capture: captured, select: select)
        #expect(differences.isEmpty, "\(stem): \(differences.joined(separator: "; "))")
        if wholeWordReflow { checkWholeActionWords(in: controller.view, category: category, stem: stem) }
        checkReviewTaps(in: controller.view, window: window, clip: window.bounds, stem: stem)
    }

    private func checkWholeActionWords(in view: UIView, category: UIContentSizeCategory, stem: String) {
        if let button = view as? PaperButton, button.symbol == nil {
            for word in button.title.split(whereSeparator: \.isWhitespace) {
                let width = PaperButton.size(for: String(word), width: .greatestFiniteMagnitude, category: category,
                                            style: button.style).width
                #expect(button.bounds.width >= width, "\(stem): \(button.title) splits \(word)")
            }
        }
        for child in view.subviews { checkWholeActionWords(in: child, category: category, stem: stem) }
    }

    private func checkReviewTaps(in view: UIView, window: UIWindow, clip: CGRect, stem: String) {
        guard !view.isHidden, view.isUserInteractionEnabled, view.alpha > 0.01 else { return }
        let frame = view.convert(view.bounds, to: window)
        let visible = frame.intersection(clip)
        if let send = view as? ReviewControl, send.accessibilityLabel == "Add reply", !send.isEnabled, !visible.isEmpty {
            let ink = send.subviews.compactMap { $0 as? UIImageView }.first { !$0.isHidden }
            #expect(ink?.alpha == 1 && ink?.tintColor == PaperPalette.amber, "\(stem): inactive answer plus keeps its amber ink")
            #expect(!send.accessibilityActivate(), "\(stem): an empty answer must not be added")
        }
        let acceptsInput = (view as? UIControl)?.isEnabled == true
            || (view as? UITextView)?.isEditable == true || view is ReviewSelectionTextView
        if acceptsInput, !visible.isEmpty, frame.width > 0, frame.height > 0 {
            let centre = CGPoint(x: frame.midX, y: frame.midY)
            if visible.contains(centre) {
                let hit = window.hitTest(centre, with: nil)
                // Scrolling prose continues behind the floating notes bar. Only
                // the bar takes a tap where its opaque card covers the passage.
                var coveringBar: UIView? = hit
                while coveringBar != nil, !(coveringBar is ReviewNotesBar) { coveringBar = coveringBar?.superview }
                let coveredByBar = view is ReviewSelectionTextView
                    && coveringBar.map { $0.convert($0.bounds, to: window).contains(centre) } == true
                if !coveredByBar {
                    #expect(hit?.isDescendant(of: view) == true, "\(stem): \(view.accessibilityLabel ?? String(describing: type(of: view))) is covered at \(centre)")
                }
            }
        }
        for child in view.subviews {
            checkReviewTaps(in: child, window: window, clip: view.clipsToBounds ? visible : clip, stem: stem)
        }
    }

    func reviewModel(sent: Bool, snapshotState: String = "ready") async throws -> ReviewReaderModel {
        let old = "We ship in three phases.\n\nFix teh typo.\n"
        let bytes = Data(old.utf8)
        let sha = PageStandIn.sha256(bytes)
        var receipt = try #require(JSONSerialization.jsonObject(with: ReviewVectors.data("open-with-three-notes.json", ["open", "reply"])) as? [String: Any])
        var review = try #require(receipt["review"] as? [String: Any])
        var rounds = try #require(review["rounds"] as? [[String: Any]])
        rounds[0]["version"] = sha
        rounds[0]["createdAtMs"] = 1_793_400_000_000 as Int64
        rounds[0]["hasSnapshot"] = true
        rounds[0]["snapshot"] = ["state": "stored", "artifactId": "art_sheet", "sha256": sha, "sizeBytes": bytes.count]
        review["rounds"] = rounds
        var notes = try #require(review["notes"] as? [[String: Any]])
        notes[1]["replies"] = [
            ["id": "r1", "author": ["kind": "agent", "id": "ada"], "text": "The first phase checks the harbour lighting. We can combine the other two.", "createdAtMs": "<served-at>"],
            ["id": "r2", "author": ["kind": "user"], "text": "Yes, two phases would read more clearly.", "createdAtMs": "<served-at>"],
        ]
        review["notes"] = notes
        receipt["review"] = review
        let client = SheetReviewClient(receipt: try JSONSerialization.data(withJSONObject: receipt),
                                       bytes: bytes, snapshotState: snapshotState)
        let services = ReviewServices(drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")),
                                      reads: try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json")))
        services.start { _ in client }
        let model = ReviewReaderModel(path: ReviewVectors.path, file: "We ship in two phases.\n\nFix the typo.\n",
                                      sha256: ReviewVectors.sha, computerID: ReviewVectors.computer,
                                      target: ReviewTarget(agentID: "<head-agent-id>", agentName: "Ada"),
                                      client: client, computerName: "Studio", services: services)
        await model.open()
        if sent {
            for draft in try ReviewVectors.openNotes() { try model.save(draft) }
            await model.send()
            #expect(model.review?.notes.count == 3)
        }
        return model
    }

    private func pageRenders(_ style: UIUserInterfaceStyle) async throws {
        for state in ["source", "loading", "failed", "ready"] {
            let html = Data("<!doctype html><meta name='color-scheme' content='light dark'><title>Report</title><body style='font:17px system-ui;padding:20px'><h1>The harbour</h1><p>The lighthouse notes are ready for review.</p></body>".utf8)
            var manifest = try #require(JSONSerialization.jsonObject(with: PageStandIn.manifestJSON()) as? [String: Any])
            var files = try #require(manifest["files"] as? [String: Any])
            files["index.html"] = ["artifact": "art_entry01", "sha256": PageStandIn.sha256(html), "size": html.count, "mime": "text/html"]
            manifest["files"] = files
            let client = PageArtifactClient()
            client.state.withLock {
                $0.artifacts["art_manifest01"] = try? JSONSerialization.data(withJSONObject: manifest)
                $0.artifacts["art_entry01"] = html
            }
            if state == "loading" { client.state.withLock { $0.holdStats = true } }
            if state == "failed" { client.state.withLock { $0.pageBundleResult = .failure(URLError(.networkConnectionLost)) } }
            let model = PageViewModel(path: "/Projects/Harbour/report.html", session: PageSession(harness: "pi", session: "s"),
                                      client: client, computerName: "Studio", phoneLockedDown: false)
            if state != "source" { model.showPage() }
            try await draw(DocumentReaderPage(title: "Report.html", mime: "text/html", digest: "HTML", noun: "file",
                reading: .source("<!doctype html>\n<title>Report</title>\n<h1>The harbour</h1>", line: nil), page: model),
                name: "page-\(state)", style: style)
            switch state {
            case "ready": #expect(model.phase == .ready)
            case "loading": #expect(model.phase == .preparing)
            case "failed":
                if case .failed = model.phase {} else { Issue.record("Expected a failed page, got \(model.phase)") }
            default: #expect(model.mode == .source)
            }
            model.showSource()
            client.state.withLock { $0.holdStats = false }
        }
    }

    private func draw<V: View>(_ view: V, name: String, style: UIUserInterfaceStyle) async throws {
        try await draw(UIHostingController(rootView: view), name: name, style: style)
    }

    private func draw(_ controller: UIViewController, name: String, style: UIUserInterfaceStyle,
                      when ready: @MainActor () async -> Bool = { true }) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .seconds(1))
        try await ReviewVectors.waitUntil(ready)
        window.layoutIfNeeded()
        #expect(window.traitCollection.userInterfaceStyle == style)
        var layout: [String] = ["Appearance: \(style == .dark ? "dark" : "light")"]
        checkTextLayout(in: window, window: window, lines: &layout)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000)
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suffix = style == .dark ? "dark" : "light"
        try data.write(to: directory.appendingPathComponent("\(name)-\(suffix).png"), options: .atomic)
        try layout.joined(separator: "\n").write(to: directory.appendingPathComponent("\(name)-\(suffix).layout.txt"),
                                                atomically: true, encoding: .utf8)
    }

    private func checkTextLayout(in view: UIView, window: UIWindow, lines: inout [String]) {
        guard !view.isHidden, view.alpha > 0.01 else { return }
        let frame = view.convert(view.bounds, to: window)
        if let label = view as? UILabel, let text = label.text, !text.isEmpty, label.bounds.width > 0 {
            let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
            #expect(needed.height <= label.bounds.height + 1 && needed.width <= label.bounds.width + 1,
                    "Clipped label: \(text), frame \(label.bounds), needed \(needed)")
            lines.append("Label \(frame): \(text)")
        }
        if let text = view as? UITextView, !text.isScrollEnabled, !text.text.isEmpty, text.bounds.width > 0 {
            let needed = text.sizeThatFits(CGSize(width: text.bounds.width, height: .greatestFiniteMagnitude))
            #expect(needed.height <= text.bounds.height + 1, "Clipped selectable text: \(text.text.prefix(80))")
            lines.append("Selectable text \(frame), needed height \(needed.height): \(text.text.prefix(80))")
        }
        if view.isAccessibilityElement, let label = view.accessibilityLabel, !label.isEmpty {
            lines.append("Accessibility \(frame): \(label)")
        }
        for child in view.subviews { checkTextLayout(in: child, window: window, lines: &lines) }
    }
}

private final class SheetLoadingClient: ManagementClient, Sendable {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await Task.sleep(for: .seconds(120))
        throw CancellationError()
    }
}

private struct SheetPendingReviewClient: ManagementClient {
    enum Reply: Sendable { case checking, failed, declined }
    let reply: Reply
    let computerID: String? = ReviewVectors.computer

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch reply {
        case .checking: try await Task.sleep(for: .seconds(120)); throw CancellationError()
        case .failed: throw URLError(.networkConnectionLost)
        case .declined: throw ManagementCallError(message: "Not text", code: "invalid_subject")
        }
    }
}

private final class SheetReviewClient: ManagementClient, Sendable {
    let computerID: String? = ReviewVectors.computer
    let receipt: Data
    let artifact: PageArtifactClient
    let snapshotState: String

    init(receipt: Data, bytes: Data, snapshotState: String) {
        self.receipt = receipt
        self.snapshotState = snapshotState
        artifact = PageArtifactClient(artifacts: ["art_sheet": bytes])
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.reviewList.rawValue: return Data(#"{"reviews":[]}"#.utf8)
        case FedOperation.reviewCreate.rawValue: return receipt
        case FedOperation.reviewRound.rawValue:
            let fault = try #require(ReviewRoundSendVectors.sample("refused-reply").error)
            throw FedFailure.moduleError(code: fault.code, message: fault.message, detail: fault.detail)
        case FedOperation.artifactStat.rawValue, FedOperation.artifactReadRange.rawValue:
            if snapshotState == "loading" {
                try await Task.sleep(for: .seconds(120))
                throw CancellationError()
            }
            if snapshotState == "failed" { throw URLError(.networkConnectionLost) }
            return try await artifact.call(method: method, params: params)
        default: throw URLError(.networkConnectionLost)
        }
    }
}
