import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoBase

/// The parts of adding a computer that stand without a page: how often a code can be tried, and which computers hear of a new one.
struct AddComputerTests {
    private static func settings() -> UserDefaults { UserDefaults(suiteName: "add-computer-\(UUID().uuidString)")! }
    private static let start: Int64 = 1_798_740_000_000, minute: Int64 = 60_000

    @Test func tenGuessesInAnHourAreEnoughAndAFoundComputerIsNoGuess() {
        let settings = Self.settings()
        func tries() -> AddComputerTries { AddComputerTries(settings: settings) }
        for number in 0..<10 {
            let run = Data([UInt8(number)]), now = Self.start + Int64(number) * Self.minute
            #expect(tries().waits(nowMs: now) == nil)
            #expect(tries().count(run: run, nowMs: now) == .counted)
            #expect(tries().count(run: run, nowMs: now) == .usedUp)
        }
        let now = Self.start + 20 * Self.minute, free = Self.start + 60 * Self.minute
        #expect(tries().count(run: Data([10]), nowMs: now) == .wait(untilMs: free))
        #expect(tries().waits(nowMs: free) == nil)
        tries().worked(run: Data([3]), nowMs: now)
        #expect(tries().count(run: Data([10]), nowMs: now) == .counted)
    }

    @Test func thirtyGuessesInADayAreEnoughAndAClockSetBackHoldsNobodyLonger() {
        let settings = Self.settings(), tries = AddComputerTries(settings: settings)
        for number in 0..<30 {
            #expect(tries.count(run: Data([UInt8(number)]), nowMs: Self.start + Int64(number) * 10 * Self.minute) == .counted)
        }
        let last = Self.start + 290 * Self.minute, dayAfterTheFirst = Self.start + 24 * 60 * Self.minute
        #expect(tries.waits(nowMs: last + 90 * Self.minute) == dayAfterTheFirst)
        #expect(tries.waits(nowMs: dayAfterTheFirst) == nil)
        // Two days back: every try counts as just made, and is over a day later.
        let back = Self.start - 2 * 24 * 60 * Self.minute
        #expect(tries.waits(nowMs: back) == back + 24 * 60 * Self.minute)
    }

    @Test func onlyAComputerThatKnowsThisPhonesKeyTakesItsWordForANewOne() {
        let settings = Self.settings()
        func computer(_ digit: Character, _ name: String) -> PairedComputer { PairedComputer(peerPublicKeyHex: String(repeating: digit, count: 64), name: name) }
        let all = [computer("1", "Studio"), computer("2", "Attic"), computer("3", "Den"), computer("4", "Copy of Studio"), computer("5", "Gone")]
        for (computer, key) in zip(all, ["now", "earlier", nil, "now", "now"]) {
            guard let key else { continue }
            ConfirmationKeyPairings.record(.init(pairingID: "pair:\(computer.name)", keyFingerprint: key), forComputer: computer.id, defaults: settings)
        }
        settings.set(Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.name.contains("Studio") ? "studio" : $0.name) }), forKey: ComputerMachineIDs.defaultsKey)
        EndedPairings.saidGoodbye(all[4].id, defaults: settings)
        EndedPairings.confirm(all[4].id, defaults: settings)

        let peers = AddComputerPeers.list(all, keyFingerprint: "now", settings: settings)
        #expect(peers.map(\.name) == ["Studio", "Attic", "Den", "Copy of Studio"])
        // Of two entries of one computer the newer one is the computer as it is now.
        #expect(peers.map(\.statement) == [nil, nil, nil, .init(machineID: "studio", pairingID: "pair:Copy of Studio")])
        #expect(AddComputerPeers.list(all, keyFingerprint: nil, settings: settings).allSatisfy { $0.statement == nil })
    }
}
