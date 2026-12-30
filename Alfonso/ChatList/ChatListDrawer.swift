import Foundation

/// Makes the rows of one chat, off the main thread: the entries of the stretch
/// the screen stands in, at a reading pace, folded at the chat's level.
actor ChatListDrawer {
    /// What the rows depend on besides the chat.
    struct Settings: Equatable, Sendable {
        var values: ChatLevelsTable.Values?
        /// The stretches of work the person opened or shut.
        var chosen: [String: Bool] = [:]
        /// How a tool's view words the summary of its calls, by the pin (the
        /// name and version) under which the computer serves the view.
        var summaries: [String: String] = [:]
        var agentName = ""
        var agentID: String?
        var agentNames: [String: String] = [:]
        /// The thought bubble at the message field still shows that the Fonso
        /// thinks, so the working line doesn't say it as well.
        var waitsForFirstWords = false
        /// The name of an entry the screen shows, or nil at the chat's end.
        var standsAt: String?
        /// Somebody watches, so new words come at a reading pace.
        var isWatched = false

        /// Rises with every look the person chooses, so the screen knows the
        /// first rows in it.
        var look = 0

        /// Whether rows made with `other` are the rows made with these.
        fileprivate func foldsLike(_ other: Self) -> Bool {
            values == other.values && chosen == other.chosen && agentName == other.agentName
                && agentID == other.agentID && agentNames == other.agentNames
        }
    }

    /// What the screen draws.
    struct Drawing: Sendable {
        /// Rises with every change of the rows.
        var number = 0
        var rows: [AlfonChatEntry] = []
        /// The rows before this one are the ones of the drawing before.
        var changedFrom = 0
        /// The entries of the stretch, also those whose words are still to come.
        var entries: [ChatListEntry] = []
        /// Rises when one of them came, changed or went. Words that only come
        /// into sight leave it as it is.
        var entriesNumber = 0
        var state: ChatListState?
        /// Something is missing above or below the stretch.
        var missesAbove = false
        var missesBelow = false
        /// Older messages are still on their way, from the computer or into it.
        var awaitsOlder: Bool { missesAbove || state?.takesInHistory == true }
        /// Words or entries wait for their turn.
        var hasMoreToShow = false
        /// The records of the calls that are new or changed since the drawing before.
        var records: [String: ToolCallRecord] = [:]
        /// The notices that came with a call's result, by the call's key.
        var notices: [String: [SessionNotice]] = [:]
        /// Rises when one of the calls in `entries` came, changed or went.
        var calls = 0
        var end: ChatListFollower.End?
        var trouble: ChatListFollower.Trouble?
        var refused: ChatListFollower.Trouble?
        /// How often the computer has said how the chat stands (`ChatListFeed`).
        var openings = 0
        /// The look these rows have (`Settings.look`).
        var look = 0
    }

    typealias Templates = ToolDisplayStore.NoticeTemplates

    private let table: ChatLevelsTable?
    /// Fetches the cards that modules draw for their own notices.
    private let templates: @Sendable ([NoticeRecord]) async -> [String: Templates]
    /// Finds this phone's own copies of photos it sent.
    private let pictures: @Sendable ([AgentTranscriptMessage]) async -> [AgentTranscriptMessage]
    private var list: ChatListFeed.Snapshot?
    /// The entries of the stretch, with their cards and pictures.
    private var prepared: [ChatListEntry] = []
    private var settings = Settings()
    private var pace = ChatListPace(grows: { _ in true })
    private var isPacing = false
    /// The level whose rows the pace knows.
    private var pacedAt: ChatLevelsTable.Values?
    private var fold = ChatListFold()
    private var first = 0
    private var last = Drawing()
    private var records: [String: String] = [:]
    private var starts: [String: String] = [:]
    private var completions: [String: String] = [:]
    private var commands: [String: String] = [:]
    private var arrivals: [AgentTranscriptMessage] = []
    /// The newest call of the open run, running or done, and that run's id.
    private var running: ChatFold.Call?
    private var runOfCall: String?
    /// The notices that a newer one replaced.
    private var replaced: Set<String> = []
    /// The entry the screen stands at, and its place in the chat.
    private var standing: (name: String, place: String)?
    /// How many entries `note` has seen.
    private var noted = 0
    /// The cards by their view, nil for one that couldn't be fetched.
    private var cards: [String: Templates?] = [:]

    init(table: ChatLevelsTable?, templates: @escaping @Sendable ([NoticeRecord]) async -> [String: Templates] = { _ in [:] },
         pictures: @escaping @Sendable ([AgentTranscriptMessage]) async -> [AgentTranscriptMessage] = { $0 }) {
        self.table = table
        self.templates = templates
        self.pictures = pictures
    }

    /// The chat with what is new in it, `news`, and at these settings.
    func draw(_ news: ChatListFeed.Snapshot?, settings new: Settings) async -> Drawing {
        if let news { await fetchCards(for: news) }
        let old = settings
        settings = new
        if let news { list = news }
        guard let list else { return last }
        let stretch = stretch(of: list, at: new.standsAt)
        // The first entry of the stretch that is different, by its place in it.
        // What changed behind the stretch is nothing to it.
        var changed = news?.changedFrom.map { max(0, $0 - stretch.range.lowerBound) }
        if stretch.range.lowerBound != first || !new.foldsLike(old) { changed = 0 }
        if stretch.range.count != prepared.count {
            changed = min(changed ?? .max, stretch.range.count, prepared.count)
        } else if let from = changed, from >= prepared.count {
            changed = nil
        }
        first = stretch.range.lowerBound
        if let changed { await prepare(list.entries[stretch.range], from: changed) }
        var entries = prepared
        if let changed { note(entries, from: changed) }
        leaveOutReplaced(&entries, changed: &changed)
        if changed != nil { last.entriesNumber += 1 }
        if !new.foldsLike(old) { fold = fold.anew() }
        if changed != nil { arrivals = entries.lazy.filter { $0.kind == .arrival }.map(\.message) }
        keepPace(with: entries, at: new, isEnd: !stretch.missesBelow)

        last.entries = entries
        last.state = list.state
        last.missesAbove = stretch.missesAbove
        last.missesBelow = stretch.missesBelow
        last.end = list.end
        last.trouble = list.trouble
        last.refused = list.refused
        last.openings = list.openings
        last.look = new.look
        makeRows(changed: changed)
        return last
    }

    /// Lets go of everything the chat held.
    func forget() {
        list = nil
        (prepared, arrivals, first, noted) = ([], [], 0, 0)
        (records, starts, completions, commands, cards) = ([:], [:], [:], [:], [:])
        (running, standing, replaced) = (nil, nil, [])
        pace.receive([])
        fold = ChatListFold()
        last = Drawing()
    }

    /// The chat with the words that the time since the last step has earned,
    /// or nil when there is nothing new to show. After a pause that time
    /// doesn't count, or its words would come all at once.
    func step(afterPause: Bool = false) -> Drawing? {
        if afterPause { pace.hold() }
        guard pace.step() != .nothing else {
            guard last.hasMoreToShow != pace.isWaiting else { return nil }
            last.hasMoreToShow = pace.isWaiting
            last.records = [:]
            return last
        }
        last.records = [:]
        makeRows(changed: nil)
        return last
    }

    private func keepPace(with entries: [ChatListEntry], at settings: Settings, isEnd: Bool) {
        if let values = settings.values, values != pacedAt {
            pacedAt = values
            pace.setGrows { ChatListRows.grows($0, at: values) }
        }
        pace.receive(entries)
        // What a screen has when it first shows the chat stands at once, and so
        // does what the computer says then.
        let paces = settings.isWatched && isEnd && list?.state != nil
        if paces != isPacing {
            isPacing = paces
            if paces { pace.showAll() } else { pace.stopWatching() }
        }
    }

    private func makeRows(changed: Int?) {
        var input = ChatFoldApplier.Inputs(table: table, values: settings.values)
        input.records = records
        input.searchStarts = starts
        input.completions = completions
        input.commands = commands
        input.wording = ChatCallWording(summaries: settings.summaries, records: records, starts: starts)
        input.chosen = settings.chosen
        input.live = last.state?.worksNow == true && !last.missesBelow
        input.waitsForFirstWords = settings.waitsForFirstWords
        input.agentName = settings.agentName
        input.agentID = settings.agentID
        input.agentNames = settings.agentNames
        input.arrivals = arrivals
        let shown = pace.visible
        keepNewestCall()
        input.running = running
        let made = fold.update(shown, changedFrom: changed, chat: last.missesBelow || pace.isWaiting ? nil : last.state, input: input)
        if made.changedFrom < max(made.rows.count, last.rows.count) || made.rows.count != last.rows.count { last.number += 1 }
        last.rows = made.rows
        last.changedFrom = made.changedFrom
        last.hasMoreToShow = pace.isWaiting
    }

    /// A new run and the end of a run forget the last one's call. A run that only
    /// waits, such as for an account at its limit, goes on with it.
    private func keepNewestCall() {
        guard let state = last.state, state.activity == .busy else {
            (running, runOfCall) = (nil, nil)
            return
        }
        let run = state.lastRun?.runID
        if let run, let runOfCall, run != runOfCall { running = nil }
        runOfCall = run ?? runOfCall
        // The chat names the last call for a phone that wasn't there when it ran.
        if let call = state.running ?? (running == nil ? state.lastCall : nil) { running = call }
    }

    /// Notes what the changed calls are worded from, and what came with their
    /// results.
    private func note(_ entries: [ChatListEntry], from changed: Int) {
        last.records = [:]
        if changed == 0 { (records, starts, completions, commands) = ([:], [:], [:], [:]) }
        if changed == 0 || entries.count < noted || entries.dropFirst(changed).contains(where: { $0.kind == .call || $0.rode != nil }) {
            last.calls += 1
            last.notices = Self.notices(in: entries)
        }
        noted = entries.count
        for entry in entries.dropFirst(changed) {
            guard let record = entry.callRecord, let call = entry.message.toolCalls.first, let key = call.callKey else { continue }
            if records[key] != record.record || starts[key] != record.start || completions[key] != record.completion {
                records[key] = record.record
                starts[key] = record.start
                completions[key] = record.completion
                if let started = ChatToolKinds.startedTask(by: call, record: record.record) { commands[started.task] = started.name }
            }
            last.records[key] = record
        }
    }

    /// The notices that came with a call's result, by the call's key.
    private static func notices(in entries: [ChatListEntry]) -> [String: [SessionNotice]] {
        var byName: [String: [SessionNotice]] = [:]
        for entry in entries {
            if let notice = entry.rode, let call = entry.rodeCall { byName[call, default: []].append(notice) }
        }
        guard !byName.isEmpty else { return [:] }
        var notices: [String: [SessionNotice]] = [:]
        for entry in entries where entry.kind == .call {
            if let key = entry.message.toolCalls.first?.callKey, let own = byName[entry.name] { notices[key] = own }
        }
        return notices
    }

    // MARK: Cards and pictures

    /// Gives the entries from `changed` on what this phone knows of them: the
    /// cards of modules, its own copies of photos it sent, and which files went
    /// into the project folder, whose names stand in the chat's messages. The ones
    /// before have it already.
    private func prepare(_ entries: ArraySlice<ChatListEntry>, from changed: Int) async {
        let kept = min(changed, prepared.count, entries.count)
        prepared.replaceSubrange(kept..., with: entries.dropFirst(kept))
        for index in prepared.indices.dropFirst(kept) { card(&prepared[index]) }
        let own = prepared.indices.dropFirst(kept).filter { prepared[$0].kind == .person }
        guard !own.isEmpty else { return }
        for (index, message) in zip(own, await pictures(own.map { prepared[$0].message })) { prepared[index].message = message }
    }

    /// A row's height has to be right when it comes, so the cards of new
    /// notices are here before their rows are made.
    private func fetchCards(for news: ChatListFeed.Snapshot) async {
        // One that couldn't be fetched is asked for again once the computer
        // has answered anew.
        if news.openings != last.openings { cards = cards.filter { $0.value != nil } }
        guard let from = news.changedFrom else { return }
        let missing = news.entries.dropFirst(from).compactMap { entry -> NoticeRecord? in
            let record = entry.rode?.noticeRecord ?? entry.message.wakeResolution?.notice?.record
            return record.flatMap { cards[$0.view] == nil ? $0 : nil }
        }
        guard !missing.isEmpty else { return }
        let found = await templates(missing)
        for record in missing { cards.updateValue(found[record.view], forKey: record.view) }
    }

    private func card(_ entry: inout ChatListEntry) {
        let ridden = entry.rode?.noticeRecord.map(source)
        entry.rode?.cardSource = ridden
        if let record = entry.message.wakeResolution?.notice?.record {
            entry.message.wakeResolution?.notice = source(record)
        }
    }

    private func source(_ record: NoticeRecord) -> NoticeCardSource {
        NoticeCardSource(record: record, templates: cards[record.view] ?? nil)
    }

    /// A notice can replace an older one of the same thing: only the newest is
    /// drawn.
    private func leaveOutReplaced(_ entries: inout [ChatListEntry], changed: inout Int?) {
        var newest: Set<NoticeRecord.FoldKey> = []
        var out: [Int] = []
        for index in entries.indices.reversed() where entries[index].kind == .arrival {
            let key = (entries[index].rode?.noticeRecord ?? entries[index].message.wakeResolution?.notice?.record)?.foldKey
            if let key, !newest.insert(key).inserted { out.append(index) }
        }
        let names = Set(out.map { entries[$0].id })
        // One that goes now was drawn until now, so the rows change from there.
        if let first = out.last(where: { !replaced.contains(entries[$0].id) }) { changed = min(changed ?? first, first) }
        // One that is back changes them from its place on as well.
        let back = replaced.subtracting(names)
        if !back.isEmpty, let first = entries.firstIndex(where: { back.contains($0.id) }) { changed = min(changed ?? first, first) }
        if let at = changed { changed = at - out.count { $0 < at } }
        replaced = names
        for index in out { entries.remove(at: index) }
    }

    // MARK: Stretches

    private struct Stretch {
        var range: Range<Int>
        var missesAbove: Bool
        var missesBelow: Bool
    }

    /// The entries around `name` with nothing missing between them, or the
    /// last ones. Runs that touch are one stretch: the lower one begins at the
    /// place where the upper one ends. An entry that is gone, or that the level
    /// doesn't have, still says where the screen stands.
    private func stretch(of list: ChatListFeed.Snapshot, at name: String?) -> Stretch {
        var place = name.flatMap { name in list.entries.firstIndex { $0.name == name } }
        if let place { standing = (list.entries[place].name, list.entries[place].place) }
        else if let standing, standing.name == name {
            place = list.entries.firstIndex { !$0.waits && $0.place >= standing.place }
        }
        var found = Stretch(range: 0..<0, missesAbove: false, missesBelow: false)
        var end: String?
        for run in list.runs {
            let start = found.range.upperBound
            if let end, run.from == end {
                found.range = found.range.lowerBound..<start + run.count
            } else {
                if let place, found.range.contains(place) { return found }
                found = Stretch(range: start..<start + run.count, missesAbove: run.from != nil, missesBelow: false)
            }
            found.missesBelow = run.before != nil
            end = run.before
        }
        return found
    }
}
