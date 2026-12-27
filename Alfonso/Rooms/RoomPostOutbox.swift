import Foundation
import Observation
import SubcFed
import UIKit

/// Keeps a post until its computer takes it. Each room works on its oldest
/// retryable post independently; a held post doesn't stop newer posts. A post
/// for a computer this phone is no longer paired with is held for the person
/// to copy, edit or delete. It never goes to another computer by itself: the
/// removed one may have passed it on already, and it could arrive twice.
@MainActor @Observable
final class RoomPostOutbox {
    struct Destination: Hashable, Codable {
        let computer: String
        let roomId: String
    }

    struct Request: Codable, Equatable {
        let destination: Destination
        let sendId: String
        let text: String
        let urgent: Bool
    }

    struct Entry: Codable, Equatable, Identifiable {
        enum Phase: String, Codable { case queued, sending, waiting, held }

        let request: Request
        let createdAt: Date
        let position: Int
        var phase: Phase = .queued
        var problem: SendProblem?
        var retryAt: Date?
        var respectsRetryHint = false
        var lostReplyEffect: String?
        /// Set once the connection dropped, or the app ended, while the post was
        /// being sent. The computer may have it, although the phone tries again.
        var mayHaveArrived: Bool?
        var id: String { request.sendId }
    }

    struct Route {
        let client: any ManagementClient
        let name: String?
    }

    static var standardDirectory: URL { AppStores.current.places.roomPostOutbox }

    private let directory: URL?
    private let now: @MainActor () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let isPaired: @MainActor (String) -> Bool
    private let route: @MainActor (String) -> Route?
    private let retryInterval: TimeInterval = 5
    private var phoneIsOnline: Bool?
    private var nextPosition = 0
    private var entries: [String: Entry] = [:]
    private var waitingMarks: Set<String> = []
    @ObservationIgnored private var attempts: [Destination: Task<Void, Never>] = [:]
    @ObservationIgnored private var retryTimers: [Destination: Task<Void, Never>] = [:]
    @ObservationIgnored private var alertTimers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var wokeWhileSending: Set<Destination> = []
    @ObservationIgnored private var activation: Task<Void, Never>?
    @ObservationIgnored var onReceipt: ((Entry, RoomWriteReceipt) -> Void)?

    /// `route` answers nil for a computer that has no connection right now;
    /// `isPaired` says whether it can have one again.
    init(directory: URL? = nil, now: @escaping @MainActor () -> Date = { Date() },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         isPaired: @escaping @MainActor (String) -> Bool = { _ in true },
         route: @escaping @MainActor (String) -> Route?) {
        self.directory = directory
        self.now = now
        self.sleep = sleep
        self.isPaired = isPaired
        self.route = route
        AppStores.current.storesElsewhere.add(self)
        restore()
    }

    deinit {
        for task in attempts.values { task.cancel() }
        for task in retryTimers.values { task.cancel() }
        for task in alertTimers.values { task.cancel() }
        activation?.cancel()
    }

    func posts(in roomId: String) -> [Entry] {
        entries.values.filter { $0.request.destination.roomId == roomId }.sorted { $0.position < $1.position }
    }

    func visibleProblem(for entry: Entry) -> SendProblem? {
        guard let problem = entry.problem else { return nil }
        guard problem.kind == .waiting else { return problem }
        return waitingMarks.contains(entry.id) ? problem : nil
    }

    /// Writes before the composer gives up its copy, and before any request
    /// can go out. A failed write leaves the composer in charge of the text.
    func enqueue(_ request: Request) throws -> Task<Void, Never>? {
        let entry = Entry(request: request, createdAt: now(), position: nextPosition)
        try save(entry)
        nextPosition += 1
        entries[entry.id] = entry
        return kick(request.destination)
    }

    func networkPathChanged(satisfied: Bool) {
        phoneIsOnline = satisfied
        if satisfied { retryAllNow() }
    }

    func followAppActivation() {
        guard activation == nil else { return }
        activation = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                self?.retryAllNow()
            }
        }
    }

    func retryAllNow() {
        for destination in Set(entries.values.map(\.request.destination)) { kick(destination, wake: true) }
    }

    func refuseDeletedAccount() throws {
        attempts.values.forEach { $0.cancel() }
        retryTimers.values.forEach { $0.cancel() }
        retryTimers.removeAll()
        for id in Array(entries.keys) {
            guard var entry = entries[id] else { continue }
            entry.phase = .held
            entry.problem = .accountDeleted(since: now())
            entry.lostReplyEffect = nil
            entry.retryAt = nil
            entry.respectsRetryHint = false
            try save(entry)
            entries[id] = entry
            scheduleAlert(entry)
        }
    }

    /// Every post no computer has confirmed, oldest first.
    var all: [Entry] { entries.values.sorted { $0.position < $1.position } }

    func forgetAccount() {
        attempts.values.forEach { $0.cancel() }
        retryTimers.values.forEach { $0.cancel() }
        alertTimers.values.forEach { $0.cancel() }
        attempts = [:]
        retryTimers = [:]
        alertTimers = [:]
        wokeWhileSending = []
        waitingMarks = []
        entries = [:]
        nextPosition = 0
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func tryNow(_ id: String) {
        guard let entry = entries[id], entry.phase == .waiting else { return }
        kick(entry.request.destination, wake: true)
    }

    @discardableResult
    func delete(_ id: String) throws -> Bool {
        guard let entry = entries[id], entry.phase == .held || entry.problem?.kind == .waiting else { return false }
        try removeFromDisk(id)
        forget(id)
        kick(entry.request.destination)
        return true
    }

    func computerHas(_ ids: Set<String>, at destination: Destination) {
        let accepted = ids.filter {
            entries[$0]?.request.destination == destination && entries[$0]?.problem?.isAccountDeleted != true
        }
        guard !accepted.isEmpty else { return }
        for id in accepted { forgetAccepted(id) }
        kick(destination)
    }

    /// The room's own log holds these posts, whichever computer it was read
    /// from. No other post has their send ids, so each of them arrived.
    func roomHas(_ ids: Set<String>, roomId: String) {
        let arrived = entries.values.filter {
            ids.contains($0.id) && $0.request.destination.roomId == roomId && $0.problem?.isAccountDeleted != true
        }
        guard !arrived.isEmpty else { return }
        for entry in arrived { forgetAccepted(entry.id) }
        for destination in Set(arrived.map(\.request.destination)) { kick(destination) }
    }

    /// Whether the phone's list still has the computer with this key. A
    /// computer that is only away is still in it. A list that can't be read
    /// says nothing, so the post keeps waiting.
    static func isPaired(_ computer: String, preferences: SharedPreferences = .current) -> Bool {
        guard let paired = PairedComputerList.savedComputerIDs(preferences: preferences) else { return true }
        return paired.contains(PairedComputer(peerPublicKeyHex: computer, name: "").id)
    }

    static func isForRemovedComputer(_ problem: SendProblem) -> Bool {
        problem == .computerNotPaired(since: problem.since)
    }

    private func holdPosts(forRemoved computer: String) {
        for id in Array(entries.keys) {
            guard var entry = entries[id], entry.request.destination.computer == computer, entry.phase != .held,
                  attempts[entry.request.destination] == nil else { continue }
            retryTimers.removeValue(forKey: entry.request.destination)?.cancel()
            entry.phase = .held
            entry.problem = .computerNotPaired(since: now())
            entry.lostReplyEffect = nil
            entry.retryAt = nil
            entry.respectsRetryHint = false
            // If this write fails, the next launch finds the computer gone again.
            try? save(entry)
            entries[id] = entry
            scheduleAlert(entry)
        }
    }

    private func forget(_ id: String) {
        alertTimers.removeValue(forKey: id)?.cancel()
        waitingMarks.remove(id)
        entries[id] = nil
    }

    private func forgetAccepted(_ id: String) {
        // Stop retrying in this run even if removing the file fails. A restart
        // can replay the leftover record, but its sendId prevents another post.
        try? removeFromDisk(id)
        forget(id)
    }

    @discardableResult
    private func kick(_ destination: Destination, wake: Bool = false) -> Task<Void, Never>? {
        if attempts[destination] != nil {
            if wake { wokeWhileSending.insert(destination) }
            return nil
        }
        retryTimers.removeValue(forKey: destination)?.cancel()
        guard var entry = entries.values.filter({
            $0.request.destination == destination && $0.phase != .held
        }).min(by: { $0.position < $1.position }) else { return nil }
        guard let route = route(destination.computer) else {
            guard isPaired(destination.computer) else {
                holdPosts(forRemoved: destination.computer)
                return nil
            }
            scheduleRetry(destination, after: retryInterval)
            return nil
        }
        if let retryAt = entry.retryAt, !wake || entry.respectsRetryHint {
            let delay = retryAt.timeIntervalSince(now())
            if delay > 0 {
                scheduleRetry(destination, after: delay)
                return nil
            }
        }
        let resolving = entry.phase == .sending && entry.lostReplyEffect != nil
        entry.phase = .sending
        entry.retryAt = nil
        entry.respectsRetryHint = false
        do { try save(entry) }
        catch {
            scheduleRetry(destination, after: retryInterval)
            return nil
        }
        entries[entry.id] = entry
        let attempt = Task { [weak self, entry] in
            guard !Task.isCancelled else { return }
            do {
                let result = try await Self.deliver(entry, via: route, resolving: resolving) { effect in
                    self?.rememberLostReply(effect, id: entry.id)
                }
                self?.finish(entry, receipt: result.receipt, failure: nil, computerName: route.name)
            } catch {
                self?.finish(entry, receipt: nil, failure: error, computerName: route.name)
            }
        }
        attempts[destination] = attempt
        return attempt
    }

    private static func deliver(
        _ entry: Entry, via route: Route, resolving: Bool,
        rememberLostReply: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> RoomsMutationResult {
        let request = entry.request
        if resolving, let effect = entry.lostReplyEffect {
            switch await route.client.settledMutation(effect: effect, method: FedOperation.roomsPost.rawValue) {
            case .reply(let body): return try JSONDecoder().decode(RoomsMutationResult.self, from: body)
            case .refused(let error), .notSent(let error): throw error
            // A lookup error doesn't prove whether the post left the phone.
            case .unknown, .indeterminate: throw FedFailure.indeterminateMutation
            }
        }
        return try await route.client.roomsPost(roomId: request.destination.roomId, text: request.text,
            sendId: request.sendId, urgent: request.urgent, rememberLostReply: rememberLostReply)
    }

    private func rememberLostReply(_ effect: String, id: String) {
        guard var entry = entries[id], entry.phase == .sending else { return }
        entry.lostReplyEffect = effect
        try? save(entry)
        entries[id] = entry
    }

    private func finish(_ tried: Entry, receipt: RoomWriteReceipt?, failure: (any Error)?, computerName: String?) {
        let destination = tried.request.destination
        attempts[destination] = nil
        let wake = wokeWhileSending.remove(destination) != nil
        defer { kick(destination, wake: wake) }
        guard !Task.isCancelled, var entry = entries[tried.id], entry.phase != .held else { return }
        if let receipt {
            onReceipt?(entry, receipt)
            forgetAccepted(entry.id)
        } else if let failure {
            let date = now()
            let busyDelay = Self.transientDelay(failure)
            let classified = SendProblem.forError(failure, phoneIsOnline: phoneIsOnline, at: date,
                                                  computerName: computerName, route: nil)
            let problem: SendProblem
            if classified.isAccountDeleted {
                problem = classified
            } else if busyDelay != nil {
                problem = .computerNotReady(detail: classified.detail, since: date, computerName: computerName)
            } else if failure.managementCode != nil || classified.kind == .refused {
                problem = Self.refusal(failure.managementCode, at: date, computerName: computerName)
            } else if classified.kind == .uncertain {
                // Prefrontal returns the original receipt for the same sendId without adding another post.
                // See “Retry keys” in AlfonsoTests/Fixtures/rooms-operator-v1/README.md.
                problem = SendProblem(kind: .waiting, title: "Connection dropped",
                    explanation: "The connection dropped while this post was sending. Your phone keeps trying, and the post won't appear twice.",
                    detail: classified.detail, since: date)
            } else {
                problem = classified
            }
            let since = entry.problem?.kind == problem.kind ? entry.problem?.since ?? date : date
            entry.problem = SendProblem(kind: problem.kind, title: problem.title, explanation: problem.explanation,
                                        detail: problem.detail, since: since, reason: problem.reason)
            entry.lostReplyEffect = nil
            if classified.kind == .uncertain { entry.mayHaveArrived = true }
            else if problem.kind == .refused { entry.mayHaveArrived = nil }
            if problem.kind == .waiting {
                entry.phase = .waiting
                entry.retryAt = date.addingTimeInterval(busyDelay ?? retryInterval)
                entry.respectsRetryHint = busyDelay != nil
            } else {
                entry.phase = .held
            }
            // If this write fails, the in-flight record on disk still has the same sendId.
            try? save(entry)
            entries[entry.id] = entry
            scheduleAlert(entry)
        }
    }

    static func refusal(_ code: String?, at date: Date, computerName: String?, reply: Bool = false) -> SendProblem {
        SendProblem(kind: .refused, title: SharedRoomWording.refusedPost,
            explanation: SharedRoomWording.reason(code, for: .post(reply: reply), computer: computerName ?? "the computer"),
            detail: code, since: date)
    }

    private static func transientDelay(_ error: any Error) -> TimeInterval? {
        let passing = error.managementCode.map(SendProblem.passingRefusalCodes.contains) ?? false
        let detail: FedJSONObject? = if case let .object(fields)? = error.managementDetail { fields } else { nil }
        let hint: UInt64? = if case let .integer(ms)? = detail?["retryAfterMs"] ?? detail?["retry_after_ms"] { ms } else { nil }
        guard passing || error.storeBusyRetryDelay != nil || (error.managementModuleSource?.isPrefrontal == true
            && error.managementCode != nil && (detail?["class"] == .string("transient") || hint != nil)) else { return nil }
        return max(30, Double(hint ?? 0) / 1000)
    }

    private func scheduleRetry(_ destination: Destination, after seconds: TimeInterval) {
        let sleep = sleep
        retryTimers[destination] = Task { [weak self] in
            do { try await sleep(.seconds(seconds)); try Task.checkCancellation() } catch { return }
            self?.retryTimers[destination] = nil
            self?.kick(destination)
        }
    }

    private func scheduleAlert(_ entry: Entry) {
        guard entry.problem?.kind == .waiting, let problem = entry.problem else {
            alertTimers.removeValue(forKey: entry.id)?.cancel()
            waitingMarks.remove(entry.id)
            return
        }
        guard !waitingMarks.contains(entry.id), alertTimers[entry.id] == nil else { return }
        let remaining = problem.since.addingTimeInterval(SendProblem.alertDelay).timeIntervalSince(now())
        if remaining <= 0 {
            waitingMarks.insert(entry.id)
            return
        }
        let sleep = sleep
        alertTimers[entry.id] = Task { [weak self, id = entry.id] in
            do { try await sleep(.seconds(remaining)); try Task.checkCancellation() } catch { return }
            self?.alertTimers[id] = nil
            self?.waitingMarks.insert(id)
        }
    }

    private func restore() {
        guard let directory, let folders = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return }
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appending(path: "post.json")),
                  var entry = try? JSONDecoder().decode(Entry.self, from: data),
                  entry.id == folder.lastPathComponent, UUID(uuidString: entry.id) != nil else { continue }
            // An interrupted post can repeat the saved request. If the app
            // recorded an effect id, leave it in flight for a lookup first.
            if entry.phase == .sending { entry.mayHaveArrived = true }
            if entry.phase == .sending && entry.lostReplyEffect == nil { entry.phase = .queued }
            if entry.problem?.kind == .uncertain {
                entry.phase = entry.lostReplyEffect == nil ? .queued : .sending
                entry.problem = nil
            }
            entries[entry.id] = entry
            nextPosition = max(nextPosition, entry.position + 1)
            scheduleAlert(entry)
        }
    }

    private func save(_ entry: Entry) throws {
        guard var directory, UUID(uuidString: entry.id) != nil else { return }
        let folder = directory.appending(path: entry.id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        try JSONEncoder().encode(entry).write(to: folder.appending(path: "post.json"), options: .atomic)
    }

    private func removeFromDisk(_ id: String) throws {
        guard let directory, UUID(uuidString: id) != nil else { return }
        do { try FileManager.default.removeItem(at: directory.appending(path: id, directoryHint: .isDirectory)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }
}
