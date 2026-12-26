import Foundation

/// An IP address as the host of an API key's rule.
///
/// The vault takes an address in one spelling and refuses every other. This
/// type also reads the other spellings a person may type, as long as they can
/// only mean one address, so the form can write the vault's spelling itself.
struct SecretAddress: Equatable, Sendable {
    /// The one spelling: four decimal numbers without leading zeros, or an
    /// IPv6 address compressed in lower case, without brackets.
    let text: String
    /// Four bytes for IPv4, sixteen for IPv6.
    private let bytes: [UInt8]

    /// Nil for anything that isn't an address, or that could mean two: an IPv4
    /// number with a leading zero is octal to some programs.
    init?(_ typed: String) {
        if let bytes = Self.fourNumbers(typed) {
            self.bytes = bytes
            text = bytes.map(String.init).joined(separator: ".")
            return
        }
        guard typed.utf8.contains(UInt8(ascii: ":")), typed.utf8.allSatisfy({
            Self.isHex($0) || $0 == UInt8(ascii: ":") || $0 == UInt8(ascii: ".")
        }) else { return nil }
        let tail = typed[typed.index(after: typed.lastIndex(of: ":")!)...]
        guard !tail.contains(".") || Self.fourNumbers(String(tail)) != nil else { return nil }
        var address = in6_addr()
        guard inet_pton(AF_INET6, typed, &address) == 1 else { return nil }
        bytes = withUnsafeBytes(of: &address) { Array($0) }
        text = Self.compressed(bytes)
    }

    /// Whether the vault may save a key for this address. A saved key isn't
    /// judged by this: the vault says so itself when it won't use one, and may
    /// refuse more in a later version.
    var canBeSaved: Bool { !Self.refused.contains { $0.contains(self) } }

    /// Loopback, link-local and multicast addresses, and IPv6 addresses that
    /// carry an IPv4 one, which would get around the IPv4 ranges. Private networks are allowed.
    private static let refused: [Network] = [
        Network("0.0.0.0", 8), Network("127.0.0.0", 8), Network("169.254.0.0", 16),
        Network("224.0.0.0", 4), Network("255.255.255.255", 32),
        Network("fe80::", 10), Network("ff00::", 8),
        Network("::", 96), Network("::ffff:0:0", 96), Network("::ffff:0:0:0", 96),
        Network("64:ff9b::", 96), Network("64:ff9b:1::", 48), Network("2001::", 32), Network("2002::", 16),
    ]

    private struct Network {
        let base: [UInt8]
        let length: Int

        init(_ base: String, _ length: Int) {
            self.base = SecretAddress(base)!.bytes
            self.length = length
        }

        func contains(_ address: SecretAddress) -> Bool {
            address.bytes.count == base.count && (0..<length).allSatisfy { bit in
                (address.bytes[bit / 8] ^ base[bit / 8]) & (0x80 >> UInt8(bit % 8)) == 0
            }
        }
    }

    /// Whether every part of `name` between the dots is a number: decimal,
    /// octal, or hexadecimal after `0x`. Programs read such a name as an IPv4
    /// address, `127.1` as 127.0.0.1, so it never names a host.
    static func isOnlyNumbers(_ name: String) -> Bool {
        name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            let hex = part.hasPrefix("0x")
            return !part.isEmpty && part.utf8.dropFirst(hex ? 2 : 0).allSatisfy { hex ? isHex($0) : isDigit($0) }
        }
    }

    private static func fourNumbers(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part -> UInt8? in
            guard part.utf8.allSatisfy(isDigit), part.utf8.count == 1 || part.first != "0" else { return nil }
            return UInt8(part)
        }
        return parts.count == 4 && numbers.count == 4 ? numbers : nil
    }

    /// The longest run of two or more zero groups becomes `::`, the first of
    /// two equally long ones.
    private static func compressed(_ bytes: [UInt8]) -> String {
        let groups = stride(from: 0, to: 16, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
        var longest = 0..<0
        for start in groups.indices {
            let end = groups[start...].firstIndex { $0 != 0 } ?? groups.count
            if end - start > max(1, longest.count) { longest = start..<end }
        }
        func joined(_ part: ArraySlice<UInt16>) -> String { part.map { String($0, radix: 16) }.joined(separator: ":") }
        guard !longest.isEmpty else { return joined(groups[...]) }
        return joined(groups[..<longest.lowerBound]) + "::" + joined(groups[longest.upperBound...])
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }

    private static func isHex(_ byte: UInt8) -> Bool {
        isDigit(byte) || (0x61...0x66).contains(byte) || (0x41...0x46).contains(byte)
    }
}
