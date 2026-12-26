import Foundation
import Security
import Testing
@testable import UploaderEnrollment

/// Exercises the Keychain store through stand-in Security calls only; no test
/// touches a real Keychain.
@Suite struct KeychainEnrollmentStoreTests {
    /// The one item, written out independently of the store's own constants.
    static var expectedItem: NSDictionary {
        [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "org.cortexkit.alfonso-ios-release.enrollment",
        kSecAttrAccount as String: "alfonso-ios-release",
        kSecAttrAccessGroup as String: "5R5846NBPW.io.cortexkit.alfonso.release-uploader",
        kSecUseDataProtectionKeychain as String: true,
        kSecAttrSynchronizable as String: false,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
    }

    final class Recorder: @unchecked Sendable {
        private let guardLock = NSLock()
        private var _calls: [(String, NSDictionary, NSDictionary?)] = []
        var copyResult: (OSStatus, CFTypeRef?) = (errSecItemNotFound, nil)
        var addStatus: OSStatus = errSecSuccess
        var updateStatus: OSStatus = errSecSuccess

        var calls: [(String, NSDictionary, NSDictionary?)] { guardLock.withLock { _calls } }

        var store: KeychainEnrollmentStore {
            KeychainEnrollmentStore(calls: .init(
                copyMatching: { [self] query in
                    guardLock.withLock { _calls.append(("copy", query as NSDictionary, nil)) }
                    return copyResult
                },
                add: { [self] attributes in
                    guardLock.withLock { _calls.append(("add", attributes as NSDictionary, nil)) }
                    return addStatus
                },
                update: { [self] query, attributes in
                    guardLock.withLock { _calls.append(("update", query as NSDictionary, attributes as NSDictionary)) }
                    return updateStatus
                }
            ))
        }
    }

    @Test func readsOneItemOfThisServiceInItsProtectionClass() throws {
        let recorder = Recorder()
        let state = Data(pendingJSON.utf8)
        recorder.copyResult = (errSecSuccess, state as CFData)
        #expect(try recorder.store.load() == state)

        let expected = Self.expectedItem.mutableCopy() as! NSMutableDictionary
        expected[kSecReturnData as String] = true
        expected[kSecMatchLimit as String] = kSecMatchLimitOne
        #expect(recorder.calls.count == 1)
        #expect(recorder.calls.first?.0 == "copy")
        #expect(recorder.calls.first?.1 == expected)
    }

    @Test func reportsAbsenceOnlyForItemNotFound() throws {
        let recorder = Recorder()
        recorder.copyResult = (errSecItemNotFound, nil)
        #expect(try recorder.store.load() == nil)

        recorder.copyResult = (errSecInteractionNotAllowed, nil)
        #expect(throws: EnrollmentStoreError.locked) { try recorder.store.load() }
        recorder.copyResult = (errSecMissingEntitlement, nil)
        #expect(throws: EnrollmentStoreError.missingEntitlement) { try recorder.store.load() }
        recorder.copyResult = (errSecSuccess, "not data" as CFString)
        #expect(throws: EnrollmentStoreError.unavailable) { try recorder.store.load() }
        recorder.copyResult = (errSecSuccess, nil)
        #expect(throws: EnrollmentStoreError.unavailable) { try recorder.store.load() }
    }

    @Test func createsTheItemWithSecItemAdd() throws {
        let recorder = Recorder()
        let state = Data(preparedJSON.utf8)
        try recorder.store.create(state)

        let expected = Self.expectedItem.mutableCopy() as! NSMutableDictionary
        expected[kSecValueData as String] = state
        #expect(recorder.calls.count == 1)
        #expect(recorder.calls.first?.0 == "add")
        #expect(recorder.calls.first?.1 == expected)
    }

    @Test func refusesToCreateOverAnExistingItem() {
        let recorder = Recorder()
        recorder.addStatus = errSecDuplicateItem
        #expect(throws: EnrollmentStoreError.unavailable) { try recorder.store.create(Data(preparedJSON.utf8)) }
        recorder.addStatus = errSecMissingEntitlement
        #expect(throws: EnrollmentStoreError.missingEntitlement) { try recorder.store.create(Data(preparedJSON.utf8)) }
        recorder.addStatus = errSecInteractionNotAllowed
        #expect(throws: EnrollmentStoreError.locked) { try recorder.store.create(Data(preparedJSON.utf8)) }
        #expect(recorder.calls.map(\.0) == ["add", "add", "add"])
    }

    @Test func replacesOnlyTheDataInPlaceWithSecItemUpdate() throws {
        let recorder = Recorder()
        let state = Data(collectingJSON.utf8)
        try recorder.store.replace(state)

        #expect(recorder.calls.count == 1)
        #expect(recorder.calls.first?.0 == "update")
        #expect(recorder.calls.first?.1 == Self.expectedItem)
        #expect(recorder.calls.first?.2 == [kSecValueData as String: state] as NSDictionary)
    }

    @Test func aMissingItemIsNotRecreatedOnReplace() {
        let recorder = Recorder()
        recorder.updateStatus = errSecItemNotFound
        #expect(throws: EnrollmentStoreError.unavailable) { try recorder.store.replace(Data(collectingJSON.utf8)) }
        recorder.updateStatus = errSecMissingEntitlement
        #expect(throws: EnrollmentStoreError.missingEntitlement) { try recorder.store.replace(Data(collectingJSON.utf8)) }
        #expect(recorder.calls.map(\.0) == ["update", "update"])
    }
}
