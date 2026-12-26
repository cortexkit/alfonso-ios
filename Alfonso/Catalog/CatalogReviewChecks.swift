import Foundation

extension CatalogReview {
    struct IncompleteCheck: Equatable, Sendable {
        let package: PackageVersion
        let moduleID: String?
        let code: String

        init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "incomplete", allowing: ["package", "version", "module_id", "code"])
            package = try PackageVersion(reviewed: fields)
            moduleID = try fields.optionalString("module_id")
            code = try fields.string("code")
        }
    }

    struct PickSection: Equatable, Sendable {
        enum Kind: String, Sendable { case ability, destination, alfonso }

        struct Option: Equatable, Sendable {
            let id: String
            let label: String

            fileprivate init(_ raw: Any) throws {
                let fields = try CatalogReviewFields(raw, at: "picks.options", allowing: ["id", "label"])
                id = try fields.string("id")
                label = try fields.string("label")
            }
        }

        let key: String
        let label: String
        let note: String?
        let packages: [PackageVersion]
        let kind: Kind
        let providerModule: String?
        let min: Int
        let max: Int
        let options: [Option]
        /// Whether ticks here can allow something for good. What exactly is only in `CatalogReview.promises`.
        let promisesGrants: Bool
        /// The options ticked when the review opens. The person can change every one.
        let preselected: [String]

        fileprivate init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "picks.sections", allowing: [
                "key", "label", "note", "package", "version", "packages", "kind", "provider_module", "min", "max", "options", "preselected",
                "grant",
            ])
            key = try fields.string("key")
            label = try fields.string("label")
            note = try fields.optionalString("note")
            if fields["packages"] != nil {
                guard fields["package"] == nil, fields["version"] == nil else { throw fields.invalid("packages") }
                let rows = try fields.array("packages")
                guard (2...16).contains(rows.count) else { throw fields.invalid("packages") }
                packages = try rows.map {
                    try PackageVersion(CatalogReviewFields($0, at: "picks.sections.packages", allowing: ["package", "version"]))
                }
                // Strict ordering also refuses a repeated name, even with a different version.
                guard zip(packages, packages.dropFirst()).allSatisfy({ $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) })
                else { throw fields.invalid("packages") }
            } else {
                packages = [try PackageVersion(fields)]
            }
            guard let kind = Kind(rawValue: try fields.string("kind")) else { throw fields.invalid("kind") }
            self.kind = kind
            providerModule = try fields.optionalString("provider_module")
            switch (kind, providerModule) {
            case (.ability, "cerebellum"), (.destination, nil), (.alfonso, nil): break
            default: throw fields.invalid("provider_module")
            }
            min = try fields.count("min")
            max = try fields.count("max")
            options = try fields.array("options").map(Option.init)
            promisesGrants = fields["grant"] != nil
            // Only a Fonso can get something by a tick.
            guard !promisesGrants || kind == .alfonso else { throw fields.invalid("grant") }
            guard min <= max, max <= options.count else { throw fields.invalid("max") }
            guard Set(options.map(\.id)).count == options.count else { throw fields.invalid("options") }
            if fields["preselected"] == nil {
                preselected = []
            } else {
                // A tick may give access, so a list that isn't exactly these options refuses the review.
                guard let ids = fields["preselected"] as? [String], ids.count <= max, Set(ids).count == ids.count,
                      Set(ids).isSubset(of: options.map(\.id)) else { throw fields.invalid("preselected") }
                preselected = ids
            }
            if kind == .alfonso {
                // Service Connections supplies distinct display names. Choosing
                // nobody installs the plugin without granting anyone access.
                let validKey = key.range(of: #"\Aalfonsos(?:-(?:[2-9]|[1-9][0-9]+))?\z"#, options: .regularExpression) != nil
                guard validKey, min == 0, max == options.count, !options.isEmpty,
                      Set(options.map(\.label)).count == options.count else { throw fields.invalid("options") }
            }
        }
    }

    static func decodePicks(_ raw: Any?, packages: [String: Package]) throws -> [PickSection] {
        guard let raw else { return [] }
        let fields = try CatalogReviewFields(raw, at: "picks", allowing: ["sections"])
        let picks = try fields.array("sections").map(PickSection.init)
        var keys: Set<String> = []
        for pick in picks {
            guard keys.insert(pick.key).inserted else { throw fields.invalid("sections") }
            for package in pick.packages {
                guard let owner = packages[package.name], owner.package == package,
                      owner.status == .added || owner.status == .updated,
                      owner.kind == (pick.kind == .alfonso ? .plugin : .flow)
                else { throw fields.invalid("sections") }
            }
        }
        return picks
    }

    func picks(for package: PackageVersion) -> [PickSection] {
        picks.filter { $0.packages.contains(package) }
    }

    /// What is ticked before the person touches anything.
    var openingSelections: [String: [String]] {
        Dictionary(uniqueKeysWithValues: picks.filter { !$0.preselected.isEmpty }.map { ($0.key, $0.preselected) })
    }

    func checkedSelections(_ selections: [String: [String]]) throws -> [String: [String]] {
        guard Set(selections.keys).isSubset(of: Set(picks.map(\.key))) else { throw ShapeError.invalidSelections }
        var checked: [String: [String]] = [:]
        for pick in picks {
            let votes = selections[pick.key] ?? []
            let ids = Set(votes)
            guard (pick.min...pick.max).contains(votes.count), votes.count == ids.count,
                  ids.isSubset(of: Set(pick.options.map(\.id))) else { throw ShapeError.invalidSelections }
            // Every offered section needs an answer. An empty list means
            // the person chose nobody, not that the section was absent.
            checked[pick.key] = votes
        }
        return checked
    }

    struct Usage: Equatable, Sendable {
        struct Entry: Equatable, Hashable, Sendable {
            struct User: Equatable, Hashable, Sendable {
                let kind: String
                let id: String
            }

            let package: String
            let owner: String
            let user: User
            let detach: String

            fileprivate init(_ raw: Any) throws {
                let fields = try CatalogReviewFields(raw, at: "used_by", allowing: ["package", "owner", "user", "detach"])
                package = try fields.reviewedName("package")
                owner = try fields.string("owner")
                detach = try fields.string("detach")
                let userFields = try CatalogReviewFields(fields["user"], at: "used_by.user", allowing: ["kind", "id"])
                let kind = try userFields.string("kind")
                guard kind == "agent" else { throw userFields.invalid("kind") }
                user = try User(kind: kind, id: userFields.string("id"))
            }
        }

        let entries: [Entry]
        let total: Int
        var isPartial: Bool { entries.count < total }

        /// Both prepare and compare report the same usage objects. The caller
        /// supplies the eligible consumers from the bound review, not the reply.
        static func decode(_ fields: CatalogReviewFields, truncated: Bool, owners: [String: String]) throws -> Self? {
            guard fields["used_by"] != nil || fields["used_by_total"] != nil else { return nil }
            let entries = try fields.array("used_by").map(Entry.init)
            let total = try fields.count("used_by_total")
            guard total >= entries.count, truncated || total == entries.count else { throw fields.invalid("used_by_total") }
            guard Set(entries).count == entries.count, entries.allSatisfy({ owners[$0.package] == $0.owner })
            else { throw fields.invalid("used_by") }
            return Self(entries: entries, total: total)
        }
    }

    struct Update: Equatable, Sendable {
        struct Row: Equatable, Sendable {
            struct Archive: Equatable, Sendable {
                let version: String
                let sha256: String

                /// A skill from GitHub has no archive in the Catalog. The computer
                /// sends the checksum of its files instead.
                fileprivate init(_ raw: Any?, side: String, package: String) throws {
                    let digest = CatalogGitHubSkillName(package) == nil ? "archive_sha256" : "content_sha256"
                    let fields = try CatalogReviewFields(raw, at: "update.rows.\(side)", allowing: ["version", digest])
                    version = try fields.version("version", of: package)
                    sha256 = try fields.digest(digest)
                }
            }

            let package: String
            let from: Archive
            let to: Archive

            fileprivate init(_ raw: Any) throws {
                let fields = try CatalogReviewFields(raw, at: "update.rows", allowing: ["package", "from", "to"])
                package = try fields.reviewedName("package")
                from = try Archive(fields["from"], side: "from", package: package)
                to = try Archive(fields["to"], side: "to", package: package)
            }
        }

        let package: String
        let rows: [Row]
        let truncated: Bool
        let usage: Usage?
    }

    static func decodeUpdate(_ raw: Any?, subject: Package, packages: [String: Package]) throws -> Update? {
        let updated = packages.filter { $0.value.status == .updated }
        guard let raw else {
            guard updated.isEmpty else { throw ShapeError.invalid("update.rows") }
            return nil
        }
        let fields = try CatalogReviewFields(raw, at: "update", allowing: ["package", "rows", "truncated", "used_by", "used_by_total"])
        let package = try fields.reviewedName("package")
        guard package == subject.package.name, !updated.isEmpty else { throw fields.invalid("package") }
        let rows = try fields.array("rows").map(Update.Row.init)
        var rowNames: Set<String> = []
        for row in rows {
            guard rowNames.insert(row.package).inserted, let expected = updated[row.package],
                  row.from.version == expected.fromVersion, row.to.version == expected.package.version,
                  expected.gitHubSkill.map({ $0.checksum == row.to.sha256 }) ?? true
            else { throw fields.invalid("rows") }
        }
        guard rowNames == Set(updated.keys) else { throw fields.invalid("rows") }

        let truncated = try fields.bool("truncated")
        let usage = try Usage.decode(fields, truncated: truncated, owners: updated.mapValues { $0.kind.consumer })
        guard !truncated || usage?.isPartial == true else { throw fields.invalid("truncated") }
        return Update(package: package, rows: rows, truncated: truncated, usage: usage)
    }
}
