import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Notes on a file in the reader, driven with prefrontal's recorded review replies
/// (`reviews-v1`) through the real stores and round sender.
@MainActor
struct ReviewReaderTests {
    private static let target = ReviewTarget(agentID: "<head-agent-id>", agentName: "Ada")
    private static let file = "We ship in three phases.\n\nFix teh typo.\n"

    @Test func reviewMarkByteMatchesAgreeWithFullAnchorLocation() async throws {
        let model = try ReviewsLaunchFixture.model()
        await model.open()
        let screen = try #require(model.screen)
        screen.setPresentation(visible: true, active: true)
        defer { screen.setPresentation(visible: false, active: false) }
        await screen.refresh()
        let notes = try #require(model.review?.notes)
        try #require(notes.count == 100 && model.file.utf8.count == 60_000)
        for mark in model.marks {
            let quote = try #require(mark.anchor?.file)
            guard case let .found(range, _) = quote.locate(in: model.file) else {
                Issue.record("The fixture passage didn't resolve: \(quote.exact)")
                continue
            }
            #expect(mark.byteRange == range)
        }

        let quote = try MarkdownAnchor.make(file: "left quote right", byteRange: 5..<10)
        let overlap = try MarkdownAnchor.make(file: "aa", byteRange: 0..<2)
        for (anchor, file) in [(quote, "no matching passage"), (quote, "quote or quote"), (overlap, "aaa")] {
            #expect(anchor.locate(in: file) == .outdated)
            #expect(anchor.locateByteRange(in: Data(file.utf8)) == nil)
        }
    }

    private func services(_ client: ReviewTestClient) throws -> ReviewServices {
        let services = ReviewServices(
            drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")),
            reads: try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json")))
        services.start { _ in client }
        return services
    }

    private func model(_ client: ReviewTestClient, sha: String = ReviewVectors.sha, file: String = Self.file)
        throws -> ReviewReaderModel {
        ReviewReaderModel(
            path: ReviewVectors.path, file: file, sha256: sha, computerID: ReviewVectors.computer,
            target: Self.target, client: client, services: try services(client))
    }

    private static let noReviews = Data(#"{"reviews":[]}"#.utf8)

    @Test func openingFollowsTheAgentsNewestReviewOfTheFile() async throws {
        let client = ReviewTestClient([.data(try ReviewVectors.data("list-by-path.json", ["list", "reply"]))])
        let model = try model(client)
        #expect(!model.canWrite, "notes could be written before the earlier-review check answered")
        await model.open()
        #expect(model.phase == .ready)
        #expect(model.screen?.location.review == "<review-2>")
        #expect(model.key.subject == .review("<review-2>"))
        let call = try #require(await client.calls.first)
        #expect(call.method == FedOperation.reviewList.rawValue)
        #expect(try ReviewVectors.json(call.params).objectValue?["agent"] == .string("<head-agent-id>"))
    }

    /// Until the check answers, a note could land on a new review while an
    /// earlier one exists, so a failed check leaves notes off.
    @Test func aFailedCheckLeavesNotesOff() async throws {
        let client = ReviewTestClient([.lost])
        let model = try model(client)
        await model.open()
        guard case .failed = model.phase else {
            Issue.record("expected a failed check, got \(model.phase)")
            return
        }
        #expect(!model.canWrite)
        #expect(throws: (any Error).self) { try model.save(ReviewNoteDraft(kind: .comment, text: "x")) }
    }

    @Test func theFirstRoundStartsAReviewOnTheVersionShown() async throws {
        let client = ReviewTestClient([
            .data(Self.noReviews),
            .data(try ReviewVectors.data("open-with-three-notes.json", ["open", "reply"])),
        ])
        let model = try model(client)
        await model.open()
        #expect(model.key.subject == .file(path: ReviewVectors.path, sha256: ReviewVectors.sha))
        for draft in try ReviewVectors.openNotes() { try model.save(draft) }
        #expect(model.drafts.count == 3)

        await model.send()

        let calls = await client.calls
        let create = try #require(calls.last)
        #expect(create.method == FedOperation.reviewCreate.rawValue)
        let expected = try ReviewVectors.decode(JSONValue.self, "open-with-three-notes.json", ["open", "request", "params"])
        var sent = try ReviewVectors.json(create.params).objectValue ?? [:]
        var recorded = expected.objectValue ?? [:]
        #expect(sent.removeValue(forKey: "sendId") != nil)
        recorded["sendId"] = nil
        #expect(JSONValue.object(sent) == JSONValue.object(recorded))
        #expect(model.review?.id == "<review-1>")
        #expect(model.drafts.isEmpty)
        #expect(model.key.subject == .review("<review-1>"))
        #expect(model.sending == .idle)
    }

    @Test func aLaterRoundGoesOnTheReviewWithTheVersionShown() async throws {
        let newer = String(repeating: "b", count: 64)
        let client = ReviewTestClient([
            .data(try ReviewVectors.data("list-by-path.json", ["list", "reply"])),
            .data(try ReviewVectors.data("second-round.json", ["round", "reply"])),
        ])
        let model = try model(client, sha: newer)
        await model.open()
        #expect(model.screen?.location.review == "<review-2>")
        try model.save(ReviewNoteDraft(clientNoteId: "c4", kind: .comment, text: "Clearer now."))
        await model.send()
        let round = try #require(await client.calls.last)
        #expect(round.method == FedOperation.reviewRound.rawValue)
        let params = try ReviewVectors.json(round.params).objectValue ?? [:]
        #expect(params["version"] == .string(newer))
        #expect(params["review"] == .string("<review-2>"))
    }

    /// The review's newest-first list with only `<review-1>` in it, so a
    /// reopened file follows the review the first round created.
    private static func listNamingTheFirstReview() throws -> Data {
        var list = try #require(
            JSONSerialization.jsonObject(with: ReviewVectors.data("list-by-path.json", ["list", "reply"])) as? [String: Any])
        let reviews = try #require(list["reviews"] as? [[String: Any]])
        list["reviews"] = reviews.filter { $0["id"] as? String == "<review-1>" }
        return try JSONSerialization.data(withJSONObject: list)
    }

    /// The file once more after three notes on it were sent, answered by `client`.
    private func modelAfterThreeSentNotes(client: ReviewTestClient) async throws -> ReviewReaderModel {
        let first = ReviewTestClient([
            .data(Self.noReviews),
            .data(try ReviewVectors.data("open-with-three-notes.json", ["open", "reply"])),
        ])
        let services = try services(first)
        let sent = ReviewReaderModel(
            path: ReviewVectors.path, file: Self.file, sha256: ReviewVectors.sha, computerID: ReviewVectors.computer,
            target: Self.target, client: first, services: services)
        await sent.open()
        for draft in try ReviewVectors.openNotes() { try sent.save(draft) }
        await sent.send()
        return ReviewReaderModel(
            path: ReviewVectors.path, file: Self.file, sha256: ReviewVectors.sha, computerID: ReviewVectors.computer,
            target: Self.target, client: client, services: services)
    }

    /// A sent round's reply is kept on the phone. Opening the file again shows
    /// its sent notes before any read of the review, the moment Robin found
    /// empty on TestFlight 306.
    @Test func sentNotesShowWhenTheFileOpensAgain() async throws {
        let receipt = try ReviewVectors.decode(ReviewRoundReceipt.self, "open-with-three-notes.json", ["open", "reply"])
        let again = ReviewTestClient([.data(try Self.listNamingTheFirstReview())])
        let reopened = try await modelAfterThreeSentNotes(client: again)
        await reopened.open()
        #expect(reopened.review?.id == "<review-1>")
        #expect(reopened.review?.notes.map(\.id) == receipt.review.notes.map(\.id))
        #expect(await again.calls.map(\.method) == [FedOperation.reviewList.rawValue])
    }

    /// Notes written before the first Send follow the file to its next
    /// version, and into a review of it started somewhere else. Notes from
    /// other files and computers, and a round still on its way, stay put.
    @Test(arguments: [false, true])
    func unsentNotesFollowAChangedFile(_ reviewed: Bool) async throws {
        let later = try reviewed ? Self.listNamingTheFirstReview() : Self.noReviews
        let client = ReviewTestClient([.data(Self.noReviews), .data(later), .data(later)])
        let services = ReviewServices(
            drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")),
            reads: try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json")))
        let store = try #require(services.drafts)
        let newer = String(repeating: "b", count: 64)
        func reader(_ file: String, sha: String) -> ReviewReaderModel {
            ReviewReaderModel(path: ReviewVectors.path, file: file, sha256: sha, computerID: ReviewVectors.computer,
                              target: Self.target, client: client, services: services)
        }
        func key(_ path: String, _ sha: String, computer: String = ReviewVectors.computer) -> ReviewDraftKey {
            ReviewDraftKey(computer: computer, subject: .file(path: path, sha256: sha))
        }

        let before = reader(Self.file, sha: ReviewVectors.sha)
        await before.open()
        let written = try ReviewVectors.openNotes()
        for draft in written { try before.save(draft) }

        let otherFile = key("<project-root>/other.md", ReviewVectors.sha)
        let otherComputer = key(ReviewVectors.path, ReviewVectors.sha, computer: "another")
        for other in [otherFile, otherComputer] {
            try store.save(ReviewNoteDraft(clientNoteId: "other", kind: .comment, text: "Not this file"), for: other)
        }
        // The person already wrote a note on the new version.
        let own = ReviewNoteDraft(clientNoteId: "own", kind: .comment, text: "On the new version")
        let current = reviewed ? ReviewDraftKey(computer: ReviewVectors.computer, subject: .review("<review-1>"))
            : key(ReviewVectors.path, newer)
        try store.save(own, for: current)
        // A first round whose reply was lost keeps its notes.
        let sendingSha = String(repeating: "c", count: 64)
        let sending = key(ReviewVectors.path, sendingSha)
        if !reviewed {
            try store.save(ReviewNoteDraft(clientNoteId: "sending", kind: .comment, text: "On its way"), for: sending)
            _ = try store.prepare(sending, target: .create(
                agent: Self.target.agentID, subject: .file(path: ReviewVectors.path, sha256: sendingSha)))
            try store.mark(.uncertain, for: sending)
        }

        let changedFile = "We ship in two phases.\n\nFix teh typo.\n"
        for _ in 0..<2 {
            let after = reader(changedFile, sha: newer)
            await after.open()
            #expect(after.key == current)
            #expect(after.drafts == [own] + written)
            #expect(after.marks.first { $0.id == "draft:c2" }?.isOutdated == true)
        }
        #expect(store.entry(for: key(ReviewVectors.path, ReviewVectors.sha)).drafts.isEmpty)
        #expect(store.entry(for: otherFile).drafts.count == 1)
        #expect(store.entry(for: otherComputer).drafts.count == 1)
        if !reviewed { #expect(store.entry(for: sending).pending?.notes.map(\.clientNoteId) == ["sending"]) }
    }

    /// The sheet adds its fields once it has a width.
    private static func layOut(_ composer: ReviewNoteComposer) {
        composer.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        composer.view.layoutIfNeeded()
    }

    private static func enter(_ words: String, in composer: ReviewNoteComposer) throws {
        let box = try #require(noteField(in: composer))
        box.text = words
        box.delegate?.textViewDidChange?(box)
    }

    private static func noteField(in composer: ReviewNoteComposer) -> UITextView? {
        descendants(composer.view).compactMap { $0 as? UITextView }
            .first { $0.accessibilityIdentifier == "review-note-field" }
    }

    private static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    /// Adding a note marks its passage. Changing its words afterwards draws
    /// nothing in the document behind the sheet, and opening the note from
    /// the document still shows the newest words.
    @Test func typingInANoteLeavesTheDocumentBehindAlone() async throws {
        let model = try model(ReviewTestClient([.data(Self.noReviews)]))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let reader = ReviewReaderSurface(model: model, source: false)
        try await AppearanceProbe.withWindow(in: scene, make: { reader }) { window, _ in
            try await ReviewVectors.waitUntil { reader.markdownLayoutComplete && model.phase == .ready }
            var draft = ReviewNoteDraft(clientNoteId: "typed", kind: .question)
            draft.anchor = try ReviewVectors.anchor()
            let composer = ReviewNoteComposer(model: model, draft: draft, close: {})
            Self.layOut(composer)
            let unmarked = reader.viewsConfigured
            try Self.enter("W", in: composer)
            reader.refresh()
            window.layoutIfNeeded()
            #expect(reader.viewsConfigured == unmarked + 1)
            @MainActor func dot() -> ReviewNoteDot? { Self.descendants(reader.view).compactMap { $0 as? ReviewNoteDot }.first }
            try await ReviewVectors.waitUntil { window.layoutIfNeeded(); return dot() != nil }

            let (cells, views) = (reader.cellsConfigured, reader.viewsConfigured)
            for words in ["Wh", "Why", "Why three?"] {
                try Self.enter(words, in: composer)
                reader.refresh()
                window.layoutIfNeeded()
            }
            #expect(model.drafts.map(\.text) == ["Why three?"])
            #expect(reader.cellsConfigured == cells)
            #expect(reader.viewsConfigured == views)

            let marked = try #require(dot())
            #expect(marked.accessibilityActivate())
            let reopened = try #require(reader.presentedViewController as? ReviewNoteComposer)
            // Let the sheet finish appearing, so it has its fields and the window can dismiss it.
            try await ReviewVectors.waitUntil { reopened.view.window != nil && reopened.transitionCoordinator == nil }
            reopened.view.layoutIfNeeded()
            #expect(Self.noteField(in: reopened)?.text == "Why three?")
        }
    }

    /// A Mermaid fence is drawn here as in a file without notes. A note on it is about the whole diagram, and a fence that can't be
    /// drawn keeps its code. With `MOCK_RENDER_DIR` set, the page is saved as a picture.
    @Test func aDiagramIsDrawnAndTakesANote() async throws {
        let flow = """
            flowchart LR
              H["The person's harness"] --> E["The plugin, on its own"]
              E --> T["The other harnesses"]
              C["Another person's harness"] --> M["The server for its tools"]
              T --> S["The service"]
              M --> S
            """
        let file = ["# A plan", "```mermaid\n\(flow)\n```", "The words after it.", "```mermaid\nunsupportedDiagram\n  A --> B\n```"]
            .joined(separator: "\n\n") + "\n"
        let model = try model(ReviewTestClient([.data(Self.noReviews)]), file: file)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let reader = ReviewReaderSurface(model: model, source: false)
        try await AppearanceProbe.withWindow(in: scene, make: { reader }) { window, _ in
            @MainActor func all<T: UIView>(_ type: T.Type) -> [T] { Self.descendants(reader.view).compactMap { $0 as? T } }
            try await ReviewVectors.waitUntil {
                window.layoutIfNeeded()
                return reader.markdownLayoutComplete && model.phase == .ready && !all(ReviewCodeBlock.self).isEmpty
            }
            let drawing = try #require(all(ChatDiagramView.self).first)
            #expect(all(ChatDiagramView.self).count == 1 && all(ReviewCodeBlock.self).count == 1)
            #expect(drawing.diagram.source == flow)
            let inside = reader.view.bounds.width - 2 * ReviewableMarkdownRows.margin
            #expect(drawing.bounds.size == drawing.diagram.size(fitting: inside))
            let after = try #require(all(ReviewableTextView.self).first { $0.text == "The words after it." })
            let below = after.convert(after.bounds, to: reader.view).minY - drawing.convert(drawing.bounds, to: reader.view).maxY
            #expect(abs(below - 10) < 1, "the words stand \(below) pt below the diagram")

            let actions = drawing.pageActions()
            #expect(actions.map(\.title) == ReviewNoteKind.written.map(\.title))
            actions[0].performWithSender(nil, target: nil)
            let composer = try #require(reader.presentedViewController as? ReviewNoteComposer)
            try await ReviewVectors.waitUntil { composer.view.window != nil && composer.transitionCoordinator == nil }
            composer.view.layoutIfNeeded()
            try Self.enter("Where does the key come from?", in: composer)
            let quoted = try #require(model.drafts.first?.anchor?.file?.exact)
            #expect(quoted.hasPrefix("```mermaid") && quoted.contains("The other harnesses"))
            reader.refresh()
            composer.dismiss(animated: false)
            try await ReviewVectors.waitUntil { window.layoutIfNeeded(); return !all(ReviewNoteDot.self).isEmpty }
            let dot = try #require(all(ReviewNoteDot.self).first), drawn = try #require(all(ChatDiagramView.self).first)
            let top = drawn.convert(drawn.bounds, to: reader.view).minY
            #expect(abs(dot.convert(dot.bounds, to: reader.view).minY - top) < 20)
            if let folder = try TestRenders.folder("review-diagram") {
                try #require(UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }.pngData()).write(to: folder.appendingPathComponent("diagram.png"))
            }
        }
    }

    /// A tap on a note in the list opens it, also when the list takes long to
    /// close, as it does on a busy phone.
    @Test func aNoteInTheListOpensHoweverLongTheListTakesToClose() async throws {
        let client = ReviewTestClient([.data(try Self.listNamingTheFirstReview()), .lost, .lost, .lost])
        let model = try await modelAfterThreeSentNotes(client: client)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let reader = ReviewReaderSurface(model: model, source: false)
        try await AppearanceProbe.withWindow(in: scene, make: { reader }) { window, _ in
            @MainActor func countOfNotes() -> ReviewControl? {
                let bar = Self.descendants(reader.view).first { $0 is ReviewNotesBar }
                return bar.map(Self.descendants)?.compactMap { $0 as? ReviewControl }.first
            }
            try await ReviewVectors.waitUntil { reader.markdownLayoutComplete && model.review?.notes.isEmpty == false }
            try await ReviewVectors.waitUntil { window.layoutIfNeeded(); return countOfNotes() != nil }
            #expect(try #require(countOfNotes()).accessibilityActivate())
            let list = try #require(reader.presentedViewController as? ReviewNotesList)
            try await ReviewVectors.waitUntil { list.view.window != nil && list.transitionCoordinator == nil }
            list.view.layoutIfNeeded()

            // The closing now takes over a second, much longer than usual.
            window.layer.speed = 0.3
            defer { window.layer.speed = 1 }
            let row = try #require(Self.descendants(list.view).compactMap { $0 as? ReviewControl }
                .first { $0.accessibilityLabel?.hasPrefix("Note 1,") == true })
            #expect(row.accessibilityActivate())
            // A second tap while the list closes changes nothing.
            _ = row.accessibilityActivate()
            try await ReviewVectors.waitUntil { reader.presentedViewController is ReviewNoteThread }
            window.layer.speed = 1
            let thread = try #require(reader.presentedViewController)
            try await ReviewVectors.waitUntil { thread.view.window != nil && thread.transitionCoordinator == nil }
        }
    }

    /// Typing doesn't wait for the disk. When a write fails, the sheet says
    /// so, the words stay, and closing the note writes the newest of them.
    @Test func closingANoteFinishesTheWritesItsTypingStarted() async throws {
        let blocked = ReviewVectors.temporaryURL("blocked")
        let folder = blocked.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A file where the drafts' folder belongs makes every write fail.
        try Data().write(to: blocked)
        let url = blocked.appendingPathComponent("drafts.json")
        let client = ReviewTestClient([.data(Self.noReviews)])
        let services = ReviewServices(drafts: try ReviewDraftStore(url: url), reads: nil)
        let model = ReviewReaderModel(
            path: ReviewVectors.path, file: Self.file, sha256: ReviewVectors.sha, computerID: ReviewVectors.computer,
            target: Self.target, client: client, services: services)
        await model.open()
        let composer = ReviewNoteComposer(model: model, draft: ReviewNoteDraft(kind: .comment), close: {})
        Self.layOut(composer)
        for words in ["W", "Wh", "Why"] {
            try Self.enter(words, in: composer)
            #expect(model.drafts.map(\.text) == [words])
        }
        @MainActor func saysNotSaved() -> Bool {
            composer.view.layoutIfNeeded()
            return Self.descendants(composer.view).contains {
                ($0 as? UILabel)?.text == "This note isn't saved yet. Keep the sheet open and try again."
            }
        }
        try await ReviewVectors.waitUntil { saysNotSaved() }

        try FileManager.default.removeItem(at: blocked)
        composer.viewDidDisappear(false)
        #expect(try ReviewDraftStore(url: url).entry(for: model.key).drafts.map(\.text) == ["Why"])
    }

    /// The reader is presented by UIKit over the chat, outside the SwiftUI
    /// scene, where `scenePhase` reads background. Presented that way, it must
    /// still read its review, or the agent's answers never appear.
    @Test func aReaderPresentedOverTheAppReadsItsReview() async throws {
        let client = ReviewTestClient([
            .data(try Self.listNamingTheFirstReview()),
            .lost, .lost, .lost,
        ])
        let model = try model(client)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.windows.first { $0.isKeyWindow } ?? scene.windows.first)
        var top = try #require(window.rootViewController)
        while let presented = top.presentedViewController { top = presented }
        let host = ReviewReaderSurface(model: model, source: false)
        host.modalPresentationStyle = .fullScreen
        top.present(host, animated: false)
        defer { host.dismiss(animated: false) }

        var methods: [String] = []
        for _ in 0..<150 {
            methods = await client.calls.map(\.method)
            if methods.contains(FedOperation.reviewWatch.rawValue) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(methods.first == FedOperation.reviewList.rawValue)
        #expect(methods.contains(FedOperation.reviewWatch.rawValue), "the presented reader never read its review: \(methods)")
    }

    /// A round's reply replaces the review shown only when it's that review's
    /// and no older.
    @Test func aScreenTakesOnlyANewerCopyOfItsReview() throws {
        var shown = try ReviewVectors.decode(DocumentReview.self, "open-with-three-notes.json", ["open", "reply", "review"])
        shown.updatedAtMs = .milliseconds(2_000)
        let store = try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json"))
        let location = ReviewLocation(computer: ReviewVectors.computer, review: shown.id)
        try store.save(review: shown, cursor: nil, at: location)
        let screen = ReviewScreenModel(location: location, client: ReviewTestClient([]), store: store)

        var older = shown
        older.updatedAtMs = .milliseconds(1_000)
        older.notes.removeAll()
        screen.adopt(older)
        #expect(screen.review?.notes.count == shown.notes.count)

        var newer = shown
        newer.updatedAtMs = .milliseconds(3_000)
        newer.notes.removeLast()
        screen.adopt(newer)
        #expect(screen.review?.notes.count == shown.notes.count - 1)

        let another = DocumentReview(
            id: "<review-9>", agentId: newer.agentId, askId: nil, subject: newer.subject, openedBy: newer.openedBy,
            createdAtMs: newer.createdAtMs, updatedAtMs: .milliseconds(9_000), rounds: [], notes: [])
        screen.adopt(another)
        #expect(screen.review?.id == shown.id)
    }

    /// A later round's notes show the moment its reply arrives, over the
    /// copy of the review the screen already shows, without waiting for a read.
    @Test func aLaterRoundsNotesShowAtOnce() async throws {
        let client = ReviewTestClient([
            .data(try Self.listNamingTheFirstReview()),
            .data(try ReviewVectors.data("second-round.json", ["round", "reply"])),
        ])
        let services = try services(client)
        let first = try ReviewVectors.decode(ReviewRoundReceipt.self, "open-with-three-notes.json", ["open", "reply"]).review
        try #require(services.reads).save(
            review: first, cursor: "<review-1>:1", at: ReviewLocation(computer: ReviewVectors.computer, review: first.id))
        let model = ReviewReaderModel(
            path: ReviewVectors.path, file: Self.file, sha256: ReviewVectors.sha, computerID: ReviewVectors.computer,
            target: Self.target, client: client, services: services)
        await model.open()
        #expect(model.review?.notes.count == first.notes.count)
        try model.save(ReviewNoteDraft(clientNoteId: "c4", kind: .comment, text: "Clearer now."))
        await model.send()
        let second = try ReviewVectors.decode(ReviewRoundReceipt.self, "second-round.json", ["round", "reply"]).review
        #expect(model.review?.notes.map(\.id) == second.notes.map(\.id))
        #expect(await client.calls.map(\.method) == [FedOperation.reviewList.rawValue, FedOperation.reviewRound.rawValue])
    }

    /// A round's reply older than the copy already kept doesn't replace it, so
    /// replies the phone has already read aren't lost behind its read
    /// position.
    @Test func anOlderRoundReplyDoesNotReplaceTheKeptReview() async throws {
        let sample = try ReviewVectors.decode(ReviewRoundReceipt.self, "open-with-three-notes.json", ["open", "reply"])
        var stale = sample.review
        stale.updatedAtMs = .milliseconds(1_000)
        var kept = sample.review
        kept.updatedAtMs = .milliseconds(5_000)
        let reply = ReviewRoundReceipt(
            review: stale, round: sample.round, clientNoteIds: sample.clientNoteIds, replayed: sample.replayed)
        let client = ReviewTestClient([.data(Self.noReviews), .data(try JSONEncoder().encode(reply))])
        let services = try services(client)
        let reads = try #require(services.reads)
        let location = ReviewLocation(computer: ReviewVectors.computer, review: kept.id)
        try reads.save(review: kept, cursor: "<review-1>:3", at: location)
        let model = ReviewReaderModel(
            path: ReviewVectors.path, file: Self.file, sha256: ReviewVectors.sha, computerID: ReviewVectors.computer,
            target: Self.target, client: client, services: services)
        await model.open()
        for draft in try ReviewVectors.openNotes() { try model.save(draft) }
        await model.send()
        #expect(model.sending == .idle)
        #expect(reads.record(for: location)?.review.updatedAtMs == .milliseconds(5_000))
        #expect(reads.record(for: location)?.cursor == "<review-1>:3")
    }

    /// A suggested change asks for the new wording first, then an optional
    /// reason. With the reason first, Robin typed the new wording there on
    /// TestFlight 306, and the change suggested the passage unchanged.
    @Test func aSuggestedChangeAsksForTheNewWordingFirst() throws {
        #expect(ReviewNoteComposer.textPlaceholder(.change) == "Why this change")
        #expect(ReviewNoteComposer.textPlaceholder(.comment) == "Your note")
        #expect(ReviewNoteComposer.textPlaceholder(.question) == "Your question")
        let root = TestFolders.repository
        let source = try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(
            at: root.appendingPathComponent("Alfonso/Reviews/ReviewNotesViews.swift"))
        #expect(source.contains("replacement = ReviewPlainField(\"New wording\""))
        let wording = try #require(source.range(of: "content.append(.existing(replacementCard)"))
        let reason = try #require(source.range(of: "content.append(.existing(editorCard)"))
        #expect(wording.lowerBound < reason.lowerBound)
    }

    /// Only kinds with drafts are named, in notes, replies, marks order.
    @Test(arguments: [
        (0, 0, 0, 0, 0, 3, "3 notes"),
        (0, 0, 0, 1, 0, 1, "1 open note"),
        (0, 0, 0, 5, 0, 5, "5 open notes"),
        (0, 0, 0, 5, 1, 5, "5 open · 1 on changed text"),
        (1, 0, 0, 0, 0, 1, "1 note not sent"),
        (2, 0, 0, 0, 0, 2, "2 notes not sent"),
        (1, 0, 0, 4, 1, 5, "1 note not sent · 4 open · 1 on changed text"),
        (0, 1, 0, 4, 0, 4, "1 reply not sent · 4 open"),
        (0, 0, 2, 4, 0, 4, "2 marks not sent · 4 open"),
        (1, 2, 0, 4, 0, 5, "1 note and 2 replies not sent · 4 open"),
        (1, 0, 1, 4, 0, 5, "1 note and 1 mark not sent · 4 open"),
        (0, 2, 1, 4, 0, 4, "2 replies and 1 mark not sent · 4 open"),
        (1, 2, 1, 4, 0, 5, "1 note, 2 replies and 1 mark not sent · 4 open"),
    ])
    func theBarCountsNewOpenAndChangedNotes(_ drafts: Int, _ replies: Int, _ marks: Int, _ open: Int, _ unplaced: Int,
                                           _ total: Int, _ title: String) {
        #expect(ReviewNotesPresentation.barTitle(drafts: drafts, replies: replies, marks: marks,
                                                  open: open, unplaced: unplaced, total: total) == title)
    }

    @Test func notesAreNumberedInTheOrderTheReaderMeetsThem() throws {
        let file = "alpha beta gamma\n"
        func anchor(_ word: String) throws -> ReviewAnchor {
            let start = try #require(file.range(of: word)).lowerBound.utf16Offset(in: file)
            return try ReviewAnchor(file: MarkdownAnchor.make(file: file, byteRange: start..<(start + word.utf8.count)))
        }
        let gamma = ReviewNoteDraft(clientNoteId: "g", kind: .comment, anchor: try anchor("gamma"), text: "g")
        let alpha = ReviewNoteDraft(clientNoteId: "a", kind: .comment, anchor: try anchor("alpha"), text: "a")
        let gone = ReviewNoteDraft(clientNoteId: "x", kind: .comment, anchor: try ReviewVectors.anchor("vanished"), text: "x")
        let marks = ReviewReaderModel.marks(file: file, notes: [], drafts: [gone, gamma, alpha])
        #expect(marks.map(\.id) == ["draft:a", "draft:g", "draft:x"])
        #expect(marks.map(\.number) == [1, 2, 3])
        #expect(marks[2].isOutdated)
        #expect(marks[0].byteRange == 0..<5)
    }

    @Test func aRoundWithOnlyAReplyCanBeRepeatedWithoutFileVersion() async throws {
        let review = try ReviewVectors.decode(DocumentReview.self, "list-by-path.json", ["secondReview", "reply", "review"])
        let note = try #require(review.notes.first)
        let receipt = ReviewRoundReceipt(review: review, round: nil, clientNoteIds: [:], replayed: true)
        let client = ReviewTestClient([
            .data(try ReviewVectors.data("list-by-path.json", ["list", "reply"])),
            .lost,
            .data(try JSONEncoder().encode(receipt)),
        ])
        let model = try model(client)
        await model.open()
        #expect(model.saveReply(to: note, text: "Looks right."))
        #expect(await client.calls.count == 1)
        await model.send()
        #expect(model.sending == .uncertain && model.threadEdits.replies.count == 1)
        await model.send()
        #expect(model.sending == .idle && model.threadEdits.replies.isEmpty)
        let rounds = await client.calls.filter { $0.method == FedOperation.reviewRound.rawValue }
        try #require(rounds.count == 2)
        #expect(rounds[0].params["version"] == nil && rounds[0].params["sendId"] != nil)
        #expect(try ReviewVectors.json(rounds[0].params) == ReviewVectors.json(rounds[1].params))
    }
}

/// A tapped review-reply notification opens the file its review is on.
@MainActor
struct ReviewOpeningTests {
    @Test func aReviewIDInATappedNotificationClaimsTheReview() {
        #expect(NotificationTapClaim(userInfo: [PushPayloadKeys.reviewID: "rv_1"]) == .review("rv_1"))
        #expect(NotificationTapClaim(userInfo: [PushPayloadKeys.reviewID: ""]) == .nothing)
        // An ask named beside it wins, as it does over a card.
        #expect(NotificationTapClaim(userInfo: [PushPayloadKeys.askID: "ask_1", PushPayloadKeys.reviewID: "rv_1"])
                == .ask("ask_1"))
    }

    @Test func theReviewOpensItsFileWithItsAgent() async throws {
        let review = try ReviewVectors.data("open-with-three-notes.json", ["open", "reply", "review"])
        let status = Data(#"{"entries":[{"path":"<project-root>/plan.md","status":"exists","size":772,"mtimeMs":1}]}"#.utf8)
        let client = ReviewTestClient([.data(review), .data(status)])
        let opened = try await ReviewOpening.resolve(
            reviewID: "<review-1>", computerID: ReviewVectors.computer, client: client,
            agentName: { $0 == "<head-agent-id>" ? "Ada" : nil })
        #expect(opened.document == .file(path: ReviewVectors.path, line: nil, size: 772))
        #expect(opened.scope.reviewTarget == ReviewTarget(agentID: "<head-agent-id>", agentName: "Ada"))
        let methods = await client.calls.map(\.method)
        #expect(methods == [FedOperation.reviewGet.rawValue, FedOperation.operatorFileStatus.rawValue])
    }

    @Test func aMissingFileSaysSo() async throws {
        let review = try ReviewVectors.data("open-with-three-notes.json", ["open", "reply", "review"])
        let status = Data(#"{"entries":[{"path":"<project-root>/plan.md","status":"missing"}]}"#.utf8)
        let client = ReviewTestClient([.data(review), .data(status)])
        await #expect(throws: ReviewOpening.Problem.fileGone) {
            _ = try await ReviewOpening.resolve(
                reviewID: "<review-1>", computerID: ReviewVectors.computer, client: client, agentName: { _ in nil })
        }
        #expect(ReviewOpening.sentence(for: ReviewOpening.Problem.fileGone)
                == "The file that review is on isn't there anymore.")
    }
}

/// Wiring that lives in screen code no test drives: which agent a file's
/// notes go to, when the reader offers notes, and the notification tap.
struct ReviewWiringScanTests {
    private static func source(_ path: String) throws -> String {
        let root = TestFolders.repository
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func aChatAndABoardNameTheirAgentForNotes() throws {
        #expect(try Self.source("Alfonso/Home/HomeShellLiveHost.swift")
            .contains("controller.linkScope.reviewTarget = ReviewTarget("))
        #expect(try Self.source("Alfonso/Home/AgentPageSource.swift")
            .contains("scope.reviewTarget = ReviewTarget(agentID: agentID"))
    }

    @Test func onlyAMarkdownFileWithAnAgentAndAComputerTakesNotes() throws {
        let reader = try Self.source("Alfonso/Chat/ChatDocumentReader.swift")
        #expect(reader.contains("if case let .markdown(text) = reading, let target = scope.reviewTarget,"))
        #expect(reader.contains("let computer = scope.client.computerID,"))
    }

    /// The reader takes the app's activity from the application, because
    /// UIKit presents it outside the SwiftUI scene, where `scenePhase` reads
    /// background.
    @Test func theReaderFollowsTheAppsOwnActivity() throws {
        let surface = try Self.source("Alfonso/Reviews/ReviewReaderSurface.swift")
        #expect(!surface.contains("\\.scenePhase"))
        #expect(surface.contains("appActive = UIApplication.shared.applicationState == .active"))
        #expect(surface.contains("name: UIApplication.didBecomeActiveNotification"))
        #expect(surface.contains("name: UIApplication.willResignActiveNotification"))
        #expect(surface.contains("model.setPresentation(visible: visible, active: appActive)"))
    }

    /// The bar's count of open notes on changed text comes from the sent,
    /// open notes the reader couldn't place in the file.
    @Test func theBarCountsOpenNotesItCouldNotPlace() throws {
        let views = try Self.source("Alfonso/Reviews/ReviewNotesViews.swift")
        #expect(views.contains("let unplaced = marks.filter { !$0.isDraft && $0.isOpen && $0.isOutdated }.count"))
        #expect(views.contains("marks: model.threadEdits.states.count, open: open, unplaced: unplaced, total: marks.count)"))
    }

    @Test func aTappedReviewNotificationIsClaimed() throws {
        let root = try Self.source("Alfonso/Navigation/RootRouter.swift")
        #expect(root.contains("case let .review(id):\n            claimPendingReview(id, origin: pushOrigin(of: tap))"))
        #expect(root.contains("guard let top = ReviewOpening.topController() else { return }"))
        #expect(root.contains("ChatDocumentReaderController.open(opened.document, scope: opened.scope, from: nil, over: top)"))
        #expect(try Self.source("Alfonso/Push/PushAppDelegate.swift")
            .contains("PushRegistrationReport.shared.enqueueTap(routing)"))
    }
}

private extension JSONValue {
    var objectValue: [String: JSONValue]? {
        if case let .object(object) = self { return object }
        return nil
    }
}

/// The passage a selection notes, and the underline over a noted passage.
@MainActor
struct ReviewableTextTests {
    private static let file = "We ship **notes** today.\n"

    private func source() throws -> MarkdownSourceText {
        try #require(MarkdownBlock.parseSourced(Self.file, lineBreaks: .joined).first?.texts.first)
    }

    @Test func aSelectionNotesExactlyTheSelectedPassage() throws {
        let source = try source()
        let drawn = ReviewableTextView.drawn(source, style: .body, noted: [])
        #expect(drawn.text.string == "We ship notes today.")
        let anchor = try #require(ReviewableTextView.anchor(
            selection: NSRange(location: 8, length: 5), map: drawn.map, source: source, file: Self.file,
            wholeBlock: { nil }))
        #expect(anchor.exact == "notes")
        #expect(anchor.start == 10)
        #expect(anchor.end == 15)
    }

    @Test func aNotedPassageIsUnderlined() throws {
        let source = try source()
        let drawn = ReviewableTextView.drawn(source, style: .body, noted: [10..<15])
        var underlined = NSRange(location: NSNotFound, length: 0)
        let style = drawn.text.attribute(.underlineStyle, at: 9, longestEffectiveRange: &underlined,
                                         in: NSRange(location: 0, length: drawn.text.length))
        #expect(style as? Int == NSUnderlineStyle.thick.rawValue)
        #expect(underlined == NSRange(location: 8, length: 5))
        #expect(drawn.text.attribute(.underlineStyle, at: 3, effectiveRange: nil) == nil)
    }

    @Test func theEditMenuOffersTheThreeKindsOfNote() {
        #expect(ReviewNoteKind.written.map(\.title) == ["Comment", "Ask", "Suggest change"])
    }
}
