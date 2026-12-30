import Foundation
import SubcFed

/// A campaign step opens as a work item. The `work.row` lookup needs the
/// whole key: the plan revision and the step's role distinguish it from
/// other items in the same campaign.
enum WorkItemReference {
    static func matches(_ id: String) -> Bool {
        if id.hasPrefix("wi_") { return id.utf8.count > 3 }
        guard id.hasPrefix("wi:ct_") else { return false }
        let fields = id.split(separator: ":", omittingEmptySubsequences: false)
        return fields.count == 4 && fields[1].utf8.count > 3 && !fields[2].isEmpty
            && fields[2].utf8.allSatisfy { (48...57).contains($0) } && !fields[3].isEmpty
    }
}

struct SessionWakeRecord: Codable, Equatable, Sendable {
    struct Agent: Codable, Equatable, Sendable {
        let id: String
        let displayName: String?

        enum CodingKeys: String, CodingKey {
            case id = "agent_id"
            case displayName = "display_name"
        }
    }

    struct Item: Codable, Equatable, Sendable {
        let kind: String
        let refs: [String: FedJSONValue]
        let from: Agent?
        let to: Agent?
        let at: Int64
        let excerpt: String

        private enum CodingKeys: String, CodingKey { case kind, refs, from, to, at, excerpt }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            kind = try fields.decode(String.self, forKey: .kind)
            // Keep the other items when this item's reference data cannot be decoded.
            refs = (try? fields.decode([String: FedJSONValue].self, forKey: .refs)) ?? [:]
            from = try fields.decodeIfPresent(Agent.self, forKey: .from)
            to = try fields.decodeIfPresent(Agent.self, forKey: .to)
            at = try fields.decode(Int64.self, forKey: .at)
            excerpt = try fields.decode(String.self, forKey: .excerpt)
        }

        var receivedMessage: ReceivedPeerMessage? {
            guard kind == "peer_message", case let .string(id)? = refs["id"], !id.isEmpty,
                  let from, !from.id.isEmpty, let to, !to.id.isEmpty, from.id != to.id else { return nil }
            return ReceivedPeerMessage(id: id, sender: from, recipient: to, arrivedAt: at, excerpt: excerpt)
        }

        /// New mail for the Fonso. Its excerpt goes on with a line for the Fonso, so a person sees only how many came and to which address.
        var mail: WakeMail? {
            guard kind == "notice", case let .object(about)? = refs["about"], case .string("mail")? = about["kind"] else { return nil }
            guard case let .integer(count)? = about["count"], (1...9_999).contains(count), case let .string(address)? = about["address"],
                  (1...100).contains(address.utf8.count), address.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { return WakeMail(batch: nil) }
            return WakeMail(batch: .init(count: Int(count), address: address))
        }

        var askAnswer: WakeAskAnswer? {
            guard kind == "ask_answer", case let .string(askID)? = refs["ask"], askID.hasPrefix("ask_"),
                  case let .string(question)? = refs["question"], !question.isEmpty,
                  case let .object(fields)? = refs["answer"],
                  case let .string(source)? = refs["by"], let by = WakeAskAnswer.Source(rawValue: source) else { return nil }
            let answer: WakeAskAnswer.Answer
            switch (fields["option"], fields["text"], fields["form"]) {
            case let (.string(option)?, nil, nil) where !option.isEmpty:
                answer = .option(option)
            case let (nil, .string(text)?, nil) where !text.isEmpty:
                answer = .text(text)
            case let (nil, nil, .object(form)?):
                guard case let .integer(answered)? = form["answered"],
                      case let .integer(total)? = form["total"], total >= 1,
                      answered <= total else { return nil }
                let followUp = if case let .integer(round)? = refs["round"] { round >= 2 } else { false }
                answer = .form(answered: answered, total: total, followUp: followUp)
            default: return nil
            }
            return WakeAskAnswer(askID: askID, question: question, answer: answer, by: by)
        }

        var card: SessionWakeCard? {
            switch kind {
            case "peer_message": receivedMessage.map(SessionWakeCard.peer)
            case "ask_answer": askAnswer.map(SessionWakeCard.askAnswer)
            default: noticeCard.map(SessionWakeCard.notice)
            }
        }

        private var noticeCard: WakeNotice? {
            let content: WakeNotice.Content
            switch kind {
            case "room_post":
                guard case let .string(room)? = refs["room"], !room.isEmpty,
                      case let .integer(first)? = refs["first_seq"], first >= 1,
                      case let .integer(last)? = refs["last_seq"], last >= first else { return nil }
                content = .room(id: room, first: first, count: last - first + 1)
            case "worker_question":
                guard case let .string(ask)? = refs["ask"], ask.hasPrefix("ask_") else { return nil }
                content = .workerQuestion
            case "work_result":
                guard case let .string(item)? = refs["item"], WorkItemReference.matches(item) else { return nil }
                content = .workResult(id: item)
            case "sidekick_answer":
                guard case let .string(id)? = refs["id"], !id.isEmpty else { return nil }
                content = .sidekickAnswer
            case "approval_card":
                guard case let .string(id)? = refs["id"], !id.isEmpty else { return nil }
                content = .approvalCard
            case "notice":
                guard case let .string(title)? = refs["title"], !title.isEmpty else { return nil }
                content = .notice(title: title)
            default: return nil
            }
            return WakeNotice(content: content, excerpt: mail?.words ?? excerpt)
        }
    }

    let items: [Item]
    let omittedItems: Int?
    var noticeRecord: NoticeRecordPointer? = nil

    struct NoticeRecordPointer: Codable, Equatable, Sendable {
        let writer: String
        let id: String
    }

    private enum CodingKeys: String, CodingKey {
        case items, omittedItems
        case noticeRecord = "notice_record"
    }

    enum NoticeCardRejection {
        case senderMismatch
        case notSingleItemWake
    }

    static func noticeCardRejection(_ sender: String, rowSender: String, wake: Self?) -> NoticeCardRejection? {
        if sender == rowSender { return nil }
        guard let wake, let pointer = wake.noticeRecord, !pointer.writer.isEmpty, !pointer.id.isEmpty,
              sender == pointer.writer else { return .senderMismatch }
        // A card from the pointer's writer takes the wake's place and would hide any other items.
        guard wake.items.count == 1, wake.omittedItems == nil else { return .notSingleItemWake }
        return nil
    }
}

extension SessionWakeRecord {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        items = try fields.decode([Item].self, forKey: .items)
        omittedItems = try fields.decodeIfPresent(Int.self, forKey: .omittedItems)
        // A malformed pointer must not erase the items used by the fallback card.
        noticeRecord = try? fields.decodeIfPresent(NoticeRecordPointer.self, forKey: .noticeRecord)
    }
}

struct ReceivedPeerMessage: Equatable, Sendable {
    let id: String
    let sender: SessionWakeRecord.Agent
    let recipient: SessionWakeRecord.Agent
    let arrivedAt: Int64
    let excerpt: String
}

struct WakeMail: Equatable, Sendable {
    struct Batch: Equatable, Sendable {
        let count: Int
        let address: String
    }

    /// Nil when the number or the address can't be shown.
    let batch: Batch?

    var words: String {
        guard let batch else { return String(localized: .ChatLevels.arrivalNewMail) }
        // The address keeps its own direction in a sentence that is written from right to left.
        return String(localized: .ChatLevels.arrivalMail(number: SentenceValues().count(batch.count), address: "\u{2066}\(batch.address)\u{2069}", count: batch.count))
    }
}

struct WakeAskAnswer: Equatable, Sendable {
    enum Source: String, Sendable { case person, `default` }

    enum Answer: Equatable, Sendable {
        case option(String)
        case text(String)
        case form(answered: UInt64, total: UInt64, followUp: Bool)
    }

    let askID: String
    let question: String
    let answer: Answer
    let by: Source
}

enum SessionWakeCard {
    case peer(ReceivedPeerMessage)
    case askAnswer(WakeAskAnswer)
    case notice(WakeNotice)
}

struct WakeNotice {
    enum Content {
        case room(id: String, first: UInt64, count: UInt64)
        case workerQuestion
        case workResult(id: String)
        case sidekickAnswer
        case approvalCard
        case notice(title: String)
    }

    let content: Content
    let excerpt: String
}

/// A nil record means the row was read and settled on the plain card. Keep
/// that choice with the row so a later read cannot change its height.
struct SessionWakeResolution: Codable, Equatable, Sendable {
    let record: SessionWakeRecord?
    var notice: NoticeCardSource? = nil
    var handOffWords: String? = nil
    /// The call that ended with this message.
    var call: VoiceCallRecord? = nil
    /// The names of the messages that this call passed on to the Fonso.
    var passedOn: [String]? = nil
}

extension AgentTranscriptMessage {
    /// Prefrontal marks a wake that carries only peer messages with
    /// `speaksFor` (the sending agent) instead of `notice`, so both can have a
    /// wake record. A head's brief and steers to its worker also carry
    /// `speaksFor`, usually without a record, and then draw as before.
    var mayHaveWakeRecord: Bool { notice != nil || speaksFor != nil || handOff }

    /// The voice call that ended here. It has a card in place of a note.
    var endedCall: VoiceCallRecord? { handOff ? wakeResolution?.call : nil }

    var receivedPeerMessages: [ReceivedPeerMessage] {
        mayHaveWakeRecord ? wakeResolution?.record?.items.compactMap(\.receivedMessage) ?? [] : []
    }

    var hasWakeNoticeCards: Bool {
        wakeCards.contains { if case .notice = $0 { true } else { false } }
    }

    var wakeRoomIDs: [String] {
        wakeCards.compactMap {
            if case let .notice(notice) = $0, case let .room(id, _, _) = notice.content { return id }
            return nil
        }
    }

    var wakeCards: [SessionWakeCard] {
        guard mayHaveWakeRecord, let items = wakeResolution?.record?.items else { return [] }
        if showsOnlyWakeAskAnswers { return items.compactMap { $0.askAnswer.map(SessionWakeCard.askAnswer) } }
        return items.compactMap(\.card)
    }

    var showingOnlyWakeAskAnswers: Self? {
        guard mayHaveWakeRecord, wakeResolution?.record?.items.contains(where: { $0.askAnswer != nil }) == true else { return nil }
        var turn = self
        turn.showsOnlyWakeAskAnswers = true
        return turn
    }

    var keepsPlainWakeCard: Bool {
        if showsOnlyWakeAskAnswers { return false }
        guard let record = wakeResolution?.record, !record.items.isEmpty else { return true }
        return (record.omittedItems ?? 0) > 0 || record.items.contains { $0.card == nil }
    }
}

extension NoticeRecord {
    var handOffWords: String? {
        let fields = view.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "nv1", !fields[1].isEmpty,
              fields[2] == "hand_off", fields[3] == "1",
              case let .string(said)? = data["said"],
              // A record with no words draws as "From your call", not empty quotes.
              !said.allSatisfy(\.isWhitespace) else { return nil }
        return String(said.map { $0.isNewline ? " " : $0 })
    }
}
