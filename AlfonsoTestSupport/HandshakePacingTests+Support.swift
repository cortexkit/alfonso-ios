import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso

/// A clock the test moves by hand.
final class ManualClock: Sendable {
    private let value: LockedValue<UInt64>

    init(_ start: UInt64 = 5_000_000_000_000) {
        value = LockedValue(start)
    }

    var now: UInt64 { value.withLock { $0 } }

    func advance(seconds: UInt64) {
        value.withLock { $0 += seconds * 1_000_000_000 }
    }
}

/// Counts what the ladder asked of the network.
final class DialRecorder: Sendable {
    private let state = LockedValue<(connects: Int, raced: [Int], remaining: [Int])>((0, [], []))

    var connects: Int { state.withLock { $0.connects } }
    var races: Int { state.withLock { $0.raced.count } }
    var racedAddressCounts: [Int] { state.withLock { $0.raced } }
    var remainingDuringRace: [Int] { state.withLock { $0.remaining } }

    func recordRace(addresses: Int, remaining: Int) {
        state.withLock {
            $0.raced.append(addresses)
            $0.remaining.append(remaining)
        }
    }

    func recordConnect() {
        state.withLock { $0.connects += 1 }
    }
}

/// A client whose ladder runs for real against scripted network parts.
struct DialHarness {
    let pacer: HandshakePacer
    let recorder: DialRecorder
    let candidateRecorder: WANDialRecorder
    let client: FedManagementClient

    init(connectFails: Bool = false) throws {
        let clock = ManualClock()
        let pacer = HandshakePacer(now: { clock.now })
        let recorder = DialRecorder()
        let candidateRecorder = WANDialRecorder()
        let macKey = HandshakePacingDialTestsHelpers.macKey

        let learned = ["192.168.50.23:7841", "192.168.50.24:7841", "192.168.50.25:7841"]
        let subnet = try FedObservedPrivateSubnet(
            ipv4: try #require(IPv4Address("192.168.50.0")), prefixLength: 24)
        let observed = FedObservedNetworkSnapshot(subnets: [subnet])

        let computer = PairedComputer(peerPublicKeyHex: macKey, name: "home-mac")
        let session = try DisconnectDuringDialTestsHelpers.makeSession()
        let relay = try WANDialHarness.relayCandidate()

        self.pacer = pacer
        self.recorder = recorder
        self.candidateRecorder = candidateRecorder
        self.client = try FedManagementClient(
            computer: computer, account: FedSettings(),
            handshakePacer: pacer,
            dialSeams: FedManagementClient.DialSeams(
                learnedAddresses: { learned },
                observedNetwork: { observed },
                firstToAnswer: { addresses in
                    recorder.recordRace(
                        addresses: addresses.count, remaining: pacer.remaining(macKey: macKey))
                    return addresses.first
                },
                connect: { profile, _ in
                    recorder.recordConnect()
                    candidateRecorder.recordDial(profile)
                    if connectFails, profile.candidates.first?.candidateID == "lan-learned-0" {
                        throw FedFailure.allCandidatesFailed([CandidateFailure(
                            candidateID: "lan-learned-0", stage: .carrierConnect,
                            reason: .timedOut(.carrierConnect))])
                    }
                    return session
                },
                mirrorCandidates: { [.relayMarker()] },
                mintRelayGrant: { relay }))
    }
}
