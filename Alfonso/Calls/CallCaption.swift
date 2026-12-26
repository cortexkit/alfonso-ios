import Foundation

/// The last utterance, read from the voice vendor's own events rather than from
/// the computer's `realtime.watch`.
struct CallCaption {
    enum Speaker: Equatable { case person, agent }
    private(set) var text = ""
    private(set) var speaker: Speaker = .agent
    private(set) var speaking = false
    private var gemini = GeminiCaption()
    private var gptLive = GPTLiveCaption()

    /// Applies one decoded Gemini event from the current peer.
    @discardableResult
    mutating func apply(gemini event: GeminiEvent) -> Bool {
        let changed = gemini.apply(event)
        showGemini()
        return changed
    }

    /// The Gemini peer is being replaced; drops unfinished and partial text.
    @discardableResult
    mutating func replaceGeminiPeer() -> Bool {
        let changed = gemini.replacePeer()
        showGemini()
        return changed
    }

    /// Appends a piece of `speaker`'s words on a GPT-Live call. The caption
    /// shows whoever spoke last, with that speaker's own words uninterrupted.
    mutating func append(gptLive delta: String, from speaker: Speaker) {
        gptLive.append(delta, from: speaker)
        text = gptLive.text
        self.speaker = speaker
    }

    /// Whether the agent is heard now. GPT-Live's transcript pieces mark no
    /// end of a turn, so the call's owner decides this from the sound.
    @discardableResult
    mutating func setSpeaking(_ speaking: Bool) -> Bool {
        guard self.speaking != speaking else { return false }
        self.speaking = speaking
        return true
    }

    /// The call ended: nobody is speaking any more.
    mutating func stopSpeaking() {
        speaking = false
    }

    private mutating func showGemini() {
        text = gemini.text
        speaker = gemini.speaker
        speaking = gemini.speaking
    }
}
