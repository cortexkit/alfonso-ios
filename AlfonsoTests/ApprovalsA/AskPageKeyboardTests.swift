import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Serves one ask and holds every clarification question until released, so
/// a test can look at the page's state while a question is away.
private actor HeldQuestionClient: ManagementClient {
    private var held: CheckedContinuation<Void, Never>?
    private var releaseRequested = false
    private let preceding: [[String: String]]

    init(preceding: [[String: String]] = []) { self.preceding = preceding }

    func release() {
        releaseRequested = true
        held?.resume()
        held = nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.askRequestClarification.rawValue else {
            throw ManagementCallError(message: "not served by this fixture: \(method)")
        }
        if !releaseRequested { await withCheckedContinuation { held = $0 } }
        let text = params["requestText"] as? String ?? ""
        return try JSONSerialization.data(withJSONObject: [
            "requestID": params["requestID"] as? String ?? "",
            "thread": preceding.map { ["who": $0["who"] ?? "agent", "text": $0["text"] ?? "", "atMs": 1_000] }
                + [["who": "user", "text": text, "atMs": 2_000]],
        ])
    }
}

/// The ask page keeps its controls while a send is away, and brings the box
/// being typed in fully into view above the keyboard.
@MainActor
struct AskPageKeyboardTests {
    /// A question in flight disables the page's controls but leaves the ask
    /// open, so the page keeps them on screen. Removing them shortened the
    /// page under the reader and left it scrolled to the top.
    @Test func anAskStaysOpenWhileAQuestionIsAway() async throws {
        let record = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.pending(id: "ask_q"))
        let client = HeldQuestionClient()
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(record)
        await model.refreshClarificationAvailability(requestID: "ask_q")

        // The task returns the thread's texts: thread entries can't leave it.
        let send = Task {
            await model.requestClarification(requestID: "ask_q", requestText: "Which service?")?.map(\.text)
        }
        #expect(await WatchTestSupport.eventually { model.isSubmitting })
        #expect(model.canAnswer(record) == false)
        #expect(model.isOpen(record))

        await client.release()
        #expect(await send.value == ["Which service?"])
        #expect(model.isOpen(record))
        #expect(model.canAnswer(record))
    }

    /// The page keeps controls visible while the ask is open, even when sends are disabled.
    @Test func thePageShowsItsControlsWhileTheAskIsOpen() throws {
        let page = try Self.source("Alfonso/Asks/AskDetailView.swift")
        let content = try Self.source("Alfonso/Asks/AskDetailContent.swift")
        #expect(page.contains("isOpen: model.isOpen(record)"))
        #expect(!content.contains("model.canAnswer("))
    }

    /// VoiceOver omits the ellipsis, so the accessibility tree cannot check the visible spelling.
    @Test func theSendingCapsuleDrawsASingleEllipsis() throws {
        let furniture = try Self.source("Alfonso/Asks/AskPageFurniture.swift")
        #expect(furniture.contains("AskPageUI.text(String(localized: .Asks.actionSending)"))
        #expect(String(localized: .Asks.actionSending) == "Sending…")
    }

    @Test func theQuestionBoxComesFullyIntoView() throws {
        let page = try Self.source("Alfonso/Asks/AskDetailView.swift")
        let content = try Self.source("Alfonso/Asks/AskDetailContent.swift")
        let composer = try #require(content.components(separatedBy: "func clarificationComposerSection").last)
        #expect(composer.contains("if focused, let card { self?.revealCard(card) }"))
        #expect(composer.contains("revealCard(block, afterKeyboardCloses: true)"))
        #expect(page.contains("guard revealWhenKeyboardCloses, keyboardHeight <= pageBottom, laidOutWidth == scroll.bounds.width"))
    }

    @Test func theAnswerBoxComesFullyIntoView() throws {
        let content = try Self.source("Alfonso/Asks/AskDetailContent.swift")
        let answer = try #require(content.range(of: "func freeTextSection"))
        let end = try #require(content.range(of: "func clarificationThreadSection"))
        #expect(content[answer.lowerBound..<end.lowerBound].contains("if focused, let card { self?.revealCard(card) }"))
    }

    @Test func aCardsScrollTargetLeavesRoomBelowIt() async throws {
        let ask = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.pending(id: "ask_card"))
        let page = AskDetailView(model: AskListViewModel(client: HeldQuestionClient()), ask: ask,
                                 sceneState: .background)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 350)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.layoutIfNeeded()
        let box = try #require(page.mentionEditors["clarification"])
        let card = try #require(box.superview?.superview?.superview)
        let scroll = page.scroll
        let size = scroll.contentSize
        page.revealCard(card, afterKeyboardCloses: true)
        func roomBelowCard() -> CGFloat {
            let bottom = card.convert(card.bounds, to: scroll).maxY
            return scroll.contentOffset.y + scroll.bounds.height - scroll.adjustedContentInset.bottom - bottom
        }
        #expect(await WatchTestSupport.eventually { abs(roomBelowCard() - 24) < 1 })
        #expect(scroll.contentSize == size, "revealing a card must not resize the page")
    }

    @Test func typingKeepsEveryAskEditorMountedAndFocused() throws {
        let simple = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.pending(id: "ask_typing"))
        let form = LiveUpdateTestRecords.decode("""
        {"requestID":"ask_typing_form","question":"A test form.","askedAt":1000,"answerKind":"form",
         "round":1,"revision":1,"rounds":[{"round":1,"questions":[
           {"id":"short","kind":"text","title":"Short answer","recommended":""},
           {"id":"long","kind":"long_text","title":"Long answer","recommended":""},
           {"id":"single","kind":"single","title":"One choice","options":[{"id":"a","label":"A"}]},
           {"id":"multi","kind":"multi","title":"Many choices","options":[{"id":"a","label":"A"}]},
           {"id":"number","kind":"number","title":"A number","recommended":1,"integer":true,"max":12}
         ]}]}
        """)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        for ask in [simple, form] {
            let model = AskListViewModel(client: HeldQuestionClient())
            model.syncFormDraft(with: ask)
            let isForm = ask.requestID == form.requestID
            if isForm {
                model.setFormValue(.own(""), question: "single", requestID: ask.requestID)
                model.setFormValue(.choicesWithOwn(["a"], ""), question: "multi", requestID: ask.requestID)
            }
            let page = AskDetailView(model: model, ask: ask, sceneState: .background)
            page.referenceDirectory = AgentCreatureDirectory()
            window.rootViewController = page
            window.makeKeyAndVisible()
            window.layoutIfNeeded()

            let prefix = "form-\(ask.requestID)-1-"
            let keys = isForm ? ["short", "long", "single-own", "multi-own"].map { prefix + $0 }
                : ["free-answer", "clarification"]
            for key in keys {
                let box = try #require(page.mentionEditors[key], Comment(rawValue: key))
                try Self.type("abc", into: box.editor, mountedAs: box, on: page, key: key,
                              ending: UITextView.textDidEndEditingNotification)
            }
            if isForm {
                let key = prefix + "number"
                let input = try #require(page.numberEditors[key])
                try Self.type("234", into: input, mountedAs: input, on: page, key: key,
                              ending: UITextField.textDidEndEditingNotification)
            }
        }
    }

    private static func type(_ text: String, into editor: UIView & UITextInput, mountedAs mount: UIView,
                             on page: AskDetailView, key: String, ending: Notification.Name) throws {
        let originalParent = try #require(mount.superview)
        let editorParent = try #require(editor.superview)
        let counter = EditingEndCounter(editor, notification: ending)
        try #require(editor.becomeFirstResponder(), Comment(rawValue: key))
        defer { editor.resignFirstResponder() }
        let reconfigurations = page.viewsReconfigured
        for character in text {
            editor.insertText(String(character))
            #expect(editor.isFirstResponder, Comment(rawValue: key))
            // Also exercise the refresh that observation schedules for a form draft write.
            page.refreshContent()
            page.view.layoutIfNeeded()
            #expect(editor.isFirstResponder, Comment(rawValue: key))
            #expect(counter.count == 0, Comment(rawValue: key))
            #expect(editor.superview === editorParent, Comment(rawValue: key))
            #expect(mount.superview === originalParent, Comment(rawValue: key))
            #expect(page.viewsReconfigured == reconfigurations, Comment(rawValue: key))
        }

        // Unlike typing, updating the mention directory rebuilds the surrounding page.
        let context = Comment(rawValue: key)
        let caret = try #require(editor.position(from: editor.beginningOfDocument, offset: 1), context)
        editor.selectedTextRange = editor.textRange(from: caret, to: caret)
        let ancestors = sequence(first: editor as UIView) { $0.superview }.map(ObjectIdentifier.init)
        page.referenceDirectory.update([.init(agentID: key, name: key, harness: "codex", session: key, creature: nil)])
        page.refreshContent()
        page.view.layoutIfNeeded()
        #expect(page.viewsReconfigured == reconfigurations + 1, context)
        #expect(editor.isFirstResponder, context)
        #expect(counter.count == 0, context)
        #expect(sequence(first: editor as UIView) { $0.superview }.map(ObjectIdentifier.init) == ancestors, context)
        let selection = try #require(editor.selectedTextRange, context)
        #expect(editor.offset(from: editor.beginningOfDocument, to: selection.start) == 1, context)
        #expect(selection.isEmpty, context)
    }

    private final class EditingEndCounter: NSObject {
        private(set) var count = 0

        init(_ editor: UIView, notification: Notification.Name) {
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(editingEnded), name: notification, object: editor)
        }

        @objc private func editingEnded() { count += 1 }
    }

    /// The file's text with every run of whitespace made one space, so a scan
    /// matches the code whatever its line breaks and indentation.
    private static func source(_ path: String) throws -> String {
        let root = TestFolders.repository
        let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Exercises the realised ask page with the reply held by a test client, not a
/// preview with its submitting flag set by hand.
@MainActor @Suite(.serialized)
struct AskSendProgressTests {
    @Test func clarificationWithScreenshotSettlesAfterReply() async throws { try await exercise(.question) }
    @Test func optionKeepsItsArmedFrameWhileSending() async throws { try await exercise(.option) }
    @Test func typedAnswerShowsProgressInItsCapsule() async throws { try await exercise(.typed) }
    @Test func formShowsProgressInItsCapsule() async throws { try await exercise(.form) }
    @Test func dismissalKeepsItsArmedFrameWhileSending() async throws { try await exercise(.dismiss) }

    @Test func clarificationMentionsStayAboveNewReplies() async throws {
        let fixture = try ClarificationPage(turns: 8, mentionSource: { prefix in
            let names = ["ALE", "ASTER", "BIRCH", "CORAL", "MO", "SUKI"]
            return MentionSuggestions.fleet(names.map { .agent($0, detail: "Studio", creature: nil) }, prefix: prefix)
        })
        defer { fixture.close() }
        let page = fixture.page, window = fixture.window, scroll = page.scroll
        try await fixture.focusQuestion(withSoftwareKeyboard: runsWithSoftwareKeyboard)
        let box = try #require(page.mentionEditors["clarification"])
        fixture.editor.insertText(" @")
        try fixture.appendReply()
        try await fixture.waitForThread(9)
        if !runsWithSoftwareKeyboard {
            let bottom = box.convert(box.bounds, to: scroll).maxY
            scroll.contentOffset.y = bottom - scroll.bounds.height * 0.65
            window.layoutIfNeeded()
        }
        let list = box.suggestions
        try #require(!list.isHidden && list.items.count == 6)
        let thread = try #require(page.clarificationThreadView)
        let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
        let field = box.convert(box.bounds, to: scroll)
        let card = try #require(box.superview?.superview as? AskPageCard)
        let input = card.convert(card.bounds, to: scroll)
        let menu = list.convert(list.bounds, to: scroll)
        #expect(viewport.insetBy(dx: -1, dy: -1).contains(menu))
        #expect(menu.maxY <= input.minY - MentionTextBoxView.listGap + 0.5)
        #expect(menu.minX <= field.minX && menu.maxX >= field.maxX)
        let rows = (menu.height - 2 * MentionSuggestionListView.verticalPadding) / MentionSuggestionListView.rowHeight
        #expect(rows >= 1 && rows == rows.rounded())
        let first = try #require(MentionRenderTestsHelpers.descendants(list).first {
            $0.accessibilityIdentifier == "mention-suggestion-ALE"
        } as? UIControl)
        let point = first.convert(CGPoint(x: first.bounds.midX, y: first.bounds.midY), to: scroll)
        try #require(thread.convert(thread.bounds, to: scroll).contains(point), "The name needs to be over the thread.")
        // Check stacking separately: the old hit-test override sent taps to a covered name.
        let column = try #require(scroll.subviews.first { thread.isDescendant(of: $0) })
        let layers = try #require(scroll.layer.sublayers)
        let listIndex = try #require(layers.firstIndex(of: list.layer))
        let columnIndex = try #require(layers.firstIndex(of: column.layer))
        #expect(listIndex > columnIndex && list.layer.zPosition >= column.layer.zPosition)
        #expect(window.hitTest(scroll.convert(point, to: window), with: nil) === first)
        first.sendActions(for: .touchUpInside)
        #expect(box.text == "Why\nNow @ALE ")
        #expect(fixture.editor.isFirstResponder && list.isHidden)
    }

    @Test func pendingQuestionKeepsTheEditorAndPageInPlace() async throws {
        let fixture = try ClarificationPage(turns: 2)
        defer { fixture.close() }
        try await fixture.focusQuestion(withSoftwareKeyboard: runsWithSoftwareKeyboard)
        let parents = fixture.editorAncestors
        let before = try fixture.geometry()
        let focusEnds = fixture.editingEnds
        try fixture.activateSend()
        var largestMovement: CGFloat = 0
        var keptHierarchyAndFocus = true
        try await Self.waitForLayout("the pending question did not show Sending") {
            let current = try fixture.geometry()
            largestMovement = max(largestMovement, current.distance(from: before))
            keptHierarchyAndFocus = keptHierarchyAndFocus && fixture.editorAncestors == parents
                && fixture.editor.isFirstResponder && fixture.editingEnds == focusEnds
            return fixture.model.isSubmitting && fixture.button("Sending") != nil
        }
        // Sample a rendered frame with the call still held, not just the button's model state.
        await Self.nextLayoutFrame()
        let last = try fixture.geometry()
        largestMovement = max(largestMovement, last.distance(from: before))
        #expect(keptHierarchyAndFocus && fixture.editorAncestors == parents && fixture.editor.isFirstResponder
                && fixture.editingEnds == focusEnds, "The pending send detached the editor or ended editing.")
        #expect(largestMovement <= 1, "The pending send moved the page or question box by \(largestMovement) pt.")
        await fixture.client.release()
        try await fixture.waitForSentQuestion(withSoftwareKeyboard: runsWithSoftwareKeyboard)
    }

    /// The field stays editable while its question is away. A reply clears it
    /// only when it still holds that question, whether this page sent it or
    /// the thread arrives later without this page's own send.
    @Test(arguments: [true, false], [true, false])
    func aSentQuestionLeavesTheWordsTypedSince(sentHere: Bool, typesMore: Bool) async throws {
        let fixture = try ClarificationPage(turns: 2)
        defer { fixture.close() }
        try await fixture.focusQuestion(withSoftwareKeyboard: false)
        let question = fixture.editor.text ?? ""
        var send: Task<Void, Never>?
        if sentHere {
            try fixture.activateSend()
        } else {
            let model = fixture.model, requestID = fixture.page.ask.requestID
            send = Task { _ = await model.requestClarification(requestID: requestID, requestText: question) }
        }
        try #require(await WatchTestSupport.eventually { fixture.model.isSubmitting })
        if typesMore { fixture.editor.insertText(" And who checks it?") }
        let left = typesMore ? question + " And who checks it?" : ""

        await fixture.client.release()
        await send?.value
        try await fixture.waitForThread(3)
        #expect(await WatchTestSupport.eventually { !fixture.model.isSubmitting && fixture.editor.text == left })
        #expect(fixture.page.clarificationText == left)
        #expect(fixture.editor.text == left)
    }

    // This proof needs the system keyboard's real inset and dismissal events.
    // The usual test simulator may have its hardware keyboard connected.
    @Test(.enabled(if: runsWithSoftwareKeyboard, "Requires the simulator software keyboard"), arguments: [2, 14])
    func sentQuestionSettlesAboveTheBottomSafeArea(turns: Int) async throws {
        let fixture = try ClarificationPage(turns: turns)
        defer { fixture.close() }
        try await fixture.focusQuestion()
        try fixture.activateSend()
        await fixture.client.release()
        try await fixture.waitForSentQuestion()
        let room = try fixture.roomBelowComposer()
        #expect(abs(room - 24) <= 1, "After \(turns) prior turns, the cleared composer had \(room) pt below it, not 24 pt.")
    }

    @Test(.enabled(if: runsWithSoftwareKeyboard, "Requires the simulator software keyboard"))
    func liveRefreshKeepsTheAnswerKeyboardOpen() async throws {
        let client = RefreshingAskClient(photo: try #require(UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32))
            .image { context in UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 32, height: 32)) }.pngData()))
        let ask = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.pending(id: "ask_keyboard_refresh"))
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(ask)
        let directory = AgentCreatureDirectory()
        let page = AskDetailView(model: model, ask: ask, sceneState: .background)
        page.referenceDirectory = directory
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.layoutIfNeeded()
        page.updatePageInsets(top: page.view.safeAreaInsets.top, bottom: page.view.safeAreaInsets.bottom)
        window.layoutIfNeeded()
        let editor = try #require(page.mentionEditors["free-answer"]?.editor)
        let events = AnswerKeyboardEvents(editor)
        try #require(editor.becomeFirstResponder())
        defer { editor.resignFirstResponder() }
        editor.insertText("Keep this text")
        try await Self.waitForLayout("the software keyboard did not show") {
            events.shows > 0 && !page.scroll.isScrollAnimating
                && page.scroll.contentInset.bottom > window.safeAreaInsets.bottom
        }
        let selection = NSRange(location: 5, length: 0)
        editor.selectedRange = selection
        let ancestors = sequence(first: editor as UIView) { $0.superview }.map(ObjectIdentifier.init)

        func checkEditor(after trigger: String, visibleY: CGFloat, ends: Int, hides: Int) async {
            // Keyboard notifications can arrive on the next frame, after layout has already completed.
            await Self.nextLayoutFrame()
            window.layoutIfNeeded()
            let context = Comment(rawValue: trigger)
            #expect(events.ends == ends, context)
            #expect(events.hides == hides, context)
            #expect(editor.isFirstResponder, context)
            #expect(editor.window === window, context)
            #expect(editor.selectedRange == selection, context)
            #expect(editor.text == "Keep this text", context)
            #expect(sequence(first: editor as UIView) { $0.superview }.map(ObjectIdentifier.init) == ancestors, context)
            #expect(abs(editor.convert(editor.bounds, to: window).minY - visibleY) <= 1, context)
        }

        func checkpoint() -> (Int, CGFloat, Int, Int) {
            (page.viewsReconfigured, editor.convert(editor.bounds, to: window).minY, events.ends, events.hides)
        }
        var (renders, visibleY, ends, hides) = checkpoint()
        let unchangedOffset = page.scroll.contentOffset
        directory.update([.init(agentID: "unrelated", name: "Another agent", harness: "codex", session: "other", creature: nil)])
        try await Self.waitForLayout("the fleet change was not rendered") { page.viewsReconfigured > renders }
        await checkEditor(after: "fleet directory update", visibleY: visibleY, ends: ends, hides: hides)
        #expect(page.scroll.contentOffset == unchangedOffset)
        (renders, visibleY, ends, hides) = checkpoint()
        let updated = await model.loadDetail(requestID: ask.requestID)
        #expect(updated?.thread?.count == 1)
        try await Self.waitForLayout("the fetched clarification was not rendered") {
            page.viewsReconfigured > renders && page.clarificationThreadView?.preparedRowCount == 1
        }
        await checkEditor(after: "ask.get added a clarification and attachment", visibleY: visibleY, ends: ends, hides: hides)

        (renders, visibleY, ends, hides) = checkpoint()
        let ref = AskAttachmentRef.inline(0)
        let fetch = Task { await model.fetchAttachment(requestID: ask.requestID, ref: ref) }
        defer { Task { await client.releasePhoto() } }
        try await Self.waitForLayout("the loading attachment was not rendered") {
            page.viewsReconfigured > renders && model.attachmentFetchState(requestID: ask.requestID, ref: ref) == .loading
        }
        await checkEditor(after: "attachment began loading", visibleY: visibleY, ends: ends, hides: hides)

        (renders, visibleY, ends, hides) = checkpoint()
        await client.releasePhoto()
        await fetch.value
        try await Self.waitForLayout("the fetched photo preview was not rendered") {
            page.viewsReconfigured > renders && model.attachmentPhotoPreviews[ask.requestID]?[ref] != nil
        }
        await checkEditor(after: "attachment finished with a photo preview", visibleY: visibleY, ends: ends, hides: hides)
        #expect(events.ends == 0)
        #expect(events.hides == 0)
    }

    private final class AnswerKeyboardEvents: NSObject {
        private(set) var shows = 0
        private(set) var hides = 0
        private(set) var ends = 0

        init(_ editor: UITextView) {
            super.init()
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(didShow), name: UIResponder.keyboardDidShowNotification, object: nil)
            center.addObserver(self, selector: #selector(willHide), name: UIResponder.keyboardWillHideNotification, object: nil)
            center.addObserver(self, selector: #selector(didEnd), name: UITextView.textDidEndEditingNotification, object: editor)
        }

        @objc private func didShow() { shows += 1 }
        @objc private func willHide() { hides += 1 }
        @objc private func didEnd() { ends += 1 }
    }

    private actor RefreshingAskClient: ManagementClient {
        let photo: Data
        private var held: CheckedContinuation<Void, Never>?
        private var released = false

        init(photo: Data) { self.photo = photo }

        func isOperationAvailable(_ method: String) async -> Bool { method != FedOperation.artifactReadRange.rawValue }

        func releasePhoto() {
            released = true
            held?.resume()
            held = nil
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case "ask.get":
                return Data("""
                {"requestID":"ask_keyboard_refresh","question":"A test ask.","askedAt":1000,"askerSessionID":"session_agent",
                 "thread":[{"who":"agent","text":"The rollout can wait.","atMs":2000}],
                 "attachments":[{"index":0,"title":"Rollout.png","mime":"image/png","byteCount":\(photo.count)}]}
                """.utf8)
            case "ask.attachment_content":
                if !released { await withCheckedContinuation { held = $0 } }
                return try JSONSerialization.data(withJSONObject: [
                    "requestID": "ask_keyboard_refresh", "index": 0, "title": "Rollout.png", "mime": "image/png",
                    "byteCount": photo.count, "nextOffset": photo.count, "contentB64": photo.base64EncodedString(),
                ])
            default:
                throw ManagementCallError(message: "\(method) is not served by this fixture")
            }
        }
    }

    @Test func aReplyKeepsTheComposerAnchoredOnlyAtTheBottomPosition() async throws {
        let fixture = try ClarificationPage(turns: 4)
        defer { fixture.close() }
        try await fixture.waitForThread(4)
        let scroll = fixture.page.scroll
        let room = try fixture.roomBelowComposer()
        scroll.contentOffset.y += 24 - room
        try await Self.waitForLayout("the reader could not reach the 24 pt position") {
            try abs(fixture.roomBelowComposer() - 24) <= 1
        }
        let before = try fixture.geometry().box.maxY

        try fixture.appendReply()
        try await fixture.waitForThread(5)
        let after = try fixture.geometry().box.maxY
        #expect(abs(after - before) <= 1, "The reply moved the anchored composer by \(after - before) pt.")

        scroll.contentOffset.y -= 90
        let away = scroll.contentOffset.y
        try fixture.appendReply()
        try await fixture.waitForThread(6)
        #expect(abs(scroll.contentOffset.y - away) <= 1, "A reply should not move the reader back to the composer.")
    }

    /// The long limit is for GitHub's small machines. Nothing waits for it that may stay false.
    /// `state` says after the limit what the page looked like, for a failure that only happens there.
    private static func waitForLayout(_ message: String, state: () -> String = { "" }, _ ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if try ready() { return }
            await nextLayoutFrame()
        }
        try #require(Bool(false), Comment(rawValue: "\(message) \(state())"))
    }

    private static func nextLayoutFrame() async {
        await withCheckedContinuation { continuation in
            let waiter = LayoutFrameWaiter(continuation)
            CADisplayLink(target: waiter, selector: #selector(LayoutFrameWaiter.tick(_:)))
                .add(to: .main, forMode: .common)
        }
    }

    private final class LayoutFrameWaiter: NSObject {
        let continuation: CheckedContinuation<Void, Never>

        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

        @objc func tick(_ link: CADisplayLink) {
            link.invalidate()
            continuation.resume()
        }
    }

    @MainActor private final class ClarificationPage: NSObject {
        let window: UIWindow
        let page: AskDetailView
        let model: AskListViewModel
        let client: HeldQuestionClient
        let editor: UITextView
        private let turns: Int
        private weak var previousKeyWindow: UIWindow?
        private(set) var editingEnds = 0
        private var keyboardShown = false
        private var keyboardHidden = false

        init(turns: Int, mentionSource: MentionSuggestionSource? = nil) throws {
            self.turns = turns
            let entries = (0..<turns).map { index in
                ["who": index.isMultiple(of: 2) ? "user" : "agent", "text": "Turn \(index): " + String(repeating: "Should this be rolled out to all accounts? ", count: index % 4 + 1)]
            }
            let record = try Self.record(entries.map { ["who": $0["who"] ?? "agent", "text": $0["text"] ?? "", "atMs": 1_000] })
            let client = HeldQuestionClient(preceding: entries)
            self.client = client
            let model = AskListViewModel(client: client)
            self.model = model
            model.applyLiveRecord(record)
            let page = AskDetailView(model: model, ask: record, sceneState: .background, mentionSource: mentionSource)
            self.page = page
            page.loadViewIfNeeded()
            editor = try #require(page.mentionEditors["clarification"]?.editor)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            previousKeyWindow = scene.keyWindow
            super.init()
            window.rootViewController = page
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            page.updatePageInsets(top: page.view.safeAreaInsets.top, bottom: page.view.safeAreaInsets.bottom)
            window.layoutIfNeeded()
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(didShowKeyboard), name: UIResponder.keyboardDidShowNotification, object: nil)
            center.addObserver(self, selector: #selector(didHideKeyboard), name: UIResponder.keyboardDidHideNotification, object: nil)
            center.addObserver(self, selector: #selector(didEndEditing), name: UITextView.textDidEndEditingNotification, object: editor)
        }

        @objc private func didShowKeyboard() { keyboardShown = true; keyboardHidden = false }
        @objc private func didHideKeyboard() { keyboardHidden = true }
        @objc private func didEndEditing() { editingEnds += 1 }

        private static func record(_ entries: [[String: Any]]) throws -> AskRequest {
            let raw = try JSONSerialization.data(withJSONObject: [
                "requestID": "ask_keyboard_anchor", "question": "Which rollout should we use?", "askedAt": 100,
                "thread": entries,
            ])
            return try JSONDecoder().decode(AskRequest.self, from: raw)
        }

        private var composer: AskPageColumn? {
            page.mentionEditors["clarification"]?.superview?.superview?.superview as? AskPageColumn
        }

        var editorAncestors: [ObjectIdentifier] {
            sequence(first: editor as UIView) { $0.superview }.map(ObjectIdentifier.init)
        }

        struct Geometry {
            let offset: CGFloat
            let box: CGRect

            func distance(from other: Self) -> CGFloat {
                max(abs(offset - other.offset), abs(box.minX - other.box.minX), abs(box.minY - other.box.minY),
                    abs(box.width - other.box.width), abs(box.height - other.box.height))
            }
        }

        func geometry() throws -> Geometry {
            window.layoutIfNeeded()
            let scroll = page.scroll
            let composer = try #require(composer)
            var box = composer.convert(composer.bounds, to: window)
            let displayedOffset = scroll.layer.presentation()?.bounds.minY ?? scroll.contentOffset.y
            box.origin.y += scroll.contentOffset.y - displayedOffset
            return Geometry(offset: displayedOffset, box: box)
        }

        func roomBelowComposer() throws -> CGFloat {
            window.bounds.maxY - window.safeAreaInsets.bottom - (try geometry().box.maxY)
        }

        func button(_ label: String) -> AskPageButton? {
            func find(_ view: UIView) -> AskPageButton? {
                if let button = view as? AskPageButton, button.accessibilityLabel == label { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            return composer.flatMap(find)
        }

        func focusQuestion(withSoftwareKeyboard: Bool = true) async throws {
            try await waitForThread(turns)
            if !withSoftwareKeyboard { editor.inputView = UIView(frame: .zero) }
            try #require(editor.becomeFirstResponder())
            editor.insertText("Why\nNow")
            let failure = withSoftwareKeyboard ? "the software keyboard did not show" : "the focused composer did not finish laying out"
            try await AskSendProgressTests.waitForLayout(failure) {
                window.layoutIfNeeded()
                let ready = !withSoftwareKeyboard || (keyboardShown && page.scroll.contentInset.bottom > window.safeAreaInsets.bottom)
                return ready && !page.scroll.isScrollAnimating && button("Send question")?.isEnabled == true
            }
        }

        func activateSend() throws { try #require(button("Send question")?.accessibilityActivate() == true) }

        func waitForSentQuestion(withSoftwareKeyboard: Bool = true) async throws {
            try await AskSendProgressTests.waitForLayout("the successful question did not dismiss the keyboard") {
                (!withSoftwareKeyboard || keyboardHidden) && !model.isSubmitting && !editor.isFirstResponder && editor.text.isEmpty
            }
            try await waitForThread(turns + 1)
        }

        func waitForThread(_ count: Int) async throws {
            var previous: Geometry?
            try await AskSendProgressTests.waitForLayout("the \(count)-turn thread did not finish laying out:", state: {
                let thread = page.clarificationThreadView
                return "\(thread?.input.entries.count ?? -1) entries, \(thread?.preparedRowCount ?? -1) prepared, scrolling \(page.scroll.isScrollAnimating), "
                    + "animations \(page.scroll.layer.animationKeys() ?? []), \(previous.map { "\($0)" } ?? "no geometry")"
            }) {
                let current = try geometry()
                defer { previous = current }
                return page.clarificationThreadView?.input.entries.count == count
                    && page.clarificationThreadView?.preparedRowCount == count
                    && !page.scroll.isScrollAnimating
                    && page.scroll.layer.animationKeys()?.isEmpty != false
                    && previous.map { current.distance(from: $0) < 0.1 } == true
            }
        }

        func appendReply() throws {
            var changed = page.current
            let at = 3_000 + (changed.thread?.count ?? 0)
            let reply = try #require(Self.record([["who": "agent", "text": "I checked: that can wait for the next release.",
                                                   "atMs": at]]).thread?.first)
            changed.thread?.append(reply)
            model.applyLiveRecord(changed)
        }

        func close() {
            editor.resignFirstResponder()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
            Task { [client] in await client.release() }
        }
    }

    // Run with an external AXe driver that waits for the ready-for-tap marker
    // and taps Send question at the coordinates it contains. Only the simulator
    // named by ALFONSO_ASK_REPLAY_UDID may request a tap.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_ASK_REPLAY_UDID"] != nil))
    func focusedQuestionSettlesAfterReadingLargeAttachments() async throws {
        let files = [1_160_000, 1_390_000, 1_510_000].enumerated().map {
            ReplayMarkdown(number: $0.offset + 1, byteCount: $0.element)
        }
        let page = try await Page(.question, style: .light, markdown: files)
        defer { page.close() }
        try await page.prepare()
        let field = try #require(page.questionField)
        // The field stays first responder, as with a hardware keyboard. The
        // simulator's software keyboard must not cover the physical tap target.
        field.inputView = UIView(frame: .zero)
        try #require(field.becomeFirstResponder())

        // Initial focus may animate the scroll to the question. Let it finish
        // before moving back to the attachments without dragging the keyboard.
        try await Task.sleep(for: .milliseconds(500))
        let scroll = try #require(page.views.compactMap { $0 as? UIScrollView }.first)
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        let open = "Open \(files[1].title)"
        try await Self.until("the middle Markdown attachment did not appear") { page.isInViewport(open) }
        try #require(field.isFirstResponder)
        try page.tap(open)
        try await Self.until("the attachment reader did not open", within: .seconds(10)) {
            page.window.rootViewController?.presentedViewController != nil
        }
        try await Self.until("the reader did not load all three Markdown files", within: .seconds(15)) {
            files.allSatisfy { file in
                guard case let .loaded(payload) = page.model.attachmentFetchState(
                    requestID: page.ask.requestID, ref: .artifact(file.id)) else { return false }
                return payload.byteCount == file.bytes.count
            }
        }
        try #require(field.isFirstResponder, "the question lost focus while the reader was open")
        let reader = try #require(page.window.rootViewController?.presentedViewController)
        try page.tap("Close", in: reader.view)
        try await Self.until("the attachment reader did not close", within: .seconds(30)) {
            page.window.rootViewController?.presentedViewController == nil
        }

        try #require(page.questionField?.isFirstResponder == true, "the question lost focus when the reader closed")
        try await page.prepare(pickPhoto: false)
        try await Task.sleep(for: .milliseconds(350))
        try #require(page.questionField?.isFirstResponder == true)
        try #require(page.photoCount == 1)
        let sendFrame = try #require(page.button("Send question")).accessibilityFrame
        try #require(!sendFrame.isEmpty && page.screenFrame(of: page.window).contains(sendFrame))
        let tappedAt = ContinuousClock.now
        try Self.requestPhysicalSendTap(at: CGPoint(x: sendFrame.midX, y: sendFrame.midY))
        let repliedAt = try await page.whileHeld {
            try #require(page.questionField?.isFirstResponder == true, "the physical tap dismissed the field before the reply")
        }
        try await Self.until("the focused page did not settle within two seconds of the physical tap", since: tappedAt) {
            !page.model.isSubmitting && page.spinners.isEmpty && page.button("Send question") != nil
                && page.questionField?.text.isEmpty == true && page.questionField?.isFirstResponder == false
                && page.photoCount == 0 && page.model.clarificationPhotos[page.ask.requestID] == nil
                && page.model.sentClarificationThreads[page.ask.requestID]?.count == 17
                && page.model.currentRecord(opened: page.ask, detail: nil).thread?.last?.text == Self.question
                && page.showsThreadText(Self.question)
        }
        let settledAt = ContinuousClock.now
        #expect(tappedAt.duration(to: settledAt) < .seconds(2))
        print("Focused ask replay: tap request to completion \(tappedAt.duration(to: settledAt)); reply to completion \(repliedAt.duration(to: settledAt))")
    }

    private static func requestPhysicalSendTap(at point: CGPoint) throws {
        let environment = ProcessInfo.processInfo.environment
        let udid = try #require(environment["SIMULATOR_UDID"])
        try #require(udid == environment["ALFONSO_ASK_REPLAY_UDID"], "only the claimed simulator may receive taps")
        // The tap driver reads this marker before sending the physical tap.
        let marker = TestFolders.repository
            .appendingPathComponent("target/scratch/ask-freeze-1126/ready-for-tap")
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "\(udid) synthetic-focused send\nSend question\n\(point.x) \(point.y)\n"
            .write(to: marker, atomically: true, encoding: .utf8)
    }

    @Test func aSendFromAnotherPageDoesNotDrawProgressHere() async throws {
        let page = try await Page(.question, style: .light)
        defer { page.close() }
        try await page.prepare(pickPhoto: false)
        let send = Task {
            _ = await page.model.requestClarification(requestID: page.ask.requestID, requestText: "From another page")
        }
        _ = try await page.whileHeld {
            try await Self.until("an external send did not disable the page's control") {
                page.button("Send question")?.accessibilityTraits.contains(.notEnabled) == true
            }
            #expect(page.spinners.isEmpty)
        }
        await send.value
    }

    private enum Control: String {
        case question, option, typed, form, dismiss

        var label: String {
            switch self {
            case .question: "Send question"
            case .option: "Stage the rollout"
            case .typed: "Send answer"
            case .form: "Send answers"
            case .dismiss: "Dismiss this ask"
            }
        }

        var armedLabel: String {
            switch self {
            case .question, .option: label
            // The fixture computer offers parking, so Dismiss is a row of the
            // action card, whose height stays the same when armed: the
            // confirmation replaces the line under it.
            case .dismiss: "Dismiss this ask. Tap again to dismiss it without answering."
            case .typed, .form: "Tap again to send"
            }
        }

        var progressLabel: String {
            switch self {
            case .question, .form: "Sending"
            case .option, .typed: "Sending answer"
            case .dismiss: "Dismissing the ask"
            }
        }
    }

    private static let question = "Does this screenshot show the right threshold?"
    private static let answer = "Roll out to internal testers first."
    private static let capture = TestRenders.isEnabled

    private func exercise(_ control: Control) async throws {
        let styles: [UIUserInterfaceStyle] = Self.capture ? [.light, .dark] : [.light]
        for style in styles {
            let page = try await Page(control, style: style)
            defer { page.close() }
            try await page.prepare()
            if control != .question {
                let unarmed = try #require(page.button(control.label)).accessibilityFrame
                try page.tap(control.label)
                try await Self.until("the first tap arms without sending") {
                    guard let armed = page.button(control.armedLabel),
                          !armed.accessibilityTraits.contains(.notEnabled) else { return false }
                    return control.armedLabel != control.label || armed.accessibilityFrame.height > unarmed.height
                }
                #expect(await page.client.sendCount == 0)
                #expect(page.spinners.isEmpty)
            }
            let measuredEvidence: AskEvidenceRowsView?
            if control == .question {
                try await Self.until("the evidence rows have been measured before sending") {
                    page.evidence?.preparedRowCount == 4
                }
                measuredEvidence = try #require(page.evidence)
            } else {
                measuredEvidence = nil
            }
            let before = try #require(page.button(control.armedLabel)).accessibilityFrame
            try #require(!before.isEmpty)
            try page.tap(control.armedLabel)
            let repliedAt = try await page.whileHeld {
                try await Self.until("the held send is named on its button and draws one spinner") {
                    page.button(control.progressLabel) != nil && page.spinners.count == 1
                }
                // The sending row is new; measure it after the layout pass that
                // places it, not between its insertion and that pass.
                page.window.layoutIfNeeded()
                let sendingButton = try #require(page.button(control.progressLabel))
                let spinner = try #require(page.spinners.first)
                if let measuredEvidence {
                    #expect(page.evidence === measuredEvidence, "Sending must not discard the measured evidence rows")
                }
                #expect(sendingButton.accessibilityTraits.contains(.notEnabled))
                #expect(sendingButton.accessibilityFrame == before)
                #expect(before.contains(page.screenFrame(of: spinner)))
                #expect(page.spinners.count == 1)
                #expect(page.button("Add photos")?.accessibilityTraits.contains(.notEnabled) == true)
                if control == .question || control == .form {
                    #expect(sendingButton.accessibilityLabel == "Sending")
                    #expect(page.screenFrame(of: spinner).maxX < before.midX)
                }
                if control == .question { #expect(page.photoCount == 1) }
                if Self.capture {
                    try await Task.sleep(for: .milliseconds(200))
                    try page.capture()
                }
            }
            try await Self.until("page did not settle within two seconds of the reply", since: repliedAt) {
                guard !page.model.isSubmitting, page.spinners.isEmpty, page.button(control.label) != nil else {
                    return false
                }
                guard control == .question else { return true }
                return page.questionField?.text.isEmpty == true && page.photoCount == 0
                    && page.model.currentRecord(opened: page.ask, detail: nil).thread?.last?.text == Self.question
                    && page.showsThreadText(Self.question)
            }
            #expect(page.button(control.progressLabel) == nil)
        }
    }

    private static func until(
        _ description: String, since start: ContinuousClock.Instant = .now, within timeout: Duration = .seconds(15),
        _ ready: () -> Bool
    ) async throws {
        let end = start + timeout
        while ContinuousClock.now < end {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(Bool(false), Comment(rawValue: description))
    }

    @MainActor
    private final class Page {
        let window: UIWindow
        private weak var previousKeyWindow: UIWindow?
        let control: Control
        let ask: AskRequest
        let client: HeldAskSendClient
        let environment: AppEnvironment
        var model: AskListViewModel { environment.projects.askEngine }

        init(_ control: Control, style: UIUserInterfaceStyle, markdown: [ReplayMarkdown] = []) async throws {
            self.control = control
            let raw = try Self.record(for: control, markdown: markdown)
            ask = try JSONDecoder().decode(AskRequest.self, from: raw)
            client = HeldAskSendClient(record: raw, markdown: markdown)
            environment = AppEnvironment(
                managementClient: client, transportDescription: "fixtures",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                pairingStateStore: InMemoryPairingStateStore(paired: true))
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            previousKeyWindow = scene.keyWindow
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            let ask = ask, model = model
            model.preserveDraft(for: ask,
                                clarification: control == .question ? AskSendProgressTests.question : nil,
                                answer: control == .typed ? AskSendProgressTests.answer : nil)
            let screen = AskRecordScreen(requestID: ask.requestID, engine: model, initial: ask,
                environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
            // Finish the first appearance before the test draws the window or
            // closes it, so neither lands in the middle of an appearance
            // transition, which makes UIKit log unbalanced appearance calls.
            do {
                try await AppearanceProbe().show(screen, in: window)
            } catch {
                close()
                throw error
            }
        }

        private static func record(for control: Control, markdown: [ReplayMarkdown]) throws -> Data {
            let now = Int64(Date().timeIntervalSince1970 * 1_000)
            if control == .form {
                var ask = try OwnAnswerVectors.open("single")
                ask.askedAt = now - 300_000
                return try JSONEncoder().encode(ask)
            }
            var record: [String: Any] = [
                "requestID": "ask_progress_\(control.rawValue)", "askedAt": now - 300_000, "askerSessionID": "ses_agent",
                "question": "Which rollout would you prefer for this release?",
                "options": [
                    ["label": "Stage the rollout", "description": "Start with the internal testers."],
                    ["label": "Roll out to everyone", "description": "Release the change to all accounts."],
                ],
            ]
            if control == .question {
                record["attachments"] = [
                    ["index": 0, "title": "Rollout analysis.md", "mime": "text/markdown", "byteCount": 1_200_000],
                    ["index": 1, "title": "Risk summary.txt", "mime": "text/plain", "byteCount": 8_140],
                    ["index": 2, "title": "Thresholds.csv", "mime": "text/csv", "byteCount": 4_216],
                    ["index": 3, "title": "Review packet.pdf", "mime": "application/pdf", "byteCount": 46_500],
                ]
                record["thread"] = [
                    ["who": "agent", "atMs": now - 240_000, "text": "I checked the numbers from the last three rollouts."],
                    ["who": "user", "atMs": now - 180_000, "text": "What happens if the error rate rises?"],
                    ["who": "agent", "atMs": now - 120_000, "text": "The rollout stops at the warning threshold."],
                    ["who": "agent", "atMs": now - 60_000, "text": "The threshold is in the second row of the dashboard."],
                ]
            }
            if !markdown.isEmpty {
                record["headAgentId"] = "fixture-rollout-reviewer"
                record["attachments"] = markdown.map(\.record)
                record["thread"] = (0..<16).map { sequence in
                    ["who": sequence.isMultiple(of: 2) ? "agent" : "user",
                     "atMs": now - 240_000 + Int64(sequence * 10_000),
                     "text": "Rollout review \(sequence + 1): compare the dashboard counts to the measurements."] as [String: Any]
                }
            }
            return try JSONSerialization.data(withJSONObject: record)
        }

        func prepare(pickPhoto: Bool = true) async throws {
            // Wait for the record and its saved draft before choosing a scroll position.
            try await AskSendProgressTests.until("the open page did not enable \(control.label)") {
                !self.model.isSubmitting && self.isEnabled(self.control.label)
            }
            if control == .dismiss {
                // Parking is read after the page opens and redraws Dismiss in
                // the action card. Wait for it, so the taps and frames below
                // are on the control the page settles on.
                try await AskSendProgressTests.until("the page did not read whether the ask can be parked") {
                    self.model.canChangeParking(requestID: self.ask.requestID)
                }
            }
            if control == .question && pickPhoto {
                let field = try #require(questionField)
                #expect(!field.isFirstResponder)
                #expect(field.text == AskSendProgressTests.question)
                // Feed a full-screen screenshot through the same JPEG preparation
                // used by the photo picker, without asking for library permission.
                let jpeg = try #require(image().jpegData(compressionQuality: 0.92))
                let decoded = try #require(UIImage(data: jpeg)?.cgImage)
                #expect(decoded.width == 1206 && decoded.height == 2622)
                let picked = try #require(AttachmentPreparer.prepare(
                    data: jpeg, filename: "screenshot.jpg",
                    capability: AttachmentCapability(acceptsAttachments: true, acceptedMimeTypes: ["image/jpeg"])))
                await client.setPhoto(picked.data)
                model.setPhotos([picked], requestID: ask.requestID, clarification: true)
                try await AskSendProgressTests.until("the picked screenshot did not reach the tray") { self.photoCount == 1 }
            }
            if control == .question || control == .dismiss {
                let scroll = try #require(views.compactMap { $0 as? UIScrollView }.first)
                let end = max(-scroll.adjustedContentInset.top, scroll.contentSize.height - scroll.bounds.height
                              + scroll.adjustedContentInset.bottom)
                scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            }
            try await AskSendProgressTests.until("the button was not in the viewport") {
                guard let button = self.button(self.control.label) else { return false }
                return self.screenFrame(of: self.window).contains(button.accessibilityFrame)
            }
        }

        func whileHeld(_ check: () async throws -> Void) async throws -> ContinuousClock.Instant {
            do {
                let end = ContinuousClock.now + .seconds(30)
                while await client.sendCount == 0, ContinuousClock.now < end {
                    try await Task.sleep(for: .milliseconds(10))
                }
                try #require(await client.sendCount == 1, "the tap never reached the held call: \(model.status.message ?? "no error")")
                try #require(model.isSubmitting)
                try await check()
            } catch {
                _ = await client.release()
                throw error
            }
            return await client.release()
        }

        var views: [UIView] {
            window.layoutIfNeeded()
            func walk(_ view: UIView) -> [UIView] {
                guard !view.isHidden, view.alpha > 0 else { return [] }
                return [view] + view.subviews.flatMap(walk)
            }
            return walk(window)
        }

        private func elements(in root: UIView) -> [NSObject] {
            window.layoutIfNeeded()
            var seen = Set<ObjectIdentifier>()
            func walk(_ element: NSObject) -> [NSObject] {
                guard seen.insert(ObjectIdentifier(element)).inserted else { return [] }
                if let view = element as? UIView, view.isHidden || view.alpha == 0 { return [] }
                var result = [element]
                if let view = element as? UIView { result += view.subviews.flatMap(walk) }
                let count = element.accessibilityElementCount()
                if count > 0 && count < 1_000 {
                    for index in 0..<count {
                        if let child = element.accessibilityElement(at: index) as? NSObject { result += walk(child) }
                    }
                }
                return result
            }
            return walk(root)
        }

        func button(_ label: String, in root: UIView? = nil) -> NSObject? {
            elements(in: root ?? window).first {
                $0.accessibilityTraits.contains(.button)
                    && $0.accessibilityLabel?.hasPrefix(label) == true
            }
        }

        func isEnabled(_ label: String) -> Bool {
            button(label)?.accessibilityTraits.contains(.notEnabled) == false
        }

        func isInViewport(_ label: String) -> Bool {
            guard let button = button(label) else { return false }
            return screenFrame(of: window).contains(button.accessibilityFrame)
        }

        func tap(_ label: String, in root: UIView? = nil) throws {
            let button = try #require(button(label, in: root))
            if let control = button as? UIControl {
                let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
                let hit = window.hitTest(center, with: nil)
                #expect(hit === control || hit?.isDescendant(of: control) == true, "a tap at \(center) cannot reach \(label)")
            }
            try #require(button.accessibilityActivate(), "could not activate \(label)")
        }

        var questionField: UITextView? {
            views.compactMap { $0 as? UITextView }.first { $0.accessibilityIdentifier == "ask-clarification-field" }
        }

        var photoCount: Int {
            views.compactMap { $0 as? AttachmentTrayView }.reduce(0) { $0 + $1.chips.count }
        }

        var evidence: AskEvidenceRowsView? {
            views.compactMap { $0 as? AskEvidenceRowsView }.first
        }

        func showsThreadText(_ text: String) -> Bool {
            if elements(in: window).contains(where: { $0.accessibilityLabel?.contains(text) == true }) { return true }
            return views.contains { ($0 as? UITextView)?.text == text && $0.accessibilityIdentifier != "ask-clarification-field" }
        }

        var spinners: [UIActivityIndicatorView] {
            views.compactMap { $0 as? UIActivityIndicatorView }.filter(\.isAnimating)
        }

        func screenFrame(of view: UIView) -> CGRect {
            window.convert(view.convert(view.bounds, to: window), to: window.screen.coordinateSpace)
        }

        private func image() -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
        }

        func capture() throws {
            let image = image()
            #expect(image.size == CGSize(width: 402, height: 874))
            guard let folder = try TestRenders.folder("ask-send-spinner") else { return }
            let style = window.overrideUserInterfaceStyle == .dark ? "dark" : "light"
            let path = folder.appendingPathComponent("\(control.rawValue)-\(style).png")
            try #require(image.pngData()).write(to: path, options: .atomic)
            print("Ask send spinner render: \(path.path)")
        }

        /// Hides the window with its root still attached, so UIKit can finish
        /// the page's disappearance before anything is detached.
        func close() {
            let wasKey = window.isKeyWindow
            window.isHidden = true
            if wasKey { previousKeyWindow?.makeKey() }
        }
    }
}

private let runsWithSoftwareKeyboard = ProcessInfo.processInfo.environment["ALFONSO_SOFTWARE_KEYBOARD_TESTS"] == "1"

private struct ReplayMarkdown: Sendable {
    let id: String
    let title: String
    let bytes: Data
    let digest: String

    init(number: Int, byteCount: Int) {
        id = "rollout-samples-\(number)"
        title = "Rollout samples \(number).md"
        var bytes = Data(capacity: byteCount)
        var batch = 1
        while bytes.count < byteCount {
            let log = String(repeating: "batch=\(batch) status=ok elapsed_ms=21 error_rate=0.2 window=10m\n", count: 512)
            let section = """
            ## Batch \(batch)

            Check the [rollout notes](notes/rollout.md) against the dashboard.
            - Sample window: 10 minutes
            - Observed error rate stays below the warning threshold.

            ```text
            \(log)```


            """
            bytes.append(contentsOf: section.utf8.prefix(byteCount - bytes.count))
            batch += 1
        }
        self.bytes = bytes
        digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    var record: [String: Any] {
        ["artifactId": id, "kind": "file", "title": title, "mime": "text/markdown",
         "byteCount": bytes.count, "sealed": true, "sha256": digest]
    }
}

/// Accepts screenshot staging and holds the resulting ask mutation. Only
/// clarification succeeds: refusing the other sends leaves their controls on
/// the open page so the test can see the labels come back.
private actor HeldAskSendClient: ManagementClient {
    private var record: Data
    private let markdown: [String: ReplayMarkdown]
    private var held: CheckedContinuation<Void, Never>?
    private var released = false
    private var photo: Data?
    private var landedOffsets: Set<Int> = []
    private var photoCommitted = false
    private(set) var sendCount = 0

    init(record: Data, markdown: [ReplayMarkdown]) {
        self.record = record
        self.markdown = Dictionary(uniqueKeysWithValues: markdown.map { ($0.id, $0) })
    }

    func setPhoto(_ data: Data) { photo = data }

    func release() -> ContinuousClock.Instant {
        let releasedAt = ContinuousClock.now
        released = true
        held?.resume()
        held = nil
        return releasedAt
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue:
            return record
        case FedOperation.askListPendingForUser.rawValue:
            return Data("{\"asks\":[".utf8) + record + Data("]}".utf8)
        case FedOperation.reviewList.rawValue:
            return try json(["reviews": []])
        case FedOperation.artifactStat.rawValue:
            let id = try #require(params["artifactId"] as? String)
            if id == "artifact-screenshot", let photo {
                let digest = SHA256.hash(data: photo).map { String(format: "%02x", $0) }.joined()
                return try json(["title": "screenshot.jpg", "mime": "image/jpeg", "size": photo.count,
                                 "sealed": true, "sha256": digest])
            }
            let file = try #require(markdown[id])
            return try json(["title": file.title, "mime": "text/markdown", "size": file.bytes.count,
                             "sealed": true, "sha256": file.digest])
        case FedOperation.artifactReadRange.rawValue:
            let id = try #require(params["artifactId"] as? String)
            let bytes = try #require(id == "artifact-screenshot" ? photo : markdown[id]?.bytes)
            let offset = try #require(params["offset"] as? Int)
            let length = try #require(params["length"] as? Int)
            try #require(offset >= 0 && length > 0 && offset + length <= bytes.count)
            return bytes.subdata(in: offset..<(offset + length))
        case FedOperation.attachmentBegin.rawValue:
            return try json(["attachmentId": "upload-screenshot", "chunkBytes": 262_144,
                             "maxBytes": 8_000_000, "expiresAt": 4_000_000_000_000])
        case FedOperation.attachmentAppend.rawValue:
            let offset = try #require(params["offset"] as? Int)
            landedOffsets.insert(offset)
            return try json(["landedOffset": offset])
        case FedOperation.attachmentStatus.rawValue:
            return try json(["landedOffsets": landedOffsets.sorted()])
        case FedOperation.attachmentCommit.rawValue:
            photoCommitted = true
            return try json(["committed": true])
        case FedOperation.askAttachmentContent.rawValue:
            let bytes = try #require(photo)
            return try json(["requestID": try #require(params["requestID"] as? String),
                             "artifactId": "artifact-screenshot", "title": "screenshot.jpg", "mime": "image/jpeg",
                             "byteCount": bytes.count, "contentB64": bytes.base64EncodedString()])
        case FedOperation.askRequestClarification.rawValue,
             FedOperation.askPersistAnswer.rawValue, FedOperation.askResolveUserAskChecked.rawValue:
            sendCount += 1
            if !released { await withCheckedContinuation { held = $0 } }
            guard method == FedOperation.askRequestClarification.rawValue else {
                throw ManagementCallError(message: "The fixture declined this send.")
            }
            let refs = params["attachments"] as? [[String: String]] ?? []
            var question: [String: Any] = ["who": "user", "text": try #require(params["requestText"] as? String),
                                           "atMs": try #require(params["atMs"] as? Int64)]
            if let photo {
                #expect(photoCommitted)
                #expect(refs == [["attachment_id": "upload-screenshot", "filename": "screenshot.jpg"]])
                question["attachments"] = [["artifactId": "artifact-screenshot", "kind": "file",
                                             "title": "screenshot.jpg", "mime": "image/jpeg", "sealed": true,
                                             "byteCount": photo.count]]
            }
            var raw = try #require(JSONSerialization.jsonObject(with: record) as? [String: Any])
            let thread = (raw["thread"] as? [[String: Any]] ?? []) + [question]
            raw["thread"] = thread
            record = try json(raw)
            return try json(["requestID": try #require(params["requestID"] as? String), "thread": thread])
        default:
            throw ManagementCallError(message: "Not served by the held ask fixture: \(method)")
        }
    }

    private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
}
