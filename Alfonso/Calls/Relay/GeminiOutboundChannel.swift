import Foundation

/// Identifies one vendor events channel. A replacement peer brings a new
/// channel with a new identity, so a callback from a retired channel can be
/// recognised and ignored.
struct GeminiOutboundChannelID: Sendable, Hashable {
    let value: UInt64
}

/// What happened to one outbound event handed to the channel.
enum GeminiOutboundSend: Sendable, Equatable {
    /// The channel took the bytes. They are never offered again.
    case enqueued
    /// The channel did not take the bytes, for example because its send
    /// buffer is full. On a channel that stays open this is not vendor loss.
    case rejected
}

/// The vendor's remotely opened events channel, as the call's outbound relay
/// sees it. The Google connection conforms to this; the relay never opens,
/// closes or replaces a channel itself.
@MainActor
protocol GeminiOutboundChannel: AnyObject {
    var outboundChannelID: GeminiOutboundChannelID { get }
    /// The interaction this channel carries. A replacement channel must carry
    /// the same interaction as the one it replaces.
    var interactionID: String { get }
    /// Whether the channel is open for sending right now.
    var isOpen: Bool { get }
    /// Offers one encoded event (compact JSON bytes) to the channel.
    func send(_ event: Data) -> GeminiOutboundSend
    /// Installs the handler for the writable signal: the channel calls it on
    /// the main actor when its buffered amount decreases or its state
    /// changes, so a rejected event can be offered again. Nil removes it.
    func setWritableHandler(_ handler: (@MainActor () -> Void)?)
}
