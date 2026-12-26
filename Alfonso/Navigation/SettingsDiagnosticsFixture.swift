#if DEBUG
import Synchronization
import UIKit

/// Synthetic data shared by the Settings launch fixture and hosted layout tests.
@MainActor
final class SettingsDiagnosticsFixture {
    enum Scenario: String, Sendable { case empty, sample, busy, failure }
    enum Action: Equatable, Sendable {
        case computer, internet, membership, membershipCancelled, permission, openSettings, share, accountChange
    }

    final class Calls: Sendable {
        private let storage = Mutex<[Action]>([])
        var actions: [Action] { storage.withLock { $0 } }
        func record(_ action: Action) { storage.withLock { $0.append(action) } }
    }

    private final class Path: Sendable {
        private let storage = Mutex(false)
        var isRelay: Bool { storage.withLock { $0 } }
        func useRelay() { storage.withLock { $0 = true } }
    }

    static let time = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated static let rawToken = "synthetic-private-bearer-do-not-display"
    nonisolated static let rawAccount = "synthetic-private-account@example.invalid"
    static let studio = "fixture-studio"
    static let laptop = "fixture-laptop"
    static let reportBytes = Data("""
        {"omittedCount":1}
        {"event":"dial","fields":{"computer":"Computer 1","elapsedMs":24},"process":"app","wallTimeMS":1800000000000}

        """.utf8)

    let calls = Calls()
    let factory: DiagnosticsPageFactory
    let history: [DiagnosticsNotificationHistory]
    private let path = Path()
    let defaults: UserDefaults
    private let domain: String
    let exportDirectory: URL

    init(_ scenario: Scenario, login: LoginModel? = nil) {
        let time = Self.time
        let calls = self.calls
        let path = self.path
        let domain = "settings-diagnostics-fixture-\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        self.domain = domain
        self.defaults = defaults
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(domain, isDirectory: true)
        exportDirectory = directory
        let populated = scenario != .empty
        let permission: AppPermissionStatus = scenario == .failure ? .notAllowed : populated ? .allowed : .notAsked
        let delivery = populated ? [time] : []
        let unreadable: [DiagnosticsNotificationFacts.Unreadable] = populated
            ? [.init(time: time.addingTimeInterval(-120), reason: PushFailureHistory.Entry(stage: PushExtensionStage.replay).reason)] : []
        let withdrawn: [DiagnosticsNotificationFacts.Withdrawal] = populated ? [.init(time: time, count: 2)] : []
        history = [.delivered(delivery), .unreadable(unreadable), .withdrawn(withdrawn)]

        let client = AccountClient(deletionGate: AccountDeletionGate(defaults: defaults),
            installedDeviceBearer: { populated ? Self.rawToken : nil }, pinnedAccountID: { Self.rawAccount })
        let checks = DiagnosticsCheckStore(client: client, now: { time }, renewalState: { nil }, internetRead: { _ in
            calls.record(.internet)
            return .init(https: scenario == .failure ? .failed : .succeeded, webSocket: .notChecked)
        }, membershipRead: { _ in
            calls.record(.membership)
            if scenario == .busy {
                // Keep the fake request suspended until the page cancels it.
                let (events, continuation) = AsyncStream<Void>.makeStream()
                defer { continuation.finish() }
                for await _ in events {}
                if Task.isCancelled { calls.record(.membershipCancelled) }
                return .unconfirmed
            }
            return scenario == .failure ? .inactive : populated ? .confirmed : .unconfirmed
        })
        let local = DiagnosticsLocalFacts(approval: { populated ? .ready : .status(.notChecked) }, messages: {
            populated ? .init(timeToAppearMilliseconds: .recorded(18), sendHistoryBytes: .recorded(136_000),
                refreshInterval: .recorded(.seconds(5)), attachmentRefusals: [.init(kind: .photo, reason: .tooLarge, count: 2)])
                : DiagnosticsLocalFacts.messageSnapshot(send: nil, interval: nil, refusals: [])
        }, avatarFailures: { populated ? [time] : [] }, notifications: {
            .init(permission: permission, registration: scenario == .failure ? .status(.couldntCheck)
                : populated ? .registered : .status(.notChecked), currentlyListed: delivery,
                unreadable: .entries(unreadable), withdrawn: withdrawn)
        })
        let report: ConnectionReport = switch scenario {
        case .empty: .empty
        case .failure: .failed
        case .sample, .busy: .report(bytes: Self.reportBytes, omittedCount: 1)
        }
        factory = DiagnosticsPageFactory(computers: Self.makeComputers(populated: populated, time: time, calls: calls,
                viaRelay: { path.isRelay }),
            checks: checks, localFacts: local, permissions: .init(read: { [.notifications: permission] },
                request: { _ in calls.record(.permission) }, openSettings: { calls.record(.openSettings) }),
            sceneNotifications: NotificationCenter(), connectionReport: .init(build: { report }, prepareShare: {
                calls.record(.share)
                return try await $0.prepareShare(in: directory)
            }), repairs: .init(login: login, allowDifferentAccount: {
                calls.record(.accountChange)
                return scenario != .failure
            }),
            readNotificationPermission: { permission })
    }

    func useRelay() { path.useRelay() }

    private static func makeComputers(populated: Bool, time: Date, calls: Calls,
                                      viaRelay: @escaping @Sendable () -> Bool) -> DiagnosticsComputerStore {
        let model = ComputersModel()
        let identity = ObjectIdentifier(model)
        var sources: [DiagnosticsComputerSource] = []
        if populated {
            model.update([
                .init(key: studio, name: "Studio", state: .answering, agentCount: 2),
                .init(key: laptop, name: "Laptop", state: .notAnswering(lastAnswered: time), agentCount: 0),
            ])
            sources = model.computers.map { computer in
                let ready = computer.state == .answering
                return .init(key: computer.key, name: computer.name, identity: identity, read: {
                    DiagnosticsComputerReading(snapshot: .init(isReady: ready,
                        connectedVia: ready ? (viaRelay() ? .relay : .lanDirect) : nil),
                        readySession: ready ? .init(serial: 1, transport: identity, readyID: "visual-fixture") : nil,
                        timings: .init(trace: nil, slowCalls: [], setup: nil, read: nil, change: nil))
                }, changes: { AsyncStream { $0.yield(()); $0.finish() } }, check: {
                    calls.record(.computer)
                    return ready ? .answered : .status(.couldntCheck)
                })
            }
        }
        let generation = UUID()
        return DiagnosticsComputerStore(computers: model, sources: { .init(account: generation, computers: sources) }, now: { time })
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: domain)
    }
}
#endif
