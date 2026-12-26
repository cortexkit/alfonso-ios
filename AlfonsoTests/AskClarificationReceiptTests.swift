import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct AskClarificationReceiptTests {
    private let locale = Locale(identifier: "en_GB")
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private func date(_ day: Int, _ minute: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 17, minute: minute)))
    }

    private func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }

    @Test func receiptWordsUseLocalTimeAndOnlyShowTheDateOnAnotherDay() throws {
        let now = try date(4, 25)
        let today = ms(try date(4, 15))
        let yesterday = ms(try date(3, 15))
        func words(_ deliveredMs: Int64?, locale: Locale) -> String {
            AskClarificationReceipt.words(deliveredMs: deliveredMs, alfonsoName: "SUBC", now: now,
                                          locale: locale, calendar: calendar)
        }
        #expect(words(nil, locale: locale) == "Sent")
        #expect(words(today, locale: locale) == "Reached SUBC at 17:15")
        #expect(words(yesterday, locale: locale) == "Reached SUBC on 3 Dec at 17:15")
        let us = words(yesterday, locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: "\u{202F}", with: " ")
        #expect(us == "Reached SUBC on Dec 3 at 5:15 PM")
    }

    @Test func recipientNamesTheWorkerOrAgentThatReceivesTheWords() throws {
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "head_subc", name: "SUBC", harness: "codex", session: "ses_subc", creature: nil)])
        let now = try date(4, 20)
        func words(session: String, head: String? = nil) throws -> String {
            var raw: [String: Any] = ["requestID": "ask_name", "askerSessionID": session,
                                      "question": "Which date?", "askedAt": ms(now)]
            if let head { raw["headAgentId"] = head }
            let ask = try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: raw))
            let recipient = AskAsker.clarificationRecipient(ask, in: directory)
            return AskClarificationReceipt.words(deliveredMs: ms(try date(4, 15)), alfonsoName: recipient,
                                                 now: now, locale: locale, calendar: calendar)
        }
        #expect(try words(session: "ses_subc") == "Reached SUBC at 17:15")
        #expect(try words(session: "ses_unknown") == "Reached the Fonso at 17:15")
        #expect(try words(session: "ses_worker", head: "head_subc") == "Reached SUBC's worker at 17:15")
        #expect(try words(session: "ses_worker", head: "head_unknown") == "Reached the worker at 17:15")
    }

    @Test func voiceOverReadsTheStampAndReceiptTogetherInOneButton() throws {
        let now = try date(4, 20)
        let stamp = AskClarificationReceipt(atMs: ms(try date(4, 14)), deliveredMs: nil, alfonsoName: "SUBC",
                                           locale: locale, calendar: calendar, now: { now })
        let card = UIView(frame: CGRect(x: 0, y: 0, width: 250, height: 80))
        card.addSubview(stamp)
        stamp.installButton(in: card)
        card.layoutIfNeeded()
        let button = try #require(card.subviews.compactMap { $0 as? UIButton }.first)
        #expect(stamp.accessibilityElementsHidden)
        #expect(button.isAccessibilityElement)
        #expect(button.accessibilityLabel == "17:14, sent")
        #expect(button.bounds.height >= 44)

        stamp.update(deliveredMs: ms(try date(4, 15)))
        #expect(button.accessibilityLabel == "17:14, reached SUBC at 17:15")
    }

    @Test(arguments: DeliveryVector.allCases)
    func pinnedGetAndWatchRowsKeepReceiptsWithTheirOwnEntries(_ vector: DeliveryVector) async throws {
        let captured = try vector.capture()
        let client = LiveUpdateTestClient(recordJSON: captured.get)
        let ask = try #require(try await client.ask(requestID: "ask:thread-delivered-placeholder"))
        let notice = try JSONDecoder().decode(CoreListWatchNotice.self, from: captured.notice)
        #expect(notice.isKnown)
        // The watch reads notices as hints. Its subsequent list read decodes the
        // same row shape as the notice, apart from reminder bookkeeping.
        let list = try AskListPage.decode(reply: Data(captured.list.utf8))
        #expect(list.unreadable.isEmpty)
        let watchedAsk = try #require(list.asks.first)
        for record in [ask, watchedAsk] {
            let thread = try #require(record.thread)
            #expect(thread.map(\.who) == vector.speakers)
            #expect(thread.map(\.deliveredMs) == vector.receipts)
            #expect(thread[0].withoutDeliveryReceipt == thread[2].withoutDeliveryReceipt)
        }
    }

    @Test func aNewerRecordCannotClearAReceivedReceipt() async throws {
        let landed = try DeliveryVector.landed.capture()
        let client = LiveUpdateTestClient(recordJSON: landed.get)
        let delivered = try #require(try await client.ask(requestID: "ask:thread-delivered-placeholder"))
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(delivered)
        var reread = delivered
        reread.updatedAtMs = (delivered.updatedAtMs ?? 0) + 2
        reread.thread?[2].deliveredMs = nil
        reread.thread?.append(.init(who: "agent", text: "A newer reply", atMs: reread.updatedAtMs ?? 0))
        model.applyLiveRecord(reread)
        try #require(model.liveRecord(for: delivered.requestID)?.thread?.last?.text == "A newer reply")
        #expect(model.liveRecord(for: delivered.requestID)?.thread?.map(\.deliveredMs)
                == DeliveryVector.unconfirmed.receipts)
        #expect(model.currentRecord(opened: delivered, detail: reread).thread?.map(\.deliveredMs)
                == DeliveryVector.unconfirmed.receipts)
    }

    @Test func confirmationKeepsTheMountedRowAndFocusedDraftThroughAStaleRead() async throws {
        let pending = try DeliveryVector.pending.capture()
        let landed = try DeliveryVector.landed.capture()
        let client = LiveUpdateTestClient(recordJSON: pending.get, pendingJSON: pending.list)
        let ask = try #require(try await client.ask(requestID: "ask:thread-delivered-placeholder"))
        let model = AskListViewModel(client: client)
        try #require(await model.refresh())
        let page = AskDetailView(model: model, ask: ask, sceneState: .foregroundInactive, locale: locale)
        let (window, previous) = try host(page)
        defer { unhost(window, previous: previous) }
        let editor = try #require(page.mentionEditors["clarification"]?.editor)
        editor.inputView = UIView(frame: .zero)
        defer { editor.resignFirstResponder() }
        try #require(editor.becomeFirstResponder())
        editor.insertText("My unsent follow-up")
        let thread = try #require(page.clarificationThreadView)
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return thread.preparedRowCount == 3 && thread.mountedRowCount == 3
        })

        let rows = thread.subviews.compactMap { $0 as? AskPageCard }.sorted { $0.frame.minY < $1.frame.minY }
        try #require(rows.count == 3)
        let before = rows.map { $0.convert($0.bounds, to: window) }
        let first = try #require(ticks(in: rows[0]))
        #expect(ticks(in: rows[1]) == nil, "Agent turns do not show receipts")
        let last = try #require(ticks(in: rows[2]))
        let time = try #require(last.superview?.subviews.compactMap { $0 as? UILabel }.first)
        #expect(abs(time.bounds.width - time.intrinsicContentSize.width) <= 1,
                "The time and ticks sit together, rather than at opposite sides of the card.")
        let button = try #require(rows[2].subviews.compactMap { $0 as? UIButton }.first)
        #expect(button.accessibilityLabel?.hasSuffix(", sent") == true)
        #expect(last.image == AskClarificationReceipt.singleTick, "Prefrontal has the words: one green tick")
        #expect(last.tintColor == .systemGreen)
        let offset = page.scroll.contentOffset
        let renders = page.viewsReconfigured

        await client.setPendingList(landed.list)
        try #require(await model.refresh())
        page.refreshContent()
        window.layoutIfNeeded()
        #expect(last.image == AskClarificationReceipt.doubleTick, "The Fonso's chat has the words: two green ticks")
        #expect(first.image == AskClarificationReceipt.singleTick)
        #expect(first.tintColor == .systemGreen)
        #expect(button.accessibilityLabel?.contains(", reached the Fonso ") == true)
        #expect(page.clarificationThreadView === thread)
        #expect(rows.allSatisfy { $0.superview === thread })
        #expect(rows.map { $0.convert($0.bounds, to: window) } == before)
        #expect(page.scroll.contentOffset == offset)
        #expect(page.viewsReconfigured == renders)
        #expect(editor.isFirstResponder)
        #expect(editor.text == "My unsent follow-up")

        await client.setPendingList(pending.list)
        try #require(await model.refresh())
        let staleGet = try #require(try await client.ask(requestID: ask.requestID))
        page.didUpdateRecord(staleGet)
        #expect(last.image == AskClarificationReceipt.doubleTick)
        #expect(page.current.thread?.map(\.deliveredMs) == DeliveryVector.landed.receipts)
        #expect(editor.isFirstResponder)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"] != nil))
    func renderApprovedReceiptStates() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"])
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cal = Calendar.current
        let day = DateComponents(year: 2026, month: 12, day: 4, hour: 17)
        let hour = try #require(cal.date(from: day))
        let now = hour.addingTimeInterval(16 * 60)
        let delivered = ms(hour.addingTimeInterval(15 * 60))
        let raw: [String: Any] = [
            "requestID": "ask_receipt", "askerSessionID": "ses_subc", "askedAt": ms(hour.addingTimeInterval(8 * 60)),
            "question": "When should we switch to the new docs site?",
            "options": [["label": "Today"], ["label": "Monday"]],
            "thread": [["who": "user", "text": "Will existing links still work?", "atMs": ms(hour.addingTimeInterval(14 * 60))]],
        ]
        let stored = try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: raw))
        var reached = stored
        reached.thread?[0].deliveredMs = delivered
        let client = LiveUpdateTestClient(recordJSON: String(decoding: try JSONEncoder().encode(stored), as: UTF8.self))
        let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let screen = AskRecordScreen(requestID: stored.requestID, engine: environment.projects.askEngine, initial: stored,
            environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundInactive,
            locale: locale, now: { now })
        let directory = AgentCreatureDirectory.shared
        directory.update([.init(agentID: "head_subc", name: "SUBC", harness: "codex", session: "ses_subc", creature: nil)])
        defer { directory.update([]) }
        let (window, previous) = try host(screen)
        defer { unhost(window, previous: previous) }
        let page = try #require(screen.children.compactMap { $0 as? AskDetailView }.first)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return page.clarificationThreadView?.preparedRowCount == 1 && ticks(in: page.view) != nil
        })
        func render(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(350))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let png = try #require(image.pngData())
            try png.write(to: folder.appendingPathComponent(name + ".png"))
        }

        try await render("01-stored")
        page.didUpdateRecord(reached)
        try await render("02-reached")
        let card = try #require(page.clarificationThreadView?.subviews.compactMap { $0 as? AskPageCard }.first)
        let button = try #require(card.subviews.compactMap { $0 as? UIButton }.first)
        button.sendActions(for: .touchUpInside)
        let bubble = try #require(page.presentedViewController ?? screen.presentedViewController)
        try #require(bubble.modalPresentationStyle == .popover)
        try await render("03-tap")
        await withCheckedContinuation { continuation in
            bubble.dismiss(animated: false) { continuation.resume() }
        }
        window.overrideUserInterfaceStyle = .dark
        try await render("06-dark")
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        try await render("07-largest-text")
    }

    private func ticks(in view: UIView) -> UIImageView? {
        if let tick = view as? UIImageView, tick.accessibilityIdentifier == "ask-clarification-ticks" { return tick }
        return view.subviews.lazy.compactMap(ticks(in:)).first
    }

    private func host(_ page: UIViewController) throws -> (UIWindow, UIWindow?) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        if let page = page as? AskDetailView {
            page.updatePageInsets(top: page.view.safeAreaInsets.top, bottom: page.view.safeAreaInsets.bottom)
        }
        return (window, previous)
    }

    private func unhost(_ window: UIWindow, previous: UIWindow?) {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
    }
}

enum DeliveryVector: String, CaseIterable {
    case pending = "mixed-thread-not-landed"
    case landed = "watch-change-landed"
    case unconfirmed

    var receipts: [Int64?] {
        switch self {
        case .pending: [nil, nil, nil]
        case .landed: [nil, nil, 1_700_000_000_000]
        case .unconfirmed: [nil, nil, 1_700_000_000_000, nil]
        }
    }

    var speakers: [String] {
        self == .unconfirmed ? ["user", "agent", "user", "agent"] : ["user", "agent", "user"]
    }

    func capture() throws -> (get: String, notice: Data, list: String) {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ask-thread-delivered-v1/\(rawValue).json")
        let capture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let get = try #require(capture["get"])
        let watch = try #require(capture["watch_pending_for_user"] as? [String: Any])
        let changes = try #require(watch["changed"] as? [[String: Any]])
        let row = try #require(changes.first?["row"])
        return (String(decoding: try JSONSerialization.data(withJSONObject: get), as: UTF8.self),
                try JSONSerialization.data(withJSONObject: watch),
                String(decoding: try JSONSerialization.data(withJSONObject: ["asks": [row]]), as: UTF8.self))
    }
}
