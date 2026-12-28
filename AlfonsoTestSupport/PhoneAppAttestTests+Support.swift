import DeviceCheck
import Foundation
import os
import Security
import SubcFed
import Testing
@testable import Alfonso

actor FakePhoneAppAttestService: PhoneAppAttestService {
    struct Failure: Error {}
    struct Call { let id: String; let hash: Data }
    nonisolated let isSupported: Bool
    let fails: Bool
    private(set) var generated = 0
    private(set) var attestations: [Call] = []
    private(set) var assertions: [Call] = []

    init(isSupported: Bool = true, fails: Bool = false) {
        self.isSupported = isSupported
        self.fails = fails
    }

    func generateKey() throws -> String {
        generated += 1
        return Data([UInt8(generated)]).base64EncodedString()
    }

    func attestKey(_ keyID: String, clientDataHash: Data) throws -> Data {
        if fails { throw Failure() }
        attestations.append(Call(id: keyID, hash: clientDataHash))
        return Data([9])
    }

    func generateAssertion(_ keyID: String, clientDataHash: Data) throws -> Data {
        if fails { throw Failure() }
        assertions.append(Call(id: keyID, hash: clientDataHash))
        return Data([8])
    }
}

final class MemoryPhoneAppAttestKeys: PhoneAppAttestKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [Data: String] = [:]
    func load(computerKey: Data) throws -> String? { lock.withLock { ids[computerKey] } }
    func save(_ keyID: String, computerKey: Data) throws { lock.withLock { ids[computerKey] = keyID } }
    func delete(computerKey: Data) throws { _ = lock.withLock { ids.removeValue(forKey: computerKey) } }
}
