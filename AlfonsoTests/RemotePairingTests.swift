import CryptoKit
import Foundation
import SubcFed
import SubcFedTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@Suite(.serialized) @MainActor struct RemotePairingTests {
    @Test func savedPairingRetainsConfirmer() throws {
        let key = String(repeating: "ab", count: 32)
        let data = Data("""
            [{"peerPublicKeyHex":"\(key)","name":"Test VM","confirmedOn":"home-mac"}]
            """.utf8)
        let computers = try JSONDecoder().decode([PairedComputer].self, from: data)
        let encoded = try JSONEncoder().encode(computers)
        let rows = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: String]])
        #expect(rows == [["peerPublicKeyHex": key, "name": "Test VM", "confirmedOn": "home-mac"]])
    }

    @Test func olderListDecodesAndRoundTripsUnchanged() throws {
        let legacy = Data("""
            [{"peerPublicKeyHex":"\(Self.keyHex)","name":"Test VM"},
             {"peerPublicKeyHex":"\(String(repeating: "86", count: 32))","name":"Studio"}]
            """.utf8)
        let computers = try JSONDecoder().decode([PairedComputer].self, from: legacy)
        #expect(computers.map(\.name) == ["Test VM", "Studio"])
        #expect(computers.allSatisfy { $0.confirmedOn == nil })
        let encoded = try JSONEncoder().encode(computers)
        let oldRows = try #require(JSONSerialization.jsonObject(with: legacy) as? [[String: String]])
        let newRows = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: String]])
        #expect(oldRows == newRows)
    }

    @Test func grantSavesTheGrantsKeyAndNameOnlyOnce() async {
        let fixture = Fixture(outcome: .granted(key: Self.key, name: "Grant label"))
        await fixture.model.start(Self.target)?.value
        #expect(fixture.dialer.rows == [Self.target.registryRow])
        #expect(fixture.saved.isEmpty)
        let answer = fixture.model.confirm(true)
        #expect(fixture.model.step == .waiting(target: "Test VM", confirmer: "home-mac"))
        #expect(fixture.model.confirm(true) == nil)
        #expect(fixture.model.confirm(false) == nil)
        await answer?.value
        #expect(fixture.attempt.answers == [true])
        #expect(fixture.model.step == .granted)
        #expect(fixture.saved == [PairedComputer(peerPublicKeyHex: Self.keyHex, name: "Grant label", confirmedOn: "home-mac")])
        #expect(fixture.model.confirm(true) == nil)
    }

    @Test func aGrantWithTheWrongKeyNeverSavesEvenAfterTheCodesMatch() async {
        let fixture = Fixture(outcome: .granted(key: Data(repeating: 0x42, count: 32), name: "Wrong key"))
        await fixture.model.start(Self.target)?.value
        await fixture.model.confirm(true)?.value
        #expect(fixture.attempt.answers == [true])
        #expect(fixture.saved.isEmpty)
        #expect(fixture.message == .init(text: "Pairing with Test VM failed. Nothing was saved.", action: .tryAgain))
    }

    @Test func positiveMatchKeepsConfirmerOnlyForTheMatchingGrantKey() async {
        let fixture = Fixture(outcome: .granted(key: Self.key, name: "Test VM"))
        await fixture.model.start(Self.target)?.value
        let answer = fixture.model.confirm(true)
        #expect(fixture.hint == Self.hint)
        await answer?.value
        #expect(fixture.saved == [PairedComputer(peerPublicKeyHex: Self.keyHex, name: "Test VM", confirmedOn: "home-mac")])
        #expect(fixture.hint == nil)
    }

    @Test func aMismatchNeverSavesEvenIfGivenAGrant() async {
        let fixture = Fixture(outcome: .granted(key: Self.key, name: "Test VM"))
        await fixture.model.start(Self.target)?.value
        await fixture.model.confirm(false)?.value
        #expect(fixture.attempt.answers == [false])
        #expect(fixture.model.confirm(true) == nil)
        #expect(fixture.message == .init(text: "Nothing was paired. The codes didn't match.", action: .back))
        #expect(fixture.hint == nil)
        #expect(fixture.saved.isEmpty)
    }

    @Test func nonGrantOutcomesRequireExplicitActionsAndNeverSave() async {
        let denied = Fixture(outcome: .notGranted)
        await denied.model.start(Self.target)?.value
        await denied.model.confirm(true)?.value
        #expect(denied.message == .init(text: "Test VM didn't add this phone. It was declined, ran out of time, or was cancelled.", action: .tryAgain))
        #expect(denied.dialer.rows.count == 1)
        #expect(denied.saved.isEmpty)

        let lost = Fixture(outcome: .checkStatus)
        await lost.model.start(Self.target)?.value
        await lost.model.confirm(true)?.value
        #expect(lost.message == .init(text: "Test VM didn't answer in time.", action: .checkAgain))
        #expect(lost.dialer.checks == 0)
        #expect(lost.saved.isEmpty)
    }

    @Test(arguments: [false, true]) func unfinishedRowChecksOnlyOncePerTap(withHint: Bool) async {
        let fixture = Fixture()
        fixture.hint = withHint ? Self.hint : nil
        await fixture.model.inspectReceipt()
        #expect(!fixture.model.hasUnfinished)
        #expect(fixture.model.openUnfinished() == nil)
        fixture.dialer.hasReceipt = true
        await fixture.model.inspectReceipt()
        #expect(fixture.model.hasUnfinished)
        #expect(fixture.dialer.checks == 0)

        let gate = Gate()
        fixture.dialer.statusGate = gate
        fixture.dialer.status = .failure(.statusUnavailable)
        let check = fixture.model.openUnfinished()
        #expect(fixture.model.isChecking)
        #expect(fixture.model.openUnfinished() == nil)
        #expect(fixture.model.checkAgain() == nil)
        gate.open()
        await check?.value
        #expect(fixture.dialer.checks == 1)
        let waitingCopy = withHint ? "Test VM didn't answer in time." : "The computer didn't answer in time."
        #expect(fixture.message == .init(text: waitingCopy, action: .checkAgain))
        #expect(fixture.model.hasUnfinished)
        #expect(fixture.hint == (withHint ? Self.hint : nil))
        #expect(fixture.saved.isEmpty)

        fixture.dialer.statusGate = nil
        fixture.dialer.status = .success(.notGranted)
        await fixture.model.checkAgain()?.value
        #expect(fixture.dialer.checks == 2)
        let deniedCopy = withHint
            ? "Test VM didn't add this phone. It was declined, ran out of time, or was cancelled."
            : "The computer didn't add this phone."
        #expect(fixture.message == .init(text: deniedCopy, action: .tryAgain))
        #expect(!fixture.model.retry())
        #expect(fixture.saved.isEmpty)
    }

    @Test func aRecoveredGrantRequiresTheStoredTargetKey() async {
        for hint in [Self.hint, nil, .init(targetKey: "another key", targetName: "Unrelated", confirmerName: "Unrelated")] {
            let fixture = Fixture()
            fixture.hint = hint
            fixture.dialer.hasReceipt = true
            fixture.dialer.status = .success(.granted(key: Self.key, name: "Registry name at recovery"))
            await fixture.model.inspectReceipt()
            #expect(fixture.saved.isEmpty)
            await fixture.model.openUnfinished()?.value
            if hint == Self.hint {
                #expect(fixture.saved == [PairedComputer(peerPublicKeyHex: Self.keyHex,
                    name: "Registry name at recovery", confirmedOn: "home-mac")])
            } else {
                #expect(fixture.saved.isEmpty)
                #expect(fixture.message?.text.hasSuffix("failed. Nothing was saved.") == true)
            }
            #expect(fixture.dialer.rows.isEmpty)
            #expect(!fixture.model.hasUnfinished)
        }
    }

    @Test func remotePairingErrorsHaveHumanCopyAndNeverSave() async {
        let cases: [(FedRemotePairingError, String, RemotePairingMessage.Action)] = [
            (.refused(code: "fed_not_allowed"), "Test VM doesn't let other computers add phones yet. On Test VM, open Computers and turn on Add phones to this computer for the computer you're at, or run ck callosum remote-pair allow <that computer> --classes phone there. Use --classes phone,app if it should keep adding desktop apps too.", .none),
            (.refused(code: "fed_class_not_allowed"), "Test VM doesn't accept phones.", .none),
            (.refused(code: "secret_future_code"), "Test VM refused to add this phone.", .none),
            (.cancelled, "The pairing was cancelled.", .tryAgain),
            (.unavailable, "Start Add a phone or app on another computer first, then try again. If you already did, check that Test VM is on and reachable.", .tryAgain),
            (.storageUnavailable, "This phone couldn't save the pairing.", .tryAgain),
            (.noReceipt, "There's nothing left to check.", .back),
        ] + [.protocolViolation, .wrongClass, .wrongTargetKey, .invalidTarget, .matchRequired, .alreadyAnswered]
            .map { ($0, "Pairing with Test VM failed. Nothing was saved.", .tryAgain) }
        for (error, text, action) in cases {
            let expected = RemotePairingMessage(text: text, action: action)
            let connecting = Fixture()
            connecting.dialer.pairError = error
            await connecting.model.start(Self.target)?.value
            #expect(connecting.message == expected, "connecting: \(error)")
            #expect(connecting.dialer.rows.count == 1)
            #expect(connecting.saved.isEmpty)

            let waiting = Fixture()
            waiting.attempt.result = .failure(error)
            await waiting.model.start(Self.target)?.value
            await waiting.model.confirm(true)?.value
            #expect(waiting.message == expected, "waiting: \(error)")
            #expect(waiting.attempt.answers == [true])
            #expect(waiting.dialer.checks == 0)
            #expect(waiting.saved.isEmpty)
        }
    }

    @Test func statusUnavailableLeavesTheStepAndAllowsANewTap() async {
        let fixture = Fixture(outcome: .checkStatus)
        await fixture.model.start(Self.target)?.value
        await fixture.model.confirm(true)?.value
        let previous = fixture.model.step
        #expect(fixture.model.hasUnfinished)
        fixture.dialer.status = .failure(.statusUnavailable)
        await fixture.model.checkAgain()?.value
        #expect(fixture.model.step == previous)
        #expect(!fixture.model.isChecking)
        #expect(fixture.dialer.checks == 1)
        #expect(fixture.hint == Self.hint)
        #expect(fixture.model.hasUnfinished)
        #expect(fixture.saved.isEmpty)
    }

    @Test func recoveredRetryNeverSelectsTheHintsOfferedComputer() async {
        let fixture = Fixture()
        let offeredRow = Self.target.registryRow
        let offered = AddComputerModel { [offeredRow] }
        await offered.refresh()
        #expect(offered.offered(paired: [], phoneKeyHex: Self.phoneKey).map(\.key) == [Self.hint.targetKey])
        fixture.hint = Self.hint
        fixture.dialer.hasReceipt = true
        await fixture.model.inspectReceipt()
        await fixture.model.openUnfinished()?.value
        #expect(!fixture.model.retry())
        #expect(fixture.dialer.rows.isEmpty)
        fixture.model.leave()
    }

    @Test func cancelledWaitCannotSaveALateGrant() async {
        let fixture = Fixture(outcome: .granted(key: Self.key, name: "Test VM"))
        fixture.attempt.gate = Gate()
        await fixture.model.start(Self.target)?.value
        let answer = fixture.model.confirm(true)
        await fixture.attempt.answerStarted.wait()
        fixture.model.cancel()
        fixture.attempt.gate?.open()
        await answer?.value
        #expect(fixture.saved.isEmpty)
        await fixture.attempt.cancelled.wait()
        #expect(fixture.attempt.answers == [true])
    }

    @Test func stoppingAWaitOffersReceiptRecoveryAfterRetirement() async {
        let fixture = Fixture()
        fixture.attempt.gate = Gate()
        await fixture.model.start(Self.target)?.value
        let answer = fixture.model.confirm(true)
        await fixture.attempt.answerStarted.wait()
        fixture.dialer.hasReceipt = true
        let stopped = fixture.model.cancel()
        #expect(fixture.model.checkAgain() == nil)
        fixture.attempt.gate?.open()
        await answer?.value
        await stopped?.value
        #expect(fixture.message == .init(text: "Stopped waiting for Test VM. It may still have added this phone.", action: .checkAgain))
        #expect(!fixture.model.retry())
        #expect(fixture.dialer.checks == 0)
    }

    @Test func backingOutOfAWaitRetiresOnceAndExplainsRecoveryInTheRow() async {
        let fixture = Fixture()
        fixture.attempt.gate = Gate()
        await fixture.model.start(Self.target)?.value
        let answer = fixture.model.confirm(true)
        await fixture.attempt.answerStarted.wait()
        fixture.dialer.hasReceipt = true
        let hidden = fixture.model.pageHidden()
        fixture.model.leave() // onDisappear, after navigation has already initiated retirement.
        fixture.attempt.gate?.open()
        await answer?.value
        await hidden?.value
        #expect(fixture.attempt.cancelCount == 1)
        #expect(fixture.model.hasUnfinished)
        #expect(fixture.model.unfinishedText == "Stopped waiting for Test VM. It may still have added this phone.")
        #expect(fixture.dialer.checks == 0)
    }

    @Test func failedReceiptReadKeepsTheRowReachable() async {
        let fixture = Fixture()
        await fixture.model.inspectReceipt()
        #expect(!fixture.model.hasUnfinished)
        fixture.dialer.receiptError = .storageUnavailable
        await fixture.model.inspectReceipt()
        #expect(fixture.model.hasUnfinished)
    }

    @Test func anOlderReceiptReadCannotRestoreTheUnfinishedRow() async {
        let fixture = Fixture()
        let gate = Gate()
        fixture.dialer.receiptGate = gate
        fixture.dialer.hasReceipt = true
        let old = Task { await fixture.model.inspectReceipt() }
        await fixture.dialer.receiptStarted.wait()
        fixture.dialer.receiptGate = nil
        fixture.dialer.hasReceipt = false
        await fixture.model.inspectReceipt()
        gate.open()
        await old.value
        #expect(!fixture.model.hasUnfinished)
    }

    @Test func aStartThatFailsBeforeTheSDKEntersPreservesLabels() async {
        let fixture = Fixture()
        fixture.hint = Self.hint
        fixture.dialer.hasReceipt = true
        fixture.dialer.pairError = .unavailable
        await fixture.model.inspectReceipt()
        await fixture.model.start(Self.target)?.value
        #expect(fixture.hint == Self.hint)
    }

    @Test func startingHidesRecoveryAndCompareCannotOpenIt() async {
        let fixture = Fixture()
        fixture.dialer.hasReceipt = true
        await fixture.model.inspectReceipt()
        await fixture.model.start(Self.target)?.value
        #expect(!fixture.model.hasUnfinished)
        // Even if a receipt read says present, a live comparison is not a status query.
        await fixture.model.inspectReceipt()
        #expect(fixture.model.openUnfinished() == nil)
    }

    @Test func presentersKeepTheirModelsAndRetireBeforePopInspection() throws {
        func source(_ path: String) throws -> String {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let firstRun = try source("Alfonso/Pairing/PairComputerView.swift")
        let add = try source("Alfonso/Computers/ComputersPage.swift")
        #expect(firstRun.contains("if remotePairing == nil {"), "the shared list must retain the presenter model")
        #expect(add.contains("PairingComputerList(environment:"), "the sheet must reuse the same presenter ownership")
        let remote = try source("Alfonso/Pairing/RemotePairingScreen.swift")
        #expect(remote.contains("func viewWillDisappear("))
        #expect(remote.contains("model.pageHidden()"), "the remote page must initiate retirement synchronously at pop")
    }

    @Test func connectionSettingsNeverRewritesThePairedList() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let urls = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Alfonso/Diagnostics"),
                                                               includingPropertiesForKeys: nil)
        let pages = urls.filter { $0.pathExtension == "swift" }
        try #require(pages.contains { $0.lastPathComponent == "DiagnosticsRepairPages.swift" })
        for path in pages + [root.appendingPathComponent("Alfonso/Fed/ConnectionSettingsView.swift")] {
            let text = try String(contentsOf: path, encoding: .utf8)
            #expect(!text.contains("PairedComputerList.save("), "\(path.lastPathComponent) must not rewrite pairings")
            #expect(!text.contains("applyConnectionSettings("), "\(path.lastPathComponent) must not reconnect all computers")
        }
        let environment = try String(contentsOf: root.appendingPathComponent("Alfonso/AppEnvironment.swift"), encoding: .utf8)
        #expect(environment.contains("Self.transport(account: account, computers: PairedComputerList.load(), reusing: link)"))
    }

    @Test func theProductionPresentersUseOneEnvironmentOwnerAndSdkClient() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let dialer = try source("Alfonso/Pairing/FedRemotePairing.swift")
        #expect(dialer.contains("private let client: SubcFedClient"))
        #expect(!dialer.contains("private func receiptClient()"))
        #expect(try source("Alfonso/Pairing/PairComputerView.swift").contains("environment.remotePairingOwner("))
        #expect(try source("Alfonso/Computers/ComputersPage.swift").contains("PairingComputerList(environment:"))
    }

    @Test func realAdapterChecksForAReceiptWithoutConnecting() async throws {
        let privateKey = Data(repeating: 0x6c, count: 32)
        let store = try FedMemoryPrivateKeyStore(noisePrivateKey: privateKey)
        let noise = try FedNoiseKeyPair(privateKey: privateKey)
        let identity = try FedRendezvousIdentity(
            accountId: UUID().uuidString, tokenId: "test", tokenVersion: "1", deviceToken: "fixture",
            x25519Key: noise, ed25519PrivateKey: Data(repeating: 0x72, count: 32))
        let pin = try RdvAccountSigningKeyPin(keyId: "fixture", ed25519PubkeyHex: Self.keyHex)
        let config = FedRendezvousClient.Configuration(
            controlURL: try #require(URL(string: "wss://unused.invalid")), identity: identity, signingKeyPin: pin)
        let rendezvous = FedRendezvousClient(configuration: config)
        let dialer = try FedRemotePairingDialer(phoneKey: noise.publicKey, keyStore: store) { connect in
            #expect(!connect)
            return rendezvous
        }
        #expect(try await !dialer.hasReceipt())
        #expect(await rendezvous.state == .disconnected)
    }

    @Test func relaunchedReceiptGrantWithAMismatchedHintDoesNotSaveThroughTheRealAdapter() async throws {
        let scenario = try RealRemotePairingScenario()
        let misleadingHint = RemotePairingHint(
            targetKey: HexEncoding.encode(scenario.device.publicKey),
            targetName: "Stale saved name", confirmerName: "Stale confirmer")
        try await scenario.withRecovery(reply: .granted, hint: misleadingHint) { recovery in
            await recovery.model.inspectReceipt()
            #expect(recovery.model.hasUnfinished)
            #expect(recovery.saved.isEmpty)

            await recovery.model.openUnfinished()?.value

            #expect(recovery.message?.text == "Pairing with Stale saved name failed. Nothing was saved.")
            #expect(recovery.saved.isEmpty)
            #expect(!recovery.model.hasUnfinished)
            let hasReceipt = try await recovery.dialer.hasReceipt()
            #expect(!hasReceipt)
        }
    }

    @Test func relaunchedNotGrantedReceiptSavesNothingAndTryAgainReturnsToTheAccountList() async throws {
        let scenario = try RealRemotePairingScenario()
        try await scenario.withRecovery(reply: .notGranted) { recovery in
            await recovery.model.inspectReceipt()
            await recovery.model.openUnfinished()?.value

            #expect(recovery.saved.isEmpty)
            #expect(recovery.model.step == .message(.notGranted(nil)))
            #expect(!recovery.model.hasUnfinished)
            let hasReceipt = try await recovery.dialer.hasReceipt()
            #expect(!hasReceipt)
            let requestsBeforeRetry = recovery.log.rendezvousRequests
            // Recovery has no selected row. Try again dismisses this screen so
            // the person can choose again from the account's signed list.
            #expect(!recovery.model.retry())
            #expect(recovery.log.rendezvousRequests == requestsBeforeRetry)
        }
    }

    @Test func relaunchedUnreadableStatusKeepsTheReceiptAndCheckAgainUntilALaterGrant() async throws {
        let scenario = try RealRemotePairingScenario()
        try await scenario.withRecovery(reply: .statusUnreachable) { recovery in
            await recovery.model.inspectReceipt()
            await recovery.model.openUnfinished()?.value

            #expect(recovery.saved.isEmpty)
            #expect(recovery.model.step == .message(.answerLost(nil)))
            #expect(recovery.message?.action == .checkAgain)
            #expect(!recovery.model.isChecking)
            #expect(recovery.model.hasUnfinished)
            let hasReceipt = try await recovery.dialer.hasReceipt()
            #expect(hasReceipt)
        }

        // A new adapter and model exercise the later launch against the receipt
        // that the unreadable status answer left in the real Keychain store.
        let hint = RemotePairingHint(targetKey: HexEncoding.encode(scenario.target.publicKey),
                                     targetName: RealRemotePairingScenario.registryName, confirmerName: "home-mac")
        try await scenario.withRecovery(reply: .granted, hint: hint) { recovery in
            await recovery.model.inspectReceipt()
            #expect(recovery.model.hasUnfinished)
            await recovery.model.openUnfinished()?.value

            #expect(recovery.model.step == .granted)
            #expect(recovery.saved.map(\.peerPublicKeyHex) == [HexEncoding.encode(scenario.target.publicKey)])
            let hasReceipt = try await recovery.dialer.hasReceipt()
            #expect(!hasReceipt)
        }
    }

    @Test func localHintsIsolateAllScopeComponentsAndKeepOldScopedRecords() throws {
        let suite = "remote-pairing-hints-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var account = FedSettings()
        account.accountULID = "one"
        account.accountKeyId = "key1"
        account.accountSigningPubkeyHex = Self.keyHex
        let first = RemotePairingHints.local(account: account, phoneKey: Self.phoneKey, defaults: defaults)
        let legacy = ["scope": "one:key1:\(Self.keyHex):\(Self.phoneKey)", "hint": [
            "targetKey": Self.hint.targetKey, "targetName": Self.hint.targetName, "confirmerName": Self.hint.confirmerName,
        ]] as [String: Any]
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "fed.remote-pairing.labels")
        #expect(first.read() == Self.hint)
        let differentPhone = RemotePairingHints.local(account: account, phoneKey: Self.keyHex, defaults: defaults)
        var differentAccount = account; differentAccount.accountULID = "two"
        var differentID = account; differentID.accountKeyId = "key2"
        var differentPin = account; differentPin.accountSigningPubkeyHex = Self.phoneKey
        let others = [differentPhone] + [differentAccount, differentID, differentPin].map {
            RemotePairingHints.local(account: $0, phoneKey: Self.phoneKey, defaults: defaults)
        }
        let otherHint = RemotePairingHint(targetKey: Self.phoneKey, targetName: "Other", confirmerName: "Confirmer")
        for other in others {
            #expect(other.read() == nil)
            other.write(otherHint)
            #expect(other.read() == otherHint)
            #expect(first.read() == Self.hint)
        }
        first.write(Self.hint)
        first.write(nil)
        #expect(first.read() == nil)
        #expect(others.allSatisfy { $0.read() == otherHint })
    }

    @Test func anotherPresenterCannotReadOrReplaceALiveWaitAndJoinsItsRetirement() async {
        let fixture = Fixture()
        let replacement = fixture.makeModel()
        fixture.dialer.hasReceipt = true
        await replacement.inspectReceipt()
        #expect(replacement.hasUnfinished)
        await fixture.model.start(Self.target)?.value
        fixture.attempt.gate = Gate()
        fixture.attempt.cancelGate = Gate()
        let answer = fixture.model.confirm(true)
        await fixture.attempt.answerStarted.wait()
        let before = fixture.dialer.receiptReads
        await replacement.inspectReceipt()
        #expect(fixture.dialer.receiptReads == before)
        #expect(replacement.start(Self.target) == nil)
        #expect(replacement.openUnfinished() == nil)

        let pop = fixture.model.pageHidden()
        await fixture.attempt.cancelEntered.wait()
        let check = replacement.openUnfinished()
        #expect(check != nil)
        #expect(fixture.dialer.checks == 0)
        #expect(fixture.dialer.receiptReads == before)
        fixture.attempt.cancelGate?.open()
        fixture.attempt.gate?.open()
        await answer?.value
        await check?.value
        await pop?.value
        #expect(fixture.dialer.checks == 1)
        #expect(fixture.dialer.rows.count == 1)
        #expect(fixture.saved.isEmpty)
    }

    @Test func popDropsALateStatusGrantAndTheReplacementWaitsForTheLookup() async {
        let fixture = Fixture()
        let replacement = fixture.makeModel()
        fixture.dialer.hasReceipt = true
        await fixture.model.inspectReceipt()
        fixture.dialer.statusGate = Gate()
        fixture.dialer.status = .success(.granted(key: Self.key, name: "Late"))
        let check = fixture.model.openUnfinished()
        await fixture.dialer.statusStarted.wait()
        let pop = fixture.model.pageHidden()
        let connection = replacement.start(Self.target)
        #expect(connection != nil)
        await fixture.dialer.cancelEntered.wait()
        #expect(fixture.dialer.rows.isEmpty)
        fixture.dialer.statusGate?.open()
        await check?.value
        await connection?.value
        await pop?.value
        #expect(fixture.saved.isEmpty)
        #expect(fixture.dialer.rows.count == 1)
    }

    @Test func cancelledDialMustFinishBeforeAnotherPresenterInspects() async {
        let fixture = Fixture()
        let replacement = fixture.makeModel()
        fixture.dialer.pairGate = Gate()
        let connection = fixture.model.start(Self.target)
        await fixture.dialer.pairStarted.wait()
        fixture.model.leave()
        await fixture.dialer.cancelEntered.wait()
        let probe = Task { await replacement.inspectReceipt() }
        #expect(fixture.dialer.receiptReads == 0)
        fixture.dialer.pairGate?.open()
        await connection?.value
        await probe.value
        #expect(fixture.dialer.receiptReads == 1)
        #expect(fixture.attempt.cancelCount == 1)
    }

    @Test func anAcceptedGrantFinishesSavingAfterThePageLeaves() async {
        let fixture = Fixture(outcome: .granted(key: Self.key, name: "Test VM"))
        fixture.saveGate = Gate()
        await fixture.model.start(Self.target)?.value
        let confirm = fixture.model.confirm(true)
        await fixture.saveStarted.wait()
        #expect(fixture.model.step == .saving)
        #expect(fixture.model.pageHidden() == nil)
        fixture.model.leave()
        #expect(fixture.makeModel().start(Self.target) == nil)
        fixture.saveGate?.open()
        await confirm?.value
        #expect(fixture.model.step == .granted)
        #expect(fixture.saved.map(\.name) == ["Test VM"])
    }

    @Test func commandsUseTheWholeFingerprintAndOnlyConfirmedComputersShowTheHold() throws {
        let computer = PairedComputer(peerPublicKeyHex: Self.keyHex, name: "Test VM", confirmedOn: "home-mac")
        let refusal = SecretRefusal(code: "fed_not_exposed")
        let hold = try #require(RemotePairingVaultHold(refusal: refusal, computer: computer))
        #expect(hold.text == "Confirm this phone on Test VM first. Until then, its secrets can't be used from this phone. On Test VM, open Computers and allow vault use for this phone, or run the command below.")
        #expect(RemotePairingVaultHold(refusal: refusal, computer: nil) == nil)
        #expect(RemotePairingVaultHold(refusal: refusal, computer: .init(peerPublicKeyHex: Self.keyHex, name: "Test VM")) == nil)
        #expect(RemotePairingVaultHold(refusal: SecretRefusal(code: "another_code"), computer: computer) == nil)
        #expect(RemotePairingVaultHold.command(fingerprint: Self.fingerprint) == "ck callosum vault-hold clear ec2525531d1d24d613cdc1432f7e39fa")
        #expect(RemotePairingScreen.spokenCode("482 913") == "4 8 2, 9 1 3")
    }

    /// The person pastes the line into a shell that the phone doesn't know, and somebody else can have chosen the computer's
    /// name. So the line holds no name, only the first 16 bytes of each key's SHA-256.
    @Test(arguments: ["Test VM", #"x\'; echo INJECTED #"#]) func theCommandNamesBothDevicesByTheirKeys(name: String) throws {
        let computer = RemotePairingTarget(computer: .init(key: Self.keyHex, name: name, online: true), registryRow: Self.target.registryRow)
        let page = RemotePairingInstructions(target: computer, model: Fixture().model, phoneFingerprint: Self.fingerprint)
        func texts(_ view: UIView) -> [String] {
            [(view as? UILabel)?.text ?? (view as? UITextView)?.text ?? view.accessibilityLabel].compactMap(\.self) + view.subviews.flatMap(texts)
        }
        let shown = page.render(width: 361, category: .large).flatMap { texts($0.make()) }
        let key = SHA256.hash(data: Self.key).prefix(16).map { String(format: "%02x", $0) }.joined()
        let command = "ck callosum remote-pair add \(key) \(Self.fingerprint)"
        #expect(shown.contains { $0.contains(command) } && !shown.contains { $0.contains("remote-pair") && $0.contains(name) }, "\(shown)")
        #expect(shown.contains { $0.contains("open Computers and choose Add a phone or app on \(name)'s card") })
        #expect(RemotePairingInstructions.remoteCommand(computerKey: "", phone: Self.fingerprint) == nil)
    }

    @Test func copyCommandUsesTheInjectedClipboard() throws {
        let name = UIPasteboard.Name("io.cortexkit.alfonso.tests.pairing-command.\(UUID().uuidString)")
        let clipboard = try #require(UIPasteboard(name: name, create: true))
        defer { UIPasteboard.remove(withName: name) }
        let destination = TextCopyDestination(pasteboard: clipboard)
        for command in [
            try #require(RemotePairingInstructions.remoteCommand(computerKey: Self.keyHex, phone: Self.fingerprint)),
            RemotePairingVaultHold.command(fingerprint: Self.fingerprint),
        ] {
            PairingCommandText(command: command, copyDestination: destination).copyCommand()
            #expect(clipboard.string == command)
        }
    }

    @Test(arguments: [false, true]) func forwardedSecretUseShowsHoldOnlyForTheVaultComputer(remoteVault: Bool) async throws {
        let context = await vaultRefusalContext(remoteVault: remoteVault)
        let record = try SecretUseV2Samples.record("single-phone-get.json")
        context.store.apply(page: .init(records: [record], unreadable: []))
        let model = context.store.secretUseModel(for: record)
        model.chosenDuration = .hour
        await model.allow(record, store: context.store, computer: "Asking computer", now: SecretSessionFixture.issuedAt)
        #expect(model.stage == .choosing)
        #expect(model.vaultHold?.text == (remoteVault ? Self.vaultHoldCopy : nil))
        #expect(await context.asking.calls(.secretApprove).isEmpty)
        #expect(await context.vault.calls(.secretApprove).count == 1)
        #expect(await context.asking.calls(.consentAnswer).isEmpty)
        #expect(await context.vault.calls(.consentAnswer).isEmpty)
    }

    @Test(arguments: [false, true]) func forwardedFlowShowsHoldOnlyForTheVaultComputer(remoteVault: Bool) async throws {
        let context = await vaultRefusalContext(remoteVault: remoteVault)
        let record = try FlowSecretsV2Samples.phoneRecord()
        context.store.apply(page: .init(records: [record], unreadable: []))
        let model = context.store.flowSecretsModel(for: record)
        await model.allow(record, store: context.store, computer: "Asking computer", now: SecretSessionFixture.issuedAt)
        #expect(model.stage == .choosing)
        #expect(model.vaultHold?.text == (remoteVault ? Self.vaultHoldCopy : nil))
        #expect(await context.asking.calls(.secretApprove).isEmpty)
        #expect(await context.vault.calls(.secretApprove).count == 1)
        #expect(await context.asking.calls(.consentAnswer).isEmpty)
        #expect(await context.vault.calls(.consentAnswer).isEmpty)
    }

    @Test(arguments: [false, true]) func refusedDepositShowsHoldWithoutResending(remoteVault: Bool) async throws {
        let fixture = SecretSessionFixture()
        let vault = SecretFakeVault(computerID: Self.keyHex)
        await vault.always(.secretDeposit, .errorFrame("fed_not_exposed"))
        let paired = Self.pairedVaultComputers(remoteVault: remoteVault)
        let model = SecretEntryModel(session: fixture.session(over: vault, pairedComputers: paired), computerName: "Test VM")
        model.name = "key"
        model.host = "example.test"
        model.apiKey = "fixture-key-0001"
        #expect(await !model.store())
        guard case let .failed(line, canRetry) = model.phase else { Issue.record("Expected a refusal"); return }
        #expect(!canRetry)
        #expect(model.pending == nil)
        #expect(model.apiKey.isEmpty)
        #expect(model.vaultHold?.text == (remoteVault ? Self.vaultHoldCopy : nil))
        #expect(line.text.contains("Confirm this phone") == remoteVault)
        #expect(await vault.calls(.secretDeposit).count == 1)
    }

    private func vaultRefusalContext(remoteVault: Bool) async -> (asking: SecretFakeVault, vault: SecretFakeVault, store: ElicitationStore) {
        let fixture = SecretSessionFixture()
        let asking = SecretFakeVault(computerID: Self.phoneKey, memberID: SecretForwardedVectors.askingMemberID)
        let vault = SecretFakeVault(computerID: Self.keyHex, memberID: SecretForwardedVectors.homeMemberID)
        await vault.always(.secretApprove, .errorFrame("fed_not_exposed"))
        let paired = Self.pairedVaultComputers(remoteVault: remoteVault)
        let store = ElicitationStore(clients: [asking, vault], now: { SecretSessionFixture.issuedAt }, makeSecretSession: { client in
            fixture.session(over: client as? SecretFakeVault, pairedComputers: paired)
        })
        return (asking, vault, store)
    }

    private static func pairedVaultComputers(remoteVault: Bool) -> [PairedComputer] {
        [PairedComputer(peerPublicKeyHex: phoneKey, name: "Asking computer", confirmedOn: remoteVault ? nil : "Other confirmer"),
         PairedComputer(peerPublicKeyHex: keyHex, name: "Test VM", confirmedOn: remoteVault ? "home-mac" : nil)]
    }

    private static let vaultHoldCopy = "Confirm this phone on Test VM first. Until then, its secrets can't be used from this phone. On Test VM, open Computers and allow vault use for this phone, or run the command below."

    @Test func renderPhoneScreens() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            try await render("01-computer", style: style, folder: folder, host:
                RemotePairingInstructions(target: Self.target, model: Fixture().model, phoneFingerprint: Self.fingerprint))
            let connecting = Fixture()
            let connectGate = Gate()
            connecting.dialer.pairGate = connectGate
            let connection = connecting.model.start(Self.target)
            #expect(connecting.model.step == .connecting("Test VM"))
            try await renderStep("02-connecting", model: connecting.model, style: style, folder: folder)
            connectGate.open()
            await connection?.value

            let compare = Fixture()
            await compare.model.start(Self.target)?.value
            #expect(compare.model.step == .compare(code: "482 913", target: "Test VM", confirmer: "home-mac"))
            try await renderStep("03-compare", model: compare.model, style: style, folder: folder)

            let waiting = Fixture()
            let answerGate = Gate()
            waiting.attempt.gate = answerGate
            await waiting.model.start(Self.target)?.value
            let answer = waiting.model.confirm(true)
            #expect(waiting.model.step == .waiting(target: "Test VM", confirmer: "home-mac"))
            try await renderStep("04-waiting", model: waiting.model, style: style, folder: folder)
            answerGate.open()
            await answer?.value

            let denied = Fixture()
            await denied.model.start(Self.target)?.value
            await denied.model.confirm(true)?.value
            #expect(denied.message == .notGranted("Test VM"))
            try await renderStep("05-not-granted", model: denied.model, style: style, folder: folder)

            let unavailable = Fixture()
            unavailable.dialer.pairError = .unavailable
            await unavailable.model.start(Self.target)?.value
            #expect(unavailable.message == .failure(.unavailable, target: "Test VM"))
            try await renderStep("06-unavailable", model: unavailable.model, style: style, folder: folder)

            let hold = try #require(RemotePairingVaultHold(
                refusal: SecretRefusal(code: "fed_not_exposed"),
                computer: PairedComputer(peerPublicKeyHex: Self.keyHex, name: "Test VM", confirmedOn: "home-mac")))
            let vaultNotice = VaultHoldReferencePage(hold: hold, fingerprint: Self.fingerprint, showsBar: true)
            try await render("07-vault-refusal", style: style, folder: folder, host: vaultNotice)
        }
    }

    private func renderStep(_ name: String, model: RemotePairingModel, style: UIUserInterfaceStyle, folder: URL) async throws {
        defer { model.leave() }
        try await render(name, style: style, folder: folder, host: RemotePairingScreen(model: model, onGranted: {}))
    }

    private func render<Content: View>(
        _ name: String, style: UIUserInterfaceStyle, folder: URL, @ViewBuilder content: () -> Content
    ) async throws {
        try await render(name, style: style, folder: folder, host: UIHostingController(rootView: NavigationStack { content() }))
    }

    private func render(_ name: String, style: UIUserInterfaceStyle, folder: URL, host: UIViewController) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        #expect(window.bounds.width == 402)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(png.count > 10_000)
        let file = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
        try png.write(to: file, options: .atomic)
        print("Remote pairing render: \(file.path)")
    }

    fileprivate static let key = Data(repeating: 0xab, count: 32)
    fileprivate static let keyHex = String(repeating: "ab", count: 32)
    fileprivate static let phoneKey = String(repeating: "71", count: 32)
    fileprivate static let fingerprint = "ec2525531d1d24d613cdc1432f7e39fa"
    fileprivate static let hint = RemotePairingHint(targetKey: keyHex, targetName: "Test VM", confirmerName: "home-mac")
    fileprivate static let target = RemotePairingTarget(
        computer: AccountComputer(key: keyHex, name: "Test VM", online: true),
        registryRow: RdvRegistryRow(
            x25519PubkeyHex: keyHex, ed25519PubkeyHex: keyHex, name: "Test VM", platform: "linux",
            candidates: [], lastSeenMs: "0", online: true, reenrolledAfterTombstone: false, capabilities: ["fed-serve"]))
}

@MainActor private final class Fixture {
    let attempt = Attempt()
    lazy var dialer = Dialer(attempt: attempt)
    lazy var owner = RemotePairingOwner(dialer: dialer)
    var saved: [PairedComputer] = []
    var hint: RemotePairingHint?
    var saveGate: Gate?
    let saveStarted = Gate()
    lazy var model = makeModel()

    init(outcome: RemotePairingOutcome = .notGranted) {
        attempt.result = .success(outcome)
    }

    func makeModel() -> RemotePairingModel {
        RemotePairingModel(owner: owner, hints: .init(
            read: { [weak self] in self?.hint }, write: { [weak self] in self?.hint = $0 })
        ) { [weak self] computer in
            self?.saveStarted.open()
            await self?.saveGate?.wait()
            self?.saved.append(computer)
        }
    }

    var message: RemotePairingMessage? {
        if case let .message(message) = model.step { return message }
        return nil
    }
}

@MainActor private final class Dialer: RemotePairingDialer {
    let attempt: Attempt
    var rows: [RdvRegistryRow] = []
    var checks = 0
    var hasReceipt = false
    var receiptReads = 0
    var receiptError: FedRemotePairingError?
    var receiptGate: Gate?
    let receiptStarted = Gate()
    var pairError: FedRemotePairingError?
    var pairGate: Gate?
    let pairStarted = Gate()
    var statusGate: Gate?
    let statusStarted = Gate()
    let cancelEntered = Gate()
    var status: Result<RemotePairingOutcome, FedRemotePairingError> = .success(.notGranted)

    init(attempt: Attempt) { self.attempt = attempt }

    func pair(_ target: RdvRegistryRow) async throws -> any RemotePairingAttempt {
        rows.append(target)
        pairStarted.open()
        await pairGate?.wait()
        if let pairError { throw pairError }
        return attempt
    }

    func hasReceipt() async throws -> Bool {
        receiptReads += 1
        let captured = hasReceipt
        receiptStarted.open()
        await receiptGate?.wait()
        if let receiptError { throw receiptError }
        return captured
    }

    func checkStatus() async throws -> RemotePairingOutcome {
        checks += 1
        statusStarted.open()
        await statusGate?.wait()
        return try status.get()
    }

    func cancelOperation() async { cancelEntered.open() }
}

@MainActor private final class Attempt: RemotePairingAttempt {
    let code = "482 913"
    let targetName = "Test VM"
    let confirmerName = "home-mac"
    let answerStarted = Gate()
    let cancelled = Gate()
    let cancelEntered = Gate()
    var cancelGate: Gate?
    var cancelCount = 0
    var answers: [Bool] = []
    var gate: Gate?
    var result: Result<RemotePairingOutcome, FedRemotePairingError> = .success(.notGranted)

    func confirmMatch(_ matches: Bool) async throws -> RemotePairingOutcome {
        answers.append(matches)
        answerStarted.open()
        await gate?.wait()
        return try result.get()
    }

    func cancel() async {
        cancelCount += 1
        cancelEntered.open()
        await cancelGate?.wait()
        cancelled.open()
    }
}

@MainActor private final class Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        opened = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

@MainActor private final class RealRemotePairingScenario {
    static let registryName = "Registry computer"

    let accountID = UUID().uuidString
    let device: FedNoiseKeyPair
    let target: FedNoiseKeyPair
    private let devicePrivateKey: Data
    private let accountSigningKey: Curve25519.Signing.PrivateKey

    init() throws {
        devicePrivateKey = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        device = try FedNoiseKeyPair(privateKey: devicePrivateKey)
        target = try FedNoiseKeyPair(privateKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation)
        accountSigningKey = Curve25519.Signing.PrivateKey()
        try RemotePairingTestSupport().seedMatchedReceipt(
            for: target.publicKey, accountID: accountID, devicePublicKey: device.publicKey)
    }

    func withRecovery(
        reply: RemotePairingTestSupport.StatusReply, hint: RemotePairingHint? = nil,
        run: (RealRemotePairingRecovery) async throws -> Void
    ) async throws {
        // Fresh SDK and presentation objects reproduce a relaunch. Only the
        // seeded receipt survives, in the same Keychain store production uses.
        let dialFactory = try RemotePairingTestSupport().statusDialFactory(
            for: target, accountID: accountID, devicePublicKey: device.publicKey, reply: reply)
        let keyStore = try FedMemoryPrivateKeyStore(noisePrivateKey: devicePrivateKey)
        let rendezvous = try makeRendezvous()
        try await rendezvous.connect()
        let log = RealRemotePairingLog(hint: hint)
        let dialer = try FedRemotePairingDialer(
            phoneKey: device.publicKey, keyStore: keyStore, pairingDialFactory: dialFactory
        ) { connect in
            log.rendezvousRequests.append(connect)
            return rendezvous
        }
        let owner = RemotePairingOwner(dialer: dialer)
        let model = RemotePairingModel(owner: owner, hints: .init(
            read: { log.hint }, write: { log.hint = $0 })
        ) { log.saved.append($0) }
        let recovery = RealRemotePairingRecovery(dialer: dialer, model: model, rendezvous: rendezvous, log: log)
        do {
            try await run(recovery)
        } catch {
            await rendezvous.disconnect()
            throw error
        }
        await rendezvous.disconnect()
    }

    private func makeRendezvous() throws -> FedRendezvousClient {
        let pin = RdvAccountSigningKeyPin(keyId: "recovery-signing-key", ed25519PublicKey: accountSigningKey.publicKey)
        let identity = try FedRendezvousIdentity(
            accountId: accountID, tokenId: "recovery-token", tokenVersion: "1",
            deviceToken: "recovery-device-token", x25519Key: device,
            ed25519PrivateKey: accountSigningKey.rawRepresentation)
        let configuration = FedRendezvousClient.Configuration(
            controlURL: try #require(URL(string: "wss://recovery.test.invalid/v1/ws")),
            identity: identity, signingKeyPin: pin)
        let challenge = RdvJSONObject([
            "type": .string("hello_challenge"), "challenge_id": .string("recovery-challenge"),
            "nonce": .string(String(repeating: "00", count: 32)), "expires_at_ms": .string("4102444800000"),
            "server_eph_x25519_pubkey": .string(HexEncoding.encode(
                Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)),
        ])
        let candidate = RdvJSONObject([
            "kind": .string("public"), "provenance": .string("observed"), "addr": .string("8.8.8.8:34567"),
            "generation": .string("1"), "observed_at_ms": .string("1783419580000"),
            "expires_at_ms": .string("4102444800000"),
        ])
        let row = RdvJSONObject([
            "x25519_pubkey_hex": .string(HexEncoding.encode(target.publicKey)),
            "ed25519_pubkey_hex": .string(HexEncoding.encode(accountSigningKey.publicKey.rawRepresentation)),
            "name": .string(Self.registryName), "platform": .string("linux"),
            "candidates": .array([.object(candidate)]), "last_seen_ms": .string("1783419580000"),
            "online": .boolean(true), "reenrolled_after_tombstone": .boolean(false),
            "capabilities": .array([.string("fed-serve")]),
        ])
        let snapshot: RdvJSONValue = .object(RdvJSONObject([
            "type": .string("registry_snapshot"), "server_seq": .string("1"),
            "devices": .array([.object(row)]),
        ]))
        let digest = Data(SHA256.hash(data: try RdvCanonicalJSON.canonicalize(snapshot)))
        let barrier = RdvJSONObject([
            "type": .string("signed"), "key_id": .string(pin.keyId), "payload": snapshot,
            "sig_hex": .string(HexEncoding.encode(try accountSigningKey.signature(for: digest))),
        ])
        let stream = try RemotePairingRecoveryStream(messages: [challenge, barrier].map {
            .text(try RdvCanonicalJSON.canonicalString(.object($0)))
        })
        return FedRendezvousClient(configuration: configuration, streamFactory: { _ in stream })
    }
}

@MainActor private final class RealRemotePairingLog {
    var saved: [PairedComputer] = []
    var hint: RemotePairingHint?
    var rendezvousRequests: [Bool] = []

    init(hint: RemotePairingHint?) { self.hint = hint }
}

@MainActor private struct RealRemotePairingRecovery {
    let dialer: FedRemotePairingDialer
    let model: RemotePairingModel
    let rendezvous: FedRendezvousClient
    let log: RealRemotePairingLog

    var saved: [PairedComputer] { log.saved }
    var message: RemotePairingMessage? {
        if case let .message(message) = model.step { return message }
        return nil
    }
}

private actor RemotePairingRecoveryStream: FedWebSocketStream {
    private var messages: [FedWebSocketMessage]
    private var reader: CheckedContinuation<FedWebSocketMessage?, Never>?
    private var closed = false

    init(messages: [FedWebSocketMessage]) { self.messages = messages }

    func send(_ message: FedWebSocketMessage) {}

    func receive() async -> FedWebSocketMessage? {
        guard !closed else { return nil }
        if !messages.isEmpty { return messages.removeFirst() }
        return await withCheckedContinuation { reader = $0 }
    }

    func close() {
        closed = true
        reader?.resume(returning: nil)
        reader = nil
    }
}
