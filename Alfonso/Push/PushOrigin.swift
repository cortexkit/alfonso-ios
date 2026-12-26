import Foundation

/// Which paired computer's sender key verified a tapped notification.
enum PushOrigin {
    /// The index in saved order of the computer whose pinned key the extension
    /// published as `PushPayloadKeys.verifiedComputer`. Missing, removed or
    /// ambiguous keys name no origin; a machine ID cannot establish one.
    static func computer(
        verifiedComputerID: String?, computerIDs: [String]
    ) -> Int? {
        guard let verified = verifiedComputerID?.lowercased(), !verified.isEmpty else { return nil }
        let matches = computerIDs.indices.filter { computerIDs[$0].lowercased() == verified }
        return matches.count == 1 ? matches[0] : nil
    }
}
