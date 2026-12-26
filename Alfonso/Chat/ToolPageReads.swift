import Foundation

extension ToolDisplayView {
    /// Only a view can name a read. The chat server resolves the provider
    /// operation and arguments, never the phone or the template document.
    var pageReadNames: [String] {
        guard let view = ToolCallJSON.decode(json) as? [String: Any],
              let reads = view["reads"] as? [Any] else { return [] }
        var seen = Set<String>()
        return reads.compactMap { entry in
            guard let name = (entry as? [String: Any])?["name"] as? String,
                  !name.isEmpty, seen.insert(name).inserted else { return nil }
            return name
        }
    }
}

/// A tool page asks for current values, not records of what happened. It owns
/// them only while visible. A late reply cannot supply the next visit, even
/// when the same message and call are on screen again.
@MainActor final class ToolPageReads {
    typealias Load = @MainActor (_ messageID: String, _ name: String) async throws -> Data
    typealias Sleep = @MainActor (Duration) async throws -> Void

    private let names: [String]
    private let load: Load
    private let sleep: Sleep
    private var messageID: String?
    private var flights: [String: Task<Void, Never>] = [:]
    private var retries: [String: Task<Void, Never>] = [:]
    private var delays: [String: Int] = [:]
    private var pending = Set<String>()
    private var final = Set<String>()
    let callKey: String
    enum Value: Equatable, Sendable {
        case waiting
        case ready(Data)
        case failed(String)

        var templateValue: Any {
            switch self {
            case .waiting: return NSNull()
            case .ready(let data):
                // A provider can answer JSON null. It is the value of a ready
                // read, not the null that marks an outstanding request.
                guard let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
                    return NSNull()
                }
                return ["status": "ready", "value": value] as [String: Any]
            case .failed(let code): return ["status": "failed", "code": code]
            }
        }
    }

    private(set) var values: [String: Value] = [:]
    var changed: (() -> Void)?

    init?(view: ToolDisplayView, callKey: String, sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
          load: @escaping Load) {
        names = view.pageReadNames
        guard !names.isEmpty, !callKey.isEmpty else { return nil }
        self.callKey = callKey
        self.sleep = sleep
        self.load = load
    }

    deinit {
        for task in flights.values { task.cancel() }
        for task in retries.values { task.cancel() }
    }

    /// Pass nil while hidden or until the transcript names the stored message.
    func show(_ id: String?) {
        let next = id?.isEmpty == false ? id : nil
        guard messageID != next else { return }
        messageID = next
        for task in flights.values { task.cancel() }
        for task in retries.values { task.cancel() }
        retries.removeAll()
        delays.removeAll()
        pending.removeAll()
        final.removeAll()
        let initial: [String: Value] = next == nil ? [:] : Dictionary(uniqueKeysWithValues: names.map { ($0, .waiting) })
        if values != initial { values = initial; changed?() }
        if next != nil { refresh() }
    }

    /// A notice naming the call can make previously missing inputs available.
    /// Coalesce notices during a read; never overlap two reads of one name.
    func refresh() {
        guard messageID != nil else { return }
        for name in names where !final.contains(name) {
            retries.removeValue(forKey: name)?.cancel()
            if flights[name] != nil { pending.insert(name) }
            else { start(name) }
        }
    }

    private func start(_ name: String) {
        guard let messageID else { return }
        flights[name] = Task { [weak self, load] in
            let result: Result<Data, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await load(messageID, name))
            } catch { result = .failure(error) }
            self?.finish(name, result: Task.isCancelled ? nil : result)
        }
    }

    private func finish(_ name: String, result: Result<Data, Error>?) {
        flights[name] = nil
        guard messageID != nil else { return }
        let followUp = pending.remove(name) != nil
        // Keep a cancelled flight's slot until it returns, but use none of its
        // bytes. A new opening may already be waiting for its own answer.
        guard let result else {
            if followUp { start(name) }
            return
        }
        let previous = values[name]
        switch result {
        case .success(let bytes):
            delays[name] = nil
            values[name] = .ready(bytes)
        case .failure(let error):
            if ToolDisplayWire.canRetryViewRead(error) {
                values[name] = .waiting
                if !followUp { retry(name) }
            } else {
                let code = error.managementCode ?? "read_unavailable"
                // Provider details never enter the view. A later write can
                // supply a missing argument, but cannot undo a refusal.
                switch code {
                case "read_ids_absent", "read_not_declared", "read_refused", "not_found":
                    values[name] = .failed(code)
                default:
                    values[name] = .failed("read_unavailable")
                }
                if code != "read_ids_absent" { final.insert(name) }
            }
        }
        if followUp && !final.contains(name) { start(name) }
        if previous != values[name] { changed?() }
    }

    private func retry(_ name: String) {
        let seconds = delays[name] ?? 2
        delays[name] = min(30, seconds * 2)
        retries[name] = Task { [weak self, sleep] in
            do { try await sleep(.seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            retries[name] = nil
            start(name)
        }
    }
}
