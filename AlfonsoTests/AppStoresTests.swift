import Foundation
import Security
import Testing
@testable import Alfonso

/// Runs `body` with containers of its own to exchange, so the tests that run
/// at the same time keep using the app's stores.
@MainActor
func withOwnStoresInUse(_ body: @MainActor () async throws -> Void) async throws {
    try await StoresInUse.$injected.withValue(StoresInUse()) { try await body() }
}

/// A folder that is gone after the test.
func withTemporaryFolder(_ body: @MainActor (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("stores-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder)
}

@MainActor
struct AppStoresTests {
    @Test func theInstalledPlacesAreTheOnesWrittenDown() throws {
        let places = AppPlaces(support: URL(filePath: "/support", directoryHint: .isDirectory),
                               caches: URL(filePath: "/caches", directoryHint: .isDirectory),
                               group: { URL(filePath: "/group", directoryHint: .isDirectory) })
        func below(_ folder: String, _ url: URL) -> String {
            url.path == folder ? "" : url.path.hasPrefix(folder + "/") ? String(url.path.dropFirst(folder.count + 1)) : url.path
        }
        let support: [String: URL] = [
            "unsent drafts": places.unsentDrafts, "outbox": places.outbox, "chat uploads": places.chatUploads,
            "room post outbox": places.roomPostOutbox, "conversations": places.conversations,
            "tool designs": places.toolDesigns,
            "sent messages": places.sentMessages, "sent photos": places.sentPhotos, "session routes": places.sessionRoutes,
            "agent fleet": places.agentFleet, "model picker": places.modelPicker, "ask drafts": places.askDrafts,
            "chat level tuning": places.chatLevelTuning, "unknown room shares": places.unknownRoomShares,
            "pending enrollment": places.pendingEnrollment, "account deletion notice": places.accountDeletionNotice,
            "account deletion view": places.accountDeletionView, "local network warmed": places.localNetworkWarmed,
            "attachment refusals": try hiddenURL("fileURL", of: AttachmentRefusalLog(directory: places.own)),
            "push wakes": try hiddenURL("fileURL", of: PushWakeLog(directory: places.own)),
            "avatar failures": try hiddenURL("fileURL", of: AvatarRenderDiagnosticLog(directory: places.own)),
            "voice recordings": places.voiceRecordings,
            "vault answers": places.vaultAnswers,
            "room actions": places.roomActions, "review drafts": places.reviewDrafts, "review reads": places.reviewReads,
            "connection state": places.support, "caller directory": places.own,
        ]
        #expect(support.mapValues { below("/support", $0) } == InstalledPlaces.support)
        #expect(places.connectionState.path == "/support/SubcFed")
        #expect(places.formerFleet.path == "/support/Alfonso/Fleet")
        let caches: [String: URL] = [
            "thumbnails": places.thumbnails, "boards": places.boards, "rooms": places.rooms,
            "transcript videos": places.transcriptVideos, "former sent photos": places.formerSentPhotos,
            "avatar genomes": places.avatarGenomes, "catalog logos": places.catalogLogos,
            "catalog plugin faces": places.catalogPluginFaces, "site icons": places.siteIcons,
            "permissions": places.permissions,
        ]
        #expect(caches.mapValues { below("/caches", $0) } == InstalledPlaces.caches)
    }

    @Test func launchRemovesTheLeftoverManifestBindingJournal() async throws {
        try await withTemporaryFolder { support in
            let manager = FileManager.default
            let leftover = support.appendingPathComponent("ManifestBindingJournal", isDirectory: true)
            let kept = support.appendingPathComponent("Alfonso/VaultAnswers", isDirectory: true)
            try manager.createDirectory(at: leftover, withIntermediateDirectories: true)
            try manager.createDirectory(at: kept, withIntermediateDirectories: true)
            try Data(#"{"approved":true,"envelope":"signed"}"#.utf8).write(to: leftover.appendingPathComponent("entry.json"))
            try Data("keep".utf8).write(to: kept.appendingPathComponent("keep.json"))

            AppEnvironment.removeLeftoverManifestBindingJournal(in: support)

            #expect(!manager.fileExists(atPath: leftover.path))
            #expect(manager.fileExists(atPath: kept.appendingPathComponent("keep.json").path))

            // Removing again, with the folder already gone, changes nothing else.
            AppEnvironment.removeLeftoverManifestBindingJournal(in: support)
            #expect(!manager.fileExists(atPath: leftover.path))
            #expect(manager.fileExists(atPath: kept.appendingPathComponent("keep.json").path))
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/AppEnvironment.swift"), encoding: .utf8)
        let bootstrap = try #require(source.range(of: "static func bootstrap() -> AppEnvironment"))
        #expect(source[bootstrap.lowerBound...].contains("Self.removeLeftoverManifestBindingJournal(in: places.support)"))
    }

    @Test func launchRemovesOnlyTheLeftoverSecretApprovalJournal() async throws {
        try await withTemporaryFolder { support in
            let old = support.appendingPathComponent("SecretApprovalJournal/entry.json")
            let kept = VaultAnswerStore(folder: support.appendingPathComponent("Alfonso/VaultAnswers", isDirectory: true))
            let answer = VaultAnswerStore.Rules.VaultLine(card: .init(computer: "computer", id: "card", round: 1),
                                                       vault: "vault", content: "keep")
            try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("leftover".utf8).write(to: old)
            try kept.write(.yes(line: answer))

            AppEnvironment.removeLeftoverSecretApprovalJournal(in: support)
            #expect(!FileManager.default.fileExists(atPath: old.deletingLastPathComponent().path))
            AppEnvironment.removeLeftoverSecretApprovalJournal(in: support)

            #expect(!FileManager.default.fileExists(atPath: old.deletingLastPathComponent().path))
            #expect(try kept.found().vaults.map(\.content) == ["keep"])
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/AppEnvironment.swift"), encoding: .utf8)
        let bootstrap = try #require(source.range(of: "static func bootstrap() -> AppEnvironment"))
        #expect(source[bootstrap.lowerBound...].contains("Self.removeLeftoverSecretApprovalJournal(in: places.support)"))
    }

    @Test func theInstalledContainerUsesTheAppsOwnFoldersSettingsAndKeychain() {
        let installed = AppStores.installed
        #expect(installed.places.support == FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        #expect(installed.places.caches == FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0])
        #expect(installed.settings === UserDefaults.standard)
        #expect(installed.sharedPreferences === SharedPreferences.current)
        #expect(installed.keychain.calls is SystemKeychainCalls)
    }

    @Test func theInstalledContainerIsInUseUntilAnotherIs() async throws {
        #expect(AppStores.current === AppStores.installed)
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                #expect(AppStores.current === AppStores.installed)
                let other = AppStores(temporaryFolder: folder)
                AppStores.use(other)
                #expect(AppStores.current === other)
                #expect(AppGroup.container() == folder.appendingPathComponent("Group", isDirectory: true))
                #expect(AppGroup.defaults === other.groupSettings)
                #expect(StoresInUse.settings === other.settings)
                #expect(SharedPreferences.current === other.sharedPreferences)
                let elsewhere = await Task { AppStores.current === other }.value
                #expect(elsewhere)
                AppStores.use(.installed)
                #expect(AppStores.current === AppStores.installed)
                #expect(StoresInUse.settings === UserDefaults.standard)
            }
        }
        #expect(AppStores.current === AppStores.installed)
    }

    @Test func settingsInMemoryAnswerAsSettingsDo() throws {
        let settings = MemorySettings()
        let key = "memory-settings-\(UUID().uuidString)"
        var told = 0
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: settings, queue: nil) { _ in
            MainActor.assumeIsolated { told += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        settings.register(defaults: [key: "registered"])
        #expect(settings.string(forKey: key) == "registered")
        told = 0
        settings.set("written", forKey: key)
        #expect(told == 1)
        #expect(settings.string(forKey: key) == "written")
        #expect(settings.dictionaryRepresentation()[key] as? String == "written")
        settings.removeObject(forKey: key)
        #expect(told == 2)
        #expect(settings.string(forKey: key) == "registered")

        settings.set(true, forKey: "flag")
        settings.set(["a": Date(timeIntervalSince1970: 1)], forKey: "dates")
        #expect(settings.bool(forKey: "flag"))
        #expect(settings.object(forKey: "flag") as? Bool == true)
        #expect(settings.dictionary(forKey: "dates") as? [String: Date] == ["a": Date(timeIntervalSince1970: 1)])
        settings.set(nil as Any?, forKey: "flag")
        #expect(settings.object(forKey: "flag") == nil)
        #expect(UserDefaults.standard.object(forKey: key) == nil)
    }

    @Test func aKeychainInMemoryMatchesItemsAsTheDevicesDoes() {
        let calls = MemoryKeychain()
        func query(_ account: String?, group: String? = nil) -> [String: Any] {
            var query: [String: Any] = [kSecAttrService as String: "service"]
            query[kSecAttrAccount as String] = account
            query[kSecAttrAccessGroup as String] = group
            return query
        }
        func item(_ account: String, group: String, _ bytes: [UInt8]) -> [String: Any] {
            query(account, group: group).merging([kSecValueData as String: Data(bytes)]) { $1 }
        }
        #expect(calls.copyData(query("a")).status == errSecItemNotFound)
        #expect(calls.add(item("a", group: "one", [1])) == errSecSuccess)
        #expect(calls.add(item("a", group: "two", [2])) == errSecDuplicateItem)
        #expect(calls.add(item("b", group: "two", [3])) == errSecSuccess)
        #expect(calls.copyData(query("a")).data == Data([1]))
        #expect(calls.copyData(query("a", group: "two")).status == errSecItemNotFound)
        #expect(calls.copyAccounts(query(nil)).accounts == ["a", "b"])
        #expect(calls.copyGroup(query("b")).group == "two")
        #expect(calls.update(query("a"), [kSecValueData as String: Data([4])]) == errSecSuccess)
        #expect(calls.copyData(query("a")).data == Data([4]))
        #expect(calls.delete(query("a")) == errSecSuccess)
        #expect(calls.delete(query("a")) == errSecItemNotFound)
    }
}
