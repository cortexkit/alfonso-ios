import Foundation

/// Memory-only, last-value delivery. A failed attempt is consumed, not retried.
@MainActor
final class PresenceDelivery {
    struct Computer {
        let id: String
        let client: any ManagementClient
    }

    static let debounce: Duration = .milliseconds(500)
    static let refreshInterval: Duration = .seconds(90)

    private let computers: () -> [Computer]
    private let sleep: (Duration) async throws -> Void
    private let refusal: (String) -> Void
    private let attempt: (Computer, PhonePresenceReport) async throws -> Void
    var onIdle: (() -> Void)?
    private var current: PhonePresenceReport?
    private var debounceTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var flights: [String: Task<Void, Never>] = [:]
    private var pending: [String: (Computer, PhonePresenceReport)] = [:]

    init(computers: @escaping () -> [Computer],
         sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         refusal: @escaping (String) -> Void = { _ in },
         attempt: @escaping (Computer, PhonePresenceReport) async throws -> Void) {
        self.computers = computers
        self.sleep = sleep
        self.refusal = refusal
        self.attempt = attempt
    }

    func update(_ report: PhonePresenceReport) {
        guard report != current else { return }
        let wasActive = current?.state == .active
        current = report
        debounceTask?.cancel()
        if report.state == .active {
            if !wasActive { startRefresh() }
            debounceTask = Task { [weak self, sleep] in
                do { try await sleep(Self.debounce) } catch { return }
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        } else {
            refreshTask?.cancel()
            refreshTask = nil
            // Do not wait out a debounce when iOS is about to suspend the app.
            flush()
        }
    }

    private func startRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self, sleep] in
            while !Task.isCancelled {
                do { try await sleep(Self.refreshInterval) } catch { return }
                guard !Task.isCancelled, let self, self.current?.state == .active else { return }
                self.flush()
            }
        }
    }

    private func flush() {
        guard let current else { return }
        for computer in computers() {
            if flights[computer.id] != nil {
                pending[computer.id] = (computer, current)
            } else {
                send(current, to: computer)
            }
        }
        if flights.isEmpty { onIdle?() }
    }

    private func send(_ report: PhonePresenceReport, to computer: Computer) {
        flights[computer.id] = Task { [weak self] in
            let method = FedOperation.presenceReport.rawValue
            if await computer.client.isOperationAvailable(method), !Task.isCancelled {
                do {
                    try await self?.attempt(computer, report)
                } catch {
                    // Never log the message: it can contain request values.
                    if let code = (error as? ManagementCallError)?.code { self?.refusal(code) }
                }
            }
            guard let self else { return }
            self.flights[computer.id] = nil
            if let next = self.pending.removeValue(forKey: computer.id), next.1 == self.current,
               self.computers().contains(where: { $0.id == computer.id }) {
                self.send(next.1, to: next.0)
            }
            if self.flights.isEmpty { self.onIdle?() }
        }
    }

    /// Expiring a background window abandons work, never schedules a retry.
    func cancelPending() {
        debounceTask?.cancel()
        refreshTask?.cancel()
        pending.removeAll()
        for flight in flights.values { flight.cancel() }
    }
}
