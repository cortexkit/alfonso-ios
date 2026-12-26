import Foundation
import Observation

@MainActor @Observable
final class UserProfileStore {
    struct Computer: Sendable {
        let id: String
        let client: any ManagementClient

        func offers(_ method: String) async -> Bool {
            if let live = client as? FedManagementClient { return await live.offersProfileOperation(method) }
            return await client.isOperationAvailable(method)
        }
    }

    struct Pending {
        let edit: ProfileEdit
        let value: ProfileValue?
    }

    enum SaveResult: Equatable {
        case finished
        case refused(ProfileRefusal)
    }

    private(set) var profile: UserProfile?
    private(set) var pending: Pending?
    private(set) var offline = false
    private(set) var writer: Computer?
    private(set) var refreshing = false
    private(set) var hasRead = false
    private(set) var inventory: [ProfileScope]?
    @ObservationIgnored private var refreshAfterSave = false
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var inventoryTask: Task<Void, Never>?
    private let computers: () -> [Computer]
    private let permitsWrites: Bool

    static var shippedWritesEnabled: Bool {
        #if DEBUG || targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    init(computers: @escaping () -> [Computer], permitsWrites: Bool = UserProfileStore.shippedWritesEnabled) {
        self.computers = computers
        self.permitsWrites = permitsWrites
        AppStores.current.storesElsewhere.add(self)
    }

    /// The next person to sign in must not see the profile of the one before.
    func forgetAccount() {
        readTask?.cancel()
        profile = nil
        pending = nil
        writer = nil
        inventory = nil
        hasRead = false
        offline = false
    }

    var canEdit: Bool { writer != nil && !offline && pending == nil && !refreshing }
    var showsUnavailable: Bool { offline || (hasRead && writer == nil && !refreshing) }

    func value(for edit: ProfileEdit) -> ProfileValue? {
        if let pending, pending.edit == edit { return pending.value }
        return profile?.value(for: edit)
    }

    func refresh() {
        guard readTask == nil else { return }
        guard pending == nil else { refreshAfterSave = true; return }
        let sources = computers()
        refreshing = true
        writer = nil
        readTask = Task { [weak self] in
            guard let self else { return }
            await read(from: sources)
            refreshing = false
            readTask = nil
        }
    }

    func refreshInventory() {
        guard inventoryTask == nil else { return }
        let sources = computers()
        inventoryTask = Task { [weak self] in
            guard let self else { return }
            defer { inventoryTask = nil }
            for source in sources {
                guard await source.offers(FedOperation.userScopeInventory.rawValue),
                      let data = try? await source.client.call(method: FedOperation.userScopeInventory.rawValue, params: [:]),
                      let result = try? JSONDecoder().decode(ProfileInventory.self, from: data) else { continue }
                inventory = result.scopes
                return
            }
            inventory = nil
        }
    }

    private func read(from sources: [Computer]) async {
        let cached = profile
        let permitsWrites = permitsWrites
        await withTaskGroup(of: (Computer, UserProfile, Bool)?.self) { group in
            for source in sources {
                group.addTask {
                    guard let profile = try? await Self.read(source, cached: cached) else { return nil }
                    let canWrite = permitsWrites ? await source.offers(FedOperation.userSet.rawValue) : false
                    return (source, profile, canWrite)
                }
            }
            var received = false
            for await result in group {
                guard let (source, profile, canWrite) = result else { continue }
                if !received {
                    self.profile = profile
                    offline = false
                    received = true
                }
                if canWrite || !permitsWrites {
                    writer = canWrite ? source : nil
                    group.cancelAll()
                    break
                }
            }
            if !received {
                offline = true
            }
            hasRead = true
        }
    }

    private nonisolated static func read(_ source: Computer, cached: UserProfile?) async throws -> UserProfile {
        let params: [String: any Sendable] = cached.map { ["token": $0.token] } ?? [:]
        let body = try await source.client.call(method: FedOperation.userGet.rawValue, params: params)
        return try UserProfileReply.decode(body).profile(keeping: cached)
    }

    func save(_ edit: ProfileEdit, value: ProfileValue?) async -> SaveResult {
        guard canEdit, let writer, computers().contains(where: { $0.id == writer.id }) else {
            return .refused(.notSaved)
        }
        pending = Pending(edit: edit, value: value)
        defer {
            pending = nil
            if refreshAfterSave {
                refreshAfterSave = false
                refresh()
            }
        }
        guard await writer.offers(FedOperation.userSet.rawValue) else {
            self.writer = nil
            return .refused(.notSaved)
        }
        do {
            let reply = try await writer.client.callTracked(
                method: FedOperation.userSet.rawValue,
                params: edit.params(value: value, requestKey: UUID().uuidString.lowercased()))
            profile = try UserProfileReply.decode(reply.body).profile(keeping: nil)
            return .finished
        } catch {
            let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
            if let code = cause.managementCode {
                return .refused(ProfileRefusal(code: code, edit: edit, value: value))
            }
            if cause.provedNotSent { return .refused(.notSaved) }
            // Read the same computer without a token after an uncertain write.
            // An answer from another computer may not include the change yet.
            guard let settled = try? await Self.read(writer, cached: nil) else {
                offline = true
                self.writer = nil
                return .refused(.unconfirmed)
            }
            profile = settled
            return settled.holds(value, for: edit) ? .finished : .refused(.unconfirmed)
        }
    }
}
