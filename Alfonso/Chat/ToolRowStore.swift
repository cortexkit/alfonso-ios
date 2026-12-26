import UIKit
import Observation

/// Decisions belong to calls, not cells or grouped runs. Regrouping history,
/// reuse and ordinary refreshes cannot turn a frozen chip into a rich row.
@MainActor
final class ToolRowStore {
    typealias Prepare = @Sendable (ToolRowTemplate, ToolCallTemplateInput, CGFloat, String) async -> ToolRowMeasurement?
    fileprivate struct Selection {
        var call: AgentToolCall
        var view: ToolDisplayView
        var template: ToolRowTemplate
    }
    private enum Decision { case chip, rich(Selection) }
    private var decisions: [String: Decision] = [:]
    private var measurements: [String: [ToolRowMeasureKey: ToolRowPrepared]] = [:]
    private var failedSizes: [String: Set<ToolRowMeasureKey>] = [:]
    private struct PendingKey: Hashable {
        var id: String
        var measure: ToolRowMeasureKey
        var generation: Int?
        var view: String
    }
    private var pending: [PendingKey: Task<ToolRowMeasurement?, Never>] = [:]
    private var recordsSeen: [String: ToolCallRecord] = [:]
    private var failedInputs: Set<String> = []
    private var failedFills: Set<String> = []
    private var liveMessageIDs: Set<String> = []
    private var generation: Int?
    private let prepareRow: Prepare
    private let nowMs: () -> UInt64
    private var remeasuredCalls: Set<String> = []
    private var refilledCalls: Set<String> = []
    private var measurementKeys: [String: ToolRowMeasureKey] = [:]
    var zone = TimeZone.current.identifier
    var textSize = RichTextStyleTable.contentSizeCategory
    #if DEBUG
    var didDecodePreparationViewForTesting: ((String?) -> Void)?
    #endif

    init(nowMs: @escaping () -> UInt64 = { UInt64(Date().timeIntervalSince1970 * 1_000) },
         prepare: @escaping Prepare = { template, input, width, textSize in
             await ToolRowPreparer.shared.prepare(template: template, input: input, width: width, textSize: textSize)
         }) {
        self.nowMs = nowMs; self.prepareRow = prepare
    }

    func beginDraw(_ generation: Int) {
        guard self.generation != generation else { return }
        self.generation = generation
        remeasuredCalls.formUnion(measurements.keys)
        decisions.removeAll(); measurements.removeAll(); failedSizes.removeAll(); recordsSeen.removeAll()
        measurementKeys.removeAll()
        liveMessageIDs.removeAll()
        failedFills.removeAll()
    }

    func keepLivePresentation(messageID: String?) {
        if let messageID, !messageID.isEmpty { liveMessageIDs.insert(messageID) }
    }

    private struct Item {
        var id: String
        var messageID: String?
        var position: Int
        var call: AgentToolCall
    }

    private func items(_ entry: AlfonChatEntry) -> [Item] {
        let messages: [AgentTranscriptMessage]
        switch entry {
        case .turn(let message): messages = message.isFromUser ? [] : [message]
        default: return []
        }
        var offset = 0
        return messages.flatMap { message -> [Item] in
            defer { offset += message.blockSummaries.count }
            return message.toolCalls.filter { message.blockSummaries.indices.contains($0.index) }.map { call in
                Item(id: "\(AlfonChatEntry.turn(message).id):call:\(call.index)", messageID: message.messageID,
                     position: offset + call.index, call: call)
            }
        }
    }

    private func badInput(_ template: ToolRowTemplate, _ call: AgentToolCall) -> String {
        ToolDisplayCache.digest(template.digest + "\n" + (call.input ?? ""))
    }

    private func choose(_ item: Item, display: ToolDisplayStore) {
        guard decisions[item.id] == nil else { return }
        decisions[item.id] = selection(for: item, display: display).map(Decision.rich) ?? .chip
    }

    private func selection(for item: Item, display: ToolDisplayStore) -> Selection? {
        let call = item.call
        guard !liveMessageIDs.contains(item.messageID ?? ""), let pin = call.schemaPin, call.input != nil,
              let view = display.view(for: pin), let digest = rowDigest(view, call: call),
              let template = display.admittedTemplate(for: digest) else { return nil }
        let persistedFailures = display.cache.failedRowInputs
        if !failedInputs.isEmpty || persistedFailures?.isEmpty == false {
            let failureKey = badInput(template, call)
            guard !failedInputs.contains(failureKey), persistedFailures?.contains(failureKey) != true else { return nil }
        }
        return Selection(call: call, view: view, template: template)
    }

    private func rowDigest(_ view: ToolDisplayView, call: AgentToolCall) -> String? {
        #if DEBUG
        didDecodePreparationViewForTesting?(call.callKey)
        #endif
        return view.row
    }

    private func key(_ selected: Selection, width: CGFloat) -> ToolRowMeasureKey {
        ToolRowMeasureKey(digest: selected.template.digest, input: selected.call.input ?? "{}",
            truncatedFields: selected.call.inputTruncatedFields, zone: zone, width: width, textSize: textSize)
    }

    private func noteMeasurement(_ key: ToolRowMeasureKey, for id: String) {
        guard measurementKeys[id] != key else { return }
        measurementKeys[id] = key
        remeasuredCalls.insert(id)
    }

    private func measure(_ selection: Selection, input: ToolCallTemplateInput, id: String,
                         key: ToolRowMeasureKey, epoch: Int?) async -> ToolRowMeasurement? {
        let pendingKey = PendingKey(id: id, measure: key, generation: epoch, view: input.view)
        let task = pending[pendingKey] ?? Task { [prepareRow] in
            await prepareRow(selection.template, input, key.width, key.textSize)
        }
        pending[pendingKey] = task
        let result = await task.value
        pending[pendingKey] = nil
        return result
    }

    func needsPreparation(_ entries: [AlfonChatEntry], width: CGFloat, display: ToolDisplayStore) -> Bool {
        guard width > 0 else { return false }
        var needed = false
        for item in entries.flatMap(items) {
            choose(item, display: display)
            guard case .rich(let selected) = decisions[item.id] else { continue }
            let key = key(selected, width: width)
            if measurements[item.id]?[key] == nil, failedSizes[item.id]?.contains(key) != true { needed = true }
            else { noteMeasurement(key, for: item.id) }
        }
        return needed
    }

    func prepare(_ entries: [AlfonChatEntry], width: CGFloat, display: ToolDisplayStore) async {
        guard width > 0 else { return }
        let epoch = generation
        for item in entries.flatMap(items) {
            choose(item, display: display)
            guard case .rich(let selected) = decisions[item.id] else { continue }
            let key = key(selected, width: width)
            if measurements[item.id]?[key] != nil || failedSizes[item.id]?.contains(key) == true {
                noteMeasurement(key, for: item.id)
                continue
            }
            guard let input = ToolCallTemplateInput.row(for: selected.call, records: display.cache.recordsReply,
                      nowMs: nowMs(), zone: key.zone) else { continue }
            let record = selected.call.callKey.flatMap { display.cache.recordsReply.calls[$0] }
            let measurement = await measure(selected, input: input, id: item.id, key: key, epoch: epoch)
            guard epoch == generation else { return }
            if let measurement {
                var timing = display.rowTiming(for: selected.call)
                timing.fillFailed = failedFills.contains(item.id)
                measurements[item.id, default: [:]][key] = ToolRowPrepared(measurement: measurement,
                    timing: timing)
            } else { failedSizes[item.id, default: []].insert(key) }
            recordsSeen[item.id] = record
            noteMeasurement(key, for: item.id)
        }
        _ = await fillChangedRecords(display: display)
    }

    func rows(for entry: AlfonChatEntry, width: CGFloat) -> [Int: ToolRowPrepared] {
        var rows: [Int: ToolRowPrepared] = [:]
        for item in items(entry) {
            guard case .rich(let selected) = decisions[item.id],
                  let prepared = measurements[item.id]?[key(selected, width: width)] else { continue }
            rows[item.position] = prepared
        }
        return rows
    }

    struct Changes {
        var remeasured: Set<String> = []
        var refilled: Set<String> = []
    }

    /// Resolve call changes against the current grouping: loading older history
    /// can move a call into a different tool-run entry before the next snapshot.
    func takeUnreported(in entries: [AlfonChatEntry]) -> Changes {
        defer { remeasuredCalls.removeAll(); refilledCalls.removeAll() }
        guard !remeasuredCalls.isEmpty || !refilledCalls.isEmpty else { return Changes() }
        var changes = Changes()
        for entry in entries {
            let calls = Set(items(entry).map(\.id))
            if !calls.isDisjoint(with: remeasuredCalls) { changes.remeasured.insert(entry.id) }
            else if !calls.isDisjoint(with: refilledCalls) { changes.refilled.insert(entry.id) }
        }
        return changes
    }

    /// Late fills always use the frozen template and width. A nonconforming
    /// fill hides the Slots but never replaces the frame already in the list.
    func fillChangedRecords(display: ToolDisplayStore) async -> Bool {
        let epoch = generation
        var changed = false
        for (id, decision) in decisions {
            guard case .rich(let selected) = decision else { continue }
            let record = selected.call.callKey.flatMap { display.cache.recordsReply.calls[$0] }
            let sizes = measurements[id] ?? [:]
            let timing = display.rowTiming(for: selected.call)
            guard recordsSeen[id] != record || sizes.values.contains(where: {
                var previous = $0.timing; previous.fillFailed = false
                return previous != timing
            }) else { continue }
            recordsSeen[id] = record
            for (key, previous) in sizes {
                guard let input = ToolCallTemplateInput.row(for: selected.call, records: display.cache.recordsReply,
                    nowMs: nowMs(), zone: key.zone) else { continue }
                let filled = !failedFills.contains(id)
                    ? await prepareRow(selected.template, input, key.width, key.textSize) : nil
                guard epoch == generation else { return changed }
                guard recordsSeen[id] == record else { continue }
                var next = previous
                next.revision = UUID(); next.timing = timing
                if let filled, abs(filled.height - previous.measurement.height) <= 0.01 {
                    next.measurement = filled
                } else {
                    next.timing.fillFailed = true
                    failedInputs.insert(badInput(selected.template, selected.call))
                    failedFills.insert(id)
                    await display.markRowInputFailed(badInput(selected.template, selected.call))
                }
                measurements[id]?[key] = next
                refilledCalls.insert(id)
                changed = true
            }
        }
        return changed
    }

    func observeRecords(display: ToolDisplayStore, onFill: @escaping @MainActor () -> Void) {
        observeChanges(display: display) { [weak self, weak display] in
            guard let self, let display else { return }
            self.observeRecords(display: display, onFill: onFill)
            if await self.fillChangedRecords(display: display) { onFill() }
        }
    }

    func observeChanges(display: ToolDisplayStore, onChange: @escaping @MainActor () async -> Void) {
        withObservationTracking {
            _ = display.cache
            _ = display.drawGeneration
            _ = display.unavailableOperations
            _ = display.refusedPins
            _ = display.missingTemplates
        } onChange: {
            Task { @MainActor in await onChange() }
        }
    }
}

extension ToolRowStore {
    /// One measured entry, at one width. A failed preparation still stores the
    /// call and display view so an unchanged refresh cannot retry it.
    struct Presentation {
        fileprivate var calls: [CallIdentity: MeasuredCall] = [:]
        fileprivate var timedOutCalls: Set<CallIdentity> = []

        var rows: [Int: ToolRowPrepared] {
            Dictionary(uniqueKeysWithValues: calls.values.compactMap { call in
                call.prepared.map { (call.position, $0) }
            })
        }
    }

    fileprivate struct CallIdentity: Hashable {
        let key: String?
        let fallback: String?
    }

    fileprivate struct MeasuredCall {
        var position: Int
        var call: AgentToolCall
        var view: ToolDisplayView
        var template: ToolRowTemplate?
        var prepared: ToolRowPrepared?
        var record: ToolCallRecord?
    }

    private func transcriptItems(_ entry: AlfonChatEntry) -> [Item] {
        if case let .turn(message) = entry,
           message.unreadable || message.isHostOnly || message.isSystemPrompt || message.notice != nil { return [] }
        // Chat Views turns actual messages into message parts. A tool with
        // the same name can still be an ordinary call with its own view.
        return items(entry)
    }

    func transcriptCallKeys(_ entry: AlfonChatEntry) -> Set<String> {
        Set(transcriptItems(entry).compactMap { $0.call.callKey })
    }

    private func identity(_ item: Item) -> CallIdentity {
        CallIdentity(key: item.call.callKey, fallback: item.call.callKey == nil ? item.id : nil)
    }

    func rows(for entry: AlfonChatEntry, presentation: Presentation) -> [Int: ToolRowPrepared] {
        var rows: [Int: ToolRowPrepared] = [:]
        for item in transcriptItems(entry) {
            rows[item.position] = presentation.calls[identity(item)]?.prepared
        }
        return rows
    }

    private func drawnCalls(in entry: AlfonChatEntry?) -> Set<CallIdentity> {
        guard let entry else { return [] }
        return Set(transcriptItems(entry).map(identity))
    }

    func needsEntryPreparation(_ entry: AlfonChatEntry, previous: Presentation?,
                               preservingCallsIn drawn: AlfonChatEntry?, waitForNewPins: Bool,
                               display: ToolDisplayStore) -> Bool {
        let frozen = drawnCalls(in: drawn)
        return transcriptItems(entry).contains { item in
            let id = identity(item)
            guard !frozen.contains(id), previous?.timedOutCalls.contains(id) != true else { return false }
            return firstViewPin(for: item, waitForNewPins: waitForNewPins, display: display) != nil
                || newChoice(for: item, held: previous?.calls[id], display: display) != nil
        }
    }

    private func firstViewPin(for item: Item, waitForNewPins: Bool, display: ToolDisplayStore) -> String? {
        guard waitForNewPins, item.call.input != nil, let pin = item.call.schemaPin,
              display.isReadingFirstView(for: pin) else { return nil }
        return pin
    }

    private enum EntryChoice {
        case chip(ToolDisplayView)
        case row(Selection)
    }

    private func newChoice(for item: Item, held: MeasuredCall?, display: ToolDisplayStore) -> EntryChoice? {
        let call = item.call
        guard let pin = call.schemaPin, let view = display.view(for: pin) else { return nil }
        if let held, held.view == view, held.call.input == call.input,
           held.call.inputTruncatedFields == call.inputTruncatedFields { return nil }
        if let selected = selection(for: item, display: display) { return .row(selected) }
        // A manifest and its template can arrive separately. Keep a measured
        // row until the newer revision can actually be accepted or rejected.
        if held != nil, rowDigest(view, call: call).map({ display.template(for: $0) != nil }) ?? true { return .chip(view) }
        return nil
    }

    func prepareEntry(_ entry: AlfonChatEntry, width: CGFloat, previous: Presentation?,
                      preservingCallsIn drawn: AlfonChatEntry?, waitForNewPins: Bool,
                      display: ToolDisplayStore) async -> Presentation {
        var result = Presentation()
        let frozen = drawnCalls(in: drawn)
        var waiting: [(item: Item, pin: String)] = []
        func prepare(_ item: Item) async {
            let id = identity(item)
            guard let choice = newChoice(for: item, held: result.calls[id], display: display),
                  let call = await prepareCall(item, choice: choice, entryID: entry.id, width: width, display: display)
            else { return }
            result.calls[id] = call
        }
        for item in transcriptItems(entry) {
            let id = identity(item)
            if var held = previous?.calls[id] {
                held.position = item.position
                result.calls[id] = held
            }
            if previous?.timedOutCalls.contains(id) == true {
                result.timedOutCalls.insert(id)
                continue
            }
            guard !frozen.contains(id) else { continue }
            if let pin = firstViewPin(for: item, waitForNewPins: waitForNewPins, display: display) {
                waiting.append((item, pin))
            } else {
                await prepare(item)
            }
        }
        if !waiting.isEmpty {
            let expired = await display.waitForFirstViews(Set(waiting.map(\.pin)))
            for (item, pin) in waiting {
                // A late reply must not reopen the choice before the staged
                // chip makes it into the snapshot.
                if expired.contains(pin) { result.timedOutCalls.insert(identity(item)) }
                else { await prepare(item) }
            }
        }
        return result
    }

    private func prepareCall(_ item: Item, choice: EntryChoice, entryID: String, width: CGFloat,
                             display: ToolDisplayStore) async -> MeasuredCall? {
        switch choice {
        case .chip(let view): return MeasuredCall(position: item.position, call: item.call, view: view)
        case .row(let selected):
            let records = display.cache.recordsReply(for: item.call.callKey)
            guard let input = ToolCallTemplateInput.row(for: item.call, records: records,
                                                        nowMs: nowMs(), zone: zone) else { return nil }
            let record = item.call.callKey.flatMap { records.calls[$0] }
            let measurement = await measure(selected, input: input, id: "\(entryID):\(identity(item).key ?? item.id)",
                                            key: key(selected, width: width), epoch: display.drawGeneration)
            return MeasuredCall(position: item.position, call: selected.call, view: selected.view,
                template: selected.template,
                prepared: measurement.map { ToolRowPrepared(measurement: $0, timing: display.rowTiming(for: item.call)) },
                record: record)
        }
    }

    func keepingCurrentFills(in staged: Presentation, current: Presentation?) -> Presentation {
        guard let current else { return staged }
        var result = staged
        for (id, var call) in staged.calls {
            guard let filled = current.calls[id], let prepared = filled.prepared,
                  call.prepared?.presentationID == prepared.presentationID else { continue }
            call.prepared = prepared
            call.record = filled.record
            result.calls[id] = call
        }
        return result
    }

    func refillEntry(_ entry: AlfonChatEntry, width: CGFloat, previous: Presentation, records: ToolCallRecordsReply,
                     display: ToolDisplayStore) async -> Presentation? {
        var next = previous
        var changed = false
        for item in transcriptItems(entry) {
            let id = identity(item)
            guard var held = previous.calls[id], var prepared = held.prepared else { continue }
            let record = item.call.callKey.flatMap { records.calls[$0] }
            let factsChanged = held.record?.record != record?.record || held.record?.completion != record?.completion
                || held.record?.start != record?.start
            var timing = display.rowTiming(for: item.call)
            timing.fillFailed = prepared.timing.fillFailed
            guard factsChanged || timing != prepared.timing else { continue }
            if factsChanged, !timing.fillFailed, let template = held.template {
                if let input = ToolCallTemplateInput.row(for: held.call, records: records, nowMs: nowMs(), zone: zone),
                   let filled = await prepareRow(template, input, width, textSize),
                   let patched = prepared.measurement.fillingSlots(from: filled) {
                    prepared.measurement = patched
                } else {
                    timing.fillFailed = true
                    await display.markRowInputFailed(badInput(template, held.call))
                }
            }
            prepared.revision = UUID()
            prepared.timing = timing
            held.prepared = prepared
            held.record = record
            next.calls[id] = held
            changed = true
        }
        return changed ? next : nil
    }
}
