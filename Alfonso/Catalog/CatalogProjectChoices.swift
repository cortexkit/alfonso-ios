struct CatalogProjectChoices: Sendable {
    enum Checked: Sendable {
        case followsDefault
        case explicit(Explicit)
    }

    struct Explicit: Sendable {
        let name: String
        let version: String?
        let installed: CatalogInstalledVersion?

        var displayTitle: String { installed?.displayTitle ?? name }
        var isCertified: Bool { installed?.isCertified == true }
    }

    let checked: Checked?
    let selectable: [CatalogInstalledVersion]

    /// The caller supplies reads bound to this project's current computer and client.
    init(current: ConfigurationWire.ProjectPack?, domain: String?, kinds: [CatalogComputerWire.ProjectKinds.Kind],
         sameComputerInstalled: CatalogInstalledSnapshot?) {
        let answer = sameComputerInstalled?.freshness == .current ? sameComputerInstalled?.answer : nil
        let followsDefault = current?.state == "unset" && current?.pack == nil
        let explicit = current?.state == "unset" ? nil : Self.explicit(current?.pack, in: answer)
        if followsDefault { checked = .followsDefault }
        else { checked = explicit.map(Checked.explicit) }

        guard followsDefault || (current?.state == "set" && explicit?.version != nil),
              let domain, CatalogJSON.isNotBlank(domain), let answer, answer.isComplete else {
            selectable = []
            return
        }

        let matchingKinds = kinds.filter { $0.domain.utf8.elementsEqual(domain.utf8) }
        let defaultPackage = matchingKinds.count == 1 ? matchingKinds[0].defaultPackName.map(Self.package) : nil
        let currentPackage = explicit.map { Self.package($0.name) }
        let packages = Dictionary(grouping: answer.versions, by: \.id.package)
        selectable = packages.compactMap { (package, versions) in
            // The assignment is by package name, not a way to switch its pinned version.
            guard package.kind == "memory-profile", package != currentPackage,
                  versions.allSatisfy({ $0.pinned != nil }) else { return nil }
            let pins = versions.filter { $0.pinned == true }
            guard pins.count == 1, let row = pins.first, let profile = row.memoryProfile,
                  profile.role == "project", !profile.hasMalformedServes else { return nil }
            let servesDomain = profile.serves?.contains { $0.utf8.elementsEqual(domain.utf8) } == true
            return servesDomain || package == defaultPackage ? row : nil
        }.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
    }

    private static func explicit(_ pack: ConfigurationWire.MemoryPack?, in answer: CatalogInstalledAnswer?) -> Explicit? {
        guard let pack, CatalogJSON.isNotBlank(pack.name) else { return nil }
        let version = CatalogJSON.requiredString(pack.version)
        let installed = version.flatMap { version in
            let id = CatalogInstalledVersion.ID(package: package(pack.name), version: version)
            return answer?.versions.first { $0.id == id }
        }
        return Explicit(name: pack.name, version: version, installed: installed)
    }

    private static func package(_ name: String) -> CatalogInstalledVersion.PackageID {
        .init(kind: "memory-profile", name: name)
    }
}
