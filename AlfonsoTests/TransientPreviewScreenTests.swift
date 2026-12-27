import Foundation
import Testing
import UIKit
@testable import Alfonso

/// The card page and the bell row for a card with a temporary preview, hosted
/// over Cingulate's `transient-preview-v1` samples. Each page gets its own
/// notification center, so the app's real moves to the background never
/// reach it and the tests can post their own.
@MainActor @Suite(.serialized)
struct TransientPreviewScreenTests: AsyncPredicateTestWaits {
    typealias S = TransientPreviewSamples

    /// A line of the sample draft that appears nowhere else on the page.
    static let draftLine = "zoe@example.com"

    /// One card page over a scripted computer, in its own window.
    struct Page {
        let client: TransientPreviewTestClient
        let store: ElicitationStore
        let notifications: NotificationCenter
        let record: ElicitationRecord
        let card: ElicitationCardView
        let window: UIWindow
        let previous: UIWindow

        func close() {
            card.removeFromSuperview()
            window.isHidden = true
            previous.makeKey()
        }
    }

    static let clock: @Sendable () -> Date = { Date(timeIntervalSince1970: 10) }

    /// Opens the card from `sample`'s `get` step. Each of `opens` answers one
    /// `consent.preview_open` in turn, the first held by `gate` if given.
    private func page(_ sample: String = "phone", opens: [TransientPreviewTestClient.Reply],
                      gate: SecretTestGate? = nil, raw: [String: Any]? = nil,
                      clock: @escaping @Sendable () -> Date = Self.clock) async throws -> Page {
        let client = TransientPreviewTestClient()
        let notifications = NotificationCenter()
        let store = ElicitationStore(clients: [client], now: clock, notifications: notifications)
        let card = try raw ?? S.result(sample, "get")
        await client.always(.consentGet, .framed(try S.framedGet(card)))
        for (index, reply) in opens.enumerated() {
            await client.script(.consentPreviewOpen, reply, gate: index == 0 ? gate : nil)
        }
        let id = try #require(card[ElicitationWireKeys.elicitationID] as? String)
        let record = try #require(await store.loadRecord(id: id))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let view = ElicitationCardView(store: store, record: record, clock: clock, notifications: notifications)
        // Finish the window transition before mounting the card. Tests can
        // then close it synchronously, before its queued preview starts.
        let previous = try #require(scene.keyWindow)
        let container = UIView()
        do {
            try await AppearanceProbe().show(ApprovalCardTestHost(container), in: window)
        } catch {
            window.isHidden = true
            previous.makeKey()
            throw error
        }
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
        window.layoutIfNeeded()
        return Page(client: client, store: store, notifications: notifications, record: record,
                    card: view, window: window, previous: previous)
    }

    private func opened(_ sample: String = "phone") throws -> TransientPreviewTestClient.Reply {
        .framed(try S.framed(sample, "preview_open"))
    }

    // MARK: Finding things on the page

    static func views(in root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { views(in: $0) }
    }

    static func textView(_ page: Page) -> TransientPreviewTextView? {
        views(in: page.card).compactMap { $0 as? TransientPreviewTextView }.first
    }

    static func section(_ page: Page) -> TransientPreviewSection? {
        views(in: page.card).compactMap { $0 as? TransientPreviewSection }.first
    }

    static func button(_ page: Page, _ label: String) -> AskPageButton? {
        views(in: page.card).compactMap { $0 as? AskPageButton }.first { $0.accessibilityLabel?.hasPrefix(label) == true }
    }

    static func shows(_ page: Page, _ words: String) -> Bool {
        views(in: page.card).contains { ($0 as? UILabel)?.text == words || ($0 as? UILabel)?.attributedText?.string == words }
    }

    /// Every string the window's views or accessibility elements hold.
    static func strings(in window: UIWindow) -> [String] {
        let fromViews = views(in: window).flatMap { view -> [String?] in
            [(view as? UILabel)?.text, (view as? UILabel)?.attributedText?.string, (view as? UITextView)?.text,
             (view as? UITextView)?.attributedText?.string, view.accessibilityLabel, view.accessibilityValue]
        }
        let fromElements = WindowAccessibilityTree.elements(in: window).flatMap { [$0.accessibilityLabel, $0.accessibilityValue] }
        return (fromViews + fromElements).compactMap { $0 }
    }

    // MARK: States

    @Test func theDeadlineRemovesTheTextAndBothChoicesWithoutAnotherRead() async throws {
        let clock = ConfigConsentClock()
        let page = try await page(opens: [try opened()], clock: { clock.date })
        defer { page.close() }
        try #require(await eventually { Self.textView(page) != nil })
        try #require(Self.strings(in: page.window).contains { $0.contains(Self.draftLine) })
        try #require(Self.button(page, "Don't allow") != nil)
        try #require(Self.button(page, "Create draft once") != nil)
        clock.date = Date(timeIntervalSince1970: 70)
        page.card.secondDidChange()
        page.window.layoutIfNeeded()
        #expect(Self.section(page) == nil)
        #expect(Self.button(page, "Don't allow") == nil)
        #expect(Self.button(page, "Create draft once") == nil)
        #expect(!Self.strings(in: page.window).contains { $0.contains(Self.draftLine) })
        #expect(page.store.transientPreview.challenge(for: page.record) == nil)
        #expect(await page.client.sent(.consentAnswer).isEmpty)
    }

    @Test func thePageOpensThePreviewAndShowsTheTextWhole() async throws {
        let page = try await page(opens: [try opened()])
        defer { page.close() }
        #expect(await eventually { Self.textView(page) != nil })
        let text = try S.filedText("phone")
        let view = try #require(Self.textView(page))
        // Tabs, line breaks and every character arrive exactly as filed.
        #expect(view.text == text)
        #expect(text.contains("\t") && text.contains("\n"))
        let paragraph = try #require(view.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let space = (" " as NSString).size(withAttributes: [.font: try #require(view.font)]).width
        #expect(paragraph.defaultTabInterval >= space * 4 - 0.01, "a tab must show as an indent, not a space")
        #expect(view.font?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true)
        // The box grows to the whole text: nothing scrolls inside it.
        #expect(!view.isScrollEnabled)
        let caption = Self.views(in: try #require(Self.section(page))).compactMap { $0 as? UILabel }.first
        #expect(caption?.attributedText?.string == "DRAFT · shown only on this device while open")
        #expect(try await page.client.sent(.consentPreviewOpen).map(json) == [S.params("phone", "preview_open")])
    }

    /// The box is as tall as the laid-out text, the longest one included, so
    /// no line is cut off and nothing scrolls inside it.
    @Test(arguments: ["phone", "cut-notice"])
    func theBoxHoldsTheWholeText(_ sample: String) async throws {
        let page = try await page(sample, opens: [try opened(sample)])
        defer { page.close() }
        #expect(await eventually { Self.textView(page) != nil })
        page.window.layoutIfNeeded()
        let view = try #require(Self.textView(page))
        #expect(view.text == (try S.filedText(sample)))
        view.layoutManager.ensureLayout(for: view.textContainer)
        let used = view.layoutManager.usedRect(for: view.textContainer)
        #expect(used.height > 0 && used.maxY <= view.bounds.height + 0.5, "\(used) in \(view.bounds)")
        #expect(view.contentSize.height <= view.bounds.height + 0.5)
        // The page, not the box, scrolls to the end of the text.
        let section = try #require(Self.section(page))
        #expect(page.card.contentSize.height >= section.convert(section.bounds, to: page.card).maxY)
    }

    /// A card can carry up to 80 KiB. Its page opens at once.
    @Test func aLongTextDoesntHoldThePage() throws {
        let line = "2026-01-02T03:04:05Z  harbour-walk  step 17 of 40: the ferry leaves from pier 3\n"
        let view = TransientPreviewTextView(String(repeating: line, count: 80 * 1_024 / line.utf8.count),
                                            font: TransientPreviewSection.font(.current), ink: .black)
        var height: CGFloat = 0
        let took = ContinuousClock().measure {
            // A page asks for the size more than once.
            for _ in 0..<4 { height = view.sizeThatFits(CGSize(width: 330, height: CGFloat.greatestFiniteMagnitude)).height }
        }
        #expect(height > 1_000 * 13 && took < .milliseconds(400), "\(height) pt after \(took)")
    }

    @Test func approveWaitsForTheTextAndDeclineNeverDoes() async throws {
        let gate = SecretTestGate()
        let page = try await page(opens: [try opened()], gate: gate)
        defer { page.close(); Task { await gate.release() } }
        try #require(await eventually { await page.client.sent(.consentPreviewOpen).count == 1 })
        await gate.waitUntilEntered()
        #expect(await eventually { Self.shows(page, TransientPreviewWords.opening) })
        #expect(Self.button(page, "Create draft once")?.isEnabled == false)
        #expect(Self.button(page, "Don't allow")?.isEnabled == true)
        await gate.release()
        #expect(await eventually { Self.textView(page) != nil })
        #expect(await eventually { Self.button(page, "Create draft once")?.isEnabled == true })
        #expect(Self.button(page, "Don't allow")?.isEnabled == true)
    }

    @Test func onlyTheButtonForTheDisplayedMessageCanSend() async throws {
        // The sender changed, but the preview label and declared byte count did not.
        let original = "From: ana@example.com\nTo: zoe@example.com\nSubject: Lunch\n\nFriday?"
        let changed = original.replacingOccurrences(of: "ana@", with: "ada@")
        let card = try S.pendingCard {
            $0["prompt"] = "Send this email?"
            $0["transientPreview"] = ["label": "Email", "bytes": original.utf8.count, "complete": true]
            $0["options"] = [["id": "approve", "label": "Send", "effect": "grant", "once": true],
                            ["id": "deny", "label": "Don’t send", "effect": "decline"]]
        }
        func open(_ text: String, challenge: String) throws -> TransientPreviewTestClient.Reply {
            .framed(try S.framedGet(["label": "Email", "text": text, "challenge": challenge]))
        }
        let first = String(repeating: "a", count: 64)
        let second = String(repeating: "b", count: 64)
        let page = try await page(opens: [try open(original, challenge: first), try open(changed, challenge: second)], raw: card)
        defer { page.close() }
        try #require(await eventually { Self.textView(page)?.text == original })
        let stale = try #require(Self.button(page, "Send"))
        try #require(stale.isEnabled)
        page.store.transientPreview.refuse(cardKey: page.record.id, .cardChanged)
        try #require(await eventually { Self.textView(page)?.text == changed })
        let current = try #require(Self.button(page, "Send"))
        try #require(stale !== current && current.isEnabled)
        #expect(Self.button(page, "Don’t send")?.isEnabled == true)
        #expect(Self.shows(page, TransientPreviewWords.changed))
        #expect(!Self.strings(in: page.window).contains(where: { $0.contains("ana@example.com") }))
        await page.client.script(.consentAnswer, .lost(effect: "one-send"))
        await page.client.always(.consentGet, .failure)
        // Hold the original button across the refresh and drive its real action.
        stale.sendActions(for: .touchUpInside)
        await withCheckedContinuation { wait in DispatchQueue.main.async { wait.resume() } }
        #expect(await page.client.dispatchChecks == 0)
        #expect(current.accessibilityActivate())
        try #require(await eventually { page.store.localState(id: page.record.id) == .settling })
        try #require(await WatchTestSupport.eventually { await !page.client.sent(.consentAnswer).isEmpty })
        let answers = try await page.client.sent(.consentAnswer).map(json)
        try #require(answers.count == 1)
        #expect(answers[0]["choiceId"] as? String == "approve")
        #expect(answers[0]["previewChallenge"] as? String == second)
        #expect(answers[0]["previewDigest"] == nil)
        #expect(!answers[0].description.contains("example.com"))
    }

    @Test func aFailedOpenSaysNothingWasApprovedAndTriesAgain() async throws {
        let page = try await page(opens: [.failure, try opened()])
        defer { page.close() }
        #expect(await eventually { Self.shows(page, TransientPreviewWords.failed) })
        #expect(Self.textView(page) == nil)
        #expect(Self.button(page, "Create draft once")?.isEnabled == false)
        #expect(Self.button(page, "Don't allow")?.isEnabled == true)
        let retry = try #require(Self.button(page, TransientPreviewWords.tryAgain))
        #expect(retry.accessibilityActivate())
        #expect(await eventually { Self.textView(page) != nil })
        #expect(await eventually { Self.button(page, "Create draft once")?.isEnabled == true })
        #expect(await page.client.sent(.consentPreviewOpen).count == 2)
    }

    @Test func aChangedCardSaysSoAndOpensAgainOnItsOwn() async throws {
        let page = try await page(opens: [try opened(), try opened()])
        defer { page.close() }
        #expect(await eventually { Self.textView(page) != nil })
        // An approve was refused because the challenge no longer fits the card.
        page.store.transientPreview.refuse(cardKey: page.record.id, .cardChanged)
        #expect(await eventually { Self.shows(page, TransientPreviewWords.changed) })
        #expect(await eventually { Self.textView(page) != nil })
        #expect(await page.client.sent(.consentPreviewOpen).count == 2)
        #expect(Self.shows(page, TransientPreviewWords.changed), "the line stays once the new text arrives")
        page.window.layoutIfNeeded()
        let line = try #require(Self.views(in: page.card).first { ($0 as? UILabel)?.text == TransientPreviewWords.changed })
        let text = try #require(Self.textView(page))
        #expect(line.convert(line.bounds, to: page.card).maxY < text.convert(text.bounds, to: page.card).minY)
        #expect(await eventually { Self.button(page, "Create draft once")?.isEnabled == true })
    }

    @Test func aSecondChangeInARowOffersTryAgain() async throws {
        let changed = TransientPreviewTestClient.Reply.framed(try S.framed("approve-refusals", "another_devices_challenge"))
        let page = try await page(opens: [try opened(), changed, try opened()])
        defer { page.close() }
        #expect(await eventually { Self.textView(page) != nil })
        page.store.transientPreview.refuse(cardKey: page.record.id, .cardChanged)
        #expect(await eventually { Self.shows(page, TransientPreviewWords.failed) })
        #expect(Self.shows(page, TransientPreviewWords.changed))
        #expect(await page.client.sent(.consentPreviewOpen).count == 2, "only one open starts on its own")
        #expect(Self.button(page, "Create draft once")?.isEnabled == false)
        #expect(Self.button(page, "Don't allow")?.isEnabled == true)
        try #require(Self.button(page, TransientPreviewWords.tryAgain)).sendActions(for: .touchUpInside)
        #expect(await eventually { Self.textView(page) != nil })
    }

    // MARK: Leaving the text nowhere

    @Test func theTextCannotBeSelectedCopiedDraggedOrTapped() async throws {
        let page = try await page(opens: [try opened()])
        defer { page.close() }
        #expect(await eventually { Self.textView(page) != nil })
        let view = try #require(Self.textView(page))
        #expect(!view.isSelectable && !view.isEditable && !view.isUserInteractionEnabled)
        #expect(view.dataDetectorTypes.isEmpty)
        #expect(view.textDragInteraction?.isEnabled != true)
        #expect(!view.isFindInteractionEnabled)
        #expect(!view.canBecomeFirstResponder)
        #expect(!view.becomeFirstResponder())
        for action in [#selector(UIResponderStandardEditActions.copy(_:)), #selector(UIResponderStandardEditActions.select(_:)),
                       #selector(UIResponderStandardEditActions.selectAll(_:)), #selector(UIResponderStandardEditActions.cut(_:))] {
            #expect(!view.canPerformAction(action, withSender: nil))
        }
        #expect(!view.interactions.contains { $0 is UIContextMenuInteraction || $0 is UIEditMenuInteraction })
        var links = false
        view.attributedText.enumerateAttribute(.link, in: NSRange(location: 0, length: view.attributedText.length)) { value, _, _ in
            if value != nil { links = true }
        }
        #expect(!links)
        // A touch on the text lands on the page, never on the text.
        let middle = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: page.window)
        let hit = page.window.hitTest(middle, with: nil)
        #expect(hit != nil && hit !== view && hit?.isDescendant(of: view) != true)
    }

    @Test(arguments: [UIScene.didEnterBackgroundNotification, UIScene.willDeactivateNotification])
    func theAppSwitcherPictureNeverHoldsTheText(_ moment: Notification.Name) async throws {
        let page = try await page(opens: [try opened(), try opened()])
        defer { page.close() }
        #expect(await eventually { Self.textView(page) != nil })
        #expect(Self.strings(in: page.window).contains { $0.contains(Self.draftLine) })

        page.notifications.post(name: moment, object: page.window.windowScene)
        // Checked at once: iOS takes its picture as soon as the handlers return.
        #expect(!Self.strings(in: page.window).contains { $0.contains(Self.draftLine) })
        #expect(Self.textView(page) == nil)
        #expect(Self.shows(page, TransientPreviewWords.opening))
        #expect(Self.button(page, "Create draft once")?.isEnabled == false)
        #expect(Self.button(page, "Don't allow")?.isEnabled == true)

        if moment == UIScene.didEnterBackgroundNotification {
            // The move to the background drops the text; coming back opens it again.
            page.notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            #expect(await eventually { page.store.transientPreview.phase(for: page.record.id) == nil })
            page.notifications.post(name: UIScene.willEnterForegroundNotification, object: page.window.windowScene)
        }
        page.notifications.post(name: UIScene.didActivateNotification, object: page.window.windowScene)
        #expect(await eventually { Self.textView(page) != nil })
        let opens = await page.client.sent(.consentPreviewOpen).count
        #expect(opens == (moment == UIScene.didEnterBackgroundNotification ? 2 : 1))
    }

    /// Lets queued tasks on the main actor run.
    private func drain() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(100))
    }

    @Test func aStoredCardMountedWhileInactiveWaitsForActivation() async throws {
        let client = TransientPreviewTestClient()
        let store = ElicitationStore(clients: [client], now: Self.clock, notifications: NotificationCenter())
        await client.always(.consentGet, .framed(try S.framed("phone", "get")))
        await client.script(.consentPreviewOpen, try opened())
        let record = try #require(await store.loadRecord(id: "el_1"))
        let screen = ElicitationScreen(elicitationID: record.id, store: store, clock: Self.clock, sceneState: .background)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let previous = try #require(scene.keyWindow)
        defer { window.isHidden = true; previous.makeKey() }
        try await AppearanceProbe().show(screen, in: window)
        try #require(await eventually { Self.views(in: window).contains { $0 is TransientPreviewSection } })
        await drain()
        #expect(await client.sent(.consentPreviewOpen).isEmpty)
        #expect(!Self.strings(in: window).contains { $0.contains(Self.draftLine) })
        screen.setSceneState(.foregroundActive)
        #expect(await eventually { Self.strings(in: window).contains { $0.contains(Self.draftLine) } })
        #expect(await client.sent(.consentPreviewOpen).count == 1)
        screen.setSceneState(.background)
        #expect(store.transientPreview.phase(for: record.id) == nil)
        #expect(!Self.strings(in: window).contains { $0.contains(Self.draftLine) })
    }

    @Test func aQueuedOpenNeverStartsOnceThePageHasLeft() async throws {
        let page = try await page(opens: [try opened()])
        // No suspension between the page appearing and leaving: the open it
        // queued hasn't started yet.
        page.close()
        await drain()
        #expect(await page.client.sent(.consentPreviewOpen).isEmpty)
        #expect(page.store.transientPreview.phase(for: page.record.id) == nil)
    }

    @Test func deactivationBeforeTheQueuedOpenStartsFetchesNothingUntilActive() async throws {
        let page = try await page(opens: [try opened()])
        defer { page.close() }
        page.notifications.post(name: UIScene.willDeactivateNotification, object: page.window.windowScene)
        await drain()
        #expect(await page.client.sent(.consentPreviewOpen).isEmpty)
        #expect(page.store.transientPreview.phase(for: page.record.id) == nil)
        #expect(Self.shows(page, TransientPreviewWords.opening))
        page.notifications.post(name: UIScene.willEnterForegroundNotification, object: page.window.windowScene)
        await drain()
        #expect(await page.client.sent(.consentPreviewOpen).isEmpty, "nothing is fetched before the scene is active")
        page.notifications.post(name: UIScene.didActivateNotification, object: page.window.windowScene)
        #expect(await eventually { Self.textView(page) != nil })
        #expect(await page.client.sent(.consentPreviewOpen).count == 1)
    }

    @Test func goingToTheBackgroundDuringAnOpenNeverRevivesTheText() async throws {
        let gate = SecretTestGate()
        let page = try await page(opens: [try opened(), try opened()], gate: gate)
        defer { page.close(); Task { await gate.release() } }
        try #require(await eventually { await page.client.sent(.consentPreviewOpen).count == 1 })
        await gate.waitUntilEntered()
        let scene = page.window.windowScene
        page.notifications.post(name: UIScene.willDeactivateNotification, object: scene)
        page.notifications.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        page.notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(await eventually { page.store.transientPreview.phase(for: page.record.id) == nil })
        await gate.release()
        await drain()
        #expect(page.store.transientPreview.phase(for: page.record.id) == nil)
        #expect(Self.textView(page) == nil)
        #expect(!Self.strings(in: page.window).contains { $0.contains(Self.draftLine) })
        #expect(await page.client.sent(.consentPreviewOpen).count == 1)
        page.notifications.post(name: UIScene.didActivateNotification, object: scene)
        #expect(await eventually { Self.textView(page) != nil })
        #expect(await page.client.sent(.consentPreviewOpen).count == 2)
    }

    @Test func leavingThePageClosesThePreview() async throws {
        let page = try await page(opens: [try opened()])
        #expect(await eventually { Self.textView(page) != nil })
        guard case .open = page.store.transientPreview.phase(for: page.record.id) else {
            page.close()
            Issue.record("the preview didn't open")
            return
        }
        page.close()
        #expect(page.store.transientPreview.phase(for: page.record.id) == nil)
        #expect(Self.textView(page) == nil)
        #expect(Self.section(page)?.accessibilityElements?.contains { element in
            (element as? UIAccessibilityElement)?.accessibilityLabel?.contains(Self.draftLine) == true
        } != true)
    }

    // MARK: VoiceOver

    @Test func voiceOverReadsTheCaptionThenTheTextAsOneElementInOrder() async throws {
        let page = try await page(opens: [try opened()])
        defer { page.close() }
        #expect(await eventually { Self.textView(page) != nil })
        page.window.layoutIfNeeded()
        let labels = WindowAccessibilityTree.elements(in: page.window).map { $0.accessibilityLabel ?? "" }
        let text = try S.filedText("phone")
        let preview = try #require(labels.firstIndex(of: "Draft, shown only on this device while open. " + text))
        let details = try #require(labels.firstIndex { $0.hasPrefix("Details") })
        let answer = try #require(labels.firstIndex { $0.hasPrefix("YOUR ANSWER") })
        let approve = try #require(labels.firstIndex { $0.hasPrefix("Create draft once") })
        let decline = try #require(labels.firstIndex { $0.hasPrefix("Don't allow") })
        #expect(details < preview && preview < answer && answer < approve && approve < decline)
        #expect(labels.filter { $0.contains(Self.draftLine) }.count == 1, "the text is read once, inside the preview element")
        let element = try #require(WindowAccessibilityTree.elements(in: page.window)[preview] as? UIAccessibilityElement)
        let section = try #require(Self.section(page))
        #expect(element.accessibilityFrameInContainerSpace.height >= section.bounds.height - 1)
    }

    // MARK: The bell

    @Test func theBellRowShowsTheLabelAndNothingOfTheText() throws {
        let record = try ElicitationRecord(wire: try S.result("phone", "get"))
        let marker = try #require(record.transientPreview)
        let item = try #require(AgentPagePresentation.attentionApprovals(consents: [record], unreadable: []).first)
        #expect(item.previewLabel == "Draft")
        #expect(item.opens, "the row opens the card's page")
        let note = NeedsYouNoteView(approvalStyle: true)
        let question = NSAttributedString(string: item.question, attributes: [.font: BellDrawing.question])
        note.configure(.init(item: item, question: question, age: "expires in 1 minute", approvalStyle: true), width: 361) { _ in }
        note.frame = CGRect(x: 0, y: 0, width: 361, height: NeedsYouNoteView.height(.init(item: item, question: question,
            approvalStyle: true), width: 361))
        note.layoutIfNeeded()
        let tag = try #require(Self.views(in: note).compactMap { $0 as? UILabel }.first { $0.text == "Draft" })
        #expect(tag.frame.maxX < note.bounds.width - 34)
        #expect(note.accessibilityLabel?.contains("Draft") == true)
        let texts = Self.views(in: note).flatMap { [($0 as? UILabel)?.text, $0.accessibilityLabel] }.compactMap { $0 }
        let text = try S.filedText("phone")
        for line in text.split(whereSeparator: \.isNewline).map(String.init) where line.count > 3 {
            #expect(!texts.contains { $0.contains(line.trimmingCharacters(in: .whitespaces)) })
        }
        #expect(!texts.contains { $0.contains(String(marker.bytes)) }, "the size stays off the row")
        // Nothing in the row answers the card: the whole row only opens its page.
        #expect(!Self.views(in: note).dropFirst().contains { $0 is UIControl })
    }

    /// Notifications carry only a pointer to the card, written by the
    /// computer. The app itself builds only one kind, which says that a message
    /// the person wrote couldn't be sent. Neither that one nor the notification
    /// extension ever reads a preview.
    @Test func noNotificationIsBuiltFromAPreview() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let service = try String(contentsOf: root.appendingPathComponent("AlfonsoNotificationService/NotificationService.swift"), encoding: .utf8)
        #expect(!service.contains("transientPreview") && !service.contains("TransientPreview"))
        let files = FileManager.default.enumerator(at: root.appendingPathComponent("Alfonso"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(files.count > 100)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("UNMutableNotificationContent") else { continue }
            #expect(file.lastPathComponent == "StoppedMessageAlerts.swift", "\(file.lastPathComponent) builds a notification")
            #expect(!source.localizedCaseInsensitiveContains("transientPreview"))
        }
    }

    private func json(_ data: Data) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }
}

/// Review pictures of the card page in each state and of the bell row, light
/// and dark, at the default and the largest text size, written only when
/// `MOCK_RENDER_DIR` names a folder (`TestRenders`). On an iPad the run draws
/// the page with its text shown, once.
@MainActor @Suite(.serialized, .enabled(if: TestRenders.isEnabled))
struct TransientPreviewCaptureTests: AsyncPredicateTestWaits {
    typealias S = TransientPreviewSamples
    typealias T = TransientPreviewScreenTests

    enum State: String, CaseIterable {
        case loading, shown, long, failed, changed
        case changedReopening = "changed-reopening"
    }

    static let styles: [(UIUserInterfaceStyle, String)] = [(.light, "light"), (.dark, "dark")]
    static let sizes: [(UIContentSizeCategory, String)] = [(.large, "normal"), (.accessibilityExtraExtraExtraLarge, "largest")]

    @Test func cardPages() async throws {
        let folder = try #require(try TestRenders.folder("transient-preview-phone-1217"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        if UIDevice.current.userInterfaceIdiom == .pad {
            try await capture(.shown, style: .light, size: .large, in: scene, to: folder.appendingPathComponent("ipad-shown-light-normal.png"))
            return
        }
        for state in State.allCases {
            for (style, styleName) in Self.styles {
                for (size, sizeName) in Self.sizes {
                    let file = folder.appendingPathComponent("\(state.rawValue)-\(styleName)-\(sizeName).png")
                    try await capture(state, style: style, size: size, in: scene, to: file)
                }
            }
        }
    }

    @Test func bellRows() async throws {
        let folder = try #require(try TestRenders.folder("transient-preview-phone-1217"))
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let record = try ElicitationRecord(wire: try S.result("phone", "get"))
        let items = AgentPagePresentation.attentionApprovals(consents: [record], unreadable: [])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (style, styleName) in Self.styles {
            for (size, sizeName) in Self.sizes {
                let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "preview-bell.\(UUID())")))
                model.tab = .approvals
                model.approvals = items
                try await AppearanceProbe.withWindow(in: scene, style: style, category: size, make: {
                    AttentionListController(model: model, clock: .init(now: T.clock, sleep: { try await Task.sleep(for: $0) }),
                                            open: { _ in }, openAgent: { _ in })
                }, capture: { window, _ in
                    let capture = try UIKitComparison.capture(window)
                    let labels = capture.accessibility.compactMap(\.label)
                    #expect(labels.contains { $0.contains("Draft") })
                    #expect(!labels.contains { $0.contains(T.draftLine) })
                    try capture.png.write(to: folder.appendingPathComponent("bell-\(styleName)-\(sizeName).png"))
                })
            }
        }
    }

    private func capture(_ state: State, style: UIUserInterfaceStyle, size: UIContentSizeCategory,
                         in scene: UIWindowScene, to file: URL) async throws {
        let sample = state == .long ? "cut-notice" : "phone"
        let client = TransientPreviewTestClient()
        let store = ElicitationStore(clients: [client], now: T.clock, notifications: NotificationCenter())
        let card = try S.result(sample, "get")
        await client.always(.consentGet, .framed(try S.framedGet(card)))
        let opened = TransientPreviewTestClient.Reply.framed(try S.framed(sample, "preview_open"))
        let gate = SecretTestGate()
        switch state {
        case .loading: await client.script(.consentPreviewOpen, opened, gate: gate)
        case .shown, .long: await client.script(.consentPreviewOpen, opened)
        case .failed: await client.script(.consentPreviewOpen, .failure)
        case .changed:
            await client.script(.consentPreviewOpen, opened)
            await client.script(.consentPreviewOpen, opened)
        case .changedReopening:
            await client.script(.consentPreviewOpen, opened)
            await client.script(.consentPreviewOpen, opened, gate: gate)
        }
        defer { Task { await gate.release() } }
        let id = try #require(card[ElicitationWireKeys.elicitationID] as? String)
        let record = try #require(await store.loadRecord(id: id))
        try await AppearanceProbe.withWindow(in: scene, style: style, category: size, make: {
            ElicitationScreen(elicitationID: id, store: store, clock: T.clock)
        }, capture: { window, _ in
            @MainActor func views() -> [UIView] { T.views(in: window) }
            @MainActor func showing(_ words: String) -> Bool {
                views().contains { ($0 as? UILabel)?.text == words || ($0 as? UILabel)?.attributedText?.string == words }
            }
            let text = { @MainActor in views().contains { $0 is TransientPreviewTextView } }
            switch state {
            case .loading: #expect(await eventually { showing(TransientPreviewWords.opening) })
            case .shown, .long: #expect(await eventually { text() })
            case .failed: #expect(await eventually { showing(TransientPreviewWords.failed) })
            case .changed, .changedReopening:
                #expect(await eventually { text() })
                store.transientPreview.refuse(cardKey: record.id, .cardChanged)
                #expect(await eventually { showing(TransientPreviewWords.changed) && (state == .changed ? text() : !text()) })
            }
            try await Task.sleep(for: .milliseconds(300))
            window.layoutIfNeeded()
            // At the largest text, and for the long text, the page is scrolled
            // to the top of the preview section.
            if state == .long || size.isAccessibilityCategory,
               let page = views().compactMap({ $0 as? ElicitationCardView }).first,
               let section = views().compactMap({ $0 as? TransientPreviewSection }).first {
                let top = section.convert(section.bounds, to: page).minY - 24
                let lowest = max(0, page.contentSize.height + page.adjustedContentInset.bottom - page.bounds.height)
                page.setContentOffset(CGPoint(x: 0, y: min(max(0, top), lowest)), animated: false)
                window.layoutIfNeeded()
            }
            try UIKitComparison.capture(window).png.write(to: file)
        })
    }
}
