import Foundation

extension CatalogReview.FlowUpdateAccess.Growth {
    private struct Claim: Decodable {
        let agent: String
        let source_kind: String
    }

    /// A recognized kind may still carry an item this phone cannot explain.
    func line(agentName: (String) -> String = { $0 }) -> String? {
        func recipient(_ id: String) -> String {
            switch id {
            case "$self": "the Fonso running this flow"
            case "$audience": "the Fonsos in its audience"
            default: agentName(id)
            }
        }

        guard CatalogJSON.isNotBlank(item) else { return nil }
        if let text {
            switch kind {
            // The service's name, a colon and what it says of the operation.
            case "op_added": return "Can use a new operation\(text.contains(": ") ? " of " : ": ")\(text)"
            case "op_mutate": return "Can now change data with \(text)"
            case "op_model_spend": return "Can spend money on model calls with \(text)"
            case "delegate_added": return "Can use this on behalf of another Fonso: \(text)"
            default: return nil
            }
        }
        switch (kind, item) {
        case ("op_added", _):
            let parts = item.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[1].isEmpty, let module = ModuleNames.knownName(for: parts[0]) else {
                return "Can use a new operation: \(item)"
            }
            return "Can use a new operation of \(module): \(parts[1].replacing("_", with: " "))"
        case ("op_mutate", _): return "Can now change data with \(item)"
        case ("op_model_spend", "model_cost_usd"): return "Can spend money on model calls."
        case ("op_model_spend", _): return "Can spend money on model calls with \(item)"
        case ("delegate_added", _): return "Can use \(item) on behalf of another Fonso."
        case ("target_added", "board"): return "Can act on additional boards."
        case ("target_added", "board_read"): return "Can read additional boards."
        case ("target_added", "status"): return "Can check the status of additional Fonsos."
        case ("max_targets_higher", _) where item.utf8.allSatisfy({ (48...57).contains($0) }):
            return "Can now act on up to \(item) Fonsos per run."
        case ("audience_wider", "agent"): return "Can reach a different Fonso."
        case ("audience_wider", "workspace"): return "Can reach Fonsos in a new workspace."
        case ("audience_wider", "global"): return "Can reach Fonsos across all workspaces."
        case ("sink_added", "digest"): return "Can send summaries to an additional recipient."
        case ("sink_added", "room"): return "Can post in an additional room."
        case ("sink_added", "wait"): return "Can end waits on a board."
        case ("digest_louder", "wake"): return "Can wake a Fonso to deliver a summary."
        case ("digest_louder", "piggyback"): return "Can include a summary with another message without waking the Fonso."
        case ("digest_louder", "silent"): return "Can store a summary silently."
        case ("notice_sink_added", _): return "Can send notices to the owner."
        case ("notice_louder", _): return "Can mark notices as needing attention."
        case ("break_through", _): return "Can wake \(recipient(item)) during Do not disturb."
        case ("room_mentions_added", _): return "Can mention additional Fonsos in \(item)."
        case ("facts_added", _): return "Can read facts about Fonsos."
        case ("facts_target_added", _): return "Can read facts about \(recipient(item))."
        case ("facts_text", _): return "Can read the private text of facts."
        case ("claims_added", _):
            guard let claim = try? JSONDecoder().decode(Claim.self, from: Data(item.utf8)),
                  CatalogJSON.isNotBlank(claim.agent), CatalogJSON.isNotBlank(claim.source_kind) else { return nil }
            return "Requests a claim for \(claim.source_kind) for \(recipient(claim.agent)). Agent Coordination does not act on this claim."
        case ("root_added", _): return "Can access an additional folder: \(item)"
        case ("root_wider", _): return "Has more access to this folder: \(item)"
        case ("root_write", _): return "Can now write to this folder: \(item)"
        case ("web_host_added", _): return "Can contact another site: \(item)"
        case ("web_method_added", _):
            let parts = item.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
                  parts[0].allSatisfy({ !$0.isWhitespace }), parts[1].allSatisfy({ !$0.isWhitespace }) else { return nil }
            return "Can now use \(parts[1]) on \(parts[0])"
        case ("secret_added", _): return "Can use an additional key."
        case ("secret_changed", _): return "Can use a key for more types of requests."
        case ("private_provider_added", _): return "Can send private content to another model provider: \(item)"
        case ("spend_cap_higher", "removed"): return "A model spending limit was removed."
        case ("spend_cap_higher", "per_run"): return "Can spend more on model calls per run."
        case ("spend_cap_higher", "usd"): return "Can spend more on model calls."
        case ("spend_cap_higher", "window"): return "Can spend the allowed amount again sooner."
        case ("event_trigger_added", _): return "Can start when \(item) reports an event."
        case ("template_changed", "params"): return "The template settings changed."
        case ("template_changed", "template"): return "The flow template changed."
        default: return nil
        }
    }
}

extension CatalogReview {
    struct ChangeRow: Equatable, Sendable {
        enum Kind: String, Sendable { case added, removed, changed }

        let label: String
        let change: Kind
        let before: String?
        let after: String?

        init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "update.rows", allowing: ["label", "change", "before", "after"])
            label = try fields.string("label")
            guard let change = Kind(rawValue: try fields.string("change")) else { throw fields.invalid("change") }
            self.change = change
            before = try fields.nullableString("before")
            after = try fields.nullableString("after")
        }
    }

    struct ExtraRow: Equatable, Sendable {
        let label: String
        let value: String

        init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "flow.extra", allowing: ["label", "value"])
            label = try fields.string("label", nonblank: false)
            value = try fields.string("value", nonblank: false)
        }
    }

    /// Automations' consumer input and Catalog replies share these display fields.
    /// Decode the source separately: the consumer names a file inside the package,
    /// whereas the review supplies an opaque reference for later source requests.
    struct FlowFields: Equatable, Sendable {
        struct Update: Equatable, Sendable {
            let fromRevision: Int
            let changes: String?
            let rows: [ChangeRow]
            let access: FlowUpdateAccess?

            init(_ raw: Any) throws {
                let fields = try CatalogReviewFields(raw, at: "flow.update", allowing: ["from_version", "changes", "rows", "access"])
                fromRevision = try fields.count("from_version")
                changes = try fields.nullableString("changes")
                rows = try fields.array("rows").map(ChangeRow.init)
                access = try fields["access"].map(FlowUpdateAccess.init)
            }
        }

        let title: String
        let purpose: String
        let runs: String
        let explanation: String
        let canRead: [String]
        let canChange: [String]
        let warnings: [String]
        let extra: [ExtraRow]
        let update: Update?

        init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "flow", allowing: [
                "title", "purpose", "runs", "explanation", "can_read", "can_change", "warnings", "extra", "source", "update",
            ])
            title = try fields.string("title", nonblank: false)
            purpose = try fields.string("purpose", nonblank: false)
            runs = try fields.string("runs", nonblank: false)
            explanation = try fields.string("explanation", nonblank: false)
            canRead = try fields.strings("can_read")
            canChange = try fields.strings("can_change")
            warnings = try fields.strings("warnings")
            extra = try fields.array("extra").map(ExtraRow.init)
            update = try fields["update"].map(Update.init)
        }
    }

    struct FlowUpdateAccess: Equatable, Sendable {
        struct Growth: Equatable, Sendable {
            let kind: String
            let item: String
            /// The operation's service and what the service itself says about the operation, on one line.
            let text: String?

            private static let kindsWithText: Set<String> = ["op_added", "op_mutate", "op_model_spend", "delegate_added"]

            fileprivate init(_ raw: Any) throws {
                let fields = try CatalogReviewFields(raw, at: "flow.update.access.growth", allowing: ["kind", "item", "text"])
                kind = try fields.string("kind")
                item = try fields.string("item", nonblank: false)
                guard !item.isEmpty else { throw fields.invalid("item") }
                text = fields["text"] == nil ? nil : try fields.string("text")
                if let text {
                    guard Self.kindsWithText.contains(kind), text.unicodeScalars.count <= 200,
                          !text.unicodeScalars.contains(where: VisibleCodes.isShownAsCode) else { throw fields.invalid("text") }
                }
            }

            fileprivate func precedes(_ next: Self) -> Bool {
                // Automations sorts by UTF-8 bytes, not Unicode equivalence.
                if kind.utf8.elementsEqual(next.kind.utf8) { return item.utf8.lexicographicallyPrecedes(next.item.utf8) }
                return kind.utf8.lexicographicallyPrecedes(next.kind.utf8)
            }
        }

        let wider: Bool
        let growth: [Growth]
        let clearsValues: Bool

        /// Nobody can allow what they aren't told, or get lost data back.
        var canBeAllowed: Bool { !clearsValues && growth.allSatisfy { $0.line() != nil } }

        fileprivate init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "flow.update.access", allowing: ["wider", "growth", "clears_values"])
            wider = try fields.bool("wider")
            growth = try fields.array("growth").map(Growth.init)
            clearsValues = try fields.bool("clears_values")
            guard wider == !growth.isEmpty else { throw fields.invalid("wider") }
            guard zip(growth, growth.dropFirst()).allSatisfy({ $0.0.precedes($0.1) }) else { throw fields.invalid("growth") }
        }
    }

    func reviewsFlowUpdate(_ package: Package) -> Bool {
        // Installing the subject package can still update one of its dependencies.
        return package.kind == .flow && package.status == .updated
    }

    func flowFact(of package: PackageVersion) -> FlowFact? {
        for case .flows(let facts) in sections.map(\.content) {
            if let fact = facts.first(where: { $0.package == package }) { return fact }
        }
        return nil
    }

    /// The updated flows that get more access, each of which the person allows
    /// with a tick of its own. Nil if this update can't be allowed here at all:
    /// nobody could check what changes, a flow would lose its saved data, or it
    /// asks for something this app has no words for.
    var flowsGainingAccess: [PackageVersion]? {
        var gaining: [PackageVersion] = []
        for package in packages where reviewsFlowUpdate(package) {
            guard let access = flowFact(of: package.package)?.fields.update?.access, access.canBeAllowed else { return nil }
            if access.wider { gaining.append(package.package) }
        }
        return gaining
    }

    /// Whether every flow that gets more access has its tick.
    func allowsFlowAccess(ticked: Set<PackageVersion>) -> Bool {
        flowsGainingAccess.map { ticked.isSuperset(of: $0) } ?? false
    }

    struct SourceDescriptor: Equatable, Sendable {
        let bytes: Int
        let language: String
        let sha256: String
        let ref: String

        fileprivate static let keys: Set<String> = ["bytes", "language", "sha256", "source_ref"]

        fileprivate init(_ fields: CatalogReviewFields) throws {
            bytes = try fields.count("bytes")
            guard bytes <= CatalogReviewSourceReader.maximumBytes else { throw fields.invalid("bytes") }
            language = try fields.string("language")
            sha256 = try fields.digest("sha256")
            ref = try fields.string("source_ref")
        }
    }

    struct Source: Equatable, Sendable {
        let package: PackageVersion
        let descriptor: SourceDescriptor

        init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "sources", allowing: SourceDescriptor.keys.union(["package", "version"]))
            package = try PackageVersion(fields)
            descriptor = try SourceDescriptor(fields)
        }
    }

    struct FlowFact: Equatable, Sendable {
        enum Status: String, Sendable { case added, present }

        let package: PackageVersion
        let status: Status
        let fields: FlowFields
        let source: SourceDescriptor

        fileprivate init(_ raw: Any) throws {
            let fact = try CatalogReviewFields(raw, at: "basal.fact", allowing: ["package", "version", "status", "flow"])
            package = try PackageVersion(fact)
            guard let status = Status(rawValue: try fact.string("status")), let flow = fact["flow"] else { throw fact.invalid("flow") }
            self.status = status
            fields = try FlowFields(flow)
            let sourceObject = (flow as? [String: Any])?["source"]
            source = try SourceDescriptor(CatalogReviewFields(sourceObject, at: "flow.source", allowing: SourceDescriptor.keys))
        }
    }

    struct Connection: Equatable, Sendable {
        struct Need: Equatable, Hashable, Sendable {
            let provider: String
            let resource: String?

            fileprivate init(_ fields: CatalogReviewFields) throws {
                provider = try fields.string("provider")
                guard (1...64).contains(provider.utf8.count), provider.utf8.allSatisfy({
                    (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 || $0 == 95
                }) else { throw fields.invalid("provider") }
                resource = try fields.optionalString("resource")
                guard (provider == "mcp") == (resource != nil), (resource?.utf8.count ?? 0) <= 2_048
                else { throw fields.invalid("resource") }
            }

            // A sign-in belongs to an exact server address. Swift string
            // equality would also accept equivalent Unicode spellings.
            static func == (lhs: Self, rhs: Self) -> Bool {
                guard lhs.provider == rhs.provider else { return false }
                switch (lhs.resource, rhs.resource) {
                case (nil, nil): return true
                case let (left?, right?): return left.utf8.elementsEqual(right.utf8)
                default: return false
                }
            }
        }

        let ref: String
        let consumer: String
        let package: PackageVersion
        let need: Need

        init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "needs", allowing: [
                "connect_ref", "consumer", "package", "version", "provider", "resource",
            ])
            ref = try fields.string("connect_ref")
            consumer = try fields.string("consumer")
            package = try PackageVersion(fields)
            need = try Need(fields)
        }
    }

    struct PluginFact: Equatable, Sendable {
        struct Permission: Equatable, Sendable {
            let scope: String
            let label: String?

            var title: String { label ?? scope }

            static func list(_ fields: CatalogReviewFields, _ key: String, allowEmpty: Bool) throws -> [Self] {
                let values = try fields.array(key)
                guard values.count <= 64, allowEmpty || !values.isEmpty else { throw fields.invalid(key) }
                var result: [Self] = []
                for value in values {
                    let entry = try CatalogReviewFields(value, at: key, allowing: ["scope", "label"])
                    let scope = try entry.string("scope")
                    // The producer sorts distinct, case-sensitive OAuth scope tokens (RFC 6749 §3.3).
                    guard scope.utf8.count <= 256, scope.utf8.allSatisfy({
                        $0 == 0x21 || (0x23...0x5b).contains($0) || (0x5d...0x7e).contains($0)
                    }), result.last.map({ $0.scope < scope }) ?? true else { throw fields.invalid(key) }
                    let label = entry["label"] is NSNull ? nil : try entry.string("label")
                    result.append(Self(scope: scope, label: label))
                }
                return result
            }
        }

        struct Connector: Equatable, Sendable {
            enum Tools: Equatable, Sendable { case reviewed(reads: Int, writes: Int), fromServer }

            let name: String
            let url: String
            let tools: Tools
            let permissions: [Permission]

            fileprivate init(_ raw: Any?, summary: Bool = false) throws {
                var keys: Set<String> = ["name", "url", "tools", "reads", "writes"]
                if !summary { keys.insert("scopes") }
                let fields = try CatalogReviewFields(raw, at: "connector", allowing: keys)
                name = try fields.string("name")
                url = try fields.string("url")
                permissions = try fields["scopes"] == nil ? [] : Permission.list(fields, "scopes", allowEmpty: false)
                switch try fields.string("tools") {
                case "reviewed": tools = try .reviewed(reads: fields.count("reads"), writes: fields.count("writes"))
                case "from_server":
                    guard fields["reads"] == nil, fields["writes"] == nil else { throw fields.invalid("tools") }
                    tools = .fromServer
                default: throw fields.invalid("tools")
                }
            }
        }

        /// An action's two states and any changes the state fields can't express.
        struct ActionChange: Equatable, Sendable {
            struct Value: Equatable, Sendable {
                enum Risk: String, Sendable { case read, write, destructive }

                /// Newer computers can name target kinds this app doesn't know.
                /// They stay reviewable, but are drawn with a neutral word.
                enum Target: Equatable, Sendable {
                    case email, webHost, other

                    init(_ code: String) {
                        switch code {
                        case "email": self = .email
                        case "web.host": self = .webHost
                        default: self = .other
                        }
                    }
                }

                let risk: Risk
                let asksFirst: Bool
                let targets: [Target]
                let title: String?
                let sendsEmail: Bool
                let unavailable: Bool
                let returnsCredentials: Bool
                let limitedInputs: Bool

                fileprivate init(_ raw: Any?, at path: String) throws {
                    let fields = try CatalogReviewFields(raw, at: path, allowing: [
                        "risk", "ask_first", "targets", "title", "email_send", "unavailable", "returns_credentials", "limited_inputs",
                    ])
                    func flag(_ key: String) throws -> Bool {
                        guard fields[key] != nil else { return false }
                        guard try fields.bool(key) else { throw fields.invalid(key) }
                        return true
                    }
                    sendsEmail = try flag("email_send")
                    unavailable = try flag("unavailable")
                    returnsCredentials = try flag("returns_credentials")
                    limitedInputs = try flag("limited_inputs")
                    // An unknown risk can't be described, so the review can't be approved.
                    guard let risk = Risk(rawValue: try fields.string("risk")) else { throw fields.invalid("risk") }
                    self.risk = risk
                    asksFirst = try fields.bool("ask_first")
                    targets = try fields.strings("targets").map(Target.init)
                    title = try fields.optionalString("title")
                    // Email permissions use the sender and recipient rule, not
                    // general action targets. A credentials block still applies.
                    if sendsEmail {
                        guard targets.isEmpty, risk != .read, asksFirst, !unavailable else { throw fields.invalid("email_send") }
                    }
                }
            }

            let name: String
            let change: ChangeRow.Kind
            let before: Value?
            let after: Value?
            let alsoChanged: [Reason]

            enum Reason: String, Sendable {
                case destinations, inputs, other, preview, wording
                case riskSource = "risk_source"
            }

            /// The reviewed wording of the action as it will be, falling back to
            /// its previous wording when the update removes it.
            var title: String? { after?.title ?? before?.title }

            fileprivate init(_ item: CatalogReviewFields, name: String) throws {
                self.name = name
                guard let change = ChangeRow.Kind(rawValue: try item.string("change")) else { throw item.invalid("change") }
                self.change = change
                // An added action has no previous value and a removed one has no next value.
                let hasBefore = change != .added, hasAfter = change != .removed
                guard (item["before"] != nil) == hasBefore, (item["after"] != nil) == hasAfter else { throw item.invalid("change") }
                before = try hasBefore ? Value(item["before"], at: "plexus.update.rows.before") : nil
                after = try hasAfter ? Value(item["after"], at: "plexus.update.rows.after") : nil
                if item["also_changed"] != nil {
                    let names = try item.strings("also_changed")
                    let reasons = names.compactMap(Reason.init(rawValue:))
                    // A future reason could require a new warning. Only an explicit
                    // `other` from the computer can stand for an unclassified change.
                    guard change == .changed, !names.isEmpty, names == Set(names).sorted(), reasons.count == names.count
                    else { throw item.invalid("also_changed") }
                    alsoChanged = reasons
                } else {
                    guard before != after else { throw item.invalid("also_changed") }
                    alsoChanged = []
                }
            }
        }

        struct Update: Equatable, Sendable {
            enum ConnectionChange: Equatable, Sendable {
                case connectorAdded(Connector)
                /// An added sign-in has no previous value.
                case signIn(ChangeRow.Kind, before: Connection.Need?, after: Connection.Need)
            }

            let fromVersion: String
            let keepsAccess: Bool
            let rows: [ChangeRow]
            /// Action changes in the order the computer sent them.
            let actions: [ActionChange]
            /// A connector or sign-in this version adds, or a sign-in it changes,
            /// in the order the computer sent them. Removals are kept separately.
            let connectionChanges: [ConnectionChange]
            let added: [Permission]
            let removed: [Permission]
            let removedConnector: Connector?
            let removedSignIn: Connection.Need?

            /// Row labels that describe the service connection rather than an action.
            private static let serviceLabels: Set<String> = ["connector", "url", "tools", "sign_in"]

            fileprivate init(_ raw: Any?, connector: Connector?) throws {
                let fields = try CatalogReviewFields(raw, at: "plexus.update", allowing: [
                    "from_version", "keeps_access", "rows", "added_scopes", "removed_scopes",
                ])
                fromVersion = try fields.version("from_version")
                keepsAccess = try fields.bool("keeps_access")
                if fields["added_scopes"] != nil || fields["removed_scopes"] != nil {
                    let current = connector?.permissions ?? []
                    added = try Permission.list(fields, "added_scopes", allowEmpty: true)
                    removed = try Permission.list(fields, "removed_scopes", allowEmpty: true)
                    guard !added.isEmpty || !removed.isEmpty, !keepsAccess || added.isEmpty,
                          added.allSatisfy(current.contains),
                          Set(current.map(\.scope)).isDisjoint(with: removed.map(\.scope)),
                          current.count - added.count + removed.count <= 64 else { throw fields.invalid("scopes") }
                } else {
                    added = []
                    removed = []
                }

                // Removing a connector carries the old service and sign-in as
                // objects, not strings. Neither is a connection to open now.
                var service: Connector?
                var signIn: Connection.Need?
                var changes: [ChangeRow] = []
                var actions: [ActionChange] = []
                var connections: [ConnectionChange] = []
                var labels: Set<String> = []
                let rowsToReview = try fields.array("rows")
                // A scope change has its own before/after lists. Otherwise
                // losing access without a change to review is incomplete.
                guard keepsAccess || !rowsToReview.isEmpty || !added.isEmpty || !removed.isEmpty
                else { throw fields.invalid("rows") }
                for row in rowsToReview {
                    let item = try CatalogReviewFields(row, at: "plexus.update.rows", allowing: [
                        "change", "label", "before", "after", "also_changed",
                    ])
                    let label = try item.string("label")
                    if Self.serviceLabels.contains(label), item["also_changed"] != nil { throw item.invalid("also_changed") }
                    guard labels.insert(label).inserted else { throw fields.invalid("rows") }
                    if !Self.serviceLabels.contains(label) {
                        // Any other label names an action. A new or changed action
                        // always needs fresh permission, so keeping access contradicts it.
                        let action = try ActionChange(item, name: label)
                        guard !keepsAccess || action.change == .removed else { throw fields.invalid("rows") }
                        actions.append(action)
                    } else if label == "connector", try item.string("change") == "added" {
                        // The added connector is the full connector fact of this version.
                        let added = try Connector(item["after"])
                        guard item["before"] == nil, let connector, added == connector else { throw fields.invalid("rows") }
                        connections.append(.connectorAdded(added))
                    } else if label == "sign_in", let kind = ChangeRow.Kind(rawValue: try item.string("change")), kind != .removed {
                        func need(_ key: String) throws -> Connection.Need {
                            try Connection.Need(CatalogReviewFields(item[key], at: "sign_in", allowing: ["provider", "resource"]))
                        }
                        guard connector != nil, (item["before"] != nil) == (kind == .changed) else { throw fields.invalid("rows") }
                        connections.append(.signIn(kind, before: kind == .changed ? try need("before") : nil, after: try need("after")))
                    } else if try item.string("change") == "removed", item["after"] == nil {
                        switch label {
                        case "connector" where service == nil && connector == nil:
                            service = try Connector(item["before"], summary: true)
                        case "sign_in" where signIn == nil:
                            signIn = try Connection.Need(CatalogReviewFields(item["before"], at: "sign_in", allowing: ["provider", "resource"]))
                        default: throw fields.invalid("rows")
                        }
                    } else {
                        let text = try ChangeRow(row)
                        guard connector != nil, text.change == .changed, text.before != nil, text.after != nil,
                              label == "url" || label == "tools" else { throw fields.invalid("rows") }
                        changes.append(text)
                    }
                }
                // A skills-only update has no service on either side. It cannot
                // remove access or describe any service or account changes.
                let skillsOnly = service == nil && keepsAccess && rowsToReview.isEmpty && added.isEmpty && removed.isEmpty
                guard connector != nil || (service != nil && !keepsAccess) || skillsOnly,
                      Set(changes.map(\.label)).count == changes.count else { throw fields.invalid("rows") }
                if let resource = signIn?.resource, let service, !resource.utf8.elementsEqual(service.url.utf8) {
                    throw fields.invalid("sign_in")
                }
                rows = changes
                self.actions = actions
                connectionChanges = connections
                removedConnector = service
                removedSignIn = signIn
            }
        }

        let package: PackageVersion
        let connector: Connector?
        let needs: [Connection.Need]
        let warnings: [String]
        let update: Update?

        fileprivate init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "plexus.fact", allowing: [
                "package", "version", "connector", "needs", "warnings", "update", "choices",
            ])
            guard try fields.array("choices").isEmpty else { throw fields.invalid("choices") }
            package = try PackageVersion(fields)
            // Only an explicit null means this package adds no service.
            // A missing or unreadable connector must not hide requested access.
            connector = fields["connector"] is NSNull ? nil : try Connector(fields["connector"])
            warnings = try fields.strings("warnings")
            update = try fields["update"] is NSNull ? nil : Update(fields["update"], connector: connector)
            needs = try fields.array("needs").map {
                try Connection.Need(CatalogReviewFields($0, at: "plexus.needs", allowing: ["provider", "resource"]))
            }
            if let connector {
                guard needs.count <= 1, connector.permissions.isEmpty || !needs.isEmpty,
                      needs.compactMap(\.resource).allSatisfy({ $0.utf8.elementsEqual(connector.url.utf8) })
                else { throw fields.invalid("needs") }
            } else {
                guard needs.isEmpty else { throw fields.invalid("needs") }
            }
            if let update {
                guard update.removedSignIn == nil || needs.isEmpty,
                      update.removed.isEmpty || !needs.isEmpty || update.removedSignIn != nil
                else { throw fields.invalid("update") }
                // An added or changed sign-in is the one this version needs.
                for case .signIn(_, _, let after) in update.connectionChanges where needs != [after] {
                    throw fields.invalid("update.sign_in")
                }
            }
        }

        var reviewsSignIn: Bool {
            connector?.permissions.isEmpty == false || update?.removed.isEmpty == false
                || update?.removedConnector != nil || update?.removedSignIn != nil
        }

        /// Changed actions and connection changes, like changed sign-in access,
        /// affect whether Fonsos keep access, so they are reviewed beside the access note.
        var reviewsAccess: Bool {
            reviewsSignIn || update?.actions.isEmpty == false || update?.connectionChanges.isEmpty == false
        }

        enum Mark: String { case new = "New", removed = "Removed", kept = "Kept" }

        var permissionRows: [(mark: Mark?, permission: Permission)] {
            let current = connector?.permissions ?? []
            guard let update else { return current.map { (nil, $0) } }
            let kept = current.filter { !update.added.contains($0) }
            return update.added.map { (.new, $0) } + update.removed.map { (.removed, $0) } + kept.map { (.kept, $0) }
        }
    }

    struct Section: Equatable, Sendable {
        enum Content: Equatable, Sendable {
            case text(String, packages: [PackageVersion])
            case flows([FlowFact])
            case plugins([PluginFact])
        }

        let moduleID: String
        let label: String
        let content: Content

        var packages: [PackageVersion] {
            switch content {
            case .text(_, let packages): packages
            case .flows(let facts): facts.map(\.package)
            case .plugins(let facts): facts.map(\.package)
            }
        }

        init(_ raw: Any, packages: [String: Package]) throws {
            let module = (raw as? [String: Any])?["module_id"] as? String
            switch module {
            case "basal", "plexus":
                let fields = try CatalogReviewFields(raw, at: "sections", allowing: ["module_id", "label", "facts"])
                moduleID = try fields.string("module_id")
                label = try fields.string("label")
                let facts = try fields.array("facts")
                if moduleID == "basal" {
                    content = try .flows(facts.map(FlowFact.init))
                } else {
                    let plugins = try facts.map(PluginFact.init)
                    for fact in plugins where fact.update?.fromVersion != packages[fact.package.name]?.fromVersion {
                        throw fields.invalid("facts.update.from_version")
                    }
                    content = .plugins(plugins)
                }
            case "prefrontal", "cerebellum", "magic-context":
                let fields = try CatalogReviewFields(raw, at: "sections", allowing: ["module_id", "label", "text", "packages"])
                moduleID = try fields.string("module_id")
                label = try fields.string("label")
                let bindings = try fields.array("packages").map {
                    try PackageVersion(reviewed: CatalogReviewFields($0, at: "sections.packages", allowing: ["package", "version"]))
                }
                content = try .text(fields.string("text"), packages: bindings)
            default: throw ShapeError.invalid("sections.module_id")
            }
            guard !self.packages.isEmpty, self.packages.allSatisfy({
                // A section describes what a package will do here, so it never names one that leaves.
                guard let row = packages[$0.name], row.status != .removed else { return false }
                return row.package == $0 && row.kind.consumer == moduleID
            }) else { throw ShapeError.invalid("sections.packages") }
        }
    }

    func checkSections() throws {
        struct BoundNeed: Hashable {
            let package: PackageVersion
            let need: Connection.Need
        }

        var covered: Set<PackageVersion> = []
        var sourceByRef: [String: Source] = [:]
        var pluginNeeds: Set<BoundNeed> = []
        var connectors: Set<PackageVersion> = []
        var addedFlows: Set<PackageVersion> = []
        for source in sources {
            guard sourceByRef.updateValue(source, forKey: source.descriptor.ref) == nil else { throw ShapeError.invalid("sources.source_ref") }
        }
        for section in sections {
            for package in section.packages {
                guard covered.insert(package).inserted else { throw ShapeError.invalid("sections.packages") }
            }
            switch section.content {
            case .flows(let facts):
                for fact in facts {
                    guard let source = sourceByRef.removeValue(forKey: fact.source.ref),
                          source.package == fact.package, source.descriptor == fact.source else { throw ShapeError.invalid("flow.source") }
                    if fact.status == .added { addedFlows.insert(fact.package) }
                }
            case .plugins(let facts):
                for fact in facts {
                    if fact.connector != nil { connectors.insert(fact.package) }
                    for need in fact.needs { pluginNeeds.insert(BoundNeed(package: fact.package, need: need)) }
                }
            case .text: break
            }
        }
        guard sourceByRef.isEmpty else { throw ShapeError.invalid("sources") }
        // Even a partial review must show the exact connector for every plugin
        // in a Fonso question. Each plugin gets just one answer about its access.
        var asked = Set<PackageVersion>()
        for pick in picks where pick.kind == .alfonso {
            guard pick.packages.allSatisfy({ connectors.contains($0) && asked.insert($0).inserted })
            else { throw ShapeError.invalid("picks.sections") }
        }
        if case .approveHere = change {
            for section in sections {
                guard case .flows(let facts) = section.content,
                      facts.allSatisfy({ $0.status == .present && $0.fields.update == nil })
                else { throw ShapeError.invalid("sections") }
            }
            let flows = Set(packages.filter { $0.kind == .flow }.map(\.package))
            guard !complete || covered == flows else { throw ShapeError.invalid("sections.packages") }
        }
        let changing = Set(packages.filter { $0.status == .added || $0.status == .updated }.map(\.package))
        guard !complete || changing.allSatisfy(covered.contains) else { throw ShapeError.invalid("sections.packages") }
        let reference = connections.first?.ref
        var flowProviders: [PackageVersion: Set<String>] = [:]
        for connection in connections {
            // Catalog mints one reference for the entire installation. It is
            // shared even by rows for different providers and consumers.
            let need = connection.need
            guard let reference, reference.utf8.elementsEqual(connection.ref.utf8) else { throw ShapeError.invalid("needs") }
            let package = connection.package
            switch connection.consumer {
            case "plexus":
                guard pluginNeeds.remove(BoundNeed(package: package, need: need)) != nil
                else { throw ShapeError.invalid("needs") }
            case "basal":
                // A flow has no second list in its section. “Uses secrets” is
                // display text, not the source of the connection binding.
                guard addedFlows.contains(package), changing.contains(package), need.resource == nil,
                      let first = need.provider.utf8.first, (97...122).contains(first) || (48...57).contains(first),
                      flowProviders[package, default: []].insert(need.provider).inserted,
                      flowProviders[package, default: []].count <= 16 else { throw ShapeError.invalid("needs") }
            default: throw ShapeError.invalid("needs")
            }
        }
        guard pluginNeeds.isEmpty else { throw ShapeError.invalid("needs") }
    }

    /// One sign-in can serve a plugin and a flow. Show each package in
    /// review order, but ask about that provider or exact address only once.
    var connectionGroups: [(need: Connection.Need, packages: [PackageVersion])] {
        var order: [Connection.Need] = []
        var members: [Connection.Need: [PackageVersion]] = [:]
        for connection in connections {
            let need = connection.need
            if members[need] == nil { order.append(need) }
            members[need, default: []].append(connection.package)
        }
        return order.map { ($0, members[$0, default: []]) }
    }
}
