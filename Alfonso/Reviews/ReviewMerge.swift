import Foundation

extension DocumentReview {
    /// Returns false when an event only names records, or cannot be applied
    /// completely. The caller then replaces the snapshot with one full read.
    mutating func merge(_ event: ReviewWatchPage.Event) throws -> Bool {
        struct ReplyBody: Decodable {
            let note: String
            let reply: String
            let author: ReviewAuthor
            let text: String
            let createdAtMs: ReviewTime
        }
        struct StateBody: Decodable {
            let note: String
            let state: ReviewNoteState
            let reason: String?
            let by: ReviewAuthor
        }
        let data = try JSONEncoder().encode(event.body)
        switch event.kind {
        case "reply":
            let body = try JSONDecoder().decode(ReplyBody.self, from: data)
            guard let index = notes.firstIndex(where: { $0.id == body.note }) else { return false }
            let reply = ReviewReply(id: body.reply, author: body.author, text: body.text, createdAtMs: body.createdAtMs)
            if let existing = notes[index].replies.firstIndex(where: { $0.id == reply.id }) {
                if !reply.createdAtMs.isOlder(than: notes[index].replies[existing].createdAtMs) {
                    notes[index].replies[existing] = reply
                }
            } else { notes[index].replies.append(reply) }
        case "state":
            let body = try JSONDecoder().decode(StateBody.self, from: data)
            guard let index = notes.firstIndex(where: { $0.id == body.note }) else { return false }
            if let previous = notes[index].stateAtMs, event.atMs.isOlder(than: previous) { return true }
            notes[index].state = body.state
            notes[index].reason = body.reason
            notes[index].stateBy = body.by
            notes[index].stateAtMs = event.atMs
        default:
            // Round events contain note ids, not note bodies. Unknown event
            // kinds also require a full read so a new server cannot hide changes.
            return false
        }
        if !event.atMs.isOlder(than: updatedAtMs) { updatedAtMs = event.atMs }
        return true
    }
}
