import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum ReviewRoundSendVectors {
    struct Fault: Decodable {
        let code: String
        let detail: FedJSONValue
        let message: String

        var reply: ReviewTestClient.Reply { .failure(.moduleError(code: code, message: message, detail: detail)) }
    }

    struct Sample: Decodable {
        struct Request: Decodable {
            let method: String
            let params: ReviewRoundRequest
        }

        let request: Request
        let reply: ReviewRoundReceipt?
        let error: Fault?

        var submission: ReviewSubmission {
            let params = request.params
            let edits = ReviewThreadEdits(replies: (params.replies ?? []).enumerated().map { index, reply in
                ReviewReplyDraft(id: "local-\(index)", note: reply.note, text: reply.text)
            }, states: params.states ?? [])
            return ReviewSubmission(target: .round(review: params.review, version: params.version), notes: params.notes ?? [],
                                    sendId: params.sendId, edits: edits)
        }
    }

    static func sample(_ name: String) throws -> Sample {
        try JSONDecoder().decode(Sample.self, from: data(name))
    }

    private static func data(_ name: String) throws -> Data {
        let folder = ReviewVectors.directory.deletingLastPathComponent().appendingPathComponent("reviews-round-send-v1")
        return try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    }

    static func response(_ name: String) throws -> ReviewTestClient.Reply {
        let sample = try sample(name)
        if let error = sample.error { return error.reply }
        let envelope = try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        return .data(try JSONSerialization.data(withJSONObject: try #require(envelope["reply"])))
    }
}

@MainActor @Suite(.serialized) struct ReviewRoundSendTests {
    @Test(arguments: ["notes-only", "replies-only", "states-only", "replies-and-states", "mixed", "repeat", "refused-state", "refused-reply"])
    func producerSamplesUseTheRoundRequestAndReceiptDecoders(_ name: String) async throws {
        let sample = try ReviewRoundSendVectors.sample(name)
        let client = ReviewTestClient([try ReviewRoundSendVectors.response(name)])
        if let fault = sample.error {
            do {
                _ = try await client.reviewSend(sample.submission, computer: ReviewVectors.computer)
                Issue.record("Accepted \(name)")
            } catch let error as ReviewCallRefused {
                #expect(error.refusal == (fault.code == "note_not_found" ? .noteNotFound : .invalidState))
                #expect(error.index?.part == (name == "refused-reply" ? .replies : .states))
                #expect(error.index?.index == (name == "refused-reply" ? 0 : 1))
            }
        } else {
            let reply = try await client.reviewSend(sample.submission, computer: ReviewVectors.computer)
            let hasNotes = !(sample.request.params.notes ?? []).isEmpty
            #expect((reply.round != nil) == hasNotes)
            #expect(reply.replayed == (name == "repeat"))
            #expect(reply.replies?.map(\.note) ?? [] == sample.request.params.replies?.map(\.note) ?? [])
            #expect(reply.states ?? [] == sample.request.params.states ?? [])
            #expect(reply.noteIds ?? Array(reply.clientNoteIds.values) == (hasNotes ? [name == "notes-only" ? "n2" : "n3"] : []))
        }
        let call = try #require(await client.calls.first)
        #expect(await client.calls.count == 1)
        #expect(call.method == sample.request.method)
        let data = try JSONSerialization.data(withJSONObject: call.params)
        #expect(try JSONDecoder().decode(ReviewRoundRequest.self, from: data) == sample.request.params)
    }

    @Test func aMixedSendFreezesEveryEditAcrossRestartAndClearsThemOnAReplay() async throws {
        let folder = ReviewVectors.temporaryURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let initial = try #require(ReviewRoundSendVectors.sample("notes-only").reply?.review)
        let note = try #require(initial.notes.first { $0.id == "n1" })
        let lost = ReviewTestClient([try listing(initial), .lost])
        let first = try await reader(initial, client: lost, folder: folder)
        let draft = try #require(ReviewRoundSendVectors.sample("mixed").request.params.notes?.first)
        try first.save(draft)
        #expect(first.saveReply(to: note, text: "Thanks for clarifying."))
        first.setState(of: note, to: .done)
        #expect(first.marks.first { $0.id == "note:n1" }?.isOpen == true)
        #expect(await lost.calls.count == 1)

        let storeURL = folder.appendingPathComponent("drafts.json")
        let reopened = try ReviewDraftStore(url: storeURL).entry(for: first.key)
        #expect(reopened.drafts == [draft])
        #expect(reopened.edits == first.threadEdits && reopened.edits.states.first?.noteState == .done)
        await first.send()
        #expect(first.sending == .uncertain)
        let restarted = try ReviewDraftStore(url: storeURL)
        let pending = try #require(restarted.entry(for: first.key).pending)
        let repeated = ReviewTestClient([try ReviewRoundSendVectors.response("repeat")])
        let resumed = ReviewRoundOutbox(store: restarted, resolve: { _ in repeated })
        await resumed.retryPending()
        let original = try #require(await lost.calls.last)
        let replay = try #require(await repeated.calls.first)
        #expect(original.method == "review.round" && replay.method == original.method)
        #expect(await lost.calls.map(\.method) == ["review.list", "review.round"])
        #expect(await repeated.calls.count == 1)
        #expect(try ReviewVectors.json(replay.params) == ReviewVectors.json(original.params))
        #expect(original.params["sendId"] as? String == pending.sendId)
        #expect(original.params["version"] as? String == initial.subject.sha256)
        let confirmed = restarted.entry(for: first.key)
        #expect(confirmed.receipt?.replayed == true && confirmed.pending == nil)
        #expect(confirmed.drafts.isEmpty && confirmed.edits.isEmpty)
    }

    @Test func aReopenWaitsInTheSentGroupAndUndoRemovesItAcrossRestart() async throws {
        let folder = ReviewVectors.temporaryURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let initial = try #require(ReviewRoundSendVectors.sample("states-only").reply?.review)
        let done = try #require(initial.notes.first { $0.state == .done })
        let client = ReviewTestClient([try listing(initial), try listing(initial)])
        let first = try await reader(initial, client: client, folder: folder)
        first.setState(of: done, to: .open)
        let reopened = try await reader(initial, client: client, folder: folder)
        #expect(reopened.waitingMark(on: done.id) == .open)
        let row = try #require(reopened.listMarks.first { $0.id == "note:\(done.id)" })
        #expect(!row.isDraft && !row.isOpen)
        #expect(ReviewNotesPresentation.noteStatus(done, waiting: .open, draftedReplies: 1) == "Open · not sent · 1 reply · 1 not sent")
        reopened.undoState(on: done.id)
        #expect(!reopened.hasDrafts)
        let durable = try ReviewDraftStore(url: folder.appendingPathComponent("drafts.json"))
        #expect(durable.entry(for: reopened.key).edits.isEmpty)
        #expect(await client.calls.map(\.method) == ["review.list", "review.list"])
    }

    @Test(arguments: ["refused-reply", "refused-state"])
    func refusalMarksTheAddressedItemAndKeepsAllDrafts(_ name: String) async throws {
        let folder = ReviewVectors.temporaryURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let initial = try #require(ReviewRoundSendVectors.sample("notes-only").reply?.review)
        let client = ReviewTestClient([try listing(initial), try ReviewRoundSendVectors.response(name), try listing(initial)])
        let model = try await reader(initial, client: client, folder: folder)
        let first = try #require(initial.notes.first { $0.id == "n1" })
        let second = try #require(initial.notes.first { $0.id == "n2" })
        let draft = ReviewNoteDraft(clientNoteId: "draft", kind: .comment, text: "A new note")
        try model.save(draft)
        #expect(model.saveReply(to: second, text: "One"))
        #expect(model.saveReply(to: first, text: "Two"))
        model.setState(of: second, to: .done)
        model.setState(of: first, to: .done)
        let edits = model.threadEdits
        await model.send()

        let restarted = try await reader(initial, client: client, folder: folder)
        #expect(restarted.drafts == [draft] && restarted.threadEdits == edits)
        #expect(restarted.sending == .refused("Not sent. Fix or remove the marked item, then send again."))
        let reply = try #require(edits.replies.first)
        if name == "refused-reply" {
            #expect(restarted.issue(for: .reply(reply.id)) == "This note was removed, so the reply can't be sent.")
            #expect(restarted.issue(for: .state(first.id)) == nil)
            restarted.undoState(on: second.id)
            #expect(restarted.itemIssue?.item == .reply(reply.id))
            restarted.deleteReply(reply)
        } else {
            #expect(restarted.issue(for: .state(first.id)) == "This mark can't be sent.")
            #expect(restarted.issue(for: .state(second.id)) == nil && restarted.issue(for: .reply(reply.id)) == nil)
            restarted.undoState(on: first.id)
        }
        #expect(restarted.itemIssue == nil && restarted.sending == .idle)
        #expect(restarted.drafts == [draft])
    }

    @Test(arguments: [nil, 9, 0] as [Int?])
    func refusalWithoutAMatchingOffsetUsesTheExistingSentence(_ index: Int?) async throws {
        let folder = ReviewVectors.temporaryURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let initial = try #require(ReviewRoundSendVectors.sample("notes-only").reply?.review)
        let detail: FedJSONValue? = index.map { .object(["part": .string("notes"), "index": .integer(UInt64($0))]) }
        let client = ReviewTestClient([try listing(initial), .failure(.moduleError(code: "file_unreadable",
            message: "Do not show this computer error text", detail: detail))])
        let model = try await reader(initial, client: client, folder: folder)
        try model.save(ReviewNoteDraft(clientNoteId: "draft", kind: .comment, text: "A new note"))
        await model.send()
        let existing = "The computer couldn't read the file."
        #expect(model.issue(for: .note("draft")) == (index == 0 ? existing : nil))
        #expect(model.sending == .refused(index == 0 ? ReviewReaderModel.markedRefusalSentence : existing))
        #expect(model.drafts.count == 1)
    }

    @Test func aRemovedNoteStaysInTheListUntilItsDraftIsDeletedAndTheNextSendContinues() async throws {
        let folder = ReviewVectors.temporaryURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let initial = try #require(ReviewRoundSendVectors.sample("notes-only").reply?.review)
        let removed = try #require(initial.notes.first { $0.id == "n1" })
        var updated = initial
        updated.notes.removeAll { $0.id == removed.id }
        let watch = ReviewWatchPage(review: initial.id, cursor: "refresh", events: [], more: false)
        let result = try #require(ReviewRoundSendVectors.sample("mixed").reply)
        var final = result.review
        final.notes.removeAll { $0.id == removed.id }
        let receipt = ReviewRoundReceipt(review: final, round: result.round, clientNoteIds: result.clientNoteIds, replayed: false)
        let client = ReviewTestClient([try listing(initial), .data(try JSONEncoder().encode(watch)),
            .data(try JSONEncoder().encode(updated)), try ReviewRoundSendVectors.response("refused-reply"),
            .data(try JSONEncoder().encode(receipt))])
        let model = try await reader(initial, client: client, folder: folder)
        #expect(model.saveReply(to: removed, text: "This reply still waits"))
        let screen = try #require(model.screen)
        screen.setPresentation(visible: true, active: true)
        await screen.refresh()
        screen.setPresentation(visible: false, active: false)
        #expect(model.review?.notes == updated.notes)
        #expect(!model.marks.contains { $0.id == "note:\(removed.id)" })
        #expect(model.listMarks.contains { $0.id == "note:\(removed.id)" })
        #expect(model.threadNote(removed.id) == removed)

        let draft = try #require(ReviewRoundSendVectors.sample("mixed").request.params.notes?.first)
        try model.save(draft)
        await model.send()
        let reply = try #require(model.threadEdits.replies.first)
        #expect(model.issue(for: .reply(reply.id)) == "This note was removed, so the reply can't be sent.")
        model.deleteReply(reply)
        #expect(model.threadNote(removed.id) == nil)
        #expect(!model.listMarks.contains { $0.id == "note:\(removed.id)" })
        await model.send()
        #expect(model.sending == .idle && !model.hasDrafts)
        let calls = await client.calls.filter { $0.method == "review.round" }
        try #require(calls.count == 2)
        let first = try JSONDecoder().decode(ReviewRoundRequest.self, from: JSONSerialization.data(withJSONObject: calls[0].params))
        let last = try JSONDecoder().decode(ReviewRoundRequest.self, from: JSONSerialization.data(withJSONObject: calls[1].params))
        #expect(first.replies?.first?.note == removed.id && last.replies == nil)
        #expect(first.sendId != last.sendId && last.notes == [draft])
    }

    private struct ListReply: Encodable { let reviews: [ReviewSummary] }

    private func listing(_ review: DocumentReview) throws -> ReviewTestClient.Reply {
        let summary = ReviewSummary(id: review.id, agentId: review.agentId, askId: review.askId, subject: review.subject,
            createdAtMs: review.createdAtMs, updatedAtMs: review.updatedAtMs, rounds: review.rounds.count,
            notes: review.notes.count, openNotes: review.notes.filter { $0.state == .open }.count)
        return .data(try JSONEncoder().encode(ListReply(reviews: [summary])))
    }

    private func reader(_ review: DocumentReview, client: any ManagementClient, folder: URL, file: String = "# Checklist",
                        name: String = "ALF") async throws -> ReviewReaderModel {
        let drafts = try ReviewDraftStore(url: folder.appendingPathComponent("drafts.json"))
        let reads = try ReviewReadStore(url: folder.appendingPathComponent("reads.json"))
        let services = ReviewServices(drafts: drafts, reads: reads)
        services.start { _ in client }
        let model = ReviewReaderModel(path: ReviewVectors.path, file: file, sha256: review.subject.sha256 ?? ReviewVectors.sha,
            computerID: ReviewVectors.computer, target: ReviewTarget(agentID: review.agentId, agentName: name),
            client: client, services: services)
        await model.open()
        try #require(model.screen).adopt(review)
        return model
    }
}

extension ReviewRoundSendTests {
    @Test func editingAReplyUpdatesItInPlaceAndLeavingTheFieldCancels() async throws {
        let folder = ReviewVectors.temporaryURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let initial = try #require(ReviewRoundSendVectors.sample("notes-only").reply?.review)
        let client = ReviewTestClient([try listing(initial)])
        let model = try await reader(initial, client: client, folder: folder)
        let note = try #require(initial.notes.first)
        #expect(model.saveReply(to: note, text: "Original wording"))
        let original = try #require(model.threadEdits.replies.first)
        let thread = ReviewNoteThread(model: model, noteID: note.id, close: {})
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.keyWindow)
        let previous = window.rootViewController
        defer { window.rootViewController = previous }
        window.rootViewController = thread
        window.layoutIfNeeded()

        func button(_ label: String) throws -> ReviewControl {
            try #require(Self.descendants(thread.view).compactMap { $0 as? ReviewControl }.first { $0.accessibilityLabel == label })
        }
        let add = try button("Add reply")
        #expect(!add.accessibilityActivate())
        #expect(try button("Edit").accessibilityActivate())
        let field = try #require(Self.descendants(thread.view).compactMap { $0 as? UITextView }.first { $0.isEditable })
        #expect(field.text == original.text)
        field.text = "Revised wording"
        field.delegate?.textViewDidChange?(field)
        #expect(try button("Done").accessibilityActivate())
        window.layoutIfNeeded()
        #expect(model.threadEdits.replies == [ReviewReplyDraft(id: original.id, note: note.id, text: "Revised wording")])
        #expect(add.accessibilityLabel == "Add reply")
        #expect(try button("Edit").accessibilityActivate())
        field.text = "Do not save"
        field.delegate?.textViewDidChange?(field)
        field.delegate?.textViewDidEndEditing?(field)
        #expect(model.threadEdits.replies.first?.text == "Revised wording")
        #expect(add.accessibilityLabel == "Add reply")
        #expect(await client.calls.map(\.method) == ["review.list"])
    }

    private static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    @Test func renderTheReviewSendStates() async throws {
        guard let output = try TestRenders.folder("phone") else { return }
        let folder = ReviewVectors.temporaryURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (initial, file) = try releaseChecklist()
        guard case let .data(listed) = try listing(initial) else { Issue.record("Missing review list"); return }
        let fault = try #require(ReviewRoundSendVectors.sample("refused-reply").error)
        let client = try ReviewFrameClient(review: initial, list: listed, fault: fault)
        let model = try await reader(initial, client: client, folder: folder, file: file)
        let note = try #require(initial.notes.first { $0.id == "n2" })
        let newNote = ReviewNoteDraft(kind: .comment, anchor: try anchor("Link the release notes.", in: file), text: "Add the public changelog link.")
        try model.save(newNote)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.keyWindow)
        let previous = window.rootViewController
        let previousStyle = window.overrideUserInterfaceStyle
        let previousCategory = window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
            ? window.traitOverrides.preferredContentSizeCategory : nil
        defer {
            window.rootViewController = previous
            window.overrideUserInterfaceStyle = previousStyle
            if let previousCategory { window.traitOverrides.preferredContentSizeCategory = previousCategory }
            else { window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self) }
        }

        let root = DocumentReaderPage(title: "release-checklist.md", mime: "text/markdown", digest: "Markdown", noun: "file",
            reading: .markdown(file), review: model)
        window.rootViewController = root
        func capture(_ state: String, showing label: String, sheet: (() -> UIViewController)? = nil) async throws {
            for style in [UIUserInterfaceStyle.light, .dark] {
                for category in [UIContentSizeCategory.large, .extraExtraExtraLarge] {
                    window.overrideUserInterfaceStyle = style
                    window.traitOverrides.preferredContentSizeCategory = category
                    if let controller = sheet?() {
                        controller.modalPresentationStyle = .pageSheet
                        controller.sheetPresentationController?.detents = [.large()]
                        controller.sheetPresentationController?.prefersGrabberVisible = false
                        await withCheckedContinuation { continuation in
                            root.present(controller, animated: false) { continuation.resume() }
                        }
                    }
                    try await Task.sleep(for: .milliseconds(150))
                    window.layoutIfNeeded()
                    let shot = try UIKitComparison.capture(window)
                    try #require(shot.accessibility.contains { $0.label?.contains(label) == true }, "\(state) did not show \(label)")
                    let name = "\(state)-\(style == .light ? "light" : "dark")-\(category == .large ? "standard" : "largest")"
                    try UIKitComparison.ReviewArtifacts(folder: output).writeReferencePNG(shot.png, named: name)
                    if sheet != nil {
                        await withCheckedContinuation { continuation in
                            root.dismiss(animated: false) { continuation.resume() }
                        }
                    }
                }
            }
        }

        try await capture("reader-one-kind", showing: "1 note not sent · 4 open")
        #expect(model.saveReply(to: note, text: "Yes. I’ll time it and add the result."))
        func thread() -> UIViewController { ReviewNoteThread(model: model, noteID: note.id, close: {}) }
        try await capture("thread-drafted-reply", showing: "You · Not sent", sheet: thread)
        model.setState(of: note, to: .done)
        try await capture("thread-waiting-mark", showing: "Done · not sent", sheet: thread)
        try await capture("notes-list", showing: "Done · not sent · 3 replies · 1 not sent") {
            ReviewNotesList(model: model, openMark: { _ in }, close: {})
        }
        let extra = try #require(initial.notes.first { $0.id == "n1" })
        #expect(model.saveReply(to: extra, text: "I'll add the build link."))
        try await capture("reader-mixed", showing: "1 note, 2 replies and 1 mark not sent · 4 open")
        model.undoState(on: note.id)
        await model.send()
        try await capture("reader-refused", showing: ReviewReaderModel.markedRefusalSentence)
        try await capture("thread-refused", showing: "This note was removed, so the reply can't be sent.", sheet: thread)
    }

    private func releaseChecklist() throws -> (DocumentReview, String) {
        let file = """
        # Release checklist

        ## Before tagging

        - Attach the signed build.
        - Run a staging smoke test.
        - Link the release notes.

        ## During rollout

        - Start with a 10% rollout.
        - Watch the error rate.
        - Hand off to on-call.
        """
        var review = try #require(ReviewRoundSendVectors.sample("notes-only").reply?.review)
        review.rounds = Array(review.rounds.suffix(1))
        let user = ReviewAuthor(kind: "user", id: nil)
        let agent = ReviewAuthor(kind: "agent", id: review.agentId)
        let replies = [ReviewReply(id: "r1", author: user, text: "I can take staging.", createdAtMs: .milliseconds(1)),
                       ReviewReply(id: "r2", author: agent, text: "Thanks. Can you time the rollback too?", createdAtMs: .milliseconds(2))]
        let notes: [(String, ReviewNoteKind, String, String)] = [
            ("n1", .comment, "Keep the build link here.", "Attach the signed build."),
            ("n2", .finding, "The smoke test needs a named owner.", "Run a staging smoke test."),
            ("n3", .question, "Which dashboard should we watch?", "Watch the error rate."),
            ("n4", .finding, "Name the on-call owner.", "Hand off to on-call."),
        ]
        review.notes = try notes.map { id, kind, text, quote in
            ReviewNote(id: id, clientNoteId: nil, round: 2, author: agent, kind: kind, anchor: try anchor(quote, in: file),
                text: text, replacement: nil, severity: nil, attachments: [], state: .open, createdAtMs: .milliseconds(0),
                replies: id == "n2" ? replies : [])
        }
        return (review, file)
    }

    private func anchor(_ quote: String, in file: String) throws -> ReviewAnchor {
        let match = try #require(file.range(of: quote))
        let start = file[..<match.lowerBound].utf8.count
        return try ReviewAnchor(file: MarkdownAnchor.make(file: file, byteRange: start..<(start + quote.utf8.count)))
    }
}

private struct ReviewFrameClient: ManagementClient {
    let computerID: String? = ReviewVectors.computer
    let list: Data
    let get: Data
    let watch: Data
    let fault: FedFailure

    init(review: DocumentReview, list: Data, fault: ReviewRoundSendVectors.Fault) throws {
        self.list = list
        get = try JSONEncoder().encode(review)
        watch = try JSONEncoder().encode(ReviewWatchPage(review: review.id, cursor: "capture", events: [], more: false))
        self.fault = .moduleError(code: fault.code, message: fault.message, detail: fault.detail)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "review.list": return list
        case "review.watch": return watch
        case "review.get": return get
        case "review.round": throw fault
        default: throw ManagementCallError(message: method)
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
    }
}
