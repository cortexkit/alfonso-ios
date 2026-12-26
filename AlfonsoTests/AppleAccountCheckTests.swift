import AuthenticationServices
import CryptoKit
import Foundation
import Security
import Testing
import UIKit

@testable import Alfonso

@Suite("Apple account check")
@MainActor
struct AppleAccountCheckTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private static let syntheticSub = "000123.0a1b2c3d4e5f60718293a4b5c6d7e8f9.0456"

    // MARK: Wording

    @Test func theRowUsesTheApprovedWording() {
        #expect(AppleAccountCheck.title == "Apple account check")
        #expect(AppleAccountCheck.actionTitle == "Check with Apple")
        #expect(AppleAccountCheck.failure == "Couldn’t check with Apple.")
        #expect(AppleAccountCheck.codePrefix == "Comparison code: ")
        #expect(AppleAccountCheck.staysNote == "This code stays on this phone.")
    }

    @Test func theRequestAsksForNoNameOrEmail() {
        #expect((SystemAppleIDCheck.request().requestedScopes ?? []).isEmpty)
    }

    // MARK: The code

    @Test func theCodeIsTheStartOfTheSHA256OfThePrefixedSub() async throws {
        let digest = SHA256.hash(data: Data("cortexkit-apple-phone-check-v1:\(Self.syntheticSub)".utf8))
        let expected = String(digest.map { String(format: "%02x", $0) }.joined().prefix(8))
        #expect(AppleAccountCheck.comparisonCode(subject: Self.syntheticSub) == expected)
        #expect(expected == "c3ab7b87")

        let model = AppleAccountCheckModel(notifications: NotificationCenter()) { _ in
            .credential(user: Self.syntheticSub, identityToken: try? Self.token(sub: Self.syntheticSub))
        }
        model.check(anchor: UIWindow(frame: .zero))
        await model.pendingCheck?.value
        #expect(model.state == .code(expected))
        #expect(model.lines == ["Comparison code: \(expected)", "This code stays on this phone."])
    }

    @Test func theSubIsReadFromAnyBase64URLPayloadLength() throws {
        // A run of "?" encodes to "Pz8/", so the payload has a "_" once made
        // URL-safe; the three lengths cover every amount of stripped padding.
        for sub in ["a", "ab", "abc"] {
            let token = try Self.token(sub: sub, extra: ["note": "??????"])
            #expect(AppleAccountCheck.subject(ofIdentityToken: token) == sub)
        }
        #expect(AppleAccountCheck.subject(ofIdentityToken: try Self.token(sub: nil)) == nil)
        #expect(AppleAccountCheck.subject(ofIdentityToken: Data("not-a-token".utf8)) == nil)
    }

    @Test func aTokenForAnotherAccountIsRefused() async throws {
        let mismatched = try Self.token(sub: "000999.ffffffffffffffffffffffffffffffff.0999")
        let model = AppleAccountCheckModel(notifications: NotificationCenter()) { _ in
            .credential(user: Self.syntheticSub, identityToken: mismatched)
        }
        model.check(anchor: UIWindow(frame: .zero))
        await model.pendingCheck?.value
        #expect(model.state == .refused)
        #expect(model.lines == ["Couldn’t check with Apple."])
        #expect(AppleAccountCheck.comparisonCode(user: Self.syntheticSub, identityToken: nil) == nil)
        #expect(AppleAccountCheck.comparisonCode(user: Self.syntheticSub, identityToken: try Self.token(sub: nil)) == nil)
    }

    @Test func cancellingShowsNothingAndAFailureShowsTheFailureLine() async {
        for (answer, state) in [(AppleIDCheckResult.canceled, AppleAccountCheckModel.State.idle), (.failed, .refused)] {
            let model = AppleAccountCheckModel(notifications: NotificationCenter()) { _ in answer }
            model.check(anchor: UIWindow(frame: .zero))
            await model.pendingCheck?.value
            #expect(model.state == state)
        }
    }

    // MARK: Memory only

    @Test func aCheckStoresNothingInDefaultsOrTheKeychain() async throws {
        let sub = "000123.\(UUID().uuidString.lowercased()).0456"
        let token = try Self.token(sub: sub)
        let model = AppleAccountCheckModel(notifications: NotificationCenter()) { _ in
            .credential(user: sub, identityToken: token)
        }
        model.check(anchor: UIWindow(frame: .zero))
        await model.pendingCheck?.value
        let code = AppleAccountCheck.comparisonCode(subject: sub)
        #expect(model.state == .code(code))

        let needles = [sub, code, String(decoding: token, as: UTF8.self)]
        var defaults = [UserDefaults.standard]
        if let group = UserDefaults(suiteName: AppGroup.identifier) { defaults.append(group) }
        for store in defaults {
            let stored = Self.text(of: store.dictionaryRepresentation())
            for needle in needles { #expect(!stored.contains(needle), "defaults hold \(needle)") }
        }
        let keychain = try Self.keychainText()
        for needle in needles { #expect(!keychain.contains(needle), "keychain holds \(needle)") }
    }

    @Test func goingToTheBackgroundClearsTheCode() async throws {
        let token = try Self.token(sub: Self.syntheticSub)
        for notification in [UIApplication.didEnterBackgroundNotification, UIScene.didEnterBackgroundNotification] {
            let center = NotificationCenter()
            let model = AppleAccountCheckModel(notifications: center) { _ in
                .credential(user: Self.syntheticSub, identityToken: token)
            }
            model.check(anchor: UIWindow(frame: .zero))
            await model.pendingCheck?.value
            #expect(model.lines.count == 2)
            center.post(name: notification, object: nil)
            #expect(model.state == .idle, "\(notification.rawValue)")
            #expect(model.lines.isEmpty)
        }
    }

    @Test func anAnswerArrivingAfterTheBackgroundIsDropped() async throws {
        let center = NotificationCenter()
        let held = HeldAnswer()
        let model = AppleAccountCheckModel(notifications: center) { _ in
            await withCheckedContinuation { held.continuation = $0 }
        }
        model.check(anchor: UIWindow(frame: .zero))
        let pending = model.pendingCheck
        for _ in 0..<1_000 where held.continuation == nil { await Task.yield() }
        let continuation = try #require(held.continuation)
        #expect(model.state == .checking)
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(model.state == .idle)
        continuation.resume(returning: .credential(user: Self.syntheticSub,
                                                   identityToken: try Self.token(sub: Self.syntheticSub)))
        await pending?.value
        #expect(model.state == .idle)
        #expect(model.lines.isEmpty)
    }

    @Test func closingDiagnosticsClearsTheCode() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let oldKey = scene.keyWindow
        defer { window.isHidden = true; oldKey?.makeKey() }
        let token = try Self.token(sub: Self.syntheticSub)
        let model = AppleAccountCheckModel(notifications: NotificationCenter()) { _ in
            .credential(user: Self.syntheticSub, identityToken: token)
        }
        let environment = AppEnvironment(
            managementClient: ProjectsFixtureClient(), transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        let overview = DiagnosticsOverview(computers: .init(computers: ComputersModel(), environment: environment),
            checks: DiagnosticsCheckStore(client: AccountClient()), readNotificationPermission: { nil },
            build: "Alfonso", onNavigate: { _ in })
        let page = ConnectionSettingsView(overview: overview, isPushed: true, sceneState: .foregroundActive,
            appleAccountCheck: model, close: {})
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        let button = try #require(PairingReferenceTests.controls(in: page.view)
            .first { $0.accessibilityLabel == AppleAccountCheck.actionTitle })
        button.sendActions(for: .touchUpInside)
        await model.pendingCheck?.value
        #expect(model.state == .code(AppleAccountCheck.comparisonCode(subject: Self.syntheticSub)))
        page.beginAppearanceTransition(false, animated: false)
        page.endAppearanceTransition()
        #expect(model.state == .idle)
    }

    // MARK: Entitlement

    @Test func onlyTheAppCarriesSignInWithApple() throws {
        let key = "com.apple.developer.applesignin"
        let app = try Self.entitlements("Alfonso/Alfonso.entitlements")
        #expect(app[key] as? [String] == ["Default"])
        for path in ["AlfonsoShare/AlfonsoShare.entitlements",
                     "AlfonsoNotificationService/AlfonsoNotificationService.entitlements"] {
            #expect(try Self.entitlements(path)[key] == nil, "\(path)")
        }

        // xcodegen writes the entitlements files from project.yml, so the key
        // must sit in the app target's block, and only there.
        let project = try Self.source("project.yml")
        #expect(project.components(separatedBy: "\(key):").count == 2)
        let appBlock = try #require(project.range(of: "path: Alfonso/Alfonso.entitlements"))
        let appSettings = try #require(project.range(of: "\n    settings:", range: appBlock.upperBound..<project.endIndex))
        #expect(project[appBlock.upperBound..<appSettings.lowerBound].contains("\(key):\n          - Default"))

        let release = try Self.source("scripts/testflight-release.sh")
        #expect(release.contains("\"\(key)\": \"Default\","))
        #expect(release.contains("app_only_entitlements = [\"\(key)\"]"))
        #expect(release.contains("for key in app_only_entitlements:\n        if key in ext_entitlements:"))
        #expect(release.contains("for key in app_only_entitlements:\n        if key in share_entitlements:"))
    }

    // MARK: Helpers

    private final class HeldAnswer {
        var continuation: CheckedContinuation<AppleIDCheckResult, Never>?
    }

    /// An unsigned identity token in Apple's layout, with only the claims the check reads.
    private static func token(sub: String?, extra: [String: String] = [:]) throws -> Data {
        func segment(_ object: [String: String]) throws -> String {
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        var claims = extra.merging(["iss": "https://appleid.apple.com", "aud": "io.cortexkit.alfonso"]) { $1 }
        if let sub { claims["sub"] = sub }
        return Data("\(try segment(["alg": "RS256", "kid": "synthetic"])).\(try segment(claims)).c2lnbmF0dXJl".utf8)
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private static func entitlements(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private static func text(of value: Any) -> String {
        if let data = value as? Data { return String(decoding: data, as: UTF8.self) }
        if let array = value as? [Any] { return array.map(text(of:)).joined(separator: "\n") }
        if let dictionary = value as? [String: Any] {
            return dictionary.map { "\($0.key)\n\(text(of: $0.value))" }.joined(separator: "\n")
        }
        return "\(value)"
    }

    /// Every password item's attributes and contents, and every key's attributes.
    private static func keychainText() throws -> String {
        var found: [String] = []
        for (itemClass, returnsData) in [(kSecClassGenericPassword, true), (kSecClassInternetPassword, true),
                                         (kSecClassKey, false)] {
            var query: [String: Any] = [kSecClass as String: itemClass, kSecMatchLimit as String: kSecMatchLimitAll,
                                        kSecReturnAttributes as String: true]
            if returnsData { query[kSecReturnData as String] = true }
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            try #require(status == errSecSuccess || status == errSecItemNotFound, "keychain read \(status)")
            if let items = result as? [[String: Any]] { found += items.map { text(of: $0) } }
        }
        return found.joined(separator: "\n")
    }
}
