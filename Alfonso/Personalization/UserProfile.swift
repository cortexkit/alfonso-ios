import Foundation

enum ProfileField: String, CaseIterable, Decodable, Sendable {
    case name
    case addressAs = "address_as"
    case pronouns
    case computerSavviness = "computer_savviness"
    case verbosity
    case timeZone = "time_zone"
    case expertise

    var textLimit: Int? {
        switch self {
        case .name, .addressAs: 64
        case .pronouns: 32
        case .expertise: 300
        default: nil
        }
    }
}

struct ProfileScope: Hashable, Decodable, Sendable {
    enum Kind: String, Decodable, Sendable { case workspace, project }

    let kind: Kind
    let id: String
    var name: String? = nil

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.kind == rhs.kind && lhs.id == rhs.id }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(id)
    }
}

struct ProfileExpertise: Decodable, Equatable, Sendable {
    let scope: ProfileScope
    let text: String
}

enum ProfileValue: Equatable, Sendable {
    case text(String)
    case number(Int)

    var wireValue: any Sendable {
        switch self {
        case let .text(text): text
        case let .number(number): number
        }
    }
}

struct ProfileEdit: Equatable, Sendable {
    let field: ProfileField
    var scope: ProfileScope? = nil

    func params(value: ProfileValue?, requestKey: String) -> [String: any Sendable] {
        var params: [String: any Sendable] = [
            "field": field.rawValue, "value": value?.wireValue ?? NSNull(), "request_key": requestKey,
        ]
        if let scope { params["scope"] = ["kind": scope.kind.rawValue, "id": scope.id] }
        return params
    }

    func textValue(_ text: String) -> ProfileValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The computer validates nonblank text before trimming it. Preserve
        // line breaks there rather than turning a pasted newline into a clear.
        if text.rangeOfCharacter(from: .newlines) != nil { return .text(text) }
        return trimmed.isEmpty ? nil : .text(text)
    }
}

struct UserProfile: Equatable, Sendable {
    struct Fields: Decodable, Equatable, Sendable {
        var name: String?
        var addressAs: String?
        var pronouns: String?
        var computerSavviness: Int?
        var verbosity: String?
        var timeZone: String?
    }

    struct EffectiveExpertise: Decodable, Equatable, Sendable {
        let from: ProfileScope
        let text: String
    }

    let token: String
    let user: Fields
    let expertise: [ProfileExpertise]
    let effectiveExpertise: EffectiveExpertise?

    func value(for edit: ProfileEdit) -> ProfileValue? {
        let text: String?
        switch edit.field {
        case .name: text = user.name
        case .addressAs: text = user.addressAs
        case .pronouns: text = user.pronouns
        case .computerSavviness: return user.computerSavviness.map(ProfileValue.number)
        case .verbosity: text = user.verbosity
        case .timeZone: text = user.timeZone
        case .expertise: text = expertise.first { $0.scope == edit.scope }?.text
        }
        return text.map(ProfileValue.text)
    }

    /// Whether this profile holds the value an edit sent. The computer trims
    /// text before it saves it.
    func holds(_ value: ProfileValue?, for edit: ProfileEdit) -> Bool {
        guard case let .text(sent) = value, case let .text(held) = self.value(for: edit) else {
            return self.value(for: edit) == value
        }
        return held == sent.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum UserProfileReply: Equatable, Sendable {
    case snapshot(UserProfile)
    case unchanged(token: String)

    private struct Result: Decodable {
        let token: String
        let unchanged: Bool
        let user: UserProfile.Fields?
        let expertise: [ProfileExpertise]?
        let effectiveExpertise: UserProfile.EffectiveExpertise?
    }

    static func decode(_ data: Data) throws -> Self {
        let result = try JSONDecoder().decode(Result.self, from: data)
        if result.unchanged { return .unchanged(token: result.token) }
        guard let user = result.user, let expertise = result.expertise else { throw IncompleteReply() }
        return .snapshot(UserProfile(token: result.token, user: user, expertise: expertise,
                                     effectiveExpertise: result.effectiveExpertise))
    }

    func profile(keeping cached: UserProfile?) throws -> UserProfile {
        switch self {
        case let .snapshot(profile): return profile
        case let .unchanged(token):
            guard let cached, cached.token == token else { throw IncompleteReply() }
            return cached
        }
    }

    private struct IncompleteReply: Error {}
}

enum ProfileRefusal: Equatable, Sendable {
    case tooLong(Int)
    case lineBreak
    case unknownTimeZone
    case unknownScope
    case notSaved
    /// The reply was lost, and reading the profile back didn't show the change.
    case unconfirmed

    init(code: String?, edit: ProfileEdit, value: ProfileValue?) {
        switch code {
        case "unknown_scope": self = .unknownScope
        case "invalid_value":
            if edit.field == .timeZone { self = .unknownTimeZone }
            else if case let .text(text) = value, text.rangeOfCharacter(from: .newlines) != nil { self = .lineBreak }
            else if case let .text(text) = value, let limit = edit.field.textLimit,
                    text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > limit {
                self = .tooLong(limit)
            } else { self = .notSaved }
        default: self = .notSaved
        }
    }

    var line: String {
        switch self {
        case let .tooLong(limit): "Use at most \(limit) characters."
        case .lineBreak: "Use one line."
        case .unknownTimeZone: "Choose a known time zone."
        case .unknownScope: "This workspace or project is no longer available."
        case .notSaved: "This change couldn’t be saved."
        case .unconfirmed: "This change couldn’t be confirmed."
        }
    }
}

struct ProfileInventory: Decodable, Sendable {
    struct Workspace: Decodable, Sendable {
        let workspaceId: String
        let name: String?
    }

    struct Project: Decodable, Sendable {
        let projectId: String
        let name: String?
        let implicit: Bool
    }

    let workspaces: [Workspace]
    let projects: [Project]

    var scopes: [ProfileScope] {
        workspaces.map { ProfileScope(kind: .workspace, id: $0.workspaceId, name: $0.name) }
        + projects.filter { !$0.implicit }.map { ProfileScope(kind: .project, id: $0.projectId, name: $0.name) }
    }
}
