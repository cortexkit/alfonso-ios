import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct HiringRegistrationTests {
    private let garden = HiringWire.Register.Made(projectID: "pj-garden", name: "Garden", workspaceID: "wk-home")

    private func register(_ workspace: HiringWire.Register.Workspace = .there("wk-home"), following: Bool = false) -> HiringWire.Register {
        .init(requestKey: "register-key", name: "Garden", workspace: workspace, followsFonsoName: following)
    }

    private func hire(_ made: HiringWire.Register.Made, send: @escaping @MainActor (HiringWire.Request) async -> HiringProgress.State) -> HiringProgress {
        .init(request: .init(requestKey: "hire-key", name: "Juniper", tag: "Juniper", placement: .init(projectID: made.projectID),
                             persona: .string("swe-head"), harness: "broca", model: .init(provider: "c", model: "m"), purpose: nil),
              send: send, refreshFleet: {})
    }

    @Test func aLostAnswerAndARefusalKeepTheKeyEvenAfterEditingAndReturning() async throws {
        var keys = HiringRegistrationKeys()
        let first = keys.request(computer: 0, project: .named("Garden"), fonso: "Juniper", workspace: .there("wk-home"))
        var sent: [String] = []
        let progress = HiringRegistration(request: first, send: { request, _ in
            sent.append(request.requestKey)
            return sent.count == 1 ? .unsure : .refused(code: "workspace_conflict")
        }, didMake: { _, _ in Issue.record("There was no receipt"); return nil })
        progress.attempt()
        try #require(await WatchTestSupport.eventually { progress.end == .unsure })
        progress.attempt()
        try #require(await WatchTestSupport.eventually { !progress.isMaking })
        #expect(sent == [first.requestKey, first.requestKey])
        #expect(keys.request(computer: 0, project: .named("Shed"), fonso: "Juniper", workspace: first.workspace).requestKey != first.requestKey)
        #expect(keys.request(computer: 1, project: .named("Garden"), fonso: "Juniper", workspace: first.workspace).requestKey != first.requestKey)
        #expect(keys.request(computer: 0, project: .named("Garden"), fonso: "Juniper", workspace: .named("Home")).requestKey != first.requestKey)
        #expect(keys.request(computer: 0, project: .named("Garden"), fonso: "Lark", workspace: first.workspace).requestKey == first.requestKey)
    }

    /// "é" can be one character or an "e" with an accent. Swift takes them for the same, and a computer needn't.
    @Test func theSameKeyGoesOutWithTheTextThatWentOutFirst() {
        var keys = HiringRegistrationKeys()
        let first = keys.request(computer: 0, project: .named("Caf\u{e9}"), fonso: "Juniper", workspace: .named("Ol\u{e9}"))
        let again = keys.request(computer: 0, project: .named("Cafe\u{301}"), fonso: "Juniper", workspace: .named("Ole\u{301}"))
        #expect(again.requestKey == first.requestKey)
        #expect(Array(again.name.utf8) == Array("Caf\u{e9}".utf8))
        guard case .named(let workspace) = again.workspace else { Issue.record("The workspace is new"); return }
        #expect(Array(workspace.utf8) == Array("Ol\u{e9}".utf8))
    }

    /// Nothing was made by a try that never left, but an earlier one may have made the project.
    @Test(arguments: [false, true]) func aTryThatNeverLeftSaysSoUnlessAnEarlierOneIsOpen(afterALostAnswer: Bool) async throws {
        var ends: [HiringWire.Register.End] = (afterALostAnswer ? [.unsure] : []) + [.notSent, .made(garden)]
        var keys: [String] = []
        let progress = HiringRegistration(request: register(), send: { request, _ in
            keys.append(request.requestKey)
            return ends.removeFirst()
        }, didMake: { _, _ in nil })
        for _ in 0..<(afterALostAnswer ? 2 : 1) {
            progress.attempt()
            try #require(await WatchTestSupport.eventually { !progress.isMaking })
        }
        #expect(progress.end == (afterALostAnswer ? .unsure : .notSent))
        progress.attempt()
        try #require(await WatchTestSupport.eventually { progress.end == .made(garden) })
        #expect(Set(keys) == ["register-key"])
    }

    @Test func noProjectTakesTheFonsoNameAtThePress() {
        var keys = HiringRegistrationKeys()
        let before = keys.request(computer: 0, project: .likeTheFonso, fonso: "Juniper", workspace: .there("wk-home"))
        let edit = keys.request(computer: 0, project: .likeTheFonso, fonso: "Lark", workspace: .there("wk-home"))
        #expect(before.name == "Juniper" && edit.name == "Lark" && edit.followsFonsoName)
        #expect(before.requestKey != edit.requestKey)
    }

    @Test(arguments: [false, true])
    func closingTheStepsBetweenCallsLetsNoHireLeave(closeBeforeAnswer: Bool) async throws {
        let answer = ConnectionLatch()
        var adopted: [HiringWire.Register.Made] = []
        var hireCalls = 0
        let progress = HiringRegistration(request: register(), send: { _, _ in
            await answer.wait()
            return .made(garden)
        }, didMake: { made, _ in
            adopted.append(made)
            return hire(made) { _ in hireCalls += 1; return .started }
        })
        if !closeBeforeAnswer {
            progress.onChange = { [weak progress] in
                if case .made? = progress?.end { progress?.close() }
            }
        }
        progress.attempt()
        if closeBeforeAnswer { progress.close() }
        await answer.release()
        try #require(await WatchTestSupport.eventually { progress.end == .made(garden) && !progress.isMaking })
        progress.attempt()
        #expect(adopted == [garden])
        #expect(hireCalls == 0)
    }

    @Test func repeatedPressCallbacksAndLateAnswersMakeAtMostOneProjectAndOneFonso() async throws {
        let answer = ConnectionLatch(), start = ConnectionLatch()
        var registerCalls = 0
        var hireCalls: [HiringWire.Request] = []
        let progress = HiringRegistration(request: register(), send: { _, _ in
            registerCalls += 1
            await answer.wait()
            return .made(garden)
        }, didMake: { made, _ in
            hire(made) { request in
                hireCalls.append(request)
                await start.wait()
                return .started
            }
        })
        progress.attempt()
        progress.attempt()
        await answer.release()
        try #require(await WatchTestSupport.eventually { hireCalls.count == 1 })
        progress.attempt()
        await start.release()
        try #require(await WatchTestSupport.eventually { progress.hire?.state == .started })
        progress.attempt()
        #expect(registerCalls == 1 && hireCalls.count == 1)
        #expect(hireCalls.first?.placement == .init(projectID: garden.projectID))
    }

    @Test func closingTheStepsBeforeTheHireReachesItsWriteCheckRevokesTheWrite() async throws {
        let beforeWrite = ConnectionLatch()
        var checking = false
        var wrote = false
        let progress = HiringRegistration(request: register(), send: { _, _ in .made(garden) }, didMake: { made, gate in
            hire(made) { _ in
                checking = true
                await beforeWrite.wait()
                wrote = gate.isOpen
                return .lostReply
            }
        })
        progress.attempt()
        try #require(await WatchTestSupport.eventually { checking })
        progress.close()
        await beforeWrite.release()
        try #require(await WatchTestSupport.eventually { progress.hire?.state == .lostReply })
        #expect(!wrote)
    }

    @Test func registerRoutesTheExactBodyToFonsosAndProjectsAsAChange() throws {
        let op = FedOperation.projectRegister
        #expect(op.isMutation && FedManagementClient.moduleSource(for: op.rawValue).moduleID == "entorhinal")
        func wire(_ request: HiringWire.Register) throws -> NSDictionary? {
            let body = try FedManagementClient.wireParams(request.params, harness: "ignored", sessionID: "ignored",
                                                          callerDirectory: "ignored", method: op.rawValue).jsonData()
            return try JSONSerialization.jsonObject(with: body) as? NSDictionary
        }
        #expect(try wire(register()) == ["requestKey": "register-key", "name": "Garden", "roots": [], "workspaceId": "wk-home"] as NSDictionary)
        #expect(try wire(register(.named("Home"))) == ["requestKey": "register-key", "name": "Garden", "roots": [], "workspace": ["name": "Home"]] as NSDictionary)
        let made = try FedManagementClient.decodeReply(body: Data(#"{"result":{"projectId":"pj-garden","name":"Garden","workspaceId":"wk-home"}}"#.utf8),
                                                        method: op.rawValue)
        #expect(register(.named("Home")).end(made) == .made(garden))
        #expect(register().end(Data(#"{"projectId":"pj-garden","name":"Garden"}"#.utf8)) == .made(garden))
        #expect(register(.named("Home")).end(Data(#"{"projectId":"pj-garden","name":"Garden"}"#.utf8)) == .unsure)
    }

    @Test func registerRefusalsKeepTheirPlaceAndUncertainty() {
        let request = register(.named("Home"), following: true)
        func refused(_ code: String, _ detail: FedJSONValue? = nil, _ message: String? = nil) -> HiringWire.Register.End {
            request.end(.refused(code: code, detail: detail, message: message))
        }
        #expect(refused("name_taken", .object(["project_id": .string("other")])) == .problem(.init(kind: .noProjectTaken, row: .project, name: "Garden")))
        #expect(register().end(.refused(code: "name_taken", detail: .object(["project_id": .string("other")]), message: nil))
            == .problem(.init(kind: .projectTaken, row: .project, name: "Garden")))
        #expect(refused("name_taken", .object(["workspace_id": .string("other")])) == .problem(.init(kind: .workspaceTaken, row: .workspace, name: "Home")))
        #expect(refused("invalid_name", .object(["field": .string("workspace")])) == .problem(.init(kind: .characters, row: .workspace, name: "Home")))
        #expect(refused("invalid_name", .object(["field": .string("name")])) == .problem(.init(kind: .characters, row: .project, name: "Garden")))
        let tooLong = FedJSONValue.object(["field": .string("name"), "reason": .string("too_long"), "max": .number(80)])
        #expect(refused("invalid_name", tooLong) == .problem(.init(kind: .tooLong, row: .project, name: "Garden")))
        #expect(refused("unknown_workspace") == .problem(.init(kind: .workspaceGone, row: .workspace, name: "Garden")))
        #expect(refused("invalid_name") == .problem(.init(kind: .characters, row: .project, name: "Garden")))
        for code in ["operator_declined", "operator_presence_unavailable", "operator_confirmation_busy"] {
            #expect(refused(code) == .problem(.init(kind: .notMade, row: .place, name: "Garden")))
        }
        #expect(refused("hub_write_unsettled") == .unsure && refused("hub_not_ready") == .unsure && request.end(.unknown) == .unsure)
        #expect(request.end(.didNotRun(.noConnection)) == .notSent && request.end(.leftOut) == .unsure)
        #expect(request.end(.didNotRun(.notOffered)) == .refused(code: "caller_not_admitted"))
        #expect(refused("workspace_conflict", nil, "The workspace changed.") == .refused(code: "workspace_conflict"), "the service's own words are for developers")
    }
}
