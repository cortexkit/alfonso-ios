import Foundation
import OSLog
import SubcFed

struct ConfigurationPersona: Decodable, Equatable, Sendable {
    struct Source: Decodable, Equatable, Sendable {
        let kind: String
        let package: String?
        let version: String?
    }

    let title: String
    let source: Source?
}

enum ConfigurationWire {
    /// Service Connections, which lists and grants plugin access. Turning a plugin off goes to Approvals
    /// (`permissions.revoke`) naming this module and the row's `permission_id`.
    static let pluginModule = "plexus"
    static let pluginOperations: [FedOperation] = [.pluginAccessList, .pluginAccessPrepare, .pluginAccessGrant]
    static let abilityOperations: [FedOperation] = [
        .abilityAccessList, .abilityAccessChoices, .abilityAccessGrant, .abilityAccessRevoke
    ]
    static let moduleOverrides = [
        FedOperation.pluginAccessList.rawValue: pluginModule,
        FedOperation.pluginAccessPrepare.rawValue: pluginModule,
        FedOperation.pluginAccessGrant.rawValue: pluginModule,
        FedOperation.abilityAccessList.rawValue: "cerebellum",
        FedOperation.abilityAccessChoices.rawValue: "cerebellum",
        FedOperation.abilityAccessGrant.rawValue: "cerebellum",
        FedOperation.abilityAccessRevoke.rawValue: "cerebellum",
        FedOperation.projectGetPack.rawValue: "entorhinal",
    ]
    static let identityFree = Set((pluginOperations + abilityOperations + [
        .agentConfiguration, .agentConfigurationWatch, .agentConfigure, .workerRoles, .projectGetPack,
        // Approvals identifies the phone from the connection. Neither a permission
        // list nor a removal belongs to the chat that happens to be open.
        .permissionsListAll, .permissionsRevoke,
    ]).map(\.rawValue))

    // Configuration rows use snake_case fields; ability pick keys must stay as supplied; the plugin list's
    // `permission_id` is read under that spelling only, so a camelized copy can't pass for it. What a plugin's permission would be is read
    // by SignedKit, whose names are the wire's.
    static let verbatim: Set<String> = [
        FedOperation.agentConfiguration.rawValue, FedOperation.abilityAccessChoices.rawValue, FedOperation.pluginAccessList.rawValue,
        FedOperation.pluginAccessPrepare.rawValue,
    ]

    static func decodeOutcome(_ data: Data, method: String, decode: (Data, String) throws -> Data) throws -> Data {
        if abilityOperations.contains(where: { $0.rawValue == method }),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let code = object["outcome"] as? String, object["result"] == nil {
            // This revoke has already turned access off. Keep the receipt intact for both the live and recorded reply.
            if method == FedOperation.abilityAccessRevoke.rawValue, code == "save_unconfirmed" { return data }
            let message = code == "save_unconfirmed" ? ServiceNotice.read(object["message"]) ?? "" : "Browser and Computer Use refused."
            throw ManagementCallError(message: message, code: code,
                                      detail: ManagementCallError.decodeDetail(object["detail"]))
        }
        return try decode(data, method)
    }

    static func isUnconfirmedFlowChange(_ error: Error) -> Bool {
        guard error.managementCode == "flow_change_unconfirmed", case let .object(detail)? = error.managementDetail,
              case .boolean(true)? = detail["retryable"] else { return false }
        return true
    }

    struct Snapshot: Decodable, Equatable, Sendable {
        struct Persona: Decodable, Equatable, Sendable {
            let id: String
            let version: String?
        }

        struct Other: Decodable, Equatable, Sendable {
            let capabilities: [Capability]?
            /// Installed flows the persona doesn't declare that this Alfonso may add, built-in ones included.
            var flows: [Flow]? = nil
        }

        let revision: Int?
        let persona: Persona
        let capabilities: [Capability]
        let flows: [Flow]
        let skillInventory: SkillInventory?
        let other: Other?
        /// The tools that every Fonso has. They can't be changed here. Older computers and a persona's preview send none.
        let alwaysOn: [AlwaysOn]
        let autonomyLevel: Double?
        let supportsAutonomyLevel: Bool?

        /// The flows among `changes` that the computer turns on only as the one
        /// change of a request: those on neither the persona's nor the
        /// Fonso's own list yet. In a fixed order, so a second Save sends the
        /// same requests.
        func flowsTurnedOnAlone(among changes: [ItemKey: Change]) -> [ItemKey] {
            let declared = Set(flows.map(\.key))
            return (other?.flows ?? []).filter { !$0.checked && !declared.contains($0.key) && changes[$0.key]?.checked == true }
                .map(\.key).sorted { $0.id < $1.id }
        }

        private enum CodingKeys: String, CodingKey {
            case revision, persona, capabilities, flows, skillInventory, other, alwaysOn, autonomyLevel, supportsAutonomyLevel
        }

        init(revision: Int?, persona: Persona, capabilities: [Capability], flows: [Flow], other: Other?,
             skillInventory: SkillInventory? = nil, alwaysOn: [AlwaysOn] = [],
             autonomyLevel: Double? = nil, supportsAutonomyLevel: Bool? = nil) {
            self.revision = revision
            self.persona = persona
            self.capabilities = capabilities
            self.flows = flows
            self.skillInventory = skillInventory
            self.other = other
            self.alwaysOn = alwaysOn
            self.autonomyLevel = autonomyLevel
            self.supportsAutonomyLevel = supportsAutonomyLevel
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            revision = try values.decodeIfPresent(Int.self, forKey: .revision)
            persona = try values.decode(Persona.self, forKey: .persona)
            capabilities = try values.decode([Capability].self, forKey: .capabilities)
            flows = try values.decode([Flow].self, forKey: .flows)
            // An unreadable inventory disables only Skills, without falling back to `skills` or `other.skills`.
            skillInventory = try? values.decode(SkillInventory.self, forKey: .skillInventory)
            other = try values.decodeIfPresent(Other.self, forKey: .other)
            // Nothing here can be changed, so a list that can't be read only isn't shown.
            alwaysOn = (try? values.decode([AlwaysOn].self, forKey: .alwaysOn)) ?? []
            supportsAutonomyLevel = try values.decodeIfPresent(Bool.self, forKey: .supportsAutonomyLevel)
            if values.contains(.autonomyLevel) {
                if let level = try? values.decode(Double.self, forKey: .autonomyLevel),
                   level.isFinite, (0...1).contains(level) {
                    autonomyLevel = level
                } else {
                    autonomyLevel = nil
                    Logger(subsystem: "io.cortexkit.alfonso", category: "configuration")
                        .warning("Ignoring invalid autonomyLevel in agent.configuration.")
                }
            } else {
                autonomyLevel = nil
            }
        }

        var allCapabilities: [Capability] { capabilities + (other?.capabilities ?? []) }
        /// The persona's flows first, so a lookup by key finds the persona's row when both lists name one.
        var allFlows: [Flow] { flows + (other?.flows ?? []) }
    }

    struct AlwaysOn: Decodable, Equatable, Sendable {
        struct Tool: Decodable, Equatable, Sendable {
            let name: String
            /// Whether the chat has it. Nil before the chat has started.
            let in_chat: Bool?
        }

        let tag: String
        let title: String
        let summary: String?
        let tools: [Tool]

        /// The names of the tools that the Fonso can't call at the moment.
        var missing: [String] { tools.filter { $0.in_chat == false }.map(\.name) }
    }

    struct Capability: Decodable, Equatable, Sendable {
        struct Tool: Decodable, Equatable, Sendable {
            let name: String
            let unticked: Bool
        }

        let tag: String
        let title: String
        let summary: String?
        let checked: Bool
        let locked: Bool
        let need: String?
        let state: String
        let delivery: String
        let deliveries: [String]
        let served_by: String?
        let candidates: [String]
        let tools: [Tool]
        /// Each candidate's own tools, keyed by module id, so a Served by
        /// change can show the new module's tools before Save. A candidate
        /// whose tools the computer couldn't read has no entry, and computers
        /// from before this list send none.
        let candidate_tools: [String: [Tool]]?

        var key: ItemKey { .init(kind: .capability, id: tag) }

        /// The tools `module` would serve: today's tools for the serving
        /// module (or no change), else that candidate's own list. Nil when the
        /// computer doesn't list them, so nothing can be unticked there.
        func tools(servedBy module: String?) -> [Tool]? {
            guard let module, module != served_by else { return tools }
            return candidate_tools?[module]
        }
        var catalogUnavailable: Bool { state == "catalog_unavailable" }
        /// Whether the person may choose here at all. Its module can still be away for a moment.
        var isOffered: Bool { !locked && Need.isEditable(need) && Delivery(rawValue: delivery) != nil }
        var groupEditable: Bool { isOffered && (ItemState.isEditable(state) || catalogUnavailable) }
        var editable: Bool { groupEditable && !catalogUnavailable }
    }

    struct Flow: Decodable, Equatable, Sendable {
        struct Requires: Decodable, Equatable, Sendable { let modules: [String] }

        let package: String
        let title: String
        let purpose: String?
        let checked: Bool
        let locked: Bool
        let need: String?
        let state: String
        let runs: String?
        let requires: Requires?
        let templateID: String?
        let flowIDs: [String]?
        var canTurnOn: Bool? = nil
        var canTurnOff: Bool? = nil
        /// The package of the ability this automation comes with. It runs while that ability is on.
        var fromAbility: String? = nil

        private enum CodingKeys: String, CodingKey {
            case package, title, purpose, checked, locked, need, state, runs, requires
            case templateID = "template_id", flowIDs = "flow_ids"
            case canTurnOn = "can_turn_on", canTurnOff = "can_turn_off", fromAbility = "from_ability"
        }

        var key: ItemKey { .init(kind: .flow, id: package) }
        var mandatory: Bool { need == Need.mandatory.rawValue }
        // A flow switched off before it became mandatory can be turned back on.
        // Lock on the saved state, not the draft, so a tap can still be undone before Save.
        var switchLocked: Bool { locked || (mandatory && checked) }
        var editable: Bool {
            guard !switchLocked, mandatory || Need.isEditable(need) else { return false }
            // A served flow can still be unavailable, and a flow that needs
            // setup may be switched either way. Only older replies omit both.
            if canTurnOn == nil && canTurnOff == nil { return ItemState.isEditable(state) }
            return (checked ? canTurnOff : canTurnOn) == true
        }
    }

    struct SkillInventory: Decodable, Equatable, Sendable {
        struct UnavailableSource: Decodable, Equatable, Sendable {
            let kind: String
            let reasonCode: String
            var reason: ServiceNotice? = nil
        }

        let revision: String
        let unavailableSources: [UnavailableSource]
        let items: [Skill]

        private enum CodingKeys: String, CodingKey { case revision, unavailableSources, items }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            revision = try fields.decode(String.self, forKey: .revision)
            unavailableSources = try fields.decode([UnavailableSource].self, forKey: .unavailableSources)
            items = try fields.decode([Skill].self, forKey: .items)
            var seen = Set<ItemKey>()
            guard !revision.isEmpty, items.allSatisfy({ !$0.id.isEmpty && seen.insert($0.key).inserted }) else {
                throw DecodingError.dataCorruptedError(forKey: .items, in: fields, debugDescription: "Invalid skill inventory identity")
            }
        }

        func item(_ key: ItemKey) -> Skill? { items.first { $0.key == key } }

        static func sameRevision(_ lhs: String?, _ rhs: String?) -> Bool {
            guard let lhs, let rhs else { return lhs == nil && rhs == nil }
            return lhs.utf8.elementsEqual(rhs.utf8)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            sameRevision(lhs.revision, rhs.revision) && lhs.unavailableSources == rhs.unavailableSources
                && lhs.items.map(\.key) == rhs.items.map(\.key) && lhs.items == rhs.items
        }
    }

    struct Skill: Decodable, Equatable, Sendable {
        struct Source: Decodable, Equatable, Sendable {
            let kind: String
            let label: String
            let reference: String?
        }

        enum PinState: String {
            case absent, pending_add, present, pending_remove, unknown
        }

        let id: String
        let title: String
        let source: Source
        let personaNeed: String?
        let effective: SkillDelivery?
        let `default`: SkillDelivery
        let allowed: [SkillDelivery]
        let `override`: SkillDelivery?
        let reasonCode: String?
        let reason: ServiceNotice?
        private let pinState: String

        var key: ItemKey { .init(kind: .skill, id: id) }
        var runningPin: PinState { PinState(rawValue: pinState) ?? .unknown }
        /// Whether the person can't change the skill at all. Saved choices that disagree and a pin over the
        /// limit are theirs to settle; every other reason holds the skill, one this app doesn't know included.
        var locked: Bool {
            switch reasonCode {
            case nil, "conflicting_choices", "pin_limit": effective == nil || personaNeed == "mandatory" || choices.isEmpty
            default: true
            }
        }
        /// What the person may pick now.
        var offered: [SkillDelivery] { locked ? [] : choices }
        var canReset: Bool { !locked && override != nil }
        /// The saved pin is over the limit, so Search is in effect without being what the person saved.
        var pinOverLimit: Bool { reasonCode == "pin_limit" && override == .pinned && effective == .search }
        /// The choice in effect, where the person never settled on it and is asked to confirm it. It is already
        /// shown as picked, and a tap on a picked segment does nothing, so it needs a button of its own.
        var toConfirm: SkillDelivery? {
            guard pinOverLimit || choicesDisagree, let effective, offered.contains(effective) else { return nil }
            return effective
        }
        private var choicesDisagree: Bool { reasonCode == "conflicting_choices" }
        /// A skill over the limit never takes Pinned, even if the row lists it.
        private var choices: [SkillDelivery] { reasonCode == "pin_limit" ? allowed.filter { $0 != .pinned } : allowed }

        func permits(_ delivery: String) -> Bool {
            if delivery == "default" { return canReset }
            return SkillDelivery(rawValue: delivery).map(offered.contains) ?? false
        }

        /// While older saved choices disagree, none of them counts as saved: any pick settles the matter.
        func hasSaved(_ delivery: String) -> Bool {
            if delivery == "default" { return override == nil }
            return override?.rawValue == delivery && !choicesDisagree
        }

        /// Whether picking `delivery` would save something, while `pending` waits for Save.
        func changes(with delivery: String, pending: String?) -> Bool {
            if choicesDisagree || delivery == "default" { return true }
            if hasSaved(delivery) { return false }
            guard delivery == effective?.rawValue else { return true }
            // It follows its default to this choice already, or it's the picked one with nothing waiting.
            return override != nil && (pending != nil || pinOverLimit)
        }
    }

    enum Need: String {
        case mandatory, recommended, optional

        static func isEditable(_ raw: String?) -> Bool {
            guard let raw else { return true }
            return Self(rawValue: raw).map { $0 != .mandatory } == true
        }
    }

    enum ItemState: String {
        case on, off, served, started, provider_missing, provider_down, refused

        static func isEditable(_ raw: String) -> Bool {
            switch Self(rawValue: raw) {
            case .on, .off, .served, .started: true
            case .provider_missing, .provider_down, .refused, nil: false
            }
        }
    }

    enum Delivery: String, CaseIterable {
        case direct, pinned, search
    }

    enum SkillDelivery: String, Decodable, CaseIterable, Sendable {
        case off, search, pinned
    }

    struct ItemKey: Hashable, Sendable {
        enum Kind: String, Sendable { case capability, flow, skill }
        let kind: Kind
        let id: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.kind == rhs.kind else { return false }
            return lhs.kind == .skill ? lhs.id.utf8.elementsEqual(rhs.id.utf8) : lhs.id == rhs.id
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(kind)
            if kind == .skill { hasher.combine(Array(id.utf8)) } else { hasher.combine(id) }
        }
    }

    struct Change: Equatable, Sendable {
        var checked: Bool?
        var delivery: String?
        var servedBy: String?
        var untickedTools: [String]?

        var hasToolDetails: Bool { delivery != nil || servedBy != nil || untickedTools != nil }
        var isEmpty: Bool { checked == nil && !hasToolDetails }

        static func autonomyParams(level: Double?) -> [String: any Sendable] {
            ["kind": "autonomy", "level": level.map { $0 as any Sendable } ?? NSNull()]
        }

        func params(for key: ItemKey) -> [String: any Sendable] {
            var value: [String: any Sendable] = ["id": key.id, "kind": key.kind.rawValue]
            if let delivery { value["delivery"] = delivery }
            if key.kind == .skill { return value }
            if let checked { value["checked"] = checked }
            if let servedBy { value["served_by"] = servedBy }
            // With a new `served_by`, the computer checks these names against
            // the new module's tools in the same write.
            if let untickedTools { value["unticked_tools"] = untickedTools }
            return value
        }
    }

    struct Revision: Decodable, Equatable, Sendable { let revision: Int }
    struct WatchHint: Decodable, Sendable { let agentId: String }

    struct MemoryPack: Decodable, Equatable, Sendable {
        let name: String
        let version: String?
        var detail: String { [name, version].compactMap { $0 }.joined(separator: " ") }
    }

    struct ProjectPack: Decodable, Sendable {
        struct Status: Decodable, Equatable, Sendable {
            let state: String?
            let blocked: Bool?
        }

        let state: String
        let pack: MemoryPack?
        let projectID: String?
        let local: Bool?
        let status: Status?

        private enum CodingKeys: String, CodingKey {
            case state, pack, local, status
            case projectID = "projectId"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            state = try fields.decode(String.self, forKey: .state)
            pack = try fields.decodeIfPresent(MemoryPack.self, forKey: .pack)
            // Setup only uses state and pack. Malformed diagnostics must not hide either.
            projectID = try? fields.decode(String.self, forKey: .projectID)
            local = try? fields.decode(Bool.self, forKey: .local)
            status = try? fields.decode(Status.self, forKey: .status)
        }
    }

    struct ContextPack: Decodable, Sendable {
        struct Row: Decodable, Sendable { let memory_packs: Packs? }
        struct Packs: Decodable, Sendable { let project: Selection? }
        struct Selection: Decodable, Sendable {
            let state: String
            let name: String?
            let version: String?
        }
        let row: Row?
        let state: String
    }

    struct WorkerRoles: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            let contract: String
            let source: String?
            let role: Role?
            let state: String
            let reason: String?
        }

        enum Role: Decodable, Sendable {
            case builtin
            case catalog(package: String, version: String)
            case unknown

            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if (try? value.decode(String.self)) == "builtin" { self = .builtin }
                else if let pack = try? value.decode(Package.self) { self = .catalog(package: pack.package, version: pack.version) }
                else { self = .unknown }
            }

            private struct Package: Decodable {
                let package: String
                let version: String
            }
        }

        let contracts: [Entry]
    }

    /// One installed plugin and this Alfonso's access to it.
    ///
    /// `permissionID` is Service Connections' opaque handle for all of this Alfonso's current grants on the
    /// plugin, kept exactly as served. It is the only thing Turn off may name, and it is compared by its bytes:
    /// Swift's `==` treats differently encoded but equivalent text as equal.
    struct Plugin: Equatable, Sendable {
        enum Problem: Equatable, Sendable {
            /// `permission_id` was empty or not text, or another spelling of it disagreed.
            case unreadableID
            /// The list named the package more than once, so neither row can be trusted.
            case duplicate
            /// Another package's row carries the same `permission_id` bytes, so it names neither plugin alone.
            case sharedID
            /// The row names a package but its package is empty or its state isn't text.
            case unreadableRow
        }

        let package: String
        let state: String
        var permissionID: String? = nil
        var problem: Problem? = nil
        var title: String? = nil
        /// The permission counts on all computers that it names, and turning it off ends it on all of them.
        var shared = false

        /// The handle Turn off sends: only a lone granted row with a readable ID has one.
        var revokeTarget: String? { state == AccessState.granted.rawValue && problem == nil ? permissionID : nil }

        /// Only this shape shows every grant is gone. A leftover ID beside `none` can't run anything, but its
        /// Permissions row still exists.
        var fullyRemoved: Bool { state == AccessState.none.rawValue && problem == nil && permissionID == nil }

        static func sameID(_ lhs: String?, _ rhs: String?) -> Bool {
            guard let lhs, let rhs else { return lhs == nil && rhs == nil }
            return lhs.utf8.elementsEqual(rhs.utf8)
        }

        /// A title change needs a fresh review even if the package and permission ID stayed the same, and so does a change of where the
        /// permission counts.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.package == rhs.package && lhs.state == rhs.state && lhs.problem == rhs.problem
                && lhs.title == rhs.title && lhs.shared == rhs.shared && sameID(lhs.permissionID, rhs.permissionID)
        }
    }

    /// The plugin list, read row by row so that one bad row costs only itself and the rows it could be
    /// confused with. `unreadableRows` counts rows with no package at all: such a row could be another copy of
    /// any package, so while there is one the list can't show that a package's grants are all gone.
    struct Plugins: Decodable, Sendable {
        let plugins: [Plugin]
        let unreadableRows: Int

        private enum Key: String, CodingKey { case plugins }

        init(plugins: [Plugin], unreadableRows: Int = 0) {
            self.plugins = plugins
            self.unreadableRows = unreadableRows
        }

        init(from decoder: Decoder) throws {
            let rows = try decoder.container(keyedBy: Key.self).decode([PluginRow].self, forKey: .plugins)
            let read = rows.compactMap { row in row.plugin.map { ($0, row.servedID) } }
            // Packages are compared with `==` on purpose: two spellings that Swift treats as one package would
            // share one draft entry, so both rows are held back. IDs are compared by their bytes.
            var packages: [String: Int] = [:]
            var ids: [[UInt8]: Int] = [:]
            for row in rows {
                if let package = row.plugin?.package { packages[package, default: 0] += 1 }
                // A permission ID on a row without a package still makes that ID ambiguous.
                if let id = row.servedID { ids[Array(id.utf8), default: 0] += 1 }
            }
            plugins = read.map { row, id in
                var row = row
                if packages[row.package, default: 0] > 1 {
                    row.problem = .duplicate
                    row.permissionID = nil
                } else if let id, ids[Array(id.utf8), default: 0] > 1 {
                    row.problem = .sharedID
                    row.permissionID = nil
                }
                return row
            }
            unreadableRows = rows.count - read.count
        }
    }

    private struct PluginRow: Decodable {
        private enum Key: String, CodingKey {
            case package, state, title, shared
            case permissionID = "permission_id"
            case camelizedID = "permissionId"
        }

        private enum Field {
            case absent, text(String), unreadable
        }

        let plugin: Plugin?
        /// The nonempty `permission_id` text as served, even on a row that can't be used, so that another
        /// package's row carrying the same bytes is caught.
        let servedID: String?

        init(from decoder: Decoder) {
            guard let row = try? decoder.container(keyedBy: Key.self) else {
                plugin = nil
                servedID = nil
                return
            }
            var id: String?
            var problem: Plugin.Problem?
            switch Self.field(row, .permissionID) {
            case .absent: break
            case .text(let value) where !value.isEmpty: id = value
            case .text, .unreadable: problem = .unreadableID
            }
            switch Self.field(row, .camelizedID) {
            case .absent: break
            case .text(let value) where id.map({ Plugin.sameID($0, value) }) == true: break
            case .text, .unreadable: problem = .unreadableID
            }
            servedID = id
            guard let package = try? row.decode(String.self, forKey: .package) else {
                plugin = nil
                return
            }
            let state = try? row.decode(String.self, forKey: .state)
            if package.isEmpty || state == nil { problem = .unreadableRow }
            let title = try? row.decode(String.self, forKey: .title).trimmingCharacters(in: .whitespacesAndNewlines)
            plugin = Plugin(package: package, state: state ?? "", permissionID: problem == nil ? id : nil,
                            problem: problem, title: title?.isEmpty == false ? title : nil,
                            shared: (try? row.decode(Bool.self, forKey: .shared)) ?? false)
        }

        private static func field(_ row: KeyedDecodingContainer<Key>, _ key: Key) -> Field {
            guard row.contains(key) else { return .absent }
            return (try? row.decode(String.self, forKey: key)).map(Field.text) ?? .unreadable
        }
    }

    struct Ability: Decodable, Equatable, Sendable {
        let ability: String
        let acts: Bool
        var state: String
        let title: String
        let version: String
        let unavailable: String?
        var withdrawal: String? = nil
        var message: ServiceNotice? = nil
        var changes: Bool? = nil

        var revocation: AbilityRevocation? {
            guard state == AccessState.none.rawValue else { return nil }
            return withdrawal == "unconfirmed" ? .unconfirmed(message) : .confirmed
        }
    }

    struct Abilities: Decodable, Sendable {
        let abilities: [Ability]

        /// How many abilities one grant request may turn on. Nil when the computer takes only one per request.
        let grantBatchLimit: Int?

        private enum Key: String, CodingKey { case abilities, grantItems }
        private struct GrantItems: Decodable { let max: Int }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            abilities = try fields.decode([Ability].self, forKey: .abilities)
            let limit = try? fields.decode(GrantItems.self, forKey: .grantItems).max
            grantBatchLimit = limit.flatMap { $0 > 0 ? $0 : nil }
        }
    }
    struct Access: Decodable, Sendable {
        let state: String
        var changes: Bool? = nil
    }

    enum AbilityRevocation: Decodable, Equatable, Sendable {
        case confirmed
        case unconfirmed(ServiceNotice?)

        private enum CodingKeys: String, CodingKey { case outcome, message, state }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if try values.decodeIfPresent(String.self, forKey: .outcome) == "save_unconfirmed" {
                self = .unconfirmed(try? values.decode(ServiceNotice.self, forKey: .message))
            } else if try values.decode(String.self, forKey: .state) == AccessState.none.rawValue {
                self = .confirmed
            } else {
                throw DecodingError.dataCorruptedError(forKey: .state, in: values, debugDescription: "Ability was not off")
            }
        }
    }

    /// The answer to one request that turns on several abilities. The computer saves all of them or none.
    struct AbilityGrantBatch: Decodable, Sendable {
        /// The body wasn't exactly the requested abilities, in order, each granted.
        struct MalformedReply: Error {}

        /// What the confirmation rests on. An item may say more about what was saved, but never refuse it.
        private struct Item: Decodable, Equatable {
            let ability: String
            let state: String
            let changes: Bool?
            var refusal: Refusal?
            struct Refusal: Decodable, Equatable {}
        }

        private let items: [Item]

        static func confirm(_ body: Data, granted grants: [ConfigurationClient.AbilityGrant]) throws -> [Access] {
            guard let reply = try? JSONDecoder().decode(Self.self, from: body),
                  reply.items.count == grants.count,
                  zip(reply.items, grants).allSatisfy({ item, grant in
                      item.ability == grant.id && item.state == AccessState.granted.rawValue && item.refusal == nil
                          && (grant.changes == nil || item.changes != nil)
                  })
            else { throw MalformedReply() }
            return reply.items.map { Access(state: $0.state, changes: $0.changes) }
        }

        /// How many of the requested abilities fit into one save, when the computer refused because the text of
        /// its check can't name them all. This can be fewer than the list's own limit.
        static func limit(_ error: Error, requested: Int) -> Int? {
            guard error.managementCode == "invalid_request", case let .object(detail)? = error.managementDetail,
                  case .string("/items")? = detail["field"], case let .integer(limit)? = detail["max"],
                  limit > 0, limit < requested else { return nil }
            return Int(limit)
        }

        /// The abilities a refusal names, in request order: none when it covers the request as a whole, and nil
        /// when the names can't be right for this request.
        static func refused(_ error: Error, requested: [String]) -> [String]? {
            guard case let .object(detail)? = error.managementDetail else { return [] }
            if detail["ability"] == nil, detail["abilities"] == nil { return [] }
            guard case let .string(first)? = detail["ability"], requested.contains(first) else { return nil }
            guard let several = detail["abilities"] else { return [first] }
            guard case let .array(values) = several else { return nil }
            let ids = values.compactMap { value -> String? in
                if case let .string(id) = value { return id }
                return nil
            }
            guard ids.count == values.count, ids.first == first,
                  ids == requested.filter(ids.contains) else { return nil }
            return ids
        }
    }

    enum AccessState: String { case granted, none }

    struct Choices: Decodable, Equatable, Sendable {
        struct Section: Decodable, Equatable, Sendable {
            struct Option: Decodable, Equatable, Sendable {
                let id: String
                /// Says everything that a tick allows, also for an app that doesn't read `name`, `in` and `stays_out`.
                let label: String
                let detail: String?
                /// What to show where the place in the list says the rest.
                let name: String?
                /// The id of the option that this one lies in, as a mailbox in its account.
                let within: String?
                /// A tick on that one doesn't mean this one.
                let stays_out: Bool?
                /// How many that lie in this one aren't in the list, because it would be too long.
                let more: Int?

                private enum CodingKeys: String, CodingKey { case id, label, detail, name, within = "in", stays_out, more }
            }

            let key: String
            let label: String
            let item_noun: String
            let min: Int
            let max: Int
            let options: [Option]
            let `default`: [String]?
            let exclusive: [String]?
            let searchable: Bool?
            /// The computer's words for a section with nothing of its own to pick, such as "No chats yet."
            let empty: String?
            /// The person types what this section is about. `options` then has only what is saved, for apps without this field.
            var input: Input?

            struct Input: Decodable, Equatable, Sendable {
                let kind: String
                let hint: String?

                /// The app has a field for it.
                var isEmailAddress: Bool { kind == "email" }
            }
        }

        /// Why what the ability reads isn't there now.
        struct SourceState: Decodable, Equatable, Sendable { let reason: String }

        let reach_digest: String
        let sections: [Section]
        let picks: [String: [String]]?
        var source_state: SourceState?
    }
}
