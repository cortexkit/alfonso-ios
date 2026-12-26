import Foundation
import SubcFed

/// Keeps the share directory (SubcFed's `FedShareDirectory`) current: the
/// snapshot the share sheet reads to reach each paired computer by itself,
/// with no access to the app's transport state.
///
/// It holds, per paired computer, the direct addresses the app has learned
/// and whether the computer's authenticated hello said it serves share
/// sessions, and rewrites the snapshot whenever one of those changes: a
/// computer is paired or unpaired (`paired`), a session is installed or new
/// addresses are learned (`learned`). A fact a client hasn't learned in this
/// run keeps its last published value, seeded from the snapshot on disk, so
/// a launch or a disconnect never makes a computer look unreachable to the
/// share sheet.
@MainActor
final class ShareDirectoryPublisher {
    struct Facts: Equatable, Sendable {
        /// The share sheet tries each in turn before giving up, within a
        /// short time, so only a few are worth listing.
        static let maximumLANCandidates = 4

        var lan: [FedLANDirectCandidate] = []
        var publicCandidates: [FedPublicDirectCandidate] = []
        /// Nil when not yet learned in this run.
        var advertisedShareV1: Bool?
        var payloadDeclarations: [FedSharePayloadDeclaration]? = nil
    }

    /// Writes the snapshot for these computers, in the live app through
    /// `FedShareDirectory.update` with the app's one open state store.
    typealias Update = @Sendable ([FedShareComputer]) async throws -> Void

    private let update: Update
    private var paired: [String] = []
    private var facts: [String: Facts]
    /// What the last successful write held, so an unchanged state isn't
    /// written again.
    private(set) var published: [String: Facts]?
    private var tail: Task<Void, Never>?
    private var pausedForAccountDeletion = false

    init(update: @escaping Update, seed: [String: Facts] = [:]) {
        self.update = update
        facts = seed
    }

    /// The live app's publisher: writes the App Group snapshot with the
    /// phone's own key and the transport's state store, and starts from what
    /// the snapshot on disk already says.
    static func live(
        root: URL?, stateStore: @escaping @Sendable () async throws -> any FedStateStore
    ) -> ShareDirectoryPublisher {
        guard let root else { return ShareDirectoryPublisher(update: { _ in }) }
        let directory = FedShareDirectory(directoryURL: root)
        let keychain = AppStores.current.keychain
        var seed: [String: Facts] = [:]
        for entry in (try? directory.read()) ?? [] {
            seed[HexEncoding.encode(entry.publicKey)] = Facts(
                lan: entry.lanCandidates, publicCandidates: entry.publicCandidates,
                advertisedShareV1: entry.advertisedShareV1, payloadDeclarations: entry.payloadDeclarations)
        }
        return ShareDirectoryPublisher(
            update: { computers in
                let ownKey = try await keychain.phoneKeys().staticPublicKey()
                try await directory.update(
                    computers: computers, ownPublicKey: ownKey, stateStore: try await stateStore())
            },
            seed: seed)
    }

    /// The paired computers (`PairedComputer.id`), after any pairing change.
    /// A computer no longer paired leaves the snapshot.
    func paired(_ computerIDs: [String]) async {
        guard !pausedForAccountDeletion else { return }
        paired = computerIDs
        await publish()
    }

    /// What a computer's client has learned. Facts it doesn't know yet keep
    /// their earlier value.
    func learned(_ new: Facts, forComputer computerID: String) async {
        guard !pausedForAccountDeletion else { return }
        var merged = facts[computerID] ?? Facts()
        if !new.lan.isEmpty { merged.lan = new.lan }
        if !new.publicCandidates.isEmpty { merged.publicCandidates = new.publicCandidates }
        if let advertised = new.advertisedShareV1 { merged.advertisedShareV1 = advertised }
        if let declarations = new.payloadDeclarations { merged.payloadDeclarations = declarations }
        facts[computerID] = merged
        await publish()
    }

    /// Finish any pending write before erasing the paired-computer snapshot in
    /// the App Group, so an old write cannot recreate it after erasure.
    /// Facts learned under the old identity cannot seed the replacement.
    func pauseForAccountDeletion() async {
        pausedForAccountDeletion = true
        await tail?.value
        paired = []
        facts = [:]
        published = nil
    }

    func resumeAfterAccountDeletion() {
        pausedForAccountDeletion = false
    }

    private func publish() async {
        // One write at a time, in order, so an older state never lands after a
        // newer one; each write reads the state current when it starts.
        let previous = tail
        let next = Task { @MainActor in
            await previous?.value
            await self.write()
        }
        tail = next
        await next.value
    }

    private func write() async {
        guard !pausedForAccountDeletion else { return }
        var current: [String: Facts] = [:]
        for id in paired { current[id] = facts[id] ?? Facts() }
        guard current != published else { return }
        let computers = paired.compactMap { id -> FedShareComputer? in
            guard let key = HexEncoding.decode(id), key.count == 32 else { return nil }
            let known = current[id] ?? Facts()
            return FedShareComputer(
                publicKey: key, lanCandidates: known.lan, publicCandidates: known.publicCandidates,
                advertisedShareV1: known.advertisedShareV1 ?? false,
                payloadDeclarations: known.payloadDeclarations ?? [])
        }
        // A failed write (no key yet, or the store not open) is tried again
        // at the next change, because `published` keeps the last success.
        guard (try? await update(computers)) != nil else { return }
        published = current
    }
}
