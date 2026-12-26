extension DiagnosticsComputerFacts.LiveConnection {
    var title: String {
        switch self {
        case .path(.lanDirect, _): "Local network"
        case .path(.wanDirect, _): "Direct internet"
        case .path(.relay, _): "Relay"
        case let .status(status): status.title
        }
    }
}

extension DiagnosticsConnectionAttempt {
    var title: String {
        switch kind {
        case .connection: "Last check"
        case .directConnection: isCurrentDirectConnection ? "Direct connection check" : "Past direct check"
        }
    }

    var result: String { outcome.status?.title ?? "Answered" }
}

extension DiagnosticsDialTiming.Phase.Kind {
    var title: String {
        switch self {
        case .learnedAddressRace: "Known local routes"
        case .localDiscovery: "Local discovery"
        case .discoveredAddressRace: "Discovered local routes"
        case .publicAddressProbe: "Direct internet"
        case .dialAndHandshake: "Connect securely"
        case .deviceKeys: "Device identity"
        case .rendezvous: "Connection service"
        case .candidateMirror: "Find direct routes"
        case .relayGrant: "Relay access"
        case .other: "Other connection step"
        }
    }
}

extension DiagnosticsApprovalReadiness {
    var title: String {
        switch self {
        case let .status(status): status.title
        case .setupNeeded: "Not set up yet"
        case .ready: "Ready"
        case .successorRequired: "Another device needs to approve"
        }
    }
}

extension AccountClient.DeviceMembership {
    var diagnosticsTitle: String {
        switch self {
        case .confirmed: "This phone is on your account"
        case .signInRequired: "Sign in again"
        case .expired: "Sign-in renewal needed"
        case .inactive: "This account is inactive"
        case .unconfirmed: DiagnosticsStatus.couldntCheck.title
        }
    }
}
