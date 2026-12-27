import Foundation
import Observation
import os

/// The quota readings of every paired computer that serves them, for the
/// Quotas page.
///
/// Owned by `AppEnvironment` for the app's life, so the page opens on what it
/// last read. The page's own task drives the reading (`follow()`), so nothing
/// is read while the page is away. For each computer it reads at once, then
/// keeps insula's `usage.watch` open and reads again after its notices, at
/// most once per `noticeGap` (`NoticeReadPacer`): insula sends one whenever an
/// account's row changes, about once a minute per account. Where the watch
/// isn't offered, or ends within a minute of opening, the computer is read
/// every `refreshInterval` instead and the watch is tried again after each
/// read.
@MainActor
@Observable
final class QuotasModel {
    static let refreshInterval: Duration = .seconds(60)
    static let noticeGap: Duration = .seconds(15)
    nonisolated static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "quotas")

    struct Computer: Identifiable {
        let id: String
        let name: String
        let client: any ManagementClient
    }

    /// What one computer has served.
    struct Served {
        var reading: QuotaReading?
        /// The computer doesn't offer `usage.get`.
        var unavailable = false
        /// The latest read failed; `reading` is the one before it.
        var lastReadFailed = false
        /// The computer serves `usage.use_saved_reset`.
        var offersSavedReset = false
    }

    let computers: [Computer]
    private(set) var served: [String: Served] = [:]
    @ObservationIgnored private var readGenerations: [String: UUID] = [:]
    /// Whether every computer has been asked at least once.
    private(set) var readOnce = false

    /// Waits between reads. Tests replace it to decide when a wait ends.
    @ObservationIgnored var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored private let noticeReads: NoticeReadPacer
    @ObservationIgnored private let resetRequests: SavedResetRequests
    // UserDefaults isn't observed; advancing this value redraws holds after saved-reset request state changes.
    private var resetRevision = 0
    private struct ResetFlight { let kind: String? }
    private var resetsInFlight: [String: ResetFlight] = [:]
    private var seatsAwaitingRead: [String: Set<String>] = [:]

    init(computers: [Computer], noticeGap: Duration = QuotasModel.noticeGap, defaults: UserDefaults = AppStores.current.settings) {
        self.computers = computers
        noticeReads = NoticeReadPacer(gap: noticeGap)
        resetRequests = SavedResetRequests(defaults: defaults)
    }

    /// The computers that served a reading, in pairing order.
    var readings: [(computer: Computer, reading: QuotaReading)] {
        computers.compactMap { computer in served[computer.id]?.reading.map { (computer, $0) } }
    }

    var accounts: [QuotaAccounts.Provider] {
        QuotaAccounts.join(readings.map { .init(id: $0.computer.id, entries: $0.reading.entries) })
    }

    var displayNames: [String: String] {
        if let computer = computers.first, computers.count == 1 { return [computer.id: computer.name] }
        let names = Dictionary(computers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let labels = ComputerDisplayNames(names: names)
        return names.reduce(into: [:]) { $0[$1.key] = labels.label(for: $1.key) ?? $1.value }
    }

    /// No computer offers quota readings.
    var noneAvailable: Bool {
        readOnce && computers.allSatisfy { served[$0.id]?.unavailable ?? false }
    }

    /// The computers whose latest read failed, and whether the page still has an earlier reading of theirs.
    var unanswered: [Unanswered] {
        let names = displayNames
        return computers.compactMap { computer in
            guard let served = served[computer.id], served.lastReadFailed else { return nil }
            return Unanswered(name: names[computer.id] ?? computer.name, wasRead: served.reading != nil)
        }
    }

    struct Unanswered: Equatable {
        let name: String
        let wasRead: Bool

        /// Computers can report the same account, so a missing one may leave nothing out.
        var line: String {
            wasRead ? String(localized: .Quotas.quotasSilentRead(computer: name))
                : String(localized: .Quotas.quotasSilentUnread(computer: name))
        }
    }

    /// Follows every computer until the calling task is cancelled. Called
    /// from the page's task.
    func follow() async {
        await withTaskGroup(of: Void.self) { group in
            for (index, computer) in computers.enumerated() {
                group.addTask { await self.follow(computer, index: index) }
            }
        }
        noticeReads.cancel()
    }

    private func follow(_ computer: Computer, index: Int) async {
        var firstRead = true
        while !Task.isCancelled {
            await ManagementReadPriority.withBackground(if: !firstRead) { await read(computer) }
            firstRead = false
            if served[computer.id]?.unavailable == true {
                await sleep(Self.refreshInterval)
                continue
            }
            let opened = ContinuousClock.now
            guard let watch = try? await computer.client.watch(
                method: FedOperation.usageWatch.rawValue, params: [:])
            else {
                await sleep(Self.refreshInterval)
                continue
            }
            for await event in watch.events {
                guard case .notice = event else { break }
                noticeReads.noticed(index) { [weak self] in
                    Task { await ManagementReadPriority.withBackground { await self?.read(computer) } }
                }
            }
            await watch.cancel()
            // A watch that ended soon after opening, such as one the computer
            // refused, falls back to the poll's wait before it's tried again.
            if ContinuousClock.now - opened < .seconds(60) {
                await sleep(Self.refreshInterval)
            }
        }
    }

    struct SavedResetTarget {
        let computerID: String
        let entry: QuotaEntry
        let inFlight: Bool
        let offersHold: Bool
        let hasReplyToCheck: Bool
        let openKind: String?
        let openRequestID: String?
        let allowedKinds: Set<String>
    }

    func savedResetTarget(for account: QuotaAccounts.Account, at date: Date? = nil) -> SavedResetTarget {
        let time = date ?? now()
        let route = savedResetRoute(account.entry, readingComputerID: account.readingComputerID, at: time)
        let entry = route.id == account.readingComputerID ? account.entry :
            served[route.id]?.reading?.entries.first { $0.identity == account.entry.identity } ?? account.entry
        let openKind = openSavedResetKind(entry, computerID: route.id, at: time)
        func knownKinds(_ entry: QuotaEntry) -> Set<String> {
            Set(entry.savedResets?.availableKinds.filter { $0.isKnown && (openKind == nil || $0.kind == openKind) }.map(\.kind) ?? [])
        }
        return SavedResetTarget(computerID: route.id, entry: entry, inFlight: route.inFlight,
            offersHold: offersSavedReset(account.entry, computerID: route.id) && offersSavedReset(entry, computerID: route.id),
            hasReplyToCheck: hasSavedResetToCheck(entry, computerID: route.id, at: time),
            openKind: openKind, openRequestID: openRequest(entry, computerID: route.id, at: time)?.id,
            allowedKinds: knownKinds(account.entry).intersection(knownKinds(entry)))
    }

    struct SavedResetReply {
        let computerID: String
        let kind: String?
        let outcome: SavedResetOutcome
        let requestID: String?
        /// The computer's reason for ``outcome``, only to say it.
        var causes: Trouble.Causes? = nil
    }

    func useSavedReset(for account: QuotaAccounts.Account, kind: String? = nil) async -> SavedResetReply {
        let time = now()
        let target = savedResetTarget(for: account, at: time)
        guard !target.inFlight, target.offersHold, kind.map(target.allowedKinds.contains) ?? true else {
            return .init(computerID: target.computerID, kind: kind, outcome: .notSent, requestID: target.openRequestID)
        }
        let answer = await answerToSavedReset(target.entry, computerID: target.computerID, kind: kind, at: time), outcome = answer.outcome
        let requestID = outcome.settlesRequest ? nil : openRequest(target.entry, computerID: target.computerID, at: time)?.id
        return .init(computerID: target.computerID, kind: kind, outcome: outcome, requestID: requestID, causes: answer.causes)
    }

    func checkSavedReset(for account: QuotaAccounts.Account) async -> SavedResetReply? {
        let time = now()
        let target = savedResetTarget(for: account, at: time)
        guard !target.inFlight, let answer = await answerToSavedResetCheck(target.entry, computerID: target.computerID, at: time)
        else { return nil }
        return .init(computerID: target.computerID, kind: target.openKind, outcome: answer.outcome, requestID: target.openRequestID,
                     causes: answer.causes)
    }

    private func openRequest(_ entry: QuotaEntry, computerID: String, at time: Date) -> SavedResetRequests.Request? {
        guard let account = entry.account else { return nil }
        return resetRequests.openRequest(for: savedResetKey(entry, account: account, computerID: computerID), at: time)
    }

    private func savedResetRoute(_ entry: QuotaEntry, readingComputerID: String, at time: Date) -> (id: String, inFlight: Bool) {
        _ = resetRevision
        guard let account = entry.account else { return (readingComputerID, false) }
        // A paired computer can still have an unsettled request after it stops reporting the row.
        let states = computers.compactMap { computer -> SavedResetRouting.ComputerState? in
            guard entry.canShareAcrossComputers || computer.id == readingComputerID else { return nil }
            let key = savedResetKey(entry, account: account, computerID: computer.id)
            // Legacy keys are raw strings. A byte-different account must not pin another computer.
            let otherComputer = computer.id != readingComputerID
            let inFlight = otherComputer ? resetsInFlight.keys.contains { $0.utf8.elementsEqual(key.utf8) } : resetsInFlight[key] != nil
            return .init(id: computer.id, hasOpenRequest: resetRequests.openRequest(for: key, at: time, exactKey: otherComputer) != nil,
                         inFlight: inFlight)
        }
        return (SavedResetRouting.computerID(reading: readingComputerID, states: states), states.contains(where: \.inFlight))
    }

    /// Offers a hold only for a supported provider and, for Claude, a known
    /// kind, on a computer that serves `usage.use_saved_reset`.
    func offersSavedReset(_ entry: QuotaEntry, computerID: String) -> Bool {
        guard let account = entry.account, (entry.savedResets?.availableCount ?? 0) > 0,
              served[computerID]?.offersSavedReset == true,
              entry.provider == "codex" || (entry.provider == "claude"
                && entry.savedResets?.availableKinds.contains(where: \.isKnown) == true)
        else { return false }
        return seatsAwaitingRead[computerID]?.contains(savedResetKey(entry, account: account, computerID: computerID)) != true
    }

    func canUseSavedReset(_ entry: QuotaEntry, computerID: String, kind: String, at date: Date? = nil) -> Bool {
        _ = resetRevision
        guard offersSavedReset(entry, computerID: computerID), entry.provider == "claude",
              let account = entry.account,
              entry.savedResets?.availableKinds.contains(where: { $0.kind == kind && $0.isKnown }) == true
        else { return false }
        let key = savedResetKey(entry, account: account, computerID: computerID)
        guard resetsInFlight[key] == nil else { return false }
        guard let open = resetRequests.openRequest(for: key, at: date ?? now()) else { return true }
        return open.kind == kind
    }

    func openSavedResetKind(_ entry: QuotaEntry, computerID: String, at date: Date? = nil) -> String? {
        _ = resetRevision
        guard let account = entry.account else { return nil }
        let key = savedResetKey(entry, account: account, computerID: computerID)
        return resetsInFlight[key]?.kind ?? resetRequests.openRequest(for: key, at: date ?? now())?.kind
    }

    /// Uses one of the account's saved resets on the computer that served it.
    /// A hold repeats a still-open request's ID (`SavedResetRequests`), instead
    /// of using a second reset.
    func useSavedReset(_ entry: QuotaEntry, computerID: String, kind: String? = nil, at date: Date? = nil) async -> SavedResetOutcome {
        await answerToSavedReset(entry, computerID: computerID, kind: kind, at: date).outcome
    }

    private func answerToSavedReset(_ entry: QuotaEntry, computerID: String, kind: String?, at date: Date?) async -> SavedResetAnswer {
        let sentAt = date ?? now()
        let route = savedResetRoute(entry, readingComputerID: computerID, at: sentAt)
        guard let computer = computers.first(where: { $0.id == computerID }),
              let account = entry.account, route.id == computerID, !route.inFlight
        else { return .init(.notSent) }
        let key = savedResetKey(entry, account: account, computerID: computerID)
        if entry.provider == "claude" {
            guard let kind, canUseSavedReset(entry, computerID: computerID, kind: kind, at: sentAt) else { return .init(.notSent) }
        } else if entry.provider != "codex" || kind != nil { return .init(.notSent) }
        guard seatsAwaitingRead[computerID]?.contains(key) != true,
              let request = resetRequests.request(for: key, kind: kind, sendingAt: sentAt)
        else { return .init(.notSent) }
        resetsInFlight[key] = ResetFlight(kind: kind)
        resetRevision += 1
        defer { resetsInFlight[key] = nil }
        let answer: SavedResetAnswer
        do {
            let reply = try await computer.client.callTracked(
                method: FedOperation.usageUseSavedReset.rawValue,
                 params: request.params(provider: entry.provider, account: account, personId: entry.personId))
            answer = SavedResetAnswer(reply: reply.body, sentAt: sentAt, expectedPersonId: entry.personId)
        } catch let tracked as ManagementTrackedCallError {
            if let effect = tracked.lostReplyEffect {
                resetRequests.rememberEffect(effect, for: key)
                answer = await savedResetRecord(effect: effect, computer: computer, sentAt: sentAt, personId: entry.personId)
            } else {
                answer = SavedResetAnswer(failure: tracked.underlying)
            }
        } catch {
            answer = SavedResetAnswer(failure: error)
        }
        await finishSavedReset(answer.outcome, key: key, computer: computer, entry: entry)
        return answer
    }

    func hasSavedResetToCheck(_ entry: QuotaEntry, computerID: String, at date: Date? = nil) -> Bool {
        guard computers.contains(where: { $0.id == computerID }), let account = entry.account else { return false }
        let key = savedResetKey(entry, account: account, computerID: computerID)
        return resetRequests.effect(for: key, at: date ?? now()) != nil
    }

    func checkSavedReset(_ entry: QuotaEntry, computerID: String, at date: Date? = nil) async -> SavedResetOutcome? {
        await answerToSavedResetCheck(entry, computerID: computerID, at: date)?.outcome
    }

    private func answerToSavedResetCheck(_ entry: QuotaEntry, computerID: String, at date: Date?) async -> SavedResetAnswer? {
        let time = date ?? now()
        let route = savedResetRoute(entry, readingComputerID: computerID, at: time)
        guard let computer = computers.first(where: { $0.id == computerID }),
              let account = entry.account, route.id == computerID, !route.inFlight else { return nil }
        let key = savedResetKey(entry, account: account, computerID: computerID)
        guard let request = resetRequests.openRequest(for: key, at: time), let effect = resetRequests.effect(for: key, at: time) else { return nil }
        resetsInFlight[key] = ResetFlight(kind: request.kind)
        defer { resetsInFlight[key] = nil }
        let answer = await savedResetRecord(effect: effect, computer: computer,
                                            sentAt: request.sentAt, personId: entry.personId)
        await finishSavedReset(answer.outcome, key: key, computer: computer, entry: entry)
        return answer
    }

    private func savedResetKey(_ entry: QuotaEntry, account: String, computerID: String) -> String {
        let fields = [computerID, entry.provider, account]
        // Keep account-wide requests readable across upgrades. The seat key has
        // no legacy separator, and base64 preserves the bytes of each field.
        guard let personId = entry.personId else { return fields.joined(separator: "\u{1}") }
        return (fields + [personId]).map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
    }

    private func savedResetRecord(effect: String, computer: Computer, sentAt: Date?, personId: String?) async -> SavedResetAnswer {
        // Read the transport's record so a lost reply doesn't require pressing the reset button again.
        switch await computer.client.settledMutation(effect: effect, method: FedOperation.usageUseSavedReset.rawValue) {
        case let .reply(data): return SavedResetAnswer(reply: data, sentAt: sentAt, expectedPersonId: personId)
        case let .refused(error): return SavedResetAnswer(failure: error)
        case .notSent: return .init(.notSent)
        case .indeterminate, .unknown: return .init(.unconfirmed)
        }
    }

    private func finishSavedReset(_ outcome: SavedResetOutcome, key: String, computer: Computer, entry: QuotaEntry) async {
        if outcome.settlesRequest { resetRequests.settle(key) }
        resetRevision += 1
        switch outcome {
        case .reset, .replayedReset: await read(computer)
        case .refused(code: "unknown_account") where entry.personId != nil,
             .refused(code: "person_required") where entry.personId == nil:
            // The row no longer matches the computer's rows: a seat's person
            // is gone, or a merged row's workspace now has one row per person.
            // Hold the row back until a read replaces it, since a stale row
            // may still be visible while the computer is unreachable.
            seatsAwaitingRead[computer.id, default: []].insert(key)
            await read(computer)
        default: break
        }
    }

    /// Reads every computer at the same time, as the page's Try again does.
    func refresh() async {
        await withTaskGroup(of: Void.self) { group in
            for computer in computers {
                group.addTask { await self.read(computer) }
            }
        }
    }

    /// Reads one computer. A computer that doesn't offer the read costs no
    /// failed call; one whose read fails keeps what it last served.
    private func read(_ computer: Computer) async {
        let generation = UUID()
        readGenerations[computer.id] = generation
        let outcome = await Self.outcome(of: computer)
        guard !Task.isCancelled, readGenerations[computer.id] == generation else { return }
        var entry = served[computer.id] ?? Served()
        switch outcome {
        case let .read(reading, offersSavedReset):
            entry = Served(reading: reading, offersSavedReset: offersSavedReset)
            seatsAwaitingRead.removeValue(forKey: computer.id)
        case .unavailable:
            entry = Served(unavailable: true)
        case .failed:
            entry.lastReadFailed = true
        }
        served[computer.id] = entry
        if computers.allSatisfy({ served[$0.id] != nil }) { readOnce = true }
    }

    private nonisolated static func outcome(of computer: Computer) async -> Outcome {
        let client = computer.client
        guard await client.isOperationAvailable(FedOperation.usageGet.rawValue) else { return .unavailable }
        do {
            let reading = try await client.quotaReading()
            for problem in reading.skipped.prefix(3) {
                log.error("usage.get entry left out on \(computer.name, privacy: .public): \(problem, privacy: .public)")
            }
            return .read(reading, offersSavedReset: await client.isOperationAvailable(
                FedOperation.usageUseSavedReset.rawValue))
        } catch {
            log.error("usage.get failed on \(computer.name, privacy: .public): \(String(describing: error), privacy: .public)")
            return .failed
        }
    }

    private enum Outcome: Sendable {
        case read(QuotaReading, offersSavedReset: Bool)
        case unavailable
        case failed
    }
}
