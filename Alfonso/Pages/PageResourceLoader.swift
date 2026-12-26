import Foundation

/// One request the page's web view made of its custom scheme: answer it with a
/// status, headers and body, or fail it. The web view's scheme task stands
/// behind it in the app (`PageSchemeHandler`); tests stand in their own.
///
/// `PageResourceLoader` never calls either method on a request after it was
/// stopped, and calls at most one of them, once.
@MainActor
protocol PageResourceRequest: AnyObject {
    var url: URL? { get }
    func respond(_ response: PageResourceResponse)
    func fail(_ error: any Error)
}

/// What a page resource request is answered with.
struct PageResourceResponse: Equatable, Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data

    /// A file from the manifest, with the manifest's mime type, never cached
    /// by the web view.
    static func file(_ data: Data, mime: String) -> PageResourceResponse {
        PageResourceResponse(
            statusCode: 200,
            headers: ["Content-Type": mime, "Content-Length": String(data.count), "Cache-Control": "no-store"],
            body: data)
    }

    /// The one answer for everything the page may not have: a path the
    /// manifest doesn't list, a URL the path rule refuses, another host, a
    /// read past the page's budget, a full queue, or a failed read. It is the
    /// same bytes in every case, so the page can't tell them apart.
    static let notFound = PageResourceResponse(
        statusCode: 404,
        headers: ["Content-Length": "0", "Cache-Control": "no-store"],
        body: Data())
}

/// Serves one open page's files from its sealed manifest, and nothing else.
///
/// Bound to one manifest and one scheme host, a fresh random id made for this
/// page, so two open pages can never read each other's files or share a
/// cache. A request is answered only with an artifact the manifest lists for
/// its exact path, checked against the manifest's size and checksum; anything
/// else gets `PageResourceResponse.notFound`.
///
/// Main-actor isolated so that a web view stopping a request and a read
/// completing are ordered: a completion checks that its request is still live
/// and answers it in one step, with no suspension between, so it never reaches
/// a request the web view has stopped.
@MainActor
final class PageResourceLoader {
    /// The custom URL scheme every page is served on.
    static let scheme = "alfonso-page"
    /// Reads running at once; the rest wait in a queue.
    static let maximumInFlight = 4
    /// Requests that may wait for a read. One more is answered not found.
    static let maximumQueued = 16
    /// Attempts at one file when its bytes don't match its checksum.
    static let maximumAttempts = 2

    let host: String
    let manifest: PageManifest
    let budget: PageReadBudget
    private let client: any ManagementClient
    private let limits: PageReadLimits

    private struct Live {
        let generation: UInt64
        let request: any PageResourceRequest
        let file: PageManifest.File
        var work: Task<Void, Never>?
    }

    private struct Waiting: Equatable {
        let id: ObjectIdentifier
        let generation: UInt64
    }

    /// Keyed by artifact and checksum: the same bytes under the same checksum
    /// are the same file wherever the manifest lists them.
    private struct CacheKey: Hashable {
        let artifact: String
        let sha256: String
    }

    /// Requests not yet answered, failed or stopped. A request's generation
    /// tells it apart from a later request whose object happens to reuse its
    /// address.
    private var live: [ObjectIdentifier: Live] = [:]
    private var queue: [Waiting] = []
    private var inFlight = 0
    private var nextGeneration: UInt64 = 0
    private var cache: [CacheKey: Data] = [:]
    private(set) var isClosed = false

    init(
        manifest: PageManifest,
        client: any ManagementClient,
        host: String = PageResourceLoader.makeHost(),
        budget: PageReadBudget = PageReadBudget(),
        limits: PageReadLimits = .standard
    ) {
        self.manifest = manifest
        self.client = client
        self.host = host
        self.budget = budget
        self.limits = limits
    }

    /// A fresh random host for one open page: 128 random bits in hex.
    nonisolated static func makeHost() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<2).map { _ in
            let value = generator.next() as UInt64
            let hex = String(value, radix: 16)
            return String(repeating: "0", count: 16 - hex.count) + hex
        }.joined()
    }

    /// The URL the web view loads the page itself from. A decoded manifest's
    /// entry always passes the path rule, so this is nil only if that check
    /// is ever loosened, and then the page shows nothing rather than crashing.
    var entryURL: URL? {
        guard let path = PagePath(manifestKey: manifest.entry) else { return nil }
        return URL(string: "\(Self.scheme)://\(host)\(path.percentEncodedPath)")
    }

    /// Whether `url` is on this page's own scheme and host, with no userinfo
    /// and no port.
    func isOwnOrigin(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme == Self.scheme
            && components.percentEncodedHost == host
            && components.percentEncodedUser == nil
            && components.percentEncodedPassword == nil
            && components.port == nil
    }

    /// The manifest's file for a request URL, or nil when the URL is on
    /// another origin, its path is refused, or the manifest doesn't list it.
    func file(for url: URL?) -> PageManifest.File? {
        guard let url, isOwnOrigin(url), let path = PagePath(url: url) else { return nil }
        return manifest.file(at: path)
    }

    // MARK: Requests

    /// Answers a request the web view made, now or once its file is read.
    func start(_ request: any PageResourceRequest) {
        guard !isClosed else {
            request.fail(CancellationError())
            return
        }
        let id = ObjectIdentifier(request)
        guard live[id] == nil else { return }
        guard let file = file(for: request.url) else {
            request.respond(.notFound)
            return
        }
        if let data = cache[CacheKey(artifact: file.artifact, sha256: file.sha256)] {
            request.respond(.file(data, mime: file.mime))
            return
        }
        nextGeneration += 1
        let generation = nextGeneration
        live[id] = Live(generation: generation, request: request, file: file)
        if inFlight < Self.maximumInFlight {
            begin(Waiting(id: id, generation: generation))
        } else if queue.count < Self.maximumQueued {
            queue.append(Waiting(id: id, generation: generation))
        } else {
            live[id] = nil
            request.respond(.notFound)
        }
    }

    /// The web view stopped a request: its read is cancelled, and it is
    /// never answered.
    func stop(_ request: any PageResourceRequest) {
        let id = ObjectIdentifier(request)
        guard let entry = live.removeValue(forKey: id) else { return }
        entry.work?.cancel()
        queue.removeAll { $0.id == id }
    }

    /// The page closed: every read is cancelled, every request still waiting
    /// is failed, the cache is dropped and nothing more is served.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        let waiting = live
        live = [:]
        queue = []
        cache = [:]
        for entry in waiting.values {
            entry.work?.cancel()
            entry.request.fail(CancellationError())
        }
    }

    // MARK: Reads

    private func begin(_ waiting: Waiting) {
        guard let entry = live[waiting.id], entry.generation == waiting.generation else { return }
        let file = entry.file
        // Another request may have read the same file while this one waited.
        if let data = cache[CacheKey(artifact: file.artifact, sha256: file.sha256)] {
            answer(waiting, with: .file(data, mime: file.mime))
            return
        }
        inFlight += 1
        live[waiting.id]?.work = Task { [weak self] in
            let data = await self?.fetch(file)
            self?.finish(waiting, file: file, data: data)
        }
    }

    /// Reads `file`, trying once more if the bytes don't match its checksum.
    /// Every attempt is admitted by the budget first. Nil when the budget is
    /// spent, the read failed, or it was cancelled.
    private func fetch(_ file: PageManifest.File) async -> Data? {
        for attempt in 1...Self.maximumAttempts {
            guard !Task.isCancelled, let ticket = budget.admit(reserving: file.size) else { return nil }
            defer { budget.settle(ticket) }
            do {
                return try await PageFileRead.read(
                    file, client: client, budget: budget, ticket: ticket, limits: limits)
            } catch PageReadFailure.digestMismatch where attempt < Self.maximumAttempts {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    private func finish(_ waiting: Waiting, file: PageManifest.File, data: Data?) {
        guard !isClosed else { return }
        inFlight -= 1
        if let data {
            cache[CacheKey(artifact: file.artifact, sha256: file.sha256)] = data
            answer(waiting, with: .file(data, mime: file.mime))
        } else {
            answer(waiting, with: .notFound)
        }
        while inFlight < Self.maximumInFlight, !queue.isEmpty {
            begin(queue.removeFirst())
        }
    }

    /// Answers a request only if it is still the live request it was: not
    /// stopped, not closed, and not a later request at the same address.
    private func answer(_ waiting: Waiting, with response: PageResourceResponse) {
        guard let entry = live[waiting.id], entry.generation == waiting.generation else { return }
        live[waiting.id] = nil
        entry.request.respond(response)
    }

    // MARK: Inspection for tests

    var inFlightCount: Int { inFlight }
    var queuedCount: Int { queue.count }
}
