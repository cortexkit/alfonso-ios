import Foundation
import SubcChatAskSupport
import SubcFed

/// What the person does with a question that is answered or closed.
enum AskOpenAgainChange: Equatable, Sendable {
    /// Opens it, so that it waits for a new answer. The note is for whoever asked.
    case open(note: String?)
    /// Opens it parked, in one step, so that nobody is told in between that it waits for an answer.
    case park(note: String?)

    static func open(draft: String) -> Self {
        guard case let .park(note) = AskParkingChange.park(draft: draft) else { return .open(note: nil) }
        return .open(note: note)
    }

    var method: FedOperation {
        switch self {
        case .open: .askReopen
        case .park: .askKeepForLater
        }
    }

    /// The parameters beside the question's id and the revision that the person saw.
    var note: String? {
        switch self {
        case let .open(note), let .park(note): note
        }
    }
}

/// The reply of `ask.reopen`. The question itself is read again after it.
struct AskReopenReply: Decodable {
    let id: String
    let revision: Int
}

/// What a computer said when it opened a closed question. A parking doesn't
/// name the new revision.
struct AskOpenedAgain: Sendable {
    let revision: Int?
}

extension AskReplies {
    static func openedAgain(_ data: Data, by change: AskOpenAgainChange, requestID: String) throws -> AskOpenedAgain {
        switch change {
        case .open:
            let reply = try JSONDecoder().decode(AskReopenReply.self, from: data)
            guard reply.id == requestID else { throw ManagementCallError(message: "The reply named another question") }
            return AskOpenedAgain(revision: reply.revision)
        case .park:
            _ = try parking(data, requestID: requestID)
            return AskOpenedAgain(revision: nil)
        }
    }
}

extension ManagementClient {
    /// `revision` is the one the person saw. A computer that holds a newer one
    /// refuses with `ask_revised`, and nothing changes.
    func openAskAgain(requestID: String, revision: Int, change: AskOpenAgainChange,
                      sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws -> AskOpenedAgain {
        var params: [String: any Sendable] = ["id": requestID, "revision": revision]
        if let note = change.note { params["note"] = note }
        let reply = try await callAskChange(method: change.method.rawValue, params: params, sleep: sleep)
        return try AskReplies.openedAgain(reply.body, by: change, requestID: requestID)
    }
}

extension AskRequest {
    /// Whether `record` is a later opening of this closed question.
    func wasOpenedAgain(as record: AskRequest) -> Bool {
        record.requestID == requestID && record.isPending && (record.revision ?? 1) > (revision ?? 1)
    }
}

enum AskOpenAgainWords {
    /// Why a closed question can't be opened again, by the computer's code.
    static func blocked(_ code: String?) -> String {
        switch code {
        case "hire": String(localized: .Asks.againBlockedFonso)
        case "campaign": String(localized: .Asks.againBlockedWork)
        case "permission", "consent": String(localized: .Asks.againBlockedPermission)
        case "review": String(localized: .Asks.againBlockedReview)
        case "asker_gone": String(localized: .Asks.againBlockedAskerGone)
        default: String(localized: .Asks.againBlockedOther)
        }
    }

    /// The code in a refusal of `ask.reopen`, or nil for another refusal.
    static func blockedReason(in error: any Error) -> String? {
        guard error.managementCode == "ask_not_reopenable" else { return nil }
        guard case let .object(detail)? = error.managementDetail, case let .string(reason)? = detail["reason"] else { return "other" }
        return reason
    }
}
