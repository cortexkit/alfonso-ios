import Foundation
import Network
import Synchronization
import Testing
import UIKit
@testable import Alfonso
@testable import SubcFed

@MainActor
@Suite(.serialized)
struct OwnProofTests {
    private static let sampleFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/android-proof-vectors-v1.1")
    private static let method = FedOperation.ownProofRead.rawValue
    private static let fingerprint = "0123456789abcdef0123456789abcdef"
    private static let headline = "studio hasn't confirmed this app yet"
    private static let commandQuestion = "No Alfonso app on studio?"
    private static let bodyText = "Some approvals, such as running a command outside its sandbox, only count from a confirmed Alfonso app. Open Alfonso on studio and choose Computers, then Check this phone again. Scan the code it shows."

    // MARK: Sample, tables and reader

    @Test func operationRoutesToCallosumAsAReadWithEmptyBodyAndVerbatimReply() throws {
        let method = Self.method
        let operation = FedOperation.ownProofRead
        #expect(operation.rawValue == "callosum.own_proof_read")
        #expect(FedManagementClient.moduleOverrides[method] == "callosum")
        #expect(FedManagementClient.moduleSource(for: method).moduleID == "callosum")
        #expect(FedManagementClient.verbatimReplyOperations.contains(method))
        #expect(FedManagementClient.identityFreeOperations.contains(method))
        #expect(!operation.isMutation)
        #expect(operation.schedulesAsRead)
        let params = try FedManagementClient.wireParams(
            [:], harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method)
        #expect(try params.jsonData() == Data("{}".utf8))
    }

    @Test func everySampleCaseDecodesThroughTheRealPathAndOnlyKnownCasesAreKept() async throws {
        let cases = try Self.sampleCases()
        let expectedIDs: Set<String> = [
            "no_proof", "waiting", "accepted", "accepted_session_without_proof", "withdrawn",
            "refused_unlocked", "refused_not_hardware", "refused_revoked", "refused_other_app",
            "refused_invalid", "refused_list_too_old", "iphone",
        ]
        #expect(Set(cases.compactMap { $0["id"] as? String }) == expectedIDs)
        #expect(cases.count == expectedIDs.count)

        for item in cases {
            let id = try #require(item["id"] as? String)
            let request = try #require(item["request"] as? [String: Any])
            #expect(request["method"] as? String == Self.method)
            #expect((request["params"] as? [String: Any])?.isEmpty == true)

            let replyObject = try #require(item["reply"] as? [String: Any])
            // The real call path's reply decoder (bare Callosum body, verbatim keys).
            let body = try FedManagementClient.decodeReply(
                body: JSONSerialization.data(withJSONObject: replyObject), method: Self.method,
                source: FedManagementClient.moduleSource(for: Self.method))
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["session_proven"] != nil)
            #expect(json["sessionProven"] == nil)

            let answer = try OwnProofReader.decode(body)
            #expect(answer.state as String? == replyObject["state"] as? String)
            #expect(answer.sessionProven == replyObject["session_proven"] as? Bool)

            let expectedReading: OwnProofAnswer.Reading
            switch id {
            case "no_proof": expectedReading = .noProof
            case "accepted": expectedReading = .accepted(sessionProven: true)
            case "accepted_session_without_proof", "iphone": expectedReading = .accepted(sessionProven: false)
            default: expectedReading = .unknown
            }
            #expect(answer.reading == expectedReading, "\(id)")

            // The page visit keeps only answers this phone understands.
            let visit = OwnProofVisit(computerName: "studio", client: nil, answer: answer)
            #expect(visit.answer == (expectedReading == .unknown ? nil : answer), "\(id)")
        }
    }

    @Test func unknownUnreadableRefusedAndUnofferedReadsAllMeanUnknown() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = Self.quietLog(root: root)

        let unknownData = Data(#"{"state":"future_state","session_proven":true}"#.utf8)
        let unknownClient = ProofStandInClient(bodies: [unknownData])
        let unknown = await OwnProofReader.read(client: unknownClient, log: log)
        #expect(unknown?.state == "future_state")
        #expect(unknown?.reading == .unknown)

        let unreadable: [Data] = [
            Data(#"{"state":123,"session_proven":true}"#.utf8),
            Data(#"{"session_proven":true}"#.utf8),
            Data(#"{"state":"accepted","session_proven":"yes"}"#.utf8),
            Data(#"["accepted"]"#.utf8),
        ]
        for body in unreadable {
            let result = await OwnProofReader.read(client: ProofStandInClient(bodies: [body]), log: log)
            #expect(result == nil)
        }

        let refusal = ProofStandInClient(error: ManagementCallError(message: "refused", code: "fed_not_exposed"))
        let refusalResult = await OwnProofReader.read(client: refusal, log: log)
        #expect(refusalResult == nil)

        let unoffered = ProofStandInClient(bodies: [Data(#"{"state":"none"}"#.utf8)], offered: false)
        let unofferedResult = await OwnProofReader.read(client: unoffered, log: log)
        #expect(unofferedResult == nil)
        let unofferedRequests = await unoffered.allRequests()
        #expect(unofferedRequests.isEmpty, "an unoffered operation must never be called")

        let raw = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
        let lines = raw.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let unreadableRows = lines.compactMap { row -> [String: Any]? in
            guard row["event"] as? String == "unreadable", let fields = row["fields"] as? [String: Any] else { return nil }
            return fields
        }
        #expect(unreadableRows.count == unreadable.count)
        #expect(unreadableRows.allSatisfy { $0["operation"] as? String == Self.method })

        // Camelized bytes also decode when a caller camelized before handing them over.
        let camelized = await OwnProofReader.read(
            client: ProofStandInClient(bodies: [Data(#"{"state":"accepted","sessionProven":false}"#.utf8)]), log: log)
        #expect(camelized?.sessionProven == false)
    }

    static func quietLog(root: URL? = nil) -> ConnectionLog {
        ConnectionLog(process: .app, container: { root })
    }

    private static func sampleCases() throws -> [[String: Any]] {
        let data = try Data(contentsOf: sampleFolder.appendingPathComponent("own-proof-read.json"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(object["cases"] as? [[String: Any]])
    }

    static func sampleReplyData(_ id: String) throws -> Data {
        let all = try sampleCases()
        let item = try #require(all.first { ($0["id"] as? String) == id })
        let reply = try #require(item["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])
    }

    private static func decodedSampleReply(_ id: String) throws -> Data {
        try FedManagementClient.decodeReply(
            body: sampleReplyData(id), method: method, source: FedManagementClient.moduleSource(for: method))
    }
}

// MARK: Card, command, scanner and visit lifecycle

extension OwnProofTests {
    private func makeScreen(
        proof: OwnProofVisit?, appAttestSupported: Bool = true, phoneFingerprint: String? = OwnProofTests.fingerprint,
        loadPhoneFingerprint: @escaping () async -> String? = { await QRPairingModel.phoneFingerprint() },
        makeQRPairing: @escaping () -> QRPairingModel? = { nil },
        copyText: @escaping (String) -> Void = { _ in }
    ) -> ComputerScreen {
        let model = ComputersModel()
        model.update([.init(key: "studio", name: "studio", state: .answering, agentCount: 2)])
        return ComputerScreen(computerKey: "studio", model: model, attention: AttentionModel(),
            snapshot: .disconnected, canRemove: { true }, proof: proof, appAttestSupported: appAttestSupported,
            phoneFingerprint: phoneFingerprint, loadPhoneFingerprint: loadPhoneFingerprint,
            makeQRPairing: makeQRPairing, copyText: copyText)
    }

    private func host(_ page: UIViewController, category: UIContentSizeCategory = .large) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 1_400)
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = page
        window.makeKeyAndVisible()
        page.view.frame = window.bounds
        window.layoutIfNeeded()
        return window
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    @Test func cardIsBetweenStatusAndAlertsOnlyForNoneAndOnlyWithAppAttest() async throws {
        let scenarios: [(name: String, answer: OwnProofAnswer?, attest: Bool, expected: Bool)] = [
            ("none with attest", OwnProofAnswer(state: "none", sessionProven: false), true, true),
            ("none without attest", OwnProofAnswer(state: "none", sessionProven: false), false, false),
            ("accepted proven", OwnProofAnswer(state: "accepted", sessionProven: true), true, false),
            ("accepted session unproven", OwnProofAnswer(state: "accepted", sessionProven: false), true, false),
            ("unknown answer", nil, true, false),
        ]
        let command = QRPairingModel.attestCommand(Self.fingerprint)
        for scenario in scenarios {
            let visit = OwnProofVisit(computerName: "studio", client: nil, answer: scenario.answer)
            let window = try host(makeScreen(proof: visit, appAttestSupported: scenario.attest))
            try await Task.sleep(for: .milliseconds(30))
            window.layoutIfNeeded()

            let elements = WindowAccessibilityTree.elements(in: window)
            let labels = elements.map(\.accessibilityLabel)
            #expect(labels.contains(Self.headline) == scenario.expected, "\(scenario.name)")
            #expect(labels.contains(Self.bodyText) == scenario.expected, "\(scenario.name)")
            #expect(labels.contains("Scan the code") == scenario.expected, "\(scenario.name)")
            #expect(labels.contains(Self.commandQuestion) == scenario.expected, "\(scenario.name)")
            #expect(!labels.contains(command), "nobody with the app sees a command: \(scenario.name)")

            if scenario.expected {
                let statusIndex = try #require(labels.firstIndex(of: "Connected · 2 Fonsos"))
                let headlineIndex = try #require(labels.firstIndex(of: Self.headline))
                let bodyIndex = try #require(labels.firstIndex(of: Self.bodyText))
                let questionIndex = try #require(labels.firstIndex(of: Self.commandQuestion))
                let scanIndex = try #require(labels.firstIndex(of: "Scan the code"))
                let alertIndex = try #require(labels.firstIndex(of: "Alert me when it isn't answering"))
                #expect(statusIndex < headlineIndex && headlineIndex < bodyIndex)
                #expect(bodyIndex < scanIndex && scanIndex < questionIndex && questionIndex < alertIndex)

                func frame(_ index: Int) -> CGRect {
                    guard let view = elements[index] as? UIView else { return .zero }
                    return view.convert(view.bounds, to: window)
                }
                #expect(frame(statusIndex).maxY <= frame(headlineIndex).minY + 1)
                #expect(frame(questionIndex).maxY <= frame(alertIndex).minY + 1)
                #expect(frame(questionIndex).maxX <= window.bounds.maxX)
                let headlineView = try #require(elements[headlineIndex] as? UIView)
                let headlineLabel = try #require(descendants(headlineView).compactMap { $0 as? UILabel }.first)
                #expect(headlineLabel.textColor == PaperPalette.ink)
            }
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    @Test func commandWrapsOnlyBetweenWordsAndFlagHyphensAndCopiesOnTap() async throws {
        let fingerprint = try #require(await QRPairingModel.phoneFingerprint(loadKey: { Data(repeating: 0x2b, count: 32) }))
        #expect(fingerprint.count == 32)
        let command = QRPairingModel.attestCommand(fingerprint)
        #expect(command == "ck callosum pair --qr --attest \(fingerprint)")

        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let copied = Mutex<[String]>([])
            let visit = OwnProofVisit(computerName: "studio", client: nil,
                answer: OwnProofAnswer(state: "none", sessionProven: false))
            // First size loads the fingerprint asynchronously through the injected loader.
            let page = makeScreen(proof: visit, phoneFingerprint: category == .large ? nil : fingerprint,
                loadPhoneFingerprint: { await QRPairingModel.phoneFingerprint(loadKey: { Data(repeating: 0x2b, count: 32) }) },
                copyText: { value in copied.withLock { $0.append(value) } })
            let window = try host(page, category: category)
            let question = try #require(WindowAccessibilityTree.elements(in: window)
                .compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == Self.commandQuestion })
            question.sendActions(for: .touchUpInside)
            let appeared = await WatchTestSupport.eventually {
                WindowAccessibilityTree.elements(in: window).contains { $0.accessibilityLabel == command }
            }
            #expect(appeared)
            window.layoutIfNeeded()

            let control = try #require(WindowAccessibilityTree.elements(in: window)
                .compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == command })
            #expect(control.accessibilityTraits.contains(.button))
            let label = try #require(descendants(control).compactMap { $0 as? UILabel }.first)
            control.layoutIfNeeded()
            let font = try #require(label.font)
            #expect(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
            #expect(label.lineBreakMode == .byWordWrapping)

            let shown = try #require(label.attributedText?.string)
            #expect(!shown.contains("-"), "every hyphen is non-breaking so --qr never splits")
            let normalized = shown.replacingOccurrences(of: "\u{2011}", with: "-")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
            #expect(normalized.components(separatedBy: " ") == ["ck", "callosum", "pair", "--qr", "--attest", fingerprint])

            // TextKit layout at the label width: fingerprint breaks to fit, no line ends on a flag hyphen.
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            let storage = NSTextStorage(attributedString: try #require(label.attributedText))
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
            layout.ensureLayout(for: container)
            var lineTexts: [String] = []
            var lineFits: [Bool] = []
            var maxY: CGFloat = 0
            layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
                _, used, _, range, _ in
                lineFits.append(used.width <= label.bounds.width + 1)
                lineTexts.append((shown as NSString).substring(with: range))
                maxY = max(maxY, used.maxY)
            }
            #expect(lineTexts.count >= 2)
            #expect(lineFits.allSatisfy { $0 }, "every line fits the card width even at AX sizes")
            #expect(lineTexts.allSatisfy { !$0.hasSuffix("\u{2011}") })
            #expect(maxY <= label.bounds.height + 2, "every wrapped line fits the measured label height")

            control.sendActions(for: .touchUpInside)
            #expect(copied.withLock { $0 } == [command])
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    @Test func scanButtonOpensThePairingScannerAndReturningReadsAgain() async throws {
        let first = try Self.decodedSampleReply("no_proof")
        let second = try Self.decodedSampleReply("accepted")
        let client = ProofStandInClient(bodies: [first, second])
        let visit = OwnProofVisit(computerName: "studio", client: client, log: Self.quietLog())
        let qr = QRPairingModel(dialer: FedQRPairingDialer { throw ManagementCallError(message: "no account") }, accountRows: { [] }, paired: { [] }, save: { _ in })
        let page = makeScreen(proof: visit, appAttestSupported: true, makeQRPairing: { qr })
        let window = try host(page)
        defer { window.isHidden = true; window.rootViewController = nil }

        let readFirst = await WatchTestSupport.eventually { visit.answer?.state == "none" }
        #expect(readFirst)
        try await Task.sleep(for: .milliseconds(30))
        window.layoutIfNeeded()
        #expect(WindowAccessibilityTree.elements(in: window).contains { $0.accessibilityLabel == Self.headline })

        let scan = try #require(WindowAccessibilityTree.elements(in: window)
            .compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == "Scan the code" })
        scan.sendActions(for: .touchUpInside)
        #expect(page.presentedViewController is QRPairingController)
        let scanner = try #require(page.pairingScanner)
        #expect(scanner.model === qr)
        #expect(scanner.modalPresentationStyle == .fullScreen)

        // Let the full-screen presentation hide the page, then dismiss it as after a scan.
        try await Task.sleep(for: .milliseconds(400))
        page.dismiss(animated: false)
        let reread = await WatchTestSupport.eventually {
            let count = await client.finishedCallCount()
            return count >= 2 && visit.answer?.state == "accepted" && page.presentedViewController == nil
        }
        #expect(reread)
        page.refresh()
        try await Task.sleep(for: .milliseconds(30))
        window.layoutIfNeeded()
        #expect(!WindowAccessibilityTree.elements(in: window).contains { $0.accessibilityLabel == Self.headline })
    }

    @Test func visitReadsOnOpenAndForegroundAndNeverWhileHiddenOrPolling() async throws {
        let body = try Self.decodedSampleReply("no_proof")
        let client = ProofStandInClient(bodies: [body])
        let visit = OwnProofVisit(computerName: "studio", client: client, log: Self.quietLog())
        let token = NSObject()

        visit.appear(token)
        let firstDone = await WatchTestSupport.eventually {
            let count = await client.finishedCallCount()
            return count >= 1 && visit.answer?.state == "none"
        }
        #expect(firstDone)
        let afterFirst = await client.finishedCallCount()
        #expect(afterFirst == 1)

        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        let readAgain = await WatchTestSupport.eventually {
            await client.finishedCallCount() >= 2
        }
        #expect(readAgain)
        let allRequests = await client.allRequests()
        #expect(allRequests.allSatisfy { $0.method == Self.method && $0.paramCount == 0 })

        visit.disappear(token)
        await WatchTestSupport.settle()
        let hiddenCount = await client.finishedCallCount()
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await WatchTestSupport.settle()
        let whileHidden = await client.finishedCallCount()
        #expect(whileHidden == hiddenCount)
        try await Task.sleep(for: .milliseconds(100))
        let afterSleepHidden = await client.finishedCallCount()
        #expect(afterSleepHidden == hiddenCount, "no reads while hidden, never a poll")
    }
}

// MARK: Reconnects

extension OwnProofTests {
    private func makeLoopbackManager(peer: ProofLoopbackPeer, log: ConnectionLog) throws -> FedManagementClient {
        try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "studio"),
            account: FedSettings(), dialOverride: { try await peer.openSession() },
            handshakePacer: HandshakePacer(), connectionLog: log)
    }

    private func proofTeardowns(_ log: ConnectionLog) async throws -> [[String: Any]] {
        let raw = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
        return raw.split(separator: "\n").compactMap { line in
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  row["event"] as? String == "teardown",
                  let fields = row["fields"] as? [String: Any],
                  fields["initiator"] as? String == "proof" else { return nil }
            return fields
        }
    }

    private func setupSnapshot(id: String, appAttest: FedAppAttestOutcome) -> FedConnectionSnapshot {
        .init(state: .ready(sessionID: id), recovery: nil, establishmentTimings: .init(
            transportReadyAtMs: 42_000, peerHelloReceivedAtMs: 42_012, appAttest: appAttest,
            appAttestReturnedAtMs: nil, localCatalogSentAtMs: 42_068,
            peerCatalogAppliedAtMs: 42_100, readyPublishedAtMs: 42_120,
            localCatalogBytes: 2_500, peerCatalogBytes: 400))
    }

    @Test func sessionProofFalseRedialsOnceAtForegroundAndLeavesNextAloneUntilProven() async throws {
        let unproven = try Self.sampleReplyData("accepted_session_without_proof")
        let peer = ProofLoopbackPeer(offersOwnProof: true,
            byConnection: [1: [unproven], 2: [unproven]], fallback: unproven)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = Self.quietLog(root: root)
        let manager = try makeLoopbackManager(peer: peer, log: log)
        defer { Task { await manager.disconnect() } }

        // S1: asked once, marked from the computer's answer (loopback local appAttest is notConfigured).
        _ = try await manager.ensureClientForTesting()
        let markedS1 = await WatchTestSupport.eventually {
            let done = await manager.ownProofReadsCompletedForTesting
            let mark = await manager.unprovenSessionIDForTesting
            return done == 1 && mark != nil
        }
        #expect(markedS1)
        let calls1 = await peer.proofCallList()
        #expect(calls1.count == 1)
        #expect(calls1.first?.method == Self.method)
        #expect(calls1.first?.module == "callosum")
        #expect(calls1.first?.paramsEmpty == true)
        #expect(calls1.first?.connection == 1)

        await manager.foregroundDidReturn()
        let droppedS1 = await manager.installedClientForTesting
        #expect(droppedS1 == nil)
        let teardowns = try await proofTeardowns(log)
        #expect(teardowns.count == 1)
        #expect(teardowns.first?["cause"] as? String == "unproven")

        // S2 also answers false: asked once for S2, not marked, not dropped.
        _ = try await manager.ensureClientForTesting()
        let checkedS2 = await WatchTestSupport.eventually {
            let done = await manager.ownProofReadsCompletedForTesting
            return done == 2
        }
        #expect(checkedS2)
        let markS2 = await manager.unprovenSessionIDForTesting
        #expect(markS2 == nil)
        await manager.foregroundDidReturn()
        let keptS2 = await manager.installedClientForTesting
        #expect(keptS2 != nil)
        let callsAfterS2 = await peer.proofCallList()
        #expect(callsAfterS2.count == 2, "once per session, never a poll")
        await manager.disconnect()
    }

    @Test func reconnectStaysQuietForAbsentMemberOtherStatesUnofferedAndUnreadable() async throws {
        // Hand-written reply without `session_proven`: models a Callosum from before the member existed.
        let olderBody = Data(#"{"state":"accepted"}"#.utf8)
        try await checkNoReconnect("member absent",
            peer: ProofLoopbackPeer(offersOwnProof: true, byConnection: [:], fallback: olderBody), calls: 1)
        try await checkNoReconnect("sample no_proof",
            peer: ProofLoopbackPeer(offersOwnProof: true, byConnection: [:],
                fallback: try Self.sampleReplyData("no_proof")), calls: 1)
        for androidCase in ["waiting", "refused_revoked"] {
            try await checkNoReconnect("sample \(androidCase)",
                peer: ProofLoopbackPeer(offersOwnProof: true, byConnection: [:],
                    fallback: try Self.sampleReplyData(androidCase)), calls: 1)
        }
        try await checkNoReconnect("not offered",
            peer: ProofLoopbackPeer(offersOwnProof: false, byConnection: [:], fallback: Data()),
            calls: 0, checkNotOfferedLog: true)
        try await checkNoReconnect("unreadable member",
            peer: ProofLoopbackPeer(offersOwnProof: true, byConnection: [:],
                fallback: Data(#"{"state":"accepted","session_proven":"false"}"#.utf8)),
            calls: 1, checkUnreadableLog: true)
    }

    private func checkNoReconnect(
        _ name: String, peer: ProofLoopbackPeer, calls expectedCalls: Int,
        checkNotOfferedLog: Bool = false, checkUnreadableLog: Bool = false
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = Self.quietLog(root: root)
        let manager = try makeLoopbackManager(peer: peer, log: log)
        _ = try await manager.ensureClientForTesting()
        let checked = await WatchTestSupport.eventually {
            let done = await manager.ownProofReadsCompletedForTesting
            return done >= 1
        }
        #expect(checked, "\(name)")
        await WatchTestSupport.settle()

        let sent = await peer.proofCallList()
        #expect(sent.count == expectedCalls, "\(name)")
        let mark = await manager.unprovenSessionIDForTesting
        #expect(mark == nil, "\(name)")
        await manager.foregroundDidReturn()
        let installed = await manager.installedClientForTesting
        #expect(installed != nil, "\(name)")

        if checkNotOfferedLog || checkUnreadableLog {
            let raw = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
            if checkNotOfferedLog {
                #expect(raw.contains("not-offered"), "\(name)")
                #expect(raw.contains(Self.method), "\(name)")
            }
            if checkUnreadableLog {
                #expect(raw.contains("\"unreadable\""), "\(name)")
                #expect(raw.contains(Self.method), "\(name)")
            }
        }
        await manager.disconnect()
    }

    @Test func localSigningFailureAndComputerAnswerShareOneReconnectBudget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = Self.quietLog(root: root)
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "09", count: 32), name: "studio"),
            account: FedSettings(), handshakePacer: HandshakePacer(), connectionLog: log)
        let transient = FedAppAttestOutcome.failed(.init(kind: .serviceUnavailable, code: 4))

        // S1: local signing failure sets the mark; matching answer must not double it.
        let fed1 = try DisconnectDuringDialTests.makeSession()
        let installed1 = await manager.installClientForTesting(fed1)
        #expect(installed1)
        await manager.recordSessionSetup(setupSnapshot(id: "s1", appAttest: transient), sessionID: "s1", from: fed1)
        var mark = await manager.unprovenSessionIDForTesting
        #expect(mark == "s1")
        await manager.applyOwnProofReading(.accepted(sessionProven: false), sessionID: "s1")
        mark = await manager.unprovenSessionIDForTesting
        #expect(mark == "s1")
        await manager.foregroundDidReturn()
        var installed = await manager.installedClientForTesting
        #expect(installed == nil)
        let teardowns = try await proofTeardowns(log)
        #expect(teardowns.count == 1)

        // S2: local failure and answer both still say unproven — neither may mark S2 until a true answer.
        let fed2 = try DisconnectDuringDialTests.makeSession()
        let installed2 = await manager.installClientForTesting(fed2)
        #expect(installed2)
        await manager.recordSessionSetup(setupSnapshot(id: "s2", appAttest: transient), sessionID: "s2", from: fed2)
        mark = await manager.unprovenSessionIDForTesting
        #expect(mark == nil)
        await manager.applyOwnProofReading(.accepted(sessionProven: false), sessionID: "s2")
        mark = await manager.unprovenSessionIDForTesting
        #expect(mark == nil)
        await manager.foregroundDidReturn()
        installed = await manager.installedClientForTesting
        #expect(installed != nil)

        // A true answer resets the budget and clears the mark on a session it proves.
        await manager.applyOwnProofReading(.accepted(sessionProven: true), sessionID: "s2")
        await manager.applyOwnProofReading(.accepted(sessionProven: false), sessionID: "s2")
        mark = await manager.unprovenSessionIDForTesting
        #expect(mark == "s2")
        await manager.applyOwnProofReading(.accepted(sessionProven: true), sessionID: "s2")
        mark = await manager.unprovenSessionIDForTesting
        #expect(mark == nil, "a session the computer proved isn't dropped")

        // A computer that omits `session_proven` keeps per-foreground local retries unchanged.
        let older = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "08", count: 32), name: "older"),
            account: FedSettings(), handshakePacer: HandshakePacer(), connectionLog: Self.quietLog())
        let old1 = try DisconnectDuringDialTests.makeSession()
        let old1Installed = await older.installClientForTesting(old1)
        #expect(old1Installed)
        await older.recordSessionSetup(setupSnapshot(id: "o1", appAttest: transient), sessionID: "o1", from: old1)
        await older.applyOwnProofReading(.accepted(sessionProven: nil), sessionID: "o1")
        let old1Mark = await older.unprovenSessionIDForTesting
        #expect(old1Mark == "o1")
        await older.foregroundDidReturn()
        let old1After = await older.installedClientForTesting
        #expect(old1After == nil)
        let old2 = try DisconnectDuringDialTests.makeSession()
        let old2Installed = await older.installClientForTesting(old2)
        #expect(old2Installed)
        await older.recordSessionSetup(setupSnapshot(id: "o2", appAttest: transient), sessionID: "o2", from: old2)
        let old2Mark = await older.unprovenSessionIDForTesting
        #expect(old2Mark == "o2")
    }
}

private actor ProofStandInClient: ManagementClient {
    struct Request: Equatable, Sendable {
        let method: String
        let paramCount: Int
    }

    private let bodies: [Data]
    private let error: (any Error)?
    private let offered: Bool
    private var index = 0
    private var requests: [Request] = []
    private var finishedCalls = 0

    init(bodies: [Data] = [], error: (any Error)? = nil, offered: Bool = true) {
        self.bodies = bodies
        self.error = error
        self.offered = offered
    }

    func finishedCallCount() -> Int { finishedCalls }
    func allRequests() -> [Request] { requests }
    func isOperationAvailable(_ method: String) async -> Bool { offered }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        requests.append(Request(method: method, paramCount: params.count))
        if let error { throw error }
        let body = bodies.indices.contains(index) ? bodies[index] : bodies.last
        index += 1
        finishedCalls += 1
        guard let body else { throw ManagementCallError(message: "no scripted reply") }
        return body
    }
}

private struct ProofPeerTransport: FedSessionByteTransport {
    let wire: FedLoopbackByteTransport
    let connection: Int
    let peer: ProofLoopbackPeer

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }
    func send(_ data: Data) async throws { try await peer.receiveFromClient(data, connection: connection, wire: wire) }
}

private struct ProofDialFactory: FedCandidateDialFactory {
    let peer: ProofLoopbackPeer
    let wire: FedLoopbackByteTransport
    let connection: Int

    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = ProofPeerTransport(wire: wire, connection: connection, peer: peer)
        let greeted = try await GreetedTransport(to: transport)
        let engine = FedSessionEngine(deps: .init(
            transport: greeted, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: greeted)
    }
}

/// In-memory peer speaking hello, catalog and calls, with a separate connection
/// and per-session answers so tests can dial, drop and dial again. It offers no
/// agent list until `offerFleet`, and then only to sessions that begin later.
actor ProofLoopbackPeer {
    struct ProofCall: Equatable, Sendable {
        let connection: Int
        let module: String?
        let method: String
        let paramsEmpty: Bool
    }

    private struct Connection {
        let wire: FedLoopbackByteTransport
        var helloAnswered = false
        var callIndex = 0
    }

    private let offersOwnProof: Bool
    private let byConnection: [Int: [Data]]
    private let fallback: Data
    private let features: Set<String> = ["mgmt-v1", "effects-v1"]
    private var connections: [Int: Connection] = [:]
    private var proofCalls: [ProofCall] = []
    private var offersFleet = false
    private var gone = 0

    init(offersOwnProof: Bool, byConnection: [Int: [Data]], fallback: Data) {
        self.offersOwnProof = offersOwnProof
        self.byConnection = byConnection
        self.fallback = fallback
    }

    func proofCallList() -> [ProofCall] { proofCalls }
    func offerFleet() { offersFleet = true }

    /// Ends the newest session with this code, and says nothing more on it.
    func sayGoodbye(_ code: String) async throws {
        guard let id = connections.keys.max(), let connection = connections.removeValue(forKey: id) else { return }
        gone += 1
        let bye = FedFrame(type: "bye", fields: ["code": .string(code)], body: Data())
        await connection.wire.enqueueInbound(
            try FedFrameCodec.encode(bye, negotiationComplete: true, negotiatedFeatures: features))
    }

    private func registerConnection() -> (Int, FedLoopbackByteTransport) {
        let id = connections.count + gone + 1
        let wire = FedLoopbackByteTransport()
        connections[id] = Connection(wire: wire)
        return (id, wire)
    }

    nonisolated func openSession() async throws -> SubcFedClient {
        let (id, wire) = await registerConnection()
        let profile = try FedPeerProfile(
            peerIdentity: "own-proof-loopback", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "lan-proof", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network },
            dialFactory: ProofDialFactory(peer: self, wire: wire, connection: id))
        try await session.connect()
        return session
    }

    func receiveFromClient(_ bytes: Data, connection: Int, wire: FedLoopbackByteTransport) async throws {
        guard var state = connections[connection] else { return }
        let request = try FedFrameCodec.decode(
            bytes, negotiationComplete: state.helloAnswered, negotiatedFeatures: features)
        let reply: FedFrame
        switch request.knownType {
        case .hello:
            state.helloAnswered = true
            connections[connection] = state
            reply = FedHelloCodec.buildLocalHello(
                policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa",
                ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
        case .catalog:
            let operations: [[String: Any]] = offersOwnProof
                ? [["name": FedOperation.ownProofRead.rawValue, "kind": "query"]]
                : [["name": FedOperation.presenceRequestStatus.rawValue, "kind": "query"]]
            var modules: [[String: Any]] = [["module_id": "callosum", "management": ["operations": operations]]]
            if offersFleet {
                for (module, method) in [("entorhinal", FedOperation.agentFleetIdentity), ("prefrontal", .fleetStatus)] {
                    modules.append(["module_id": module, "management": [
                        "operations": [["name": method.rawValue, "kind": "query"]],
                    ]])
                }
            }
            reply = FedFrame(type: "catalog", fields: ["generation": .integer(1)],
                body: try JSONSerialization.data(withJSONObject: ["modules": modules]))
        case .call:
            guard let object = try JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                  let method = object["method"] as? String,
                  let params = object["params"] as? [String: Any],
                  let effectField = request.header["effect"] else { return }
            if method == FedOperation.ownProofRead.rawValue {
                let moduleName: String?
                if case let .string(text)? = request.header["module"] { moduleName = text } else { moduleName = nil }
                proofCalls.append(ProofCall(connection: connection, module: moduleName,
                    method: method, paramsEmpty: params.isEmpty))
            }
            let body: Data
            if method == FedOperation.agentFleetIdentity.rawValue || method == FedOperation.fleetStatus.rawValue {
                let served = try FleetStatusSamples.object(
                    method == FedOperation.agentFleetIdentity.rawValue ? "entorhinal-served" : "core-served")
                body = try FleetStatusSamples.data(served[params["token"] == nil ? "full" : "unchanged"]!)
            } else {
                let list = byConnection[connection] ?? []
                body = list.indices.contains(state.callIndex) ? list[state.callIndex] : fallback
                state.callIndex += 1
                connections[connection] = state
            }
            reply = FedFrame(type: "call_frame", fields: [
                "effect": effectField, "k": .string("response"), "binary": .boolean(false), "last": .boolean(true),
            ], body: body)
        default:
            return
        }
        let encoded = try FedFrameCodec.encode(
            reply, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features)
        await wire.enqueueInbound(encoded)
    }
}

extension OwnProofTests {
    @Test func pictureOfThePageWithProofCardInLightDarkAndTextSizes() async throws {
        let environment = ProcessInfo.processInfo.environment
        let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"]
        let folder = path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

        for (style, category, suffix) in [
            (UIUserInterfaceStyle.light, UIContentSizeCategory.large, "light"),
            (UIUserInterfaceStyle.dark, .large, "dark"),
            (UIUserInterfaceStyle.light, .accessibilityExtraExtraExtraLarge, "ax-light"),
            (UIUserInterfaceStyle.dark, .accessibilityExtraExtraExtraLarge, "ax-dark"),
        ] {
            let visit = OwnProofVisit(computerName: "studio", client: nil,
                answer: OwnProofAnswer(state: "none", sessionProven: false))
            let page = makeScreen(proof: visit, appAttestSupported: true)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 1_800)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            window.rootViewController = page
            window.makeKeyAndVisible()
            page.view.frame = window.bounds
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()

            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
            #expect(labels.contains(Self.headline))
            #expect(labels.contains("Scan the code"))

            let contentHeight = ceil(page.scroll.contentSize.height + page.view.safeAreaInsets.top + 120)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: max(852, min(contentHeight, 2_600)))
            page.view.frame = window.bounds
            window.setNeedsLayout()
            window.layoutIfNeeded()

            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            #expect(png.count > 10_000)
            if let folder {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try png.write(to: folder.appendingPathComponent("computer-proof-card-\(suffix).png"), options: .atomic)
            }
            window.isHidden = true
            window.rootViewController = nil
        }
    }
}
