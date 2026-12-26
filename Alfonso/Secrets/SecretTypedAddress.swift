import Foundation

/// What a person typed or pasted as the place where a key is used. People copy
/// it from a browser or from a service's page, so it's often a whole address,
/// while the vault takes a host, a port and a path, each in one spelling.
struct SecretTypedAddress: Equatable {
    /// A host name, or an IP address in the vault's spelling and so without
    /// brackets.
    let host: String
    /// Nil for 443.
    let port: Int?
    /// Empty when the address names no path.
    let path: String

    /// Nil for anything that would lose a part of what was pasted: another
    /// scheme, a user, a question mark, a space inside. It then stays as it
    /// is, and the form says what's wrong with it.
    init?(_ typed: String) {
        guard let address = try? Self(reading: typed) else { return nil }
        self = address
    }

    init(reading typed: String) throws(SecretFault) {
        var rest = Substring(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        let scheme = rest.range(of: "https://", options: [.caseInsensitive, .anchored])
        if let scheme { rest = rest[scheme.upperBound...] }
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        let (typedHost, digits) = Self.parts(rest[..<slash])
        var path = rest[slash...]
        // `10.0.0.0/8` is a whole network, not the path /8 on its first address.
        if scheme == nil, digits == nil, path.count > 1, path.dropFirst().utf8.allSatisfy({ (0x30...0x39).contains($0) }),
           SecretAddress(typedHost) != nil {
            throw .hostAddressUnclear
        }
        while path.hasSuffix("/") { path = path.dropLast() }
        host = SecretAddress(typedHost)?.text ?? typedHost
        if host.hasPrefix("*.") { try SecretRules.validateWildcardHost(host) } else { try SecretRules.validateHost(host) }
        if let digits {
            guard digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }), !digits.isEmpty else { throw .hostNotUnderstood }
            guard digits.first != "0", let number = Int(digits), SecretHostRule.ports.contains(number) else {
                throw .portNotUnderstood
            }
            port = number == SecretHostRule.usualPort ? nil : number
        } else {
            port = nil
        }
        self.path = String(path)
        guard SecretHostGrammar.isPathPrefix(self.path) else { throw .pathPrefixNotUnderstood }
    }

    /// The host in lower case and the text after its port's colon. Only an
    /// IPv6 address has more than one colon, and without brackets all of them
    /// are its own.
    private static func parts(_ typed: Substring) -> (host: String, port: Substring?) {
        let text = typed.lowercased()[...]
        if text.hasPrefix("["), let end = text.firstIndex(of: "]") {
            let inside = text[text.index(after: text.startIndex)..<end]
            let rest = text[text.index(after: end)...]
            guard inside.contains(":"), rest.isEmpty || rest.hasPrefix(":") else { return (String(text), nil) }
            return (String(inside), rest.isEmpty ? nil : rest.dropFirst())
        }
        guard let colon = text.firstIndex(of: ":"), colon == text.lastIndex(of: ":") else { return (String(text), nil) }
        return (String(text[..<colon]), text[text.index(after: colon)...])
    }
}
