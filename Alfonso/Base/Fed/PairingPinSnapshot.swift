import Foundation
import SubcFed

/// A session reads these saved keys synchronously without touching preferences.
package final class PairingPinSnapshot: Sendable {
    private let keys = LockedValue<Set<Data>>([])
    package var current: Set<Data> { keys.withLock { $0 } }

    package func replace(with computers: [PairedComputer]) {
        let updated = Set(computers.compactMap { computer -> Data? in
            guard let key = HexEncoding.decode(computer.id), key.count == 32 else { return nil }
            return key
        })
        keys.withLock { $0 = updated }
    }

    package func provider(accountID: String) -> SubcFedClient.PairingPinsProvider? {
        // Even a key saved before an account change is still pinned on this phone.
        guard !accountID.isEmpty else { return nil }
        return { [self] in current }
    }

    package init() {}
}
