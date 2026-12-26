import Foundation
import Observation

enum ManifestBindingSigningFault: Error { case notReady }

@MainActor @Observable
final class ManifestBindingCardModel {
    var ownerCheck: DeviceOwnerCheck

    init(ownerCheck: DeviceOwnerCheck = .current()) { self.ownerCheck = ownerCheck }

    enum Stage: Equatable { case choosing, approving, unconfirmed, answeringCard, finished }
    private(set) var stage: Stage = .choosing
    private(set) var notice: String?
    private(set) var pending: ManifestBindingJournal.Entry?
    var computerNames: [String] = []
    @ObservationIgnored private var resolving = false
    @ObservationIgnored private var blocked = false
    private var finalRefusal = false

    var offersDecline: Bool { stage == .choosing && !blocked }
    var offersAllow: Bool { offersDecline && !finalRefusal }

    func restoreFinalRefusal(_ sentence: String) {
        guard stage == .choosing else { return }
        finalRefusal = true
        notice = sentence
    }

    func displayedNotice(_ record: ElicitationRecord, store: ElicitationStore) -> String? {
        // A fresh closed-card read takes precedence over the remembered refusal.
        if finalRefusal && status(record, store: store) != nil { return nil }
        return notice
    }

    func block() { blocked = true; stage = .unconfirmed }
    func restore(_ entry: ManifestBindingJournal.Entry) {
        guard stage == .choosing else { return }
        pending = entry
        stage = .unconfirmed
    }

    private func homeName(_ store: ElicitationStore, _ record: ElicitationRecord) -> String {
        let home = store.manifestVaultComputer(for: record)
        let names = store.displayComputerNames(fixtureNames: computerNames)
        return RecordOpenProblem.name(home, in: names) ?? RecordOpenProblem.name(record.computer, in: names) ?? "the computer"
    }

    func status(_ record: ElicitationRecord, store: ElicitationStore) -> String? {
        let current = store.records[record.id] ?? record
        if pending?.approved == true {
            if ManifestBindingCard.allowed(current, envelope: pending?.envelope) {
                return "Allowed. The bot can now work on \(current.manifestBinding!.repo)."
            }
            if current.answeredChoiceID != "allow",
               !current.isPending || store.manifestBindingExpired(current) || store.settledElsewhereIDs.contains(record.id) {
                return "Approved on \(homeName(store, record)), but the request closed before its answer was recorded."
            }
            return "Approved on \(homeName(store, record)). The request's answer couldn't be confirmed."
        }
        if blocked || stage == .unconfirmed { return "The approval couldn't be confirmed." }
        if current.state == "expired" || (current.isPending && store.manifestBindingExpired(current)) { return ManifestBindingCard.expired }
        if current.state == "withdrawn" { return "This request was withdrawn." }
        if store.settledElsewhereIDs.contains(record.id) { return "This request is no longer pending." }
        if current.state == "answered" {
            if ManifestBindingCard.allowed(current) { return "Allowed. The bot can now work on \(current.manifestBinding!.repo)." }
            if ManifestBindingCard.declined(current) { return "Declined. Nothing changed." }
            return "The request's answer couldn't be confirmed."
        }
        return nil
    }

    func allow(_ record: ElicitationRecord, store: ElicitationStore) async {
        guard offersAllow, store.canAnswer(record),
              let statement = record.manifestBinding, !store.manifestBindingExpired(record),
              let cardKey = store.secretCardComputerKey(record) else { return }
        if store.manifestBindingJournal.blocks(proposalID: statement.proposalID, exceptComputer: cardKey, cardID: record.elicitationID) {
            block(); return
        }
        stage = .approving
        notice = nil
        var cancelled = false
        defer {
            if !cancelled, stage == .choosing, notice != nil { Haptics.play(.error) }
        }
        guard let vault = await store.manifestBindingHome(), let vaultKey = store.manifestBindingComputerKey(vault) else {
            reset("Couldn't find the computer that handles repository approvals. Nothing was approved."); return
        }
        store.rememberManifestHome(vault, card: record)
        // Discovery and Face ID both suspend. A tap authorizes only the exact
        // statement drawn then, not a replacement or a card closed meanwhile.
        guard store.currentManifestRecord(record, hash: statement.statementSHA256) != nil else { resetToCurrent(); return }
        let signed: ManifestBindingApproval.Signed
        do { signed = try await store.secretSession(forComputer: vault).signManifestBinding(statement) }
        catch {
            if case SecretFault.signingKeyUnavailable(.authenticationRefused) = error {
                cancelled = true
                reset("Nothing was approved. \(VerificationWords.incomplete)")
            } else if case ManifestBindingFault.expired = error {
                resetToCurrent()
            } else { reset("This phone couldn't prepare its approval key. Nothing was approved.") }
            return
        }
        guard store.currentManifestRecord(record, hash: statement.statementSHA256) != nil else { resetToCurrent(); return }
        // Another card for this proposal may have started while Face ID waited.
        guard !store.manifestBindingJournal.blocks(proposalID: statement.proposalID, exceptComputer: cardKey, cardID: record.elicitationID) else { block(); return }
        var entry = ManifestBindingJournal.Entry(cardComputerKey: cardKey, cardID: record.elicitationID,
            vaultComputerKey: vaultKey, envelope: signed.envelope, round: record.round == 0 ? nil : record.round,
            effect: nil, approved: false)
        // SubcFed exposes its assigned effect only after completion or failure.
        // Persist before dispatch; a crash without that id stays unconfirmed.
        do { try store.manifestBindingJournal.save(entry) }
        catch { reset("This phone couldn't save the pending approval. Nothing was approved."); return }
        pending = entry
        let check = store.dispatchCheck(for: record, additionalExpiry: statement.expiresAtMillis)
        defer { store.releaseDispatchCheck(check, for: record.id) }
        do {
            let result = try await store.manifestBindingClient(vault).approveManifestBinding(signed,
                dispatchAllowed: { check.allowsWrite() })
            guard matches(result, statement) else { stage = .unconfirmed; return }
            entry.approved = true
            guard save(entry, store: store) else { return }
            await answer(record, store: store)
            let current = store.records[record.id] ?? record
            if ManifestBindingCard.allowed(current, envelope: signed.envelope) { Haptics.play(.success) }
            else if !current.isPending { Haptics.play(.warning) }
        } catch {
            if let refusal = error.refusal {
                await store.secretSession(forComputer: vault).manifestBindingRefused(refusal.code)
                clear(entry, store: store)
                refused(refusal, record: record, store: store)
            } else if error.provedNotSent {
                clear(entry, store: store)
                reset("The approval wasn't sent. Nothing was approved.")
            } else {
                entry.effect = error.effect
                guard save(entry, store: store) else { return }
                stage = .unconfirmed
                await resolve(record, store: store)
            }
        }
    }
}

extension ManifestBindingCardModel {
    func resolve(_ record: ElicitationRecord, store: ElicitationStore) async {
        guard stage == .unconfirmed, !resolving, var entry = pending,
              let vault = store.manifestBindingComputer(entry.vaultComputerKey),
              let statement = record.manifestBinding,
              ManifestBindingCard.envelopeMatches(entry.envelope, statement: statement) else { return }
        resolving = true
        defer { resolving = false }
        store.rememberManifestHome(vault, card: record)
        if entry.approved {
            if entry.answerStarted { await recoverAnswer(record, store: store) }
            else { await answer(record, store: store) }
            return
        }
        guard let effect = entry.effect else { return }
        switch await store.manifestBindingClient(vault).settledManifestBindingApproval(effect: effect, timeout: .seconds(15)) {
        case let .approved(result):
            guard matches(result, statement) else { return }
            entry.approved = true
            guard save(entry, store: store) else { return }
            await answer(record, store: store)
        case let .refused(refusal):
            await store.secretSession(forComputer: vault).manifestBindingRefused(refusal.code)
            clear(entry, store: store)
            refused(refusal, record: record, store: store)
        case .notSent:
            clear(entry, store: store)
            reset("The approval wasn't sent. Nothing was approved.")
        case .unknown: break
        }
    }

    func answer(_ record: ElicitationRecord, store: ElicitationStore, recoverOnFailure: Bool = true) async {
        guard let entry = pending, entry.approved, !entry.answerStarted,
              let statement = record.manifestBinding,
              ManifestBindingCard.envelopeMatches(entry.envelope, statement: statement) else { return }
        stage = .answeringCard
        let result = await store.dispatchManifestAnswer(record, envelope: entry.envelope) {
            var dispatched = entry
            dispatched.answerStarted = true
            try store.manifestBindingJournal.save(dispatched)
            self.pending = dispatched
        }
        switch result {
        case let .outcome(outcome, effect):
            guard var saved = pending else { return }
            saved.answerEffect = effect
            guard save(saved, store: store) else { return }
            await finish(outcome, record: record, store: store)
        case let .failed(error, effect):
            guard var saved = pending else { return }
            saved.answerEffect = effect
            let verdict = SettledMutation(failure: error)
            if case .notSent = verdict { saved.answerStarted = false }
            if error.managementCode != nil { saved.answerStarted = true }
            if error is UndispatchedCallError { saved.answerStarted = false }
            guard save(saved, store: store) else { return }
            stage = .unconfirmed
            if saved.answerStarted && recoverOnFailure { await recoverAnswer(record, store: store) }
            else if !saved.answerStarted && recoverOnFailure { await answer(record, store: store, recoverOnFailure: false) }
        case .closed:
            let current = store.records[record.id] ?? record
            stage = current.isPending && !store.manifestBindingExpired(current)
                && !store.settledElsewhereIDs.contains(record.id) ? .unconfirmed : .finished
        }
    }

    private func recoverAnswer(_ record: ElicitationRecord, store: ElicitationStore) async {
        guard var entry = pending, entry.approved else { return }
        if let effect = entry.answerEffect {
            switch await store.manifestBindingClient(record.computer).settledMutation(effect: effect, method: FedOperation.consentAnswer.rawValue) {
            case let .reply(body):
                if let outcome = try? ElicitationReplyParser.answerOutcome(data: body) {
                    await finish(outcome, record: record, store: store)
                    return
                }
            case .notSent:
                entry.answerStarted = false
                entry.answerEffect = nil
                guard save(entry, store: store) else { return }
                await answer(record, store: store, recoverOnFailure: false)
                return
            case .refused, .unknown, .indeterminate: break
            }
        }
        guard let current = await store.loadRecord(id: record.id), ManifestBindingCard.sameCard(current, record) else { stage = .unconfirmed; return }
        if !current.isPending {
            await finish(.conflict(current), record: record, store: store)
            return
        }
        // consent-phone-v2's manifest section requires the same binding on
        // retries; its inherited first-settlement-wins rule permits the exact
        // same choice after a pending read, even while a prior call is unknown.
        entry.answerStarted = false
        entry.answerEffect = nil
        guard save(entry, store: store) else { return }
        await answer(record, store: store, recoverOnFailure: false)
    }

    private func finish(_ outcome: ElicitationAnswerOutcome, record: ElicitationRecord, store: ElicitationStore) async {
        guard let entry = pending,
              await store.acceptManifestOutcome(outcome, attempted: record, envelope: entry.envelope) else { stage = .unconfirmed; return }
        // Keep the independently confirmed vault fact even if another device
        // declined, withdrew or expired the card. Card settlement cannot undo it.
        stage = .finished
    }

    private func save(_ entry: ManifestBindingJournal.Entry, store: ElicitationStore) -> Bool {
        if let computer = store.manifestBindingComputer(entry.cardComputerKey),
           let current = store.records[ElicitationRecord.key(entry.cardID, computer: computer)],
           current.round > (entry.round ?? 0) { return false }
        pending = entry
        do { try store.manifestBindingJournal.save(entry); return true }
        catch { blocked = true; stage = .unconfirmed; notice = "This phone couldn't save the approval's progress."; return false }
    }

    private func clear(_ entry: ManifestBindingJournal.Entry, store: ElicitationStore) {
        store.manifestBindingJournal.remove(entry)
        pending = nil
    }
    private func matches(_ result: ManifestBindingResult, _ statement: ManifestBindingStatement) -> Bool {
        result.proposalID == statement.proposalID && result.version == statement.manifestVersion
            && result.manifestSHA256 == statement.manifestSHA256
    }
    private func resetToCurrent() {
        stage = .choosing
        notice = nil
        Haptics.play(.warning)
    }
    private func reset(_ text: String) { stage = .choosing; notice = text }

    private func refused(_ refusal: ManifestBindingRefusal, record: ElicitationRecord, store: ElicitationStore) {
        let sentence = refusal.sentence(computerName: homeName(store, record))
        reset(sentence)
        if refusal.preventsApproval {
            store.rememberManifestBindingFinalRefusal(sentence, for: record)
            restoreFinalRefusal(sentence)
        }
    }
}
