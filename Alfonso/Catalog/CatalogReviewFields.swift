import Foundation

/// The name of a skill that comes from a GitHub repository rather than from a
/// Catalog publisher: `github:<owner>/<repository>#<skill>`.
struct CatalogGitHubSkillName: Equatable, Sendable {
    /// The owner and repository as GitHub writes them, `owner/repository`.
    let repository: String
    let skill: String

    init?(_ name: String) {
        // GitHub allows single hyphens inside an owner's name and at most 39 characters.
        let owner = "[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}"
        guard name.range(of: "\\Agithub:\(owner)/[A-Za-z0-9._-]{1,100}#[A-Za-z0-9._-]+\\z", options: .regularExpression) != nil,
              let hash = name.firstIndex(of: "#"), let slash = name.firstIndex(of: "/") else { return nil }
        repository = String(name[..<hash].dropFirst("github:".count))
        skill = String(name[name.index(after: hash)...])
        let folder = name[name.index(after: slash)..<hash]
        guard folder != ".", folder != "..", CatalogReviewFields.isSkillName(skill) else { return nil }
    }
}

/// A checked object from the unnormalised review body. Age, bindings and
/// eligibility are checked separately from the shape of the message.
struct CatalogReviewFields {
    private let values: [String: Any]
    private let path: String

    init(_ raw: Any?, at path: String, allowing keys: Set<String>) throws {
        guard let values = raw as? [String: Any] else { throw CatalogReview.ShapeError.invalid(path) }
        if let key = Set(values.keys).subtracting(keys).sorted().first {
            throw CatalogReview.ShapeError.unknownMember("\(path).\(key)")
        }
        self.values = values
        self.path = path
    }

    subscript(_ key: String) -> Any? { values[key] }

    func invalid(_ key: String) -> CatalogReview.ShapeError { .invalid("\(path).\(key)") }

    func string(_ key: String, nonblank: Bool = true) throws -> String {
        guard let value = self[key] as? String, !nonblank || CatalogJSON.isNotBlank(value) else { throw invalid(key) }
        return value
    }

    func optionalString(_ key: String, nonblank: Bool = true) throws -> String? {
        guard self[key] != nil else { return nil }
        return try string(key, nonblank: nonblank)
    }

    func nullableString(_ key: String) throws -> String? {
        if self[key] is NSNull { return nil }
        return try string(key, nonblank: false)
    }

    func strings(_ key: String) throws -> [String] {
        guard let value = self[key] as? [String] else { throw invalid(key) }
        return value
    }

    func array(_ key: String) throws -> [Any] {
        guard let value = self[key] as? [Any] else { throw invalid(key) }
        return value
    }

    func bool(_ key: String) throws -> Bool {
        guard let value = CatalogJSON.bool(self[key]) else { throw invalid(key) }
        return value
    }

    func count(_ key: String) throws -> Int {
        guard let value = CatalogJSON.nonNegativeInt(self[key]) else { throw invalid(key) }
        return value
    }

    func digest(_ key: String) throws -> String { try hex(key, count: 64) }

    /// A skill from GitHub has no release number. Its version is the commit.
    func commit(_ key: String) throws -> String { try hex(key, count: 40) }

    private func hex(_ key: String, count: Int) throws -> String {
        let value = try string(key)
        guard value.utf8.count == count, value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw invalid(key) }
        return value
    }

    func packageName(_ key: String) throws -> String {
        let value = try string(key)
        guard Self.isPackageName(value) else { throw invalid(key) }
        return value
    }

    static func isPackageName(_ value: String) -> Bool {
        // A package identity is scoped. Titles and free-form parent labels
        // must never be accepted in place of its registry name.
        value.range(of: #"\A@[A-Za-z0-9._-]+/[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil
    }

    /// A package or a skill from GitHub, for the lists that can name either.
    func reviewedName(_ key: String) throws -> String {
        let value = try string(key)
        guard Self.isPackageName(value) || CatalogGitHubSkillName(value) != nil else { throw invalid(key) }
        return value
    }

    /// The version must have the form that belongs to the name: a commit never
    /// stands for a published package, nor a release number for a GitHub skill.
    func version(_ key: String, of name: String) throws -> String {
        try CatalogGitHubSkillName(name) == nil ? version(key) : commit(key)
    }

    /// The same rule for a folder inside a plugin and for one in a GitHub repository.
    /// The ustar archive format limits the path prefix (skills/<name>) to 155 bytes.
    static func isSkillName(_ name: String) -> Bool {
        name != "." && name != ".." && "skills/\(name)".utf8.count <= 155
            && name.range(of: #"\A[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil
    }

    func version(_ key: String) throws -> String {
        let value = try string(key)
        guard Self.isPackageVersion(value) else { throw invalid(key) }
        return value
    }

    static func isPackageVersion(_ version: String) -> Bool {
        let parts = version.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let core = parts.first else { return false }
        let numbers = core.split(separator: ".", omittingEmptySubsequences: false)
        func isDecimal(_ value: Substring) -> Bool {
            !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
        }
        func hasLeadingZero(_ value: Substring) -> Bool { value.first == "0" && value.utf8.count > 1 }
        guard numbers.count == 3, numbers.allSatisfy({
            isDecimal($0) && !hasLeadingZero($0) && (UInt64($0).map { $0 <= 9_007_199_254_740_991 } ?? false)
        }) else { return false }
        return parts.count == 1 || parts[1].split(separator: ".", omittingEmptySubsequences: false).allSatisfy { id in
            !id.isEmpty && id.utf8.allSatisfy { $0 == 45 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
                && !(isDecimal(id) && hasLeadingZero(id))
        }
    }
}
