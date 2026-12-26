import Foundation
import Observation

/// A stop belongs to the shell, not to the controller that presented it.
@MainActor
@Observable
final class ShellStopModel {
    enum Status: Equatable {
        case stopping, pending, alreadyFinished, unconfirmed, missing, noAnswer
    }

    private struct Attempt {
        let id: UUID
        var status: Status?
        var row: ShellRow?
    }

    /// A refusal applies across Fonsos on the same connection, but not after
    /// the computer reconnects. Weak keys don't keep unused clients alive.
    private static let readOnlyConnections = NSMapTable<FedManagementClient, NSNumber>.weakToStrongObjects()

    @ObservationIgnored private let client: any ManagementClient
    @ObservationIgnored private let wait: @Sendable (Duration) async throws -> Void
    private var attempts: [String: Attempt] = [:]
    private var readOnly = false
    private var offeredOn: UInt64?
    private(set) var offered: Bool?

    init(client: any ManagementClient,
         wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.client = client
        self.wait = wait
    }

    private var fed: FedManagementClient? { client as? FedManagementClient }
    var disconnected: Bool {
        if case .closed? = fed?.reachabilitySnapshot.state { return true }
        return false
    }

    var isReadOnly: Bool {
        guard let fed else { return readOnly }
        guard let serial = fed.presenceSessionSerial() else { return false }
        return Self.readOnlyConnections.object(forKey: fed)?.uint64Value == serial
    }

    func checkOffered(force: Bool = false) async {
        let serial = fed?.presenceSessionSerial()
        if !force, offered != nil, serial == offeredOn { return }
        let available = await client.isOperationAvailable(FedOperation.shellsStop.rawValue)
        // A failed catalog lookup is optimistic. Don't mistake it for a new
        // capability when there is no connection.
        guard !Task.isCancelled else { return }
        if available, let fed, fed.presenceSessionSerial() == nil { return }
        offered = available
        offeredOn = fed?.presenceSessionSerial()
    }

    func status(for taskID: String) -> Status? { attempts[taskID]?.status }
    func replyRow(for taskID: String) -> ShellRow? { attempts[taskID]?.row }

    /// Prefer the newest row, keeping a confirmed end over a running row of
    /// the same revision if a read and a stop crossed.
    static func latest(_ rows: ShellRow?...) -> ShellRow? {
        rows.compactMap { $0 }.max { first, second in
            if first.revision != second.revision { return first.revision < second.revision }
            if first.hasEnded != second.hasEnded { return second.hasEnded }
            return first.stoppedBy != "person" && second.stoppedBy == "person"
        }
    }

    func start(_ row: ShellRow) {
        let taskID = row.taskId
        guard row.canStop, offered == true, !disconnected, !isReadOnly,
              status(for: taskID) != .stopping, status(for: taskID) != .pending,
              status(for: taskID) != .missing else { return }
        let id = UUID()
        attempts[taskID] = Attempt(id: id, status: .stopping)
        let deadline = Task { [weak self, wait] in
            do { try await wait(.seconds(20)) } catch { return }
            guard let self, !Task.isCancelled, attempts[taskID]?.id == id else { return }
            attempts[taskID]?.status = .noAnswer
        }
        // The controller can disappear while the stop is being sent. The
        // tracked call still follows it to its reply and is never resent here.
        Task {
            let method = FedOperation.shellsStop.rawValue
            do {
                let reply = try await FollowedChange.run { [client] allowed in
                    try await client.callTracked(method: method, params: ShellsRequest.stop(taskID: taskID),
                                                 dispatchAllowed: allowed)
                }
                let result = try ShellStopReply.read(reply.body)
                deadline.cancel()
                apply(result, taskID: taskID, id: id)
            } catch {
                let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
                if let code = cause.managementCode {
                    deadline.cancel()
                    refuse(code, taskID: taskID, id: id)
                }
                // With no reply, let the read/watch settle the row. The
                // deadline only changes the controls if it's still running.
            }
        }
    }

    private func apply(_ reply: ShellStopReply, taskID: String, id: UUID) {
        guard attempts[taskID]?.id == id else { return }
        let row = reply.row.flatMap { $0.taskId == taskID ? $0 : nil }
        switch reply.result {
        case "stopped", "already_finished":
            guard let row, row.hasEnded else {
                attempts[taskID]?.status = .unconfirmed
                return
            }
            attempts[taskID]?.row = row
            attempts[taskID]?.status = reply.result == "already_finished" ? .alreadyFinished : nil
        case "stop_pending":
            attempts[taskID]?.status = .pending
        case "not_found" where reply.taskId == taskID:
            attempts[taskID]?.status = .missing
        default:
            // AFT can record an unconfirmed stop as ended/lost without
            // knowing that the command stopped. Wait for a read or a watch.
            attempts[taskID]?.status = .unconfirmed
        }
    }

    private func refuse(_ code: String, taskID: String, id: UUID) {
        if code == "shells_read_only" {
            if let fed {
                if let serial = fed.presenceSessionSerial() {
                    Self.readOnlyConnections.setObject(NSNumber(value: serial), forKey: fed)
                }
            } else {
                readOnly = true
            }
        }
        guard attempts[taskID]?.id == id else { return }
        switch code {
        case "shells_read_only": attempts[taskID]?.status = nil
        case "shell_not_found": attempts[taskID]?.status = .missing
        default: attempts[taskID]?.status = .unconfirmed
        }
    }
}
