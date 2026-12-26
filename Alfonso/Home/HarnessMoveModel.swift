import Foundation
import Observation

/// Shared by the details page and chat. The fleet line does not need this reader.
@MainActor @Observable final class HarnessMoveModel {
    let agentID: String
    private(set) var detailsMove: HarnessMoveRecord?
    /// The chat's last line while the chat shows and a move is open; nil
    /// otherwise, and the chat then ends with no line.
    private(set) var chatLine: SummarizerProgress?
    private(set) var startOffered = false
    private(set) var stopOffered = false
    private(set) var stopNotice: String?
    private(set) var changing = false
    private(set) var names: ModelNamesStore
    /// What `agent.switch_targets` last said for this Fonso, in its order; nil
    /// before the first read, after a failed read, or when the computer doesn't
    /// offer the read.
    private(set) var moveOptions: [HarnessMoveOption]?

    @ObservationIgnored private var client: any ManagementClient
    @ObservationIgnored private var detailVisible = false
    @ObservationIgnored private var chatVisible = false
    @ObservationIgnored private var name: String
    @ObservationIgnored private var fleetMove: HarnessMoveSummary?
    @ObservationIgnored private var last: HarnessMoveRecord?
    @ObservationIgnored private var observedID: String?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var offerRead: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// Counts client changes, so a read from the previous client is dropped.
    @ObservationIgnored private var clientChanges = 0
    @ObservationIgnored private var updates = 0
    @ObservationIgnored private var watchOpen = false

    init(row: AgentFleetRow, client: any ManagementClient) {
        agentID = row.id
        name = row.displayName ?? row.id
        fleetMove = row.harnessMove
        self.client = client
        names = .shared(client: client)
    }

    deinit {
        reader?.cancel()
        offerRead?.cancel()
    }

    func update(row: AgentFleetRow, client newClient: (any ManagementClient)?) {
        name = row.displayName ?? row.id
        fleetMove = row.harnessMove
        if let newClient, (client as AnyObject) !== (newClient as AnyObject) {
            stopReading()
            client = newClient
            clientChanges += 1
            names = .shared(client: newClient)
            setOffers(false, false)
            moveOptions = nil
            offerRead?.cancel()
            offerRead = nil
            last = nil
            detailsMove = nil
            observedID = nil
            updateReading()
            updateOffers()
        }
        publish()
    }

    func setDetailsVisible(_ visible: Bool) {
        guard detailVisible != visible else { return }
        detailVisible = visible
        if visible {
            observedID = last?.isOpen == true ? last?.switchId : fleetMove?.switchId
            publish()
        } else {
            detailsMove = nil
            stopNotice = nil
        }
        updateReading()
        updateOffers()
    }

    func setChatVisible(_ visible: Bool) {
        guard chatVisible != visible else { return }
        chatVisible = visible
        updateReading()
    }

    private func updateReading() {
        guard detailVisible || chatVisible else {
            if reader != nil { stopReading() }
            return
        }
        guard reader == nil else { return }
        let token = generation
        let client = client
        let id = agentID
        let loop = WatchLoop(client: client, request: { HarnessMoveWire.watchRequest(agentID: id) },
            apply: { [weak self] data in
                let record = try HarnessMoveWire.status(data)
                guard let self, self.generation == token else { return }
                self.apply(record)
            }, openChanged: { [weak self] opened in
                guard let self, self.generation == token else { return }
                self.watchOpen = opened
            })
        reader = Task { [weak self] in
            async let watch: Void = loop.run()
            while !Task.isCancelled {
                if self?.watchOpen == false, await self?.readStatus() == true { loop.retryAfterReconnect() }
                try? await Task.sleep(for: .seconds(10))
            }
            await watch
        }
    }

    private func stopReading() {
        generation += 1
        reader?.cancel()
        reader = nil
        watchOpen = false
        chatLine = nil
        last = nil
    }

    @discardableResult
    private func readStatus() async -> Bool {
        let token = generation
        let before = updates
        do {
            guard await client.isOperationAvailable(FedOperation.agentSwitchStatus.rawValue) else { return false }
            let record = try await client.harnessMoveStatus(agentID: agentID)
            guard !Task.isCancelled, token == generation else { return false }
            if before == updates { apply(record) }
            return true
        } catch { return false }
    }

    private func apply(_ record: HarnessMoveRecord?) {
        guard record == nil || record?.agentId == agentID else { return }
        updates += 1
        if last != record { stopNotice = nil }
        last = record
        publish()
    }

    private func publish() {
        let line = chatVisible ? last.flatMap { HarnessMoveWords.chatLine($0, name: name, now: Date()) } : nil
        if chatLine != line { chatLine = line }
        if let move = last, move.isOpen, detailVisible { observedID = move.switchId }
        guard detailVisible else { return }
        let card = last.flatMap { $0.isOpen || $0.switchId == observedID || $0.switchId == fleetMove?.switchId ? $0 : nil }
        // A terminal card stays until this visit ends, even if the server drops its record.
        if let card, detailsMove != card { detailsMove = card }
        if card == nil, detailsMove?.isOpen == true { detailsMove = nil }
    }

    private func updateOffers() {
        offerRead?.cancel()
        offerRead = nil
        guard detailVisible else { return }
        let client = client
        offerRead = Task { [weak self] in
            async let start = client.isOperationAvailable(FedOperation.agentSwitchHarness.rawValue)
            async let stop = client.isOperationAvailable(FedOperation.agentSwitchHarnessCancel.rawValue)
            let offers = await (start, stop)
            guard !Task.isCancelled else { return }
            self?.setOffers(offers.0, offers.1)
            // Read the targets ahead, so the sheet opens with the computer's list.
            if offers.0 { await self?.refreshMoveOptions() }
        }
    }

    /// Reads which harnesses the Fonso can move to now. Leaves `moveOptions`
    /// nil when the read fails or the computer doesn't offer it, and the
    /// sheet then lists the harnesses this build knows.
    @discardableResult
    func refreshMoveOptions() async -> [HarnessMoveOption]? {
        let client = client
        let token = clientChanges
        var options: [HarnessMoveOption]?
        if await client.isOperationAvailable(FedOperation.agentSwitchTargets.rawValue) {
            options = try? await client.harnessMoveOptions(agentID: agentID)
        }
        guard !Task.isCancelled, token == clientChanges else { return moveOptions }
        if moveOptions != options { moveOptions = options }
        return options
    }

    private func setOffers(_ start: Bool, _ stop: Bool) {
        if startOffered != start { startOffered = start }
        if stopOffered != stop { stopOffered = stop }
    }

    private var modelLists: HeadModelChoicesStore { .shared(client: client) }

    private func listKey(_ destination: HarnessMoveWords.Destination) -> HeadModelChoicesStore.Key {
        .init(runnerModule: destination.runner, harness: destination.harness)
    }

    func choices(for destination: HarnessMoveWords.Destination) async throws -> [HeadModelChoice] {
        try await modelLists.refresh(listKey(destination))
    }

    /// Why there's no model to pick, if the computer says so.
    func noChoices(for destination: HarnessMoveWords.Destination, computer: String) -> String? {
        modelLists.emptySentence(for: listKey(destination), computer: computer)
    }

    func waitsForStart(of destination: HarnessMoveWords.Destination, while isShown: @MainActor () -> Bool) async -> Bool {
        await modelLists.waitsForStart(listKey(destination), while: isShown)
    }

    func start(_ target: HarnessMoveTarget, noticeShown: Bool = false) async throws {
        let token = generation
        let started: HarnessMoveWire.Started
        do {
            started = try await client.startHarnessMove(agentID: agentID, to: target, noticeShown: noticeShown)
        } catch {
            // A missing reply doesn't prove the move didn't start. Read its status
            // without repeating the start or overwriting updates received while the read was in flight.
            let before = updates
            guard error.managementCode == nil, !Task.isCancelled, token == generation,
                  let move = try? await client.harnessMoveStatus(agentID: agentID),
                  !Task.isCancelled, token == generation, move.agentId == agentID, move.isOpen else { throw error }
            observedID = move.switchId
            if before == updates { apply(move) } else { publish() }
            return
        }
        guard token == generation else { return }
        observedID = started.switchId
        publish()
        Task { [weak self] in
            guard let self, self.generation == token, self.detailVisible || self.chatVisible else { return }
            await self.readStatus()
        }
    }

    func retry() async {
        guard !changing, let move = detailsMove, move.state == "stuck" else { return }
        changing = true
        defer { changing = false }
        try? await start(move.to)
    }

    func stop() async {
        guard !changing, let move = detailsMove, move.cancellable else { return }
        changing = true
        defer { changing = false }
        let token = generation
        let before = updates
        do {
            let record = try await client.cancelHarnessMove(switchID: move.switchId)
            if token == generation, before == updates { apply(record) }
        } catch {
            guard token == generation else { return }
            if error.managementCode == "switch_not_cancellable" {
                await readStatus()
                if token == generation { stopNotice = HarnessMoveWords.stopTooLate }
            }
        }
    }
}
