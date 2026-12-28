import SubcFed
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct DiagnosticsRoutingFixture {
    final class Actions: Sendable {
        private let storage = LockedValue<[String]>([])

        var recorded: [String] { storage.withLock { $0 } }
        func record(_ action: String) { storage.withLock { $0.append(action) } }
    }

    let explicitActions = Actions()
    let factory: DiagnosticsPageFactory

    init(paired: Bool, login: LoginModel? = nil, signInLifetime: DiagnosticsRepairSignInLifetime? = nil) throws {
        let actions = explicitActions
        let model = ComputersModel()
        let identity = ObjectIdentifier(model)
        let sources: [DiagnosticsComputerSource]
        if paired {
            model.update([
                .init(key: "studio", name: "Studio", state: .answering, agentCount: 1),
                .init(key: "laptop", name: "Laptop", state: .notAnswering(lastAnswered: nil), agentCount: 0),
            ])
            sources = model.computers.map { computer in
                let ready = computer.state == .answering
                return .init(key: computer.key, name: computer.name, identity: identity, read: {
                    DiagnosticsComputerReading(snapshot: .init(isReady: ready, connectedVia: ready ? .lanDirect : nil),
                        readySession: ready ? .init(serial: 1, transport: identity, readyID: "fixture") : nil,
                        timings: .init(trace: nil, slowCalls: [], setup: nil, read: nil, change: nil))
                }, changes: {
                    AsyncStream { continuation in
                        continuation.yield(())
                        continuation.finish()
                    }
                }, check: {
                    actions.record("computer check")
                    return .answered
                })
            }
        } else {
            sources = []
        }
        let generation = UUID()
        let computers = DiagnosticsComputerStore(computers: model, sources: { .init(account: generation, computers: sources) })
        let defaults = try #require(UserDefaults(suiteName: "diagnostics-routing-\(UUID())"))
        let client = AccountClient(deletionGate: AccountDeletionGate(defaults: defaults),
            installedDeviceBearer: { nil }, pinnedAccountID: { "" })
        let checks = DiagnosticsCheckStore(client: client, renewalState: { nil }, internetRead: { _ in
            actions.record("internet check")
            return .init(https: .notChecked, webSocket: .notChecked)
        }, membershipRead: { _ in
            actions.record("membership check")
            return .unconfirmed
        })
        let local = DiagnosticsLocalFacts(approval: { .ready }, messages: {
            DiagnosticsLocalFacts.messageSnapshot(send: nil, interval: nil, refusals: [])
        }, avatarFailures: { [] }, notifications: {
            DiagnosticsLocalFacts.notificationSnapshot(permission: .notAsked, registration: nil,
                currentlyListed: [Date(timeIntervalSince1970: 1_800_000_000)], unreadable: [], wakes: [])
        })
        factory = DiagnosticsPageFactory(computers: computers, checks: checks, localFacts: local,
            permissions: .init(read: { [.notifications: .notAsked] },
                request: { _ in actions.record("permission request") },
                openSettings: { actions.record("open iOS Settings") }),
            connectionReport: .init(build: { .empty }, prepareShare: { _ in
                actions.record("prepare report share")
                return nil
            }), repairs: .init(login: login, allowDifferentAccount: { actions.record("allow different account"); return true },
                retryNotifications: { actions.record("retry notifications"); return true }, signInLifetime: signInLifetime),
            readNotificationPermission: { .notAsked })
    }
}
