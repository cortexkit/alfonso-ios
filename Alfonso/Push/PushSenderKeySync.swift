import Foundation
import os

/// Where the sync keeps a computer's sender keys: `PushSenderKeyStore` in the
/// app. A protocol so a test can stand in a store that keeps less than it was
/// given, which is what shows the acknowledgement names only what was read
/// back.
protocol PushSenderKeyRecords: Sendable {
    func pairingGeneration(forComputer computerID: String) -> UUID
    func isCurrentPairingGeneration(_ generation: UUID, forComputer computerID: String) -> Bool
    func replaceKeys(_ keys: [PushSenderKey], forComputer computerID: String, generation: UUID?) throws
    func computer(_ computerID: String) throws -> PushSenderComputer?
    func recordSecrets(_ secrets: [Data: PushSecret], forComputer computerID: String, generation: UUID) throws
    func recordSealKeyTaken(_ publicKeyHex: String, forComputer computerID: String, generation: UUID) throws
}

extension PushSenderKeyStore: PushSenderKeyRecords {}

/// Reads each paired computer's push sender keys, stores them, and
/// acknowledges the set the phone now holds.
///
/// Prefrontal seals a phone's pushes in HPKE Auth mode (envelope version 2) only
/// once that phone has acknowledged a sender key, and from then on never in
/// Base mode. The notification extension has no network and opens a version 2
/// push only with a key already in the Keychain. So the order is the safety
/// rule: store first, read the store back, and acknowledge only what was read
/// back. An acknowledgement of a key the phone doesn't hold would get pushes
/// sealed that the extension can't open.
///
/// The acknowledgement is also where the phone names its own sealing key to a
/// computer that takes one, so that no server chooses it. The same rule holds:
/// it names the key the store returns right before sending. What each computer
/// took is noted beside its keys, and decides when an earlier sealing key of
/// the phone can be deleted.
///
/// Before it, the phone asks the computer's vault for the secrets that belong to
/// the listed keys, if the connection allows that. The acknowledgement names every
/// secret the phone then holds, because each one replaces all that the computer
/// noted before. The secrets are read again in each session, although they don't
/// change with their key: a computer that couldn't use the one the phone named
/// needs the right one from there.
///
/// One run at a time per computer. Requests that arrive while that
/// computer's run is going are folded into exactly one more run after it;
/// requests during that follow-up run schedule one more again.
actor PushSenderKeySync {
    /// How one run ended.
    enum Outcome: Equatable, Sendable {
        /// The read failed, with the computer's refusal code when it gave one
        /// (`sender_keys_unavailable` during a vault outage). Stored keys are
        /// kept and nothing is acknowledged.
        case readFailed(code: String?)
        /// The store refused the listing, or the stored sender keys or the
        /// phone's own sealing key couldn't be read back. Nothing is
        /// acknowledged, so the computer keeps what it noted before.
        case storeFailed
        /// The computer lists no keys, so the phone holds none for it and has
        /// nothing to acknowledge.
        case nothingToAcknowledge
        /// Prefrontal recorded `keyIDs` and will seal with `sealWith`.
        case acknowledged(keyIDs: [String], sealWith: String)
        /// The acknowledgement was refused, with the refusal code when there
        /// was one. Includes a second `unknown_sender_key` after a re-read.
        case acknowledgementFailed(code: String?)
    }

    private static let logger = Logger(subsystem: "io.cortexkit.alfonso", category: "push-sender-keys")

    private let store: any PushSenderKeyRecords
    private let sealingKeys: PushSealingKey
    /// The computers on the paired list, or nil while it can't be read.
    private let pairedComputers: @Sendable () -> Set<String>?
    /// Computers with a run going now.
    private var running: Set<String> = []
    /// Computers owed one more run when their current run ends, with the
    /// client the latest request named.
    private var owed: [String: (client: any ManagementClient, generation: UUID)] = [:]

    /// `store` defaults to the store bound for the current task, so a test
    /// bound to its own store keeps the sync off the shared Keychain item. The
    /// other two are bound now as well: a sync still going when the app is given
    /// other stores must not delete keys by another paired list.
    init(store: any PushSenderKeyRecords = PushSenderKeyStore.current, sealingKeys: PushSealingKey = .current,
         pairedComputers: @escaping @Sendable () -> Set<String>? = { [preferences = SharedPreferences.current] in
             PairedComputerList.savedComputerIDs(preferences: preferences)
         }) {
        self.store = store
        self.sealingKeys = sealingKeys
        self.pairedComputers = pairedComputers
    }

    /// Brings the stored keys of `computerID` up to date through `client`, the
    /// client of that same computer.
    ///
    /// Returns the outcome of every run this call performed: its own, then one
    /// follow-up for each run during which further requests arrived. Returns
    /// nothing when a run for the computer was already going: that run's
    /// caller performs the follow-up.
    @discardableResult
    func sync(computerID: String, client: any ManagementClient) async -> [Outcome] {
        let generation = (client as? any PairedComputerClient)?.pushPairingGeneration
            ?? store.pairingGeneration(forComputer: computerID)
        // A discarded session must not replace work queued by the current
        // pairing while an earlier connection is still finishing its read.
        guard store.isCurrentPairingGeneration(generation, forComputer: computerID) else { return [] }
        guard running.insert(computerID).inserted else {
            owed[computerID] = (client, generation)
            return []
        }
        defer { running.remove(computerID) }
        var outcomes = [await run(computerID: computerID, client: client, generation: generation)]
        while let next = owed.removeValue(forKey: computerID) {
            guard store.isCurrentPairingGeneration(next.generation, forComputer: computerID) else { continue }
            outcomes.append(await run(computerID: computerID, client: next.client, generation: next.generation))
        }
        return outcomes
    }

    /// Syncs every computer, side by side.
    func syncAll(_ computers: [(id: String, client: any ManagementClient)]) async {
        await withTaskGroup(of: Void.self) { group in
            for computer in computers {
                group.addTask { _ = await self.sync(computerID: computer.id, client: computer.client) }
            }
        }
    }

    /// One run: read, store, read back, acknowledge. Starts over from the read
    /// once when prefrontal says the acknowledgement named a key it no longer
    /// serves, which happens when the computer rotated keys between the read
    /// and the acknowledgement. No other failure is retried here; the next new
    /// session to the computer runs the sync again.
    private func run(computerID: String, client: any ManagementClient, generation: UUID) async -> Outcome {
        let computer = String(computerID.prefix(16))
        var reread = false
        while true {
            let listing: PushSenderKeyListing
            do {
                listing = try await ManagementReadPriority.withBackground { try await client.pushSenderKeys() }
            } catch {
                let code = error.managementCode
                Self.logger.notice(
                    "sender keys of \(computer, privacy: .public): read failed (\(code ?? "no code", privacy: .public)); stored keys kept"
                )
                return .readFailed(code: code)
            }

            let held: [String]
            let sealKey: String?
            var secretIDs: [String: String] = [:]
            do {
                try store.replaceKeys(listing.keys, forComputer: computerID, generation: generation)
                if listing.ackMembers.contains(PushSenderKeyWire.secretIDsMember) {
                    await storeSecrets(of: computerID, from: client, generation: generation)
                }
                let keys = try store.computer(computerID)?.keys ?? []
                held = Self.distinct(keys.map(\.keyIDHex))
                if listing.ackMembers.contains(PushSenderKeyWire.secretIDsMember) {
                    for key in keys { secretIDs[key.keyIDHex] = key.secret?.idHex }
                }
                sealKey = try sealKeyToName(in: listing)
            } catch {
                Self.logger.error(
                    "sender keys of \(computer, privacy: .public): store refused \(Self.joined(listing.keys.map(\.keyIDHex)), privacy: .public): \(String(describing: error), privacy: .public)"
                )
                return .storeFailed
            }
            guard !held.isEmpty else {
                Self.logger.notice("sender keys of \(computer, privacy: .public): none listed; nothing acknowledged")
                return .nothingToAcknowledge
            }

            let sealWith: String
            do {
                sealWith = try await client.acknowledgePushSenderKeys(held, sealKey: sealKey, secretIDs: secretIDs)
            } catch {
                let code = error.managementCode
                if code == PushSenderKeyWire.unknownKeyCode, !reread {
                    reread = true
                    Self.logger.notice(
                        "sender keys of \(computer, privacy: .public): \(Self.joined(held), privacy: .public) no longer all served; reading again"
                    )
                    continue
                }
                // The simulator profile isn't served the acknowledgement, so a
                // refusal there is expected; it is logged and not retried.
                Self.logger.notice(
                    "sender keys of \(computer, privacy: .public): acknowledgement of \(Self.joined(held), privacy: .public) refused (\(code ?? "no code", privacy: .public))"
                )
                return .acknowledgementFailed(code: code)
            }
            noteTaken(sealKey, by: computerID, generation: generation)
            if !held.contains(sealWith) {
                Self.logger.fault(
                    "sender keys of \(computer, privacy: .public): core will seal with \(sealWith, privacy: .public), which the acknowledgement of \(Self.joined(held), privacy: .public) did not name"
                )
            } else {
                Self.logger.info(
                    "sender keys of \(computer, privacy: .public): acknowledged \(Self.joined(held), privacy: .public); core seals with \(sealWith, privacy: .public)"
                )
            }
            return .acknowledged(keyIDs: held, sealWith: sealWith)
        }
    }

    /// Reads and stores the vault's secrets for this phone. Failing doesn't end the
    /// run: the keys are acknowledged all the same, with the secrets held before,
    /// and the computer seals without one where the phone has none.
    private func storeSecrets(of computerID: String, from client: any ManagementClient, generation: UUID) async {
        let computer = String(computerID.prefix(16))
        do {
            guard let secrets = try await ManagementReadPriority.withBackground({ try await client.pushSecrets() }) else { return }
            try store.recordSecrets(secrets, forComputer: computerID, generation: generation)
            Self.logger.info("secrets of \(computer, privacy: .public): \(secrets.count, privacy: .public) read")
        } catch {
            Self.logger.notice(
                "secrets of \(computer, privacy: .public): not read (\(error.managementCode ?? "no code", privacy: .public)); those held before stay"
            )
        }
    }

    /// The sealing key to name to a computer that takes one, nil for one that
    /// doesn't. Throws when the phone has none: an acknowledgement without the key
    /// would make the computer forget the one it noted.
    private func sealKeyToName(in listing: PushSenderKeyListing) throws -> String? {
        guard listing.ackMembers.contains(PushSenderKeyWire.sealKeyMember) else { return nil }
        guard let key = try sealingKeys.newestPublicKeyHex() else { throw PushSealingKey.Failure.keychain(errSecItemNotFound) }
        return key
    }

    /// Notes which sealing key the computer has taken, then deletes the earlier
    /// ones that no paired computer needs any more. Neither can fail the run:
    /// without the note the phone only keeps its earlier keys longer.
    private func noteTaken(_ sealKey: String?, by computerID: String, generation: UUID) {
        do {
            if let sealKey {
                try store.recordSealKeyTaken(sealKey, forComputer: computerID, generation: generation)
            }
            guard store.isCurrentPairingGeneration(generation, forComputer: computerID),
                  let paired = pairedComputers() else { return }
            try sealingKeys.forgetEarlierKeys(pairedComputers: paired) { try store.computer($0)?.sealKeyTaken }
        } catch {
            Self.logger.error(
                "sender keys of \(String(computerID.prefix(16)), privacy: .public): the sealing key it took couldn't be noted or earlier ones not deleted: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// `ids` with repeats removed, first spelling kept, in order.
    private static func distinct(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    private static func joined(_ ids: [String]) -> String {
        ids.isEmpty ? "no keys" : ids.joined(separator: ",")
    }
}
