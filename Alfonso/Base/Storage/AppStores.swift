import Foundation
import Synchronization

/// Every store that writes to disk, to settings or to the keychain, one
/// instance of each, together with the place they all write to.
///
/// The rest of the app reaches its stores as `X.shared`, `X.standard`,
/// `X.device` or `X.live`. Those are views on `current`, so the whole app can
/// be given other stores at once, in another folder, without any store
/// learning a new place: a store keeps the place it was made with, and whoever
/// holds one keeps writing where it began.
///
/// `installed` is the container of the app itself. It is current without
/// anybody setting it, because a push can wake the app and need its stores
/// before there is any screen.
///
/// Stores that need another store get it from their own container when they
/// are made, never from `current`: what is still under way in one container
/// must not start reading another.
///
/// This file knows none of the stores. Each part of the app names its own in an
/// extension beside them (`AppStores+Chat.swift`), with `store` or `mainStore`.
package final class AppStores: AppGroupStores {
    /// The app's own stores, with the folders, settings and keychain items an
    /// installed phone has.
    package static let installed = AppStores(
        places: .installed, settings: .standard, groupSettings: { AppGroup.installedDefaults },
        makeSharedPreferences: { .installed }, keychain: .device)

    /// The container in use.
    package static var current: AppStores { StoresInUse.other as? AppStores ?? installed }

    /// Puts another container in use. Meant for the moment the app's root is
    /// exchanged: screens and models made before keep the stores they hold.
    package static func use(_ stores: AppStores) {
        StoresInUse.use(stores === installed ? nil : stores)
    }

    package let places: AppPlaces
    package let keychain: AppKeychain
    /// Whether these stores belong to an app with access to device services and the network.
    package let reachesOutside: Bool
    private let ordinarySettings: SettingsHandle
    private let makeGroupSettings: @Sendable () -> UserDefaults?
    private let makeSharedPreferences: @Sendable () -> SharedPreferences
    /// Tells this container's pairings from another's.
    package let name = UUID().uuidString

    private init(places: AppPlaces, settings: UserDefaults, groupSettings: @escaping @Sendable () -> UserDefaults?,
                 makeSharedPreferences: @escaping @Sendable () -> SharedPreferences, keychain: AppKeychain,
                 reachesOutside: Bool = true) {
        self.places = places
        ordinarySettings = SettingsHandle(defaults: settings)
        makeGroupSettings = groupSettings
        self.makeSharedPreferences = makeSharedPreferences
        self.keychain = keychain
        self.reachesOutside = reachesOutside
    }

    /// Stores of their own below `temporaryFolder`, with settings and a
    /// keychain that are only in memory. Nothing they are given reaches what
    /// the app itself keeps, and once the folder is deleted nothing is left.
    package convenience init(temporaryFolder: URL, reachesOutside: Bool = true) {
        let group = temporaryFolder.appendingPathComponent("Group", isDirectory: true)
        let places = AppPlaces(
            support: temporaryFolder.appendingPathComponent("Application Support", isDirectory: true),
            caches: temporaryFolder.appendingPathComponent("Caches", isDirectory: true), group: { group })
        // iOS makes these three for an app. Some stores write straight into them.
        for folder in [places.support, places.caches, group] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let shared = SettingsHandle(defaults: MemorySettings())
        let ordinary = MemorySettings()
        let preferences = SharedPreferences(shared: shared.defaults, legacy: ordinary)
        self.init(places: places, settings: ordinary, groupSettings: { shared.defaults },
                  makeSharedPreferences: { preferences }, keychain: .inMemory(), reachesOutside: reachesOutside)
    }

    #if DEBUG
    /// The stores the app has after it ended and started again: nothing in
    /// memory, and the folders, settings and keychain of `ended`.
    package convenience init(relaunching ended: AppStores) {
        self.init(places: ended.places, settings: ended.settings, groupSettings: { ended.groupSettings },
                  makeSharedPreferences: ended.makeSharedPreferences, keychain: ended.keychain, reachesOutside: ended.reachesOutside)
    }
    #endif

    // MARK: Settings

    /// The app's ordinary settings, `UserDefaults.standard` in the app itself.
    package var settings: UserDefaults { ordinarySettings.defaults }

    /// The settings the app shares with its extensions, or nil in a build that
    /// may not use the App Group.
    package var groupSettings: UserDefaults? { makeGroupSettings() }

    package var groupFolder: URL? { places.group() }

    /// Pairings and connection preferences: the shared settings, or the
    /// ordinary ones without the App Group.
    package var sharedPreferences: SharedPreferences { SharedPreferences.injected ?? makeSharedPreferences() }

    // MARK: The stores

    private let slots = Synchronization.Mutex<[ObjectIdentifier: any Sendable]>([:])
    @MainActor private var mainSlots: [ObjectIdentifier: Any] = [:]

    /// This container's only store of a type, made when it is first asked for.
    /// Two threads asking at once get the same one.
    package func store<Store: Sendable>(_ type: Store.Type = Store.self, _ make: () -> Store) -> Store {
        let slot = slots.withLock { slots in
            if let slot = slots[ObjectIdentifier(type)] as? StoreSlot<Store> { return slot }
            let slot = StoreSlot<Store>()
            slots[ObjectIdentifier(type)] = slot
            return slot
        }
        // Making a store can ask for another one, so only its own slot is held meanwhile.
        return slot.store(make)
    }

    /// The same for a store of the main actor.
    @MainActor package func mainStore<Store>(_ type: Store.Type = Store.self, _ make: () -> Store) -> Store {
        if let made = mainSlots[ObjectIdentifier(type)] as? Store { return made }
        let store = make()
        // It may have been made meanwhile, by a store that it asked for.
        if let made = mainSlots[ObjectIdentifier(type)] as? Store { return made }
        mainSlots[ObjectIdentifier(type)] = store
        return store
    }

    /// Lets go of one, so that the next question makes a new one.
    @MainActor package func forgetMainStore<Store>(_ type: Store.Type) { mainSlots[ObjectIdentifier(type)] = nil }

    /// Stores that others own and that hold something of the account too.
    @MainActor package let storesElsewhere = NSHashTable<AnyObject>.weakObjects()

    /// The app has one connection log, which stays in the App Group whichever
    /// stores are in use. Other stores count and clear a log of their own, so
    /// their Storage page can't clear that one. The demo keeps none: a log writes
    /// a moment later, and would make the demo's folder again after it was left.
    package var connectionLog: ConnectionLog {
        if self === Self.installed { return .app }
        // One for all who ask, because each works in its own time: a second one could still write while the first deletes the folder.
        return store { ConnectionLog(process: .app, container: { [folder = places.group, reachesOutside] in reachesOutside ? folder() : nil }) }
    }
}

/// Values of one kind by the computer they came from, kept only in memory.
@MainActor package final class ByComputer<Value> {
    package var values: [String: Value] = [:]

    package init() {}
}

/// UserDefaults may be read and written from any thread, as its documentation
/// says, but the SDK doesn't mark it Sendable.
private struct SettingsHandle: @unchecked Sendable {
    let defaults: UserDefaults
}

/// One store of a container, made when it is first asked for. Two threads
/// asking at once get the same one.
private final class StoreSlot<Store: Sendable>: Sendable {
    private let made = Synchronization.Mutex<Store?>(nil)

    func store(_ make: () -> Store) -> Store {
        made.withLock { made in
            if let made { return made }
            let store = make()
            made = store
            return store
        }
    }
}
