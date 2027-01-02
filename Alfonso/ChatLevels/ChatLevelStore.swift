import Foundation
import Observation

/// A chat's level follows its agent between computers and runners. Worker transcripts share one of their own.
@MainActor
@Observable
final class ChatLevelStore {
    enum LevelKey: Equatable {
        case agent(String)
        case workerTranscripts
    }

    private struct Detail: Codable, Sendable {
        var level: String?
        var width: String?
    }

    private static let agentKey = "chatLevels.agentDetails"
    // Store the worker pick outside the agent dictionary: agent IDs come from
    // the computer, so no string inside that dictionary is safely reserved.
    private static let workerKey = "chatLevels.workerTranscriptDetail"
    /// Writes picks out in order, off the main thread: encoding and writing
    /// them took 3 ms of the level change they belong to.
    private static let saving = DispatchQueue(label: "io.cortexkit.alfonso.chat-level-picks")
    private let defaults: UserDefaults
    private let levelIDs: Set<String>
    private let widthIDs: Set<String>
    private let defaultWidthID: String
    private var details: [String: Detail]
    private var workerDetail: Detail?

    init(defaults: UserDefaults = AppStores.current.settings, table: ChatLevelsTable) {
        self.defaults = defaults
        levelIDs = Set(table.levels.map(\.id))
        widthIDs = Set(table.widths.map(\.id))
        defaultWidthID = table.defaultWidth.id
        // A store opened after picks were made reads them: the saves queued
        // before it are written first.
        Self.saving.sync {}
        details = defaults.data(forKey: Self.agentKey).flatMap {
            try? JSONDecoder().decode([String: Detail].self, from: $0)
        } ?? [:]
        workerDetail = defaults.data(forKey: Self.workerKey).flatMap {
            try? JSONDecoder().decode(Detail.self, from: $0)
        }
    }

    func level(for agentID: String?, computerSavviness: Int?) -> String {
        level(forKey: agentID.map(LevelKey.agent), computerSavviness: computerSavviness)
    }

    func level(forKey key: LevelKey?, computerSavviness: Int?) -> String {
        if let picked = detail(for: key)?.level, levelIDs.contains(picked) {
            return picked
        }
        // Nobody has seen this chat yet, so it still takes what the person has said of themselves now.
        switch computerSavviness {
        case 2: return "activity"
        case 3: return "everything"
        default: return "conversation"
        }
    }

    /// The person sees the chat. How technical they are sets its level only this once, so a later change of that touches no chat they know.
    /// As long as it isn't known, nothing is kept.
    func keepLevel(forKey key: LevelKey?, computerSavviness: Int?) {
        guard let key, computerSavviness != nil else { return }
        pick(level(forKey: key, computerSavviness: computerSavviness), forKey: key)
    }

    func pick(_ level: String, for agentID: String) {
        pick(level, forKey: .agent(agentID))
    }

    func pick(_ level: String, forKey key: LevelKey) {
        guard levelIDs.contains(level), detail(for: key)?.level != level else { return }
        update(key) { $0.level = level }
    }

    func width(for agentID: String?) -> String {
        width(forKey: agentID.map(LevelKey.agent))
    }

    func width(forKey key: LevelKey?) -> String {
        guard let width = detail(for: key)?.width, widthIDs.contains(width) else {
            return defaultWidthID
        }
        return width
    }

    func setWidth(_ width: String, for agentID: String) {
        setWidth(width, forKey: .agent(agentID))
    }

    func setWidth(_ width: String, forKey key: LevelKey) {
        guard widthIDs.contains(width), self.width(forKey: key) != width else { return }
        update(key) { $0.width = width == defaultWidthID ? nil : width }
    }

    /// Forgets the picks kept under Fonsos' ids. The pick for worker chats names
    /// nobody and stays.
    func forgetAgents() {
        details = [:]
        // Behind the saves already waiting, so that none of them writes later.
        Self.saving.sync { defaults.removeObject(forKey: Self.agentKey) }
    }

    private func detail(for key: LevelKey?) -> Detail? {
        guard let key else { return nil }
        switch key {
        case .agent(let id): return details[id]
        case .workerTranscripts: return workerDetail
        }
    }

    private func update(_ key: LevelKey, _ change: (inout Detail) -> Void) {
        var detail = detail(for: key) ?? Detail()
        change(&detail)
        let saved = detail.level == nil && detail.width == nil ? nil : detail
        switch key {
        case .agent(let id):
            guard !id.isEmpty else { return }
            details[id] = saved
            save(details, forKey: Self.agentKey)
        case .workerTranscripts:
            workerDetail = saved
            save(saved, forKey: Self.workerKey)
        }
    }

    private func save<Value: Encodable & Sendable>(_ value: Value?, forKey key: String) {
        let defaults = defaults
        Self.saving.async {
            guard let value else { defaults.removeObject(forKey: key); return }
            guard let data = try? JSONEncoder().encode(value) else { return }
            defaults.set(data, forKey: key)
        }
    }
}
