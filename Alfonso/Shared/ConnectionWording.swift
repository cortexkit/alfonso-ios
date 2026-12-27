import Foundation

/// What the app says about the connection to one computer. Nil stands for a computer whose name isn't known.
enum ConnectionWords {
    static let notSignedIn = String(localized: .Shared.linkNotSignedIn)

    static func waiting(_ computer: String?) -> String {
        String(localized: .Shared.linkWaiting(computer: computer))
    }

    static func startingUp(_ computer: String?) -> String {
        String(localized: .Shared.linkStartingUp(computer: computer))
    }

    static func restartingService(_ computer: String?) -> String {
        String(localized: .Shared.linkRestarting(computer: computer))
    }

    static func comingBack(_ computer: String?) -> String {
        String(localized: .Shared.linkComingBack(computer: computer))
    }

    static func notReached(_ computer: String?) -> String {
        String(localized: .Shared.linkNotReached(computer: computer))
    }

    static func notReachedByRelay(_ computer: String?) -> String {
        String(localized: .Shared.linkNotReachedRelay(computer: computer))
    }

    static func anotherKey(_ computer: String?) -> String {
        String(localized: .Shared.linkAnotherKey(computer: computer))
    }

    static func keyRefused(_ computer: String?) -> String {
        String(localized: .Shared.linkKeyRefused(computer: computer))
    }

    static func computerOpens(_ computer: String?) -> String {
        String(localized: .Shared.linkComputerOpens(computer: computer))
    }

    static func appTooOld(_ computer: String?) -> String {
        String(localized: .Shared.linkAppTooOld(computer: computer))
    }

    static func computerTooOld(_ computer: String?) -> String {
        String(localized: .Shared.linkComputerTooOld(computer: computer))
    }

    static func oneTooOld(_ computer: String?) -> String {
        String(localized: .Shared.linkOneTooOld(computer: computer))
    }

    static func closedUnanswered(_ computer: String?) -> String {
        String(localized: .Shared.linkClosedUnanswered(computer: computer))
    }

    static func notOnThisNetwork(_ computer: String?) -> String {
        String(localized: .Shared.linkNotOnNetwork(computer: computer))
    }

    static func localNetworkOff(_ computer: String?) -> String {
        String(localized: .Shared.linkLocalNetwork(computer: computer))
    }

    static func timedOut(_ computer: String?) -> String {
        String(localized: .Shared.linkTimedOut(computer: computer))
    }

    static func relayMissing(_ sentence: String, reason: String) -> String {
        String(localized: .Shared.linkRelayMissing(sentence: sentence, reason: reason))
    }

    static func bothWaysFailed(_ computer: String, direct: String, relay: String) -> String {
        String(localized: .Shared.linkBothWaysFailed(computer: computer, direct: direct, relay: relay))
    }
}

extension HandshakePacingError {
    static let readerMessage = String(localized: .Shared.linkPausing)
}

extension OperatorCallTimedOut {
    static let sentence = String(localized: .Shared.actionTimeRanOut)
}

extension OperatorAction {
    /// What iOS shows while it asks for Face ID, Touch ID or the passcode.
    var authenticationReason: String {
        switch self {
        case .changePermissions: String(localized: .Shared.authorizePermissions)
        case .changeConfiguration: String(localized: .Shared.authorizeConfiguration)
        case .manageComputer: String(localized: .Shared.authorizeComputer)
        case .saveCatalogKey: String(localized: .Shared.authorizeSaveKey)
        }
    }
}

/// The words for a computer that has ended the pairing with this phone. A
/// computer without a name is "The computer".
enum EndedPairingWords {
    /// In place of the connection state, where the line is about a Fonso or a connection.
    static let state = String(localized: .Shared.pairingEndedState)
    /// The same in the computer's own row.
    static let computerState = String(localized: .Shared.pairingEndedComputerState)

    static func title(_ computer: String?) -> String {
        String(localized: .Shared.pairingEnded(computer: computer))
    }

    /// The same about one or several computers.
    static func title(_ computers: [String?]) -> String {
        computers.count == 1 ? title(computers[0]) : String(localized: .Shared.pairingEndedMany(count: computers.count))
    }

    static func wayBack(_ computer: String?) -> String {
        String(localized: .Shared.pairingEndedWayBack(computer: computer))
    }
}
