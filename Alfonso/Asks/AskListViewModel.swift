import Foundation
import Observation
import SignedKit
import SubcChatAskSupport

/// The fetched payload for one ask attachment.
///
/// Attachments in `AskRequest` are deliberately only digests. Keeping the
/// response type separate makes it impossible for a list refresh to accidentally
/// retain or render the attachment bytes.
struct AskAttachmentPayload: Decodable, Equatable, Sendable {
    let requestID: String
    /// Present on an inline attachment, absent on an artifact pointer: the two
    /// arms of `ask.attachment_content` answer with the identity they were asked
    /// by, and requiring either one refuses half the evidence in the fleet.
    let index: Int?
    let artifactID: String?
    let title: String
    let mime: String
    let byteCount: Int?
    let contentB64: String
    /// Where the next page of an artifact begins.
    ///
    /// The artifact arm is a ranged read that serves at most 32 KiB per call and
    /// always names where it stopped, so an artifact larger than one page arrives
    /// in pieces and this is how the fetch knows to ask for the rest. The inline
    /// arm has no pages and omits it.
    let nextOffset: Int?
    /// The SHA-256 of the whole attachment, when the read checked the bytes
    /// against it: the ranged read compares them with the checksum
    /// `artifact.stat` reported. Nil from the paged read, which checks none,
    /// and never taken from a reply, so it is only ever a confirmed checksum.
    var sha256: String? = nil

    private enum CodingKeys: String, CodingKey {
        case requestID, index, title, mime, byteCount, contentB64, nextOffset
        case artifactID, artifactId
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try container.decode(String.self, forKey: .requestID)
        index = try container.decodeIfPresent(Int.self, forKey: .index)
        // The artifact arm spells the id `artifactId`; accept the other casing
        // too, since a reply can reach this decoder with or without the key
        // transform the transport applies.
        artifactID = try container.decodeIfPresent(String.self, forKey: .artifactID)
            ?? container.decodeIfPresent(String.self, forKey: .artifactId)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        mime = try container.decodeIfPresent(String.self, forKey: .mime) ?? ""
        byteCount = try container.decodeIfPresent(Int.self, forKey: .byteCount)
        contentB64 = try container.decodeIfPresent(String.self, forKey: .contentB64) ?? ""
        nextOffset = try container.decodeIfPresent(Int.self, forKey: .nextOffset)
    }

    init(
        requestID: String, index: Int?, artifactID: String?, title: String, mime: String,
        byteCount: Int?, contentB64: String, nextOffset: Int?, sha256: String? = nil
    ) {
        self.requestID = requestID
        self.index = index
        self.artifactID = artifactID
        self.title = title
        self.mime = mime
        self.byteCount = byteCount
        self.contentB64 = contentB64
        self.nextOffset = nextOffset
        self.sha256 = sha256
    }

    /// Whether more of the evidence remains on the daemon: the read stopped
    /// before the artifact's declared size. A reply that names no size cannot
    /// be known complete and reads as partial too.
    var isPartial: Bool {
        guard let nextOffset else { return false }
        guard let byteCount else { return true }
        return nextOffset < byteCount
    }

    /// This payload with the next page's bytes appended and its cursor adopted.
    func appending(_ next: AskAttachmentPayload) -> AskAttachmentPayload? {
        guard let held = data, let more = next.data else { return nil }
        return AskAttachmentPayload(
            requestID: requestID, index: index, artifactID: artifactID, title: title,
            mime: mime, byteCount: byteCount ?? next.byteCount,
            contentB64: (held + more).base64EncodedString(), nextOffset: next.nextOffset)
    }

    /// A malformed payload is evidence that cannot be opened, not a failure that
    /// should take down the rest of the ask detail.
    var data: Data? { Data(base64Encoded: contentB64) }
}

/// A bounded memory cache for sealed artifacts and their Markdown source maps.
/// The ask names the artifact, not its checksum. A successful ranged read
/// verifies the sealed bytes, which cannot change under that artifact id.
@MainActor
final class AskAttachmentCache {
    private struct Address: Hashable {
        let computer: String
        let artifact: String
    }

    private struct Key: Hashable {
        let address: Address
        let sha256: String
    }

    private struct Entry {
        let payload: AskAttachmentPayload
        var blocks: [MarkdownSourcedBlock]?
        var blockCost = 0
        var cost: Int { payload.contentB64.utf8.count + blockCost }
    }

    private let byteLimit = 8 * 1024 * 1024
    private let countLimit = 16
    private var entries: [Key: Entry] = [:]
    private var keys: [Address: Key] = [:]
    private var order: [Key] = []
    private var bytes = 0
    private(set) var isRetired = false
    private let parse: (String) -> [MarkdownSourcedBlock]

    init(parse: @escaping (String) -> [MarkdownSourcedBlock] = { MarkdownBlock.parseSourced($0, lineBreaks: .joined) }) {
        self.parse = parse
    }

    func store(_ payload: AskAttachmentPayload, computer: String, artifact: String) {
        let cost = payload.contentB64.utf8.count
        guard !isRetired, let sha256 = payload.sha256, cost <= byteLimit else { return }
        let address = Address(computer: computer, artifact: artifact)
        let key = Key(address: address, sha256: sha256)
        if let old = keys[address] {
            if old == key { touch(key); return }
            remove(old)
        }
        keys[address] = key
        entries[key] = Entry(payload: payload)
        bytes += cost
        touch(key)
        trim()
    }

    func payload(computer: String, artifact: String, requestID: String) -> AskAttachmentPayload? {
        let address = Address(computer: computer, artifact: artifact)
        guard let key = keys[address], let entry = entries[key] else { return nil }
        touch(key)
        let payload = entry.payload
        return AskAttachmentPayload(requestID: requestID, index: nil, artifactID: artifact,
                                    title: payload.title, mime: payload.mime, byteCount: payload.byteCount,
                                    contentB64: payload.contentB64, nextOffset: payload.nextOffset, sha256: payload.sha256)
    }

    func blocks(for file: String, computer: String, artifact: String, sha256: String) -> [MarkdownSourcedBlock] {
        let key = Key(address: Address(computer: computer, artifact: artifact), sha256: sha256)
        guard var entry = entries[key] else { return parse(file) }
        touch(key)
        if let blocks = entry.blocks { return blocks }
        let blocks = parse(file)
        // Provenance stores a byte range per rendered byte, in addition to
        // the text and block structures. Budget for the maps as well as bytes.
        let cost = file.utf8.count * 24 + blocks.count * 192
        if entry.cost + cost <= byteLimit {
            entry.blocks = blocks
            entry.blockCost = cost
            entries[key] = entry
            bytes += cost
            trim()
        }
        return blocks
    }

    /// When the paired computers change, a new cache replaces this one. An old
    /// screen or an in-flight read must not refill this cache after that.
    func retire() {
        isRetired = true
        entries.removeAll()
        keys.removeAll()
        order.removeAll()
        bytes = 0
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func trim() {
        while let oldest = order.first, bytes > byteLimit || entries.count > countLimit {
            remove(oldest)
        }
    }

    private func remove(_ key: Key) {
        if let entry = entries.removeValue(forKey: key) { bytes -= entry.cost }
        keys[key.address] = nil
        order.removeAll { $0 == key }
    }
}

/// The current result of opening a digest from one ask detail screen.
enum AskAttachmentFetchState: Equatable {
    case loading
    case loaded(AskAttachmentPayload)
    /// Retryable. Contains only the computer's refusal code, if it sent one.
    case failed(String?)
    /// Permanent. A local rejection, such as a file over the size limit, has no code.
    case refused(String?)

    /// A transport error did not produce an empty attachment. The digest remains
    /// present and this state lets its row issue a fresh request on the next tap.
    var isRetryable: Bool {
        if case .failed = self { return true }
        return false
    }

    /// Artifact read refusals that the same request always gets again.
    ///
    /// Matched by the daemon's code, never its wording. `artifact_incomplete`
    /// is deliberately absent: an artifact still being written becomes readable
    /// once it is sealed, so that read is worth another tap.
    static let permanentArtifactCodes = ArtifactReadError.permanentCodes.union(["artifact_too_large"])

    /// Whether a failed attachment read can never succeed on retry.
    static func isPermanentRefusal(_ error: Error) -> Bool {
        if let rangeError = error.unwrappingUndispatched as? ArtifactReadError, rangeError.isPermanent { return true }
        if ManagementCallError.isPermanentRefusal(error) { return true }
        return refusalCode(error).map(permanentArtifactCodes.contains) ?? false
    }

    static func refusalCode(_ error: Error) -> String? {
        if case let .refused(code, _)? = error.unwrappingUndispatched as? ArtifactReadError { return code }
        return error.managementCode
    }
}

/// Feedback from one answered ask, scoped to the ask it describes.
///
/// The answer engine is a single object shared by every ask detail on screen, so
/// a notice held as bare text has no owner: answering ask A and then opening ask
/// B painted A's "Answer sent." onto B, a confirmation the daemon never gave for
/// B. Pairing the text with the ask's id lets a detail show only the notice that
/// belongs to the ask it is displaying.
struct ScopedAskNotice: Equatable {
    let requestID: String
    let text: String
}

/// An ask the event pipeline has learned is gone, with the words to tell the
/// reader why. Observed by the detail screen named here, which leaves when it
/// appears; a detail for any other ask ignores it.
struct AskGone: Equatable {
    let requestID: String
    let explanation: String
}

/// A fleet snapshot names the computers it actually includes, not computers
/// whose first list is still missing. Provenance stays with that snapshot so
/// a later first reply cannot turn existing asks into newly arrived asks.
struct MergedAskListPage {
    var asks: [AskRequest]
    var unreadable: [UnreadableAskRow]
    let coveredComputers: Set<Int>
    let computerByAsk: [String: Int]
}

/// Drives the Asks surface, treating the daemon as the source of truth rather
/// than this device: the list polls while the app is foregrounded, selecting an
/// ask reads its current record, and every mutation re-reads both the record and
/// the list instead of assuming the write landed as sent.
@MainActor
@Observable
final class AskListViewModel {
    enum Status: Equatable {
        case idle
        case live
        case failed(String)
        /// The answer was durably recorded on this device but its outcome is not
        /// yet known: the session ended before the daemon's reply arrived. It is
        /// NOT a failure — the answer may well have landed — and the transport
        /// resolves it authoritatively on the next connection, so the UI must
        /// say "still settling" rather than "failed".
        case unsettled
        case clarificationUnsettled

        var message: String? {
            switch self {
            case let .failed(message): return message
            case .unsettled:
                return String(localized: .Asks.askUnsure)
            case .clarificationUnsettled:
                return String(localized: .Asks.settlingBack)
            case .idle, .live: return nil
            }
        }

        /// Whether the message describes something that went wrong, as opposed to
        /// a state that resolves itself. Views render these differently.
        var isFailure: Bool {
            switch self {
            case .failed: return true
            case .idle, .live, .unsettled, .clarificationUnsettled: return false
            }
        }
    }

    private(set) var asks: [AskRequest] = []
    /// Rows the last successful read could not decode; rendered as their own
    /// notice so an ask is never absent without saying so.
    private(set) var unreadable: [UnreadableAskRow] = []
    /// The latest outcome of a list read or of an action on any ask. An ask's
    /// page draws its own ask's instead (`status(for:)`).
    private(set) var status: Status = .idle
    /// What the last action or check on each ask came to, by request id. A
    /// change to another ask, or a list read, leaves it alone.
    private var askStatuses: [String: Status] = [:]

    func status(for requestID: String) -> Status { askStatuses[requestID] ?? .idle }

    private func setStatus(_ next: Status, for requestID: String) {
        status = next
        // The page of a question with another Fonso offers nothing to do, so
        // how something done here earlier came out says nothing on it. Only
        // that the page couldn't be brought up to date does.
        let isShown = !isWithAnotherFonso(requestID) || next == .failed(AskPageFailure.checkFailed)
        askStatuses[requestID] = isShown ? next : nil
    }

    private(set) var isSubmitting = false
    /// Where notes on documents are kept and sent from.
    @ObservationIgnored var reviews = ReviewServices.shared
    /// How sending each question's notes stands, by request id.
    var noteSends: [String: AskNotesSend] = [:]
    /// Keeps the app running while notes and the answer after them are on
    /// their way.
    @ObservationIgnored var backgroundTime = ChangeBackgroundTime.live
    private(set) var isPreparingPhotos = false
    private(set) var photoPreviews: [UUID: Data] = [:]
    private(set) var attachmentPhotoPreviews: [String: [AskAttachmentRef: Data]] = [:]

    func beginPhotoPreparation(requestID: String) -> Bool {
        guard !isSubmitting, !isPreparingPhotos, !isAwaitingOutcome(requestID),
              !isWithAnotherFonso(requestID) else { return false }
        isPreparingPhotos = true
        disarmAnswer()
        return true
    }

    func endPhotoPreparation() { isPreparingPhotos = false }

    func photoPreparationFailed(requestID: String, clarification: Bool) {
        setStatus(.failed(AskPhotos.unfinishedText(clarification: clarification)), for: requestID)
    }
    private(set) var answerPhotos: [String: [MessageAttachment]] = [:]
    /// The photos that went along with an answer sent from here, by request id,
    /// however it ended. They belong to the round they were sent for.
    @ObservationIgnored private var sentAnswerPhotos: [String: Set<UUID>] = [:]
    private(set) var clarificationPhotos: [String: [MessageAttachment]] = [:]
    private(set) var sentClarificationThreads: [String: [AskThreadEntry]] = [:]
    /// The question that made each thread in `sentClarificationThreads`, as sent.
    private(set) var sentClarificationTexts: [String: String] = [:]

    func setPhotos(_ photos: [MessageAttachment], requestID: String, clarification: Bool = false) {
        guard !isSubmitting, !isAwaitingOutcome(requestID), !isWithAnotherFonso(requestID) else { return }
        guard photos.count <= AskPhotos.maximumCount else {
            setStatus(.failed(AskPhotoSendError.tooMany.sentence()), for: requestID)
            return
        }
        if clarification { clarificationPhotos[requestID] = photos }
        else { answerPhotos[requestID] = photos }
        for photo in photos where photoPreviews[photo.id] == nil {
            photoPreviews[photo.id] = AttachmentPreparer.thumbnail(for: photo.data, mime: photo.mime)
        }
        let retainedIDs = Set((answerPhotos.values.flatMap { $0 } + clarificationPhotos.values.flatMap { $0 }).map(\.id))
        photoPreviews = photoPreviews.filter { retainedIDs.contains($0.key) }
        disarmAnswer()
    }

    /// Takes photos sent for an earlier round out of the composer. Every round
    /// of a form has the same request id, so without this they would go along
    /// with answers they weren't chosen for.
    private func dropPhotosOfEarlierRound(_ requestID: String) {
        guard let sent = sentAnswerPhotos.removeValue(forKey: requestID), let held = answerPhotos[requestID] else { return }
        let left = held.filter { !sent.contains($0.id) }
        answerPhotos[requestID] = left.isEmpty ? nil : left
    }

    private func showPhotoFailure(_ error: any Error, requestID: String, clarification: Bool = false) -> Bool {
        let photos = clarification ? clarificationPhotos[requestID] : answerPhotos[requestID]
        guard photos?.isEmpty == false else { return false }
        if let failure = error as? AskPhotoSendError {
            setStatus(.failed(failure.sentence(clarification: clarification)), for: requestID)
            return true
        }
        if let code = error.managementCode {
            setStatus(.failed(AskPhotos.failureText(code: code, clarification: clarification)), for: requestID)
            return true
        }
        return false
    }

    private func clarificationRecorded(
        _ thread: [AskThreadEntry], requestID: String, text: String, atMs: Int64
    ) -> [AskThreadEntry] {
        localClarifications[requestID, default: []].insert(LocalClarification(text: text, atMs: atMs))
        clarificationPhotos[requestID] = nil
        questionsAway[requestID] = nil
        if preservedDraft(requestID: requestID)?.clarification == text { clearDraftField(\.clarification, requestID: requestID) }
        sentClarificationTexts[requestID] = text
        sentClarificationThreads[requestID] = thread
        setStatus(.live, for: requestID)
        return thread
    }
    private(set) var actionNotice: ScopedAskNotice?
    /// Payload fetches belong to one visible detail screen, never to the list or
    /// board poll. A failed entry stays in this cache so the UI can offer retry.
    private(set) var attachmentFetches: [String: [AskAttachmentRef: AskAttachmentFetchState]] = [:]
    @ObservationIgnored let attachmentCache: AskAttachmentCache
    /// Identifies the active request for each cached payload. A completion from a
    /// detail that has already disappeared must not repopulate its cleared cache.
    private var attachmentFetchTokens: [String: [AskAttachmentRef: UUID]] = [:]

    /// Every paired computer's client, in the saved order. With one, every read
    /// and write goes to it.
    private let clients: [any ManagementClient]
    let askDrafts: AskDraftStore
    /// The computer that listed or served each ask, as an index into `clients`.
    /// The ask's answer, dismissal, questions and re-reads go there.
    private var askComputers: [String: Int] = [:]
    /// The computer whose notification named each ask, as an index into
    /// `clients`. A lookup of an ask no computer has listed or served yet
    /// asks that computer first.
    private var pushOrigins: [String: Int] = [:]
    /// The common list of all computers' questions, which decides which are in it and whose copy counts.
    @ObservationIgnored private let joined: JoinedLists
    /// The list each computer last returned, so a computer that can't be read
    /// now keeps its asks listed.
    @ObservationIgnored private var lastReads: [ListRead?]
    /// What has gone from its computer's list and stays in the common one while its Fonso moves.
    @ObservationIgnored private var keptRecords: [String: AskRequest] = [:]
    @ObservationIgnored private var isHandingIn = false
    /// The newest list that has arrived from each computer, also one that isn't handed in yet.
    @ObservationIgnored private var newestReading: [Int: Int] = [:]
    /// The Fonso that writes in a chat, for the questions of a computer that names only the chat.
    @ObservationIgnored var fonsoOfChat: @MainActor (_ session: String) -> String? = { _ in nil }
    /// Asks all computers where the Fonsos are now.
    @ObservationIgnored var refreshPlaces: (@MainActor () async -> Void)?
    private struct ListRead {
        var page: AskListPage
        /// The number that the common list gave the reading at its start.
        let reading: Int
    }
    /// The computers whose latest list read failed, as indexes into the
    /// clients the engine was built with.
    var unreachableComputers: Set<Int> { listReads.unreachable }
    var computerStates: [Int: ComputerReadState] { listReads.states }
    /// False while any computer hasn't answered a list read yet. That includes
    /// a computer the poll skips because its live watch is open, until the
    /// watch's first read arrives.
    var allListsAnswered: Bool { listReads.notAnswered.isEmpty }
    var listTimes: AnsweredListTimes? { listReads.answeredTimes(computerIDs: clients.map(\.computerID)) }
    @ObservationIgnored private let listReads: ComputerReadBatch<ListRead>
    var onListChange: (@MainActor (MergedAskListPage) -> Void)?
    /// Called with an ask's request id when it is settled (`settle`) or turns
    /// out to lie with another Fonso, so an owner holding its own list of
    /// pending asks drops it at once, rather than when the list is next read.
    var onAskSettled: (@MainActor (String) -> Void)?
    /// A successful repeat read still establishes the owner's foreground
    /// baseline, without merging or publishing the same rows again.
    var onUnchangedListRead: (@MainActor () -> Void)?
    @ObservationIgnored var willDecodeListForTesting: (@Sendable () -> Void)?
    @ObservationIgnored private(set) var listPagesAppliedForTesting = 0
    /// Each computer's run of failed list reads since its last good one,
    /// keyed by index into `clients`.
    private var listFailureStreaks: [Int: Int] = [:]
    /// The computers, as indexes into `clients`, whose list has been read at
    /// least once since launch.
    private var listsEverRead = Set<Int>()
    /// Each computer's asks watch while `runWatches()` runs. The poll's own
    /// cadence skips a computer whose watch is open, because each notice from
    /// the watch starts a read of its asks.
    @ObservationIgnored private let watches = ComputerWatchLoops()
    /// Paces the reads that asks notices start (`NoticeReadPacer`), so the
    /// watch never reads a computer's asks more often than the regular poll.
    @ObservationIgnored private let noticeReads: NoticeReadPacer
    @ObservationIgnored private let now: @Sendable () -> Date
    /// How many failed list reads in a row (cancelled reads excluded) mark a
    /// computer's asks as out of date. It matches the threshold
    /// `ElicitationStore.staleComputers` uses for approval cards, so a brief
    /// interruption stays quiet for both.
    static let staleAfterFailedReads = 3

    /// The computers whose asks list has failed `staleAfterFailedReads` reads
    /// in a row, keyed by index into `clients`. Each value is true when that
    /// computer's list was read successfully at least once since launch, and
    /// false when it never was. Asks are held only in memory, so a list never
    /// read has shown none of that computer's asks: the attention list
    /// (`ComputerProblem.problems`) then says its asks couldn't be read,
    /// rather than that the last ones are on show.
    var staleAskLists: [Int: Bool] {
        var stale: [Int: Bool] = [:]
        for (computer, streak) in listFailureStreaks where streak >= Self.staleAfterFailedReads {
            stale[computer] = listsEverRead.contains(computer)
        }
        return stale
    }
    /// Requests already answered or dismissed this session, each with the
    /// revision and form round that was settled. Blocks double-submits even
    /// when a slow refresh still shows that copy of the record as pending.
    ///
    /// A copy of the same ask at a newer revision or round is not covered: an
    /// agent adds a follow-up round to an answered form by reopening the same
    /// ask, and that round must be answerable here.
    ///
    /// Also holds asks the event pipeline learned settled ELSEWHERE: they are
    /// equally not answerable, and the list-poll diff reads this to keep from
    /// announcing a settle the reader has already been told about.
    private var settledHere: [String: SettledCopy] = [:]

    /// The revision and form round of one copy of an ask. A one-question ask
    /// has round 0.
    private struct SettledCopy: Equatable {
        var revision: Int
        var round: Int

        init(_ record: AskRequest) {
            revision = record.revision ?? 1
            round = record.round ?? 0
        }

        init(revision: Int, round: Int) {
            self.revision = revision
            self.round = round
        }

        /// Whether `record` is this copy or an older one.
        func covers(_ record: AskRequest) -> Bool {
            (record.revision ?? 1) <= revision && (record.round ?? 0) <= round
        }
    }

    /// An ask settled only because the computer it was on said it's gone. That
    /// computer may just have handed the ask to another one, so a list from
    /// another computer opens it again (`reopenGone`).
    private struct GoneMark {
        /// The computer that said so, as an index into `clients`. Its own list
        /// may be older than its reply, so it doesn't open the ask again.
        let computer: Int
        /// What this session had settled before, such as a form's earlier
        /// round, which stays settled when the ask opens again.
        let before: SettledCopy?
    }
    private var goneMarks: [String: GoneMark] = [:]

    /// Opens an ask again that was settled as gone, when `computer` holds it
    /// open now and isn't the one that said it's gone. An ask that was
    /// answered or dismissed never opens again this way. Nor does one that lies
    /// with another Fonso: it opens once it's the person's (`belongsToPerson`).
    @discardableResult
    private func reopenGone(_ record: AskRequest, on computer: Int) -> Bool {
        let id = record.requestID
        guard !isWithAnotherFonso(id) else { return false }
        guard record.isPending, let mark = goneMarks[id], mark.computer != computer, let settled = settledHere[id],
              mark.before?.covers(record) != true, liveRecords[id]?.record.isPending != false,
              settled.revision == .max || (record.revision ?? 1) >= settled.revision else { return false }
        goneMarks[id] = nil
        settledHere[id] = mark.before
        closedRecordOrder.removeAll { $0 == id }
        retiredRecordStamps[id] = nil
        closedTranscriptAsks.remove(id)
        askStatuses[id] = nil
        if actionNotice?.requestID == id { actionNotice = nil }
        return true
    }

    /// Records that this session settled the ask as of `record`, or as of the
    /// newest copy it holds when no record is given. When it holds no copy at
    /// all, it can't tell a later round apart from the one it settled, so the
    /// ask stays closed for the rest of the session.
    ///
    /// `gone` says that its computer no longer has the ask, and nothing more
    /// is known about how it ended.
    ///
    /// A question that lies with another Fonso is never marked. The person
    /// can't settle it, and a mark would keep it closed if that Fonso later
    /// passes it on to the person.
    private func markSettled(_ requestID: String, as record: AskRequest? = nil, gone: Bool = false) {
        guard !isWithAnotherFonso(requestID) else { return }
        if !gone {
            goneMarks[requestID] = nil
        } else if !isSettledHere(requestID) {
            goneMarks[requestID] = GoneMark(
                computer: askComputers[requestID] ?? pushOrigins[requestID] ?? 0, before: settledHere[requestID])
        }
        var copy = (record ?? newestCopy(of: requestID)).map(SettledCopy.init)
            ?? SettledCopy(revision: .max, round: .max)
        if let previous = settledHere[requestID] {
            copy.revision = max(copy.revision, previous.revision)
            copy.round = max(copy.round, previous.round)
        }
        settledHere[requestID] = copy
        questionClosed(requestID)
    }

    /// Remembers whether an answer that failed certainly never left the phone,
    /// for the line about the notes that went ahead of it.
    private func noteFailedAnswer(_ error: any Error, requestID: String) {
        if noteSends[requestID] != nil { noteSends[requestID]?.answerStayedHere = error.provedNotSent }
    }

    /// The newest copy of an ask this session holds: the live record or the
    /// pending list's row.
    private func newestCopy(of requestID: String) -> AskRequest? {
        let copies = [liveRecords[requestID]?.record, asks.first { $0.requestID == requestID }].compactMap { $0 }
        return copies.max { ($0.revision ?? 1, $0.round ?? 0) < ($1.revision ?? 1, $1.round ?? 0) }
    }

    /// Whether this session settled this copy of the ask, or a newer one.
    private func isSettledHere(_ record: AskRequest) -> Bool {
        guard let settled = settledHere[record.requestID] else { return false }
        // Settled without a copy to go by, which covers every revision. An open
        // one that says how it had ended was opened again since.
        if settled.revision == .max, record.isPending, record.previous != nil { return false }
        return settled.covers(record)
    }

    /// Whether this session settled this copy of the ask, or a newer one, and
    /// knows which copy it settled. A settle recorded with no copy held covers
    /// every copy (`markSettled`), so it says nothing about which one was
    /// settled, and a list read doesn't leave the ask out for it.
    private func isSettledCopyHere(_ record: AskRequest) -> Bool {
        guard let settled = settledHere[record.requestID], settled.revision != .max else { return false }
        return settled.covers(record)
    }

    /// Settles an ask: marks it (`markSettled`), drops it from the pending
    /// list, and tells an owner holding its own list (`onAskSettled`). An
    /// ask the reader answered or dismissed, or that was settled elsewhere,
    /// leaves every list as soon as the phone knows, not when the list is
    /// next read.
    private func settle(_ requestID: String, as record: AskRequest? = nil, gone: Bool = false) {
        markSettled(requestID, as: record, gone: gone)
        askStatuses[requestID] = nil
        if liveRecords[requestID] != nil { retainClosedRecord(requestID) }
        asks.removeAll { $0.requestID == requestID }
        handInAll()
        onAskSettled?(requestID)
    }

    /// Whether this session settled the newest copy of the ask it holds.
    private func isSettledHere(_ requestID: String) -> Bool {
        guard settledHere[requestID] != nil else { return false }
        guard let newest = newestCopy(of: requestID) else { return true }
        return isSettledHere(newest)
    }
    /// Requests whose answer or dismissal has left this device and not yet
    /// returned. The daemon records the settle and announces it — by push and
    /// by the next list poll — while the reply is still on its way back, so
    /// the pipeline can observe this device's own settle before
    /// `settledHere` learns of it and announce it as news from
    /// elsewhere. Membership starts before the wire call and ends with it.
    private var settlingRequestIDs = Set<String>()
    private struct LocalClarification: Hashable {
        let text: String
        let atMs: Int64
    }
    /// Don't announce the reader's own clarification as a new reply on the next read.
    private var localClarifications: [String: Set<LocalClarification>] = [:]
    /// The last question sent for each ask until its thread comes back.
    private var questionsAway: [String: LocalClarification] = [:]
    /// Answers sent from here that the computer recorded, by request id.
    private var recordedAnswers: [String: String] = [:]
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    private let sleep: @MainActor (Duration) async -> Void
    /// Waits between tries of a change that a computer couldn't take yet
    /// (`StoreBusyRetry`).
    private let changeSleep: @Sendable (Duration) async throws -> Void
    /// The name of the Fonso an ask belongs to, when the phone knows it.
    @ObservationIgnored var fonsoName: @MainActor (AskRequest) -> String? = { AskAsker.fonsoName($0, in: .shared) }

    /// Invoked after a successfully recorded answer (once the pending list has
    /// been re-read). Lets an owning snapshot — e.g. the Projects surface, which
    /// reuses this model as its answer engine — refresh its own derived state so
    /// badges and scoped lists stay consistent without a second poll waiting to
    /// fire. Nil for standalone use (the Asks tab leaves it unset).
    var onAnswerRecorded: (@MainActor () async -> Void)?

    convenience init(client: any ManagementClient,
                     sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                     askDrafts: AskDraftStore = AskDraftStore()) {
        self.init(clients: [client], sleep: sleep, askDrafts: askDrafts)
    }

    /// `clients` holds every paired computer's client, and at least one.
    /// `noticeReadGap` is the shortest time between two reads that asks
    /// notices start on one computer. It defaults to the regular poll's
    /// interval (`NoticeReadPacer`).
    init(clients: [any ManagementClient], joined: JoinedLists? = nil,
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         now: @escaping @Sendable () -> Date = { Date() },
         readSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         noticeReadGap: Duration = PollCadence.active,
         attachmentCache: AskAttachmentCache = AskAttachmentCache(), askDrafts: AskDraftStore = AskDraftStore(),
         changeSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        precondition(!clients.isEmpty, "the ask engine needs a computer to read")
        self.attachmentCache = attachmentCache
        self.askDrafts = askDrafts
        noticeReads = NoticeReadPacer(gap: noticeReadGap)
        self.clients = clients
        self.lastReads = Array(repeating: nil, count: clients.count)
        self.joined = joined ?? JoinedLists(clients: clients)
        self.listReads = ComputerReadBatch(count: clients.count, now: now, sleep: readSleep)
        self.sleep = sleep
        self.changeSleep = changeSleep
        self.now = now
        self.joined.observe { [weak self] news in
            // A Fonso has moved, for example, so another computer's copy counts.
            guard let self, news.questions != nil, !isHandingIn else { return }
            if case let .success(page) = mergedPendingAsks() { applyListPage(page, parkingReadOn: nil) }
        }
    }

    deinit { pollTask?.cancel() }

    // MARK: Polling

    /// Starts the foreground poll loop. Runs until `stopPolling` (scene backgrounded
    /// or view gone); re-entrant calls restart the loop with an immediate refresh.
    @discardableResult
    func startPolling(interval: Duration = .seconds(5)) -> Task<Void, Never> {
        pollTask?.cancel()
        let sleep = sleep
        let task = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                _ = await ManagementReadPriority.withBackground { await self?.refresh(fresh: false) }
                guard !Task.isCancelled else { return }
                await sleep(interval)
            }
        }
        pollTask = task
        return task
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    @discardableResult
    func refresh(fresh: Bool = true) async -> Bool {
        switch await readPendingAsks(fresh: fresh) {
        case .success:
            return true
        case .failure:
            // Reached only when no computer's list could be read. It isn't
            // written to `status`: an open ask page shows `status` as the
            // outcome of what the reader did there, so a list read failing
            // right after a successful answer would show under "Answer sent."
            // as if the answer had failed. `readPendingAsks` counts the
            // failure per computer instead (`staleAskLists`).
            return false
        }
    }

    private func applyListPage(_ page: MergedAskListPage, parkingReadOn computer: Int?) {
        listPagesAppliedForTesting += 1
        // A read sent before this device's answer or dismissal reached the
        // computer can still list that ask. Listing it would bring back, until
        // the next read, a row the reader has just settled, so a copy settled
        // here is left out. A newer revision or round, such as a form's
        // follow-up round, is listed (`SettledCopy.covers`).
        var page = page
        page.asks.removeAll { isSettledCopyHere($0) }
        // A list row is another server observation. Merge it on its server
        // timestamps so an open detail advances without letting arrival order win.
        for record in page.asks {
            applyLiveRecord(record, updatePendingRow: false,
                            acceptsParkingMark: computer != nil && page.computerByAsk[record.requestID] == computer)
        }
        asks = page.asks.map { liveRecords[$0.requestID]?.record ?? $0 }
        unreadable = page.unreadable
        reviews.news.place(Dictionary(asks.compactMap { ask in
            attachmentClient(for: ask.requestID).computerID.map { (ask.requestID, $0) }
        }, uniquingKeysWith: { first, _ in first }))
        status = .live
        onListChange?(page)
    }

    /// Says on the question's page what went wrong there.
    func showNotice(_ text: String, on requestID: String) {
        actionNotice = ScopedAskNotice(requestID: requestID, text: text)
    }

    /// Every paired computer's pending asks as one list, or the failure when
    /// no computer could be read.
    ///
    /// The shared rules make it (`JoinedLists`): an ask that two computers list is in it once, a computer that can't be read keeps
    /// its last list, and an ask whose Fonso is just moving stays until the new computer has delivered its own.
    ///
    /// After the watch reports a change, keep polling until a list read
    /// started after that report succeeds. A deliberate refresh reads every computer.
    func readPendingAsks(fresh: Bool = false) async -> Result<MergedAskListPage, Error> {
        startListReads(fresh: fresh, computers: fresh ? Array(clients.indices) : clients.indices.filter {
            !watches.isOpen($0) || (watches.coverage.needsRead($0) && !noticeReads.isWaiting($0))
        })
        await listReads.wait(untilStuck: !fresh)
        // Each list poll also starts a lookup for every lost call that has
        // none running yet; a later poll tries again while one stays unknown.
        resolveAwaitedOutcomesInBackground()
        return mergedPendingAsks()
    }

    private func startListReads(fresh: Bool, computers: [Int]) {
        let clients = self.clients, joined = self.joined
        let willDecode = willDecodeListForTesting
        let coverage = watches.coverage
        // Decode away from the UI actor, then publish each computer's page
        // without waiting for computers still connecting.
        listReads.start(fresh: fresh, computers: computers, read: { index in
            let reading = joined.beginsQuestions(of: index)
            let data = try await clients[index].call(
                method: FedOperation.askListPendingForUser.rawValue, params: AskReadFeatures.params)
            return .init(page: try await AskListPage.decodeOffMain(reply: data, willDecode: willDecode), reading: reading)
        }, receive: { [weak self] index, reply in
            guard let self else { return }
            switch reply {
            case let .success(read):
                self.listFailureStreaks[index] = 0
                self.listsEverRead.insert(index)
                self.watches.coverage.answered(index, through: coverage.pendingHint(index))
                // The computer answered, so a watch that found no usable
                // session may open now.
                self.watches.computerAnswered(index)
                self.newestReading[index] = read.reading
                if self.mayBeMoving(in: read.page, of: index) {
                    Task { await self.takeOncePlacesAreKnown(read, from: index) }
                } else {
                    self.take(read, from: index)
                }
            case let .failure(error):
                if !error.isCancellation {
                    self.listFailureStreaks[index, default: 0] += 1
                    self.joined.wasRead(.questions, of: index)
                }
                if case let .success(page) = self.mergedPendingAsks() { self.applyListPage(page, parkingReadOn: nil) }
            }
        })
    }

    private func take(_ read: ListRead, from index: Int) {
        // A question that opens again has to reach the list, even
        // when this computer listed it all along. The same goes for
        // one that lay with another Fonso and is the person's now.
        let reopened = read.page.asks.filter {
            let passedOn = belongsToPerson($0)
            return reopenGone($0, on: index) || passedOn
        }
        let isSame = reopened.isEmpty && lastReads[index]?.page == read.page && !read.page.asks.contains { record in
            guard askComputers[record.requestID] == index,
                  let held = liveRecord(for: record.requestID), held.isPending,
                  (held.revision ?? 1) == (record.revision ?? 1) else { return false }
            return record.keptForLater != held.keptForLater
        }
        for record in lastReads[index]?.page.asks ?? [] { keptRecords[record.requestID] = record }
        lastReads[index] = read
        let before = joined.questions
        handIn(index)
        defer { joined.wasRead(.questions, of: index) }
        guard !isSame || joined.questions != before else {
            onUnchangedListRead?()
            return
        }
        if case let .success(page) = mergedPendingAsks() { applyListPage(page, parkingReadOn: index) }
    }

    /// Tells the common list which of a computer's questions wait for the person. One that was settled here isn't among them, even when
    /// its computer still lists it.
    private func handIn(_ index: Int) {
        guard let read = lastReads[index] else { return }
        isHandingIn = true
        defer { isHandingIn = false }
        let asks = read.page.asks.filter { !isWithAnotherFonso($0.requestID) && !isSettledCopyHere($0) }
        let rows = asks.map { record in
            OneList.Question(
                id: record.requestID, revision: Int64(record.revision ?? 1) << 16 + Int64(record.round ?? 0),
                asker: record.askerAgentID, head: fonso(head: record.headAgentId, session: record.askerSessionID),
                stops: record.blocking == true, readable: true, counts: record.appParkMark == nil, askedAt: record.askedAt)
        } + read.page.unreadable.map { row in
            OneList.Question(id: row.id, revision: 0, asker: nil, head: fonso(head: row.headAgentID, session: row.askerSessionID),
                             stops: false, readable: false, counts: true, askedAt: nil)
        }
        joined.hears([(index, .questions(reading: read.reading, rows: rows))])
    }

    private func handInAll() { for index in clients.indices { handIn(index) } }

    private func fonso(head: String?, session: String?) -> String? {
        if let head, !head.isEmpty { return head }
        return session.flatMap(fonsoOfChat)
    }

    /// A question can go from its computer's list because its Fonso is moving. The common list keeps it only if it has heard of the move by
    /// then, and the open page of the question with it.
    private func mayBeMoving(in page: AskListPage, of index: Int) -> Bool {
        guard clients.count > 1, refreshPlaces != nil else { return false }
        let listed = Set(page.asks.map(\.requestID))
        return joined.questions.contains {
            $0.listed && $0.readable && joined.index(of: $0.computer) == index && !listed.contains($0.question) && !isSettledHere($0.question)
        }
    }

    private func takeOncePlacesAreKnown(_ read: ListRead, from index: Int) async {
        let places = Task { await refreshPlaces?() }
        let limit = Task {
            try? await Task.sleep(for: .seconds(2))
            places.cancel()
        }
        await places.value
        limit.cancel()
        // A newer list has come meanwhile.
        guard newestReading[index] == read.reading else { return }
        take(read, from: index)
    }

    // MARK: Watches

    /// Keeps each computer's asks watch open while the calling task (the home
    /// screen's, while the app is in the foreground) runs, and cancels them
    /// when it ends.
    ///
    /// A notice is a hint, never data: it starts one fresh read of that
    /// computer's asks, which supersedes any read still in flight, so every
    /// change still reaches the list through a read. Those reads are paced to
    /// the regular poll's interval (`NoticeReadPacer`). The watch opens without
    /// a cursor, so its first notice is a `resync` that asks for that read.
    func runWatches() async {
        await watches.run(Array(clients.indices)) { index, openChanged in
            makeWatchLoop(index, openChanged: openChanged)
        }
        noticeReads.cancel()
    }

    /// Lets every asks watch that has gone back to polling try again. Sent
    /// when the home section changes.
    func retryWatches() {
        watches.retry()
    }

    private func makeWatchLoop(_ index: Int, openChanged: @escaping WatchLoop.OpenChanged) -> WatchLoop {
        let now = self.now
        return WatchLoop(client: clients[index], request: {
            (FedOperation.askWatchPendingForUser.rawValue, AskReadFeatures.params)
        }, apply: { [weak self] body in
            let notice = try JSONDecoder().decode(CoreListWatchNotice.self, from: body)
            guard notice.isKnown else {
                throw ManagementCallError(message: "asks watch sent a \(notice.kind) notice")
            }
            guard let self else { return }
            watches.coverage.noticed(index)
            noticeReads.noticed(index) { [weak self] in
                guard let self, watches.coverage.pendingHint(index) != nil else { return }
                startListReads(fresh: true, computers: [index])
            }
        }, openChanged: openChanged, now: { now() })
    }

    private enum PendingListsError: Error { case neverRead }

    private func mergedPendingAsks() -> Result<MergedAskListPage, Error> {
        if listReads.failures.count == clients.count, let failure = listReads.failures.values.first {
            return .failure(failure)
        }
        // An open watch can make the poll skip a computer before its first
        // list arrives. No page yet is unknown, not an authoritative empty list.
        guard lastReads.contains(where: { $0 != nil }) else {
            return .failure(PendingListsError.neverRead)
        }
        let records = lastReads.map { read in
            Dictionary((read?.page.asks ?? []).map { ($0.requestID, $0) }, uniquingKeysWith: { first, _ in first })
        }
        var asks: [AskRequest] = [], unreadable: [UnreadableAskRow] = [], computers: [String: Int] = [:]
        var kept: [String: AskRequest] = [:]
        for row in joined.questions {
            guard let index = joined.index(of: row.computer) else { continue }
            guard row.readable else {
                if let found = lastReads[index]?.page.unreadable.first(where: { $0.id == row.question }) { unreadable.append(found) }
                continue
            }
            // A computer lists only the person's own questions, and each list that arrives says so (`belongsToPerson`). So one that lies
            // with another Fonso is from a list older than the read that said it.
            guard !isWithAnotherFonso(row.question), let record = records[index][row.question] ?? keptRecords[row.question] else { continue }
            if !row.listed { kept[row.question] = record }
            asks.append(record)
            computers[row.question] = index
            // A page that still lists a copy settled here is older than the
            // settle, so it doesn't say where the question is now.
            if askComputers[row.question] == nil || !isSettledCopyHere(record) { noteComputer(index, listing: row.question) }
        }
        keptRecords = kept
        return .success(MergedAskListPage(
            asks: asks, unreadable: unreadable, coveredComputers: Set(lastReads.indices.filter { lastReads[$0] != nil }),
            computerByAsk: computers))
    }

    private func noteComputer(_ index: Int, listing requestID: String) {
        askComputers[requestID] = index
        if let id = clients[index].computerID { askDrafts.follow(requestID, to: id) }
    }

    /// Reads one ask from whichever computer has it, and remembers that
    /// computer for the ask's answer and re-reads.
    ///
    /// The computer that listed the ask is asked first, then the others, since
    /// an ask moves with its agent. An ask no computer has listed yet is asked
    /// of the computer whose notification named it first (`notePushOrigin`).
    /// Nil means every computer answered that it has no such ask; when one
    /// couldn't be read the question stays open, so its error is thrown
    /// instead.
    func lookUpRecord(requestID: String) async throws -> AskRequest? {
        // The open page's poll reads through here, so it also starts a lookup
        // for this ask's lost call when none is running yet; a later poll
        // tries again while the outcome stays unknown.
        resolveAwaitedOutcomesInBackground(only: requestID)
        return try await readRecord(requestID: requestID)
    }

    /// `lookUpRecord` without asking again about a lost call.
    private func readRecord(requestID: String) async throws -> AskRequest? {
        let found = await lookUp(requestID: requestID)
        if let record = found.record {
            // The ask has now been checked, so an earlier failed check is over.
            if askStatuses[requestID] == .failed(AskPageFailure.checkFailed) { askStatuses[requestID] = nil }
            return record
        }
        if let failure = found.failures.first { throw failure.error }
        return nil
    }

    /// The lookup behind `lookUpRecord`, keeping which computers couldn't be
    /// read, in the order they were asked.
    private func lookUp(
        requestID: String
    ) async -> (record: AskRequest?, failures: [(computer: Int, error: Error)]) {
        let first = askComputers[requestID] ?? pushOrigins[requestID] ?? 0
        let startingMark = liveRecord(for: requestID)?.keptForLater
        var failures: [(computer: Int, error: Error)] = []
        for index in [first] + clients.indices.filter({ $0 != first }) {
            do {
                if var record = try await readAskWithDecision(requestID, on: clients[index]) {
                    // A read already in flight must not undo a mark that landed
                    // in the pending list or in a parking reply meanwhile.
                    if let held = liveRecord(for: requestID), held.keptForLater != startingMark,
                       held.isPending, record.isPending, (held.revision ?? 1) == (record.revision ?? 1) {
                        record.keptForLater = held.keptForLater
                    }
                    askComputers[requestID] = index
                    reopenGone(record, on: index)
                    return (record, failures)
                }
            } catch {
                failures.append((index, error))
            }
        }
        return (nil, failures)
    }

    /// What opening one ask by its id found, for a page opened from a
    /// notification or a link before any list has shown the ask.
    enum OpenOutcome {
        case found(AskRequest)
        /// Every paired computer answered that it has no such ask. `computer`
        /// is the one the ask was expected on, when the phone knows it.
        case gone(computer: Int?)
        /// No computer had the ask, and `computer` couldn't be read. It is the
        /// computer the ask was expected on when that one failed, or the only
        /// one that failed; nil when several failed and none was expected.
        case unreachable(computer: Int?)
        /// As `unreachable`, for a computer that answers but offers no asks
        /// because it hasn't confirmed this app.
        case unconfirmed(computer: Int?)
    }

    /// Opens one ask by its id. Unlike `loadDetail`, it tells a computer that
    /// can't be reached apart from one that no longer has the ask, so the
    /// page doesn't call an ask withdrawn while its computer is offline.
    func openRecord(requestID: String) async -> OpenOutcome {
        let expected = askComputers[requestID] ?? pushOrigins[requestID]
        let found = await lookUp(requestID: requestID)
        if let record = found.record {
            applyLiveRecord(record, acceptsParkingMark: true)
            return .found(liveRecord(for: requestID) ?? record)
        }
        let failed = found.failures.map(\.computer)
        guard !failed.isEmpty else {
            asks.removeAll { $0.requestID == requestID }
            return .gone(computer: expected ?? (clients.count == 1 ? 0 : nil))
        }
        let computer = expected.flatMap { failed.contains($0) ? $0 : nil } ?? (failed.count == 1 ? failed[0] : nil)
        let unconfirmed = found.failures.filter { computer == nil || $0.computer == computer }.allSatisfy {
            clients[$0.computer].hasNotConfirmedApp(after: $0.error)
        }
        return unconfirmed ? .unconfirmed(computer: computer) : .unreachable(computer: computer)
    }

    /// Records that a tapped notification from `computer`, an index into the
    /// paired computers' saved order, named the ask. A computer that has
    /// listed or served the ask still comes first, since an ask moves with its
    /// agent. An index outside the paired computers is ignored.
    func notePushOrigin(requestID: String, computer: Int) {
        guard clients.indices.contains(computer) else { return }
        pushOrigins[requestID] = computer
    }

    /// The client of the computer that listed or served an ask; the first
    /// computer's for an ask none has yet.
    private func client(for requestID: String) -> any ManagementClient {
        clients[askComputers[requestID] ?? 0]
    }

    /// The client that serves an ask's attachments: the computer the ask is on.
    func attachmentClient(for requestID: String) -> any ManagementClient {
        client(for: requestID)
    }

    /// Only a computer that listed or served the ask can carry out its proposal.
    func hireProposalSource(for requestID: String) -> (id: String, connection: HiringConnection)? {
        guard let index = askComputers[requestID], let id = clients[index].computerID else { return nil }
        return (id, HiringConnection(client: clients[index]))
    }

    /// Don't send a linked path to a computer that hasn't been identified as the ask's owner.
    func linkComputer(for requestID: String) -> Int? {
        askComputers[requestID] ?? (clients.count == 1 ? 0 : nil)
    }

    // MARK: Questions with another Fonso

    /// The Fonso each question lies with, for the ones that a read said are
    /// another Fonso's to answer. No list has them: the person can only read
    /// them, in the chat or on their page.
    private var recipients: [String: AskRecipient] = [:]
    /// Who answered each of those, by the Fonso's id.
    private var recipientAnswerers: [String: String] = [:]
    /// How often a list or a read has shown some question to be the person's,
    /// and at which count each one was last seen so.
    @ObservationIgnored private var personSightings = 0
    @ObservationIgnored private var lastSeenAsPersons: [String: Int] = [:]
    /// Questions that lay with another Fonso and were passed on to the person.
    @ObservationIgnored private var passedOn: Set<String> = []

    /// The Fonso a question lies with, or nil when it's the person's own.
    func recipient(of requestID: String) -> AskRecipient? { recipients[requestID] }

    /// The id of the Fonso that answered a question lying with another Fonso.
    func answererID(of requestID: String) -> String? { recipientAnswerers[requestID] }

    private func isWithAnotherFonso(_ requestID: String) -> Bool { recipients[requestID] != nil }

    /// Takes over what a read says about whose question it is.
    ///
    /// `start` is `personSightings` when the read was sent. A question goes from
    /// a Fonso to the person, and nothing in the record tells the copy before
    /// that from the one after it. So a slow read sent before the question was
    /// seen to be the person's doesn't take it away from them again.
    private func noteRecipient(in read: HireDecisionRead, readSince start: Int) {
        let id = read.ask.requestID
        guard let recipient = read.recipient else {
            belongsToPerson(read.ask)
            return
        }
        guard start >= lastSeenAsPersons[id, default: 0] else { return }
        if recipientAnswerers[id] != read.answeredBy { recipientAnswerers[id] = read.answeredBy }
        guard recipients[id] != recipient else { return }
        let isNew = recipients.updateValue(recipient, forKey: id) == nil
        guard isNew else { return }
        handInAll()
        // Anything begun here belongs to a question that isn't the person's.
        if armedAnswer?.requestID == id { armedAnswer = nil }
        if armedDismissal?.requestID == id { armedDismissal = nil }
        if armedForm?.requestID == id { armedForm = nil }
        if actionNotice?.requestID == id { actionNotice = nil }
        askStatuses[id] = nil
        guard asks.contains(where: { $0.requestID == id }) else { return }
        asks.removeAll { $0.requestID == id }
        onAskSettled?(id)
    }

    /// Notes that a list or a read has the question without another Fonso as
    /// its recipient. Returns whether it lay with one until now.
    ///
    /// It's then an ordinary question at once, as if it were seen for the
    /// first time. What was known of it before doesn't hold it back: the copy
    /// held has the same revision and time as the new one, which has the
    /// Fonso's note to the person, and a computer that said the question is
    /// gone has shown since that it isn't.
    @discardableResult
    private func belongsToPerson(_ record: AskRequest) -> Bool {
        let id = record.requestID
        personSightings += 1
        lastSeenAsPersons[id] = personSightings
        // Every list brings many rows. Writing for each would redraw all that
        // shows a recipient, so nothing is written for the ordinary ones.
        guard isWithAnotherFonso(id) else { return false }
        recipients[id] = nil
        recipientAnswerers[id] = nil
        passedOn.insert(id)
        if let mark = goneMarks.removeValue(forKey: id) { settledHere[id] = mark.before }
        closedTranscriptAsks.remove(id)
        closedRecordOrder.removeAll { $0 == id }
        retiredRecordStamps[id] = nil
        askStatuses[id] = nil
        liveRecords[id] = nil
        applyLiveRecord(record, acceptsParkingMark: true)
        syncFormDraft(with: record)
        return true
    }

    // MARK: Detail

    private var hireDecisionReads: [String: HireDecisionRead] = [:]
    @ObservationIgnored private var hireDecisionOrder: [String] = []
    private var localRetireRefusals: [String: HireRetireRefusal] = [:]

    func hireDecision(for ask: AskRequest) -> HireDecision? {
        guard let read = hireDecisionReads[ask.requestID], (read.ask.revision ?? 1) == (ask.revision ?? 1) else { return nil }
        return read.decision
    }

    func retireRefusal(for requestID: String) -> HireRetireRefusal? {
        let recorded = hireDecisionReads[requestID]?.refusal
        if let recorded, !recorded.reports.isEmpty { return recorded }
        return localRetireRefusals[requestID] ?? recorded
    }

    private func readAskWithDecision(_ requestID: String, on client: any ManagementClient) async throws -> AskRequest? {
        let start = personSightings
        guard let read = try await client.askWithHireDecision(requestID: requestID) else { return nil }
        let record = read.ask
        if record.requestID == requestID { noteRecipient(in: read, readSince: start) }
        guard record.requestID == requestID, record.purpose == HireDecision.purpose else { return record }
        if let held = hireDecisionReads[requestID]?.ask {
            let revision = record.revision ?? 1
            let heldRevision = held.revision ?? 1
            if revision < heldRevision || revision == heldRevision && (record.isPending && !held.isPending
                || record.resolution == nil && held.resolution != nil) { return record }
            if revision != heldRevision { localRetireRefusals[requestID] = nil }
        }
        if let resolution = record.resolution, resolution != "has_reports" { localRetireRefusals[requestID] = nil }
        hireDecisionReads[requestID] = read
        hireDecisionOrder.removeAll { $0 == requestID }
        hireDecisionOrder.append(requestID)
        if hireDecisionOrder.count > Self.closedRecordLimit {
            let oldest = hireDecisionOrder.removeFirst()
            hireDecisionReads[oldest] = nil
            localRetireRefusals[oldest] = nil
        }
        return record
    }

    private func showRetireRefusal(_ error: any Error, requestID: String) -> Bool {
        guard hireDecisionReads[requestID]?.decision?.action == "retire", error.managementCode == "has_reports" else { return false }
        localRetireRefusals[requestID] = HireRetireRefusal(detail: error.managementDetail)
        setStatus(.live, for: requestID)
        Haptics.play(.warning)
        return true
    }

    /// Reads the current record for one ask; nil means the server no longer has it,
    /// and the stale row is pruned from the list.
    ///
    /// This read is an ENRICHMENT: the row already carried everything the screen
    /// shows, and a fresher copy only guards against the ask having changed since
    /// the last poll. So a failure here must not be presented as a failure of the
    /// screen — every field remains correct, and answering is a different
    /// operation that is unaffected.
    func loadDetail(requestID: String) async -> AskRequest? {
        // Showing the page, or bringing it back to the foreground, looks up a
        // lost answer or dismissal for this ask, unless a lookup for it is
        // already running.
        await resolveAwaitedOutcome(requestID: requestID)
        do {
            if let detail = try await readRecord(requestID: requestID) {
                applyLiveRecord(detail, acceptsParkingMark: true)
                return liveRecord(for: requestID)
            }
            asks.removeAll { $0.requestID == requestID }
            askStatuses[requestID] = nil
            actionNotice = ScopedAskNotice(requestID: requestID, text: String(localized: .Asks.noticeAskGone))
            return nil
        } catch {
            // A device that is not granted this read gets the identical refusal
            // every time, so surfacing it puts a permanent error on a screen
            // where nothing is wrong. A transient failure still shows, because
            // then the displayed copy really may be stale.
            if ManagementCallError.isPermanentRefusal(error) == false,
               let failure = AskPageFailure.status(for: error, while: .check) {
                setStatus(failure, for: requestID)
            }
            return nil
        }
    }

    /// The state on this screen, or an already verified file from another open.
    func attachmentFetchState(
        requestID: String, ref: AskAttachmentRef
    ) -> AskAttachmentFetchState? {
        attachmentFetches[requestID]?[ref] ?? cachedAttachment(requestID: requestID, ref: ref).map { .loaded($0) }
    }

    private func cachedAttachment(requestID: String, ref: AskAttachmentRef) -> AskAttachmentPayload? {
        guard case let .artifact(id) = ref, let computer = client(for: requestID).computerID else { return nil }
        return attachmentCache.payload(computer: computer, artifact: id, requestID: requestID)
    }

    /// Fetches an attachment for a detail thumbnail or an opened reader. A success is retained
    /// for this screen; failures deliberately are not terminal so the same row
    /// can retry without pretending that no attachment exists.
    func fetchAttachment(requestID: String, ref: AskAttachmentRef) async {
        guard !attachmentCache.isRetired else { return }
        switch attachmentFetches[requestID]?[ref] {
        case .loading, .loaded, .refused:
            return
        case .failed, .none:
            break
        }
        let cached = cachedAttachment(requestID: requestID, ref: ref)
        let previousState = attachmentFetches[requestID]?[ref]
        let client = client(for: requestID)
        let token = UUID()
        attachmentFetchTokens[requestID, default: [:]][ref] = token
        if let cached {
            // The reader can use the cached file while its thumbnail is made.
            holdAttachment(cached, preview: nil, requestID: requestID, ref: ref)
            let preview = await Self.attachmentPreview(cached)
            guard attachmentFetchTokens[requestID]?[ref] == token, let preview else { return }
            attachmentPhotoPreviews[requestID, default: [:]][ref] = preview
            return
        }
        attachmentFetches[requestID, default: [:]][ref] = .loading
        do {
            let payload = try await fetchWholeAttachment(requestID: requestID, ref: ref, client: client)
            guard attachmentFetchTokens[requestID]?[ref] == token else { return }
            let preview = await Self.attachmentPreview(payload)
            guard attachmentFetchTokens[requestID]?[ref] == token else { return }
            if case let .artifact(id) = ref, let computer = client.computerID {
                attachmentCache.store(payload, computer: computer, artifact: id)
            }
            holdAttachment(payload, preview: preview, requestID: requestID, ref: ref)
        } catch {
            guard attachmentFetchTokens[requestID]?[ref] == token else { return }
            guard !error.isCancellation else {
                attachmentFetches[requestID, default: [:]][ref] = previousState
                return
            }
            let code = AskAttachmentFetchState.refusalCode(error)
            attachmentFetches[requestID, default: [:]][ref] =
                AskAttachmentFetchState.isPermanentRefusal(error) ? .refused(code) : .failed(code)
        }
    }

    private static func attachmentPreview(_ payload: AskAttachmentPayload) async -> Data? {
        guard AskDetailView.isImage(mime: payload.mime) else { return nil }
        return await Task.detached(priority: .utility) {
            guard let data = payload.data else { return nil as Data? }
            return AttachmentPreparer.thumbnail(for: data, mime: payload.mime)
        }.value
    }

    private func holdAttachment(_ payload: AskAttachmentPayload, preview: Data?, requestID: String, ref: AskAttachmentRef) {
        attachmentFetches[requestID, default: [:]][ref] = .loaded(payload)
        if let preview { attachmentPhotoPreviews[requestID, default: [:]][ref] = preview }
    }

    /// Prefers verified binary ranges, keeping the paged reader below for a
    /// computer that doesn't offer them. Both paths return a whole attachment
    /// or throw; the paging rules below apply to the older operation.
    ///
    /// The artifact arm serves 32 KiB per call, so a report, audit or picture
    /// of any length arrives in pages, each naming where the next begins.
    /// Reading one page and rendering it presented the first 32 KiB of a
    /// document as the document. A page that fails, or one that makes no
    /// progress, fails the whole fetch: a partial payload is never handed to
    /// the screen as loaded, because the reader cannot tell a truncated audit
    /// from a short one.
    ///
    /// Each page is its own read by offset, so once the first page gives the
    /// declared size and the page length, the rest are read a few at a time
    /// (`concurrentAttachmentPages`) rather than one after another: a 3 MB
    /// picture is about 90 pages, which took several seconds in a row on a
    /// phone. A page that comes back shorter than the first leaves a gap,
    /// which is then read on from page by page.
    private func fetchWholeAttachment(
        requestID: String, ref: AskAttachmentRef, client: any ManagementClient
    ) async throws -> AskAttachmentPayload {
        // The file of a question that lies with another Fonso is served only by
        // the paged operation, whose request can say that it's to be read only.
        if !isWithAnotherFonso(requestID), await client.isOperationAvailable(FedOperation.artifactReadRange.rawValue) {
            let file = try await ArtifactRangeReader.read(ref.address(requestID: requestID), client: client)
            return AskAttachmentPayload(
                requestID: requestID,
                index: { if case let .inline(index) = ref { return index }; return nil }(),
                artifactID: { if case let .artifact(id) = ref { return id }; return nil }(),
                title: file.stat.title, mime: file.stat.mime, byteCount: file.data.count,
                contentB64: file.data.base64EncodedString(), nextOffset: file.data.count,
                sha256: file.stat.sha256)
        }
        // Availability belongs to this attachment's computer: another paired
        // computer may still run a prefrontal that only serves the paged operation.
        let first = try await client.askAttachmentContent(requestID: requestID, ref: ref)
        guard first.isPartial, let firstEnd = first.nextOffset else { return first }
        // Without a declared size the phone can't know where the document
        // ends, so it can't tell a whole one from a cut one.
        guard let total = first.byteCount, let head = first.data, !head.isEmpty, head.count == firstEnd else {
            throw ManagementCallError(message: "the attachment did not finish loading")
        }
        guard total <= Self.maximumAttachmentBytes else {
            throw ArtifactReadError.tooLarge(size: total)
        }
        // A first page so short that the document would take more reads than
        // allowed is a computer handing out a few bytes at a time.
        guard (total + firstEnd - 1) / firstEnd <= Self.maximumAttachmentReads(for: total) else {
            throw ManagementCallError(message: "the attachment did not finish loading")
        }

        let pages = try await Self.readPages(
            from: firstEnd, step: firstEnd, upTo: total, requestID: requestID, ref: ref, client: client)
        var data = head
        var offset = firstEnd
        var reads = 1 + pages.count
        while offset < total {
            if let held = pages[offset] {
                data += held
                offset += held.count
                continue
            }
            // A page came back shorter than the first, leaving a gap before
            // the next one read: read on from here.
            reads += 1
            guard reads <= Self.maximumAttachmentReads(for: total) else {
                throw ManagementCallError(message: "the attachment did not finish loading")
            }
            let page = try await client.askAttachmentContent(requestID: requestID, ref: ref, offset: offset)
            guard let bytes = page.data, !bytes.isEmpty, page.nextOffset == offset + bytes.count else {
                throw ManagementCallError(message: "the attachment did not finish loading")
            }
            data += bytes
            offset += bytes.count
        }
        guard data.count == total else {
            throw ManagementCallError(message: "the attachment did not finish loading")
        }
        return AskAttachmentPayload(
            requestID: first.requestID, index: first.index, artifactID: first.artifactID,
            title: first.title, mime: first.mime, byteCount: total,
            contentB64: data.base64EncodedString(), nextOffset: total)
    }

    /// Reads the pages after the first, `step` bytes apart, keeping at most
    /// `concurrentAttachmentPages` reads out at once. Returns each page's
    /// bytes by the offset it starts at. A page that makes no progress, or
    /// names a next offset that isn't where its bytes end, fails the read.
    private nonisolated static func readPages(
        from start: Int, step: Int, upTo total: Int, requestID: String, ref: AskAttachmentRef,
        client: any ManagementClient
    ) async throws -> [Int: Data] {
        var pending = Array(stride(from: start, to: total, by: step).reversed())
        var pages: [Int: Data] = [:]
        try await withThrowingTaskGroup(of: (Int, AskAttachmentPayload).self) { group in
            func launch() {
                guard let offset = pending.popLast() else { return }
                group.addTask {
                    (offset, try await client.askAttachmentContent(requestID: requestID, ref: ref, offset: offset))
                }
            }
            for _ in 0..<concurrentAttachmentPages { launch() }
            while let (offset, page) = try await group.next() {
                guard let bytes = page.data, !bytes.isEmpty, page.nextOffset == offset + bytes.count else {
                    throw ManagementCallError(message: "the attachment did not finish loading")
                }
                pages[offset] = bytes
                launch()
            }
        }
        return pages
    }

    /// The largest attachment the phone reads in pages. An attachment that
    /// arrives whole in one reply isn't checked against it, since it's already
    /// in memory. Prefrontal's own limit is far higher (its artifact store's, 1 GiB
    /// by default), so this is the phone's: the same 20 MiB as the largest
    /// attachment the phone sends, which keeps a whole document comfortably in
    /// memory.
    nonisolated static let maximumAttachmentBytes = 20 * 1_048_576

    /// How many page reads one attachment may be out at once.
    nonisolated static let concurrentAttachmentPages = 6

    /// The most reads one attachment may take: one per 4 KiB of its size,
    /// and never fewer than 64. Prefrontal serves 32 KiB pages, so this leaves room
    /// for pages far smaller than promised while still stopping a computer
    /// that hands out a few bytes at a time.
    nonisolated static func maximumAttachmentReads(for byteCount: Int) -> Int {
        max(64, byteCount / 4_096 + 2)
    }

    /// Drops attachment payloads as a detail disappears. Clearing the request
    /// tokens also makes any in-flight completion stale, which keeps an old screen
    /// from restoring bytes after it has gone away.
    func clearAttachmentFetches(requestID: String) {
        attachmentFetches[requestID] = nil
        attachmentFetchTokens[requestID] = nil
        attachmentPhotoPreviews[requestID] = nil
    }

    func retireAttachmentCache() {
        attachmentCache.retire()
        attachmentFetchTokens.removeAll()
        attachmentFetches.removeAll()
        attachmentPhotoPreviews.removeAll()
    }

    // MARK: Live updates
    //
    // Applied by the event pipeline — and by this screen's own actions, which
    // are fetched state too. Nothing applied here ever came out of a push
    // payload: an event triggers a refetch, and the refetched record is what
    // lands.

    /// One fetched record and the stamp it was merged on.
    struct StampedRecord: Equatable {
        let record: AskRequest
        let stamp: Int64
    }

    /// The freshest fetched record per ask. The detail screen reads this before
    /// its own copy, which is how a change learned by the pipeline refreshes a
    /// screen in place.
    private(set) var liveRecords: [String: StampedRecord] = [:]
    private(set) var closedTranscriptAsks: Set<String> = []
    private var readingTranscriptAsks: Set<String> = []

    /// Reads a question for its card in a chat. One that is open with another
    /// Fonso is in no list and no watch, so each request reads it again.
    func resolveTranscriptAsk(_ id: String) async {
        let held = liveRecord(for: id)
        guard held == nil || isWithAnotherFonso(id) && held?.isPending == true, !closedTranscriptAsks.contains(id),
              readingTranscriptAsks.insert(id).inserted else { return }
        defer { readingTranscriptAsks.remove(id) }
        do {
            if let record = try await lookUpRecord(requestID: id) {
                // A transcript card asks for this record by name. If the store
                // released it to stay within its closed-record limit, the stamp
                // kept for it would turn away the same record when read again,
                // and the card would keep reading forever. A read made for a card
                // on screen takes the record back.
                retiredRecordStamps[id] = nil
                applyLiveRecord(record)
            } else if liveRecord(for: id) == nil {
                closedTranscriptAsks.insert(id)
            }
        } catch {
            // A failed read doesn't show whether the ask still exists, so the
            // card isn't marked closed and the next request for it reads again.
        }
    }

    private struct RecordStamp {
        let revision: Int
        let time: Int64
    }
    /// Closed records are useful for revisiting recent asks, but their thread
    /// and attachments needn't stay in memory for every ask this app has seen.
    private static let closedRecordLimit = 128
    @ObservationIgnored private var closedRecordOrder: [String] = []
    @ObservationIgnored private var retiredRecordStamps: [String: RecordStamp] = [:]
    @ObservationIgnored private var focusedLiveRequest: String?

    func pinLiveRecord(_ requestID: String?) {
        focusedLiveRequest = requestID
        trimClosedRecords()
    }

    private func retainClosedRecord(_ requestID: String) {
        closedRecordOrder.removeAll { $0 == requestID }
        closedRecordOrder.append(requestID)
        trimClosedRecords()
    }

    private func trimClosedRecords() {
        while closedRecordOrder.count > Self.closedRecordLimit,
              let index = closedRecordOrder.firstIndex(where: { $0 != focusedLiveRequest }) {
            let id = closedRecordOrder.remove(at: index)
            guard let held = liveRecords.removeValue(forKey: id) else { continue }
            retiredRecordStamps[id] = RecordStamp(revision: held.record.revision ?? 1, time: held.stamp)
        }
    }

    /// Set when the pipeline learns the focused ask is gone; the detail screen
    /// observes this and leaves.
    private(set) var goneAsk: AskGone?

    /// Drafts preserved by an auto-leave, keyed by the ask they were typed for.

    func liveRecord(for requestID: String) -> AskRequest? {
        liveRecords[requestID]?.record
    }

    /// Navigation may retain an older request while polling updates the store.
    /// Compare the opened request, fetched detail, and live record to choose the newest.
    func currentRecord(opened: AskRequest, detail: AskRequest?) -> AskRequest {
        let shown = StampedRecord(record: opened, stamp: LiveEventStamp.of(opened))
        let held = liveRecords[opened.requestID]
        // Passing a question on to the person changes its context but neither
        // its revision nor its time. Between two such equal copies the held one
        // is right, and the page may have been opened with the older one.
        var newest = passedOn.contains(opened.requestID) ? held ?? shown : shown
        for candidate in [shown, detail.map { StampedRecord(record: $0, stamp: LiveEventStamp.of($0)) },
                          held].compactMap({ $0 }) {
            newest = Self.reconciled(candidate, with: newest)
        }
        return Self.withParking(from: held?.record, in: newest).record
    }

    /// Whether this session already settled an ask — here or observed by the
    /// pipeline. The poll diff uses this to stay silent about settles it did
    /// not cause news of. A question that lies with another Fonso is silent,
    /// too, for as long as it does: how it goes on is no news for the person.
    func isLocallyCompleted(_ requestID: String) -> Bool {
        // A lost call is still being reconciled, so a settle seen meanwhile
        // is not announced as a separate event: it may well be this device's
        // own answer arriving.
        isSettledHere(requestID) || settlingRequestIDs.contains(requestID) || isAwaitingOutcome(requestID)
            || isWithAnotherFonso(requestID)
    }

    /// Whether this device authored activity on an ask this session.
    func hasLocalActivity(_ requestID: String) -> Bool {
        localClarifications[requestID]?.isEmpty == false
    }

    func isLocalClarification(_ entry: AskThreadEntry, requestID: String) -> Bool {
        entry.who == "user" && localClarifications[requestID]?.contains(
            LocalClarification(text: entry.text, atMs: entry.atMs)) == true
    }

    /// Prefer a higher revision even when server timestamps disagree. Within a
    /// revision, use the newest timestamp rather than fetch arrival time, so a
    /// slower read cannot overwrite a newer one. Clarification receipts can arrive
    /// without changing the ask's timestamp, so they merge separately.
    func applyLiveRecord(_ incoming: AskRequest, stamp: Int64? = nil, updatePendingRow: Bool = true,
                         acceptsParkingMark: Bool = false) {
        let candidate = StampedRecord(record: incoming, stamp: max(stamp ?? .min, LiveEventStamp.of(incoming)))
        let existing = liveRecords[incoming.requestID]
        let merged = existing.map { Self.reconciled(candidate, with: $0) } ?? candidate
        let next = Self.withParking(from: acceptsParkingMark ? incoming : existing?.record, in: merged)
        let record = next.record, stamp = next.stamp
        if let existing, stamp == existing.stamp, record == existing.record { return }
        if let retired = retiredRecordStamps[record.requestID] {
            let revision = record.revision ?? 1
            guard revision > retired.revision || (revision == retired.revision && stamp > retired.time) else { return }
            retiredRecordStamps[record.requestID] = nil
        }
        if let existing, (record.revision ?? 1) > (existing.record.revision ?? 1) {
            dropInlineAttachmentFetches(requestID: record.requestID)
        }
        if let existing, (record.round ?? 0) > (existing.record.round ?? 0) { dropPhotosOfEarlierRound(record.requestID) }
        liveRecords[record.requestID] = next
        // A line about an attempt on the open ask says nothing about a closed one.
        if !record.isPending, existing?.record.isPending != false { askStatuses[record.requestID] = nil }
        // A question with another Fonso is held only to be read, as a closed one is.
        if !record.isPending || isSettledHere(record) || isWithAnotherFonso(record.requestID) {
            retainClosedRecord(record.requestID)
        } else if existing?.record.isPending == false || settledHere[record.requestID] != nil {
            closedRecordOrder.removeAll { $0 == record.requestID }
        }
        // Keep the pending row current too, so list rows and badges read the
        // same truth the detail does.
        if updatePendingRow, record.isPending,
           let index = asks.firstIndex(where: { $0.requestID == record.requestID }) {
            asks[index] = record
        }
        // A follow-up round reopened an ask answered here. The note about the
        // earlier answer no longer describes the page.
        if record.isPending, settledHere[record.requestID] != nil, !isSettledHere(record),
           actionNotice?.requestID == record.requestID {
            actionNotice = nil
        }
    }

    /// Forgets the inline attachment bytes held for an ask when a newer
    /// revision arrives.
    ///
    /// An update can replace an ask's inline attachments wholesale, so a new
    /// file can sit at an index that held a different one before, and bytes
    /// cached by index would show the old file under the new name. Artifact
    /// payloads are kept: an artifact id always names the same content.
    /// Clearing the token too makes a fetch started under the old revision
    /// land nowhere when it finishes.
    private func dropInlineAttachmentFetches(requestID: String) {
        for ref in Array(attachmentFetches[requestID, default: [:]].keys) + Array(attachmentFetchTokens[requestID, default: [:]].keys) {
            guard case .inline = ref else { continue }
            attachmentFetches[requestID]?[ref] = nil
            attachmentFetchTokens[requestID]?[ref] = nil
        }
    }

    private static func isNewer(_ record: AskRequest, stamp: Int64, than existing: StampedRecord) -> Bool {
        let revision = record.revision ?? 1
        let existingRevision = existing.record.revision ?? 1
        if revision != existingRevision { return revision > existingRevision }
        return stamp > existing.stamp
    }

    private static func withParking(from source: AskRequest?, in held: StampedRecord) -> StampedRecord {
        // Parking changes neither the revision nor the ask's update time. An
        // accepted read or mutation can change just this field, including to nil.
        guard let source, source.isPending, held.record.isPending,
              (source.revision ?? 1) == (held.record.revision ?? 1), source.keptForLater != held.record.keptForLater else { return held }
        var record = held.record
        record.keptForLater = source.keptForLater
        return StampedRecord(record: record, stamp: held.stamp)
    }

    private static func reconciled(_ candidate: StampedRecord, with held: StampedRecord) -> StampedRecord {
        let takeCandidate = isNewer(candidate.record, stamp: candidate.stamp, than: held)
        let winner = takeCandidate ? candidate : held
        let other = takeCandidate ? held : candidate
        guard var thread = winner.record.thread, let otherThread = other.record.thread else { return winner }
        var changed = false
        // Two turns can have the same words and time. Keep a receipt only for
        // the unchanged entry at the same position in the thread.
        for index in 0..<min(thread.count, otherThread.count) {
            guard let receipt = otherThread[index].deliveredMs,
                  thread[index].who == "user",
                  thread[index].deliveredMs != receipt,
                  takeCandidate || thread[index].deliveredMs == nil,
                  thread[index].withoutDeliveryReceipt == otherThread[index].withoutDeliveryReceipt else { continue }
            thread[index].deliveredMs = receipt
            changed = true
        }
        guard changed else { return winner }
        var record = winner.record
        record.thread = thread
        return StampedRecord(record: record, stamp: winner.stamp)
    }

    /// Applies a settle: the record leaves the pending list and joins the
    /// completed set, and the fetched resolved record is kept so a screen that
    /// opens the ask afterwards shows how it ended rather than a blank.
    func applyLiveResolution(requestID: String, record: AskRequest?, stamp: Int64? = nil) {
        if let record {
            applyLiveRecord(record, stamp: stamp)
            guard liveRecord(for: requestID)?.isPending == false else { return }
        }
        settle(requestID, gone: record == nil)
    }

    func markFocusedAskGone(requestID: String, explanation: String) {
        goneAsk = AskGone(requestID: requestID, explanation: explanation)
    }

    func acknowledgeGone(requestID: String) {
        if goneAsk?.requestID == requestID { goneAsk = nil }
    }

    func draftKey(requestID: String, computer: Int? = nil) -> AskDraftStore.Key? {
        guard let index = computer ?? linkComputer(for: requestID) else { return nil }
        return .init(computerID: clients[index].computerID ?? "", requestID: requestID)
    }

    func preservedDraft(requestID: String) -> PreservedDraft? {
        draftKey(requestID: requestID).flatMap { askDrafts.draft(for: $0) }
    }

    /// Whitespace-only editors must not create drafts or erase anything already kept.
    func preserveDraft(for ask: AskRequest, clarification: String?, answer: String?) {
        let trimmedClarification = clarification?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAnswer = answer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasClarification = trimmedClarification?.isEmpty == false
        let hasAnswer = trimmedAnswer?.isEmpty == false
        guard hasClarification || hasAnswer, let key = draftKey(requestID: ask.requestID) else { return }
        let held = askDrafts.draft(for: key)
        let question = hasClarification ? trimmedClarification : held?.clarification
        var sentAt = question == held?.clarification ? held?.clarificationSentAtMs : nil
        if let away = questionsAway[ask.requestID], away.text == question { sentAt = away.atMs }
        askDrafts.save(PreservedDraft(question: ask.question, clarification: question,
            answer: hasAnswer ? trimmedAnswer : held?.answer, clarificationSentAtMs: sentAt), for: key)
    }

    /// Forgets draft words that `ask` shows the computer already has: a sent
    /// question in its thread, or the answer that closed it. The app can close
    /// between a send and its reply, so a saved draft can hold sent words.
    /// Returns the question it forgot.
    @discardableResult
    func dropSentDraft(for ask: AskRequest) -> String? {
        let id = ask.requestID
        guard let draft = preservedDraft(requestID: id) else { return nil }
        if let answer = draft.answer, !isOpen(ask),
           [recordedAnswers[id], ask.answer, hireDecision(for: ask)?.reply].contains(answer) {
            clearDraftField(\.answer, requestID: id)
        }
        guard let question = draft.clarification, let sentAt = draft.clarificationSentAtMs,
              ask.thread?.contains(where: { $0.who == "user" && $0.text == question && $0.atMs == sentAt }) == true
        else { return nil }
        clearDraftField(\.clarification, requestID: id)
        return question
    }

    /// Forgets a draft whose words became the ask's recorded answer. Call it
    /// before settling the ask, so its page doesn't keep them as unsent.
    private func noteRecordedAnswer(_ recorded: String?, sent: String, requestID: String) {
        guard recorded == sent else { return }
        recordedAnswers[requestID] = sent
        if preservedDraft(requestID: requestID)?.answer == sent { clearDraftField(\.answer, requestID: requestID) }
    }

    func clearDraftField(_ field: WritableKeyPath<PreservedDraft, String?>, requestID: String) {
        guard let key = draftKey(requestID: requestID), var draft = askDrafts.draft(for: key), draft[keyPath: field] != nil else { return }
        draft[keyPath: field] = nil
        if draft.text.isEmpty { askDrafts.discard(key) }
        else { askDrafts.save(draft, for: key) }
    }

    // MARK: Actions

    func canAnswer(_ ask: AskRequest) -> Bool {
        !isSubmitting && !isAwaitingOutcome(ask.requestID) && isOpen(ask)
    }

    /// Whether the ask is still open as far as this phone knows: pending, and
    /// not answered or dismissed from here. Unlike `canAnswer`, a send in
    /// progress doesn't change it, so a page keeps its controls (disabled for
    /// the moment) rather than losing them while the send is away.
    ///
    /// Open means open to the person, so a question that lies with another
    /// Fonso never is.
    func isOpen(_ ask: AskRequest) -> Bool {
        ask.isPending && !isWithAnotherFonso(ask.requestID) && !isSettledHere(ask)
    }

    /// The answer a user has selected but not yet confirmed.
    ///
    /// Answering is irreversible and the options sit close together, so a
    /// mis-tap sends the wrong decision to an agent that acts on it. The first
    /// tap arms a choice; only the second sends it.
    ///
    /// An edit can change the question without changing the answer labels.
    /// The second tap confirms only the version shown on the first tap.
    private(set) var armedAnswer: ArmedAnswer?

    struct ArmedAnswer: Equatable {
        let requestID: String
        let revision: Int
        let answer: String
    }

    /// Arms an answer for confirmation, replacing any answer armed before.
    func armAnswer(_ answer: String, requestID: String, expectedRevision: Int) {
        guard !isWithAnotherFonso(requestID) else { return }
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            setStatus(.failed(String(localized: .Asks.cantNothing)), for: requestID)
            return
        }
        armedAnswer = ArmedAnswer(requestID: requestID, revision: expectedRevision, answer: trimmed)
        armedDismissal = nil
        armedForm = nil
    }

    /// Discards an armed answer or dismissal — leaving a screen, or changing
    /// one's mind.
    func disarmAnswer() {
        armedAnswer = nil
        armedDismissal = nil
        armedForm = nil
    }

    /// The ask whose dismissal is armed, if any, and the revision of the
    /// question the first tap was made on.
    ///
    /// Dismissing destroys a pending request an agent is waiting on, so it is
    /// confirmed exactly like answering: one tap arms, a second sends. Held
    /// separately from `armedAnswer` so arming one clears the other rather than
    /// leaving two armed actions where a single tap could fire either. An edit
    /// can change the question under the same Dismiss control, so the second
    /// tap confirms only the revision shown on the first.
    private(set) var armedDismissal: ArmedDismissal?

    struct ArmedDismissal: Equatable {
        let requestID: String
        let revision: Int
    }

    /// Whether this ask's dismissal is armed for this revision and awaiting
    /// its confirming tap.
    func isDismissalArmed(requestID: String, expectedRevision: Int) -> Bool {
        armedDismissal == ArmedDismissal(requestID: requestID, revision: expectedRevision)
    }

    /// Whether this device may dismiss an ask, per the daemon's catalog.
    ///
    /// Offering a control that cannot succeed is worse than offering none: the
    /// user taps twice, deliberately, and gets a transport error that reads as a
    /// temporary problem. Resolved from the catalog when a detail opens, so a
    /// grant added on the computer takes effect without a new build.
    ///
    /// Read for the revision-checked dismissal only. A computer that offers
    /// just the unchecked `ask.resolve_user_ask` can't refuse a question that
    /// changed after it was shown, so Dismiss is shown disabled there, with
    /// `dismissNeedsUpdateText` under it, and never falls back.
    private(set) var dismissAvailability: RoomActionAvailability = .unknown
    private var parkingAllowed: [String: Int] = [:]
    private var openingAgainAllowed: [String: Int] = [:]

    func canChangeParking(requestID: String) -> Bool {
        guard let computer = parkingAllowed[requestID] else { return false }
        return linkComputer(for: requestID) == computer
    }

    func refreshParkingAvailability(requestID: String) async {
        guard let computer = linkComputer(for: requestID) else { return }
        let available = await clients[computer].isOperationAvailable(FedOperation.askKeepForLater.rawValue)
        parkingAllowed[requestID] = available ? computer : nil
        let opensAgain = await clients[computer].isOperationAvailable(FedOperation.askReopen.rawValue)
        openingAgainAllowed[requestID] = opensAgain ? computer : nil
    }

    /// Whether the person can open this closed question again. Its computer
    /// says so in the question itself, because an answer that something has
    /// already followed from can't be taken back this way.
    func canOpenAgain(_ ask: AskRequest) -> Bool {
        guard !ask.isPending, ask.reopenable == true, !isWithAnotherFonso(ask.requestID),
              let computer = openingAgainAllowed[ask.requestID] else { return false }
        return linkComputer(for: ask.requestID) == computer
    }

    static let dismissRefusalText = String(localized: .Asks.cantDismissPermission)
    private static let dismissalStillPendingText = String(localized: .Asks.dismissStillPending)
    private static let dismissalUnconfirmedText = String(localized: .Asks.dismissUnconfirmed)

    /// The line under a disabled Dismiss when the question's computer can't
    /// dismiss at a checked revision yet.
    static func dismissNeedsUpdateText(computer: String?) -> String {
        String(localized: .Asks.cantDismissNotOffered(computer: computer))
    }

    /// Questions whose computer refused the checked dismissal as an unknown
    /// method although its catalog listed it. Nothing was written, and
    /// sending it again would only be refused again.
    private var dismissUnknownToComputer: Set<String> = []

    /// Whether this question's computer lacks the revision-checked dismissal:
    /// its catalog doesn't offer it, or it refused it as an unknown method.
    /// Dismiss is then shown disabled, and nothing is sent.
    func dismissNeedsUpdate(requestID: String) -> Bool {
        dismissAvailability == .notPermitted || dismissUnknownToComputer.contains(requestID)
    }

    /// Records a refusal of the checked dismissal as an unknown method, and
    /// says whether `error` was one.
    private func noteDismissUnknownMethod(_ error: any Error, requestID: String) -> Bool {
        guard error.managementCode == "unknown_method" else { return false }
        dismissUnknownToComputer.insert(requestID)
        askStatuses[requestID] = nil
        armedDismissal = nil
        return true
    }

    /// Whether this device may ask a clarification question, per the daemon's
    /// catalog. Asking is a separate write grant from answering an ask.
    private(set) var clarificationAvailability: RoomActionAvailability = .unknown

    static let clarificationRefusalText = String(localized: .Asks.cantAskBackNotOffered)

    /// Re-reads whether dismissal is offered to this device, by the computer
    /// that listed the ask (the first computer when no ask is named). A local
    /// catalog lookup rather than a round trip, so it costs nothing to repeat.
    func refreshDismissAvailability(requestID: String? = nil) async {
        let client = requestID.map { self.client(for: $0) } ?? clients[0]
        dismissAvailability = await client.isOperationAvailable(FedOperation.askResolveUserAskChecked.rawValue)
            ? .permitted : .notPermitted
    }

    /// Re-reads whether this device may append questions to an ask thread before
    /// the UI offers the write control, from the computer that listed the ask
    /// (the first computer when no ask is named).
    func refreshClarificationAvailability(requestID: String? = nil) async {
        let client = requestID.map { self.client(for: $0) } ?? clients[0]
        clarificationAvailability = await client.isOperationAvailable(FedOperation.askRequestClarification.rawValue)
            ? .permitted : .notPermitted
    }

    /// Whether this exact answer is armed and awaiting its confirming tap.
    func isArmed(_ answer: String, requestID: String, expectedRevision: Int) -> Bool {
        armedAnswer == ArmedAnswer(
            requestID: requestID, revision: expectedRevision,
            answer: answer.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @discardableResult
    func changeParking(_ change: AskParkingChange, for ask: AskRequest) async -> Bool {
        let id = ask.requestID
        guard canChangeParking(requestID: id), canAnswer(ask), !isPreparingPhotos else { return false }
        isSubmitting = true
        actionNotice = nil
        armedDismissal = nil
        armedAnswer = nil
        armedForm = nil
        defer { isSubmitting = false }

        let sent = AskChange(requestID: id, action: .parking(change, ask: ask), seen: SettledCopy(ask))
        let result = await send(sent)
        switch result {
        case let .failed(error):
            showFailure(error, of: sent, while: .parking(change))
            return false
        case .reply:
            _ = await conclude(result, of: sent)
            return true
        case .lost:
            let settled = await conclude(result, of: sent)
            return settled.map { $0.isPending && change.matches($0.appParkMark) } == true
        case .changed, .unlocated:
            _ = await conclude(result, of: sent)
            return false
        }
    }

    /// Opens a closed question again, or opens it parked. Returns whether it is open now.
    @discardableResult
    func openAgain(_ change: AskOpenAgainChange, for ask: AskRequest) async -> Bool {
        let id = ask.requestID
        guard canOpenAgain(ask), !isSubmitting, !isAwaitingOutcome(id) else { return false }
        isSubmitting = true
        actionNotice = nil
        defer { isSubmitting = false }

        let sent = AskChange(requestID: id, action: .openingAgain(change, ask: ask), seen: SettledCopy(ask))
        let result = await send(sent)
        if case let .failed(error) = result {
            await openingAgainFailed(error, of: sent)
        } else {
            _ = await conclude(result, of: sent)
        }
        return liveRecord(for: id).map { ask.wasOpenedAgain(as: $0) } == true
    }

    /// The question is open on its computer. Its reply doesn't hold the
    /// question, so it's read, and everything here that kept it closed goes.
    private func openedAgain(_ ask: AskRequest) async {
        let id = ask.requestID
        settledHere[id] = nil
        goneMarks[id] = nil
        closedTranscriptAsks.remove(id)
        retiredRecordStamps[id] = nil
        recordedAnswers[id] = nil
        setStatus(.live, for: id)
        _ = await loadDetail(requestID: id)
        await refresh()
        await onAnswerRecorded?()
    }

    private func openingAgainFailed(_ error: any Error, of change: AskChange) async {
        let id = change.requestID
        switch error.managementCode {
        case "ask_not_closed", "ask_revised", "ask_not_open", "ask_not_reopenable":
            // The question isn't what the page shows. When it is open by now,
            // that is what the person wanted, and the page needs no failure.
            let record = await loadDetail(requestID: id)
            if record?.isPending == true {
                await refresh()
                await onAnswerRecorded?()
            } else if let reason = AskOpenAgainWords.blockedReason(in: error) {
                setStatus(.failed(AskOpenAgainWords.blocked(reason)), for: id)
            } else if error.managementCode == "ask_revised" {
                actionNotice = ScopedAskNotice(requestID: id, text: Self.askRevisedText)
            } else {
                showFailure(error, of: change, while: change.failureAction)
            }
        default:
            showFailure(error, of: change, while: change.failureAction)
        }
    }

    private func parkingRecorded(_ mark: AskKeptForLater?, for ask: AskRequest) async {
        var current = liveRecord(for: ask.requestID) ?? ask
        if current.isPending {
            current.keptForLater = mark
            applyLiveRecord(current, acceptsParkingMark: true)
        }
        setStatus(.live, for: ask.requestID)
        await refresh()
        await onAnswerRecorded?()
    }

    /// Dismisses a pending ask without answering it, for a request that has gone
    /// stale — the situation moved on, or it was overtaken by events.
    ///
    /// Confirmed at this boundary rather than in the view, for the same reason
    /// answering is: a view's appearance expresses a rule but cannot enforce it,
    /// and no unit test can evaluate a view body. An unarmed dismissal arms
    /// itself and sends nothing.
    ///
    /// Returns whether the ask is now settled, so a caller can prune its row.
    ///
    /// `expectedRevision` is the revision of the question as shown (1 when it
    /// has no `revision`). Only that revision is dismissed: a newer copy held
    /// here sends nothing, and a computer that holds a newer one refuses and
    /// returns it, which is then shown as a revised answer's refusal is, with
    /// drafts and staged photos kept.
    @discardableResult
    func dismissAsk(requestID: String, askerSessionID: String?, expectedRevision: Int) async -> Bool {
        guard !isWithAnotherFonso(requestID) else { return false }
        guard let askerSessionID, !askerSessionID.isEmpty else {
            // The daemon scopes a dismissal by the asking session, so without it
            // the call cannot be made safely: a guessed value either fails as
            // not-found or, worse, addresses a different agent's record.
            setStatus(.failed(String(localized: .Asks.cantDismissNoAsker)), for: requestID)
            return false
        }
        guard !isSubmitting, !isSettledHere(requestID), !isAwaitingOutcome(requestID) else { return false }
        // Enforced here rather than only by a disabled button, which expresses
        // the rule without enforcing it and lives where no unit test can reach.
        guard dismissAvailability.isPermitted else {
            setStatus(.failed(Self.dismissRefusalText), for: requestID)
            return false
        }
        guard !dismissUnknownToComputer.contains(requestID) else { return false }
        // A watch can update the page between the tap and its main-actor task.
        // Never dismiss a later revision than the one shown.
        if let latest = newestCopy(of: requestID), latest.isPending, (latest.revision ?? 1) != expectedRevision {
            if armedDismissal?.requestID == requestID { armedDismissal = nil }
            actionNotice = ScopedAskNotice(requestID: requestID, text: Self.askRevisedText)
            return false
        }
        guard isDismissalArmed(requestID: requestID, expectedRevision: expectedRevision) else {
            armedDismissal = ArmedDismissal(requestID: requestID, revision: expectedRevision)
            armedAnswer = nil
            armedForm = nil
            return false
        }
        armedDismissal = nil

        isSubmitting = true
        actionNotice = nil
        settlingRequestIDs.insert(requestID)
        defer {
            isSubmitting = false
            settlingRequestIDs.remove(requestID)
        }

        let change = AskChange(requestID: requestID, action: .dismissal(askerSessionID: askerSessionID),
                               seen: seenCopy(requestID, revision: expectedRevision))
        let result = await send(change)
        guard case let .failed(error) = result else {
            _ = await conclude(result, of: change)
            return isSettledHere(requestID)
        }
        if let revised = error as? AskRevised {
            // Nothing was dismissed. Show the current question as a revised
            // answer does, so Dismiss applies to the new revision next time.
            _ = await askRevised(revised, requestID: requestID)
            Haptics.play(.warning)
        } else if !noteDismissUnknownMethod(error, requestID: requestID) {
            showFailure(error, of: change, while: .dismissal)
        }
        return false
    }

    /// Shows the computer's answer to a dismissal, from its reply or from the
    /// reply the transport recorded after the connection lost it. Returns
    /// whether the ask is now settled.
    private func dismissalAnswered(_ outcome: AskDismissOutcome, requestID: String) async -> Bool {
        guard outcome.isSettled else {
            actionNotice = ScopedAskNotice(requestID: requestID, text: outcome.presentation)
            return false
        }

        // An answer is already the end state the reader wanted. Keep this
        // outcome's existing optimistic behavior while the pending list updates.
        if outcome == .alreadyAnswered {
            actionNotice = ScopedAskNotice(requestID: requestID, text: outcome.presentation)
            settle(requestID)
            await refresh()
            await onAnswerRecorded?()
            return true
        }

        // A success-shaped reply is not enough: the computer's pending list is
        // read again, and an ask it still lists was not dismissed. When that
        // read fails, only a plain `.dismissed` reply is taken as settled;
        // any other settled outcome is reported as unconfirmed.
        let refreshed = await refresh()
        if refreshed, asks.contains(where: { $0.requestID == requestID }) {
            actionNotice = nil
            setStatus(.failed(Self.dismissalStillPendingText), for: requestID)
            return false
        }
        if !refreshed, outcome != .dismissed {
            actionNotice = nil
            setStatus(.failed(Self.dismissalUnconfirmedText), for: requestID)
            return false
        }

        actionNotice = ScopedAskNotice(requestID: requestID, text: outcome.presentation)
        settle(requestID, gone: outcome == .notFound)
        await onAnswerRecorded?()
        return true
    }

    /// Sends a clarification question without settling the ask. The returned
    /// thread is authoritative and complete, so the detail can replace its local
    /// thread directly instead of issuing another `ask.get` read.
    func requestClarification(
        requestID: String,
        requestText: String,
        atMs: Int64? = nil
    ) async -> [AskThreadEntry]? {
        guard !isWithAnotherFonso(requestID) else { return nil }
        let trimmed = requestText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            setStatus(.failed(String(localized: .Asks.cantNothingBack)), for: requestID)
            return nil
        }
        guard !isSubmitting, !isPreparingPhotos, !isAwaitingOutcome(requestID) else { return nil }
        guard clarificationAvailability.isPermitted else {
            setStatus(.failed(Self.clarificationRefusalText), for: requestID)
            return nil
        }

        isSubmitting = true
        defer { isSubmitting = false }
        let sentAt = atMs ?? Int64(Date().timeIntervalSince1970 * 1_000)
        sentClarificationThreads[requestID] = nil
        questionsAway[requestID] = LocalClarification(text: trimmed, atMs: sentAt)
        let change = AskChange(requestID: requestID, action: .clarification(text: trimmed, atMs: sentAt),
                               seen: newestCopy(of: requestID).map(SettledCopy.init))
        let result = await send(change)
        guard case let .failed(error) = result else {
            _ = await conclude(result, of: change)
            return sentClarificationThreads[requestID]
        }
        Haptics.play(.error)
        if !error.isFonsoMoving, showPhotoFailure(error, requestID: requestID, clarification: true) { return nil }
        showFailure(error, of: change, while: .question)
        return nil
    }

    /// Submits an answer, then re-reads the record and the pending list so the UI
    /// reflects the server's recorded outcome (including conflicts and
    /// cancellations, which arrive as outcomes rather than errors).
    @discardableResult
    func submitAnswer(_ answer: String, requestID: String, expectedRevision: Int) async -> AskRequest? {
        await submitAnswer(answer, requestID: requestID, expectedRevision: expectedRevision,
                           proposalReply: nil, isHireDecision: false)
    }

    func submitHireDecision(_ answer: String, ask: AskRequest, reply: String? = nil) async -> AskRequest? {
        let record = currentRecord(opened: ask, detail: nil)
        guard record.purpose == HireDecision.purpose, (record.revision ?? 1) == (ask.revision ?? 1),
              isOpen(record), retireRefusal(for: record.requestID) == nil,
              let proposal = hireDecision(for: record), proposal.action == "hire" || proposal.action == "retire",
              record.options?.contains(where: { $0.label == answer }) == true,
              answer == "Decline" || answer == "Approve" && proposal.canApprove else { return nil }
        let trimmed = answer == "Decline" ? reply?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        guard trimmed?.unicodeScalars.count ?? 0 <= 2_000 else { return nil }
        return await submitAnswer(answer, requestID: ask.requestID, expectedRevision: ask.revision ?? 1,
                                  proposalReply: trimmed?.isEmpty == false ? trimmed : nil, isHireDecision: true)
    }

    private func submitAnswer(_ answer: String, requestID: String, expectedRevision: Int,
                              proposalReply: String?, isHireDecision: Bool) async -> AskRequest? {
        guard !isWithAnotherFonso(requestID) else { return nil }
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            setStatus(.failed(String(localized: .Asks.cantNothing)), for: requestID)
            return nil
        }
        guard !isSubmitting, !isPreparingPhotos, !isSettledHere(requestID), !isAwaitingOutcome(requestID) else { return nil }
        // A watch can update the page between the tap and its main-actor task.
        // Never substitute that later revision, even if the answer still fits.
        guard !hasMovedOn(requestID, from: expectedRevision) else { return nil }
        // The confirmation is enforced HERE, at the point the answer leaves the
        // device, rather than only in the view: a button's appearance expresses
        // the rule but does not enforce it, and no unit test can evaluate a view
        // body. An unarmed answer arms itself and sends nothing.
        // The hiring page confirms Decline in its reply box and retirement with a hold.
        // Hire is a separate primary action that names the Alfonso it will make.
        guard isHireDecision || isArmed(trimmed, requestID: requestID, expectedRevision: expectedRevision) else {
            armAnswer(trimmed, requestID: requestID, expectedRevision: expectedRevision)
            return nil
        }
        defer { answerFinished(requestID) }
        guard !isHireDecision, documentNotes(for: requestID).going > 0 else {
            return await deliverAnswer(trimmed, requestID: requestID, expectedRevision: expectedRevision,
                                       proposalReply: proposalReply, isHireDecision: isHireDecision)
        }
        // Each change holds the app only while it's on its way itself. Between
        // the notes and the answer iOS could stop it.
        var record: AskRequest?
        await backgroundTime.during {
            record = await answerAfterNotes(trimmed, requestID: requestID, expectedRevision: expectedRevision)
        }
        return record
    }

    private func answerAfterNotes(_ trimmed: String, requestID: String, expectedRevision: Int) async -> AskRequest? {
        // The answer stays armed until the notes are accepted, so a try that
        // fails leaves it chosen.
        guard await notesLeaveFirst(for: requestID) else { return nil }
        // The question can be answered elsewhere or change meanwhile.
        guard !isSettledHere(requestID), !isWithAnotherFonso(requestID), !hasMovedOn(requestID, from: expectedRevision) else { return nil }
        return await deliverAnswer(trimmed, requestID: requestID, expectedRevision: expectedRevision,
                                   proposalReply: nil, isHireDecision: false)
    }

    /// Whether the newest copy of the ask is no longer the pending revision
    /// that was answered. The page then shows that copy, and nothing is sent.
    private func hasMovedOn(_ requestID: String, from expectedRevision: Int) -> Bool {
        guard let latest = newestCopy(of: requestID),
              (latest.revision ?? 1) != expectedRevision || !latest.isPending else { return false }
        if armedAnswer?.requestID == requestID { armedAnswer = nil }
        if latest.isPending { actionNotice = ScopedAskNotice(requestID: requestID, text: Self.askRevisedText) }
        return true
    }

    /// Sends the notes on the question's documents with its answer held back,
    /// and says whether the answer may go now.
    private func notesLeaveFirst(for requestID: String) async -> Bool {
        isSubmitting = true
        actionNotice = nil
        defer { isSubmitting = false }
        guard await sendNotesBeforeAnswer(to: requestID) else {
            Haptics.play(.error)
            return false
        }
        return true
    }

    private func deliverAnswer(_ trimmed: String, requestID: String, expectedRevision: Int,
                               proposalReply: String?, isHireDecision: Bool) async -> AskRequest? {
        armedAnswer = nil

        isSubmitting = true
        actionNotice = nil
        settlingRequestIDs.insert(requestID)
        defer {
            isSubmitting = false
            settlingRequestIDs.remove(requestID)
        }

        let change = AskChange(
            requestID: requestID, action: .answer(trimmed, reply: proposalReply),
            seen: seenCopy(requestID, revision: expectedRevision),
            photos: isHireDecision ? [] : answerPhotos[requestID] ?? [])
        let result = await send(change)
        guard case let .failed(error) = result else { return await conclude(result, of: change) }
        if let refusal = error as? AskOptionRemovedError {
            Haptics.play(.warning)
            return optionRemoved(refusal, requestID: requestID)
        }
        if let revised = error as? AskRevised {
            // The answer was refused as a whole, so its photos stay with the
            // typed words, also when the question is in a later round now.
            sentAnswerPhotos[requestID] = nil
            _ = await askRevised(revised, requestID: requestID)
            Haptics.play(.warning)
            // A returned record tells the page to clear its typed answer. The
            // live record already re-renders the question; keep the draft here.
            return nil
        }
        noteFailedAnswer(error, requestID: requestID)
        if showRetireRefusal(error, requestID: requestID) { return nil }
        if showMoving(error, of: change) || showPhotoFailure(error, requestID: requestID) {
            Haptics.play(.error)
            return nil
        }
        // A refusal, a reply that couldn't be read, or a call the transport
        // gave no effect id: there is no outcome to read back, so the record
        // is read instead.
        let ended = await resolveUncertainAnswer(change, sent: trimmed, error: error)
        if !isSettledHere(requestID) { Haptics.play(.error) }
        return ended
    }

    /// Shows a recorded answer, from the computer's reply or from the reply
    /// the transport recorded after the connection lost it, then re-reads the
    /// record and the pending list. `notice` replaces the outcome's own words.
    private func answerRecorded(_ outcome: AskPersistAnswerOutcome, sent: String, requestID: String,
                                notice: String? = nil) async -> AskRequest? {
        answerPhotos[requestID] = nil
        noteRecordedAnswer(outcome.request?.answer, sent: sent, requestID: requestID)
        settle(requestID, gone: outcome == .notFound)
        actionNotice = ScopedAskNotice(requestID: requestID, text: notice ?? outcome.presentation)

        // Refresh failures after a recorded answer must not look like answer
        // failures: the reply already carries the authoritative record.
        let refreshedDetail = try? await readAskWithDecision(requestID, on: client(for: requestID))
        await refresh()

        if case .notFound = outcome {
            // The refresh can have found it open on another computer.
            if isSettledHere(requestID) { asks.removeAll { $0.requestID == requestID } }
            await onAnswerRecorded?()
            return nil
        }
        // The answer is recorded and the pending list re-read; let an owning
        // snapshot refresh its derived state now rather than on the next poll.
        await onAnswerRecorded?()
        return refreshedDetail ?? outcome.request
    }

    /// Shows prefrontal's refusal of an answer whose option the agent removed: the
    /// ask is still open, with the options as they are now.
    private func optionRemoved(_ refusal: AskOptionRemovedError, requestID: String) -> AskRequest? {
        if let record = try? JSONDecoder().decode(AskRequest.self, from: refusal.requestData),
           record.requestID == requestID {
            applyLiveRecord(record)
        }
        setStatus(.failed(refusal.errorDescription!), for: requestID)
        return liveRecord(for: requestID)
    }

    /// Decides what actually happened after a failed answer, by ASKING rather
    /// than inferring from the failure. A transport failure carries no
    /// information about whether the daemon served the call: several arms of the
    /// effects vocabulary (an unknowable outcome, a fenced sequence, an expired
    /// outcome) mean "this may well have been recorded", and guessing from the
    /// code is how a landed answer gets reported as lost.
    ///
    /// `ask.get` is a pure query, so it is not gated behind the mutating lane
    /// and stays available exactly when a mutation could not complete. If it
    /// answers, the record is authoritative and the user gets a fact. If it
    /// cannot, only then does the answer read as still settling.
    private func resolveUncertainAnswer(_ change: AskChange, sent answer: String, error: any Error) async -> AskRequest? {
        let requestID = change.requestID
        let record: AskRequest?
        do {
            record = try await readAfterFailure(requestID, on: askComputers[requestID] ?? 0)
        } catch {
            // No authority reachable: report the honest uncertainty rather than
            // claiming either outcome.
            setStatus(.unsettled, for: requestID)
            return nil
        }

        guard let record else {
            // The record is gone (consumed or expired), so this ask is settled
            // one way or another and must leave the pending list.
            settle(requestID, gone: true)
            actionNotice = ScopedAskNotice(requestID: requestID, text: String(localized: .Asks.cantNotOpen))
            await refresh()
            await onAnswerRecorded?()
            return nil
        }

        guard record.isPending == false else {
            // Still pending on the server: the answer did NOT land, so this is a
            // genuine failure — and safe to retry, which the user needs to know.
            if let failure = AskPageFailure.status(for: error, while: .answerNotRecorded) {
                setStatus(failure, for: requestID)
            }
            return nil
        }

        // Recorded after all. Whether it was this answer or one made elsewhere,
        // the ask is resolved and the local state must match the server.
        noteRecordedAnswer(record.answer, sent: answer, requestID: requestID)
        answerPhotos[requestID] = nil
        settle(requestID, as: record)
        actionNotice = ScopedAskNotice(requestID: requestID, text: Self.endedText(record, after: change))
        setStatus(.live, for: requestID)
        await refresh()
        await onAnswerRecorded?()
        return record
    }

    // MARK: Forms

    /// The person's choices on each open form, by request id. Kept here rather
    /// than in the page so that they survive the page being rebuilt, and in
    /// memory only, like every ask.
    private(set) var formDrafts: [String: AskFormDraft] = [:]
    /// Prefrontal's refusals of single answers from the last send, by request id and
    /// question id. A refusal clears when the person changes that answer.
    private(set) var formRefusals: [String: [String: AskForm.Problem]] = [:]
    /// The exact answers the first tap on Send armed. The second tap sends
    /// them only if no answer changed in between.
    private(set) var armedForm: AskFormDraft?

    static let formNeedsChangesText = String(localized: .Asks.cantProblems)
    static let formChangedText = String(localized: .Asks.noticeFormChanged)
    static let askRevisedText = String(localized: .Asks.noticeAskChanged)

    /// Brings the draft for this ask up to date with its record. A form shown
    /// for the first time starts from the recommended answers; when the agent
    /// adds a round or updates the questions, the person's choices are carried
    /// over to the questions that are still asked.
    func syncFormDraft(with ask: AskRequest) {
        guard AskForm.isForm(ask), isOpen(ask) else { return }
        // A retained control can still carry the previous round after the
        // page has begun editing a follow-up. Never carry the draft backwards.
        if let latest = newestCopy(of: ask.requestID), !SettledCopy(ask).covers(latest) { return }
        guard let existing = formDrafts[ask.requestID] else {
            formDrafts[ask.requestID] = AskFormDraft(ask: ask)
            return
        }
        guard let round = AskForm.currentRound(of: ask),
              existing.round != round.round || existing.revision != ask.revision else { return }
        formDrafts[ask.requestID] = existing.carried(onto: ask)
        formRefusals[ask.requestID] = nil
    }

    /// Records the person's new answer to one question.
    func setFormValue(_ value: AskFormDraft.Value, question: String, requestID: String) {
        guard var draft = formDrafts[requestID], draft.values[question] != nil else { return }
        draft.values[question] = value
        switch value {
        case let .own(text), let .choicesWithOwn(_, text): draft.ownTexts[question] = text
        default: break
        }
        draft.touched.insert(question)
        formDrafts[requestID] = draft
        formRefusals[requestID]?[question] = nil
    }

    /// The problem to show under one question: the phone's own check first,
    /// then prefrontal's refusal from the last send.
    func formProblem(for question: AskFormQuestion, requestID: String) -> AskForm.Problem? {
        formDrafts[requestID]?.problem(for: question) ?? formRefusals[requestID]?[question.id]
    }

    /// The saved name of the computer that served this ask, when known.
    func computerName(for requestID: String, in names: [String]) -> String? {
        let computer = askComputers[requestID] ?? pushOrigins[requestID] ?? (clients.count == 1 ? 0 : nil)
        return RecordOpenProblem.name(computer, in: names)
    }

    /// Whether the next tap on this form's Send sends it.
    func isFormArmed(requestID: String) -> Bool {
        guard let armedForm, armedForm.requestID == requestID else { return false }
        return armedForm == formDrafts[requestID]
    }

    /// Sends the current round of a form, then re-reads the record and the
    /// list, as a one-question answer does.
    ///
    /// It takes two taps, enforced here rather than in the view: the first tap
    /// arms these exact answers and sends nothing, and changing any answer
    /// before the second tap means the next tap arms again.
    @discardableResult
    func submitForm(_ ask: AskRequest) async -> AskRequest? {
        let requestID = ask.requestID
        guard !isWithAnotherFonso(requestID) else { return nil }
        if let latest = newestCopy(of: requestID), !SettledCopy(ask).covers(latest) {
            syncFormDraft(with: latest)
            return nil
        }
        guard let draft = formDrafts[requestID], let round = AskForm.currentRound(of: ask),
              draft.round == round.round, draft.revision == ask.revision else {
            // The draft was made for an earlier version of the form: move it
            // onto this one, and let the person look before a tap sends it.
            syncFormDraft(with: ask)
            return nil
        }
        guard let answers = draft.wireAnswers(for: round) else {
            setStatus(.failed(Self.formNeedsChangesText), for: requestID)
            return nil
        }
        guard !isSubmitting, !isPreparingPhotos, !isSettledHere(requestID), !isAwaitingOutcome(requestID) else { return nil }
        guard armedForm == draft else {
            armedForm = draft
            armedAnswer = nil
            armedDismissal = nil
            return nil
        }
        defer { answerFinished(requestID) }
        guard documentNotes(for: requestID).going > 0 else {
            return await deliverForm(ask, answers: answers)
        }
        // As for one answer, the app is held over the notes and the answers.
        var record: AskRequest?
        await backgroundTime.during { record = await formAfterNotes(ask, answers: answers) }
        return record
    }

    private func formAfterNotes(_ ask: AskRequest, answers: [String: AskFormAnswerValue]) async -> AskRequest? {
        let requestID = ask.requestID
        // The form stays armed until the notes are accepted, so a try that
        // fails leaves its answers ready to send.
        guard await notesLeaveFirst(for: requestID) else { return nil }
        // The form can be answered elsewhere or change meanwhile.
        guard !isSettledHere(requestID), !isWithAnotherFonso(requestID) else { return nil }
        if let latest = newestCopy(of: requestID), !SettledCopy(ask).covers(latest) || !latest.isPending {
            syncFormDraft(with: latest)
            return nil
        }
        return await deliverForm(ask, answers: answers)
    }

    private func deliverForm(_ ask: AskRequest, answers: [String: AskFormAnswerValue]) async -> AskRequest? {
        let requestID = ask.requestID
        armedForm = nil

        isSubmitting = true
        actionNotice = nil
        settlingRequestIDs.insert(requestID)
        defer {
            isSubmitting = false
            settlingRequestIDs.remove(requestID)
        }

        // `submitForm` checked that the answers are for this revision and round.
        let change = AskChange(requestID: requestID, action: .form(ask: ask, sent: answers), seen: SettledCopy(ask),
                               photos: answerPhotos[requestID] ?? [])
        let result = await send(change)
        guard case let .failed(error) = result else { return await conclude(result, of: change) }
        if let refusal = error as? AskFormAnswersRefused {
            let shown = await formAnswersRefused(refusal, ask: ask)
            Haptics.play(formRefusals[requestID]?.values.contains(.questionChanged) == true ? .warning : .error)
            return shown
        }
        if let revised = error as? AskRevised {
            Haptics.play(.warning)
            return await askRevised(revised, requestID: requestID)
        }
        noteFailedAnswer(error, requestID: requestID)
        if showMoving(error, of: change) || showPhotoFailure(error, requestID: requestID) {
            Haptics.play(.error)
            return nil
        }
        // As for a one-question answer, there is no outcome to read back.
        let ended = await resolveUncertainForm(change, error: error)
        if !isSettledHere(requestID) { Haptics.play(.error) }
        return ended
    }

    /// Shows a form's recorded answers, from the computer's reply or from the
    /// reply the transport recorded after the connection lost it, then
    /// re-reads the record and the pending list. `notice` replaces the
    /// outcome's own words.
    private func formRecorded(_ outcome: AskPersistAnswerOutcome, ask: AskRequest, notice: String? = nil) async -> AskRequest? {
        let requestID = ask.requestID
        answerPhotos[requestID] = nil
        // The list can already contain the next round under this same ID.
        // Retire only the submitted copy: removing the row here would also
        // remove it from the bell, and an unchanged poll won't republish it.
        if let current = newestCopy(of: requestID), !SettledCopy(ask).covers(current) {
            markSettled(requestID, as: ask)
            askStatuses[requestID] = nil
            syncFormDraft(with: current)
            return current
        }
        settle(requestID, as: ask, gone: outcome == .notFound)
        formDrafts[requestID] = nil
        formRefusals[requestID] = nil
        actionNotice = ScopedAskNotice(requestID: requestID, text: notice ?? Self.formOutcomeText(outcome))

        // As for a one-question answer, a failed re-read after a recorded
        // answer must not read as a failed answer: the reply's record stands.
        let refreshedDetail = (try? await readAskWithDecision(requestID, on: client(for: requestID))) ?? nil
        await refresh()
        await onAnswerRecorded?()
        if case .notFound = outcome { return nil }
        return refreshedDetail ?? outcome.request
    }

    /// Marks each answer prefrontal refused under its question.
    private func formAnswersRefused(_ refusal: AskFormAnswersRefused, ask: AskRequest) async -> AskRequest? {
        let requestID = ask.requestID
        let questions = AskForm.currentRound(of: ask)?.questions ?? []
        var problems: [String: AskForm.Problem] = [:]
        for entry in refusal.entries {
            let question = questions.first { $0.id == entry.questionID }
            problems[entry.questionID] = AskForm.Problem(coreReason: entry.reason, question: question)
        }
        formRefusals[requestID] = problems
        // An answer prefrontal can't match to a question, or of a type the
        // question no longer takes, means the form changed: read it again
        // so the page shows the questions as they are now.
        if problems.values.contains(.questionChanged) {
            return await reloadChangedForm(requestID)
        }
        setStatus(.failed(Self.formNeedsChangesText), for: requestID)
        return nil
    }

    /// Shows the current question without settling it or discarding drafts and photos.
    private func askRevised(_ revised: AskRevised, requestID: String) async -> AskRequest? {
        guard let record = try? JSONDecoder().decode(AskRequest.self, from: revised.requestData),
              record.requestID == requestID else {
            return await reloadChangedForm(requestID)
        }
        return showRevised(record)
    }

    private func showRevised(_ record: AskRequest) -> AskRequest {
        let requestID = record.requestID
        applyLiveRecord(record)
        let current = liveRecord(for: requestID) ?? record
        syncFormDraft(with: current)
        setStatus(.live, for: requestID)
        actionNotice = ScopedAskNotice(requestID: requestID, text: Self.askRevisedText)
        return current
    }

    private static func formOutcomeText(_ outcome: AskPersistAnswerOutcome) -> String {
        switch outcome {
        case let .answered(_, alreadyAnswered):
            return alreadyAnswered ? String(localized: .Asks.noticeAnswersAlreadyRecorded) : String(localized: .Asks.noticeAnswersSent)
        case .answeredElsewhereOrAutoProceeded:
            return String(localized: .Asks.noticeAlreadySettled)
        case .canceled, .notFound:
            return outcome.presentation
        }
    }

    static func playAnswerFeedback(_ outcome: AskPersistAnswerOutcome) {
        switch outcome {
        case .answered: Haptics.play(.success)
        case .answeredElsewhereOrAutoProceeded, .canceled, .notFound: Haptics.play(.warning)
        }
    }

    /// Reads a form again after prefrontal refused an answer to a question the form
    /// no longer has, so the page shows the questions as they are now with the
    /// person's choices carried over.
    private func reloadChangedForm(_ requestID: String) async -> AskRequest? {
        guard let record = await loadDetail(requestID: requestID) else { return nil }
        syncFormDraft(with: record)
        setStatus(.failed(Self.formChangedText), for: requestID)
        return record
    }

    /// After a send whose reply was lost, reads the form to learn what
    /// happened instead of guessing from the failure, as
    /// `resolveUncertainAnswer` does for a one-question answer.
    private func resolveUncertainForm(_ change: AskChange, error: any Error) async -> AskRequest? {
        let requestID = change.requestID
        let record: AskRequest?
        do {
            record = try await readAfterFailure(requestID, on: askComputers[requestID] ?? 0)
        } catch {
            setStatus(.unsettled, for: requestID)
            return nil
        }
        guard let record else {
            settle(requestID, gone: true)
            formDrafts[requestID] = nil
            actionNotice = ScopedAskNotice(requestID: requestID, text: String(localized: .Asks.cantNotOpen))
            await refresh()
            await onAnswerRecorded?()
            return nil
        }
        guard record.isPending == false else {
            // Still open, so these answers did not land, and sending again is safe.
            if let failure = AskPageFailure.status(for: error, while: .answerNotRecorded) {
                setStatus(failure, for: requestID)
            }
            return nil
        }
        answerPhotos[requestID] = nil
        settle(requestID, as: record)
        formDrafts[requestID] = nil
        actionNotice = ScopedAskNotice(requestID: requestID, text: Self.endedText(record, after: change))
        setStatus(.live, for: requestID)
        await refresh()
        await onAnswerRecorded?()
        return record
    }

    // MARK: Sending a change

    /// One change of a question made here: everything needed to send it, and
    /// to send it once more to the computer its Fonso moved to.
    private struct AskChange {
        enum Action {
            case answer(String, reply: String?)
            case form(ask: AskRequest, sent: [String: AskFormAnswerValue])
            case dismissal(askerSessionID: String)
            case parking(AskParkingChange, ask: AskRequest)
            case openingAgain(AskOpenAgainChange, ask: AskRequest)
            case clarification(text: String, atMs: Int64)
        }

        let requestID: String
        var action: Action
        /// The copy of the question the person saw and changed. Nil when the
        /// phone held none, so no copy can be told to be the same.
        let seen: SettledCopy?
        /// The photos that go with an answer or a form's answers. Held with the
        /// change, because after a lost reply the recorded answer is this one
        /// only if it has them.
        var photos: [MessageAttachment] = []

        var method: String {
            switch action {
            case .answer, .form: FedOperation.askPersistAnswer.rawValue
            case .dismissal: FedOperation.askResolveUserAskChecked.rawValue
            case .parking: FedOperation.askKeepForLater.rawValue
            case let .openingAgain(change, _): change.method.rawValue
            case .clarification: FedOperation.askRequestClarification.rawValue
            }
        }

        /// How the page names this change when it is known not to be recorded.
        var failureAction: AskPageFailure.Action {
            switch action {
            case .answer, .form: .answerNotRecorded
            case .dismissal: .dismissalNotRecorded
            case let .parking(change, _): .parking(change)
            case let .openingAgain(change, _): .openingAgain(change)
            case .clarification: .question
            }
        }

        /// Whether the change is meant for an open question, as all are but this one.
        var isForOpenQuestion: Bool {
            if case .openingAgain = action { false } else { true }
        }
    }

    /// What a computer replied to a change.
    private enum AskChangeReply {
        /// To an answer or to a form's answers.
        case answer(AskPersistAnswerOutcome)
        case dismissal(AskDismissOutcome)
        case parking(AskParkingReply)
        case openedAgain(AskOpenedAgain)
        case clarification([AskThreadEntry])

        var saysGone: Bool {
            switch self {
            case let .answer(outcome): outcome == .notFound
            case let .dismissal(outcome): outcome == .notFound
            case .parking, .openedAgain, .clarification: false
            }
        }
    }

    /// What came of sending a change.
    private enum AskChangeResult {
        case reply(AskChangeReply)
        /// Refused, or failed without an effect id to read the outcome by.
        case failed(any Error)
        /// The reply was lost, and the transport can say what became of it.
        case lost(AwaitedOutcome)
        /// The question was found in another copy than the one the person
        /// changed, closed, or with another Fonso. The change wasn't sent there.
        case changed(AskRequest)
        /// The computer no longer has the question, and one that may have it
        /// couldn't be read. Nothing was recorded.
        case unlocated
    }

    /// The copy at `revision` that the person saw. Callers have checked that
    /// a held copy is at that revision, so its round is the one they saw.
    private func seenCopy(_ requestID: String, revision: Int) -> SettledCopy {
        SettledCopy(revision: revision, round: newestCopy(of: requestID)?.round ?? 0)
    }

    /// Sends a change to the question's computer. Every change of a question
    /// goes through here.
    private func send(_ change: AskChange) async -> AskChangeResult {
        let computer = askComputers[change.requestID] ?? 0
        return await result(of: change, on: computer) { try await transmit(change, to: computer) }
    }

    /// Reads what `computer` said to a change, and follows the question when
    /// it says that it's gone.
    ///
    /// A Fonso's questions move with it to its new computer, and the old one
    /// then answers as if they had never existed. So a question is taken as
    /// gone only when no paired computer has it, this one read once more
    /// included. When one of them holds exactly the copy the person saw, still
    /// open, the same change is sent there once: the person already confirmed
    /// this change of this question.
    private func result(
        of change: AskChange, on computer: Int, followsFonso: Bool = true,
        _ reply: () async throws -> AskChangeReply
    ) async -> AskChangeResult {
        let gone: AskChangeResult
        do {
            let reply = try await reply()
            guard reply.saysGone else { return .reply(reply) }
            gone = .reply(reply)
        } catch {
            let tracked = error.unwrappingUndispatched as? ManagementTrackedCallError
            if let effect = tracked?.lostReplyEffect {
                return .lost(AwaitedOutcome(effect: effect, computer: computer, change: change))
            }
            let cause = tracked?.underlying ?? error
            if cause.managementCode == "ask_not_found" {
                gone = .failed(cause)
            } else if case .refused("not_found")? = cause as? AskPhotoSendError {
                // An answer with photos: its refusals are read as refusals of
                // the photos, this one too. With one computer that stands.
                gone = clients.count > 1 ? .reply(.answer(.notFound)) : .failed(cause)
            } else {
                return .failed(cause)
            }
        }
        guard clients.count > 1 else { return gone }
        // This computer showed the question open a moment ago and now says
        // that it's gone. It is on its way, or open there after all.
        guard followsFonso else { return .unlocated }
        switch await locate(change.requestID, goneFrom: computer) {
        case .nowhere:
            return gone
        case .unreadable:
            return .unlocated
        case let .found(record, holder):
            // The change isn't sent for a question that lies with another Fonso
            // now: only that Fonso may answer it.
            guard !isWithAnotherFonso(change.requestID), record.isPending == change.isForOpenQuestion, SettledCopy(record) == change.seen else {
                return .changed(record)
            }
            var change = change
            // A dismissal names the session that asked, which is the ask's own
            // field on the computer that has it.
            if case .dismissal = change.action, let session = record.askerSessionID, !session.isEmpty {
                change.action = .dismissal(askerSessionID: session)
            }
            let moved = change
            return await result(of: moved, on: holder, followsFonso: false) { try await transmit(moved, to: holder) }
        }
    }

    /// Photos are uploaded with each call, because a file belongs to the
    /// computer that takes the answer.
    private func transmit(_ change: AskChange, to computer: Int) async throws -> AskChangeReply {
        let id = change.requestID, client = clients[computer], revision = change.seen?.revision ?? 1
        if !change.photos.isEmpty { sentAnswerPhotos[id, default: []].formUnion(change.photos.map(\.id)) }
        switch change.action {
        case let .answer(text, reply):
            return .answer(try await client.persistAnswer(
                requestID: id, expectedRevision: revision, answer: text,
                photos: change.photos, replyText: reply, sleep: changeSleep))
        case let .form(_, answers):
            return .answer(try await client.persistFormAnswers(
                requestID: id, expectedRevision: revision, answers: answers,
                photos: change.photos, sleep: changeSleep))
        case let .dismissal(askerSessionID):
            return .dismissal(try await client.dismissAsk(
                requestID: id, askerSessionID: askerSessionID, expectedRevision: revision, sleep: changeSleep))
        case let .parking(parking, _):
            // A computer that opens closed questions again checks the revision, so
            // that an old tap can't put away a question that was opened since.
            return .parking(try await client.changeAskParking(
                requestID: id, change: parking, revision: openingAgainAllowed[id] == computer ? revision : nil, sleep: changeSleep))
        case let .openingAgain(opening, _):
            return .openedAgain(try await client.openAskAgain(requestID: id, revision: revision, change: opening, sleep: changeSleep))
        case let .clarification(text, atMs):
            return .clarification(try await client.requestAskClarification(
                requestID: id, requestText: text, atMs: atMs, photos: clarificationPhotos[id] ?? [], sleep: changeSleep))
        }
    }

    private enum QuestionPlace {
        case found(AskRequest, computer: Int)
        /// Every paired computer answered that it has no such question.
        case nowhere
        /// None has it, and at least one couldn't be read.
        case unreadable
    }

    /// Looks for a question that `computer` just said it doesn't have: on
    /// every other paired computer at once, then once more on `computer`. The
    /// one that has it is its computer from then on.
    ///
    /// Not every question goes along with a Fonso. A worker's question stays
    /// and is answered where it was, so finding it on no other computer
    /// doesn't show yet that it's gone.
    private func locate(_ requestID: String, goneFrom computer: Int) async -> QuestionPlace {
        guard clients.count > 1 else { return .nowhere }
        let reads = clients.indices.filter { $0 != computer }.map { index in
            (index, Task { () -> QuestionRead in
                do { return QuestionRead(record: try await self.readAskWithDecision(requestID, on: self.clients[index])) }
                catch { return QuestionRead(record: nil, failed: true) }
            })
        }
        var found: (record: AskRequest, computer: Int)?
        var unreadable = false
        for (index, read) in reads {
            let answer = await read.value
            if answer.failed { unreadable = true }
            guard let record = answer.record else { continue }
            if let held = found, !Self.isNewer(record, stamp: LiveEventStamp.of(record), than: StampedRecord(
                record: held.record, stamp: LiveEventStamp.of(held.record))) { continue }
            found = (record, index)
        }
        if found == nil {
            do {
                if let record = try await readAskWithDecision(requestID, on: clients[computer]) { found = (record, computer) }
            } catch {
                unreadable = true
            }
        }
        guard let found else { return unreadable ? .unreadable : .nowhere }
        if found.computer != computer {
            // The old computer's last list can still hold the question. Until
            // it is read again, that row would send the question's reads,
            // files and draft back there. The row moves along, so an open
            // question doesn't leave the list until the next reads.
            if found.record.isPending, !isWithAnotherFonso(requestID), lastReads[found.computer]?.page.asks.contains(where: { $0.requestID == requestID }) == false {
                lastReads[found.computer]?.page.asks.append(found.record)
                handIn(found.computer)
            }
            lastReads[computer]?.page.asks.removeAll { $0.requestID == requestID }
            handIn(computer)
        }
        noteComputer(found.computer, listing: requestID)
        if parkingAllowed[requestID] != nil { await refreshParkingAvailability(requestID: requestID) }
        return .found(found.record, computer: found.computer)
    }

    /// Handed from a read's task to the main actor that started it; both run
    /// there, so the record is never shared.
    private struct QuestionRead: @unchecked Sendable {
        let record: AskRequest?
        var failed = false
    }

    private struct QuestionNotLocated: Error {}

    /// Reads a question after a change of it failed, on its computer and, when
    /// that one no longer has it, on the others. Nil when every computer
    /// answered that it has none.
    private func readAfterFailure(_ requestID: String, on computer: Int) async throws -> AskRequest? {
        if let record = try await readAskWithDecision(requestID, on: clients[computer]) { return record }
        switch await locate(requestID, goneFrom: computer) {
        case let .found(record, _): return record
        case .nowhere: return nil
        case .unreadable: throw QuestionNotLocated()
        }
    }

    /// Shows what came of a change, other than a failure, which each change
    /// reads in its own way. `feedback` is false for a lost reply's outcome,
    /// which can come long after the tap.
    private func conclude(_ result: AskChangeResult, of change: AskChange, feedback: Bool = true) async -> AskRequest? {
        switch result {
        case let .reply(reply):
            if feedback {
                switch reply {
                case let .answer(outcome): Self.playAnswerFeedback(outcome)
                case .clarification: Haptics.play(.success)
                case .openedAgain: Haptics.play(.success)
                case .dismissal, .parking: break
                }
            }
            return await show(reply, to: change)
        case let .lost(awaited):
            return await settleLostMutation(awaited)
        case let .changed(record):
            if feedback { Haptics.play(.warning) }
            return await showChanged(record, instead: change)
        case .unlocated:
            if feedback { Haptics.play(.error) }
            setStatus(.failed(AskPageFailure.mayHaveMoved(
                while: change.failureAction, fonso: fonsoName(of: change))), for: change.requestID)
            return nil
        case .failed:
            return nil
        }
    }

    /// Shows a computer's reply to a change, from the reply itself or from
    /// the one the transport recorded after the connection lost it.
    private func show(_ reply: AskChangeReply, to change: AskChange) async -> AskRequest? {
        let requestID = change.requestID
        switch (reply, change.action) {
        case let (.answer(outcome), .form(ask, _)):
            return await formRecorded(outcome, ask: ask)
        case let (.answer(outcome), .answer(sent, _)):
            return await answerRecorded(outcome, sent: sent, requestID: requestID)
        case let (.dismissal(outcome), _):
            _ = await dismissalAnswered(outcome, requestID: requestID)
        case let (.parking(reply), .parking(_, ask)):
            await parkingRecorded(reply.keptForLater, for: ask)
        case let (.openedAgain, .openingAgain(_, ask)):
            await openedAgain(ask)
        case let (.clarification(thread), .clarification(text, atMs)):
            // The reader's own follow-up is local activity: the poll diff must
            // not announce it back at them as new agent activity.
            _ = clarificationRecorded(thread, requestID: requestID, text: text, atMs: atMs)
        default:
            break
        }
        return liveRecord(for: requestID)
    }

    /// Shows the copy of a question that a computer has now, when it isn't
    /// the open one the person changed: a revised question, or how it ended.
    private func showChanged(_ record: AskRequest, instead change: AskChange) async -> AskRequest? {
        let requestID = change.requestID
        guard !isWithAnotherFonso(requestID) else {
            // Its page says whose question it is. Nothing here was settled.
            applyLiveRecord(record)
            return nil
        }
        guard !record.isPending else {
            let shown = showRevised(record)
            // A returned record tells the page to clear its typed answer.
            if case .answer = change.action { return nil }
            return shown
        }
        applyLiveRecord(record)
        let match = Self.match(record, with: change)
        let outcome = Self.recordedOutcome(record, isOurs: match == .ours)
        let notice = match == .withoutPhotos ? Self.endedText(record, after: change) : nil
        switch change.action {
        case let .answer(sent, _):
            return await answerRecorded(outcome, sent: sent, requestID: requestID, notice: notice)
        case .form:
            return await formRecorded(outcome, ask: record, notice: notice)
        case .dismissal:
            _ = await dismissalAnswered(record.answeredAt != nil ? .alreadyAnswered : .alreadyResolved, requestID: requestID)
        case .openingAgain:
            // Closed as before, but another copy than the one on the page.
            actionNotice = ScopedAskNotice(requestID: requestID, text: Self.askRevisedText)
        case .parking, .clarification:
            settle(requestID, as: record)
            setStatus(.failed(AskPageFailure.askClosed), for: requestID)
            await refresh()
            await onAnswerRecorded?()
        }
        return liveRecord(for: requestID) ?? record
    }

    /// The reply a computer would give to an answer to this closed question.
    private static func recordedOutcome(_ record: AskRequest, isOurs: Bool) -> AskPersistAnswerOutcome {
        if record.canceledAt != nil { return .canceled(request: record) }
        return isOurs ? .answered(request: record, alreadyAnswered: true) : .answeredElsewhereOrAutoProceeded(request: record)
    }

    /// Says that the Fonso is moving when that is why a change was refused.
    /// The refusal itself proves that nothing was saved, so nothing is read.
    private func showMoving(_ error: any Error, of change: AskChange) -> Bool {
        guard error.isFonsoMoving else { return false }
        showFailure(error, of: change, while: change.failureAction)
        return true
    }

    private func showFailure(_ error: any Error, of change: AskChange, while action: AskPageFailure.Action) {
        if let failure = AskPageFailure.status(for: error, while: action, fonso: fonsoName(of: change)) {
            setStatus(failure, for: change.requestID)
        }
    }

    private func fonsoName(of change: AskChange) -> String? {
        switch change.action {
        case let .form(ask, _), let .parking(_, ask), let .openingAgain(_, ask): fonsoName(ask)
        case .answer, .dismissal, .clarification: newestCopy(of: change.requestID).flatMap { fonsoName($0) }
        }
    }

    // MARK: Lost replies

    /// A change sent from this phone whose reply was lost, with the effect id
    /// the transport gave the call and the computer it went to (an index into
    /// `clients`): the outcome is read back from that computer's transport
    /// store by that id.
    private struct AwaitedOutcome {
        let effect: String
        let computer: Int
        let change: AskChange
    }

    /// Lost calls whose outcome isn't known yet, by request id. Held in memory
    /// only, like every ask: after a relaunch the page reads the record fresh,
    /// and an answer sent again to an answered ask gets prefrontal's own "already
    /// answered".
    private var awaitedOutcomes: [String: AwaitedOutcome] = [:]
    /// Requests whose lost call is being looked up right now, so the page, the
    /// poll and the foreground never ask about one call twice at once.
    @ObservationIgnored private var resolvingOutcomes = Set<String>()

    /// Whether an answer, form or dismissal sent from here lost its reply and
    /// the transport hasn't said yet what became of it. Nothing more can be
    /// sent for the ask meanwhile: a second answer could land beside the first.
    func isAwaitingOutcome(_ requestID: String) -> Bool {
        awaitedOutcomes[requestID] != nil
    }

    /// Asks the transport again what became of a lost call for this ask, and
    /// shows the answer when it has one. Sends nothing to the computer. Does
    /// nothing when no call is awaited for the ask, or a lookup for it is
    /// already running. Called when the ask's page is shown or comes back to
    /// the foreground, and in the background on each poll
    /// (`resolveAwaitedOutcomesInBackground`).
    @discardableResult
    func resolveAwaitedOutcome(requestID: String) async -> AskRequest? {
        guard let awaited = awaitedOutcomes[requestID], !resolvingOutcomes.contains(requestID) else { return nil }
        resolvingOutcomes.insert(requestID)
        defer { resolvingOutcomes.remove(requestID) }
        return await settleLostMutation(awaited)
    }

    /// Starts a lookup for each lost call not already being looked up, or
    /// only for `requestID`'s, without waiting for them: a lookup can wait up
    /// to `SettledMutation.lookupTimeout`, which a poll must not.
    private func resolveAwaitedOutcomesInBackground(only requestID: String? = nil) {
        let pending = requestID.map { [$0] } ?? Array(awaitedOutcomes.keys)
        for id in pending where awaitedOutcomes[id] != nil && !resolvingOutcomes.contains(id) {
            Task { [weak self] in _ = await self?.resolveAwaitedOutcome(requestID: id) }
        }
    }

    /// Decides a call whose reply was lost from what the transport recorded
    /// for its effect id, never from the ask merely reading pending: a pending
    /// read proves nothing while the transport may still deliver the call.
    ///
    /// A recorded reply or refusal is shown as if it had come back directly,
    /// and a call proved never sent can be sent again. A call settled as
    /// possibly delivered, or whose outcome the transport no longer holds, is
    /// final, so the record then decides it. When the outcome isn't known yet
    /// (the lookup timed out, found the store closed, or failed with an error
    /// that can't be sorted), the ask's record can still show the call
    /// landed; otherwise the call stays awaited, and is asked about again
    /// later.
    ///
    /// A recorded answer that the question is gone follows the question to
    /// its Fonso's new computer, as a direct one does (`result(of:on:)`). The
    /// call stays awaited meanwhile, so nothing else is sent for the question.
    private func settleLostMutation(_ awaited: AwaitedOutcome) async -> AskRequest? {
        let change = awaited.change, requestID = change.requestID
        let refused: Bool
        let result: AskChangeResult
        switch await clients[awaited.computer].settledMutation(effect: awaited.effect, method: change.method) {
        case let .reply(body):
            refused = false
            result = await self.result(of: change, on: awaited.computer) { try read(body, as: change) }
        case let .refused(error), let .notSent(error):
            refused = true
            result = await self.result(of: change, on: awaited.computer) { throw error }
        case let .indeterminate(error):
            return await readAfterLostReply(awaited, verdictIsFinal: true, error: error)
        case let .unknown(error):
            return await readAfterLostReply(awaited, verdictIsFinal: false, error: error)
        }
        if case let .lost(next) = result { return await settleLostMutation(next) }
        awaitedOutcomes[requestID] = nil
        guard case let .failed(error) = result else {
            setStatus(.live, for: requestID)
            return await conclude(result, of: change, feedback: false)
        }
        guard !refused else {
            // Nothing was recorded, and sending again is safe.
            showNotRecorded(error, of: change)
            return nil
        }
        setStatus(.live, for: requestID)
        return await showRecordedRefusal(error, of: awaited)
    }

    /// Reads the reply the transport recorded for a lost call by the same
    /// rules as a reply that came back.
    private func read(_ body: Data, as change: AskChange) throws -> AskChangeReply {
        let requestID = change.requestID
        switch change.action {
        case .parking:
            return .parking(try AskReplies.parking(body, requestID: requestID))
        case let .openingAgain(opening, _):
            return .openedAgain(try AskReplies.openedAgain(body, by: opening, requestID: requestID))
        case .clarification:
            try AskPhotos.checkReply(body, hasPhotos: clarificationPhotos[requestID]?.isEmpty == false)
            return .clarification(try AskReplies.clarification(body))
        case .answer:
            try AskPhotos.checkReply(body, hasPhotos: !change.photos.isEmpty)
            return .answer(try AskReplies.answerOutcome(body))
        case .form:
            try AskPhotos.checkReply(body, hasPhotos: !change.photos.isEmpty)
            return .answer(try AskReplies.formOutcome(body))
        case .dismissal:
            return .dismissal(try AskReplies.dismissOutcome(body))
        }
    }

    /// Shows a recorded reply that didn't take the change. A reply this build
    /// can't read still means the computer took the call, so the record
    /// decides.
    private func showRecordedRefusal(_ error: any Error, of awaited: AwaitedOutcome) async -> AskRequest? {
        let change = awaited.change, requestID = change.requestID
        if let refusal = error as? AskOptionRemovedError { return optionRemoved(refusal, requestID: requestID) }
        if let revised = error as? AskRevised {
            if case .answer = change.action { sentAnswerPhotos[requestID] = nil }
            let record = await askRevised(revised, requestID: requestID)
            if case .answer = change.action { return nil }
            return record
        }
        if let refusal = error as? AskFormAnswersRefused, case let .form(ask, _) = change.action {
            return await formAnswersRefused(refusal, ask: ask)
        }
        if showMoving(error, of: change) { return nil }
        switch change.action {
        case .answer:
            if showRetireRefusal(error, requestID: requestID) || showPhotoFailure(error, requestID: requestID) { return nil }
        case .form:
            if showPhotoFailure(error, requestID: requestID) { return nil }
        case .clarification:
            if showPhotoFailure(error, requestID: requestID, clarification: true) { return nil }
        case .dismissal, .parking:
            break
        case .openingAgain:
            await openingAgainFailed(error, of: change)
            return liveRecord(for: requestID)
        }
        return await readAfterLostReply(awaited, verdictIsFinal: true, error: error)
    }

    /// Says that a lost call was not recorded, in the words a direct failure
    /// of the same call gets, so the person can send it again.
    private func showNotRecorded(_ error: any Error, of change: AskChange) {
        let requestID = change.requestID
        askStatuses[requestID] = nil
        let action: AskPageFailure.Action
        switch change.action {
        case let .parking(parking, _):
            action = .parking(parking)
        case let .openingAgain(opening, _):
            action = .openingAgain(opening)
        case .clarification:
            if !error.isFonsoMoving, showPhotoFailure(error, requestID: requestID, clarification: true) { return }
            action = .question
        case .dismissal:
            if !error.isFonsoMoving, showPhotoFailure(error, requestID: requestID) { return }
            if noteDismissUnknownMethod(error, requestID: requestID) { return }
            action = .dismissalNotRecorded
        case .answer, .form:
            if !error.isFonsoMoving, showPhotoFailure(error, requestID: requestID) { return }
            action = .answerNotRecorded
        }
        showFailure(error, of: change, while: action)
    }

    /// Reads the ask once when a lost call has no usable reply: the transport
    /// recorded none, or one this build can't read. A record that has moved
    /// on shows how it ended, whoever ended it. A record still pending means
    /// the call wasn't recorded only when `verdictIsFinal`, that is when the
    /// transport will never deliver it; otherwise the call stays awaited.
    private func readAfterLostReply(
        _ awaited: AwaitedOutcome, verdictIsFinal: Bool, error: any Error
    ) async -> AskRequest? {
        let change = awaited.change, requestID = change.requestID
        let record: AskRequest?
        do {
            record = try await readAfterFailure(requestID, on: awaited.computer)
        } catch {
            keepAwaiting(awaited, error: error)
            return nil
        }
        if case let .openingAgain(_, ask) = change.action {
            if let record, ask.wasOpenedAgain(as: record) {
                awaitedOutcomes[requestID] = nil
                await openedAgain(ask)
                return liveRecord(for: requestID) ?? record
            }
            if verdictIsFinal || record == nil {
                awaitedOutcomes[requestID] = nil
                showNotRecorded(error, of: change)
            } else {
                keepAwaiting(awaited, error: error)
            }
            return nil
        }
        if case let .parking(parking, _) = change.action {
            guard let record, record.isPending else {
                awaitedOutcomes[requestID] = nil
                if let record { applyLiveRecord(record) }
                setStatus(.failed(AskPageFailure.askClosed), for: requestID)
                return record
            }
            if parking.matches(record.appParkMark) {
                awaitedOutcomes[requestID] = nil
                applyLiveRecord(record, acceptsParkingMark: true)
                await parkingRecorded(record.keptForLater, for: record)
                return record
            }
            if verdictIsFinal {
                awaitedOutcomes[requestID] = nil
                showNotRecorded(error, of: change)
            } else {
                keepAwaiting(awaited, error: error)
            }
            return nil
        }
        guard let record else {
            // The record is gone (consumed or expired), so the ask is settled
            // one way or another and leaves the pending list.
            awaitedOutcomes[requestID] = nil
            settle(requestID, gone: true)
            if case .form = change.action { formDrafts[requestID] = nil }
            actionNotice = ScopedAskNotice(requestID: requestID, text: String(localized: .Asks.cantNotOpen))
            setStatus(.live, for: requestID)
            await refresh()
            await onAnswerRecorded?()
            return nil
        }
        if case let .clarification(text, atMs) = change.action {
            if record.thread?.contains(where: { $0.who == "user" && $0.text == text && $0.atMs == atMs }) == true {
                awaitedOutcomes[requestID] = nil
                _ = clarificationRecorded(record.thread ?? [], requestID: requestID, text: text, atMs: atMs)
                applyLiveRecord(record)
                return record
            }
            if verdictIsFinal {
                awaitedOutcomes[requestID] = nil
                showNotRecorded(error, of: change)
            } else {
                keepAwaiting(awaited, error: error)
            }
            return nil
        }
        guard record.isPending else {
            awaitedOutcomes[requestID] = nil
            if case let .answer(sent, _) = change.action {
                noteRecordedAnswer(record.answer, sent: sent, requestID: requestID)
            }
            if !change.photos.isEmpty { answerPhotos[requestID] = nil }
            settle(requestID, as: record)
            actionNotice = ScopedAskNotice(requestID: requestID, text: Self.endedText(record, after: change))
            if case .form = change.action { formDrafts[requestID] = nil }
            setStatus(.live, for: requestID)
            await refresh()
            await onAnswerRecorded?()
            return record
        }
        guard verdictIsFinal else {
            keepAwaiting(awaited, error: error)
            return nil
        }
        // Final and still pending: the call will never land, so it wasn't
        // recorded and can be sent again.
        awaitedOutcomes[requestID] = nil
        showNotRecorded(error, of: change)
        return nil
    }

    /// Keeps a lost call awaited, with the page saying its outcome isn't
    /// known yet. Clarifications and dismissals each use their own words.
    private func keepAwaiting(_ awaited: AwaitedOutcome, error: any Error) {
        let change = awaited.change
        awaitedOutcomes[change.requestID] = awaited
        switch change.action {
        case let .parking(parking, _): showFailure(error, of: change, while: .parking(parking))
        case .openingAgain: setStatus(.failed(String(localized: .Asks.againSettling)), for: change.requestID)
        case .dismissal: showFailure(error, of: change, while: .dismissal)
        case .clarification: setStatus(.clarificationUnsettled, for: change.requestID)
        case .answer, .form: setStatus(.unsettled, for: change.requestID)
        }
    }

    /// How the recorded answer of a closed question compares with the one that
    /// this phone sent and got no reply to.
    private enum RecordedMatch {
        case ours
        /// The same words, but the photos sent with them aren't there. The
        /// computer saves an answer and its photos together, so somebody gave
        /// this answer elsewhere, and the photos didn't reach the Fonso.
        case withoutPhotos
        case other
    }

    private static func match(_ record: AskRequest, with change: AskChange) -> RecordedMatch {
        switch change.action {
        case let .answer(sent, _):
            guard record.answer == sent else { return .other }
        case let .form(ask, sent):
            let round = AskForm.currentRound(of: ask)?.round ?? ask.round ?? 0
            let recorded = record.rounds?.first { $0.round == round }?.answers
            guard AskFormAnswerValue.recorded(recorded, match: sent) else { return .other }
            // The record lists only the photos of its latest round. Once a
            // later one is there, it can't say which went with this one.
            guard AskForm.currentRound(of: record)?.round == round else { return change.photos.isEmpty ? .ours : .other }
        case .dismissal, .clarification, .parking, .openingAgain:
            return .other
        }
        if AskPhotos.recorded(record.answerAttachments, match: change.photos) { return .ours }
        return change.photos.isEmpty ? .other : .withoutPhotos
    }

    /// The notice for an ask that ended while the reply to a change of it was
    /// lost: whether the record shows this phone's own answer, photos
    /// included, or something else.
    private static func endedText(_ record: AskRequest, after change: AskChange) -> String {
        let match = Self.match(record, with: change)
        switch change.action {
        case .answer:
            if match == .ours { return String(localized: .Asks.noticeAnswerSent) }
            let ended = String(localized: .Asks.noticeAlreadyAnswered)
            return match == .withoutPhotos ? "\(ended) \(AskPhotos.leftBehindText(change.photos.count))" : ended
        case .form:
            if match == .ours { return String(localized: .Asks.noticeAnswersSent) }
            let ended = String(localized: .Asks.noticeAlreadyAnsweredForm)
            return match == .withoutPhotos ? "\(ended) \(AskPhotos.leftBehindText(change.photos.count, answers: true))" : ended
        case .dismissal:
            if record.canceledAt != nil { return AskDismissOutcome.dismissed.presentation }
            if record.answeredAt != nil { return AskDismissOutcome.alreadyAnswered.presentation }
            return AskDismissOutcome.alreadyResolved.presentation
        case .clarification, .parking, .openingAgain:
            return String(localized: .Asks.cantNotOpen)
        }
    }
}

/// Returns prose only for an error a reader is entitled to see.
///
/// Cancellation is control flow: an owning task stopped or a newer read replaced
/// this one. Presenting it would claim the retained content failed when no result
/// was attempted to completion.
func readerFacingError(_ error: Error) -> String? {
    if error.storeBusyRetryDelay != nil { return nil }
    guard error.isCancellation == false else { return nil }
    return shortError(error)
}

/// Renders error text for status surfaces. A computer's refusal shows only its
/// code: the refusal's message is written for the computer's logs, the screen
/// already says in the app's own words what failed, and the code is what a
/// person reporting the failure needs to quote. Transport failures carry
/// per-candidate stages, traces, and refusal codes whose TAIL is usually the
/// part that matters, and a short cap would cut off exactly that, so the cap
/// is generous and only guards against pathological dumps.
func shortError(_ error: Error) -> String {
    if let code = error.managementCode { return code }
    let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    return message.count > 4000 ? String(message.prefix(4000)) + "…" : message
}

