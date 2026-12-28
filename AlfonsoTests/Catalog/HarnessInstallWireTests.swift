import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite struct HarnessInstallWireTests {
    private let samples = HarnessInstallSamples.desktop

    @Test func theSamplesAreTheRecordedOnes() throws {
        let sums = try samples.checkSums()
        #expect(sums.checked == 89 && sums.wrong.isEmpty, "\(sums.wrong)")
        #expect(try samples.names().count == 44)
    }

    @Test func bothOperationsGoToThirdPartyHarnessesExactlyAsBuilt() throws {
        for operation in [FedOperation.harnessStatus, .harnessInstall] {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "thalamus-harness")
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation.rawValue))
            #expect(FedManagementClient.identityFreeOperations.contains(operation.rawValue))
        }
        #expect(FedOperation.harnessStatus.schedulesAsRead && !FedOperation.harnessStatus.isMutation)
        #expect(FedOperation.harnessInstall.isMutation)
        for (name, program) in [("download-start", HarnessProgram.claudeCode), ("opencode-install", .openCode)] {
            let sent = try FedManagementClient.wireParams(HarnessInstallWire.installParams(program), harness: "h", sessionID: "s",
                                                          callerDirectory: "/", method: FedOperation.harnessInstall.rawValue).jsonData()
            #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == samples.params(name))
        }
        #expect(try samples.params("status-ready") == [:])
    }

    /// Every recorded reply, by its state or its code. A name that isn't here fails the test, so a new
    /// sample can't pass unread.
    @Test func everyRecordedReplyIsRead() throws {
        let claude: [String: ProgramRow.State] = [
            "download-before-headers": .installing, "download-failed": .failed, "download-failed-before-transfer": .failed,
            "download-failed-poll": .failed, "download-in-progress": .installing, "download-too-long": .failed,
            "explicit-known-broken": .needsUpdate, "explicit-missing": .failed, "explicit-not-a-file": .failed,
            "explicit-probe-failed": .failed, "failed-disk-full": .failed, "failed-internal": .failed,
            "failed-unsafe-path": .failed, "status-no-list": .notInstalled, "status-not-installed": .notInstalled,
            "status-ready": .ready,
        ]
        let openCode: [String: ProgramRow.State] = [
            "opencode-before": .notInstalled, "opencode-failed": .failed, "opencode-in-progress": .installing,
            "opencode-ready": .ready, "opencode-too-new": .notInstalled, "opencode-update-available": .ready,
        ]
        // What `harness.remove` answers is the same row. The phone never asks for it.
        let single: [String: (HarnessProgram, ProgramRow.State)] = [
            "download-joined": (.claudeCode, .installing), "download-retry": (.claudeCode, .installing),
            "download-start": (.claudeCode, .installing), "download-too-long-start": (.claudeCode, .installing),
            "opencode-install": (.openCode, .installing), "opencode-install-kept": (.openCode, .ready),
            "opencode-update": (.openCode, .installing), "opencode-remove": (.openCode, .notInstalled),
            "remove-nothing-recorded": (.claudeCode, .notInstalled), "remove-recorded": (.claudeCode, .notInstalled),
        ]
        for name in try samples.names() {
            if name.contains("refusal") {
                guard case .refusal(let failure) = try samples.reply(name, to: .harnessInstall) else {
                    Issue.record("\(name) isn't read as a refusal")
                    continue
                }
                #expect((failure as any Error).managementCode?.isEmpty == false, "\(name)")
            } else if let (program, state) = single[name] {
                let row = try HarnessInstallReplies.install(samples.body(name, to: .harnessInstall), of: program)
                #expect(row.state == state, "\(name)")
                #expect(throws: (any Error).self, "\(name) is about another program") {
                    try HarnessInstallReplies.install(samples.body(name, to: .harnessInstall), of: .antigravity)
                }
            } else {
                let rows = try samples.rows(name)
                #expect(Set(rows.keys) == Set(HarnessProgram.allCases), "\(name)")
                if let state = claude[name] {
                    #expect(rows[.claudeCode]?.state == state, "\(name)")
                } else {
                    #expect(rows[.openCode]?.state == (try #require(openCode[name], "\(name) is new")), "\(name)")
                }
            }
        }
    }

    @Test func theRowsSayWhatWasRecorded() throws {
        let running = try samples.row("opencode-in-progress", .openCode)
        #expect(running.receivedBytes == 4_196 && running.totalBytes == 145_000_000 && running.downloadBytes == 145_000_000)
        #expect(running.signIns == ["apikey:opencode-zen"] && running.canInstall && running.source == nil)
        let failed = try samples.row("download-failed")
        #expect(failed.failure == .checksumMismatch && failed.version == "2.1.9" && failed.source == "person")
        #expect(try samples.row("download-failed-before-transfer").failure == .downloadFailed)
        #expect(try samples.row("failed-disk-full").failure == .diskFull)
        #expect(try samples.row("failed-unsafe-path").failure == .unsafePath)
        #expect(try samples.row("failed-internal").failure == .other)
        #expect(try samples.row("explicit-missing").failure == .doesntStart)
        for name in ["explicit-missing", "explicit-not-a-file", "explicit-probe-failed", "explicit-known-broken"] {
            let row = try samples.row(name)
            #expect(row.settingsCopyFails && !row.isInstallable && row.canInstall, "\(name)")
        }
        #expect(try !samples.row("status-no-list").isInstallable)
        #expect(try samples.row("status-not-installed").isInstallable && samples.row("download-failed").isInstallable)
        #expect(try !samples.row("status-ready").isInstallable && !samples.row("download-in-progress").isInstallable)
    }

    private func status(_ rows: [[String: Any]]) throws -> [HarnessProgram: ProgramRow] {
        try HarnessInstallReplies.status(JSONSerialization.data(withJSONObject: ["harnesses": rows]))
    }

    /// A newer computer may name programs, states, reasons and owners this app doesn't know. Each costs at most what it's about.
    @Test func aNewWordNeverMakesTheReplyUnreadable() throws {
        let claude: [String: Any] = ["harness": "claude-code", "state": "not_installed", "can_install": true, "sign_ins": ["oauth:anthropic"]]
        #expect(try status([["harness": "something-new", "state": "ready"], claude]).keys.map(\.self) == [.claudeCode])
        let row = try #require(try status([[
            "harness": "claude-code", "state": "paused", "can_install": true, "label": "adored", "source": "neighbour",
            "reason_code": "bad_weather", "something": ["new": true],
        ]])[.claudeCode])
        #expect(row.state == .unknown && !row.isInstallable && row.source == "neighbour" && row.failure == .other)
        #expect(ProgramLine(row, isSending: false, on: "studio", namesComputer: false) == nil)
        #expect(ProgramPage(.claudeCode, on: "studio", .init(row: row)).buttons.map(\.action) == [.close], "an unknown state offers nothing")
    }

    @Test func aMemberOfAnotherShapeCostsOnlyItsRow() throws {
        let good: [String: Any] = ["harness": "opencode", "state": "ready", "can_install": true]
        let bad: [[String: Any]] = [
            ["harness": "claude-code", "state": "not_installed", "can_install": "yes"],
            ["harness": "claude-code", "state": "not_installed", "can_install": 1],
            ["harness": "claude-code", "state": "installing", "received_bytes": -4],
            ["harness": "claude-code", "state": "installing", "total_bytes": "4"],
            ["harness": "claude-code", "state": 3],
            ["harness": "claude-code"],
            ["harness": "claude-code", "state": "ready", "sign_ins": "oauth:anthropic"],
        ]
        for row in bad { #expect(Set(try status([row, good]).keys) == [.openCode], "\(row)") }
        #expect(Set(try status([["harness": "claude-code", "state": "ready"], ["harness": "claude-code", "state": "failed"], good]).keys)
                == [.openCode], "two rows of one program contradict each other")
        for body in ["[]", "{}", #"{"harnesses":{}}"#, "nonsense"] {
            #expect(throws: ManagementCallError.self, "\(body)") { try HarnessInstallReplies.status(Data(body.utf8)) }
        }
        #expect(try status([["harness": "claude-code", "state": "not_installed"]])[.claudeCode]?.isInstallable == false,
                "a computer that doesn't say it can isn't asked to")
    }

    /// The row names the sign-ins. The app has no table of its own.
    @Test func aProgramServesTheSignInsItsRowNames() throws {
        let row = try samples.row("status-not-installed")
        #expect(row.serves(signIn: "oauth:anthropic") && row.serves(signIn: "oauth:anthropic:work"))
        for id in ["oauth:anthropic-work", "oauth:anthropi", "apikey:anthropic", "antigravity:google", ""] {
            #expect(!row.serves(signIn: id), "\(id)")
        }
        let rows = try status([["harness": "claude-code", "state": "not_installed", "can_install": true, "sign_ins": [""]],
                               ["harness": "opencode", "state": "not_installed", "can_install": true]])
        #expect(rows[.claudeCode]?.serves(signIn: "") == false && rows[.claudeCode]?.serves(signIn: ":x") == false)
        #expect(rows[.openCode]?.serves(signIn: "apikey:opencode-zen") == false, "without the member nothing is said")
    }

    /// Chats and `harness.status` name OpenCode 2 differently.
    @Test func aChatsNameFindsItsProgram() {
        #expect(HarnessProgram(chatHarness: "claude-code") == .claudeCode)
        #expect(HarnessProgram(chatHarness: "antigravity") == .antigravity)
        #expect(HarnessProgram(chatHarness: "opencode2") == .openCode)
        #expect(HarnessProgram(chatHarness: "pi") == .pi && HarnessProgram(chatHarness: "opencode") == nil)
    }
}
