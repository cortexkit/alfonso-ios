import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum PresenceReviewFixture {
    typealias Object = [String: Any]

    static func object(_ path: String...) throws -> Object {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/presence-review-vectors-v1.0/cases.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        try #require(object["version"] as? String == "presence-review-vectors-v1.0")
        for key in path { object = try #require(object[key] as? Object) }
        return object
    }

    static func bytes(_ object: Object) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    static var receipt: OperatorPresenceMoment {
        .init(monotonic: .now, wall: Date(timeIntervalSince1970: 1_796_687_700))
    }

    static func review(_ notice: Object, receivedAt: OperatorPresenceMoment) throws -> OperatorPresenceReviewRequest {
        let decoded = try OperatorPresenceNotice.decode(bytes(notice), receivedAt: receivedAt)
        let review: OperatorPresenceReviewRequest? = if case .review(let request) = decoded { request } else { nil }
        return try #require(review)
    }

    static func answer(_ scenario: Object) throws -> [String: String] {
        let answer = try #require(scenario["answer"] as? Object)
        let request = try #require(answer["request"] as? Object)
        #expect(request["method"] as? String == FedOperation.presenceAnswer.rawValue)
        return try #require(request["params"] as? [String: String])
    }

    static func signature(_ params: [String: String]) throws -> Data {
        try #require(params["signature"].flatMap { Data(base64Encoded: $0) })
    }

    static func isUnavailable(_ notice: OperatorPresenceNotice, id: String?,
                              reason: OperatorPresenceReviewReadFailure) -> Bool {
        guard case let .reviewUnavailable(actualID, actualReason, _) = notice else { return false }
        return actualID == id && actualReason == reason
    }

    static func publicKey() throws -> Data {
        let fixture = try object()
        return try #require((fixture["phone_public_key_sec1_hex"] as? String).flatMap { Hex.data($0, length: 130) })
    }
}

@Suite struct PresenceReviewVectorTests {
    private typealias Fixture = PresenceReviewFixture

    @Test func bothDevicesSeeTheSameReviewAndReplayDoesNotExtendIt() throws {
        let sent = try Fixture.object("any_approve")
        let receipt = Fixture.receipt
        let request = try Fixture.review(Fixture.object("any_approve", "notice"), receivedAt: receipt)
        let other = try Fixture.review(Fixture.object("any_approve", "other_device", "notice"), receivedAt: receipt)
        let replayReceipt = OperatorPresenceMoment(monotonic: receipt.monotonic + .milliseconds(12_345),
                                                          wall: receipt.wall.addingTimeInterval(12.345))
        let replay = try Fixture.review(Fixture.object("any_approve", "replayed"), receivedAt: replayReceipt)

        #expect(request.id == other.id && request.id == replay.id)
        #expect(request.digest == other.digest && request.digest == replay.digest)
        #expect(request.review == other.review && request.review == replay.review)
        #expect(request.summary == "Enable example settings")
        #expect(request.review.title == request.summary)
        #expect(request.review.sections[0].heading == "Example settings")
        #expect(request.review.sections[0].entries == [.init(label: "Sample setting", detail: "Example only")])
        #expect(request.askedBy == "Example Module")
        #expect(request.openedBy == "Example App")
        #expect(request.computerName == "Example Computer")
        #expect(request.checkCode == "D40-B2D")
        #expect(request.facts != other.facts && request.facts == replay.facts)
        #expect(request.remainingMs == 290_000 && other.remainingMs == 290_000 && replay.remainingMs == 277_655)
        #expect(request.deadline.countdown == receipt.monotonic + .seconds(290))
        #expect(try #require(replay.deadline.countdown) <= receipt.monotonic + .seconds(290))

        let params = try Fixture.answer(sent)
        let statement = try #require(request.statement(for: .approve, at: receipt))
        #expect(statement == replay.statement(for: .approve, at: replayReceipt))
        #expect(statement != other.statement(for: .approve, at: receipt))
        #expect(statement == Data(try #require(params["statement"]).utf8))
        #expect(try SecretSignature.isValid(Fixture.signature(params), for: statement, publicKey: Fixture.publicKey()))
        let localEnd = try Fixture.bytes(Fixture.object("any_approve", "ended"))
        let otherEnd = try Fixture.bytes(Fixture.object("any_approve", "other_device", "ended"))
        #expect(try OperatorPresenceNotice.decode(localEnd) == .ended(id: request.id, reason: "answered"))
        #expect(try OperatorPresenceNotice.decode(otherEnd) == .ended(id: other.id, reason: "withdrawn"))
    }

    @Test func everyScopeAndSignedDecisionHasTheRecordedBytes() throws {
        let root = try Fixture.object()
        let others = try #require(root["signed_decisions"] as? [Fixture.Object])
        let cases = [try Fixture.object("any_approve")] + others
        let combinations: [(OperatorPresenceReviewRequest.Scope, OperatorPresenceReviewRequest.Decision)] = [
            (.any, .approve), (.any, .decline), (.device, .approve), (.device, .decline),
        ]
        try #require(cases.count == combinations.count)
        let receipt = Fixture.receipt
        for (vector, (scope, decision)) in zip(cases, combinations) {
            let request = try Fixture.review(#require(vector["notice"] as? Fixture.Object), receivedAt: receipt)
            let params = try Fixture.answer(vector)
            let statement = try #require(request.statement(for: decision, at: receipt))
            #expect(request.scope == scope)
            #expect(request.id == params["request_id"])
            #expect(statement == Data(try #require(params["statement"]).utf8))
            #expect(try SecretSignature.isValid(Fixture.signature(params), for: statement, publicKey: Fixture.publicKey()))
        }
    }

    @Test func unsignedDeclineHasNoStatementOrSignature() throws {
        let receipt = Fixture.receipt
        let review = try Fixture.review(Fixture.object("unsigned_decline", "notice"), receivedAt: receipt)
        #expect(try review.unsignedDeclineParameters(matching: review.facts, at: receipt)
                == Fixture.answer(Fixture.object("unsigned_decline")))
        #expect(review.unsignedDeclineParameters(matching: nil, at: receipt) == nil)
    }

    @Test func recordedBadReviewBytesCannotBecomeAnAnswerableNotice() throws {
        let root = try Fixture.object()
        let refusals = try #require(root["request_refusals"] as? [Fixture.Object])
        let valid = try Fixture.object("any_approve", "notice")
        let receipt = Fixture.receipt
        var seen: Set<String> = []
        for refusal in refusals {
            let name = try #require(refusal["case"] as? String)
            let upstream = try #require(refusal["request"] as? Fixture.Object)
            let reply = try #require(refusal["daemon_reply"] as? [String: String])
            #expect(reply["reason"] == "bad_request")
            #expect((refusal["watch_notices"] as? [Fixture.Object])?.isEmpty == true)
            // These are daemon requests that Connected Devices refused before delivery.
            // Overlay the recorded request fields on a valid phone notice to replay the same mismatch.
            var notice = valid.merging(upstream) { _, recorded in recorded }
            let id = try #require(notice["request_id"] as? String)
            let failure: OperatorPresenceReviewReadFailure
            switch name {
            case "digest_mismatch": failure = .digestMismatch
            case "header_mismatch": failure = .headerMismatch
            default: Issue.record("Unhandled review refusal case: \(name)"); continue
            }
            seen.insert(name)
            #expect(try Fixture.isUnavailable(OperatorPresenceNotice.decode(Fixture.bytes(notice), receivedAt: receipt),
                                              id: id, reason: failure))
            notice["summary_sha256"] = "sha256:" + String(repeating: "0", count: 64)
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(OperatorPresenceRequest.self, from: Fixture.bytes(notice))
            }
        }
        #expect(seen == ["digest_mismatch", "header_mismatch"])
    }

    @Test func purposesCannotBeSwappedEvenWithAValidSignature() throws {
        let receipt = Fixture.receipt
        let modern = try Fixture.object("any_approve", "notice")
        let review = try Fixture.review(modern, receivedAt: receipt)
        let wrongLegacy = try Fixture.object("any_device_statement_on_review")
        let wrongReview = try Fixture.object("review_statement_on_any_device")
        let legacy = try Fixture.object("review_statement_on_any_device", "notice")
        let decoded = try OperatorPresenceNotice.decode(Fixture.bytes(legacy), receivedAt: receipt)
        guard case .request(let request) = decoded else { Issue.record("Expected legacy request"); return }
        #expect(request.summaryMatchesHash)

        let reviewStatement = try #require(review.statement(for: .approve, at: receipt))
        let legacyStatement = try #require(request.statement)
        let purposeKey = "v"
        let reviewMembers = try #require(JSONSerialization.jsonObject(with: reviewStatement) as? [String: String])
        let legacyMembers = try #require(JSONSerialization.jsonObject(with: legacyStatement) as? [String: String])
        #expect(reviewMembers[purposeKey] == "cortexkit-operator-presence-review-v1")
        #expect(legacyMembers[purposeKey] == "cortexkit-operator-presence-any-v1")
        #expect(legacyMembers["review_digest"] == nil && reviewMembers["summary_sha256"] == nil)

        for (vector, valid, id) in [(wrongLegacy, reviewStatement, review.id), (wrongReview, legacyStatement, request.id)] {
            let transaction = (vector["answer"] as? Fixture.Object) ?? vector
            let reply = try #require(transaction["reply"] as? Fixture.Object)
            #expect(try refusal(reply) == .badStatement)
            let params = try Fixture.answer(["answer": transaction])
            #expect(params["request_id"] == id)
            let wrongStatement = Data(try #require(params["statement"]).utf8)
            let signature = try Fixture.signature(params)
            let key = try Fixture.publicKey()
            #expect(wrongStatement != valid)
            #expect(SecretSignature.isValid(signature, for: wrongStatement, publicKey: key))
            #expect(!SecretSignature.isValid(signature, for: valid, publicKey: key))
        }
    }

    @Test func onlyTheCountdownClosesAReviewAndALateSignatureCannotApprove() throws {
        let receipt = Fixture.receipt
        let vector = try Fixture.object("expired")
        let request = try Fixture.review(Fixture.object("expired", "notice"), receivedAt: receipt)
        let params = try Fixture.answer(vector)
        let statement = try #require(request.statement(for: .approve, at: receipt))
        #expect(statement == Data(try #require(params["statement"]).utf8))
        #expect(try SecretSignature.isValid(Fixture.signature(params), for: statement, publicKey: Fixture.publicKey()))
        let answeredAtMs = try #require(vector["answered_at_ms"] as? UInt64)
        let wallTooLate = OperatorPresenceMoment(monotonic: receipt.monotonic,
                                                        wall: Date(timeIntervalSince1970: Double(answeredAtMs) / 1_000))
        let monotonicTooLate = OperatorPresenceMoment(monotonic: receipt.monotonic + .milliseconds(277_655),
                                                             wall: receipt.wall)
        #expect(request.deadline.countdown == monotonicTooLate.monotonic)
        // The computer counted 277,655 ms from its own clock. This phone's date
        // is past the end, but that alone doesn't mean the time is up.
        #expect(request.statement(for: .approve, at: wallTooLate) == statement)
        #expect(request.statement(for: .approve, at: monotonicTooLate) == nil)
        #expect(request.unsignedDeclineParameters(matching: request.facts, at: monotonicTooLate) == nil)
        #expect(try refusal(Fixture.object("expired", "answer", "reply")) == .expired)
        #expect(try OperatorPresenceNotice.decode(Fixture.bytes(Fixture.object("expired", "ended")))
                == .ended(id: request.id, reason: "expired"))
        for minutes in [-20.0, 20] {
            let wrongDate = OperatorPresenceMoment(monotonic: receipt.monotonic, wall: receipt.wall.addingTimeInterval(minutes * 60))
            let counted = try Fixture.review(Fixture.object("expired", "notice"), receivedAt: wrongDate)
            #expect(counted.deadline == request.deadline)
        }
    }

    @Test func unsupportedDeviceGetsNoNoticeAndOptInRequiresAdvertisement() throws {
        let vector = try Fixture.object("cap_too_small")
        let reply = try Fixture.object("cap_too_small", "daemon_reply")
        let cap = try #require(vector["peer_max_body_bytes"] as? Int)
        #expect(try Fixture.bytes(Fixture.object("cap_too_small", "request")).count > cap)
        #expect(reply["outcome"] as? String == "unavailable")
        #expect(reply["reason"] as? String == "review_unsupported")
        #expect((vector["watch_notices"] as? [Fixture.Object])?.isEmpty == true)
        #expect(throws: DecodingError.self) { try OperatorPresenceNotice.decode(Fixture.bytes(reply)) }
        // Only the hello feature counts; the manifest capability name a device
        // can't see must not turn reviews on.
        #expect(OperatorPresenceSubscription.parameters(peerAdvertisedFeatures: ["presence-request-review/v1"])
                == ["any_device": true])
        #expect(OperatorPresenceSubscription.parameters(peerAdvertisedFeatures: ["presence-review-v2"])
                == ["any_device": true])
        #expect(OperatorPresenceSubscription.parameters(peerAdvertisedFeatures: ["presence-review-v1"])
                == ["any_device": true, "reviews": true])
    }

    @Test func noticeFieldsMustMatchTheCanonicalHeaderByteForByte() throws {
        let notice = try Fixture.object("any_approve", "notice")
        let receipt = Fixture.receipt
        for (key, wrong) in ["request_id": "000000000000000000000000000000fe", "expires_at_ms": 1_796_687_990_001,
                             "summary": "Other summary", "opened_by": "Other app", "computer_name": "Other computer",
                             "asked_by": "Other module"] as Fixture.Object {
            var changed = notice
            changed[key] = wrong
            let id = try #require(changed["request_id"] as? String)
            #expect(try Fixture.isUnavailable(OperatorPresenceNotice.decode(Fixture.bytes(changed), receivedAt: receipt),
                                              id: id, reason: .headerMismatch))
        }
        // These display the same but do not describe the same UTF-8 bytes.
        let (header, frame) = try madeReview(title: "Cafe\u{301}")
        let composed = frame.merging(["summary": "Caf\u{e9}"]) { _, new in new }
        #expect(try Fixture.isUnavailable(decode(composed, carrying: header), id: frame["request_id"] as? String,
                                          reason: .headerMismatch))
    }

    @Test func strictShapeAndDisplayRulesApplyAtEveryDocumentLevel() throws {
        let (header, frame) = try madeReview()
        let id = try #require(frame["request_id"] as? String)
        // Keep the 4,100-entry case under the byte cap so it reaches the count check.
        let plainEntry = ["label": "x"]
        func section(_ entries: [Fixture.Object]) -> Fixture.Object { ["heading": "Settings", "entries": entries] }
        let malformed: [Fixture.Object] = [
            ["format": "operator-review/v2"],
            ["unknown": true],
            ["sections": [Fixture.Object]()],
            ["sections": Array(repeating: section([]), count: 65)],
            ["sections": [section([]).merging(["unknown": true]) { _, new in new }]],
            ["sections": [section([["label": "Item", "unknown": true]])]],
            ["sections": [section([["label": "Item", "detail": NSNull()]])]],
            ["sections": [section([["label": "Item", "detail": ""]])]],
            ["sections": [section(Array(repeating: plainEntry, count: 1_001))]],
            ["sections": Array(repeating: section(Array(repeating: plainEntry, count: 820)), count: 5)],
            ["title": String(repeating: "e\u{301}", count: 101)],
            ["sections": [section([["label": String(repeating: "🙂", count: 257)]])]],
        ]
        let document = try #require(header["review"] as? Fixture.Object)
        for (index, fields) in malformed.enumerated() {
            let changed = header.merging(["review": document.merging(fields) { _, value in value }]) { _, value in value }
            let bytes = try #require(SecretCanonicalJSON.encode(changed))
            try #require(bytes.count <= 65_536)
            #expect(try Fixture.isUnavailable(decode(frame, carrying: bytes), id: id, reason: .invalidDocument),
                    "Invalid review shape at index \(index)")
        }
        for unsafe in [" hi", "hi\u{a0}", "a\u{202e}b", "a\u{2028}b", "a\u{2029}b", "a\nb", "a\u{7f}b"] {
            let (changed, notice) = try madeReview(title: unsafe)
            #expect(try Fixture.isUnavailable(decode(notice, carrying: changed), id: id, reason: .invalidDocument))
        }
        let maximumTitle = String(repeating: "e\u{301}", count: 100)
        let (validHeader, validFrame) = try madeReview(title: maximumTitle)
        guard case .review(let valid) = try decode(validFrame, carrying: validHeader) else {
            Issue.record("Expected 200 Unicode scalars and an empty entries list to be accepted"); return
        }
        #expect(valid.review.sections[0].entries.isEmpty)
    }

    @Test func rejectsAlternativeEncodingsAndNonCanonicalDocuments() throws {
        let notice = try Fixture.object("any_approve", "notice")
        let id = try #require(notice["request_id"] as? String)
        let encoded = try #require(notice["review"] as? String)
        let digest = try #require(notice["review_digest"] as? String)
        for different in [["review": encoded + "="], ["review": "+" + encoded],
                          ["review_digest": digest.uppercased()], ["review_digest": "sha256:" + digest]] {
            let changed = notice.merging(different) { _, value in value }
            #expect(try Fixture.isUnavailable(OperatorPresenceNotice.decode(Fixture.bytes(changed)), id: id, reason: .invalidEncoding))
        }
        let (header, frame) = try madeReview()
        let canonical = try #require(SecretCanonicalJSON.encode(header))
        let duplicate = Data(#"{"format":"operator-review-canonical/v1","#.utf8) + canonical.dropFirst()
        for bytes in [Data([32]) + canonical, duplicate] {
            #expect(try Fixture.isUnavailable(decode(frame, carrying: bytes), id: id, reason: .invalidDocument))
        }
        #expect(try Fixture.isUnavailable(decode(frame, carrying: Data(repeating: 32, count: 65_537)),
                                          id: id, reason: .invalidEncoding))
        let malformedReview = notice.merging(["review": NSNull()]) { _, new in new }
        #expect(try Fixture.isUnavailable(OperatorPresenceNotice.decode(Fixture.bytes(malformedReview)),
                                          id: id, reason: .invalidNotice))
    }

    private func madeReview(title: String = "Settings") throws -> (Fixture.Object, Fixture.Object) {
        var notice = try Fixture.object("any_approve", "notice")
        notice["summary"] = title
        var header = notice.filter { ["request_id", "expires_at_ms", "summary", "computer_name", "opened_by", "asked_by"].contains($0.key) }
        header["format"] = "operator-review-canonical/v1"
        let emptySection: Fixture.Object = ["heading": "Settings", "entries": [Fixture.Object]()]
        header["review"] = ["format": "operator-review/v1", "title": title, "sections": [emptySection]] as Fixture.Object
        return (header, notice)
    }

    private func decode(_ notice: Fixture.Object, carrying header: Fixture.Object) throws -> OperatorPresenceNotice {
        try decode(notice, carrying: #require(SecretCanonicalJSON.encode(header)))
    }

    private func decode(_ notice: Fixture.Object, carrying bytes: Data) throws -> OperatorPresenceNotice {
        var frame = notice
        frame["review"] = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        frame["review_digest"] = Hex.lowercase(Data(SHA256.hash(data: bytes)))
        return try OperatorPresenceNotice.decode(Fixture.bytes(frame))
    }

    private func refusal(_ reply: Fixture.Object) throws -> OperatorPresenceRefusal? {
        let code = try #require(reply["code"] as? String)
        let message = try #require(reply["message"] as? String)
        return OperatorPresenceRefusal(error: FedFailure.moduleError(code: code, message: message))
    }
}

enum DaemonReviewFixture {
    typealias Object = PresenceReviewFixture.Object

    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/operator-review-v1-v1.0")

    struct ServiceSamples: Decodable {
        struct Review: Decodable {
            let number: Int
            let request_id: String
            let summary: String
            let review_digest: String
            let review: String
        }

        struct ReservedName: Decodable {
            struct Name: Decodable { let display_name: String }
            let number: Int
            let manifest: Name
            let catalog: Name
            let summary: String
        }

        let computer_name: String
        let expires_at_ms: UInt64
        let opened_by: String
        let service_reviews: [Review]
        let reserved_module_names: [ReservedName]

        static func load() throws -> Self {
            let bytes = try Data(contentsOf: directory.appendingPathComponent("service-samples.json"))
            return try JSONDecoder().decode(Self.self, from: bytes)
        }
    }

    struct Sample {
        let name: String
        let steps: [Object]

        func canonicalization() -> Object? { steps.first { $0["kind"] as? String == "canonicalize" } }

        func body(peer: String, type: String, direction: String) throws -> Object {
            let step = try #require(steps.first {
                $0["kind"] as? String == "frame" && $0["peer"] as? String == peer
                    && $0["type"] as? String == type && $0["direction"] as? String == direction
            })
            return try #require(step["body"] as? Object)
        }

        func canonicalDocument(fallbackFields: Object? = nil) throws -> Object {
            var fields = try #require(canonicalization()?["fields"] as? Object ?? fallbackFields)
            let request = try body(peer: "module", type: "REQUEST", direction: "to_daemon")
            fields["format"] = "operator-review-canonical/v1"
            fields["summary"] = request["summary"]
            fields["review"] = request["review"]
            return fields
        }
    }

    static func cases(_ name: String) throws -> [Sample] {
        let bytes = try Data(contentsOf: directory.appendingPathComponent("samples.json"))
        let root = try #require(JSONSerialization.jsonObject(with: bytes) as? Object)
        let samples = try #require(root["samples"] as? [Object])
        let sample = try #require(samples.first { $0["name"] as? String == name })
        return try #require(sample["cases"] as? [Object]).map { item in
            try .init(name: #require(item["name"] as? String), steps: #require(item["steps"] as? [Object]))
        }
    }
}

extension PresenceReviewVectorTests {
    @Test func daemonFixturePinsCoverEvenTheDesktopOnlyCases() throws {
        let directory = DaemonReviewFixture.directory
        let sums = try Data(contentsOf: directory.appendingPathComponent("SHA256SUMS"))
        #expect(Hex.lowercase(Data(SHA256.hash(data: sums))) == "a7fa564002597105307db0ed60322bf4486c5278cc7f665920b63363d88fefa6")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        try #require(lines.count == 3)
        for (line, file) in zip(lines, ["README.md", "samples.json", "service-samples.json"]) {
            let bytes = try Data(contentsOf: directory.appendingPathComponent(file))
            let digest = Hex.lowercase(Data(SHA256.hash(data: bytes)))
            #expect(line == "\(digest)  \(file)")
        }
    }

    @Test func acceptsTheDaemonsCanonicalUTF8AndExactSizeLimit() throws {
        let small = try #require(DaemonReviewFixture.cases("small-canonical-review").first)
        let review = try readDaemonReview(small)
        #expect(review.summary == "Apply sample changes — café")
        #expect(review.checkCode == "AD8-0DF")
        #expect(review.review.sections[0].entries == [.init(label: "Read \"Example\"", detail: "Büro / Cal")])
        #expect(review.review.sections[1].entries.isEmpty)

        let boundary = try DaemonReviewFixture.cases("canonical-size-boundary")
        let atLimit = try #require(boundary.first { $0.name == "at-limit" })
        let boundaryReview = try readDaemonReview(atLimit)
        #expect(boundaryReview.checkCode == "40F-7CE")
        let entries = boundaryReview.review.sections.flatMap(\.entries)
        try #require(!entries.isEmpty)
        #expect(entries.allSatisfy { $0.detail == nil })
        #expect(atLimit.canonicalization()?["canonical_bytes"] as? Int == 65_536)
        let over = try #require(boundary.first { $0.name == "one-byte-over" })
        let canonical = try over.canonicalDocument()
        let bytes = try #require(SecretCanonicalJSON.encode(canonical))
        #expect(bytes.count == 65_537 && bytes.count == over.canonicalization()?["canonical_bytes"] as? Int)
        let frame = try phoneFrame(for: canonical)
        #expect(try Fixture.isUnavailable(decode(frame, carrying: bytes), id: frame["request_id"] as? String,
                                          reason: .invalidEncoding))
        try expectDaemonRefusal(over, reason: "too_large", path: "review")
    }

    @Test func sameDaemonSummaryDoesNotMeanTheSameReview() throws {
        let cases = try DaemonReviewFixture.cases("same-summary-different-reviews")
        try #require(cases.count == 2)
        let calendar = try readDaemonReview(cases[0])
        let notes = try readDaemonReview(cases[1])
        #expect(calendar.summary == notes.summary)
        #expect(calendar.review != notes.review)
        #expect(calendar.digest != notes.digest)
        #expect(calendar.checkCode == "5DF-3B7" && notes.checkCode == "B01-B1B")
    }

    @Test func phoneRejectsEveryDaemonValidationRefusalWithoutUsingDaemonText() throws {
        let expectations: [String: (reason: String, path: String, phone: OperatorPresenceReviewReadFailure)] = [
            "null-review": ("type_invalid", "review", .invalidDocument),
            "wrong-review-type": ("type_invalid", "review", .invalidDocument),
            "null-detail": ("type_invalid", "review.sections[0].entries[0].detail", .invalidDocument),
            "unknown-entry-member": ("unknown_member", "review.sections[0].entries[0]", .invalidDocument),
            "wrong-format": ("format", "review.format", .invalidDocument),
            "summary-mismatch": ("summary_mismatch", "review.title", .headerMismatch),
            "no-sections": ("no_sections", "review.sections", .invalidDocument),
            "too-many-sections": ("too_many_sections", "review.sections", .invalidDocument),
            "too-many-entries": ("too_many_entries", "review.sections[0].entries", .invalidDocument),
            "empty-detail": ("text_invalid", "review.sections[0].entries[0].detail", .invalidDocument),
            "unsafe-text": ("text_invalid", "review.sections[0].entries[0].label", .invalidDocument),
            "text-too-long": ("text_too_long", "review.sections[0].entries[0].detail", .invalidDocument),
            "too-large": ("too_large", "review", .invalidEncoding),
        ]
        let small = try #require(DaemonReviewFixture.cases("small-canonical-review").first)
        let fields = try #require(small.canonicalization()?["fields"] as? Fixture.Object)
        let rejected = try DaemonReviewFixture.cases("private-validation-refusals")
        #expect(rejected.count == expectations.count && Set(rejected.map(\.name)) == Set(expectations.keys))
        for sample in rejected {
            let expected = try #require(expectations[sample.name])
            try expectDaemonRefusal(sample, reason: expected.reason, path: expected.path)
            // The daemon never emits these invalid reviews. Give the phone a
            // correctly digested envelope so its parser has to reject the shape itself.
            let canonical = try sample.canonicalDocument(fallbackFields: fields)
            let frame = try phoneFrame(for: canonical)
            #expect(try Fixture.isUnavailable(decode(frame, carrying: canonical), id: frame["request_id"] as? String,
                                              reason: expected.phone),
                    "Invalid review shape: \(sample.name)")
        }
    }

    @Test func pairedDeviceConfirmationBindsTheDaemonRequestAndReview() throws {
        let sample = try #require(DaemonReviewFixture.cases("paired-device-approval").first)
        let canonical = try sample.canonicalDocument()
        let review = try readDaemonReview(sample)
        let relay = try sample.body(peer: "connected_devices", type: "REQUEST", direction: "from_daemon")
        let response = try sample.body(peer: "connected_devices", type: "RESPONSE", direction: "to_daemon")
        let confirmation = try sample.body(peer: "module", type: "RESPONSE", direction: "from_daemon")
        let device = try #require(response["device"] as? String)
        #expect(relay["op"] as? String == "presence.request" && relay["any_device"] as? Bool == true)
        #expect(relay["review"] as? String == sample.canonicalization()?["canonical"] as? String)
        #expect(relay["review_digest"] as? String == review.digest)
        // The daemon relay must preserve the fields it shares with the frozen header.
        for name in ["request_id", "expires_at_ms", "summary", "opened_by", "asked_by", "computer_name"] {
            let value = try #require(relay[name])
            let bound = try #require(canonical[name])
            #expect(try Fixture.bytes([name: value]) == Fixture.bytes([name: bound]))
        }
        #expect(response as? [String: String] == ["op": "presence.review_answer", "outcome": "verified",
                                                "request_id": review.id, "review_digest": review.digest, "device": device])
        #expect(confirmation as? [String: String] == ["op": "operator.confirm", "outcome": "confirmed",
                                                    "request_id": review.id, "review_digest": review.digest,
                                                    "answered_on": "paired_device", "device": device])
    }

    private func phoneFrame(for canonical: Fixture.Object) throws -> Fixture.Object {
        let fields = canonical.filter { ["request_id", "expires_at_ms", "summary", "opened_by", "asked_by", "computer_name"].contains($0.key) }
        return try Fixture.object("any_approve", "notice").merging(fields) { _, value in value }
    }

    private func readDaemonReview(_ sample: DaemonReviewFixture.Sample) throws -> OperatorPresenceReviewRequest {
        let canonical = try sample.canonicalDocument()
        let recorded = try #require(sample.canonicalization())
        let encoded = try #require(recorded["canonical"] as? String)
        let digest = try #require(recorded["review_digest"] as? String)
        let base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let bytes = try #require(Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)))
        #expect(bytes.count == recorded["canonical_bytes"] as? Int)
        #expect(bytes == SecretCanonicalJSON.encode(canonical))
        #expect(Hex.lowercase(Data(SHA256.hash(data: bytes))) == digest)
        // Use the phone's envelope from the Connected Devices recording, with
        // the daemon's exact canonical bytes and repeated header fields.
        var frame = try phoneFrame(for: canonical)
        frame["review"] = encoded
        frame["review_digest"] = digest
        let request = try Fixture.review(frame, receivedAt: Fixture.receipt)
        #expect(request.digest == digest)
        #expect(request.checkCode == recorded["check_code"] as? String)
        return request
    }

    private func expectDaemonRefusal(_ sample: DaemonReviewFixture.Sample, reason: String, path: String) throws {
        let error = try sample.body(peer: "module", type: "ERROR", direction: "from_daemon")
        #expect(error["code"] as? String == "operator_review_invalid")
        #expect(error["detail"] as? [String: String] == ["reason": reason, "path": path])
    }
}
