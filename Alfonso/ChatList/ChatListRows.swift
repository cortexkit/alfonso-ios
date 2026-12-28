import Foundation

/// What the fold is made of, from the chat list: each entry by itself, with
/// no look at the ones beside it.
enum ChatListRows {
    typealias Piece = ChatFoldApplier.Piece

    /// The pieces of entries that stand next to each other. A notice that came
    /// with a call's result belongs to that call. It stands behind the last call
    /// of its step, so with several calls at once that can be another one.
    ///
    /// Before the first entry of a step that was asked of another model than the step before it stands a line that says so. `last` is the
    /// newest entry of a step above these. When the model of one of the two isn't known, nothing is claimed.
    static func pieces(_ entries: [ChatListEntry], after last: ChatListEntry? = nil) -> [Piece] {
        var pieces: [Piece] = [], last = last
        for (index, entry) in entries.enumerated() {
            if entry.isOfAStep {
                if last?.step != entry.step, let was = last?.askedModel, let now = entry.askedModel, ownName(was) != ownName(now) {
                    let id = entry.id + ":model"
                    pieces.append(Piece(item: .message(id: id, kind: .other, source: nobody), entry: .modelNow(id: id, model: now)))
                }
                last = entry
            }
            if let notice = entry.rode, let id = entry.rodeCall.map({ ChatListEntry.id(of: .call, name: $0) }),
               let at = pieces.lastIndex(where: { $0.item.id == id }),
               let call = pieces[at].item.taking(.init(id: entry.id, source: notice)) {
                pieces[at] = Piece(item: call, entry: pieces[at].entry)
            } else {
                pieces += Self.pieces(entry)
            }
            guard index + 1 == entries.count || entries[index + 1].step != entry.step else { continue }
            pieces += stepNote(under: entry)
        }
        return pieces
    }

    /// A model's id without its provider. The same model from another provider has the same name, and "Now" would repeat it.
    private static func ownName(_ model: String) -> Substring { model.split(separator: "/").last ?? model[...] }

    /// What a step says of itself (an error, the model that stood in, that it
    /// never finished) comes with each of its entries and shows once, below
    /// the last one: under the reply's words, or in a row of its own.
    private static func stepNote(under last: ChatListEntry) -> [Piece] {
        // One that is still under way has nothing to say of its end yet.
        guard last.state != .writing, last.state != .running,
              last.message.hasStepNote, !(last.isFinal && !last.words.isEmpty) else { return [] }
        let id = last.id + ":step"
        var note = last.message.onlyStepNote
        note.orderedReplyRowID = id
        return [Piece(item: .message(id: id, kind: .other, source: note), entry: .turn(note))]
    }

    /// The source of a line that the app itself puts between the entries.
    private static let nobody = AgentTranscriptMessage(ordinal: 0, role: "local", messageID: nil, text: "", blockSummaries: [])

    /// The line that says how the last run ended, or what it waits for.
    static func outcome(_ run: TranscriptLastRun) -> Piece {
        // Both lines can stand in a chat at once.
        let id = run == .stoppedPart ? "stopped-part" : "outcome"
        return Piece(item: .message(id: id, kind: .other, source: nobody), entry: .runOutcome(run))
    }

    static func pieces(_ entry: ChatListEntry) -> [Piece] {
        let message = entry.isFinal ? entry.message : entry.message.withoutStepNote
        let row = AlfonChatEntry.turn(message)
        func stands(_ kind: ChatFold.MessageKind, _ row: AlfonChatEntry) -> [Piece] {
            [Piece(item: .message(id: entry.id, kind: kind, source: message), entry: row)]
        }
        switch entry.kind {
        case .person:
            return stands(entry.state == .waiting ? .queuedUser : .user, row)
        case .say:
            guard let words = message.spokenMessages.first,
                  !words.text.isEmpty || !words.media.isEmpty else { return [] }
            return stands(.said, .message(message, words))
        case .passage where entry.isFinal:
            return message.text.isEmpty ? [] : stands(.said, row)
        case .passage:
            guard !message.text.isEmpty else { return [] }
            return [Piece(item: .commentary(id: entry.id, text: message.text), entry: row)]
        case .thinking:
            guard let text = message.reasoning.first?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
            else { return [] }
            return [Piece(item: .reasoning(id: entry.id, text: text, part: part(of: message)))]
        case .call:
            return call(entry)
        case .arrival, .askAnswer:
            return arrival(entry)
        case .chat, .instructions, .closing:
            return []
        case .empty:
            // Only what its step says of itself has a row.
            return []
        case .handOff, .voiceCall, .file, .unreadable, .other:
            return stands(.other, row)
        }
    }

    /// Whether an entry's words are drawn whole in a row of their own, so
    /// that they can come word by word.
    static func grows(_ entry: ChatListEntry, at values: ChatLevelsTable.Values) -> Bool {
        func isWhole(_ kind: ChatToolKinds.NonTool) -> Bool {
            values.kinds[kind.rawValue].map { $0.show && !$0.short } == true
        }
        return switch entry.kind {
        case .say: true
        case .passage: entry.isFinal || isWhole(.commentary)
        case .thinking: isWhole(.thinking)
        default: false
        }
    }

    /// A row whose words are still coming. It looks as it will when they are
    /// all there, and keeps what it has laid out from one word to the next.
    static func growing(_ row: AlfonChatEntry) -> AlfonChatEntry {
        switch row {
        case .turn(let words):
            return .display(row.id, TranscriptInFlightDisplay(
                text: words.text, messageID: row.id, richUi: words.richUi,
                bubbled: words.drawsReplyBubble, checksLinks: !words.drawsReplyBubble))
        case .fold(var line) where line.style == .reasoning:
            line.growing = true
            return .fold(line)
        default:
            return row
        }
    }

    private static func call(_ entry: ChatListEntry) -> [Piece] {
        let message = entry.message
        guard let call = message.toolCalls.first else { return [] }
        if !call.isError, let question = TranscriptAskQuestion(call) {
            return [Piece(item: .message(id: entry.id, kind: .ask, source: message), entry: .ask(message, call, question))]
        }
        let item = ChatFold.Call(id: entry.id, source: call, messageID: message.messageID)
        return [Piece(item: call.name == "peer_send" ? .sent(item) : .call(item))]
    }

    /// What someone else sent, and below it the person's answers to asks that
    /// came with it.
    private static func arrival(_ entry: ChatListEntry) -> [Piece] {
        var message = entry.message
        if message.hasOnlyHostParts {
            // Its host stopped the Fonso or had it go on. The app says so in
            // its own words, at every level.
            message.$text = .ordered([])
            message.userParts = nil
            guard !message.hostNotes.isEmpty else { return [] }
            return [Piece(item: .message(id: entry.id, kind: .other, source: message), entry: .turn(message))]
        }
        var pieces = [Piece(item: .arrivals(id: entry.id, items: [.init(message: message)]))]
        if var answers = message.showingOnlyWakeAskAnswers {
            let id = entry.id + ":answers"
            answers.orderedReplyRowID = id
            pieces.append(Piece(item: .message(id: id, kind: .askReply, source: answers), entry: .turn(answers)))
        }
        return pieces
    }

    /// The stored part of a thought, by which Magic Context (the module that keeps
    /// chats small) names its size and whether it was dropped.
    private static func part(of message: AgentTranscriptMessage) -> ChatFold.PartRef? {
        guard let id = message.messageID, let key = message.reasoningPartKeys.first, !key.isEmpty else { return nil }
        return .init(messageID: id, partKey: key)
    }
}

private extension ChatFold.Item {
    /// A call with one more notice, or nil when this is no call.
    func taking(_ notice: ChatFold.Notice) -> Self? {
        switch self {
        case .call(var call):
            call.notices.append(notice)
            return .call(call)
        case .sent(var call):
            call.notices.append(notice)
            return .sent(call)
        default:
            return nil
        }
    }
}
