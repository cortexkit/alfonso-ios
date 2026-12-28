import Darwin
import Foundation

/// Which websites this app may ask for an icon, and the rules every request
/// follows. The phone and Desktop share these rules, so a website gets the
/// same treatment from both: only a public https site is ever asked, and
/// nothing on the person's own network is.
///
/// Every check here is a pure function, so the tests drive them directly; the
/// network work lives in `SiteIconFetcher`.
package enum SiteIconPolicy {
    /// The largest page read while looking for an icon link.
    package static let pageByteLimit = 512 * 1024
    /// The largest icon file accepted.
    package static let iconByteLimit = 256 * 1024
    /// Redirects followed for one request, each checked on its own.
    package static let redirectLimit = 3
    /// Seconds before a request gives up.
    package static let timeout: TimeInterval = 10
    /// How long a found icon is kept before it is fetched again.
    package static let hitLifetime: TimeInterval = 30 * 24 * 60 * 60
    /// How long a website without a usable icon is left alone.
    package static let missLifetime: TimeInterval = 7 * 24 * 60 * 60
    /// Requests running at once across every website.
    package static let concurrentFetches = 4

    /// Name endings that only ever mean a private network.
    private static let privateSuffixes = [".local", ".internal", ".lan", ".home.arpa"]

    // MARK: Hosts from rows

    /// The website for an API key row's host, or nil when no icon may be
    /// fetched for it. A wildcard rule (`*.example.com`) names no one
    /// website, so it gets none.
    package static func host(apiKeyHost: String) -> String? {
        acceptableName(apiKeyHost)
    }

    /// The website for a site login's origin, or nil when no icon may be
    /// fetched for it. Only an https origin on the default port qualifies:
    /// the icon is always fetched over https from port 443.
    package static func host(origin: String) -> String? {
        guard let components = URLComponents(string: origin),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443,
              let host = components.host
        else { return nil }
        return acceptableName(host)
    }

    /// The host lowercased and without a trailing dot, or nil when the name
    /// is refused: an IP literal, `localhost`, a private-network ending, a
    /// single label, or anything that isn't a plain DNS name.
    package static func acceptableName(_ raw: String) -> String? {
        var host = raw.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.utf8.count <= 253 else { return nil }
        // Only letters, digits, hyphens and dots: this also refuses
        // wildcards, ports, bracketed IPv6 literals and user information.
        guard host.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "." })
        else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 }) else { return nil }
        guard host != "localhost", !privateSuffixes.contains(where: { host.hasSuffix($0) }) else { return nil }
        // An all-digit last label is never a real top-level domain; refusing
        // it catches IPv4 literals in every shorthand (`127.1`, `10.0.0.1`).
        guard let last = labels.last, !last.allSatisfy(\.isNumber) else { return nil }
        guard !isIPLiteral(host) else { return nil }
        return host
    }

    package static func isIPLiteral(_ host: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }

    // MARK: Registrable domain

    /// Second-level labels that act as a public suffix under a two-letter
    /// country code, as in `example.co.uk`. The repository has no public
    /// suffix list, so this short list stands in for it.
    private static let countrySecondLevels: Set<Substring> = ["co", "com", "org", "net", "gov", "edu", "ac", "or", "ne", "go"]

    /// The name a registrar sells, by a simple heuristic: the last two labels,
    /// or the last three under a country code's `co.`-style suffix
    /// (`api.example.co.uk` gives `example.co.uk`).
    package static func registrableDomain(_ host: String) -> String {
        let labels = host.split(separator: ".")
        guard labels.count > 2 else { return host }
        let top = labels[labels.count - 1]
        let second = labels[labels.count - 2]
        let keep = top.count == 2 && countrySecondLevels.contains(second) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    /// The registrable domain to try after `host` itself fails, or nil when
    /// the host already is one.
    package static func parentDomain(_ host: String) -> String? {
        let domain = registrableDomain(host)
        return domain == host ? nil : domain
    }

    /// Whether a URL may be requested while fetching an icon for `site`:
    /// https on the default port, no user information, and a host that is
    /// an acceptable name on the same registrable domain.
    package static func allows(_ url: URL, for site: String) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host(percentEncoded: false), let name = acceptableName(host)
        else { return false }
        return registrableDomain(name) == registrableDomain(site)
    }

    // MARK: Addresses

    /// A resolved address, as raw network-order bytes.
    package enum Address: Equatable, Sendable {
        case v4([UInt8])
        case v6([UInt8])

        /// True for any address on the person's own network or this phone:
        /// private (RFC 1918), loopback, link-local, CGNAT, unique local, or
        /// unspecified. An IPv4 address written inside IPv6 is judged as
        /// IPv4.
        package var isPrivate: Bool {
            switch self {
            case let .v4(bytes):
                guard bytes.count == 4 else { return true }
                return Self.isPrivateV4(bytes)
            case let .v6(bytes):
                guard bytes.count == 16 else { return true }
                if bytes.allSatisfy({ $0 == 0 }) { return true }
                if bytes.prefix(15).allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
                // IPv4-mapped (::ffff:a.b.c.d).
                if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
                    return Self.isPrivateV4(Array(bytes.suffix(4)))
                }
                if bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80 { return true }
                if bytes[0] & 0xFE == 0xFC { return true }
                return false
            }
        }

        private static func isPrivateV4(_ b: [UInt8]) -> Bool {
            switch (b[0], b[1]) {
            case (0, _), (10, _), (127, _): true
            case (169, 254), (192, 168): true
            case (172, 16...31): true
            case (100, 64...127): true
            default: false
            }
        }
    }

    /// Resolves `host` with getaddrinfo on a background queue, never the
    /// main thread. Nil when the name doesn't resolve.
    package static func resolve(_ host: String) async -> [Address]? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: resolveNow(host))
            }
        }
    }

    private static func resolveNow(_ host: String) -> [Address]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &list) == 0, let first = list else { return nil }
        defer { freeaddrinfo(first) }
        var addresses: [Address] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            if let raw = entry.pointee.ai_addr {
                switch entry.pointee.ai_family {
                case AF_INET:
                    raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { socket in
                        var address = socket.pointee.sin_addr
                        addresses.append(.v4(withUnsafeBytes(of: &address) { Array($0) }))
                    }
                case AF_INET6:
                    raw.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { socket in
                        var address = socket.pointee.sin6_addr
                        addresses.append(.v6(withUnsafeBytes(of: &address) { Array($0) }))
                    }
                default: break
                }
            }
            cursor = entry.pointee.ai_next
        }
        return addresses.isEmpty ? nil : addresses
    }
}
