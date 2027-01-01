import Foundation
import SignedCore

/// The lists in which a person picks where a new Fonso works: which rows stand there, in which order, what a search finds and what they say.
/// All Alfonso apps share them (the crate `new-fonso` of github.com/cortexkit/alfonso-rules).
public enum NewFonsoPlaces {
    public enum Problem: String, Encodable, Sendable {
        case projectTaken = "project_taken"
        case workspaceTaken = "workspace_taken"
        case noProjectTaken = "no_project_taken"
        case tooLong = "too_long"
        case workspaceGone = "workspace_gone"
        case characters
        case maybeMade = "maybe_made"
        case notMade = "not_made"
        case madeNotHired = "made_not_hired"
    }

    public static func making(withWorkspace: Bool, languages: [String]) -> SharedSentence? {
        words(.making(withWorkspace), languages: languages)
    }

    /// Below the rows while "No project" is chosen: the computer makes one for the Fonso all the same.
    public static func ownProject(_ name: String, languages: [String]) -> SharedSentence? {
        words(.ownProject(name), languages: languages)
    }

    public static func says(_ problem: Problem, name: String, languages: [String]) -> SharedSentence? {
        words(.problem(problem, name), languages: languages)
    }

    public static func newProjectName(_ name: String, languages: [String]) -> SharedSentence? {
        words(.newProject(name), languages: languages)
    }

    public static func newWorkspaceName(_ name: String, languages: [String]) -> SharedSentence? {
        words(.newWorkspace(name), languages: languages)
    }

    private enum Words: Encodable {
        case making(Bool)
        case ownProject(String)
        case problem(Problem, String)
        case newProject(String)
        case newWorkspace(String)

        private struct Making: Encodable { let withWorkspace: Bool }
        private struct Trouble: Encodable { let problem: Problem; let name: String }
        private struct Named: Encodable { let name: String }

        func encode(to encoder: any Encoder) throws {
            switch self {
            case .making(let both): try SendingTag.write("making", Making(withWorkspace: both), to: encoder)
            case .ownProject(let name): try SendingTag.write("own_project", Named(name: name), to: encoder)
            case .problem(let problem, let name): try SendingTag.write("problem", Trouble(problem: problem, name: name), to: encoder)
            case .newProject(let name): try SendingTag.write("new_project", Named(name: name), to: encoder)
            case .newWorkspace(let name): try SendingTag.write("new_workspace", Named(name: name), to: encoder)
            }
        }
    }

    private struct WordsRequest: Encodable { let languages: [String]; let words: Words }

    private static func words(_ words: Words, languages: [String]) -> SharedSentence? {
        guard let request = try? Bridge.encode(WordsRequest(languages: languages, words: words)) else { return nil }
        let (_, answer): (Void, Result<SharedSentence, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_new_fonso_words($0, $1, reply) }
        }
        return try? answer.get()
    }

    public struct Request: Encodable, Equatable, Sendable {
        let languages: [String]
        let workspaces: [Workspace]?
        let projects: [Project]?
        let workspaceHead: Bool
        let canMakeProject: Bool
        let canMakeWorkspace: Bool
        let step: Step
        let typed: String

        /// The lists are nil while they're still read. `workspaceHead` is whether the chosen workspace can get a head now. Without
        /// `canMakeProject` a Fonso can't go without a project either, because the app then makes one for it.
        public init(languages: [String], workspaces: [Workspace]?, projects: [Project]?, workspaceHead: Bool, canMakeProject: Bool,
                    canMakeWorkspace: Bool, step: Step, typed: String) {
            (self.languages, self.workspaces, self.projects, self.workspaceHead) = (languages, workspaces, projects, workspaceHead)
            (self.canMakeProject, self.canMakeWorkspace, self.step, self.typed) = (canMakeProject, canMakeWorkspace, step, typed)
        }
    }

    public struct Workspace: Encodable, Equatable, Sendable {
        let id: String?
        let name: String
        let projects: Int
        let knownBy: [String]

        /// `id` is nil for the projects that belong to none. `knownBy` are the names of its Fonsos, or those of its projects if it has none. They
        /// stand in the list only where two workspaces have the same name.
        public init(id: String?, name: String, projects: Int, knownBy: [String] = []) {
            (self.id, self.name, self.projects, self.knownBy) = (id, name, projects, knownBy)
        }
    }

    public struct Project: Encodable, Equatable, Sendable {
        public enum Head: Encodable, Equatable, Sendable {
            case unknown, nobody
            case by(String)

            public func encode(to encoder: any Encoder) throws {
                switch self {
                case .unknown: var box = encoder.singleValueContainer(); try box.encode("unknown")
                case .nobody: var box = encoder.singleValueContainer(); try box.encode("nobody")
                case .by(let name): try SendingTag.write("by", name, to: encoder)
                }
            }
        }

        let id: String
        let name: String
        let workspace: String?
        let head: Head

        public init(id: String, name: String, workspace: String?, head: Head) {
            (self.id, self.name, self.workspace, self.head) = (id, name, workspace, head)
        }
    }

    /// A project or a workspace, each beside the workspace that the form has now.
    public enum Step: Encodable, Equatable, Sendable {
        case project(chosen: Space?)
        case workspace(chosen: Space?)

        private struct Chosen: Encodable { let chosen: Space? }

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .project(let space): try SendingTag.write("any_project", Chosen(chosen: space), to: encoder)
            case .workspace(let space): try SendingTag.write("any_workspace", Chosen(chosen: space), to: encoder)
            }
        }
    }

    public enum Space: Codable, Equatable, Sendable {
        case listed(id: String, name: String)
        /// None: where the projects are that belong to no workspace.
        case unassigned
        /// One that is made together with the Fonso.
        case new(name: String)

        private struct Named: Codable { var id: String?; let name: String }

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .listed(let id, let name): try SendingTag.write("listed", Named(id: id, name: name), to: encoder)
            case .unassigned: var box = encoder.singleValueContainer(); try box.encode("unassigned")
            case .new(let name): try SendingTag.write("new", Named(name: name), to: encoder)
            }
        }

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.word {
            case "listed": let place = try tag.contents(); self = try .listed(id: place.field("id"), name: place.field("name"))
            case "new": self = try .new(name: tag.contents().field("name"))
            default: self = .unassigned
            }
        }
    }

    public enum Pick: Decodable, Equatable, Sendable {
        case space(Space)
        /// The person types the name of a new one, which then has a row of its own.
        case nameWorkspace, nameProject
        case newProject(name: String)
        case project(id: String)
        case noProject(Space)
        case workspaceHead
        /// Something that this app has no page for.
        case other

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.word {
            case "space": self = try .space(tag.contents().field("space"))
            case "name_workspace": self = .nameWorkspace
            case "name_project": self = .nameProject
            case "new_project": self = try .newProject(name: tag.contents().field("name"))
            case "project": self = try .project(id: tag.contents().field("id"))
            case "no_project": self = try .noProject(tag.contents().field("space"))
            case "workspace_head": self = .workspaceHead
            default: self = .other
            }
        }
    }

    public struct Row: Decodable, Equatable, Sendable {
        public enum Lead: String, Decodable, Sendable { case workspace, project, new }
        public let title: SharedSentence
        public let detail: SharedSentence?
        public let lead: Lead
        public let pick: Pick
    }

    public struct Section: Decodable, Equatable, Sendable {
        public enum Kind: String, Decodable, Sendable {
            case listed, new
            case workspaceHead = "workspace_head"
            case anotherComputer = "another_computer"
        }
        public let kind: Kind
        public let title: SharedSentence?
        public let rows: [Row]
    }

    public struct List: Decodable, Equatable, Sendable {
        /// In the empty search field.
        public let search: SharedSentence
        /// That the list is still read.
        public let line: SharedSentence?
        public let sections: [Section]
    }

    public static func list(_ request: Request) -> List? {
        guard let request = try? Bridge.encode(request) else { return nil }
        let (_, answer): (Void, Result<List, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_new_fonso_rows($0, $1, reply) }
        }
        return try? answer.get()
    }
}
