import Foundation
import Network
import SubcFed

/// Enumerates private routes authorized for one dial cycle.
///
/// Interface subnets provide the default SSRF closure. Exact /32s are added only
/// for mesh membership or a TCP answer measured on the current network path, so
/// transport hygiene can admit routed private peers without admitting guesses.
package enum ObservedNetwork {

    /// Carrier-grade NAT space, where a mesh VPN places its peers.
    ///
    /// A mesh gives each peer a /32 of its own, so two peers on one mesh never share
    /// an observed subnet. Selected learned or discovered mesh peers are therefore
    /// carried into the transport snapshot as exact /32s; every other private range
    /// continues to be judged by the observed interface subnet.
    private static let cgnat: (base: UInt32, prefixLength: UInt32) = (0x6440_0000, 10)

    /// Whether an address lies in mesh space, ignoring whether this device is on a
    /// mesh at all.
    ///
    /// Split from `isMeshPeer` so the range arithmetic is testable on its own: the
    /// full check needs a real mesh interface, which a simulator does not have, so a
    /// test of the combined function could only ever observe "no".
    package static func isMeshAddress(_ host: String) -> Bool {
        guard let value = ipv4Value(host) else { return false }
        return contains(range: cgnat, value)
    }

    /// Whether an address belongs to an RFC1918 range that may be routed locally.
    package static func isRFC1918(_ host: String) -> Bool {
        guard let value = ipv4Value(host) else { return false }
        return contains(range: (0x0a00_0000, 8), value)
            || contains(range: (0xac10_0000, 12), value)
            || contains(range: (0xc0a8_0000, 16), value)
    }

    /// Identifies the current path by its active interface addresses.
    ///
    /// Private addresses are reusable across unrelated networks, while an
    /// interface's own address and name change with the path. Treating any change
    /// as a new identity may discard a useful proof early, which is safe; retaining
    /// one after a path change could authorize a stranger at the same private IP.
    package static func pathIdentity() -> String {
        var addressList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addressList) == 0, let first = addressList else {
            // A failed interface read must not create a stable cache namespace:
            // each attempt gets a different identity and therefore falls to relay.
            return "unavailable-\(UUID().uuidString)"
        }
        defer { freeifaddrs(addressList) }

        var components: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let addressPointer = interface.ifa_addr,
                  (interface.ifa_flags & UInt32(IFF_UP)) != 0,
                  (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0
            else { continue }

            let name = String(cString: interface.ifa_name)
            switch Int32(addressPointer.pointee.sa_family) {
            case AF_INET:
                let address = addressPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    $0.pointee.sin_addr.s_addr
                }
                let mask = interface.ifa_netmask?.withMemoryRebound(
                    to: sockaddr_in.self, capacity: 1
                ) { $0.pointee.sin_addr.s_addr } ?? 0
                components.append("\(name):4:\(address):\(mask)")
            case AF_INET6:
                let value = addressPointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    $0.pointee.sin6_addr
                }
                let encoded = withUnsafeBytes(of: value) { Data($0).base64EncodedString() }
                components.append("\(name):6:\(encoded)")
            default:
                continue
            }
        }
        return components.sorted().joined(separator: "|")
    }

    /// The device's interface subnets, plus exact peers authorized for this path.
    ///
    /// Mesh peers require observed mesh membership. Routed RFC1918 peers require a
    /// TCP answer and a matching path identity, so changing networks removes the
    /// authorization before transport hygiene sees it.
    package static func snapshot(
        meshPeers: [String] = [],
        verifiedPrivatePeers: [String] = [],
        verifiedForPathIdentity: String? = nil
    ) -> FedObservedNetworkSnapshot {
        var subnets: [FedObservedPrivateSubnet] = []
        var addressList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addressList) == 0, let first = addressList else {
            return FedObservedNetworkSnapshot(subnets: [])
        }
        defer { freeifaddrs(addressList) }

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let addressPointer = interface.ifa_addr,
                  addressPointer.pointee.sa_family == UInt8(AF_INET),
                  let netmaskPointer = interface.ifa_netmask,
                  (interface.ifa_flags & UInt32(IFF_UP)) != 0,
                  (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0
            else { continue }

            let address = addressPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            }
            let netmask = netmaskPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            }

            // Network base = address & mask (both already big-endian in memory).
            let networkRaw = address & netmask
            let prefixLength = UInt32(bigEndian: netmask).nonzeroBitCount
            var bytes = networkRaw
            let networkData = withUnsafeBytes(of: &bytes) { Data($0) }
            guard let network = IPv4Address(networkData),
                  let subnet = try? FedObservedPrivateSubnet(ipv4: network, prefixLength: prefixLength)
            else { continue }
            subnets.append(subnet)
        }

        let observed = FedObservedNetworkSnapshot(subnets: subnets)
        if observed.holdsCGNATInterface {
            subnets.append(contentsOf: meshPeers.compactMap(meshPeerSubnet))
        }
        let withMeshPeers = FedObservedNetworkSnapshot(subnets: subnets)
        guard let expected = verifiedForPathIdentity else { return withMeshPeers }
        return addingVerifiedPrivatePeers(
            verifiedPrivatePeers,
            to: withMeshPeers,
            verifiedForPathIdentity: expected,
            currentPathIdentity: pathIdentity())
    }

    /// Adds freshly verified RFC1918 peers to an already captured network.
    ///
    /// This is used only in the dial plan that performed the probes. Long-lived
    /// transport snapshots use `verifiedForPathIdentity` above so the same /32s
    /// disappear as soon as the interface path changes.
    package static func addingVerifiedPrivatePeers(
        _ peers: [String],
        to observed: FedObservedNetworkSnapshot
    ) -> FedObservedNetworkSnapshot {
        FedObservedNetworkSnapshot(
            subnets: observed.subnets + peers.compactMap(routedPrivatePeerSubnet))
    }

    package static func addingVerifiedPrivatePeers(
        _ peers: [String],
        to observed: FedObservedNetworkSnapshot,
        verifiedForPathIdentity expected: String,
        currentPathIdentity: String
    ) -> FedObservedNetworkSnapshot {
        guard currentPathIdentity == expected else { return observed }
        return addingVerifiedPrivatePeers(peers, to: observed)
    }

    package static func subnetDescription(_ observed: FedObservedNetworkSnapshot) -> String {
        let descriptions = observed.subnets.compactMap { subnet -> String? in
            guard let network = subnet.network else { return nil }
            return "\(network)/\(subnet.prefixLength)"
        }
        return descriptions.isEmpty ? "(none)" : descriptions.joined(separator: ", ")
    }

    /// Whether this device holds an interface on a mesh VPN.
    ///
    /// Used to decide whether a mesh address is worth dialing directly before paying
    /// for a relay. Membership is the credential: reaching a peer's mesh address
    /// requires being on that mesh, which the tunnel itself enforces.
    ///
    /// A positive test — "this device is on a mesh" — rather than a list of interface
    /// names to trust, since names vary by platform and an exclusion list silently
    /// admits whatever it has not heard of.
    package static func holdsMeshInterface() -> Bool {
        var addressList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addressList) == 0, let first = addressList else { return false }
        defer { freeifaddrs(addressList) }

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let addressPointer = interface.ifa_addr,
                  addressPointer.pointee.sa_family == UInt8(AF_INET),
                  (interface.ifa_flags & UInt32(IFF_UP)) != 0,
                  (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0
            else { continue }
            let address = addressPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            }
            if contains(range: cgnat, UInt32(bigEndian: address)) { return true }
        }
        return false
    }

    /// Whether a target is on this device's mesh, so a direct dial can plausibly win.
    package static func isMeshPeer(_ host: String) -> Bool {
        guard isMeshAddress(host) else { return false }
        return holdsMeshInterface()
    }

    private static func meshPeerSubnet(_ host: String) -> FedObservedPrivateSubnet? {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard isMeshAddress(host), let address = IPv4Address(host) else { return nil }
        return try? FedObservedPrivateSubnet(ipv4: address, prefixLength: 32)
    }

    private static func routedPrivatePeerSubnet(_ host: String) -> FedObservedPrivateSubnet? {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard isRFC1918(host), let address = IPv4Address(host) else { return nil }
        return try? FedObservedPrivateSubnet(ipv4: address, prefixLength: 32)
    }

    private static func ipv4Value(_ host: String) -> UInt32? {
        guard let address = IPv4Address(host.trimmingCharacters(in: .whitespaces)) else { return nil }
        return UInt32(bigEndian: address.rawValue.withUnsafeBytes { $0.load(as: UInt32.self) })
    }

    private static func contains(range: (base: UInt32, prefixLength: UInt32), _ value: UInt32) -> Bool {
        let mask: UInt32 = range.prefixLength >= 32
            ? .max
            : ~((1 << (32 - range.prefixLength)) - 1)
        return (value & mask) == (range.base & mask)
    }
}

