import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct RoutedPrivatePublicRungTests {
    @Test func falseRoutedAnswersStillTryPublicBeforeMintingRelay() async throws {
        let harness = try RoutedDialHarness()
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.races.contains([WANDirectDialTestsHelpers.publicV4]))
        #expect(harness.recorder.dialledCandidates == [["lan-learned-0", "wan-direct-0"]])
        #expect(harness.events.snapshot.filter { !$0.hasPrefix("probe ") } == ["dial \(RoutedDialHarness.privateA)",
                                           "dial \(WANDirectDialTestsHelpers.publicV4)"])
        #expect(harness.recorder.mints == 0)
        #expect(harness.pacer.remaining(macKey: WANDialHarness.macKey) == 10)
        #expect(await harness.client.connectedVia == .wanDirect)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("public probe \(WANDirectDialTestsHelpers.publicV4): answered in "), "\(report)")
        #expect(report.contains("learned routed-private \(RoutedDialHarness.privateA)"), "\(report)")
        #expect(report.contains("public-address rung \(WANDirectDialTestsHelpers.publicV4)"), "\(report)")
    }
}

struct RoutedPrivateFailureMemoryTests {
    @Test func failedRoutedHandshakesAreSkippedOnTheSamePath() async throws {
        let harness = try RoutedDialHarness()
        _ = try await harness.client.ensureClientForTesting()
        _ = try await harness.client.ensureClientForTesting()
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.dialledCandidates == [
            ["lan-learned-0", "wan-direct-0"],
            ["lan-learned-0", "wan-direct-0"],
            ["wan-direct-0"],
        ])
        #expect(harness.events.snapshot.filter { $0 == "dial \(RoutedDialHarness.privateA)" }.count == 1)
        #expect(harness.events.snapshot.filter { $0 == "dial \(RoutedDialHarness.privateB)" }.count == 1)
        #expect(harness.events.snapshot.filter { $0.hasPrefix("probe ") }.count == 3)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("probe \(RoutedDialHarness.privateA): skipped, its handshake failed on this network"), "\(report)")
        #expect(report.contains("probe \(RoutedDialHarness.privateB): skipped, its handshake failed on this network"), "\(report)")
    }
}

struct RoutedPrivatePathChangeTests {
    @Test func aPathChangeRetriesFailedRoutedHandshakes() async throws {
        let harness = try RoutedDialHarness(learned: [RoutedDialHarness.privateA])
        _ = try await harness.client.ensureClientForTesting()
        harness.path.set("path-B")
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.events.snapshot.filter { $0 == "probe \(RoutedDialHarness.privateA)" }.count == 2)
        #expect(harness.events.snapshot.filter { $0 == "dial \(RoutedDialHarness.privateA)" }.count == 2)
    }
}

struct RoutedPrivateHandshakeAdmissionTests {
    @Test func aProbeAnswerWithoutAHandshakeIsNeverReused() async throws {
        let harness = try RoutedDialHarness(
            learned: [RoutedDialHarness.privateA], localFailureStage: .noiseHandshake)
        _ = try await harness.client.ensureClientForTesting()
        _ = try await harness.client.ensureClientForTesting()
        let skipped = await harness.client.lastDialTrace?.report() ?? ""
        #expect(skipped.contains("its handshake failed on this network"), "\(skipped)")
        #expect(!skipped.contains("reused answer on current network"), "\(skipped)")

        // Once the failure memory expires, only an authenticated connection may
        // spare the next dial a fresh TCP probe.
        harness.clock.advance(seconds: NetworkScopedHandshakeFailures.lifetimeNanos / 1_000_000_000)
        _ = try await harness.client.ensureClientForTesting()
        #expect(harness.events.snapshot.filter { $0 == "probe \(RoutedDialHarness.privateA)" }.count == 2)
        let retried = await harness.client.lastDialTrace?.report() ?? ""
        #expect(!retried.contains("reused answer on current network"), "\(retried)")
    }
}

struct OnSubnetPublicProbeTests {
    @Test func anOnSubnetLANWinnerStillSkipsThePublicProbe() async throws {
        let harness = try RoutedDialHarness(
            learned: ["192.168.1.36:7841"],
            observed: RoutedDialHarness.snapshot("192.168.1.0", prefix: 24),
            localSucceeds: true)
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.races == [["192.168.1.36:7841"]])
        #expect(harness.recorder.dialledCandidates == [["lan-learned-0"]])
        #expect(harness.recorder.mints == 0)
        #expect(harness.events.snapshot == ["dial 192.168.1.36:7841"])
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("public probe: not run, an on-subnet local address is in this dial"), "\(report)")
    }

    @Test func aFailedOnSubnetAttemptDialsOnlyTheRelayNext() async throws {
        let fallback = try RoutedDialHarness(
            learned: ["192.168.1.36:7841"],
            observed: RoutedDialHarness.snapshot("192.168.1.0", prefix: 24))
        _ = try await fallback.client.ensureClientForTesting()
        #expect(fallback.recorder.races == [["192.168.1.36:7841"]])
        #expect(fallback.recorder.dialledCandidates == [
            ["lan-learned-0"], [WANDialHarness.relayCandidateID],
        ])
        #expect(fallback.recorder.mints == 1)
        #expect(fallback.events.snapshot == [
            "dial 192.168.1.36:7841", "attempt failed", "mint relay", "dial relay",
        ])
        #expect(await fallback.client.connectedVia == .relay)
    }
}

struct RoutedPrivateSuccessfulHandshakeTests {
    @Test func anAuthenticatedRoutedAddressCanReuseItsProof() async throws {
        let harness = try RoutedDialHarness(learned: [RoutedDialHarness.privateA], localSucceeds: true)
        _ = try await harness.client.ensureClientForTesting()
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.events.snapshot.filter { $0 == "probe \(RoutedDialHarness.privateA)" }.count == 1)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("probe \(RoutedDialHarness.privateA): reused answer on current network"), "\(report)")
    }
}

struct RoutedPrivateRelayFallbackTests {
    @Test func anUnansweredPublicProbeLeavesRoutedThenRelay() async throws {
        let harness = try RoutedDialHarness(publicAnswers: false)
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.races.contains([WANDirectDialTestsHelpers.publicV4]))
        #expect(harness.recorder.dialledCandidates == [["lan-learned-0"], [WANDialHarness.relayCandidateID]])
        #expect(harness.recorder.mints == 1)
        #expect(harness.recorder.dialledPublicHosts == [[], []])
        #expect(harness.events.snapshot.filter { !$0.hasPrefix("probe ") } == [
            "dial \(RoutedDialHarness.privateA)", "attempt failed", "mint relay", "dial relay",
        ])
        #expect(await harness.client.connectedVia == .relay)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("local attempt failed ("), "\(report)")
        #expect(report.contains("falling back to the relay in this dial"), "\(report)")
    }
}

struct RoutedPrivateLazyRelayTests {
    @Test func aRoutedLocalWinnerWithNoPublicAnswerMintsNoRelay() async throws {
        let harness = try RoutedDialHarness(localSucceeds: true, publicAnswers: false)
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.races.contains([WANDirectDialTestsHelpers.publicV4]))
        #expect(harness.recorder.mints == 0)
        #expect(harness.recorder.dialledCandidates == [["lan-learned-0"]])
        #expect(harness.events.snapshot.filter { !$0.hasPrefix("probe ") } == [
            "dial \(RoutedDialHarness.privateA)",
        ])
        #expect(await harness.client.connectedVia == .lanDirect)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("relay not minted: a local address is in this dial; relay only if it fails"), "\(report)")
    }
}

struct NoLocalRelayOrderTests {
    @Test func withNoDirectCandidateTheRelayIsMintedBeforeTheFirstAttempt() async throws {
        let harness = try RoutedDialHarness(learned: [], publicAnswers: false)
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.mints == 1)
        #expect(harness.recorder.dialledCandidates == [[WANDialHarness.relayCandidateID]])
        #expect(harness.events.snapshot == ["mint relay", "dial relay"])
        #expect(await harness.client.connectedVia == .relay)
    }
}

struct DirectRelayFailureMessageTests {
    @Test func aFailedDirectAndRelayDialReportsBothFailures() async throws {
        let directFailure = FedFailure.noEligibleCandidates([CandidateFailure(
            candidateID: "lan-learned-0", stage: .carrierConnect,
            reason: .timedOut(.carrierConnect))])
        let harness = try RoutedDialHarness(
            publicAnswers: false, relayFails: true, localAttemptFailure: directFailure)

        do {
            _ = try await harness.client.ensureClientForTesting()
            Issue.record("a failing direct and relay dial succeeded")
        } catch {
            let failure = try #require(error as? ManagementCallError)
            #expect(failure.message == "Could not reach home-mac. Direct: Could not reach home-mac. "
                + "On WiFi, check that Local Network access is allowed for Alfonso in iOS Settings. "
                + "Relay: Could not reach home-mac through the relay. It may be asleep or offline.")
        }
        #expect(harness.recorder.mints == 1)
        #expect(harness.recorder.dialledCandidates == [["lan-learned-0"], [WANDialHarness.relayCandidateID]])
    }
}

struct LocalRelayMirrorRefreshTests {
    @Test func aFailedLocalAttemptRefreshesTheMirrorBeforeMintingRelay() async throws {
        let harness = try RoutedDialHarness(publicAnswers: false, recordMirrorReads: true)
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.events.snapshot.filter { !$0.hasPrefix("probe ") } == [
            "read mirror", "dial \(RoutedDialHarness.privateA)", "attempt failed",
            "read mirror", "mint relay", "dial relay",
        ])
        #expect(harness.recorder.dialledCandidates == [["lan-learned-0"], [WANDialHarness.relayCandidateID]])
        #expect(harness.recorder.races == [[RoutedDialHarness.privateA, RoutedDialHarness.privateB],
                                         [WANDirectDialTestsHelpers.publicV4]])
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("refreshing rendezvous before the relay"), "\(report)")
    }
}

struct RoutedPrivateWANFailureTests {
    @Test func failedRoutedAndPublicCandidatesMintRelayOnlyAfterTheDirectAttempt() async throws {
        let harness = try RoutedDialHarness(wanFails: true)
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.dialledCandidates == [
            ["lan-learned-0", "wan-direct-0"], [WANDialHarness.relayCandidateID],
        ])
        #expect(harness.events.snapshot.filter { !$0.hasPrefix("probe ") } == [
            "dial \(RoutedDialHarness.privateA)", "dial \(WANDirectDialTestsHelpers.publicV4)",
            "attempt failed", "mint relay", "dial relay",
        ])
        #expect(harness.recorder.mints == 1)
        #expect(await harness.client.connectedVia == .relay)
    }
}

private final class RoutedDialEvents: Sendable {
    private let events = LockedValue<[String]>([])
    var snapshot: [String] { events.withLock { $0 } }
    func append(_ event: String) { events.withLock { $0.append(event) } }
}

private struct RoutedDialHarness {
    static let privateA = "10.211.55.2:7841"
    static let privateB = "10.37.129.2:7841"
    let recorder: WANDialRecorder
    let events: RoutedDialEvents
    let pacer: HandshakePacer
    let path: PathIdentityBox
    let clock: ManualClock
    let client: FedManagementClient

    static func snapshot(_ host: String, prefix: Int) throws -> FedObservedNetworkSnapshot {
        FedObservedNetworkSnapshot(subnets: [try FedObservedPrivateSubnet(
            ipv4: #require(IPv4Address(host)), prefixLength: prefix)])
    }

    init(
        learned: [String] = [privateA, privateB],
        observed: FedObservedNetworkSnapshot? = nil,
        localSucceeds: Bool = false,
        publicAnswers: Bool = true,
        wanFails: Bool = false,
        relayFails: Bool = false,
        localAttemptFailure: FedFailure? = nil,
        recordMirrorReads: Bool = false,
        localFailureStage: FedCandidateStage = .carrierConnect
    ) throws {
        let observed = try observed ?? Self.snapshot("10.0.251.201", prefix: 32)
        let recorder = WANDialRecorder()
        let events = RoutedDialEvents()
        let clock = ManualClock()
        let pacer = HandshakePacer(now: { clock.now })
        let path = PathIdentityBox()
        let session = try DisconnectDuringDialTestsHelpers.makeSession()
        let relay = try WANDialHarness.relayCandidate()
        let computer = PairedComputer(peerPublicKeyHex: WANDialHarness.macKey, name: "home-mac")
        self.recorder = recorder
        self.events = events
        self.pacer = pacer
        self.path = path
        self.clock = clock
        self.client = try FedManagementClient(
            computer: computer, account: FedSettings(), handshakePacer: pacer,
            dialSeams: FedManagementClient.DialSeams(
                learnedAddresses: { learned }, observedNetwork: { observed },
                firstToAnswer: { addresses in
                    recorder.recordRace(addresses.map(PeerAddressSelection.endpointKey))
                    if addresses.first?.host == WANDirectDialTestsHelpers.publicV4Host && !publicAnswers {
                        return nil
                    }
                    return addresses.first
                },
                connect: { _, _ in session },
                browseLocalNetwork: { _ in [] }, pathIdentity: { path.current },
                mirrorCandidates: {
                    if recordMirrorReads { events.append("read mirror") }
                    return [.publicRow(WANDirectDialTestsHelpers.publicV4), .relayMarker()]
                },
                mintRelayGrant: {
                    recorder.recordMint()
                    events.append("mint relay")
                    return relay
                },
                routedPrivateProbe: { address, _ in
                    events.append("probe \(PeerAddressSelection.endpointKey(address))")
                    return true
                },
                handshakeFailureNowNanos: { clock.now },
                connectWithProgress: { profile, progress in
                    recorder.recordDial(profile)
                    var failures: [CandidateFailure] = []
                    for candidate in profile.candidates {
                        await progress(.dialing(attemptID: "scripted", candidateID: candidate.candidateID,
                                                stage: .carrierConnect))
                        switch candidate {
                        case let .lanDirect(lan):
                            events.append("dial \(lan.host):\(lan.port)")
                            if !localSucceeds {
                                if localFailureStage == .noiseHandshake {
                                    await progress(.authenticating(attemptID: "scripted",
                                        candidateID: lan.candidateID, kind: .noise))
                                }
                                failures.append(CandidateFailure(candidateID: lan.candidateID,
                                    stage: localFailureStage, reason: .timedOut(localFailureStage)))
                                continue
                            }
                        case let .publicDirect(wan):
                            events.append("dial \(wan.host):\(wan.port)")
                            if wanFails {
                                failures.append(CandidateFailure(candidateID: wan.candidateID,
                                    stage: .carrierConnect, reason: .transport(.connectionRefused)))
                                continue
                            }
                        case .relay:
                            events.append("dial relay")
                            if relayFails {
                                events.append("attempt failed")
                                throw FedFailure.relayAuthenticationFailed(code: "unavailable")
                            }
                        }
                        await progress(.ready(sessionID: "scripted"))
                        return session
                    }
                    events.append("attempt failed")
                    throw localAttemptFailure ?? FedFailure.allCandidatesFailed(failures)
                }))
    }
}
