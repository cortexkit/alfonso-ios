import Foundation
import SubcFed

/// The connection a voice call's lease and routing requests travel on, as one
/// seam so the session can be tested with a stand-in. It needs nothing beyond
/// what voice messages' transport carries: a call's own requests and its watch
/// go through the Gemini or GPT-Live capability.
protocol RealtimeTransport: VoiceMediaTransport {}

extension FedManagementClient: RealtimeTransport {}

extension ManagementClient {
    /// The connection a voice call travels on, found through a chat's
    /// wrappers as `voiceTransport` finds it. Nil for fixtures and stand-ins,
    /// and while the chat's route is still unknown.
    var realtimeTransport: (any RealtimeTransport)? {
        if let direct = self as? any RealtimeTransport { return direct }
        if let routed = self as? ModuleRoutedClient { return routed.base.realtimeTransport }
        if let gated = self as? SessionRouteClient { return gated.base?.realtimeTransport }
        return nil
    }
}
