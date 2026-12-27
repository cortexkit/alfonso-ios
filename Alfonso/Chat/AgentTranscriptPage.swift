import Foundation
import CoreFoundation
import CoreGraphics

/// A video's display geometry, independent of whether the reader can make a still.
struct TranscriptVideoFacts: Codable, Hashable, Sendable {
    let width: Int
    let height: Int
    let durationMs: Int?
    let codec: String

    var size: CGSize { CGSize(width: width, height: height) }
    var durationLabel: String? { ChatLibraryVideo.formatDuration(seconds: durationMs.map { $0 / 1000 }) }

    static func decode(_ raw: Any?) -> Self? {
        guard let facts = raw as? [String: Any],
              let width = facts["width"] as? Int, width > 0,
              let height = facts["height"] as? Int, height > 0,
              let codec = facts["codec"] as? String else { return nil }
        let duration = (facts["durationMs"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        return Self(width: width, height: height, durationMs: duration, codec: codec)
    }
}

/// A file carried by a message, as the transcript describes it.
///
/// Transcript pages carry only the descriptor fields. A separately fetched,
/// bounded thumbnail may later be overlaid for rendering without putting image
/// bytes into the paged operation.
///
/// Every field is optional because the producer fills them from what the harness
/// happened to record, and a message losing its whole file list to one absent
/// field would be a worse answer than describing the file incompletely.
struct AgentMessageFile: Equatable, Sendable {
    /// The file's media type, e.g. `image/png`.
    var mime: String?
    var filename: String?
    /// Size of the file itself, not of its encoded form.
    ///
    /// Absent for a file the harness stored as a remote link, where the producer
    /// has no bytes to measure — left nil rather than guessed, since a fabricated
    /// size reads exactly like a real one.
    var byteCount: Int?
    /// Names the staged upload this file came from, when it took that path.
    ///
    /// Present only for files uploaded in chunks — a photo sent from this device
    /// carries one, a file attached at a desktop does not — so a reader must render
    /// a descriptor with no handle just as readily as one with it.
    var attachmentID: String?
    /// The part's stable index inside its recorded message, when the descriptor
    /// does not carry an attachment ID of its own.
    var partIndex: Int?
    /// The image's own pixel dimensions, as recorded in the source file.
    ///
    /// These describe the FILE, not the thumbnail that may later be fetched for
    /// it, and they exist so a row can reserve the space a picture will occupy
    /// before holding any of its pixels. Both can be absent on a first read.
    /// Digest-addressed images then reserve a fixed frame for this draw; legacy
    /// descriptors without dimensions retain their named-file fallback.
    var width: Int?
    var height: Int?
    /// Thumbnail bytes fetched separately from the transcript page. This is
    /// presentation state and is never decoded from the page itself.
    var thumbnail: Data?
    /// Pixel geometry reported with the fetched bytes, rather than the original
    /// file geometry above. Zoom must be bounded by pixels actually held locally.
    var thumbnailWidth: Int?
    var thumbnailHeight: Int?
    /// Where this phone's own copy of the photo is stored: the sent message and
    /// the file's index among all of that message's files. It is set only when
    /// that exact copy was found, never guessed from where the file falls among
    /// the message's images alone.
    var localPhotoKey: SentPhotoKey? = nil
    var isStoredPart: Bool = false
    var sha256: String? = nil
    var video: TranscriptVideoFacts? = nil
    /// Terminal thumbnail refusal and committed frame geometry are screen state,
    /// not facts to persist in the transcript cache.
    var mediaUnavailable = false
    var mediaLayoutSize: CGSize? = nil
    var mediaCropsToFill = false

    var isMediaImage: Bool {
        sha256 != nil && (mime?.hasPrefix("image/") == true || declaredPixelSize != nil || localPhotoKey != nil)
    }

    var thumbnailPixelSize: CGSize? {
        guard let thumbnailWidth, let thumbnailHeight,
              thumbnailWidth > 0, thumbnailHeight > 0
        else { return nil }
        return CGSize(width: thumbnailWidth, height: thumbnailHeight)
    }

    /// The space this file will occupy once its picture arrives, if that is known.
    ///
    /// Zero and negative values are refused even though the contract forbids
    /// them: a producer bug must degrade to the named-file fallback rather than
    /// to a row of no height, which would swallow its own content silently.
    var declaredPixelSize: CGSize? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// A short label for a file whose name is missing, so the reader still sees
    /// what kind of thing arrived rather than a blank row.
    ///
    /// A file attached from a desktop arrives named by its ABSOLUTE PATH on that
    /// machine, so the row would otherwise read
    /// "/Users/someone/Downloads/Screenshot 2026-08-22 at 18.04.11.png" — mostly
    /// somebody's home directory, truncated before the part that identifies the
    /// file. The last component is the whole informational content of the name;
    /// the rest is a machine layout the reader did not ask about and cannot act
    /// on. A slash cannot occur inside a filename on any platform serving these.
    /// A backslash can, except on Windows, so `ComputerPath` splits on it only in
    /// a Windows path and never divides a name that was whole.
    var displayName: String {
        if let filename, filename.isEmpty == false {
            let leaf = ComputerPath(filename).parts.last.map(String.init)
            if let leaf, leaf.isEmpty == false { return leaf }
            return filename
        }
        guard let mime, let kind = mime.split(separator: "/").first else { return "File" }
        return kind.prefix(1).uppercased() + kind.dropFirst()
    }
}

/// The producer and model that generated a transcript turn, when reported.
struct AgentTranscriptModel: Codable, Equatable, Hashable, Sendable {
    let providerID: String
    let modelID: String
}

struct TranscriptHostFrame: Codable, Equatable, Sendable {
    let partKey: String
    let code: String

    static func decode(_ raw: Any?, parts: [TranscriptUserPart]) -> [Self] {
        guard let entries = raw as? [[String: Any]] else { return [] }
        let partCounts = Dictionary(parts.compactMap { $0.partKey.map { ($0, 1) } }, uniquingKeysWith: +)
        var seen: Set<String> = []
        var frames: [Self] = []
        for entry in entries {
            guard let key = entry["partKey"] as? String, !key.isEmpty,
                  let code = entry["code"] as? String, !code.isEmpty,
                  partCounts[key] == 1, seen.insert(key).inserted else { return [] }
            frames.append(Self(partKey: key, code: code))
        }
        return frames
    }
}

struct TranscriptUserPart: Codable, Equatable, Sendable {
    let partKey: String?
    let text: String
    let isInjected: Bool
    let notice: TranscriptNoticeMark?

    static func decode(_ raw: Any) -> Self? {
        guard let part = raw as? [String: Any], let type = part["type"] as? String,
              type == "text" || type == "injected", part["host"] as? Bool != true,
              let text = part["text"] as? String else { return nil }
        return Self(partKey: part["partKey"] as? String, text: text, isInjected: type == "injected",
                    notice: type == "injected" ? TranscriptNoticeMark.decode(part["notice"] ?? part) : nil)
    }
}

enum TranscriptUserContent {
    case words(String)
    case notice(partKey: String, mark: TranscriptNoticeMark?, text: String)
}

/// Keeps the transcript parts' order without saving a second, joined copy of the words.
@propertyWrapper
struct TranscriptMessageProse: Codable, Equatable, Sendable {
    enum Part: Codable, Equatable, Sendable {
        case text(String), reasoning(Int), call(Int), said(Int)
    }

    private var answer: String?
    var parts: [Part]? = nil

    init(wrappedValue: String) { answer = wrappedValue }

    var wrappedValue: String {
        get { answer ?? parts?.compactMap { if case .text(let text) = $0 { text } else { nil } }
            .joined(separator: "\n\n") ?? "" }
        set { self = Self(wrappedValue: newValue) }
    }

    var projectedValue: Self {
        get { self }
        set { self = newValue }
    }

    static func ordered(_ parts: [Part]) -> Self {
        var result = Self(wrappedValue: "")
        result.answer = nil
        result.parts = parts
        return result
    }
}

/// One message in an agent's conversation.
///
/// Mirrors the field layout that `session.transcript_page` serves, which is
/// deliberately the same layout the daemon's session-runner module already uses
/// for its own transcripts. The SDK ships an equivalent type but does not allow
/// it to be constructed outside its own package, so what is reused here is the
/// WIRE FORMAT rather than the type — which is the part that carried the value,
/// since agreeing on field names is what avoids a negotiation, not sharing a
/// struct.
struct AgentTranscriptMessage: Identifiable, Equatable, Sendable {
    /// Position in the transcript frame; cursors and numbered rows use it within that frame.
    var ordinal: Int64
    var role: String
    /// Stable host identity used to address one of this message's file parts.
    /// Absent on transcript providers that do not expose message identities.
    var messageID: String?
    /// The id a phone sent this user turn under (`clientMessageId`). The
    /// computer adds it once it has matched the turn to the message in the
    /// agent's own conversation history, so a phone's turn may arrive without
    /// it at first. Other turns never carry one.
    var clientMessageID: String? = nil
    /// A module relayed this turn; its user role does not make it a phone send.
    var origin: TranscriptMessageOrigin? = nil
    var speaksFor: TranscriptSpeaksFor? = nil
    var notice: TranscriptNoticeMark? = nil
    var sentBy: TranscriptMessageOrigin? = nil
    /// The Simple transcript shows this as a line from a call, not a typed message.
    var handOff = false
    /// Drawn pale: the unfinished end of a reply that the person stopped.
    var isStopped = false
    var wakeResolution: SessionWakeResolution? = nil
    var wakeRoomTitles: [String: String] = [:]
    var noticeMeasurement: ToolRowMeasurement? = nil
    /// Local presentation state, changed only by the reader and never cached.
    var noticeExpanded = false
    var showsOnlyWakeAskAnswers = false
    var drawsReplyBubble = false
    /// Lets the stored reply use the live cell without changing its host id.
    var orderedReplyRowID: String? = nil
    /// Ordered prose when transcript parts provide an order; otherwise, the joined answer.
    @TranscriptMessageProse var text: String
    /// One line per non-text block: tool calls as summaries, and withheld tool
    /// outputs as explicit elision markers.
    var blockSummaries: [String]
    /// Internal work the agent exposed separately from its outward reply.
    ///
    /// Kept separate from `text` so a reader can hide this high-volume secondary
    /// content without changing what the agent said.
    var reasoning: [String] = []
    /// Each piece of `reasoning`'s part key, in the same order; empty when the
    /// host gave none. Magic Context says which parts it dropped by this key.
    var reasoningPartKeys: [String] = []
    /// The `order` of every stored reply part, as the ordered chat feed
    /// numbers the blocks of a reply (`OrderedLiveChat`). Empty for older
    /// entries, for runners that don't order their replies, and for a reply
    /// whose orders are malformed. Only the ordered live reader reads it, to
    /// hand each live block over to the stored part with the same order.
    var storedPartOrders: [Int] = []
    /// Order of the final answer, even when thinking follows it.
    var storedFinalTextOrder: Int? = nil
    /// The tool calls this message made, in order.
    ///
    /// Empty on messages that called nothing and on older hosts that did not
    /// expose tool activity.
    var toolCalls: [AgentToolCall] = []
    var spokenMessages: [TranscriptSpokenMessage] = []
    /// The plan of the step that wrote this row, not the current chat plan.
    var replyMethod: String? = nil
    /// Distinguishes a strip of chips between two outward messages in this turn.
    var toolStrip: String? = nil
    /// Small copies of files this message carried, kept by THIS DEVICE when it sent
    /// them. Never read from the wire.
    ///
    /// A page describes a file's name and size but carries no bytes, so a landed
    /// photo would otherwise render as a line of text — including the photo the
    /// reader watched themselves send moments earlier, which turns into a caption
    /// the instant its turn arrives.
    ///
    /// Filled in when a local record is retired by the turn it became, so the
    /// picture survives the handover instead of being discarded with the record.
    var localPreviews: [Data] = []
    /// Original Photos videos attached to this phone's matching sent record.
    var localVideos: [SentAttachment] = []
    var localVideoIndices: [Int] = []
    /// Original sent-record keys, parallel to the inherited image previews.
    /// Server message ids and image-only preview positions are not store keys.
    var localPhotoKeys: [SentPhotoKey] = []
    /// Files other than photos and library videos that THIS DEVICE sent with
    /// the turn, taken from its sent record matched by `clientMessageId`.
    /// Never read from the wire and never cached: the stored copy of such a
    /// message is text only, so without these the files vanish when it lands.
    var localFiles: [AgentMessageFile] = []
    /// The words and upload paths THIS DEVICE sent for the turn, when its sent
    /// record knows them. Used only to hide the `Uploaded file:` lines the
    /// phone appended (`showingTypedWords`). Never read from the wire.
    var sentUploadText: SentUploadText? = nil
    /// True when THIS DEVICE sent the turn from a voice recording, read from
    /// its local sent record (`SentMessage.fromRecording`), matched by the
    /// turn's `clientMessageId`. Never read from the wire. Its bubble draws a
    /// small microphone mark.
    var fromRecording = false


    /// Files this message carried.
    ///
    /// Empty when it carried none. The producer omits the array entirely in that
    /// case rather than sending an empty one, so absence and emptiness mean the
    /// same thing here and neither needs distinguishing.
    var files: [AgentMessageFile] = []
    /// Generator identity carried as response data, never used as turn identity.
    var model: AgentTranscriptModel? = nil
    /// The reply stamp the runner stored with this message (`richUi` with a
    /// dialect and a catalog digest), when the runner teaches the reply
    /// dialect. The producer attaches it only to assistant rows; Occipital
    /// serves it on transcript rows, and unknown fields inside it are
    /// ignored by the decoder. Absent on every reply stored before stamps.
    var richUi: RichReplyStamp? = nil
    /// The network in effect when this message was written, as served on
    /// the row itself (`yes`, `no` or `unknown`). It is not inside `richUi`.
    /// A non-string, a missing field and an unknown spelling all read as
    /// unknown where the row is drawn (see `richNetwork`).
    var network: String? = nil
    var modelFallback: TranscriptModelFallback? = nil
    /// When the message was created, in epoch milliseconds.
    ///
    /// Absent when the harness recorded no time. Left nil rather than defaulted,
    /// because every substitute is a lie a reader cannot see through: zero reads
    /// as 1970 and "now" reads as a message that just arrived.
    var createdAtMs: Int64?
    /// Whether the harness finished writing this message.
    var completion: MessageCompletion = .incomplete

    var error: AgentTranscriptError? = nil

    var replyError: AgentTranscriptError? { role == "assistant" ? error : nil }

    /// A beforeCursor row has an id and served order, but no ordinal to compare.
    var isUnnumbered: Bool = false
    /// Occipital's opaque page version, absent when the projection has no reader frame.
    var transcriptFrame: String? = nil

    /// The stored entry could not be read. Its identity and order remain valid,
    /// but its content must be replaced by a local presentation marker.
    var unreadable: Bool = false
    /// Parts omitted by the computer while the rest of the message stays readable.
    var unreadableParts: Int = 0

    /// Host-authored parts retain codes only, never the host's raw words.
    var hostCodes: [String] = []
    var hasOnlyHostParts: Bool = false
    // Framed rows and Simple pages draw from these ordered parts. Unframed
    // Full rows leave this unset and keep drawing the joined text.
    var userParts: [TranscriptUserPart]? = nil
    var hostFrames: [TranscriptHostFrame] = []
    var expandedFramedNoticeKeys: Set<String> = []

    var userContent: [TranscriptUserContent] {
        guard let userParts else { return text.isEmpty ? [] : [.words(text)] }
        let frameKeys = Set(hostFrames.map(\.partKey))
        return userParts.compactMap { part in
            guard !part.text.isEmpty else { return nil }
            if part.isInjected, let key = part.partKey, frameKeys.contains(key) {
                return .notice(partKey: key, mark: part.notice, text: part.text)
            }
            return .words(part.text)
        }
    }

    func hasFramedNotice(partKey: String) -> Bool {
        hostFrames.contains { $0.partKey == partKey } && (userParts?.contains {
            $0.partKey == partKey && $0.isInjected && !$0.text.isEmpty
        } ?? false)
    }

    var isHostOnly: Bool {
        hasOnlyHostParts && isFromUser && text.isEmpty && files.isEmpty && localFiles.isEmpty
            && localPreviews.isEmpty && localVideos.isEmpty && reasoning.isEmpty && blockSummaries.isEmpty && toolCalls.isEmpty
    }

    var hostNotes: [String] {
        guard isFromUser else { return [] }
        return hostCodes.compactMap { code in
            switch code {
            case "interrupted": "You stopped the previous reply."
            case "interrupted_for_tool_use": "You stopped the reply during a tool call."
            case "continued_after_interruption": "The reply was cut off, so the Fonso was asked to go on."
            case "continued_after_restart": "The Fonso's host restarted, so the Fonso was asked to go on."
            case "continued_after_output_limit": "The reply reached its length limit, so the Fonso was asked to go on."
            default: nil
            }
        }
    }

    var id: Int64 { ordinal }

    /// Reasoning parts in their served order, with a paragraph boundary between them.
    var reasoningText: String { reasoning.joined(separator: "\n\n") }

    /// Image bytes are addressed only by the digest supplied on the transcript.
    func thumbnailReference(forFileAt index: Int) -> TranscriptAttachmentThumbnailReference? {
        guard files.indices.contains(index), let digest = files[index].sha256 else { return nil }
        return .mediaDigest(digest)
    }

    /// Whether this message is a fragment of one that was never finished.
    ///
    /// True only when the daemon reports completion AND says this message has none
    /// AND enough time has passed that it cannot still be arriving. A message being
    /// written right now is also incomplete, and rendering that as truncated would
    /// be its own wrong answer — the reader would distrust text that is about to
    /// finish.
    ///
    /// The window is generous because the cost is asymmetric: calling a live message
    /// abandoned is worse than being slow to mark a dead one, and a message that is
    /// genuinely abandoned stays that way forever.
    func isAbandoned(now: Date = Date()) -> Bool {
        // Only an agent's own reply can be judged. The harness stamps completion when
        // it finishes GENERATING, so a message it did not generate never carries one
        // — a user's turn has no stamp by construction, and reading that absence as
        // "unfinished" marks every message the reader ever sent.
        guard role == "assistant" else { return false }
        guard case .incomplete = completion, let createdAtMs else { return false }
        let age = now.timeIntervalSince1970 - Double(createdAtMs) / 1000
        return age > Self.abandonedAfterSeconds
    }

    /// How long an unfinished message may stay unfinished before it is called dead.
    ///
    /// An hour: measured across 906k assistant messages, unfinished ones split
    /// cleanly into a handful under an hour old and hundreds far older, with nothing
    /// in between — so the threshold sits in an empty region rather than cutting
    /// through a distribution.
    static let abandonedAfterSeconds: TimeInterval = 3600

    /// Whether a step says something besides its words and calls.
    var hasStepNote: Bool { role == "assistant" && (modelFallback != nil || replyError != nil || isAbandoned()) }

    var withoutStepNote: Self {
        var message = self
        message.modelFallback = nil
        message.error = nil
        if case .incomplete = completion { message.completion = .unknown }
        return message
    }

    /// The step's note without its words and calls.
    var onlyStepNote: Self {
        var note = Self(ordinal: ordinal, role: role, messageID: messageID, text: "", blockSummaries: [])
        note.modelFallback = modelFallback
        note.error = error
        note.completion = completion
        note.createdAtMs = createdAtMs
        return note
    }

    /// Whether the user sent this message.
    ///
    /// Derived from the role because the board projection the chat surface
    /// normally renders carries only an agent's outward messages: a user's own
    /// turns appear nowhere in it, and this read model is the only place they
    /// arrive.
    var isFromUser: Bool { role == "user" }
}

/// Whether a message finished being written.
enum MessageCompletion: Equatable, Hashable, Sendable {
    /// Completed at this epoch-millisecond time.
    case completed(atMs: Int64)
    /// Reported, and this message has no completion: it was never finished.
    case incomplete
    /// The harness keeps no record of whether this message finished, so the
    /// phone doesn't judge it: a missing finish time proves nothing here.
    case unknown
}

/// One tool invocation, with the arguments it was called with.
///
/// Ordinary pages carry output sizes rather than output text. An exact read may
/// also carry output text; retaining it lets a tool page use that existing read
/// without requesting output separately.
struct AgentToolCall: Identifiable, Equatable, Hashable, Sendable {
    /// The tool's name, as the harness records it.
    var name: String
    /// The call's arguments as compact JSON text.
    ///
    /// Text rather than a decoded object, deliberately: the value is capped, and a
    /// truncated object would fail to decode entirely while truncated text still
    /// renders. The cut lands on a character boundary, so it never arrives with a
    /// torn multi-byte character.
    var argumentsJSON: String
    /// Whether the arguments were cut to fit the cap.
    ///
    /// Always sent by the producer, both values. Read as `true` when missing:
    /// a build that cannot find this field does not know whether it is looking at
    /// a whole value, and claiming completeness it cannot verify is the failure
    /// worth avoiding — a cut command that looks whole is worse than no command at
    /// all, because the reader believes they know what ran.
    var argumentsTruncated: Bool
    /// The size of the withheld output, when the host recorded one.
    ///
    /// Absent means no output was recorded, not zero bytes. Never defaulted: a
    /// fabricated zero reads as a tool that returned nothing.
    var outputBytes: Int64?

    /// Position within its message, assigned on decode.
    ///
    /// Two identical calls in one message are legitimate — the same command run
    /// twice — so name and arguments cannot identify a call. Without a distinct
    /// identity a list view collapses the pair into one row.
    var index: Int

    /// True only when the transcript explicitly marks the call as failed.
    var isError: Bool = false

    /// Display identity is independent of the positional identity used by chips.
    var schemaPin: String? = nil
    /// The row's projected JSON object, not the whole arguments used by a page.
    var input: String? = nil
    var inputTruncatedFields: [String] = []
    var callKey: String? = nil
    var callID: String? = nil
    var partKey: String? = nil
    var partIndex: Int? = nil
    var messageOrdinal: Int64? = nil
    var startedAtMs: Int64? = nil
    var finishedAtMs: Int64? = nil
    var phase: ToolCallPhase? = nil
    var unanswered: String? = nil
    /// Unlike the chip's Bool, an absent result flag must stay unknown.
    var resultIsError: Bool? = nil
    /// Only populated when a read already carries the whole output text.
    var output: String? = nil
    /// A clipped result still proves the call answered, even when its text cannot be shown.
    var outputWasTruncated = false
    var resultFiles: [ToolResultFile] = []

    var id: Int { index }
    /// It ran and answered with an error. A call that was stopped, not allowed or never run has an error for the model, too, and
    /// that's no failure.
    var hasFailed: Bool { unanswered == nil && phase != .unanswered && (resultIsError ?? isError) }
}

/// Whether the daemon says the session is producing a run right now.
///
/// The daemon records one activity state per session and stamps it onto the
/// transcript replies it serves. The spellings are the daemon's own: it writes
/// `busy` when a run is producing and `idle` when it is not.
///
/// Decoding FAILS CLOSED to idle: a reply with no state, or one carrying a
/// spelling this build does not recognise, must read as not-busy. The fast
/// poll cadence is the expensive path, and only a positively recognised busy
/// may select it — an unknown state read as busy would drive three polls a
/// second at every conversation, which is a battery complaint rather than an
/// error anyone sees.
enum SessionActivity: Equatable, Sendable {
    /// A run is producing; replies are arriving while it does.
    case busy
    /// No run is producing. Also the fallback for an unrecognised stated value.
    case idle

    /// Reads the field only when the reply carries one.
    ///
    /// The computer can omit its reading if activity changed while it built
    /// the reply. Without a reading, the last known activity still stands.
    static func decodeIfPresent(fromReply reply: [String: Any]) -> SessionActivity? {
        guard let raw = reply["activity"] else { return nil }
        return (raw as? String) == "busy" ? .busy : .idle
    }
}

/// Some stored messages, read by themselves: one whole message for a call's
/// page, or the ones around a place that a search found.
struct AgentTranscriptPage: Equatable, Sendable {
    var messages: [AgentTranscriptMessage]
    /// The cursors to the messages before these, or nil at the chat's start.
    var nextBeforeOrdinal: Int64?
    var nextBeforeCursor: String?
    /// The host couldn't give the whole message (it is gone, or its result
    /// isn't recorded yet). Its calls then aren't whole.
    var fullContentUnavailable = false
}

/// The outcome of a session's most recent run.
///
/// Every field is independently optional because the producer sends only what it
/// has: a run that started but has not finished carries an id and no terminal.
struct TranscriptLastRun: Codable, Equatable, Hashable, Sendable {
    var runID: String?
    /// The run's state, as the producer spells it — kept as text rather than a
    /// closed set.
    ///
    /// A state this build has never heard of must reach the screen rather than fail
    /// the page: the producer owns this vocabulary and may extend it, and an unknown
    /// value is still more informative than a transcript that stops for no stated
    /// reason.
    var state: String?
    var reason: String?
    var resumeNotBeforeMs: Int64? = nil
    var error: RunError? = nil
    var awaits: Awaits? = nil
    /// The spending limit a paused run reached, while the runner keeps the run
    /// paused at it. A finished run has none.
    var spendLimit: SpendLimit? = nil
    // When the wait for another try began, by this phone's clock
    // (`ChatListFeed`). The decoder never reads it from a computer's reply.
    var retryWaitReceivedAt: Date? = nil

    /// Open vocabularies let a newer runner describe a wait to an older phone.
    struct Awaits: Codable, Equatable, Hashable, Sendable {
        var party: String? = nil
        var reason: String? = nil
        var sinceMs: Int64? = nil
        var nextMs: Int64? = nil
        var deadlineMs: Int64? = nil
        var attempt: Int? = nil
        var person: Person? = nil
        var message: Message? = nil

        struct Person: Codable, Equatable, Hashable, Sendable {
            var action: String? = nil
            var on: String? = nil
            /// Why it's needed, for example `key_refused` beside `sign_in`: then it takes a new key, and no sign-in helps.
            var cause: String? = nil
        }

        struct Message: Codable, Equatable, Hashable, Sendable {
            var text: String? = nil
            var from: String? = nil

            var label: String? {
                switch from {
                case "plugin": return "The sign-in plugin said"
                case "runner": return "The Fonso's runner said"
                case "provider": return "The model's provider said"
                case "host": return "The Fonso's host program said"
                default: return nil
                }
            }
        }
    }

    /// Only attributed messages from known sources belong in the message sheet.
    var waitingMessage: Awaits.Message? {
        guard state == "active" || state == "paused",
              let message = awaits?.message, message.label != nil,
              let text = message.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return message
    }

    /// A budget the person set, as the run's pause names it. Scope and period
    /// stay text, so a later value still shows the pause without its amounts.
    struct SpendLimit: Codable, Equatable, Hashable, Sendable {
        /// `alfonso`, `project`, `sign_in` or `overall`.
        var scope: String? = nil
        /// The Alfonso, project or sign-in the limit covers; absent when overall.
        var id: String? = nil
        /// `day` or `month`.
        var period: String? = nil
        /// The limit and this period's spend, in billionths of a US dollar.
        var limitNanos: Int64? = nil
        var spentNanos: Int64? = nil
        /// When the period ends and the run can go on by itself.
        var resetsAtMs: Int64? = nil
        /// Why the run may not go on, when the limit itself isn't the reason.
        var reason: String? = nil
        /// The person's approval card for this pause, while it is open.
        var cardId: String? = nil

        init(scope: String? = nil, id: String? = nil, period: String? = nil, limitNanos: Int64? = nil,
             spentNanos: Int64? = nil, resetsAtMs: Int64? = nil, reason: String? = nil, cardId: String? = nil) {
            self.reason = reason
            self.scope = scope
            self.id = id
            self.period = period
            self.limitNanos = limitNanos
            self.spentNanos = spentNanos
            self.resetsAtMs = resetsAtMs
            self.cardId = cardId
        }

        /// A member of the wrong type is left out rather than failing the run's
        /// whole outcome: the pause still shows, without that part.
        init(from decoder: Decoder) throws {
            let values = try? decoder.container(keyedBy: CodingKeys.self)
            scope = try? values?.decodeIfPresent(String.self, forKey: .scope)
            id = try? values?.decodeIfPresent(String.self, forKey: .id)
            period = try? values?.decodeIfPresent(String.self, forKey: .period)
            limitNanos = try? values?.decodeIfPresent(Int64.self, forKey: .limitNanos)
            spentNanos = try? values?.decodeIfPresent(Int64.self, forKey: .spentNanos)
            resetsAtMs = try? values?.decodeIfPresent(Int64.self, forKey: .resetsAtMs)
            reason = try? values?.decodeIfPresent(String.self, forKey: .reason)
            cardId = try? values?.decodeIfPresent(String.self, forKey: .cardId)
        }
    }

    struct RunError: Codable, Equatable, Hashable, Sendable {
        let `class`: String
        var retryAfterSecs: Double?
        var resetsAtMs: Int64?
        var providerCode: String? = nil
        var limitWindow: String? = nil
        var cause: String? = nil
    }

    // "permanent" says only that retrying won't help, not who stopped the run: the
    // runner or the host can end a run that way too. So the chat says "The model's
    // provider refused the request." only for these codes, which name a refusal or
    // cut-off by the provider. A permanent error that names no code gets the plain
    // line, because nothing says the provider stopped it.
    private static let providerStoppedRequestCodes: Set<String> = [
        "provider_error", "cyber_policy", "bio_policy", "misalignment_policy_violation", "content_filter",
        "access_terminated_error", "output_ceiling", "response_deadline", "context_overflow",
    ]

    /// Not an outcome that a computer sends. It stands under the unfinished words of a reply that the person stopped, which
    /// stay readable until the chat goes on.
    static let stoppedPart = TranscriptLastRun(runID: "stopped-part", state: "cancelled")

    private static let scopeEndedText = "The reply stopped because this chat's connection to CortexKit ended. Send a message to go on."

    /// The line drawn under the last message when this outcome is worth showing.
    ///
    /// Only claim what the state and reason establish; a waiting reply has not
    /// necessarily stopped. Provider error messages are never displayed here.
    var reportingText: String? { reportingText() }

    func reportingText(
        now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current,
        retryNow: Date? = nil, computerName: String? = nil
    ) -> String? {
        guard isWorthReporting else { return nil }
        if let retryWait { return retryWait.text(elapsedMs: retryWaitElapsed(at: retryNow ?? now)) }
        if (state == "active" || state == "paused"), let awaits {
            return waitingText(awaits, now: now, calendar: calendar, locale: locale, computerName: computerName)
                .map { $0 + givingUp(awaits, now: now, calendar: calendar, locale: locale) }
        }
        switch state {
        case "cancelled":
            return self == .stoppedPart ? "Stopped. The model doesn't have this part." : "The reply was stopped before it finished."
        case "interrupted":
            switch reason {
            case "runner_crash": return "The Fonso's runner restarted during this reply, so it didn't finish."
            // Older computers ended a turn this way for the same cause that the error `scope_ended` names.
            case "scope_ended", "scope_not_live", "scope_parent_ended": return Self.scopeEndedText
            default: return "The reply was interrupted before it finished."
            }
        case "max_steps": return "The Fonso reached its step limit, so the reply ended here."
        case "context_ceiling": return "The Fonso's context is full, so the reply ended here."
        case "paused":
            if reason == "spend_limit" { return spendLimitText(now: now, calendar: calendar, locale: locale) }
            if reason == "account_limit" {
                guard let resumeNotBeforeMs else { return "Waiting for the Fonso's account." }
                let time = SendProblem.accountTime(Date(timeIntervalSince1970: Double(resumeNotBeforeMs) / 1000),
                                                   now: now, calendar: calendar, locale: locale)
                // The time is when the runner asks again, which can be well
                // before the account's own reset, so it is never worded as one.
                return "Waiting for the Fonso's account. Trying again at \(time)."
            }
            return reason == "auth_required"
                ? "Waiting for you to sign in to the model's provider."
                : "Waiting for the Fonso's runner to restart."
        case "active":
            return reason == "compaction_wait"
                ? "Making room in the Fonso's context…"
                : "Waiting for room in the Fonso's context…"
        case "error", "failed":
            switch error?.providerCode {
            case "output_limit": return "The reply stopped: the model hit its output limit three times in a row."
            case "tool_loop": return "The reply stopped: the Fonso kept repeating the same action with the same result."
            // The model's working-time limit ran out mid-reply. The limit belongs to
            // the model and isn't in the reply, so the line names no duration.
            case "reasoning_deadline": return "The reply stopped: the model reached its time limit."
            // CortexKit's own permission to use tools ended and didn't come back within a minute. A new message starts a new
            // turn.
            case "scope_ended": return Self.scopeEndedText
            case "media_limit_exceeded": return "The reply stopped: an attachment is more than this model can take."
            case "billing_exhausted", "insufficient_quota": return "No answer: the Fonso's account is out of credit."
            case "account_limit_exhausted":
                return accountLimitReset?.text(now: now, calendar: calendar, locale: locale) ?? accountLimitSentence
            case "concurrency_full":
                let sentence = "No answer: the Fonso's account was busy with other replies."
                guard let reset = error?.resetsAtMs else { return sentence }
                let time = SendProblem.accountTime(Date(timeIntervalSince1970: Double(reset) / 1000),
                                                   now: now, calendar: calendar, locale: locale)
                return "\(sentence) It's checked again at \(time)."
            case "account_selection_refused": return "No answer yet: no account could take this turn."
            case ModelListProblem.code:
                // An unknown cause goes on to the general sentence below.
                if let problem = ModelListProblem(cause: error?.cause) {
                    return problem.stoppedReply(computerName: computerName)
                }
            case SpendingChanged.runnerCode where error?.cause == SpendingChanged.cause: return SpendingChanged.stoppedReply
            case "account_selection_final": return "No answer: none of the Fonso's accounts can take this turn."
            // Something was reached whose certificate didn't hold, so nothing was sent.
            case "tls_untrusted":
                return "No answer: the connection to the model's provider isn't trusted. "
                    + "A company network or an antivirus program may be inspecting it."
            case "tls_expired":
                return "No answer: the certificate on the connection to the model's provider has expired. "
                    + "Check the date and time of the Fonso's computer."
            case "tls_wrong_host":
                return "No answer: something else answered in place of the model's provider. "
                    + "Check the network of the Fonso's computer, for example for a sign-in page."
            // The keys for the model's provider are in the vault, so nothing was asked.
            case "credential_vault_unavailable":
                return "No answer: the \(TranscriptQueuedSends.vault(of: computerName)) couldn't be reached in time."
            // The computer's own proxy stopped it, so the provider never heard of it.
            case "proxy_unreachable":
                return "No answer: the proxy of the Fonso's computer doesn't answer. "
                    + "Check the network of that computer, or its proxy settings."
            case "proxy_refused":
                return "No answer: the proxy of the Fonso's computer doesn't let it reach the model's provider. "
                    + "Whoever runs that network can allow it."
            case "proxy_wants_sign_in":
                return "No answer: the proxy of the Fonso's computer wants a sign-in. "
                    + "Add it to the proxy settings of that computer."
            default: break
            }
            switch error?.class {
            case "transient": return "A temporary error stopped the reply."
            case "auth_required" where error?.cause == "key_refused":
                return "No answer: the model's provider refused the key on \(computerName ?? "the Fonso's computer")."
            case "auth_required": return "The model's provider needs you to sign in again."
            case "provider_unavailable":
                guard let reset = error?.resetsAtMs.map({ Date(timeIntervalSince1970: Double($0) / 1000) }),
                      reset > now else {
                    return "The model's provider isn't available right now."
                }
                let formatter = DateFormatter()
                formatter.locale = locale
                formatter.calendar = calendar
                formatter.timeZone = calendar.timeZone
                formatter.timeStyle = .short
                let time = formatter.string(from: reset)
                let when: String
                if calendar.isDate(reset, inSameDayAs: now) {
                    when = time
                } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                          calendar.isDate(reset, inSameDayAs: tomorrow) {
                    when = "tomorrow at \(time)"
                } else {
                    formatter.timeStyle = .none
                    formatter.dateStyle = .medium
                    when = "\(formatter.string(from: reset)) at \(time)"
                }
                return "The model's provider isn't available until \(when)."
            case "context_overflow": return "The reply didn't fit in the Fonso's context."
            case "compaction": return "The Fonso couldn't make room in its context, so the reply never started."
            case "permanent" where error?.providerCode.map(Self.providerStoppedRequestCodes.contains) ?? false:
                return "The model's provider refused the request."
            default: return "The reply stopped because of an error."
            }
        default: return "The reply ended before it finished."
        }
    }

    /// " It gives up at 14:20." for a runner's wait that ends at a deadline
    /// still ahead. A search for an account, a person's wait and the retry
    /// countdown name no such end.
    private func givingUp(_ awaits: Awaits, now: Date, calendar: Calendar, locale: Locale) -> String {
        let searches = ["account_free", "quota_reading", "routing_hold", "account_selection_unavailable"]
        guard awaits.party == "runner", !searches.contains(awaits.reason ?? ""),
              let deadline = awaits.deadlineMs.map({ Date(timeIntervalSince1970: Double($0) / 1000) }), deadline > now
        else { return "" }
        return " It gives up at \(SendProblem.accountTime(deadline, now: now, calendar: calendar, locale: locale))."
    }

    func waitingText(
        _ awaits: Awaits, now: Date, calendar: Calendar = .current, locale: Locale = .current, computerName: String?
    ) -> String? {
        let time = awaits.nextMs.flatMap { milliseconds -> String? in
            let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            guard date > now else { return nil }
            return SendProblem.accountTime(date, now: now, calendar: calendar, locale: locale)
        }
        if awaits.party == "person" {
            switch awaits.person?.action {
            case "sign_in" where awaits.person?.cause == "key_refused":
                return "Waiting for a new key: the model's provider refused the one on \(computerName ?? "the Fonso's computer")."
            case "sign_in":
                let on = awaits.person?.on?.trimmingCharacters(in: .whitespacesAndNewlines)
                let provider = on.flatMap { $0.isEmpty ? nil : "“\($0)”" } ?? "the model's provider"
                return "Waiting for you to sign in to \(provider)."
            case "approve": return "Waiting for your approval."
            case "answer": return "Waiting for your answer."
            default: return "Waiting for you."
            }
        }
        switch awaits.reason {
        case "account_limit":
            return time.map { "Waiting for the Fonso's account. Trying again at \($0)." } ?? "Waiting for the Fonso's account."
        case "concurrency_full":
            let sentence = "Waiting for the Fonso's account, which is busy with other replies."
            return time.map { "\(sentence) Trying again at \($0)." } ?? sentence
        case "provider_retry", "server_busy", "rate_limited":
            return time.map { "Waiting to try again at \($0)." } ?? "Waiting to try again."
        // `account_selection_unavailable` is Thalamus asking routing again on a
        // 1–30 s backoff. Its next time moves every few seconds, so like the
        // other account waits it shows no time.
        case "account_free", "quota_reading", "routing_hold", "account_selection_unavailable":
            return "Waiting for one of the Fonso's accounts…"
        // It names the computer, so that nobody looks for the fault in the
        // phone's own network.
        case "no_network": return "The Fonso's computer has no internet right now. It continues by itself."
        case "spend_limit": return spendLimitText(now: now, calendar: calendar, locale: locale)
        case "compaction_wait": return "Making room in the Fonso's context…"
        case "context_ceiling_wait": return "Waiting for room in the Fonso's context…"
        case "restart": return "Waiting for the Fonso's runner to restart."
        case "credential_vault_unavailable": return "Waiting for the \(TranscriptQueuedSends.vault(of: computerName))."
        // The runner waits for the person here: it doesn't go on by itself.
        case "auth_required": return "Waiting for you to sign in to the model's provider."
        case "tool_held": return nil
        default:
            if awaits.party == "runner" {
                return time.map { "The Fonso is waiting and continues by itself at \($0)." }
                    ?? "The Fonso is waiting and continues by itself."
            }
            return time.map { "Waiting until \($0)." } ?? "Waiting."
        }
    }

    /// Whether this outcome is worth showing a reader.
    ///
    /// A clean outcome stays quiet. A still-running reply reports any described
    /// wait except a held tool; older runners keep their recognised wait lines.
    ///
    /// Written as "not in the quiet set" rather than "in the alarming set", so a
    /// state added by the producer later SURFACES instead of being silently
    /// swallowed. Failing loud is the right direction here: an unexplained stop is
    /// the defect this exists to fix.
    var isWorthReporting: Bool {
        guard let state, !state.isEmpty else { return false }
        if (state == "active" || state == "paused"), let awaits {
            if retryWait == .hidden { return false }
            return awaits.reason != "tool_held"
        }
        if state == "active" { return reason == "compaction_wait" || reason == "context_ceiling_wait" }
        if state == "paused" {
            return ["auth_required", "restart", "account_limit", "spend_limit"].contains(reason ?? "")
        }
        return !Self.quietStates.contains(state)
    }

    /// Normally quiet states; recognised waits override the active and paused cases.
    private static let quietStates: Set<String> = ["completed", "idle", "active", "paused"]
}

extension TranscriptLastRun {
    private var accountLimitSentence: String {
        switch error?.limitWindow {
        case "five_hour": "No answer: the Fonso's account is at its 5-hour limit."
        case "seven_day": "No answer: the Fonso's account is at its weekly limit."
        case "monthly": "No answer: the Fonso's account is at its monthly limit."
        case "credit": "No answer: the Fonso's account has used up its credits."
        default: "No answer: the Fonso's account is at its usage limit."
        }
    }

    var accountLimitReset: LimitReset? {
        guard state == "error" || state == "failed",
              error?.providerCode == "account_limit_exhausted", let reset = error?.resetsAtMs else { return nil }
        return LimitReset(date: Date(timeIntervalSince1970: Double(reset) / 1_000), sentence: accountLimitSentence)
    }

    /// The countdown under a run paused at a spending limit that names when it resets.
    func spendLimitReset(locale: Locale) -> LimitReset? {
        guard state == "paused", reason == "spend_limit" || awaits?.reason == "spend_limit" else { return nil }
        return spendLimitWords.reset(after: spendLimitWords.sentence(locale: locale, saysPaused: true))
    }

    /// Whichever countdown this outcome draws, redrawn once a minute.
    func limitReset(locale: Locale) -> LimitReset? {
        accountLimitReset ?? spendLimitReset(locale: locale)
    }

    private func spendLimitText(now: Date, calendar: Calendar, locale: Locale) -> String {
        spendLimitReset(locale: locale)?.text(now: now, calendar: calendar, locale: locale)
            ?? spendLimitWords.sentence(locale: locale, saysPaused: true)
    }

    private var spendLimitWords: SpendLimitWords {
        SpendLimitWords(scope: spendLimit?.scope, period: spendLimit?.period, limitNanos: spendLimit?.limitNanos,
                        spentNanos: spendLimit?.spentNanos, resetsAtMs: spendLimit?.resetsAtMs, reason: spendLimit?.reason,
                        cardOpen: spendLimit?.cardId != nil)
    }

    struct LimitReset {
        let date: Date
        let sentence: String
        /// An account's own limit "resets"; a run paused at a spending limit
        /// "goes on" when the limit resets, or sooner if the person approves
        /// its card.
        var wording: Wording = .resets

        enum Wording: Equatable {
            case resets
            /// `withRoom`: the limit still has money left, so other work that ends can make room for the next step.
            case goesOn(afterCard: Bool, withRoom: Bool)
        }

        func text(now: Date, calendar: Calendar, locale: Locale) -> String {
            let remaining = date.timeIntervalSince(now)
            let minutes = remaining > 0 ? Int(remaining / 60) : nil
            return lines(for: [minutes], calendar: calendar, locale: locale)[0]
        }

        // The label draws every digit at the same width, so each reachable count of
        // digits needs measuring only once.
        func sizingTexts(now: Date, calendar: Calendar, locale: Locale) -> [String] {
            let remaining = date.timeIntervalSince(now)
            guard remaining > 0 else { return [text(now: now, calendar: calendar, locale: locale)] }
            let minutes = Int(remaining / 60)
            var shapes: [Int?] = [nil, 0]
            // Minutes only; one- and two-digit hours, with zero, one or two minute digits; then day(s).
            shapes.append(contentsOf: [1, 10, 60, 61, 70, 600, 601, 610, 1_440, 2_880]
                .filter { $0 <= minutes }.map(Optional.some))
            var days = 10
            while days <= minutes / 1_440 {
                shapes.append(days * 1_440)
                days *= 10
            }
            return lines(for: shapes, calendar: calendar, locale: locale)
        }

        private func lines(for minutes: [Int?], calendar: Calendar, locale: Locale) -> [String] {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.timeStyle = .short
            let time = formatter.string(from: date)
            formatter.dateFormat = "EEE"
            let weekday = formatter.string(from: date)
            let (ahead, passed) = switch wording {
            case .resets: ("It resets", "It reset at \(time).")
            case let .goesOn(afterCard, withRoom):
                ("It goes on " + (afterCard ? "when you approve the card, or " : "")
                    + (withRoom ? "by itself when there is room: after other work has finished, after you raise the limit, or when it resets"
                                : "when the limit resets"),
                 "The limit reset at \(time).")
            }
            return minutes.map { minutes in
                guard let minutes else { return "\(sentence) \(passed)" }
                if minutes == 0 { return "\(sentence) \(ahead) in under a minute." }
                if minutes < 60 { return "\(sentence) \(ahead) in \(minutes) min." }
                if minutes < 1_440 {
                    let hours = minutes / 60, remainder = minutes % 60
                    let duration = remainder == 0 ? "\(hours) h" : "\(hours) h \(remainder) min"
                    return "\(sentence) \(ahead) in \(duration), at \(time)."
                }
                let days = minutes / 1_440
                let unit = days == 1 ? "day" : "days"
                return "\(sentence) \(ahead) in \(days) \(unit), on \(weekday) at \(time)."
            }
        }
    }

    struct RetryWaitKey: Hashable {
        let runID: String?
        let sinceMs: Int64?
        let attempt: Int?
    }

    var retryWaitKey: RetryWaitKey? {
        guard state == "active" || state == "paused", let awaits, awaits.party == "runner",
              let reason = awaits.reason,
              ["rate_limited", "server_busy", "provider_retry"].contains(reason) else { return nil }
        return RetryWaitKey(runID: runID, sinceMs: awaits.sinceMs, attempt: awaits.attempt)
    }

    var retryWait: RetryWait? {
        guard let key = retryWaitKey, let awaits else { return nil }
        guard let next = awaits.nextMs else { return .now }
        guard let since = key.sinceMs else { return nil }
        guard next >= since else { return .hidden }
        let (length, overflow) = next.subtractingReportingOverflow(since)
        return !overflow && length < 2_000 ? .hidden
            : .counting(lengthMs: overflow ? .max : length, attempt: key.attempt)
    }

    func retryWaitElapsed(at now: Date) -> Int64 {
        guard let retryWaitReceivedAt else { return 0 }
        let elapsed = max(0, now.timeIntervalSince(retryWaitReceivedAt) * 1_000)
        return Int64(exactly: elapsed.rounded()) ?? .max
    }

    enum RetryWait: Equatable {
        case hidden
        case now
        case counting(lengthMs: Int64, attempt: Int?)

        func text(elapsedMs: Int64 = 0) -> String? {
            switch self {
            case .hidden: return nil
            case .now: return "Retrying now…"
            case let .counting(lengthMs, attempt):
                guard elapsedMs < lengthMs else { return Self.now.text() }
                let remaining = lengthMs - elapsedMs
                return Self.sentence(seconds: Self.roundedSeconds(remaining), attempt: attempt)
            }
        }

        private static func roundedSeconds(_ ms: Int64) -> Int64 {
            ms / 1_000 + (ms % 1_000 == 0 ? 0 : 1)
        }

        private static func sentence(seconds: Int64, attempt: Int?) -> String {
            let minutes = seconds / 60, remainder = seconds % 60
            let duration = minutes == 0 ? "\(seconds) s"
                : remainder == 0 ? "\(minutes) min" : "\(minutes) min \(remainder) s"
            let suffix = attempt.flatMap { $0 >= 2 ? " Attempt \($0)." : nil } ?? ""
            return "Retrying in \(duration).\(suffix)"
        }

        /// With tabular digits, only the number of digits in each word affects wrapping.
        /// Measure one reachable phrase of each shape, even for an implausibly long wait.
        var sizingTexts: [String] {
            guard case let .counting(lengthMs, attempt) = self else { return text().map { [$0] } ?? [] }
            let seconds = Self.roundedSeconds(lengthMs)
            var shapes: [Int64] = [1]
            if seconds >= 10 { shapes.append(10) }
            var minute: Int64 = 1
            while minute <= seconds / 60 {
                let start = minute * 60
                shapes.append(start)
                if seconds > start { shapes.append(start + 1) }
                if seconds >= start + 10 { shapes.append(start + 10) }
                minute *= 10
            }
            return shapes.map { Self.sentence(seconds: $0, attempt: attempt) } + ["Retrying now…"]
        }
    }

    private enum CodingKeys: String, CodingKey {
        case runID, state, reason, resumeNotBeforeMs, error, awaits, spendLimit
        case retryWaitReceivedAt
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        runID = try fields.decodeIfPresent(String.self, forKey: .runID)
        state = try fields.decodeIfPresent(String.self, forKey: .state)
        reason = try fields.decodeIfPresent(String.self, forKey: .reason)
        resumeNotBeforeMs = try fields.decodeIfPresent(Int64.self, forKey: .resumeNotBeforeMs)
        error = try fields.decodeIfPresent(RunError.self, forKey: .error)
        // A damaged wait must not discard the rest of a saved run.
        awaits = try? fields.decodeIfPresent(Awaits.self, forKey: .awaits)
        spendLimit = try? fields.decodeIfPresent(SpendLimit.self, forKey: .spendLimit)
        retryWaitReceivedAt = try? fields.decodeIfPresent(Date.self, forKey: .retryWaitReceivedAt)
    }
}

/// Decodes a `session.transcript_page` reply.
///
/// Written against the agreed wire contract before the operation exists, so the
/// only work left when it lands is calling it. The decisions encoded here are
/// the ones the contract makes explicit — an empty page names its reason, and a
/// withheld tool output is a marked value rather than a missing one.
enum AgentTranscriptDecoder {

    static func decode(_ object: [String: Any]) -> AgentTranscriptPage {
        let raw = object["messages"] as? [[String: Any]] ?? []
        let unavailable = object["fullContentUnavailable"] != nil
        let exact = raw.count == 1 && !unavailable
            && (object["fullContent"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } == true
        return AgentTranscriptPage(
            messages: raw.compactMap { message(from: $0, exact: exact) }, nextBeforeOrdinal: ordinal(object["nextBeforeOrdinal"]),
            nextBeforeCursor: nonEmpty(object["nextBeforeCursor"]), fullContentUnavailable: unavailable)
    }

    /// A row of a page. An entry of the chat list takes the same form, with
    /// the one part it is (`ChatListEntry`).
    static func message(from raw: [String: Any], exact: Bool = false) -> AgentTranscriptMessage? {
        guard let messageOrdinal = ordinal(raw["ordinal"]) else { return nil }
        let role = raw["role"] as? String ?? "assistant"
        let messageID = nonEmpty(raw["messageId"])
        let clientMessageID = nonEmpty(raw["clientMessageId"])
        let text = raw["text"] as? String ?? ""
        let summaries = (raw["blockSummaries"] as? [Any] ?? []).compactMap(blockSummary(from:))
        // Parts are independently typed so a producer can add a kind without
        // making an otherwise readable transcript page fail. Reasoning and tool
        // outcomes have reader-visible projections; unknown kinds remain ignored.
        let parts = raw["parts"] as? [Any] ?? []
        let reasoningParts = parts.compactMap { part -> (text: String, key: String)? in
            guard let text = reasoning(from: part) else { return nil }
            return (text, (part as? [String: Any])?["partKey"] as? String ?? "")
        }
        let reasoning = reasoningParts.map(\.text)
        let hostParts = parts.compactMap { $0 as? [String: Any] }.filter {
            $0["type"] as? String == "injected" && $0["host"] as? Bool == true
        }
        let userParts = role == "user" && raw["hostFrames"] != nil
            ? parts.compactMap(TranscriptUserPart.decode) : []
        let hostFrames = TranscriptHostFrame.decode(raw["hostFrames"], parts: userParts)
        let usesUserParts = role == "user" && !hostFrames.isEmpty
        // Read through the same tolerant path as the ordinal, since a JSON
        // number arrives as several Swift types depending on its magnitude.
        // A non-positive value is treated as absent: it is a placeholder rather
        // than a time, and rendering it would date the message to 1970.
        let createdAt = ordinal(raw["createdAtMs"]).flatMap { $0 > 0 ? $0 : nil }
        let completion = completion(from: raw)
        // Lean pages omit tool details by design, so absence means there are no
        // tool rows in this projection rather than a malformed message.
        let toolParts = parts.compactMap { $0 as? [String: Any] }
        let calls = (raw["toolCalls"] as? [[String: Any]] ?? [])
            .enumerated()
            .compactMap { toolCall(from: $0.element, index: $0.offset, parts: toolParts, messageOrdinal: messageOrdinal, exact: exact) }
        // The producer omits this key when the message carries no files.
        let fileParts = parts.compactMap { $0 as? [String: Any] }.filter { $0["type"] as? String == "file" }
        let files = (raw["files"] as? [[String: Any]] ?? fileParts).map { descriptor in
            var file = file(from: descriptor)
            file.isStoredPart = !fileParts.isEmpty
            return file
        }
        let model: AgentTranscriptModel?
        if let rawModel = raw["model"] as? [String: Any],
           let providerID = nonEmpty(rawModel["providerID"]),
           let modelID = nonEmpty(rawModel["modelID"]) {
            model = AgentTranscriptModel(providerID: providerID, modelID: modelID)
        } else {
            model = nil
        }
        // The stamp and the row's own network travel beside the text, each
        // optional. A malformed stamp drops only itself: the row still
        // decodes and draws as today's Markdown.
        let richUi = RichReplyStamp.decode(raw["richUi"])
        let network = raw["network"] as? String
        var message = AgentTranscriptMessage(
            ordinal: messageOrdinal, role: role, messageID: messageID,
            clientMessageID: clientMessageID, origin: TranscriptMessageOrigin.decode(raw["origin"]),
            speaksFor: TranscriptSpeaksFor.decode(raw["speaksFor"]),
            notice: TranscriptNoticeMark.decode(raw["notice"]),
            sentBy: TranscriptMessageOrigin.decode(raw["sentBy"]), text: text,
            blockSummaries: summaries, reasoning: reasoning, toolCalls: calls,
            spokenMessages: TranscriptSpokenMessage.decode(parts: parts),
            replyMethod: role == "assistant" ? raw["replyMethod"] as? String : nil,
            files: files, model: model, richUi: richUi, network: network,
            modelFallback: role == "assistant" ? TranscriptModelFallback.decode(raw["modelFallback"]) : nil,
            createdAtMs: createdAt, completion: completion,
            error: AgentTranscriptError.decode(raw["error"]),
            unreadable: raw["unreadable"] as? Bool ?? false,
            unreadableParts: parts.compactMap { $0 as? [String: Any] }
                .filter { $0["type"] as? String == "unreadable" }.count,
            hostCodes: hostParts.compactMap { $0["hostCode"] as? String },
            hasOnlyHostParts: !hostParts.isEmpty && hostParts.count == parts.count,
            userParts: usesUserParts ? userParts : nil, hostFrames: hostFrames)
        message.reasoningPartKeys = reasoningParts.map(\.key)
        message.storedPartOrders = Self.partOrders(parts)
        if role == "assistant", let ordered = assistantParts(toolParts, calls: calls, fallbackText: text) {
            message.$text = .ordered(ordered)
            if !message.storedPartOrders.isEmpty,
               case .text? = ordered.last(where: { part in
                   if case .reasoning = part { return false }
                   return true
               }),
               let index = toolParts.lastIndex(where: { $0["type"] as? String == "text" && nonEmpty($0["text"]) != nil }) {
                message.storedFinalTextOrder = message.storedPartOrders[index]
            }
        }
        return message
    }

    /// The `order` of each stored part of a reply from an ordered message:
    /// every part carries one, strictly ascending in part order, with gaps
    /// allowed. Empty when no part carries one, and when the parts are
    /// malformed (only some carry one, or they don't ascend): that reply's
    /// stored rows then stand in stored order, matched to no live block.
    private static func partOrders(_ parts: [Any]) -> [Int] {
        var orders: [Int] = []
        for part in parts {
            guard let order = ordinal((part as? [String: Any])?["order"]).flatMap({ $0 >= 0 ? Int(exactly: $0) : nil }),
                  order > (orders.last ?? -1) else { return [] }
            orders.append(order)
        }
        return orders
    }

    private static func assistantParts(
        _ parts: [[String: Any]], calls: [AgentToolCall], fallbackText: String
    ) -> [TranscriptMessageProse.Part]? {
        guard !parts.isEmpty else { return nil }
        var callIndices: [String: Int] = [:]
        for (index, call) in calls.enumerated() {
            if let id = call.callID, callIndices[id] == nil { callIndices[id] = index }
        }
        var usedCalls = Set<Int>()
        var reasoningIndex = 0
        var spokenIndex = 0
        var hasText = false
        var ordered: [TranscriptMessageProse.Part] = []
        for part in parts {
            switch part["type"] as? String {
            case "text":
                if let text = nonEmpty(part["text"]) { ordered.append(.text(text)); hasText = true }
            case "reasoning":
                if reasoning(from: part) != nil { ordered.append(.reasoning(reasoningIndex)); reasoningIndex += 1 }
            case "message":
                if part["text"] is String { ordered.append(.said(spokenIndex)); spokenIndex += 1 }
            case "tool":
                if let id = nonEmpty(part["callId"]), let index = callIndices[id], usedCalls.insert(index).inserted {
                    ordered.append(.call(index))
                }
            default: break
            }
        }
        // A summary without text parts has no position for its words. Keep the
        // joined answer rather than treating it as prose before or after a call.
        guard hasText || fallbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard usedCalls.count == calls.count else { return nil }
        return ordered
    }

    /// Reads one file descriptor.
    ///
    /// Never fails: a file described oddly still tells the reader something arrived,
    /// which beats dropping it and rendering a message that appears to hold nothing.
    private static func file(from raw: [String: Any]) -> AgentMessageFile {
        AgentMessageFile(
            mime: raw["mime"] as? String,
            filename: raw["filename"] as? String,
            // Through the tolerant numeric path, since a JSON number arrives as
            // several Swift types depending on magnitude. Negative is not a size, so
            // it is treated as absent rather than rendered.
            byteCount: ordinal(raw["byteCount"]).flatMap { $0 >= 0 ? Int($0) : nil },
            attachmentID: nonEmpty(raw["attachmentId"]),
            // This is a content-part identity emitted by the host, not this
            // descriptor's position in the filtered files array.
            partIndex: ordinal(raw["partIndex"]).flatMap { $0 >= 0 ? Int($0) : nil },
            // Read through the same tolerant numeric path as the other measures,
            // and kept only when positive: the contract says these are absent
            // rather than zero when unknown, so a zero here is a producer fault
            // and must degrade to naming the file.
            width: ordinal(raw["width"]).flatMap { $0 > 0 ? Int($0) : nil },
            height: ordinal(raw["height"]).flatMap { $0 > 0 ? Int($0) : nil },
            sha256: nonEmpty(raw["sha256"]), video: TranscriptVideoFacts.decode(raw["video"]))
    }

    /// Reads the last run's outcome.
    ///
    /// The producer omits the whole key when it has nothing, so an object that is
    /// present but carries no recognised field decodes as nil rather than as an empty
    /// outcome: a run with no properties and no run at all would otherwise render
    /// identically, and only one of them is true.
    static func lastRun(from raw: Any?) -> TranscriptLastRun? {
        guard let object = raw as? [String: Any] else { return nil }
        let run = TranscriptLastRun(
            runID: nonEmpty(object["runId"]) ?? nonEmpty(object["lastRunId"]),
            state: nonEmpty(object["state"]),
            reason: nonEmpty(object["reason"]),
            resumeNotBeforeMs: ordinal(object["resumeNotBeforeMs"]),
            error: (object["error"] as? [String: Any]).flatMap { error in
                guard let kind = nonEmpty(error["class"]) else { return nil }
                return TranscriptLastRun.RunError(class: kind,
                    retryAfterSecs: (error["retryAfterSecs"] as? NSNumber)?.doubleValue,
                    resetsAtMs: ordinal(error["resetsAtMs"]),
                    providerCode: error["providerCode"] as? String,
                    limitWindow: error["limitWindow"] as? String,
                    // A cause that isn't text is an unknown one, not a missing one.
                    cause: error["cause"].flatMap { $0 is NSNull ? nil : ($0 as? String ?? "") })
            },
            awaits: object["awaits"].flatMap { raw in
                guard JSONSerialization.isValidJSONObject(raw),
                      let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
                return try? JSONDecoder().decode(TranscriptLastRun.Awaits.self, from: data)
            },
            spendLimit: object["spendLimit"].flatMap { raw in
                guard JSONSerialization.isValidJSONObject(raw),
                      let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
                return try? JSONDecoder().decode(TranscriptLastRun.SpendLimit.self, from: data)
            })
        guard run != TranscriptLastRun() else { return nil }
        return run
    }

    /// A string, or nil when absent or empty.
    ///
    /// An empty string is treated as absence because it renders as a blank where a
    /// reason should be, which reads as a rendering fault rather than as missing
    /// information.
    private static func nonEmpty(_ raw: Any?) -> String? {
        guard let text = raw as? String, !text.isEmpty else { return nil }
        return text
    }

    /// Reads a message's completion. A finish time means it finished. A
    /// `completion` field, served only when the harness has no fact about the
    /// message, means the phone can't tell; any value counts, so a value this
    /// build doesn't know never reads as unfinished. With neither, the message
    /// did not finish.
    private static func completion(from raw: [String: Any]) -> MessageCompletion {
        if let completedAt = ordinal(raw["completedAtMs"]), completedAt > 0 {
            return .completed(atMs: completedAt)
        }
        if raw["completion"] is String { return .unknown }
        return .incomplete
    }

    /// Reads one tool call.
    ///
    /// A call with no name is dropped: the name is the only part a reader can act
    /// on, and a row labelled with nothing invites a tap that explains nothing.
    private static func toolCall(from raw: [String: Any], index: Int, parts: [[String: Any]],
                                 messageOrdinal: Int64, exact: Bool) -> AgentToolCall? {
        guard let name = raw["name"] as? String, !name.isEmpty else { return nil }
        // Occipital puts the outcome on the tool part, not the call summary.
        // Match by call ID: reasoning and rejected calls can leave positional gaps.
        let part = nonEmpty(raw["callId"]).flatMap { callID -> [String: Any]? in
            // The summary and the part share a call ID within this message.
            // The key used across reads can live on the part alone.
            var matches = parts.lazy.filter {
                $0["type"] as? String == "tool" && nonEmpty($0["callId"]) == callID
            }.makeIterator()
            guard let first = matches.next() else { return nil }
            if exact {
                guard matches.next() == nil else { return nil }
                if let key = nonEmpty(raw["callKey"]), key != nonEmpty(first["callKey"]) { return nil }
            }
            return first
        }
        let files: [ToolResultFile]
        if exact, let part, part["tool"] as? String == name,
           let media = part["media"] as? [Any] {
            files = media.compactMap(ToolResultFile.init)
        } else { files = [] }
        let errorFlag = raw["isError"] ?? part?["isError"]
        // NSNumber also bridges numeric 1 to Bool; only a JSON Boolean true counts.
        let isError = (errorFlag as? NSNumber).map {
            CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue
        } ?? false
        // Missing reads as TRUNCATED, not as whole. See `argumentsTruncated`.
        let truncated = raw["argumentsTruncated"] as? Bool ?? true
        // The transcript reader supplies display members on the matched tool part.
        // Accept summary members too without using the part's array position.
        func member(_ key: String) -> Any? { raw[key] ?? part?[key] }
        let phase = ToolCallPhase.decode(member("phase"), status: member("status"))
        let content = member("content") as? String
        let outputWasTruncated = content != nil && member("contentTruncated") as? Bool == true
        let hasResult = phase == .answered || (phase == nil && content != nil)
        let resultFlag = (errorFlag as? NSNumber).flatMap {
            CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil
        }
        let unanswered = member("unanswered") as? String
        let knownUnanswered: Set<String> = ["interrupted", "cancelled", "denied", "not_executed"]
        return AgentToolCall(
            name: name,
            argumentsJSON: raw["arguments"] as? String ?? "",
            argumentsTruncated: truncated,
            outputBytes: ordinal(member("outputBytes")).flatMap { $0 >= 0 ? $0 : nil },
            index: index, isError: isError,
            schemaPin: nonEmpty(member("schemaPin")),
            input: (member("input") as? [String: Any]).flatMap(ToolCallJSON.encode),
            inputTruncatedFields: member("inputTruncatedFields") as? [String] ?? [],
            callKey: nonEmpty(member("callKey")), callID: nonEmpty(raw["callId"]),
            partKey: nonEmpty(member("partKey")),
            partIndex: ordinal(member("partIndex")).flatMap { $0 >= 0 ? Int(exactly: $0) : nil },
            messageOrdinal: messageOrdinal,
            startedAtMs: ordinal(member("startedAtMs")), finishedAtMs: ordinal(member("finishedAtMs")),
            phase: phase, unanswered: unanswered.map { knownUnanswered.contains($0) ? $0 : "other" },
            resultIsError: hasResult ? resultFlag : nil,
            output: outputWasTruncated ? nil : content, outputWasTruncated: outputWasTruncated,
            resultFiles: files)
    }

    /// Reads reasoning while leaving future part kinds harmless.
    private static func reasoning(from raw: Any) -> String? {
        guard let object = raw as? [String: Any],
              object["type"] as? String == "reasoning",
              let text = nonEmpty(object["text"])
        else { return nil }
        return text
    }

    /// Renders one non-text block.
    ///
    /// A withheld tool output arrives as `{elided: true, bytes: N}` rather than
    /// as an absent field, so it becomes visible text rather than a silent gap.
    /// A gap is indistinguishable from a tool that returned nothing, and that
    /// ambiguity is the whole reason the marker exists.
    private static func blockSummary(from raw: Any) -> String? {
        if let text = raw as? String { return text }
        guard let object = raw as? [String: Any] else { return nil }
        if object["elided"] as? Bool == true {
            guard let bytes = ordinal(object["bytes"]), bytes > 0 else {
                return "output withheld"
            }
            return "output withheld (\(byteLabel(bytes)))"
        }
        return object["summary"] as? String ?? object["text"] as? String
    }

    /// Byte counts as a reader reads them: withholding 12 KB and withholding
    /// 4 MB are different facts, and raw digits make that comparison work.
    static func byteLabel(_ bytes: Int64) -> String {
        if bytes < 1_024 { return "\(bytes) B" }
        if bytes < 1_024 * 1_024 { return "\(bytes / 1_024) KB" }
        return String(format: "%.1f MB", Double(bytes) / (1_024 * 1_024))
    }

    /// Accepts a JSON number or a decimal string.
    ///
    /// Ordinals cross the wire as either depending on magnitude, and a string
    /// ordinal silently dropped would truncate a page at an arbitrary point.
    private static func ordinal(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
    }
}
