import CryptoKit
import Foundation
import Testing
@testable import Alfonso
import SubcFed

/// The vault's `manage-phone-v1.1` samples, copied byte for
/// byte into `Fixtures/manage-phone-v1` with their `SHA256SUMS`.
/// Every recorded reply goes
/// through `FedManagementClient.decodeReply`, the path a live reply takes,
/// and then through the Sign-ins & keys decoders; every request is built by
/// the production builders and compared with the recorded one.
enum ManageSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/manage-phone-v1")

    struct Case {
        let operation: String
        let group: String
        let name: String
        let params: [String: Any]
        let reply: [String: Any]
        let confirm: [String: Any]?
    }

    static func root() throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
    }

    /// The reply body as the transport hands it to a caller.
    static func body(_ reply: [String: Any], method: String) throws -> Data {
        let frame = try #require(reply["body"])
        return try FedManagementClient.decodeReply(body: json(frame), method: method)
    }

    static func listBody() throws -> Data {
        let list = try #require(try root()["connectors_list"] as? [String: Any])
        let reply = try #require(list["reply"] as? [String: Any])
        return try body(reply, method: FedOperation.connectorsList.rawValue)
    }

    static func list() throws -> SignInList { try SignInList.decode(listBody()) }

    static func row(_ id: String) throws -> SignInRow {
        try #require(try list().rows.first { $0.id == id })
    }

    static func cases() throws -> [Case] {
        let ops = try #require(try root()["ops"] as? [String: [String: [String: [String: Any]]]])
        var cases: [Case] = []
        for (operation, groups) in ops.sorted(by: { $0.key < $1.key }) {
            for (group, named) in groups.sorted(by: { $0.key < $1.key }) {
                for (name, recorded) in named.sorted(by: { $0.key < $1.key }) {
                    let request = try #require(recorded["request"] as? [String: Any])
                    #expect(request["method"] as? String == operation)
                    cases.append(Case(operation: operation, group: group, name: name,
                                      params: try #require(request["params"] as? [String: Any]),
                                      reply: try #require(recorded["reply"] as? [String: Any]),
                                      confirm: recorded["confirm"] as? [String: Any]))
                }
            }
        }
        return cases
    }

    static func recorded(_ operation: FedOperation, _ group: String, _ name: String) throws -> Case {
        try #require(try cases().first { $0.operation == operation.rawValue && $0.group == group && $0.name == name })
    }

    /// The bytes the transport would send for `change`.
    static func sent(_ change: SignInChange) throws -> NSDictionary {
        let body = try FedManagementClient.wireParams(change.params, harness: "unused", sessionID: "unused",
                                                      callerDirectory: "/unused", method: change.method).jsonData()
        return try #require(try JSONSerialization.jsonObject(with: body) as? NSDictionary)
    }
}

@Suite struct SignInsWireTests {
    @Test func theSamplesMatchTheirSums() throws {
        let sums = try String(contentsOf: ManageSamples.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = sums.split(separator: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true) }
        #expect(lines.count == 2)
        for line in lines {
            try #require(line.count == 2)
            let data = try Data(contentsOf: ManageSamples.folder.appendingPathComponent(String(line[1])))
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(digest == String(line[0]), "\(line[1])")
        }
    }

    @Test func everyOperationIsRoutedToTheVaultAndSentAsBuilt() {
        #expect(SignInsWire.operations.count == 12)
        for method in SignInsWire.operations {
            let module = method == FedOperation.planPrices.rawValue ? "fusiform" : "claustrum"
            #expect(FedManagementClient.moduleOverrides[method] == module, "\(method)")
            #expect(FedManagementClient.verbatimReplyOperations.contains(method), "\(method)")
            #expect(FedManagementClient.identityFreeOperations.contains(method), "\(method)")
        }
        #expect(FedOperation.connectorsList.schedulesAsRead && FedOperation.planPrices.schedulesAsRead)
        for operation in SignInsWire.changes { #expect(operation.isMutation, "\(operation)") }
    }

    @Test func theRecordedManifestNamesTheEightChanges() throws {
        let manifest = try #require(try ManageSamples.root()["manifest"] as? [[String: Any]])
        #expect(Set(manifest.compactMap { $0["name"] as? String }) == Set(SignInsWire.changes.map(\.rawValue)))
    }

    @Test func theListRequestIsEmptyAndEveryRecordedRowReads() throws {
        let recorded = try #require(try ManageSamples.root()["connectors_list"] as? [String: Any])
        let request = try #require(recorded["request"] as? [String: Any])
        #expect(request["method"] as? String == FedOperation.connectorsList.rawValue)
        #expect((request["params"] as? NSDictionary) == NSDictionary())
        let sent = try FedManagementClient.wireParams([:], harness: "h", sessionID: "s", callerDirectory: "/",
                                                      method: FedOperation.connectorsList.rawValue).jsonData()
        #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == NSDictionary())

        let list = try ManageSamples.list()
        #expect(list.unreadable == 0)
        #expect(list.rows.count == 9)
        #expect(list.computer == "fed-computer:9a2db2e23f1504cd056606553ac049c5")
        #expect(list.rows.map(\.id) == [
            "antigravity:google:manage-condition", "apikey:active", "apikey:anthropic:manage-unpriced", "apikey:dead",
            "apikey:openai:manage-fixture", "apikey:openai:manage-synced", "apikey:sync-listing",
            "oauth:anthropic:manage-copy",
            "oauth:anthropic:manage-imac",
        ])
        // Rows nothing names keep their id as their name, as Desktop shows them.
        #expect(list.rows.filter { $0.name == $0.id }.map(\.id) == ["apikey:active", "apikey:dead", "apikey:sync-listing"])
    }

    @Test func rowsKeepEveryWireWordTheyCarry() throws {
        let fixture = try ManageSamples.row("apikey:openai:manage-fixture")
        #expect(fixture.kindValue == .apiKey)
        #expect(fixture.group == .aiModels)
        #expect(fixture.providerID == "openai")
        #expect(fixture.chargeBasisValue == .coveredByPlan)
        #expect(fixture.chargeBasisIsChosen == false)
        #expect(fixture.plan == SignInRow.Plan(name: "Plus", source: "operator", tier: "plus"))
        #expect(fixture.permissions == [.init(id: "cg_41176634aed4ee97c861899d4b0aa0f75ac4b54512f3ea80510b0afd9f24a259",
                                              label: "plexus")])
        #expect(fixture.sync == nil && fixture.reviewedVersions == nil && fixture.allowance == nil)

        // An unpriced plan leaves the charge basis out entirely.
        let unpriced = try ManageSamples.row("apikey:anthropic:manage-unpriced")
        #expect(unpriced.chargeBasis == nil && unpriced.chargeBasisSource == nil && unpriced.chargeBasisValue == nil)
        #expect(SignInsWords.cost(unpriced.chargeBasisValue, chosen: unpriced.chargeBasisIsChosen) == "Unknown")

        let copy = try ManageSamples.row("oauth:anthropic:manage-copy")
        #expect(copy.isCopy && copy.homeComputer == "fed-computer:0123456789abcdef0123456789abcdef")
        #expect(copy.kindValue == .account && copy.homeCheck == "unknown" && copy.sync == nil)

        #expect(try ManageSamples.row("apikey:dead").stateValue == .keyRefused)
        let held = try ManageSamples.row("antigravity:google:manage-condition")
        #expect(held.conditionReason == .verificationRequired && held.group == .aiModels)
        #expect(held.name == "Antigravity" && held.providerID == "google")

        let conflict = try #require(try ManageSamples.row("apikey:sync-listing").conflict)
        #expect(conflict.map(\.itemID) == ["11111111111111111111111111111111", "22222222222222222222222222222222"])
        #expect(conflict.map(\.inUse) == [true, false])
    }

    @Test func aNewWireWordStaysReadable() throws {
        let row = Data(#"{"rows":[{"id":"x","incarnation":"i","kind":"passkey","name":"X","status":{"state":"resting"},"category":"games","charge_basis":"barter","condition":{"reason":"moon"}}]}"#.utf8)
        let list = try SignInList.decode(row)
        let only = try #require(list.rows.first)
        #expect(only.kindValue == .other("passkey") && only.stateValue == .other("resting"))
        #expect(only.group == .other && only.chargeBasisValue == .other("barter") && only.conditionReason == .other("moon"))
        // A row missing what every row needs costs only that row.
        let mixed = Data(#"{"rows":[{"id":"x"},{"id":"y","incarnation":"i","kind":"account","name":"Y","status":{"state":"ok"}}]}"#.utf8)
        let read = try SignInList.decode(mixed)
        #expect(read.rows.map(\.id) == ["y"] && read.unreadable == 1)
    }

    @Test(arguments: [
        ("success", Optional("subscription_included")), ("success.careful", Optional("subscription_included")),
        ("success.metered", Optional("metered_api")), ("success.allowance", Optional("metered_api")),
        ("success.cleared", nil), ("success.synced", Optional("subscription_included")),
    ])
    func aCostChangeReadsTheRecordedBasis(_ name: String, _ basis: String?) throws {
        let recorded = try ManageSamples.recorded(.manageSetChargeBasis, "success", name)
        let body = try ManageSamples.body(recorded.reply, method: recorded.operation)
        #expect(try JSONDecoder().decode(SignInReplies.SetChargeBasis.self, from: body).chargeBasis == basis)
        #expect(SignInsClient.result(body, for: .manageSetChargeBasis) == .done)
    }

    @Test func theListingKeepsBothCandidatesWithTheirOwnersDatesAndVersions() throws {
        let row = try ManageSamples.row("apikey:sync-listing")
        let candidates = try #require(row.conflict)
        #expect(row.sync == candidates)
        #expect(candidates.map(\.itemID) == ["11111111111111111111111111111111", "22222222222222222222222222222222"])
        #expect(candidates.map(\.version) == [1, 1])
        #expect(candidates.map(\.owner) == ["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"])
        #expect(candidates.map(\.createdAtMs) == [1_700_000_000_000, 1_700_000_001_000])
        #expect(candidates.map(\.inUse) == [true, false])
    }

    /// The phone route labels each permission in `permission_labels`, in
    /// `permissions` order. A labelled permission is listed under "Access you
    /// gave"; one with no label never is, since the page never shows a grant id.
    @Test func onlyALabelledPermissionIsListed() throws {
        let recorded = try ManageSamples.row("apikey:openai:manage-fixture")
        let page = SignInsPresentation.page(recorded, computer: "Work MacBook", home: nil, offered: Set(SignInsWire.changes))
        #expect(page.access == [.init(grantID: "cg_41176634aed4ee97c861899d4b0aa0f75ac4b54512f3ea80510b0afd9f24a259",
                                      label: "plexus")])
        let bytes = Data(#"{"rows":[{"id":"oauth:openai:p","incarnation":"i","kind":"account","name":"ChatGPT","status":{"state":"ok"},"permissions":["cg_bare","cg_named"],"permission_labels":[{"id":"cg_named","label":"ChatGPT sign-in plugin for OpenCode"}]}]}"#.utf8)
        let row = try #require(try SignInList.decode(bytes).rows.first)
        #expect(SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: Set(SignInsWire.changes)).access
            == [.init(grantID: "cg_named", label: "ChatGPT sign-in plugin for OpenCode")])
    }

    /// The vault's `charge-allowance-v1` samples, pinned in `project.yml` and
    /// copied byte for byte into `Fixtures/charge-allowance-v1`. Its
    /// `admin.json` holds the `connectors.list` row the vault served after a
    /// person set a monthly allowance; that row goes through the production
    /// decoder and drives the cost sheet's warning.
    @Test func aRowsAllowanceIsReadAndWarnedAbout() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/charge-allowance-v1")
        let admin = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: folder.appendingPathComponent("admin.json"))) as? [String: Any])
        let recorded = try #require(admin["connectors_list_row"])
        let row = try #require(try SignInList.decode(ManageSamples.json(["rows": [recorded]])).rows.first)
        #expect(row.id == "apikey:openai:charge-basis-sample")
        #expect(row.allowance == SignInAllowance(amount: "1000", unit: "request"))
        #expect(row.chargeBasisValue == .payPerUse)
        // The vault marks the person's own choice `override`, so the sheet
        // opens on pay per use rather than on the default.
        #expect(row.chargeBasisIsChosen)
        #expect(SignInCostChoice.current(row) == .payPerUse)
        #expect(row.chargeBasisSource == "override")
        let page = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: [.manageSetChargeBasis])
        #expect(page.facts.last == .init(label: "Cost", value: "Pay per use", opens: .cost))
        let warning = "Saving removes the monthly allowance of 1,000 requests."
        #expect(SignInCostChoice.coveredByPlan.warning(on: row) == warning)
        #expect(SignInCostChoice.useTheDefault.warning(on: row) == warning)
        #expect(SignInCostChoice.payPerUse.warning(on: row) == nil)
        let none = try ManageSamples.row("apikey:openai:manage-fixture")
        #expect(SignInCostChoice.coveredByPlan.warning(on: none) == nil)
    }

    /// Desktop's allowance words: US dollars in whole cents with grouped
    /// digits; any other unit as the grouped amount and the unit's name,
    /// singular only for exactly one; a unit this build doesn't name as the
    /// vault wrote it, with no plural.
    @Test func anAllowanceIsWordedLikeDesktop() {
        func warning(_ amount: String, _ unit: String) -> String {
            SignInsWords.removesAllowance(SignInAllowance(amount: amount, unit: unit))
        }
        #expect(warning("5", "usd") == "Saving removes the $5.00 monthly allowance.")
        #expect(warning("1250", "usd") == "Saving removes the $1,250.00 monthly allowance.")
        #expect(SignInsWords.allowance(.init(amount: "10.5", unit: "usd")) == "$10.50")
        #expect(warning("1", "request") == "Saving removes the monthly allowance of 1 request.")
        #expect(warning("1000000", "token") == "Saving removes the monthly allowance of 1,000,000 tokens.")
        #expect(warning("2.5", "second") == "Saving removes the monthly allowance of 2.5 seconds.")
        #expect(warning("1", "utf8_byte") == "Saving removes the monthly allowance of 1 UTF-8 byte.")
        #expect(warning("4096", "utf8_byte") == "Saving removes the monthly allowance of 4,096 UTF-8 bytes.")
        #expect(warning("20", "utf16_unit") == "Saving removes the monthly allowance of 20 UTF-16 units.")
        let named = ["character", "image", "result", "video"]
        for unit in named {
            #expect(warning("3", unit) == "Saving removes the monthly allowance of 3 \(unit)s.")
        }
        // Not a unit this build names: the wire token as written, no plural.
        #expect(warning("5000", "page_view") == "Saving removes the monthly allowance of 5,000 page_view.")
        #expect(warning("5", "eur") == "Saving removes the monthly allowance of 5 eur.")
    }

    @Test func everyRecordedReplyReadsThroughTheProductionDecoders() throws {
        let cases = try ManageSamples.cases()
        #expect(cases.count > 90)
        for recorded in cases {
            let operation = try #require(FedOperation(rawValue: recorded.operation))
            let body = try ManageSamples.body(recorded.reply, method: recorded.operation)
            let result = SignInsClient.result(body, for: operation)
            if recorded.group == "success" {
                #expect(result == .done, "\(recorded.operation) \(recorded.name)")
                continue
            }
            guard case let .refused(refusal) = result else {
                Issue.record("\(recorded.operation) \(recorded.name) read as \(result)")
                continue
            }
            let expected: SignInRefusal.Code = switch recorded.name.split(separator: ".").first.map(String.init) ?? "" {
            case "approval_declined": .approvalDeclined
            case "approval_unavailable": .approvalUnavailable
            case "manage_home_elsewhere": .homeElsewhere("fed-computer:0123456789abcdef0123456789abcdef")
            case "row_changed": .rowChanged
            case "not_found": .notFound
            case "reviewed_set": recorded.name == "reviewed_set.conflict" ? .syncConflictUnresolved : .notFound
            case "sync_not_ready": .syncNotReady(.savedKeys)
            case "pairing_unavailable": .pairingUnavailable
            case "phone_not_registered": .phoneNotRegistered
            case "phone_not_attested": .phoneNotAttested
            case "invalid_params": .invalidParams
            case "store_error": .storeError
            default: .other(recorded.name)
            }
            #expect(refusal.code == expected, "\(recorded.operation) \(recorded.name)")
        }
    }

    @Test func theRouteCasesReadAsRefusals() throws {
        let routes = try #require(try ManageSamples.root()["routes"] as? [String: [String: Any]])
        for (name, recorded) in routes {
            let reply = try #require(recorded["reply"] as? [String: Any])
            let body = try ManageSamples.body(reply, method: FedOperation.manageLogout.rawValue)
            let expected: SignInRefusal.Code = ["phone", "fed_app"].contains(name) ? .pairingUnavailable : .notFound
            #expect(SignInsClient.result(body, for: .manageLogout) == .refused(.init(code: expected)), "\(name)")
        }
    }

    @Test func aRefusalRaisedAsAnErrorKeepsItsHomeComputer() {
        let error = ManagementCallError(message: "refused", code: "manage_home_elsewhere",
            detail: .object(["home_computer": .string("fed-computer:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]))
        #expect(SignInRefusal(error: error)?.code == .homeElsewhere("fed-computer:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        let malformed = ManagementCallError(message: "refused", code: "manage_home_elsewhere",
                                            detail: .object(["home_computer": .string("Home iMac")]))
        #expect(SignInRefusal(error: malformed)?.code == .homeElsewhere(nil))
    }
}

@Suite struct SignInsRequestTests {
    private func expectSent(_ change: SignInChange, _ recorded: ManageSamples.Case,
                            sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(change.method == recorded.operation, sourceLocation: sourceLocation)
        #expect(try ManageSamples.sent(change) == recorded.params as NSDictionary,
                "\(recorded.operation) \(recorded.name)", sourceLocation: sourceLocation)
    }

    @Test func theChangesThatNeverNameVersionsSendTheRecordedBytes() throws {
        let fixture = try ManageSamples.row("apikey:openai:manage-fixture")
        try expectSent(fixture.signOut, ManageSamples.recorded(.manageLogout, "success", "success"))
        try expectSent(fixture.turnBackOn, ManageSamples.recorded(.manageReactivate, "success", "success"))
        try expectSent(fixture.clearCondition, ManageSamples.recorded(.manageClearCondition, "success", "success"))
        let grant = try #require(fixture.permissions.first)
        try expectSent(.removeAccess(grantID: grant.id), ManageSamples.recorded(.manageRevokeGrant, "success", "success"))
        let synced = try ManageSamples.row("apikey:sync-listing")
        let keep = try #require(synced.keepVersion("11111111111111111111111111111111"))
        try expectSent(keep, ManageSamples.recorded(.manageSyncResolve, "success", "success"))
        #expect(synced.keepVersion("33333333333333333333333333333333") == nil)

        // A change aimed at a copy is built the same way; the vault refuses it.
        let copy = try ManageSamples.row("oauth:anthropic:manage-copy")
        try expectSent(copy.signOut, ManageSamples.recorded(.manageLogout, "refusals", "manage_home_elsewhere"))
        try expectSent(copy.remove, ManageSamples.recorded(.manageRemove, "refusals", "manage_home_elsewhere"))
        try expectSent(copy.setPlan(tier: "pro"), ManageSamples.recorded(.manageSetPlan, "refusals", "manage_home_elsewhere"))
        try expectSent(copy.setChargeBasis(.coveredByPlan),
                       ManageSamples.recorded(.manageSetChargeBasis, "refusals", "manage_home_elsewhere"))
    }

    /// A synced key names every version the list showed. For the conflicted
    /// key that is exactly the recorded `reviewed_set.conflict` request.
    @Test func aSyncedKeyNamesEveryVersionTheListShowed() throws {
        let synced = try ManageSamples.row("apikey:sync-listing")
        try expectSent(synced.remove, ManageSamples.recorded(.manageRemove, "refusals", "reviewed_set.conflict"))
        try expectSent(synced.setPlan(tier: "pro"), ManageSamples.recorded(.manageSetPlan, "refusals", "reviewed_set.conflict"))
        try expectSent(synced.setChargeBasis(.coveredByPlan),
                       ManageSamples.recorded(.manageSetChargeBasis, "refusals", "reviewed_set.conflict"))
        #expect(SignInChange.signOut(id: "a", incarnation: "b").params["items"] == nil)
    }

    /// Every cost choice, and the plain delete and plan changes, on the
    /// this-computer-only fixture key, which sync doesn't share.
    @Test func theFixtureKeysChangesSendTheRecordedBytes() throws {
        let fixture = try ManageSamples.row("apikey:openai:manage-fixture")
        try expectSent(fixture.remove, ManageSamples.recorded(.manageRemove, "success", "success"))
        try expectSent(fixture.setPlan(tier: "pro"), ManageSamples.recorded(.manageSetPlan, "success", "success"))
        try expectSent(fixture.setChargeBasis(.coveredByPlan), ManageSamples.recorded(.manageSetChargeBasis, "success", "success"))
        try expectSent(fixture.setChargeBasis(.coveredByPlan),
                       ManageSamples.recorded(.manageSetChargeBasis, "success", "success.careful"))
        try expectSent(fixture.setChargeBasis(.payPerUse),
                       ManageSamples.recorded(.manageSetChargeBasis, "success", "success.metered"))
        try expectSent(fixture.setChargeBasis(.payPerUse, allowance: .init(amount: "10", unit: "usd")),
                       ManageSamples.recorded(.manageSetChargeBasis, "success", "success.allowance"))
        try expectSent(fixture.setChargeBasis(nil), ManageSamples.recorded(.manageSetChargeBasis, "success", "success.cleared"))
        // The sheet's three choices send exactly those bodies.
        #expect(SignInCostChoice.allCases.map { $0.basis?.wire } == [nil, "metered_api", "subscription_included"])
    }

    /// A request names versions (`items`) exactly when the listing row it acts
    /// on carries `sync`, and only for delete, plan and cost changes. The
    /// `invalid_params.items` refusals break the rule on purpose.
    @Test func everyRecordedRequestFollowsTheVersionsRule() throws {
        let rows = try ManageSamples.list().rows
        let namingVersions = Set([FedOperation.manageRemove, .manageSetPlan, .manageSetChargeBasis].map(\.rawValue))
        var checked = 0
        for recorded in try ManageSamples.cases() where !recorded.name.hasPrefix("invalid_params.items") {
            guard let id = (recorded.params["credential_id"] ?? recorded.params["id"]) as? String,
                  !id.hasPrefix("credential:") else { continue }
            let synced = rows.first { $0.id == id }?.sync != nil
            let expected = namingVersions.contains(recorded.operation) && synced
            #expect((recorded.params["items"] != nil) == expected, "\(recorded.operation) \(recorded.name)")
            if let row = rows.first(where: { $0.id == id }), namingVersions.contains(recorded.operation) {
                #expect((row.reviewedVersions != nil) == expected, "\(recorded.operation) \(recorded.name)")
            }
            checked += 1
        }
        #expect(checked > 60)
    }

    /// A synced key's successes name exactly the versions its listing row
    /// shows (`sync.items` as `{item_id, version}`), byte for byte.
    @Test func aSyncedKeysSuccessesNameTheVersionsItsRowShows() throws {
        let synced = try ManageSamples.row("apikey:openai:manage-synced")
        #expect(synced.sync?.count == 1)
        try expectSent(synced.remove, ManageSamples.recorded(.manageRemove, "success", "success.synced"))
        try expectSent(synced.setPlan(tier: "pro"), ManageSamples.recorded(.manageSetPlan, "success", "success.synced"))
        try expectSent(synced.setChargeBasis(.coveredByPlan),
                       ManageSamples.recorded(.manageSetChargeBasis, "success", "success.synced"))
    }

    @Test func eitherRecordedCandidateCanBeKept() throws {
        let row = try ManageSamples.row("apikey:sync-listing")
        let recorded = try ManageSamples.recorded(.manageSyncResolve, "success", "success")
        let first = try #require(row.keepVersion("11111111111111111111111111111111"))
        try expectSent(first, recorded)

        // The vault records keeping the first candidate; selecting the other changes only `keep`.
        let secondID = "22222222222222222222222222222222"
        let second = try #require(row.keepVersion(secondID))
        var expected = recorded.params
        expected["keep"] = secondID
        #expect(second.method == "manage.sync_resolve")
        #expect(try ManageSamples.sent(second) == expected as NSDictionary)
    }

    @Test func theBuildersUseTheActualVersionEvenWhenItIsNotOne() throws {
        let row = try ManageSamples.row("apikey:anthropic:manage-unpriced")
        let items: [[String: Any]] = [["item_id": "<item_id>", "version": 2]]
        #expect(try ManageSamples.sent(row.remove) == ["id": row.id, "incarnation": "<incarnation>", "items": items])
        #expect(try ManageSamples.sent(row.setPlan(tier: "pro")) ==
                ["credential_id": row.id, "incarnation": "<incarnation>", "items": items, "plan_tier": "pro"])
        #expect(try ManageSamples.sent(row.setPlan(tier: nil)) ==
                ["credential_id": row.id, "incarnation": "<incarnation>", "items": items, "plan_tier": NSNull()],
                "\"Let the vault find it\" has to say so")
        #expect(try ManageSamples.sent(row.setChargeBasis(.payPerUse)) ==
                ["credential_id": row.id, "incarnation": "<incarnation>", "items": items, "charge_basis": "metered_api"])
        #expect(try ManageSamples.sent(row.signOut) == ["id": row.id, "incarnation": "<incarnation>"])
        #expect(try ManageSamples.sent(row.turnBackOn) == ["id": row.id, "incarnation": "<incarnation>"])
        #expect(try ManageSamples.sent(row.clearCondition) == ["credential_id": row.id, "incarnation": "<incarnation>"])
    }
}

/// The vault says what is switched off on its computer when a change can't travel to the others.
struct SharingOffRefusalTests {
    @Test(arguments: ["manage-phone-v1/cases.json", "manage-this-computer-only-v1/samples.json"])
    func theRecordedRefusalsNameWhatIsOff(_ path: String) throws {
        let file = ManageSamples.folder.deletingLastPathComponent().appendingPathComponent(path)
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let ops = try #require(root["ops"] as? [String: [String: [String: [String: Any]]]])
        let refused = try ops.compactMap { operation, groups -> SignInRefusal? in
            guard let reply = groups["refusals"]?["sync_not_ready"]?["reply"] as? [String: Any] else { return nil }
            return try SignInRefusal(reply: ManageSamples.body(reply, method: operation))
        }
        #expect(refused.count >= 2 && refused.allSatisfy { $0.code == .syncNotReady(.savedKeys) })
    }

    @Test func eachReasonHasItsSentence() {
        func sentence(_ reason: String?) -> String {
            SignInsWords.refusal(.init(code: "sync_not_ready", detail: nil, reason: reason), name: "Tides", computer: "Studio",
                                 home: nil, reviewedSet: false)
        }
        #expect(sentence("secrets_sync_off") == "Sharing saved keys is turned off on Studio. Turn it on there, then try again.")
        #expect(sentence("login_sharing_off") == "Sharing sign-ins is turned off on Studio. Turn it on there, then try again.")
        #expect(sentence("member_mapping_off") == sentence(nil))
    }
}
