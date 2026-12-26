import CryptoKit
import Foundation
import Testing
@testable import Alfonso
import SubcFed

/// A computer that joins the account with one sign-in and one approval: the
/// account service's routes as recorded in the cortexkit-cloud repository, read
/// through the phone's own calls and drawn as one card.
@MainActor
struct DeviceApprovalPairTests {
    private let service = FakeDeviceApprovalService()
    private var calls: DeviceApprovalCalls { DeviceApprovalCalls(transport: service, bearer: { "device-token" }) }

    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/device-approval-pair-v2")
    /// The recorded approver list's only card: the computer "Vector Mac" with
    /// its Connected Devices keys and its account key.
    private static let accountKey = "8ca63145907a2e6c5fb3dc0791c0189b8252da3e4143704b3b2ca4e526f25dd1"
    private static let clock = DeviceApprovalClock(
        now: Date(timeIntervalSince1970: 1_900_000_060), calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!)

    /// One recorded request and the reply the routes gave it.
    private struct Exchange {
        let method: String
        let path: String
        let body: String?
        let status: Int
        let reply: String
    }

    private static func exchange(_ name: String) throws -> Exchange {
        let data = try Data(contentsOf: folder.appendingPathComponent("pair-flow.json"))
        let flow = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try #require(flow["cases"] as? [[String: Any]])
        let found = try #require(cases.first { $0["name"] as? String == name })
        let request = try #require(found["request"] as? [String: Any])
        let reply = try #require(found["reply"] as? [String: Any])
        return Exchange(method: try #require(request["method"] as? String), path: try #require(request["path"] as? String),
                        body: request["body"] as? String, status: try #require(reply["status"] as? Int),
                        reply: try #require(reply["body"] as? String))
    }

    /// The pair card, read as the phone reads the approver's list.
    private func listedPair(reply: (String) -> String = { $0 }) async throws -> DeviceApprovalEnrollmentView {
        let listing = try Self.exchange("approver: list approvals")
        await service.reply(listing.method, listing.path, .json(reply(listing.reply), status: listing.status))
        let views = try await calls.pendingEnrollments()
        #expect(views.count == 1)
        return try #require(views.first)
    }

    @Test func theCopyMatchesItsTag() throws {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent("pair-flow.json"))
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "c60a517ef131fee711f3a138aedeb9853b4accbb5f32e60dfef5d7ca94c0817d")
    }

    /// One card for the whole computer, in the words the desktop's card uses.
    @Test func thePairReadsAsOneComputerJoining() async throws {
        let view = try await listedPair()
        #expect(view.target.roster == .pair)
        let card = DeviceApprovalEnrollmentCard(view: view, noticeID: nil, isThisPhone: false)
        let shown = DeviceApprovalCardPresentation.make(.enrollment(card), keyStatus: .ready(phoneKeyID: "01ARZ3NDEKTSV4RRFFQ69G5FAW"),
                                                         clock: Self.clock)
        #expect(shown.title == "A computer wants to join your account")
        #expect(shown.deviceName == "\u{201C}Vector Mac\u{201D}")
        #expect(shown.summary == "Approving lets it use your account and connect to your other devices.")
        // The person types the code from the computer's own screen; the card never shows one.
        #expect(shown.code == nil)
        #expect(shown.predecessor == nil)
        #expect(shown.buttons == [.cancel, .approve])
    }

    /// The code the person types covers the account key as well as the
    /// computer's Connected Devices keys. It is the first eight bytes of the
    /// fingerprint the account recorded, read big-endian, mod 10^12.
    @Test func theCodeToTypeCoversTheAccountKeyToo() async throws {
        let view = try await listedPair()
        let recorded = view.target.fingerprint.hex
        let leading = try #require(UInt64(recorded.prefix(16), radix: 16)) % 1_000_000_000_000
        let digits = String(format: "%012llu", leading)
        let expected = [digits.prefix(4), digits.dropFirst(4).prefix(4), digits.suffix(4)].joined(separator: "-")
        let card = DeviceApprovalEnrollmentCard(view: view, noticeID: nil, isThisPhone: false)
        let confirmation = try #require(DeviceApprovalConfirmation.make(.enrollment(card), action: .approve))
        #expect(confirmation.matches(expected))
        // The two Connected Devices keys alone give another code, which doesn't approve the pair.
        let twoKeys = try DeviceApprovalFingerprint(
            roster: .rendezvous, ed25519Hex: view.target.ed25519PublicKey.rawValue,
            x25519Hex: view.target.x25519PublicKey?.rawValue).comparisonCode
        #expect(twoKeys != expected)
        #expect(!confirmation.matches(twoKeys))
    }

    /// Approving asks for a challenge about exactly the pair the card shows:
    /// byte for byte the request the routes were recorded answering. The
    /// recorded challenge was issued to a computer approver, which signs a
    /// different line than a phone, so only the request is compared here.
    @Test func theApprovalChallengeNamesThePairTheCardShows() async throws {
        let view = try await listedPair()
        let recorded = try Self.exchange("approver: approval challenge")
        await service.reply(recorded.method, recorded.path, .json(recorded.reply, status: recorded.status))
        _ = try? await calls.challenge(DeviceApprovalRequests.approvalChallenge(for: view, action: .approve))
        let sent = try #require(await service.requests.last)
        #expect(sent.method == recorded.method && sent.path == recorded.path)
        #expect(sent.body == recorded.body)
    }

    /// A pair whose account key doesn't match its fingerprint is refused, so
    /// the phone never asks for a code that doesn't cover the key it would add.
    @Test func aPairWhoseAccountKeyDoesntMatchItsFingerprintIsRefused() async throws {
        let otherKey = "d54207da194977dcf46adbfec2bc2e75b52d5a8a42184fedfdc00024f0e3e8da"
        await #expect(throws: (any Error).self) {
            _ = try await listedPair { $0.replacingOccurrences(of: Self.accountKey, with: otherKey) }
        }
    }
}
