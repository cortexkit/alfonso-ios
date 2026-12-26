import Foundation
import Observation

/// One shell's output on its screen, kept live while the screen shows.
///
/// `follow()` subscribes to `shells.output` with colour escapes removed,
/// first for AFT's default backfill and after that from the bytes already
/// held, so a resubscribe never repeats output. A computer that doesn't
/// serve the output as a subscription yet may still answer it as a plain
/// read: its answer is shown, and read again every two seconds from the
/// bytes held, until the shell ends. When neither answers before anything
/// was shown, the screen says live output isn't available yet.
///
/// Output is gathered as it arrives and drawn at most four times a second
/// (`ShellRedrawPacer`): `shown` changes only on a draw.
@MainActor
@Observable
final class ShellOutputModel {
    static let retryInterval: Duration = .seconds(2)

    let taskID: String
    /// The output as last drawn.
    private(set) var shown = ShellOutputBuffer()
    /// Neither a subscription nor a read of the output answered, and nothing
    /// is shown.
    private(set) var liveUnavailable = false
    /// A current subscription has sent output events and has not ended.
    private(set) var isConnected = false
    /// How many times `shown` has changed, for tests of the pacing.
    @ObservationIgnored private(set) var drawCount = 0

    @ObservationIgnored private var incoming = ShellOutputBuffer()
    /// Counts changes to `incoming`; `shown` is current when it was drawn at
    /// the latest count.
    @ObservationIgnored private var incomingVersion = 0
    @ObservationIgnored private var shownVersion = 0
    @ObservationIgnored private var pacer = ShellRedrawPacer()
    @ObservationIgnored private var scheduledDraw: Task<Void, Never>?
    @ObservationIgnored private let client: any ManagementClient
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void

    init(taskID: String, client: any ManagementClient,
         now: @escaping @MainActor () -> Date = { Date() },
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.taskID = taskID
        self.client = client
        self.now = now
        self.sleep = sleep
    }

    /// Follows the output until the shell ends or the calling task is
    /// cancelled.
    func follow() async {
        defer {
            scheduledDraw?.cancel()
            scheduledDraw = nil
        }
        var firstRead = true
        while !Task.isCancelled, incoming.ended == nil {
            if await subscribe() { continue }
            if Task.isCancelled { return }
            await ManagementReadPriority.withBackground(if: !firstRead || incoming.hasStarted) { await readOnce() }
            firstRead = false
            if incoming.ended != nil || Task.isCancelled { break }
            await sleep(Self.retryInterval)
        }
        drawNow()
    }

    /// Receives one subscription to its end. False when the computer refused
    /// it, so the caller reads instead.
    private func subscribe() async -> Bool {
        let watch: any ManagementWatch
        do {
            watch = try await client.watch(
                method: FedOperation.shellsOutput.rawValue,
                params: ShellsRequest.output(taskID: taskID, from: incoming.resumePoint))
        } catch {
            return false
        }
        var received = false
        for await event in watch.events {
            guard case let .notice(body) = event else { break }
            guard let entry = try? ShellsWire.decoder().decode(ShellOutputEntry.self, from: body) else {
                await watch.cancel()
                break
            }
            received = true
            receive([entry])
            switch entry {
            case .start, .chunk, .screen:
                if !isConnected { isConnected = true }
            case .end:
                if isConnected { isConnected = false }
            case .unknown: break
            }
        }
        if isConnected { isConnected = false }
        // A subscription that ended before sending anything is treated as a
        // refusal, so a computer that keeps ending it at once is read instead
        // of resubscribed in a loop.
        if !received { return false }
        if incoming.ended == nil, !Task.isCancelled { await sleep(.seconds(1)) }
        return true
    }

    /// One plain read of the output from the bytes held.
    private func readOnce() async {
        do {
            let data = try await client.call(
                method: FedOperation.shellsOutput.rawValue,
                params: ShellsRequest.output(taskID: taskID, from: incoming.resumePoint))
            receive(try ShellOutputEntry.entries(fromReply: data))
            if liveUnavailable { liveUnavailable = false }
        } catch {
            if !incoming.hasStarted, !liveUnavailable { liveUnavailable = true }
        }
    }

    /// Takes entries in, and draws them now or at the next quarter second.
    func receive(_ entries: [ShellOutputEntry]) {
        guard !entries.isEmpty else { return }
        for entry in entries { incoming.apply(entry) }
        incomingVersion += 1
        switch pacer.outputArrived(at: now()) {
        case .drawNow:
            drawNow()
        case let .drawAt(date):
            let delay = max(0, date.timeIntervalSince(now()))
            let sleep = self.sleep
            scheduledDraw = Task { [weak self] in
                await sleep(.milliseconds(Int(delay * 1000)))
                guard !Task.isCancelled else { return }
                self?.drawNow()
            }
        case .alreadyScheduled:
            break
        }
    }

    /// Draws what has arrived.
    func drawNow() {
        pacer.drew(at: now())
        scheduledDraw = nil
        guard shownVersion != incomingVersion else { return }
        shownVersion = incomingVersion
        shown = incoming
        drawCount += 1
    }
}
