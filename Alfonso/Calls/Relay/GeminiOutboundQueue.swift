import Foundation

/// The one ordered queue of events the phone sends to the vendor during a
/// Gemini call: function results and spoken inputs share it, so nothing later
/// overtakes an earlier item.
///
/// It sends only after the computer confirmed the call and only on the
/// channel the call owner attached. A rejected send on an open channel keeps
/// the item at the head; the queue offers it again only when that channel
/// signals it is writable or a replacement channel is attached. There is no
/// timer loop or polling. An item that has been enqueued is never offered
/// again.
///
/// The stall window starts at the head item's first rejected send on an open
/// channel and runs while that channel stays attached. Five seconds without a
/// successful send is a stalled channel: the queue stops using it and raises
/// `onStall` so the owner can recover on a fresh peer. The same item stalling
/// again ends the call locally incomplete. Time without a channel never
/// counts, and every channel starts a fresh window.
@MainActor
final class GeminiOutboundQueue {
    nonisolated static let stallWindow: Duration = .seconds(5)

    /// What became of one item.
    enum Disposition: Sendable, Equatable {
        case enqueued
        /// Dropped unsent by shutdown, cancellation or a closed queue.
        case discarded
    }

    /// The current channel stalled: treat it as vendor loss. Raised at most
    /// once for each item, its first stall.
    var onStall: (() -> Void)?
    /// The head item stalled a second time, on a replacement channel. The
    /// queue has closed itself; the call ends locally incomplete.
    var onLocallyIncomplete: (() -> Void)?

    let interactionID: String
    private(set) var isClosed = false

    private struct Item {
        let id: UInt64
        let bytes: Data
        let reservation: CallPayloadReservation
        let settle: (Disposition) -> Void
        var stalls = 0
    }

    private let budget: CallPayloadBudget
    private let clock: any CallReportClock
    private var items: [Item] = []
    private var nextItemID: UInt64 = 1
    private var channel: (any GeminiOutboundChannel)?
    private var confirmed = false
    private var stallTimer: CallReportTimer?
    private var pumping = false
    /// The current channel rejected the head item; only its writable signal
    /// or a new channel offers it again, never a later enqueue.
    private var awaitingWritable = false

    init(interactionID: String, budget: CallPayloadBudget, clock: any CallReportClock) {
        self.interactionID = interactionID
        self.budget = budget
        self.clock = clock
    }

    /// Items waiting to be enqueued, in order.
    var pendingCount: Int { items.count }

    /// The computer confirmed the call. Nothing is sent to the vendor before.
    func confirmAttachment() {
        guard !confirmed else { return }
        confirmed = true
        pump()
    }

    /// Uses `channel` from now on. It must carry this call's interaction;
    /// otherwise it is refused and nothing is sent on it.
    @discardableResult
    func attach(_ channel: any GeminiOutboundChannel) -> Bool {
        guard !isClosed, channel.interactionID.utf8.elementsEqual(interactionID.utf8) else { return false }
        detach()
        self.channel = channel
        let id = channel.outboundChannelID
        channel.setWritableHandler { [weak self] in self?.writable(from: id) }
        pump()
        return true
    }

    /// The channel is gone or being replaced. Items stay queued in order for
    /// the next channel; the stall window stops.
    func detach() {
        stopStallWindow()
        awaitingWritable = false
        channel?.setWritableHandler(nil)
        channel = nil
    }

    /// Queues encoded event bytes. `reservation` covers them in the call's
    /// budget and is released once they are enqueued or discarded. `settle`
    /// runs exactly once with what became of them.
    func enqueue(_ bytes: Data, reservation: CallPayloadReservation,
                 settle: @escaping (Disposition) -> Void = { _ in }) {
        guard !isClosed else {
            budget.release(reservation)
            settle(.discarded)
            return
        }
        items.append(Item(id: nextItemID, bytes: bytes, reservation: reservation, settle: settle))
        nextItemID += 1
        guard !awaitingWritable else { return }
        pump()
    }

    /// End or cancellation: discards every unsent item, for good.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        detach()
        let dropped = items
        items = []
        for item in dropped {
            budget.release(item.reservation)
            item.settle(.discarded)
        }
    }

    private func writable(from id: GeminiOutboundChannelID) {
        guard channel?.outboundChannelID == id else { return }
        awaitingWritable = false
        pump()
    }

    private func pump() {
        // A settle callback may queue more; the running loop picks it up.
        guard !pumping else { return }
        pumping = true
        defer { pumping = false }
        while confirmed, !isClosed, let channel, let head = items.first {
            switch channel.send(head.bytes) {
            case .enqueued:
                items.removeFirst()
                stopStallWindow()
                budget.release(head.reservation)
                head.settle(.enqueued)
            case .rejected:
                awaitingWritable = true
                // Only a rejection on an open channel starts the window; it
                // is not restarted by a further rejection.
                if stallTimer == nil, channel.isOpen {
                    let channelID = channel.outboundChannelID
                    let itemID = head.id
                    stallTimer = clock.schedule(at: clock.now + Self.stallWindow) { [weak self] in
                        self?.stalled(channel: channelID, item: itemID)
                    }
                }
                return
            }
        }
    }

    private func stalled(channel channelID: GeminiOutboundChannelID, item itemID: UInt64) {
        stallTimer = nil
        guard !isClosed, let channel, channel.outboundChannelID == channelID, channel.isOpen,
              items.first?.id == itemID else { return }
        items[0].stalls += 1
        if items[0].stalls > 1 {
            close()
            onLocallyIncomplete?()
        } else {
            detach()
            onStall?()
        }
    }

    private func stopStallWindow() {
        stallTimer?.cancel()
        stallTimer = nil
    }
}
