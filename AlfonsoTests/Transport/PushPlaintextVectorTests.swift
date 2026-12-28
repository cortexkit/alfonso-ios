import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct PushPlaintextVectorTests {
    @Test func askUpdateSamplesDescribeOnlyTheSealedQuestionAndExcerpt() throws {
        for suffix in ["json", "jcs"] {
            let bytes = try PushPlaintextVectorCorpus.bytes("ask-thread-update.\(suffix)")
            #expect(PushPayloadReader.agentName(inPlaintext: bytes) == "Ada")
            #expect(PushPayloadReader.agentID(inPlaintext: bytes) == "agent-ada")
            #expect(PushPayloadReader.deliveryBody(inPlaintext: bytes)
                == "On “Should the operator approve the launch?”: The launch is ready. Checks passed.")
            #expect(PushPayloadReader.subject(inPlaintext: bytes) == .ask("ask_pointer_only"))
        }
    }

    @Test func askUpdatesCleanBothLinesAndEllipsizeLongQuestionsAtWholeCharacters() throws {
        let prefix = String(repeating: "e\u{301}", count: 149)
        let fields: [String: Any] = [
            "askId": "ask_long", "kind": "thread_update",
            "question": " \n" + prefix + "👩‍👩‍👧‍👦?\u{2028}",
            "excerpt": " Ready\n now\u{0000}. ",
        ]
        let bytes = try JSONSerialization.data(withJSONObject: fields)
        #expect(PushPayloadReader.deliveryBody(inPlaintext: bytes) == "On “\(prefix)…”: Ready now.")
    }

    @Test func incompleteAskUpdatesNeverFillGapsFromOtherFields() throws {
        let sample: [String: Any] = [
            "askId": "ask_update", "kind": "thread_update", "question": "Ship?", "excerpt": "Ready.",
        ]
        for key in ["question", "excerpt"] {
            for value: Any in [NSNull(), "", " \n\t\u{2028}", 42] {
                var fields = sample
                fields[key] = value
                fields["body"] = "Never fill a gap with this text"
                let bytes = try JSONSerialization.data(withJSONObject: fields)
                #expect(PushPayloadReader.deliveryBody(inPlaintext: bytes) == nil)
            }
        }
        var ambiguous = sample
        ambiguous["elicitationId"] = "not-an-ask"
        let ambiguousBytes = try JSONSerialization.data(withJSONObject: ambiguous)
        #expect(PushPayloadReader.threadUpdateBody(inPlaintext: ambiguousBytes) == nil)
    }

    @Test func cardDeliverySamplesDescribeTheApprovalWithoutRequesterText() throws {
        for (sample, id, stamp, heading) in [
            ("card-consent-delivery", "el_consent", Int64(7000), "Approve on this phone"),
            ("card-secret-use-delivery", "el_secret", Int64(7001), "Approve secret use"),
        ] {
            for suffix in ["json", "jcs"] {
                let bytes = try PushPlaintextVectorCorpus.bytes("\(sample).\(suffix)")
                #expect(PushPayloadReader.subject(inPlaintext: bytes) == .elicitation(id))
                #expect(PushPayloadReader.eventAtMs(inPlaintext: bytes) == stamp)
                #expect(PushPayloadReader.machineID(inPlaintext: bytes) == "machine-from-hello")
                #expect(PushPayloadReader.agentName(inPlaintext: bytes) == "Grace")
                #expect(PushPayloadReader.agentID(inPlaintext: bytes) == "agent-grace")
                #expect(PushPayloadReader.cardDeliveryBody(inPlaintext: bytes)
                    == "\(heading)\nGrace in project CortexKit")
                #expect(PushPayloadReader.deliveryBody(inPlaintext: bytes)
                    == "\(heading)\nGrace in project CortexKit")
                #expect(PushPayloadReader.retraction(inPlaintext: bytes) == nil)
            }
        }
        for suffix in ["json", "jcs"] {
            let bytes = try PushPlaintextVectorCorpus.bytes("card-retraction.\(suffix)")
            #expect(PushPayloadReader.retraction(inPlaintext: bytes) == .elicitation("el_secret"))
            #expect(PushPayloadReader.eventAtMs(inPlaintext: bytes) == 7002)
            #expect(PushPayloadReader.cardDeliveryBody(inPlaintext: bytes) == nil)
            #expect(PushPayloadReader.deliveryBody(inPlaintext: bytes) == nil)
        }
    }

    @Test func sandboxCardSamplesDecodeWorkerAndHeadAttribution() throws {
        for (requester, expected) in [
            ("worker", "A worker of Grace asks to run a command outside its sandbox"),
            ("head", "Grace asks to run a command outside its sandbox"),
        ] {
            for suffix in ["json", "jcs"] {
                let sample = "card-sandbox-escape-\(requester)-delivery.\(suffix)"
                let bytes = try PushPlaintextVectorCorpus.bytes(sample)
                #expect(PushPayloadReader.subject(inPlaintext: bytes) == .elicitation("el_sandbox_\(requester)"))
                #expect(PushPayloadReader.deliveryBody(inPlaintext: bytes) == expected, "\(sample)")
            }
        }
    }

    @Test func sandboxWorkerAttributionCleansTheNameAndNeverShowsCommandDetails() throws {
        var fields: [String: Any] = [
            "kind": "elicitation", "elicitationId": "el_sandbox_worker", "cardKind": "sandbox_escape",
            "viaWorker": true, "agentName": "  Gr\u{202E}ace\u{200B}  ", "subject": "Private subject",
            "command": "Private command", "cwd": "Private folder", "shell": "Private shell", "reason": "Private reason",
        ]
        func body(_ fields: [String: Any]) throws -> String? {
            PushPayloadReader.deliveryBody(inPlaintext: try JSONSerialization.data(withJSONObject: fields))
        }
        #expect(try body(fields) == "A worker of Grace asks to run a command outside its sandbox")
        fields["agentName"] = " \u{202E}\u{200B} "
        #expect(try body(fields) == "A worker asks to run a command outside its sandbox")
    }

    @Test func sandboxWorkerAttributionRequiresJSONBooleanTrue() throws {
        let bytes = try PushPlaintextVectorCorpus.bytes("card-sandbox-escape-head-delivery.jcs")
        var fields = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        for marker: Any in [false, 1, "true", NSNull()] {
            fields["viaWorker"] = marker
            let plaintext = try JSONSerialization.data(withJSONObject: fields)
            #expect(PushPayloadReader.deliveryBody(inPlaintext: plaintext)
                == "Grace asks to run a command outside its sandbox", "\(marker)")
        }
    }

    @Test func cardKindsChooseOnlyPhoneWordingWithAnOptionalSubject() throws {
        let sample = try #require(JSONSerialization.jsonObject(
            with: PushPlaintextVectorCorpus.bytes("card-consent-delivery.jcs")) as? [String: Any])
        for (kind, heading) in [
            ("secret_use", "Approve secret use"), ("flow_install", "Approve an automation install"),
            ("consent", "Approve on this phone"), ("rich_ui", "Approve a view"),
            ("future_kind", "Approval needed"), ("", "Approval needed"),
        ] {
            for subject in [nil, "", " \t\n\u{2028}\u{2029}\u{0000} ", "Grace in project CortexKit"] as [String?] {
                var fields = sample
                fields["cardKind"] = kind
                fields["subject"] = subject
                fields["title"] = "Requester-written title"
                fields["body"] = "Requester-written body"
                fields["question"] = "Requester-written question"
                let bytes = try JSONSerialization.data(withJSONObject: fields)
                let expected = subject == "Grace in project CortexKit"
                    ? "\(heading)\nGrace in project CortexKit" : heading
                #expect(PushPayloadReader.cardDeliveryBody(inPlaintext: bytes) == expected)
            }
        }
    }

    @Test func cardSubjectsReplaceControlsAndCutAt200ScalarsWithAnEllipsis() throws {
        var fields = try #require(JSONSerialization.jsonObject(
            with: PushPlaintextVectorCorpus.bytes("card-consent-delivery.jcs")) as? [String: Any])
        for (raw, expected) in [
            ("  Grace\u{2028}in\u{2029}project\nCortex\u{0000}Kit  ", "Grace in project Cortex Kit"),
            (String(repeating: "e\u{301}", count: 100), String(repeating: "e\u{301}", count: 100)),
            (String(repeating: "e\u{301}", count: 100) + "X", String(repeating: "e\u{301}", count: 99) + "e…"),
            (String(repeating: "a", count: 199) + "🦀Z", String(repeating: "a", count: 199) + "…"),
        ] {
            fields["subject"] = raw
            let bytes = try JSONSerialization.data(withJSONObject: fields)
            #expect(PushPayloadReader.cardDeliveryBody(inPlaintext: bytes) == "Approve on this phone\n\(expected)")
            #expect(expected.unicodeScalars.count <= 200)
        }
        fields["kind"] = "retraction"
        #expect(PushPayloadReader.cardDeliveryBody(inPlaintext: try JSONSerialization.data(withJSONObject: fields)) == nil)
        fields["kind"] = "delivery"
        #expect(PushPayloadReader.cardDeliveryBody(inPlaintext: try JSONSerialization.data(withJSONObject: fields)) == nil)
        fields["kind"] = "elicitation"
        fields["askId"] = "ask_ambiguous"
        #expect(PushPayloadReader.cardDeliveryBody(inPlaintext: try JSONSerialization.data(withJSONObject: fields)) == nil)
    }

    @Test func reviewReplySamplesDecodeAndDescribeOnlyTheFileAndCount() throws {
        for (sample, count, stamp, body) in [
            ("review-reply-one-note", 1, Int64(5000), "Replied to your note on plan.md"),
            ("review-reply-multi-note", 3, Int64(5001), "Replied to 3 notes on plan.md"),
        ] {
            for suffix in ["json", "jcs"] {
                let bytes = try PushPlaintextVectorCorpus.bytes("\(sample).\(suffix)")
                let reply = try #require(PushPayloadReader.reviewReply(inPlaintext: bytes))
                #expect(reply.reviewId == "rv_reply")
                #expect(reply.agentId == "agent-ada" && reply.agentName == "Ada")
                #expect(reply.machineId == "machine-from-hello" && reply.eventAtMs == stamp)
                #expect(reply.repliedNotes == count && reply.fileName == "plan.md")
                #expect(reply.notificationTitle == "Ada")
                #expect(reply.notificationBody == body)
                #expect(PushPayloadReader.deliveryBody(inPlaintext: bytes) == body)
                #expect(PushPayloadReader.reviewID(inPlaintext: bytes) == "rv_reply")
                var fields = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                #expect(fields["body"] == nil && fields["text"] == nil)
                fields["body"] = "Private thread text must not be shown"
                fields["text"] = "Nor this reply"
                let injected = try JSONSerialization.data(withJSONObject: fields)
                #expect(PushPayloadReader.reviewReply(inPlaintext: injected) == reply)
                #expect(PushPayloadReader.deliveryBody(inPlaintext: injected) == body)
            }
        }
    }

    @Test func reviewPointersAreExclusiveAndNeverRetractAsksOrCards() throws {
        let original = try #require(JSONSerialization.jsonObject(with: PushPlaintextVectorCorpus.bytes("review-reply-one-note.jcs")) as? [String: Any])
        for idKey in [PushPayloadKeys.askID, PushPayloadKeys.elicitationID] {
            var fields = original
            fields[idKey] = "same-id"
            let bytes = try JSONSerialization.data(withJSONObject: fields)
            #expect(PushPayloadReader.subject(inPlaintext: bytes) == nil)
            #expect(PushPayloadReader.reviewReply(inPlaintext: bytes) == nil)
        }
        var retraction = original
        retraction[PushPayloadKeys.kind] = PushPayloadKeys.kindRetraction
        #expect(PushPayloadReader.retraction(inPlaintext: try JSONSerialization.data(withJSONObject: retraction)) == nil)
        #expect(PushPayloadReader.reviewReply(inPlaintext: try JSONSerialization.data(withJSONObject: retraction)) == nil)
    }

    /// Every room sample decodes through the production readers: the room
    /// and the post name the record, and the title and body are derived only
    /// from sealed text. Unknown fields are ignored rather than refusing.
    @Test func roomMentionSamplesDecodeThroughTheProductionReaders() throws {
        for (sample, postSeq, stamp, title, body, agentId) in [
            ("room-mention", UInt64(4), Int64(6000), "Host in Release planning",
             "Deploy window moved @operator, please confirm", "agent-host"),
            ("room-mention-floor", UInt64(5), Int64(6001), "Host in Release planning",
             "You have the floor", "agent-host"),
            ("room-mention-unregistered", UInt64(6), Int64(6002), "Host in Release planning",
             "Deploy window moved @operator, please confirm", nil as String?),
        ] {
            for suffix in ["json", "jcs"] {
                let bytes = try PushPlaintextVectorCorpus.bytes("\(sample).\(suffix)")
                let mention = try #require(PushPayloadReader.roomMention(inPlaintext: bytes), "\(sample).\(suffix)")
                #expect(mention.roomId == "rm_mention" && mention.postSeq == postSeq, "\(sample)")
                #expect(mention.roomTitle == "Release planning", "\(sample)")
                #expect(mention.eventAtMs == stamp, "\(sample)")
                #expect(mention.agentId == agentId, "\(sample)")
                #expect(mention.agentName == "Host", "\(sample)")
                #expect(mention.machineId == PushPlaintextVectorCorpus.sampleMachineID, "\(sample)")
                #expect(mention.notificationTitle == title, "\(sample)")
                #expect(mention.notificationBody == body, "\(sample)")
                #expect(PushPayloadReader.deliveryBody(inPlaintext: bytes) == body, "\(sample)")
                #expect(PushPayloadReader.roomID(inPlaintext: bytes) == "rm_mention", "\(sample)")
                #expect(PushPayloadReader.postSeq(inPlaintext: bytes) == postSeq, "\(sample)")
                #expect(PushPayloadReader.subject(inPlaintext: bytes)
                    == .room(roomID: "rm_mention", postSeq: postSeq), "\(sample)")
                // A live event never comes from a room mention, and a room
                // mention never withdraws anything: it names a post to open.
                #expect(LiveEvent.fromSealedPlaintext(bytes) == nil, "\(sample)")
                #expect(PushPayloadReader.retraction(inPlaintext: bytes) == nil, "\(sample)")
                // Unknown fields are ignored: a newer sender may add them.
                var fields = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                fields["futureField"] = "a word this build doesn't know"
                fields["body"] = "Post text must never show from outside the excerpt"
                let injected = try JSONSerialization.data(withJSONObject: fields)
                #expect(PushPayloadReader.roomMention(inPlaintext: injected) == mention, "\(sample)")
                #expect(PushPayloadReader.deliveryBody(inPlaintext: injected) == body, "\(sample)")
            }
        }
        // The floor handover reads as a floor; any other reason reads as an
        // ordinary mention.
        let floor = try #require(PushPayloadReader.roomMention(
            inPlaintext: PushPlaintextVectorCorpus.bytes("room-mention-floor.jcs")))
        #expect(floor.isFloor)
        let ordinary = try #require(PushPayloadReader.roomMention(
            inPlaintext: PushPlaintextVectorCorpus.bytes("room-mention.jcs")))
        #expect(!ordinary.isFloor)
    }

    /// A room mention needs both its room and its post: either alone, or
    /// beside another record's id, names nothing, so a tap can't open the
    /// wrong record.
    @Test func roomPointersAreExclusiveAndNeedBothIds() throws {
        let original = try #require(JSONSerialization.jsonObject(
            with: PushPlaintextVectorCorpus.bytes("room-mention.jcs")) as? [String: Any])
        for fields in [
            original.merging([PushPayloadKeys.roomID: ""], uniquingKeysWith: { _, next in next }),
            original.merging([PushPayloadKeys.postSeq: 0], uniquingKeysWith: { _, next in next }),
            original.merging([PushPayloadKeys.postSeq: "4"], uniquingKeysWith: { _, next in next }),
            original.merging([PushPayloadKeys.askID: "ask_1"], uniquingKeysWith: { _, next in next }),
            original.merging([PushPayloadKeys.elicitationID: "el_1"], uniquingKeysWith: { _, next in next }),
            original.merging([PushPayloadKeys.reviewID: "rv_1"], uniquingKeysWith: { _, next in next }),
        ] {
            let bytes = try JSONSerialization.data(withJSONObject: fields)
            #expect(PushPayloadReader.subject(inPlaintext: bytes) == nil, "\(fields)")
            #expect(PushPayloadReader.roomMention(inPlaintext: bytes) == nil, "\(fields)")
        }
        // A fractional or oversized post never names a post to open.
        for post: Any in [4.5, true, "4", NSDecimalNumber(string: "99999999999999999999")] {
            var fields = original
            fields[PushPayloadKeys.postSeq] = post
            let bytes = try JSONSerialization.data(withJSONObject: fields)
            #expect(PushPayloadReader.subject(inPlaintext: bytes) == nil, "post \(post)")
        }
    }

    @Test func everyPushPlaintextFileMatchesItsPinnedDigest() throws {
        let expectedFiles = Set(PushPlaintextVectorCorpus.vectorNames.flatMap { name in
            ["\(name).json", "\(name).jcs", "\(name).sha256"]
        } + ["README.md", "SHA256SUMS", "generate.py"])
        #expect(Set(PushPlaintextVectorCorpus.expectedSHA256.keys) == expectedFiles)
        let held = try FileManager.default.contentsOfDirectory(atPath: PushPlaintextVectorCorpus.directory.path)
        #expect(Set(held) == expectedFiles, "the vendored folder holds files the pins don't name")
        for (name, expected) in PushPlaintextVectorCorpus.expectedSHA256 {
            #expect(try PushPlaintextVectorCorpus.sha256(name) == expected,
                    "\(name) is not the byte-exact producer file")
        }
        for name in PushPlaintextVectorCorpus.vectorNames {
            let producerDigest = try #require(String(
                data: PushPlaintextVectorCorpus.bytes("\(name).sha256"), encoding: .utf8))
            #expect(producerDigest == PushPlaintextVectorCorpus.expectedSHA256["\(name).jcs"])
        }
    }

    /// Every kind the computer seals names its sender. The
    /// over-budget sample's machine ID is long on purpose, so that adding its
    /// question would push the payload past its size cap.
    @Test func everySampleNamesTheComputerThatSentIt() throws {
        for name in PushPlaintextVectorCorpus.vectorNames {
            let plaintext = try PushPlaintextVectorCorpus.bytes("\(name).jcs")
            let expected = name == "ask-delivery-question-over-budget"
                ? String(repeating: "m", count: try #require(PushPayloadReader.machineID(inPlaintext: plaintext)?.count))
                : PushPlaintextVectorCorpus.sampleMachineID
            #expect(PushPayloadReader.machineID(inPlaintext: plaintext) == expected, "\(name) names no computer")
        }
    }

    /// Each sample names its record by the id key alone, and only the
    /// retractions withdraw one. Room mentions need both the room and the
    /// post: the room alone names no single post to open.
    @Test func eachSampleNamesItsRecordAndOnlyRetractionsWithdrawIt() throws {
        let subjects: [String: PushSubject] = [
            "ask-delivery": .ask("ask_pointer_only"), "ask-delivery-unresolved": .ask("ask_unresolved"),
            "ask-delivery-question": .ask("ask_with_question"), "ask-delivery-question-cut": .ask("ask_question_cut"),
            "ask-delivery-no-question": .ask("ask_whitespace_question"),
            "ask-delivery-question-over-budget": .ask("ask_question_budget"),
            "ask-thread-update": .ask("ask_pointer_only"), "ask-resolved": .ask("ask_pointer_only"),
            "ask-retraction": .ask("ask_pointer_only"), "elicitation-delivery": .elicitation("el_head"),
            "elicitation-retraction": .elicitation("el_head"),
            "card-consent-delivery": .elicitation("el_consent"),
            "card-secret-use-delivery": .elicitation("el_secret"),
            "card-quiet-delivery": .elicitation("el_secret_quiet"),
            "card-sandbox-escape-worker-delivery": .elicitation("el_sandbox_worker"),
            "card-sandbox-escape-head-delivery": .elicitation("el_sandbox_head"),
            "card-retraction": .elicitation("el_secret"),
            "card-round-0-delivery": .elicitation("el_reopened"),
            "card-round-0-retraction": .elicitation("el_reopened"),
            "card-round-1-delivery": .elicitation("el_reopened"),
            "card-round-1-retraction": .elicitation("el_reopened"),
            "review-reply-one-note": .review("rv_reply"), "review-reply-multi-note": .review("rv_reply"),
            "room-mention": .room(roomID: "rm_mention", postSeq: 4),
            "room-mention-floor": .room(roomID: "rm_mention", postSeq: 5),
            "room-mention-unregistered": .room(roomID: "rm_mention", postSeq: 6),
        ]
        let retractions: [String: PushRetraction] = [
            "card-round-0-retraction": .elicitation("el_reopened"),
            "card-round-1-retraction": .elicitation("el_reopened"),
            "ask-retraction": .ask("ask_pointer_only"), "elicitation-retraction": .elicitation("el_head"),
            "card-retraction": .elicitation("el_secret"),
        ]
        for name in PushPlaintextVectorCorpus.vectorNames {
            let plaintext = try PushPlaintextVectorCorpus.bytes("\(name).jcs")
            #expect(PushPayloadReader.subject(inPlaintext: plaintext) == subjects[name], "\(name)")
            #expect(PushPayloadReader.retraction(inPlaintext: plaintext) == retractions[name], "\(name)")
        }
    }

    /// The ask kinds become the pipeline's events; a retraction and a consent
    /// request become none.
    @Test func theAskSamplesBecomeTheirLiveEvents() throws {
        let events: [String: LiveEvent] = [
            "ask-delivery": .askAppeared(requestID: "ask_pointer_only", eventAtMs: 1_000),
            "ask-delivery-unresolved": .askAppeared(requestID: "ask_unresolved", eventAtMs: 2_000),
            "ask-delivery-question": .askAppeared(requestID: "ask_with_question", eventAtMs: 1_000),
            "ask-delivery-question-cut": .askAppeared(requestID: "ask_question_cut", eventAtMs: 1_001),
            "ask-delivery-no-question": .askAppeared(requestID: "ask_whitespace_question", eventAtMs: 1_004),
            "ask-delivery-question-over-budget": .askAppeared(requestID: "ask_question_budget", eventAtMs: 1_001),
            "ask-thread-update": .askThreadAppended(requestID: "ask_pointer_only", eventAtMs: 2_000),
            "ask-resolved": .askResolved(requestID: "ask_pointer_only", eventAtMs: 3_001),
        ]
        for name in PushPlaintextVectorCorpus.vectorNames {
            let plaintext = try PushPlaintextVectorCorpus.bytes("\(name).jcs")
            #expect(LiveEvent.fromSealedPlaintext(plaintext) == events[name], "\(name)")
        }
    }

    /// A payload from a computer that predates machine IDs names no computer,
    /// and neither does an empty or non-string ID.
    @Test func aMissingEmptyOrNonStringMachineIDNamesNoComputer() throws {
        for fields in [
            ["askId": "ask_1"] as [String: Any],
            ["askId": "ask_1", "machineId": ""],
            ["askId": "ask_1", "machineId": 7],
        ] {
            let plaintext = try JSONSerialization.data(withJSONObject: fields)
            #expect(PushPayloadReader.machineID(inPlaintext: plaintext) == nil, "\(fields)")
        }
    }
}
