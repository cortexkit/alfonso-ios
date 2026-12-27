/// The paired computers besides a Fonso's own that can turn a voice message into text.
@MainActor
enum VoiceComputers {
    /// Every paired computer's client. The app sets it once at launch, and it's read anew for each recording.
    static var paired: () -> [FedManagementClient] = { [] }

    /// Those that answer now. A computer that's away isn't dialed for this.
    static func connected(besides own: (any VoiceMediaTransport)?) -> [any VoiceMediaTransport] {
        guard let own = (own as? FedManagementClient)?.computerID else { return [] }
        return paired().filter { client in
            guard client.computerID != own else { return false }
            return switch client.reachabilitySnapshot.state {
            case .ready, .answered: true
            case .unknown, .closed: false
            }
        }
    }
}
