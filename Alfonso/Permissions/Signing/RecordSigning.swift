import Foundation
import Observation
import SignedKit

/// What a signature over records is for.
enum RecordSigningPurpose: Equatable, Sendable {
    /// "Confirm…" on the Permissions page.
    case confirm
    /// "Allow again…" on the Permissions page.
    case lift
    /// Plugins that are turned on for a Fonso.
    case turnOn

    init(_ action: PreparedRecords.Action) {
        switch action {
        case .confirm: self = .confirm
        case .lift: self = .lift
        }
    }
}

/// One signature over records that a computer has prepared, from what the person reads up to what became of it. The sheet, the check, the
/// comparison after it and the sending are here. What is prepared, and what proves that it has arrived, say the classes below it:
/// `PermissionSigning` for the rows of the Permissions page, and for plugins that are turned on for a Fonso `PluginSigning`, which only signs,
/// and `PluginSending`, which sends that later.
///
/// The computer has a record only if its answer or its list proves that, one record at a time. As long as a try may have arrived
/// and nothing proves it, the signed records stay, and nothing here says that nothing was sent or changed.
@MainActor
@Observable
class RecordSigning {
    enum Stage: Equatable {
        case reading
        /// The person can say yes.
        case ready
        case verifying, sending
        /// Nothing more can be done here than what `again` says.
        case stopped(String, again: Again?)
        case done
    }

    enum Again: Equatable {
        /// Asks the computer anew what has to be signed. Nothing was signed yet.
        case prepare
        /// Sends the records that are signed already. Nobody is asked.
        case send
    }

    /// What the sheet shows, all of it from the bytes that are signed.
    struct Content: Equatable {
        /// For a confirmation one for each permission, for a lift a single one, and for plugins one for each of them.
        let parts: [Part]
        /// The list has asked for fewer rows than are signed.
        let belongsTogether: Bool

        struct Part: Equatable {
            let sentences: [Sentence]
            /// Nil for all of the person's computers.
            let computers: [SignedCard.Computer]?
            /// Nil for a lift.
            let lasts: SignedCard.Lasts?
            let replaces: Int

            init(sentences: [Sentence], computers: [SignedCard.Computer]?, lasts: SignedCard.Lasts?, replaces: Int) {
                (self.sentences, self.computers, self.lasts, self.replaces) = (sentences, computers, lasts, replaces)
            }

            /// Nil if there isn't a sentence for each row.
            init?(_ grant: ChoiceGrants.Grant) {
                guard !grant.lines.isEmpty, grant.lines.count == grant.permission.rows.count else { return nil }
                self.init(sentences: zip(grant.lines, grant.permission.rows).map {
                    .init(line: $0, holder: $1.holder, subject: $1.subject)
                }, computers: grant.permission.computers, lasts: grant.lasts, replaces: grant.permission.replaces.count)
            }
        }

        struct Sentence: Equatable {
            let line: ChoiceGrants.Line
            /// Nil if a refusal is for everybody.
            let holder: SignedCard.Holder?
            let subject: SignedCard.Subject

            /// The signed id of a connection or a plugin, whose name comes from the computer. Nil if it's in the sentence already.
            var exactID: String? {
                let id = subject.name.id
                guard subject.kind == .connection || subject.kind == .package, !line.text.contains(id), !line.leavesOut.contains(id)
                else { return nil }
                return id
            }
        }

        var count: Int { parts.map(\.sentences.count).reduce(0, +) }
    }

    /// Signed records that this computer may or may not have.
    struct Signed {
        let publish: RecordsToPublish
        /// The digests of the new records, in their order.
        let digests: [String]
        let registration: ConfigConsentKeyRegistry.Registration
        /// The transport's name for a try that may still be on its way.
        var effect: String?
        /// An earlier try has ended, and nobody can say whether it arrived.
        var mayBeThere = false
        /// Those of `wanted` of which it's proven that the computer has them.
        var proven: Set<String> = []

        var mayHaveArrived: Bool { mayBeThere || effect != nil }
    }

    /// Whether what the person has said yes to is still there.
    enum Standing {
        case same, changed
        /// Nobody can say now, and why.
        case unknown(String)
    }

    let purpose: RecordSigningPurpose
    let computer: PermissionsComputer
    let keys: PermissionSigningKeys
    private(set) var stage: Stage = .reading
    private(set) var content: Content?
    /// Why nothing was signed at the last try.
    private var problem: String?
    /// Whether the person still sees what they say yes to.
    @ObservationIgnored var isShown: () -> Bool = { true }

    private(set) var prepared: PreparedRecords?
    private(set) var signed: Signed?
    private var isWorking = false
    /// As in `hasEnded`.
    @ObservationIgnored private var isOutdated = false

    /// With `signed` the person has signed these prepared records before, and they only have to be sent.
    init(_ purpose: RecordSigningPurpose, on computer: PermissionsComputer, keys: PermissionSigningKeys,
         prepared: PreparedRecords? = nil, signed: Signed? = nil) {
        (self.purpose, self.computer, self.keys) = (purpose, computer, keys)
        (self.prepared, self.signed) = (prepared, signed)
    }

    // MARK: What each kind of signing says for itself

    var now: Date { .now }
    /// Asks the computer what has to be signed, and reads it. `begin` and `finish` stand around it.
    func prepare() async {}
    /// Everything that the signed records have to be proven for, by any names that stay the same.
    var wanted: Set<String> { [] }
    /// What these new records stand for, by their places. `body` is the answer that names them.
    func wanted(for places: Set<Int>, in body: Data) -> Set<String> { [] }
    /// Reads anew what the person has seen. False if the computer can't be reached.
    func readAgain() async -> Bool { false }
    /// What the list that was just read shows of the new records.
    func wantedProvenByList(ids: [String]) -> Set<String> { [] }
    /// Compares the list that was just read with what the person has seen.
    func standing() -> Standing { .changed }
    /// Asked again right before the records go out, on whichever thread that is. `endWatch` follows.
    func watch() -> @Sendable () -> Bool { { false } }
    func endWatch() {}
    /// Whether the records were held back because the list has changed. `isStillSame` is what the watch says.
    func isChange(isStillSame: Bool) -> Bool { !isStillSame }
    /// A computer that already has the same records takes them as the same, so a second try can't do anything twice.
    var sendsLostRecordsAgain: Bool { true }
    /// The records can't go out any more, and they haven't. `line` says why.
    func isOvertaken(_ line: String) async { stop(line) }
    /// The person has verified that it's them, and `signed` holds what they have signed. The sheet is still up.
    func isVerified() async { await send() }
    /// The parameters of the call that brings the records to the computer. Nil if they can't be made, and then nothing goes out.
    func params(of publish: RecordsToPublish) -> String? { publish.params }
    /// So many can't go into one call.
    var tooManyLine: String { PermissionSigningWords.oneByOne }
    /// Says which of `wanted` are with the computer now.
    func areTaken(_ wanted: Set<String>) {}
    /// A press has ended, whatever became of it. `isOutdated` says that something is different on the computer now, so what the person
    /// sees behind the sheet has to be read again.
    func hasEnded(isOutdated: Bool) async {}
    /// The sheet isn't on the screen any more.
    func sheetIsGone() {}
    /// The question that the sheet and the system ask.
    var title: String { "" }
    /// Lines about what isn't part of it, and about why nothing was signed.
    var notices: [String] { [problem].compactMap(\.self) }
    /// Stands above everything that is signed.
    var changeLine: String? { nil }
    /// What is saved already and doesn't depend on this sheet. Above `changeLine`.
    var savedLine: String? { nil }
    /// The sheet closes by itself.
    var isOver: Bool { stage == .done }

    // MARK: What the classes below may do with it

    final func begin() -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        return true
    }

    final func finish() { isWorking = false }

    final func startReading() {
        stage = .reading
        (content, prepared, problem) = (nil, nil, nil)
    }

    final func show(_ content: Content, from prepared: PreparedRecords) {
        (self.content, self.prepared) = (content, prepared)
        stage = .ready
    }

    /// Shows that the person is done, and that something still happens.
    final func showProgress() { stage = .sending }

    final func stop(_ line: String, again: Again? = nil) { stage = .stopped(line, again: again) }

    /// The person can't close the sheet while it isn't known what happens.
    final var isBusy: Bool { stage == .verifying || stage == .sending }
    /// Signed already, and it isn't known to have arrived. The same press goes on with these records.
    final var isUnsettled: Bool { signed != nil }
    final var nowMs: Int64 { Int64(now.timeIntervalSince1970 * 1_000) }

    // MARK: The signature

    /// Why it can't be signed on this phone now, or nil if it can.
    var blocker: ChoiceBlocker? {
        guard let prepared else { return nil }
        guard let state = timeState(of: prepared) else { return .unreadable }
        if state != .open { return .time(state) }
        if !keys.hasPasscode() { return .noPasscode }
        return keys.registry.registration(computerID: computer.client.computerID) == nil ? .keyNotKnown : nil
    }

    /// Whether it's still in time to sign these. Nil if the library can't say.
    func timeState(of prepared: PreparedRecords) -> SignedCard.TimeState? { try? prepared.timing(nowMs: nowMs, clock: .phone).state }

    /// The first moment at which what is on the sheet can't be signed any more. Nil if there's no such moment, as for a lift.
    final var cutoffMs: Int64? {
        guard case let .confirms(grants)? = prepared?.contents else { return nil }
        return grants.flatMap(\.permission.records).map(\.cutoffMs).min()
    }

    var canSign: Bool { stage == .ready && content != nil && blocker == nil }

    /// Brings this phone's key to the computer again, because the person asks for it.
    func registerKey() async {
        guard let id = computer.client.computerID else { return }
        await keys.registry.sessionReady(computerID: id, client: computer.client)
    }

    /// The person has read `shown`, all of it, and says yes. `reason` is what the system's question says.
    func confirm(_ shown: Content, reason: String) async {
        if take(shown) { await sign(reason: reason) }
    }

    /// Takes the press itself. It waits for nothing, so a second press finds nothing left to say yes to. `sign` has to follow.
    func take(_ shown: Content) -> Bool {
        guard canSign, content == shown, signed == nil, begin() else { return false }
        problem = nil
        stage = .verifying
        return true
    }

    func sign(reason: String) async {
        guard stage == .verifying, signed == nil, let prepared else { return }
        if await askAndSign(prepared, reason: reason) { await isVerified() }
        await end()
    }

    private func askAndSign(_ prepared: PreparedRecords, reason: String) async -> Bool {
        guard let registration = await registration(),
              // Made before the person is asked, from what is on the screen.
              let toSign = try? prepared.prepare(nowMs: nowMs, clock: .phone, key: registration.keyFingerprint),
              let signer = keys.registry.signer(for: registration), let publicKey = try? signer.publicKeyX963() else {
            return notSigned(because: PermissionSigningWords.keyFailed)
        }
        // Nobody is asked about a sheet that has gone meanwhile.
        guard !Task.isCancelled, isShown() else { return notSigned(because: nil) }
        let signature: Data
        do { signature = try await signer.sign(toSign.bytes, reason: reason) } catch {
            if case .signingKeyUnavailable(.authenticationRefused) = error { return notSigned(because: VerificationWords.incomplete) }
            return notSigned(because: PermissionSigningWords.keyFailed)
        }
        guard !Task.isCancelled else { return notSigned(because: nil) }
        // The library checks the signature with this key over these bytes.
        guard let publish = try? toSign.publish(signature: signature, publicKey: publicKey), publish.ids.count == toSign.digests.count else {
            return notSigned(because: PermissionSigningWords.keyFailed)
        }
        signed = Signed(publish: publish, digests: toSign.digests, registration: registration)
        return true
    }

    private func notSigned(because why: String?) -> Bool {
        problem = why.map { PermissionSigningWords.notDone(purpose, $0) }
        stage = .ready
        return false
    }

    /// The stage says already what has become of it. The other computers are read after that, and nothing waits for them.
    private func end() async {
        finish()
        let isOutdated = isOutdated
        self.isOutdated = false
        await hasEnded(isOutdated: isOutdated)
    }

    private func registration() async -> ConfigConsentKeyRegistry.Registration? {
        await keys.registry.current(computerID: computer.client.computerID, client: computer.client)
    }

    // MARK: On its way

    /// Finds out what became of the signed records, and sends them once more if that's needed. Nobody is asked, and nothing new is
    /// signed.
    func sendAgain() async {
        guard signed != nil, stage != .sending, begin() else { return }
        await send()
        await end()
    }

    private func send() async {
        stage = .sending
        if let effect = signed?.effect {
            switch await settle(effect) {
            case .over: return
            case .unknown: return await unsure()
            // The transport will send nothing more of that try. The computer takes the same records again as the same.
            case .again: break
            }
        }
        // Once now, and once more if the transport can't say what became of it.
        for _ in 0..<(sendsLostRecordsAgain ? 2 : 1) {
            guard await mayGoOut() else { return }
            switch await publish() {
            case .over: return
            case .unknown: return await unsure()
            case .again: continue
            }
        }
        await unsure()
    }

    private enum Sent {
        /// The stage says how it has ended.
        case over
        /// Nothing of it is on its way any more, and nobody knows whether it has arrived.
        case again
        /// It may still arrive.
        case unknown
    }

    /// Reads the list again. The records go out only while it's the one that the person has seen, and only if they aren't there yet.
    private func mayGoOut() async -> Bool {
        guard signed != nil else { return false }
        guard await readAgain() else {
            wait(PermissionSigningWords.notSent(computer.name))
            return false
        }
        if isProvenByList() { return false }
        return await stillCounts()
    }

    /// Whether it's still in time, and whether the list that was just read has what the person has said yes to. If not, that is dealt with.
    final func stillCounts() async -> Bool {
        guard let signed else { return false }
        // Too late for the computer to take them, so they can't arrive any more.
        if nowMs > signed.publish.deliverUntilMs || prepared.flatMap(timeState) != .open {
            await letGo(PermissionSigningWords.tooLate(purpose), ifThere: PermissionSigningWords.tooLateAgain(computer.name))
            return false
        }
        switch standing() {
        case .same: return true
        case .changed: await listChanged()
        case let .unknown(line): wait(line)
        }
        return false
    }

    /// The signed records stay for another try. `line` is for records that can't have arrived.
    private func wait(_ line: String) {
        stop(signed?.mayHaveArrived == true ? PermissionSigningWords.unconfirmed(computer.name) : line, again: .send)
    }

    /// The signed records can't go out any more, so nothing is left to do with them.
    private func letGo(_ line: String, ifThere: String) async {
        let mayHaveArrived = signed?.mayHaveArrived == true
        signed = nil
        if mayHaveArrived { stop(ifThere) } else { await isOvertaken(line) }
    }

    /// The rows aren't what the person said yes to any more, so nothing goes out. If an earlier try may have arrived, that alone doesn't
    /// say what became of it.
    private func listChanged() async {
        guard signed?.mayHaveArrived != true else { return wait(PermissionSigningWords.changed) }
        signed = nil
        await isOvertaken(PermissionSigningWords.changed)
    }

    private func publish() async -> Sent {
        guard let signed else { return .over }
        // The computer has to know the key that has signed, over the session that is open now.
        guard let id = computer.client.computerID, let registration = await registration(),
              let validity = keys.registry.validity(for: registration, computerID: id),
              let snapshot = computer.client as? any GrantBatchSessionSnapshot, let params = params(of: signed.publish) else {
            wait(PermissionSigningWords.notSent(computer.name))
            return .over
        }
        guard registration.keyFingerprint == signed.registration.keyFingerprint else {
            await letGo(PermissionSigningWords.otherKey(purpose), ifThere: PermissionSigningWords.otherKeyAgain(purpose, computer.name))
            return .over
        }
        let isStillSame = watch()
        defer { endWatch() }
        do {
            let reply = try await computer.client.publishRecords(params) {
                isStillSame() && validity.isValid && snapshot.presenceSessionSerial() == registration.session
            }
            return read(reply.body)
        } catch let error as ManagementTrackedCallError {
            if error.underlying.unwrappingUndispatched is ManagementDispatchVeto {
                if isChange(isStillSame: isStillSame()) { await listChanged() } else { wait(PermissionSigningWords.notSent(computer.name)) }
                return .over
            }
            if let code = error.underlying.managementCode { return await refused(code) }
            if SendFailureDisposition(error.underlying) == .notEnqueued {
                wait(PermissionSigningWords.notSent(computer.name))
                return .over
            }
            guard let effect = error.lostReplyEffect else { return mayBeThere() }
            self.signed?.effect = effect
            return await settle(effect)
        } catch {
            return mayBeThere()
        }
    }

    /// What the transport knows about a try whose answer was lost.
    private func settle(_ effect: String) async -> Sent {
        switch await computer.client.settledMutation(effect: effect, method: FedOperation.fleetRecordPublish.rawValue) {
        case let .reply(body): return read(body)
        case let .refused(error):
            signed?.effect = nil
            return await refused(error.managementCode)
        case .notSent:
            signed?.effect = nil
            wait(PermissionSigningWords.notSent(computer.name))
            return .over
        case .indeterminate: return mayBeThere()
        case .unknown: return .unknown
        }
    }

    private func mayBeThere() -> Sent {
        signed?.effect = nil
        signed?.mayBeThere = true
        return .again
    }

    /// An answer proves only the records that it names in a form that is documented.
    private func read(_ body: Data) -> Sent {
        guard let signed else { return .over }
        let taken = PermissionsPrepare.taken(Array(zip(signed.publish.ids, signed.digests)), body)
        return prove(wanted(for: taken, in: body)) ? .over : mayBeThere()
    }

    private func refused(_ code: String?) async -> Sent {
        if code == PermissionsPrepare.conflict {
            // It has a record under this id. Whether that's this one, only its list can say.
            signed?.mayBeThere = true
            await unsure()
            return .over
        }
        guard signed?.mayHaveArrived == true else {
            let isBatch = wanted.count > 1
            signed = nil
            isOutdated = true
            stop(code == PermissionsPrepare.tooLarge && isBatch ? tooManyLine : PermissionSigningWords.refused(computer.name))
            return .over
        }
        if await readAgain(), isProvenByList() { return .over }
        stop(PermissionSigningWords.refusedThisTime(computer.name), again: .send)
        return .over
    }

    /// Only the list can say more now.
    private func unsure() async {
        if await readAgain(), isProvenByList() { return }
        wait(PermissionSigningWords.unconfirmed(computer.name))
    }

    /// Asks the list that was just read. Without a try that may have arrived it proves nothing: somebody else could have done the same.
    private func isProvenByList() -> Bool {
        guard let signed, signed.mayHaveArrived else { return false }
        return prove(wantedProvenByList(ids: signed.publish.ids))
    }

    /// Whether all of it is with the computer now. What is proven is said at once, also if the others aren't.
    private func prove(_ found: Set<String>) -> Bool {
        guard let signed else { return false }
        let new = found.subtracting(signed.proven)
        if !new.isEmpty { areTaken(new) }
        self.signed?.proven.formUnion(new)
        guard signed.proven.union(new) == wanted else { return false }
        self.signed = nil
        stage = .done
        isOutdated = true
        return true
    }
}
