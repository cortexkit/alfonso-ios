import CryptoKit
import Foundation

/// A finished transcript line, ready for the call's reports.
struct GeminiTranscriptLine: Sendable {
    /// The delivery ordinal of the line's start event. Lines are reported, and
    /// hand-off cuts are applied, in this order.
    let startOrdinal: UInt64
    let speaker: GeminiCallWire.TranscriptLine.Speaker
    let text: String
    /// The text split at Unicode scalar boundaries into report lines of at
    /// most 16384 UTF-8 bytes. All of them are admitted together or none.
    let chunks: [GeminiCallWire.TranscriptLine]
    /// The assembled text's room in the call budget. The consumer transfers
    /// it to whichever holder keeps the line next.
    let reservation: CallPayloadReservation
}

/// How one started line ended. Every line the assembler opens resolves
/// exactly once, so a consumer holding later lines in start order always
/// learns when an earlier one stops blocking them.
enum GeminiTranscriptResolution: Sendable {
    case line(GeminiTranscriptLine)
    /// Never reported as either speaker. `taintsHandOffs` is false only for a
    /// line every event of which consistently said the model was speaking.
    case damaged(startOrdinal: UInt64, taintsHandOffs: Bool)
    /// Nothing to report: an exact replay of a completed line, or a line that
    /// stopped without any transcribed text.
    case noLine(startOrdinal: UInt64)

    var startOrdinal: UInt64 {
        switch self {
        case let .line(line): line.startOrdinal
        case let .damaged(ordinal, _), let .noLine(ordinal): ordinal
        }
    }
}

/// Assembles Google transcript events into person and voice lines for one
/// call. It never infers anything: a line exists only if a start and final
/// delta text for the same id arrived on the current peer before its stop,
/// and at least one of its events stated the speaker, with none contradicting
/// it. Anything less damages the line. A damaged line that might be the
/// person's speech taints the hand-off whose cut includes it and every later
/// hand-off in the call, because a hand-off must never carry part of what the
/// person asked for.
///
/// Transcript ids are scoped to the interaction and compared by their UTF-8
/// bytes. Digests of finished ids survive peer replacement, so a replayed
/// line is recognised on either peer.
struct GeminiTranscriptAssembler {
    struct OpenLine: Sendable, Equatable {
        let startOrdinal: UInt64
        /// False only while every event so far said the model is speaking.
        let mayBePerson: Bool
    }

    struct Update: Sendable {
        var resolutions: [GeminiTranscriptResolution] = []
        /// Set when keeping this update's ledger entries did not fit the
        /// call's budget. The call ends locally incomplete; the entries are
        /// still kept so the rest of the call behaves consistently.
        var overflow: CallPayloadOverflow?
    }

    /// Each remembered id keeps two SHA-256 digests.
    private static let ledgerEntryBytes = 64

    private enum Speaker: Equatable {
        case user, model

        var reportSpeaker: GeminiCallWire.TranscriptLine.Speaker { self == .user ? .person : .voice }
        var digestByte: UInt8 { self == .user ? 0x75 : 0x6D }
    }

    private struct Entry {
        let id: GeminiTranscriptID
        let startOrdinal: UInt64
        var speaker: Speaker?
        var text = ""
        var sawInterim = false
        /// Set for a replay of an id that already finished: the digest of what
        /// it said then.
        let replayOf: Data?
        let reservation: CallPayloadReservation
    }

    private enum Damage {
        /// Something about the source itself was wrong: always a taint.
        case source
        /// A replay that differs from the finished line: always a taint.
        case conflictingReuse
        /// Missing or lost content: a taint unless the model was speaking.
        case content
    }

    private let budget: CallPayloadBudget
    private var open: [GeminiTranscriptID: Entry] = [:]
    /// Digest of a finished id → digest of its speaker and text.
    private var finished: [Data: Data] = [:]
    private var damagedIDs: Set<Data> = []
    private var ledger: CallPayloadReservation?
    private var ledgerCount = 0
    /// The delivery ordinals of everything that taints hand-offs, in order.
    private(set) var taints: [UInt64] = []

    init(budget: CallPayloadBudget) {
        self.budget = budget
    }

    /// Lines started and not yet resolved, in start order.
    var openLines: [OpenLine] {
        open.values.map { OpenLine(startOrdinal: $0.startOrdinal, mayBePerson: $0.speaker != .model) }
            .sorted { $0.startOrdinal < $1.startOrdinal }
    }

    func openLines(startedBefore cut: UInt64) -> [OpenLine] {
        openLines.filter { $0.startOrdinal < cut }
    }

    /// Whether a hand-off cut at `cut` would pass on less than the person has
    /// said. A hand-off with a strictly earlier cut than the damaged line's
    /// start is unaffected. The voice has been told of what lies before `told`.
    func taintsHandOff(cut: UInt64, told: UInt64 = 0) -> Bool {
        taints.contains { $0 >= told && $0 < cut }
    }

    /// Applies one decoded event. It consumes the reservation of transcript
    /// events; for every other kind the caller keeps the reservation.
    mutating func apply(_ event: GeminiEvent) -> Update {
        var update = Update()
        switch event.kind {
        case let .transcript(transcript):
            apply(transcript, ordinal: event.ordinal, reservation: event.reservation, into: &update)
        case .interactionMismatch:
            // Nothing from another interaction can complete a line here.
            damageAllOpen(into: &update)
        default:
            break
        }
        return update
    }

    /// The current peer is being replaced. Speech is never spliced across
    /// peers, so every line still open is damaged.
    mutating func replacePeer() -> Update {
        var update = Update()
        damageAllOpen(into: &update)
        return update
    }

    /// The call ended. Open lines are incomplete and never reported.
    mutating func finish() -> [GeminiTranscriptResolution] {
        let ended = open.values.sorted { $0.startOrdinal < $1.startOrdinal }
        open.removeAll()
        return ended.map { entry in
            budget.release(entry.reservation)
            return .damaged(startOrdinal: entry.startOrdinal, taintsHandOffs: entry.speaker != .model)
        }
    }

    // MARK: Events

    private mutating func apply(_ event: GeminiTranscriptEvent, ordinal: UInt64,
                                reservation: CallPayloadReservation, into update: inout Update) {
        guard let id = event.transcriptID else {
            // No trusted attribution. Unless the event itself says the model
            // is speaking, it may have carried the person's words.
            budget.release(reservation)
            if event.source != .model { taint(at: ordinal) }
            return
        }

        if var entry = open[id] {
            budget.merge(reservation, into: entry.reservation)
            if let damage = absorb(event, into: &entry) {
                markDamaged(entry, damage, into: &update)
                return
            }
            if event.phase == .stop {
                resolve(entry, into: &update)
            } else {
                open[id] = entry
                shrink(entry)
            }
            return
        }

        let key = Self.digest(id.bytes)
        if damagedIDs.contains(key) {
            budget.release(reservation)
            return
        }
        if let replayOf = finished[key] {
            switch event.phase {
            case .start:
                startEntry(id, ordinal: ordinal, replayOf: replayOf, event: event, reservation: reservation,
                           into: &update)
            case .stop:
                // A repeated stop of a finished line adds nothing.
                budget.release(reservation)
            case .delta:
                budget.release(reservation)
                // More final text after the line finished is a conflicting
                // reuse of the id, not an addition to the reported line.
                if event.transcriptionType == .final, event.text?.isEmpty == false { taint(at: ordinal) }
            }
            return
        }

        switch event.phase {
        case .start:
            startEntry(id, ordinal: ordinal, replayOf: nil, event: event, reservation: reservation, into: &update)
        case .delta, .stop:
            // A line whose start this peer never delivered has lost content;
            // a stop by itself is never a new line.
            budget.release(reservation)
            let taints = event.source != .model
            if taints { taint(at: ordinal) }
            update.resolutions.append(.damaged(startOrdinal: ordinal, taintsHandOffs: taints))
            remember(damaged: key, into: &update)
        }
    }

    private mutating func startEntry(_ id: GeminiTranscriptID, ordinal: UInt64, replayOf: Data?,
                                     event: GeminiTranscriptEvent, reservation: CallPayloadReservation,
                                     into update: inout Update) {
        budget.transfer(reservation, to: .transcriptAssembly)
        var entry = Entry(id: id, startOrdinal: ordinal, replayOf: replayOf, reservation: reservation)
        if let damage = absorb(event, into: &entry) {
            markDamaged(entry, damage, into: &update)
            return
        }
        open[id] = entry
        shrink(entry)
    }

    /// Folds one event into its line. Returns the damage it causes, if any.
    private func absorb(_ event: GeminiTranscriptEvent, into entry: inout Entry) -> Damage? {
        switch event.source {
        case .unstated: break
        case .unsupported: return .source
        case .user, .model:
            let stated: Speaker = event.source == .user ? .user : .model
            if let speaker = entry.speaker, speaker != stated { return .source }
            entry.speaker = stated
        }
        if event.hasMalformedMember { return .content }
        guard event.phase == .delta else { return nil }
        switch event.transcriptionType {
        case .final:
            guard let text = event.text else { return .content }
            entry.text += text
        case .interim:
            // Interim text is never reported; it only shows speech was heard.
            entry.sawInterim = true
        case .absent, .unsupported:
            return .content
        }
        return nil
    }

    private mutating func resolve(_ entry: Entry, into update: inout Update) {
        guard let speaker = entry.speaker else {
            markDamaged(entry, .source, into: &update)
            return
        }
        if entry.text.isEmpty, entry.sawInterim {
            markDamaged(entry, .content, into: &update)
            return
        }
        var said = Data([speaker.digestByte])
        said.append(contentsOf: entry.text.utf8)
        let content = Self.digest(said)
        if let replayOf = entry.replayOf {
            guard replayOf == content else {
                markDamaged(entry, .conflictingReuse, into: &update)
                return
            }
            open[entry.id] = nil
            budget.release(entry.reservation)
            update.resolutions.append(.noLine(startOrdinal: entry.startOrdinal))
            return
        }

        open[entry.id] = nil
        remember(finished: Self.digest(entry.id.bytes), content: content, into: &update)
        guard !entry.text.isEmpty else {
            budget.release(entry.reservation)
            update.resolutions.append(.noLine(startOrdinal: entry.startOrdinal))
            return
        }
        if update.overflow != nil {
            // The call is over budget, so the line is only partly admitted.
            budget.release(entry.reservation)
            update.resolutions.append(.damaged(startOrdinal: entry.startOrdinal,
                                               taintsHandOffs: speaker != .model))
            return
        }
        shrink(entry)
        let speakerName = speaker.reportSpeaker
        update.resolutions.append(.line(GeminiTranscriptLine(
            startOrdinal: entry.startOrdinal, speaker: speakerName, text: entry.text,
            chunks: Self.chunks(of: entry.text, transcriptID: entry.id, speaker: speakerName),
            reservation: entry.reservation)))
    }

    private mutating func markDamaged(_ entry: Entry, _ damage: Damage, into update: inout Update) {
        open[entry.id] = nil
        budget.release(entry.reservation)
        let taints = damage != .content || entry.speaker != .model
        if taints { taint(at: entry.startOrdinal) }
        update.resolutions.append(.damaged(startOrdinal: entry.startOrdinal, taintsHandOffs: taints))
        let key = Self.digest(entry.id.bytes)
        // A damaged replay keeps the finished digest; any later reuse of the
        // id is still recognised.
        if finished[key] == nil { remember(damaged: key, into: &update) }
    }

    private mutating func damageAllOpen(into update: inout Update) {
        for entry in open.values.sorted(by: { $0.startOrdinal < $1.startOrdinal }) {
            markDamaged(entry, .content, into: &update)
        }
    }

    private mutating func taint(at ordinal: UInt64) {
        guard !taints.contains(ordinal) else { return }
        taints.insert(ordinal, at: taints.firstIndex { $0 > ordinal } ?? taints.endIndex)
    }

    /// Keeps only the line's id and final text in the budget.
    private func shrink(_ entry: Entry) {
        let kept = entry.id.text.utf8.count + entry.text.utf8.count
        try? budget.resize(entry.reservation, to: .bytes(kept))
    }

    // MARK: Ledger

    private mutating func remember(finished key: Data, content: Data, into update: inout Update) {
        guard finished[key] == nil else { return }
        finished[key] = content
        growLedger(into: &update)
    }

    private mutating func remember(damaged key: Data, into update: inout Update) {
        guard damagedIDs.insert(key).inserted else { return }
        growLedger(into: &update)
    }

    private mutating func growLedger(into update: inout Update) {
        ledgerCount += 1
        let amount = CallPayloadAmount(bytes: ledgerCount * Self.ledgerEntryBytes, ledgerEntries: ledgerCount)
        do {
            if let ledger {
                try budget.resize(ledger, to: amount)
            } else {
                ledger = try budget.reserve(amount, for: .transcriptLedger)
            }
        } catch {
            if update.overflow == nil { update.overflow = error }
        }
    }

    // MARK: Line ids

    static func digest(_ bytes: some Sequence<UInt8>) -> Data {
        Data(SHA256.hash(data: Data(bytes)))
    }

    /// `line_id` is the lowercase SHA-256 hex of the exact UTF-8 transcript
    /// id, a hyphen, and the zero-based chunk index.
    static func lineID(transcriptID: GeminiTranscriptID, chunk: Int) -> String {
        Hex.lowercase(digest(transcriptID.bytes)) + "-" + String(chunk)
    }

    static func chunks(of text: String, transcriptID: GeminiTranscriptID,
                       speaker: GeminiCallWire.TranscriptLine.Speaker) -> [GeminiCallWire.TranscriptLine] {
        var pieces: [String] = []
        var current = String.UnicodeScalarView()
        var count = 0
        for scalar in text.unicodeScalars {
            let width = UTF8.width(scalar)
            if count + width > GeminiCallWire.textByteLimit {
                pieces.append(String(current))
                current = String.UnicodeScalarView()
                count = 0
            }
            current.append(scalar)
            count += width
        }
        if !current.isEmpty { pieces.append(String(current)) }
        return pieces.enumerated().map { index, piece in
            GeminiCallWire.TranscriptLine(lineID: lineID(transcriptID: transcriptID, chunk: index),
                                          speaker: speaker, text: piece)
        }
    }
}
