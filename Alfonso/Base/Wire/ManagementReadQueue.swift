import Foundation

package enum ManagementReadPriority: Sendable {
    case foreground, background

    // A refresh can include several typed reads. Scope the priority to the
    // refresh, without changing those APIs or applying it to writes or watches.
    @TaskLocal package static var current: Self = .foreground

    package static func withBackground<T>(_ read: () throws -> T) rethrows -> T {
        try $current.withValue(.background, operation: read)
    }

    package nonisolated(nonsending) static func withBackground<T>(
        if background: Bool = true, _ read: () async throws -> T
    ) async rethrows -> T {
        if background { return try await $current.withValue(.background, operation: read) }
        return try await read()
    }
}

/// One queue per computer, with an independent background limit per module.
package actor ManagementReadQueue {
    package struct CancelledBeforeRead: Error {
        package init() {}
    }

    package struct Key: Equatable, Sendable {
        package let module: String
        package let method: String
        package let params: Data

        package init(module: String, method: String, params: Data) {
            self.module = module
            self.method = method
            self.params = params
        }
    }

    private typealias Read = @Sendable () async throws -> Data

    private final class Cancellation: Sendable {
        private let flag = LockedValue(false)
        var isCancelled: Bool { flag.withLock { $0 } }
        func cancel() { flag.withLock { $0 = true } }
    }

    private struct Caller {
        let cancellation: Cancellation
        let reply: CheckedContinuation<Data, any Error>
    }

    private struct Entry {
        let key: Key
        var callers: [Caller]
        var read: Read
    }

    private struct Running {
        let module: String
        let background: Bool
        var callers: [Caller]
        let task: Task<Void, Never>
    }

    private var waiting: [String: [Entry]] = [:]
    private var running: [UUID: Running] = [:]
    private var backgroundCounts: [String: Int] = [:]

    package var waitingCallerCount: Int {
        waiting.values.joined().reduce(0) { $0 + $1.callers.count }
    }

    package func run(
        _ key: Key, priority: ManagementReadPriority,
        read: @escaping @Sendable () async throws -> Data
    ) async throws -> Data {
        if Task.isCancelled { throw CancelledBeforeRead() }
        if priority == .foreground, waiting[key.module]?.contains(where: { $0.key == key }) != true {
            return try await read()
        }

        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                guard !cancellation.isCancelled else {
                    reply.resume(throwing: CancelledBeforeRead())
                    return
                }
                let caller = Caller(cancellation: cancellation, reply: reply)
                if let index = waiting[key.module]?.firstIndex(where: { $0.key == key }) {
                    waiting[key.module]?[index].callers.append(caller)
                    if priority == .foreground, var entry = waiting[key.module]?.remove(at: index) {
                        entry.read = read
                        start(entry, background: false)
                    }
                } else if priority == .background {
                    waiting[key.module, default: []].append(Entry(key: key, callers: [caller], read: read))
                } else {
                    start(Entry(key: key, callers: [caller], read: read), background: false)
                }
                drain(key.module)
            }
        } onCancel: {
            // Mark cancellation before the actor hop: a completing read may
            // free a slot before the actor gets to remove the waiting caller.
            cancellation.cancel()
            Task { await self.remove(cancellation, key: key) }
        }
    }

    private func drain(_ module: String) {
        while backgroundCounts[module, default: 0] < 2, waiting[module]?.isEmpty == false {
            if let next = waiting[module]?.removeFirst() { start(next, background: true) }
        }
        if waiting[module]?.isEmpty == true { waiting[module] = nil }
    }

    private func start(_ entry: Entry, background: Bool) {
        let callers = entry.callers.filter {
            guard $0.cancellation.isCancelled else { return true }
            $0.reply.resume(throwing: CancelledBeforeRead())
            return false
        }
        guard !callers.isEmpty else { return }
        let id = UUID()
        let module = entry.key.module
        if background { backgroundCounts[module, default: 0] += 1 }
        let task = Task {
            let result: Result<Data, any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await entry.read())
            } catch {
                result = .failure(error)
            }
            finish(id, result: result)
        }
        running[id] = Running(module: module, background: background, callers: callers, task: task)
    }

    private func remove(_ cancellation: Cancellation, key: Key) {
        if let entry = waiting[key.module]?.firstIndex(where: { $0.key == key }),
           let index = waiting[key.module]?[entry].callers.firstIndex(where: { $0.cancellation === cancellation }) {
            let caller = waiting[key.module]?[entry].callers.remove(at: index)
            caller?.reply.resume(throwing: CancelledBeforeRead())
            if waiting[key.module]?[entry].callers.isEmpty == true { waiting[key.module]?.remove(at: entry) }
            if waiting[key.module]?.isEmpty == true { waiting[key.module] = nil }
        } else if let (id, job) = running.first(where: { $0.value.callers.contains { $0.cancellation === cancellation } }),
                  let index = job.callers.firstIndex(where: { $0.cancellation === cancellation }) {
            let caller = running[id]?.callers.remove(at: index)
            caller?.reply.resume(throwing: CancellationError())
            if running[id]?.callers.isEmpty == true { job.task.cancel() }
        }
    }

    private func finish(_ id: UUID, result: Result<Data, any Error>) {
        guard let job = running.removeValue(forKey: id) else { return }
        for caller in job.callers {
            if caller.cancellation.isCancelled { caller.reply.resume(throwing: CancellationError()) }
            else { caller.reply.resume(with: result) }
        }
        if job.background {
            let remaining = backgroundCounts[job.module, default: 1] - 1
            backgroundCounts[job.module] = remaining > 0 ? remaining : nil
            drain(job.module)
        }
    }

    package init() {}
}
