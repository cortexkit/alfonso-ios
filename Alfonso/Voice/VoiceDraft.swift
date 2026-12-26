import Foundation

/// Which parts of the message field's text came from recordings.
///
/// Followed through every edit, so the sent message can say it was spoken only
/// while some of the spoken words are still in it: if the person deletes all
/// of the transcribed text before sending, the message is a typed one.
/// Ranges are in UTF-16 units, as `UITextView` reports its edits.
struct VoiceDraftSpans: Equatable {
    private(set) var spans: [NSRange] = []

    var isEmpty: Bool { spans.isEmpty }

    /// Transcribed text of `length` was placed at `location`. Text after it
    /// moves along.
    mutating func inserted(at location: Int, length: Int) {
        edited(range: NSRange(location: location, length: 0), replacementLength: length)
        guard length > 0 else { return }
        spans.append(NSRange(location: location, length: length))
        spans.sort { $0.location < $1.location }
    }

    /// Any edit of the field: the text in `range` was replaced by
    /// `replacementLength` units.
    mutating func edited(range: NSRange, replacementLength: Int) {
        let delta = replacementLength - range.length
        let editEnd = range.location + range.length
        spans = spans.compactMap { span in
            let spanEnd = span.location + span.length
            if range.length == 0 {
                // An insertion. Typing at a span's start or end is typed text,
                // not spoken; typing inside it keeps the span whole.
                if range.location <= span.location {
                    return NSRange(location: span.location + delta, length: span.length)
                }
                if range.location >= spanEnd { return span }
                return NSRange(location: span.location, length: span.length + delta)
            }
            if editEnd <= span.location {
                return NSRange(location: span.location + delta, length: span.length)
            }
            if range.location >= spanEnd { return span }
            if range.location <= span.location, editEnd >= spanEnd {
                return nil
            }
            if range.location > span.location, editEnd < spanEnd {
                // Replaced inside the span: the replacement stays part of it.
                return NSRange(location: span.location, length: span.length + delta)
            }
            if range.location <= span.location {
                // Cut from the span's start: what is left begins after the
                // replacement.
                return NSRange(location: range.location + replacementLength, length: spanEnd - editEnd)
            }
            // Cut from the span's end.
            return NSRange(location: span.location, length: range.location - span.location)
        }
        spans.removeAll { $0.length <= 0 }
    }

    /// Whether `draft` still holds spoken words, not just spaces.
    func holdsSpokenWords(in draft: String) -> Bool {
        let text = draft as NSString
        return spans.contains { span in
            guard span.location >= 0, span.location + span.length <= text.length else { return false }
            return !text.substring(with: span).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Marks `range` as spoken, after the edit that placed it was recorded
    /// with `edited(range:replacementLength:)`.
    mutating func markSpoken(_ range: NSRange) {
        guard range.length > 0 else { return }
        spans.append(range)
        spans.sort { $0.location < $1.location }
    }

    mutating func reset() { spans = [] }

    /// Where transcribed text goes into `draft` at `caret`: an existing draft
    /// is kept, with a space between it and the new words on either side.
    static func insertion(of text: String, into draft: String, at caret: Int) -> (draft: String, range: NSRange) {
        let source = draft as NSString
        let location = max(0, min(caret, source.length))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let before = location > 0 ? source.substring(with: NSRange(location: location - 1, length: 1)) : ""
        let after = location < source.length ? source.substring(with: NSRange(location: location, length: 1)) : ""
        let leading = !before.isEmpty && before.rangeOfCharacter(from: .whitespacesAndNewlines) == nil ? " " : ""
        let trailing = !after.isEmpty && after.rangeOfCharacter(from: .whitespacesAndNewlines) == nil ? " " : ""
        let inserted = leading + trimmed + trailing
        let result = source.replacingCharacters(in: NSRange(location: location, length: 0), with: inserted)
        let wordsRange = NSRange(location: location + (leading as NSString).length, length: (trimmed as NSString).length)
        return (result, wordsRange)
    }
}

/// The agent's word list, fetched when the chat opens and kept by its version,
/// so a later fetch is answered `unchanged` when nothing moved. Recording
/// never waits on it.
actor VoiceWordListCache {
    static var shared: VoiceWordListCache { AppStores.current.voiceWordLists }

    private var lists: [String: VoiceWordList] = [:]
    private var refreshing: [String: Task<VoiceWordList?, Never>] = [:]

    func list(for agentID: String) -> VoiceWordList? { lists[agentID] }

    /// Asks for the agent's list, naming the version held so an unchanged
    /// list costs nothing. Keeps the held list when the call fails.
    @discardableResult
    func refresh(agentID: String, over transport: any VoiceMediaTransport) async -> VoiceWordList? {
        if let running = refreshing[agentID] { return await running.value }
        let held = lists[agentID]
        let task = Task<VoiceWordList?, Never> {
            let params = VoiceWire.contextParams(agentID: agentID, ifVersion: held?.version)
            guard let data = try? await transport.voiceCall(VoiceWire.Method.contextForAgent, params: params),
                  let reply = try? VoiceWire.contextReply(data) else { return held }
            switch reply {
            case let .full(list): return list
            case .unchanged: return held
            }
        }
        refreshing[agentID] = task
        let list = await task.value
        refreshing[agentID] = nil
        if let list { lists[agentID] = list }
        return list
    }

    func forget() { lists = [:] }
}
