import Foundation
import Testing

struct SharedPreferencesSourceTests {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test func pairingStoresNeverUseStandardDefaults() throws {
        let paired = try String(contentsOf: root.appendingPathComponent("Alfonso/Fed/PairedComputers.swift"), encoding: .utf8)
        let settings = try String(contentsOf: root.appendingPathComponent("Alfonso/Fed/FedSettings.swift"), encoding: .utf8)
        let addresses = try String(contentsOf: root.appendingPathComponent("Alfonso/Fed/PeerAddressCache.swift"), encoding: .utf8)
        // Machine IDs are deliberately app-only; only the paired list in this
        // file participates in the App Group migration.
        let list = try #require(paired.range(of: "enum PairedComputerList"))
        for source in [String(paired[list.lowerBound...]), settings, addresses] {
            #expect(!usesStandardDefaults(source), "pairing and connection stores must use SharedPreferences")
        }
        #expect(usesStandardDefaults("let defaults = UserDefaults.standard"))
        #expect(usesStandardDefaults("init(defaults: UserDefaults = .standard) {}"))
    }

    @Test func sharedPreferencesUseTheDeclaredAppGroup() throws {
        let group = try String(contentsOf: root.appendingPathComponent("Alfonso/AppGroup.swift"), encoding: .utf8)
        let preferences = try String(contentsOf: root.appendingPathComponent("Alfonso/Shared/SharedPreferences.swift"), encoding: .utf8)
        let project = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        #expect(group.contains("UserDefaults(suiteName: identifier)"))
        #expect(group.contains("fileManager.containerURL(forSecurityApplicationGroupIdentifier: identifier)"))
        #expect(preferences.contains("AppGroup.installedContainer() == nil ? nil : AppGroup.installedDefaults"))
        #expect(preferences.contains("injected ?? StoresInUse.other?.sharedPreferences ?? installed"))
        #expect(project.contains("- path: Alfonso/AppGroup.swift"))
    }

    private func usesStandardDefaults(_ source: String) -> Bool {
        source.range(of: #"\.\s*standard\b"#, options: .regularExpression) != nil
    }
}
