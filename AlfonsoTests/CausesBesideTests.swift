import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The computer's modules begin to say why something went wrong a second time, as typed `causes` from which an app can make a sentence in the
/// person's language. This app decides by the members that were there before, so an answer means the same with the causes and without them.
struct CausesBesideTests {
    private static let fixtures = SignedSample.fixtures

    private static func json(_ file: String) throws -> Any { try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent(file))) }
    private static func object(_ file: String) throws -> [String: Any] { try #require(try json(file) as? [String: Any], "\(file)") }
    private static func data(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]) }

    /// The same answer as an older module gives it. A `detail` that held nothing but causes wasn't there.
    private static func withoutCauses(_ value: Any) -> Any {
        if let list = value as? [Any] { return list.map(withoutCauses) }
        guard let object = value as? [String: Any] else { return value }
        var kept = object.filter { $0.key != "causes" }.mapValues(withoutCauses)
        if object["causes"] == nil, let detail = kept["detail"] as? [String: Any], detail.isEmpty, (object["detail"] as? [String: Any])?["causes"] != nil {
            kept["detail"] = nil
        }
        return kept
    }

    private static func said(_ value: Any) -> String {
        var text = ""
        dump(value, to: &text)
        return text
    }

    /// How the app understands an answer of Automations to a read, a refusal included.
    private enum FlowsAnswer: Equatable { case overview(FlowOverview), details(FlowDetails), refused(FlowCallFailure) }

    private static func flows(_ name: String, _ answer: Any) throws -> FlowsAnswer {
        let isOverview = name.hasPrefix("overview"), method: FedOperation = isOverview ? .flowOverview : .flowDetails
        let whole = answer as? [String: Any]
        let body = whole?["error"] != nil || whole?["result"] != nil ? answer : ["result": answer]
        do {
            let reply = try FedManagementClient.decodeReply(body: data(body), method: method.rawValue)
            return try isOverview ? .overview(JSONDecoder().decode(FlowOverview.self, from: reply)) : .details(FlowDetails(reply: reply))
        } catch let error where error.managementCode != nil {
            return .refused(FlowCallFailure(error))
        }
    }

    @Test(arguments: ["phone", "phone-moved", "phone-extra", "catalog-keys", "catalog-connect"])
    func automationsReadTheSame(_ file: String) throws {
        let answers = try Self.object("flows-causes-v1-pretag2/\(file).json")
        var withCauses = 0
        for (name, answer) in answers {
            let answer = (answer as? [String: Any])?["response"] ?? answer, before = Self.withoutCauses(answer)
            if try Self.data(before) != Self.data(answer) { withCauses += 1 }
            #expect(try Self.flows(name, answer) == Self.flows(name, before), "\(name)")
        }
        #expect(withCauses == answers.count)
    }

    @Test func theFirstApprovalOfAnAutomationReadsTheSame() throws {
        let answer = try Self.json("flows-causes-v1-pretag2/phone-card.json")
        #expect(try Self.flows("details", answer) == Self.flows("details", Self.withoutCauses(answer)))
    }

    /// The recorded answers from before the causes are exactly what stays when they are taken away.
    @Test func onlyTheCausesAreNew() throws {
        let before = try Self.object("flows-causes-v1-pretag2/phone-extra-legacy.json"), now = try Self.object("flows-causes-v1-pretag2/phone-extra.json")
        #expect(Set(before.keys).subtracting(now.keys) == ["details-success"])
        for (name, answer) in now {
            let older = try #require(before[name])
            #expect(try Self.data(Self.withoutCauses(answer)) == Self.data(older), "\(name)")
        }
    }

    /// The changes stand on the snapshot of the older recording, and their checksum counts the causes, too.
    @Test func aWatchOfAutomationsWithCausesBecomesItsList() throws {
        func frame(_ value: Any) throws -> Data {
            FedManagementWatch.normalised(try Self.data(value), verbatim: FedManagementClient.verbatimReplyOperations.contains(FedOperation.flowOverviewWatch.rawValue))
        }
        let recorded = try Self.object("flows-causes-v1-pretag2/watch.json")
        var state = FlowWatchState(), fresh = FlowWatchState()
        _ = try state.receive(FlowWatchFrames.first())
        let changes = try #require(recorded["changes"]), snapshot = try #require(recorded["snapshot"])
        guard case let .show(changed, _) = try state.receive(frame(changes)), case let .show(whole, _) = try fresh.receive(frame(snapshot)) else {
            return #expect(Bool(false), "the watch didn't become a list")
        }
        #expect(changed.flows == whole.flows)
        #expect(whole.flows.contains { $0.lastRun?.outcome == "failed" })
        let ended = try #require(recorded["error"] as? [String: Any])
        #expect(ended["code"] as? String == "internal")
    }

    // MARK: Usage Limits

    @Test func usageReadsTheSame() throws {
        func entries(_ value: Any) throws -> String {
            try Self.said(JSONDecoder().decode(QuotaReading.self, from: QuotaPersonSamples.served(Self.data(value))).entries)
        }
        let answer = try Self.json("quota-wire-v7-pretag/usage-get.json")
        #expect(try Self.data(answer) != Self.data(Self.withoutCauses(answer)))
        #expect(try entries(answer) == entries(Self.withoutCauses(answer)))
    }

    @Test(arguments: ["error-kind_needed", "error-reset_answer_missing", "error-reset_refused"])
    func aRefusedResetReadsTheSame(_ file: String) throws {
        struct Refusal: Decodable { let code: String, message: String, detail: FedJSONValue? }
        func outcome(_ value: Any) throws -> SavedResetOutcome {
            let refusal = try JSONDecoder().decode(Refusal.self, from: Self.data(value))
            return SavedResetOutcome(failure: FedFailure.moduleError(code: refusal.code, message: refusal.message, detail: refusal.detail))
        }
        let answer = try Self.json("quota-wire-v7-pretag/\(file).json")
        #expect(try outcome(answer) == outcome(Self.withoutCauses(answer)))
    }

    @Test func nothingToResetReadsTheSame() throws {
        let answer = try #require(try Self.object("quota-wire-v7-pretag/nothing-to-reset.json")["result"])
        #expect(try SavedResetOutcome(reply: Self.data(answer)) == .nothingToReset)
    }

    // MARK: Model Catalog and the vault

    @Test(arguments: ["refusal-withdrawn", "refusal-first-catalog"])
    func aRefusedModelListReadsTheSame(_ file: String) throws {
        func code(_ value: Any) throws -> String? {
            do { _ = try PlanPrices.decode(Self.data(value)); return nil } catch { return error.managementCode }
        }
        let answer = try Self.json("catalog-causes-v1-pretag/\(file).json")
        #expect(try code(answer) == code(Self.withoutCauses(answer)))
        #expect(try code(answer) == (answer as? [String: Any])?["code"] as? String)
    }

    @Test(arguments: ["placeholder_text", "too_short", "unsendable_character"])
    func aKeyThatTheVaultCannotUseReadsTheSame(_ reason: String) throws {
        func refusal(_ version: String) throws -> SecretRefusal? {
            let reply = try #require(try Self.object("vault-causes-v1-pretag2/\(version)/vectors/secret-key-unusable-v1/deposit.\(reason).json")["reply"] as? [String: Any])
            let result = try #require(reply["result"])
            return SecretRefusal(reply: try Self.data(result))
        }
        let now = try #require(try refusal("next"))
        #expect(try now == refusal("0.7.0"))
    }

    /// Magic Context's refused reads. A refusal that had no detail now has one with nothing but the causes in it.
    @Test func magicContextReadsTheSame() throws {
        let folder = Self.fixtures.appendingPathComponent("mc-causes-v1-pretag")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") && !["steps.json", "causes-magic-context.json"].contains($0) }
        #expect(files.count == 14)
        func refusal(_ response: Any, _ method: String) throws -> [String] {
            do {
                _ = try FedManagementClient.decodeReply(body: Self.data(response), method: method)
                return ["not refused"]
            } catch let error where error.managementCode != nil {
                return [error.managementCode ?? "", "\(MagicContextReads.waitsForNextMessage(error)) \(SessionContextReads.isLasting(error))"]
            }
        }
        for file in files {
            let recorded = try Self.object("mc-causes-v1-pretag/\(file)"), response = try #require(recorded["response"] as? [String: Any])
            let method = try #require((recorded["request"] as? [String: Any])?["method"] as? String), detail = (response["error"] as? [String: Any])?["detail"] as? [String: Any]
            #expect(detail?["causes"] != nil, "\(file)")
            #expect(try refusal(response, method) == refusal(Self.withoutCauses(response), method), "\(file)")
        }
    }

    /// Voice and Media's refusals of a recorded voice message and of a call.
    @Test func voiceAndMediaReadTheSame() throws {
        var compared = 0
        for (folder, files) in [
            "phone-voice-message": ["submit_missing_decision", "submit_privacy_local_only", "submit_input_too_large", "submit_routing_refused"],
            "phone-gpt-live-v1": ["call_started_refused", "token_offer_invalid", "token_protocol_unsupported", "call_ended_video_other_protocol"],
            "phone-gemini-live-v1": ["token_protocol_unsupported", "token_protocols_omitted"],
        ] {
            for file in files {
                let sides = try ["before", "after"].map { side in
                    let exchange = try Self.object("voice-causes-v1-pretag/\(side)/\(folder)/\(file).json")
                    #expect(exchange["frame"] as? String == "error")
                    let answer = try #require(exchange["answer"] as? [String: Any]), method = try #require((exchange["request"] as? [String: Any])?["method"] as? String)
                    let hasCauses = (answer["detail"] as? [String: Any])?["causes"] != nil
                    #expect(hasCauses == (side == "after"))
                    return try Self.voice(answer, method: method)
                }
                #expect(sides[0] == sides[1], "\(folder)/\(file)")
                compared += 1
            }
        }
        #expect(compared == 10)
    }

    private static func voice(_ answer: [String: Any], method: String) throws -> String {
        do {
            _ = try FedManagementClient.decodeReply(body: data(["error": answer]), method: method)
            throw FixtureError.notRefused
        } catch let error where error.managementCode != nil {
            return said([VoiceTranscriber.refusal(from: error) as Any, RealtimeRefusal.from(error) as Any, RealtimeRefusal.decode(answer) as Any,
                         VoiceRefusal.decode(answer) as Any])
        }
    }

    /// Approvals passes a module's own reasons on beside the outcome of a removal, and beside the state of a list that it couldn't read.
    @Test func removalsAndListsOfPermissionsReadTheSame() throws {
        let folder = "causes-cingulate-v1-pretag", cases = try #require(try Self.json("\(folder)/module-removals.json") as? [[String: Any]])
        let read: [String: PermissionRevokeOutcome] = [
            "refused": .refused(code: "store_error"), "refused_and_stored": .pending(message: nil),
            "save_unconfirmed": .pending(message: "An email is already with Apple Mail."), "revoked": .revoked,
        ]
        #expect(Set(cases.compactMap { $0["case"] as? String }) == Set(read.keys))
        for exchange in cases {
            let name = try #require(exchange["case"] as? String), reply = try #require(exchange["reply"])
            #expect(((reply as? [String: Any])?["result"] as? [String: Any])?["causes"] != nil)
            for answer in [reply, Self.withoutCauses(reply)] {
                let body = try FedManagementClient.decodeReply(body: Self.data(answer), method: FedOperation.permissionsRevoke.rawValue)
                #expect(try PermissionsReplyParser.revokeOutcome(from: body) == read[name], "\(name)")
            }
        }

        let list = try #require(try Self.object("\(folder)/module-list-unread.json")["reply"])
        for answer in [list, Self.withoutCauses(list)] {
            let body = try FedManagementClient.decodeReply(body: Self.data(answer), method: FedOperation.permissionsListAll.rawValue)
            guard case let .inventory(_, modules, _) = try PermissionsReplyParser.listReply(from: body) else { throw FixtureError.notRefused }
            #expect(modules.map(\.module) == ["example-module", "other-module"])
            #expect(modules.map(\.state) == [.unreadable(.unreachable), .listed(grants: [], unreadableRows: 0)])
        }
    }

    /// What the app does after a refusal of Approvals depends on its code alone.
    @Test(arguments: ["app_too_old", "database_damaged", "database_foreign", "database_in_use", "database_newer", "database_unavailable", "disk_full",
                      "modules_unknown", "not_verified", "permission_too_large", "too_many_permissions"])
    func refusalsOfApprovalsKeepTheirCode(_ file: String) throws {
        let refusal = try Self.object("causes-cingulate-v1-pretag/\(file).json")
        #expect((refusal["detail"] as? [String: Any])?["causes"] != nil)
        do {
            _ = try FedManagementClient.decodeReply(body: Self.data(["error": refusal]), method: FedOperation.permissionsListAll.rawValue)
            throw FixtureError.notRefused
        } catch let error where error.managementCode != nil {
            #expect(error.managementCode == refusal["code"] as? String)
        }
    }

    private enum FixtureError: Error { case notRefused }
}

enum FlowWatchFrames {
    /// The first frame of the recorded watch, as the connection hands it over.
    static func first() throws -> Data {
        FedManagementWatch.normalised(try FlowSamples.data("snapshot.json", in: FlowSamples.watch), verbatim: FedManagementClient.verbatimReplyOperations
            .contains(FedOperation.flowOverviewWatch.rawValue))
    }
}
