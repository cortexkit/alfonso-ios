import Foundation
import SignedCore

/// Shared rules for folders on paired computers. Keep one handle, including while its page is closed.
public final class FolderRules {
    private let core: OpaquePointer
    private var ended = false
    public let firstTurn: Turn

    public init(start: Start) throws(Refusal) {
        let request = try Bridge.encode(start)
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_folders_new($0, $1, reply) }
        }
        switch result {
        case .success(let turn):
            guard let handle else { throw .unreadableReply }
            core = handle
            firstTurn = turn
        case .failure(let refusal):
            rules_folders_free(handle)
            throw refusal
        }
    }

    deinit { rules_folders_free(core) }

    public func handle(_ event: Event) throws(Refusal) -> Turn {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(event)
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_folders_handle(core, $0, $1, reply) }
        }
        switch result {
        case .success(let turn): return turn
        case .failure(let refusal):
            // An unreadable turn may already have taken work from the rules. It must not be replayed.
            if case .badRequest = refusal {} else { ended = true }
            throw refusal
        }
    }

    /// With `project`, the id of one, the page has only the folders of that project. If the computer's list doesn't say which those are,
    /// it has no row, and a note says so.
    public func page(now: Int64, project: String? = nil) throws(Refusal) -> Page? {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(Question.page(now: now, project: project))
        let (_, result): (Void, Result<PageReply, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_folders_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get().page
    }

    /// A path that the app has from somewhere else, marked as the ones on the page. Nothing can be approved by it.
    public func path(_ path: String) throws(Refusal) -> [PathStep] {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(Question.path(path: path))
        let (_, result): (Void, Result<PathReply, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_folders_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get().path
    }

    private struct PathReply: Decodable, ApprovalPayload { let path: [PathStep] }
    private struct PageReply: Decodable, ApprovalPayload { let page: Page? }
    private enum Question: Encodable { case page(now: Int64, project: String?), path(path: String) }
}

extension FolderRules {
    public typealias ReadEnd = PermissionRules.ReadEnd
    public typealias CallEnd = PermissionRules.CallEnd

    public struct Start: Encodable, Equatable, Sendable {
        public let languages: [String]
        public init(languages: [String]) { self.languages = languages }
    }

    public struct Computer: Encodable, Equatable, ApprovalPayload {
        public let key: String
        public let name: String
        public let mark: String?
        public let isStarting: Bool
        public let session: Session?

        public init(key: String, name: String, mark: String? = nil, isStarting: Bool = false, session: Session?) {
            self.key = key
            self.name = name
            self.mark = mark
            self.isStarting = isStarting
            self.session = session
        }
    }

    public struct Session: Encodable, Equatable, Sendable {
        public let number: UInt64
        public let lists: Bool
        public let approvesProjects: Bool
        public let approvesWorkspaces: Bool

        public init(number: UInt64, lists: Bool, approvesProjects: Bool, approvesWorkspaces: Bool) {
            self.number = number
            self.lists = lists
            self.approvesProjects = approvesProjects
            self.approvesWorkspaces = approvesWorkspaces
        }
    }

    public enum Event: Encodable, Equatable, ApprovalPayload {
        case computers(computers: [Computer])
        case language(languages: [String])
        case open(computer: String)
        case look, close
        case press(row: String)
        case approve(id: UInt64)
        case dismiss
        case heard(id: UInt64, end: ReadEnd)
        case ended(id: UInt64, end: CallEnd)
    }
}
