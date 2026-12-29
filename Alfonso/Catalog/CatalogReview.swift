import Foundation
import SignedKit

/// Content that can be inspected without permission to submit a decision.
struct CatalogReview: Equatable, Sendable {
    enum ShapeError: Error, Equatable {
        case invalid(String)
        case unknownMember(String)
        case unsupportedChange
        case incomplete
        case proposalBound
        case expired
        case wrongBinding
        case invalidSelections
    }

    enum PackageKind: String, Sendable {
        case skill, persona, ability, flow, plugin
        case memoryProfile = "memory-profile"

        var consumer: String {
            switch self {
            case .skill, .persona: "prefrontal"
            case .ability: "cerebellum"
            case .memoryProfile: "magic-context"
            case .flow: "basal"
            case .plugin: "plexus"
            }
        }
    }

    enum Origin: Equatable, Sendable {
        case direct
        case proposal(requestedBy: String)
    }

    enum Change: Equatable, Sendable {
        case add(name: String, version: String?)
        case update(name: String, version: String)
        case updateGitHub(name: String, commit: String, checksum: String)
        case approveHere(name: String, version: String)

        fileprivate init(_ raw: Any?, origin: Origin) throws {
            guard let object = raw as? [String: Any], object.count == 1 else { throw ShapeError.invalid("change") }
            guard let kind = object.keys.first, ["add", "update", "approve_here"].contains(kind) else {
                throw ShapeError.unsupportedChange
            }
            // A GitHub skill update can be read but has no corresponding phone offer.
            if kind == "update", CatalogGitHubSkillName((object[kind] as? [String: Any])?["name"] as? String ?? "") != nil {
                guard origin == .direct else { throw ShapeError.unsupportedChange }
                let fields = try CatalogReviewFields(object[kind], at: "change.update", allowing: ["name", "commit", "content_sha256"])
                self = try .updateGitHub(name: fields.reviewedName("name"), commit: fields.commit("commit"),
                                         checksum: fields.digest("content_sha256"))
                return
            }
            let fields = try CatalogReviewFields(object[kind], at: "change.\(kind)", allowing: ["name", "version"])
            let name = try fields.packageName("name")
            if kind == "add" {
                if case .proposal = origin, fields["version"] is NSNull {
                    self = .add(name: name, version: nil)
                } else {
                    self = try .add(name: name, version: fields.version("version"))
                }
            } else if kind == "approve_here" {
                guard origin == .direct else { throw ShapeError.proposalBound }
                self = try .approveHere(name: name, version: fields.version("version"))
            } else {
                self = try .update(name: name, version: fields.version("version"))
            }
        }

        var binding: (name: String, version: String?) {
            switch self {
            case .add(let name, let version): (name, version)
            case .update(let name, let version), .approveHere(let name, let version): (name, version)
            case .updateGitHub(let name, let commit, _): (name, commit)
            }
        }
    }

    struct Identity: Equatable, Sendable {
        let id: String
        let digest: String
        let expiresAtMilliseconds: Int
    }

    struct PackageVersion: Equatable, Hashable, Sendable {
        let name: String
        let version: String

        init(_ fields: CatalogReviewFields, nameKey: String = "package") throws {
            name = try fields.packageName(nameKey)
            version = try fields.version("version")
        }

        /// A reviewed version may be a GitHub commit rather than a Catalog release.
        init(reviewed fields: CatalogReviewFields, nameKey: String = "package") throws {
            name = try fields.reviewedName(nameKey)
            version = try fields.version("version", of: name)
        }
    }

    struct Subject: Equatable, Sendable {
        let package: PackageVersion
        let kind: PackageKind
        let title: String?
        let summary: String

        fileprivate init(_ raw: Any?) throws {
            let fields = try CatalogReviewFields(raw, at: "subject", allowing: ["kind", "name", "version", "title", "summary"])
            package = try PackageVersion(reviewed: fields, nameKey: "name")
            guard let kind = PackageKind(rawValue: try fields.string("kind")) else { throw fields.invalid("kind") }
            self.kind = kind
            if let rawTitle = fields["title"] {
                guard let title = CatalogJSON.title(rawTitle) else { throw fields.invalid("title") }
                self.title = title
            } else {
                title = nil
            }
            summary = try fields.string("summary", nonblank: false)
        }
    }

    struct Package: Equatable, Sendable {
        enum Status: String, Sendable { case added, present, updated, removed }

        struct Publisher: Equatable, Sendable {
            let scope: String
            let fingerprint: String
            let firstParty: Bool

            fileprivate init(_ raw: Any?) throws {
                let fields = try CatalogReviewFields(raw, at: "packages.publisher", allowing: ["scope", "fingerprint", "first_party"])
                scope = try fields.string("scope")
                fingerprint = try fields.string("fingerprint")
                firstParty = try fields["first_party"] == nil ? false : fields.bool("first_party")
            }
        }

        struct GitHubSkill: Equatable, Sendable {
            let name: CatalogGitHubSkillName
            let checksum: String
        }

        /// A package has a publisher whose key signed it, or it is a skill
        /// pinned to a commit on GitHub, which nobody has signed.
        enum Provenance: Equatable, Sendable {
            case publisher(Publisher)
            case gitHub(GitHubSkill)
        }

        let package: PackageVersion
        let kind: PackageKind
        let status: Status
        let fromVersion: String?
        let provenance: Provenance
        let parents: [String]
        let summary: String
        let needsApprovalHere: Bool
        let bundledSkills: [String]
        /// Only when this phone has asked for it, and never for a package that stays as it is.
        let changelog: Changelog?

        var publisher: Publisher? {
            if case .publisher(let publisher) = provenance { return publisher }
            return nil
        }

        var gitHubSkill: GitHubSkill? {
            if case .gitHub(let skill) = provenance { return skill }
            return nil
        }

        /// The computer sends a publisher, or GitHub as the source together with
        /// a checksum of the skill's files. Both or neither is unreadable.
        private static func provenance(_ fields: CatalogReviewFields, name: String, kind: PackageKind) throws -> Provenance {
            guard fields["source"] != nil else {
                guard fields["content_sha256"] == nil else { throw fields.invalid("content_sha256") }
                guard CatalogGitHubSkillName(name) == nil else { throw fields.invalid("source") }
                return try .publisher(Publisher(fields["publisher"]))
            }
            guard try fields.string("source") == "github" else { throw fields.invalid("source") }
            guard fields["publisher"] == nil else { throw fields.invalid("publisher") }
            guard let skill = CatalogGitHubSkillName(name) else { throw fields.invalid("name") }
            guard kind == .skill else { throw fields.invalid("kind") }
            return try .gitHub(GitHubSkill(name: skill, checksum: fields.digest("content_sha256")))
        }

        /// These are files in this version, not independently installed skills.
        /// The path is fixed by the name, so keep just the checked name.
        private static func skills(_ fields: CatalogReviewFields, kind: PackageKind) throws -> [String] {
            let key = "bundled_skills"
            guard fields[key] != nil else { return [] }
            let rows = try fields.array(key)
            guard kind == .plugin, (1...64).contains(rows.count) else { throw fields.invalid(key) }
            var seen = Set<String>()
            var previous = ""
            return try rows.map { row in
                let skill = try CatalogReviewFields(row, at: "packages.bundled_skills", allowing: ["name", "path"])
                let name = try skill.string("name")
                let path = try skill.string("path")
                guard CatalogReviewFields.isSkillName(name),
                      path.utf8.elementsEqual("skills/\(name)/SKILL.md".utf8),
                      previous.utf8.lexicographicallyPrecedes(path.utf8), seen.insert(name.lowercased()).inserted
                else { throw fields.invalid(key) }
                previous = path
                return name
            }
        }

        fileprivate init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "packages", allowing: [
                "name", "kind", "version", "status", "from_version", "publisher", "parents", "summary", "approval_here",
                "bundled_skills", "source", "content_sha256", "changelog",
            ])
            if let approval = try fields.optionalString("approval_here") {
                guard approval == "needed" else { throw fields.invalid("approval_here") }
                needsApprovalHere = true
            } else {
                needsApprovalHere = false
            }
            package = try PackageVersion(reviewed: fields, nameKey: "name")
            guard let kind = PackageKind(rawValue: try fields.string("kind")) else { throw fields.invalid("kind") }
            guard let status = Status(rawValue: try fields.string("status")) else { throw fields.invalid("status") }
            self.kind = kind
            self.status = status
            if status == .updated {
                fromVersion = try fields.version("from_version", of: package.name)
                guard fromVersion != package.version else { throw fields.invalid("from_version") }
            } else {
                guard fields["from_version"] == nil else { throw fields.invalid("from_version") }
                fromVersion = nil
            }
            provenance = try Self.provenance(fields, name: package.name, kind: kind)
            bundledSkills = try Self.skills(fields, kind: kind)
            changelog = status == .updated || status == .added ? Changelog(fields["changelog"]) : nil
            parents = try fields.strings("parents")
            summary = try fields.string("summary", nonblank: false)
            guard Set(parents).count == parents.count, parents.allSatisfy(CatalogJSON.isNotBlank) else { throw fields.invalid("parents") }
            // Nothing in the new selection needs a package that leaves it, and
            // there is nothing left of it to approve.
            guard status != .removed || (parents.isEmpty && !needsApprovalHere) else { throw fields.invalid("status") }
        }
    }

    let origin: Origin
    let identity: Identity
    let change: Change
    let complete: Bool
    let incomplete: [IncompleteCheck]
    let subject: Subject
    let packages: [Package]
    let sections: [Section]
    let sources: [Source]
    let connections: [Connection]
    let picks: [PickSection]
    let update: Update?
    /// What the ticks can allow for good. Nil if no section promises anything.
    private(set) var promises: Promises?

    /// What the library has read of the promises, and from which bytes.
    struct Promises: Equatable, Sendable {
        let served: Data
        let read: ReviewPromises

        static func == (one: Self, other: Self) -> Bool { one.served == other.served }
    }

    /// `body` is the review as the computer has sent it. The library reads the promises of its sections from the same bytes, and one
    /// that it can't read makes the whole review unreadable.
    static func decode(_ body: Data) throws -> Self {
        var review = try decodeWithoutPromises(body)
        guard review.picks.contains(where: \.promisesGrants) else { return review }
        guard let read = try? ReviewPromises(body), read.reviewID.utf8.elementsEqual(review.identity.id.utf8),
              read.reviewDigest == review.identity.digest,
              read.sections.map(\.key) == review.picks.filter(\.promisesGrants).map(\.key)
        else { throw ShapeError.invalid("picks.sections.grant") }
        review.promises = Promises(served: body, read: read)
        return review
    }

    /// Whether everything about its ticks is known. Without that it's never on a page and never installed.
    var isReadWhole: Bool { promises != nil || !picks.contains(where: \.promisesGrants) }

    static func decodeWithoutPromises(_ body: Data) throws -> Self {
        guard let raw = try? JSONSerialization.jsonObject(with: body) else { throw ShapeError.invalid("review") }
        return try Self(raw)
    }

    private init(_ raw: Any) throws {
        let fields = try CatalogReviewFields(raw, at: "review", allowing: [
            "state", "complete", "review_id", "review_digest", "expires_at_ms", "change", "subject",
            "packages", "sections", "sources", "picks", "needs", "update", "requested_by", "incomplete",
        ])
        guard try fields.string("state") == "review" else { throw fields.invalid("state") }
        complete = try fields.bool("complete")
        guard !complete || fields["incomplete"] == nil else { throw fields.invalid("incomplete") }
        incomplete = try fields["incomplete"] == nil ? [] : fields.array("incomplete").map(IncompleteCheck.init)
        identity = try Identity(id: fields.string("review_id"), digest: fields.digest("review_digest"),
                                expiresAtMilliseconds: fields.count("expires_at_ms"))
        if let requestedBy = fields["requested_by"] {
            let requester = try CatalogReviewFields(requestedBy, at: "requested_by", allowing: ["agent_id"])
            origin = try .proposal(requestedBy: requester.string("agent_id"))
        } else {
            origin = .direct
        }
        change = try Change(fields["change"], origin: origin)
        subject = try Subject(fields["subject"])
        packages = try fields.array("packages").map(Package.init)

        // A package can appear only once even if two versions are offered in
        // a forged reply. The subject and all payloads must use that exact row.
        var byName: [String: Package] = [:]
        for package in packages {
            guard byName.updateValue(package, forKey: package.package.name) == nil else { throw fields.invalid("packages") }
        }
        guard let subjectRow = byName[subject.package.name], subjectRow.package == subject.package,
              subjectRow.kind == subject.kind, change.binding.name == subject.package.name,
              change.binding.version == nil || change.binding.version == subject.package.version else { throw ShapeError.wrongBinding }
        // The subject package may already be approved. Only the marked releases
        // in this review, including shared dependencies, need this decision.
        let needsApproval = packages.contains(where: \.needsApprovalHere)
        switch change {
        case .add: guard !needsApproval, subjectRow.status == .added else { throw ShapeError.wrongBinding }
        case .update: guard !needsApproval, subjectRow.status == .updated else { throw ShapeError.wrongBinding }
        case .updateGitHub(_, _, let checksum):
            guard !needsApproval, subjectRow.status == .updated, subjectRow.gitHubSkill?.checksum == checksum
            else { throw ShapeError.wrongBinding }
        case .approveHere:
            guard needsApproval, packages.allSatisfy({ $0.status == .present }),
                  fields["picks"] == nil, fields["needs"] == nil else { throw ShapeError.wrongBinding }
        }

        sections = try fields.array("sections").map { try Section($0, packages: byName) }
        sources = try fields.array("sources").map(Source.init)
        connections = try fields["needs"] == nil ? [] : fields.array("needs").map(Connection.init)
        picks = try Self.decodePicks(fields["picks"], packages: byName)
        update = try Self.decodeUpdate(fields["update"], subject: subjectRow, packages: byName)
        try checkSections()
    }

    struct DirectTarget: Equatable, Sendable {
        let change: CatalogReviewRequest.Change
        let kind: PackageKind
        let installedVersion: String?
    }

    struct Decision: Equatable, Sendable {
        let identity: Identity
        let target: DirectTarget
        let selections: [String: [String]]
        let signed: [SignedReviewGrants.Container]

        fileprivate init(identity: Identity, target: DirectTarget, selections: [String: [String]],
                         signed: [SignedReviewGrants.Container]) {
            self.identity = identity
            self.target = target
            self.selections = selections
            self.signed = signed
        }

        func applyRequest(makeRequestKey: () -> String = { UUID().uuidString }) -> CatalogReviewRequest.Apply {
            .init(reviewID: identity.id, digest: identity.digest, selections: selections, signed: signed, makeRequestKey: makeRequestKey)
        }
    }

    func checkDirectTarget(_ target: DirectTarget, nowMilliseconds: Int) throws {
        try checkPresentationTarget(target, nowMilliseconds: nowMilliseconds)
        guard complete else { throw ShapeError.incomplete }
    }

    /// An incomplete review may explain why a matching target cannot be approved.
    /// Decisions and key saves still require a complete review.
    func checkPresentationTarget(_ target: DirectTarget, nowMilliseconds: Int) throws {
        guard origin == .direct else { throw ShapeError.proposalBound }
        guard nowMilliseconds < identity.expiresAtMilliseconds else { throw ShapeError.expired }
        let expected = target.change.binding
        // Swift String equality can treat a non-ASCII spelling as equal to an ASCII
        // name even when their UTF-8 bytes differ.
        guard subject.kind == target.kind, subject.package.name.utf8.elementsEqual(expected.name.utf8),
              subject.package.version == expected.version else { throw ShapeError.wrongBinding }
        switch (change, target.change) {
        case (.approveHere, .approveHere):
            guard target.installedVersion == expected.version else { throw ShapeError.wrongBinding }
        case (.add, .add):
            guard target.installedVersion == nil else { throw ShapeError.wrongBinding }
        case (.update, .update):
            guard let baseline = target.installedVersion,
                  update?.rows.first(where: { $0.package.utf8.elementsEqual(expected.name.utf8) })?.from.version == baseline
            else { throw ShapeError.wrongBinding }
        default: throw ShapeError.wrongBinding
        }
    }

    /// The one way to a request that installs. Ticks that need a signature are never sent without one, and never with one that was made
    /// for another review or for other ticks.
    ///
    /// `flowAccess` are the flows whose new access the person ticked.
    func decision(for target: DirectTarget, selections: [String: [String]], flowAccess: Set<PackageVersion> = [],
                  signed: SignedReviewGrants? = nil, nowMilliseconds: Int) throws -> Decision {
        try checkDirectTarget(target, nowMilliseconds: nowMilliseconds)
        guard allowsFlowAccess(ticked: flowAccess) else { throw ShapeError.invalid("flow.update.access") }
        let checked = try checkedSelections(selections)
        guard isReadWhole else { throw ShapeError.invalid("picks.sections.grant") }
        let needed = try permissions(behind: checked)
        guard needed == signed?.containers.count ?? 0 else { throw ShapeError.invalidSelections }
        if let signed {
            guard needed > 0, signed.review == identity, signed.selections == checked else { throw ShapeError.invalidSelections }
        }
        return Decision(identity: identity, target: target, selections: checked, signed: signed?.containers ?? [])
    }
}
