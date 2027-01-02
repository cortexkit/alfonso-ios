import Foundation
import Observation

/// A chat's observable inputs for the transcript and its Chat detail gear.
/// The transcript reads `level`, `values` and `table`; navigation reads `gearEnabled`
/// and opens `makeSheet(agentName:)`. Opening a thread between two agents uses
/// `agentID`, not the chat's computer or session address.
@MainActor @Observable
final class ChatLevelWiring {
    @MainActor
    struct Stores {
        static var shared: Stores { AppStores.current.chatLevels }

        let table: ChatLevelsTable?
        let picks: ChatLevelStore?
        fileprivate let tuning: ChatLevelTuningStore?

        init(table: ChatLevelsTable?, defaults: UserDefaults = AppStores.current.settings,
             tuningFile: URL = ChatLevelTuningStore.defaultURL) {
            self.table = table
            picks = table.map { ChatLevelStore(defaults: defaults, table: $0) }
            tuning = table.map { ChatLevelTuningStore(table: $0, file: tuningFile, settings: defaults) }
        }
    }

    private(set) var agentID: String?
    private let suppliedLevelKey: ChatLevelStore.LevelKey?
    private let profile: UserProfileStore
    private let stores: Stores

    init(agentID: String?, levelKey: ChatLevelStore.LevelKey? = nil, profile: UserProfileStore, stores: Stores = .shared) {
        self.agentID = levelKey == .workerTranscripts ? nil : agentID.flatMap { $0.isEmpty ? nil : $0 }
        suppliedLevelKey = levelKey
        self.profile = profile
        self.stores = stores
    }

    var table: ChatLevelsTable? { stores.table }
    var levelKey: ChatLevelStore.LevelKey? { suppliedLevelKey ?? agentID.map(ChatLevelStore.LevelKey.agent) }
    var gearEnabled: Bool { levelKey != nil && table != nil }
    var level: String {
        stores.picks?.level(forKey: levelKey, computerSavviness: profile.profile?.user.computerSavviness) ?? "conversation"
    }
    var values: ChatLevelsTable.Values? { stores.tuning?.values(for: level) }
    var width: String? { stores.picks?.width(forKey: levelKey) }

    /// To be called as soon as the person sees the chat, and again when its level changes meanwhile.
    func keepLevel() { stores.picks?.keepLevel(forKey: levelKey, computerSavviness: profile.profile?.user.computerSavviness) }

    func resolveAgentID(_ id: String?) {
        // A worker's session does not become an agent chat if a directory
        // entry happens to name it. Peer threads still have no agent identity here.
        guard suppliedLevelKey != .workerTranscripts, agentID == nil, let id, !id.isEmpty else { return }
        agentID = id
    }

    func makeSheet(agentName: String) -> ChatDetailSheet? {
        guard let levelKey, let table, let picks = stores.picks, let tuning = stores.tuning else { return nil }
        return ChatDetailSheet(levelKey: levelKey, agentName: agentName, table: table,
            levelStore: picks, tuningStore: tuning, computerSavviness: { [profile] in
                profile.profile?.user.computerSavviness
            })
    }
}

#if DEBUG
extension ChatLevelWiring {
    static let fixtureTable: ChatLevelsTable = {
        guard let table = ChatLevelsTable.load() else { preconditionFailure("Missing bundled Chat Levels table") }
        return table
    }()

    /// Isolate the fixture's level and tuning from the reader's saved choices.
    /// Without a pick, an unidentified fixture shows Conversation and has no gear.
    static func fixture(level: String? = "everything", values: ChatLevelsTable.Values? = nil) -> ChatLevelWiring {
        let domain = "ChatLevelFixture.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let stores = Stores(table: fixtureTable, defaults: defaults, tuningFile: scratch.appendingPathComponent("tuning"))
        if let level { stores.picks?.pick(level, for: domain) }
        let wiring = ChatLevelWiring(agentID: level.map { _ in domain },
            profile: UserProfileStore(computers: { [] }), stores: stores)
        if let values { wiring.tuneFixture(values) }
        return wiring
    }

    func tuneFixture(_ values: ChatLevelsTable.Values) {
        _ = stores.tuning?.set(values, for: level)
    }
}
#endif
