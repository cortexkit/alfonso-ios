import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct CatalogReviewReadTests {
    private typealias Inventory = CatalogReviewFixtureInventory
    private typealias Source = CatalogReviewSourceReader
    private typealias Compare = CatalogReviewCompareReader

    private static let now = 100

    private struct Recording: Decodable {
        let name: String
        let request: String
        let reply: String

        private enum CodingKeys: String, CodingKey {
            case name = "case", request = "request_bytes", reply = "reply_bytes"
        }

        func requestObject() throws -> [String: Any] {
            try CatalogReviewReadTests.object(Data(request.utf8))
        }

        func body() throws -> Data {
            let method = try #require(try requestObject()["method"] as? String)
            return try CatalogReviewFixtureBody.decode(Data(reply.utf8), method: method)
        }

        func reviewBody() throws -> Data {
            try CatalogReviewFixtureBody.restoringDigest(in: body())
        }

        func review() throws -> CatalogReview { try CatalogReview.decode(reviewBody()) }
    }

    private static func recording(_ file: String, _ name: String) throws -> Recording {
        let data = try Data(contentsOf: Inventory.reviewDirectory.appendingPathComponent(file))
        let recordings = try JSONDecoder().decode([Recording].self, from: data)
        return try #require(recordings.first { $0.name == name })
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func tag(for review: CatalogReview) -> CatalogReviewReadTag {
        .init(accountID: "reader-account", computerKey: "reader-computer", reviewID: review.identity.id, pageID: UUID())
    }

    private static func sourceReader(_ review: CatalogReview) throws -> Source {
        let ref = try #require(review.sources.first?.descriptor.ref)
        return try Source(tag: tag(for: review), review: review, sourceRef: ref, nowMilliseconds: now)
    }

    private static func compareReader(_ review: CatalogReview) throws -> Compare {
        try Compare(tag: tag(for: review), review: review, package: review.subject.package.name, nowMilliseconds: now)
    }

    private static func next(_ outcome: CatalogReviewReadOutcome<Source.Progress>) throws -> Source.Request {
        guard case .value(.next(let request)) = outcome else {
            Issue.record("Expected the next contiguous chunk")
            throw Unexpected.outcome
        }
        return request
    }

    private static func failure<Value>(_ outcome: CatalogReviewReadOutcome<Value>) throws -> CatalogReviewReadFailure {
        guard case .failure(let failure) = outcome else {
            Issue.record("Expected failure without any displayable content")
            throw Unexpected.outcome
        }
        return failure
    }

    private enum Unexpected: Error { case outcome }

    @Test func bothRecordedScriptsJoinAndVerify() throws {
        for (file, prefix) in [("cto-pair.json", ""), ("phone.json", "phone-")] {
            let review = try Self.recording(file, "\(prefix)prepare-cto").review()
            let first = try Self.recording(file, "\(prefix)source-first-chunk")
            let last = try Self.recording(file, "\(prefix)source-last-chunk")
            var reader = try Self.sourceReader(review)
            let request = reader.firstRequest
            try Self.checkWire(request, matches: first)
            let next = try Self.next(reader.receive(.success(first.body()), for: request, pageIsOpen: true,
                                                    nowMilliseconds: Self.now))
            #expect(next.offset == 16_384)
            try Self.checkWire(next, matches: last)
            let outcome = try reader.receive(.success(last.body()), for: next, pageIsOpen: true, nowMilliseconds: Self.now)
            guard case .value(.finished(let text)) = outcome else {
                Issue.record("Expected a complete verified script from \(file)")
                continue
            }
            #expect(text.utf8.count == 20_033)
            let hex = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
            #expect(hex == "24c0034600c59abbf747a307e16e975f19fc93f02a0b0e0753d482361864f23c")
        }
    }

    private static func checkWire(_ request: Source.Request, matches recording: Recording) throws {
        let wire = request.wire
        let recorded = try recording.requestObject()
        let params = try #require(recorded["params"] as? [String: Any])
        #expect(wire.method == recorded["method"] as? String)
        #expect(NSDictionary(dictionary: wire.params) == NSDictionary(dictionary: params))
        #expect(wire.params["length"] as? Int == 16_384)
    }

    @Test func derivedSourceChecksUTF8OnlyAfterJoiningAndHashing() throws {
        let prepare = try Self.recording("phone.json", "phone-prepare-cto")
        let first = try Self.recording("phone.json", "phone-source-first-chunk")
        let last = try Self.recording("phone.json", "phone-source-last-chunk")
        let firstBody = try Self.object(first.body())
        let lastBody = try Self.object(last.body())
        let boundary = 16_384
        var joined = try Self.chunkBytes(firstBody)
        joined.append(try Self.chunkBytes(lastBody))
        try #require(joined.count == 20_033)

        // Make one two-byte code point cross the recorded request boundary.
        joined.replaceSubrange((boundary - 1)...boundary, with: [0xc3, 0xa9])
        for validUTF8 in [true, false] {
            if !validUTF8 { joined[joined.count - 1] = 0xff }
            let hash = SHA256.hash(data: joined).map { String(format: "%02x", $0) }.joined()
            let review = try Self.derivedReview(prepare, sourceField: "sha256", value: hash)
            var derivedFirst = firstBody
            derivedFirst["sha256"] = hash
            derivedFirst["bytes"] = joined.prefix(boundary).base64EncodedString()
            var derivedLast = lastBody
            derivedLast["sha256"] = hash
            derivedLast["bytes"] = joined.dropFirst(boundary).base64EncodedString()

            var reader = try Self.sourceReader(review)
            let firstRequest = reader.firstRequest
            let next = try Self.next(reader.receive(.success(JSONSerialization.data(withJSONObject: derivedFirst)),
                                                    for: firstRequest, pageIsOpen: true, nowMilliseconds: Self.now))
            let outcome = try reader.receive(.success(JSONSerialization.data(withJSONObject: derivedLast)), for: next,
                                             pageIsOpen: true, nowMilliseconds: Self.now)
            if validUTF8 {
                guard case .value(.finished(let text)) = outcome else { throw Unexpected.outcome }
                #expect(text.contains("é"))
                #expect(Data(text.utf8) == joined)
            } else {
                #expect(outcome == .failure(.invalidContent(.invalid("source.bytes"))))
            }
        }
    }

    private static func chunkBytes(_ object: [String: Any]) throws -> Data {
        let encoded = try #require(object["bytes"] as? String)
        return try #require(Data(base64Encoded: encoded))
    }

    private static func derivedReview(_ recording: Recording, sourceField: String, value: Any) throws -> CatalogReview {
        var body = try object(recording.reviewBody())
        var sources = try #require(body["sources"] as? [[String: Any]])
        let ref = try #require(sources.first?["source_ref"] as? String)
        sources[0][sourceField] = value
        body["sources"] = sources
        var sections = try #require(body["sections"] as? [[String: Any]])
        var matches = 0
        for section in sections.indices {
            guard var facts = sections[section]["facts"] as? [[String: Any]] else { continue }
            for fact in facts.indices {
                guard var flow = facts[fact]["flow"] as? [String: Any],
                      var source = flow["source"] as? [String: Any], source["source_ref"] as? String == ref else { continue }
                source[sourceField] = value
                flow["source"] = source
                facts[fact]["flow"] = flow
                matches += 1
            }
            sections[section]["facts"] = facts
        }
        try #require(matches == 1)
        body["sections"] = sections
        return try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
    }

    @Test func derivedBadSourceChunksDoNotReleaseText() throws {
        let prepare = try Self.recording("phone.json", "phone-prepare-cto")
        let review = try prepare.review()
        let first = try Self.recording("phone.json", "phone-source-first-chunk").body()
        let last = try Self.recording("phone.json", "phone-source-last-chunk").body()
        let lastObject = try Self.object(last)
        let oversized = Data(repeating: 65, count: 16_385).base64EncodedString()
        var wrongContents = try Self.chunkBytes(lastObject)
        wrongContents[0] ^= 1
        let variants: [(key: String, value: Any, invalidField: String)] = [
            ("sha256", String(repeating: "0", count: 64), "sha256"),
            ("total", 20_034, "total"), ("total", 1_048_577, "total"),
            ("offset", 16_385, "offset"), ("language", "python", "language"),
            ("bytes", oversized, "bytes"),
            ("bytes", String(repeating: "!", count: (try Self.chunkBytes(lastObject).count + 2) / 3 * 4), "bytes"),
            ("bytes", wrongContents.base64EncodedString(), "sha256"),
        ]
        for variant in variants {
            var damaged = lastObject
            damaged[variant.key] = variant.value
            var reader = try Self.sourceReader(review)
            let firstRequest = reader.firstRequest
            let next = try Self.next(reader.receive(.success(first), for: firstRequest, pageIsOpen: true,
                                                    nowMilliseconds: Self.now))
            let outcome = try reader.receive(.success(JSONSerialization.data(withJSONObject: damaged)), for: next,
                                             pageIsOpen: true, nowMilliseconds: Self.now)
            #expect(outcome == .failure(.invalidContent(.invalid("source.\(variant.invalidField)"))), "\(variant.key)")
            #expect(reader.receive(.success(last), for: next, pageIsOpen: true, nowMilliseconds: Self.now) == .discarded)
        }
        var empty = try Self.object(first)
        empty["bytes"] = ""
        var reader = try Self.sourceReader(review)
        let firstRequest = reader.firstRequest
        let outcome = try reader.receive(.success(JSONSerialization.data(withJSONObject: empty)), for: firstRequest,
                                         pageIsOpen: true, nowMilliseconds: Self.now)
        #expect(outcome == .failure(.invalidContent(.invalid("source.bytes"))))
    }

    @Test func reviewSourceByteLimitIsInclusiveAndCheckedDuringDecode() throws {
        let prepare = try Self.recording("phone.json", "phone-prepare-cto")
        let boundary = try Self.derivedReview(prepare, sourceField: "bytes", value: 1_048_576)
        #expect(boundary.sources.first?.descriptor.bytes == 1_048_576)
        let reader = try Self.sourceReader(boundary)
        #expect(reader.firstRequest.offset == 0)

        #expect(throws: CatalogReview.ShapeError.invalid("flow.source.bytes")) {
            try Self.derivedReview(prepare, sourceField: "bytes", value: 1_048_577)
        }
    }

    @Test func oldSourceCallbacksCannotCrossTheTagOrSourceRef() throws {
        let review = try Self.recording("phone.json", "phone-prepare-cto").review()
        let body = try Self.recording("phone.json", "phone-source-first-chunk").body()
        let old = try Self.sourceReader(review)
        let request = old.firstRequest
        let newTag = Self.tag(for: review)
        var changedPage = try Source(tag: newTag, review: review, sourceRef: request.sourceRef, nowMilliseconds: Self.now)
        #expect(changedPage.receive(.success(body), for: request, pageIsOpen: true, nowMilliseconds: Self.now) == .discarded)
        let current = changedPage.firstRequest
        #expect(try Self.next(changedPage.receive(.success(body), for: current, pageIsOpen: true,
                                                 nowMilliseconds: Self.now)).offset == 16_384)

        let otherRef = try #require(review.sources.first { $0.descriptor.ref != request.sourceRef }?.descriptor.ref)
        var changedSource = try Source(tag: request.tag, review: review, sourceRef: otherRef, nowMilliseconds: Self.now)
        #expect(changedSource.receive(.success(body), for: request, pageIsOpen: true, nowMilliseconds: Self.now) == .discarded)
    }

    @Test func closedSourceDoesNotReturnTextOrAContinuationButStillReportsInvalidation() throws {
        let review = try Self.recording("phone.json", "phone-prepare-cto").review()
        let body = try Self.recording("phone.json", "phone-source-first-chunk").body()
        var reader = try Self.sourceReader(review)
        let request = reader.firstRequest
        #expect(reader.receive(.success(body), for: request, pageIsOpen: false, nowMilliseconds: Self.now) == .discarded)
        #expect(reader.receive(.success(body), for: request, pageIsOpen: true, nowMilliseconds: Self.now) == .discarded)

        reader = try Self.sourceReader(review)
        let openRequest = reader.firstRequest
        let next = try Self.next(reader.receive(.success(body), for: openRequest, pageIsOpen: true, nowMilliseconds: Self.now))
        let last = try Self.recording("phone.json", "phone-source-last-chunk").body()
        #expect(reader.receive(.success(last), for: next, pageIsOpen: false, nowMilliseconds: Self.now) == .discarded)

        var expiredChunk = try Self.object(body)
        expiredChunk["expires_at_ms"] = Self.now
        reader = try Self.sourceReader(review)
        let expiredRequest = reader.firstRequest
        let expired = try reader.receive(.success(JSONSerialization.data(withJSONObject: expiredChunk)), for: expiredRequest,
                                         pageIsOpen: false, nowMilliseconds: Self.now)
        #expect(expired == .failure(.expired))

        let refusal = try Self.recording("refusals.json", "source-mismatch")
        let replacement = try Self.recording("refusals.json", "prepare-replacement").review()
        reader = try Self.sourceReader(replacement)
        let mismatchRequest = reader.firstRequest
        let outcome = reader.receive(Result { try refusal.body() }, for: mismatchRequest, pageIsOpen: false,
                                     nowMilliseconds: Self.now)
        let failure = try Self.failure(outcome)
        #expect(failure.invalidatesReview)
        guard case .refused(let error) = failure else { throw Unexpected.outcome }
        #expect(error.kind == .sourceMismatch)
    }

    @Test func bothRecordedFullComparisonsHashTheOriginalDiff() throws {
        let cases = [
            ("compare.json", "prepare-update", "compare", "04cf2f5ae0f6109e3e3bce5b0456b3ab8365ec5d677b6ca072c2a069d8a013e6"),
            ("phone.json", "phone-prepare-board-tidy-update", "phone-compare-board-tidy-update",
             "813b12a82475a9c14a3e83c87af3c10ec3ac332a8e58e1ae442e94f8a2fe7dd6"),
        ]
        for (file, prepare, compare, hash) in cases {
            let review = try Self.recording(file, prepare).review()
            let recording = try Self.recording(file, compare)
            let body = try recording.body()
            let fields = try Self.object(body)
            let rawDiff = try #require(fields["diff"] as? [Any])
            #expect(fields["diff_sha256"] as? String == hash)
            #expect(try Compare.diffSHA256(rawDiff) == hash)

            let reader = try Self.compareReader(review)
            let recorded = try recording.requestObject()
            let params = try #require(recorded["params"] as? [String: Any])
            #expect(reader.request.wire.method == recorded["method"] as? String)
            #expect(NSDictionary(dictionary: reader.request.wire.params) == NSDictionary(dictionary: params))
            #expect(reader.request.archives == review.update?.rows.first)
            let outcome = reader.receive(.success(body), for: reader.request, pageIsOpen: true, nowMilliseconds: Self.now)
            guard case .value(let comparison) = outcome else { throw Unexpected.outcome }
            #expect(comparison.completeness == .verified)
            #expect(comparison.files.map(\.path) == (file == "compare.json" ? ["ck.json"] : ["README.md", "ck.json"]))
            #expect(comparison.files.allSatisfy { $0.textDiff?.hasPrefix("--- ") == true })
            #expect(comparison.usage?.total == 0)
        }
    }

    @Test func comparisonCompletenessDistinguishesUsageClippingAndFileHashMismatch() throws {
        for prefix in ["app", "phone"] {
            let review = try Self.recording("in-use.json", "\(prefix)-prepare-clipped-users").review()
            let body = try Self.recording("in-use.json", "\(prefix)-compare-clipped-users").body()
            let reader = try Self.compareReader(review)
            let outcome = reader.receive(.success(body), for: reader.request, pageIsOpen: true, nowMilliseconds: Self.now)
            guard case .value(let comparison) = outcome else { throw Unexpected.outcome }
            #expect(comparison.completeness == .incomplete(fileChangesArePartial: false))
            #expect(comparison.usage?.isPartial == true)
            #expect(comparison.usage?.entries.count == 256)
            #expect(comparison.usage?.total == 257)
            #expect(comparison.files.count == 2)
        }

        // Derive a shortened diff without changing the original full-diff digest.
        let review = try Self.recording("phone.json", "phone-prepare-board-tidy-update").review()
        let body = try Self.recording("phone.json", "phone-compare-board-tidy-update").body()
        var variant = try Self.object(body)
        let rows = try #require(variant["diff"] as? [[String: Any]])
        try #require(rows.count == 2)
        variant["diff"] = [rows[0]]
        variant["truncated"] = true
        let reader = try Self.compareReader(review)
        let shortened = try reader.receive(.success(JSONSerialization.data(withJSONObject: variant)), for: reader.request,
                                           pageIsOpen: true, nowMilliseconds: Self.now)
        guard case .value(let comparison) = shortened else { throw Unexpected.outcome }
        #expect(comparison.completeness == .incomplete(fileChangesArePartial: true))
        #expect(comparison.usage?.isPartial == false)
        #expect(comparison.files.map(\.path) == ["README.md"])

        variant["truncated"] = false
        let mismatched = try reader.receive(.success(JSONSerialization.data(withJSONObject: variant)), for: reader.request,
                                            pageIsOpen: false, nowMilliseconds: Self.now)
        #expect(mismatched == .failure(.invalidContent(.invalid("compare.diff_sha256"))))
        #expect(try Self.failure(mismatched).invalidatesReview)

        variant["truncated"] = true
        variant["diff_sha256"] = String(repeating: "A", count: 64)
        let malformed = try reader.receive(.success(JSONSerialization.data(withJSONObject: variant)), for: reader.request,
                                           pageIsOpen: true, nowMilliseconds: Self.now)
        #expect(malformed == .failure(.invalidContent(.invalid("compare.diff_sha256"))))
    }

    @Test func derivedMalformedComparisonUsageInvalidatesApproval() throws {
        let review = try Self.recording("in-use.json", "phone-prepare-clipped-users").review()
        let body = try Self.recording("in-use.json", "phone-compare-clipped-users").body()
        let fields = try Self.object(body)
        let reader = try Self.compareReader(review)
        let variants: [(key: String, value: Any?, invalidField: String)] = [
            ("used_by", nil, "used_by"), ("used_by_total", nil, "used_by_total"),
            ("used_by_total", -1, "used_by_total"), ("used_by_total", 257.5, "used_by_total"),
            ("used_by_total", true, "used_by_total"), ("used_by_total", 255, "used_by_total"),
            ("truncated", false, "used_by_total"),
        ]
        for variant in variants {
            var damaged = fields
            damaged[variant.key] = variant.value
            let outcome = try reader.receive(.success(JSONSerialization.data(withJSONObject: damaged)), for: reader.request,
                                             pageIsOpen: true, nowMilliseconds: Self.now)
            let failure = try Self.failure(outcome)
            #expect(failure == .invalidContent(.invalid("compare.\(variant.invalidField)")))
            #expect(failure.invalidatesReview)
        }
        for (key, value) in [("package", "@example/unreviewed"), ("owner", "prefrontal")] {
            var damaged = fields
            var users = try #require(fields["used_by"] as? [[String: Any]])
            try #require(users.count == 256)
            users[0][key] = value
            damaged["used_by"] = users
            let outcome = try reader.receive(.success(JSONSerialization.data(withJSONObject: damaged)), for: reader.request,
                                             pageIsOpen: true, nowMilliseconds: Self.now)
            #expect(outcome == .failure(.invalidContent(.invalid("compare.used_by"))))
            #expect(try Self.failure(outcome).invalidatesReview)
        }

        var unreported = fields
        unreported.removeValue(forKey: "used_by")
        unreported.removeValue(forKey: "used_by_total")
        let outcome = try reader.receive(.success(JSONSerialization.data(withJSONObject: unreported)), for: reader.request,
                                         pageIsOpen: true, nowMilliseconds: Self.now)
        guard case .value(let comparison) = outcome else { throw Unexpected.outcome }
        #expect(comparison.usage == nil)
    }

    @Test func oldComparisonCallbackCannotCrossTheReviewedArchivePair() throws {
        let prepare = try Self.recording("compare.json", "prepare-update")
        let review = try prepare.review()
        let old = try Self.compareReader(review)

        // Change just the reviewed base archive hash, keeping the package and read tag.
        var variant = try Self.object(prepare.reviewBody())
        var update = try #require(variant["update"] as? [String: Any])
        var rows = try #require(update["rows"] as? [[String: Any]])
        try #require(rows.count == 1)
        var base = try #require(rows[0]["from"] as? [String: Any])
        base["archive_sha256"] = String(repeating: "e", count: 64)
        rows[0]["from"] = base
        update["rows"] = rows
        variant["update"] = update
        let changed = try CatalogReview.decode(JSONSerialization.data(withJSONObject: variant))
        let current = try Compare(tag: old.request.tag, review: changed, package: changed.subject.package.name,
                                  nowMilliseconds: Self.now)
        let body = try Self.recording("compare.json", "compare").body()
        #expect(current.receive(.success(body), for: old.request, pageIsOpen: true, nowMilliseconds: Self.now) == .discarded)
        #expect(current.receive(.success(Data()), for: old.request, pageIsOpen: true, nowMilliseconds: Self.now) == .discarded)
    }

    @Test func recordedReadRefusalsAreClassified() throws {
        let entries = Inventory.entries.filter { $0.owner == .readRefusals }
        #expect(entries.count == 5)
        let expected: [String: (CatalogReviewRefusal.Kind, Bool, String)] = [
            "compare-not-in-review": (.notInReview, false, "prepare-update"),
            "source-unknown": (.sourceUnknown, false, "prepare-cto"),
            "source-mismatch": (.sourceMismatch, true, "prepare-replacement"),
            "source-replaced": (.replaced, true, "prepare-update"),
            "source-expired": (.expired, true, "replace-update"),
        ]
        #expect(Set(entries.map(\.id.name)) == Set(expected.keys))
        for entry in entries {
            let (kind, invalidates, prepare) = try #require(expected[entry.id.name])
            let recording = try Self.recording(entry.id.file, entry.id.name)
            let review = try Self.recording(entry.id.file, prepare).review()
            let parameters = try #require(try recording.requestObject()["params"] as? [String: Any])
            // Classify the raw refusal without constructing an unsupported read.
            // The comparison package and source handle in these two cases are not offered.
            let reply = Result { try recording.body() }
            let failure: CatalogReviewReadFailure
            if kind == .notInReview {
                let unoffered = try #require(parameters["package"] as? String)
                #expect(throws: CatalogReview.ShapeError.wrongBinding) {
                    try Compare(tag: Self.tag(for: review), review: review, package: unoffered, nowMilliseconds: Self.now)
                }
                let reader = try Self.compareReader(review)
                failure = try Self.failure(reader.receive(reply, for: reader.request, pageIsOpen: true,
                                                         nowMilliseconds: Self.now))
            } else {
                if kind == .sourceUnknown {
                    let unoffered = try #require(parameters["source_ref"] as? String)
                    #expect(throws: CatalogReview.ShapeError.wrongBinding) {
                        try Source(tag: Self.tag(for: review), review: review, sourceRef: unoffered, nowMilliseconds: Self.now)
                    }
                }
                var reader = try Self.sourceReader(review)
                let request = reader.firstRequest
                failure = try Self.failure(reader.receive(reply, for: request, pageIsOpen: true,
                                                         nowMilliseconds: Self.now))
            }
            guard case .refused(let refusal) = failure else {
                Issue.record("Expected a coded refusal for \(entry.id)")
                continue
            }
            #expect(refusal.kind == kind)
            #expect(failure.invalidatesReview == invalidates)
            if kind == .replaced { #expect(refusal.replacementID == "<review-4>") }
        }
    }
}
