import CryptoKit
import Foundation
import SignedKit

/// The person's own messages in one chat: those that aren't in the chat's list yet, how the others stand there, and what can be done with
/// each. It joins the outbox, the list and what this phone knows of the look of a message.
@MainActor
final class ChatOwnMessages {
    typealias Rules = SendingRules

    /// What the list says of the person's messages, and whether the computer has said it since the chat was opened.
    struct Listed {
        /// Nil when they are the same as before.
        var entries: [ChatListEntry]?
        var end: ChatListFollower.End?
        var givesBack = false
        var retryModel: Rules.RetryModel?
        var isSure = false
        /// Another number each time the watch of the list was opened anew.
        var opening = 0
    }

    let outbox: OutboxDriver
    private let store: SentMessageStore
    let chat: Rules.Address
    let fonso: String?

    /// The messages that the outbox has for this chat, and those on their way into it, in the order in which they were written.
    private(set) var messages: [SentMessage] = []
    /// How the messages look that this phone has sent.
    private var looks: [String: SentMessage] = [:]
    private var kept: [String: Rules.Message] = [:]
    private var tapped: [SentMessage] = []
    private var view: Rules.ChatView?
    private var listed = Listed()
    private var persons: [ChatListEntry] = []
    private var limits: Rules.Limits?
    private var told: (entries: [String: Rules.ChatEntry], end: Rules.ListEnd?, givesBack: Bool, opening: Int)?
    /// The connection that the rules knew of when they got the list.
    private var toldOver: UInt64?
    /// The connection over which the computer has opened its list last, and whether it lets this phone have a refused message sent again.
    private var openedOver: (connection: UInt64, sendsAgain: Bool)?
    private var findingConnection: (opening: Int, work: Task<Void, Never>)?
    /// With this model the computer sends a refused message again. The rules know it, and forget it when the connection is another one.
    private var offer: Rules.RetryModel?
    private var listener: UUID?
    private var isOpen = false
    /// The ids of messages that are being sent again, the old ones and the new ones.
    private var sentAgain: Set<String> = []
    /// Reads how the messages look.
    private(set) var reading: Task<Void, Never>?
    /// The messages of other devices that the person has deleted, and what was said about it.
    private var deleted: [String: Rules.Stays?] = [:]

    var onChange: () -> Void = {}
    var onProgress: (_ id: String) -> Void = { _ in }
    /// A message goes on under another id.
    var onRename: (_ from: String, _ to: String) -> Void = { _, _ in }
    /// A computer has refused the files of a message, so it takes others or fewer than this phone thinks.
    var onFilesRefused: () -> Void = {}
    /// Why a message stays as it is that the person wanted to take back, to change or to send again. It's shown for a moment only.
    var onNote: (Note) -> Void = { _ in }

    enum Note: Equatable {
        case stays(Rules.Stays)
        /// The computer doesn't have all of the message any more.
        case isIncomplete
        /// The computer can't send it again at the moment.
        case notNow
    }

    init(outbox: OutboxDriver, store: SentMessageStore, chat: Rules.Address, fonso: String?) {
        self.outbox = outbox
        self.store = store
        self.chat = chat
        self.fonso = fonso
    }

    isolated deinit { close() }

    private var line: Rules.Line { fonso.map { .fonso(fonso: $0) } ?? .chat(chat: chat) }
    private var to: Rules.To { fonso.map { .fonso(fonso: $0, mode: .steer) } ?? .chat(chat: chat, mode: .steer) }

    // MARK: Following

    func open() {
        guard !isOpen else { return }
        isOpen = true
        outbox.open(chat)
        listener = outbox.observe { [weak self] in self?.hear($0) }
        refresh()
        reading = Task { [weak self, store, session = chat.session] in
            let known = await store.messages(forSession: session)
            guard let self, !known.isEmpty else { return }
            looks.merge(known.map { ($0.id, $0) }) { now, _ in now }
            refresh()
        }
        // The app starts the outbox by itself. A chat that opens before that has its messages a moment later.
        Task { [outbox] in await outbox.start() }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        if let listener { outbox.stopObserving(listener) }
        findingConnection?.work.cancel()
        offer = nil
        outbox.tell(.retryOffer(chat: chat, model: nil))
        outbox.close(chat)
    }

    private func hear(_ news: OutboxDriver.News) {
        if news.isStart {
            told = nil
            if let limits { outbox.tell(.takes(chat: chat, limits: limits)) }
        }
        if news.isStart || news.computers.contains(chat.computer) {
            let before = offer
            // For the rules a new connection makes the list and the offer old, also when they heard of them a moment before it.
            (offer, toldOver) = (nil, nil)
            tellConnection()
            if offer != before { onChange() }
        }
        for id in news.progress where kept[id] != nil { onProgress(id) }
        // A message of another chat changes too seldom to tell it apart here.
        if news.isStart || !news.messages.isEmpty || news.chats.contains(chat) { refresh() }
    }

    /// The chat's list has something new.
    func list(_ now: Listed) {
        listed = now
        if let entries = now.entries { persons = entries.filter { $0.kind == .person } }
        tellList()
        findConnection()
        let before = offer
        tellConnection()
        if offer != before { onChange() }
        refreshView()
    }

    /// What the computer says with its list counts for the connection over which it says it. The list often comes a moment before the
    /// rules hear of a new connection, and then they take it for an old one.
    private func findConnection() {
        guard listed.isSure, findingConnection?.opening != listed.opening else { return }
        findingConnection?.work.cancel()
        openedOver = nil
        findingConnection = (listed.opening, Task { [weak self, outbox, chat] in
            let connection = await outbox.connectionNow(with: chat.computer)
            let sendsAgain = await outbox.computer(chat.computer, offers: .sessionRetryUnsent)
            guard let self, !Task.isCancelled else { return }
            openedOver = connection.map { ($0, sendsAgain) }
            let before = offer
            tellConnection()
            if offer != before { onChange() }
        })
    }

    private func tellConnection() {
        guard isOpen else { return }
        let known = outbox.connection(with: chat.computer), isCurrent = known != nil && openedOver?.connection == known
        if isCurrent, toldOver != known {
            told = nil
            tellList()
        }
        let now = isCurrent && listed.isSure && openedOver?.sendsAgain == true ? listed.retryModel : nil
        guard now != offer else { return }
        offer = now
        outbox.tell(.retryOffer(chat: chat, model: now))
    }

    /// What the computer takes with a message of this chat.
    func takes(_ limits: Rules.Limits) {
        guard limits != self.limits else { return }
        self.limits = limits
        outbox.tell(.takes(chat: chat, limits: limits))
    }

    private func tellList() {
        guard isOpen, listed.isSure else { return }
        if told?.opening != listed.opening { outbox.tell(.watchOpened(chat: chat)) }
        let wanted = outbox.wantedIDs(in: chat).union(deleted.keys).union(sentAgain)
        // The rules go by the reasons that the list gives when a refused one is to be sent again.
        let entries = Dictionary(persons.lazy.filter { wanted.contains($0.name) || $0.state == .refused }.map {
            ($0.name, Rules.ChatEntry(state: $0.state.rawValue, content: $0.unplaced ?? [:]))
        }, uniquingKeysWith: { $1 })
        let end = listed.end.map { Rules.ListEnd(log: $0.log, asOf: $0.asOf) }
        let now = (entries, end, listed.givesBack, listed.opening)
        guard told.map({ $0 != now }) ?? true else { return }
        told = now
        toldOver = outbox.connection(with: chat.computer)
        outbox.tell(.chatList(chat: chat, end: end, givesBack: listed.givesBack, entries: entries))
    }

    private func refresh() {
        let before = kept
        kept = [:]
        var messages: [SentMessage] = []
        for message in outbox.messages(line) {
            kept[message.id] = message
            var shown = look(of: message)
            shown.standing = .init(trouble: message.trouble(), progress: progress(of: message))
            messages.append(shown)
        }
        tapped.removeAll { kept[$0.id] != nil }
        self.messages = messages + tapped
        tellList()
        refreshView(tells: false)
        onChange()
        if kept.values.contains(where: { $0.itsFilesWereRefused && before[$0.id]?.itsFilesWereRefused == false }) { onFilesRefused() }
    }

    private func refreshView(tells: Bool = true) {
        guard isOpen, let now = outbox.chat(chat, isSure: listed.isSure) else { return }
        for renamed in now.renamed {
            if let look = looks.removeValue(forKey: renamed.from) { looks[renamed.to] = look.renamed(renamed.to) }
            onRename(renamed.from, renamed.to)
        }
        for wish in now.deletes.wanted {
            if let stays = wish.stays, deleted[wish.id] == .some(nil) { onNote(.stays(stays)) }
            deleted[wish.id] = .some(wish.stays)
        }
        let changed = view != now
        view = now
        sentAgain = Set(now.retrying.flatMap { [$0.previous, $0.new] })
        for again in now.retrying where looks[again.new] == nil { looks[again.new] = looks[again.previous]?.renamed(again.new) }
        if changed, tells { onChange() }
    }

    /// The outbox has the words, and what this phone knew of the look when the message was written.
    private func look(of message: Rules.Message) -> SentMessage {
        if let known = looks[message.id] { return known }
        var look = SentMessage(id: message.id, photosID: message.firstID, text: message.text,
                               sentAt: Date(timeIntervalSince1970: Double(message.written) / 1000))
        if let about = outbox.about(message.id).flatMap({ try? JSONDecoder().decode(SentLook.self, from: $0) }) {
            look.attachments = about.attachments
            look.fromRecording = about.fromRecording
        }
        looks[message.id] = look
        return look
    }

    private func progress(of message: Rules.Message) -> [Int: AttachmentUploadProgress] {
        // The rules bring one file after the other and count the photos of an album among them.
        guard !message.files.isEmpty, let progress = outbox.progress(of: message.id) else { return [:] }
        let files = looks[message.id]?.attachments ?? []
        return Dictionary(uniqueKeysWithValues: message.files.indices.map { index in
            let part = index + 1 < progress.number ? 1 : index + 1 == progress.number ? Double(progress.percent) / 100 : 0
            // The size stands in the look as it is in the text form of a file, a third larger.
            return (index, .init(fraction: part, bytes: files.indices.contains(index) ? files[index].encodedByteCount / 4 * 3 : 0))
        })
    }

    func progress(of id: String) -> [Int: AttachmentUploadProgress] { kept[id].map(progress(of:)) ?? [:] }

    // MARK: What is drawn

    /// How the messages looked that this phone has sent, also those that are in the chat by now.
    var knownLooks: [SentMessage] { Array(looks.values) }

    /// How a message of the chat's list looked when it was sent from this phone.
    func look(of id: String) -> SentMessage? { looks[id] }

    /// Rows of the list that nobody wants to see any more, such as a refused message that was sent again.
    var hidden: Set<String> { Set(view?.hidden ?? []) }

    /// Messages of this phone that already stand in the list under the id with which they were sent again.
    var isListedAnew: Set<String> { Set(view?.retrying.lazy.filter { $0.shownUnder != nil }.map(\.previous) ?? []) }

    /// A message of another device that is being sent again.
    func isSentAgain(_ id: String) -> Bool { kept[id] == nil && view?.retrying.contains { $0.previous == id } == true }

    /// Whether the program that a message's chat needs is there and doesn't start, rather than missing.
    func isProgramBroken(for id: String) -> Bool {
        if case .stopped(why: .noProgram(_, isBroken: true), _, _)? = kept[id]?.state { true } else { false }
    }

    /// What a message says that its computer has, and its Fonso doesn't have yet or won't get.
    func trouble(of entry: ChatListEntry) -> MessageTrouble? {
        if let message = kept[entry.name] { return message.trouble() }
        guard let content = entry.unplaced else { return nil }
        let says = outbox.says(ofEntry: entry.state.rawValue, content: content, in: chat, to: to)
        guard var trouble = says.flatMap({ MessageTrouble($0, isStopped: entry.state != .waiting) }) else { return nil }
        trouble.mayHaveArrived = entry.state == .unknown
        trouble.buttons = buttons(forOther: entry)
        return trouble
    }

    /// What the person can do with a message now, also while its row says nothing yet.
    func buttons(of id: String) -> [MessageTrouble.Button] {
        if let message = kept[id] {
            let words = CauseText()
            return message.says.buttons.map { .init(command: $0.command, title: words.string($0.label)) }
        }
        return persons.last { $0.name == id && $0.unplaced != nil }.map(buttons(forOther:)) ?? []
    }

    /// The computer sends all of it again, also what this phone doesn't have.
    private func canSendAgain(_ entry: ChatListEntry) -> Bool {
        guard entry.state == .refused, offer != nil, let content = entry.unplaced else { return false }
        let hasSomething = !entry.message.files.isEmpty || !entry.message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasSomething && outbox.canSendAgain(entry.state.rawValue, content: content)
    }

    func isTakenBack(_ id: String) -> Bool { kept[id]?.takingBack != nil || deleted[id] == .some(nil) }

    /// A message of another device that was refused can go from here, too, when its words are all there is of it.
    private func buttons(forOther entry: ChatListEntry) -> [MessageTrouble.Button] {
        guard !sentAgain.contains(entry.name) else { return [] }
        var buttons: [MessageTrouble.Button] = []
        if canSendAgain(entry) { buttons.append(.init(command: .sendAgain, title: String(localized: .Projects.offerSendAgain))) }
        // Its files are only on the computer, so an edited one would go without them.
        if entry.state == .refused, entry.message.files.isEmpty, !entry.message.text.isEmpty, !entry.isCut {
            buttons.append(.init(command: .edit, title: String(localized: .Projects.chatEdit)))
        }
        if view?.deletes.isOffered == true, deleted[entry.name] == nil {
            buttons.append(.init(command: .delete, title: String(localized: .Projects.chatDelete)))
        }
        return buttons
    }

    // MARK: What the person does

    /// Draws a message in the moment of the tap, before anything of it is stored.
    func show(_ message: SentMessage) {
        tapped.append(message)
        looks[message.id] = message
        messages.append(message)
    }

    /// The files of a tapped message have got ready, and it looks a little different.
    func redraw(_ message: SentMessage) {
        guard let index = tapped.firstIndex(where: { $0.id == message.id }) else { return }
        tapped[index] = message
        looks[message.id] = message
        if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index] = message }
        onChange()
    }

    /// Hands a tapped message to the outbox. Without a yes it isn't stored anywhere, and its words belong in the field again.
    func send(_ message: SentMessage, with attachments: [MessageAttachment]) async -> Bool {
        let look = try? JSONEncoder().encode(SentLook(attachments: message.attachments, fromRecording: message.fromRecording))
        let files = await MessageAttachment.toStore(attachments)
        let letter = Rules.Letter(id: message.id, to: to, text: message.text, files: files.map(\.rules),
                                  written: Int64(message.sentAt.timeIntervalSince1970 * 1000))
        let answer = await outbox.send(letter, from: .init(files: files.map(\.new), about: look))
        guard case .done = answer else { return false }
        return true
    }

    func takeAway(_ id: String) {
        tapped.removeAll { $0.id == id }
        messages.removeAll { $0.id == id }
        looks[id] = nil
        onChange()
    }

    func carryOut(_ command: Rules.Command, on id: String) async {
        if kept[id] != nil {
            let answer: Rules.Answer = switch command {
            case .tryNow: await outbox.tryNow(id)
            case .sendAgain: await outbox.sendAgain(id)
            case .agree: await outbox.agree(id)
            case .edit: await outbox.edit(id)
            case .delete: await outbox.delete(id)
            case .send, .takeIn, .other: .notNow
            }
            switch answer {
            case .hasArrived: onNote(.stays(.hasArrived))
            case .notTakenBack, .notStored: onNote(.stays(.stillWaits))
            default: noteRetry(answer, command)
            }
            return
        }
        guard let entry = persons.last(where: { $0.name == id }) else { return }
        switch command {
        case .delete:
            deleted[id] = .some(nil)
            tellList()
            outbox.tell(.deletesOther(chat: chat, id: id))
            onChange()
        case .sendAgain:
            // It may have been offered a moment ago and not be any more.
            guard canSendAgain(entry), !sentAgain.contains(id) else { return }
            noteRetry(await outbox.sendAgain(id, in: chat), command)
        case .edit:
            let letter = Rules.Letter(id: id, to: to, text: entry.message.text, files: [], written: entry.message.createdAtMs ?? 0)
            _ = await outbox.takeOver(letter, in: chat)
        default: break
        }
    }

    private func noteRetry(_ answer: Rules.Answer, _ command: Rules.Command) {
        guard command == .sendAgain else { return }
        switch answer {
        case .retryIncomplete: onNote(.isIncomplete)
        case .notNow, .notStored: onNote(.notNow)
        default: break
        }
    }
}

/// What the outbox keeps for this phone beside a message.
struct SentLook: Codable {
    var attachments: [SentAttachment] = []
    var fromRecording = false
}

private extension SendingRules.Message {
    var itsFilesWereRefused: Bool {
        guard case let .stopped(why: .file(trouble), code, _) = state, code != nil else { return false }
        return switch trouble {
        case .tooMany, .tooLarge, .tooLargeTogether, .notTaken: true
        default: false
        }
    }
}

private extension SentMessage {
    func renamed(_ id: String) -> SentMessage {
        var message = SentMessage(id: id, photosID: photos, text: text, sentAt: sentAt, attachments: attachments, fromRecording: fromRecording)
        message.standing = standing
        return message
    }
}

extension MessageAttachment {
    /// What the rules and the store need to know of files that go with a message.
    static func toStore(_ attachments: [MessageAttachment]) async -> [(rules: SendingRules.File, new: WrittenStore.NewFile)] {
        guard !attachments.isEmpty else { return [] }
        // The digest and the size in pixels need the bytes.
        return await Task.detached(priority: .userInitiated) {
            attachments.map { attachment in
                let id = UUID().uuidString
                let longSide = attachment.isChatPhoto ? PromptImageEncoder.longSide(of: attachment.data) : nil
                let about = WrittenStore.AttachmentAbout(stage: UUID(), requestsPrompt: attachment.requestsPrompt,
                                                         libraryReference: attachment.libraryReference, libraryVideo: attachment.libraryVideo,
                                                         hasThumbnail: false)
                let new = WrittenStore.NewFile(id: id, bytes: attachment.file.map(WrittenStore.Bytes.file) ?? .data(attachment.data),
                                               name: attachment.filename, mime: attachment.mime, size: attachment.byteCount,
                                               sha256: attachment.sha256, longSide: longSide, about: try? JSONEncoder().encode(about))
                return (.init(id: id, storedAs: "", name: new.name, mime: new.mime, size: UInt64(new.size), sha256: new.sha256,
                              longSide: longSide.map(UInt64.init)), new)
            }
        }.value
    }
}
