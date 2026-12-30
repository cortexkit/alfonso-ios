import CoreFoundation
import Foundation

/// One public Catalog row. The original JSON is retained only for repeat
/// detection: replacing a changed row must not preserve metadata from its
/// earlier version, including fields this reader does not understand.
struct CatalogPublicPackage: Equatable, Sendable {
    struct Memory: Equatable, Sendable {
        let role: String?
        let serves: [String]?
        let defaultFor: [String]?
    }

    struct Ability: Equatable, Sendable {
        let reads: Int?
        let acts: Int?
        let platforms: [String]?
        let namespace: String?
    }

    struct Plugin: Equatable, Sendable {
        let reads: Int?
        let writes: Int?
        let toolsFromServer: Bool
    }

    let kind: String
    let name: String
    let latestVersion: String
    let title: String?
    let logoHash: CatalogLogoHash?
    let summary: String?
    let firstParty: Bool?
    let publishedAt: String?
    let memory: Memory?
    let ability: Ability?
    let plugin: Plugin?
    /// The service's word for what the package is for. The package's signature doesn't cover it.
    let category: String?
    fileprivate let canonicalJSON: Data

    var displayTitle: String { CatalogPackageLabel.title(title, for: name) }
}

enum CatalogPackageLabel {
    /// Titles can repeat across publishers. The scope distinguishes labels;
    /// only the registry's first-party flag can support a verification mark.
    static func title(_ title: String?, for name: String) -> String {
        if let skill = CatalogGitHubSkillName(name) { return "\(title ?? skill.skill) · \(skill.repository)" }
        guard let title, title != name, name.hasPrefix("@"), let slash = name.firstIndex(of: "/") else { return name }
        let scope = name[..<slash]
        return scope == "@cortexkit" ? title : "\(title) · \(scope)"
    }

    /// The name for a line that says nothing else about the package. A skill
    /// from GitHub keeps its repository, because another one can use its name.
    static func reviewed(_ name: String) -> String {
        CatalogGitHubSkillName(name).map { "\($0.repository)#\($0.skill)" } ?? name
    }

    /// Forty digits of a commit say no more to a reader than the first seven.
    /// A skill's details show them all.
    static func reviewed(version: String, of name: String) -> String {
        CatalogGitHubSkillName(name) == nil ? version : String(version.prefix(7))
    }
}

struct CatalogBrowsePage: Equatable, Sendable {
    let packages: [CatalogPublicPackage]
    let cursor: String?
    let droppedRow: Bool
}

enum CatalogBrowseDecodeError: Error, Equatable {
    case invalidEnvelope
}

enum CatalogBrowseDecoder {
    static let pageLimit = 50

    static func decode(_ data: Data) throws -> CatalogBrowsePage {
        guard let envelope = try? JSONSerialization.jsonObject(with: data),
              let object = envelope as? [String: Any],
              object["schema"] as? String == "ck-catalog-browse/v1",
              let rows = object["packages"] as? [Any],
              rows.count <= pageLimit
        else { throw CatalogBrowseDecodeError.invalidEnvelope }

        let cursor: String?
        if let rawCursor = object["cursor"], !(rawCursor is NSNull) {
            guard let value = rawCursor as? String, CatalogJSON.isNotBlank(value)
            else { throw CatalogBrowseDecodeError.invalidEnvelope }
            cursor = value
        } else {
            cursor = nil
        }

        var packages: [CatalogPublicPackage] = []
        var droppedRow = false
        for row in rows {
            guard let object = row as? [String: Any],
                  let kind = CatalogJSON.requiredString(object["kind"]),
                  let name = CatalogJSON.requiredString(object["name"]),
                  let latestVersion = CatalogJSON.requiredString(object["latest_version"]),
                  let canonicalJSON = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            else {
                droppedRow = true
                continue
            }

            packages.append(CatalogPublicPackage(
                kind: kind,
                name: name,
                latestVersion: latestVersion,
                title: CatalogJSON.title(object["title"]),
                logoHash: logoHash(object["icon"]),
                summary: object["summary"] as? String,
                firstParty: CatalogJSON.bool(object["first_party"]),
                publishedAt: object["published_at"] as? String,
                memory: memory(object["memory"]),
                ability: ability(object["ability"]),
                plugin: plugin(object["plugin"]),
                category: object["category"] as? String,
                canonicalJSON: canonicalJSON))
        }
        return CatalogBrowsePage(packages: packages, cursor: cursor, droppedRow: droppedRow)
    }

    private static func logoHash(_ value: Any?) -> CatalogLogoHash? {
        guard let object = value as? [String: Any], let hash = object["sha256"] as? String,
              object["url"] is String else { return nil }
        // The wire URL is not a request destination; only the hash identifies the logo.
        return CatalogLogoHash(hash)
    }

    private static func memory(_ value: Any?) -> CatalogPublicPackage.Memory? {
        guard let object = value as? [String: Any] else { return nil }
        let memory = CatalogPublicPackage.Memory(
            role: object["role"] as? String,
            serves: CatalogJSON.strings(object["serves"]),
            defaultFor: CatalogJSON.strings(object["default_for"]))
        return memory.role == nil && memory.serves == nil && memory.defaultFor == nil ? nil : memory
    }

    private static func ability(_ value: Any?) -> CatalogPublicPackage.Ability? {
        guard let object = value as? [String: Any] else { return nil }
        let ability = CatalogPublicPackage.Ability(
            reads: CatalogJSON.nonNegativeInt(object["reads"]),
            acts: CatalogJSON.nonNegativeInt(object["acts"]),
            platforms: CatalogJSON.strings(object["platforms"]),
            namespace: object["namespace"] as? String)
        return ability.reads == nil && ability.acts == nil && ability.platforms == nil
            && ability.namespace == nil ? nil : ability
    }

    private static func plugin(_ value: Any?) -> CatalogPublicPackage.Plugin? {
        guard let object = value as? [String: Any] else { return nil }
        let plugin = CatalogPublicPackage.Plugin(
            reads: CatalogJSON.nonNegativeInt(object["reads"]),
            writes: CatalogJSON.nonNegativeInt(object["writes"]),
            toolsFromServer: object["tools"] as? String == "from_server")
        return plugin.reads == nil && plugin.writes == nil && !plugin.toolsFromServer ? nil : plugin
    }
}

/// Strict conversions for optional wire fields. A field of the wrong shape is
/// absent rather than a reason to reject otherwise usable rows.
enum CatalogJSON {
    static func title(_ raw: Any?) -> String? {
        guard let title = raw as? String, (1...64).contains(title.utf8.count),
              title.unicodeScalars.first?.properties.isWhitespace == false,
              title.unicodeScalars.last?.properties.isWhitespace == false,
              !title.unicodeScalars.contains(where: { scalar in
                  scalar.properties.generalCategory == .control || scalar.properties.isBidiControl
                      || scalar.value == 0x2028 || scalar.value == 0x2029
              }) else { return nil }
        return title
    }

    static func isNotBlank(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func requiredString(_ value: Any?) -> String? {
        guard let value = value as? String, isNotBlank(value) else { return nil }
        return value
    }

    static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    static func nonNegativeInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        guard let count = Int(exactly: number), count >= 0 else { return nil }
        return count
    }

    static func strings(_ value: Any?) -> [String]? {
        guard let values = value as? [Any] else { return nil }
        var result: [String] = []
        for value in values {
            guard let value = value as? String else { return nil }
            result.append(value)
        }
        return result
    }
}
