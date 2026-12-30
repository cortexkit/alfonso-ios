import Foundation
import SignedKit

/// The chat's own state, which Chat Views serves as one more entry in the form
/// of `session.details`: what the line at the end, Stop, the countdown and the
/// message field go by.
struct ChatListState: Equatable, Sendable {
    /// Whether the Fonso works. Nil when nobody can say.
    let activity: SessionActivity?
    var lastRun: TranscriptLastRun?
    /// The Fonso works, and nothing holds its reply up. A paused reply can stand still for days, though its run is still open.
    var worksNow: Bool { activity == .busy && lastRun?.waits != true }
    /// What may go with a message, by the chat's model, and how much of it.
    let attachable: AttachmentCapability
    let attachments: ChatAttachmentLimits?
    let nextSendModel: SessionNextSendModel?
    /// A change of the model that doesn't count yet, or that didn't happen.
    let modelChange: WaitingModelChange?
    let fallback: ModelFallbackRound?
    /// The call that runs, for the line that says what the Fonso does.
    let running: ChatFold.Call?
    /// The call that ran last in the open run, while none runs.
    let lastCall: ChatFold.Call?
    /// The tool with which the Fonso speaks to the person, if it has one. Its
    /// plain text is then a part of its work.
    let messageTool: String?
    let harness: String?
    /// The computer is still taking in the chat's older messages, for example after the Fonso changed its harness. Until that's done, the
    /// chat stays as it is, and only new messages come.
    let takesInHistory: Bool
    /// Why the messages above the oldest one can't be read, though they are there.
    let olderMissing: OlderMessagesMissing?
    /// Nobody can tell whether the chat's program still runs.
    let hostIsUnknown: Bool
    /// Why nothing new can come at the moment, such as a stopped program. The
    /// chat goes on by itself once that is over.
    let trouble: ChatLoadProblem?
    /// Whether the chat's program can give back a message that still waits.
    let givesBackWaiting: Bool
    /// The model with which the computer can send a refused message again as a whole. Nil if it can't.
    let retryModel: SendingRules.RetryModel?

    init(_ raw: [String: Any]) {
        let content = raw["content"] as? [String: Any] ?? [:]
        activity = (content["activity"] as? [String: Any]).map { $0["state"] as? String == "busy" ? .busy : .idle }
        lastRun = AgentTranscriptDecoder.lastRun(from: content["lastRun"])
        attachable = AttachmentCapability.from(content)
        attachments = (content["attachments"] as? [String: Any]).flatMap(ChatAttachmentLimits.decode)
        nextSendModel = SessionNextSendModel.decode(content["model"])
        modelChange = WaitingModelChange(content["modelChange"])
        fallback = ModelFallbackRound.decode(content["fallback"])
        func call(_ member: String, _ state: String) -> ChatFold.Call? {
            guard let call = content[member] as? [String: Any],
                  let entry = ChatListEntry(["id": call["id"] as? String ?? "", "kind": "call", "state": state, "content": call]) else { return nil }
            return entry.message.toolCalls.first.map { .init(id: entry.id, source: $0, messageID: entry.message.messageID) }
        }
        running = call("running", "running")
        lastCall = call("lastCall", "settled")
        messageTool = content["messageTool"] as? String
        harness = content["harness"] as? String
        takesInHistory = content["historyIntake"] as? String == "running"
        olderMissing = OlderMessagesMissing(content["olderUnavailable"])
        hostIsUnknown = content["host"] as? String == "unknown"
        // `trouble` without a detail only says that nothing new comes at the moment, not why.
        let why = content["trouble"] == nil ? nil : content["troubleDetail"] as? [String: Any]
        trouble = why.flatMap { ChatLoadProblem(named: $0.compactMapValues { $0 as? String }) }
        let sender = content["sender"] as? [String: Any]
        givesBackWaiting = sender?["takeBack"] as? Bool == true
        retryModel = if sender?["retryUnsent"] as? Bool == true, let model = nextSendModel, let provider = model.provider {
            .init(provider: provider, model: model.model, variant: model.variant, serviceTier: content["serviceTier"] as? String)
        } else {
            nil
        }
    }
}
