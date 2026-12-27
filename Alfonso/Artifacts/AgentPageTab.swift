import Foundation

/// The two views under an agent's asks on its page: its board, and the files
/// and artifacts under review with it or made by it.
enum AgentPageTab: String, CaseIterable, Identifiable {
    case board
    case artifacts

    /// Where the reader's choice is kept. One choice holds for every agent,
    /// so scrubbing the dock keeps the same view of the next agent, and it
    /// survives a relaunch.
    static let storageKey = "agentPage.tab"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .board: String(localized: .Artifacts.boardTab)
        case .artifacts: String(localized: .Artifacts.artifactsTab)
        }
    }

    /// The tabs a page shows: Artifacts only while the agent's computer may
    /// serve both of its lists, since a tab that can only say it's
    /// unavailable reads as a broken one.
    static func shown(artifactsPhase: AgentArtifactsModel.Phase) -> [AgentPageTab] {
        artifactsPhase == .unsupported ? [.board] : allCases
    }

    /// The tab drawn: the reader's choice, or Board while that choice isn't
    /// shown. The choice itself is kept for the agents that have it.
    static func drawn(chosen: AgentPageTab, shown: [AgentPageTab]) -> AgentPageTab {
        shown.contains(chosen) ? chosen : .board
    }

    /// Whether a row can be tapped: one that names a file or an artifact. The
    /// computer still has to confirm it before it opens. A code-change review
    /// can't be tapped yet: the phone has no reader for a diff, and a tap
    /// must never end at nothing.
    static func opens(_ artifact: AgentArtifact) -> Bool {
        switch artifact.opening {
        case .file, .artifact: true
        case .diffReview, nil: false
        }
    }

    /// What a row's link checks on the agent's computer before it opens. A
    /// review of a question's attachment opens as that question's
    /// attachment, so its notes show and new ones go into the same review.
    static func target(of artifact: AgentArtifact) -> ChatLinkTarget? {
        switch artifact.opening {
        case let .file(path): .file(path: path, line: nil)
        case let .artifact(id, askID?) where !askID.isEmpty: .attachment(id: id, ask: askID)
        case let .artifact(id, _): .artifact(id: id)
        case .diffReview, nil: nil
        }
    }
    static func symbol(_ kind: AgentArtifactKind) -> String {
        switch kind {
        case .markdown, .text: "doc.text"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .video: "play.rectangle"
        case .codeChange: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .other: "doc"
        }
    }
}
