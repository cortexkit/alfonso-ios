import Foundation

/// A page is selected from an agent's files, from a question's attachments,
/// or as an HTML artifact from the person's Artifacts list. The attachment
/// form grants no access to the agent's files.
enum PageBundleRequest: Sendable {
    case file(path: String, session: PageSession)
    case attachment(ask: String, ref: AskAttachmentRef)
    /// An artifact id from `artifact.list_for_user`. Prefrontal seals the
    /// artifact's own bytes as the page, and collects the files beside it only
    /// while the file it was published from still holds those bytes.
    case listedArtifact(id: String)

    var params: [String: any Sendable] {
        switch self {
        case let .file(path, session):
            PageBundleReply.requestParams(harness: session.harness, session: session.session, path: path)
        case let .attachment(ask, ref):
            PageBundleReply.requestParams(ask: ask, attachment: ref)
        case let .listedArtifact(id):
            PageBundleReply.requestParams(listedArtifact: id)
        }
    }
}
