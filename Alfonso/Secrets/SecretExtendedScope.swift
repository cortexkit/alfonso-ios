import Foundation

/// A host, its port and its literal path prefix. An empty prefix means every
/// path, as emitted by the vault; deposit requests omit it instead.
struct SecretHostRule: Equatable, Hashable, Sendable {
    /// The port of a rule that names none.
    static let usualPort = 443
    static let ports = 1...65_535

    /// A name, or an IP address in the vault's spelling, without brackets.
    let host: String
    let pathPrefix: String
    /// Nil for 443, which the vault neither stores nor sends.
    let port: Int?

    init(host: String, pathPrefix: String = "", port: Int? = nil) {
        self.host = host
        self.pathPrefix = pathPrefix
        self.port = port == Self.usualPort ? nil : port
    }

    /// The `port` beside `host` in something the vault sent, nil when there is
    /// none. Any other value is refused and never read as 443: a rule shown
    /// without its port would say something else than what is allowed.
    static func emittedPort(_ object: [String: Any]) throws(SecretReplyFault) -> Int? {
        guard object.keys.contains("port") else { return nil }
        let port = try SecretStatementReader.integer(object, "port")
        guard let port = Int(exactly: port), ports.contains(port), port != usualPort else { throw .malformed("port") }
        return port
    }

    var input: [String: any Sendable] {
        var value: [String: any Sendable] = ["host": host]
        if !pathPrefix.isEmpty { value["path_prefix"] = pathPrefix }
        if let port { value["port"] = port }
        return value
    }

    /// `<host>[:<port>]` for a person. Brackets keep an IPv6 address apart from
    /// its port; they never stand in data.
    var address: String {
        (host.utf8.contains(UInt8(ascii: ":")) ? "[\(host)]" : host) + (port.map { ":\($0)" } ?? "")
    }

    /// The whole rule for a person.
    var display: String { address + pathPrefix }

    /// One host without a wildcard, the only rule the vault shows outside `rules`.
    var isExact: Bool { !host.utf8.contains(0x2A) }

    var wildcardExplanation: String? {
        guard host.hasPrefix("*.") else { return nil }
        return "Covers any one name directly under \(host.dropFirst(2))."
    }

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        guard lhs.host.utf8.elementsEqual(rhs.host.utf8) else {
            return lhs.host.utf8.lexicographicallyPrecedes(rhs.host.utf8)
        }
        guard lhs.pathPrefix.utf8.elementsEqual(rhs.pathPrefix.utf8) else {
            return lhs.pathPrefix.utf8.lexicographicallyPrecedes(rhs.pathPrefix.utf8)
        }
        return lhs.port ?? usualPort < rhs.port ?? usualPort
    }

    /// Checks wildcard placement in secret-deposit input without parsing host grammar.
    static func hasValidWildcard(_ host: String) -> Bool {
        let bytes = host.utf8
        return !bytes.contains(0x2A)
            || (bytes.starts(with: [0x2A, 0x2E]) && bytes.count > 2 && !bytes.dropFirst(2).contains(0x2A))
    }
}

/// A shared reader for vault approval statements and secret listings.
/// Reading validates the stored grammar without attempting to match a destination.
enum SecretExtendedScope: Equatable, Sendable {
    case apiKey(rules: [SecretHostRule], location: String)
    case siteLogin(origins: [String])

    init(emitted object: [String: Any], kind: String) throws(SecretReplyFault) {
        switch kind {
        case SecretModule.Kind.agentAPIKey.rawValue:
            guard Set(object.keys) == ["rules", "location"],
                  let values = object["rules"] as? [[String: Any]], (1...8).contains(values.count),
                  let location = object["location"] as? String, !location.isEmpty
            else { throw .malformed("use") }
            var rules: [SecretHostRule] = []
            for value in values {
                guard Set(value.keys).subtracting(["port"]) == ["host", "path_prefix"],
                      let host = value["host"] as? String,
                      SecretHostGrammar.isExactHost(host) || SecretHostGrammar.isWildcardHost(host)
                        || SecretHostGrammar.isAddress(host),
                      let prefix = value["path_prefix"] as? String, SecretHostGrammar.isPathPrefix(prefix)
                else { throw .malformed("rules") }
                let rule = SecretHostRule(host: host, pathPrefix: prefix, port: try SecretHostRule.emittedPort(value))
                if let previous = rules.last, !SecretHostRule.precedes(previous, rule) {
                    throw .malformed("rules")
                }
                rules.append(rule)
            }
            guard rules.count > 1 || rules[0].host.utf8.starts(with: [0x2A, 0x2E]) else { throw .malformed("rules") }
            self = .apiKey(rules: rules, location: location)
        case SecretModule.Kind.siteLogin.rawValue:
            guard Set(object.keys) == ["origins"],
                  let origins = object["origins"] as? [String], (2...4).contains(origins.count),
                  origins.allSatisfy(SecretHostGrammar.isLoginOrigin)
            else { throw .malformed("origins") }
            // An explicit default port does not make the origin distinct.
            let withoutDefaultPort = origins.map { origin -> Data in
                let bytes = Array(origin.utf8)
                return Data(bytes.suffix(4).elementsEqual(":443".utf8) ? bytes.dropLast(4) : bytes[...])
            }
            guard Set(withoutDefaultPort).count == origins.count else { throw .malformed("origins") }
            for index in 1..<origins.count {
                guard origins[index - 1].utf8.lexicographicallyPrecedes(origins[index].utf8) else {
                    throw .malformed("origins")
                }
            }
            self = .siteLogin(origins: origins)
        default: throw .malformed("secret.kind")
        }
    }

    var aadFields: [Data] {
        switch self {
        case let .apiKey(rules, location):
            return [Data(String(rules.count).utf8)] + rules.flatMap {
                [Data($0.host.utf8), Data($0.pathPrefix.utf8)] + ($0.port.map { [Data(String($0).utf8)] } ?? [])
            } + [Data(location.utf8)]
        case let .siteLogin(origins):
            return [Data(String(origins.count).utf8)] + origins.map { Data($0.utf8) }
        }
    }

    func validateInput() throws(SecretFault) {
        switch self {
        case let .apiKey(rules, _):
            guard (1...8).contains(rules.count),
                  rules.count > 1 || !rules[0].isExact || rules[0].port != nil,
                  rules.allSatisfy({ !$0.host.isEmpty && SecretHostRule.hasValidWildcard($0.host) }),
                  Set(rules.map { [Data($0.host.utf8), Data($0.pathPrefix.utf8), Data(String($0.port ?? 0).utf8)] }).count == rules.count
            else { throw .hostEntriesInvalid }
            for rule in rules { try SecretRules.validateAddress(in: rule.host) }
        case let .siteLogin(origins):
            guard (2...4).contains(origins.count),
                  origins.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0x2A) }),
                  Set(origins.map { Data($0.utf8) }).count == origins.count
            else { throw .siteEntriesInvalid }
        }
    }

    var useLines: [String] {
        let signIn = SecretPresentation.basicSignInLines(.extended(self))
        if !signIn.isEmpty { return signIn }
        switch self {
        case let .apiKey(rules, location):
            return rules.flatMap { rule in
                [rule.display] + (rule.wildcardExplanation.map { [$0] } ?? [])
            } + [SecretPresentation.locationLine(location)]
        case let .siteLogin(origins): return origins
        }
    }
}

extension SecretScope {
    var extended: SecretExtendedScope? {
        if case let .extended(scope) = self { scope } else { nil }
    }

    var isExtended: Bool {
        if case .localProgram = self { return true }
        return extended != nil
    }

    /// Whether an API key's rule names a port or an IP address, which not every
    /// computer can save.
    var namesPortOrAddress: Bool {
        switch self {
        case let .apiKey(host, _, _): SecretAddress(host) != nil
        case let .extended(.apiKey(rules, _)): rules.contains { $0.port != nil || SecretAddress($0.host) != nil }
        case .siteLogin, .extended(.siteLogin), .localProgram: false
        }
    }

    /// A single exact entry retains the legacy shape and associated data, which
    /// have no place for a port: with one it goes the way of several entries. No
    /// entry is sorted or normalized here: the deposit authenticates the entered order.
    static func apiKey(rules: [SecretHostRule], location: SecretLocation) -> Self {
        if rules.count == 1, rules[0].isExact, rules[0].port == nil {
            return .apiKey(host: rules[0].host,
                           pathPrefix: rules[0].pathPrefix.isEmpty ? nil : rules[0].pathPrefix,
                           location: location)
        }
        return .extended(.apiKey(rules: rules, location: location.wire))
    }

    static func siteLogin(origins: [String]) -> Self {
        if origins.count == 1 { return .siteLogin(origin: origins[0]) }
        return .extended(.siteLogin(origins: origins))
    }
}

/// The extended deposit's array fields, alongside the unchanged string fields
/// and sealed deposit envelope. Legacy deposits continue to encode their old dictionary.
struct SecretExtendedDepositRequest: Sendable {
    let fields: [String: String]
    let scope: SecretExtendedScope

    var params: [String: any Sendable] {
        var params = fields.mapValues { $0 as any Sendable }
        switch scope {
        case let .apiKey(rules, location):
            params["rules"] = rules.map(\.input)
            params["location"] = location
        case let .siteLogin(origins):
            params["origins"] = origins
        }
        return params
    }
}

extension SecretMaterial {
    var kind: SecretModule.Kind {
        switch self {
        case .apiKey: .agentAPIKey
        case .siteLogin: .siteLogin
        case .sudoPassword: .localProgram
        }
    }
}
