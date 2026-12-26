import Foundation
import Observation

/// The model catalog's names for the model ids on screen, one store per
/// computer (`display.model_names`).
///
/// The phone used to form a model's name from its id alone, which let the
/// phone and the desktop name the same model differently. This store asks the
/// computer that runs the model, so both write the catalog's words.
///
/// What a store promises:
///
/// - It asks for the ids callers show, once each, at most
///   `ModelNames.maxIDsPerRead` per read.
/// - It keeps answers for `ModelNames.lifetime`, also on disk so a new launch
///   can name cached choices immediately. Expired names are read again.
/// - A failure leaves callers on this phone's own words. Only a retryable
///   refusal, or a failure that says nothing about the catalog, is asked again
///   the next time the ids appear; a permanent refusal stops the store until
///   the app restarts. No path retries on its own, so nothing loops.
/// - Nothing is asked of a computer whose catalog doesn't offer the operation;
///   callers keep this phone's own words.
@MainActor @Observable final class ModelNamesStore {
    private static var computers: [String: ModelNamesStore] {
        get { AppStores.current.modelNames }
        set { AppStores.current.modelNames = newValue }
    }

    /// Live surfaces on the same computer share one in-memory catalog cache.
    static func shared(client: any ManagementClient) -> ModelNamesStore {
        guard let key = client.computerID else { return ModelNamesStore(client: client) }
        if let store = computers[key] {
            store.client = client
            return store
        }
        let store = ModelNamesStore(client: client, file: ModelPickerCache.file(computer: key, name: "names"))
        computers[key] = store
        return store
    }

    /// One name the catalog gave, with when it was learned.
    struct Entry: Equatable {
        let answer: ModelNameAnswer
        let learnedAtMs: Int64
    }

    private var client: any ManagementClient
    private let nowMs: @MainActor () -> Int64
    private let file: URL?
    private let writer = ModelPickerCacheWriter()

    private struct SavedName: Codable {
        let name: String?
        let provider: String?
        let variant: String?
        let learnedAtMs: Int64
    }
    private var entries: [String: Entry] = [:]
    private var restored: Set<String> = []
    private var pending: [String] = []
    private var reading: Set<String> = []
    private var worker: Task<Void, Never>?
    private var retryable: Set<String> = []

    /// A permanent refusal stops reads for the remainder of this app run.
    private(set) var stopped = false
    private(set) var offered: Bool?
    private(set) var reads = 0

    init(client: any ManagementClient,
         nowMs: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
         file: URL? = nil) {
        self.client = client
        self.nowMs = nowMs
        self.file = file
        if let saved = ModelPickerCache.load([String: SavedName].self, from: file) {
            restored = Set(saved.keys)
            entries = saved.mapValues {
                Entry(answer: ModelNameAnswer(name: $0.name, provider: $0.provider, variant: $0.variant), learnedAtMs: $0.learnedAtMs)
            }
        }
    }

    /// An empty answer is distinct from no answer. A name restored from disk
    /// remains visible even when expired; load still refreshes it in the background.
    func answer(for id: String) -> ModelNameAnswer? {
        guard let entry = entries[id], !expired(entry) || restored.contains(id) else { return nil }
        return entry.answer
    }

    /// The words for `id` as it appears now: the catalog's, else this phone's
    /// own name formed from the id, so a line never waits empty.
    func label(for id: String) -> String {
        ModelNames.label(id: id, answer: answer(for: id))
    }

    /// Asks for a name for `id` when the store holds none. A view calls this
    /// when it appears, which is the one moment a refused name is worth asking
    /// for again: any redraw of the same view, and any repeat, is not.
    func noteAppeared(_ id: String) {
        retryable.remove(id)
        enqueue([id])
    }

    /// Asks for the names of `ids`, returning once each has an answer or the
    /// asks have ended. Repeats are asked once, in batches of at most
    /// `ModelNames.maxIDsPerRead`.
    func load(_ ids: [String]) async {
        enqueue(ids)
        await worker?.value
    }

    private func enqueue(_ ids: [String]) {
        let wanted = unique(ids).filter { needsRead($0) && !pending.contains($0) }
        pending.append(contentsOf: wanted)
        if !pending.isEmpty, worker == nil {
            worker = Task { [weak self] in
                // Sibling views enqueue their ids before the first read leaves.
                await Task.yield()
                await self?.readAll()
            }
        }
    }

    /// One appearance: it clears what a refusal left waiting, then asks.
    func appear(_ ids: [String]) async {
        retryable.subtract(ids)
        await load(ids)
    }

    private func readAll() async {
        defer { pending.removeAll(); worker = nil }
        guard await start() else { return }
        while !pending.isEmpty, !stopped {
            let batch = Array(pending.prefix(ModelNames.maxIDsPerRead))
            pending.removeFirst(batch.count)
            // Mark before suspending, so concurrent appearances share this read.
            retryable.formUnion(batch)
            reading.formUnion(batch)
            await read(batch)
            reading.subtract(batch)
        }
    }

    /// The answer's line for a view: the catalog's name from `store` when one
    /// is held, else this phone's own name formed from the id.
    static func label(for id: String, store: ModelNamesStore?) -> String {
        guard let store else { return ModelNames.label(id: id, answer: nil) }
        return ModelNames.label(id: id, answer: store.answer(for: id))
    }

    /// Whether `id` should be asked for now: nothing is held or what is held
    /// is thirty minutes old, no refusal left it for a later appearance, and
    /// no ask is already under way.
    private func needsRead(_ id: String) -> Bool {
        guard !stopped else { return false }
        if let entry = entries[id], !expired(entry) { return false }
        return !retryable.contains(id) && !reading.contains(id)
    }

    private func expired(_ entry: Entry) -> Bool {
        Double(nowMs() - entry.learnedAtMs) >= ModelNames.lifetime * 1_000
    }

    /// The first ask's work: whether this computer offers the read at all.
    private func start() async -> Bool {
        guard !stopped else { return false }
        let available = await client.isOperationAvailable(FedOperation.displayModelNames.rawValue)
        offered = available
        guard available else { return false }
        return true
    }

    private func read(_ ids: [String]) async {
        reads += 1
        do {
            let data = try await ModelPickerTiming.call(client, method: FedOperation.displayModelNames.rawValue,
                params: ModelNames.params(ids))
            let start = ModelPickerTiming.begin("names.decode")
            let reply = try ModelNames.decode(data)
            ModelPickerTiming.end("names.decode", since: start)
            let at = nowMs()
            for id in ids {
                if let answer = reply.models[id] {
                    entries[id] = Entry(answer: answer, learnedAtMs: at)
                    restored.remove(id)
                    retryable.remove(id)
                }
            }
            writer.save(entries.mapValues {
                SavedName(name: $0.answer.name, provider: $0.answer.provider, variant: $0.answer.variant, learnedAtMs: $0.learnedAtMs)
            }, to: file)
        } catch {
            if !error.modelNamesRetryable, ManagementCallError.isPermanentRefusal(error) {
                stopped = true
            }
            // Anything else, such as a dropped connection, is left for the
            // next appearance the same way.
        }
    }

    private func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { (1...256).contains($0.utf8.count) && seen.insert($0).inserted }
    }

    func flush() async { await writer.flush() }

    /// A chat page can still hold this store, and must not save its names again.
    func forgetAll() async {
        entries = [:]
        restored = []
        retryable = []
        await writer.flush()
    }
}
