import Foundation

extension DiagnosticsComputerFacts.LiveConnection {
    var title: String {
        switch self {
        case .path(.lanDirect, _): String(localized: .Diagnostics.viaLocalNetwork)
        case .path(.wanDirect, _): String(localized: .Diagnostics.viaDirectInternet)
        case .path(.relay, _): String(localized: .Diagnostics.viaRelay)
        case let .status(status): status.title
        }
    }
}

extension DiagnosticsConnectionAttempt {
    var title: String {
        switch kind {
        case .connection: String(localized: .Diagnostics.lastCheck)
        case .directConnection: isCurrentDirectConnection ? String(localized: .Diagnostics.directCheck) : String(localized: .Diagnostics.directCheckPast)
        }
    }

    var result: String { outcome.status?.title ?? String(localized: .Diagnostics.computerAnswered) }
}

extension DiagnosticsDialTiming.Phase.Kind {
    var title: String {
        switch self {
        case .learnedAddressRace: String(localized: .Diagnostics.stepKnownRoutes)
        case .localDiscovery: String(localized: .Diagnostics.stepDiscovery)
        case .discoveredAddressRace: String(localized: .Diagnostics.stepDiscoveredRoutes)
        case .publicAddressProbe: String(localized: .Diagnostics.stepDirectInternet)
        case .dialAndHandshake: String(localized: .Diagnostics.stepConnectSecurely)
        case .deviceKeys: String(localized: .Diagnostics.stepDeviceIdentity)
        case .rendezvous: String(localized: .Diagnostics.stepService)
        case .candidateMirror: String(localized: .Diagnostics.stepFindRoutes)
        case .relayGrant: String(localized: .Diagnostics.stepRelayAccess)
        case .other: String(localized: .Diagnostics.stepOther)
        }
    }
}

extension DiagnosticsApprovalReadiness {
    var title: String {
        switch self {
        case let .status(status): status.title
        case .setupNeeded: String(localized: .Diagnostics.approvalsNotSetUp)
        case .ready: String(localized: .Diagnostics.approvalsReady)
        case .successorRequired: String(localized: .Diagnostics.approvalsNeedDevice)
        }
    }
}

extension AccountClient.DeviceMembership {
    var diagnosticsTitle: String {
        switch self {
        case .confirmed: String(localized: .Diagnostics.onAccount)
        case .signInRequired: String(localized: .Diagnostics.signInNeeded)
        case .expired: String(localized: .Diagnostics.signInRenewalNeeded)
        case .inactive: String(localized: .Diagnostics.accountInactive)
        case .unconfirmed: DiagnosticsStatus.couldntCheck.title
        }
    }
}
