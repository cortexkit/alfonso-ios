import Foundation

/// The one live caption of a Gemini call, folded from the vendor's decoded
/// events. It is display only: reports come from the transcript assembler,
/// never from here.
///
/// Only text whose speaker was stated explicitly, and never contradicted, is
/// shown. Among such lines the one whose start arrived last wins, so a late
/// stop of an older line cannot overwrite a newer one. Final deltas are
/// appended in delivery order. An interim delta replaces only the provisional
/// tail after the last final text, until the next final delta arrives;
/// interim words never reach a report.
struct GeminiCaption {
    /// The display tail kept for one line.
    static let textLimit = 4_096
    /// Lines remembered for display at once. The oldest line not on screen is
    /// forgotten first.
    static let lineLimit = 32

    private(set) var text = ""
    private(set) var speaker: CallCaption.Speaker = .agent
    private(set) var speaking = false

    private struct Line {
        let start: UInt64
        var speaker: CallCaption.Speaker?
        var defective = false
        var stopped = false
        var finalText = ""
        var provisional = ""

        var display: String {
            String((finalText + provisional).suffix(GeminiCaption.textLimit))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var isShowable: Bool { !defective && speaker != nil && !display.isEmpty }
    }

    private var lines: [GeminiTranscriptID: Line] = [:]
    private var shown: GeminiTranscriptID?

    /// Applies one event from the current peer. Returns true when anything
    /// on screen changed.
    @discardableResult
    mutating func apply(_ event: GeminiEvent) -> Bool {
        let before = (text, speaker, speaking)
        switch event.kind {
        case .audioStarted:
            speaking = true
        case .audioStopped:
            speaking = false
        case .interrupted:
            speaking = false
            // The model was cut off: its unfinished words are not what it said.
            if let shown, lines[shown]?.speaker == .agent { lines[shown]?.defective = true }
        case let .transcript(transcript):
            apply(transcript, ordinal: event.ordinal)
        case .interactionMismatch:
            // Nothing from another interaction can finish a line here.
            for (id, line) in lines where !line.stopped { lines[id]?.defective = true }
        default:
            return false
        }
        refresh()
        return before != (text, speaker, speaking)
    }

    /// The peer is being replaced: speech is never carried across peers, so
    /// unfinished lines, partial text and the speaking state are dropped.
    @discardableResult
    mutating func replacePeer() -> Bool {
        let before = (text, speaker, speaking)
        speaking = false
        lines = lines.filter { $0.value.stopped && !$0.value.defective }
        refresh()
        return before != (text, speaker, speaking)
    }

    private mutating func apply(_ event: GeminiTranscriptEvent, ordinal: UInt64) {
        // Without an id nothing can be attributed to a line.
        guard let id = event.transcriptID else { return }
        if event.phase == .start {
            guard lines[id] == nil else { return }
            makeRoom()
            guard lines.count < Self.lineLimit else { return }
            lines[id] = Line(start: ordinal)
        }
        guard var line = lines[id], !line.stopped else { return }
        switch event.source {
        case .unstated: break
        case .unsupported: line.defective = true
        case .user, .model:
            let stated: CallCaption.Speaker = event.source == .user ? .person : .agent
            if let speaker = line.speaker, speaker != stated { line.defective = true }
            line.speaker = stated
        }
        if event.hasMalformedMember { line.defective = true }
        switch event.phase {
        case .start:
            break
        case .delta:
            switch event.transcriptionType {
            case .final:
                line.finalText += event.text ?? ""
                line.provisional = ""
            case .interim:
                line.provisional = event.text ?? ""
            case .absent, .unsupported:
                line.defective = true
            }
        case .stop:
            line.stopped = true
            line.provisional = ""
            if line.speaker == nil { line.defective = true }
        }
        // Keep memory bounded by the display tail, not the whole utterance.
        if line.finalText.count > Self.textLimit { line.finalText = String(line.finalText.suffix(Self.textLimit)) }
        lines[id] = line
    }

    /// Forgets the oldest line that is not on screen when the table is full.
    private mutating func makeRoom() {
        guard lines.count >= Self.lineLimit else { return }
        let candidates = lines.filter { $0.key != shown }
        guard let oldest = candidates.min(by: { $0.value.start < $1.value.start }) else { return }
        lines[oldest.key] = nil
    }

    private mutating func refresh() {
        let best = lines.filter { $0.value.isShowable }.max { $0.value.start < $1.value.start }
        guard let best else {
            shown = nil
            text = ""
            return
        }
        shown = best.key
        text = best.value.display
        speaker = best.value.speaker ?? .agent
    }
}
