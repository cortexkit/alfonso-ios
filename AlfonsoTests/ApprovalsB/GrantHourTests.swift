import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// "For an hour" on the card of a saved key, as a permission that begins with the person's yes. Its times stand in the signed bytes, so
/// this phone finishes it, by the clock of the computer that checks it. Played with Approvals' recordings.
@MainActor
struct GrantHourTests {
    private typealias Rules = ApprovalMachine
    private typealias Phone = ApprovalPageTestsHelpers.Phone

    private static func file(_ name: String) throws -> [String: Any] {
        let url = TestFolders.fixtures.appendingPathComponent("grant-hour-v1-pretag/\(name).json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func object(_ root: Any?, _ path: String...) throws -> [String: Any] {
        try path.reduce(try #require(root as? [String: Any])) { try #require($0[$1] as? [String: Any], "no \($1)") }
    }

    private static func data(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }

    /// Picks the hour and signs it. Returns the answer that goes out, with its number and the signed bytes.
    private func allowAnHour(on phone: Phone, with key: P256.Signing.PrivateKey) throws -> (number: UInt64, sent: [String: Any], signed: Data) {
        let before = phone.asked.count
        phone.advance(1_000)
        let lengths = try #require(phone.page?.signed?.lengths), hour = try #require(lengths.first { $0.lasts == .hourFromNow })
        phone.tell(.length(version: try #require(phone.page?.version), length: hour.id))
        func signature() -> (UInt64, Data)? {
            phone.asked.dropFirst(before).compactMap { if case let .sign(id, _, bytes) = $0 { (id, bytes) } else { nil } }.last
        }
        for _ in 1...2 where signature() == nil {
            phone.advance(1_000)
            let page = try #require(phone.page), yes = try #require(page.signed?.yes)
            #expect(yes.choice.id == hour.id)
            phone.tell(.allow(version: page.version, length: yes.choice.id, things: yes.things))
        }
        let (id, bytes) = try #require(signature(), "nobody asked for a signature")
        phone.tell(.signed(id: id, end: .signature(bytes: try key.signature(for: bytes).derRepresentation), at: phone.now.steady))
        let answers = phone.asked.dropFirst(before).compactMap { if case let .answer(number, call, _, _, _) = $0 { (number, call) } else { nil } }
        let (number, call) = try #require(answers.last, "nothing was sent")
        return (number, try #require(try JSONSerialization.jsonObject(with: Data(call.params.utf8)) as? [String: Any]), bytes)
    }

    @Test(arguments: ["key-card", "login-card-in-its-last-hour"])
    func theHourBeginsWithTheYesAndGoesOutAsRecorded(_ name: String) throws {
        let route = try Self.object(try Self.file(name), "paired-phone"), recorded = try Self.object(route, "answer", "params")
        let answered = try #require((recorded["issuedAtMs"] as? NSNumber)?.int64Value), key = P256.Signing.PrivateKey()
        let card = try Self.data(try Self.object(route, "get", "reply", "result"))
        func open(at time: Int64) throws -> Phone {
            try ApprovalSignedPageTestsHelpers.open(card, at: time, servedAt: time, signingKey: key)
        }
        let phone = try open(at: answered - 10_000)
        let lasts = try #require(phone.page?.signed?.lengths.map(\.lasts))
        #expect(lasts.first == .once && lasts.contains(.hourFromNow))
        let (_, sent, signed) = try allowAnHour(on: phone, with: key)
        #expect(Set(sent.keys) == Set(recorded.keys) && sent["choiceId"] as? String == recorded["choiceId"] as? String)
        let begins = try #require((sent["issuedAtMs"] as? NSNumber)?.int64Value)
        #expect(abs(begins - answered) < 10_000)
        // The signed bytes have the digest of the finished permission, so the same yes at another moment signs something else.
        let (_, later, signedLater) = try allowAnHour(on: open(at: answered - 5_000), with: key)
        #expect(later["issuedAtMs"] as? NSNumber != sent["issuedAtMs"] as? NSNumber && signedLater != signed)
        let (_, _, signedAgain) = try allowAnHour(on: open(at: answered - 10_000), with: key)
        #expect(signedAgain == signed)
    }

    /// The computer refuses an hour that begins at a time which can't be right, and the card stays. Its reply has the right time, and with that
    /// one the next yes counts.
    @Test(arguments: ["signed_ahead", "signed_before_card", "hour_over"])
    func aRefusedTimeLeavesTheCardOpenAndTheNextYesHasTheComputersTime(_ code: String) throws {
        let step = try Self.object(try Self.file("time-refusals"), code), refused = try Self.object(step, "refused")
        let reply = try Self.object(refused, "reply", "result"), key = P256.Signing.PrivateKey()
        let computer = try #require((try Self.object(reply, "elicitation")["servedAtMs"] as? NSNumber)?.int64Value)
        let wrong = try #require((try Self.object(refused, "params")["issuedAtMs"] as? NSNumber)?.int64Value)
        let card = try Self.data(try Self.object(reply, "elicitation"))
        // This phone believes that the computer has the time of the recorded yes.
        let phone = try ApprovalSignedPageTestsHelpers.open(card, at: wrong - 10_000, servedAt: wrong - 10_000, signingKey: key)
        let (number, _, _) = try allowAnHour(on: phone, with: key)
        phone.tell(.answered(number: number, end: .answered(body: try Self.data(reply), age: phone.age)))
        guard case .open? = phone.page?.state else { Issue.record("the card is gone: \(String(describing: phone.page?.state))"); return }

        // What `ApprovalKeys` says once the reply has set the computer's clock.
        let about = try #require(phone.signsFor), pairing = String(repeating: "1", count: 32)
        let signer = Rules.Signer(key: key.publicKey.x963Representation, pairing: pairing,
                                  session: .init(computer: String(repeating: "a", count: 64), pairing: pairing, pairingID: "pairing-1"))
        phone.tell(.signing(.init(about: about, here: .ready(signer: signer), clock: computer - phone.now.steady, second: .not)))
        let (_, again, _) = try allowAnHour(on: phone, with: key)
        let begins = try #require((again["issuedAtMs"] as? NSNumber)?.int64Value)
        #expect(begins >= computer && begins < computer + 60_000, "\(begins) against \(computer)")
    }
}
