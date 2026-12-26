import Foundation
import Testing
@testable import Alfonso

@MainActor struct PairingBatchCopyTests {
    @Test func eachStageUsesTheApprovedCopy() throws {
        typealias Stage = PairingBatchLaunchFixture.Stage
        let offer = Stage.offer.copy
        #expect(offer.title == "Pair with 3 more computers?")
        #expect(offer.introduction == "mac-studio confirmed these computers on its own screen.")
        #expect(offer.footnote == "Each computer gives this phone its standard phone access. Its vault actions wait for confirmation on each computer.")
        #expect(offer.primaryAction == "Pair with 3 computers")
        #expect(offer.rows.map(\.name) == ["Test VM", "office-linux", "studio-pc", "home-mac"])
        #expect(offer.rows.map(\.fingerprint) == ["1a2b3c4d", "3c4d5e6f", "5e6f7a8b", "9a8b7c6d"])
        #expect(offer.rows.map(offer.status) == [nil, nil, nil, "Already paired"])

        let pairing = Stage.pairing.copy
        #expect(pairing.title == "Pairing with 3 computers")
        #expect(pairing.footnote == "Keep Alfonso open until it finishes.")
        #expect(pairing.rows.map(pairing.status) == ["Paired", "Pairing…", "Waiting"])
        #expect(pairing.primaryAction == nil)

        let done = Stage.done.copy
        #expect(done.title == "Paired with your 3 computers")
        #expect(done.introduction == "Their Fonsos now show on this phone.")
        #expect(done.primaryAction == "Done")

        let some = Stage.some.copy
        #expect(some.title == "Paired with 1 of 3 computers")
        #expect(some.primaryAction == "Done")
        #expect(some.rows.map { PairingBatchCopy.detail($0, confirmer: some.confirmer) } == [nil,
            "office-linux doesn't let mac-studio add phones for it. On office-linux, turn on \"Add phones\" for mac-studio in Computers, then try again.",
            "studio-pc's answer didn't arrive."])

        let alarm = Stage.alarm.copy
        #expect(alarm.alarms == ["The connection to office-linux may have been intercepted. It wasn't paired. Don't pair with it until you know why."])
        #expect(alarm.rows.map { PairingBatchCopy.detail($0, confirmer: alarm.confirmer) } == [nil,
            "Its connection didn't match what this phone saw."])
        #expect(Stage.ended.copy.title == "This offer ended. Nothing was paired.")
        #expect(Stage.ended.copy.primaryAction == "Done")
    }

    @Test func leftOutWarningUsesTheClaimOnlyInsideCurlyQuotesAndHasAnUnnamedForm() {
        let named = PairingBatchLaunchFixture.Stage.leftOut.copy
        #expect(named.title == "Pair with 2 more computers?")
        #expect(named.rows.map(\.name) == ["Test VM", "office-linux", "home-mac"])
        #expect(named.leftOut == ["mac-studio offered “studio-pc” (key 5e6f7a8b), but your account's list doesn't show that key, so it was left out."])
        #expect(PairingBatchLaunchFixture.Stage.leftOutUnnamed.copy.leftOut == [
            "mac-studio offered a computer (key 5e6f7a8b), but your account's list doesn't show that key, so it was left out.",
        ])
    }

    @Test func anUnpinnedAlreadyPairedExclusionIsNotCalledPaired() throws {
        var copy = PairingBatchLaunchFixture.Stage.offer.copy
        let excluded = try #require(copy.rows.last)
        #expect(copy.status(excluded) == "Already paired")
        copy.pinnedKeys = []
        #expect(copy.status(excluded) == "Earlier pairing not finished")
        #expect(copy.primaryAction == "Pair with 3 computers")
    }

    @Test func producerCodesMapToTheApprovedReasonsWithoutServerText() throws {
        func detail(_ state: PairingBatchSnapshot.Target.State) -> String? {
            let target = PairingBatchSnapshot.Target(key: Data(repeating: 1, count: 32), fingerprint: "83bfe29e",
                name: "office-linux", offeredName: nil, state: state)
            return PairingBatchCopy.detail(target, confirmer: "mac-studio")
        }
        let policy = try code(in: "mismatch-01-opened", targetState: "skipped")
        #expect(policy == "fed_not_allowed")
        #expect(detail(.refused(policy)) == "office-linux doesn't let mac-studio add phones for it. On office-linux, turn on \"Add phones\" for mac-studio in Computers, then try again.")
        let expiry = try code(in: "channel-loss-03-ended", targetState: "expired")
        #expect(expiry == "fed_pairing_expired")
        #expect(detail(.refused(expiry)) == "office-linux ran out of time. Start again on mac-studio.")
        #expect(detail(.expired) == "office-linux ran out of time. Start again on mac-studio.")
        #expect(detail(.refused("fed_class_not_allowed")) == "office-linux doesn't accept phones.")
        #expect(detail(.refused("fed_target_unavailable")) == "mac-studio couldn't reach office-linux.")
        let failed = try code(in: "not-granted", targetState: "not_granted")
        #expect(failed == "fed_pairing_failed")
        #expect(detail(.refused(failed)) == "Pairing with office-linux failed. Nothing was saved.")
        #expect(detail(.refused("future_code")) == "Pairing with office-linux failed. Nothing was saved.")
        #expect(detail(.unknown) == "Couldn't finish.")
    }

    private struct Sample: Decodable {
        struct Watch: Decodable {
            struct Target: Decodable { let state: String; let code: String? }
            let targets: [Target]
        }
        let c_watch: Watch
        let d_watch: Watch?
    }

    private func code(in file: String, targetState: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/remote-pairing-batch-v1/\(file).json")
        let sample = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: url))
        return try #require((sample.d_watch ?? sample.c_watch).targets.first { $0.state == targetState }?.code)
    }
}
