import Foundation
import Intents
import Observation
import SubcFed
import UIKit

/// The share sheet's state: what is being shared, the note, the search, and
/// the agents and rooms picked to send it to.
@MainActor
@Observable
final class ShareSheetModel {
    /// The most targets one share goes to. A share sends one call per target
    /// over one short-lived connection to each computer, and that connection
    /// carries at most this many calls.
    static let targetLimit = 8
    /// The longest message a share sends, in bytes of UTF-8, which keeps each
    /// call small enough for that connection.
    static let textLimit = 32 * 1024

    let content: SharedContent
    private(set) var photoError: String?
    private(set) var fileError: String?
    private var plannedPhotoSources: [SharePhoto]?
    private var plannedFileSources: [ShareFile]?
    /// Nil when the app has never listed any targets, for example before its
    /// first pairing: the sheet then asks the person to open Alfonso once.
    let targets: ShareTargets?
    var note = ""
    var query = ""
    /// The picked targets' ids, in the order they were picked.
    private(set) var picked: [String] = []
    private let recents: ShareRecents
    private let root: URL?
    private let now: () -> Date

    init(content: SharedContent, root: URL?, intent: INSendMessageIntent? = nil,
         now: @escaping () -> Date = Date.init) {
        self.content = content
        self.photoError = content.photoError
        self.fileError = content.fileError
        self.root = root
        self.now = now
        targets = root.flatMap(ShareTargets.load(from:))
        recents = root.map(ShareRecents.load(from:)) ?? ShareRecents()
        if let agentID = intent?.conversationIdentifier,
           let agent = targets?.agents.first(where: { $0.agentId == agentID }) {
            toggle(agent.id)
        }
    }

    /// Agents matching the search, the ones shared to most recently first,
    /// then the rest in the order the app listed them. A picked one stays
    /// whatever is searched for, because Send goes to it.
    var agents: [ShareTargets.Agent] {
        ordered((targets?.agents ?? []).filter { matches($0.name) || matches($0.computerName) || isPicked($0.id) }, id: \.id)
    }

    /// Rooms matching the search, ordered the same way as agents.
    var rooms: [ShareTargets.Room] {
        ordered((targets?.rooms ?? []).filter { matches($0.title) || matches($0.computerName) || isPicked($0.id) }, id: \.id)
    }

    var namesComputers: Bool { targets?.namesComputers ?? false }

    func isPicked(_ id: String) -> Bool { picked.contains(id) }

    /// Whether `targetLimit` targets are picked, so no other can be.
    var isAtTargetLimit: Bool { picked.count >= Self.targetLimit }

    /// Whether the target can be picked: it already is, or the limit isn't
    /// reached.
    func canPick(_ id: String) -> Bool {
        !isSending && !isFinished && (isPicked(id) || !isAtTargetLimit)
            && (roomRestriction == nil || targets?.agents.contains(where: { $0.id == id }) == true)
    }

    func toggle(_ id: String) {
        guard canPick(id) else { return }
        if let index = picked.firstIndex(of: id) {
            picked.remove(at: index)
        } else if picked.count < Self.targetLimit {
            picked.append(id)
        }
    }

    var sendTitle: String {
        isFinished ? String(localized: .AlfonsoShare.doneCommand) : String(localized: .AlfonsoShare.shareSend)
    }

    /// Whether the message is over `textLimit`, so it can't be sent.
    var isTooLong: Bool { messageText.utf8.count > Self.textLimit }

    var canSend: Bool {
        !picked.isEmpty && (!messageText.isEmpty || content.attachmentCount > 0)
            && attachmentError == nil && !isTooLong && !isSending && !isFinished
    }

    var attachmentError: String? {
        let limit = ChatAttachmentFileLimit.maximumBytes
        if content.files.contains(where: { $0.byteCount > limit }) {
            return AttachmentRefusal.tooLarge(limitBytes: limit).message
        }
        if content.attachmentCount > SharePhoto.maximumCount {
            return content.includesFiles ? String(localized: .AlfonsoShare.shareTooMany)
                : String(localized: .AlfonsoShare.shareTooManyPhotos)
        }
        if content.files.contains(where: { $0.source == nil }) { return String(localized: .AlfonsoShare.shareFileUnreadable) }
        return fileError ?? photoError
    }

    var roomRestriction: String? {
        ShareAttachmentRoomRestriction.message(hasPhotos: !content.photos.isEmpty, hasFiles: content.includesFiles)
    }

    /// The text every picked target receives.
    var messageText: String {
        ShareMessage.text(note: note, link: content.link, title: content.title, sharedText: content.text)
    }

    #if DEBUG
    /// Opens the model-backed share screen with a private fixture folder
    /// instead of loading the app group's targets.
    static func openFixture(
        text: String, root: URL, now: @escaping () -> Date, show: (ShareSheetModel) -> Void
    ) {
        show(ShareSheetModel(content: SharedContent(text: text), root: root, now: now))
    }

    /// One inbox item per picked target, each with its own id, in the order
    /// they were picked. The id is a share-session id
    /// (`FedShareCodec.mintShareID`), which is also the message's
    /// `clientMessageId` or the post's `sendId`.
    func items() -> [ShareInboxItem] {
        plannedShares().map(\.item)
    }
    #endif

    /// Each picked target's id with the share made for it.
    typealias PhotoCopier = @Sendable (SharePhoto, String, Int, URL) throws -> SharePhoto
    typealias PlannedShare = (target: String, item: ShareInboxItem)

    func donateRecordedShares(_ shares: [PlannedShare], using interactions: AgentInteractions = AgentInteractions()) {
        for share in shares {
            guard let agent = targets?.agents.first(where: { $0.id == share.target }) else { continue }
            interactions.messageSent(toAgent: agent.agentId, name: agent.name)
        }
    }

    /// Capture the choices before leaving the main actor; the file work never
    /// reads mutable sheet state or races a change to the selected targets.
    func plannedSharesOffMain(copy: @escaping PhotoCopier = { source, id, index, root in
        try source.copy(for: id, index: index, in: root)
    }) async -> [PlannedShare] {
        let photos = plannedPhotoSources ?? content.photos
        let files = plannedFileSources ?? content.files.compactMap(\.source)
        let root = root
        let content = content
        let plans = draftShares()
        let result = await ShareStoreWork.run {
            defer { Self.removeStaging(content, root: root) }
            return Result { try Self.copyAttachments(for: plans, photos: photos, files: files, root: root, copy: copy) }
        }
        return acceptPlannedShares(result)
    }

    #if DEBUG
    func plannedShares() -> [(target: String, item: ShareInboxItem)] {
        defer { discardStagingAttachments() }
        let photos = plannedPhotoSources ?? content.photos
        let files = plannedFileSources ?? content.files.compactMap(\.source)
        return acceptPlannedShares(Result {
            try Self.copyAttachments(for: draftShares(), photos: photos, files: files, root: root) {
                try $0.copy(for: $1, index: $2, in: $3)
            }
        })
    }
    #endif

    private func draftShares() -> [PlannedShare] {
        guard attachmentError == nil else { return [] }
        let text = messageText
        let created = now()
        return picked.compactMap { id in
            if let agent = targets?.agents.first(where: { $0.id == id }) {
                return (id, ShareInboxItem(
                    id: FedShareCodec.mintShareID(now: created), createdAt: created,
                    target: .agent(agentId: agent.agentId, session: agent.session,
                                   harness: agent.harness, computer: agent.computer),
                    text: text, state: .notSent, route: agent.route))
            }
            if roomRestriction == nil, let room = targets?.rooms.first(where: { $0.id == id }) {
                return (id, ShareInboxItem(
                    id: FedShareCodec.mintShareID(now: created), createdAt: created,
                    target: .room(roomId: room.roomId, computer: room.computer),
                    text: text, state: .notSent))
            }
            return nil
        }
    }

    private enum AttachmentCopyError: Error { case photo, file }

    private nonisolated static func copyAttachments(for plans: [PlannedShare], photos: [SharePhoto], files: [ShareFile],
                                                    root: URL?, copy: PhotoCopier) throws -> [PlannedShare] {
        if plans.isEmpty || (photos.isEmpty && files.isEmpty) { return plans }
        guard let root else { throw CocoaError(.fileWriteUnknown) }
        do {
            return try plans.map { plan in
                var item = plan.item
                if !photos.isEmpty {
                    do { item.photos = try photos.enumerated().map { try copy($0.element, item.id, $0.offset, root) } }
                    catch { throw AttachmentCopyError.photo }
                }
                if !files.isEmpty {
                    do { item.files = try files.enumerated().map { try $0.element.copy(for: item.id, index: $0.offset, in: root) } }
                    catch { throw AttachmentCopyError.file }
                }
                return (plan.target, item)
            }
        } catch {
            for plan in plans {
                SharePhoto.remove(share: plan.item.id, root: root)
                ShareFile.remove(share: plan.item.id, root: root)
            }
            throw error
        }
    }

    private func acceptPlannedShares(_ result: Result<[PlannedShare], any Error>) -> [PlannedShare] {
        switch result {
        case let .success(shares):
            // A metadata-write failure can leave the sheet open for another try.
            // Reuse per-share copies rather than retaining unowned staging files.
            plannedPhotoSources = shares.first?.item.photos
            plannedFileSources = shares.first?.item.files
            return shares
        case let .failure(error):
            if error as? AttachmentCopyError == .file { fileError = String(localized: .AlfonsoShare.shareFileUnreadable) }
            else { photoError = String(localized: .AlfonsoShare.sharePhotoUnreadable) }
        }
        return []
    }

    func discardStagingAttachments() {
        Self.removeStaging(content, root: root)
    }

    private nonisolated static func removeStaging(_ content: SharedContent, root: URL?) {
        guard let root else { return }
        for photo in content.photos {
            if let url = try? photo.url(in: root) { try? FileManager.default.removeItem(at: url) }
        }
        for file in content.files { file.source?.remove(in: root) }
    }

    /// The caller identity the app published with the targets, which every
    /// share-session call carries.
    var caller: ShareCaller? { targets?.caller }

    /// Whether Send is under way: the page shows it and takes no more picks.
    private(set) var isSending = false
    /// After Send, what became of each picked target's share, by target id.
    private(set) var results: [String: ShareSendResult] = [:]
    /// A refused draft remains editable without opening a second send.
    var refusedDraft: String?
    /// Whether Send has finished and the page shows each target's result.
    var isFinished: Bool { !results.isEmpty }

    func sendingStarted() { isSending = true }

    func sendingFailed() { isSending = false }

    var sendingLine: String {
        let what = content.attachmentCount == 0 ? nil : content.attachmentSummary
        if successTargets.count == 1, let name = successTargets.first?.name {
            return what.map { String(localized: .AlfonsoShare.shareSendingWhat(what: $0, name: name)) }
                ?? String(localized: .AlfonsoShare.shareSending(name: name))
        }
        return what.map { String(localized: .AlfonsoShare.shareSendingWhatDestinations(what: $0, count: picked.count)) }
            ?? String(localized: .AlfonsoShare.shareSendingDestinations(count: picked.count))
    }

    /// Records what became of each share, by share id, against its target.
    func finish(_ shares: [(target: String, item: ShareInboxItem)], results byShare: [String: ShareSendResult]) {
        discardStagingAttachments()
        var byTarget: [String: ShareSendResult] = [:]
        for share in shares {
            // A share with no settled answer is one the share sheet couldn't
            // follow to the end, so it may have arrived.
            byTarget[share.target] = byShare[share.item.id] ?? .mayHaveArrived
        }
        results = byTarget
        if byTarget.values.contains(where: \.isModuleRefusal) { refusedDraft = shares.first?.item.text }
        isSending = false
    }

    /// The line shown under a target after Send, or nil before.
    func resultLine(for targetID: String) -> String? {
        guard let result = results[targetID] else { return nil }
        return result == .willSend ? String(localized: .AlfonsoShare.shareLineSendsLater) : result.line
    }

    /// A missing or uncertain result must stay on screen for the person to read.
    var showsSuccess: Bool {
        !isSending && !picked.isEmpty && picked.allSatisfy {
            results[$0] == .sent || results[$0] == .willSend
        }
    }

    var confirmationDelivered: Bool {
        showsSuccess && picked.allSatisfy { results[$0] == .sent }
    }

    var successTargets: [(id: String, name: String, agentID: String?)] {
        picked.compactMap { id in
            if let agent = targets?.agents.first(where: { $0.id == id }) {
                return (id, agent.name, agent.agentId)
            }
            if let room = targets?.rooms.first(where: { $0.id == id }) {
                return (id, room.title, nil)
            }
            return nil
        }
    }

    var successLine: String {
        let count = picked.count
        let allFonsos = successTargets.allSatisfy { $0.agentID != nil }
        if picked.allSatisfy({ results[$0] == .willSend }) {
            if count == 1, let name = successTargets.first?.name {
                return String(localized: .AlfonsoShare.shareWillSend(name: name))
            }
            return allFonsos ? String(localized: .AlfonsoShare.shareWillSendFonsos(count: count))
                : String(localized: .AlfonsoShare.shareWillSendDestinations(count: count))
        }
        // Some shares arrived and others are saved to send when Alfonso opens, so there are at least two.
        if picked.contains(where: { results[$0] == .willSend }) {
            return allFonsos ? String(localized: .AlfonsoShare.shareSavedFonsos(count: count))
                : String(localized: .AlfonsoShare.shareSavedDestinations(count: count))
        }
        if count == 1, let name = successTargets.first?.name {
            return String(localized: .AlfonsoShare.shareSent(name: name))
        }
        return allFonsos ? String(localized: .AlfonsoShare.shareSentFonsos(count: count))
            : String(localized: .AlfonsoShare.shareSentDestinations(count: count))
    }

    @ObservationIgnored private var confirmationCompleted = false

    /// How long the confirmation stays before the sheet closes by itself: long
    /// enough to read its line. Done closes it sooner.
    static let confirmationHold: Duration = .milliseconds(3_500)

    /// Starts when the confirmation is on screen, not when the network finishes.
    func completeAfterConfirmation(
        delay: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        completion: () -> Void
    ) async {
        guard showsSuccess, !confirmationCompleted else { return }
        do { try await delay(Self.confirmationHold) } catch { return }
        guard !Task.isCancelled, showsSuccess, !confirmationCompleted else { return }
        completeNow(completion: completion)
    }

    /// Done: closes the sheet at once. Whichever comes first, Done or the end
    /// of the hold, completes the request; the other does nothing.
    func completeNow(completion: () -> Void) {
        guard !confirmationCompleted else { return }
        confirmationCompleted = true
        completion()
    }

    /// Remembers the picked targets as the most recent, so they come first
    /// next time.
    func rememberPicked() {
        guard let root else { return }
        var updated = recents
        updated.record(picked, at: now())
        try? updated.save(to: root)
    }

    private func matches(_ text: String) -> Bool {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return wanted.isEmpty || text.localizedCaseInsensitiveContains(wanted)
    }

    private func ordered<T>(_ list: [T], id: KeyPath<T, String>) -> [T] {
        list.enumerated().sorted { lhs, rhs in
            let left = recents.lastUsed[lhs.element[keyPath: id]]
            let right = recents.lastUsed[rhs.element[keyPath: id]]
            switch (left, right) {
            case let (left?, right?): return left > right
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }
}

/// When the person last shared to each target, kept by the share sheet so the
/// targets used most recently come first.
struct ShareRecents: Codable, Equatable {
    /// Keeps the list short: past this many, the oldest are forgotten.
    static let limit = 30

    var lastUsed: [String: Date] = [:]

    mutating func record(_ ids: [String], at date: Date) {
        for id in ids { lastUsed[id] = date }
        if lastUsed.count > Self.limit {
            let kept = lastUsed.sorted { $0.value > $1.value }.prefix(Self.limit)
            lastUsed = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
    }

    static func file(in root: URL) -> URL { root.appendingPathComponent("recents.json") }

    static func load(from root: URL) -> ShareRecents {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file(in: root)),
              let recents = try? decoder.decode(ShareRecents.self, from: data)
        else { return ShareRecents() }
        return recents
    }

    func save(to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try ShareFolder.write(encoder.encode(self), to: Self.file(in: root))
    }
}
