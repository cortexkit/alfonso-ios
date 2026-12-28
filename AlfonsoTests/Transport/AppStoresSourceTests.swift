import Foundation
import Testing
@testable import AlfonsoTestSupport

/// Keeps every store of the app inside its container. A file that looked up a
/// folder, the settings or the keychain on its own would go on writing to the
/// app's own data when the app has been given other stores.
struct AppStoresSourceTests {
    /// The files that may, and why. A reason ends when its file no longer
    /// needs it: the test asks for that too.
    static let allowed: [String: String] = [
        "Alfonso/Base/Storage/AppPlaces.swift": "the container's folders",
        "Alfonso/Base/Storage/AppStores.swift": "the container",
        "Alfonso/Base/Keychain/PhoneKeyStore.swift": "the container's keychain",
        "Alfonso/Base/Keychain/KeychainCalls.swift": "the only calls to the Security framework",
        "Alfonso/Base/AppGroup.swift": "the one lookup of the App Group, compiled into the extensions, which have no container",
        "Alfonso/Base/Shared/SharedPreferences.swift": "the installed preferences, compiled into the extensions",
        "Alfonso/Base/Push/PushSealingKey.swift": "the notification extension's default keychain",
        "Alfonso/Base/Push/PushTapAuthentication.swift": "the notification extension's default keychain",
        "Alfonso/Base/Push/PushSenderKeys.swift": "the notification extension's default keychain",
        "Alfonso/Base/Share/SharePhotoUpload.swift": "the share extension's default keychain; the app passes its own",
        "Alfonso/Base/Fed/ConnectionLog.swift": "one log for the process, which stays in the App Group whichever stores are in use",
        "Alfonso/AppEnvironment.swift": "SubcFed replaces the identity of a deleted account only in its own keychain store",
    ]

    private static let lookups = [
        #"applicationSupportDirectory"#, #"cachesDirectory"#, #"containerURL\("#, #"AppGroup\.installed"#,
        #"UserDefaults\.standard"#, #"UserDefaults\(\)"#, #"UserDefaults\(suiteName"#, #"@AppStorage"#,
        // The same settings under their short name, as an argument or a default.
        #"UserDefaults\??\s*=\s*\.standard\b"#, #"([dD]efaults|[sS]ettings):\s*\.standard\b"#, #"\?\?\s*\.standard\b"#,
        #"SecItem(Add|CopyMatching|Update|Delete)\b"#, #"SystemKeychainCalls\("#,
        #"FedKeychainPrivateKeyStore\s*(\(|=)"#,
    ].joined(separator: "|")

    /// The lines that look a place up themselves, by number. Comments don't
    /// count, nor does code that only a debug build compiles, such as the sample
    /// screens a launch argument opens.
    static func ownLookups(in source: String) -> [(line: Int, text: String)] {
        var found: [(Int, String)] = []
        // For each open `#if`: whether the lines after it are for debug builds only.
        var conditions: [Bool] = []
        for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("#if") {
                conditions.append(text == "#if DEBUG")
            } else if text.hasPrefix("#else") || text.hasPrefix("#elseif") {
                if !conditions.isEmpty { conditions[conditions.count - 1] = false }
            } else if text.hasPrefix("#endif") {
                _ = conditions.popLast()
            } else if !conditions.contains(true) {
                let code = text.replacingOccurrences(of: #"(^|\s)//.*$"#, with: "", options: .regularExpression)
                if code.range(of: lookups, options: .regularExpression) != nil { found.append((index + 1, code)) }
            }
        }
        return found
    }

    @Test func theScanFindsALookup() {
        for line in ["let folder = URL.applicationSupportDirectory", "for: .cachesDirectory, in: .userDomainMask)[0]",
                     "init(defaults: UserDefaults = .standard) {", "let store = Store(defaults: .standard)",
                     "let store = given ?? .standard", "SecItemAdd(query as CFDictionary, nil)",
                     "keyStore: FedKeychainPrivateKeyStore(),", "keyStore: FedKeychainPrivateKeyStore = .init()"] {
            #expect(Self.ownLookups(in: "\n" + line).map(\.line) == [2], "\(line)")
        }
        #expect(Self.ownLookups(in: "// UserDefaults.standard\nlet range = AppFrameRate.standard").isEmpty)
        #expect(Self.ownLookups(in: "#if DEBUG\nUserDefaults.standard\n#else\nUserDefaults.standard\n#endif").map(\.line) == [4])
    }

    @Test func onlyTheContainerLooksUpPlaces() throws {
        let root = AppStoresPlacesTestsHelpers.root
        let folder = root.appendingPathComponent("Alfonso", isDirectory: true)
        let sources = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(sources.count > 500, "the scan didn't reach the app's sources")
        var used: Set<String> = []
        for url in sources {
            let name = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            let found = Self.ownLookups(in: try String(contentsOf: url, encoding: .utf8))
            guard !found.isEmpty else { continue }
            used.insert(name)
            guard Self.allowed[name] == nil else { continue }
            for lookup in found {
                Issue.record("\(name):\(lookup.line) looks up a place itself; ask AppStores.current for it: \(lookup.text)")
            }
        }
        #expect(used.isSuperset(of: Self.allowed.keys), "no longer needed: \(Set(Self.allowed.keys).subtracting(used).sorted())")
    }
}
