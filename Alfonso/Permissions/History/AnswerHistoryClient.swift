import Foundation

/// One answer that a computer's Approvals keeps in its history: a request as
/// it was, and what was decided. Read only; nothing here can be answered.
///
/// `kind`, `effect` and `surface` stay as served, so an answer of a kind this
/// build has never seen still stands in the list with its own words.
struct AnswerHistoryEntry: Hashable, Sendable {
    struct Fact: Hashable, Sendable {
        let label: String
        let value: String
        /// The value is a command or code, drawn monospaced as on an approval card.
        var code: Bool = false
    }

    struct Target: Hashable, Sendable {
        var id: String? = nil
        var kind: String? = nil
        var label: String? = nil
    }

    struct Choice: Hashable, Sendable {
        let id: String?
        /// The button's own text, "Allow once".
        let label: String
        /// The finished word for it, "Allowed once", which the computer makes.
        var answer: String? = nil
        let effect: String?
        /// The answer left a permission behind that still stands in Permissions, or did then.
        var standing = false
    }

    /// Who asked. A worker's request also names the Fonso it works for.
    struct Subject: Hashable, Sendable {
        var agentID: String? = nil
        var headAgentID: String? = nil
        var label: String? = nil
        var viaWorker = false
        var workerTitle: String? = nil
        /// Asked by a quick session, which has no Fonso of its own.
        var quickSession = false
        /// A Fonso on another paired computer. Only `label` names it here; its ids and
        /// the name it claims belong to that computer, never to ours.
        var federated = false

        var fonsoID: String? { headAgentID ?? agentID }
    }

    struct Answerer: Hashable, Sendable {
        enum Kind: Hashable, Sendable { case person, fonso, other }
        static let desktop = "operator_app"

        var kind = Kind.other
        /// Where it was answered. `desktop` is Alfonso on the computer itself, which names no device.
        var surface: String? = nil
        /// The fingerprint of the connection key of the phone, or of an Alfonso paired with the computer.
        var device: String? = nil
        /// The device's name when the history was read.
        var deviceName: String? = nil
        /// The device was removed since, and the computer still knows its name.
        var deviceRemoved = false
        /// Whether "Verify it's you" was confirmed; nil when the entry doesn't say.
        var verified: Bool? = nil
        var agentID: String? = nil
        /// Served alongside `deviceName` ("phone", "tablet", "computer", …). The approved
        /// history rows draw no symbol beside the device's name, so nothing is drawn from it.
        var deviceKind: String? = nil
    }

    let id: String
    let answeredAtMs: Int64
    let kind: String
    /// The request in one line, for the list.
    let summary: String
    let title: String
    var prompt: String? = nil
    var subject: Subject? = nil
    /// The Fonsos it was about without having asked themselves, such as those
    /// a list of permissions was for.
    var about: [String] = []
    var facts: [Fact] = []
    /// What exactly the answer was about, such as each permission of a list.
    var details: [Fact] = []
    /// What was asked for too, but not allowed.
    var refused: [Fact] = []
    var choice: Choice? = nil
    var answeredBy = Answerer()
    /// The computer keeps less text than the request had.
    var shortened = false
    var target: Target? = nil
    /// The names ticked in the request's lists, in the order they were served.
    var picked: [String] = []
    /// The original objects and array positions for reading `words` for display.
    var displayRecord: Data? = nil

    /// The Fonso a row shows: the one that asked, else the first it was about.
    /// A quick session, a Fonso on another computer and a history deletion stand without a Fonso's picture.
    var shownFonsoID: String? {
        guard kind != "history_deleted", subject?.quickSession != true, subject?.federated != true else { return nil }
        return subject?.fonsoID ?? about.first
    }

    /// A line that only records the deletion of the history has all it says in its row.
    var opensPage: Bool { kind != "history_deleted" }

    /// The Catalog package named by `target.id`, whose logo the app already knows how to load.
    var catalogPackageID: String? {
        guard let id = target?.id, id.hasPrefix("@") else { return nil }
        return id
    }

    var answeredAt: Date { Date(timeIntervalSince1970: Double(answeredAtMs) / 1_000) }
}

/// One page of `consent.history`, newest first, in the order it was served.
struct AnswerHistoryPage: Equatable, Sendable {
    let entries: [AnswerHistoryEntry]
    /// Where the next page starts. Only this says whether there is more: a
    /// page can end early, and a page without entries can still have a next one.
    let nextBefore: String?
    /// The Fonsos' names as this computer knows them now, by their ids.
    let names: [String: String]
}

extension ManagementClient {
    /// Reads one page of the answers this computer keeps. The computer applies
    /// both filters, so a page holds only what was asked for.
    func answerHistory(answeredBy: String? = nil, agentID: String? = nil, before: String? = nil,
                       limit: Int = AnswerHistoryTimeline.pageSize) async throws -> AnswerHistoryPage {
        var params: [String: any Sendable] = ["limit": limit]
        if let answeredBy { params["answered_by"] = answeredBy }
        if let agentID { params["agent_id"] = agentID }
        if let before { params["before"] = before }
        return try AnswerHistoryReader.page(from: await call(method: FedOperation.consentHistory.rawValue, params: params))
    }
}

/// What a computer said about deleting its history.
enum AnswerHistoryDeletionReply: Equatable, Sendable {
    case deleted, refused
}

extension ManagementClient {
    /// Deletes every answer this computer keeps, after this phone confirmed
    /// that it's the person. Nothing else in the app knows the request or its
    /// reply. Sent as a tracked call, so a failure says whether it can have arrived.
    func deleteAnswerHistory() async throws -> AnswerHistoryDeletionReply {
        let reply = try await callTracked(method: FedOperation.consentHistoryDelete.rawValue,
                                          params: [ElicitationWireKeys.paramUserPresence: "verified"])
        guard let object = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any] else {
            throw ManagementCallError(message: "history deletion reply was not an object", malformedReply: true)
        }
        return object[ElicitationWireKeys.replyOK] as? Bool == false ? .refused : .deleted
    }
}

/// Reads `consent.history`. Members it doesn't know are ignored, and an entry
/// that names no id, time or words costs only itself: without them it has no
/// place in the list.
enum AnswerHistoryReader {
    static func page(from data: Data) throws -> AnswerHistoryPage {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["entries"] as? [Any] else {
            throw ManagementCallError(message: "answer history reply had no entries", malformedReply: true)
        }
        return AnswerHistoryPage(entries: entries.compactMap(entry), nextBefore: text(object["next_before"]),
                                 names: (object["names"] as? [String: Any] ?? [:]).compactMapValues(text))
    }

    static func entry(_ value: Any) -> AnswerHistoryEntry? {
        guard let row = value as? [String: Any], let id = text(row["id"]),
              let answeredAtMs = PermissionsReplyParser.integer(row["answeredAtMs"]),
              let summary = text(row["summary"]) ?? text(row["title"]) else { return nil }
        return AnswerHistoryEntry(
            id: id, answeredAtMs: answeredAtMs, kind: text(row["kind"]) ?? "", summary: summary,
            title: text(row["title"]) ?? summary, prompt: text(row["prompt"]), subject: subject(row["subject"]),
            about: (row["about"] as? [Any] ?? []).compactMap(text),
            facts: facts(row["facts"]), details: facts(row["details"]), refused: facts(row["refused"]),
            choice: choice(row["choice"]), answeredBy: answerer(row["answeredBy"]), shortened: row["shortened"] as? Bool ?? false,
            target: target(row["target"]), picked: (row["picked"] as? [Any] ?? []).compactMap(text),
            displayRecord: row["words"].flatMap { _ in try? JSONSerialization.data(withJSONObject: row, options: .sortedKeys) })
    }

    static func text(_ value: Any?) -> String? {
        (value as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    private static func facts(_ value: Any?) -> [AnswerHistoryEntry.Fact] {
        (value as? [Any] ?? []).compactMap(fact)
    }

    static func fact(_ value: Any) -> AnswerHistoryEntry.Fact? {
        guard let row = value as? [String: Any], let label = text(row["label"]) else { return nil }
        return .init(label: label, value: row["value"] as? String ?? "", code: row["code"] as? Bool ?? false)
    }

    private static func choice(_ value: Any?) -> AnswerHistoryEntry.Choice? {
        guard let row = value as? [String: Any], let label = text(row["label"]) ?? text(row["answer"]) else { return nil }
        return .init(id: text(row["id"]), label: label, answer: text(row["answer"]), effect: text(row["effect"]),
                     standing: row["standing"] as? Bool ?? false)
    }

    private static func subject(_ value: Any?) -> AnswerHistoryEntry.Subject? {
        guard let row = value as? [String: Any] else { return nil }
        let isFederated: Bool = (row["federated"] is [String: Any])
        return .init(agentID: text(row["agentId"]), headAgentID: text(row["headAgentId"]), label: text(row["label"]),
                     viaWorker: row["viaWorker"] as? Bool ?? false, workerTitle: text(row["workerTitle"]),
                     quickSession: row["quickSession"] as? Bool ?? false, federated: isFederated)
    }

    private static func target(_ value: Any?) -> AnswerHistoryEntry.Target? {
        guard let row = value as? [String: Any] else { return nil }
        return .init(id: text(row["id"]), kind: text(row["kind"]), label: text(row["label"]))
    }

    private static func answerer(_ value: Any?) -> AnswerHistoryEntry.Answerer {
        guard let row = value as? [String: Any] else { return .init() }
        let kind: AnswerHistoryEntry.Answerer.Kind = switch row["kind"] as? String {
        case "person": .person
        case "fonso": .fonso
        default: .other
        }
        return .init(kind: kind, surface: text(row["surface"]), device: text(row["device"]),
                     deviceName: text(row["deviceName"]), deviceRemoved: row["deviceRemoved"] as? Bool ?? false,
                     verified: row["verified"] as? Bool, agentID: text(row["agentId"]), deviceKind: text(row["deviceKind"]))
    }
}
