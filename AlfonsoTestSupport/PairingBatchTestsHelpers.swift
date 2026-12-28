import Foundation
import Testing
@testable import Alfonso

@MainActor
enum PairingBatchTestsHelpers {
    static func key(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }

    static func computer(_ byte: UInt8) -> PairedComputer {
        .init(peerPublicKeyHex: HexEncoding.encode(key(byte)), name: "Computer \(byte)", confirmedOn: "mac-studio")
    }

    static func target(_ byte: UInt8, _ state: PairingBatchSnapshot.Target.State) -> PairingBatchSnapshot.Target {
        .init(key: key(byte), fingerprint: "1a2b3c4d", name: "Computer \(byte)", offeredName: nil, state: state)
    }

    static func snapshot(_ id: String, phase: PairingBatchSnapshot.Phase = .offered,
                         targets: [PairingBatchSnapshot.Target]? = nil, endsBy: Date = .distantFuture) -> PairingBatchSnapshot {
        .init(id: id, phase: phase, targets: targets ?? [target(1, .eligible)], offerEndsBy: endsBy)
    }
}
