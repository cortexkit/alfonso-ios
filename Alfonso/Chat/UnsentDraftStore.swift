import Foundation
import UIKit

/// Keeps what is written in a chat or a room but not sent yet, so the words,
/// photos and files are in the field again after iOS closes the app.
///
/// A draft is read on the main thread when its chat or room opens, before the
/// person can type. Writes go to the store's queue after typing pauses.
@MainActor
final class UnsentDraftStore {
    struct Key: Hashable, Codable, Sendable {
        enum Place: String, Codable, Sendable { case chat, room }

        /// The computer's public key (`PairedComputer.id`), never its name.
        let computer: String
        let place: Place
        /// The chat's session id, or the room's id.
        let id: String
    }

    static var shared: UnsentDraftStore { AppStores.current.unsentDrafts }

    /// Bounds the JSON records read from builds that stored each draft in a file.
    nonisolated static let largestFile = 1_048_576

    private struct State {
        var text = ""
        var attachments: [StagedComposerAttachment] = []
        /// Whether a saved photo or file couldn't be brought back and the
        /// person hasn't been told yet.
        var lostAttachments = false
        /// Messages that left the field and that aren't stored yet, oldest first.
        var sending: [(id: String, text: String, attachments: [StagedComposerAttachment])] = []
        /// The Fonso whose chat this is, when known.
        var agent: String?

        var savedText: String {
            (sending.map(\.text) + [text]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        /// Only prepared ones: before that there is no file to keep.
        var savedAttachments: [StagedComposerAttachment] {
            (sending.flatMap(\.attachments) + attachments).filter { $0.preparedAttachment != nil }
        }

        var isEmpty: Bool { savedText.isEmpty && savedAttachments.isEmpty }

        func change(for key: Key) -> WrittenStore.DraftChange {
            .init(key: key, agent: agent, text: savedText, attachments: savedAttachments)
        }

        /// The older words come first, and an empty line between.
        mutating func takeBack(_ words: ComesBack) {
            text = [words.text, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            attachments = UnsentDraftStore.withoutPixels(words.files) + attachments
            lostAttachments = lostAttachments || words.hasLostFiles
        }
    }

    /// What a message that didn't go has to give back.
    struct ComesBack: Sendable {
        var text: String
        var files: [StagedComposerAttachment] = []
        /// Some of its files are gone from this phone, which the person hears once.
        var hasLostFiles = false
    }

    /// A field that is open. It gets what comes back into its draft itself, because the person may be writing in it.
    private struct Field {
        weak var owner: AnyObject?
        let takesBack: (ComesBack) -> Void
    }

    private let storage: WrittenStore
    private let holdsBackgroundTime: Bool
    private let pairedComputers: (@MainActor () -> Set<String>?)?
    private let pause: Duration
    private var states: [Key: State] = [:]
    private var fields: [Key: Field] = [:]
    /// Words came back into a draft whose field isn't open.
    var draftChanged: ((Key) -> Void)?
    private var unsaved: Set<Key> = []
    /// Drafts the last write couldn't save. They go with the next write.
    private var failed: Set<Key> = []
    private var typingPause: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    /// Finishes what the app was closed in the middle of the last time.
    private var launchCleanup: Task<Void, Never>?
    /// While a message and its draft are being stored together, no draft is stored alone.
    private var pauses = 0
    /// While drafts are being deleted, none is read back from disk.
    private var deletions = 0
    private let notifications: NotificationCenter
    private var observers: [any NSObjectProtocol] = []

    /// `pairedComputers` names the computers whose drafts may be saved, and
    /// answers nil when that isn't known. Without it every draft is saved.
    /// `beforeDiskChange` lets a test end the app's work at any step.
    convenience init(directory: URL, legacy: URL? = nil, holdsBackgroundTime: Bool = false,
         pairedComputers: (@MainActor () -> Set<String>?)? = nil,
         pause: Duration = .milliseconds(500), notifications: NotificationCenter = .default,
         beforeDiskChange: @escaping @Sendable () throws -> Void = {}) {
        let storage = WrittenStore(directory: directory, legacy: legacy,
                                   protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable) { _ in try beforeDiskChange() }
        self.init(storage: storage, holdsBackgroundTime: holdsBackgroundTime, pairedComputers: pairedComputers,
                  pause: pause, notifications: notifications)
    }

    init(storage: WrittenStore, holdsBackgroundTime: Bool = false,
         pairedComputers: (@MainActor () -> Set<String>?)? = nil,
         pause: Duration = .milliseconds(500), notifications: NotificationCenter = .default) {
        self.storage = storage
        self.holdsBackgroundTime = holdsBackgroundTime
        self.pairedComputers = pairedComputers
        self.pause = pause
        self.notifications = notifications
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self, storage] _ in
                MainActor.assumeIsolated {
                    self?.write(holdingTime: true)
                    Task { [pending = self?.writer] in
                        await pending?.value
                        await storage.checkpoint()
                    }
                }
            })
        }
        observers.append(notifications.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.unlocked() }
        })
        observers.append(notifications.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                                   object: nil, queue: .main) { _ in
            storage.protectedDataChanged(available: false)
        })
        cleanUpAtLaunch()
    }

    private func cleanUpAtLaunch() {
        let paired = pairedComputers?()
        launchCleanup = Task { [storage] in
            await DraftFileSweep.emptyOnce(in: storage.directory)?.value
            if let paired { _ = await storage.keepDrafts(on: paired) }
            else { _ = await storage.prepare() }
        }
    }

    private func unlocked() {
        storage.protectedDataChanged(available: true)
        guard deletions == 0 else { return }
        cleanUpAtLaunch()
        write(holdingTime: false)
    }

    isolated deinit {
        for observer in observers { notifications.removeObserver(observer) }
    }

    // MARK: What the field holds

    /// What belongs in the field: never the words of a message being sent.
    func text(for key: Key) -> String { state(for: key).text }

    /// The photos and files staged beside those words, in their order.
    func attachments(for key: Key) -> [StagedComposerAttachment] { state(for: key).attachments }

    func setText(_ text: String, for key: Key) {
        setDraft(text, attachments: state(for: key).attachments, for: key)
    }

    func setDraft(_ text: String, attachments: [StagedComposerAttachment], for key: Key) {
        guard deletions == 0 else { return }
        var state = state(for: key)
        let changesText = state.text != text
        let changesFiles = !Self.sameFiles(state.attachments, attachments)
        guard changesText || changesFiles else { return }
        state.text = text
        if changesFiles { state.attachments = Self.withoutPixels(attachments) }
        states[key] = state
        // Deleted and sent words must not come back, so an emptied field
        // doesn't wait for a pause. Nor does an attached or removed file.
        changed([key], atOnce: changesFiles || text.isEmpty)
    }

    /// Whether a saved photo or file of this draft was missing or damaged.
    func hasLostAttachments(for key: Key) -> Bool { state(for: key).lostAttachments }

    /// The person has been told. Saves the draft without the lost files, so
    /// the next launch doesn't miss them again.
    func forgetLostAttachments(for key: Key) {
        guard states[key]?.lostAttachments == true else { return }
        states[key]?.lostAttachments = false
        changed([key], atOnce: true)
    }

    /// Whether two lists would be saved as the same files. An edited photo
    /// keeps its place in the field but is another prepared attachment.
    private static func sameFiles(_ one: [StagedComposerAttachment], _ other: [StagedComposerAttachment]) -> Bool {
        one.elementsEqual(other) {
            $0.id == $1.id && $0.preparedAttachment == $1.preparedAttachment && $0.hasThumbnail == $1.hasThumbnail
        }
    }

    /// The full-size source and the decoded picture are for the running
    /// screen, and holding them here would keep their memory in use.
    private nonisolated static func withoutPixels(_ attachments: [StagedComposerAttachment]) -> [StagedComposerAttachment] {
        attachments.map {
            var kept = $0
            kept.sourceImageData = nil
            kept.displayImage = nil
            return kept
        }
    }

    // MARK: Messages being sent

    /// Keeps a message's words and files from the tap on Send until the message
    /// is stored. If the app closes before that, they are the start of the
    /// draft at the next launch.
    func holdSending(_ text: String, id: String, attachments: [StagedComposerAttachment] = [], for key: Key) {
        guard deletions == 0, !text.isEmpty || !attachments.isEmpty else { return }
        var state = state(for: key)
        state.sending.append((id, text, Self.withoutPixels(attachments)))
        states[key] = state
        changed([key], atOnce: true)
    }

    /// Adds the photos of held messages that got ready after the tap on Send.
    /// A message that is no longer held takes none.
    func updateSending(_ attachments: [StagedComposerAttachment]) {
        for (key, state) in states {
            for (index, message) in state.sending.enumerated() {
                let updated = message.attachments.map { held in attachments.first { $0.id == held.id } ?? held }
                guard !Self.sameFiles(updated, message.attachments) else { continue }
                states[key]?.sending[index].attachments = Self.withoutPixels(updated)
                changed([key], atOnce: true)
            }
        }
    }

    /// The message is stored, or it is in the field again. `isWritten`: the
    /// draft without it is on the disk already (``draft(for:without:with:)``).
    func finishSending(_ id: String, isWritten: Bool = false) {
        for (key, state) in states where state.sending.contains(where: { $0.id == id }) {
            states[key]?.sending.removeAll { $0.id == id }
            if !isWritten { changed([key], atOnce: true) }
        }
    }

    // MARK: Messages and their drafts in one write

    /// The draft that a message is being sent from. The Fonso can have got a
    /// new chat since the tap on Send, and its draft goes there with it.
    func place(ofSending id: String) -> Key? {
        states.first { $0.value.sending.contains { $0.id == id } }?.key
    }

    /// What a draft is once these messages have left it and these words have
    /// come back into it. It's written together with the messages, so that the
    /// words are never in both places and never in none. After that follow
    /// ``finishSending(_:isWritten:)`` and ``takeBack(_:for:)``.
    func draft(for key: Key, without sent: Set<String>, with returned: [ComesBack]) -> WrittenStore.DraftChange {
        var state = state(for: key)
        state.sending.removeAll { sent.contains($0.id) }
        for words in returned { state.takeBack(words) }
        return state.change(for: key)
    }

    /// Stores no draft while `body` runs, and waits for one that is just being
    /// stored. What is written into the fields meanwhile is stored afterwards.
    ///
    /// A draft that was made before a message left it, and is stored after it,
    /// would have its words once more. The person would find a message in the
    /// field that has gone.
    func withoutWrites<Value>(_ body: () async -> Value) async -> Value {
        pauses += 1
        await settled()
        let value = await body()
        pauses -= 1
        if !unsaved.isEmpty { write(holdingTime: true) }
        return value
    }

    /// Stores words that come back into a draft, and only then shows them
    /// there. Without a yes they are nowhere here. After it, the files that
    /// they came with may go.
    func keep(_ words: ComesBack, for key: Key) async -> Bool {
        guard await withoutWrites({ await storage.write(drafts: [draft(for: key, without: [], with: [words])]) }) else { return false }
        var words = words
        if !words.files.isEmpty, case let .value(saved?) = storage.draft(key) {
            words.files = words.files.map { file in saved.attachments.first { $0.id == file.id } ?? file }
        }
        takeBack(words, for: key)
        return true
    }

    func takeBack(_ words: ComesBack, for key: Key) {
        if let field = fields[key], field.owner != nil {
            if words.hasLostFiles {
                var state = state(for: key)
                state.lostAttachments = true
                states[key] = state
            }
            return field.takesBack(words)
        }
        var state = state(for: key)
        state.takeBack(words)
        states[key] = state
        // Something can have been written since.
        changed([key], atOnce: true)
        draftChanged?(key)
    }

    /// `owner` shows the field of this draft now, until it's gone or another one comes.
    func open(_ key: Key, on owner: AnyObject, takesBack: @escaping (ComesBack) -> Void) {
        fields = fields.filter { $0.value.owner != nil }
        fields[key] = Field(owner: owner, takesBack: takesBack)
    }

    // MARK: A Fonso's new session

    /// Remembers whose chat this is, so its draft can be found after the
    /// Fonso got a new session while the app was closed.
    func noteAgent(_ agent: String, for key: Key) {
        var state = state(for: key)
        guard state.agent != agent else { return }
        state.agent = agent
        states[key] = state
    }

    /// The chat that a Fonso's last saved draft on `computer` belongs to.
    func lastChat(ofAgent agent: String, on computer: String) -> Key? {
        guard deletions == 0 else { return nil }
        return storage.lastChat(ofAgent: agent, on: computer).map { Key(computer: computer, place: .chat, id: $0) }
    }

    /// Moves a draft, and the messages still being sent, to the chat that
    /// replaced it. Answers false, and moves nothing, when that chat has a
    /// draft of its own.
    func move(from old: Key, to new: Key) -> Bool {
        guard old != new else { return true }
        var target = state(for: new)
        guard target.text.isEmpty, target.attachments.isEmpty else { return false }
        let source = state(for: old)
        guard !source.isEmpty || source.lostAttachments else { return true }
        target.text = source.text
        target.attachments = source.attachments
        target.lostAttachments = target.lostAttachments || source.lostAttachments
        target.sending = source.sending + target.sending
        target.agent = target.agent ?? source.agent
        states[new] = target
        states[old] = State()
        changed([old, new], atOnce: true)
        return true
    }

    // MARK: Deleting

    /// Deletes every draft for a computer that is no longer paired.
    func forget(computer: String) async {
        forget { $0.computer == computer }
        deletions += 1
        defer { deletions -= 1 }
        await settled()
        await launchCleanup?.value
        _ = await storage.forgetDrafts(on: computer)
    }

    func forgetAll() async {
        forget { _ in true }
        deletions += 1
        defer { deletions -= 1 }
        await settled()
        await launchCleanup?.value
        try? await storage.erase()
    }

    /// A draft as far as leaving the account asks.
    struct Summary: Equatable, Sendable {
        let key: Key
        let agent: String?
        let text: String
        let files: Int
    }

    /// Every draft that holds something, those of an earlier run of the app
    /// included.
    func all() async -> [Summary] {
        await settled()
        let saved: [Summary] = if case .value(let drafts) = await storage.drafts() { drafts } else { [] }
        var found = Dictionary(uniqueKeysWithValues: saved.map { ($0.key, $0) })
        for (key, state) in states {
            found[key] = state.isEmpty ? nil : Summary(
                key: key, agent: state.agent ?? found[key]?.agent, text: state.savedText, files: state.savedAttachments.count)
        }
        return found.values.sorted { ($0.key.computer, $0.key.id) < ($1.key.computer, $1.key.id) }
    }

    private func forget(where matches: (Key) -> Bool) {
        for key in Array(states.keys) where matches(key) { states[key] = nil }
        unsaved = unsaved.filter { !matches($0) }
        failed = failed.filter { !matches($0) }
    }

    // MARK: Disk

    private func state(for key: Key) -> State {
        if let known = states[key] { return known }
        guard deletions == 0 else { return State() }
        switch storage.draft(key) {
        case .value(nil):
            states[key] = State()
        case .value(let draft?):
            states[key] = State(text: draft.words, attachments: draft.attachments,
                                lostAttachments: draft.lostAttachments, agent: draft.agent)
        case .locked, .unavailable:
            // A read that couldn't happen isn't an empty field on disk.
            return State()
        }
        return states[key] ?? State()
    }

    private func changed(_ keys: [Key], atOnce: Bool) {
        guard deletions == 0 else { return }
        unsaved.formUnion(keys)
        guard !atOnce else { return write(holdingTime: true) }
        typingPause?.cancel()
        typingPause = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            self?.write(holdingTime: false)
        }
    }

    /// Starts the writer, or leaves the change to the one already running: it
    /// takes the newest state of every changed draft when it gets there.
    private func write(holdingTime: Bool) {
        guard deletions == 0, pauses == 0 else { return }
        typingPause?.cancel()
        typingPause = nil
        unsaved.formUnion(failed)
        failed = []
        if writer == nil, !unsaved.isEmpty {
            writer = Task {
                while pauses == 0, !unsaved.isEmpty {
                    let changes = nextChanges()
                    if !(await storage.write(drafts: changes)), deletions == 0 { failed.formUnion(changes.map(\.key)) }
                }
                writer = nil
            }
        }
        guard holdingTime, let writer,
              let time = BackgroundWork.begin(if: holdsBackgroundTime, named: "Save drafts") else { return }
        Task {
            await writer.value
            time.end()
        }
    }

    private func nextChanges() -> [WrittenStore.DraftChange] {
        let keys = unsaved
        unsaved = []
        let paired = pairedComputers.map { $0() ?? [] }
        return keys.compactMap { key in
            guard paired?.contains(key.computer) != false, let state = states[key] else { return nil }
            return state.change(for: key)
        }
    }

    /// Returns once every write that has started is on disk or has failed.
    private func settled() async {
        while let writer { await writer.value }
    }

    #if DEBUG
    /// Saves what typing would save after a pause, and waits for it.
    func settledForTesting() async {
        await launchCleanup?.value
        write(holdingTime: false)
        await settled()
    }
    #endif
}
