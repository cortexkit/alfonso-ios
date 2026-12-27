import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The computer's exact sealed-push plaintexts, so the extension tests seal the bytes
/// the computer sends, not a local imitation. The fixtures include the readable
/// JSON, canonical plaintext, and the digests used to catch any local change.
enum PushPlaintextVectorCorpus {
    static let vectorNames = [
        "ask-delivery", "ask-delivery-unresolved", "ask-delivery-question",
        "ask-delivery-question-cut", "ask-delivery-no-question", "ask-delivery-question-over-budget",
        "ask-thread-update", "ask-resolved", "ask-retraction", "elicitation-delivery",
        "elicitation-retraction",
        "card-consent-delivery", "card-secret-use-delivery", "card-retraction",
        "card-sandbox-escape-worker-delivery", "card-sandbox-escape-head-delivery",
        "card-quiet-delivery",
        "card-round-0-delivery", "card-round-0-retraction", "card-round-1-delivery", "card-round-1-retraction",
        "review-reply-one-note", "review-reply-multi-note",
        "room-mention", "room-mention-floor", "room-mention-unregistered",
    ]

    /// Independent pins for every file, including the producer's digest files:
    /// comparing a canonical file only to its neighbouring digest would accept
    /// both being replaced together.
    static let expectedSHA256: [String: String] = [
        "review-reply-one-note.json": "0366ac10f61b2c7d3834963ae74c3cb67dcab58af280b5c71762bcc7d80a7d8d",
        "review-reply-one-note.jcs": "83ea24a3eb810a23a17cbe43faf0125872d5eb01434a94f0d332192e278a3b19",
        "review-reply-one-note.sha256": "b04dc3f2de5bf4d409b882d91689575ba3c4c77aa777ce095a55631dfb4ab45f",
        "review-reply-multi-note.json": "6a311d151b677df32d916af29801c69d06decf0b9e9e8b8d81f930bf713d4edb",
        "review-reply-multi-note.jcs": "93000328e9817028983da8b77cfd977b4d28ce206f8fdc68ed2d95f22217a571",
        "review-reply-multi-note.sha256": "9c89b8a2ad3bad47e136292e67fd290f8a31d19df78276762a3afb25052293d9",
        "README.md": "7bdc964e53a5c0ef32e46b4eb8375037e6d9ec10dd96ba2c16ff4179fbaaf8c6",
        "SHA256SUMS": "a078f07796181f1528ccafb2131763ec0a7fa0bedf930883989ab4cdcf853e39",
        "card-quiet-delivery.jcs": "440a204737458e4c6d7008af6beb0890576c793ea8e30ac1b1388f42013de4ba",
        "card-quiet-delivery.json": "2fa9176cadbdf7eeb0ea0c3bc1aebe26329e9eb3a554c19f651f2f3a426c0d49",
        "card-quiet-delivery.sha256": "f737bef5964b896408d3a7e3c3a29f06a229056fce7bd7d1bd4e88e2564e66d8",
        "card-round-0-delivery.jcs": "b5bf394be400536261af55d0675543343d12d348a08d8cb9eecf776e54fe25cf",
        "card-round-0-delivery.json": "568a72fb5e2a517c9fdfbf52e736e7ac1ebe98ad9dd185613c642f89589580de",
        "card-round-0-delivery.sha256": "2f9a40f4713eba7794d23df86d807ccd984095e025309bb26208edfd9aa27e1c",
        "card-round-0-retraction.jcs": "d093c37d2a7f48898fb39e9a57496c1fc670ba6c7e619967fd4ad6380350f529",
        "card-round-0-retraction.json": "55dfef315169977fcdaf2b6d820f6f9f0f4bbb7e45452b7bc9f2d8a6eb341506",
        "card-round-0-retraction.sha256": "de2b47fc368eb2d3926ef9860719ae3ad00d7582295cac938566a5702d012a35",
        "card-round-1-delivery.jcs": "8bac6658aa417c7ab29491fa1d6031929610f11ca211b3a8dd908a5f3cd3727f",
        "card-round-1-delivery.json": "20d5c114c2f8176e8ed3f9d53efb8ee857c6947dc69731dd8cc599124b465fb4",
        "card-round-1-delivery.sha256": "0e289a38ffcba1f235e15c9adf9249ad9e6f7242acc5a1b4cac33f5610f3852b",
        "card-round-1-retraction.jcs": "25d4db01d340d26927a1bbfc51d44c71e44a39f224c103e7102f68f60159429b",
        "card-round-1-retraction.json": "ead96149984f9c51ee9f571d0ddd69610c4654cae1dc458ff8ddea124171fdb2",
        "card-round-1-retraction.sha256": "ec5a6d4cb2faba4681162ad0f468b33fe8270b3c3da64388d53c39c29e9452f2",
        "generate.py": "4d9665148c0ea4a1f4dff02f19b20febe12f02dd9926f851d690e9654bf98ff2",
        "card-consent-delivery.jcs": "1b6b80c075d816302a038c696ce2799916c5d4b00f9101df164e1924f7006ba9",
        "card-consent-delivery.json": "c331ad498f5547fed680d0e714f57b9b05c1730e562956bc6de00e2c032c90cc",
        "card-consent-delivery.sha256": "51a91f565e6bc58921fa82c793511ed768550b834efc07d46608ab5d1f7aa0db",
        "card-secret-use-delivery.jcs": "619168f8e1df4389ea0bf8254fe4c7d91e74d73bee694899a0290cdbde541fac",
        "card-secret-use-delivery.json": "1655dfa6152bd441b1e8174bd68b199acfa89d595ea8f9f39cdc994df42e47bb",
        "card-secret-use-delivery.sha256": "052a57b7d93cb0a5d0603787cd88d753f399126b4caf1f594699e24aa4327b35",
        "card-sandbox-escape-worker-delivery.jcs": "2e2641967e5abd65d46fe53c8204bcc2cb74bf4388db2ac840d24bf2211b811b",
        "card-sandbox-escape-worker-delivery.json": "3349480c9e87b992554e2c456245143e55a6249e7c9660190ce1d91898b340d9",
        "card-sandbox-escape-worker-delivery.sha256": "9919209b893465d34f5af538660cfc1f99dfe5a5ab3747b6b7ca5916bff435ca",
        "card-sandbox-escape-head-delivery.jcs": "68f9b761754a74e83b3b6cb4948842c2b84257e09696827a4db074a3046cd5a8",
        "card-sandbox-escape-head-delivery.json": "5485cfc46fbec93564ed1277eeff9edc07cb441f35540cb16043468ee4a34659",
        "card-sandbox-escape-head-delivery.sha256": "c49827b30194e6d0b095421909bafb0063095b92a6a9302f07fc245be61572cb",
        "card-retraction.jcs": "f00cfbedf11037292e3cf846924c25108e2da891e7abfceea75e5c25754bef95",
        "card-retraction.json": "55e7c0587f448017583f961a58444c85b335ff798653f72c9b5b3429127f9c75",
        "card-retraction.sha256": "f8d769d97ec46c914deab8326a821f4ab15c1a2fca62324697a0a78394f56b12",
        "ask-delivery-no-question.jcs": "f7f75fe594077db9b8ababca63dddbaf9d5ea1b090062cb04d4861f3c0fbce9d",
        "ask-delivery-no-question.json": "9a2cd63f150cacad2564832ec87890a3ea3662326cdd3224e487ebd521a26ecd",
        "ask-delivery-no-question.sha256": "ba01e80340fb45ceb8b9a81d0c3f9b8654a5a4a1fa530e42a6e2016259b31046",
        "ask-delivery-question-cut.jcs": "7e325628edeef3f66530bb8e4f9d510a17212ee91a0a39e1c3b9e1a56bd49916",
        "ask-delivery-question-cut.json": "2342ae60a43a70d1c800c48a8763ba7109553c296c850c8fc58bccc31ad37d6c",
        "ask-delivery-question-cut.sha256": "40868e7f0d345614b8ecd80e2565cb9170fc0cb83c205cbe721b4cea3adccb7b",
        "ask-delivery-question-over-budget.jcs": "dce4339aa95490c444df14b3e0f45ac627f49e7600229a14703fcab7c4e349f1",
        "ask-delivery-question-over-budget.json": "e7bd8792a6ddba789e1314ab08834bfab07c15486babc9fa2262f9cb041ea3e7",
        "ask-delivery-question-over-budget.sha256": "dc4649f3cee77e12585ad5eaa93d5a331ca8ea1c6095a7ea451d05b6dc7e34c3",
        "ask-delivery-question.jcs": "26589aeaabe2c0c60c698ad5ae85b6163749a569a135750ba801f8716dd35853",
        "ask-delivery-question.json": "4e83d13f139042bd48f9340a64c89e17b25b2da7c1857c3ad1b81bfeabe6be80",
        "ask-delivery-question.sha256": "e9a549ac44a12787e429ae448559f2ac352a1e1b111aa6e4effd87e9425efd65",
        "ask-delivery-unresolved.jcs": "d8c77f0878ceca3c58041c4e9ea3138374b18ba964a00068c00f71ef60bb07de",
        "ask-delivery-unresolved.json": "03c797f23984930e20efeaa98a1b394c7fd0b39df471bc573d844f66dc0d4056",
        "ask-delivery-unresolved.sha256": "43a1c2a0285943e11fe437f95a98ec4b56574a9e055d4098952eca98eb6f31ce",
        "ask-delivery.jcs": "e5f3d4a53f4f6281582796c2ecaae37ac239528e76ef45678c58276cab9292d3",
        "ask-delivery.json": "29a0c4c27d3f7293dab169b75c8d67d429a8052a0f027b7a0d43148472228238",
        "ask-delivery.sha256": "fa60ae424a317d15c650b27dd7c7948ebf3c95f9ab4665cc9e5449dc9156bb23",
        "ask-resolved.jcs": "8b4fff467353a91938240e9228e525c69ac82c2d7bacdba16ae54059d9bf549a",
        "ask-resolved.json": "f731cef4222625b8da34ddf3eafa7d318532bcb9e02c1ae974d0e451e7d57558",
        "ask-resolved.sha256": "86f5aa3fda34f24b9bf215f97b92918fafd71fc65b3da5c9bf95a1cf8cc23f91",
        "ask-retraction.jcs": "e8463f67ff5b217ab8702f7c9704e59d39d707b58840b602eafb9028864522c9",
        "ask-retraction.json": "3040ba9a29f981abb6ce7855b8fc004f0d0e2f6fa6ea9f664b38576905de880c",
        "ask-retraction.sha256": "bf7d6d063d9a283c64a815eb6dc26c98b839420208990d77f70a9ffa062a5d05",
        "ask-thread-update.jcs": "40895e3f94b4ec58319ad6e02af0ba6b580b85b51ee8a6af23ceb3dbae7ab854",
        "ask-thread-update.json": "6aece8e773ba4370771d8f5cf85adcfe61afdea74658c51a56b7b928732fb8a5",
        "ask-thread-update.sha256": "cd3113b81045ba46ecc1fa7cef0a54c7c1d496aebc46d91d1666a50b7e7ff048",
        "elicitation-delivery.jcs": "061494a3d1a45bc2b07a84569c6b1e9d3d5cb2cd00c3fb30a3c807ff0c13b9cc",
        "elicitation-delivery.json": "560e1eaf5e5cb3e558c2d8d22884714d0f68127d791e9bbebb4962b3f48a38fe",
        "elicitation-delivery.sha256": "9621c94d13bb15c32f76ab255f0b10d7390ffbf7e22509ab9e6706f9b3c23339",
        "elicitation-retraction.jcs": "bafd5d8983eaceb658af85bb80e4fd963afb7880fdb1a3e5390469028df40364",
        "elicitation-retraction.json": "f07fb48822d080040f92f6db30461991c0b4805b7d734f0add5f26bae7081495",
        "elicitation-retraction.sha256": "643bd995be765b3c9627b31053a167216fd37a47db8eb03f017dd78efc26cc91",
        "room-mention.json": "6d5c337aad2b9ae4119214b9267b5aa4f441d747c356fb244c8f2037b2d1538f",
        "room-mention.jcs": "e93e348ba83dd295037f439121b2a812f153cfd2e1d94df83a507af388fb8c4e",
        "room-mention.sha256": "e97370701ac357a2d40aa950daef7d851d038b34e368fc3b02520b1d0ec830dd",
        "room-mention-floor.json": "eb7a3566bb682758bd5c4c2326709e08fbb97fdabb6c93a2f2b0afbcb83d4761",
        "room-mention-floor.jcs": "e0138b047ea3a8bc161c779cdd0043f69492f1421ed49cf5622c3492dc9549bd",
        "room-mention-floor.sha256": "e56841cbfe30d71d7021e933b840b6fe4173dc1b6ff2c09e777ae4c9a42a6e24",
        "room-mention-unregistered.json": "47170434b040b8597117072650711b3e07f74bede279c4cfc1d3aaf7844ee4a5",
        "room-mention-unregistered.jcs": "f19d1bed83cd31865c967f01f7f345290a57f8bcc199c25c8dbc94e39a3acb06",
        "room-mention-unregistered.sha256": "0502e430cf269b9e480387883f735f8fd22568887fed66e752d8f23c09f5e248",
    ]

    /// The machine ID every sample carries. A real push carries the sending
    /// computer's own ID; the producer's samples use this placeholder.
    static let sampleMachineID = "machine-from-hello"

    static var directory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("push-plaintext-v1", isDirectory: true)
    }

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func notificationID(in plaintext: Data) -> String? {
        let fields = (try? JSONSerialization.jsonObject(with: plaintext)) as? [String: Any]
        return fields?["notificationId"] as? String
    }

    static func sha256(_ name: String) throws -> String {
        SHA256.hash(data: try bytes(name)).map { String(format: "%02x", $0) }.joined()
    }
}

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
