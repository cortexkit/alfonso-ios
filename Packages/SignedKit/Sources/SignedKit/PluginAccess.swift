import Foundation
import SignedCore

/// What a computer has prepared for plugins that are turned on for a Fonso (`plugin_access.prepare`).
///
/// The person stands in front of the switch, so there's no card. The library believes none of the computer's words: each
/// permission has to be for exactly this Fonso and exactly this plugin.
public struct PluginAccess: Sendable {
    /// One computer's reply, as it came, for the package that it was asked about.
    public struct Prepared: Sendable {
        public let package: String
        public let reply: Data

        public init(package: String, reply: Data) {
            self.package = package
            self.reply = reply
        }
    }

    public struct Plugin: Decodable, Sendable, Equatable {
        public let package: String
        public let access: Access
    }

    public enum Access: Decodable, Sendable, Equatable {
        /// Nothing to sign: a permission would only count on this computer.
        case onlyHere
        /// It counts on all computers that it names, once it's signed.
        case shared(grant: ChoiceGrants.Grant)
        /// It can't be signed. **Such a plugin is never turned on in another way,** because the person can't be told what the
        /// computer has tried.
        case onlyNo(why: SignedCard.OnlyNo)
    }

    struct Contents: Decodable {
        struct Plugins: Decodable {
            let all: [Plugin]
            let containersSize: Int
        }

        let plugins: Plugins
    }

    /// One for each reply, in their order.
    public let all: [Plugin]
    /// Those that are shared, in their order, as "Confirm…" has them: `contents` is `confirms`. One signature is over all of them.
    /// Nil if there are none.
    public let records: PreparedRecords?
    /// The most bytes that the signed containers can have together in a call.
    public let containersSize: Int

    /// Give all replies of one page at once: two plugins with the same name are only found that way. `place` has to name the computer
    /// that has sent them and the Fonsos that this phone knows (`Fonsos.known`).
    public init(_ prepared: [Prepared], for fonso: String, place: SignedCard.Place) throws(Refusal) {
        let request = try Bridge.encode(Asked(fonso: fonso, packages: prepared.map(\.package), place: place))
        // The bytes have to stay where they are for the length of the call, so each reply gets a place of its own.
        let copies = prepared.map { one in
            let copy = UnsafeMutableRawBufferPointer.allocate(byteCount: max(one.reply.count, 1), alignment: 1)
            copy.copyBytes(from: one.reply)
            return copy
        }
        defer { copies.forEach { $0.deallocate() } }
        let inputs = zip(copies, prepared).map { copy, one in
            SignedKitInput(bytes: copy.baseAddress?.assumingMemoryBound(to: UInt8.self), len: one.reply.count)
        }
        let (records, contents): (PreparedRecords, Contents) = try PreparedRecords.read({ reply in
            inputs.withUnsafeBufferPointer { inputs in
                Bridge.withBytes(request) { signed_kit_plugin_access(inputs.baseAddress, inputs.count, $0, $1, reply) }
            }
        }, contents: { contents in .confirms(grants: contents.plugins.all.compactMap(\.grant)) })
        all = contents.plugins.all
        self.records = all.contains { $0.grant != nil } ? records : nil
        containersSize = contents.plugins.containersSize
    }

    private struct Asked: Encodable {
        let fonso: String
        let packages: [String]
        let place: SignedCard.Place
    }
}

extension PluginAccess.Plugin {
    /// Nil if there's nothing to sign.
    public var grant: ChoiceGrants.Grant? {
        if case let .shared(grant) = access { return grant }
        return nil
    }
}
