import Foundation
import SignedKit

/// What a signature of lasting records needs: the key that asks the person. The key that asks nobody never signs here.
@MainActor
struct PermissionSigningKeys {
    let registry: ConfigConsentKeyRegistry
    var hasPasscode: () -> Bool = DeviceOwnerCheck.passcodeIsSet
    /// This phone's own names for all Fonsos that it knows, by their ids. Any other one gets its id on the sheet.
    var ownFonsos: () -> [String: String] = { AgentCreatureDirectory.shared.namesByAgentID }

    /// The same names for the reader. Every other name gets its id.
    var knownFonsos: SignedCard.Place.Fonsos {
        .known(ownFonsos().map { .init(agentID: $0, name: $1) }.sorted { $0.agentID < $1.agentID })
    }

    /// False on a simulator, which has no such key and never asks for rows that need one.
    var canSign: Bool { registry.isEnabled }
}
