import Foundation

/// A point-in-time list from one computer. Sequence numbers belong to a
/// single watch, not to the jobs or the independent reads.
struct AwaitedApprovals: Decodable, Sendable {
    struct Job: Decodable, Hashable, Sendable {
        let module: String
        let key: String
    }

    struct Chat: Decodable, Equatable, Sendable {
        let harness: String
        let session: String
    }

    struct Origin: Decodable, Equatable, Sendable {
        let kind: String
        let taskId: String?
        let workItemId: String?
    }

    struct Row: Decodable, Equatable, Sendable {
        let job: Job
        let agentId: String
        let chat: Chat?
        let from: Origin
        let openedAtMs: Int64
        let cardId: String
    }

    let rows: [Row]
    let seq: UInt64
}

/// Captured by the button, then compared with a fresh job list before opening
/// the existing card. Never look up a replacement card for the same job.
struct ChatApproval: Equatable, Sendable {
    let computerID: String
    let row: AwaitedApprovals.Row
    let round: UInt64
    let kind: String
    let output: String
    let name: String

    var title: String { kind == "transcription" ? "Transcribe \(output)" : "Make \(output)" }

    var detail: String {
        let who = row.from.kind == "worker" ? "\(name)’s worker" : name
        let opened = Date(timeIntervalSince1970: Double(row.openedAtMs) / 1000)
        return "\(who) · \(opened.formatted(date: .omitted, time: .shortened))"
    }

    /// Jobs can be listed before their card, outlive it, and move between
    /// chats. Only the Approvals card ID links the two lists. A spending
    /// request ID or a job key can outlive that particular card.
    static func matched(_ jobs: [AwaitedApprovals.Row], pending: [ElicitationRecord],
                        computer: Int, computerID: String, agentID: String, name: String,
                        chat: AwaitedApprovals.Chat, now: Date) -> [Self] {
        guard !jobs.isEmpty, !computerID.isEmpty, !agentID.isEmpty, !chat.harness.isEmpty,
              !chat.session.isEmpty else { return [] }
        let cards = Dictionary(grouping: pending.filter { $0.computer == computer }, by: \.elicitationID)
        let byJob = Dictionary(grouping: jobs, by: \.job)
        let byCard = Dictionary(grouping: jobs, by: \.cardId)
        return jobs.compactMap { row -> Self? in
            guard row.agentId == agentID, row.chat == chat, row.openedAtMs > 0,
                  row.from.kind == "head" || (row.from.kind == "worker" && row.from.taskId?.isEmpty == false),
                  !row.job.module.isEmpty, !row.job.key.isEmpty, byJob[row.job]?.count == 1,
                  !row.cardId.isEmpty, byCard[row.cardId]?.count == 1,
                  let matches = cards[row.cardId], matches.count == 1, let card = matches.first,
                  card.isPending, let media = card.spendingMedia, media.agentID == agentID,
                  card.expiresAtMs.map({ Double($0) > now.timeIntervalSince1970 * 1000 }) ?? true
            else { return nil }
            return Self(computerID: computerID, row: row, round: card.round, kind: media.kind,
                        output: media.output, name: name)
        }.sorted { $0.row.openedAtMs > $1.row.openedAtMs }
    }
}
