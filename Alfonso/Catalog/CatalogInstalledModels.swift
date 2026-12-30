import Foundation
import SubcChatAskSupport

/// What one computer says is installed there, as far as the choice of a project's memory needs it. The Catalog itself follows the shared rules.
struct CatalogInstalledVersion: Equatable, Sendable, Identifiable {
    struct PackageID: Hashable, Sendable {
        let kind: String
        let name: String

        // Swift String equality folds canonically equivalent spellings; comparing UTF-8 bytes keeps them distinct.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.kind.utf8.elementsEqual(rhs.kind.utf8) && lhs.name.utf8.elementsEqual(rhs.name.utf8)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(Data(kind.utf8))
            hasher.combine(Data(name.utf8))
        }
    }

    struct ID: Hashable, Sendable {
        let package: PackageID
        let version: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.package == rhs.package && lhs.version.utf8.elementsEqual(rhs.version.utf8)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(package)
            hasher.combine(Data(version.utf8))
        }
    }

    /// Only the computer can describe the exact version it holds. A missing
    /// profile cannot be filled in from a newer release on the public list.
    struct MemoryProfile: Equatable, Sendable {
        let role: String
        let serves: [String]?
        // An omitted list is unknown; an invalid list also makes the profile unusable for a new choice.
        let hasMalformedServes: Bool

        init?(_ value: Any?) {
            guard let object = value as? [String: Any],
                  let role = CatalogJSON.requiredString(object["role"]) else { return nil }
            self.role = role
            serves = CatalogJSON.strings(object["serves"])
            hasMalformedServes = object["serves"] != nil && serves?.allSatisfy(CatalogJSON.isNotBlank) != true
        }
    }

    let id: ID
    /// This version's own title, never the latest public release's title.
    let title: String?
    let pinned: Bool?
    let publisherScope: String?
    let isCertified: Bool
    let memoryProfile: MemoryProfile?

    var name: String { id.package.name }
    var version: String { id.version }
    var displayTitle: String { CatalogPackageLabel.title(title, for: name) }
}

struct CatalogInstalledAnswer: Equatable, Sendable {
    let versions: [CatalogInstalledVersion]
    private let incompletePackages: Set<CatalogInstalledVersion.PackageID>
    private let hasUnidentifiedRows: Bool

    var isComplete: Bool { !hasUnidentifiedRows && incompletePackages.isEmpty }

    static func decode(_ data: Data) throws -> Self {
        // The answer comes with the keys as the computer names them.
        guard let object = JSONKeyNormalizer.camelize(try JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let packages = object["packages"] as? [Any]
        else { throw CatalogComputerWire.ReadError.invalidInstalledReply }

        var seen: Set<CatalogInstalledVersion.ID> = []
        var duplicates: Set<CatalogInstalledVersion.ID> = []
        var versions: [CatalogInstalledVersion] = []
        var incomplete: Set<CatalogInstalledVersion.PackageID> = []
        var hasUnidentifiedRows = false
        for raw in packages {
            guard let row = raw as? [String: Any],
                  let kind = CatalogJSON.requiredString(row["kind"]),
                  let name = CatalogJSON.requiredString(row["name"])
            else {
                hasUnidentifiedRows = true
                continue
            }
            let package = CatalogInstalledVersion.PackageID(kind: kind, name: name)
            guard let version = CatalogJSON.requiredString(row["version"]) else {
                incomplete.insert(package)
                continue
            }
            let id = CatalogInstalledVersion.ID(package: package, version: version)
            guard seen.insert(id).inserted else {
                duplicates.insert(id)
                incomplete.insert(package)
                continue
            }
            let publisher = row["publisher"] as? [String: Any]
            versions.append(.init(
                id: id, title: CatalogJSON.title(row["title"]),
                pinned: CatalogJSON.bool(row["pinned"]),
                publisherScope: CatalogJSON.requiredString(publisher?["scope"]),
                isCertified: CatalogJSON.bool(publisher?["firstParty"]) == true,
                memoryProfile: kind == "memory-profile" ? .init(row["memoryProfile"]) : nil))
        }
        // Conflicting records for the same exact version cannot establish a pin or seal.
        versions.removeAll { duplicates.contains($0.id) }
        return Self(versions: versions, incompletePackages: incomplete, hasUnidentifiedRows: hasUnidentifiedRows)
    }
}
