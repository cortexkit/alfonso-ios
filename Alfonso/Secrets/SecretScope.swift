import Foundation

/// Where a secret may be used, as the vault stores and re-derives it.
///
/// The scope is part of the deposit's AAD and of the approval statement the
/// computer drew up, so a scope the phone validates differently from the vault
/// produces a deposit the vault cannot open or an approval the vault refuses.
/// Legacy validation is retained byte for byte. Extended scopes leave grammar
/// to the vault. Errors never carry the value, so a refusal can be shown without echoing a host or a
/// header name into a log.
enum SecretScope: Equatable, Sendable {
    /// An API key, used on one host, optionally under one path prefix, in the
    /// one place the computer will put it.
    case apiKey(host: String, pathPrefix: String?, location: SecretLocation)
    /// A site login for one https origin.
    case siteLogin(origin: String)
    case extended(SecretExtendedScope)
    case localProgram(SecretLocalProgramScope)

    var kind: SecretModule.Kind {
        switch self {
        case .apiKey: .agentAPIKey
        case .siteLogin: .siteLogin
        case .localProgram: .localProgram
        case let .extended(scope):
            switch scope {
            case .apiKey: .agentAPIKey
            case .siteLogin: .siteLogin
            }
        }
    }

    /// The scope's fields as the AAD frames them: host, path prefix or empty,
    /// location; or origin alone.
    var aadFields: [Data] {
        switch self {
        case let .apiKey(host, pathPrefix, location):
            [Data(host.utf8), Data((pathPrefix ?? "").utf8), Data(location.wire.utf8)]
        case let .siteLogin(origin):
            [Data(origin.utf8)]
        case let .extended(scope): scope.aadFields
        case let .localProgram(scope): scope.aadFields
        }
    }

    /// The `secret.deposit` keys this scope adds, exactly: no key for a value it
    /// does not carry (a site login has no `host`).
    var requestKeys: [String: String] {
        switch self {
        case let .apiKey(host, pathPrefix, location):
            var keys = ["host": host, "location": location.wire]
            if let pathPrefix { keys["path_prefix"] = pathPrefix }
            return keys
        case let .siteLogin(origin):
            return ["origin": origin]
        case let .extended(.apiKey(_, location)): return ["location": location]
        case .extended(.siteLogin): return [:]
        case .localProgram: return ["program": "sudo", "use": "sudo_password"]
        }
    }

    /// Retains legacy checks. Extended inputs check only entries, wildcard
    /// placement and IP addresses; the vault decides host grammar and public
    /// suffix rules.
    func validate() throws(SecretFault) {
        switch self {
        case .localProgram: break
        case let .apiKey(host, pathPrefix, location):
            try SecretRules.validateHost(host)
            if let pathPrefix { try SecretRules.validatePathPrefix(pathPrefix) }
            try location.validate()
        case let .siteLogin(origin):
            try SecretRules.validateOrigin(origin)
        case let .extended(scope):
            try scope.validateInput()
        }
    }
}

/// Where the computer puts an API key inside a request, spelled the way the
/// vault spells it.
enum SecretLocation: Equatable, Sendable {
    /// The `Authorization: Bearer <key>` header.
    case authorizationBearer
    /// The token is the password for HTTP Basic sign-in as this user.
    case authorizationBasic(String)
    /// One request header, named.
    case header(String)
    /// One query parameter, named.
    case query(String)
    /// One member of the JSON body, named by an RFC 6901 pointer.
    case jsonPointer(String)

    /// The wire spelling, such as `header:X-Api-Key`.
    var wire: String {
        switch self {
        case .authorizationBearer: "authorization_bearer"
        case let .authorizationBasic(user): "authorization_basic:\(user)"
        case let .header(name): "header:\(name)"
        case let .query(name): "query:\(name)"
        case let .jsonPointer(pointer): "json_pointer:\(pointer)"
        }
    }

    /// Reads a wire spelling. An unknown kind is a fault rather than an
    /// ignored location: the vault would refuse the deposit it framed.
    init(wire: String) throws(SecretFault) {
        switch wire {
        case "authorization_bearer":
            self = .authorizationBearer
        default:
            guard let colon = wire.firstIndex(of: ":") else { throw .locationNotUnderstood }
            let kind = String(wire[wire.startIndex..<colon])
            let value = String(wire[wire.index(after: colon)...])
            switch kind {
            case "authorization_basic": self = .authorizationBasic(value)
            case "header": self = .header(value)
            case "query": self = .query(value)
            case "json_pointer": self = .jsonPointer(value)
            default: throw .locationNotUnderstood
            }
        }
        try validate()
    }

    /// RFC 9110 token characters, which a header name is made of.
    private static let tokenCharacters = Set("!#$%&'*+-.^_`|~")

    func validate() throws(SecretFault) {
        switch self {
        case .authorizationBearer:
            return
        case let .authorizationBasic(user):
            guard !user.isEmpty else { throw .basicUserEmpty }
            guard user.utf8.count <= 128 else { throw .basicUserTooLong }
            guard user.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || [46, 95, 64, 43, 45].contains($0)
            }) else { throw .basicUserMalformed }
        case let .header(name):
            // Bytes, not characters: the vault's bound is 64 bytes.
            guard !name.isEmpty, name.utf8.count <= SecretModule.maximumHeaderNameBytes else {
                throw name.isEmpty ? .locationMalformed : .headerNameTooLong
            }
            guard name.utf8.allSatisfy({
                ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5a) || ($0 >= 0x61 && $0 <= 0x7a)
                    || Self.tokenCharacters.contains(Character(Unicode.Scalar($0)))
            }) else { throw .headerNameNotAToken }
            guard !SecretModule.refusedHeaderNames.contains(name.lowercased()) else {
                throw .headerNameRefused
            }
        case let .query(name):
            // A query name has its own rule, so an empty one is malformed by that
            // rule rather than by the location's general one.
            guard !name.isEmpty,
                  name.utf8.allSatisfy({
                      ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5a) || ($0 >= 0x61 && $0 <= 0x7a)
                          || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-")
                  })
            else { throw .queryNameMalformed }
            guard name.utf8.count <= SecretModule.maximumQueryNameBytes else {
                throw .queryNameTooLong
            }
        case let .jsonPointer(pointer):
            guard pointer.hasPrefix("/") else { throw .jsonPointerMalformed }
            guard pointer.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else {
                throw .jsonPointerMalformed
            }
            var rest = Substring(pointer)
            while let tilde = rest.firstIndex(of: "~") {
                let next = rest.index(after: tilde)
                guard next < rest.endIndex, rest[next] == "0" || rest[next] == "1" else {
                    throw .jsonPointerMalformed
                }
                rest = rest[rest.index(after: next)...]
            }
            guard pointer.utf8.count <= SecretModule.maximumJSONPointerBytes else {
                throw .jsonPointerTooLong
            }
        }
    }
}

/// The secret itself, in the form the deposit's plaintext frames.
enum SecretMaterial: Equatable, Sendable {
    case apiKey(String)
    case sudoPassword(String)
    case siteLogin(username: String, password: String, otpauth: String?)

    /// The fields after the plaintext tag: the key, or username, password and
    /// the otpauth URI or empty. Each call makes new copies of the secret,
    /// which the caller zeros once it has used them
    /// (`SecretFraming.depositPlaintext`).
    var framedFields: [Data] {
        switch self {
        case let .sudoPassword(password): [Data(password.utf8)]
        case let .apiKey(key):
            [Data(key.utf8)]
        case let .siteLogin(username, password, otpauth):
            [Data(username.utf8), Data(password.utf8), Data((otpauth ?? "").utf8)]
        }
    }

    /// Checks sizes and, for a login with a TOTP URI, the URI's parameters.
    func validate() throws(SecretFault) {
        switch self {
        case let .sudoPassword(password):
            guard !password.isEmpty else { throw .sudoPasswordEmpty }
            guard !password.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
            else { throw .sudoPasswordInvalid }
            guard password.utf8.count <= SecretModule.maximumPasswordBytes else { throw .passwordTooLong }
        case let .apiKey(key):
            guard !key.isEmpty else { throw .apiKeyEmpty }
            guard key.utf8.count <= SecretModule.maximumAPIKeyBytes else {
                throw .apiKeyTooLong
            }
        case let .siteLogin(username, password, otpauth):
            guard username.utf8.count <= SecretModule.maximumUsernameBytes else {
                throw .usernameTooLong
            }
            guard password.utf8.count <= SecretModule.maximumPasswordBytes else {
                throw .passwordTooLong
            }
            if let otpauth { try SecretRules.validateOTPAuth(otpauth) }
        }
    }
}
