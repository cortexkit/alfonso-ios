import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct DeviceTokenExpiryTests {
    private let expiryMilliseconds = "1794256000000"
    private let expiryDate = Date(timeIntervalSince1970: 1_794_256_000)
    private let locale = Locale(identifier: "en_US")
    private let timeZone = TimeZone(secondsFromGMT: 0)!

    private func token(claims: [String: Any]) throws -> String {
        let body = try JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys])
        return "\(base64URL(body)).\(base64URL(Data("dummy-hmac".utf8)))"
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func claims(expiry: Any, accountID: String = "acct_01ABC") -> [String: Any] {
        [
            "account_id": accountID,
            "expires_at_ms": expiry,
            "token_id": "01JTESTTOKEN",
            "token_version": "3",
            "x25519_pubkey_hex": String(repeating: "a", count: 64),
        ]
    }

    @Test func decodesExpiryFromDeviceToken() throws {
        let token = try token(claims: claims(expiry: expiryMilliseconds))

        #expect(DeviceTokenExpiry.decode(token) == .expiry(expiryDate))
    }

    @Test func decodesBase64URLBodyContainingHyphenAndUnderscore() throws {
        let token = try token(claims: claims(expiry: expiryMilliseconds, accountID: "\u{0BFF}"))
        let bodyPart = token.split(separator: ".")[0]

        #expect(bodyPart.contains("-"))
        #expect(bodyPart.contains("_"))
        #expect(DeviceTokenExpiry.decode(token) == .expiry(expiryDate))
    }

    @Test func rejectsWrongTokenPartCount() {
        #expect(DeviceTokenExpiry.decode("only-one-part") == .malformed)
        #expect(DeviceTokenExpiry.decode("a.b.c") == .malformed)
    }

    @Test func rejectsBadBase64URLInEitherTokenPart() {
        #expect(DeviceTokenExpiry.decode("!.aG1hYw") == .malformed)
        #expect(DeviceTokenExpiry.decode("e30.!") == .malformed)
        #expect(DeviceTokenExpiry.decode("e30.") == .malformed)
    }

    @Test func rejectsNonJSONBody() {
        let token = "\(base64URL(Data("not json".utf8))).\(base64URL(Data("dummy-hmac".utf8)))"

        #expect(DeviceTokenExpiry.decode(token) == .malformed)
    }

    @Test func rejectsBodyWithoutExpiryClaim() throws {
        let token = try token(claims: ["account_id": "acct_01ABC"])

        #expect(DeviceTokenExpiry.decode(token) == .malformed)
    }

    @Test func rejectsExpiryThatIsNotADecimalString() throws {
        let numericValue = try token(claims: claims(expiry: 1_794_256_000_000))
        let nonDecimalString = try token(claims: claims(expiry: "17x4256000000"))
        let signedString = try token(claims: claims(expiry: "-1794256000000"))

        #expect(DeviceTokenExpiry.decode(numericValue) == .malformed)
        #expect(DeviceTokenExpiry.decode(nonDecimalString) == .malformed)
        #expect(DeviceTokenExpiry.decode(signedString) == .malformed)
    }

    @Test func omitsPresentationWhenNoTokenIsStored() {
        #expect(accountTokenExpiryPresentation(
            for: nil,
            now: expiryDate,
            locale: locale,
            timeZone: timeZone) == nil)
    }

    @Test func showsMediumDateWhenExpiryIsMoreThanFourteenDaysAway() throws {
        let token = try token(claims: claims(expiry: expiryMilliseconds))
        let presentation = try #require(accountTokenExpiryPresentation(
            for: token,
            now: expiryDate.addingTimeInterval(-15 * 24 * 60 * 60),
            locale: locale,
            timeZone: timeZone))

        #expect(presentation.text == "Account token expires Nov 9, 2026")
        #expect(!presentation.isWarning)
    }

    @Test func warnsAtFourteenDaysButNotFifteenDays() throws {
        let token = try token(claims: claims(expiry: expiryMilliseconds))
        let atFourteenDays = try #require(accountTokenExpiryPresentation(
            for: token,
            now: expiryDate.addingTimeInterval(-14 * 24 * 60 * 60),
            locale: locale,
            timeZone: timeZone))
        let atFifteenDays = try #require(accountTokenExpiryPresentation(
            for: token,
            now: expiryDate.addingTimeInterval(-15 * 24 * 60 * 60),
            locale: locale,
            timeZone: timeZone))

        #expect(atFourteenDays.text == "Account token expires in 14 days. Re-enroll from this screen to keep connecting away from home.")
        #expect(atFourteenDays.isWarning)
        #expect(atFifteenDays.text == "Account token expires Nov 9, 2026")
        #expect(!atFifteenDays.isWarning)
    }

    @Test func warnsWithRemainingDaysInTheRowText() throws {
        let token = try token(claims: claims(expiry: expiryMilliseconds))
        let presentation = try #require(accountTokenExpiryPresentation(
            for: token,
            now: expiryDate.addingTimeInterval(-6 * 24 * 60 * 60),
            locale: locale,
            timeZone: timeZone))

        #expect(presentation.text == "Account token expires in 6 days. Re-enroll from this screen to keep connecting away from home.")
        #expect(presentation.isWarning)
    }

    @Test func saysOneDayInTheSingular() throws {
        let token = try token(claims: claims(expiry: expiryMilliseconds))
        let presentation = try #require(accountTokenExpiryPresentation(
            for: token,
            now: expiryDate.addingTimeInterval(-12 * 60 * 60),
            locale: locale,
            timeZone: timeZone))

        #expect(presentation.text == "Account token expires in 1 day. Re-enroll from this screen to keep connecting away from home.")
    }

    @Test func saysWhenTheTokenHasExpired() throws {
        let token = try token(claims: claims(expiry: expiryMilliseconds))
        let presentation = try #require(accountTokenExpiryPresentation(
            for: token,
            now: expiryDate.addingTimeInterval(1),
            locale: locale,
            timeZone: timeZone))

        #expect(presentation.text == "Account token expired on Nov 9, 2026. Re-enroll to reconnect.")
        #expect(presentation.isWarning)
    }

    @Test func saysWhenExpiryCannotBeRead() {
        let presentation = accountTokenExpiryPresentation(
            for: "malformed.token",
            now: expiryDate,
            locale: locale,
            timeZone: timeZone)

        #expect(presentation == AccountTokenExpiryPresentation(
            text: "Account token expiry unknown.",
            isWarning: false))
    }

    @Test func presentsAppVersionAndBuild() {
        #expect(appBuildPresentation(infoDictionary: [
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "220"
        ]) == "Alfonso 1.0 (220)")
    }

    @Test func usesUnknownBuildWhenVersionInformationIsMissing() {
        #expect(appBuildPresentation(infoDictionary: [:]) == "Alfonso (build unknown)")
        #expect(appBuildPresentation(infoDictionary: ["CFBundleShortVersionString": "1.0"])
            == "Alfonso (build unknown)")
        #expect(appBuildPresentation(infoDictionary: ["CFBundleVersion": "220"])
            == "Alfonso (build unknown)")
    }

    @Test(arguments: [false, true]) @MainActor
    func accountPageShowsLocalExpiryWithoutInferringMembership(installed: Bool) throws {
        let suite = "diagnostics-expiry-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bearer = installed ? try token(claims: claims(expiry: expiryMilliseconds)) : nil
        let client = AccountClient(deletionGate: AccountDeletionGate(defaults: defaults),
            installedDeviceBearer: { bearer }, pinnedAccountID: { "" })
        let checks = DiagnosticsCheckStore(client: client, renewalState: { nil }, internetRead: { _ in
            Issue.record("Opening Account ran the internet test")
            return .init(https: .failed, webSocket: .notChecked)
        }, membershipRead: { _ in
            Issue.record("Opening Account checked membership")
            return .unconfirmed
        })
        let page = DiagnosticsAccountPage(checks: checks, onRepair: {
            Issue.record("Opening Account started Repair without a tap")
        }, onBack: {})
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.layoutIfNeeded()
        let text = installed ? DiagnosticsMenu.date(expiryDate) : "Not recorded"
        let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        #expect(labels.contains("Next expiry, \(text)"))
        #expect(labels.contains("Not checked"))
        #expect(!labels.contains { $0.contains("acct_01ABC") || $0.contains("01JTESTTOKEN") })
    }
}
