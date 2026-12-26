import Foundation

/// Why a listed artifact exists, as `artifact.list_for_user` reads it from
/// what points at the artifact. The default list holds only `published` and
/// `askAttachment` rows: prefrontal leaves out the copies it makes for page
/// bundles and review rounds, so the phone never filters by origin itself.
enum AgentArtifactOrigin: Equatable, Sendable {
    case published
    case askAttachment
    case pageBundle
    case bundleMember
    case reviewSnapshot

    /// Prefrontal's origin string. One this build doesn't know counts as
    /// `published`, as the list's contract asks.
    init(_ origin: String?) {
        switch origin {
        case "ask_attachment": self = .askAttachment
        case "page_bundle": self = .pageBundle
        case "bundle_member": self = .bundleMember
        case "review_snapshot": self = .reviewSnapshot
        default: self = .published
        }
    }
}

/// One copy a listed row stands for: the artifact, and the ask it was
/// attached to when it was attached to one. A copy attached to several asks
/// is named once per ask.
struct AgentArtifactCopy: Decodable, Equatable, Sendable {
    let artifactId: String
    var askId: String? = nil
}

/// One row of an agent's artifacts, as `artifact.list_for_user` lists it: a
/// report, an image, a link it saved, or a file it attached to an ask.
/// Copies of the same bytes are one row, named in `copies`, newest first; the
/// row's own fields are the newest copy's.
///
/// Prefrontal serves the artifact fields in snake_case; the live client
/// camelizes every reply that isn't in
/// `FedManagementClient.verbatimReplyOperations`, as it does for
/// `artifact.get`, so these are the camelized keys.
struct AgentArtifactItem: Decodable, Equatable, Sendable, Identifiable {
    let artifactId: String
    var title: String? = nil
    /// `file` for an artifact with bytes, `link` for one that only names a
    /// URL. Kept as sent, so a kind a newer prefrontal adds still decodes.
    var kind: String? = nil
    var mime: String? = nil
    /// A file's size; a link has none.
    var byteCount: Int? = nil
    /// When it was made, in milliseconds since 1970.
    var createdAt: Int64? = nil
    var ownerAgentId: String? = nil
    var projectId: String? = nil
    var url: String? = nil
    /// Whether its bytes are final. Only a sealed HTML file opens as a page.
    var sealed: Bool? = nil
    /// Prefrontal's origin string, kept as sent (`originKind` reads it).
    var origin: String? = nil
    /// Every copy this row stands for, newest first.
    var copies: [AgentArtifactCopy]? = nil

    var id: String { artifactId }

    var originKind: AgentArtifactOrigin { AgentArtifactOrigin(origin) }
}

/// One page of an agent's artifacts, newest first. `nextCursor` is absent or
/// null on the last page.
struct AgentArtifactPage: Decodable, Equatable, Sendable {
    let items: [AgentArtifactItem]
    var nextCursor: String? = nil
}

extension ManagementClient {
    /// One page of the artifacts `agentID` made, across its projects, each
    /// published file and ask attachment once. The request names the agent
    /// filter, the page size and the cursor, and leaves `include` at its
    /// default, so prefrontal leaves out page-bundle and review copies.
    func artifactListPage(agentID: String, limit: Int, cursor: String? = nil) async throws -> AgentArtifactPage {
        var params: [String: any Sendable] = ["agentId": agentID, "limit": limit]
        if let cursor { params["cursor"] = cursor }
        let data = try await call(method: FedOperation.artifactListForUser.rawValue, params: params)
        return try JSONDecoder().decode(AgentArtifactPage.self, from: data)
    }
}
