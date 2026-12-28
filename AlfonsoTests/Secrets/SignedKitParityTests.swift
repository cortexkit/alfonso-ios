import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Recorded permissions check what the bell can list and what SignedKit can sign.
struct SignedKitParityTests {
    /// The table names the samples that it was made of. A changed sample needs a new look at its readings.
    @Test func theTableIsOfTheseSamples() throws {
        for (name, sum) in try PermissionReading.table().samples {
            let data = try Data(contentsOf: SignedSample.fixtures.appendingPathComponent(name))
            #expect(Hex.lowercase(Data(SHA256.hash(data: data))) == sum, "\(name)")
        }
    }

    @Test func everyPermissionCardReadsAsInTheTable() throws {
        let table = try PermissionReading.table()
        let samples = try PermissionReading.samples()
        // A run with MOCK_RENDER_DIR writes the table as it would be now, to compare it with the one that's kept.
        if let folder = try TestRenders.folder("signed-readings") {
            try PermissionReading.write(samples, to: folder.appendingPathComponent("readings.json"))
        }
        #expect(Set(samples.map(\.name)) == Set(table.cards.keys))
        #expect(Set(samples.map { $0.name.prefix(while: { $0 != "#" && $0 != " " }) }) == Set(table.samples.keys.map { $0[...] }))
        #expect(samples.count >= 167)
        var allowed = 0
        for sample in samples {
            let reading = try PermissionReading.library(sample)
            let expected = try #require(table.cards[sample.name], "\(sample.name)")
            // The app offers a yes on exactly the same cards.
            let record = try ElicitationRecord(wire: sample.object(), vault: SignedSample.home(sample.object()))
            #expect((record.permissionCard != nil) == (expected["can_be_allowed"] as? Bool), "\(sample.name)")
            if record.permissionCard != nil { allowed += 1 }
            let (said, wanted) = try (PermissionReading.text(reading), PermissionReading.text(expected))
            #expect(said == wanted, "\(sample.name)\n\(said.difference(from: wanted).count) letters differ\n\(said)")
        }
        #expect(allowed >= 134, "\(allowed)")
    }
    /// The payloads that the owner's tests refuse. Three of them were refused only by an earlier version of the owner's decoder. Today
    /// they're good ones, and then a yes is offered: the drawing beside them is empty here, and nobody compares it with the bytes.
    @Test func everyRefusedPayloadIsRefused() throws {
        var (refused, read) = (0, 0)
        for folder in ["grant-payload-v1", "grant-payload-v2.1", "grant-repository-owners-v1", "grant-secrets-v1"] {
            for vector in try SignedSample.cases("\(folder)/refusals.json") {
                let name = "\(folder)/refusals.json \(vector["case"] ?? "?")"
                let record = try #require(vector["record"] as? SignedSample.Object, "\(name)")
                let data = try SignedSample.permissionCard(record: record, payload: SignedSample.payload(vector), card: SignedSample.Object())
                let card = try SignedCard(data, place: .init(thisComputer: nil, fonsos: .judgedByApp))
                let isRead = name.hasPrefix("grant-secrets-v1/") && (vector["case"] as? String)?.hasPrefix("old-") == true
                    && card.contents.onlyNo.isEmpty
                #expect(card.contents.choices.isEmpty != isRead && card.contents.onlyNo.isEmpty == isRead, "\(name)")
                if isRead { read += 1 } else { refused += 1 }
                let served = try #require(JSONSerialization.jsonObject(with: data) as? SignedSample.Object)
                #expect(try (ElicitationRecord(wire: served).permissionCard != nil) == isRead, "\(name)")
            }
        }
        #expect(refused == 136 && read == 3, "\(refused) refused, \(read) read")
    }

    /// An ECDSA signature is two numbers, `r` and `s`, and it's as good with the curve's order minus `s`. The library always
    /// sends the smaller of these two, whichever the key has made. A computer takes both.
    @Test func aLargeSignatureIsSentInItsSmallerForm() throws {
        let sample = try #require(try SignedSample.served().first { $0.name.hasPrefix("grant-card-v2.3/") })
        let phone = try SignedPhone(sample.object())
        let card = try SignedCard(sample.data, place: .init(thisComputer: nil, fonsos: .judgedByApp))
        let toSign = try card.prepare(.init(choice: "approve", nowMs: phone.now, clock: .computer, key: SignedPhone.fingerprint))
        let (small, large) = try SignedPhone.signatures(over: toSign.bytes)
        #expect(small != large)
        for signature in [small, large] {
            #expect(SecretSignature.isValid(signature, for: toSign.bytes, publicKey: SignedPhone.publicKey))
        }
        #expect(try SignedReading.answer(toSign, signature: large) == SignedReading.answer(toSign, signature: small))
        #expect(try SignedReading.answer(toSign, signature: large).contains(Base64URL.encode(small)))
    }

    /// Swift reads every reply, also of cards that can only be declined, and the no has the card's own choice.
    @Test func everyCardThatCanBeDeclinedSaysSo() throws {
        for sample in try SignedSample.served() {
            let object = try sample.object()
            let card: SignedCard
            do throws(Refusal) { card = try SignedCard(sample.data, place: .init(thisComputer: nil, thisVault: SignedSample.home(object), fonsos: .judgedByApp)) } catch {
                #expect(error == .notHere(why: .plainInstall), "\(sample.name): \(error)")
                continue
            }
            let decline = try #require(JSONSerialization.jsonObject(with: Data(card.decline().utf8)) as? SignedSample.Object)
            #expect(decline["elicitationId"] as? String == object["elicitationId"] as? String, "\(sample.name)")
            let options = object["options"] as? [SignedSample.Object] ?? []
            let no = options.first { $0["effect"] as? String == "decline" }?["id"] as? String
            #expect(decline["choiceId"] as? String == no, "\(sample.name)")
        }
    }

    @Test func refusalsKeepTheirReasons() throws {
        func refusal(_ body: () throws -> Void) -> Refusal? {
            do { try body(); return nil } catch { return error as? Refusal }
        }
        let place = SignedCard.Place(thisComputer: nil, fonsos: .judgedByApp)
        #expect(refusal { _ = try SignedCard(Data("{".utf8), place: place) } == .notJSON)
        #expect(refusal { _ = try SignedCard(Data("{}".utf8), place: place) } == .notHere(why: .unreadable))
        let sample = try #require(try SignedSample.served().first { $0.name.hasPrefix("grant-card-v2.3/") })
        let card = try SignedCard(sample.data, place: place)
        let now = try SignedPhone(sample.object()).now
        func yes(_ choice: String, at nowMs: Int64, key: String = SignedPhone.fingerprint) -> SignedCard.Yes {
            .init(choice: choice, nowMs: nowMs, clock: .phone, key: key)
        }
        #expect(refusal { _ = try card.prepare(yes("session", at: now)) } == .notOffered(nothingOn: nil))
        #expect(refusal { _ = try card.prepare(yes("approve", at: 0)) } == .time(state: .checkClock))
        #expect(refusal { _ = try card.prepare(yes("approve", at: now, key: "ab")) } == .badRequest(part: "key"))
        let toSign = try card.prepare(yes("approve", at: now))
        #expect(refusal {
            _ = try toSign.answer(signature: Data([1]), publicKey: SignedPhone.publicKey, clientFeatures: [])
        } == .wrongSignature)
        let other = P256.Signing.PrivateKey()
        let signature = try other.signature(for: toSign.bytes).derRepresentation
        #expect(refusal {
            _ = try toSign.answer(signature: signature, publicKey: other.publicKey.x963Representation, clientFeatures: [])
        } == .otherKey)
    }
}
