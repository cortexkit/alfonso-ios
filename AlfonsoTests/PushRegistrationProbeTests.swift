import Foundation
import CryptoKit
import Testing
import UserNotifications
@testable import Alfonso

/// The push registration diagnostic's reporting rules.
///
/// The registration call itself needs a device and a user decision, so what is
/// testable here is how a result is classified — which is where the misleading
/// answer would come from.
struct PushRegistrationProbeTests {

    /// A token is reported by size and prefix, never in full.
    ///
    /// The token is a routing address for this install. Showing it whole on a
    /// diagnostic screen puts it in screenshots and pasted logs, and it is not
    /// needed to establish the property the probe exists for.
    @Test func aTokenIsDescribedWithoutBeingReproduced() throws {
        let token = Data([0xde, 0xad, 0xbe, 0xef, 0x01, 0x02, 0x03, 0x04])

        let outcome = PushRegistrationProbe.describe(token: token)

        #expect(outcome == .registered(tokenPrefix: "deadbeef", byteCount: 8))
        #expect(outcome.summary.contains("8 bytes"))
        // The tail must not appear: the prefix is 4 bytes, so the 5th onward are
        // what a full rendering would leak.
        #expect(!outcome.summary.contains("01020304"))
    }

    /// Only a real registration counts as proof.
    ///
    /// Each other case is paired against it so the property cannot pass by
    /// treating everything as proven or everything as unproven.
    @Test func onlyARegisteredOutcomeProvesTheChain() {
        #expect(PushRegistrationProbe.describe(token: Data([1, 2, 3, 4])).isProven)
        #expect(!PushRegistrationProbe.Outcome.notDetermined.isProven)
        #expect(!PushRegistrationProbe.Outcome.denied.isProven)
        #expect(!PushRegistrationProbe.Outcome.failed("no entitlement").isProven)
    }

    /// A refusal is reported as a refusal, not as a failure.
    ///
    /// The two need different words on screen: a failure invites debugging the
    /// build, and a refusal is a decision only the user can reverse, in Settings.
    @Test func aRefusalIsDistinguishedFromAFailure() throws {
        let refused = try #require(
            PushRegistrationProbe.outcome(forRequest: .success(false), existing: .notDetermined))
        #expect(refused == .denied)

        let alreadyDenied = try #require(
            PushRegistrationProbe.outcome(forRequest: .success(true), existing: .denied))
        #expect(alreadyDenied == .denied,
                "a standing refusal outranks a grant result, or a stale grant reads as permission")
    }

    /// A request that could not be made is not a refusal.
    ///
    /// The two send a reader to opposite places: a refusal is reversed in
    /// Settings, and a failed request means nobody was ever asked, so the screen
    /// would be telling them to re-enable something they never turned off.
    @Test func afailedRequestIsNotReportedAsARefusal() throws {
        struct AskFailed: Error, LocalizedError {
            var errorDescription: String? { "the system declined to present the prompt" }
        }
        let outcome = try #require(
            PushRegistrationProbe.outcome(
                forRequest: .failure(AskFailed()), existing: .notDetermined))

        #expect(outcome != .denied, """
            a permission request that FAILED was reported as a refusal, which \
            blames the reader for a decision they were never offered
            """)
        guard case let .failed(reason) = outcome else {
            Issue.record("expected a failure outcome, got \(outcome)")
            return
        }
        #expect(reason.contains("declined to present"), """
            the system's reason was discarded, which is the only thing that \
            distinguishes this from every other failure
            """)
    }

    /// A standing refusal still outranks a failed request.
    ///
    /// The reader HAS refused; that the fresh request also failed does not make
    /// the refusal less true, and reporting a fault would hide the one thing
    /// they can act on.
    @Test func astandingRefusalOutranksAFailedRequest() throws {
        struct AskFailed: Error {}
        let outcome = try #require(
            PushRegistrationProbe.outcome(
                forRequest: .failure(AskFailed()), existing: .denied))
        #expect(outcome == .denied)
    }

    /// The diagnostic is reachable, and only from a deliberate tap.
    ///
    /// A source scan of the settings action and launch callback. The rules
    /// being fenced are opposite in direction: the probe must be invoked
    /// somewhere, and it must NOT be invoked at launch — a probe nothing calls
    /// is a diagnostic that looks finished and reports nothing, and one that
    /// runs on its own spends the single permission prompt iOS allows before a
    /// notification can arrive.
    @Test func theProbeIsReachableAndNotRunAtLaunch() throws {
        let permissions = try source("Alfonso/Settings/AppPermissionStatus.swift")
        let diagnostics = try source("Alfonso/Diagnostics/DiagnosticsNotificationsPage.swift")
        let app = try source("Alfonso/Push/PushAppDelegate.swift")
        let start = try #require(app.range(of: "didFinishLaunchingWithOptions"))
        let end = try #require(app.range(of: "/// Handles a silent push", range: start.upperBound..<app.endIndex))
        let launch = app[start.lowerBound..<end.lowerBound]

        #expect(permissions.contains("case .notifications: _ = await PushRegistrationProbe.run()"),
                "the diagnostic has no call site, so it can never report anything")
        #expect(diagnostics.contains("await permissions.request(.notifications)"))
        #expect(!app.contains("PushRegistrationProbe.run()"),
                "running at launch asks for permission before anything can arrive")
        #expect(!launch.contains("registerForRemoteNotifications()"),
                "registering without checking permission would bypass the deliberate tap")
        #expect(launch.contains("Self.registerIfAlreadyPermitted()"))
        let guardStart = try #require(app.range(of: "guard status == .authorized || status == .provisional else { return }"))
        let registration = try #require(app.range(of: "UIApplication.shared.registerForRemoteNotifications()"))
        #expect(registration.lowerBound > guardStart.upperBound)
    }

    /// Reads an app source file, failing if it is not there.
    ///
    /// A scan that silently found nothing would pass every assertion above,
    /// which is the failure these assertions exist to prevent.
    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Being granted permission is not itself an outcome.
    ///
    /// Reporting success at this point would claim the chain works having tested
    /// only that the user said yes — the entitlement, the capability and APNs
    /// reachability are all still unproven, and all three fail silently.
    @Test func aGrantAloneIsNotReportedAsSuccess() {
        #expect(PushRegistrationProbe.outcome(forRequest: .success(true), existing: .notDetermined) == nil)
    }
}

/// Publishing this device's delivery route.
///
/// A sender needs two facts only this device knows: the APNs token Apple issues
/// it, and which sealing key to seal to. The sealing key travels at enrollment;
/// the token cannot, because Apple issues it asynchronously afterwards and
/// reissues it on restore, reinstall and some upgrades.
struct PushRouteRegistrationTests {
    @MainActor @Test func overlappingTokenCallbacksKeepTheLatestRoute() async throws {
        let delegate = PushAppDelegate()
        let publicationExclusion = PushRoutePublicationExclusion()
        let oldRoute = SecretTestGate()
        let routes = Mutex<[String]>([])
        var reported: [String] = []
        let report: @MainActor (String) -> Void = { reported.append($0) }
        let publish: @Sendable (String) async -> String = { token in
            if token == "old" { await oldRoute.wait() }
            routes.withLock { $0.append(token) }
            return token
        }
        let first = delegate.startPushRoutePublication(tokenHex: "old", publicationExclusion: publicationExclusion,
                                                       publish: publish, report: report)
        await oldRoute.waitUntilEntered()
        let second = delegate.startPushRoutePublication(tokenHex: "new", publicationExclusion: publicationExclusion,
                                                        publish: publish, report: report)
        let deadline = ContinuousClock.now + .milliseconds(250)
        while routes.withLock({ $0.isEmpty }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        await oldRoute.release()
        await first.value
        await second.value
        #expect(routes.withLock { $0 } == ["old", "new"])
        #expect(reported == ["new"])
    }

    /// The fingerprint is taken over the key's BYTES.
    ///
    /// Hashing the hex TEXT instead would produce a stable, valid-looking value
    /// that no other implementation agrees with, and the disagreement would
    /// surface only as a sender refusing to deliver — with both sides believing
    /// they were right.
    @Test func thefingerprintHashesBytesNotText() throws {
        let keyHex = "a409eac5fdf09eba34c58a64794cfa3307f2160abc548e26e70cf0409ce404cb"
        let expected = HexEncoding.encode(
            Data(SHA256.hash(data: try #require(HexEncoding.decode(keyHex)))).prefix(16))

        #expect(AccountClient.sealKeyFingerprint(keyHex) == expected)

        let overText = HexEncoding.encode(
            Data(SHA256.hash(data: Data(keyHex.utf8))).prefix(16))
        #expect(AccountClient.sealKeyFingerprint(keyHex) != overText, """
            the fingerprint is taken over the hex text rather than the key, so it \
            can never match a sender that hashes the key
            """)
    }

    /// The endpoint validates a 16-byte fingerprint, which is 32 hex characters.
    @Test func thefingerprintIsSixteenBytes() {
        let fingerprint = AccountClient.sealKeyFingerprint(String(repeating: "ab", count: 32))
        #expect(fingerprint.count == 32, """
            the fingerprint is not 16 bytes of hex, so registration is refused \
            before it reaches the record
            """)
    }

    /// The environment follows the build rather than a setting.
    ///
    /// A token is only valid at the gateway that issued it. Registering a
    /// development token as production means every send is refused with
    /// BadDeviceToken, which reads as a dead device rather than a mismatch.
    @Test func theenvironmentIsOneTheGatewayKnows() {
        #expect(["sandbox", "production"].contains(AccountClient.apnsEnvironment), """
            the environment is not one of the gateway's own names, so every \
            registration is refused as bad_environment
            """)
    }
}

/// A refused registration says what it means.
///
/// Registration adjudicates: the account plane compares the fingerprint against
/// the sealing key on this device's enrollment record and refuses when they
/// differ or when the record holds none. That makes the refusal the definitive
/// answer to whether this device can receive notifications at all — and a raw
/// server code answers it in a language nobody acts on.
@MainActor
struct PushRouteFailureTests {

    private struct Refusal: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    /// A key mismatch names the repair, which is enrollment rather than anything
    /// about notifications.
    @Test func akeyMismatchNamesTheRepair() {
        let message = PushAppDelegate.routeFailure(Refusal(text: "key_mismatch"))
        #expect(message.lowercased().contains("re-enroll"), """
            a key mismatch does not tell the reader what repairs it, so the one \
            actionable push failure reads as an opaque code
            """)
    }

    /// A wrong environment is not described as a key problem.
    @Test func abadEnvironmentIsItsOwnCause() {
        let message = PushAppDelegate.routeFailure(Refusal(text: "bad_environment"))
        #expect(message.contains("environment"))
        #expect(!message.lowercased().contains("re-enroll"), """
            an environment mismatch tells the reader to re-enroll, which repairs \
            nothing and costs them a ceremony
            """)
    }

    /// Anything unrecognised keeps the server's own words.
    @Test func anunknownRefusalIsNotRewritten() {
        let message = PushAppDelegate.routeFailure(Refusal(text: "quota_exhausted"))
        #expect(message.contains("quota_exhausted"), """
            an unrecognised refusal is replaced by this app's guess at it, so the \
            one fact that could explain it is discarded
            """)
    }
}

/// The APNs token is published as lowercase hex.
///
/// Fenced here because the account plane cannot currently refuse anything else:
/// its format check exists but is not deployed, so until it is, this is the only
/// thing standing between a wrong encoding and a delivery failure that presents
/// as an environment misconfiguration.
@MainActor
struct PushTokenEncodingTests {

    @Test func thetokenIsLowercaseHex() {
        let bytes = Data([0x08, 0x1c, 0x00, 0x2a, 0xff, 0xAB])
        let hex = PushAppDelegate.hexToken(bytes)

        #expect(hex == "081c002affab", """
            the token is not lowercase hex, so registration publishes an address \
            Apple will reject as a bad device token
            """)
    }

    /// Every byte becomes exactly two characters, including leading zeroes.
    ///
    /// A formatter that dropped a leading zero would shorten the token by a
    /// character and still look like hex — accepted by a length-bounded check and
    /// wrong at Apple.
    @Test func everyByteIsTwoCharacters() {
        let bytes = Data(repeating: 0x00, count: 32)
        #expect(PushAppDelegate.hexToken(bytes).count == 64)
        #expect(PushAppDelegate.hexToken(Data([0x00, 0x01])) == "0001")
    }

    /// It is not base64, which is the encoding a reasonable person might assume.
    @Test func itisNotBase64() {
        let bytes = Data([0x08, 0x1c, 0x00, 0x2a])
        #expect(PushAppDelegate.hexToken(bytes) != bytes.base64EncodedString())
    }
}
