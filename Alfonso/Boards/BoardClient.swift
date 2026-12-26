import Foundation
import SubcChatAskSupport

/// Typed board operations over the raw management seam: `board.state` reads one
/// board's snapshot by its owner identity, and `board.versions` says which
/// boards changed. Lives in the surface directory so the shared Wire files stay
/// untouched.
extension ManagementClient {
    /// The agent's board,
    /// folded newest-wins so callers never do revision arithmetic. The server
    /// normally sends an already-folded snapshot; folding again is cheap and
    /// covers snapshots that carry two revisions of one block.
    func boardState(agentID: String) async throws -> BoardStatePresentation {
        // A read that names no version always gets the whole board:
        // `boardStateRead` refuses an unchanged answer to one.
        guard case let .board(state, _, _) = try await boardStateRead(agentID: agentID)
        else { throw ManagementCallError(message: "board.state answered unchanged to a full read") }
        return state
    }

    /// Reads one board. With `ifVersion`, the version of the board the phone
    /// already shows, the computer answers `unchanged` without building the
    /// board when nothing it stores for the board has changed since. A full
    /// reply comes with its exact bytes, which the phone keeps on disk
    /// (`BoardSnapshotStore`) and later decodes with `BoardStateDecoding`, the
    /// same code that decodes a live reply.
    func boardStateRead(
        agentID: String, ifVersion: String? = nil
    ) async throws -> BoardStateRead {
        var params: [String: any Sendable] = ["agentId": agentID]
        if let ifVersion { params["ifVersion"] = ifVersion }
        let data = try await call(method: FedOperation.boardState.rawValue, params: params)
        if BoardStateDecoding.isUnchanged(data) {
            guard let ifVersion else {
                throw ManagementCallError(
                    message: "board.state answered unchanged to a read that named no version")
            }
            return .unchanged(version: BoardStateDecoding.version(from: data) ?? ifVersion)
        }
        return .board(
            try BoardStateDecoding.presentation(from: data), reply: data,
            version: BoardStateDecoding.version(from: data))
    }

    /// Each named agent's current board revision (version and optional
    /// compatibility session), or the refusal to read it. One batch can
    /// span multiple harnesses.
    func boardVersions(agentIDs: [String]) async throws -> [String: BoardVersion] {
        var versions: [String: BoardVersion] = [:]
        let limit = BoardStateDecoding.versionsBatchLimit
        for start in stride(from: 0, to: agentIDs.count, by: limit) {
            let batch = Array(agentIDs[start..<min(start + limit, agentIDs.count)])
            let data = try await call(
                method: FedOperation.boardVersions.rawValue,
                params: ["agentIds": batch])
            for (agentID, version) in try BoardStateDecoding.versions(from: data) {
                versions[agentID] = version
            }
        }
        return versions
    }
}

/// One `board.state` read.
enum BoardStateRead {
    /// The whole board, the exact reply it was read from, and the version it
    /// was served at: nil from a computer that serves no versions.
    case board(BoardStatePresentation, reply: Data, version: String?)
    /// Nothing stored for the board has changed since the version the read
    /// named.
    case unchanged(version: String)
}

/// One board's entry in a `board.versions` reply.
enum BoardVersion: Equatable, Sendable {
    /// The version the board is stored at now.
    case current(BoardRevision)
    /// The computer refused to read this board, as `board.state` would, with
    /// its refusal code.
    case refused(code: String?)
}

/// An agent's board version and the compatibility session, if supplied. A
/// changed or removed session needs a full read even if the version matches.
struct BoardRevision: Equatable, Sendable {
    let session: String?
    let version: String
}

/// Reads board.state reply bytes, whether they just came from the computer or
/// from the phone's own copy of the last reply.
enum BoardStateDecoding {
    /// The most agents one `board.versions` call accepts.
    static let versionsBatchLimit = 64

    /// The version a reply names. Opaque: compared, never parsed.
    static func version(from data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = root["version"] as? String, !version.isEmpty
        else { return nil }
        return version
    }

    /// The revision of a stored full reply, without decoding its board content
    /// just to decide whether it needs to be fetched again.
    static func revision(from data: Data) -> BoardRevision? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = root["version"] as? String, !version.isEmpty
        else { return nil }
        return BoardRevision(session: root["sessionId"] as? String, version: version)
    }

    /// Whether a reply says the board is unchanged since the version the
    /// read named.
    static func isUnchanged(_ data: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["unchanged"] as? Bool
            == true
    }

    /// Both current and refused entries name the agent. Keep refusals so a
    /// missing board can be distinguished from a missing reply entry.
    static func versions(from data: Data) throws -> [(agentID: String, version: BoardVersion)] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let boards = root["boards"] as? [Any]
        else { throw ManagementCallError(message: "reply was not decodable JSON") }
        return boards.compactMap { value in
            guard let entry = value as? [String: Any], let agentID = entry["agentId"] as? String
            else { return nil }
            if let error = entry["error"] as? [String: Any] {
                return (agentID, .refused(code: error["code"] as? String))
            }
            if let version = entry["version"] as? String, !version.isEmpty {
                return (agentID, .current(BoardRevision(session: entry["session"] as? String, version: version)))
            }
            return nil
        }
    }

    /// The board, with any block served at several revisions reduced to its
    /// newest one.
    static func presentation(from data: Data) throws -> BoardStatePresentation {
        try decodeBoardState(from: data).folded()
    }

    /// Decodes directly from the already-camelized result bytes. The fallback only
    /// runs for failed decodes, where it preserves the established malformed-reply
    /// error instead of exposing a transport-specific JSON parser error.
    private static func decodeBoardState(from data: Data) throws -> BoardStatePresentation {
        do {
            let state = try JSONDecoder().decode(BoardState.self, from: data)
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return BoardStatePresentation(
                state: state,
                agentID: root?["agentId"] as? String,
                statusWaitsByBlockID: statusWaitsByBlock(in: root?["blocks"] as? [Any] ?? []))
        } catch {
            do {
                let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
                guard JSONSerialization.isValidJSONObject(raw) || raw is [Any] else {
                    throw ManagementCallError(message: "reply was not decodable JSON")
                }
            } catch let error as ManagementCallError {
                throw error
            } catch {
                throw ManagementCallError(message: "reply was not decodable JSON")
            }
            throw error
        }
    }

    /// Reads waits independently of the upstream status model, which deliberately
    /// ignores fields it does not know. Each entry is validated on its own so one
    /// bad agent-authored value cannot discard its siblings or the status block.
    /// Selecting waits by the highest revision mirrors `BoardState.folded()` and
    /// keeps the two pieces of one status update atomic on screen.
    private static func statusWaitsByBlock(in blocks: [Any]) -> [String: [BoardStatusWait]] {
        var latestRevision: [String: Int64] = [:]
        var waitsByBlockID: [String: [BoardStatusWait]] = [:]
        for value in blocks {
            guard let block = value as? [String: Any],
                  block["kind"] as? String == "status",
                  let blockID = block["blockId"] as? String,
                  let revision = (block["rev"] as? NSNumber)?.int64Value
            else { continue }
            if let knownRevision = latestRevision[blockID], revision < knownRevision {
                continue
            }

            latestRevision[blockID] = revision
            let waits = ((block["props"] as? [String: Any])?["waits"] as? [Any])?
                .compactMap { value -> BoardStatusWait? in
                    guard let entry = value as? [String: Any],
                          let label = entry["label"] as? String,
                          let owner = entry["on"] as? String
                    else { return nil }
                    return BoardStatusWait(label: label, on: owner)
                } ?? []
            if waits.isEmpty {
                waitsByBlockID.removeValue(forKey: blockID)
            } else {
                waitsByBlockID[blockID] = waits
            }
        }
        return waitsByBlockID
    }
}
