import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The home screen's chrome around the chat page: the title row over the
/// pages, the Chat detail gear on the
/// chat, and an open drawer clearing the chat's message bar, which is drawn
/// above the app and would cover the drawer.
@MainActor
struct HomeChatChromeTests {
    @Test(arguments: ["waiting", "failed"])
    func emptyChatShowsTheWholeStartReasonAtTheLargestTextSize(_ state: String) throws {
        let failed = state == "failed"
        let body = failed ? ChatStartSamples.failedText
            : "Waiting for this Fonso's persona. Its chat will start when the persona is ready."
        let title = failed ? "Its chat didn't start" : "Its chat is starting"
        let wire = try JSONSerialization.data(withJSONObject: ["state": state, "text": body])
        let status = try JSONDecoder().decode(AgentChatStartStatus.self, from: wire)
        let pane = EmptyChatPane(levelWiring: .fixture(level: nil))
        let category = UIContentSizeCategory.accessibilityExtraExtraExtraLarge
        pane.traitOverrides.preferredContentSizeCategory = category
        pane.content = .start(ChatStartWords(status))
        // A short viewport must be able to scroll to the end of the reason.
        pane.view.frame = CGRect(x: 0, y: 0, width: 390, height: 280)
        pane.view.layoutIfNeeded()
        let scroll = try #require(pane.view.subviews.compactMap { $0 as? ChatStartNoticeView }.first)
        let labels = scroll.subviews.compactMap { $0 as? UILabel }
        #expect(labels.map(\.text) == [title, body])
        #expect(labels.filter(\.isAccessibilityElement).map(\.accessibilityLabel) == ["\(title). \(body)"])
        let reason = try #require(labels.last)
        let size = UIFont.preferredFont(forTextStyle: .footnote,
                                       compatibleWith: UITraitCollection(preferredContentSizeCategory: category)).pointSize
        #expect(reason.font.pointSize >= size)
        #expect(reason.adjustsFontForContentSizeCategory)
        #expect(reason.bounds.width > 0 && reason.bounds.width <= 320)
        #expect(abs(reason.frame.midX - scroll.bounds.width / 2) < 1)
        for label in labels {
            let fullHeight = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height
            #expect(label.bounds.height + 1 >= fullHeight)
        }
        #expect(reason.frame.maxY <= scroll.contentSize.height)
    }

    /// The Simple view asks for no work, so an empty list alone doesn't tell
    /// whether there is any. Only a chat that has had a run hides something.
    @Test func theSimpleViewPointsToHiddenWorkOnlyAfterARun() async throws {
        let computer = ChatListComputer([.chat(isWorking: false, ["lastRun": NSNull()])])
        let values = ChatTranscriptFixture.level("conversation")
        #expect(values.showsNoWork)
        let screen = try ChatScreenSupport.makeScreen(client: computer, values: values)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        func says(_ title: String) -> Bool {
            !chat.emptyStateView.isHidden && ChatScreenSupport.words(in: chat.emptyStateView).contains(title)
        }
        #expect(await ChatScreenSupport.eventually { says("No messages yet") })

        computer.put(.chat(isWorking: false, ["lastRun": ["runId": "run-1", "state": "completed"]]))
        #expect(await ChatScreenSupport.eventually { says("Nothing to show in the Simple view yet") })
    }

    @Test func aMountedEmptyChatRestoresItsOrdinaryStateAndGivesWayToTheFirstMessage() async throws {
        let wire = try JSONSerialization.data(withJSONObject: ChatStartSamples.failed)
        let status = try JSONDecoder().decode(AgentChatStartStatus.self, from: wire)
        let computer = ChatListComputer()
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        try #require(await ChatScreenSupport.eventually {
            !chat.emptyStateView.isHidden && ChatScreenSupport.words(in: chat.emptyStateView).contains("No messages yet")
        })

        chat.setChatStartStatus(status)
        #expect(ChatScreenSupport.words(in: chat.emptyStateView) == ["Its chat didn't start", ChatStartSamples.failedText])
        chat.setChatStartStatus(nil)
        #expect(ChatScreenSupport.words(in: chat.emptyStateView).contains("No messages yet"))
        chat.setChatStartStatus(status)

        computer.put(.person("The first message", message: 1))
        try #require(await ChatScreenSupport.eventually {
            chat.emptyStateView.isHidden && ChatScreenSupport.rowTexts(in: chat.view).contains("The first message")
        })
        #expect(!ChatScreenSupport.words(in: chat.view).contains(ChatStartSamples.failedText))
        #expect(chat.chatStartStatus == status)
    }

    @Test func anUnreadableChatWithoutRowsUsesTheStartReason() throws {
        let wire = Data(#"{"state":"waiting","text":"Waiting for this Fonso's persona."}"#.utf8)
        let status = try JSONDecoder().decode(AgentChatStartStatus.self, from: wire)
        let chat = AlfonChatViewController(agentLabel: "Ada", session: UUID().uuidString,
            client: ChatListComputer(), harness: "broca", levelWiring: .fixture(),
            store: SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            outbox: .scratch(), isForeground: { false }, sessionRoute: nil, routeLookupPending: false)
        chat.setChatStartStatus(status)
        chat.loadViewIfNeeded()
        chat.refreshScreen()
        #expect(!chat.emptyStateView.isHidden)
        #expect(ChatScreenSupport.words(in: chat.emptyStateView) == ["Its chat is starting", "Waiting for this Fonso's persona."])
        chat.setChatStartStatus(nil)
        #expect(ChatScreenSupport.words(in: chat.emptyStateView).contains("Conversation unavailable"))
    }

    @MainActor
    final class Pages: HomePageProviding {
        var emptyChats = false
        var chats: [String: Page] = [:]
        var voiceChats: [String: AlfonChatViewController] = [:]
        var boards: [String: Page] = [:]
        /// Whether the board pages have their scroll views from the start.
        var boardsScroll = true

        func boardController(for agentID: String) -> UIViewController {
            let page = Page()
            page.scrolls = boardsScroll
            boards[agentID] = page
            return page
        }

        func chatController(for agentID: String) -> UIViewController {
            if let voiceChat = voiceChats[agentID] { return voiceChat }
            if emptyChats { return EmptyChatPane(levelWiring: .fixture(level: nil)) }
            let page = Page()
            chats[agentID] = page
            return page
        }

    }

    /// A page whose content scrolls, as every real page's does, beside a
    /// smaller scroll view of its own, as a page's controls can be.
    final class Page: UIViewController, HomeChatPage {
        var isInView = true
        var paintsFirstPageGradually = false
        let content = UIScrollView()
        /// Whether the page has its scroll views from the start.
        var scrolls = true

        override func viewDidLoad() {
            super.viewDidLoad()
            guard scrolls else { return }
            content.frame = view.bounds
            content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(content)
            view.addSubview(UIScrollView(frame: CGRect(x: 0, y: 0, width: 40, height: 40)))
        }
    }

    /// A home screen over one agent, A, with A's chat page already built.
    private func makeHome(_ pages: Pages = Pages()) -> (HomeViewController, Pages) {
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        home.setFleet(
            [DockItem(agentID: "a", displayName: "A", avatar: nil, waitingCount: 0, isBlocking: false)],
            focusedID: "a", mainAgentID: "a")
        return (home, pages)
    }

    /// The screen's title row: the agent's name and the round buttons over
    /// the top of the page, inside the card the menu slides aside.
    private func titleRow(_ home: HomeViewController) -> HomeTitleRow? {
        home.drawerCard.subviews.compactMap { $0 as? HomeTitleRow }.first
    }

    /// The screen's own button with this label, in its title row.
    /// A title-row button by its label, at any depth: the trailing buttons
    /// sit inside the row's glass capsule.
    private func button(_ home: HomeViewController, _ label: String) -> UIButton? {
        func find(in view: UIView) -> UIButton? {
            if let button = view as? UIButton, button.accessibilityLabel == label { return button }
            for child in view.subviews {
                if let found = find(in: child) { return found }
            }
            return nil
        }
        // A hidden capsule button is out of the view tree, so it is found
        // through the home screen's list instead.
        return titleRow(home).flatMap(find(in:))
            ?? home.titleRowCapsuleButtons.first { $0.accessibilityLabel == label }
    }

    private func showChat(_ home: HomeViewController) {
        home.revealChat(animated: false)
        home.view.layoutIfNeeded()
    }

    /// A desk over one agent, mounted in an iPad-size window so the desk
    /// header and its three glyphs lay out as on the device. The desk is
    /// built under `textSize`: a symbol image bakes the size class that is
    /// current while its button is made, as on a device set to that size.
    /// The caller keeps the returned pages: the shell only holds its
    /// provider weakly.
    private func makePadDesk(textSize: UIContentSizeCategory) throws -> (pad: PadShellViewController, window: UIWindow, pages: Pages) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = textSize
        let pages = Pages()
        pages.emptyChats = true
        let traits = UITraitCollection(preferredContentSizeCategory: textSize)
        var made: PadShellViewController?
        traits.performAsCurrent {
            let pad = PadShellViewController(pageProvider: pages, attention: AttentionModel(), openAsk: { _ in })
            pad.traitOverrides.preferredContentSizeCategory = textSize
            pad.setFleet([DockItem(agentID: "a", displayName: "Ada", avatar: nil,
                                    waitingCount: 0, isBlocking: false)], focusedID: "a", mainAgentID: "a")
            pad.loadViewIfNeeded()
            // The shell starts on the grid; mount the desk before the window
            // appears, so no page mounts mid-transition.
            pad.openBoard("a")
            made = pad
        }
        let pad = try #require(made)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        window.rootViewController = pad
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return (pad, window, pages)
    }

    /// A desk header glyph by its accessibility label.
    private func padDeskGlyph(_ pad: PadShellViewController, _ label: String) throws -> UIButton {
        func find(in view: UIView) -> UIButton? {
            if let button = view as? UIButton, button.accessibilityLabel == label { return button }
            return view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        return try #require(find(in: pad.view))
    }

    /// The desk header's three glyphs keep the phone title row's fixed
    /// 17-pt medium symbol at every text size: the configuration image
    /// matches that symbol at both sizes, and the drawn image view stays
    /// inside its 40-pt control even at Accessibility XXXL, where a long
    /// press shows the button in the large content viewer.
    @Test func padDeskHeaderGlyphsKeepTheirFixedSizeAtAccessibilitySizes() async throws {
        let glyphs = ["Search chat": "magnifyingglass", "Chat detail": "gearshape", "Fonso details": "info.circle"]
        let large = try makePadDesk(textSize: .large)
        defer {
            large.window.isHidden = true
            large.window.rootViewController = nil
        }
        let desk = try makePadDesk(textSize: .accessibilityExtraExtraExtraLarge)
        defer {
            desk.window.isHidden = true
            desk.window.rootViewController = nil
        }
        let (pad, window) = (desk.pad, desk.window)
        large.window.layoutIfNeeded()
        window.layoutIfNeeded()
        for _ in 0..<100 {
            if glyphs.keys.allSatisfy({ (try? padDeskGlyph(pad, $0).showsLargeContentViewer) == true }) { break }
            await Task.yield()
        }
        window.layoutIfNeeded()
        for (label, symbol) in glyphs {
            let fixed = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
            let referenceSize = try #require(UIImage(systemName: symbol, withConfiguration: fixed)?.size)
            let defaultButton = try padDeskGlyph(large.pad, label)
            let button = try padDeskGlyph(pad, label)
            let defaultImageSize = try #require(defaultButton.configuration?.image?.size)
            let imageSize = try #require(button.configuration?.image?.size)
            #expect(defaultImageSize == referenceSize, "\(label) left the title row's fixed symbol")
            #expect(imageSize == referenceSize, "\(label) left the title row's fixed symbol at Accessibility XXXL")
            #expect(imageSize == defaultImageSize, "\(label) scaled with text size")
            let glyph = try #require(button.imageView)
            #expect(button.bounds.width == 40, "\(label) left its 40-pt control")
            #expect(button.bounds.contains(glyph.frame), "\(label) outgrew its control at Accessibility XXXL")
            #expect(button.showsLargeContentViewer, "\(label) skips the large content viewer")
            #expect(button.largeContentTitle == label, "\(label) names nothing in the viewer")
            #expect(button.largeContentImage != nil, "\(label) shows nothing in the viewer")
        }
    }

    /// Review pictures of the iPad desk header at the default text size and
    /// at Accessibility XXXL, portrait and landscape, light. The pictures
    /// are written only when MOCK_RENDER_DIR names a folder; the header is
    /// still laid out, checked for clipped labels, and tap-tested either way.
    @Test func renderPadDeskHeaderGlyphs() async throws {
        let folder = try TestRenders.folder("pad-desk-header-glyphs")
        // Every desk is kept: each shell only holds its pages weakly.
        var desks: [(pad: PadShellViewController, window: UIWindow, pages: Pages)] = []
        defer {
            for desk in desks {
                desk.window.isHidden = true
                desk.window.rootViewController = nil
            }
        }
        let labels = ["Search chat", "Chat detail", "Fonso details"]
        for (orientation, size) in [("portrait", CGSize(width: 820, height: 1180)),
                                    ("landscape", CGSize(width: 1180, height: 820))] {
            for (textSize, textName) in [(UIContentSizeCategory.large, "default"),
                                         (UIContentSizeCategory.accessibilityExtraExtraExtraLarge, "axxxxl")] as [(UIContentSizeCategory, String)] {
                if let previous = desks.last { previous.window.isHidden = true }
                let desk = try makePadDesk(textSize: textSize)
                desks.append(desk)
                let (pad, window) = (desk.pad, desk.window)
                window.frame = CGRect(origin: .zero, size: size)
                window.layoutIfNeeded()
                let cut = UIKitComparison.truncations(in: window)
                #expect(cut.isEmpty, "\(orientation) \(textName): \(cut.map(\.description))")
                for label in labels {
                    let button = try padDeskGlyph(pad, label)
                    // Search stays disabled with stub pages: no real chat
                    // offers it. Enable only for the routing check, then put
                    // the control back as the shell left it.
                    let wasEnabled = button.isEnabled
                    button.isEnabled = true
                    let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: pad.view)
                    let hit = pad.view.hitTest(center, with: nil)
                    button.isEnabled = wasEnabled
                    #expect(hit === button, "\(label) misses where it is drawn")
                }
                if let folder {
                    let capture = try UIKitComparison.capture(window)
                    #expect(!capture.png.isEmpty)
                    try capture.png.write(to: folder.appendingPathComponent("ipad-desk-header-\(orientation)-\(textName).light.png"),
                        options: .atomic)
                }
            }
        }
        // The details glyph answers its tap end to end: the sheet opens and closes.
        let pad = try #require(desks.last?.pad)
        let info = try padDeskGlyph(pad, "Fonso details")
        #expect(info.isEnabled, "the details glyph never answers")
        // The window appears on its own schedule, so the shell is asked
        // until its onscreen guard lets the sheet out: waiting on that
        // condition, not on time.
        var opened = false
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            pad.presentDetails()
            if pad.presentedViewController != nil { opened = true; break }
            await Task.yield()
        }
        try #require(opened)
        pad.dismissDetails(animated: false)
        try #require(await eventually { pad.presentedViewController == nil })
    }

    @Test func callButtonSharesTheNameCapsuleOnlyWithAnOfferedSayChat() async throws {
        let folder = try TestRenders.folder("call-say-gate")
        for style in [UIUserInterfaceStyle.light, .dark] {
            let theme = style == .light ? "light" : "dark"
            let window = try MentionRenderTestsHelpers.window(style: style)
            let pages = Pages()
            let chat = makeVoiceChat()
            pages.voiceChats["a"] = chat
            let (home, _) = makeHome(pages)
            var offered = true
            home.callOffered = { [unowned pages] in
                offered && pages.voiceChats[$0]?.usesSay == true
            }
            window.rootViewController = home
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            window.layoutIfNeeded()
            let call = home.callButton
            let name = home.agentTitleButton
            #expect(call.isHidden)
            let boardWidth = name.frame.width
            showChat(home)
            window.layoutIfNeeded()
            #expect(call.isHidden && !call.isAccessibilityElement, "No details have arrived for this chat")
            let row = try #require(titleRow(home))
            let sideButtons = [try #require(button(home, "Menu")), try #require(button(home, "Chat detail"))]
            func sideFrames() -> [CGRect] { sideButtons.map { $0.convert($0.bounds, to: row) } }
            let initialSideFrames = sideFrames()
            let compactFrame = name.frame
            let compactInsets = try #require(name.configuration?.contentInsets)
            #expect(compactFrame.width == boardWidth, "Unknown capability must not reserve space for the call")
            #expect(abs(compactFrame.midX - row.bounds.midX) < 1)
            #expect(compactInsets.leading == compactInsets.trailing)

            chat.sessionStop.onMessageTool?("respond")
            #expect(call.isHidden)
            #expect(name.frame == compactFrame)
            try saveNameRow(row, in: window, to: folder?.appendingPathComponent("name-row-\(theme)-without-call.png"))
            try await Task.sleep(for: .milliseconds(50))
            chat.sessionStop.onMessageTool?("say")
            window.layoutIfNeeded()
            #expect(!call.isHidden && call.isAccessibilityElement)
            #expect(call.superview === name.superview)
            #expect(name.frame.contains(call.frame))
            #expect(name.isAccessibilityElement)
            #expect(call.accessibilityLabel == "Start call")
            #expect(call.frame.width == 44)
            // Ink like the other title-row icons, never the system blue.
            #expect(call.configuration?.baseForegroundColor == .label)
            let expandedFrame = name.frame
            #expect(expandedFrame.width > compactFrame.width)
            #expect(sideFrames() == initialSideFrames)
            try await Task.sleep(for: .milliseconds(80))
            let during = try #require(name.layer.presentation()).frame
            #expect(during.width > compactFrame.width && during.width < expandedFrame.width,
                    "The capsule should grow into its call width rather than jump")
            #expect(abs(during.midX - compactFrame.midX) < 1)
            try #require(await WatchTestSupport.eventually {
                guard let width = name.layer.presentation()?.frame.width else { return false }
                return abs(width - expandedFrame.width) < 0.01
            })
            try saveNameRow(row, in: window, to: folder?.appendingPathComponent("name-row-\(theme)-with-call.png"))

            chat.sessionStop.onMessageTool?("say")
            chat.onCallOfferChange?()
            window.layoutIfNeeded()
            #expect(name.frame == expandedFrame && !call.isHidden, "An unchanged offer must keep the expanded capsule")

            var called: [String] = []
            home.onCall = { called.append($0) }
            call.sendActions(for: .touchUpInside)
            #expect(called == ["a"])

            chat.sessionStop.onMessageTool?("respond")
            #expect(call.isHidden && !call.isAccessibilityElement)
            chat.sessionStop.onMessageTool?("say")
            #expect(!call.isHidden)

            chat.sessionStop.onMessageTool?(nil)
            window.layoutIfNeeded()
            #expect(call.isHidden && !call.isAccessibilityElement, "Details no longer name a message tool")
            #expect(name.frame == compactFrame)
            #expect(sideFrames() == initialSideFrames)
            #expect(name.configuration?.contentInsets == compactInsets)
            call.sendActions(for: .touchUpInside)
            #expect(called == ["a"])

            chat.sessionStop.onMessageTool?("say")
            #expect(!call.isHidden)
            offered = false
            chat.onCallOfferChange?()
            #expect(call.isHidden, "Say availability does not replace the phone and computer checks")
            offered = true
            chat.onCallOfferChange?()
            #expect(!call.isHidden)
            pages.voiceChats["a"] = makeVoiceChat()
            home.rebuildChat(for: "a")
            #expect(call.isHidden, "A replacement chat must not inherit the old chat's message tool")
            pages.voiceChats["a"]?.sessionStop.onMessageTool?("say")
            #expect(!call.isHidden)
            window.layoutIfNeeded()
            let chatFrame = name.frame
            home.pager.contentOffset = .zero
            window.layoutIfNeeded()
            #expect(!call.isHidden && call.isAccessibilityElement, "The board offers the same call as the chat")
            #expect(name.frame.width == chatFrame.width && name.frame.contains(call.frame))
            try await Task.sleep(for: .milliseconds(400))
            try saveNameRow(row, in: window, to: folder?.appendingPathComponent("board-row-\(theme)-with-call.png"))
            called = []
            call.sendActions(for: .touchUpInside)
            #expect(called == ["a"])
            home.show(.rooms)
            #expect(call.isHidden && !call.isAccessibilityElement, "Rooms belongs to no Fonso")
            withExtendedLifetime(pages) {}
        }
    }

    private func makeVoiceChat() -> AlfonChatViewController {
        AlfonChatViewController(agentLabel: "A", session: UUID().uuidString,
            client: ChatListComputer(), harness: "broca", levelWiring: .fixture(),
            store: SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            outbox: .scratch(), isForeground: { false })
    }

    private func saveNameRow(_ row: UIView, in window: UIWindow, to url: URL?) throws {
        let frame = row.convert(row.bounds, to: window).integral
        let image = UIGraphicsImageRenderer(size: frame.size).image { context in
            context.cgContext.translateBy(x: -frame.minX, y: -frame.minY)
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try #require(image.pngData())
        if let url { try data.write(to: url) }
    }

    @Test func anEmptyChatShowsTheDisabledGearInPlaceOfTheDockFilter() throws {
        let pages = Pages()
        pages.emptyChats = true
        let (home, _) = makeHome(pages)
        defer { withExtendedLifetime(pages) {} }
        let filter = try #require(button(home, "Filter"))
        let gear = try #require(button(home, "Chat detail"))
        #expect(!filter.isHidden && gear.isHidden, "the board showed the gear")

        showChat(home)
        #expect(filter.isHidden && !gear.isHidden, "the chat page kept the dock filter")
        #expect(!gear.isEnabled)

        home.pager.contentOffset = .zero
        #expect(!filter.isHidden && gear.isHidden, "the board lost its dock filter")
    }

    /// A swipe from the right edge opens the filter only while the board
    /// fills the screen: not while the chat slides in, nor on the chat.
    @Test func theBoardPageShowsOnlyWhileThePagerRestsOnTheBoard() {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        #expect(home.boardPageShowing)
        home.pager.contentOffset = CGPoint(x: 1, y: 0)
        #expect(!home.boardPageShowing, "a chat sliding in counted as the board")
        showChat(home)
        #expect(!home.boardPageShowing, "the chat page counted as the board")
        home.pager.contentOffset = .zero
        #expect(home.boardPageShowing)
    }

    /// The title row's buttons are glass, as iOS draws the buttons of its own
    /// bars: the menu a round glass button, and the trailing buttons square
    /// ones inside one glass capsule, which the bell joins when it shows.
    @Test func theTitleRowsButtonsAreGlass() throws {
        let pages = Pages()
        pages.emptyChats = true
        let (home, _) = makeHome(pages)
        defer { withExtendedLifetime(pages) {} }
        let menu = try #require(button(home, "Menu"))
        let configuration = try #require(menu.configuration, "the menu is a bare button")
        #expect(configuration.cornerStyle == .capsule, "the menu button isn't round")
        for button in [menu, try #require(button(home, "Filter")), try #require(button(home, "Chat detail"))] {
            #expect(button.frame.width == button.frame.height && button.frame.width >= 44,
                    "\(button.accessibilityLabel ?? "") is \(button.frame.size), not a square of at least 44 points")
        }
        // Each sits in the capsule while it shows: the filter on the board,
        // the Chat detail gear on the chat.
        for (label, onChat) in [("Filter", false), ("Chat detail", true)] {
            if onChat { showChat(home) }
            home.view.layoutIfNeeded()
            var ancestor = try #require(button(home, label)).superview
            while let view = ancestor, !(view is UIVisualEffectView) { ancestor = view.superview }
            #expect(ancestor is UIVisualEffectView, "\(label) isn't inside the glass capsule")
        }
    }

    /// The name is a button too; only empty space between the capsules passes
    /// touches through to the page, where a drag can scroll it.
    @Test func theTitleRowLeavesTouchesOffItsButtonsToThePage() throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        let row = try #require(titleRow(home))
        let menu = try #require(button(home, "Menu"))
        let name = home.agentTitleButton
        func hit(_ view: UIView, at point: CGPoint) -> UIView? {
            home.view.hitTest(view.convert(point, to: home.view), with: nil)
        }

        let onMenu = hit(menu, at: CGPoint(x: menu.bounds.midX, y: menu.bounds.midY))
        #expect(onMenu?.isDescendant(of: menu) == true, "the menu button didn't take a touch on it")
        let onName = hit(name, at: CGPoint(x: name.bounds.midX, y: name.bounds.midY))
        #expect(onName?.isDescendant(of: name) == true, "the name button didn't take a touch on it")
        let between = hit(row, at: CGPoint(x: (menu.frame.maxX + name.frame.minX) / 2, y: menu.frame.midY))
        #expect(between?.isDescendant(of: home.pager) == true, "a touch on the row's empty area didn't reach the page")
    }

    @Test func theAgentNameIsAnAccessibleGlassButtonOnBoardAndChat() throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        home.view.layoutIfNeeded()
        let name = home.agentTitleButton
        #expect(!name.isHidden && name.isEnabled)
        #expect(name.configuration?.cornerStyle == .capsule)
        #expect(name.configuration?.baseForegroundColor == .label)
        #expect(name.configuration?.title == "A")
        #expect(name.isAccessibilityElement)
        #expect(name.accessibilityLabel == "A, details")
        #expect(name.accessibilityTraits.contains(.button))
        #expect(name.frame.height == 44)
        let headline = UIFont.preferredFont(forTextStyle: .headline)
        let rounded = headline.fontDescriptor.withDesign(.rounded)
            .map { UIFont(descriptor: $0, size: headline.pointSize) } ?? headline
        #expect(name.titleLabel?.font == rounded)
        var opened: [String] = []
        home.onChatDetails = { opened.append($0) }
        name.sendActions(for: .touchUpInside)
        showChat(home)
        name.sendActions(for: .touchUpInside)
        #expect(!name.isHidden)
        #expect(opened == ["a", "a"])
    }

    @Test func sectionsKeepAPlainTitleAndNoChatDetailsAction() throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        var opened: [String] = []
        home.onChatDetails = { opened.append($0) }
        for section in [HomeSection.rooms, .computers, .flows, .quotas] {
            home.show(section)
            home.view.layoutIfNeeded()
            #expect(home.agentTitleButton.isHidden)
            #expect(title(home) == section.title)
            home.agentTitleButton.sendActions(for: .touchUpInside)
        }
        #expect(opened.isEmpty)
        home.show(.alfonsos)
        home.view.layoutIfNeeded()
        #expect(!home.agentTitleButton.isHidden)
        #expect(title(home) == "A")
    }

    @Test(arguments: [CGFloat(320), 393, 440])
    func aLongNameStaysBetweenTheSideCapsules(width: CGFloat) throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        home.view.frame.size.width = width
        let longName = "An agent with a very long name across the whole title row"
        home.setFleet([DockItem(agentID: "a", displayName: longName, avatar: nil, waitingCount: 0, isBlocking: false)],
                      focusedID: "a", mainAgentID: "a")
        home.setAttention(count: 2, showsBell: true)
        for onChat in [false, true] {
            if onChat { showChat(home) }
            home.view.layoutIfNeeded()
            let row = try #require(titleRow(home))
            let menu = try #require(button(home, "Menu"))
            let trailing = try #require(home.bellButton.superview?.superview)
            let rightFrame = trailing.convert(trailing.bounds, to: row)
            let name = home.agentTitleButton
            #expect(name.frame.minX >= menu.frame.maxX + 8)
            #expect(name.frame.maxX <= rightFrame.minX - 8)
            #expect(name.frame.minX == menu.frame.maxX + 8)
            #expect(name.frame.maxX == rightFrame.minX - 8)
            #expect(name.frame.height == menu.frame.height)
            #expect(name.titleLabel?.lineBreakMode == .byTruncatingMiddle)
            #expect(name.accessibilityLabel == "\(longName), details")
        }
    }

    @Test func focusingAnotherAgentResizesTheCapsuleAndChangesItsAction() throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        home.setFleet([
            DockItem(agentID: "a", displayName: "CORAL", avatar: nil, waitingCount: 0, isBlocking: false),
            DockItem(agentID: "b", displayName: "A much longer agent name", avatar: nil, waitingCount: 0, isBlocking: false),
        ], focusedID: "a", mainAgentID: "a")
        home.view.layoutIfNeeded()
        let shortWidth = home.agentTitleButton.frame.width
        home.dock.focus(index: 1, animated: false, notify: true)
        home.view.layoutIfNeeded()
        #expect(home.agentTitleButton.frame.width > shortWidth)
        #expect(home.agentTitleButton.configuration?.title == "A much longer agent name")
        #expect(home.agentTitleButton.accessibilityLabel == "A much longer agent name, details")
        var opened: [String] = []
        home.onChatDetails = { opened.append($0) }
        home.agentTitleButton.sendActions(for: .touchUpInside)
        #expect(opened == ["b"])
        home.dock.focus(index: 0, animated: false, notify: true)
        home.view.layoutIfNeeded()
        #expect(home.agentTitleButton.frame.width == shortWidth)
    }

    @Test func aVisibleCapsuleAnimatesItsWidthBetweenFocusedNames() async throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = home
        home.setFleet([
            DockItem(agentID: "a", displayName: "CORAL", avatar: nil, waitingCount: 0, isBlocking: false),
            DockItem(agentID: "b", displayName: "A much longer agent name", avatar: nil, waitingCount: 0, isBlocking: false),
        ], focusedID: "a", mainAgentID: "a")
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let name = home.agentTitleButton
        let before = name.frame.width
        home.dock.focus(index: 1, animated: false, notify: true)
        let target = name.frame.width
        #expect(target > before)
        try await Task.sleep(for: .milliseconds(80))
        let during = try #require(name.layer.presentation()).frame
        #expect(during.width > before && during.width < target, "the capsule jumped to its new width")
        #expect(abs(during.midX - home.view.bounds.midX) < 1)
    }

    /// The title row softens what scrolls beneath it through the page in
    /// view: the board's scroll view, the chat's once the chat fills half the
    /// screen, and a section's page while one is shown. A page's content is
    /// in its largest scroll view, not a smaller one beside it.
    @Test func theTitleRowSoftensTheEdgeOfThePageInView() throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        let board = try #require(pages.boards["a"])
        home.scrollViewWillBeginDragging(home.pager)
        let chat = try #require(pages.chats["a"])
        home.view.setNeedsLayout()
        home.view.layoutIfNeeded()
        #expect(home.titleRowEdgeScrollView === board.content, "the board's content doesn't soften under the title row")

        home.pager.contentOffset = CGPoint(x: home.pager.bounds.width * 0.4, y: 0)
        #expect(home.titleRowEdgeScrollView === board.content,
                "the edge left the board before the chat filled half the screen")
        showChat(home)
        #expect(home.titleRowEdgeScrollView === chat.content, "the chat's content doesn't soften under the title row")

        let rooms = Page()
        home.makeSectionPage = { section in section == .rooms ? rooms as UIViewController : nil }
        home.show(.rooms)
        home.view.layoutIfNeeded()
        #expect(home.titleRowEdgeScrollView === rooms.content, "the Rooms page doesn't soften under the title row")

        home.show(.alfonsos)
        home.view.layoutIfNeeded()
        #expect(home.titleRowEdgeScrollView === chat.content, "the edge didn't return to the chat with the agents")
    }

    /// The dock softens the bottom of the board it floats over, as the title
    /// row softens the top, so the board fades under the dock. The chat, with
    /// its message field there, and a section's page, with no dock, don't
    /// take the dock's edge.
    @Test func theDockSoftensTheBottomOfTheBoard() throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        let board = try #require(pages.boards["a"])
        home.scrollViewWillBeginDragging(home.pager)
        home.view.setNeedsLayout()
        home.view.layoutIfNeeded()
        #expect(home.dockEdgeScrollView === board.content, "the board's content doesn't soften under the dock")
        #expect(board.content.bottomEdgeEffect.style == .soft)

        showChat(home)
        #expect(home.dockEdgeScrollView == nil, "the dock's edge followed the chat")

        let rooms = Page()
        home.makeSectionPage = { section in section == .rooms ? rooms as UIViewController : nil }
        home.show(.rooms)
        home.view.layoutIfNeeded()
        #expect(home.dockEdgeScrollView == nil, "the dock's edge followed a section's page")
    }

    @Test func theColdBoardEnablesTheDockEffectWithItsFirstRows() async throws {
        final class ColdPages: HomePageProviding {
            let board: AgentBoardPageController
            init(_ source: AgentPageSource) {
                board = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
            }
            func boardController(for agentID: String) -> UIViewController { board }
            func chatController(for agentID: String) -> UIViewController { UIViewController() }
        }
        let lanes = (0..<8).map { BoardUITestComputer.lane("lane-\($0)", updatedAt: .now, items: [
            ["id": "entry", "state": "active", "text": "Check the review."],
        ]) }
        let pages = try await ColdPages(BoardUITestComputer(lanes: lanes).source())
        let item = DockItem(agentID: "board-tests", displayName: "A", avatar: nil, waitingCount: 0, isBlocking: false)
        let home = HomeViewController(pageProvider: pages)
        defer { home.releasePages(); withExtendedLifetime(pages) {} }
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 360)
        home.view.layoutIfNeeded()
        home.setFleet([item], focusedID: item.agentID, mainAgentID: item.agentID)
        home.view.layoutIfNeeded()
        let board = try #require(home.children.compactMap { $0 as? AgentBoardPageController }.first)
        let list = board.collectionView
        try #require(home.dockEdgeScrollView === list && list.contentSize.height == 0)
        #expect(list.bottomEdgeEffect.isHidden, "UIKit must not start the effect on an empty list")

        try #require(await WatchTestSupport.eventually { board.preparationSettled && !board.rowIDs.isEmpty })
        list.layoutIfNeeded()
        try #require(list.contentSize.height > list.bounds.height)
        #expect(!list.bottomEdgeEffect.isHidden)
        #expect(home.dockEdgeScrollView === list)
    }

    /// The real pages size their lists after the parent has laid out the dock.
    /// Both edges must follow each new list on that first pass, before a poll
    /// or the loading of the adjacent chat can cause a second layout.
    @Test func switchingAlfonsosBindsBothEdgesOnTheFirstFrame() throws {
        let pages = HomeFixturePages()
        let items = HomeFixtureAgent.all.prefix(3).map {
            DockItem(agentID: $0.id, displayName: $0.name, avatar: nil, waitingCount: 0, isBlocking: false)
        }
        pages.prepare(items: items)
        let home = HomeViewController(pageProvider: pages)
        defer { home.releasePages(); withExtendedLifetime(pages) {} }
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        home.setFleet(items, focusedID: items[0].agentID, mainAgentID: items[0].agentID)
        home.view.layoutIfNeeded()

        home.dock.focus(index: 1, animated: false, notify: true)
        let board = try #require(home.children.compactMap { $0 as? AgentBoardPageController }.first)
        home.view.layoutIfNeeded()
        #expect(home.focusedAgentID == items[1].agentID)
        #expect(home.dockEdgeScrollView === board.collectionView)
        #expect(home.titleRowEdgeScrollView === board.collectionView)

        home.scrollViewWillBeginDragging(home.pager)
        home.pager.contentOffset.x = -home.pager.bounds.width
        home.dock.focus(index: 2, animated: false, notify: true)
        let details = try #require(home.children.compactMap { $0 as? AgentDetailsPageController }.first)
        home.view.layoutIfNeeded()
        #expect(home.focusedAgentID == items[2].agentID)
        #expect(home.dockEdgeScrollView === details.collectionView)
        #expect(home.titleRowEdgeScrollView === details.collectionView)
    }

    /// A page can make a new scroll view without this screen being laid out
    /// again, as a page built in SwiftUI does at times. Each poll of the
    /// agent list looks again, so the edge moves to the new one.
    @Test func eachPollAimsTheEdgeAtAScrollViewThePageMadeSince() throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        let board = try #require(pages.boards["a"])
        home.view.layoutIfNeeded()
        #expect(home.titleRowEdgeScrollView === board.content)

        board.content.removeFromSuperview()
        let rebuilt = UIScrollView(frame: board.view.bounds)
        board.view.addSubview(rebuilt)
        home.fleetPolled()
        #expect(home.titleRowEdgeScrollView === rebuilt, "a poll left the edge on a scroll view the page had let go")
    }

    /// A page built in SwiftUI makes its scroll view in its own first layout,
    /// after this screen's. The page is looked at again shortly after, so the
    /// edge reaches that scroll view without waiting for a poll.
    @Test func aPageThatMakesItsScrollViewLateStillGetsTheEdge() async throws {
        let pages = Pages()
        pages.boardsScroll = false
        let (home, _) = makeHome(pages)
        defer { withExtendedLifetime(pages) {} }
        let board = try #require(pages.boards["a"])
        home.view.layoutIfNeeded()
        #expect(home.titleRowEdgeScrollView == nil)

        let late = UIScrollView(frame: board.view.bounds)
        board.view.addSubview(late)
        #expect(await eventually { home.titleRowEdgeScrollView === late },
                "the edge never reached a scroll view the page made after its first layout")
    }

    @Test func anUnrelatedPageDoesNotGetAChatDetailGear() throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        showChat(home)
        #expect(try #require(button(home, "Filter")).isHidden == false)
        #expect(try #require(button(home, "Chat detail")).isHidden)
    }

    @Test func tappingThePhoneHomeGearOpensTheLevelChoices() async throws {
        let fixture = try ChatDetailGearFixture()
        let home = try #require(fixture.container.shell as? HomeViewController)
        defer { fixture.tearDown() }
        let sheet = try await fixture.tapGear(in: home)
        #expect(sheet.sheetPresentationController?.selectedDetentIdentifier == .medium)
        #expect(fixture.visibleControl("level.conversation", in: sheet)?.isSelected == true)
        #expect(fixture.visibleControl("width.focused", in: sheet) == nil)
    }

    @Test func thePadDeskGearCannotOpenForAnEmptyChat() throws {
        let (pad, window, _) = try makePadDesk(textSize: .large)
        defer { window.isHidden = true; window.rootViewController = nil }
        let gear = try padDeskGlyph(pad, "Chat detail")
        #expect(!gear.isHidden && !gear.isEnabled)
        #expect(!gear.showsMenuAsPrimaryAction && gear.menu == nil)
        gear.sendActions(for: .touchUpInside)
        #expect(pad.presentedViewController == nil)
    }

    /// An open drawer takes the chat page out of view, so its keyboard goes;
    /// a pager move under the drawer does not bring it back, and closing the
    /// drawer does.
    @Test func aDrawerTakesTheChatPageOutOfViewAndGivesItBack() throws {
        let (home, pages) = makeHome()
        showChat(home)
        let page = try #require(pages.chats["a"])
        #expect(page.isInView)

        home.setCovered(true)
        #expect(!page.isInView, "the chat page counted as in view under the open drawer")
        home.pager.contentOffset = CGPoint(x: home.pager.bounds.width - 1, y: 0)
        #expect(!page.isInView, "a pager move under the drawer put the chat page back in view")

        home.setCovered(false)
        #expect(page.isInView, "the chat page wasn't back in view when the drawer closed")
    }

    /// The menu's Rooms shows its page in place of the agents: the pages and
    /// the dock hide, the band says Rooms with no trailing button, and the
    /// chat page is out of view, so its keyboard goes rather than staying up
    /// over the Rooms page. Back on the agents all of it returns, and the
    /// Rooms page is let go.
    @Test func anotherSectionReplacesTheAgentsAndTakesTheChatOutOfView() throws {
        let (home, pages) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        let roomsPage = UIViewController()
        var built: [HomeSection] = []
        home.makeSectionPage = { section in
            built.append(section)
            return section == .rooms ? roomsPage : nil
        }
        showChat(home)
        let page = try #require(pages.chats["a"])
        #expect(page.isInView)

        home.show(.rooms)
        #expect(built == [.rooms])
        #expect(roomsPage.parent === home && roomsPage.view.superview === home.drawerCard)
        #expect(home.pager.isHidden && home.dock.isHidden, "the agents still show under Rooms")
        #expect(!page.isInView, "the chat page counted as in view under the Rooms page")
        #expect(title(home) == "Rooms")
        #expect(try #require(button(home, "Filter")).isHidden)
        #expect(try #require(button(home, "Chat detail")).isHidden)
        home.pager.contentOffset = CGPoint(x: home.pager.bounds.width - 1, y: 0)
        #expect(!page.isInView, "a pager move under Rooms put the chat page back in view")

        home.show(.alfonsos)
        #expect(roomsPage.parent == nil && roomsPage.view.superview == nil, "the Rooms page was kept")
        #expect(!home.pager.isHidden && !home.dock.isHidden)
        #expect(page.isInView, "the chat page wasn't back in view with the agents")
        #expect(title(home) == "A")
    }

    /// The visible title, either the agent button's name or a section's label.
    private func title(_ home: HomeViewController) -> String? {
        if !home.agentTitleButton.isHidden { return home.agentTitleButton.configuration?.title }
        return titleRow(home)?.subviews.compactMap { $0 as? UILabel }
            .first { !$0.isHidden && $0.textAlignment == .center && $0.text != nil }?.text
    }

    /// The drawer reports the screen covered as soon as one starts to open,
    /// and uncovered only when the last one has finished closing: a drawer
    /// opened while another is closing still covers the screen.
    @Test func theDrawerReportsCoverUntilTheLastOneHasClosed() async throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) }
            ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let host = CardHost()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        let presenter = HomeDrawerPresenter(host: host)
        var reports: [Bool] = []
        presenter.onCoverChange = { reports.append($0) }

        presenter.present(UIViewController(), from: .leading)
        #expect(reports == [true])
        presenter.dismiss()
        presenter.present(UIViewController(), from: .trailing)
        // The menu's views leave the host when its closing finishes, which is
        // when it would report. Then only the screen and the filter's four
        // views remain: its layer, the card's shadow, the card's picture, and
        // the strip that closes it.
        #expect(await eventually { host.view.subviews.count == 5 }, "the menu never finished closing")
        #expect(reports == [true, true], "a drawer still open was reported closed")

        presenter.dismiss()
        #expect(await eventually { host.view.subviews == [host.drawerCard] },
                "the filter never finished closing")
        #expect(reports == [true, true, false])
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

@MainActor
@Suite(.serialized)
struct HomeChatFreshnessTitleTests {
    @Test func phoneCapsuleNameFontIsFixedAtLaunch() throws {
        func nameFont(at size: UIContentSizeCategory) throws -> UIFont {
            let traits = UITraitCollection(preferredContentSizeCategory: size)
            var font: UIFont?
            traits.performAsCurrent {
                let pages = HomeChatChromeTests.Pages()
                let home = HomeViewController(pageProvider: pages)
                home.traitOverrides.preferredContentSizeCategory = size
                home.loadViewIfNeeded()
                home.setFleet([DockItem(agentID: "broca", displayName: "BROOK", avatar: nil,
                                        waitingCount: 0, isBlocking: false)], focusedID: "broca", mainAgentID: "broca")
                font = home.agentTitleButton.titleLabel?.font
            }
            return try #require(font)
        }

        let standard = try nameFont(at: .large)
        let largest = try nameFont(at: .accessibilityExtraExtraExtraLarge)
        let headline = UIFont.preferredFont(forTextStyle: .headline,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        #expect(standard.pointSize == headline.pointSize)
        #expect(largest == standard)
    }

    @Test func homeCapsuleShowsFreshnessOnlyOnTheMountedChat() async throws {
        let renders = try TestRenders.folder("home-chat")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let originalWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let animationsEnabled = UIView.areAnimationsEnabled
        if renders != nil { UIView.setAnimationsEnabled(false) }
        defer {
            UIView.setAnimationsEnabled(animationsEnabled)
            window.isHidden = true
            window.rootViewController = nil
            originalWindow?.makeKey()
        }

        let sizes: [UIContentSizeCategory] = [
            .extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge, .extraExtraExtraLarge,
            .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge,
            .accessibilityExtraExtraLarge, .accessibilityExtraExtraExtraLarge,
        ]
        let isPad = scene.traitCollection.userInterfaceIdiom == .pad
        let geometry = scene.effectiveGeometry.coordinateSpace.bounds
        let orientation = geometry.height >= geometry.width ? "portrait" : "landscape"
        if let expected = ProcessInfo.processInfo.environment["ALFONSO_FRESHNESS_ORIENTATION"] {
            try #require(orientation == expected)
        }
        let device = isPad ? "ipad-\(orientation)" : "iphone"
        var measurements = ["scene\tappearance\ttext size\thidden width\tshowing width\thidden height\tshowing height\tcontent height\tcaption width\tcaption required width"]

        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            let appearance = style == .light ? "light" : "dark"
            for size in sizes {
                window.traitOverrides.preferredContentSizeCategory = size
                let pages = HomeChatChromeTests.Pages()
                let chat = AlfonChatViewController(agentLabel: "BROOK", session: UUID().uuidString,
                    client: ChatListComputer(lines: 3), harness: "broca", levelWiring: .fixture(),
                    store: SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
                    outbox: .scratch(), isForeground: { true }, lifecycleNotifications: NotificationCenter())
                pages.voiceChats["broca"] = chat
                let container = HomeShellContainerViewController(
                    makePhone: { HomeViewController(pageProvider: pages) },
                    makePad: { PadShellViewController(pageProvider: pages, attention: AttentionModel(), openAsk: { _ in }) },
                    configure: { shell, _ in
                        shell.setFleet([DockItem(agentID: "broca", displayName: "BROOK", avatar: nil,
                                                 waitingCount: 0, isBlocking: false)], focusedID: "broca", mainAgentID: "broca")
                    })
                window.rootViewController = container
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                let shell = try #require(container.shell)
                #expect((shell is PadShellViewController) == isPad)
                _ = shell.openChat("broca")
                try #require(await ChatScreenSupport.eventually {
                    window.layoutIfNeeded()
                    return chat.collectionView.visibleCells.contains { $0 is TranscriptRowCell }
                })

                let capsule = try #require(findChatTitle(in: container.view))
                let initial = capsule.bounds.size
                let originalFont = try #require(capsule.titleLabel?.font)
                let scale = size.rawValue.replacingOccurrences(of: "UICTContentSizeCategory", with: "").lowercased()
                let stem = "\(device)-\(appearance)-\(scale)"
                #expect(capsule.accessibilityLabel == "BROOK, details")
                #expect(capsule.accessibilityValue == nil)
                #expect(capsule.showsLargeContentViewer == size.isAccessibilityCategory)
                #expect(capsule.largeContentTitle == "BROOK")
                if let renders {
                    try UIKitComparison.capture(window).png.write(to: renders.appendingPathComponent("\(stem)-hidden.png"))
                }

                chat.freshness.checkingRead = true
                for _ in 0..<100 where capsule.accessibilityValue == nil { await Task.yield() }
                window.layoutIfNeeded()
                let text = AlfonChatViewController.freshnessIndicatorText
                #expect(capsule.accessibilityValue == text)
                #expect(capsule.accessibilityLabel == "BROOK, details")
                #expect(capsule.largeContentTitle == "BROOK, \(text)")
                if isPad {
                    #expect(capsule.superview?.bounds.height == 52, "The desk header keeps its height")
                } else {
                    #expect(capsule.bounds.height == initial.height)
                }
                #expect(capsule.bounds.width > initial.width)
                let stack = try #require(capsule.subviews.compactMap { $0 as? UIStackView }.first)
                let name = try #require(stack.arrangedSubviews.compactMap { $0 as? UILabel }.first)
                let line = try #require(stack.arrangedSubviews.compactMap { $0 as? UIStackView }.first)
                let caption = try #require(line.arrangedSubviews.compactMap { $0 as? UILabel }.first)
                #expect(name.font == originalFont, "\(stem): the title changed fonts")
                #expect(capsule.bounds.contains(stack.frame), "\(stem): the title overflows its capsule")
                #expect(name.bounds.width >= name.intrinsicContentSize.width - 0.5, "\(stem): the name truncates")
                #expect(caption.bounds.width >= caption.intrinsicContentSize.width - 0.5, "\(stem): the caption truncates")
                if let renders {
                    measurements.append("\(device)\t\(appearance)\t\(size.rawValue)\t\(initial.width)\t\(capsule.bounds.width)\t\(initial.height)\t\(capsule.bounds.height)\t\(stack.bounds.height)\t\(caption.bounds.width)\t\(caption.intrinsicContentSize.width)")
                    try UIKitComparison.capture(window).png.write(to: renders.appendingPathComponent("\(stem)-showing.png"))
                }
                if let home = shell as? HomeViewController {
                    var openedDetails: String?
                    home.onChatDetails = { openedDetails = $0 }
                    capsule.sendActions(for: .touchUpInside)
                    #expect(openedDetails == "broca")
                    home.pager.contentOffset = .zero
                } else if let pad = shell as? PadShellViewController {
                    pad.openGrid()
                }
                #expect(capsule.accessibilityValue == nil, "There are no messages to check away from the chat")
                _ = shell.openChat("broca")
                #expect(capsule.accessibilityValue == text, "The mounted chat's read is still outstanding")
                chat.freshness.checkingRead = false
                for _ in 0..<100 where capsule.accessibilityValue != nil { await Task.yield() }
                #expect(capsule.accessibilityValue == nil)
                window.layoutIfNeeded()
                #expect(capsule.bounds.size == initial)
                shell.releasePages()
                withExtendedLifetime(pages) {}
            }
        }
        if let renders {
            try measurements.joined(separator: "\n").write(to: renders.appendingPathComponent("\(device)-measurements.tsv"),
                atomically: true, encoding: .utf8)
        }
    }

    private func findChatTitle(in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == "BROOK, details" { return button }
        return view.subviews.lazy.compactMap { findChatTitle(in: $0) }.first
    }
}
