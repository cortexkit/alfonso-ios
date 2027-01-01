import Foundation

extension ConnectionsWire {
    struct Overview: Decodable, Equatable, Sendable {
        let connections: [Connection]
        let hasUnreadableRows: Bool
        let search: [SearchLink]
        let hasUnreadableSearchRows: Bool
        /// Names this state of the list, for `connections.watch`. Older versions don't send it.
        let digest: String?

        private struct Row: Decodable {
            let connection: Connection?

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: Connection.Keys.self)
                let state = try fields.decode(String.self, forKey: .state)
                // Service Connections also lists local servers that are in the MCP adapter's settings but
                // that nobody has added. Such a row has no connection behind it, so it is skipped instead
                // of making the whole list look unreadable.
                if state == "not_added" && !fields.contains(.id) {
                    connection = nil
                    return
                }
                let owner = try fields.decode(String.self, forKey: .owner)
                connection = owner == "direct" && state != "revoked" ? try Connection(fields, state: state) : nil
            }
        }

        private enum Keys: String, CodingKey { case connections, search, digest }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            let rows = try fields.decode(ConnectionRows<Row>.self, forKey: .connections)
            connections = rows.values.compactMap(\.connection)
            hasUnreadableRows = rows.hasUnreadableRows
            let searchRows = try? fields.decode(ConnectionRows<SearchLink>.self, forKey: .search)
            search = searchRows?.values ?? []
            hasUnreadableSearchRows = fields.contains(.search) && (searchRows?.hasUnreadableRows ?? true)
            digest = try? fields.decode(String.self, forKey: .digest)
        }
    }

    struct SearchLink: Decodable, Equatable, Sendable, CustomReflectable {
        let credential: String?
        let connectionID: String?
        let connected: Bool

        private enum CodingKeys: String, CodingKey {
            case credential, connectionID = "connection_id", connected
        }

        var customMirror: Mirror {
            Mirror(self, children: ["connectionID": connectionID as Any, "connected": connected], displayStyle: .struct)
        }
    }

    struct Connection: Equatable, Sendable, CustomReflectable {
        enum State: String, Sendable {
            case active, disabled, pending, degraded, unknown
            case authRequired = "auth_required"
        }

        enum Credential: Equatable, Sendable {
            case id(String), null, omitted, unreadable
        }

        let id: String
        let appKey: String
        let name: String
        /// What this connection is for, such as "Issues", when several share
        /// a name and a sign-in.
        let purpose: String?
        let account: String?
        let kind: String?
        let server: String?
        /// The Catalog package behind the connection, such as `@cortexkit/plugin-linear`.
        let plugin: String?
        let url: String?
        /// `added` for a server the person added by its address.
        let origin: String?
        let state: State
        let credential: Credential
        /// How many tools of its server wait for the person's approval.
        var waitingTools: Int
        /// The program behind a server on the computer is no longer the one the
        /// person reviewed. Only the computer itself can accept the new one.
        let programChanged: Bool
        /// The computer's own sentence about why the service can't be reached,
        /// with what to do about it: this computer's proxy, or a certificate.
        let problem: String?
        /// The reasons for the same, which the app puts into words.
        let problemCauses: Trouble.Causes?
        /// Whether Fonsos may ask the person for more access at the service.
        /// Nil where a sign-in there can't be given more.
        var asksForAccess: Bool?
        /// The open question for more access.
        var accessRequest: AccessRequest?
        /// What the plugin needs and its sign-in doesn't allow, in the
        /// computer's words. Nil if nothing is missing; empty if the computer
        /// has no words for it.
        let missingAccess: [String]?

        fileprivate enum Keys: String, CodingKey {
            case id = "connection_id", appKey = "app_key"
            case name, purpose, account, kind, server, plugin, url, origin, owner, state, credential, tools, problem, causes, change
            case startError = "start_error", asksForAccess = "ask_for_access"
            case accessRequest = "needs_access", missingAccess = "missing_access"
        }

        private struct ToolCounts: Decodable { let held: Int }
        private struct Problem: Decodable { let text: String }
        private struct Missing: Decodable { let label: String? }

        fileprivate init(_ fields: KeyedDecodingContainer<Keys>, state: String) throws {
            id = try fields.nonblank(.id)
            appKey = try fields.nonblank(.appKey)
            name = try fields.nonblank(.name)
            purpose = try? fields.nonblank(.purpose)
            account = try fields.decodeIfPresent(String.self, forKey: .account)
            kind = try? fields.decode(String.self, forKey: .kind)
            server = try? fields.nonblank(.server)
            plugin = try? fields.nonblank(.plugin)
            url = try? fields.nonblank(.url)
            origin = try? fields.nonblank(.origin)
            // `change` stands there, even if empty, from the moment the computer has read the other program.
            // An older computer only says so after it has tried to start it.
            let waitsForReview = fields.contains(.change) && (try? fields.decodeNil(forKey: .change)) == false
            programChanged = waitsForReview || (try? fields.decode(String.self, forKey: .startError)) == "server_changed"
            // New tools of a plugin from the catalog are usable at once, so a
            // count beside one is nothing for the person to answer.
            if let plugin, origin != "added", !plugin.hasPrefix("@local/") {
                waitingTools = 0
            } else {
                waitingTools = max(0, (try? fields.decode(ToolCounts.self, forKey: .tools))?.held ?? 0)
            }
            self.state = State(rawValue: state) ?? .unknown
            let words = self.state == .degraded ? (try? fields.decode(Problem.self, forKey: .problem))?.text : nil
            problem = words.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            problemCauses = self.state == .degraded ? try? fields.decode(Trouble.Causes.self, forKey: .causes) : nil
            asksForAccess = try? fields.decode(Bool.self, forKey: .asksForAccess)
            accessRequest = try? fields.decode(AccessRequest.self, forKey: .accessRequest)
            let missing = (try? fields.decode([Missing].self, forKey: .missingAccess)) ?? []
            missingAccess = missing.isEmpty ? nil : missing.compactMap(\.label)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !fields.contains(.credential) {
                credential = .omitted
            } else if try fields.decodeNil(forKey: .credential) {
                credential = .null
            } else if let value = try? fields.decode(String.self, forKey: .credential) {
                credential = .id(value)
            } else {
                // A bad new field must not hide an otherwise readable connection.
                credential = .unreadable
            }
        }

        // Keep credential identifiers out of connection diagnostics.
        var customMirror: Mirror {
            Mirror(self, children: ["id": id, "appKey": appKey, "name": name,
                                    "purpose": purpose as Any, "account": account as Any, "state": state], displayStyle: .struct)
        }
    }

    /// An open question for more access: its approval card on the same
    /// computer, and what the service said is missing, in the service's words.
    struct AccessRequest: Decodable, Equatable, Sendable {
        let cardID: String
        let scopes: [String]

        private enum Keys: String, CodingKey { case cardID = "card_id", scopes }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            cardID = try fields.nonblank(.cardID)
            scopes = (try? fields.decode([String].self, forKey: .scopes)) ?? []
        }
    }

    struct PolicyList: Decodable, Equatable, Sendable {
        let policies: [Policy]
        let rules: [Rule]
        let rulesOmitted: UInt64?
        let hasUnreadablePolicies: Bool
        let hasUnreadableRows: Bool

        private enum Keys: String, CodingKey { case policies, rules, rulesOmitted = "rules_omitted" }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            let policies = try fields.decode(ConnectionRows<Policy>.self, forKey: .policies)
            let rules = try fields.decode(ConnectionRows<Rule>.self, forKey: .rules)
            self.policies = policies.values
            self.rules = rules.values
            rulesOmitted = fields.contains(.rulesOmitted) ? try fields.decode(UInt64.self, forKey: .rulesOmitted) : nil
            hasUnreadablePolicies = policies.hasUnreadableRows
            hasUnreadableRows = hasUnreadablePolicies || rules.hasUnreadableRows
        }
    }

    struct Words: Decodable, Equatable, Sendable {
        let to: String?
        let does: String?
    }

    struct Policy: Decodable, Equatable, Sendable {
        enum Setting: Equatable, Sendable { case inherited, explicit(PolicyEffect), unknown }

        let action: String
        let title: String
        let available: Bool
        let words: Words?
        let sendsEmail: Bool
        let declaresTargets: Bool
        let supportedTargetKinds: [TargetKind]
        let setting: Setting
        let defaultEffect: PolicyEffect?
        let inForce: PolicyEffect?

        private enum Keys: String, CodingKey {
            case action, title, available, words, targets, setting
            case sendsEmail = "email_send"
            case defaultEffect = "default", inForce = "in_force"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            action = try fields.nonblank(.action)
            title = try fields.nonblank(.title)
            available = try fields.actionIsAvailable(.available)
            sendsEmail = fields.contains(.sendsEmail) ? try fields.decode(Bool.self, forKey: .sendsEmail) : false
            words = try? fields.decode(Words.self, forKey: .words)
            let kinds = try fields.decode([String].self, forKey: .targets)
            declaresTargets = !kinds.isEmpty
            supportedTargetKinds = kinds.compactMap(TargetKind.init(rawValue:))
            defaultEffect = fields.token(.defaultEffect)
            inForce = fields.token(.inForce)
            if (try? fields.decodeNil(forKey: .setting)) == true {
                setting = .inherited
            } else if let effect: PolicyEffect = fields.token(.setting) {
                setting = .explicit(effect)
            } else {
                setting = .unknown
            }
        }
    }

    enum Holder: Equatable, Sendable {
        case agent(String), anyLocal, module(String?), paired(label: String?), unknown

        fileprivate enum Keys: String, CodingKey {
            case kind, label, agentID = "agent_id", moduleID = "module_id"
        }

        init(from decoder: Decoder?, audit: Bool) {
            guard let fields = try? decoder?.container(keyedBy: Keys.self) else {
                self = .unknown
                return
            }
            switch try? fields.decode(String.self, forKey: .kind) {
            case "agent": self = (try? fields.nonblank(.agentID)).map(Self.agent) ?? .unknown
            case "any_local" where !audit: self = .anyLocal
            case "module":
                if audit { self = .module(nil) }
                else if let id = try? fields.nonblank(.moduleID) { self = .module(id) }
                else { self = .unknown }
            case "paired": self = .paired(label: audit ? nil : try? fields.nonblank(.label))
            default: self = .unknown
            }
        }
    }

    struct Rule: Decodable, Equatable, Sendable {
        enum Subject: Equatable, Sendable { case wholeAction, targeted(Target), unavailable }

        let id: String
        let action: String
        let title: String
        let available: Bool
        let words: Words?
        let effect: RuleEffect?
        let holder: Holder
        let subject: Subject
        let cardRef: String?

        private enum Keys: String, CodingKey { case id, action, title, available, words, effect, holder, target, cardRef = "card_ref" }
        private enum TargetKeys: String, CodingKey { case kind, scope, value }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            id = try fields.nonblank(.id)
            action = try fields.nonblank(.action)
            title = try fields.nonblank(.title)
            available = try fields.actionIsAvailable(.available)
            words = try? fields.decode(Words.self, forKey: .words)
            effect = fields.token(.effect)
            holder = Holder(from: try? fields.superDecoder(forKey: .holder), audit: false)
            cardRef = try fields.decodeIfPresent(String.self, forKey: .cardRef)
            if !fields.contains(.target) {
                subject = .wholeAction
            } else if let target = try? fields.nestedContainer(keyedBy: TargetKeys.self, forKey: .target),
                      let kind: TargetKind = target.token(.kind), let scope: TargetScope = target.token(.scope),
                      let value = try? target.nonblank(.value) {
                subject = .targeted(.init(kind: kind, scope: scope, value: value))
            } else {
                subject = .unavailable
            }
        }
    }

    struct AuditPage: Decodable, Equatable, Sendable {
        let entries: [AuditEntry]
        let nextCursor: UInt64?
        let hasUnreadableRows: Bool

        private enum Keys: String, CodingKey { case entries, nextCursor = "next_cursor" }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            let entries = try fields.decode(ConnectionRows<AuditEntry>.self, forKey: .entries)
            self.entries = entries.values
            hasUnreadableRows = entries.hasUnreadableRows
            nextCursor = try fields.decodeNil(forKey: .nextCursor) ? nil : fields.decode(UInt64.self, forKey: .nextCursor)
        }
    }

    struct AuditEntry: Decodable, Equatable, Sendable {
        enum Verdict: String, Sendable { case allowed, held, refused, unknown }
        enum Outcome: String, Sendable {
            case completed, failed, unknown
            case notSent = "not_sent"
        }

        let id: UInt64
        let timestampMs: UInt64
        let title: String
        let holder: Holder
        let targets: [AuditTarget]
        let verdict: Verdict
        let reasonCode: String?
        let outcome: Outcome?

        var completed: Bool { verdict == .allowed && outcome == .completed }

        private enum Keys: String, CodingKey {
            case title, holder, targets
            case id = "journal_id", timestampMs = "ts"
            case verdict = "verdict_code", reasonCode = "reason_code", outcome = "outcome_code"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            id = try fields.decode(UInt64.self, forKey: .id)
            timestampMs = try fields.decode(UInt64.self, forKey: .timestampMs)
            title = try fields.nonblank(.title)
            holder = Holder(from: try? fields.superDecoder(forKey: .holder), audit: true)
            targets = try fields.decode([AuditTarget].self, forKey: .targets)
            verdict = fields.token(.verdict) ?? .unknown
            reasonCode = try? fields.nonblank(.reasonCode)
            if !fields.contains(.outcome) || (try? fields.decodeNil(forKey: .outcome)) == true {
                outcome = nil
            } else {
                outcome = fields.token(.outcome) ?? .unknown
            }
        }
    }

    struct AuditTarget: Decodable, Equatable, Sendable {
        let kind: TargetKind?
        let value: String?
        let ruleID: String?

        private enum Keys: String, CodingKey { case kind, value, ruleID = "rule_id" }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            kind = fields.token(.kind)
            value = kind == nil ? nil : try? fields.nonblank(.value)
            ruleID = try? fields.nonblank(.ruleID)
        }
    }
}

/// A malformed row doesn't hide usable neighbors, but it does make the list incomplete.
struct ConnectionRows<Row: Decodable>: Decodable {
    private struct Element: Decodable {
        let value: Row?
        init(from decoder: Decoder) { value = try? Row(from: decoder) }
    }

    let values: [Row]
    let hasUnreadableRows: Bool

    init(from decoder: Decoder) throws {
        let elements = try decoder.singleValueContainer().decode([Element].self)
        values = elements.compactMap(\.value)
        hasUnreadableRows = values.count != elements.count
    }
}

extension KeyedDecodingContainer {
    /// Active actions omit the flag. A present but unreadable flag cannot
    /// make a saved permission look like an action the person can allow.
    fileprivate func actionIsAvailable(_ key: Key) throws -> Bool {
        contains(key) ? try decode(Bool.self, forKey: key) : true
    }

    fileprivate func nonblank(_ key: Key) throws -> String {
        let value = try decode(String.self, forKey: key)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Unexpected blank field")
        }
        return value
    }

    fileprivate func token<T: RawRepresentable>(_ key: Key) -> T? where T.RawValue == String {
        (try? decode(String.self, forKey: key)).flatMap(T.init(rawValue:))
    }
}
