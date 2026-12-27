import Foundation

/// A secret as a statement names it: which record, by name, kind and
/// incarnation.
struct SecretStatementSecret: Equatable, Sendable {
    let name: String
    let kind: String
    /// 32 lowercase hex characters.
    let incarnation: String
}

/// The delete statement a computer draws up when the person asks to delete a
/// secret (`secret.delete {name}`), read back from its bytes.
///
/// The phone signs only the statement's hash, but it reads the statement first
/// and refuses to ask for Face ID unless the statement names the secret the
/// person chose, on the computer the page is about. Otherwise a computer could
/// hand back a statement for a different secret and the person would approve
/// it without seeing it.
///
/// `v1` deletes a name kept on one computer. `v2` (`syncedTag`) deletes a
/// name the vault syncs to every computer: the v1 object plus `items`, the
/// synced versions the person reviews, and `all_computers`, which must be
/// `true` because a synced delete removes the name everywhere. A `v2` that
/// says otherwise describes a delete this build can't show the person, so it
/// is refused like any other unreadable statement.
///
/// The key set is closed, as the contract defines it: an unknown or missing
/// key means a statement this build cannot vouch for, so it is refused.
///
/// `v3` deletes a password saved on another computer and has a type of its own
/// (`SecretElsewhereDeleteStatement`). It answers a different request, so it
/// is refused here, and `v1` and `v2` are refused there.
struct SecretDeleteStatement: Equatable, Sendable {
    static let tag = "ck-secret-delete-statement/v1"
    /// The version a vault draws up for a name it syncs to every computer.
    static let syncedTag = "ck-secret-delete-statement/v2"

    /// One synced version of the name, as the vault reviewed it: the sync
    /// item that carries it and that item's version.
    struct Item: Equatable, Sendable {
        /// 32 lowercase hex characters.
        let itemID: String
        /// From 1 up.
        let version: Int64
    }

    let requestID: String
    let memberID: String
    let secret: SecretStatementSecret
    let requestExpiresAtMillis: Int64
    /// The synced versions a `v2` statement deletes on every computer, never
    /// empty; nil for a `v1` statement, whose name lives on one computer only.
    let syncedItems: [Item]?

    init(bytes: Data) throws(SecretReplyFault) {
        let root = try SecretStatementReader.object(bytes)
        // Canonical bytes only, as for the use statement: a repeated key or
        // any other spelling a lenient reader would take one way and another
        // reader another way is refused before anything is signed.
        guard SecretCanonicalJSON.encode(root) == bytes else { throw .malformed("statement") }
        guard let version = root["v"] else { throw .missing("v") }
        let synced: Bool
        switch version as? String {
        case Self.tag: synced = false
        case Self.syncedTag: synced = true
        default: throw .malformed("v")
        }
        var keys: Set<String> = ["v", "request_id", "member_id", "secret", "request_expires_at_ms"]
        if synced { keys.formUnion(["items", "all_computers"]) }
        try SecretStatementReader.requireKeys(root, keys)
        requestID = try SecretStatementReader.ulid(root, "request_id")
        memberID = try SecretStatementReader.memberID(root)
        secret = try SecretStatementReader.secret(root)
        requestExpiresAtMillis = try SecretStatementReader.integer(root, "request_expires_at_ms")
        syncedItems = synced ? try Self.items(root) : nil
    }

    /// The `items` of a `v2` or `v3` statement, after checking its
    /// `all_computers` is the JSON literal `true`.
    fileprivate static func items(_ root: [String: Any]) throws(SecretReplyFault) -> [Item] {
        try SecretStatementReader.requireTrue(root, "all_computers")
        return try Item.list(root["items"], keys: ["item_id", "version"])
    }
}

extension SecretDeleteStatement.Item {
    /// Reads a list of synced versions: at least one, and no item twice. With
    /// `keys`, each has exactly those members, as in a statement. A
    /// `secret.list` reply says more about each version, so it is read
    /// without them.
    static func list(_ value: Any?, keys: Set<String>? = nil) throws(SecretReplyFault) -> [Self] {
        guard let values = value as? [Any], !values.isEmpty else { throw .malformed("items") }
        var items: [Self] = []
        for value in values {
            guard let object = value as? [String: Any] else { throw .malformed("items") }
            if let keys { try SecretStatementReader.requireKeys(object, keys, field: "items") }
            guard let itemID = object["item_id"] as? String,
                  itemID.utf8.count == 32, itemID.utf8.allSatisfy(SecretRules.isLowercaseHex),
                  // Each sync item is reviewed at one version, so an item
                  // named twice is not a set the vault drew up.
                  !items.contains(where: { $0.itemID == itemID })
            else { throw .malformed("items") }
            let version = try SecretStatementReader.integer(object, "version")
            guard version >= 1 else { throw .malformed("items") }
            items.append(Self(itemID: itemID, version: version))
        }
        return items
    }
}

/// The delete statement for a password saved on another computer
/// (`secret.delete {name, computer, items}`), read back from its bytes as
/// strictly as `SecretDeleteStatement`.
///
/// The vault that lists the password draws it up. That vault has no record of
/// the password beyond its synced versions, so `secret` names the other
/// computer and no incarnation. `all_computers` must be `true`: the named
/// versions are removed wherever they are synced to.
struct SecretElsewhereDeleteStatement: Equatable, Sendable {
    static let tag = "ck-secret-delete-statement/v3"

    let requestID: String
    /// The vault that drew the statement up, never the password's computer.
    let memberID: String
    /// The password, with the versions in the statement's own order. The vault
    /// writes them in the ascending order of their ids.
    let password: SecretPasswordElsewhere
    let requestExpiresAtMillis: Int64

    init(bytes: Data) throws(SecretReplyFault) {
        let root = try SecretStatementReader.object(bytes)
        guard SecretCanonicalJSON.encode(root) == bytes else { throw .malformed("statement") }
        guard let version = root["v"] else { throw .missing("v") }
        guard version as? String == Self.tag else { throw .malformed("v") }
        try SecretStatementReader.requireKeys(root, [
            "v", "request_id", "member_id", "secret", "request_expires_at_ms", "items", "all_computers",
        ])
        requestID = try SecretStatementReader.ulid(root, "request_id")
        memberID = try SecretStatementReader.memberID(root)
        requestExpiresAtMillis = try SecretStatementReader.integer(root, "request_expires_at_ms")
        guard let secret = root["secret"] as? [String: Any] else { throw .malformed("secret") }
        try SecretStatementReader.requireKeys(secret, ["kind", "name", "computer"], field: "secret")
        // The name's grammar is checked here, too: a name with a character that
        // can't be seen would look like another password's.
        guard secret["kind"] as? String == SecretModule.Kind.localProgram.rawValue,
              let name = secret["name"] as? String, (try? SecretRules.validateName(name)) != nil
        else { throw .malformed("secret") }
        password = SecretPasswordElsewhere(
            memberID: try SecretStatementReader.memberID(secret, "computer"), name: name,
            items: try SecretDeleteStatement.items(root))
    }
}

/// The approval statement a computer draws up when an agent asks to use a
/// secret, read back from its bytes. The secret-use approval card reads it to
/// show the person what they are approving.
///
/// `agentID` is the asking agent's identifier, or nil when the computer had
/// none; it is never a display name, so the card looks the name up itself.
///
/// The bytes must be exactly their RFC 8785 (JCS) encoding, as the contract
/// writes every statement. The person approves what the card shows, and the
/// vault checks the hash of these very bytes, so bytes that a lenient reader
/// would take one way and another reader another way (a repeated key, extra
/// spaces, an escaped character JCS writes plainly) are refused here.
///
/// The offered durations must follow the contract too: at least one, none
/// repeated, in the order once, hour, session, permanent, and only
/// `permanent` when the coverage includes the agent's workers. A statement
/// that breaks any of these is unreadable, so the card never offers a
/// choice the vault didn't draw up.
///
/// `v1` is drawn up by the vault on the computer the
/// agent runs on. `v2` (`forwardedTag`) is drawn up by the home vault for a
/// request another computer forwarded to it: the v1 object plus
/// `asking_member_id`, the computer the agent runs on, while `member_id`
/// still names the vault that serves the grant. `v3` carries an extended scope,
/// locally or forwarded. `v4` (`fleetTag`) is drawn up by a vault whose
/// secrets are kept for the whole fleet: the v3 object, whose `use` is either
/// the v1 shape or the extended one, plus `mode: "fleet"`, never with
/// `asking_member_id`, and offering only `once`, `hour` and `session`. For a
/// saved login it can also carry `sign_in: true` (`signsIn`). Local program
/// calls use `ck-secret-local-use-statement/v1`, or `/v2` from a fleet vault.
/// Any other version is refused.
struct SecretUseStatement: Equatable, Sendable {
    static let tag = "ck-secret-use-statement/v1"
    /// The version of a statement the home vault drew up for a request
    /// another computer forwarded to it.
    static let forwardedTag = "ck-secret-use-statement/v2"
    static let extendedTag = "ck-secret-use-statement/v3"
    /// The version a vault in fleet mode draws up.
    static let fleetTag = "ck-secret-use-statement/v4"
    /// The only durations a fleet statement may offer. Any other length of
    /// grant exists in fleet mode only as a signed record, never as an answer
    /// to a statement.
    static let fleetDurations: Set<SecretModule.Duration> = [.once, .hour, .session]
    /// The coverage that reaches the asking agent's workers as well.
    static let agentAndWorkers = "agent_and_workers"

    /// The asking agent or worker, as the computer mapped it.
    struct Scope: Equatable, Sendable {
        let owner: String
        let kind: String
        let ref: String
        let epoch: Int64
    }

    /// Where the secret may be used, from the record's sealed scope.
    enum Use: Equatable, Sendable {
        /// `pathPrefix` is empty when the key covers every path.
        case apiKey(host: String, pathPrefix: String, location: String)
        case siteLogin(origin: String)
        case extended(SecretExtendedScope)
        case localProgram(SecretLocalUse)

        /// The addresses of a saved login, or nil for anything else.
        var loginOrigins: [String]? {
            switch self {
            case let .siteLogin(origin): [origin]
            case let .extended(.siteLogin(origins)): origins
            default: nil
            }
        }
    }

    let requestID: String
    /// The vault that serves the grant, and so the one `secret.approve` goes
    /// to.
    let memberID: String
    /// For a forwarded statement, the computer the agent runs on,
    /// which filed the card; nil for a local statement, whose agent runs on
    /// the vault's own computer.
    let askingMemberID: String?
    let scope: Scope
    let agentID: String?
    /// `scope` or `agent_and_workers`.
    let coverage: String
    let secret: SecretStatementSecret
    let use: Use
    /// The durations offered, narrowest first, as the contract orders them.
    let durations: [SecretModule.Duration]
    let requestExpiresAtMillis: Int64
    /// Whether a vault in fleet mode drew the statement up (`mode: "fleet"`,
    /// in the `v4` and local `v2` versions). False for every earlier version,
    /// which carries no `mode`.
    let isFleet: Bool
    /// Whether a yes also lets the computer press the website's sign-in
    /// button after it has typed the login. A statement that doesn't say so
    /// means no.
    let signsIn: Bool

    init(bytes: Data) throws(SecretReplyFault) {
        let root = try SecretStatementReader.object(bytes)
        guard SecretCanonicalJSON.encode(root) == bytes else { throw .malformed("statement") }
        let version = root["v"] as? String
        if version == SecretLocalStatement.tag || version == SecretLocalStatement.fleetTag {
            let local = try SecretLocalStatement(root: root)
            requestID = local.requestID
            memberID = local.memberID
            askingMemberID = local.askingMemberID
            scope = local.scope
            agentID = local.agentID
            coverage = local.coverage
            secret = local.identity
            use = .localProgram(local.use)
            durations = local.durations
            requestExpiresAtMillis = local.requestExpiresAtMillis
            isFleet = local.isFleet
            signsIn = false
            return
        }
        // A fleet statement is never forwarded: its key set below has no
        // `asking_member_id`, so one that carries it is refused.
        let fleet = version == Self.fleetTag
        let forwarded = try fleet ? false : SecretStatementReader.isForwarded(
            root, local: Self.tag, forwarded: Self.forwardedTag, extended: Self.extendedTag)
        var keys = SecretStatementReader.keys([
            "v", "request_id", "member_id", "scope", "agent_id", "coverage", "secret", "use",
            "durations", "request_expires_at_ms",
        ], forwarded: forwarded)
        if fleet { keys.insert("mode") }
        signsIn = fleet && root["sign_in"] != nil
        if signsIn { keys.insert("sign_in") }
        try SecretStatementReader.requireKeys(root, keys)
        if fleet { try SecretStatementReader.requireFleetMode(root) }
        // The vault leaves the member out where it means no, and only a website has a sign-in button.
        if signsIn {
            try SecretStatementReader.requireTrue(root, "sign_in")
            guard (root["secret"] as? [String: Any])?["kind"] as? String == SecretModule.Kind.siteLogin.rawValue
            else { throw .malformed("sign_in") }
        }
        isFleet = fleet
        requestID = try SecretStatementReader.ulid(root, "request_id")
        memberID = try SecretStatementReader.memberID(root)
        askingMemberID = try SecretStatementReader.askingMemberID(root, forwarded: forwarded, memberID: memberID)

        guard let scope = root["scope"] as? [String: Any] else { throw .malformed("scope") }
        try SecretStatementReader.requireKeys(scope, ["owner", "kind", "ref", "epoch"], field: "scope")
        guard let owner = scope["owner"] as? String, let kind = scope["kind"] as? String,
              let ref = scope["ref"] as? String
        else { throw .malformed("scope") }
        self.scope = Scope(
            owner: owner, kind: kind, ref: ref,
            epoch: try SecretStatementReader.integer(scope, "epoch"))

        // Present and null when the computer's stamp names no agent.
        switch root["agent_id"] {
        case is NSNull: agentID = nil
        case let text as String where !text.isEmpty: agentID = text
        default: throw .malformed("agent_id")
        }
        guard let coverage = root["coverage"] as? String else { throw .malformed("coverage") }
        self.coverage = coverage
        secret = try SecretStatementReader.secret(root)

        guard let use = root["use"] as? [String: Any] else { throw .malformed("use") }
        // v3 always carries the extended scope. v4 carries whichever shape
        // the record has: the extended one names `rules` or `origins`, which
        // the v1 shape never does, and each shape's key set is checked whole.
        let extended = version == Self.extendedTag
            || (fleet && (use.keys.contains("rules") || use.keys.contains("origins")))
        if extended {
            try SecretStatementReader.requireReadableLocation(use, kind: secret.kind)
            self.use = .extended(try SecretExtendedScope(emitted: use, kind: secret.kind))
        } else {
            switch secret.kind {
            case SecretModule.Kind.agentAPIKey.rawValue:
                try SecretStatementReader.requireKeys(use, ["host", "path_prefix", "location"], field: "use")
                guard let host = use["host"] as? String, SecretHostGrammar.isExactHost(host),
                      let prefix = use["path_prefix"] as? String, SecretHostGrammar.isPathPrefix(prefix),
                      let location = use["location"] as? String
                else { throw .malformed("use") }
                try SecretStatementReader.requireReadableLocation(use, kind: secret.kind)
                self.use = .apiKey(host: host, pathPrefix: prefix, location: location)
            case SecretModule.Kind.siteLogin.rawValue:
                try SecretStatementReader.requireKeys(use, ["origin"], field: "use")
                guard let origin = use["origin"] as? String, SecretHostGrammar.isLoginOrigin(origin)
                else { throw .malformed("use") }
                self.use = .siteLogin(origin: origin)
            default:
                throw .malformed("secret.kind")
            }
        }

        guard let offered = root["durations"] as? [String], !offered.isEmpty else {
            throw .malformed("durations")
        }
        var durations: [SecretModule.Duration] = []
        var lastRank = -1
        for text in offered {
            // `none` is a delete's duration and is never offered for a use;
            // its missing rank refuses it here.
            guard let duration = SecretModule.Duration(rawValue: text),
                  let rank = duration.safetyRank,
                  // Strictly rising, which refuses a repeat and any other order.
                  rank > lastRank
            else { throw .malformed("durations") }
            lastRank = rank
            durations.append(duration)
        }
        // A grant that covers the agent's workers is offered only for good.
        if coverage == Self.agentAndWorkers, durations != [.permanent] {
            throw .malformed("durations")
        }
        // A fleet vault offers nothing longer than a session, so a fleet
        // statement offering `hour` or `permanent` is not the vault's.
        if fleet, !durations.allSatisfy(Self.fleetDurations.contains) {
            throw .malformed("durations")
        }
        self.durations = durations
        requestExpiresAtMillis = try SecretStatementReader.integer(root, "request_expires_at_ms")
    }
}

/// One installed version of a flow, as the vault and Cingulate name it: the
/// flow's id, its version number, the hash of its code and the install it
/// belongs to. A flow grant is held by exactly this identity.
struct SecretFlowIdentity: Equatable, Sendable {
    let flowID: String
    let version: Int64
    /// 64 lowercase hex characters.
    let codeHash: String
    let installID: String

    /// Reads the identity object strictly, as the vault's contract writes it:
    /// exactly `{flow_id, version, code_hash, install_id}`, ids of 1 to 256
    /// printable ASCII bytes, a version from 1 to 2^53 − 1 and a hash of 64
    /// lowercase hex characters. The card's `flow_identity` and each
    /// statement's `flow` are read by this one function, so the two can be
    /// compared field by field.
    init(object value: Any?) throws(SecretReplyFault) {
        guard let object = value as? [String: Any] else { throw .malformed("flow") }
        try SecretStatementReader.requireKeys(object, ["flow_id", "version", "code_hash", "install_id"], field: "flow")
        guard let flowID = object["flow_id"] as? String, Self.isPrintableID(flowID),
              let installID = object["install_id"] as? String, Self.isPrintableID(installID),
              let codeHash = object["code_hash"] as? String,
              codeHash.utf8.count == 64, codeHash.utf8.allSatisfy(SecretRules.isLowercaseHex)
        else { throw .malformed("flow") }
        let version = try SecretStatementReader.integer(object, "version")
        guard version >= 1 else { throw .malformed("version") }
        self.flowID = flowID
        self.version = version
        self.codeHash = codeHash
        self.installID = installID
    }

    /// 1 to 256 bytes, each a printable ASCII character (space through `~`).
    private static func isPrintableID(_ text: String) -> Bool {
        (1...256).contains(text.utf8.count) && text.utf8.allSatisfy { (0x20...0x7e).contains($0) }
    }
}

/// The approval statement a computer draws up for a flow install, read back
/// from the exact bytes the vault hashed. Its one duration is `version`.
///
/// An agent secret may be served by another computer's vault, with
/// `asking_member_id` naming the computer the flow is installed on. A saved-key
/// or connection statement comes from the installing computer's own vault.
struct SecretFlowStatement: Equatable, Sendable {
    static let tag = "ck-secret-flow-statement/v1"
    /// The version of a statement the home vault drew up for a request
    /// another computer forwarded to it.
    static let forwardedTag = "ck-secret-flow-statement/v2"
    static let extendedTag = "ck-secret-flow-statement/v3"
    static let credentialTag = "ck-secret-flow-credential-statement/v1"
    static let fleetCredentialTag = "ck-secret-flow-credential-statement/v2"
    static let connectTag = "ck-secret-flow-connect-statement/v1"
    static let fleetConnectTag = "ck-secret-flow-connect-statement/v2"

    enum Entry: Equatable, Sendable {
        case secret(SecretStatementSecret)
        case credential(id: String, incarnation: String, name: String)
        case connect(connectRef: String, name: String, provider: String)

        var name: String {
            switch self {
            case let .secret(secret): secret.name
            case let .credential(_, _, name), let .connect(_, name, _): name
            }
        }
    }

    /// Where the entry may be used, as signed by the vault.
    enum Use: Equatable, Sendable {
        /// A key covering every path signs an empty `pathPrefix` for an agent
        /// secret or `/` for a saved key or connection. Methods are sorted and distinct.
        case apiKey(host: String, pathPrefix: String, location: String, methods: [String])
        case siteLogin(origin: String)
        case extended(scope: SecretExtendedScope, methods: [String])
    }

    let requestID: String
    /// The vault that serves the grant, and so the one `secret.approve` goes
    /// to.
    let memberID: String
    /// For a forwarded statement, the computer the flow is installed
    /// on, which filed the card; nil for a local statement.
    let askingMemberID: String?
    let flow: SecretFlowIdentity
    let entry: Entry
    let isFleetEntry: Bool
    var isConnectionEntry: Bool {
        switch entry {
        case .connect, .credential: true
        case .secret: false
        }
    }
    let use: Use
    let requestExpiresAtMillis: Int64

    init(bytes: Data) throws(SecretReplyFault) {
        let root = try SecretStatementReader.object(bytes)
        guard SecretCanonicalJSON.encode(root) == bytes else { throw .malformed("statement") }
        let tag = root["v"] as? String
        let entryKey: String
        let forwarded: Bool
        switch tag {
        case Self.credentialTag, Self.fleetCredentialTag:
            entryKey = "credential"
            forwarded = false
        case Self.connectTag, Self.fleetConnectTag:
            entryKey = "connect"
            forwarded = false
        default:
            entryKey = "secret"
            forwarded = try SecretStatementReader.isForwarded(
                root, local: Self.tag, forwarded: Self.forwardedTag, extended: Self.extendedTag)
        }
        isFleetEntry = tag == Self.fleetConnectTag || tag == Self.fleetCredentialTag
        var members = SecretStatementReader.keys([
            "v", "request_id", "member_id", "flow", entryKey, "use", "durations", "request_expires_at_ms",
        ], forwarded: forwarded)
        if isFleetEntry {
            members.insert("mode")
            guard root["mode"] as? String == SecretHomeAnswer.fleetMode else { throw .malformed("mode") }
        }
        try SecretStatementReader.requireKeys(root, members)
        requestID = try SecretStatementReader.ulid(root, "request_id")
        memberID = try SecretStatementReader.memberID(root)
        askingMemberID = try SecretStatementReader.askingMemberID(root, forwarded: forwarded, memberID: memberID)
        flow = try SecretFlowIdentity(object: root["flow"])
        switch tag {
        case Self.credentialTag, Self.fleetCredentialTag: entry = try Self.credential(root[entryKey])
        case Self.connectTag, Self.fleetConnectTag: entry = try Self.connect(root[entryKey])
        default: entry = .secret(try SecretStatementReader.secret(root))
        }

        guard let use = root["use"] as? [String: Any] else { throw .malformed("use") }
        switch entry {
        case .credential, .connect:
            // These statement tags are reserved as flow IDs on entry requests.
            guard ![Self.credentialTag, Self.fleetCredentialTag, Self.connectTag, Self.fleetConnectTag].contains(flow.flowID)
            else { throw .malformed("flow") }
            self.use = try Self.apiKeyUse(use, entry: entry)
        case let .secret(secret) where tag == Self.extendedTag:
            try SecretStatementReader.requireReadableLocation(use, kind: secret.kind)
            var scope = use
            let methods: [String]
            if secret.kind == SecretModule.Kind.agentAPIKey.rawValue {
                guard let values = scope.removeValue(forKey: "methods") as? [String], Self.areMethods(values)
                else { throw .malformed("methods") }
                methods = values
            } else { methods = [] }
            self.use = .extended(scope: try SecretExtendedScope(emitted: scope, kind: secret.kind), methods: methods)
        case let .secret(secret):
            switch secret.kind {
            case SecretModule.Kind.agentAPIKey.rawValue:
                self.use = try Self.apiKeyUse(use, entry: entry)
            case SecretModule.Kind.siteLogin.rawValue:
                // A login carries no methods.
                try SecretStatementReader.requireKeys(use, ["origin"], field: "use")
                guard let origin = use["origin"] as? String, SecretHostGrammar.isLoginOrigin(origin)
                else { throw .malformed("use") }
                self.use = .siteLogin(origin: origin)
            default:
                throw .malformed("secret.kind")
            }
        }

        // Exactly `["version"]`: a flow grant lasts for the installed version,
        // and no other length may be signed for one.
        guard let durations = root["durations"] as? [String],
              durations == [SecretModule.Duration.version.rawValue]
        else { throw .malformed("durations") }
        requestExpiresAtMillis = try SecretStatementReader.integer(root, "request_expires_at_ms")
    }

    private static func credential(_ value: Any?) throws(SecretReplyFault) -> Entry {
        guard let object = value as? [String: Any] else { throw .malformed("credential") }
        try SecretStatementReader.requireKeys(object, ["id", "incarnation", "name"], field: "credential")
        // Keep the vault's bytes. Only the card escapes the ID for display.
        guard let id = object["id"] as? String, !id.isEmpty,
              let incarnation = object["incarnation"] as? String,
              let name = object["name"] as? String, (try? SecretRules.validateName(name)) != nil
        else { throw .malformed("credential") }
        return .credential(id: id, incarnation: incarnation, name: name)
    }

    private static func connect(_ value: Any?) throws(SecretReplyFault) -> Entry {
        guard let object = value as? [String: Any] else { throw .malformed("connect") }
        try SecretStatementReader.requireKeys(object, ["connect_ref", "name", "provider"], field: "connect")
        guard let connectRef = object["connect_ref"] as? String,
              (1...128).contains(connectRef.utf8.count),
              connectRef.utf8.allSatisfy({ isCatalogKeyByte($0) || (0x41...0x5a).contains($0) || $0 == UInt8(ascii: ":") }),
              let name = object["name"] as? String, (try? SecretRules.validateName(name)) != nil,
              let provider = object["provider"] as? String, (1...64).contains(provider.utf8.count),
              provider.utf8.allSatisfy(isCatalogKeyByte)
        else { throw .malformed("connect") }
        return .connect(connectRef: connectRef, name: name, provider: provider)
    }

    private static func isCatalogKeyByte(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x61...0x7a).contains(byte) || "._-".utf8.contains(byte)
    }

    private static func apiKeyUse(_ use: [String: Any], entry: Entry) throws(SecretReplyFault) -> Use {
        try SecretStatementReader.requireKeys(use, ["host", "path_prefix", "location", "methods"], field: "use")
        guard let host = use["host"] as? String, SecretHostGrammar.isExactHost(host),
              let prefix = use["path_prefix"] as? String,
              let wireLocation = use["location"] as? String, let location = try? SecretLocation(wire: wireLocation),
              let methods = use["methods"] as? [String], areMethods(methods)
        else { throw .malformed("use") }

        switch entry {
        case .secret:
            guard SecretHostGrammar.isPathPrefix(prefix) else { throw .malformed("use") }
        case .credential, .connect:
            // Entry grants sign an HTTP path, including `/` for the whole host.
            // The vault enforces any catalog-specific method and path limits.
            guard (prefix == "/" || (!prefix.isEmpty && SecretHostGrammar.isPathPrefix(prefix))), methods.count <= 5
            else { throw .malformed("use") }
            switch location {
            case .authorizationBearer, .header: break
            case .authorizationBasic, .query, .jsonPointer: throw .malformed("use")
            }
        }
        return .apiKey(host: host, pathPrefix: prefix, location: wireLocation, methods: methods)
    }

    /// A non-empty list of 1 to 16 uppercase ASCII letters each, strictly
    /// ascending, which is how the vault stores and signs it: sorted and
    /// without repeats.
    private static func areMethods(_ methods: [String]) -> Bool {
        guard !methods.isEmpty else { return false }
        for (index, method) in methods.enumerated() {
            guard (1...16).contains(method.utf8.count), method.utf8.allSatisfy({ (0x41...0x5a).contains($0) })
            else { return false }
            if index > 0, !(methods[index - 1] < method) { return false }
        }
        return true
    }
}

/// The paired computers as their vaults name them, so an approval statement
/// can be matched to the computer whose vault serves it.
///
/// A vault names a computer by its member id: `fed-computer:` and the first
/// sixteen bytes of the SHA-256 of the computer's 32-byte static public key,
/// in lowercase hex (`memberID(computerID:)`). Only that key identifies a
/// computer; a machine id or a name never does.
struct SecretVaultMembers: Equatable, Sendable {
    /// Each paired computer's member id, by its index into the card store's
    /// computers, or nil for a computer whose key isn't known.
    let memberIDs: [String?]

    /// The member id of the computer whose pinned static public key is
    /// `computerID` (`PairedComputer.id`, the key in hex), or nil when that
    /// isn't a whole 32-byte key.
    static func memberID(computerID: String?) -> String? {
        guard let computerID, let key = HexEncoding.decode(computerID), key.count == 32 else { return nil }
        return "fed-computer:" + FedManagementClient.localDiscoveryFingerprint(key)
    }

    /// The one paired computer named `memberID`, or nil when none is, or when
    /// more than one is and so the id can't say which.
    func computer(named memberID: String) -> Int? {
        let matches = memberIDs.indices.filter { memberIDs[$0] == memberID }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The computer whose vault serves the approval a statement describes,
    /// on a card the computer at `cardComputer` filed; nil when the statement
    /// must be refused.
    ///
    /// `memberID` must name a paired computer. A local statement
    /// (`askingMemberID` nil) must name the card's own computer, since only
    /// a forwarded request is served elsewhere. A forwarded one must name the
    /// card's computer as its asker, and another computer as its vault.
    func vaultComputer(memberID: String, askingMemberID: String?, cardComputer: Int) -> Int? {
        guard let vault = computer(named: memberID) else { return nil }
        if let askingMemberID {
            guard computer(named: askingMemberID) == cardComputer, vault != cardComputer else { return nil }
        } else {
            guard vault == cardComputer else { return nil }
        }
        return vault
    }
}

/// One computer's answer to `secret.home`: whether that computer is the one
/// keeping the account's agent secrets, the member id it named for the home,
/// if any, and the vault's `mode`.
///
/// The id is kept as the computer sent it, and only `memberID(of:)` turns it
/// into a computer of this phone's own; naming a computer this phone knows no
/// key for is the caller's business, not the decoder's.
struct SecretHomeAnswer: Equatable, Sendable {
    /// True when the answering computer keeps the secrets itself.
    let isHome: Bool
    /// The home's member id as the answer named it, or nil when it named none.
    let namedMemberID: String?
    /// The vault's `mode` as it sent it, or nil when it sent none. A vault
    /// that switched to fleet permissions says `"fleet"`; every other value,
    /// including one this build doesn't know, and no value at all mean the
    /// vault still forwards to one home.
    let mode: String?

    init(isHome: Bool, namedMemberID: String?, mode: String? = nil) {
        self.isHome = isHome
        self.namedMemberID = namedMemberID
        self.mode = mode
    }

    /// The `mode` a vault that switched to fleet permissions states.
    static let fleetMode = "fleet"

    /// True when the answering vault has switched to fleet permissions and
    /// keeps the secrets itself. Every such vault lists and changes the same
    /// fleet permissions, so several of them answering is not a conflict.
    var isFleetHome: Bool { isHome && mode == Self.fleetMode }

    /// The member id of the computer that keeps the secrets, as far as this
    /// answer knows: the one it named, or the answering computer's own when it
    /// is the home and named none (a computer that never joined a federation
    /// keeps its own secrets).
    func memberID(of answering: String?) -> String? {
        if let namedMemberID { return namedMemberID }
        return isHome ? answering : nil
    }
}

/// The strict reading every statement shares.
enum SecretStatementReader {
    /// A signing card must be able to describe the key's placement exactly.
    static func requireReadableLocation(_ use: [String: Any], kind: String) throws(SecretReplyFault) {
        guard kind == SecretModule.Kind.agentAPIKey.rawValue else { return }
        guard let wire = use["location"] as? String, (try? SecretLocation(wire: wire)) != nil
        else { throw .malformed("use") }
    }

    static func object(_ bytes: Data) throws(SecretReplyFault) -> [String: Any] {
        guard let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw .notAnObject
        }
        return root
    }

    /// Exactly `keys`, no more and no fewer.
    static func requireKeys(
        _ object: [String: Any], _ keys: Set<String>, field: String = "statement"
    ) throws(SecretReplyFault) {
        let present = Set(object.keys)
        if let missing = keys.subtracting(present).sorted().first { throw .missing(missing) }
        guard present.isSubset(of: keys) else { throw .malformed(field) }
    }

    static func ulid(_ object: [String: Any], _ key: String) throws(SecretReplyFault) -> String {
        guard let text = object[key] as? String, CrockfordULID.isCanonical(text) else {
            throw .malformed(key)
        }
        return text
    }

    static func memberID(_ object: [String: Any], _ key: String = "member_id") throws(SecretReplyFault) -> String {
        guard let text = object[key] as? String,
              (try? SecretRules.validateMemberID(text)) != nil
        else { throw .malformed(key) }
        return text
    }

    /// Whether a use or flow statement is the forwarded version (`forwarded`)
    /// rather than the local one (`local`). A missing `v` is missing, and any
    /// other value is a version this build can't read.
    static func isForwarded(
        _ object: [String: Any], local: String, forwarded: String, extended: String
    ) throws(SecretReplyFault) -> Bool {
        guard let value = object["v"] else { throw .missing("v") }
        switch value as? String {
        case local: return false
        case forwarded: return true
        case extended: return object.keys.contains("asking_member_id")
        default: throw .malformed("v")
        }
    }

    /// The `mode` a fleet statement names.
    static let fleetMode = "fleet"

    /// A fleet statement's `mode`, which must be exactly `fleet`. Its
    /// presence is the key set's business.
    static func requireFleetMode(_ object: [String: Any]) throws(SecretReplyFault) {
        guard object["mode"] as? String == fleetMode else { throw .malformed("mode") }
    }

    /// The member must be the JSON literal `true`: `1` would read as true through NSNumber.
    static func requireTrue(_ object: [String: Any], _ key: String) throws(SecretReplyFault) {
        guard let value = object[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID(), value.boolValue
        else { throw .malformed(key) }
    }

    /// A version's key set: the local statement's `keys`, plus
    /// `asking_member_id` for the forwarded version.
    static func keys(_ keys: Set<String>, forwarded: Bool) -> Set<String> {
        forwarded ? keys.union(["asking_member_id"]) : keys
    }

    /// A forwarded statement's `asking_member_id`, or nil for a local one
    /// (whose key set has already refused the key). The home vault never
    /// forwards a request to itself, so an asker that is the serving vault
    /// is refused.
    static func askingMemberID(
        _ object: [String: Any], forwarded: Bool, memberID: String
    ) throws(SecretReplyFault) -> String? {
        guard forwarded else { return nil }
        let asking = try self.memberID(object, "asking_member_id")
        guard asking != memberID else { throw .malformed("asking_member_id") }
        return asking
    }

    static func secret(_ object: [String: Any]) throws(SecretReplyFault) -> SecretStatementSecret {
        guard let secret = object["secret"] as? [String: Any] else { throw .malformed("secret") }
        try requireKeys(secret, ["name", "kind", "incarnation"], field: "secret")
        guard let name = secret["name"] as? String, let kind = secret["kind"] as? String,
              let incarnation = secret["incarnation"] as? String,
              incarnation.utf8.count == 32, incarnation.utf8.allSatisfy(SecretRules.isLowercaseHex)
        else { throw .malformed("secret") }
        return SecretStatementSecret(name: name, kind: kind, incarnation: incarnation)
    }

    /// A JSON integer: a number that is not a float, not a boolean, and fits
    /// the contract's 2^53 − 1 bound.
    static func integer(_ object: [String: Any], _ key: String) throws(SecretReplyFault) -> Int64 {
        guard let number = object[key] as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(number),
              number.int64Value >= 0, number.int64Value <= 9_007_199_254_740_991
        else { throw .malformed(key) }
        return number.int64Value
    }
}

/// RFC 8785 (JCS) serialization for the values a statement can hold: objects,
/// arrays, strings, integers, booleans and null.
///
/// Used only to check that statement bytes are already canonical, by encoding
/// what was parsed and comparing. A float has no place in a statement, so a
/// value holding one encodes to nil and is refused rather than formatted.
enum SecretCanonicalJSON {
    static func encode(_ value: Any) -> Data? {
        var out = Data()
        guard append(value, to: &out) else { return nil }
        return out
    }

    private static func append(_ value: Any, to out: inout Data) -> Bool {
        switch value {
        case is NSNull:
            out.append(contentsOf: "null".utf8)
        case let text as String:
            appendString(text, to: &out)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                out.append(contentsOf: (number.boolValue ? "true" : "false").utf8)
            } else if CFNumberIsFloatType(number) {
                return false
            } else {
                out.append(contentsOf: String(number.int64Value).utf8)
            }
        case let array as [Any]:
            out.append(0x5b)  // [
            for (index, element) in array.enumerated() {
                if index > 0 { out.append(0x2c) }
                guard append(element, to: &out) else { return false }
            }
            out.append(0x5d)  // ]
        case let object as [String: Any]:
            // JCS orders keys by their UTF-16 code units.
            let keys = object.keys.sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
            out.append(0x7b)  // {
            for (index, key) in keys.enumerated() {
                if index > 0 { out.append(0x2c) }
                appendString(key, to: &out)
                out.append(0x3a)  // :
                guard let element = object[key], append(element, to: &out) else { return false }
            }
            out.append(0x7d)  // }
        default:
            return false
        }
        return true
    }

    /// A string as JCS writes it: the two-character escapes JSON defines,
    /// `\u00xx` in lowercase hex for any other control character, and every
    /// other character as its own UTF-8 bytes.
    private static func appendString(_ text: String, to out: inout Data) {
        out.append(0x22)
        for byte in text.utf8 {
            switch byte {
            case 0x22: out.append(contentsOf: "\\\"".utf8)
            case 0x5c: out.append(contentsOf: "\\\\".utf8)
            case 0x08: out.append(contentsOf: "\\b".utf8)
            case 0x0c: out.append(contentsOf: "\\f".utf8)
            case 0x0a: out.append(contentsOf: "\\n".utf8)
            case 0x0d: out.append(contentsOf: "\\r".utf8)
            case 0x09: out.append(contentsOf: "\\t".utf8)
            case 0x00..<0x20: out.append(contentsOf: String(format: "\\u%04x", byte).utf8)
            default: out.append(byte)
            }
        }
        out.append(0x22)
    }
}
