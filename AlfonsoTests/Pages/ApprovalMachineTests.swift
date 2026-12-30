import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import AlfonsoTestSupport

struct ApprovalMachineTests {
    private typealias Machine = ApprovalMachine

    private static func fixtures() throws -> [String: Any] {
        let root = TestFolders.repository
        let url = root.appendingPathComponent("Packages/SignedKit/bridge/fixtures/approval/replies.json")
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try #require(fixture as? [String: Any])
    }

    private static func tag(_ action: Machine.Action) -> String {
        switch action {
        case .seal: "seal"
        case .read: "read"
        case .openText: "open_text"
        case .showText: "show_text"
        case .check: "check"
        case .endCheck: "end_check"
        case .sign: "sign"
        case .signByTap: "sign_by_tap"
        case .introduce: "introduce"
        case .endSign: "end_sign"
        case .toTheVault: "to_the_vault"
        case .note: "note"
        case .answer: "answer"
        }
    }

    @Test func decodesEveryRecordedReplyKind() throws {
        let fixtures = try Self.fixtures()
        let refusals: [String: Machine.Failure] = ["bad_request": .badRequest(part: "number"), "ended": .ended, "panicked": .panicked]
        let actions: Set<String> = ["answer", "check", "end_check", "end_sign", "introduce", "note", "open_text",
                                    "read", "seal", "show_text", "sign", "sign_by_tap", "to_the_vault"]
        #expect(Set(fixtures.keys) == actions.union(refusals.keys).union(["no_page", "same_page"]))
        for (kind, fixture) in fixtures {
            let data = try JSONSerialization.data(withJSONObject: fixture)
            if let refusal = refusals[kind] {
                #expect(throws: refusal) { try Machine.decodeReply(data) }
            } else {
                let reply = try Machine.decodeReply(data)
                if actions.contains(kind) {
                    #expect(reply.actions.map(Self.tag).contains(kind))
                } else {
                    #expect(reply.page == nil)
                    #expect(reply.isSamePage == (kind == "same_page"))
                }
                #expect(String(reflecting: reply) == "Approval payload")
                #expect(Mirror(reflecting: reply).children.isEmpty)
            }
        }
    }

    @Test func doesNotTurnUnknownReplyWordsIntoKnownOnes() throws {
        let fixtures = try Self.fixtures()
        let fixture = try #require(fixtures["read"] as? [String: Any])
        var ok = try #require(fixture["ok"] as? [String: Any])
        var page = try #require(ok["page"] as? [String: Any])
        page["state"] = ["invented_future_state": [:]]
        ok["page"] = page
        let unknownState = try JSONSerialization.data(withJSONObject: ["ok": ok])
        #expect(throws: Machine.Failure.unreadableReply) { try Machine.decodeReply(unknownState) }
        ok["page"] = nil
        ok["actions"] = [["invented_future_action": [:]]]
        let unknownAction = try JSONSerialization.data(withJSONObject: ["ok": ok])
        #expect(throws: Machine.Failure.unreadableReply) { try Machine.decodeReply(unknownAction) }
    }

    @Test func keepsExactCallTextAndRedactsPrivateCardWords() throws {
        let fixtures = try Self.fixtures()
        let raw = try #require(fixtures["to_the_vault"] as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: raw)
        let reply = try Machine.decodeReply(data)
        let action = try #require(reply.actions.first { Self.tag($0) == "to_the_vault" })
        guard case .toTheVault(let number, let computer, let id, let round, _, let call,
                               let params, let requests, _, let answer, let tapped, let until) = action else {
            Issue.record("Expected the recorded vault handoff")
            return
        }
        let ok = try #require(raw["ok"] as? [String: Any])
        let rawActions = try #require(ok["actions"] as? [[String: Any]])
        let handoff = try #require(rawActions.compactMap { $0["to_the_vault"] as? [String: Any] }.first)
        #expect(params == handoff["params"] as? String)
        #expect(answer == handoff["answer"] as? String)
        #expect(number > 0 && !computer.isEmpty && !id.isEmpty && !requests.isEmpty)
        #expect(call == .secretApprove)
        #expect(round == (handoff["round"] as? NSNumber)?.uint64Value)
        #expect(tapped > 0 && until > 0)
        #expect(String(describing: action) == "Approval payload")
        #expect(String(reflecting: action) == "Approval payload")
        #expect(Mirror(reflecting: action).children.isEmpty)
    }

    @Test func liveHandleEncodesNullableFieldsAndRefusesUnknownNumbers() throws {
        let now = Machine.Now(steady: 73, real: 1_800_000_000_000)
        let machine = try Machine(now: now, transfers: [])
        let names = Machine.Names(computer: "Garden studio", vaults: [], computers: .init(
            thisComputer: .notKnown, thisVault: nil,
            ownNames: [.init(machineID: "22222222222222222222222222222222", name: "Garden studio")],
            ownFonsos: [.init(agentID: "agent-lark", name: "Lark")]
        ))
        let opening = Machine.Opening(computer: "garden-computer", id: "approval-1", card: nil, names: names, ownDevice: nil)
        let reply = try machine.handle(.open(opening), now: now)
        #expect(reply.open?.id == "approval-1")
        #expect(reply.actions.map(Self.tag) == ["read"])
        #expect(throws: Machine.Failure.badRequest(part: "number")) {
            try machine.handle(.read(number: .max, end: .failed), now: now)
        }
        #expect(try !machine.mayLeave(answer: .max, at: 0))
        #expect(try Machine.clientFeatures.contains("option-group"))
    }

    /// Every kind of event as Swift writes it, read by the real library. A name or a form that the library doesn't know is refused
    /// with the name of that part. Only a number that this machine never gave out may be refused here.
    @Test func theLibraryReadsEveryEvent() throws {
        let now = Machine.Now(steady: 73, real: 1_800_000_000_000)
        let names = Machine.Names(computer: "Garden studio", vaults: [.init(id: "vault-1", name: "Garden vault")], computers: .init(
            thisComputer: .known(id: String(repeating: "2", count: 32)), thisVault: "vault-1",
            ownNames: [.init(machineID: String(repeating: "3", count: 32), name: "Workshop")], ownFonsos: [.init(agentID: "agent-lark", name: "Lark")]))
        let age = Machine.Age(asked: 70, clockAhead: nil)
        let card = Machine.Came(computer: "garden-computer", card: Data(#"{"elicitationId":"approval-1"}"#.utf8), age: .init(asked: 70, clockAhead: -5))
        let key = P256.Signing.PrivateKey().publicKey.x963Representation
        let pairing = String(repeating: "1", count: 32)
        let session = SignedCard.Yes.Session(computer: String(repeating: "a", count: 64), pairing: pairing, pairingID: "pairing-1")
        func signsFor(_ vault: String) throws -> Machine.SignsFor {
            try JSONDecoder().decode(Machine.SignsFor.self, from: Data(#"{"computer": "garden-computer", "vault": \#(vault), "cardChecksToo": true, "namesThePairing": false}"#.utf8))
        }
        let nowhere: [Machine.NotHere] = [.preparing, .noScreenLock, .notAccepted, .notAcceptedAtTheVault, .vaultTakesNoPhones,
                                          .vaultRefusesThisPhone, .vaultWantsAWord(phone: "Robin's phone"), .vaultIsElsewhere, .vaultIsAway]
        let stages: [Machine.VaultStage] = [
            .asking, .unsure, .telling, .allowed(leftOut: [.init(request: "request-1", code: "expired")], heard: true),
            .notAllowed(granted: ["request-2"], refused: [.init(request: "request-1", code: "expired")]), .refused(code: "a_new_code"),
            .mayBeAllowed, .needsAnotherYes, .tooLate,
        ]
        let no = UInt64.max
        let tap = Machine.Tap(version: no, choices: 1, option: "once")
        var events: [(Machine.Event, String?)] = [
            (.open(.init(computer: "garden-computer", id: "approval-1", card: card, names: names, ownDevice: "phone-1")), nil), (.close, nil),
            (.tap(tap), "version"), (.send(tap), "version"), (.fieldChanged(version: no, bytes: 12), "version"),
            (.sealed(version: no, sealed: nil), "version"), (.sealed(version: no, sealed: .init(enc: "a", ciphertext: "b")), "version"),
            (.pick(version: no, section: "folders", thing: "one", on: true), "version"),
            (.allow(version: no, length: "once", things: ["one"]), "version"), (.switch(version: no, thing: "one", on: false), "version"),
            (.length(version: no, length: "hour"), "version"), (.worktrees(version: no, on: true), "version"),
            (.listed(.init(computer: "garden-computer", cards: [card.card], age: age)), nil), (.came(card), nil), (.lookAgain, nil),
            (.read(number: no, end: .answered(body: card.card, age: age)), "number"), (.read(number: no, end: .refused(code: "busy", age: age)), "number"),
            (.read(number: no, end: .failed), "number"), (.textCame(number: no, end: .answered(body: card.card)), "number"),
            (.textCame(number: no, end: .refused(code: "gone")), "number"), (.textCame(number: no, end: .failed), "number"),
            (.textWasRead(number: no), "number"), (.rowsWereRead(number: no), "number"), (.inFront(isInFront: false), nil), (.connectionEnded, nil),
            (.names(names), nil), (.appProof(computer: "garden-computer", proof: .proven), nil),
            (.appProof(computer: "garden-computer", proof: .notProven), nil), (.appProof(computer: "garden-computer", proof: .notKnown), nil),
            (.signing(.init(about: try signsFor("null"), here: .ready(signer: .init(key: key, pairing: pairing, session: session)), clock: 12, second: .new(key: key))), nil),
            (.signing(.init(about: try signsFor(#"{"vault": "vault-1"}"#), here: .ready(signer: .init(key: key, pairing: nil, session: nil)), clock: nil, second: .known(key: key))), nil),
            (.signed(id: no, end: .signature(bytes: Data([1, 2])), at: 80), "id"), (.signed(id: no, end: .cancelled, at: 80), "id"),
            (.signed(id: no, end: .notPossible(why: .noScreenLock), at: 80), "id"), (.signed(id: no, end: .keyGone, at: 80), "id"),
            (.introduced(id: no, end: .taken), "id"), (.introduced(id: no, end: .notTaken), "id"),
            (.handed(number: no, end: .kept), "number"), (.handed(number: no, end: .notSent), "number"), (.handed(number: no, end: .notKnown), "number"),
            (.checked(number: no, end: .verified, at: 80), "number"), (.checked(number: no, end: .cancelled, at: 80), "number"),
            (.checked(number: no, end: .notPossible(why: .keyGone), at: 80), "number"), (.checked(number: no, end: .notPossible(why: .other), at: 80), "number"),
            (.answered(number: no, end: .answered(body: card.card, age: age)), "number"), (.answered(number: no, end: .refused(code: "a", message: "b")), "number"),
            (.answered(number: no, end: .notSent), "number"), (.answered(number: no, end: .notKnown(card: nil)), "number"),
            (.answered(number: no, end: .notKnown(card: card)), "number"), (.tick, nil),
        ]
        for why in nowhere { events.append((.signing(.init(about: try signsFor("null"), here: .not(why: why), clock: nil, second: .not)), nil)) }
        for stage in stages { events.append((.vault(.init(computer: "garden-computer", id: "approval-1", round: 1, stage: stage)), nil)) }

        for (index, (event, refusedPart)) in events.enumerated() {
            let machine = try Machine(now: now, transfers: [])
            _ = try machine.handle(.open(.init(computer: "garden-computer", id: "approval-1", card: nil, names: names, ownDevice: nil)), now: now)
            do {
                _ = try machine.handle(event, now: .init(steady: 80, real: 1_800_000_000_007))
                #expect(refusedPart == nil, "event \(index) was taken")
            } catch {
                #expect(error == refusedPart.map { .badRequest(part: $0) }, "event \(index): \(error == .panicked ? "panicked" : "refused")")
            }
        }
    }
}
