import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

extension StoredFedSettingsTests {
    struct SharedPreferencesTests {
        enum Value: CaseIterable, Sendable {
            case computers, addresses, settings

            var key: String {
                switch self {
                case .computers: PairedComputerList.defaultsKey
                case .addresses: "fed.peer.addresses.aabb"
                case .settings: FedSettings.defaultsKey
                }
            }

            var stored: NSObject {
                switch self {
                case .computers:
                    NSData(data: Data(#"[{"peerPublicKeyHex":"aabb","name":"Studio"}]"#.utf8))
                case .addresses: NSArray(array: ["tcp://192.168.1.2:7443"])
                case .settings: NSData(data: Data(#"{"accountULID":"old-account","accountKeyId":"pin","stateStoreNamespace":"studio"}"#.utf8))
                }
            }

            func read(_ preferences: SharedPreferences) -> NSObject {
                switch self {
                case .computers:
                    NSArray(array: PairedComputerList.load(preferences: preferences).map(\.name))
                case .addresses:
                    NSArray(array: PeerAddressCache(preferences: preferences).addresses(peerPublicKeyHex: "AABB"))
                case .settings:
                    NSString(string: FedSettings.load(preferences: preferences).accountULID)
                }
            }

            var expected: NSObject {
                switch self {
                case .computers: NSArray(array: ["Studio"])
                case .addresses: stored
                case .settings: NSString(string: "old-account")
                }
            }

            var empty: NSObject {
                switch self {
                case .computers, .addresses: NSArray()
                case .settings: NSString(string: "")
                }
            }
        }

        @Test(arguments: Value.allCases)
        func freshInstallReadsEmpty(_ value: Value) throws {
            let fixture = try Fixture()
            #expect(value.read(fixture.preferences).isEqual(value.empty))
            #expect(fixture.legacy.object(forKey: value.key) == nil)
            #expect(fixture.shared.object(forKey: value.key) == nil)
        }

        @Test(arguments: Value.allCases)
        func unavailableGroupUsesTheOperationalStore(_ value: Value) throws {
            let fixture = try Fixture()
            fixture.legacy.set(value.stored, forKey: value.key)
            let unavailable = SharedPreferences(shared: nil, legacy: fixture.legacy)
            #expect(value.read(unavailable).isEqual(value.expected))
            #expect(value.stored.isEqual(fixture.legacy.object(forKey: value.key)))
        }

        @Test func learnedAddressWritesAndForgetUseSharedPreferences() throws {
            let fixture = try Fixture()
            let key = Value.addresses.key
            let cache = PeerAddressCache(preferences: fixture.preferences)
            cache.store(addresses: [" new-address "], peerPublicKeyHex: "AABB")
            #expect(fixture.shared.stringArray(forKey: key) == ["new-address"])
            #expect(fixture.legacy.object(forKey: key) == nil)
            cache.forget(peerPublicKeyHex: "AABB")
            #expect(cache.addresses(peerPublicKeyHex: "aabb").isEmpty)
            #expect(fixture.shared.object(forKey: key) == nil)
            #expect(fixture.legacy.object(forKey: key) == nil)
        }

        @Test func pairingSaveAndLoadUseTheCurrentStore() throws {
            let fixture = try Fixture()
            let initial = [PairedComputer(peerPublicKeyHex: String(repeating: "ab", count: 32), name: "Studio")]
            PairedComputerList.save(initial, preferences: fixture.preferences)
            var computers = PairedComputerList.load(preferences: fixture.preferences)
            try #require(computers == initial)
            computers[0].name = "Renamed studio"
            PairedComputerList.save(computers, preferences: fixture.preferences)
            #expect(PairedComputerList.load(preferences: fixture.preferences) == computers)
            let data = try #require(fixture.shared.data(forKey: Value.computers.key))
            #expect(try JSONDecoder().decode([PairedComputer].self, from: data) == computers)
            #expect(fixture.legacy.object(forKey: Value.computers.key) == nil)
        }
    }
}

private final class Fixture {
    let shared: UserDefaults
    let legacy: UserDefaults
    let preferences: SharedPreferences
    private let sharedName = "alfonso.tests.shared.\(UUID().uuidString)"
    private let legacyName = "alfonso.tests.legacy.\(UUID().uuidString)"

    init() throws {
        shared = try #require(UserDefaults(suiteName: sharedName))
        legacy = try #require(UserDefaults(suiteName: legacyName))
        preferences = SharedPreferences(shared: shared, legacy: legacy)
    }

    deinit {
        shared.removePersistentDomain(forName: sharedName)
        legacy.removePersistentDomain(forName: legacyName)
    }
}
