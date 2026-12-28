import Foundation
import Testing
import WebKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// One file read, its deadlines, and the WebKit adapter in front of the loader.
struct PageFileReadTests {
    private func file(_ artifact: String, _ data: Data) -> PageManifest.File {
        PageManifest.File(artifact: artifact, sha256: PageStandIn.sha256(data), size: data.count, mime: "text/plain")
    }

    private func read(
        _ file: PageManifest.File, client: PageArtifactClient,
        budget: PageReadBudget = PageReadBudget(), limits: PageReadLimits = .standard
    ) async throws -> Data {
        let ticket = try #require(budget.admit(reserving: file.size))
        defer { budget.settle(ticket) }
        return try await PageFileRead.read(file, client: client, budget: budget, ticket: ticket, limits: limits)
    }

    /// A file larger than one range is read range by range and checked as a
    /// whole against the manifest's checksum.
    @Test func aMultiRangeFileIsReadAndVerified() async throws {
        let big = Data((0..<(ArtifactRangeReader.maximumRangeLength * 2 + 5)).map { UInt8(truncatingIfNeeded: $0) })
        let client = PageArtifactClient(artifacts: ["art_big": big])
        #expect(try await read(file("art_big", big), client: client) == big)
        #expect(client.calls(.artifactReadRange) == 3)
    }

    @Test func bytesThatDontHashToTheManifestChecksumAreRefused() async throws {
        let client = PageArtifactClient()
        client.update { $0.corruptReads["art_app01"] = 1 }
        await #expect(throws: PageReadFailure.digestMismatch) {
            _ = try await read(file("art_app01", PageStandIn.appJS), client: client)
        }
    }

    @Test func aStatWhoseChecksumIsntTheManifestsIsRefused() async throws {
        let client = PageArtifactClient()
        client.update { $0.statDigestOverride["art_app01"] = String(repeating: "0", count: 64) }
        await #expect(throws: PageReadFailure.statMismatch) {
            _ = try await read(file("art_app01", PageStandIn.appJS), client: client)
        }
        #expect(client.calls(.artifactReadRange) == 0)
    }

    @Test func aStatWhoseSizeIsntTheManifestsIsRefused() async throws {
        let client = PageArtifactClient()
        let listed = PageManifest.File(
            artifact: "art_app01", sha256: PageStandIn.sha256(PageStandIn.appJS),
            size: PageStandIn.appJS.count + 1, mime: "text/plain")
        await #expect(throws: PageReadFailure.statMismatch) {
            _ = try await read(listed, client: client)
        }
    }

    @Test func eachCallMustAnswerWithinTheIdleDeadline() async throws {
        let client = PageArtifactClient()
        client.update { $0.rangeDelay = .seconds(5) }
        let started = ContinuousClock.now
        await #expect(throws: PageReadFailure.timedOut) {
            _ = try await read(
                file("art_app01", PageStandIn.appJS), client: client,
                limits: PageReadLimits(idle: .milliseconds(100), whole: .seconds(30)))
        }
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(await pageEventually { client.cancellations == 1 })
    }

    @Test func theWholeReadMustFinishWithinItsDeadline() async throws {
        let client = PageArtifactClient()
        client.update {
            $0.statDelay = .milliseconds(200)
            $0.rangeDelay = .milliseconds(200)
        }
        await #expect(throws: PageReadFailure.timedOut) {
            _ = try await read(
                file("art_app01", PageStandIn.appJS), client: client,
                limits: PageReadLimits(idle: .milliseconds(350), whole: .milliseconds(300)))
        }
    }

    /// The deadline never waits on an operation that ignores cancellation.
    @Test func theDeadlineDoesNotWaitForAnUncooperativeOperation() async throws {
        let started = ContinuousClock.now
        await #expect(throws: PageReadFailure.timedOut) {
            try await PageDeadline.run(within: .milliseconds(50)) {
                // Spins without checking for cancellation.
                let end = ContinuousClock.now + .seconds(1)
                while ContinuousClock.now < end { }
                return 1
            }
        }
        #expect(ContinuousClock.now - started < .milliseconds(900))
    }

    @Test func cancellingTheCallerEndsTheDeadlineAtOnce() async throws {
        let task = Task {
            try await PageDeadline.run(within: .seconds(30)) {
                try await Task.sleep(for: .seconds(30))
                return 1
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        let started = ContinuousClock.now
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func theBudgetReservesSizesSoConcurrentReadsCantOverspend() {
        let budget = PageReadBudget(maximumReads: 10, maximumBytes: 100)
        let first = budget.admit(reserving: 60)
        #expect(first != nil)
        #expect(budget.admit(reserving: 60) == nil)
        #expect(budget.readsUsed == 1)
        if let first {
            #expect(budget.charge(30, for: first))
            budget.settle(first)
        }
        #expect(budget.bytesUsed == 30)
        #expect(budget.admit(reserving: 70) != nil)
        #expect(budget.admit(reserving: 1) == nil)
    }
}

/// The WebKit scheme handler only forwards; these drive it with a stand-in
/// scheme task.
@MainActor
struct PageSchemeHandlerTests {
    @Test func aRequestIsForwardedAndAnsweredThroughTheSchemeTask() async throws {
        let loader = PageResourceLoader(manifest: try PageStandIn.manifest(), client: PageArtifactClient())
        let handler = PageSchemeHandler(loader: loader)
        let webView = WKWebView()
        let task = StandInSchemeTask(URL(string: "\(PageResourceLoader.scheme)://\(loader.host)/app.js")!)
        handler.webView(webView, start: task)
        #expect(await pageEventually { task.finished })
        #expect(task.response?.statusCode == 200)
        #expect(task.response?.value(forHTTPHeaderField: "Content-Type") == "text/javascript")
        #expect(task.response?.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(task.data == PageStandIn.appJS)

        let missing = StandInSchemeTask(URL(string: "\(PageResourceLoader.scheme)://\(loader.host)/nope")!)
        handler.webView(webView, start: missing)
        #expect(missing.response?.statusCode == 404)
        #expect(missing.data.isEmpty && missing.finished)
    }

    @Test func aStoppedSchemeTaskIsNeverTouchedAgain() async throws {
        let client = PageArtifactClient()
        client.update { $0.holdStats = true }
        let loader = PageResourceLoader(manifest: try PageStandIn.manifest(), client: client)
        let handler = PageSchemeHandler(loader: loader)
        let webView = WKWebView()
        let task = StandInSchemeTask(URL(string: "\(PageResourceLoader.scheme)://\(loader.host)/app.js")!)
        handler.webView(webView, start: task)
        #expect(await pageEventually { client.calls(.artifactStat) == 1 })
        handler.webView(webView, stop: task)
        task.stopped = true
        #expect(await pageEventually { client.cancellations == 1 })
        client.update { $0.holdStats = false }
        try await Task.sleep(for: .milliseconds(200))
        #expect(task.calls == 0)
    }
}

/// Records what the handler tells a WebKit scheme task.
private final class StandInSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    var response: HTTPURLResponse?
    var data = Data()
    var finished = false
    var stopped = false
    var calls = 0

    init(_ url: URL) { request = URLRequest(url: url) }

    func didReceive(_ response: URLResponse) {
        calls += 1
        self.response = response as? HTTPURLResponse
    }

    func didReceive(_ data: Data) {
        calls += 1
        self.data.append(data)
    }

    func didFinish() {
        calls += 1
        finished = true
    }

    func didFailWithError(_ error: any Error) {
        calls += 1
    }
}
