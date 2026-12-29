import UIKit

/// The room model stays on the main actor. Its row inputs carry only values and
/// immutable avatar rasters to the worker that resolves and measures the prose.
struct RoomRowInput: Equatable, @unchecked Sendable {
    enum ID: Hashable, Sendable {
        case cover, olderMarker, earlier, day(Date), post(UInt64), signal(UInt64), system(UInt64)
        case sentPost(String), pendingPost(String)
    }

    enum Content: Equatable {
        case cover(title: String, subtitle: String, meeting: Bool, tint: CreatureTint, members: [RoomAuthor])
        case olderMarker
        case earlier(loading: Bool)
        case day(Date, relativeTo: Date)
        case post(Post)
        case quiet(text: String, symbol: String?)
    }

    struct Post: Equatable {
        let author: RoomAuthor
        let body: String
        let project: ProjectInformation?
        let mentions: MentionDisplaySnapshot
        let mine: Bool
        let startsRun: Bool
        let time: Date?
        let unfolded: Bool
        let quote: Quote?
        let verified: [Verified]
        let reactions: [Reaction]
        let notes: [Note]
        var pending: RoomPendingPost? = nil
        var seq: UInt64? = nil
        var offersAgree = false
        /// Whether a Fonso wrote it, whose words can be reported.
        var offersReport = false
        /// The machine ID of the computer the author was on, whose files the post names.
        var authorMachine: String? = nil
    }

    enum Quote: Equatable {
        case held(sequence: UInt64, author: RoomAuthor, excerpt: String)
        case earlier
    }

    struct Verified: Equatable {
        let words: RoomVerifiedWords
        let person: RoomAuthor
        let askID: String?

        init(words: RoomVerifiedWords, person: RoomAuthor, opensAsks: Bool) {
            self.words = words
            self.person = person
            askID = opensAsks ? words.askID : nil
        }
    }

    struct Reaction: Equatable {
        let names: String
        /// The whole sentence VoiceOver reads, such as "ALE agreed".
        let spoken: String
        let symbol: String
    }

    struct Note: Equatable {
        let author: RoomAuthor
        let text: String
    }

    let id: ID
    let content: Content
}

@MainActor
struct RoomRowSource {
    let model: RoomsViewModel
    let roomID: String
    let opensAsks: Bool

    func referenceProject(author: EventAuthor?, isPerson: Bool) -> ProjectInformation? {
        guard !isPerson, let author, author.kind == "member" else { return nil }
        return model.creatures.entry(harness: author.harness, session: author.sessionId)?.projectInformation
    }

    func rows(window: RoomRenderWindow, unfolded: Set<UInt64>, unfoldedSends: Set<RoomRowInput.ID> = []) -> [RoomRowInput] {
        let events = model.events
        let drawn = Array(window.drawn(from: events))
        let heldPosts = Set(events.lazy.filter { $0.beat == .post }.map(\.seq))
        let items = RoomTranscriptLayout.items(drawn, isSelf: model.isSelf, heldPosts: heldPosts)
        let reactions = RoomTranscriptLayout.reactions(events)
        let bySeq = Dictionary(events.map { ($0.seq, $0) }, uniquingKeysWith: { first, _ in first })
        let mentions = model.displayedMentions
        let offersAgree = model.showsAgreeSignal && model.signalAvailability.isPermitted
        let today = Calendar.current.startOfDay(for: Date())
        var rows = events.isEmpty ? [] : [cover()]
        if !events.isEmpty, window.hidesOlderEvents(in: events) {
            rows.append(.init(id: .olderMarker, content: .olderMarker))
        } else if !events.isEmpty, !model.reachedStart {
            rows.append(.init(id: .earlier, content: .earlier(loading: model.isLoadingEarlier)))
        }
        var lastPost: UInt64?
        for item in items {
            switch item {
            case .day(let day):
                rows.append(.init(id: .day(day), content: .day(day, relativeTo: today)))
            case .signal(let seq):
                guard let event = bySeq[seq] else { continue }
                let kind = event.body?.kind ?? "ACK"
                let author = model.author(event.author, label: event.authorLabel)
                var line = RoomWording.reaction(kind, by: author.name, byReader: author.isCalledYou)
                if let note = event.body?.note, !note.isEmpty { line += ": \(note)" }
                rows.append(.init(id: .signal(seq), content: .quiet(text: line, symbol: RoomWording.reactionSymbol(kind))))
            case .system(let line):
                rows.append(.init(id: .system(line.seqs[0]), content: .quiet(text: model.systemLine(line), symbol: nil)))
            case .posts(let group):
                let first = bySeq[group.seqs[0]]
                let author = model.author(first?.author, label: first?.authorLabel)
                for (index, seq) in group.seqs.enumerated() {
                    guard let post = bySeq[seq] else { continue }
                    let time = group.mine ? (index == group.seqs.count - 1 ? post.createdAtDate : nil)
                        : (index == 0 ? first?.createdAtDate : nil)
                    let body = RoomTranscriptLayout.bodyText(post.body?.text ?? "", authorNames: model.names(of: post.author))
                    let person = model.verifiedWordsAuthor
                    let words = (post.body?.verifiedWords ?? []).map { words in
                         RoomRowInput.Verified(words: words, person: person, opensAsks: opensAsks)
                    }
                    let signals = reactionRows(reactions[seq] ?? [])
                    let id = Self.postID(post, mine: group.mine)
                    let postRow = RoomRowInput.Post(author: author, body: body,
                        project: referenceProject(author: post.author, isPerson: group.mine),
                        mentions: body.contains("@") ? mentions : .init(), mine: group.mine,
                        startsRun: index == 0, time: time,
                        unfolded: unfolded.contains(seq) || unfoldedSends.contains(id),
                        quote: quote(post.body?.replyToSeq, after: lastPost, in: bySeq),
                         verified: words, reactions: signals.chips, notes: signals.notes, seq: seq, offersAgree: offersAgree,
                        offersReport: !group.mine && post.author?.agentId != nil,
                        authorMachine: group.mine ? nil : post.author?.computer?.id)
                    rows.append(.init(id: id, content: .post(postRow)))
                    lastPost = seq
                }
            }
        }
        var used = Set(rows.map(\.id))
        for row in model.pendingPosts {
            let id = row.write.sendId.map(RoomRowInput.ID.sentPost) ?? .pendingPost(row.id)
            guard used.insert(id).inserted else { continue }
            let body = row.write.text ?? ""
            let post = RoomRowInput.Post(author: model.verifiedWordsAuthor, body: body, project: nil,
                mentions: body.contains("@") ? mentions : .init(), mine: true, startsRun: true,
                time: row.write.createdAt.map { Date(timeIntervalSince1970: $0 / 1_000) },
                unfolded: unfoldedSends.contains(id), quote: quote(row.write.replyToSeq, after: lastPost, in: bySeq),
                verified: [], reactions: [], notes: [], pending: row)
            rows.append(.init(id: id, content: .post(post)))
        }
        return rows
    }

    /// The send id keeps the reader's row anchor when the server post takes
    /// the place of the local bubble and gets its transcript sequence number.
    static func postID(_ event: RoomEvent, mine: Bool) -> RoomRowInput.ID {
        if mine, let id = event.body?.sendId { return .sentPost(id) }
        return .post(event.seq)
    }

    private func cover() -> RoomRowInput {
        let room = model.snapshot?.room
        let members = model.memberAuthors
        let meeting = room?.mode == "meeting"
        var parts = [meeting ? String(localized: .Rooms.roomMeeting) : String(localized: .Rooms.roomChannel)]
        if let state = room?.state.lowercased(), state != "active" { parts.append(state) }
        if !members.isEmpty { parts.append(String(localized: .Rooms.memberCount(count: members.count))) }
        return .init(id: .cover, content: .cover(title: room?.title ?? String(localized: .Rooms.roomNameUnknown), subtitle: parts.joined(separator: " · "),
            meeting: meeting, tint: RoomStyle.tint(for: roomID), members: Array(members.prefix(8))))
    }

    private func quote(_ sequence: UInt64?, after lastPost: UInt64?, in events: [UInt64: RoomEvent]) -> RoomRowInput.Quote? {
        guard let sequence, sequence != lastPost else { return nil }
        guard let event = events[sequence], event.beat == .post else { return .earlier }
        let author = model.author(event.author, label: event.authorLabel)
        let excerpt = RoomTranscriptLayout.excerpt(event.body?.text ?? "", authorNames: model.names(of: event.author))
        return .held(sequence: sequence, author: author, excerpt: excerpt)
    }

    private func reactionRows(_ events: [RoomEvent]) -> (chips: [RoomRowInput.Reaction], notes: [RoomRowInput.Note]) {
        var kinds: [String] = []
        var authors: [String: [RoomAuthor]] = [:]
        var notes: [RoomRowInput.Note] = []
        for event in events {
            let kind = event.body?.kind ?? "ACK"
            let author = model.author(event.author, label: event.authorLabel)
            if authors[kind] == nil { kinds.append(kind) }
            authors[kind, default: []].append(author)
            if let note = event.body?.note, !note.isEmpty {
                notes.append(.init(author: author, text: note))
            }
        }
        let chips = kinds.map { kind -> RoomRowInput.Reaction in
            // Every kind listed has at least one author.
            let reacting = authors[kind] ?? []
            let names = RoomWording.names(reacting.map(\.name)) ?? ""
            return RoomRowInput.Reaction(names: names,
                spoken: RoomWording.reaction(kind, by: names, byReader: reacting.allSatisfy { $0.isCalledYou }),
                symbol: RoomWording.reactionSymbol(kind))
        }
        return (chips, notes)
    }
}
