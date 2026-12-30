import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct SendHarnessMissingTests {
    @Test(arguments: [("01-send-not-installed", false, true), ("02-send-broken", true, true), ("01-send-not-installed", false, false)])
    func theProgramCardOffersInstallationOnlyWhenItKnowsTheProgram(sample: String, broken: Bool, named: Bool) async throws {
        let rig = SendingRig()
        rig.driver.hands.around = { _ in .init(languages: ["en"], computers: ["studio": "Studio"]) }
        let url = TestFolders.fixtures.appendingPathComponent("phone-reader-harness-not-installed-v1/\(sample).json")
        var data = try Data(contentsOf: url)
        if !named {
            var envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var detail = try #require(envelope["detail"] as? [String: Any])
            try #require(detail.removeValue(forKey: "harness") != nil)
            envelope["detail"] = detail
            data = try JSONSerialization.data(withJSONObject: envelope)
        }
        rig.studio.answers("session.enqueue_user_message", try RecordedSendAnswer.decode(data))
        rig.studio.comes()
        let letter = SendingRig.letter("Hello")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { rig.driver.message(letter.id)?.hasStopped == true })
        let stopped = try #require(rig.driver.message(letter.id))
        let trouble = try #require(stopped.trouble())
        guard case .stopped(why: .noProgram(let harness, let isBroken), _, _) = stopped.state else {
            Issue.record("The recording did not reach the missing-program card")
            return
        }
        #expect(isBroken == broken)
        if named {
            #expect(harness == "claude-code")
            #expect(trouble.text.contains("Claude Code") && trouble.text.contains("Studio"))
            let help = try #require(trouble.help)
            guard case .installProgram(let id) = help else { Issue.record("The card has no installation action"); return }
            let program = try #require(HarnessProgram(chatHarness: id))
            let available = MissingProgram(program: program, isBroken: isBroken, computer: "Studio", stand: .offered)
            #expect(available.actions([]) {}.map(\.title) == ["Install…"])
        } else {
            #expect(harness == nil)
            #expect(trouble.help == nil)
            #expect(!trouble.title.isEmpty && !trouble.text.isEmpty)
            #expect(!trouble.line.contains("Claude Code"))
        }
    }
}
