import Foundation
import Observation

/// Per-chat read state. Rows may inspect this cache at insertion, but learning a
/// newer view here does not itself ask the transcript to rebuild any row.
@MainActor @Observable final class ToolDisplayStore {
    let notices = SessionNoticesStore()
    private(set) var cache = ToolDisplayCache() { didSet { rowRevision &+= 1 } }
    @ObservationIgnored private(set) var designRevision = 0
    @ObservationIgnored private(set) var rowRevision = 0
    private(set) var unavailableOperations: Set<FedOperation> = [] {
        didSet {
            rowRevision &+= 1
            if unavailableOperations.contains(.displayViews) != oldValue.contains(.displayViews) {
                forgetViewDerivations()
            }
        }
    }
    private(set) var refusedPins: Set<String> = [] {
        didSet {
            rowRevision &+= 1
            if refusedPins != oldValue { forgetViewDerivations() }
        }
    }
    private(set) var missingTemplates: Set<String> = [] { didSet { rowRevision &+= 1 } }

    // Keep a bounded journal rather than consuming changes: one reader may be
    // awaiting a measurement when a later record reaches the store.
    @ObservationIgnored private(set) var recordRevision = 0
    @ObservationIgnored private var oldestRecordRevision = 0
    @ObservationIgnored private var recordJournal: [(revision: Int, keys: Set<String>)] = []
    @ObservationIgnored private var heldViewHalves: (revision: Int, halves: [String: ToolViewHalf])?
    @ObservationIgnored private var heldSummaries: (revision: Int, summaries: [String: String])?

    /// Nil means the reader needs to recheck its presentations after a reset.
    func changedRecordKeys(since revision: Int) -> Set<String>? {
        guard revision >= oldestRecordRevision else { return nil }
        guard revision != recordRevision else { return [] }
        return recordJournal.reversed().prefix { $0.revision > revision }.reduce(into: []) { keys, batch in
            keys.formUnion(batch.keys)
        }
    }

    private func noteRecordChanges(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        recordRevision &+= 1
        recordJournal.append((recordRevision, keys))
        if recordJournal.count > 64 { oldestRecordRevision = recordJournal.removeFirst().revision }
    }

    private func resetRecordJournal() {
        recordRevision &+= 1
        oldestRecordRevision = recordRevision
        recordJournal.removeAll(keepingCapacity: true)
    }

    func view(for pin: String) -> ToolDisplayView? {
        guard !unavailableOperations.contains(.displayViews), !refusedPins.contains(pin) else { return nil }
        return cache.views[pin]
    }

    private var hasTargets: Bool { !qualified.isEmpty }

    private func forgetViewDerivations() {
        heldViewHalves = nil
        heldSummaries = nil
    }

    /// The `summary` cases of every view the reader may use that serves one,
    /// as JSON by pin: what the shared library words a call from.
    var callSummaries: [String: String] {
        // Read before the memo, so an observer of this property also sees a
        // refusal or an unavailable operation that empties it.
        _ = (refusedPins, unavailableOperations, cache.views.count)
        if let heldSummaries, heldSummaries.revision == designRevision { return heldSummaries.summaries }
        let summaries = cache.views.keys.reduce(into: [String: String]()) { result, pin in
            guard let json = view(for: pin)?.json, let fields = ToolCallJSON.decode(json) as? [String: Any],
                  let summary = fields["summary"] as? [Any], !summary.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: summary) else { return }
            result[pin] = String(decoding: data, as: UTF8.self)
        }
        heldSummaries = (designRevision, summaries)
        return summaries
    }

    /// Pairing metadata from views that are currently usable by the reader.
    var viewHalves: [String: ToolViewHalf] {
        if let heldViewHalves, heldViewHalves.revision == designRevision { return heldViewHalves.halves }
        let halves = cache.views.keys.reduce(into: [String: ToolViewHalf]()) { result, pin in
            guard let half = view(for: pin)?.halfOf else { return }
            result[pin] = half
        }
        heldViewHalves = (designRevision, halves)
        return halves
    }

    func template(for digest: String) -> String? {
        guard !unavailableOperations.contains(.displayTemplate), !missingTemplates.contains(digest),
              !failedTemplates.contains(digest) else { return nil }
        return cache.templates[digest]
    }

    private struct AdmissionKey: Hashable {
        let digest: String
        let profile: OccipitalToolTemplateProfile
    }

    // The engine version is fixed for this process. A stored digest identifies
    // immutable JSON, so both acceptance and refusal can be kept for this store.
    @ObservationIgnored private var admissions: [AdmissionKey: ToolRowTemplate?] = [:]

    func admittedTemplate(for digest: String, profile: OccipitalToolTemplateProfile = .row) -> ToolRowTemplate? {
        // A previously admitted template may no longer be available to this draw.
        guard let json = template(for: digest) else { return nil }
        let key = AdmissionKey(digest: digest, profile: profile)
        if let held = admissions[key] { return held }
        didAdmitTemplateForTesting?()
        let admitted = ToolRowTemplate.admit(json: json, digest: digest, version: PushAppDelegate.richUIVersion, profile: profile)
        admissions.updateValue(admitted, forKey: key)
        return admitted
    }

    @ObservationIgnored var didAdmitTemplateForTesting: (() -> Void)?
    @ObservationIgnored var didComputeKnownKeysForTesting: (() -> Void)?

    private let client: any ManagementClient
    private let harness: String
    private let session: String
    private let designs: ToolDesignCopies?
    private var calls: [AgentToolCall] = []
    private var askKeys: Set<String> = []
    private var qualified: [AgentToolCall] = []
    private var knownKeys: Set<String> = []
    private var knownPins: Set<String> = []
    private var onScreen = false
    private(set) var visibilityRevision = 0
    private var chatOnScreen = false
    private var visiblePages = 0
    @ObservationIgnored private let pageReaders = NSHashTable<ToolPageReads>.weakObjects()
    private var generation = 0
    private var pollTask: Task<Void, Never>?
    private var freshReadPending = false
    private var queuedRowPins: [String] = []
    /// Pins that the computer answered it has no view for.
    private var missingPins: Set<String> = []
    /// Calls whose records changed since the shown calls were last given.
    private var newRecordKeys: Set<String> = []
    @ObservationIgnored private(set) var firstViewReadRevision = 0
    private var rowPinReads: [String: ContinuousClock.Instant] = [:] {
        didSet { firstViewReadRevision &+= 1 }
    }
    private var rowPinWaiters: [UUID: (pins: Set<String>, signal: AsyncStream<Void>.Continuation)] = [:]
    var drawGeneration: Int { generation }

    /// What can change a chip-versus-template choice. Result bytes and timing
    /// fill the template's slots without changing that choice.
    struct RowPreparationDesign: Equatable {
        let revision: Int
        let draw: Int
        let refusedPins: Set<String>
        let missingTemplates: Set<String>
        let failedInputs: Set<String>?
        let viewsUnavailable: Bool
        let templatesUnavailable: Bool
    }

    var rowPreparationDesign: RowPreparationDesign {
        RowPreparationDesign(revision: designRevision, draw: drawGeneration, refusedPins: refusedPins,
            missingTemplates: missingTemplates, failedInputs: cache.failedRowInputs,
            viewsUnavailable: unavailableOperations.contains(.displayViews),
            templatesUnavailable: unavailableOperations.contains(.displayTemplate))
    }

    func rowTiming(for call: AgentToolCall) -> ToolSlotTiming {
        ToolSlotTiming(finishedAtMs: call.finishedAtMs.map(Double.init),
            loadingWindowMs: Double(cache.loadingWindowMs), notKept: call.callKey == nil)
    }

    func markRowInputFailed(_ key: String) async {
        cache.failedRowInputs = (cache.failedRowInputs ?? []).union([key])
        persist()
    }

    private let nowMs: @MainActor () -> Int64
    private var readingPins: Set<String> = []
    private var pinWaiters: [CheckedContinuation<Void, Never>] = []
    private var failedPins: Set<String> = []
    private var failedTemplates: Set<String> = []
    private var readingTemplates: Set<String> = []
    private var templateWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var noticePins: Set<String> = []

    init(client: any ManagementClient, harness: String, session: String, designs: ToolDesignCopies? = nil,
         nowMs: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }) {
        self.client = client; self.harness = harness; self.session = session; self.designs = designs
        self.nowMs = nowMs
        if let designs { restore(designs.held) }
    }

    func restore(_ value: ToolDisplayCache) {
        if cache.views != value.views || cache.templates != value.templates {
            designRevision &+= 1
        }
        forgetViewDerivations()
        resetRecordJournal()
        cache = value
    }

    func setOnScreen(_ value: Bool) {
        chatOnScreen = value
        updateEffectiveOnScreen()
    }

    /// Tool pages keep records arriving while they cover their conversation.
    func setPageOnScreen(_ value: Bool) {
        visiblePages = max(0, visiblePages + (value ? 1 : -1))
        updateEffectiveOnScreen()
    }

    private func updateEffectiveOnScreen() {
        let value = chatOnScreen || visiblePages > 0
        if onScreen != value { visibilityRevision &+= 1 }
        onScreen = value
        if value, freshReadPending || !queuedRowPins.isEmpty { startReadTask() }
        if !value {
            pollTask?.cancel()
            finishRowPinReads(Array(rowPinReads.keys))
        }
    }

    func updateShownCalls(_ value: [AgentToolCall], freshDraw: Bool = false) {
        let before = calls
        calls = value
        if freshDraw {
            resetRecordJournal()
            finishRowPinReads(Array(rowPinReads.keys))
            generation &+= 1
            if refusedPins.contains(where: { cache.views[$0] != nil })
                || (unavailableOperations.contains(.displayViews) && !cache.views.isEmpty)
                || (unavailableOperations.contains(.displayTemplate) && !cache.templates.isEmpty) {
                designRevision &+= 1
            }
            unavailableOperations.removeAll(); refusedPins.removeAll(); missingTemplates.removeAll()
            failedPins.removeAll(); failedTemplates.removeAll()
        }
        askAgainForMissingViews(before: before, freshDraw: freshDraw)
        let newAskKeys = Set(value.filter { TranscriptAskQuestion($0) != nil }.compactMap(\.callKey))
        let addedAsk = !newAskKeys.isSubset(of: askKeys)
        askKeys = newAskKeys
        indexShownCalls()
        if addedAsk { freshReadPending = true }
        if onScreen, !freshDraw {
            let pins = orderedUnique(qualified.compactMap(\.schemaPin))
                .filter { rowPinReads[$0] == nil && needsFirstView(for: $0) }
            let deadline = ContinuousClock.now + .seconds(1)
            for pin in pins { rowPinReads[pin] = deadline }
            queuedRowPins += pins
        }
        if addedAsk || !queuedRowPins.isEmpty {
            startReadTask()
        }
    }

    /// A tool that is called for the first time has no view yet, because its
    /// maker is asked for it then. Nothing says when it arrives. So a pin
    /// without a view is asked for again when a call of it begins or changes:
    /// when its record comes, which waits for the view, and at the latest when
    /// it ends.
    private func askAgainForMissingViews(before: [AgentToolCall], freshDraw: Bool) {
        defer { newRecordKeys.removeAll() }
        guard !freshDraw, !missingPins.isEmpty else { return }
        var old: [String: AgentToolCall] = [:]
        func isMissing(_ call: AgentToolCall) -> Bool { call.schemaPin.map(missingPins.contains) == true }
        for call in before where isMissing(call) { if let key = call.callKey { old[key] = call } }
        let pins = Set(calls.lazy.filter { call in
            guard isMissing(call), let key = call.callKey else { return false }
            // Older calls that scroll in say nothing new about their tool.
            guard let held = old[key] else { return call.phase == .running }
            return held != call || self.newRecordKeys.contains(key)
        }.compactMap(\.schemaPin))
        missingPins.subtract(pins)
        refusedPins.subtract(pins)
    }

    private func needsFirstView(for pin: String) -> Bool {
        !unavailableOperations.contains(.displayViews) && cache.views[pin] == nil
            && !refusedPins.contains(pin) && !failedPins.contains(pin)
    }

    func isReadingFirstView(for pin: String) -> Bool { rowPinReads[pin] != nil }

    /// All refreshes waiting on the same read share its deadline. The waiter
    /// times out independently of the transport, which can still fill the cache.
    func waitForFirstViews(_ pins: Set<String>) async -> Set<String> {
        var waiting = pins.intersection(rowPinReads.keys)
        var expired: Set<String> = []
        while let deadline = waiting.compactMap({ rowPinReads[$0] }).min(), !Task.isCancelled {
            let id = UUID()
            let stream = AsyncStream<Void>.makeStream()
            rowPinWaiters[id] = (waiting, stream.continuation)
            let deadlineTask = Task {
                do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                stream.continuation.finish()
            }
            var iterator = stream.stream.makeAsyncIterator()
            _ = await iterator.next()
            deadlineTask.cancel()
            rowPinWaiters.removeValue(forKey: id)
            waiting.formIntersection(rowPinReads.keys)
            let elapsed = waiting.filter { rowPinReads[$0, default: .now] <= .now }
            expired.formUnion(elapsed)
            waiting.subtract(elapsed)
        }
        return expired
    }

    private func finishRowPinReads(_ pins: [String]) {
        let finished = Set(pins.filter { rowPinReads.removeValue(forKey: $0) != nil })
        guard !finished.isEmpty else { return }
        queuedRowPins.removeAll { finished.contains($0) }
        for waiter in rowPinWaiters.values where !waiter.pins.isDisjoint(with: finished) {
            waiter.signal.finish()
        }
    }

    private func indexShownCalls() {
        // Built once per change of the shown calls: a read of views tests every
        // pin against these sets, and again after each awaited reply.
        var qualified: [AgentToolCall] = []
        var keys: Set<String> = []
        var pins: Set<String> = []
        for call in calls {
            guard let key = call.callKey, call.schemaPin != nil || askKeys.contains(key) else { continue }
            qualified.append(call)
            keys.insert(key)
            if let pin = call.schemaPin { pins.insert(pin) }
        }
        self.qualified = qualified
        knownKeys = keys
        knownPins = pins
        didComputeKnownKeysForTesting?()
    }

    /// The Fonso that this ask went to instead of the person, as its record names it.
    func transcriptAskRecipient(for call: AgentToolCall) -> String? {
        call.callKey.flatMap { cache.records[$0] }.flatMap(TranscriptAskRecord.recipientID)
    }

    func transcriptAskRecord(for call: AgentToolCall) -> TranscriptAskRecord {
        guard !call.isError, call.resultIsError != true, call.phase != .unanswered,
              let key = call.callKey else { return .notFiled }
        if let record = cache.records[key] {
            return TranscriptAskRecord.askID(in: record).map(TranscriptAskRecord.filed) ?? .notFiled
        }
        // The record comes a moment after the call.
        guard let finished = call.finishedAtMs else { return .checking }
        return nowMs() - finished < 10_000 ? .checking : .notFiled
    }

    /// Reads the views of the shown calls again: a tool's maker can change one.
    func refreshForFreshDraw() {
        freshReadPending = !qualified.isEmpty
        startReadTask()
    }

    private func startReadTask() {
        guard onScreen, hasTargets, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                // Switching to Conversation can hide the full reader in the
                // same turn it became visible. Leave its work for the next visit.
                guard self.onScreen, !Task.isCancelled else { break }
                if self.freshReadPending {
                    self.freshReadPending = false
                    let epoch = self.generation
                    await self.refresh()
                    if Task.isCancelled, self.generation == epoch, !self.qualified.isEmpty {
                        self.freshReadPending = true
                    }
                } else if !self.queuedRowPins.isEmpty {
                    let pins = self.queuedRowPins
                    self.queuedRowPins.removeAll()
                    let epoch = self.generation
                    await self.readViews(pins, missingOnly: true)
                    if self.generation == epoch, !Task.isCancelled { self.finishRowPinReads(pins) }
                }
            } while self.hasPendingRead && self.onScreen && !Task.isCancelled
            self.pollTask = nil
            if self.onScreen, self.hasPendingRead { self.startReadTask() }
        }
    }

    private var hasPendingRead: Bool { freshReadPending || !queuedRowPins.isEmpty }

    func refresh() async {
        guard onScreen, !qualified.isEmpty else { return }
        let pins = orderedUnique(qualified.compactMap(\.schemaPin))
        let epoch = generation
        await readViews(pins)
        if generation == epoch, !Task.isCancelled { finishRowPinReads(pins) }
    }

    /// Takes the records that came with the chat's own entries. They are what
    /// the computer holds now, so they replace what is held here.
    func receive(records new: [String: ToolCallRecord]) {
        let changed = Set(new.filter { cache.recordsReply(for: $0.key).calls[$0.key] != $0.value }.keys)
        guard !changed.isEmpty else { return }
        cache.mergeRecords(.init(calls: new), requested: changed, replacing: changed)
        noteRecordChanges(changed)
        newRecordKeys.formUnion(changed)
        for reader in pageReaders.allObjects where changed.contains(reader.callKey) { reader.refresh() }
    }

    /// Keep a page's reads paired with the same revision as its template.
    /// The page owns the answers; the store only says when the call has news.
    func pageReads(for call: AgentToolCall, template: ToolRowTemplate) -> ToolPageReads? {
        guard let pin = call.schemaPin, let key = call.callKey, let view = view(for: pin),
              view.page == template.digest else { return nil }
        let reader = ToolPageReads(view: view, callKey: key) { [weak self] message, name in
            guard let self, await self.available(.sessionViewRead, requiresOnScreen: false) else {
                throw CancellationError()
            }
            return try await self.client.toolViewRead(name, messageID: message, callKey: key,
                                                      harness: self.harness, session: self.session)
        }
        if let reader { pageReaders.add(reader) }
        return reader
    }

    /// Whether the chat says that a call still runs.
    func isRunning(_ call: AgentToolCall) -> Bool {
        (calls.last { $0.names.isSameCall(as: call.names) } ?? call).phase == .running
    }

    /// A presented page keeps its explicit read alive while the conversation
    /// behind it is covered. Views remain visibility-gated.
    func detail(for call: AgentToolCall) async -> ToolCallDetailReply? {
        guard let key = call.callKey, call.schemaPin != nil,
              await available(.sessionToolDetail, requiresOnScreen: false) else { return nil }
        do {
            return try await client.toolDetail(key, harness: harness, session: session)
        } catch {
            refuse(error, operation: .sessionToolDetail)
            return nil
        }
    }

    private func available(
        _ operation: FedOperation, requiresOnScreen: Bool = true
    ) async -> Bool {
        guard (!requiresOnScreen || onScreen), !Task.isCancelled,
              (!requiresOnScreen || hasTargets), !unavailableOperations.contains(operation) else { return false }
        guard await client.isOperationAvailable(operation.rawValue) else {
            markUnavailable(operation)
            return false
        }
        return (!requiresOnScreen || onScreen) && !Task.isCancelled && (!requiresOnScreen || hasTargets)
    }

    private func refuse(_ error: Error, operation: FedOperation) {
        if ToolDisplayWire.unavailable(error) { markUnavailable(operation) }
    }

    private func markUnavailable(_ operation: FedOperation) {
        guard unavailableOperations.insert(operation).inserted else { return }
        if operation == .displayViews || operation == .displayTemplate {
            designRevision &+= 1
        }
    }

    struct NoticeTemplates: Sendable {
        let provider: String
        let row: ToolRowTemplate
        let page: ToolRowTemplate?
    }

    func noticeTemplates(for records: [NoticeRecord]) async -> [String: NoticeTemplates] {
        let pins = orderedUnique(records.map(\.view))
        guard !pins.isEmpty else { return [:] }
        noticePins.formUnion(pins)
        _ = await withinNoticeRead {
            await self.readViews(pins, forNotices: true)
        }
        guard !Task.isCancelled else { return [:] }
        return pins.reduce(into: [:]) { templates, pin in
            guard let view = view(for: pin), let provider = view.provider,
                  let digest = view.row, let row = admittedTemplate(for: digest)
            else { return }
            var page: ToolRowTemplate?
            if let digest = view.page {
                guard let admitted = admittedTemplate(for: digest, profile: .page) else { return }
                page = admitted
            }
            templates[pin] = NoticeTemplates(provider: provider, row: row, page: page)
        }
    }

    private func readViews(_ pins: [String], forNotices: Bool = false, missingOnly: Bool = false) async {
        guard !pins.isEmpty, await available(.displayViews, requiresOnScreen: !forNotices) else { return }
        func isCurrent(_ pin: String) -> Bool { forNotices || knownPins.contains(pin) }
        while !readingPins.isDisjoint(with: pins) {
            await withCheckedContinuation { pinWaiters.append($0) }
            guard forNotices || onScreen, !Task.isCancelled else { return }
        }
        guard !unavailableOperations.contains(.displayViews) else { return }
        let eligible = pins.filter {
            isCurrent($0) && !readingPins.contains($0) && !failedPins.contains($0)
                && (!missingOnly || needsFirstView(for: $0))
        }
        for batch in batches(eligible, limit: 64) {
            guard forNotices || onScreen, !Task.isCancelled else { return }
            let epoch = generation
            readingPins.formUnion(batch)
            defer {
                readingPins.subtract(batch)
                let waiters = pinWaiters
                pinWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
            let held = Dictionary(uniqueKeysWithValues: batch.compactMap { pin in cache.views[pin].map { (pin, $0.revision) } })
            do {
                let data = try await client.toolDisplayViews(batch, held: held)
                guard epoch == generation, forNotices || onScreen, !Task.isCancelled else { continue }
                let requested = Set(batch.filter(isCurrent))
                try mergeDesignViews(data, requested: requested, missingOnly: missingOnly)
                    for pin in batch where forNotices || knownPins.contains(pin) {
                    let view = refusedPins.contains(pin) ? nil : cache.views[pin]
                    if let row = view?.row { await readTemplate(row, forNotices: forNotices) }
                    // The transcript only needs the row template. A slow page
                    // template or disk write must not hold up its first draw.
                    if !forNotices, generation == epoch, !Task.isCancelled { finishRowPinReads([pin]) }
                    if let page = view?.page { await readTemplate(page, forNotices: forNotices) }
                }
                persist()
            } catch {
                guard epoch == generation, !Task.isCancelled else { continue }
                refuse(error, operation: .displayViews)
                // A failed batch stays unavailable until a fresh draw, including
                // invalid_params and unknown codes. It never retries itself.
                if batch.contains(where: { !refusedPins.contains($0) || !failedPins.contains($0) }) {
                    designRevision &+= 1
                }
                refusedPins.formUnion(batch)
                failedPins.formUnion(batch)
            }
            if unavailableOperations.contains(.displayViews) { break }
        }
    }

    private func mergeDesignViews(_ data: Data, requested: Set<String>, missingOnly: Bool) throws {
        let previousViews = cache.views
        let previousRefusals = refusedPins
        defer {
            if !refusedPins.isSubset(of: previousRefusals) || requested.contains(where: { pin in
                knownPins.contains(pin) && (previousViews[pin] != cache.views[pin]
                    || (cache.views[pin] != nil && previousRefusals.contains(pin) && !refusedPins.contains(pin)))
            }) { designRevision &+= 1 }
        }
        refusedPins.subtract(requested)
        refusedPins.formUnion(try cache.mergeViews(data, requested: requested))
        forgetViewDerivations()
        missingPins.subtract(requested)
        missingPins.formUnion(requested.filter { cache.views[$0] == nil })
        if missingOnly { refusedPins.formUnion(missingPins.intersection(requested)) }
    }

    private func readTemplate(_ digest: String, forNotices: Bool) async {
        guard cache.templates[digest] == nil, await available(.displayTemplate, requiresOnScreen: !forNotices) else { return }
        while readingTemplates.contains(digest) {
            await withCheckedContinuation { templateWaiters[digest, default: []].append($0) }
            guard !Task.isCancelled else { return }
        }
        guard cache.templates[digest] == nil, !missingTemplates.contains(digest), !failedTemplates.contains(digest) else { return }
        let epoch = generation
        readingTemplates.insert(digest)
        defer {
            readingTemplates.remove(digest)
            templateWaiters.removeValue(forKey: digest)?.forEach { $0.resume() }
        }
        do {
            let data = try await client.toolDisplayTemplate(digest)
            guard epoch == generation, forNotices || onScreen, !Task.isCancelled else { return }
            let wasStored = cache.templates[digest] != nil
            try cache.insertTemplate(data, digest: digest)
            if !wasStored { designRevision &+= 1 }
        } catch {
            guard epoch == generation, !Task.isCancelled else { return }
            refuse(error, operation: .displayTemplate)
            if error.managementCode == "not_found" { missingTemplates.insert(digest) }
            if failedTemplates.insert(digest).inserted { designRevision &+= 1 }
        }
    }

    private func persist() { designs?.keep(cache) }

    private func orderedUnique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private func batches(_ values: [String], limit: Int) -> [[String]] {
        stride(from: 0, to: values.count, by: limit).map { Array(values[$0..<min($0 + limit, values.count)]) }
    }
}
