import Foundation

/// The chat a screen shows: opens it, keeps it up to date and hands over
/// finished rows.
///
/// All of it goes through one loop (`run`). What is new is taken, drawn and
/// handed over before the next thing is looked at, so a drawing can neither
/// overtake another nor miss one.
@MainActor
final class ChatListReader {
    private(set) var drawing = ChatListDrawer.Drawing()
    /// Whether anything can be drawn: a kept copy or the computer's answer.
    private(set) var isOpened = false
    /// Whether the computer has answered since the chat was opened.
    var hasAnswered: Bool { drawing.state != nil }
    /// The rows, the state or what is wrong changed.
    var onDrawing: (() -> Void)?
    /// What the rows depend on besides the chat, asked for before each drawing.
    var settings: () -> ChatListDrawer.Settings = { .init() }
    /// The screen still works on the last drawing, so no more words come yet.
    var isBusy: () -> Bool = { false }
    /// No words may come now, and the time that passes earns none.
    var isPaused: () -> Bool = { false }

    private let key: ChatListCopies.Key
    private let client: any ManagementClient
    private let copies: ChatListCopies
    private let drawer: ChatListDrawer
    private let clock = LiveRevealClock()
    private var feed: ChatListFeed?
    private var opening: Task<Void, Never>?
    /// Which opening of the chat this is, for its copies.
    private var number = 0
    private var loop: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    private var isClosed = false

    // What the loop still has to look at.
    private var hasNews = false
    private var hasNewSettings = false
    private var hasTicked = false
    private var hasPaused = false
    /// The last thing the loop looked at was news.
    private var tookNews = false

    /// What the feed is told, always the newest of it.
    private struct Wish: Equatable {
        /// Nil until somebody says how much of the work is wanted.
        var view: ChatListFollower.View?
        var isAtEnd = false
        var between: ChatListFollower.ClosedNames?
        var isShown = false
        var watches = false
    }

    private var wish = Wish()
    private var told: Wish?
    private var telling: Task<Void, Never>?
    private var isBack = false

    init(client: any ManagementClient, session: String, harness: String, copies: ChatListCopies, table: ChatLevelsTable?,
         templates: @escaping @Sendable ([NoticeRecord]) async -> [String: ChatListDrawer.Templates] = { _ in [:] },
         pictures: @escaping @Sendable ([AgentTranscriptMessage]) async -> [AgentTranscriptMessage] = { $0 }) {
        key = .init(computer: client.computerID, harness: harness, session: session)
        self.client = client
        self.copies = copies
        drawer = ChatListDrawer(table: table, templates: templates, pictures: pictures)
        clock.onTick = { [weak self] in
            guard let self else { return }
            guard !self.isPaused() else {
                self.hasPaused = true
                return
            }
            guard !self.isBusy() else { return }
            self.hasTicked = true
            self.run()
        }
    }

    // MARK: What the screen says

    /// Reads the kept copy and begins to follow the chat. Safe to call again.
    func open() {
        guard opening == nil, !isClosed else { return }
        opening = Task { [weak self, key, copies] in
            let (kept, number) = await copies.open(key)
            guard let news = self?.begin(with: kept, number: number) else { return }
            // The feed lives as long as this reader, and the reader as long as
            // its screen: waiting for news holds neither.
            for await _ in news {
                guard let self else { return }
                hasNews = true
                run()
            }
        }
    }

    private func begin(with kept: Data, number: Int) -> AsyncStream<Void>? {
        guard !isClosed else { return nil }
        self.number = number
        do {
            feed = try ChatListFeed(client: client, session: key.session, harness: key.harness, kept: kept)
        } catch {
            assertionFailure("the chat list's library didn't start: \(error)")
            opening = nil
            return nil
        }
        tell()
        hasNews = true
        run()
        return feed?.news
    }

    /// The chat is on the screen at this view with these entries in sight.
    /// `atEnd` says whether it goes along with what comes at the chat's end.
    func shows(_ view: ChatListFollower.View, atEnd: Bool = false, between: ChatListFollower.ClosedNames?) {
        wish.view = view
        wish.isAtEnd = atEnd
        wish.between = between
        wish.isShown = true
        tell()
    }

    /// Nobody sees the chat any more. It stays up to date while it's watched.
    func leaves() {
        wish.isShown = false
        tell()
        saveSoon(after: .zero)
    }

    func watches(_ may: Bool) {
        wish.watches = may
        tell()
    }

    /// The app came back, or another network is there.
    func connectionMayBeBack() {
        isBack = true
        tell()
    }

    /// The level, a name or something else that rows are made with changed.
    func settingsChanged() {
        hasNewSettings = true
        run()
    }

    /// Fetches what stands around a place. The answer names its first entry.
    ///
    /// It comes once a screen shows the chat, because the follower asks the computer
    /// for nothing while nobody watches.
    func find(_ target: ChatListFollower.Target) async -> ChatListFollower.Found {
        open()
        while feed == nil, !isClosed {
            guard opening != nil, !Task.isCancelled else { return .gone }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await feed?.find(target) ?? .gone
    }

    /// The chat may not be read any more, so nothing of it stays here.
    @discardableResult
    func forget() -> Task<Void, Never> {
        let write = saving
        close(keeping: false)
        drawing = .init()
        feed = nil
        return Task { [key, copies, drawer] in
            await drawer.forget()
            // A write that has begun would bring the copy back.
            await write?.value
            await copies.remove(key)
        }
    }

    /// Brings a chat nobody sees up to date, so it's current when somebody
    /// comes to it. `view` is the one they will see it at. Without it the
    /// computer sends the work only if the kept copy has some.
    func catchUp(at view: ChatListFollower.View? = nil) async {
        open()
        // The feed may not have heard yet that the last catch-up is over. Asked
        // to watch now, it would think that its watch still stands and open no
        // new one, and nobody would tell it what is new.
        await telling?.value
        guard !wish.watches else { return }
        if let view { wish.view = view }
        let before = drawing.openings
        watches(true)
        for _ in 0..<200 {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled || isClosed || drawing.openings != before || drawing.refused != nil { break }
        }
        // Somebody may have come meanwhile.
        if !wish.isShown { watches(false) }
        saveSoon(after: .zero)
    }

    /// Brings the kept copy of a chat without a screen up to date.
    static func catchUp(client: any ManagementClient, session: String, harness: String, copies: ChatListCopies) async {
        let key = ChatListCopies.Key(computer: client.computerID, harness: harness, session: session)
        guard await copies.has(key) else { return }
        let reader = ChatListReader(client: client, session: session, harness: harness, copies: copies, table: nil)
        await reader.catchUp()
        if let refused = reader.drawing.refused, ChatLoadProblem(refused) == .chatNotReadable {
            await reader.forget().value
        } else {
            reader.close(keeping: reader.drawing.refused == nil)
        }
    }

    func close(keeping: Bool = true) {
        guard !isClosed else { return }
        isClosed = true
        clock.stop()
        opening?.cancel()
        saving?.cancel()
        guard let feed else { return }
        Task { [key, copies, number] in
            if keeping {
                await copies.write(feed.copy(mostEntries: ChatListCopies.entries, mostBytes: ChatListCopies.bytesOfOne),
                                   for: key, by: number)
            }
            await feed.close()
        }
    }

    // MARK: One thing after another

    private func tell() {
        guard feed != nil, telling == nil, wish != told || isBack else { return }
        telling = Task { [weak self] in
            while let self, let feed = self.feed, !self.isClosed, self.wish != self.told || self.isBack {
                let wish = self.wish, told = self.told, isBack = self.isBack
                self.told = wish
                self.isBack = false
                let isOther = told?.view != wish.view || told?.isAtEnd != wish.isAtEnd || told?.between != wish.between
                if let view = wish.view, isOther || wish.isShown && told?.isShown != true {
                    await feed.shows(view, atEnd: wish.isAtEnd, between: wish.between)
                    if !wish.isShown { await feed.leaves() }
                } else if !wish.isShown, told?.isShown == true {
                    await feed.leaves()
                }
                if told?.watches != wish.watches { await feed.watch(wish.watches) }
                if isBack { await feed.connectionMayBeBack() }
            }
            self?.telling = nil
        }
    }

    private func run() {
        guard loop == nil, !isClosed, feed != nil else { return }
        loop = Task { [weak self] in
            while let self, !self.isClosed, await self.next() {}
            self?.loop = nil
        }
    }

    /// Does the one thing that is most needed, or answers that there's nothing.
    /// News that never ends still leaves the words their turn.
    private func next() async -> Bool {
        if hasNews || hasNewSettings, !hasTicked || !tookNews {
            tookNews = true
            let isNew = hasNews
            // Whatever comes from here on is looked at the next time.
            hasNews = false
            hasNewSettings = false
            let news = isNew ? await feed?.snapshot() : nil
            let new = await drawer.draw(news, settings: settings())
            isOpened = isOpened || !new.entries.isEmpty || new.state != nil || new.refused != nil || new.trouble != nil
            hand(over: new)
            if news?.changedFrom != nil { saveSoon(after: .seconds(2)) }
            return true
        }
        tookNews = false
        guard hasTicked else { return false }
        let afterPause = hasPaused
        hasTicked = false
        hasPaused = false
        if let new = await drawer.step(afterPause: afterPause) { hand(over: new) }
        return true
    }

    private func hand(over new: ChatListDrawer.Drawing) {
        guard !isClosed else { return }
        drawing = new
        if new.hasMoreToShow { clock.start() } else { clock.stop() }
        onDrawing?()
    }

    private func saveSoon(after wait: Duration) {
        if wait == .zero { saving?.cancel(); saving = nil }
        guard saving == nil, let feed, !isClosed else { return }
        saving = Task { [weak self, key, copies, number] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return }
            await copies.write(feed.copy(mostEntries: ChatListCopies.entries, mostBytes: ChatListCopies.bytesOfOne),
                               for: key, by: number)
            self?.saving = nil
        }
    }
}
