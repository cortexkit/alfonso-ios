import Foundation
import Observation

enum ConnectionSandboxState: Equatable, Sendable {
    case notOffered, loading, failed
    case loaded(Facts)

    struct Facts: Equatable, Sendable {
        let status: LocalMCPSandboxWire.Status
        let access: LocalMCPSandboxWire.Access
        let accessChoices: [LocalMCPSandboxWire.AccessChoice]?
        let version: String
    }
}

/// Owns the list read and watch for one requested section on one detail visit.
@MainActor @Observable
final class ConnectionSandbox {
    private(set) var state: ConnectionSandboxState = .loading
    let server: String

    @ObservationIgnored private var client: LocalMCPSandboxClient
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var watchLoop: WatchLoop?
    @ObservationIgnored private var needsAnotherRead = false

    init(server: String, client: LocalMCPSandboxClient) {
        self.server = server
        self.client = client
    }

    deinit {
        readTask?.cancel()
        watchTask?.cancel()
    }

    func resume(on client: LocalMCPSandboxClient, refreshing: Bool) {
        guard watchTask == nil else {
            if refreshing { refresh() }
            return
        }
        self.client = client
        // The list also works on computers whose watch is silent or unavailable.
        read()
        let routed = client.routed
        let method = LocalMCPSandboxWire.watch
        let loop = WatchLoop(client: routed, request: {
            guard await routed.isOperationAvailable(method) else {
                throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)
            }
            try Task.checkCancellation()
            return (method, [:])
        }, apply: { [weak self] body in
            guard !Task.isCancelled else { return }
            try LocalMCPSandboxWire.Notice.check(body)
            self?.read()
        }, openChanged: { _ in })
        watchLoop = loop
        watchTask = Task { await loop.run() }
    }

    func pause() {
        readTask?.cancel()
        readTask = nil
        watchTask?.cancel()
        watchTask = nil
        watchLoop = nil
        needsAnotherRead = false
    }

    func refresh() {
        watchLoop?.retry()
        read()
    }

    #if DEBUG
    var readInProgress: Task<Void, Never>? { readTask }
    #endif

    private func read() {
        guard readTask == nil else {
            // A list read already in flight may have missed the new notice.
            needsAnotherRead = true
            return
        }
        switch state {
        case .loaded: break
        default: state = .loading
        }
        readTask = Task { [weak self, client, server] in
            let result: ConnectionSandboxState
            do {
                result = try await Self.read(server: server, on: client)
            } catch {
                result = .failed
            }
            guard !Task.isCancelled, let self else { return }
            self.readTask = nil
            self.state = result
            if self.needsAnotherRead {
                self.needsAnotherRead = false
                self.read()
            }
        }
    }

    private static func read(server: String, on client: LocalMCPSandboxClient) async throws -> ConnectionSandboxState {
        guard let list = try await client.list() else { return .notOffered }
        let id = "mcp:\(server)"
        let matches = list.rows.filter { $0.id.utf8.elementsEqual(id.utf8) }
        guard matches.count <= 1 else { return .failed }
        guard let row = matches.first else { return list.hasUnreadableRows ? .failed : .notOffered }
        guard let access = row.access else { return .notOffered }
        return .loaded(.init(status: row.status, access: access, accessChoices: list.accessChoices, version: list.version))
    }
}
