import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a paired phone gets from Third-Party Harnesses, recorded over the route of a phone that proved it
/// runs the released app. The set has no tag yet.
@Suite struct HarnessInstallPhoneSampleTests {
    private let samples = HarnessInstallSamples("thalamus-harness-install-phone-v1-pretag")

    @Test func theSamplesAreTheRecordedOnes() throws {
        let sums = try samples.checkSums()
        #expect(sums.checked == 13 && sums.wrong.isEmpty, "\(sums.wrong)")
        #expect(try samples.names() == ["install", "install-again", "install-declined", "install-unconfirmed", "remove-refused", "status"])
    }

    @Test func aPhoneReadsTheStatusAndStartsOneInstallation() throws {
        let rows = try samples.rows("status")
        #expect(Set(rows.keys) == Set(HarnessProgram.allCases))
        #expect(rows.values.allSatisfy { $0.state == .notInstalled })
        #expect(rows[.claudeCode]?.isInstallable == true && rows[.claudeCode]?.signIns == ["oauth:anthropic"])
        #expect(rows[.openCode]?.isInstallable == false)
        for name in ["install", "install-again"] {
            #expect(try samples.params(name) == HarnessInstallWire.installParams(.claudeCode) as NSDictionary)
            let row = try HarnessInstallReplies.install(samples.body(name, to: .harnessInstall), of: .claudeCode)
            #expect(row.state == .installing && row.receivedBytes == 0 && row.downloadBytes == 4, "\(name)")
        }
    }

    /// The person said no, or ran out of time. The computer started nothing, and the question stands.
    @MainActor
    @Test(arguments: ["install-declined", "install-unconfirmed"])
    func aNoReturnsToTheQuestion(_ name: String) async throws {
        guard case .refusal(.moduleError(let code, _, _, _)) = try samples.reply(name, to: .harnessInstall) else {
            Issue.record("\(name) isn't a refusal")
            return
        }
        let computer = ProgramComputer()
        let programs = ComputerPrograms(client: computer)
        await programs.read()
        await computer.answer(with: .refused(code))
        await programs.install(.claudeCode)?.value
        #expect(programs.troubles[.claudeCode] == .notVerified)
        #expect(ProgramPage(.claudeCode, on: "studio", .init(row: programs.rows[.claudeCode], trouble: .notVerified)).kind == .asks)
    }

    /// The phone has no operation for removing. The recorded refusal has the code that a phone gets, too,
    /// if the computer lets it do nothing.
    @Test func removingStaysWithTheComputer() throws {
        guard case .refusal(.moduleError(let code, _, _, _)) = try samples.reply("remove-refused", to: .harnessInstall) else {
            Issue.record("the refusal wasn't read")
            return
        }
        #expect(code == "caller_forbidden")
        #expect(!FedOperation.allCases.contains { $0.rawValue == "harness.remove" })
    }
}
