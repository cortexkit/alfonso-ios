import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso

/// What SignedKit says of every recorded card, beside what the app said and says of it.
///
/// Permission cards have no other reader any more. What the app's own one said of each is written down in
/// `Fixtures/signed-permission-readings-v1`, and the library has to say the same. The other kinds of signed cards still have
/// their Swift readers, and there both are compared: whether the person can allow it, and the bytes to sign. **Where the two
/// differ, neither is adjusted here:** the difference is named below with its reason, and any other one fails and is printed
/// by card and field.
struct SignedKitParityTests {
    enum KnownDifference {
        // All of them are cards that the app doesn't let the person allow, although the library does.

        /// An automation's connection that is asked for as a permission. The app only knows a connection as a statement, and
        /// has no words for this row.
        static let connectionAsPermission = [
            "local-desktop/approve/reply/result/elicitation", "local-desktop/decline/answer/reply/result/elicitation",
            "local-desktop/get/reply/result", "paired-desktop/approve/reply/result/elicitation",
            "paired-desktop/decline/answer/reply/result/elicitation",
        ].map { "flow-install-grants-v1/saved-key-and-connection.json#/routes/" + $0 }

        /// The first statement for `sudo` whose vault calls itself "fake-member". The app takes only `fed-computer:` with 32
        /// digits there, and the library asks for that form only where the contract does, in the fleet's statements.
        static let vaultWithoutAnID = ["local-secret-cards-served-v1/sudo-vault-get-pending.json#/result"]

        /// An automation that asks for a key for another port. The app's reader of the vault's statements takes no port there,
        /// so the person can only decline the card. The library reads the port and has it in the place that it shows.
        static let keyForAPort = [
            "local-desktop/approve/answer/reply/result/elicitation", "local-desktop/decline/answer/reply/result/elicitation",
            "local-desktop/get/reply/result", "paired-desktop/approve/answer/reply/result/elicitation",
            "paired-desktop/decline/answer/reply/result/elicitation",
        ].map { "secret-rule-port-v1/install-card.json#/" + $0 }

        static let offersYes = Set(connectionAsPermission + vaultWithoutAnID + keyForAPort)
    }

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

    @Test func everyOtherServedCardSaysTheSame() throws {
        let samples = try SignedSample.served()
        var allowed: [String: Int] = [:]
        var differing: Set<String> = []
        for sample in samples {
            let card = try sample.object()
            guard card["kind"] as? String != "grant" else { continue }
            let phone = SignedPhone(card)
            let app = SignedReading.app(card, phone: phone)
            let library = SignedReading.library(sample.data, phone: phone)
            let differences = SignedReading.differences(app: app, library: library)
            if app.offersYes, differences.isEmpty { allowed[card["kind"] as? String ?? "", default: 0] += 1 }
            if KnownDifference.offersYes.contains(sample.name) {
                differing.insert(sample.name)
                #expect(Array(differences.keys) == ["offers yes"], "\(sample.name): \(Self.lines(differences))")
                #expect(!app.offersYes && library.offersYes, "\(sample.name)")
            } else {
                #expect(differences.isEmpty, "\(sample.name)\n\(Self.lines(differences))")
            }
        }
        #expect(differing == KnownDifference.offersYes, "a known difference isn't there any more")
        // Fewer would mean that samples aren't found, or that both readers have started to refuse them.
        #expect(samples.count >= 281)
        #expect(allowed["flow_install", default: 0] >= 53, "\(allowed)")
        #expect(allowed["config_plan", default: 0] >= 21 && allowed["secret_use", default: 0] >= 33, "\(allowed)")
        #expect(allowed["vault_access", default: 0] >= 8, "\(allowed)")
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

    private static func lines(_ differences: [String: String]) -> String {
        differences.keys.sorted().map { "  \($0): \(differences[$0] ?? "")" }.joined(separator: "\n")
    }
}
