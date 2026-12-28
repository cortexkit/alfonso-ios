import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A move's requests, replies, words and card, from the recordings of Fonsos and Projects.
@MainActor
struct ComputerMoveWireTests {
    /// Every recorded call goes through the app's own client: the request has exactly the recorded members, and the reply
    /// or refusal is read.
    @Test(arguments: MoveSamples.files + MoveSamples.waitingFiles)
    func everyRecordedCallGoesThroughTheClient(_ file: String) async throws {
        let folder = MoveSamples.waitingFiles.contains(file) ? MoveSamples.waitingFolder : MoveSamples.folder
        for sample in try MoveSamples.cases(file, in: folder) {
            let computer = MovingComputer()
            let operation = try #require(FedOperation(rawValue: sample.method))
            await computer.answer(operation, sample.answer)
            func text(_ member: String) throws -> String { try #require(sample.params[member] as? String) }
            do {
                switch operation {
                case .agentMove:
                    let reply = try await computer.startComputerMove(agentID: text("agent_id"), to: text("to"), key: text("request_key"))
                    #expect(try ComputerMoveWire.started(reply.body).cutId.count == 32, "\(sample.name)")
                case .agentMoveAbort:
                    #expect(try await computer.stopComputerMove(cutID: text("cut_id"), key: text("request_key")).cutId == text("cut_id"))
                case .agentMoveStatus:
                    #expect(try await computer.computerMove(cutID: text("cut_id")).cutId == text("cut_id"), "\(sample.name)")
                case .agentMoves:
                    let list = try await computer.computerMoves()
                    #expect(!list.moves.isEmpty && list.unreadable == 0, "\(sample.name)")
                    #expect(list.moves.allSatisfy { ($0.side == ComputerMoveRecord.source) == ($0.requestKey != nil) }, "\(sample.name)")
                default:
                    #expect(try await computer.computerMoveTargets(agentID: text("agent_id")).count == 4, "\(sample.name)")
                }
                #expect(!sample.isRefusal, "\(sample.name)")
            } catch {
                #expect(sample.isRefusal && ComputerMoveFailure(error).code != nil, "\(sample.name): \(error)")
            }
            #expect(await computer.calls == [.init(method: sample.method, params: try MoveSamples.text(sample.params))], "\(sample.name)")
        }
    }

    @Test func requestsGoToFonsosAndProjectsWithoutThePhonesOwnFields() {
        #expect(ComputerMoveWire.operations.count == 5)
        for operation in ComputerMoveWire.operations {
            #expect(FedManagementClient.moduleOverrides[operation] == "entorhinal")
            #expect(FedManagementClient.identityFreeOperations.contains(operation))
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation))
        }
    }

    @Test func anUnknownWordNeverCostsTheMove() throws {
        let strange = try MoveSamples.move(["step": "tidying", "status": "resting", "reason": 7, "hold": ["module_id": "runner"],
                                            "abort_requested": NSNull(), "losses": [["participant": "runner"], "?"]])
        let body = try JSONSerialization.data(withJSONObject: ["moves": [strange, ["side": "source"]]])
        let list = try ComputerMoveWire.moves(body)
        #expect(list.moves.count == 1 && list.unreadable == 1)
        let move = try #require(list.leaving(MoveSamples.agentID))
        #expect(move.isOpen && move.held == nil && !move.abortRequested && move.losses.isEmpty)
        // No line is marked, and nothing on the card is a raw word.
        guard case let .moving(title, nil, steps, action, nil) = card(move) else { Issue.record("not a moving card"); return }
        #expect(title == "Moving to Computer B" && steps.count == 5 && steps.allSatisfy { $0.mark == .notStarted })
        #expect(action != .stop)
    }

    private func card(_ move: ComputerMoveRecord?, transfer: ComputerMoveCard.Transfer = .before, away: Bool = false,
                      connected: Bool = true) -> ComputerMoveCard {
        .init(.init(name: "Cedar", source: "Studio", record: move, transfer: transfer, targetIsAway: away, sourceIsConnected: connected))
    }

    private func steps(_ card: ComputerMoveCard) -> [ComputerMoveCard.Step] {
        if case .moving(_, _, let steps, _, _) = card { return steps }
        return []
    }

    private func action(_ card: ComputerMoveCard) -> ComputerMoveCard.Action? {
        if case .moving(_, _, _, let action, _) = card { return action }
        return nil
    }

    @Test func theStepsGoOnWithTheRecordAndTheHandover() throws {
        let running: [(String, Int)] = [("status-preparing", 0), ("status-exported", 0), ("status-sealed", 1), ("status-published", 2)]
        for (name, line) in running {
            let card = card(try MoveSamples.record(name, in: "progress"))
            #expect(steps(card).map(\.mark) == (0..<5).map { $0 < line ? .done : $0 == line ? .running : .notStarted }, "\(name)")
            #expect(action(card) == .stop, "\(name)")
        }
        #expect(steps(card(try MoveSamples.record("status-published", in: "progress"))).map(\.words) == [
            "Pausing Cedar and gathering what moves", "Sealing it for the trip", "Waiting for Computer B to take it",
            "Handing Cedar over to Computer B", "Clearing its copy on Studio",
        ])

        let late = "It can’t be stopped now: Computer B has started taking it over. It finishes on Computer B."
        let handed = card(try MoveSamples.record("status-published", in: "progress"), transfer: .handed)
        #expect(steps(handed).map(\.mark) == [.done, .done, .done, .running, .notStarted])
        #expect(action(handed) == .late(late))
        let releasing = card(try MoveSamples.record("status-releasing", in: "progress"), transfer: .handed)
        #expect(steps(releasing).last?.mark == .running && action(releasing) == .late(late))
        // While no confirmed place names either computer, neither the button nor the sentence stands there.
        for name in ["status-published", "status-releasing"] {
            #expect(action(card(try MoveSamples.record(name, in: "progress"), transfer: .uncertain)) == nil)
        }
        #expect(action(card(try MoveSamples.record("status-published", in: "progress"), connected: false))
            == .paused("Studio can’t be reached right now."))
        #expect(action(card(try MoveSamples.record("abort-accepted", in: "outcomes"))) == .stopping)
    }

    @Test func theHandoverComesFromTheConfirmedPlaceAlone() {
        func transfer(_ confirmed: String?) -> ComputerMoveCard.Transfer { .init(confirmed: confirmed, source: "a", target: "b") }
        #expect(transfer("a") == .before && transfer("b") == .handed && transfer("c") == .uncertain && transfer(nil) == .uncertain)
        #expect(ComputerMoveCard.Transfer(confirmed: "a", source: nil, target: nil) == .uncertain)
    }

    @Test func aWaitSaysWhatItWaitsFor() throws {
        let published = try MoveSamples.record("status-published", in: "progress")
        let away = steps(card(published, away: true))[2]
        #expect(away == .init(words: "Waiting for Computer B", mark: .waiting, note: "It isn’t connected, and Cedar can’t answer until it is."))
        // A module that asks for more time is a wait of its own.
        let held = steps(card(try MoveSamples.record("status-preparing-held", in: "progress"), away: true))[0]
        #expect(held.mark == .waiting && held.note == "Waiting for Runner to get ready. Trying again…")
        func note(_ step: String, _ hold: [String: Any]) throws -> String? {
            let body = try JSONSerialization.data(withJSONObject: MoveSamples.move(["step": step, "hold": hold]))
            return steps(card(try ComputerMoveWire.record(body))).first { $0.mark == .waiting }?.note
        }
        #expect(try note("published", ["code": "unavailable"]) == "Can’t reach it")
        #expect(try note("sealed", ["code": "unavailable"]) == "Waiting")
        #expect(try note("sealed", ["code": "slow", "module_id": "colliculus"]) == "Waiting for Voice and Media")
    }

    /// The computer that takes the Fonso over has no room for it. The other one says so in every reply about the move until there is.
    @Test func aFullDiskOnTheOtherComputerIsNamed() throws {
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: MoveSamples.folder.appendingPathComponent("receiver-hold.json"))) as? [[String: Any]])
        var notes: [String?] = []
        for sample in cases {
            guard let reply = sample["reply_bytes"] as? String, let request = sample["request_bytes"] as? String,
                  request.contains(#""method":"agent.move_status""#),
                  let body = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any], let result = body["result"] else { continue }
            let record = try ComputerMoveWire.record(JSONSerialization.data(withJSONObject: result))
            notes.append(steps(card(record)).first { $0.mark == .waiting }?.note)
        }
        #expect(notes == ["Computer B doesn’t have enough free disk space. The move goes on once there is room."])
    }

    @Test func aHoldThatNeedsARepairSaysSoOverTheSteps() throws {
        func alert(_ name: String) throws -> String? {
            guard case let .moving(_, alert, steps, action, _) = card(try MoveSamples.record(name, in: "outcomes")) else { return nil }
            #expect(action == nil)
            #expect(name == "status-held-as-fork" || steps.contains { $0.mark == .failed && $0.note == "Didn’t finish" })
            return alert
        }
        #expect(try alert("status-held-as-fork") == "The move is stuck: Runner on Computer A couldn’t take Cedar over, so it waits for a repair.")
        #expect(try alert("status-contract-violation") == "The move is stuck: Runner answered in a way it shouldn’t, so it waits for a repair.")
    }

    /// Only the computer itself can try a stuck stop again, so the card says where, and has no button.
    @Test func aStuckStopSaysWhereToTryAgain() throws {
        #expect(card(try MoveSamples.record("status-abort-stuck", in: "outcomes")) == .stuck(
            title: "Moving to Computer B", first: "Stopping the move is stuck, so Cedar stays paused on Studio.",
            second: "Runner wouldn’t undo its part. Once it’s fixed, try again in Alfonso on Studio."))
        let body = try JSONSerialization.data(withJSONObject: MoveSamples.move(["status": "abort_stuck", "hold": NSNull()]))
        guard case .stuck(_, _, let second) = card(try ComputerMoveWire.record(body)) else { Issue.record("not stuck"); return }
        #expect(second == "Part of the move wouldn’t undo itself. Once it’s fixed, try again in Alfonso on Studio.")
    }

    @Test func everyEndingHasItsWords() throws {
        #expect(card(try MoveSamples.record("status-released-unenforced", in: "progress"))
            == .done(title: "Moved to Computer B", banner: "Cedar now lives on Computer B.", losses: nil))
        #expect(card(try MoveSamples.record("status-released-with-losses", in: "outcomes")) == .done(
            title: "Moved to Computer B", banner: "Cedar now lives on Computer B.",
            losses: "Computer B doesn’t run Optional, so Optional’s part of Cedar stayed on Studio. It follows if Cedar moves back, "
                + "or once Computer B runs Optional."))
        func stopped(_ name: String, in file: String) throws -> [String] {
            guard case let .stopped(title, first, second) = card(try MoveSamples.record(name, in: file)) else { return [] }
            return [title, first, second]
        }
        #expect(try stopped("status-aborted", in: "outcomes") == [
            "The move stopped", "Cedar stays on Studio and works as before.", "You stopped the move before Computer B took it over."])
        #expect(try stopped("status-participant-refused", in: "participant-refused") == [
            "The move stopped", "Cedar stays on Studio.", "Agent Coordination couldn’t prepare Cedar’s data for the move."])
        #expect(try stopped("source-status-diverged", in: "diverged-advanced-reason").last == "Automations already has data for Cedar on Computer B that the move would replace.")
        #expect(try stopped("source-status-diverged", in: "diverged-unknown").last == "Automations couldn’t verify Cedar’s data on Computer B.")
        #expect(try stopped("source-status-diverged", in: "diverged-advanced").last == "Automations already has data for Cedar on Computer B that the move would replace.")
        // The new computer can also find that out only while it takes the data over.
        for (file, name, why) in [("diverged-import-local-advanced", "source-status-diverged", "Runner already has data for Cedar on Computer B that the move would replace."),
                                  ("diverged-import-local-advanced-no-ref", "source-status-diverged", "Runner already has data for Cedar on Computer B that the move would replace."),
                                  ("import-participant-failed", "source-status-participant-failed", "Agent Coordination refused the move to Computer B.")] {
            guard case let .stopped(title, first, second) = card(try MoveSamples.record(name, in: file)) else {
                Issue.record("\(file) isn't a stopped move"); continue
            }
            #expect([title, first, second] == ["The move stopped", "Cedar stays on Studio.", why], "\(file)")
        }
        let expired = try JSONSerialization.data(withJSONObject: MoveSamples.move(["step": "aborted", "reason": "expired"]))
        #expect(card(try ComputerMoveWire.record(expired)) == .stopped(
            title: "The move stopped", first: "Cedar stays on Studio and works as before.",
            second: "It couldn’t finish, so it stopped before Computer B took it over."))
        // A reason that this app has no words for reads like that, too.
        #expect(card(try MoveSamples.record("status-older-computer", in: "waiting", folder: MoveSamples.waitingFolder)) == .stopped(
            title: "The move stopped", first: "Cedar stays on Studio and works as before.",
            second: "It couldn’t finish, so it stopped before Computer B took it over."))
    }

    /// A module's reasons travel with the move to the computer that the Fonso leaves. A refusal that is too long comes without them, and
    /// then the card says who refused. Both computers tell it alike.
    @Test func aRecordedRefusalComesWithItsReasonOrWithoutIt() throws {
        let bare = "Agent Coordination refused the move to Computer B."
        for (file, keeps) in [("import-participant-failed-causes", true), ("import-participant-failed-truncated", false)] {
            let record = try MoveSamples.record("source-status-participant-failed-" + (keeps ? "causes" : "truncated"), in: file)
            let detail = try #require(record.refusalDetail)
            #expect(detail.code == "participant_failed" && detail.moduleId == "prefrontal" && (detail.causes != nil) == keeps)
            let known = Trouble(detail.causes, module: "prefrontal", on: "Computer B")?.first
            guard case let .stopped(_, _, second) = card(record) else { Issue.record("\(file) isn't a stopped move"); continue }
            #expect((second == bare) == (known?.isKnown != true), "\(second)")
            for sample in try MoveSamples.cases(file) where sample.method != FedOperation.agentMove.rawValue {
                #expect(try MoveSamples.record(sample.name, in: file).refusalDetail?.code == "participant_failed", "\(sample.name)")
            }
        }
    }

    /// A module can say why it refused. The app says that in place of the bare refusal, if it knows the reason.
    @Test func aRefusalWithAKnownReasonSaysWhy() throws {
        func why(_ causes: String) throws -> String? {
            let cause = try JSONSerialization.jsonObject(with: Data(causes.utf8))
            let detail: [String: Any] = ["module_id": "prefrontal", "code": "participant_failed", "message": "Server text", "op": "agent_data.import",
                                         "detail": ["reason": "move_provider_missing:word-guard", "causes": cause]]
            let body = try JSONSerialization.data(withJSONObject: MoveSamples.move([
                "step": "aborted", "reason": "participant_refused", "detail": detail]))
            guard case let .stopped(_, _, second) = card(try ComputerMoveWire.record(body)) else { return nil }
            return second
        }
        let known = try #require(try why(#"[{"code":"no_model_available","group":"settings"}]"#))
        let shared = try #require(Trouble(.init(object: Data(#"{"causes":[{"code":"no_model_available","group":"settings"}]}"#.utf8)),
                                          module: "prefrontal", on: "Computer B")?.first)
        #expect(shared.isKnown && known.hasPrefix(CauseText().string(shared.says)))
        #expect(try why(#"[{"code":"from_a_later_version","group":"settings"}]"#) == "Agent Coordination refused the move to Computer B.")
    }

    @Test func lossesOfOneModuleAndReasonAreAddedUp() throws {
        let losses = [("colliculus", "too_old", 2), ("basal", "too_old", 1), ("colliculus", "too_old", 3)].map {
            ["participant": $0.0, "reason": $0.1, "count": $0.2] as [String: Any]
        }
        let body = try JSONSerialization.data(withJSONObject: MoveSamples.move(["step": "released", "losses": losses]))
        guard case .done(_, _, let words) = card(try ComputerMoveWire.record(body)) else { Issue.record("not done"); return }
        #expect(words == "Voice and Media on Computer B couldn’t carry 5 of what it keeps for it. "
            + "Automations on Computer B couldn’t carry 1 of what it keeps for it.")
    }

    // MARK: Refusals

    private func refusal(_ answer: MovingComputer.Answer) async throws -> String {
        let computer = MovingComputer()
        await computer.answer(.agentMove, answer)
        do {
            _ = try await computer.startComputerMove(agentID: MoveSamples.agentID, to: MoveSamples.b, key: "k")
            Issue.record("not refused")
            return ""
        } catch {
            return ComputerMoveWords.startRefusal(.init(error), name: "Cedar", from: "Studio", to: "Home")
        }
    }

    @Test func everyRecordedRefusalHasItsSentence() async throws {
        let expected = [
            "unknown-member": "Home isn’t one of your computers any more.",
            "target-is-this-computer": "The move couldn’t start.",
            "not-holder": "Cedar doesn’t live on Studio any more, so it can’t move from here.",
            "liveness-unknown": "Cedar is busy, so it can’t move now: Studio can’t tell yet whether its chats are idle. Try again once it’s idle.",
            "session-active": "Cedar is busy, so it can’t move now: one of its chats is still open. Try again once it’s idle.",
            "participant-run-active": "Cedar is busy, so it can’t move now: its chat is writing a reply. Try again once it’s idle.",
            "participant-custom-busy": "Cedar is busy, so it can’t move now: Runner is still working for it. Try again once it’s idle.",
            "participant-unavailable": "Runner isn’t ready, so Cedar can’t move yet.",
            "operator-declined": "You didn’t confirm, so Cedar didn’t move.",
            "operator-presence-unavailable": "Studio couldn’t ask you to confirm, so Cedar didn’t move.",
            "busy-after-confirmation": "Cedar is busy, so it can’t move now: Runner is still working for it. Try again once it’s idle.",
            "move-cap": "Studio is already moving four Fonsos. Try again once one of them has moved.",
            "hub-not-ready": "Your computers aren’t connected to each other yet. Try again in a moment.",
        ]
        let recorded = try MoveSamples.cases("admission")
        #expect(Set(recorded.map(\.name)) == Set(expected.keys))
        for sample in recorded { #expect(try await refusal(sample.answer) == expected[sample.name], "\(sample.name)") }

        #expect(try await refusal(MoveSamples.named("project-folder-missing", in: "folder-missing").answer)
            == "Computer B has no folder for the project “Field notes” yet. Choose one there first: open Alfonso on Computer B, then Projects & Workspaces.")
        #expect(try await refusal(MoveSamples.named("workspace-folder-missing", in: "folder-missing").answer)
            == "Computer B has no folder for the workspace “Field work” yet. Choose one there first: open Alfonso on Computer B, then Projects & Workspaces.")
        #expect(try await refusal(MoveSamples.named("move-in-progress", in: "progress").answer) == "Cedar is already moving to another computer.")
        // The last move has arrived, and a module still takes over what waited for it.
        #expect(try await refusal(MoveSamples.named("move-during-late-import", in: "late-import", folder: MoveSamples.waitingFolder).answer)
            == "Cedar’s last move isn’t finished yet: Browser still takes over its part. Try again in a few minutes.")
    }

    @Test func theOtherRefusalsHaveTheirSentencesAndNoCodeIsShown() async throws {
        let expected: [(String, [String: Any], String)] = [
            ("claim_integrity_failed", [:], "Cedar doesn’t live on Studio any more, so it can’t move from here."),
            ("participant_unavailable", [:], "Part of Cedar can’t be moved yet."),
            ("receiver_format_unsupported", ["module": "colliculus"], "Home can’t read what Voice and Media keeps for Cedar yet."),
            ("receiver_format_unsupported", [:], "Home can’t read all of Cedar yet."),
            ("live_ref_cap", [:], "Cedar has more chats than one move can carry."),
            ("identity_log_disabled", [:], "Sharing between your computers is off, so Cedar can’t move."),
            ("unknown_agent", [:], "Cedar isn’t on Studio."),
            ("gone", [:], "Cedar isn’t on Studio."),
            ("agent_busy", [:], "Cedar is busy, so it can’t move now: something is still working for it. Try again once it’s idle."),
            ("authority_not_cut_over", [:], "The move couldn’t start."),
            ("caller_forbidden", [:], "The move couldn’t start."),
            ("invalid_request", [:], "The move couldn’t start."),
            ("request_key_reused", [:], "The move couldn’t start."),
            ("a_word_from_later", [:], "The move couldn’t start."),
        ]
        for (code, detail, words) in expected {
            #expect(try await refusal(MoveSamples.refusal(code, detail: detail)) == words, "\(code)")
        }
        #expect(try await refusal(.lost) == "The change may not have been made.")
        // A name with a hidden character can't pass for another one.
        let hidden = try MoveSamples.refusal("project_not_checked_out", detail: ["peer_name": "Ho\u{202E}me", "project_name": "Tides"])
        #expect(try await refusal(hidden).contains("Ho\\u{202E}me has no folder for the project “Tides” yet."))
    }

    @Test func aRefusedStopHasItsSentence() {
        func words(_ code: String?) -> String { ComputerMoveWords.stopRefusal(.init(code: code), name: "Cedar", from: "Studio") }
        #expect(words(nil) == "The change may not have been made.")
        #expect(words("operator_declined") == "You didn’t confirm, so nothing changed.")
        #expect(words("operator_presence_unavailable") == "Studio couldn’t ask you to confirm, so nothing changed.")
        #expect(words("unknown_move") == "Studio has no move of Cedar any more.")
        #expect(words("caller_forbidden") == "The move couldn’t be stopped.")
    }

    @Test func theLastAnswerIsToldLikeOnDesktop() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // Noon, so that 25 hours ago was yesterday.
        let now = Date(timeIntervalSince1970: 1_796_428_800 + 12 * 3_600)
        func words(_ seconds: TimeInterval) -> String {
            ComputerMoveWords.notConnected(lastHeard: now - seconds, now: now, calendar: calendar)
        }
        #expect(ComputerMoveWords.notConnected(lastHeard: nil, now: now) == "Not connected")
        #expect(words(20) == "Not connected · Last heard from just now")
        #expect(words(300) == "Not connected · Last heard from 5 min ago")
        #expect(words(3 * 3_600) == "Not connected · Last heard from 3 h ago")
        #expect(words(25 * 3_600) == "Not connected · Last heard from yesterday")
        #expect(words(3 * 86_400) == "Not connected · Last heard from 3 days ago")
    }

    // MARK: The confirmed place

    @Test func theNewestSureAnswerSaysWhereTheFonsoLives() throws {
        func answer(_ status: String, epoch: Int, box: String?, stale: Bool = false) throws -> [AgentLocation] {
            var row: [String: Any] = ["agentId": "x", "known": true, "status": status, "epoch": epoch, "stale": stale]
            row["holderBox"] = box
            return [try JSONDecoder().decode(AgentLocation.self, from: JSONSerialization.data(withJSONObject: row))]
        }
        func place(_ answers: [(String?, [AgentLocation]?)]) -> String? { AgentFleetMerge.confirmedMember(of: "x", in: answers) }
        #expect(place([("a", try answer("held_here", epoch: 1, box: nil))]) == "a")
        // This phone isn't paired with the computer that took it over.
        #expect(place([("a", try answer("held_elsewhere", epoch: 2, box: "z"))]) == "z")
        #expect(place([("a", try answer("held_here", epoch: 1, box: "a")), ("b", try answer("held_here", epoch: 2, box: "b"))]) == "b")
        #expect(place([("a", try answer("held_here", epoch: 1, box: "a", stale: true)), ("b", nil)]) == nil)
        #expect(place([("a", try answer("held_here", epoch: 2, box: "a")), ("b", try answer("held_here", epoch: 2, box: "b"))]) == nil)
        #expect(place([("a", try answer("held_here", epoch: 1, box: "a")), ("b", try answer("archived", epoch: 3, box: nil))]) == nil)
    }
}
