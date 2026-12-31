import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The computer's modules begin to say why something went wrong a second time, as typed `causes` from which an app can make a sentence in the
/// person's language. This app decides by the members that were there before, so an answer means the same with the causes and without them.
struct CausesBesideTests {
    private static func said(_ value: Any) -> String {
        var text = ""
        dump(value, to: &text)
        return text
    }

    /// How the app understands an answer of Automations to a read, a refusal included. The causes that it keeps to say them are left out.
    private enum FlowsAnswer: Equatable { case overview(FlowOverview), details(FlowDetails), refused(FlowCallFailure) }

    private static func flows(_ name: String, _ answer: Any) throws -> FlowsAnswer {
        let isOverview = name.hasPrefix("overview"), method: FedOperation = isOverview ? .flowOverview : .flowDetails
        let whole = answer as? [String: Any]
        let body = whole?["error"] != nil || whole?["result"] != nil ? answer : ["result": answer]
        do {
            let reply = try FedManagementClient.decodeReply(body: CausesBesideTestsHelpers.data(body), method: method.rawValue)
            if isOverview { return try .overview(JSONDecoder().decode(FlowOverview.self, from: reply).mapRows(CausesBesideTestsHelpers.unsaid)) }
            let details = try FlowDetails(reply: reply)
            return .details(FlowDetails(flow: CausesBesideTestsHelpers.unsaid(details.flow), manifest: details.manifest, installs: details.installs,
                                        runs: details.runs.map { run in
                                            var run = run
                                            run.causes = nil
                                            return run
                                        }))
        } catch let error where error.managementCode != nil {
            guard case let .refused(code, _) = FlowCallFailure(error) else { return .refused(FlowCallFailure(error)) }
            return .refused(.refused(code: code))
        }
    }

@Test(arguments: ["phone", "phone-moved", "phone-extra", "catalog-keys", "catalog-connect"])
    func automationsReadTheSame(_ file: String) throws {
        let answers = try CausesBesideTestsHelpers.object("flows-causes-v1/\(file).json")
        var withCauses = 0
        for (name, answer) in answers {
            let answer = (answer as? [String: Any])?["response"] ?? answer, before = CausesBesideTestsHelpers.withoutCauses(answer)
            if try CausesBesideTestsHelpers.data(before) != CausesBesideTestsHelpers.data(answer) { withCauses += 1 }
            #expect(try Self.flows(name, answer) == Self.flows(name, before), "\(name)")
        }
        #expect(withCauses == answers.count)
    }

@Test func theFirstApprovalOfAnAutomationReadsTheSame() throws {
        let answer = try CausesBesideTestsHelpers.json("flows-causes-v1/phone-card.json")
        #expect(try Self.flows("details", answer) == Self.flows("details", CausesBesideTestsHelpers.withoutCauses(answer)))
    }

    /// The recorded answers from before the causes are exactly what stays when they are taken away.
    @Test func onlyTheCausesAreNew() throws {
        let before = try CausesBesideTestsHelpers.object("flows-causes-v1/phone-extra-legacy.json"), now = try CausesBesideTestsHelpers.object("flows-causes-v1/phone-extra.json")
        #expect(Set(before.keys).subtracting(now.keys) == ["details-success"])
        for (name, answer) in now {
            let older = try #require(before[name])
            #expect(try CausesBesideTestsHelpers.data(CausesBesideTestsHelpers.withoutCauses(answer)) == CausesBesideTestsHelpers.data(older), "\(name)")
        }
    }

    /// The changes stand on the snapshot of the older recording, and their checksum counts the causes, too.
    @Test func aWatchOfAutomationsWithCausesBecomesItsList() throws {
        func frame(_ value: Any) throws -> Data {
            FedManagementWatch.normalised(try CausesBesideTestsHelpers.data(value), verbatim: FedManagementClient.verbatimReplyOperations.contains(FedOperation.flowOverviewWatch.rawValue))
        }
        let recorded = try CausesBesideTestsHelpers.object("flows-causes-v1/watch.json")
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
            // The entry keeps its causes to say them, and everything else in it is the same.
            try Self.said(JSONDecoder().decode(QuotaReading.self, from: QuotaPersonSamples.served(CausesBesideTestsHelpers.data(value))).entries.map { entry in
                var entry = entry
                entry.causes = nil
                return entry
            })
        }
        let answer = try CausesBesideTestsHelpers.json("quota-wire-v7/usage-get.json")
        #expect(try CausesBesideTestsHelpers.data(answer) != CausesBesideTestsHelpers.data(CausesBesideTestsHelpers.withoutCauses(answer)))
        #expect(try entries(answer) == entries(CausesBesideTestsHelpers.withoutCauses(answer)))
    }

@Test(arguments: ["error-kind_needed", "error-reset_answer_missing", "error-reset_not_on_plan", "error-reset_refused"])
    func aRefusedResetReadsTheSame(_ file: String) throws {
        struct Refusal: Decodable { let code: String, message: String, detail: FedJSONValue? }
        func outcome(_ value: Any) throws -> SavedResetOutcome {
            let refusal = try JSONDecoder().decode(Refusal.self, from: CausesBesideTestsHelpers.data(value))
            return SavedResetOutcome(failure: FedFailure.moduleError(code: refusal.code, message: refusal.message, detail: refusal.detail))
        }
        let answer = try CausesBesideTestsHelpers.json("quota-wire-v7/\(file).json")
        #expect(try outcome(answer) == outcome(CausesBesideTestsHelpers.withoutCauses(answer)))
    }

@Test func nothingToResetReadsTheSame() throws {
        let answer = try #require(try CausesBesideTestsHelpers.object("quota-wire-v7/nothing-to-reset.json")["result"])
        #expect(try SavedResetOutcome(reply: CausesBesideTestsHelpers.data(answer)) == .nothingToReset)
    }

    // MARK: Model Catalog and the vault

    @Test(arguments: ["refusal-withdrawn", "refusal-first-catalog"])
    func aRefusedModelListReadsTheSame(_ file: String) throws {
        func code(_ value: Any) throws -> String? {
            do { _ = try PlanPrices.decode(CausesBesideTestsHelpers.data(value)); return nil } catch { return error.managementCode }
        }
        let answer = try CausesBesideTestsHelpers.json("catalog-causes-v1/\(file).json")
        #expect(try code(answer) == code(CausesBesideTestsHelpers.withoutCauses(answer)))
        #expect(try code(answer) == (answer as? [String: Any])?["code"] as? String)
    }

@Test(arguments: ["placeholder_text", "too_short", "unsendable_character"])
    func aKeyThatTheVaultCannotUseReadsTheSame(_ reason: String) throws {
        func refusal(_ version: String) throws -> SecretRefusal? {
            let reply = try #require(try CausesBesideTestsHelpers.object("vault-causes-v1-pretag2/\(version)/vectors/secret-key-unusable-v1/deposit.\(reason).json")["reply"] as? [String: Any])
            let result = try #require(reply["result"])
            return SecretRefusal(reply: try CausesBesideTestsHelpers.data(result))
        }
        var now = try #require(try refusal("next"))
        #expect(now.causes != nil)
        // The page says the reason. All that the app decides by is the same without it.
        now.causes = nil
        #expect(try now == refusal("0.7.0"))
    }

    /// Magic Context's refused reads. A refusal that had no detail now has one with nothing but the causes in it.
    @Test func magicContextReadsTheSame() throws {
        let folder = CausesBesideTestsHelpers.fixtures.appendingPathComponent("mc-causes-v1")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") && !["steps.json", "causes-magic-context.json"].contains($0) }
        #expect(files.count == 14)
        func refusal(_ response: Any, _ method: String) throws -> [String] {
            do {
                _ = try FedManagementClient.decodeReply(body: CausesBesideTestsHelpers.data(response), method: method)
                return ["not refused"]
            } catch let error where error.managementCode != nil {
                return [error.managementCode ?? "", "\(MagicContextReads.waitsForNextMessage(error)) \(SessionContextReads.isLasting(error))"]
            }
        }
        for file in files {
            let recorded = try CausesBesideTestsHelpers.object("mc-causes-v1/\(file)"), response = try #require(recorded["response"] as? [String: Any])
            let method = try #require((recorded["request"] as? [String: Any])?["method"] as? String), detail = (response["error"] as? [String: Any])?["detail"] as? [String: Any]
            #expect(detail?["causes"] != nil, "\(file)")
            #expect(try refusal(response, method) == refusal(CausesBesideTestsHelpers.withoutCauses(response), method), "\(file)")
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
                    let exchange = try CausesBesideTestsHelpers.object("voice-causes-v1-pretag/\(side)/\(folder)/\(file).json")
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
            _ = try FedManagementClient.decodeReply(body: CausesBesideTestsHelpers.data(["error": answer]), method: method)
            throw FixtureError.notRefused
        } catch let error where error.managementCode != nil {
            // Each refusal keeps its reason to say it, and everything else in it is the same.
            var voices = [VoiceTranscriber.refusal(from: error), VoiceRefusal.decode(answer)]
            var calls = [RealtimeRefusal.from(error), RealtimeRefusal.decode(answer)]
            for index in voices.indices { voices[index]?.told = nil }
            for index in calls.indices { calls[index]?.told = nil }
            return said([voices as Any, calls as Any])
        }
    }

    /// A settings card that says who changed what, and what its two answers do. This app has its own words for both answers, so nothing changes.
    @Test func aSettingsCardWithItsAuthorsReadsTheSame() throws {
        var compared = 0
        for file in ["two-changes", "a-change-without-authors"] {
            let reads = try #require(try CausesBesideTestsHelpers.object("config-plan-authors-v1/\(file).json")["operator_reads"] as? [[String: Any]])
            for read in reads where read["route"] as? String == "phone" {
                let result = (read["reply"] as? [String: Any])?["result"] as? [String: Any]
                let card = try #require((result?["records"] as? [[String: Any]])?.first ?? result ?? (read["item"] as? [String: Any])?["card"] as? [String: Any])
                #expect(card["changedBy"] != nil)
                let new = try ElicitationRecord(wire: card), old = try ElicitationRecord(wire: card.filter { !["changedBy", "answerNote"].contains($0.key) })
                #expect(new == old && new.isConfigPlan)
                compared += 1
            }
        }
        #expect(compared == 6)
    }

    /// Routing's reason beside an empty model list, and in a refusal that says when to ask again.
    @Test func routingReadsTheSame() throws {
        let folder = "route-open-causes-v1-preview"
        for file in ["05-picker-withheld", "06-picker-pending", "07-picker-login", "08-picker-settings"] {
            let sides = try ["old", "new"].map { side in
                try HeadChoicesReply.decode(CausesBesideTestsHelpers.data(#require(CausesBesideTestsHelpers.object("\(folder)/\(file).\(side).json")["result"])))
            }
            #expect(sides[0] == sides[1] && sides[0].models.isEmpty && sides[0].empty != nil, "\(file)")
        }
        let sides = try ["old", "new"].map { side in
            let refusal = try CausesBesideTestsHelpers.object("\(folder)/09-media-start.\(side).json")
            var read = try #require(VoiceRefusal.decode(refusal))
            read.told = nil
            return read
        }
        #expect(sides[0] == sides[1] && sides[0].code == "routing_not_ready" && sides[0].retryAfterMs == 1_000)
    }

    /// A voice message that fails after it was taken, and a call that the computer ends. What the app does with it stays the same, and only its
    /// sentences have more to say.
    @Test func whatFailsLaterInVoiceAndMediaReadsTheSame() throws {
        let folder = "voice-failures-v1-pretag"
        for file in ["phone-voice-message/status_failed", "desktop-voice-message/status_failed", "local-speech-v1/status_language_not_supported",
                     "local-speech-v1/status_model_not_installed"] {
            let sides = try ["before", "after"].map { side in
                let answer = try #require(try CausesBesideTestsHelpers.object("\(folder)/\(side)/samples/\(file).json")["answer"] as? [String: Any])
                return try VoiceWire.jobStatus(CausesBesideTestsHelpers.data(#require(answer["result"])))
            }
            guard case let .failed(code, reason, language, nothing) = sides[0], case let .failed(newCode, newReason, newLanguage, told) = sides[1] else {
                Issue.record("\(file) isn't a failure")
                continue
            }
            #expect(code == newCode && reason == newReason && language == newLanguage && nothing == nil, "\(file)")
            #expect(told?.module == VoiceWire.mediaModule, "\(file)")
        }
        for file in ["phone-gemini-live-v1/watch_ended_spend_limit_reached", "catalog-trust-v1/gemini-call-ended", "catalog-trust-v1/gpt-live-call-ended",
                     "spend-limit-v1.1/call-ended"] {
            let sides = try ["before", "after"].map { side in
                let sample = try CausesBesideTestsHelpers.object("\(folder)/\(side)/samples/\(file).json")
                let event = try #require(sample["event"] as? [String: Any] ?? sample["answer"] as? [String: Any]), call = try #require(event["call_id"] as? String)
                #expect((event["causes"] != nil) == (side == "after"), "\(file)")
                let data = try CausesBesideTestsHelpers.data(event)
                guard case let .ended(gemini, geminiTold) = try GeminiCallWire.watchEvent(data, callID: call),
                      case let .ended(other, told) = try CallWire.watchEvent(data, callID: call) else {
                    Issue.record("\(file) isn't an end")
                    return [VoiceServiceCause?]()
                }
                #expect((geminiTold != nil) == (side == "after") && geminiTold == told, "\(file)")
                return [gemini, other]
            }
            #expect(sides[0] == sides[1], "\(file)")
        }
    }

    /// Approvals passes a module's own reasons on beside the outcome of a removal, and beside the state of a list that it couldn't read.
    @MainActor @Test func removalsAndListsOfPermissionsReadTheSame() async throws {
        let folder = "causes-cingulate-v1", cases = try #require(try CausesBesideTestsHelpers.json("\(folder)/module-removals.json") as? [[String: Any]])
        let read: [String: PermissionRevokeOutcome] = [
            "refused": .refused(code: "store_error"), "refused_and_stored": .pending(message: nil),
            "save_unconfirmed": .pending(message: "An email is already with Apple Mail."), "revoked": .revoked,
            "catching_up": .refused(code: "permissions_unavailable"), "catching_up_and_stored": .pending(message: nil),
        ]
        #expect(Set(cases.compactMap { $0["case"] as? String }) == Set(read.keys))
        for exchange in cases {
            let name = try #require(exchange["case"] as? String), reply = try #require(exchange["reply"])
            #expect(((reply as? [String: Any])?["result"] as? [String: Any])?["causes"] != nil)
            for answer in [reply, CausesBesideTestsHelpers.withoutCauses(reply)] {
                let body = try FedManagementClient.decodeReply(body: CausesBesideTestsHelpers.data(answer), method: FedOperation.permissionsRevoke.rawValue)
                #expect(try PermissionsReplyParser.revokeOutcome(from: body) == read[name], "\(name)")
            }
        }

        let list = try #require(try CausesBesideTestsHelpers.object("\(folder)/module-list-unread.json")["reply"])
        var titles: [[String]] = []
        let now = Date(timeIntervalSince1970: 1_060)
        for answer in [list, CausesBesideTestsHelpers.withoutCauses(list)] {
            let body = try FedManagementClient.decodeReply(body: CausesBesideTestsHelpers.data(answer), method: FedOperation.permissionsListAll.rawValue)
            let input = await PermissionsDesignFixture.recorded(body, now: now)
            let page = try #require(input.driver.page())
            #expect(page.holders.isEmpty)
            #expect(input.hands.said.unexpected == 0)
            titles.append(page.notes.map { PermissionSays(now: now)($0.title).text })
        }
        // The person never reads the id of a service that this app has no name for.
        #expect(titles == .init(repeating: ["Couldn’t read what Unnamed service allows on Studio, so it may be missing here."], count: 2))
    }

    /// What the app does after a refusal of Approvals depends on its code alone.
    @Test(arguments: ["app_too_old", "database_damaged", "database_foreign", "database_in_use", "database_newer", "database_unavailable", "disk_full",
                      "modules_unknown", "not_verified", "permission_too_large", "too_many_permissions"])
    func refusalsOfApprovalsKeepTheirCode(_ file: String) throws {
        let refusal = try CausesBesideTestsHelpers.object("causes-cingulate-v1/\(file).json")
        #expect((refusal["detail"] as? [String: Any])?["causes"] != nil)
        do {
            _ = try FedManagementClient.decodeReply(body: CausesBesideTestsHelpers.data(["error": refusal]), method: FedOperation.permissionsListAll.rawValue)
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
