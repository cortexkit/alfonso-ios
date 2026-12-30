import CryptoKit
import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the phone does when a computer says whether an answer to "Verify it's you" counted.
@MainActor @Suite(.serialized)
struct PresenceNotCountedTests {
    private typealias Fixture = PresenceWireFixture

    /// A phone that has just answered a question, and the watch on which the computer says what became of it.
    private struct Answered {
        let computer: PresenceTestComputer
        let service: OperatorPresenceService
        let watch: ScriptedWatch
        let digest: String
    }

    private static func results(_ code: String?) -> [String: Any] {
        guard let code else { return ["counted": true] }
        return ["counted": false, "causes": [["code": code, "group": "permission", "module": "subc"]]]
    }

    private static func notice(_ digest: String, _ code: String?, id: String = Fixture.id) throws -> Data {
        var result = results(code)
        result["answer_sha256"] = digest
        return try JSONSerialization.data(withJSONObject: ["ended": "answered", "request_id": id, "result": result])
    }

    private func answer() async throws -> Answered {
        let computer = PresenceTestComputer(features: [1: ["presence-any-device-v1", PresenceResults.feature], 2: [PresenceResults.feature]])
        let registration = ConfigConsentKeyRegistry.Registration(facts: Fixture.facts, keyFingerprint: "test", session: 1)
        let signer = try RecordingPresenceSigner()
        let service = OperatorPresenceService(approvals: .init(current: { _ in registration }, facts: { _, _ in Fixture.facts },
                                                               signer: { _ in signer }, setUp: { _ in }), toast: { _ in })
        service.setComputers([computer.computer()])
        service.setForeground(true)
        try #require(await WatchTestSupport.eventually { await computer.watches.first != nil })
        let watch = try #require(await computer.watches.first)
        watch.send(.notice(try Fixture.request()))
        try #require(await WatchTestSupport.eventually { service.current?.setup == .ready })
        service.perform(.approve, on: try #require(service.current))
        try #require(await WatchTestSupport.eventually { service.current == nil })
        let sent = try #require(await computer.writes.first).text
        let signature = try #require(sent["signature"].flatMap { Data(base64Encoded: $0) })
        let statement = try #require(sent["statement"])
        let bytes = Data(statement.utf8) + Data([0]) + signature
        return .init(computer: computer, service: service, watch: watch,
                     digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    }

    @Test func theWatchAsksForResultsOnlyWhereTheSessionListsThem() throws {
        let without = OperatorPresenceSubscription.openingParameters(peerAdvertisedFeatures: [])
        let with = OperatorPresenceSubscription.openingParameters(peerAdvertisedFeatures: [PresenceResults.feature])
        #expect(without["results"] == nil)
        #expect(with["results"] == true)
        #expect(with.filter { $0.key != "results" } == without)
    }

    @Test func anAnswerThatDidNotCountStaysUntilThePersonClosesIt() async throws {
        let phone = try await answer()
        defer { phone.service.stop() }
        // The usual end of the question says nothing about the answer.
        phone.watch.send(.notice(try Fixture.ended()))
        phone.watch.send(.notice(try Self.notice(phone.digest, "approval_key_waits")))
        try #require(await WatchTestSupport.eventually { !phone.service.notCounted.isEmpty })
        let notice = try #require(phone.service.notCounted.first)
        #expect(notice.reason == .keyWaits && notice.computerName == "Studio")
        #expect(try CauseText().string(#require(notice.words.heading)).contains("Studio"))
        #expect(!notice.words.lines.isEmpty)
        // The computer repeats a result after the watch was lost.
        phone.watch.send(.notice(try Self.notice(phone.digest, "approval_key_waits")))
        await phone.computer.reconnect()
        phone.watch.send(.ended(.init(reason: "session_lost")))
        try #require(await WatchTestSupport.eventually { await phone.computer.watches.count == 2 })
        let again = try #require(await phone.computer.watches.last)
        again.send(.notice(try Self.notice(phone.digest, "approval_key_waits")))
        again.send(.notice(try Fixture.request(id: "00000000000000000000000000000011")))
        try #require(await WatchTestSupport.eventually { phone.service.current != nil })
        #expect(phone.service.notCounted == [notice])
        phone.service.closeNotCounted()
        #expect(phone.service.notCounted.isEmpty)
        #expect(await phone.computer.writes.count == 1)
    }

    @Test func aResultThatComesAfterAReconnectionStillFindsItsAnswer() async throws {
        let phone = try await answer()
        defer { phone.service.stop() }
        await phone.computer.reconnect()
        phone.watch.send(.ended(.init(reason: "session_lost")))
        try #require(await WatchTestSupport.eventually { await phone.computer.watches.count == 2 })
        try #require(await phone.computer.watches.last).send(.notice(try Self.notice(phone.digest, "approval_proof_invalid")))
        #expect(await WatchTestSupport.eventually { phone.service.notCounted.map(\.reason) == [.invalidProof] })
    }

    @Test(arguments: ["counted", "another answer", "another request"])
    func nothingIsSaidAboutAnAnswerThatCountedOrIsNotThisPhones(_ which: String) async throws {
        let phone = try await answer()
        defer { phone.service.stop() }
        let notice = switch which {
        case "counted": try Self.notice(phone.digest, nil)
        case "another answer": try Self.notice(String(repeating: "a", count: 64), "approval_key_waits")
        default: try Self.notice(phone.digest, "approval_key_waits", id: "00000000000000000000000000000012")
        }
        phone.watch.send(.notice(notice))
        // The next question shows that the notice before it has been read.
        phone.watch.send(.notice(try Fixture.request(id: "00000000000000000000000000000011")))
        try #require(await WatchTestSupport.eventually { phone.service.current != nil })
        #expect(phone.service.notCounted.isEmpty)
    }

    /// Every recorded result, through the same library that the app asks.
    @Test func theRecordedResultsSayWhatBecameOfEachAnswer() throws {
        let url = TestFolders.fixtures.appendingPathComponent("presence-result-v1/cases.json")
        let recorded = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(recorded["hello_feature"] as? String == PresenceResults.feature)
        // The empty one is an answer that counted.
        let expected: [String: [PresenceResults.Reason]] = [
            "counted_yes": [], "counted_no": [], "waiting_key_rsa": [.keyWaits], "invalid_proof_review": [.invalidProof],
            "answered_elsewhere_review": [.alreadyClosed], "unknown_cause": [.unknown],
        ]
        let answers = try #require(recorded["answers"] as? [[String: Any]])
        #expect(Set(answers.compactMap { $0["case"] as? String }) == Set(expected.keys))
        for answer in answers {
            let name = try #require(answer["case"] as? String)
            let request = try #require((answer["answer"] as? [String: Any])?["request"] as? [String: Any])
            let params = try #require(request["params"] as? [String: String])
            let rules = PresenceResults()
            let id = try #require(params["request_id"]), statement = try #require(params["statement"])
            let signature = try #require(params["signature"].flatMap { Data(base64Encoded: $0) })
            let number = try #require(rules.sent(request: id, statement: Data(statement.utf8), signature: signature, now: 0))
            let reasons = try #require(expected[name])
            let read = try #require(answer["notices"] as? [[String: Any]]).map {
                rules.notice(try JSONSerialization.data(withJSONObject: $0), now: 1)
            }
            #expect(read == [.ordinary, .ordinary, .matched(number: number, reason: reasons.first)], "\(name)")
        }
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func theSheetNamesTheComputerAndSaysWhy(_ style: UIUserInterfaceStyle) async throws {
        for reason in PresenceResults.Reason.allCases {
            let words = try #require(PresenceResults().words(reason, computer: "Studio", languages: ["en"]))
            var closed = 0
            let sheet = PresenceNotCountedSheet(.init(computer: Fixture.computer, answer: 1, reason: reason, words: words, computerName: "Studio")) {
                closed += 1
            }
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            window.overrideUserInterfaceStyle = style
            let root = UIViewController()
            root.view.backgroundColor = .systemBackground
            window.rootViewController = root
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            root.present(sheet, animated: false)
            try #require(await WatchTestSupport.eventually { sheet.viewIfLoaded?.window != nil && !sheet.isBeingPresented })
            window.layoutIfNeeded()
            let texts = UIKitComparison.visibleTexts(in: sheet.view)
            for line in words.lines { #expect(texts.contains(CauseText().string(line)), "\(reason)") }
            #expect(texts.joined(separator: " ").contains("Studio"), "\(reason)")
            #expect(!texts.contains { $0.contains(reason.rawValue) })
            if let folder = ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"] {
                let picture = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try picture.write(to: URL(filePath: folder).appending(path: "not-counted-\(reason.rawValue)-\(style == .dark ? "dark" : "light").png"))
            }
            #expect(closed == 0)
            sheet.dismiss(animated: false)
            #expect(await WatchTestSupport.eventually { closed == 1 })
        }
    }
}
