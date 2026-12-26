import Foundation

/// A visible reader owns both the watch and its polling fallback. Hints owe a
/// read even when they arrive while an earlier read is in flight.
@MainActor final class SummarizerReads {
    private let client: any ManagementClient
    private let pollInterval: Duration
    private let onRead: (SummarizerState?) -> Void
    private var reference: MagicContextReads.SessionReference?
    private var generation = UUID()
    private var loop: WatchLoop?
    private var watchTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var watchOpen = false
    private var readOwed = false

    init(client: any ManagementClient, pollInterval: Duration = .seconds(5),
         onRead: @escaping (SummarizerState?) -> Void) {
        self.client = client
        self.pollInterval = pollInterval
        self.onRead = onRead
    }

    func show(_ reference: MagicContextReads.SessionReference?) {
        guard self.reference != reference else { return }
        stop()
        guard let reference else { return }
        self.reference = reference
        let generation = self.generation
        let loop = WatchLoop(client: client, request: {
            (FedOperation.contextWatch.rawValue, ["sessions": [reference.params]])
        }, apply: { [weak self] data in
            guard let self, self.generation == generation else { return }
            if try MagicContextReads.summarizerChanges(data).contains(reference) { readNow() }
        }, openChanged: { [weak self] open in
            guard let self, self.generation == generation else { return }
            watchOpen = open
            // Cover the interval before the subscription started delivering hints.
            if open { readNow() }
        })
        self.loop = loop
        watchTask = Task { await loop.run() }
        pollTask = Task { [weak self, pollInterval] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: pollInterval) } catch { return }
                guard let self, self.generation == generation else { return }
                if !watchOpen || readOwed { startRead() }
            }
        }
        readNow()
    }

    func readNow() {
        guard reference != nil else { return }
        readOwed = true
        startRead()
    }

    private func startRead() {
        guard readTask == nil, let reference else { return }
        let generation = self.generation
        readOwed = false
        readTask = Task { [weak self, client] in
            // The reader closed before this task ran: the read must not go out.
            guard !Task.isCancelled else { return }
            do {
                let value = try await ManagementReadPriority.withBackground {
                    try await client.magicContextSummarizer(reference)
                }
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                readTask = nil
                loop?.retryAfterReconnect()
                onRead(value)
                if readOwed { startRead() }
            } catch {
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                readTask = nil
                // Retry a failed read at polling cadence even if its watch stayed open.
                readOwed = true
            }
        }
    }

    private func stop() {
        generation = UUID()
        reference = nil
        watchTask?.cancel()
        pollTask?.cancel()
        readTask?.cancel()
        watchTask = nil
        pollTask = nil
        readTask = nil
        loop = nil
        watchOpen = false
        readOwed = false
    }

    deinit {
        watchTask?.cancel()
        pollTask?.cancel()
        readTask?.cancel()
    }
}
