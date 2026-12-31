import Foundation

@MainActor
final class ConfigurationModel {
    typealias Wire = ConfigurationWire
    typealias Client = ConfigurationClient

    struct Agent: Sendable {
        let id: String
        let name: String
        var persona: String?
        let computer: String?
        let elsewhere: Bool
        var projectID: String? = nil
        var chat: ChatReference? = nil
        var residenceEpoch: Int64? = nil
        /// The names of the other Fonsos by their id, for a refusal that is about one of them.
        var others: [String: String] = [:]
    }

    struct TargetBinding {
        private let agentID: String
        private let management: any ManagementClient
        private let computerID: String?
        private let epoch: Int64?

        init(_ client: Client, _ agent: Agent) {
            agentID = agent.id
            management = client.management
            computerID = management.computerID
            epoch = agent.residenceEpoch
        }

        func matches(_ target: (Client, Agent)?) -> Bool {
            guard let (client, agent) = target, agent.id == agentID, client.management.computerID == computerID,
                  agent.residenceEpoch == epoch else { return false }
            let current = client.management
            if type(of: management) is AnyObject.Type || type(of: current) is AnyObject.Type {
                return (management as AnyObject) === (current as AnyObject)
            }
            return true
        }
    }

    struct ChatReference: Sendable {
        let runner: String
        let harness: String
        let session: String
    }

    enum Memory {
        case pack(Wire.MemoryPack), builtIn, unread, failed, unresolved, notInUse, noProject
    }

    let client: Client?
    let agent: Agent?
    let previewTitle: String?
    let previewName: String?
    private(set) var snapshot: Wire.Snapshot?
    private var skillInventoryNeedsRead = false
    var skillInventory: Wire.SkillInventory? { moving || skillInventoryNeedsRead ? nil : snapshot?.skillInventory }
    private(set) var plugins: [Wire.Plugin]?
    private(set) var workers: [Wire.WorkerRoles.Entry]?
    private(set) var memoryState: Memory = .unread
    private(set) var abilities: [Wire.Ability]?
    /// The computer's flow templates by name, from the same `flow.templates` read as the purposes, so the Flows
    /// tab names on-demand copies without reading the templates a second time.
    private(set) var flowTemplates: [String: FlowTemplate] = [:]
    private(set) var draft = ConfigurationDraft()
    private(set) var lastRead: Date?
    private(set) var unreachable = false
    /// Why nothing can be changed on this page any more: the Fonso is moving, or runs on another computer.
    private(set) var moveNotice: String?
    var moving: Bool { moveNotice != nil }
    private(set) var saving = false
    private(set) var checking = false
    private var statusLine: String?
    private var abilityGrantLimitRefused = false
    var status: String? {
        get {
            if abilityGrantLimitRefused, let limit = exceededAbilityGrantLimit {
                return ConfigurationWords.abilityGrantLimit(limit)
            }
            return unconfirmedFlowRequest == nil ? statusLine : ConfigurationWords.flowUnconfirmed
        }
        set {
            statusLine = newValue
            abilityGrantLimitRefused = false
        }
    }
    var onChange: (() -> Void)?
    var onChildChange: (() -> Void)?
    var nameClash: ConfigurationNameClash? { snapshot.flatMap { .find(in: $0, draft: draft) } }
    var computer: String {
        guard let name = agent?.computer, !name.isEmpty else { return HiringWords.unnamedComputer }
        return name
    }
    var readOnly: Bool { agent == nil }
    var title: String { String(localized: .Configuration.makeupTitle(name: agent?.name ?? previewName)) }
    var subtitle: String? {
        if let previewTitle { return String(localized: .Configuration.makeupPersonaPreview(persona: previewTitle)) }
        return agent?.persona.map { String(localized: .Configuration.makeupPersonaLine(persona: $0)) }
    }

    private(set) var expandedAbility: String?
    /// Abilities that one refused save says have new choices. Each needs choosing again, so all of them stay
    /// open together until they are saved, switched or closed.
    private var changedChoices = Set<String>()
    private(set) var choicesLoading: String?
    private(set) var abilityEdits: [String: ConfigurationAbilityEdit] = [:]
    /// What the last tap in an ability's list means beyond the ticks, by the ability, with the list's key.
    private var pickNotes: [String: (section: String, words: String)] = [:]
    var pluginErrors: [String: String] = [:]
    private(set) var abilityErrors: [String: String] = [:]
    /// The abilities whose last save was refused for what the person had typed.
    private var refusedTexts = Set<String>()
    private(set) var recheckingAbility: String?
    private var abilityMutationVersion = 0
    private var startingAbility: String?
    private var choiceTask: Task<Void, Never>?
    private var grantedChoicesTasks: [String: Task<Void, Never>] = [:]
    private var readTask: Task<Void, Never>?
    private var configurationReadTicket = 0
    private var stopped = false
    private var targetInvalidated = false
    private let matchesOriginalTarget: (() -> Bool)?
    private var deferredRead = false
    private var latestRequest: Client.Configure?
    private var unconfirmedFlowRequest: Client.Configure?
    /// Finds out what became of a change whose answer is lost. It only reads. True once that's known.
    private(set) var pendingCheck: (() async -> Bool)? {
        didSet { if pendingCheck == nil { sentChanges = nil } }
    }
    /// Takes out of a draft what `pendingCheck` is about.
    private var sentChanges: ((inout ConfigurationDraft) -> Void)?
    private var pendingCheckTask: Task<Void, Never>?
    private let pendingCheckPause: @Sendable () async throws -> Void
    private(set) var savedPicks: [String: [String: [String]]] = [:]
    /// Plugin Turn offs that were sent and aren't settled, by package (see `ConfigurationPluginRemoval`).
    private(set) var pluginRemovals: [String: ConfigurationPluginRemoval] = [:]
    /// Whether paced plugin rechecks are scheduled.
    var isRecheckingPlugins: Bool { pluginRecheckTask != nil }
    /// Plugin reads are numbered so that one finishing late, or one started before a Save, can't replace a
    /// newer answer, whether it succeeded or failed.
    private var pluginReadTicket = 0
    private var appliedPluginRead = 0
    private var pluginReadFloor = 0
    /// A grant answered with its state only, and no list has been read since to supply the row's ID.
    private var pluginListNeeded = false
    private var pluginRecheckTask: Task<Void, Never>?
    private var pluginRecheckRun = 0
    /// Numbers each Turn off sent, so read-backs are matched to their own send.
    private var pluginRemovalSerial = 0
    /// Raised by every Save and by leaving the page, so a recheck still waiting on a read from before then
    /// drops what that read says.
    private var pluginRecheckEpoch = 0
    /// How long Save waits for the transport's record of a lost Turn off answer before leaving it to the
    /// paced rechecks, so the page doesn't stay locked while it waits.
    static let immediateRevokeLookup: Duration = .seconds(2)
    private let pluginRecheckPause: @Sendable (Int) async throws -> Void
    let signingPhone: PluginSigning.Phone
    /// Shows the sheet on which plugins are signed. False if the page isn't there to show it.
    var showSigning: ((PluginSigning) -> Bool)?
    /// Signed permissions that the computer hasn't taken yet, by package. They're never saved, and go with the page.
    var signedPlugins: [String: SignedPlugin] = [:]
    /// Plugins of this Save whose signed permission doesn't count any more, and why.
    var outdatedPlugins: [String: String] = [:]
    /// Plugins that the person has seen in this Save as counting on all of their computers.
    var sharedPlugins = Set<String>()
    /// Asked by the transport right before a signed permission goes out.
    var pluginRowWatch: PluginRowWatch?

    init(client: Client, agent: Agent, snapshot: Wire.Snapshot? = nil,
         currentTarget: (() -> (Client, Agent)?)? = nil,
         pluginRecheckPause: @escaping @Sendable (Int) async throws -> Void = ConfigurationModel.pacedPluginRecheck,
         signingPhone: PluginSigning.Phone = .init(),
         pendingCheckPause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(15)) }) {
        self.client = client
        self.agent = agent
        self.snapshot = snapshot
        let binding = TargetBinding(client, agent)
        matchesOriginalTarget = currentTarget.map { target in { binding.matches(target()) } }
        self.pluginRecheckPause = pluginRecheckPause
        self.signingPhone = signingPhone
        self.pendingCheckPause = pendingCheckPause
        lastRead = snapshot == nil ? nil : .now
        previewTitle = nil
        previewName = nil
    }

    init(preview: Wire.Snapshot, personaTitle: String, name: String? = nil) {
        client = nil
        agent = nil
        snapshot = preview
        previewTitle = personaTitle
        previewName = name
        matchesOriginalTarget = nil
        pluginRecheckPause = Self.pacedPluginRecheck
        signingPhone = .init()
        pendingCheckPause = {}
    }

    /// The wait before each read-only recheck of an unsettled plugin switch, growing to half a minute.
    nonisolated static func pacedPluginRecheck(_ attempt: Int) async throws {
        try await Task.sleep(for: .seconds([2, 5, 10, 20, 30][min(max(attempt, 0), 4)]))
    }

    deinit {
        readTask?.cancel()
        choiceTask?.cancel()
        pluginRecheckTask?.cancel()
        pendingCheckTask?.cancel()
        for task in grantedChoicesTasks.values { task.cancel() }
    }

    func start() {
        stopped = false
        guard targetIsCurrent() else { return }
        ensurePluginRechecks()
        ensurePendingChecks()
        guard readTask == nil, let client, let agent else { return }
        readTask = Task { [weak self] in
            await self?.refresh()
            while self?.targetIsCurrent() == true {
                if let watch = try? await client.watch(agent.id) {
                    for await event in watch.events {
                        guard !Task.isCancelled, self != nil else { break }
                        guard case let .notice(data) = event else { break }
                        let hint: Wire.WatchHint? = try? Client.decode(data)
                        if hint?.agentId == agent.id { await self?.refresh() }
                    }
                    await watch.cancel()
                }
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
                guard self != nil else { break }
                await self?.refresh()
            }
        }
    }

    func stop() {
        stopped = true
        configurationReadTicket += 1
        readTask?.cancel()
        readTask = nil
        pluginRecheckTask?.cancel()
        pluginRecheckTask = nil
        pluginRecheckEpoch += 1
        pluginReadFloor = pluginReadTicket
        pendingCheckTask?.cancel()
        pendingCheckTask = nil
        signedPlugins = [:]
        pluginRowWatch?.end()
        for task in grantedChoicesTasks.values { task.cancel() }
        grantedChoicesTasks.removeAll()
    }

    func refresh() async {
        guard let client, let agent, targetIsCurrent() else { return }
        if saving { deferredRead = true; return }
        if pendingCheck != nil { await checkAgain(); return }
        await readConfiguration(client, agent)
        guard targetIsCurrent(), !saving, !agent.elsewhere else { return }
        let pluginTicket = takePluginTicket()
        let abilityReadVersion = abilityMutationVersion
        async let pluginRead = try? client.plugins(agent.id)
        async let abilityRead = try? client.abilityList(agent.id)
        async let templateRead = try? client.management.flowTemplates()
        async let workerRead = try? client.workerRoles(agent.id)
        async let memoryRead = readMemory(client, agent)
        let (pluginList, abilityList, templateList, roleList, memory) = await (pluginRead, abilityRead, templateRead, workerRead, memoryRead)
        guard targetIsCurrent() else { return }
        if saving { deferredRead = true; return }
        applyPlugins(pluginList, ticket: pluginTicket)
        if let roleList { workers = roleList }
        memoryState = memory
        // A list started before a save or recheck may still show the old access state.
        if abilityReadVersion == abilityMutationVersion {
            abilityGrantBatchLimit = abilityList?.grantBatchLimit
            abilityAvailable = abilityList != nil
        }
        if abilityReadVersion == abilityMutationVersion, let abilityList = abilityList?.abilities {
            abilities = abilityList
            let installed = Set(abilityList.map(\.ability))
            draft.abilities = draft.abilities.filter { installed.contains($0.key) }
            for ability in abilityList where ability.unavailable != nil {
                let id = ability.ability
                if draft.abilities[id]?.on == true { draft.abilities[id] = nil }
                if let edit = abilityEdits[id] {
                    abilityEdits[id] = .init(choices: edit.choices, picks: savedPicks[id] ?? edit.choices.picks ?? [:])
                }
                if expandedAbility == id { closeChoices() }
                changedChoices.remove(id)
            }
            for ability in abilityList {
                let id = ability.ability
                if let change = draft.abilities[id], change.on, let edit = abilityEdits[id],
                   ability.changes != nil || change.changes != nil {
                    recordAbilityDraft(edit, of: ability, changes: change.changes)
                }
            }
            for ability in abilityList where ability.state == "granted" { readGrantedChoices(ability, client, agent) }
        }
        if let templateList {
            flowTemplates = Dictionary(templateList.templates.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        }
        onChange?()
    }

    func targetIsCurrent() -> Bool {
        guard !Task.isCancelled, !stopped, !targetInvalidated else { return false }
        guard matchesOriginalTarget?() != false else { invalidateTarget(); return false }
        return true
    }

    /// Refusals from a computer that is handing this agent over, or no longer
    /// runs it. A change refused with either has changed nothing.
    private static let movedCodes: Set<String> = ["agent_moving", "agent_held_elsewhere"]

    private func invalidateTarget(_ notice: String = ConfigurationWords.moving) {
        targetInvalidated = true
        pluginRowWatch?.end()
        configurationReadTicket += 1
        moveNotice = notice
        latestRequest = nil
        unconfirmedFlowRequest = nil
        pendingCheck = nil
        draft.dropSkillEdits()
        status = notice
        onChange?()
    }

    private func readMemory(_ client: Client, _ agent: Agent) async -> Memory {
        guard let project = agent.projectID else { return .noProject }
        do {
            let result = try await client.projectPack(project)
            switch result.state {
            case "set": return result.pack.map(Memory.pack) ?? .failed
            case "unset":
                guard let chat = agent.chat else { return .unread }
                let context = try await client.contextPack(chat)
                guard context.state == "ready", let selected = context.row?.memory_packs?.project else { return .unread }
                switch selected.state {
                case "chosen":
                    guard let name = selected.name else { return .unread }
                    return name == "@cortexkit/memory-swe" ? .builtIn : .pack(.init(name: name, version: selected.version))
                case "unresolved": return .unresolved
                default: return .notInUse
                }
            default: return .failed
            }
        } catch { return .failed }
    }

    private(set) var pluginAvailable = false
    private(set) var abilityAvailable = false
    private var abilityGrantBatchLimit: Int?

    private func readGrantedChoices(_ item: Wire.Ability, _ client: Client, _ agent: Agent) {
        let id = item.ability
        guard savedPicks[id] == nil, grantedChoicesTasks[id] == nil else { return }
        grantedChoicesTasks[id] = Task { [weak self] in
            let choices = try? await client.choices(id, agentID: agent.id)
            guard let self, targetIsCurrent() else { return }
            grantedChoicesTasks[id] = nil
            guard let choices, abilities?.first(where: { $0.ability == id })?.state == "granted",
                  savedPicks[id] == nil, draft.abilities[id] == nil else { return }
            let picks = choices.picks ?? [:]
            savedPicks[id] = picks
            abilityEdits[id] = .init(choices: choices, picks: picks)
            onChange?()
        }
    }

    @discardableResult
    private func readConfiguration(_ client: Client, _ agent: Agent, duringSave: Bool = false) async -> Wire.Snapshot? {
        guard targetIsCurrent() else { return nil }
        configurationReadTicket += 1
        let ticket = configurationReadTicket
        do {
            let latest = try await client.configuration(.alfonso(agent.id))
            guard targetIsCurrent(), ticket == configurationReadTicket, duringSave || !saving else { return nil }
            if let current = snapshot?.revision, let received = latest.revision, received < current { return nil }
            let changed = snapshot?.revision.map { $0 != latest.revision } ?? false
            let skillsChanged = !Wire.SkillInventory.sameRevision(snapshot?.skillInventory?.revision, latest.skillInventory?.revision)
            if skillsChanged {
                if latestRequest?.includesSkills == true { latestRequest = nil }
                // A new inventory can replace a source or its policy. Don't apply a choice reviewed against the old one.
                if draft.hasSkillEdits {
                    draft.dropSkillEdits()
                    if !duringSave { status = ConfigurationWords.skillsChanged }
                }
            }
            snapshot = latest
            skillInventoryNeedsRead = false
            lastRead = .now
            unreachable = false
            moveNotice = nil
            if !duringSave, changed, !draft.items.isEmpty, unconfirmedFlowRequest == nil, status != ConfigurationWords.skillsChanged {
                status = ConfigurationWords.changed
            }
            draft.rebase(on: latest)
            // A configuration read can show the flow as on before Automations confirms the turn-on.
            if let pending = unconfirmedFlowRequest {
                draft.items.merge(pending.changes) { _, pendingChange in pendingChange }
            }
            onChange?()
            return latest
        } catch {
            guard targetIsCurrent(), ticket == configurationReadTicket, duringSave || !saving else { return nil }
            if let code = error.managementCode {
                if Self.movedCodes.contains(code) {
                    invalidateTarget(ConfigurationWords.configurationRefusal(code, computer: computer))
                    return nil
                }
                status = ConfigurationWords.configurationRefusal(code, computer: computer)
            } else {
                unreachable = true
            }
            onChange?()
            return nil
        }
    }

    var hold: String? {
        if unreachable { return String(localized: .Configuration.setupComputerAway(computer: computer)) }
        if let moveNotice { return moveNotice }
        if draft.count > 0, let snapshot, snapshot.revision == nil { return ConfigurationWords.tooOld(computer) }
        if !draft.items.isEmpty, let item = snapshot?.allCapabilities.first(where: {
            $0.catalogUnavailable && draft.items[$0.key]?.hasToolDetails == true
        }) {
            return String(localized: .Configuration.makeupWaitForTools(part: item.title.isEmpty ? item.tag : item.title))
        }
        // The row with the change can be on another tab, so its name stands here.
        for item in snapshot?.allCapabilities ?? [] {
            guard let change = draft.items[item.key], snapshot?.permits(change, for: item.key) == false else { continue }
            if [Wire.ItemState.provider_missing, .provider_down].contains(Wire.ItemState(rawValue: item.state)),
               let line = ConfigurationWords.moduleState(item.state, module: item.served_by, computer: computer) { return line }
            return ConfigurationWords.notOffered(item.title.isEmpty ? item.tag : item.title)
        }
        if let nameClash { return nameClash.instruction }
        for id in draft.abilities.keys.sorted() where draft.abilities[id]?.on == true {
            if let line = abilityEdits[id]?.incomplete { return line }
        }
        return nil
    }

    var canSave: Bool {
        guard !saving, !checking, pendingCheck == nil, !readOnly else { return false }
        if unconfirmedFlowRequest != nil { return !unreachable && !moving }
        return canSaveDraft
    }

    private var canSaveDraft: Bool {
        guard draft.count > 0, hold == nil,
              choicesLoading == nil, startingAbility == nil, let snapshot, snapshot.revision != nil else { return false }
        return draft.items.allSatisfy { snapshot.permits($0.value, for: $0.key) }
            && (draft.plugins.isEmpty || pluginAvailable)
            && draft.plugins.allSatisfy { draft.pluginRows[$0.key] != nil }
            && (draft.abilities.isEmpty || abilityAvailable)
    }

    var discardTitle: String? {
        draft.count == 0 ? nil : String(localized: .Configuration.makeupDiscard(count: draft.count))
    }

    /// Nothing can be changed while a Save runs, or while nobody knows what became of the last one.
    var takesEdits: Bool { !saving && !checking && pendingCheck == nil }
    /// A change that was sent goes its own way, so only a running Save keeps the person here.
    var canLeave: Bool { !saving }
    /// Whether the draft has more than what was sent last and isn't confirmed.
    var hasUnsentChanges: Bool {
        var rest = draft
        sentChanges?(&rest)
        return rest.count > 0
    }
    var awaitingReadBack: Bool { checking || pendingCheck != nil }

    func discard() {
        guard canLeave else { return }
        choiceTask?.cancel()
        draft = .init()
        latestRequest = nil
        unconfirmedFlowRequest = nil
        status = nil
        expandedAbility = nil
        changedChoices = []
        choicesLoading = nil
        startingAbility = nil
        abilityEdits = [:]
        signedPlugins = [:]
        pluginErrors = [:]
        abilityErrors = [:]
        onChange?()
    }

    func isWaitingForFlowSetup(_ key: Wire.ItemKey) -> Bool {
        unconfirmedFlowRequest?.changes[key] != nil
    }

    func change(_ key: Wire.ItemKey, _ edit: (inout Wire.Change) -> Void) {
        guard takesEdits, !readOnly, !unreachable, !isWaitingForFlowSetup(key), targetIsCurrent(), let snapshot else { return }
        guard key.kind != .skill || (skillInventory != nil && snapshot.revision != nil) else { return }
        var candidate = draft.items[key] ?? .init()
        edit(&candidate)
        guard snapshot.permits(candidate, for: key, preserving: draft.items[key]) else { return }
        draft.set(key, in: snapshot) { $0 = candidate }
        if status != ConfigurationWords.changed { status = nil }
        onChange?()
    }

    func changeSkill(_ key: Wire.ItemKey, to delivery: String, reviewedRevision: String) {
        guard key.kind == .skill, Wire.SkillInventory.sameRevision(skillInventory?.revision, reviewedRevision) else { return }
        change(key) { $0.delivery = delivery }
    }

    func switchPlugin(_ item: Wire.Plugin) {
        // Only the row the person saw: if a refresh changed it in any way since, the tap does nothing.
        guard takesEdits, !unreachable, targetIsCurrent(), pluginAvailable, let row = soleRow(item.package), row == item,
              draft.pluginRows[row.package].map({ $0 == row }) ?? true,
              canSwitchPlugin(row), let state = Wire.AccessState(rawValue: row.state) else { return }
        let before = state == .granted
        let after = !(draft.plugins[row.package] ?? before)
        draft.plugins[row.package] = after == before ? nil : after
        draft.pluginRows[row.package] = after == before ? nil : row
        pluginErrors[row.package] = nil
        signedPlugins[row.package] = nil
        status = nil
        onChange?()
    }

    /// The package's row when the list shows it exactly once.
    func soleRow(_ package: String) -> Wire.Plugin? {
        let rows = plugins?.filter { $0.package == package } ?? []
        return rows.count == 1 ? rows[0] : nil
    }

    /// Whether a plugin's switch may change now. A granted plugin is switched off only through its row's
    /// `permission_id`; a row listed twice or in an unknown state can't change, and nor can one whose earlier
    /// Turn off is unsettled. A `none` row with a leftover ID is offered Turn on only.
    func canSwitchPlugin(_ item: Wire.Plugin) -> Bool {
        guard pluginRemovals[item.package] == nil, item.problem == nil,
              let state = Wire.AccessState(rawValue: item.state) else { return false }
        return state == .none || item.revokeTarget != nil
    }

    func switchAbility(_ item: Wire.Ability) {
        guard takesEdits, !unreachable, targetIsCurrent(), abilityAvailable, recheckingAbility != item.ability,
              let state = Wire.AccessState(rawValue: item.state) else { return }
        let id = item.ability
        let before = state == .granted
        let after = !(draft.abilities[id]?.on ?? (startingAbility == id || before))
        guard !after || abilities?.first(where: { $0.ability == id })?.unavailable == nil else { return }
        abilityErrors[id] = nil
        changedChoices.remove(id)
        status = nil
        if after == before {
            draft.abilities[id] = nil
            if !before { closeChoices() }
        } else if after {
            openChoices(item, turningOn: true)
        } else {
            draft.abilities[id] = .turnOff
            closeChoices()
        }
        onChange?()
    }

    func openChoices(_ item: Wire.Ability, turningOn: Bool = false) {
        guard takesEdits, !unreachable, targetIsCurrent(), abilityAvailable, let client, let agent else { return }
        let id = item.ability
        guard abilities?.first(where: { $0.ability == id })?.unavailable == nil else { return }
        if !turningOn, showsChoices(id) {
            changedChoices.remove(id)
            if expandedAbility == id { closeChoices() }
            onChange?()
            return
        }
        closeChoices()
        expandedAbility = id
        if !turningOn, abilityEdits[id] != nil { onChange?(); return }
        grantedChoicesTasks.removeValue(forKey: id)?.cancel()
        startingAbility = turningOn ? id : nil
        choicesLoading = id
        abilityErrors[id] = nil
        onChange?()
        choiceTask = Task { [weak self] in
            do {
                let choices = try await client.choices(id, agentID: agent.id)
                guard let self, targetIsCurrent() else { return }
                let edit = ConfigurationAbilityEdit(choices: choices, picks: choices.picks ?? [:], newGrant: turningOn)
                abilityEdits[id] = edit
                if let picks = choices.picks { savedPicks[id] = picks }
                if turningOn { draft.abilities[id] = edit.change }
            } catch {
                guard let self, targetIsCurrent() else { return }
                refusedTexts.remove(id)
                abilityErrors[id] = ConfigurationWords.abilityRefusal(error, title: item.title, computer: agent.computer,
                    on: turningOn, noun: nil, currentAbility: currentAbility(id, version: item.version))
            }
            guard let self, !Task.isCancelled else { return }
            startingAbility = nil
            choicesLoading = nil
            onChange?()
        }
    }

    func togglePick(_ option: String, section: Wire.Choices.Section, ability id: String) {
        guard takesEdits, !unreachable, abilityAvailable, var edit = abilityEdits[id],
              let ability = abilities?.first(where: { $0.ability == id }) else { return }
        guard ability.unavailable == nil else { return }
        let after = edit.pick(option, in: section.key)
        pickNotes = after.flatMap { ConfigurationWords.pickNote($0, section: section) }.map { [id: (section.key, $0)] } ?? [:]
        take(edit, of: ability)
    }

    func enter(_ text: String, section: Wire.Choices.Section, ability id: String) {
        guard takesEdits, !unreachable, abilityAvailable, var edit = abilityEdits[id],
              let ability = abilities?.first(where: { $0.ability == id }), ability.unavailable == nil else { return }
        let before = edit.picks
        edit.enter(text, in: section.key)
        guard edit.picks != before else { return }
        pickNotes = [:]
        take(edit, of: ability)
    }

    func switchAbilityChanges(_ id: String) {
        guard takesEdits, !unreachable, targetIsCurrent(), abilityAvailable, let edit = abilityEdits[id],
              let ability = abilities?.first(where: { $0.ability == id }), ability.unavailable == nil,
              let changes = abilityChanges(ability) else { return }
        take(edit, of: ability, changes: !changes)
    }

    private func take(_ edit: ConfigurationAbilityEdit, of ability: Wire.Ability, changes: Bool? = nil) {
        let id = ability.ability
        abilityEdits[id] = edit
        recordAbilityDraft(edit, of: ability, changes: changes ?? draft.abilities[id]?.changes)
        abilityErrors[id] = nil
        status = nil
        onChange?()
    }

    private func recordAbilityDraft(_ edit: ConfigurationAbilityEdit, of ability: Wire.Ability, changes requested: Bool?) {
        let id = ability.ability
        let saved = savedPicks[id] ?? edit.choices.picks
        let original = ConfigurationAbilityEdit(choices: edit.choices, picks: saved ?? [:]).change
        let changes = ability.changes.flatMap { requested == $0 ? nil : requested }
        let granted = ability.state == "granted"
        guard !granted || edit.change != original || changes != nil else { draft.abilities[id] = nil; return }
        guard case let .turnOn(digest, picks, _, _) = edit.change else { return }
        let givesNothing = granted && ability.changes != nil && changes != true && saved.map { old in
            picks.allSatisfy { key, values in Set(values).isSubset(of: Set(old[key, default: []])) }
        } == true
        draft.abilities[id] = .turnOn(reachDigest: digest, picks: picks, changes: changes, needsCheck: !givesNothing)
    }

    /// The problem with what the person has typed for an ability. It stands at the field, not in the ability's row.
    func textProblem(_ ability: String) -> String? { refusedTexts.contains(ability) ? abilityErrors[ability] : nil }

    func pickNote(_ ability: String, section: String) -> String? {
        pickNotes[ability].flatMap { $0.section == section ? $0.words : nil }
    }

    func abilityOn(_ ability: Wire.Ability) -> Bool {
        draft.abilities[ability.ability]?.on ?? (startingAbility == ability.ability || ability.state == "granted")
    }

    func abilityChanges(_ ability: Wire.Ability) -> Bool? {
        guard abilityOn(ability) else { return nil }
        return ability.changes.map { draft.abilities[ability.ability]?.changes ?? $0 }
    }

    func abilityWithdrawalLine(_ ability: Wire.Ability) -> String? {
        guard !abilityOn(ability), case .unconfirmed(let notice)? = ability.revocation else { return nil }
        return notice?.line ?? ConfigurationWords.abilityWithdrawalUnconfirmed
    }

    func recheckAbility(_ id: String) async {
        guard takesEdits, !unreachable, targetIsCurrent(), abilityAvailable, recheckingAbility == nil, let client, let agent,
              let row = abilities?.first(where: { $0.ability == id }), abilityWithdrawalLine(row) != nil else { return }
        recheckingAbility = id
        onChange?()
        defer { recheckingAbility = nil; onChange?() }
        _ = await saveAbilityRevocation(id, client, agent, rechecking: true)
    }

    func showsChoices(_ id: String) -> Bool { expandedAbility == id || changedChoices.contains(id) }

    private func closeChoices() {
        choiceTask?.cancel()
        choiceTask = nil
        startingAbility = nil
        expandedAbility = nil
        choicesLoading = nil
        pickNotes = [:]
    }

    private var exceededAbilityGrantLimit: Int? {
        guard let limit = abilityGrantBatchLimit, draft.abilities.values.filter(\.on).count > limit else { return nil }
        return limit
    }

    func save() async {
        guard canSave, let client, let agent, targetIsCurrent() else { return }
        // Check before saving any part of the draft. Splitting would ask for confirmation again.
        if exceededAbilityGrantLimit != nil {
            status = nil
            abilityGrantLimitRefused = true
            onChange?()
            return
        }
        beginSaving()
        defer { finishSaving() }
        // The person signs before anything of the draft goes out. If they don't want that, nothing has changed. What they've signed goes
        // out after the configuration, so until then a Save that stops, or a change of mind, leaves nothing behind on any computer.
        guard let access = await permits(for: draft.plugins.filter(\.value).keys.sorted(), client, agent) else { return }
        status = nil
        pluginErrors = access.problems
        abilityErrors = [:]
        onChange?()

        if let pending = unconfirmedFlowRequest {
            guard await saveConfiguration(pending, client, agent) else { return }
            if draft.count == 0 { status = String(localized: .Configuration.makeupSaved); return }
            guard canSaveDraft else { return }
        }

        guard let revision = snapshot?.revision else { return }
        let plan = draft
        var failed = false
        let alone = snapshot?.flowsTurnedOnAlone(among: plan.items) ?? []
        let together = plan.items.filter { !alone.contains($0.key) }
        // Somebody else saved in between. What is marked has to be looked at
        // again before it goes out.
        var overtaken = false
        if !together.isEmpty {
            let skillRevision = plan.hasSkillEdits ? skillInventory?.revision : nil
            guard !plan.hasSkillEdits || skillRevision != nil else { return }
            let request: Client.Configure
            if let previous = latestRequest, previous.revision == revision, previous.changes == together,
               Wire.SkillInventory.sameRevision(previous.skillInventoryRevision, skillRevision) {
                request = previous
            } else {
                request = .init(revision: revision, changes: together, requestKey: UUID().uuidString,
                                skillInventoryRevision: skillRevision)
            }
            latestRequest = request
            let saved = await saveConfiguration(request, client, agent)
            guard targetIsCurrent(), unconfirmedFlowRequest == nil, pendingCheck == nil else { return }
            // A rejected skills batch must not start a separate grant. The remaining draft can be reviewed and saved again.
            if request.includesSkills && !saved { return }
            failed = !saved
            overtaken = !saved && snapshot?.revision != revision
        }

        for flow in alone {
            // Each goes with the revision that the save before it left.
            guard !unreachable, !overtaken, let latest = snapshot?.revision,
                  let change = draft.items[flow], change == plan.items[flow] else { failed = true; break }
            let request = if let previous = latestRequest, previous.revision == latest, previous.changes == [flow: change] {
                previous
            } else {
                Client.Configure(revision: latest, changes: [flow: change], requestKey: UUID().uuidString)
            }
            latestRequest = request
            let saved = await saveConfiguration(request, client, agent)
            guard targetIsCurrent(), unconfirmedFlowRequest == nil, pendingCheck == nil else { return }
            if !saved {
                failed = true
                overtaken = snapshot?.revision != latest
            }
        }

        // A signed permission counts on other computers, too, so it waits until the configuration before it is saved.
        let sendsSigned = !failed
        let turnedOn = plan.plugins.filter(\.value).keys.sorted()
        let alreadyOn = sendsSigned ? await sendSigned(turnedOn, client, agent) : []
        for id in plan.plugins.keys.sorted() {
            guard targetIsCurrent() else { return }
            guard let on = plan.plugins[id], !alreadyOn.contains(id) else { continue }
            let saved = if !on {
                await removePlugin(id, planned: plan.pluginRows[id], client, agent)
            } else if sendsSigned || signedPlugins[id] == nil {
                await turnOnPlugin(id, planned: plan.pluginRows[id], access, client, agent)
            } else {
                false
            }
            if !saved, outdatedPlugins[id] == nil { failed = true }
            if pendingCheck != nil { return }
        }

        // The confirmation lists the abilities in the order they appear on the page.
        var seen = Set<String>()
        let grants = abilityGrantBatchLimit == nil ? [] : (abilities ?? []).compactMap { row -> Client.AbilityGrant? in
            guard seen.insert(row.ability).inserted else { return nil }
            return .init(id: row.ability, change: plan.abilities[row.ability], listedChanges: row.changes)
        }
        var sentBatch = false
        for id in plan.abilities.keys.sorted() {
            guard targetIsCurrent() else { return }
            guard let change = plan.abilities[id] else { continue }
            if change.on, grants.count > 1 {
                guard !sentBatch else { continue }
                sentBatch = true
                if !(await saveAbilityBatch(grants, client, agent)) { failed = true }
            } else if !(await saveAbility(id, change: change, client, agent)) { failed = true }
            if pendingCheck != nil { return }
        }

        // Last, so that the person hears truly what else is saved.
        let isRestSaved = !failed && pluginRemovals.isEmpty && plan.count > outdatedPlugins.count
        switch await signOutdatedPlugins(isRestSaved: isRestSaved, client, agent) {
        case true?: break
        case false?: failed = true
        case nil: return
        }

        // A plugin Turn off that is still unsettled, from this Save or an earlier one, means not everything
        // the person asked for is known to be saved.
        if targetIsCurrent(), !failed, pluginRemovals.isEmpty { status = String(localized: .Configuration.makeupSaved) }
    }

    func beginSaving() {
        saving = true
        configurationReadTicket += 1
        pluginReadFloor = pluginReadTicket
        pluginRecheckEpoch += 1
        outdatedPlugins = [:]
        sharedPlugins = []
        onChange?()
    }

    func finishSaving() {
        saving = false
        onChange?()
        ensurePluginRechecks()
        ensurePendingChecks()
        if deferredRead, pendingCheck == nil {
            deferredRead = false
            Task { [weak self] in await self?.refresh() }
        }
    }

    private func saveConfiguration(_ request: Client.Configure, _ client: Client, _ agent: Agent) async -> Bool {
        guard targetIsCurrent() else { return false }
        func accept() {
            for key in request.changes.keys { draft.items[key] = nil }
            latestRequest = nil
            unconfirmedFlowRequest = nil
        }
        func refuse(_ error: Error) async {
            guard targetIsCurrent() else { return }
            if !request.includesSkills, Wire.isUnconfirmedFlowChange(error) {
                unconfirmedFlowRequest = request
                return
            }
            if error.managementCode == nil, error.provedNotSent {
                unreachable = true
                return
            }
            if error.managementCode != nil { unconfirmedFlowRequest = nil }
            if let code = error.managementCode, Self.movedCodes.contains(code) {
                invalidateTarget(ConfigurationWords.configurationRefusal(code, computer: computer))
                return
            }
            status = ConfigurationWords.configurationRefusal(error.managementCode, computer: computer)
            switch error.managementCode {
            case "skill_inventory_stale", "skill_source_unavailable":
                latestRequest = nil
                skillInventoryNeedsRead = true
                draft.dropSkillEdits()
                await readConfiguration(client, agent, duringSave: true)
                if targetIsCurrent() { status = ConfigurationWords.configurationRefusal(error.managementCode, computer: computer) }
            case "configuration_changed":
                await readConfiguration(client, agent, duringSave: true)
                if targetIsCurrent() { status = ConfigurationWords.changed }
            default: break
            }
        }
        do {
            _ = try await client.configure(request, agentID: agent.id)
            guard targetIsCurrent() else { return false }
            accept()
            let read = await readConfiguration(client, agent, duringSave: true)
            guard targetIsCurrent() else { return false }
            if read == nil { unreachable = true }
            return true
        } catch {
            guard targetIsCurrent() else { return false }
            guard let tracked = error as? ManagementTrackedCallError, let effect = tracked.lostReplyEffect else {
                await refuse(Self.underlying(error))
                return false
            }
            return await reconcile(effect, operation: .agentConfigure, client: client, sent: { draft in
                for key in request.changes.keys { draft.items[key] = nil }
            }, verify: {
                guard let latest = await self.readConfiguration(client, agent, duringSave: true),
                      let revision = latest.revision else { return nil }
                // A checked row cannot settle a turn-on Automations has not confirmed.
                if self.unconfirmedFlowRequest != nil { return false }
                return revision > request.revision && request.changes.allSatisfy {
                    latest.remaining($0.value, for: $0.key)?.isEmpty == true
                }
            }, accept: {
                accept()
            }, refuse: refuse)
        }
    }

    /// Sends one Turn on, only while the list still shows exactly the row the person reviewed. `signed` is for a plugin that counts on all
    /// computers. It goes out only if everything about it still holds at the last moment (`gate`).
    func grantPlugin(_ id: String, planned: Wire.Plugin?, signed: SignedPlugin? = nil, _ client: Client, _ agent: Agent) async -> Bool {
        guard let planned, draft.plugins[id] == true, draft.pluginRows[id] == planned, pluginAvailable,
              soleRow(id) == planned else { return false }
        let state = Wire.AccessState.granted.rawValue
        var dispatchAllowed: (@Sendable () -> Bool)?
        if let signed {
            let gate = await gate(for: id, signed, client)
            guard targetIsCurrent() else { return false }
            guard case let .open(allowed) = gate else { return keepBack(id, gate) }
            dispatchAllowed = allowed
        }
        let sentAfterRead = pluginReadTicket
        func accept() {
            draft.plugins[id] = nil
            draft.pluginRows[id] = nil
            // The grant answers with a state only. Until a list read after it arrives the row carries no ID,
            // so an ID from before the grant can never be sent.
            guard appliedPluginRead <= sentAfterRead else { return }
            plugins = plugins?.map { $0.package == id ? .init(package: id, state: state, title: planned.title) : $0 }
            pluginListNeeded = true
        }
        // From here on it may be with the computer, so it isn't sent again unless it's certain that the computer hasn't taken it.
        if signed != nil { signedPlugins[id] = nil }
        func refuse(_ error: Error) {
            if let signed {
                switch error.managementCode {
                case "grant_changed":
                    outdate(id, because: ConfigurationWords.pluginAccessChanged)
                    return
                case "signer_unknown", "resync_pending":
                    signedPlugins[id] = signed
                    pluginErrors[id] = ChoiceBlocker.keyNotKnown.line(computer: computer)
                    return
                case nil where error.provedNotSent:
                    signedPlugins[id] = signed
                    pluginErrors[id] = PermissionSigningWords.notReached(computer)
                    return
                default: break
                }
            }
            pluginErrors[id] = ConfigurationWords.pluginRefusal(error, title: planned.title ?? Self.pluginTitle(id), on: true, computer: computer)
        }
        do {
            let result = try await client.grantPlugin(id, container: signed?.container, agentID: agent.id, dispatchAllowed: dispatchAllowed)
            guard targetIsCurrent() else { return false }
            guard result.state == state else { status = ConfigurationWords.notSaved; return false }
            accept()
            let isRead = await readPlugins(client, agent) != nil
            return signed == nil || !isRead || countsEverywhere(id)
        } catch {
            guard targetIsCurrent() else { return false }
            let underlying = Self.underlying(error)
            // Its own check at the last moment has stopped it, so nothing was written.
            if let signed, underlying.unwrappingUndispatched is ManagementDispatchVeto {
                signedPlugins[id] = signed
                let now = await gate(for: id, signed, client)
                guard targetIsCurrent() else { return false }
                if case .open = now { return keepBack(id, .held(PermissionSigningWords.notReached(computer))) }
                return keepBack(id, now)
            }
            guard let tracked = error as? ManagementTrackedCallError, let effect = tracked.lostReplyEffect else {
                refuse(underlying)
                return false
            }
            return await reconcile(sent: { $0.plugins[id] = nil }) { [weak self] in
                guard let self else { return nil }
                let saved = await check(effect, .pluginAccessGrant, client, {
                    // Only a list this page accepted as its newest counts; an older one says nothing.
                    guard await self.readPlugins(client, agent) != nil,
                          let row = self.soleRow(id), row.problem == nil else { return nil }
                    return row.state == state && (signed == nil || row.shared)
                }, accept, refuse)
                guard signed != nil, let saved, targetIsCurrent(), !pluginListNeeded, saved || pluginErrors[id] == nil,
                      soleRow(id)?.state == state else { return saved }
                // It's on, so what `check` says about changes that are still here isn't true.
                if status == ConfigurationWords.notSaved { status = nil }
                return countsEverywhere(id)
            }
        }
    }

    /// Sends one Turn off, only while the draft and the list still show exactly the row the person reviewed,
    /// since an earlier entry in this Save may have read the list again. The edit leaves the draft as it goes.
    private func removePlugin(_ id: String, planned: Wire.Plugin?, _ client: Client, _ agent: Agent) async -> Bool {
        guard let planned, let target = planned.revokeTarget, draft.plugins[id] == false, draft.pluginRows[id] == planned,
              pluginRemovals[id] == nil, pluginAvailable, soleRow(id) == planned else { return false }
        draft.plugins[id] = nil
        draft.pluginRows[id] = nil
        pluginRemovalSerial += 1
        let request = pluginRemovalSerial
        pluginRemovals[id] = .init(request: request, permissionID: target, sentAfterRead: pluginReadTicket)
        onChange?()
        var everywhere: PermissionEverywhere?
        if planned.shared {
            // The page has said that it turns off on all computers. If this computer can't do that, nothing is sent: a removal here
            // alone would leave the plugin on for the others.
            let reach: Result<Client.PluginReach, any Error>
            do { reach = .success(try await client.pluginReach(permissionID: target)) } catch { reach = .failure(error) }
            guard targetIsCurrent(), pluginRemovals[id]?.request == request else { return false }
            guard case let .success(.everywhere(all)) = reach else {
                pluginRemovals[id] = nil
                pluginErrors[id] = switch reach {
                case .success(.onlyHere): PermissionNotes.refusal("scope_unsupported", on: computer)
                case .failure(let error) where error.managementCode == nil: PermissionSigningWords.notSent(computer)
                default: PermissionNotes.refusal("grant_id_required", on: computer)
                }
                return false
            }
            everywhere = all
        }
        let attempt = await client.revokePlugin(permissionID: target, everywhere: everywhere)
        guard targetIsCurrent(), pluginRemovals[id]?.request == request else { return false }
        pluginRemovals[id]?.effect = attempt.effect
        var answer: PermissionRevokeOutcome?
        switch attempt.result {
        case .success(let outcome): answer = outcome
        case .failure(let error):
            if error.managementCode != nil || SendFailureDisposition(error) == .notEnqueued {
                endRemoval(id, refusal: error)
                return false
            }
        }
        if let answer, !Self.unsure(answer) {
            pluginRemovals[id]?.answered = true
            return await settleRemoval(id, answer, client, agent)
        }
        // Lost, unreadable or an outcome this build doesn't know: read the transport's record of this send,
        // briefly, and leave the rest to the paced rechecks. It is never sent again.
        pluginRemovals[id]?.phase = .unconfirmed
        if let effect = attempt.effect {
            let settled = await client.management.settledPermissionRevoke(effect: effect, timeout: Self.immediateRevokeLookup)
            guard targetIsCurrent(), pluginRemovals[id]?.request == request else { return false }
            if let recorded = applyRecorded(settled, to: id), !Self.unsure(recorded) {
                return await settleRemoval(id, recorded, client, agent)
            }
        } else if answer != nil {
            // Approvals answered, so it has finished with the request; there is no record to read.
            pluginRemovals[id]?.answered = true
        }
        guard pluginRemovals[id]?.request == request else { return false }
        await readPlugins(client, agent)
        return pluginRemovals[id] == nil
    }

    private static func unsure(_ outcome: PermissionRevokeOutcome) -> Bool {
        if case .unknown = outcome { return true }
        return false
    }

    /// Records an answer to a Turn off and reads the list once. True only when that list shows every grant gone.
    private func settleRemoval(_ id: String, _ outcome: PermissionRevokeOutcome, _ client: Client, _ agent: Agent) async -> Bool {
        guard record(outcome, for: id) else { return false }
        await readPlugins(client, agent)
        if case .confirming? = pluginRemovals[id]?.phase { pluginRemovals[id]?.phase = .unconfirmed }
        return pluginRemovals[id] == nil
    }

    /// Returns whether the Turn off is still waiting for a list to settle it.
    private func record(_ outcome: PermissionRevokeOutcome, for id: String) -> Bool {
        switch outcome {
        case .refused(let code):
            pluginRemovals[id] = nil
            pluginErrors[id] = PermissionNotes.refusal(code, on: computer) ?? PermissionNotes.notice(for: outcome)
            return false
        case .revoked, .revokedMore, .alreadyGone, .stopping: pluginRemovals[id]?.phase = .confirming(outcome)
        case .pending(let message):
            pluginRemovals[id]?.pendingMessage = message
            pluginRemovals[id]?.phase = .pending
        case .moduleUnreachable, .unknown: pluginRemovals[id]?.phase = .unconfirmed
        }
        return true
    }

    /// Applies the transport's record of a lost Turn off answer, parsing kept reply bytes the same way as a
    /// direct reply. Returns the recorded answer when one could be read; a recorded refusal or a call that
    /// never left ends the Turn off. The caller has checked the record still belongs to the same send.
    private func applyRecorded(_ settled: SettledMutation, to id: String) -> PermissionRevokeOutcome? {
        switch settled {
        case .reply(let body):
            pluginRemovals[id]?.answered = true
            return try? PermissionsReplyParser.revokeOutcome(from: body)
        case .refused(let error), .notSent(let error): endRemoval(id, refusal: error)
        case .indeterminate: pluginRemovals[id]?.answered = true
        case .unknown: break
        }
        return nil
    }

    /// Ends a Turn off that was refused or never sent. The plugin stays as the list shows it, and only a new
    /// switch and Save tries again.
    private func endRemoval(_ id: String, refusal error: Error) {
        pluginRemovals[id] = nil
        if error.storeBusyRetryDelay != nil || error.managementCode?.hasPrefix("operator_confirmation_") == true {
            // The computer's check of the paired phone, worded as the row words it for Turn on.
            let title = soleRow(id)?.title ?? Self.pluginTitle(id)
            pluginErrors[id] = ConfigurationWords.pluginRefusal(error, title: title, on: false, computer: computer)
        } else {
            pluginErrors[id] = PermissionNotes.notice(forRevokeError: error)
        }
    }

    private func takePluginTicket() -> Int {
        pluginReadTicket += 1
        return pluginReadTicket
    }

    /// Reads the plugin list and returns it only when the page took it as its newest answer.
    @discardableResult
    func readPlugins(_ client: Client, _ agent: Agent) async -> Wire.Plugins? {
        guard targetIsCurrent() else { return nil }
        let ticket = takePluginTicket()
        let list = try? await client.plugins(agent.id)
        guard targetIsCurrent() else { return nil }
        return applyPlugins(list, ticket: ticket) ? list : nil
    }

    @discardableResult
    private func applyPlugins(_ list: Wire.Plugins?, ticket: Int) -> Bool {
        guard ticket > pluginReadFloor, ticket > appliedPluginRead else { return false }
        appliedPluginRead = ticket
        pluginAvailable = list != nil
        guard let list else { return false }
        // A notice that the plugin is still on would contradict a new row showing it off.
        pluginErrors = pluginErrors.filter { package, _ in
            guard let previous = soleRow(package) else { return false }
            return list.plugins.contains(previous)
        }
        plugins = list.plugins
        pluginRowWatch?.compare { soleRow($0) }
        pluginListNeeded = false
        // An edit stays only while its row is exactly the one reviewed. It never moves to a replacement row.
        for (package, reviewed) in draft.pluginRows {
            let rows = list.plugins.filter { $0.package == package }
            if rows.count == 1, rows[0] == reviewed { continue }
            let wasOff = draft.plugins[package] == false
            draft.plugins[package] = nil
            draft.pluginRows[package] = nil
            if wasOff, !rows.isEmpty { pluginErrors[package] = ConfigurationWords.pluginChanged }
        }
        draft.plugins = draft.plugins.filter { draft.pluginRows[$0.key] != nil }
        for (package, removal) in pluginRemovals where removal.phase != .sending && ticket > removal.sentAfterRead {
            let matching = list.plugins.filter { $0.package == package }
            if list.unreadableRows == 0, matching.count == 1, matching[0].fullyRemoved {
                pluginRemovals[package] = nil
                if removal.phase == .confirming(.stopping) { pluginErrors[package] = PermissionNotes.notice(for: .stopping) }
            } else if case .confirming = removal.phase {
                // Approvals said it was done, but the list still shows otherwise.
                pluginRemovals[package]?.phase = .unconfirmed
            }
        }
        return true
    }

    private var needsPluginRecheck: Bool {
        pluginListNeeded || pluginRemovals.values.contains { $0.phase != .sending }
    }

    /// Starts the paced, read-only rechecks while a plugin switch is unsettled. They don't wait for a
    /// configuration watch, which needn't notice plugin changes, and stop when nothing is left to settle.
    private func ensurePluginRechecks() {
        guard pluginRecheckTask == nil, client != nil, needsPluginRecheck, targetIsCurrent() else { return }
        pluginRecheckRun += 1
        let run = pluginRecheckRun
        let pause = pluginRecheckPause
        pluginRecheckTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled, self?.needsPluginRecheck == true {
                do { try await pause(attempt) } catch { break }
                guard let self, targetIsCurrent(), needsPluginRecheck else { break }
                await recheckPlugins()
                attempt += 1
            }
            if let self, pluginRecheckRun == run { pluginRecheckTask = nil }
        }
    }

    /// One read-only pass over the plugin switches still waiting: their recorded effects, a fresh list, and
    /// Approvals' own row for a revoke the list still shows as granted. It never sends a revoke and never
    /// writes the page's status. Whatever it reads after a Save starts or the page is left is dropped.
    func recheckPlugins() async {
        guard !saving, let client, let agent, needsPluginRecheck else { return }
        let epoch = pluginRecheckEpoch
        for (id, removal) in pluginRemovals where removal.phase == .unconfirmed && !removal.answered {
            guard let effect = removal.effect else { continue }
            let settled = await client.management.settledPermissionRevoke(effect: effect)
            guard epoch == pluginRecheckEpoch else { return }
            guard pluginRemovals[id]?.request == removal.request, let outcome = applyRecorded(settled, to: id) else { continue }
            _ = record(outcome, for: id)
        }
        let confirming = pluginRemovals.compactMapValues { removal -> Int? in
            if case .confirming = removal.phase { return removal.request }
            return nil
        }
        let fresh = await readPlugins(client, agent) != nil
        guard epoch == pluginRecheckEpoch else { return }
        for (id, request) in confirming where pluginRemovals[id]?.request == request {
            if case .confirming? = pluginRemovals[id]?.phase { pluginRemovals[id]?.phase = .unconfirmed }
        }
        // Approvals' row only means something next to a list read in this pass.
        if fresh { await readRevokeMarks(client, epoch: epoch) }
        onChange?()
    }

    /// For a Turn off the fresh list still shows as granted, Approvals' row for exactly `(plexus,
    /// permission_id)` says whether the revoke is still pending. An unreadable or incomplete inventory, or a
    /// missing row, changes nothing. A cleared mark with the grant still listed means the revoke isn't
    /// waiting any more and the plugin is still on.
    private func readRevokeMarks(_ client: Client, epoch: Int) async {
        func shown(_ package: String, _ removal: ConfigurationPluginRemoval) -> Bool {
            (removal.phase == .pending || removal.phase == .unconfirmed)
                && Wire.Plugin.sameID(soleRow(package)?.revokeTarget, removal.permissionID)
        }
        let watched = pluginRemovals.filter { shown($0.key, $0.value) }
        guard !watched.isEmpty else { return }
        let reply = try? await client.management.pluginPermissions()
        guard epoch == pluginRecheckEpoch, let listed = reply ?? nil, listed.isComplete else { return }
        for (package, removal) in watched {
            guard let current = pluginRemovals[package], current.request == removal.request, shown(package, current) else { continue }
            let rows = listed.permissions.filter { Wire.Plugin.sameID($0.id, current.permissionID) }
            guard rows.count == 1 else { continue }
            if rows[0].revokePending {
                pluginRemovals[package]?.phase = .pending
            } else if current.phase == .pending || current.answered {
                pluginRemovals[package] = nil
                pluginErrors[package] = ConfigurationWords.pluginStillOn(soleRow(package)?.title ?? Self.pluginTitle(package))
            }
        }
    }

    private func currentAbility(_ id: String, version: String?) -> Wire.Ability? {
        guard abilityAvailable, !unreachable, let version,
              let matches = abilities?.filter({ $0.ability == id }), matches.count == 1,
              matches[0].version == version else { return nil }
        return matches[0]
    }

    private func saveAbility(_ id: String, change: Client.AbilityChange, _ client: Client, _ agent: Agent) async -> Bool {
        let row = abilities?.first { $0.ability == id }
        guard let grant = Client.AbilityGrant(id: id, change: change, listedChanges: row?.changes) else {
            return await saveAbilityRevocation(id, client, agent)
        }
        do {
            let result = try await client.grantAbility(grant, agentID: agent.id)
            guard targetIsCurrent() else { return false }
            guard result.state == "granted" else { status = ConfigurationWords.notSaved; return false }
            acceptAbilityGrant(grant, result: result)
            return true
        } catch {
            guard targetIsCurrent() else { return false }
            let cause = Self.underlying(error)
            if cause.managementCode == "save_unconfirmed" { return await recheckUnconfirmedAbilities([grant], cause, client, agent) }
            let effect = (error as? ManagementTrackedCallError)?.lostReplyEffect
            guard effect != nil || cause is Wire.AbilityGrantBatch.MalformedReply else {
                await refuseAbility(id, change: change, row: row, error: cause, client, agent)
                return false
            }
            return await reconcile(sent: { $0.abilities[id] = nil }) { [weak self] in
                await self?.checkAbilityGrants(effect, [grant], rows: row.map { [$0] } ?? [], batch: false, client, agent)
            }
        }
    }

    private func saveAbilityRevocation(_ id: String, _ client: Client, _ agent: Agent, rechecking: Bool = false) async -> Bool {
        let row = abilities?.first { $0.ability == id }
        do {
            let result = try await client.revokeAbility(id, agentID: agent.id)
            guard targetIsCurrent() else { return false }
            acceptAbility(id, change: .turnOff, revocation: result)
            return true
        } catch {
            guard targetIsCurrent() else { return false }
            guard let effect = (error as? ManagementTrackedCallError)?.lostReplyEffect else {
                if !rechecking { await refuseAbility(id, change: .turnOff, row: row, error: Self.underlying(error), client, agent) }
                return false
            }
            let check = { [weak self] in
                await self?.checkAbilityRevocation(id, effect: effect, row: row, rechecking: rechecking, client, agent)
            }
            if rechecking { return await check() == true }
            return await reconcile(sent: { $0.abilities[id] = nil }, check)
        }
    }

    private func checkAbilityRevocation(_ id: String, effect: String, row: Wire.Ability?, rechecking: Bool,
                                        _ client: Client, _ agent: Agent) async -> Bool? {
        guard targetIsCurrent() else { return false }
        let outcome = await client.management.settledMutation(effect: effect, method: FedOperation.abilityAccessRevoke.rawValue)
        guard targetIsCurrent() else { return false }
        switch outcome {
        case .refused(let error):
            if !rechecking { await refuseAbility(id, change: .turnOff, row: row, error: error, client, agent) }
            return false
        case .reply(let body):
            if let result: Wire.AbilityRevocation = try? Client.decode(body) {
                acceptAbility(id, change: .turnOff, revocation: result)
                return true
            }
        default: break
        }
        let latest = try? await client.ability(id, agentID: agent.id)
        guard targetIsCurrent() else { return false }
        if let result = latest?.revocation {
            acceptAbility(id, change: .turnOff, revocation: result)
            return true
        }
        if rechecking { return nil }
        switch outcome {
        case .notSent: status = ConfigurationWords.notSaved; return false
        case .indeterminate where latest != nil: status = ConfigurationWords.notSaved; return false
        default: return nil
        }
    }

    private func acceptAbility(_ id: String, change: Client.AbilityChange, changes: Bool? = nil, revocation: Wire.AbilityRevocation? = nil) {
        abilityMutationVersion += 1
        draft.abilities[id] = nil
        changedChoices.remove(id)
        abilityErrors[id] = nil
        abilities = abilities?.map { item in
            guard item.ability == id else { return item }
            var updated = item
            updated.state = change.on ? "granted" : "none"
            if item.changes != nil { updated.changes = change.on ? changes : false }
            if case .unconfirmed(let notice)? = revocation {
                updated.withdrawal = "unconfirmed"
                updated.message = notice
            } else {
                updated.withdrawal = nil
                updated.message = nil
            }
            return updated
        }
        if case let .turnOn(_, picks, _, _) = change { savedPicks[id] = picks }
        else { savedPicks[id] = nil }
    }

    private func acceptAbilityGrant(_ grant: Client.AbilityGrant, result: Wire.Access) {
        acceptAbility(grant.id, change: grant.change, changes: result.changes)
        if grant.changes == true, result.changes == false { abilityErrors[grant.id] = ConfigurationWords.abilityChangesStayedOff }
    }

    /// Puts a refusal on one ability's row. `row` is the ability as listed when the request was sent.
    private func refuseAbility(_ id: String, change: Client.AbilityChange, row: Wire.Ability?, error: Error,
                               _ client: Client, _ agent: Agent) async {
        if error.managementCode == "ability_changes_required" { status = ConfigurationWords.notSaved; return }
        if error.managementCode == "ability_changed" {
            let latest = try? await client.choices(id, agentID: agent.id)
            guard targetIsCurrent() else { return }
            if let latest {
                let edit = ConfigurationAbilityEdit(choices: latest, picks: change.on ? abilityEdits[id]?.typed ?? [:] : [:])
                abilityEdits[id] = edit
                if change.on, case let .turnOn(digest, picks, _, _) = edit.change {
                    draft.abilities[id] = .turnOn(reachDigest: digest, picks: picks, changes: change.changes)
                    expandedAbility = id
                } else { draft.abilities[id] = .turnOff }
            }
        }
        if let problem = ConfigurationWords.addressRefusal(error, computer: agent.computer, others: agent.others) {
            refusedTexts.insert(id)
            abilityErrors[id] = problem
            if change.on { expandedAbility = id }
            return
        }
        refusedTexts.remove(id)
        let noun = abilityEdits[id]?.choices.sections.first?.item_noun
        abilityErrors[id] = ConfigurationWords.abilityRefusal(error, title: row?.title ?? String(localized: .Configuration.makeupUnnamedAbility), computer: agent.computer,
            on: change.on, noun: noun, currentAbility: currentAbility(id, version: row?.version))
    }

    /// Whether a granted ability has exactly these picks, or nil when they can't be read. Changing the picks of
    /// an ability that was already on leaves its state granted whether the change saved or not.
    private func abilityHasPicks(_ id: String, picks: [String: [String]], _ client: Client, _ agent: Agent) async -> Bool? {
        guard let choices = try? await client.choices(id, agentID: agent.id) else { return nil }
        let actual = (choices.picks ?? [:]).filter { !$0.value.isEmpty }.mapValues { Set($0) }
        return actual == picks.mapValues { Set($0) }
    }

    /// Sends several abilities in one request, which the computer saves as a whole or not at all, so the draft
    /// keeps either none of them or all of them.
    private func saveAbilityBatch(_ grants: [Client.AbilityGrant], _ client: Client, _ agent: Agent) async -> Bool {
        let rows = abilities ?? []
        do {
            let results = try await client.grantAbilities(grants, agentID: agent.id)
            guard targetIsCurrent() else { return false }
            acceptAbilityGrants(grants, results)
            return true
        } catch {
            guard targetIsCurrent() else { return false }
            let effect = (error as? ManagementTrackedCallError)?.lostReplyEffect
            let underlying = Self.underlying(error)
            if underlying.managementCode == "save_unconfirmed" { return await recheckUnconfirmedAbilities(grants, underlying, client, agent) }
            let unreadable = underlying is Wire.AbilityGrantBatch.MalformedReply
                || (underlying as? ManagementCallError)?.malformedReply == true
            // An unreadable answer still leaves the save unknown when there is no record of it to read back.
            guard effect != nil || unreadable else {
                await refuseAbilityBatch(grants, rows: rows, error: underlying, client, agent)
                return false
            }
            return await reconcile(sent: { draft in for grant in grants { draft.abilities[grant.id] = nil } }) { [weak self] in
                await self?.checkAbilityGrants(effect, grants, rows: rows, batch: true, client, agent)
            }
        }
    }

    private func acceptAbilityGrants(_ grants: [Client.AbilityGrant], _ results: [Wire.Access]) {
        for (grant, result) in zip(grants, results) { acceptAbilityGrant(grant, result: result) }
    }

    /// Nothing in a refused request was saved. The page says so once, and only abilities the refusal names get
    /// a line of their own.
    private func refuseAbilityBatch(_ grants: [Client.AbilityGrant], rows: [Wire.Ability], error: Error,
                                    _ client: Client, _ agent: Agent) async {
        let code = error.managementCode
        if code == "operator_confirmation_declined" || code == "operator_confirmation_unavailable" {
            status = ConfigurationWords.checkIncomplete
            return
        }
        if let limit = Wire.AbilityGrantBatch.limit(error, requested: grants.count) {
            status = ConfigurationWords.abilityGrantLimit(limit)
            return
        }
        status = ConfigurationWords.notSaved
        guard let named = Wire.AbilityGrantBatch.refused(error, requested: grants.map(\.id)), let first = named.first else { return }
        // Several abilities can be refused for different reasons, and the refusal gives only the first one's.
        // Choices that changed are read again for each, so there the line holds for all of them.
        let changed = code == "ability_changed"
        for grant in grants where changed ? named.contains(grant.id) : grant.id == first {
            await refuseAbility(grant.id, change: grant.change, row: rows.first { $0.ability == grant.id }, error: error, client, agent)
            guard targetIsCurrent() else { return }
        }
        guard changed, named.count > 1 else { return }
        changedChoices = Set(named)
        expandedAbility = first
    }

    /// Reads back an uncertain grant without sending it again. What the computer saved can differ from what was asked
    /// (reading on, but no changes), so this reads its whole answer, not only that there is one.
    private func checkAbilityGrants(_ effect: String?, _ grants: [Client.AbilityGrant], rows: [Wire.Ability], batch: Bool,
                                    _ client: Client, _ agent: Agent) async -> Bool? {
        guard targetIsCurrent() else { return false }
        var finished = true
        if let effect {
            let outcome = await client.management.settledMutation(effect: effect, method: FedOperation.abilityAccessGrant.rawValue)
            guard targetIsCurrent() else { return false }
            switch outcome {
            case .reply(let body):
                if batch, let results = try? Wire.AbilityGrantBatch.confirm(body, granted: grants) {
                    acceptAbilityGrants(grants, results)
                    return true
                }
                if !batch, let grant = grants.first, let result: Wire.Access = try? Client.decode(body),
                   result.state == "granted", grant.changes == nil || result.changes != nil {
                    acceptAbilityGrant(grant, result: result)
                    return true
                }
            case .refused(let error):
                if error.managementCode == "save_unconfirmed" { return await readUnconfirmedAbilities(grants, error, client, agent) }
                if batch { await refuseAbilityBatch(grants, rows: rows, error: error, client, agent) }
                else if let grant = grants.first {
                    await refuseAbility(grant.id, change: grant.change, row: rows.first, error: error, client, agent)
                }
                return false
            case .notSent:
                status = ConfigurationWords.notSaved
                return false
            case .indeterminate: break
            case .unknown: finished = false
            }
        }
        let settled = await readAbilityGrants(grants, rows: rows, client, agent)
        guard targetIsCurrent() else { return false }
        guard let settled else { return nil }
        if !settled.isEmpty {
            acceptAbilityGrants(grants, settled)
            return true
        }
        guard finished else { return nil }
        status = ConfigurationWords.notSaved
        return false
    }

    /// The new settings only confirm the save if every grant matches. An empty array means the list disagrees;
    /// nil means what is saved can't be read.
    private func readAbilityGrants(_ grants: [Client.AbilityGrant], rows: [Wire.Ability],
                                   _ client: Client, _ agent: Agent) async -> [Wire.Access]? {
        guard let fresh = try? await client.abilities(agent.id) else { return nil }
        var results: [Wire.Access] = []
        for grant in grants {
            guard let row = fresh.first(where: { $0.ability == grant.id }), row.state == "granted",
                  grant.changes == nil || row.changes == grant.changes else { return [] }
            results.append(.init(state: row.state, changes: row.changes))
        }
        for grant in grants where rows.contains(where: { $0.ability == grant.id && $0.state == "granted" }) {
            guard let matches = await abilityHasPicks(grant.id, picks: grant.picks, client, agent) else { return nil }
            if !matches { return [] }
        }
        return results
    }

    private func recheckUnconfirmedAbilities(_ grants: [Client.AbilityGrant], _ error: Error, _ client: Client, _ agent: Agent) async -> Bool {
        await reconcile(sent: { draft in for grant in grants { draft.abilities[grant.id] = nil } }) { [weak self] in
            await self?.readUnconfirmedAbilities(grants, error, client, agent)
        }
    }

    private func readUnconfirmedAbilities(_ grants: [Client.AbilityGrant], _ error: Error, _ client: Client, _ agent: Agent) async -> Bool? {
        guard targetIsCurrent() else { return false }
        status = ServiceNotice.read(error.managementMessage)
        guard let fresh = try? await client.abilityList(agent.id) else { return nil }
        guard targetIsCurrent() else { return false }
        abilityMutationVersion += 1
        abilityGrantBatchLimit = fresh.grantBatchLimit
        abilities = fresh.abilities
        for grant in grants {
            let id = grant.id
            draft.abilities[id] = nil
            savedPicks[id] = nil
            abilityEdits[id] = nil
            changedChoices.remove(id)
            abilityErrors[id] = nil
            if let row = fresh.abilities.first(where: { $0.ability == id && $0.state == "granted" }) {
                readGrantedChoices(row, client, agent)
            }
        }
        // The list settles what to show, but does not confirm the save.
        return false
    }

    static func pluginTitle(_ id: String) -> String { id.split(separator: "/").last.map(String.init) ?? id }

    private static func underlying(_ error: Error) -> Error {
        (error as? ManagementTrackedCallError)?.underlying ?? error
    }

    private func reconcile(
        _ effect: String, operation: FedOperation, client: Client, sent: @escaping (inout ConfigurationDraft) -> Void, verify: @escaping () async -> Bool?,
        accept: @escaping () -> Void, refuse: @escaping (Error) async -> Void
    ) async -> Bool {
        await reconcile(sent: sent) { [weak self] in
            await self?.check(effect, operation, client, verify, accept, refuse)
        }
    }

    /// `sent` takes out of a draft what was sent and isn't confirmed.
    private func reconcile(sent: @escaping (inout ConfigurationDraft) -> Void, _ check: @escaping () async -> Bool?) async -> Bool {
        checking = true
        onChange?()
        defer { checking = false }
        switch await check() {
        case .some(let saved): return saved
        case nil:
            sentChanges = sent
            pendingCheck = { [weak self] in
                guard let self, let saved = await check() else { return false }
                if saved && draft.count == 0 && pluginRemovals.isEmpty { status = String(localized: .Configuration.makeupSaved) }
                return true
            }
            return false
        }
    }

    private func check(
        _ effect: String, _ operation: FedOperation, _ client: Client, _ verify: () async -> Bool?,
        _ accept: () -> Void, _ refuse: (Error) async -> Void
    ) async -> Bool? {
        guard targetIsCurrent() else { return false }
        let outcome = await client.management.settledMutation(effect: effect, method: operation.rawValue)
        guard targetIsCurrent() else { return false }
        if case .refused(let error) = outcome { await refuse(error); return false }
        let recorded = await verify()
        guard targetIsCurrent() else { return false }
        if recorded == true { accept(); return true }
        switch outcome {
        case .reply: accept(); return true
        case .notSent: status = ConfigurationWords.notSaved; return false
        case .indeterminate where recorded == false: status = ConfigurationWords.notSaved; return false
        default: return nil
        }
    }

    /// Checks by itself while nobody knows what became of the last change. The subscription to the computer's settings
    /// doesn't do that: it can stay open and bring nothing.
    private func ensurePendingChecks() {
        guard pendingCheckTask == nil, pendingCheck != nil, targetIsCurrent() else { return }
        let pause = pendingCheckPause
        pendingCheckTask = Task { [weak self] in
            while self?.pendingCheck != nil {
                do { try await pause() } catch { break }
                guard let self, targetIsCurrent() else { break }
                await checkAgain()
            }
            // After a cancellation another one can stand in its place.
            if !Task.isCancelled { self?.pendingCheckTask = nil }
        }
    }

    /// Reads once more what became of the last change. Sends nothing.
    func checkAgain() async {
        guard !checking, let pendingCheck else { return }
        checking = true
        onChange?()
        let finished = await pendingCheck()
        checking = false
        if finished { self.pendingCheck = nil }
        onChange?()
    }
}
