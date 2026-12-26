import Foundation

extension AgentTranscriptMessage {
    /// A presentation copy only. Transcript models and persisted bytes never
    /// receive this copy, including when a live reply becomes a stored row.
    func referenceLinked(project: ProjectInformation?) -> Self {
        guard !isOwnMessage, !isSystemPrompt else { return self }
        var drawn = self
        drawn.text = TextReferenceLinks.markdown(text, project: project, tableLinks: false)
        drawn.reasoning = reasoning.map { TextReferenceLinks.markdown($0, project: project, tableLinks: false) }
        return drawn
    }
}

extension TranscriptInFlightDisplay {
    @MainActor func referenceLinked(project: ProjectInformation?) -> Self {
        var drawn = self
        drawn.text = LiveReplyReading.linked(text, project: project)
        return drawn
    }
}

extension AlfonChatEntry {
    @MainActor func referenceLinked(project: ProjectInformation?) -> Self {
        switch self {
        case let .turn(message): .turn(message.referenceLinked(project: project))
        case let .display(id, display): .display(id, display.referenceLinked(project: project))
        default: self
        }
    }
}

/// One chat's linked copies of its turns, kept between redraws.
///
/// A busy chat redraws every few seconds, and almost every turn is unchanged
/// from one redraw to the next. Linking each turn again would look every
/// turn's whole text up in the shared reference cache on every redraw, and a
/// chat with more turns than that cache holds would push its own answers out
/// and resolve them again. This keeps each turn's linked words under the
/// turn's identity, with the words they were made from, so a redraw links
/// only the turns whose words changed.
///
/// The change check compares the held words with the turn's current words.
/// The transcript keeps an unchanged turn's string as it is, and comparing a
/// string with itself returns without reading the text, so an unchanged turn
/// costs one dictionary lookup.
@MainActor
final class TranscriptReferenceMemo {
    private struct Held {
        let text: String
        let reasoning: [String]
        let drawnText: String
        let drawnReasoning: [String]
    }

    private var held: [String: Held] = [:]
    private var repository: ProjectInformation.Repository?
    /// How many turns were linked anew rather than answered from the memo.
    /// Tests read it to show that a redraw links only changed turns.
    private(set) var linkedCount = 0

    /// The linked copy of `message`, as `referenceLinked(project:)` makes
    /// it. `id` names the turn's slot; the answer is correct for any id,
    /// because a held copy is used only when its source words match.
    func linked(
        _ message: AgentTranscriptMessage, id: String, project: ProjectInformation?
    ) -> AgentTranscriptMessage {
        guard !message.isOwnMessage, !message.isSystemPrompt else { return message }
        // The shared cache answers by repository alone, so the same
        // repository under another project record links the same way.
        if project?.repository != repository {
            held.removeAll()
            repository = project?.repository
        }
        if let held = held[id], held.text == message.text, held.reasoning == message.reasoning {
            var drawn = message
            drawn.text = held.drawnText
            drawn.reasoning = held.drawnReasoning
            return drawn
        }
        let drawn = message.referenceLinked(project: project)
        linkedCount += 1
        held[id] = Held(
            text: message.text, reasoning: message.reasoning,
            drawnText: drawn.text, drawnReasoning: drawn.reasoning)
        return drawn
    }

    /// Drops held copies for turns the chat no longer draws. Runs only when
    /// the memo has grown well past the drawn rows, so most redraws skip it.
    func prune(keeping entries: [AlfonChatEntry]) {
        guard held.count > 2 * entries.count + 64 else { return }
        let ids = Set(entries.map(\.id))
        held = held.filter { ids.contains($0.key) }
    }
}
