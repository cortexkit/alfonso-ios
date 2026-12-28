import Foundation

/// What the app says about the connection to one computer. Nil stands for a computer whose name isn't known.
package enum ConnectionWords {
    package static let notSignedIn = String(localized: .Shared.linkNotSignedIn)

    package static func waiting(_ computer: String?) -> String {
        String(localized: .Shared.linkWaiting(computer: computer))
    }

    package static func startingUp(_ computer: String?) -> String {
        String(localized: .Shared.linkStartingUp(computer: computer))
    }

    package static func restartingService(_ computer: String?) -> String {
        String(localized: .Shared.linkRestarting(computer: computer))
    }

    package static func comingBack(_ computer: String?) -> String {
        String(localized: .Shared.linkComingBack(computer: computer))
    }

    package static func notReached(_ computer: String?) -> String {
        String(localized: .Shared.linkNotReached(computer: computer))
    }

    package static func notReachedByRelay(_ computer: String?) -> String {
        String(localized: .Shared.linkNotReachedRelay(computer: computer))
    }

    package static func anotherKey(_ computer: String?) -> String {
        String(localized: .Shared.linkAnotherKey(computer: computer))
    }

    package static func keyRefused(_ computer: String?) -> String {
        String(localized: .Shared.linkKeyRefused(computer: computer))
    }

    package static func computerOpens(_ computer: String?) -> String {
        String(localized: .Shared.linkComputerOpens(computer: computer))
    }

    package static func appTooOld(_ computer: String?) -> String {
        String(localized: .Shared.linkAppTooOld(computer: computer))
    }

    package static func computerTooOld(_ computer: String?) -> String {
        String(localized: .Shared.linkComputerTooOld(computer: computer))
    }

    package static func oneTooOld(_ computer: String?) -> String {
        String(localized: .Shared.linkOneTooOld(computer: computer))
    }

    package static func closedUnanswered(_ computer: String?) -> String {
        String(localized: .Shared.linkClosedUnanswered(computer: computer))
    }

    package static func notOnThisNetwork(_ computer: String?) -> String {
        String(localized: .Shared.linkNotOnNetwork(computer: computer))
    }

    package static func localNetworkOff(_ computer: String?) -> String {
        String(localized: .Shared.linkLocalNetwork(computer: computer))
    }

    package static func timedOut(_ computer: String?) -> String {
        String(localized: .Shared.linkTimedOut(computer: computer))
    }

    package static func relayMissing(_ sentence: String, reason: String) -> String {
        String(localized: .Shared.linkRelayMissing(sentence: sentence, reason: reason))
    }

    package static func bothWaysFailed(_ computer: String, direct: String, relay: String) -> String {
        String(localized: .Shared.linkBothWaysFailed(computer: computer, direct: direct, relay: relay))
    }
}

extension HandshakePacingError {
    package static let readerMessage = String(localized: .Shared.linkPausing)
}

extension OperatorCallTimedOut {
    package static let sentence = String(localized: .Shared.actionTimeRanOut)
}

extension OperatorAction {
    /// What iOS shows while it asks for Face ID, Touch ID or the passcode.
    package var authenticationReason: String {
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
package enum EndedPairingWords {
    /// In place of the connection state, where the line is about a Fonso or a connection.
    package static let state = String(localized: .Shared.pairingEndedState)
    /// The same in the computer's own row.
    package static let computerState = String(localized: .Shared.pairingEndedComputerState)

    package static func title(_ computer: String?) -> String {
        String(localized: .Shared.pairingEnded(computer: computer))
    }

    /// The same about one or several computers.
    package static func title(_ computers: [String?]) -> String {
        computers.count == 1 ? title(computers[0]) : String(localized: .Shared.pairingEndedMany(count: computers.count))
    }

    package static func wayBack(_ computer: String?) -> String {
        String(localized: .Shared.pairingEndedWayBack(computer: computer))
    }
}
