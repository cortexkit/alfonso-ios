import Foundation
import Synchronization

/// The part of a Save that turns plugins on for a Fonso.
///
/// What counts on all of the person's computers is signed first (`PluginSigning`), then the configuration is saved, and only then the signed
/// permissions go out: to Approvals (`PluginSending`), and to the plugin's own service on this computer.
extension ConfigurationModel {
    /// How the plugins of a Save may be turned on. For one that was signed that's in `signedPlugins`. One without either stays off.
    struct PluginAnswers {
        /// Nothing to sign: they count on this computer alone.
        var onlyHere: Set<String> = []
        /// Why others stay off.
        var problems: [String: String] = [:]
    }

    /// Whether a signed permission may go to the plugin's service now.
    enum PluginGate {
        /// The transport asks this once more right before it writes.
        case open(@Sendable () -> Bool)
        /// It never goes, and the person has to sign again.
        case outdated(String)
        /// It can go later.
        case held(String)
    }

    // MARK: The signature

    /// Has the person sign what these plugins need to count on all computers, on one sheet. Nil if nothing may go out. `changes` says why
    /// plugins that were signed before need that again, and `isFollowUp` that the rest of the Save has already gone out.
    func permits(for packages: [String], changes: [String: String] = [:], isFollowUp: Bool = false, isRestSaved: Bool = false,
                 _ client: Client, _ agent: Agent) async -> PluginAnswers? {
        var changes = changes
        for (package, kept) in signedPlugins {
            guard draft.plugins[package] == true, draft.pluginRows[package] == kept.row else {
                signedPlugins[package] = nil
                continue
            }
            sharedPlugins.insert(package)
            guard packages.contains(package), let line = lapse(of: kept, client) else { continue }
            signedPlugins[package] = nil
            changes[package] = line
        }
        let rows = (plugins ?? []).filter { packages.contains($0.package) && signedPlugins[$0.package] == nil && draft.pluginRows[$0.package] == $0 }
        guard !rows.isEmpty else { return .init() }
        // Without a key there's nothing that this phone could sign, as on a simulator.
        guard signingPhone.keys.canSign else { return .init(onlyHere: Set(rows.map(\.package))) }
        let why = Set(rows.compactMap { changes[$0.package] }).sorted().joined(separator: " ")
        let signing = PluginSigning(rows, for: agent.id, on: signingComputer(client), phone: signingPhone, page: signingPage(client, agent),
                                    shared: sharedPlugins, change: why.isEmpty ? nil : why, isRestSaved: isRestSaved)
        await signing.prepare()
        guard targetIsCurrent() else { return nil }
        if signing.isTooMuch {
            status = ConfigurationWords.tooManyPlugins
            return nil
        }
        if signing.stage == .ready {
            guard showSigning?(signing) == true else {
                status = ConfigurationWords.notSaved
                return nil
            }
            let outcome = await signing.outcome()
            guard targetIsCurrent() else { return nil }
            guard outcome == .goesOn else {
                sayWhatStaysOff(signing, isFollowUp: isFollowUp)
                return nil
            }
        }
        sharedPlugins.formUnion(signing.shared)
        if let signature = signing.signature {
            // Kept until the computer has it, so that nobody has to sign it a second time if the Save stops before that.
            for row in rows where signature.packages.contains(row.package) { signedPlugins[row.package] = .init(row: row, signature: signature) }
        }
        return .init(onlyHere: signing.onlyHere, problems: signing.problems)
    }

    /// Cancel at the beginning of a Save leaves the page as it was. If nothing was left to sign, or if the rest is saved already, the rows say
    /// why these plugins stay off.
    private func sayWhatStaysOff(_ signing: PluginSigning, isFollowUp: Bool) {
        var nothingToSign = false
        if case .stopped = signing.stage { nothingToSign = true }
        guard isFollowUp || nothingToSign else { return }
        for (package, line) in signing.problems { pluginErrors[package] = line }
        guard isFollowUp else { return }
        for package in signing.packages { pluginErrors[package] = ConfigurationWords.pluginNotAllowed(title(of: package)) }
    }

    private func signingComputer(_ client: Client) -> PermissionsComputer {
        .init(id: client.management.computerID ?? "", name: computer, client: client.management)
    }

    private func signingPage(_ client: Client, _ agent: Agent) -> PluginSigning.Page {
        let rows = draft.pluginRows
        return .init(
            listed: { [weak self] in self?.soleRow($0) },
            isWanted: { [weak self] package in
                guard let self, let row = rows[package] else { return false }
                return draft.plugins[package] == true && draft.pluginRows[package] == row && soleRow(package) == row
            },
            readAgain: { [weak self] in await self?.readPlugins(client, agent) != nil },
            watch: { [weak self] in self?.watchRows($0) ?? { false } })
    }

    private func title(of package: String) -> String { soleRow(package)?.title ?? Self.pluginTitle(package) }

    // MARK: On its way

    /// Sends what was signed for these plugins to Approvals, one call for each signature. Returns those that count on all computers already,
    /// so that nothing is left to do for them.
    func sendSigned(_ packages: [String], _ client: Client, _ agent: Agent) async -> Set<String> {
        var alreadyOn = Set<String>()
        while targetIsCurrent(), let next = packages.lazy.compactMap({ self.signedPlugins[$0] }).first(where: { !$0.isSettled }) {
            let together = packages.filter { package in
                signedPlugins[package].map { !$0.isSettled && $0.signature.signed.publish == next.signature.signed.publish } == true
            }
            for package in together { signedPlugins[package]?.isTried = true }
            let results = await PluginSending(next.signature, only: together, for: agent.id, on: signingComputer(client), phone: signingPhone,
                                              page: signingPage(client, agent)).run()
            guard targetIsCurrent() else { return alreadyOn }
            for package in together {
                switch results[package] {
                case let .taken(container)?: signedPlugins[package]?.container = container
                case .alreadyOn?:
                    signedPlugins[package] = nil
                    alreadyOn.insert(package)
                case let .outdated(line)?: outdate(package, because: line)
                case let .held(line)?: pluginErrors[package] = line
                case let .failed(line)?:
                    signedPlugins[package] = nil
                    pluginErrors[package] = line
                case nil:
                    signedPlugins[package] = nil
                    pluginErrors[package] = PermissionSigningWords.unconfirmed(computer)
                }
            }
        }
        for package in packages { signedPlugins[package]?.isTried = false }
        return alreadyOn
    }

    /// Turns a plugin on as far as the person has allowed it. One that they have signed goes only with the container that Approvals has.
    func turnOnPlugin(_ id: String, planned: Wire.Plugin?, _ answers: PluginAnswers, _ client: Client, _ agent: Agent) async -> Bool {
        guard let signed = signedPlugins[id] else {
            guard answers.onlyHere.contains(id) else { return false }
            return await grantPlugin(id, planned: planned, client, agent)
        }
        guard signed.container != nil else { return false }
        // The signed permission can be there before this call, because Approvals passes it on.
        if soleRow(id)?.state == Wire.AccessState.granted.rawValue {
            signedPlugins[id] = nil
            return countsEverywhere(id)
        }
        return await grantPlugin(id, planned: planned, signed: signed, client, agent)
    }

    /// The person has read that it counts on all of their computers, so nothing less is what they wanted. If it's less, the row says so.
    func countsEverywhere(_ id: String) -> Bool {
        let row = soleRow(id), isOn = row?.state == Wire.AccessState.granted.rawValue && row?.problem == nil
        if isOn, row?.shared == true { return true }
        pluginErrors[id] = isOn ? ConfigurationWords.pluginOnlyHereSoFar(title(of: id), computer: computer) : PermissionSigningWords.unconfirmed(computer)
        return false
    }

    /// Everything that has to hold when a signed permission goes to the plugin's service: it's in time, the computer knows the key that has
    /// signed it over the session that is open now, and the row is the one that the person saw.
    func gate(for id: String, _ signed: SignedPlugin, _ client: Client) async -> PluginGate {
        if let line = lapse(of: signed, client) { return .outdated(line) }
        let registry = signingPhone.keys.registry
        guard let computerID = client.management.computerID,
              let registration = await registry.current(computerID: computerID, client: client.management),
              let validity = registry.validity(for: registration, computerID: computerID),
              let session = client.management as? any GrantBatchSessionSnapshot else {
            return .held(ChoiceBlocker.keyNotKnown.line(computer: computer))
        }
        // Both can have changed while the session was asked.
        if let line = lapse(of: signed, client) { return .outdated(line) }
        guard draft.plugins[id] == true, draft.pluginRows[id] == signed.row, soleRow(id) == signed.row else {
            return .outdated(PermissionSigningWords.changed)
        }
        let isSameRow = watchRows([id]), now = signingPhone.now, untilMs = signed.signature.untilMs
        return .open {
            isSameRow() && validity.isValid && session.presenceSessionSerial() == registration.session
                && Int64(now().timeIntervalSince1970 * 1_000) <= untilMs
        }
    }

    /// Why a signed permission can't be used any more: it's too late, or the computer knows another key of this phone now.
    private func lapse(of signed: SignedPlugin, _ client: Client) -> String? {
        // After Approvals has it, nobody can say that nothing was sent.
        let isSent = signed.container != nil
        if signingPhone.nowMs > signed.signature.untilMs {
            return isSent ? PermissionSigningWords.tooLateAgain(computer) : PermissionSigningWords.tooLate(.turnOn)
        }
        if let known = signingPhone.keys.registry.registration(computerID: client.management.computerID)?.keyFingerprint,
           known != signed.signature.signed.registration.keyFingerprint {
            return isSent ? PermissionSigningWords.otherKeyAgain(.turnOn, computer) : PermissionSigningWords.otherKey(.turnOn)
        }
        return nil
    }

    /// Nothing has gone to the plugin's service, and the computer hasn't refused anything. Always false, as nothing is turned on.
    func keepBack(_ id: String, _ gate: PluginGate) -> Bool {
        switch gate {
        case .open: break
        case let .outdated(line): outdate(id, because: line)
        case let .held(line): pluginErrors[id] = line
        }
        return false
    }

    /// The person has to sign this one again. If it's on by now without counting everywhere, its row says that instead.
    func outdate(_ id: String, because line: String) {
        signedPlugins[id] = nil
        if soleRow(id)?.state == Wire.AccessState.granted.rawValue {
            _ = countsEverywhere(id)
        } else {
            outdatedPlugins[id] = line
            pluginErrors[id] = line
        }
    }

    private func watchRows(_ packages: [String]) -> @Sendable () -> Bool {
        let watch = PluginRowWatch(packages.compactMap { soleRow($0) })
        pluginRowWatch = watch
        return { watch.isSame }
    }

    // MARK: Once more

    /// The person reads the new lines of these plugins and says yes again. True if all of them are turned on, nil if the Save stops here.
    func signOutdatedPlugins(isRestSaved: Bool, _ client: Client, _ agent: Agent) async -> Bool? {
        var isWhole = true
        while !outdatedPlugins.isEmpty {
            guard pendingCheck == nil, targetIsCurrent() else { return nil }
            let changes = outdatedPlugins, again = changes.keys.sorted()
            outdatedPlugins = [:]
            guard let answers = await permits(for: again, changes: changes, isFollowUp: true, isRestSaved: isRestSaved && isWhole, client, agent)
            else { return nil }
            for id in again {
                // A plugin whose row is gone has nothing new to say, so the reason stays.
                let isAnswered = signedPlugins[id] != nil || answers.onlyHere.contains(id)
                pluginErrors[id] = answers.problems[id] ?? (isAnswered ? nil : changes[id])
            }
            let alreadyOn = await sendSigned(again, client, agent)
            for id in again where !alreadyOn.contains(id) {
                guard targetIsCurrent() else { return nil }
                let saved = await turnOnPlugin(id, planned: draft.pluginRows[id], answers, client, agent)
                if !saved, outdatedPlugins[id] == nil { isWhole = false }
                if pendingCheck != nil { return nil }
            }
        }
        return isWhole
    }

    /// The person has signed it, and it only has to go out.
    func isOnlyToSend(_ id: String) -> Bool {
        draft.plugins[id] == true && signedPlugins[id].map { $0.row == draft.pluginRows[id] } == true
    }

    func canSendPluginAgain(_ id: String) -> Bool { !saving && isOnlyToSend(id) }

    /// Sends the same signed permission, because the person asks for it. Nobody signs anything, unless it doesn't count any more.
    func sendPluginAgain(_ id: String) async {
        guard takesEdits, !unreachable, pluginAvailable, canSendPluginAgain(id), let client, let agent, targetIsCurrent() else { return }
        beginSaving()
        defer { finishSaving() }
        sharedPlugins.insert(id)
        pluginErrors[id] = nil
        status = nil
        onChange?()
        var saved = await sendSigned([id], client, agent).contains(id)
        if !saved { saved = await turnOnPlugin(id, planned: draft.pluginRows[id], .init(), client, agent) }
        guard pendingCheck == nil else { return }
        if outdatedPlugins[id] != nil { saved = await signOutdatedPlugins(isRestSaved: false, client, agent) == true }
        if saved, targetIsCurrent(), draft.count == 0, pluginRemovals.isEmpty { status = String(localized: .Configuration.makeupSaved) }
    }
}

/// A permission that the person has signed for a plugin, until the computer has turned the plugin on with it.
struct SignedPlugin {
    /// As the person saw it when they signed.
    let row: ConfigurationWire.Plugin
    let signature: PluginSigning.Signature
    /// What Approvals has for it. Nil until it has gone out.
    var container: String?
    /// It was sent in this Save, whatever became of it.
    var isTried = false

    /// There's nothing to send to Approvals, or not now.
    var isSettled: Bool { container != nil || isTried }
}

/// Says on any thread whether plugin rows are still as they were. Once they aren't, or the page is gone, that stays so.
final class PluginRowWatch: Sendable {
    private let rows: [ConfigurationWire.Plugin]
    private let same = Mutex(true)

    init(_ rows: [ConfigurationWire.Plugin]) { self.rows = rows }

    var isSame: Bool { same.withLock { $0 } }
    func end() { same.withLock { $0 = false } }
    func compare(_ listed: (String) -> ConfigurationWire.Plugin?) {
        if !rows.allSatisfy({ listed($0.package) == $0 }) { end() }
    }
}
