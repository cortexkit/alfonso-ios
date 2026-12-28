import Foundation
import Observation
import SubcFed

/// The history of answers on all paired computers, as one list.
///
/// It reads when the page asks: when it opens, when it's pulled and near its
/// end. It has no timer and no watch, and keeps nothing beyond the page: what
/// it holds goes with the model.
@MainActor
@Observable
final class AnswerHistoryModel {
    /// Whose answers the list shows. Approvals filters by it; the phone never does.
    enum Answerer: CaseIterable {
        case person, fonsos, everybody

        var title: String {
            switch self {
            case .person: String(localized: .Permissions.answersAnswererYou)
            case .fonsos: String(localized: .Permissions.answersAnswererFonsos)
            case .everybody: String(localized: .Permissions.answersAnswererEverybody)
            }
        }

        var wire: String? {
            switch self {
            case .person: "person"
            case .fonsos: "fonso"
            case .everybody: nil
            }
        }
    }

    struct Fonso: Equatable {
        let id: String
        let name: String
    }

    /// One question put to all computers. A refresh or another filter asks a
    /// new one, and an answer to an older one finds no round to go to.
    private struct Round {
        let number: Int
        var timeline: AnswerHistoryTimeline
        var reading: Set<String> = []
        /// The computers that were left out for being slow. Their answer is still taken in when it comes.
        var late: Set<String> = []
        /// How many rows the page has asked for.
        var wanted = 1
    }

    /// How long one computer may hold back the others. After that the list goes on without it.
    nonisolated static let patience: Duration = .seconds(12)

    let computers: [PermissionsComputer]
    private(set) var answerer = Answerer.person
    private(set) var fonsoID: String?
    /// The computers known to serve the history, and to delete it.
    private(set) var offering: Set<String> = []
    private(set) var deletable: Set<String> = []
    private var ownFingerprint: String?
    /// The names the computers sent with their pages, for Fonsos that the fleet no longer lists.
    private var servedNames: [String: String] = [:]
    /// Why a computer's history couldn't be read, from its latest answer.
    private var unreadCauses: [String: Trouble.Causes] = [:]
    /// Why a computer refused the last deletion.
    private(set) var deletionCauses: Trouble.Causes?
    /// The round on screen; nil until the first question.
    private var shown: Round?
    /// A refresh reads beside the list on screen, which stays until each
    /// computer has answered.
    private var incoming: Round?
    /// A refresh that no computer answered in time. The older list stays until a late answer to it comes.
    private var overdue: Round?
    /// The computers that didn't answer a refresh that no computer answered.
    /// The older list stays then.
    private var unanswered: [(computerID: String, reason: AnswerHistoryTimeline.Absence)] = []

    private let fleet: PermissionsFleetContext
    private let ownKind: String
    private let sleep: @Sendable (Duration) async throws -> Void
    private let readFingerprint: @Sendable () async -> String?
    private let waitForReturn: @Sendable (any ManagementClient) async -> Bool
    @ObservationIgnored private var lastRound = 0
    /// The entries a computer had before a deletion whose answer was lost.
    @ObservationIgnored private var undecided: [String: Set<String>] = [:]
    @ObservationIgnored private var returns: [String: Task<Void, Never>] = [:]
    /// The reads on their way and their time limits, by round and computer.
    @ObservationIgnored private var calls: [Int: [String: [Task<Void, Never>]]] = [:]
    @ObservationIgnored private var waiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(computers: [PermissionsComputer], fleet: PermissionsFleetContext, ownKind: String,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         readFingerprint: @escaping @Sendable () async -> String? = { await SecretVaultSession.thisPhoneFingerprint() },
         waitForReturn: @escaping @Sendable (any ManagementClient) async -> Bool = AnswerHistoryModel.answersAgain) {
        self.computers = computers
        self.fleet = fleet
        self.ownKind = ownKind
        self.sleep = sleep
        self.readFingerprint = readFingerprint
        self.waitForReturn = waitForReturn
    }

    isolated deinit { returns.values.forEach { $0.cancel() } }

    // MARK: What the page shows

    var isOffered: Bool { !offering.isEmpty }
    var hasOpened: Bool { shown != nil }
    var answers: [LocatedAnswer] { shown?.timeline.shown ?? [] }
    /// The first read of a question, which has no list to show yet.
    var isLoading: Bool { shown.map { !$0.timeline.hasFirstAnswers || (answers.isEmpty && !$0.timeline.isComplete) } ?? false }
    var isReadingOn: Bool { !isLoading && shown?.reading.isEmpty == false }
    /// Every computer that could be read has nothing for this question. False
    /// while one is still being read, and when none answered: an unread history
    /// isn't an empty one.
    var isEmpty: Bool { answers.isEmpty && shown.map { $0.timeline.isComplete && $0.timeline.hasHistory } ?? false }

    /// The only paired computer couldn't be read, so there is no list to
    /// speak of. The page then says so in the list's place.
    var unreachable: TroubleNote? {
        guard computers.count == 1, answers.isEmpty, let timeline = shown?.timeline, timeline.hasFirstAnswers, !timeline.hasHistory,
              let absence = timeline.absences.first else { return nil }
        return note(AnswerHistoryWords.unreachable(names.computer(absence.computerID), absence.reason), absence.computerID, absence.reason)
    }

    /// One line for each computer whose history isn't in the list.
    var absences: [TroubleNote] {
        let names = names
        if unreachable != nil { return [] }
        if computers.count == 1, !unanswered.isEmpty { return [TroubleNote(PermissionsViewModel.staleRefreshNotice)] }
        if !unanswered.isEmpty {
            return unanswered.map {
                note(AnswerHistoryWords.absence(names.computer($0.computerID), $0.reason, isPartlyShown: true), $0.computerID, $0.reason)
            }
        }
        guard let timeline = shown?.timeline, timeline.hasFirstAnswers else { return [] }
        return timeline.absences.map {
            note(AnswerHistoryWords.absence(names.computer($0.computerID), $0.reason, isPartlyShown: $0.isPartlyShown), $0.computerID, $0.reason)
        }
    }

    /// The sentence that names the missing history stays on the page, and the computer's reason follows it.
    private func note(_ text: String, _ computerID: String, _ reason: AnswerHistoryTimeline.Absence) -> TroubleNote {
        PermissionNotes.note(text, reason == .unreadable ? unreadCauses[computerID] : nil, after: text + " ", on: names.computer(computerID))
    }

    var fonsos: [Fonso] {
        servedNames.merging(fleet.agents.mapValues(\.name)) { _, current in current }
            .map { Fonso(id: $0.key, name: $0.value) }.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    var names: AnswerHistoryNames {
        let labels = ComputerDisplayNames(names: Dictionary(computers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }))
        let named = Dictionary(computers.map { ($0.id, labels.label(for: $0.id) ?? $0.name) }, uniquingKeysWith: { first, _ in first })
        return AnswerHistoryNames(
            computers: named, agents: servedNames.merging(fleet.agents.mapValues(\.name)) { _, current in current },
            ownFingerprint: ownFingerprint, ownKind: ownKind, computersByMachineID: labels.labelsByMachineID)
    }

    // MARK: Asking

    /// Finds out which computers serve the history, without reading it. A
    /// computer that can't be asked counts as one that does, as everywhere: its
    /// own answer says so later.
    func findOffers() async {
        await withTaskGroup(of: Void.self) { group in
            for computer in computers {
                group.addTask { await self.findOffers(on: computer) }
            }
        }
    }

    private func findOffers(on computer: PermissionsComputer) async {
        let offers = await computer.client.isOperationAvailable(FedOperation.consentHistory.rawValue)
        if offers { offering.insert(computer.id) } else { offering.remove(computer.id) }
        let deletes = offers ? await computer.client.isOperationAvailable(FedOperation.consentHistoryDelete.rawValue) : false
        if deletes { deletable.insert(computer.id) } else { deletable.remove(computer.id) }
    }

    /// Reads the list from its start. The one on screen stays until every
    /// computer has answered or was left out, so nothing in it moves meanwhile.
    func refresh() async {
        if ownFingerprint == nil { ownFingerprint = await readFingerprint() }
        await ask(keepsList: shown?.timeline.hasFirstAnswers == true)
    }

    func choose(_ answerer: Answerer) async {
        guard answerer != self.answerer else { return }
        self.answerer = answerer
        await ask(keepsList: false)
    }

    func choose(fonsoID: String?) async {
        guard fonsoID != self.fonsoID else { return }
        self.fonsoID = fonsoID
        await ask(keepsList: false)
    }

    /// The person nears the end of the list.
    func readOn() {
        guard incoming == nil, var round = shown, round.timeline.hasFirstAnswers, !round.timeline.isComplete,
              round.wanted <= round.timeline.shown.count else { return }
        round.wanted = round.timeline.shown.count + 1
        shown = round
        read(round.number)
    }

    private func ask(keepsList: Bool) async {
        for round in [incoming, overdue].compactMap({ $0 }) { drop(round.number) }
        overdue = nil
        lastRound += 1
        let number = lastRound
        let round = Round(number: number, timeline: AnswerHistoryTimeline(computerIDs: computers.map(\.id)))
        if keepsList {
            incoming = round
        } else {
            if let shown { drop(shown.number) }
            incoming = nil
            unanswered = []
            shown = round
        }
        read(number)
        await withCheckedContinuation { waiter in
            if self.round(number)?.timeline.hasFirstAnswers == false {
                waiters[number, default: []].append(waiter)
            } else {
                waiter.resume()
            }
        }
    }

    private func round(_ number: Int) -> Round? {
        [shown, incoming, overdue].compactMap { $0 }.first { $0.number == number }
    }

    private func update(_ round: Round) {
        switch round.number {
        case shown?.number: shown = round
        case incoming?.number: incoming = round
        case overdue?.number: overdue = round
        default: break
        }
    }

    private func drop(_ number: Int) {
        calls.removeValue(forKey: number)?.values.joined().forEach { $0.cancel() }
        waiters.removeValue(forKey: number)?.forEach { $0.resume() }
    }

    /// Asks each computer that the list needs for its next page, as long as the
    /// page wants more rows than there are.
    private func read(_ number: Int) {
        guard var round = round(number) else { return }
        let reads = round.timeline.shown.count < round.wanted ? round.timeline.nextReads : round.timeline.catchUpReads
        for next in reads where !round.reading.contains(next.computerID) {
            guard let computer = computers.first(where: { $0.id == next.computerID }) else { continue }
            round.reading.insert(computer.id)
            let answeredBy = answerer.wire, agentID = fonsoID
            let call = Task { [weak self] in
                let result = await Self.page(of: computer, answeredBy: answeredBy, agentID: agentID, before: next.before)
                self?.take(result, from: computer.id, round: number)
            }
            let limit = Task { [weak self, sleep] in
                guard (try? await sleep(Self.patience)) != nil else { return }
                self?.goOn(without: computer.id, round: number)
            }
            calls[number, default: [:]][computer.id] = [call, limit]
        }
        update(round)
    }

    private struct ReadFailure: Error {
        let reason: AnswerHistoryTimeline.Absence
        var causes: Trouble.Causes? = nil
        static let noAnswer = ReadFailure(reason: .noAnswer)
    }

    nonisolated private static func page(of computer: PermissionsComputer, answeredBy: String?, agentID: String?,
                                         before: String?) async -> Result<AnswerHistoryPage, ReadFailure> {
        if before == nil, !(await computer.client.isOperationAvailable(FedOperation.consentHistory.rawValue)) {
            return .failure(.init(reason: .notOffered))
        }
        do {
            return .success(try await computer.client.answerHistory(answeredBy: answeredBy, agentID: agentID, before: before))
        } catch {
            if case .catalogTargetUnavailable? = error.unwrappingUndispatched.managementFedFailure {
                return .failure(.init(reason: .notOffered))
            }
            let isAnswer = error.managementCode != nil || (error as? ManagementCallError)?.malformedReply == true
            return .failure(.init(reason: isAnswer ? .unreadable : .noAnswer, causes: Trouble.Causes(refusal: error)))
        }
    }

    private func goOn(without computerID: String, round number: Int) {
        guard var round = round(number), round.reading.remove(computerID) != nil else { return }
        round.late.insert(computerID)
        round.timeline.leaveOut(computerID, because: .noAnswer)
        settle(round)
    }

    private func take(_ result: Result<AnswerHistoryPage, ReadFailure>, from computerID: String, round number: Int) {
        guard var round = round(number) else { return }
        let isLate = round.late.remove(computerID) != nil
        guard isLate || round.reading.remove(computerID) != nil else { return }
        calls[number]?.removeValue(forKey: computerID)?.forEach { $0.cancel() }
        switch result {
        case let .success(page):
            servedNames.merge(page.names) { _, new in new }
            unreadCauses[computerID] = nil
            if isLate { round.timeline.receiveLate(page, from: computerID) } else { round.timeline.receive(page, from: computerID) }
        case let .failure(failure):
            unreadCauses[computerID] = failure.causes
            round.timeline.leaveOut(computerID, because: failure.reason)
        }
        settle(round)
    }

    private func settle(_ round: Round) {
        update(round)
        if round.timeline.hasFirstAnswers {
            if shown?.number != round.number { adopt(round) }
            waiters.removeValue(forKey: round.number)?.forEach { $0.resume() }
        }
        read(round.number)
    }

    private func adopt(_ round: Round) {
        incoming = nil
        guard round.timeline.hasHistory || answers.isEmpty else {
            unanswered = round.timeline.absences.map { ($0.computerID, $0.reason) }
            overdue = round
            return
        }
        if let shown { drop(shown.number) }
        overdue = nil
        unanswered = []
        shown = round
    }
}

// MARK: - Deleting

extension AnswerHistoryModel {
    enum Deletion: Equatable {
        case deleted, refused, notSent, unconfirmed
    }

    /// Deletes one computer's history, after the person confirmed it.
    ///
    /// It's sent at most once for each confirmation. A deletion leaves only its
    /// own entry behind, so after a lost answer the list tells whether it took
    /// place: none of the entries from before it is there any more. That is
    /// also looked at first when an earlier deletion is still open.
    func delete(on computer: PermissionsComputer) async -> Deletion {
        deletionCauses = nil
        guard case let .success(page) = await Self.everything(on: computer) else {
            return undecided[computer.id] == nil ? .notSent : .unconfirmed
        }
        let present = Set(page.entries.map(\.id))
        if let earlier = undecided[computer.id], Self.isDeleted(earlier, present: present) {
            return await finishDeletion(on: computer)
        }
        do {
            switch try await computer.client.deleteAnswerHistory() {
            case .deleted: return await finishDeletion(on: computer)
            case .refused: return .refused
            }
        } catch {
            let error = (error as? ManagementTrackedCallError)?.underlying ?? error
            if error.provedNotSent { return .notSent }
            if error.managementCode != nil {
                deletionCauses = Trouble.Causes(refusal: error)
                return .refused
            }
        }
        undecided[computer.id] = present
        if case let .success(page) = await Self.everything(on: computer), Self.isDeleted(present, present: Set(page.entries.map(\.id))) {
            return await finishDeletion(on: computer)
        }
        // The page reads again by itself once the computer can be reached.
        returns[computer.id]?.cancel()
        returns[computer.id] = Task { [weak self, waitForReturn] in
            guard await waitForReturn(computer.client), !Task.isCancelled else { return }
            await self?.refresh()
        }
        return .unconfirmed
    }

    private func finishDeletion(on computer: PermissionsComputer) async -> Deletion {
        undecided[computer.id] = nil
        returns.removeValue(forKey: computer.id)?.cancel()
        await refresh()
        return .deleted
    }

    /// The first page without a filter, which the deletion's own entry always stands on.
    private static func everything(on computer: PermissionsComputer) async -> Result<AnswerHistoryPage, any Error> {
        do { return .success(try await computer.client.answerHistory()) } catch { return .failure(error) }
    }

    private static func isDeleted(_ before: Set<String>, present: Set<String>) -> Bool {
        !present.isEmpty && before.isDisjoint(with: present)
    }

    /// Returns true once a paired computer answers again, false when it can't tell.
    nonisolated static func answersAgain(_ client: any ManagementClient) async -> Bool {
        guard let client = client as? FedManagementClient else { return false }
        for await _ in await client.reachabilityChanges() {
            let state = client.reachabilitySnapshot.state
            if state == .ready || state == .answered { return true }
        }
        return false
    }
}
