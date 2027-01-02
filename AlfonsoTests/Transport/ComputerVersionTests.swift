import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ComputerVersionTests {
    @Test func aComputerCardDoesNotGrowWhenFourUpdatesAppear() throws {
        let core = try AllComputers()
        let body = try ComputerVersionSamples.read("oak-server")
        let reading = try core.answer(id: "oak-server", body: String(decoding: body, as: UTF8.self))
        #expect(reading.isReadable)
        let computers = [AllComputers.Computer(id: "oak-server", name: "Oak server", main: false, reach: .connected)]
        let pages = try core.pages(languages: ["en"], computers: computers, notesRefused: [:])
        let brief = try #require(pages.computers["oak-server"]?.brief)
        let status = ComputerStatus(key: "oak-server", name: "Oak server", state: .answering, agentCount: 2)
        let words = CauseText(now: .now)
        #expect(words.string(brief.says) == "4 updates")
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let layout = ComputerVersionLayout(width: 350, category: category, words: words)
            let detail = "Connected · 2 Fonsos"
            let before = layout.computerCard(status, detail: detail, brief: nil, reserveBrief: true) {}
            let after = layout.computerCard(status, detail: detail, brief: brief, reserveBrief: true) {}
            #expect(before.size == after.size)
            #expect(after.make().accessibilityLabel?.contains("4 updates") == true)
        }
    }

    @Test func reachFollowsTheFilteredCatalogAndTheService() async throws {
        try await withTemporaryFolder { folder in
            let rig = try ComputerVersionRig(folder)
            let old = ComputerVersionPeer(read: false, other: true, feature: false)
            let hidden = ComputerVersionPeer(read: false, other: false, feature: false)
            let denied = ComputerVersionPeer(read: false, other: true, feature: true)
            let offered = ComputerVersionPeer(read: true, other: false, feature: false)
            rig.add([(old, "old"), (hidden, "hidden"), (denied, "denied"), (offered, "offered")])
            #expect(rig.driver.reach(for: "old") == .connected, "its catalog isn't read yet")
            rig.driver.appear(UUID())
            try #require(await WatchTestSupport.eventually { await offered.requests == [.read] })
            try #require(await WatchTestSupport.eventually {
                rig.driver.reach(for: "old") == .tooOld && rig.driver.reach(for: "hidden") == .refused
                    && rig.driver.reach(for: "denied") == .refused
            })
            #expect(rig.driver.reach(for: "offered") == .connected)
            #expect(await (old.requests + hidden.requests + denied.requests).isEmpty)
            await offered.reply(.tooOld)
            #expect(await WatchTestSupport.eventually { rig.driver.reach(for: "offered") == .tooOld })
        }
    }

    /// What Connected Devices answers, recorded by its own tests.
    @Test func everyRecordedAnswerAndRefusalIsRead() throws {
        let file = SignedSample.fixtures.appendingPathComponent("computer-read-v1/cases.json")
        let cases = try #require((JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["cases"] as? [[String: Any]])
        let core = try AllComputers()
        var refusals: [String: String] = [:]
        for one in cases {
            let name = try #require(one["name"] as? String)
            let isNotes = (one["request"] as? [String: Any])?["method"] as? String == FedOperation.computerNotes.rawValue
            for reply in [one["reply"]].compactMap({ $0 }) + (one["notices"] as? [Any] ?? []) {
                let body = String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
                if isNotes {
                    let reading = try core.notes(body: body)
                    #expect(reading.isReadable, "\(name): \(reading.why ?? "")")
                } else {
                    let reading = try core.answer(id: name, body: body)
                    #expect(reading.isReadable, "\(name): \(reading.why ?? "")")
                }
            }
            if let code = (one["error"] as? [String: Any])?["code"] as? String {
                refusals[name] = "\(ComputerVersionReply(refusedWith: code))"
            }
        }
        #expect(refusals == ["service_too_old": "tooOld", "service_away": "noAnswer", "notes_no_update": "noUpdate"])
    }

    @Test func anOffComputerIsNotConnectedAndKeepsItsOwnTimeAfterRestart() async throws {
        try await withTemporaryFolder { folder in
            let rig = try ComputerVersionRig(folder), willow = ComputerVersionPeer()
            rig.add([(willow, "willow")])
            let token = UUID()
            rig.driver.appear(token)
            try #require(await WatchTestSupport.eventually { await willow.requests.count == 1 })
            let answer = try ComputerVersionSamples.read("willow")
            await willow.reply(.answer(answer))
            try #require(await WatchTestSupport.eventually { await rig.disk.kept(for: "willow", account: "one") == answer })
            rig.off("willow")
            #expect(rig.driver.reach(for: "willow") == .off(sinceMs: 1_798_737_500_000))
            #expect(rig.driver.pages?.computers["willow"]?.brief == nil)
            rig.driver.leave(token)

            let restarted = try ComputerVersionRig(folder)
            restarted.add([(willow, "willow")])
            restarted.off("willow")
            restarted.driver.appear(UUID())
            try #require(await WatchTestSupport.eventually { restarted.driver.pages?.computers["willow"]?.cortexkit?.version == "0.25.73" })
            #expect(restarted.driver.pages?.computers["willow"]?.parts.line?.pieces.contains(
                .time(at: 1_798_737_500_000, form: .moment)) == true)
            #expect(await willow.requests == [.read])
        }
    }

    @Test func onlyAnOpenForegroundPagePollsAndOneSlowComputerDoesNotBlockAnother() async throws {
        try await withTemporaryFolder { folder in
            let clock = TurnedClock(), rig = try ComputerVersionRig(folder, clock: clock.sending)
            let oak = ComputerVersionPeer(), birch = ComputerVersionPeer()
            let oakBody = try ComputerVersionSamples.read("oak-server"), birchBody = try ComputerVersionSamples.read("birch")
            rig.add([(oak, "oak-server"), (birch, "birch")])
            clock.turn(by: 180_000)
            #expect(!clock.isWaitedFor)
            #expect(await (oak.requests + birch.requests).isEmpty)

            let visit = UUID()
            rig.driver.appear(visit)
            try #require(await WatchTestSupport.eventually { await (oak.requests.count, birch.requests.count) == (1, 1) })
            await oak.reply(.answer(oakBody))
            try #require(await WatchTestSupport.eventually { rig.driver.pages?.computers["oak-server"]?.cortexkit != nil && clock.isWaitedFor })
            clock.turn(by: 60_000)
            try #require(await WatchTestSupport.eventually { await oak.requests.count == 2 })
            #expect(await birch.requests.count == 1, "its outstanding read is not doubled")
            await oak.reply(.noAnswer)
            await birch.reply(.answer(birchBody))
            try #require(await WatchTestSupport.eventually { rig.driver.pages?.computers["birch"]?.cortexkit != nil && clock.isWaitedFor })
            clock.turn(by: 60_000)
            try #require(await WatchTestSupport.eventually { await (oak.requests.count, birch.requests.count) == (3, 2) })
            rig.driver.setActive(false)
            try #require(await WatchTestSupport.eventually { await (oak.cancellations, birch.cancellations) == (1, 1) })
            await oak.reply(.noAnswer)
            await birch.reply(.noAnswer)
            clock.turn(by: 180_000)
            #expect(!clock.isWaitedFor)
            #expect(await oak.requests.count == 3)
            #expect(await birch.requests.count == 2)
        }
    }

    @Test func theNextPageTakesAnAnswerOfTheLastTenSeconds() async throws {
        try await withTemporaryFolder { folder in
            let clock = TurnedClock(), rig = try ComputerVersionRig(folder, clock: clock.sending), birch = ComputerVersionPeer()
            rig.add([(birch, "birch")])
            let list = UUID(), computer = UUID()
            rig.driver.appear(list)
            try #require(await WatchTestSupport.eventually { await birch.requests.count == 1 })
            await birch.reply(.answer(try ComputerVersionSamples.read("birch")))
            try #require(await WatchTestSupport.eventually { rig.driver.pages?.computers["birch"]?.cortexkit != nil })
            clock.turn(by: 9_999)
            rig.driver.appear(computer)
            await WatchTestSupport.settle()
            #expect(await birch.requests.count == 1)
            rig.driver.leave(computer)
            clock.turn(by: 1)
            rig.driver.appear(computer)
            #expect(await WatchTestSupport.eventually { await birch.requests.count == 2 })
        }
    }

    @Test func closingTheLastPageCancelsAReadAndRejectsItsLateAnswer() async throws {
        try await withTemporaryFolder { folder in
            let rig = try ComputerVersionRig(folder), computer = ComputerVersionPeer()
            rig.add([(computer, "birch")])
            let visit = UUID()
            rig.driver.appear(visit)
            try #require(await WatchTestSupport.eventually { await computer.requests == [.read] })
            rig.driver.leave(visit)
            try #require(await WatchTestSupport.eventually { await computer.cancellations == 1 })
            #expect(await computer.permit?() == false)
            await computer.reply(.answer(try ComputerVersionSamples.read("birch")))
            #expect(rig.driver.pages?.computers["birch"]?.cortexkit == nil)
            #expect(await rig.disk.kept(for: "birch", account: "one") == nil)
        }
    }

    @Test(arguments: ["account", "pairing", "connection"])
    func anAnswerCannotCrossItsBinding(_ change: String) async throws {
        try await withTemporaryFolder { folder in
            let rig = try ComputerVersionRig(folder), computer = ComputerVersionPeer()
            rig.add([(computer, "birch")])
            rig.driver.appear(UUID())
            try #require(await WatchTestSupport.eventually { await computer.requests.count == 1 })
            switch change {
            case "account": rig.lease.revoke(); rig.driver.forgetAccount()
            case "pairing": rig.add([])
            default: await computer.replaceSession()
            }
            let answer = try ComputerVersionSamples.read("birch")
            await computer.reply(.answer(answer))
            if change == "connection" {
                try #require(await WatchTestSupport.eventually { await computer.requests.count == 2 })
                #expect(rig.driver.pages?.computers["birch"]?.cortexkit == nil)
                await computer.reply(.answer(answer))
                #expect(await WatchTestSupport.eventually { rig.driver.pages?.computers["birch"]?.cortexkit != nil })
            } else {
                #expect(rig.driver.pages?.computers["birch"] == nil)
                #expect(await rig.disk.kept(for: "birch", account: "one") == nil)
            }
        }
    }

    @Test func aFormerAccountsAnswerIsNeverRestoredAndLeavingErasesThePlace() async throws {
        try await withTemporaryFolder { folder in
            let stores = AppStores(temporaryFolder: folder)
            let disk = stores.computerReadings
            let bytes = try ComputerVersionSamples.read("oak-server")
            disk.keep(bytes, for: "oak-server", account: "former", whileCurrent: { true })
            #expect(await disk.kept(for: "oak-server", account: "former") == bytes)
            #expect(await disk.kept(for: "oak-server", account: "current") == nil)
            try await stores.forgetAccount()
            #expect(!FileManager.default.fileExists(atPath: stores.places.computerReadings.path))
        }
    }

    @Test func notesUseTheRulesFirstChoiceThenTheNextAndDoNotFollowANewVersion() async throws {
        try await withTemporaryFolder { folder in
            let rig = try ComputerVersionRig(folder), oak = ComputerVersionPeer(), birch = ComputerVersionPeer()
            let visit = UUID()
            rig.add([(oak, "oak-server"), (birch, "birch")])
            rig.driver.appear(visit, updates: true)
            try #require(await WatchTestSupport.eventually { await (oak.requests.count, birch.requests.count) == (1, 1) })
            await oak.reply(.answer(try ComputerVersionSamples.read("oak-server")))
            await birch.reply(.answer(try ComputerVersionSamples.read("birch")))
            @MainActor func core() -> AllComputers.PartUpdate? { rig.driver.pages?.updates.parts.first { $0.id == "core" } }
            try #require(await WatchTestSupport.eventually { core()?.askNotes == "oak-server" && rig.driver.pages?.computers["birch"]?.cortexkit != nil })
            rig.driver.toggleNotes("core")
            try #require(await WatchTestSupport.eventually { await oak.requests == [.read, .notes(part: "core")] })
            #expect(rig.driver.loadingNotes == ["core"])
            await oak.reply(.refused)
            try #require(await WatchTestSupport.eventually { await birch.requests == [.read, .notes(part: "core")] })
            await birch.reply(.answer(ComputerVersionSamples.notes))
            try #require(await WatchTestSupport.eventually { core()?.notes != nil && rig.driver.openNotes.contains("core") })
            #expect(rig.driver.loadingNotes.isEmpty)
            rig.driver.toggleNotes("core")
            rig.driver.toggleNotes("core")
            #expect(rig.driver.openNotes == ["core"])
            #expect(await birch.requests == [.read, .notes(part: "core")])

            rig.driver.refresh()
            try #require(await WatchTestSupport.eventually { await (oak.requests.count, birch.requests.count) == (3, 3) })
            await oak.reply(.noAnswer)
            let newer = try String(decoding: ComputerVersionSamples.read("birch"), as: UTF8.self)
                .replacingOccurrences(of: "\"to\": \"0.25.80\"", with: "\"to\": \"0.25.81\"")
            await birch.reply(.answer(Data(newer.utf8)))
            try #require(await WatchTestSupport.eventually { core().map { CauseText(now: .now).string($0.versions).contains("0.25.81") } == true })
            #expect(core()?.notes == nil)
            #expect(rig.driver.openNotes.isEmpty)
        }
    }

    @Test func notesAreNotOfferedWhenNoCatalogPromisesThem() async throws {
        try await withTemporaryFolder { folder in
            let rig = try ComputerVersionRig(folder), oak = ComputerVersionPeer(notes: false)
            rig.add([(oak, "oak-server")])
            rig.driver.appear(UUID(), updates: true)
            try #require(await WatchTestSupport.eventually { await oak.requests.count == 1 })
            await oak.reply(.answer(try ComputerVersionSamples.read("oak-server")))
            try #require(await WatchTestSupport.eventually { rig.driver.pages?.updates.parts.isEmpty == false })
            #expect(rig.driver.pages?.updates.parts.allSatisfy { $0.askNotes == nil } == true)
            rig.driver.toggleNotes("core")
            #expect(rig.driver.openNotes.isEmpty)
            #expect(await oak.requests == [.read])
        }
    }
}

@MainActor
struct ComputerVersionRig {
    let driver: ComputerVersions
    let disk: ComputerReadings
    let lease = RevocableLease()

    init(_ folder: URL, clock: SendingClock = .init(), languages: [String] = ["en"]) throws {
        disk = ComputerReadings(folder: folder.appendingPathComponent("answers"))
        driver = try ComputerVersions(accountID: "one", account: lease, disk: disk,
                                      rounds: UpdateRoundStore(folder: folder.appendingPathComponent("rounds")), languages: languages, clock: clock, active: true, followApp: false)
    }

    func add(_ peers: [(ComputerVersionPeer, String)], off: Set<String> = []) {
        driver.know(peers.map { .init(key: $0.1, name: ComputerVersionSamples.names[$0.1] ?? $0.1,
                                    client: $0.0, isLive: { true }) })
        driver.report(peers.map { status($0.1, off.contains($0.1) ? .notAnswering(lastAnswered: nil) : .answering) })
    }

    func off(_ key: String) { driver.report([status(key, .notAnswering(lastAnswered: nil))]) }

    private func status(_ key: String, _ state: ComputerStatus.State) -> ComputerStatus {
        .init(key: key, name: ComputerVersionSamples.names[key] ?? key, state: state, agentCount: 0)
    }
}

enum ComputerVersionSamples {
    static let names = ["birch": "Birch", "oak-server": "Oak server", "willow": "Willow"]
    static let notes = Data(#"""
        {"notes":{"part":"subc","to":"0.25.80","changelog":{"earlier_missing":true,"entries":[
          {"version":"0.25.80","published_at":"2026-12-29T14:00:00Z","notes":"### New\n\n- One **important** thing.\n- Read the [guide](https://example.test/guide) or run `[demo](literal)`.\n\n![A diagram](https://example.test/image.png)"},
          {"version":"0.25.79","notes":"An older detail.","truncated":true}
        ]}}}
        """#.utf8)

    /// The CortexKit service's own words about a computer, as Connected Devices hands them on.
    static func read(_ computer: String) throws -> Data {
        let words = try Data(contentsOf: TestFolders.repository.appendingPathComponent(
            "Packages/SignedKit/bridge/fixtures/all_computers/ck-computer-v1/invented-\(computer).json"))
        return Data(#"{"computer": "#.utf8) + words + Data("}".utf8)
    }
}

actor ComputerVersionPeer: ComputerVersionsConnection {
    private let serial = LockedValue<UInt64>(1)
    private let advertised: ComputerVersionOffers
    private let stream = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var waiting: [CheckedContinuation<ComputerVersionReply, Never>] = []
    private var repeatedRead: Data?
    private(set) var requests: [ComputerVersionRequest] = []
    private(set) var cancellations = 0
    private(set) var permit: (@Sendable () -> Bool)?

    init(read: Bool = true, other: Bool = true, feature: Bool = true, notes: Bool = true) {
        advertised = .init(session: 1, hasOtherOperation: other, hasReadFeature: feature, read: read, notes: notes)
    }

    nonisolated func presenceSessionSerial() -> UInt64? { serial.withLock { $0 } }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        stream.continuation.yield()
        return stream.stream
    }

    func replaceSession() {
        serial.withLock { $0 += 1 }
        stream.continuation.yield()
    }

    func computerVersionOffers() -> ComputerVersionOffers? {
        .init(session: serial.withLock { $0 }, hasOtherOperation: advertised.hasOtherOperation,
              hasReadFeature: advertised.hasReadFeature, read: advertised.read, notes: advertised.notes)
    }

    func readComputerVersion(_ request: ComputerVersionRequest, session: UInt64,
                             whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerVersionReply {
        requests.append(request)
        permit = whileCurrent
        if request == .read, let repeatedRead { return .answer(repeatedRead) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append($0) }
        } onCancel: { Task { await self.cancelled() } }
    }

    func reply(_ reply: ComputerVersionReply) {
        if !waiting.isEmpty { waiting.removeFirst().resume(returning: reply) }
    }

    func serveReads(_ bytes: Data) { repeatedRead = bytes }

    func sendComputerUpdate(_ step: ComputerUpdateStep, session: UInt64, whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerUpdateReply {
        .noAnswer
    }

    private func cancelled() { cancellations += 1 }

    func mainComputer() async -> String? { nil }

    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
}
