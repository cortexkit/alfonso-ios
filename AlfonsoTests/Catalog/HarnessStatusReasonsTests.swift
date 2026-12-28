import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a computer says since `thalamus-harness-install-v1.6` about a download that failed, a list that ran out and a program
/// that is switched off.
@MainActor
struct HarnessStatusReasonsTests {
    private let samples = HarnessInstallSamples("thalamus-harness-install-v1.6-pretag")
    private let off = HarnessInstallSamples("thalamus-harness-switched-off-v1-pretag")

    @Test func theSamplesAreTheRecordedOnesAndAllAreRead() throws {
        for set in [samples, off] {
            let sums = try set.checkSums()
            #expect(sums.checked >= 12 && sums.wrong.isEmpty, "\(sums.wrong)")
        }
        for name in try samples.names() {
            guard case .body(let body) = try samples.reply(name, to: .harnessStatus) else { continue }
            let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            if let rows = object["harnesses"] as? [Any] {
                #expect(try samples.rows(name).count == rows.count && rows.count == 4, "\(name)")
            } else {
                let program = try #require((object["harness"] as? String).flatMap(HarnessProgram.init(rawValue:)), "\(name)")
                #expect(try HarnessInstallReplies.install(body, of: program).program == program, "\(name)")
            }
        }
    }

    @Test(arguments: [
        ("failed-proxy-unreachable", "The proxy of Studio doesn’t answer. Check its network or its proxy settings, then try again."),
        ("failed-proxy-refused", "The proxy of Studio doesn’t let it download this. Whoever runs that network can allow it."),
        ("failed-proxy-wants-sign-in", "The proxy of Studio wants a sign-in. Add it to the proxy settings of that computer."),
        ("failed-tls-untrusted", "The connection of Studio isn’t trusted. A company network or an antivirus program may be inspecting it."),
        ("failed-tls-expired", "The certificate on the connection has expired. Check the date and time of Studio."),
        ("failed-tls-wrong-host", "Something else answered in place of the download. Check the network of Studio, for example for a sign-in page."),
        ("failed-took-too-long", "Claude Code didn’t answer in time on Studio. Close other programs there, then try again."),
        ("download-failed-before-transfer", "The download didn’t finish. Check Studio’s internet connection, then try again."),
    ])
    func aFailedInstallationSaysWhatHelps(_ name: String, sentence: String) throws {
        let page = ProgramPage(.claudeCode, on: "Studio", .init(row: try samples.row(name)))
        #expect(page.kind == .failed && page.paragraphs == [sentence] && page.buttons.map(\.action) == [.install, .close], "\(page)")
    }

    /// CortexKit downloads no Pi, so the computer's own sentence says what is wrong with the person's.
    @Test(arguments: ["pi-changed-while-copied", "pi-needs-newer-node"])
    func aPiThatCantBeUsedIsExplainedByTheComputer(_ name: String) throws {
        let row = try samples.row(name, .pi)
        let page = ProgramPage(.pi, on: "Studio", .init(row: row))
        #expect(page.title == "Pi couldn’t be set up on Studio" && page.paragraphs.first == "The copy of Pi on Studio can’t be used.")
        #expect(page.served == row.reason && row.reason?.isEmpty == false && page.buttons.map(\.action) == [.close])
    }

    @Test(arguments: ["refusal-list-expired", "refusal-clock-wrong"])
    func aListThatIsNoGoodIsExplainedByTheComputer(_ name: String) throws {
        guard case .refusal(.moduleError(let code, let message, _, _)) = try samples.reply(name, to: .harnessInstall) else {
            Issue.record("\(name) isn't read as a refusal")
            return
        }
        let page = ProgramPage(.claudeCode, on: "Studio", .init(row: try samples.row("status-not-installed"),
                                                                trouble: .refused(code: code, message: message)))
        #expect(page.paragraphs == [try #require(message)] && page.served == nil && page.buttons.first?.action == .install)
    }

    /// No chat runs in a program that is switched off, whatever its state. So the way out is the switch, never an installation.
    @Test func aProgramThatIsSwitchedOffIsntOffered() throws {
        let ready = try off.row("ready")
        #expect(ready.isSwitchedOff && ready.state == .ready && !ready.isInstallable)
        #expect(try off.rows("ready").values.filter(\.isSwitchedOff).count == 1)
        let line = try #require(ProgramLine(ready, isSending: false, on: "Studio", namesComputer: true))
        #expect(line.words == "Claude Code is switched off on Studio. Switch it on in Alfonso on Studio, in the settings under Third-Party Harnesses.")
        #expect(line.button == nil)
        let page = ProgramPage(.claudeCode, on: "Studio", .init(row: ready))
        #expect(page.title == "Claude Code is switched off on Studio" && page.buttons.map(\.action) == [.close])
        #expect(ProgramPage(.claudeCode, on: "Studio", .init(row: try off.row("installing"))).kind == .runs, "what runs is still shown")
        #expect(try ProgramLine(samples.row("status-ready"), isSending: false, on: "Studio", namesComputer: true) == nil)
    }

    /// Third-Party Harnesses says the exact cause beside its codes and its English sentences. The pages say it in the app's language, and
    /// then nothing of the computer's own text stands on them.
    @Test(arguments: ["download-damaged", "download-failed", "program-has-fault", "program-missing"])
    func theCauseTakesThePlaceOfTheComputersText(_ name: String) throws {
        var recorded = try #require(JSONSerialization.jsonObject(with: Self.causes.data("\(name).row.json")) as? [String: Any])
        func page() throws -> ProgramPage {
            let reply = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["result": ["harnesses": [recorded]]]),
                                                            method: FedOperation.harnessStatus.rawValue)
            return ProgramPage(.claudeCode, on: "Studio", .init(row: try #require(try HarnessInstallReplies.status(reply)[.claudeCode])))
        }
        func text(_ page: ProgramPage) -> String { (page.paragraphs + [page.served ?? ""]).joined(separator: " ") }
        let with = try page(), says = try Self.sentence(of: recorded["causes"])
        let reason = String(try #require(recorded["reason"] as? String).prefix(40))
        #expect(recorded.removeValue(forKey: "causes") != nil)
        let without = try page()
        #expect(with.kind == without.kind && with.title == without.title && with.buttons == without.buttons)
        #expect(text(without).contains(reason) && !text(with).contains(reason) && with.served == nil, "\(with)")
        // A download that failed has a sentence of the app's own already.
        #expect(text(with).contains(says) == !name.hasPrefix("download"), "\(with)")
    }

    /// Of a refusal that has no sentence of the app's own, the cause says why.
    @Test(arguments: [("clock-wrong", true), ("version-list-old", true), ("program-in-use", false)])
    func theCauseOfARefusalSaysWhy(_ name: String, isShown: Bool) throws {
        let refusal = try JSONDecoder().decode(FedJSONValue.self, from: Self.causes.data("\(name).refusal.json"))
        guard case .object(let members) = refusal, case .string(let code)? = members["code"], case .string(let message)? = members["message"],
              case .object(let detail)? = members["detail"], let causes = detail["causes"] else {
            Issue.record("\(name) isn't a refusal")
            return
        }
        func page(_ causes: FedJSONValue?) throws -> ProgramPage {
            ProgramPage(.claudeCode, on: "Studio", .init(row: try samples.row("status-not-installed"),
                                                         trouble: .refused(code: code, message: message, causes: causes)))
        }
        let says = try Self.sentence(of: JSONSerialization.jsonObject(with: causes.jsonData()))
        let (with, without) = (try page(causes), try page(nil))
        #expect((with.paragraphs.first == says) == isShown && !with.paragraphs.contains(message))
        #expect((without.paragraphs == [message]) == isShown)
        // A code that this app doesn't know has only a general sentence, and the cause says more.
        let later = ProgramPage(.claudeCode, on: "Studio", .init(row: try samples.row("status-not-installed"),
                                                                 trouble: .refused(code: "from_a_later_version", message: message, causes: causes)))
        #expect(later.paragraphs.first == says && later.served == nil)
    }

    private static let causes = HarnessInstallSamples("thalamus-causes-health-v1-pretag")

    private static func sentence(of causes: Any?) throws -> String {
        let kept = Trouble.Causes(object: try JSONSerialization.data(withJSONObject: ["causes": try #require(causes)]))
        let first = try #require(Trouble(kept, module: "thalamus-harness", on: "Studio")?.first)
        try #require(first.isKnown)
        return CauseText().string(first.says)
    }

    @Test func aMessageToAProgramThatIsSwitchedOffSaysSo() throws {
        func problem(_ detail: [String: FedJSONValue]) -> SendProblem {
            SendProblem.forError(FedFailure.moduleError(code: "runner_refused", message: "words", detail: .object(.init(detail))),
                                 phoneIsOnline: true, at: Date(timeIntervalSince1970: 0), computerName: "Studio")
        }
        let off = problem(["runnerCode": .string("harness_broken"), "harness": .string("opencode2"), "cause": .string("switched_off")])
        #expect(off.title == "OpenCode 2 is switched off" && off.explanation.hasPrefix("This chat needs OpenCode 2, and it's switched off on Studio."))
        #expect(off.missingProgram == nil, "installing it wouldn't help")
        let broken = problem(["runnerCode": .string("harness_broken"), "harness": .string("opencode2")])
        #expect(broken.title == "OpenCode 2 doesn't start" && broken.missingProgram == .openCode)
    }
}
