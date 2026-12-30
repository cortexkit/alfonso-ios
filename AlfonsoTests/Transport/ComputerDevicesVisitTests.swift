import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite
struct ComputerDevicesVisitTests {
    private typealias Vectors = DevicePageRecording
    private let seen = NSObject()

    private static func visit(_ computer: DevicePageTestComputer, signer: (any SecretApprovalSigner)? = nil,
                              time: @escaping @MainActor () -> UInt64 = { 100 }) -> ComputerDevicesVisit {
        ComputerDevicesVisit(computerID: "test", fingerprint: Vectors.computer, name: "Studio", client: computer,
                             phone: { Vectors.phone }, languages: ["en"], clock: { .init(epoch: 0, steadyMs: time()) },
                             signingKey: { _ in signer })
    }

    private func ready(_ computer: DevicePageTestComputer, signer: (any SecretApprovalSigner)? = nil,
                       time: @escaping @MainActor () -> UInt64 = { 100 }) async throws -> ComputerDevicesVisit {
        let visit = Self.visit(computer, signer: signer, time: time)
        visit.appear(seen)
        try #require(await WatchTestSupport.eventually { visit.section?.rename != nil })
        return visit
    }

    private func pressUnpair(_ visit: ComputerDevicesVisit, target: String = Vectors.target) throws -> DeviceRules.Ticket {
        let key = try #require(visit.section?.rows.first { $0.id == target }?.button?.key)
        visit.press(key, row: .device(target))
        return try #require(visit.confirmation?.ticket)
    }

    private func line(_ visit: ComputerDevicesVisit) -> String? { visit.outcome.map { CauseText().string($0.line) } }

    @Test(arguments: ["no-main-computer", "this-computer-is-main", DevicePageRecording.main])
    func recordedPagesRenderInServiceOrderAndKeepThePhonesOwnPairing(caseID: String) async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(caseID))
        let visit = try await ready(computer)
        let expected = try #require(JSONSerialization.jsonObject(with: Vectors.body(caseID)) as? [String: Any])
        let rows = try #require(expected["devices"] as? [[String: Any]])
        #expect(visit.section?.rows.map(\.id) == rows.compactMap { $0["fingerprint"] as? String })
        #expect(visit.section?.rows.first { $0.id == Vectors.phone }?.button == nil)
        #expect(visit.leave != nil)
        // The computer whose page this is has no row of its own, so its name says that it's the main one.
        #expect(visit.section?.rename?.main.map { CauseText().string($0) } == (caseID == "this-computer-is-main" ? "Main computer" : nil))
        visit.disappear(seen)
    }

    @Test func aPressFromThePreviousSectionCannotReachTheMachine() async throws {
        let watch = ScriptedWatch()
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.main), watch: watch)
        let visit = try await ready(computer)
        let old = try #require(visit.section?.rows.first { $0.button?.key != nil })
        let key = try #require(old.button?.key)
        // The recorded notice has the same bindings and pictures. The action
        // key still belongs to the reading that produced it, not to the row ID.
        watch.send(.notice(try Vectors.body(Vectors.main, 1, field: "notice")))
        try #require(await WatchTestSupport.eventually { visit.section?.rows.first { $0.id == old.id }?.button?.key != key })
        try #require(visit.section?.rows.first { $0.id == old.id }?.button?.key != nil)
        visit.press(key, row: .device(old.id))
        #expect(visit.confirmation == nil)
        #expect(await computer.attempts == 0)
        visit.disappear(seen)
    }

    @Test func aReplyCannotSupplyAuthenticatedIdentitiesOrProof() async throws {
        let unknown = DevicePageTestComputer(page: try Vectors.body(Vectors.main) { $0["production_phone"] = true },
                                             proof: Data(#"{"state":"accepted","session_proven":false}"#.utf8))
        let visit = Self.visit(unknown)
        visit.appear(seen)
        try #require(await WatchTestSupport.eventually { visit.section?.lines.contains { CauseText().string($0).contains("hasn’t confirmed") } == true })
        #expect(await unknown.reads == 0)
        #expect(visit.section?.rename == nil)
        visit.disappear(seen)

        let changed = DevicePageTestComputer(page: try Vectors.body(Vectors.main) { $0["phone"] = Vectors.target })
        let other = Self.visit(changed)
        other.appear(seen)
        try #require(await WatchTestSupport.eventually { other.section?.lines.contains { CauseText().string($0).contains("can’t be read") } == true })
        #expect(other.section?.rows.isEmpty == true)
        #expect(other.currentLeave == nil)
        other.disappear(seen)
    }

    @Test func aDuplicateIdentityMemberReachesTheSharedRulesWithoutBeingCollapsed() async throws {
        let body = try Vectors.body(Vectors.main)
        let duplicate = Data(String(decoding: body, as: UTF8.self)
            .replacingOccurrences(of: #""phone":"#, with: #""phone":"00000000000000000000000000000001","phone":"#).utf8)
        let reply = try FedManagementClient.decodeReply(body: duplicate, method: FedOperation.computerPageRead.rawValue)
        #expect(reply == duplicate)
        let computer = DevicePageTestComputer(page: reply)
        let visit = Self.visit(computer)
        visit.appear(seen)
        try #require(await WatchTestSupport.eventually { visit.section?.lines.contains { CauseText().string($0).contains("can’t be read") } == true })
        #expect(visit.section?.rows.isEmpty == true)
        visit.disappear(seen)
    }

    @Test func anOlderComputerAndTheDemoHaveNoDevicesSection() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.main), offers: [])
        let visit = Self.visit(computer)
        visit.appear(seen)
        try #require(await WatchTestSupport.eventually { await computer.installationWasRead() })
        #expect(visit.section == nil)
        #expect(await computer.reads == 0)
        visit.disappear(seen)
        #expect(AppEnvironment.fixtureLiveDemo().devicesVisit(for: Vectors.computer, name: "Studio") == nil)
        #expect(try Vectors.refusal("computer-even-with-explicit-profile").code == "fed_not_exposed")
    }

    @Test func anUnansweredProofDoesNotShowASection() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.main), proof: Data(#"{"state":"accepted"}"#.utf8))
        let visit = Self.visit(computer)
        visit.appear(seen)
        try #require(await WatchTestSupport.eventually { await computer.checks > 0 })
        #expect(visit.section == nil)
        #expect(await computer.reads == 0)
        visit.disappear(seen)
    }

    @Test func theFinalWriteRefusesAReplacedSessionAndCannotBeUsedTwice() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.unpair))
        await computer.hold(.write)
        let visit = try await ready(computer)
        visit.confirm(try pressUnpair(visit), yes: true)
        try #require(await WatchTestSupport.eventually { await computer.attempts == 1 })
        await computer.setSession(20)
        await computer.release(.write)
        try #require(await WatchTestSupport.eventually { await computer.ends == 1 && visit.pendingRow == nil })
        #expect(await computer.changes.isEmpty)
        try #require(await WatchTestSupport.eventually { visit.section?.rows.first { $0.id == Vectors.target }?.button?.key != nil })

        await computer.result(.unsent)
        visit.confirm(try pressUnpair(visit), yes: true)
        try #require(await WatchTestSupport.eventually { await computer.ends == 2 && visit.pendingRow == nil })
        #expect(await computer.duplicateWrites == 0)
        #expect(await computer.attempts == 2)
        #expect(line(visit) == "The request wasn’t sent to Studio.")
        visit.disappear(seen)
    }

    @Test func checkedUnpairSignsExactlyTheRecordedStatementWithTheRegisteredKey() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.unpair))
        let signer = try DeviceRecordingSigner()
        let visit = try await ready(computer, signer: signer)
        await computer.serve(try Vectors.body(Vectors.unpair, 2))
        await computer.result(.error(try Vectors.refusal(Vectors.unpair, 1)))
        visit.confirm(try pressUnpair(visit), yes: true)
        try #require(await WatchTestSupport.eventually { visit.section?.rows.first { $0.id == Vectors.target }?.button?.key != nil && visit.outcome != nil })
        #expect(await computer.changes.first?.params == (try Vectors.params(Vectors.unpair, 1)))
        #expect(signer.statements.isEmpty)
        #expect(line(visit)?.hasSuffix("Nothing was changed.") == true)

        await computer.result(.answer(try Vectors.body(Vectors.unpair, 3)))
        visit.confirm(try pressUnpair(visit), yes: true)
        try #require(await WatchTestSupport.eventually { await computer.changes.count == 2 && visit.outcome != nil })
        let statement = try #require(try Vectors.steps(Vectors.unpair)[3]["approval_statement_utf8"] as? String)
        #expect(signer.statements == [Data(statement.utf8)])
        let request = try #require(await computer.changes.last)
        var sent = try #require(JSONSerialization.jsonObject(with: request.params) as? [String: Any])
        var approval = try #require(sent["approval"] as? [String: Any])
        let signature = try #require(approval.removeValue(forKey: "signature_b64url") as? String)
        let base64 = signature.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let der = try #require(Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)))
        #expect(try SecretSignature.isValid(der, for: Data(statement.utf8), publicKey: signer.publicKeyX963()))
        sent["approval"] = approval
        var sample = try #require(JSONSerialization.jsonObject(with: Vectors.params(Vectors.unpair, 3)) as? [String: Any])
        var sampleApproval = try #require(sample["approval"] as? [String: Any])
        sampleApproval.removeValue(forKey: "signature_b64url")
        sample["approval"] = sampleApproval
        #expect(try Vectors.data(sent) == Vectors.data(sample))
        #expect(line(visit)?.hasSuffix("is unpaired from Studio.") == true)
        visit.disappear(seen)
    }

    @Test(arguments: DeviceRecordingSigner.Damage.allCases)
    func aWrongKeyWrongBytesOrMalformedSignatureCannotReachTheComputer(damage: DeviceRecordingSigner.Damage) async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.unpair, 2))
        let signer = try DeviceRecordingSigner(damage: damage)
        let visit = try await ready(computer, signer: signer)
        visit.confirm(try pressUnpair(visit), yes: true)
        try #require(await WatchTestSupport.eventually { line(visit) != nil })
        #expect(signer.statements.count == 1)
        #expect(await computer.attempts == 0)
        #expect(line(visit) == "Your phone couldn’t sign the request. Nothing was sent.")
        visit.disappear(seen)
    }

    @Test func maySignIsCheckedImmediatelyBeforeThePrompt() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.unpair, 2))
        let signer = try DeviceRecordingSigner()
        var steady: UInt64 = 100
        let visit = try await ready(computer, signer: signer, time: { steady })
        visit.confirm(try pressUnpair(visit), yes: true)
        steady += 120_001
        try #require(await WatchTestSupport.eventually { line(visit) != nil })
        #expect(signer.statements.isEmpty)
        #expect(await computer.attempts == 0)
        visit.disappear(seen)
    }

    @Test func aLostUnpairStaysUnknownWhenReadbackOmitsTheDevice() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.lost))
        let visit = try await ready(computer)
        await computer.result(.lost)
        await computer.serve(try Vectors.body(Vectors.lost, 2))
        visit.confirm(try pressUnpair(visit, target: Vectors.lostTarget), yes: true)
        try #require(await WatchTestSupport.eventually { line(visit) != nil && visit.section?.rows.contains { $0.id == Vectors.lostTarget } == false })
        #expect(await computer.changes.first?.params == (try Vectors.params(Vectors.lost, 1)))
        #expect(await computer.lookedUp == ["device-effect-1"])
        #expect(line(visit) == "It isn’t known whether this worked.")
        #expect(await computer.attempts == 1)
        visit.disappear(seen)
    }

    @Test func theTransportCanSettleALostReplyWithoutResendingIt() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.unpair))
        let visit = try await ready(computer)
        await computer.result(.lost)
        await computer.recordSettledReply(Data("{}".utf8))
        visit.confirm(try pressUnpair(visit), yes: true)
        try #require(await WatchTestSupport.eventually { line(visit) != nil })
        #expect(line(visit)?.hasSuffix("is unpaired from Studio.") == true)
        #expect(await computer.lookedUp == ["device-effect-1"])
        #expect(await computer.attempts == 1)
        visit.disappear(seen)
    }

    @Test func aChangeThatLeftStillSettlesInTheSameMachineAfterThePageCloses() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.unpair))
        await computer.hold(.answer)
        await computer.result(.lost)
        let visit = try await ready(computer)
        visit.confirm(try pressUnpair(visit), yes: true)
        try #require(await WatchTestSupport.eventually { await computer.changes.count == 1 })
        visit.disappear(seen)
        await computer.release(.answer)
        try #require(await WatchTestSupport.eventually { await computer.lookedUp.count == 1 && visit.pendingRow == nil })
        // What stood there stays while the page is covered, so that nothing on it has moved afterwards.
        #expect(visit.section?.rows.contains { $0.id == Vectors.target } == true)
        visit.appear(seen)
        try #require(await WatchTestSupport.eventually {
            visit.section?.rows.first { $0.id == Vectors.target }?.why.map { CauseText().string($0) } == "It isn’t known yet whether the last try worked."
        })
        #expect(visit.section?.rows.first { $0.id == Vectors.target }?.button?.key == nil)
        #expect(visit.outcome == nil)
        #expect(await computer.attempts == 1)
        visit.disappear(seen)
    }

    /// The phone was unpaired on the computer and paired again while nobody looked at the page. The same two devices, another pairing.
    @Test func aPairingMadeAnewWhileThePageWasClosedCanBeUsed() async throws {
        func page(_ index: Int) throws -> Data {
            try Vectors.body(Vectors.leave, index) { page in
                var offers = page["can"] as? [String: String] ?? [:]
                offers["rename"] = "yes"
                page["can"] = offers
            }
        }
        let computer = DevicePageTestComputer(page: try page(0))
        let visit = try await ready(computer)
        let old = try #require(visit.section?.rename?.button?.key)
        visit.disappear(seen)
        await computer.serve(try page(2))
        await computer.setSession(20)
        visit.appear(seen)
        try #require(await WatchTestSupport.eventually {
            let key = visit.section?.rename?.button?.key
            return key != nil && key != old
        })
        visit.disappear(seen)
    }

    @Test func recordedIntroductionOnlyLeavesOnceWhileWaitingForVerification() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.introduce))
        await computer.result(.answer(try Vectors.body(Vectors.introduce, 1)))
        await computer.hold(.answer)
        let visit = try await ready(computer)
        let pair = try #require(visit.section?.links.first)
        let key = try #require(pair.button?.key)
        visit.press(key, row: .pair(pair.left, pair.right))
        try #require(await WatchTestSupport.eventually { await computer.changes.count == 1 })
        visit.press(key, row: .pair(pair.left, pair.right))
        #expect(visit.pendingRow == .pair(pair.left, pair.right))
        #expect(await computer.changes.first?.params == (try Vectors.params(Vectors.introduce, 1)))
        #expect(await computer.attempts == 1)
        await computer.release(.answer)
        try #require(await WatchTestSupport.eventually { line(visit)?.hasSuffix("are paired.") == true })
        visit.disappear(seen)
    }

    @Test(arguments: ["rename-signed-out", "rename-accepted-by-account-service", "rename-lost-account-service-response"])
    func recordedRenameReportsOnlyWhatWasConfirmed(caseID: String) async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.unpair) { page in
            var offers = page["can"] as? [String: String] ?? [:]
            offers["rename"] = "yes"
            page["can"] = offers
        })
        let visit = try await ready(computer)
        let nameBody = try Vectors.params(caseID, 0)
        let fields = try #require(JSONSerialization.jsonObject(with: nameBody) as? [String: String])
        let name = try #require(fields["name"])
        if caseID == "rename-accepted-by-account-service" { await computer.result(.answer(try Vectors.body(caseID))) }
        else { await computer.result(.error(try Vectors.refusal(caseID))) }
        visit.press(try #require(visit.section?.rename?.button?.key), row: .rename, name: name)
        try #require(await WatchTestSupport.eventually { line(visit) != nil })
        #expect(await computer.changes.first?.params == nameBody)
        #expect(await computer.attempts == 1)
        let expected = switch caseID {
        case "rename-signed-out": "Studio can’t do this right now."
        case "rename-accepted-by-account-service": "The computer is called \(name) now."
        default: "It isn’t known whether this worked."
        }
        #expect(line(visit) == expected)
        visit.disappear(seen)
    }

    @Test func recordedUnregisteredKeyRefusalIsNotASuccess() async throws {
        let id = "unpair-approval-key-not-registered"
        // This recording has no page of its own. In the other one, this device can't be unpaired at the time.
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.lost) { page in
            page["devices"] = (page["devices"] as? [[String: Any]])?.map { device in
                device["fingerprint"] as? String == Vectors.unregisteredTarget ? device.merging(["can": ["unpair": "yes"]]) { $1 } : device
            }
        })
        let visit = try await ready(computer)
        await computer.result(.error(try Vectors.refusal(id)))
        visit.confirm(try pressUnpair(visit, target: Vectors.unregisteredTarget), yes: true)
        try #require(await WatchTestSupport.eventually { line(visit) != nil })
        #expect(await computer.changes.first?.params == (try Vectors.params(id, 0)))
        #expect(line(visit) == "Studio didn’t accept this phone’s confirmation, so nothing was done.")
        visit.disappear(seen)
    }

    @Test func recordedLeaveUsesOnlyThePairingTheQuestionWasOpenedFor() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.leave))
        let visit = try await ready(computer)
        let before = try #require(visit.currentLeave)
        await computer.result(.answer(try Vectors.body(Vectors.leave, 1)))
        #expect(await visit.tellComputerWeAreLeaving(before))
        #expect(await visit.tellComputerWeAreLeaving(before))
        #expect(await computer.attempts == 1)
        #expect(await computer.changes.first?.params == (try Vectors.params(Vectors.leave, 1)))
        await computer.serve(try Vectors.body(Vectors.leave, 2))
        await computer.setSession(20)
        try #require(await WatchTestSupport.eventually { visit.currentLeave != nil && visit.currentLeave != before })
        #expect(await !visit.tellComputerWeAreLeaving(before))
        #expect(await computer.attempts == 1)
        visit.disappear(seen)

        // The generation may change on the computer before the phone sees the new list.
        let unreplaced = DevicePageTestComputer(page: try Vectors.body(Vectors.leave))
        let other = try await ready(unreplaced)
        await unreplaced.result(.error(try Vectors.refusal(Vectors.leave, 3)))
        let visible = try #require(other.currentLeave)
        #expect(await !other.tellComputerWeAreLeaving(visible))
        #expect(await unreplaced.changes.first?.params == (try Vectors.params(Vectors.leave, 3)))
        #expect(await unreplaced.attempts == 1)
        other.disappear(seen)
    }

    /// The computer is told first, and somebody can pair it anew before it answers.
    @Test(arguments: [false, true])
    func aRemovalTakesOnlyThePairingThatItsQuestionWasAbout(isPairedAnew: Bool) async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.leave))
        await computer.hold(.answer)
        let visit = try await ready(computer)
        let pairings = PushSenderKeyStore(service: "removed-pairing-\(UUID())", accessGroup: nil)
        let model = ComputersModel(), removals = LockedValue(0)
        model.update([.init(key: "home", name: "Studio", state: .answering, agentCount: 1)])
        let page = ComputerScreen(computerKey: "home", model: model, attention: AttentionModel(defaults: MemorySettings()), canRemove: { true },
                                  remove: { removals.withLock { $0 += 1 } }, currentPairing: { pairings.pairingLifetime(forComputer: "home") },
                                  appAttestSupported: false, devices: visit)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        page.confirmRemoval(animated: false)
        let sheet = try #require(page.presentedViewController)
        try #require(await WatchTestSupport.eventually { sheet.viewIfLoaded?.window != nil })
        let remove = try #require(WindowAccessibilityTree.elements(in: window).last { $0.accessibilityLabel == "Remove" } as? UIControl)
        remove.sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually { await computer.changes.count == 1 })
        if isPairedAnew { try pairings.retain(only: []) }
        await computer.release(.answer)
        if isPairedAnew {
            await WatchTestSupport.settle()
            #expect(removals.withLock { $0 } == 0)
        } else {
            #expect(await WatchTestSupport.eventually { removals.withLock { $0 } == 1 })
        }
        visit.disappear(seen)
    }

    @Test func removalStopsWaitingAtFiveSecondsEvenWhenTheCallDoesNotStop() async throws {
        let computer = DevicePageTestComputer(page: try Vectors.body(Vectors.leave))
        await computer.hold(.answer)
        let visit = try await ready(computer)
        let offer = try #require(visit.currentLeave)
        let start = ContinuousClock.now
        let result = Task { await visit.tellComputerWeAreLeaving(offer) }
        try #require(await WatchTestSupport.eventually { await computer.changes.count == 1 })
        // An independent release bounds the test even if removal accidentally
        // waits for a transport that does not honor cancellation.
        let escape = Task {
            try? await Task.sleep(for: .seconds(7))
            await computer.release(.answer)
        }
        #expect(await !result.value)
        #expect(ContinuousClock.now - start < .milliseconds(5_800))
        #expect(await computer.ends == 0)
        escape.cancel()
        await escape.value
        visit.disappear(seen)
    }
}

struct DeviceRecordingSigner: SecretApprovalSigner {
    enum Damage: String, CaseIterable, Sendable { case wrongKey, wrongBytes, malformed }

    private let expected: SecretSoftwareSigner
    private let second: SecretSoftwareSigner
    private let damage: Damage?
    private let received = LockedValue<[Data]>([])
    var statements: [Data] { received.withLock { $0 } }

    init(damage: Damage? = nil) throws {
        expected = try SecretSoftwareSigner(seed: Data(repeating: 7, count: 32))
        second = try SecretSoftwareSigner(seed: Data(repeating: 8, count: 32))
        self.damage = damage
    }

    func publicKeyX963() throws(SecretFault) -> Data { try expected.publicKeyX963() }

    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        received.withLock { $0.append(bytes) }
        switch damage {
        case .wrongKey: return try await second.sign(bytes, reason: reason)
        case .wrongBytes: return try await expected.sign(bytes + Data([0]), reason: reason)
        case .malformed: return Data([0])
        case nil: return try await expected.sign(bytes, reason: reason)
        }
    }
}
