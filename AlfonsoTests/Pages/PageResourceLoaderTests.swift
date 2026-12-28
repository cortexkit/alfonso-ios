import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// One open page's resource loader: what it serves, what it refuses, and the
/// budgets, deadlines and cancellation it holds every read to.
@MainActor
struct PageResourceLoaderTests {
    private func loader(
        _ manifest: PageManifest? = nil,
        client: PageArtifactClient,
        budget: PageReadBudget = PageReadBudget(),
        limits: PageReadLimits = .standard
    ) throws -> PageResourceLoader {
        PageResourceLoader(
            manifest: try manifest ?? PageStandIn.manifest(), client: client, budget: budget, limits: limits)
    }

    private func url(_ loader: PageResourceLoader, _ path: String) -> String {
        "\(PageResourceLoader.scheme)://\(loader.host)\(path)"
    }

    /// Starts a request for `path` and waits for its answer.
    private func fetch(_ loader: PageResourceLoader, _ path: String) async -> RecordingPageRequest {
        let request = RecordingPageRequest(url(loader, path))
        loader.start(request)
        _ = await pageEventually { request.answerCount > 0 }
        return request
    }

    // MARK: Serving

    @Test func aListedFileIsServedWithItsManifestMimeAndNoStore() async throws {
        let page = try loader(client: PageArtifactClient())
        let request = await fetch(page, "/app.js")
        #expect(request.responses == [.file(PageStandIn.appJS, mime: "text/javascript")])
        let response = try #require(request.responses.first)
        #expect(response.statusCode == 200)
        #expect(response.body == PageStandIn.appJS)
        #expect(response.headers["Content-Type"] == "text/javascript")
        #expect(response.headers["Cache-Control"] == "no-store")
        #expect(response.headers["Content-Length"] == String(PageStandIn.appJS.count))
    }

    @Test func theEntryURLIsOnTheLoadersOwnHostAndServesTheEntry() async throws {
        let page = try loader(client: PageArtifactClient())
        let entry = try #require(page.entryURL)
        #expect(entry.absoluteString == url(page, "/index.html"))
        let request = RecordingPageRequest(entry)
        page.start(request)
        #expect(await pageEventually { request.answerCount > 0 })
        #expect(request.responses.first?.body == PageStandIn.entryHTML)
    }

    @Test func eachOpenPageGetsAFreshRandomHost() throws {
        let client = PageArtifactClient()
        let first = try loader(client: client)
        let second = try loader(client: client)
        #expect(first.host != second.host)
        #expect(first.host.utf8.count == 32)
        #expect(first.host.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }

    // MARK: The one 404

    /// A path the manifest doesn't list, one the parser refuses, and one over
    /// the page's budget all get the very same empty 404.
    @Test func missingRefusedAndOverBudgetPathsGetTheSame404() async throws {
        let client = PageArtifactClient()
        let page = try loader(client: client, budget: PageReadBudget(maximumReads: 1))
        let served = await fetch(page, "/index.html")
        #expect(served.responses.first?.statusCode == 200)

        let missing = await fetch(page, "/nope.js")
        let refused = await fetch(page, "/%2e%2e/app.js")
        let overBudget = await fetch(page, "/app.js")
        for request in [missing, refused, overBudget] {
            #expect(request.responses == [PageResourceResponse.notFound])
            #expect(request.failures.isEmpty)
        }
        let notFound = PageResourceResponse.notFound
        #expect(notFound.statusCode == 404 && notFound.body.isEmpty)
        #expect(notFound.headers == ["Content-Length": "0", "Cache-Control": "no-store"])
        // Nothing was read for any of them: one stat, the entry's.
        #expect(client.calls(.artifactStat) == 1)
    }

    @Test func requestsOffThePagesOwnOriginAreNotFound() async throws {
        let client = PageArtifactClient()
        let page = try loader(client: client)
        for address in [
            "\(PageResourceLoader.scheme)://otherhost/app.js",
            "\(PageResourceLoader.scheme)://user@\(page.host)/app.js",
            "\(PageResourceLoader.scheme)://user:pw@\(page.host)/app.js",
            "\(PageResourceLoader.scheme)://\(page.host):8080/app.js",
            "https://\(page.host)/app.js",
        ] {
            let request = RecordingPageRequest(address)
            page.start(request)
            #expect(request.responses == [.notFound], "\(address) was served")
        }
        #expect(client.calls.isEmpty)
    }

    @Test func theQueryAndFragmentAreIgnoredAndNeverForwarded() async throws {
        let client = PageArtifactClient()
        let page = try loader(client: client)
        let request = await fetch(page, "/app.js?token=secret#frag")
        #expect(request.responses.first?.body == PageStandIn.appJS)
        let sent = client.calls.map { "\($0.params)" }.joined()
        #expect(!sent.contains("secret") && !sent.contains("frag"))
    }

    /// Only the exact bytes of a manifest key match: no case folding and no
    /// Unicode normalization.
    @Test func lookupIsAnExactByteMatch() async throws {
        let manifest = try PageStandIn.manifest(files: [
            ("index.html", "art_entry01", PageStandIn.entryHTML),
            ("\u{E9}.css", "art_style01", PageStandIn.styleCSS),
        ])
        let page = try loader(manifest, client: PageArtifactClient())
        #expect(await fetch(page, "/%C3%A9.css").responses.first?.statusCode == 200)
        #expect(await fetch(page, "/e%CC%81.css").responses == [.notFound])
        #expect(await fetch(page, "/%C3%89.css").responses == [.notFound])
        #expect(await fetch(page, "/INDEX.html").responses == [.notFound])
    }

    // MARK: Integrity and retries

    @Test func aChecksumMismatchIsRetriedOnceAndBothAttemptsCount() async throws {
        let client = PageArtifactClient()
        client.update { $0.corruptReads["art_app01"] = 1 }
        let page = try loader(client: client)
        let request = await fetch(page, "/app.js")
        #expect(request.responses.first?.body == PageStandIn.appJS)
        #expect(client.calls(.artifactStat) == 2)
        #expect(page.budget.readsUsed == 2)
        #expect(page.budget.bytesUsed == 2 * PageStandIn.appJS.count)
    }

    @Test func aFileThatNeverMatchesIsAttemptedAtMostTwice() async throws {
        let client = PageArtifactClient()
        client.update { $0.corruptReads["art_app01"] = 99 }
        let page = try loader(client: client)
        let request = await fetch(page, "/app.js")
        #expect(request.responses == [.notFound])
        #expect(client.calls(.artifactStat) == 2)
        #expect(page.budget.readsUsed == 2)
    }

    /// A sealed artifact whose own checksum isn't the manifest's is not the
    /// listed file. It is refused without reading its bytes, and not retried.
    @Test func anArtifactWhoseStatDisagreesWithTheManifestIsNotServed() async throws {
        let client = PageArtifactClient()
        client.update { $0.statDigestOverride["art_app01"] = String(repeating: "0", count: 64) }
        let page = try loader(client: client)
        #expect(await fetch(page, "/app.js").responses == [.notFound])
        #expect(client.calls(.artifactStat) == 1)
        #expect(client.calls(.artifactReadRange) == 0)
    }

    // MARK: Budgets

    @Test func theStandardBudgetsAndLimits() {
        let budget = PageReadBudget()
        #expect(budget.maximumReads == 64)
        #expect(budget.maximumBytes == 20 * 1_048_576)
        #expect(PageResourceLoader.maximumInFlight == 4)
        #expect(PageResourceLoader.maximumAttempts == 2)
        #expect(PageReadLimits.standard == PageReadLimits(idle: .seconds(10), whole: .seconds(30)))
    }

    /// Failed reads use up the read budget too: once it is spent, even a
    /// good file is not read.
    @Test func failedReadsCountAgainstTheReadBudget() async throws {
        let client = PageArtifactClient()
        client.update { $0.corruptReads["art_app01"] = 99 }
        let page = try loader(client: client, budget: PageReadBudget(maximumReads: 3))
        #expect(await fetch(page, "/app.js").responses == [.notFound])
        #expect(await fetch(page, "/index.html").responses.first?.statusCode == 200)
        #expect(await fetch(page, "/css/style.css").responses == [.notFound])
        #expect(client.calls(.artifactStat) == 3)
    }

    /// The byte budget counts bytes that actually arrived, including those of
    /// an attempt that was thrown away, so a retry that won't fit is refused.
    @Test func theByteBudgetCountsBytesFromFailedAttempts() async throws {
        let client = PageArtifactClient()
        client.update { $0.corruptReads["art_app01"] = 1 }
        let size = PageStandIn.appJS.count
        let page = try loader(client: client, budget: PageReadBudget(maximumBytes: size + size / 2))
        #expect(await fetch(page, "/app.js").responses == [.notFound])
        #expect(page.budget.bytesUsed == size)
        #expect(client.calls(.artifactStat) == 1)
    }

    /// Bytes a computer sends past what was asked for are counted too.
    @Test func overDeliveredBytesAreCountedAndRefused() async throws {
        let client = PageArtifactClient()
        client.update { $0.overDeliver["art_app01"] = 1000 }
        let page = try loader(client: client)
        #expect(await fetch(page, "/app.js").responses == [.notFound])
        // A short or long range isn't a checksum mismatch, so it isn't retried.
        #expect(page.budget.bytesUsed == PageStandIn.appJS.count + 1000)
        #expect(client.calls(.artifactStat) == 1)
    }

    // MARK: Concurrency

    /// At most four reads run at once, sixteen more wait, and the next is
    /// refused straight away.
    @Test func readsAreLimitedToFourInFlightWithABoundedQueue() async throws {
        let files = (0..<21).map { ("f\($0).txt", "art_f\($0)", Data("file \($0)".utf8)) }
        let client = PageArtifactClient(artifacts: Dictionary(uniqueKeysWithValues: files.map { ($0.1, $0.2) }))
        client.update { $0.holdStats = true }
        let page = try loader(try PageStandIn.manifest(files: files), client: client)
        let requests = files.map { RecordingPageRequest(url(page, "/\($0.0)")) }
        requests.forEach(page.start)

        #expect(await pageEventually { client.calls(.artifactStat) == 4 })
        #expect(page.inFlightCount == 4)
        #expect(page.queuedCount == 16)
        #expect(requests[20].responses == [.notFound])
        #expect(requests[0..<20].allSatisfy { $0.answerCount == 0 })

        client.update { $0.holdStats = false }
        #expect(await pageEventually { requests[0..<20].allSatisfy { $0.answerCount == 1 } })
        for (request, file) in zip(requests[0..<20], files) {
            #expect(request.responses.first?.body == file.2)
        }
        #expect(client.maximumStatsInFlight == 4)
    }

    // MARK: Deadlines

    @Test func aReadThatGoesIdleIsRefused() async throws {
        let client = PageArtifactClient()
        client.update { $0.holdStats = true }
        let page = try loader(client: client, limits: PageReadLimits(idle: .milliseconds(100), whole: .seconds(30)))
        let request = await fetch(page, "/app.js")
        #expect(request.responses == [.notFound])
        #expect(await pageEventually { client.cancellations == 1 })
    }

    @Test func aReadThatTakesTooLongAltogetherIsRefused() async throws {
        let client = PageArtifactClient()
        client.update {
            $0.statDelay = .milliseconds(200)
            $0.rangeDelay = .milliseconds(200)
        }
        let slow = try loader(client: client, limits: PageReadLimits(idle: .milliseconds(350), whole: .milliseconds(300)))
        #expect(await fetch(slow, "/app.js").responses == [.notFound])

        // The same reads finish within a longer overall deadline.
        let patient = try loader(client: client, limits: PageReadLimits(idle: .milliseconds(350), whole: .seconds(5)))
        #expect(await fetch(patient, "/app.js").responses.first?.statusCode == 200)
    }

    // MARK: Cancellation

    /// The web view stopping a request cancels its management call at once,
    /// and nothing is ever said to the stopped request afterwards.
    @Test func stoppingARequestCancelsItsCallAndNeverAnswersIt() async throws {
        let client = PageArtifactClient()
        client.update { $0.holdStats = true }
        let page = try loader(client: client, limits: PageReadLimits(idle: .seconds(20), whole: .seconds(30)))
        let request = RecordingPageRequest(url(page, "/app.js"))
        page.start(request)
        #expect(await pageEventually { client.calls(.artifactStat) == 1 })

        request.stop(in: page)
        #expect(await pageEventually(timeout: .seconds(2)) { client.cancellations == 1 })
        #expect(await pageEventually { page.inFlightCount == 0 })
        client.update { $0.holdStats = false }
        try await Task.sleep(for: .milliseconds(100))
        #expect(request.answerCount == 0)
        #expect(!request.touchedAfterStop)
    }

    /// A read that completes after its request was stopped is not delivered,
    /// and a new request for the same file is read and answered on its own.
    @Test func aLateCompletionNeverReachesAStoppedRequest() async throws {
        let client = PageArtifactClient()
        client.update { $0.holdStats = true }
        let page = try loader(client: client, limits: PageReadLimits(idle: .seconds(20), whole: .seconds(30)))
        let stopped = RecordingPageRequest(url(page, "/app.js"))
        page.start(stopped)
        #expect(await pageEventually { client.calls(.artifactStat) == 1 })
        stopped.stop(in: page)
        client.update { $0.holdStats = false }
        let next = await fetch(page, "/app.js")
        #expect(next.responses.first?.statusCode == 200)
        try await Task.sleep(for: .milliseconds(200))
        #expect(stopped.answerCount == 0)
        #expect(!stopped.touchedAfterStop)
    }

    @Test func aStoppedQueuedRequestIsNeverRead() async throws {
        let files = (0..<5).map { ("f\($0).txt", "art_f\($0)", Data("file \($0)".utf8)) }
        let client = PageArtifactClient(artifacts: Dictionary(uniqueKeysWithValues: files.map { ($0.1, $0.2) }))
        client.update { $0.holdStats = true }
        let page = try loader(try PageStandIn.manifest(files: files), client: client)
        let requests = files.map { RecordingPageRequest(url(page, "/\($0.0)")) }
        requests.forEach(page.start)
        #expect(page.queuedCount == 1)
        requests[4].stop(in: page)
        #expect(page.queuedCount == 0)
        client.update { $0.holdStats = false }
        #expect(await pageEventually { requests[0..<4].allSatisfy { $0.answerCount == 1 } })
        try await Task.sleep(for: .milliseconds(50))
        #expect(requests[4].answerCount == 0)
        #expect(client.calls(.artifactStat) == 4)
    }

    /// Closing the page cancels every read, fails every request still
    /// waiting, and serves nothing afterwards.
    @Test func closingThePageCancelsEverything() async throws {
        let client = PageArtifactClient()
        client.update { $0.holdStats = true }
        let page = try loader(client: client, limits: PageReadLimits(idle: .seconds(20), whole: .seconds(30)))
        let first = RecordingPageRequest(url(page, "/app.js"))
        let second = RecordingPageRequest(url(page, "/index.html"))
        page.start(first)
        page.start(second)
        #expect(await pageEventually { client.calls(.artifactStat) == 2 })

        page.close()
        #expect(first.failures.count == 1 && first.responses.isEmpty)
        #expect(second.failures.count == 1 && second.responses.isEmpty)
        #expect(await pageEventually(timeout: .seconds(2)) { client.cancellations == 2 })

        let late = RecordingPageRequest(url(page, "/app.js"))
        page.start(late)
        #expect(late.failures.count == 1 && late.responses.isEmpty)
        client.update { $0.holdStats = false }
        try await Task.sleep(for: .milliseconds(50))
        #expect(first.answerCount == 1 && second.answerCount == 1)
    }

    // MARK: Cache

    @Test func aFileReadOnceIsServedFromThePagesOwnCache() async throws {
        let client = PageArtifactClient()
        let page = try loader(client: client)
        #expect(await fetch(page, "/app.js").responses.first?.statusCode == 200)
        #expect(await fetch(page, "/app.js").responses.first?.body == PageStandIn.appJS)
        #expect(client.calls(.artifactStat) == 1)
        #expect(page.budget.readsUsed == 1)
    }

    /// The cache is keyed by artifact and checksum, so another path listing
    /// the same sealed file is served from it.
    @Test func theCacheIsKeyedByArtifactAndChecksum() async throws {
        let manifest = try PageStandIn.manifest(files: [
            ("index.html", "art_entry01", PageStandIn.entryHTML),
            ("copy/index.html", "art_entry01", PageStandIn.entryHTML),
        ])
        let client = PageArtifactClient()
        let page = try loader(manifest, client: client)
        #expect(await fetch(page, "/index.html").responses.first?.statusCode == 200)
        #expect(await fetch(page, "/copy/index.html").responses.first?.body == PageStandIn.entryHTML)
        #expect(client.calls(.artifactStat) == 1)
    }

    @Test func theCacheIsNeverSharedAcrossPages() async throws {
        let client = PageArtifactClient()
        let first = try loader(client: client)
        #expect(await fetch(first, "/app.js").responses.first?.statusCode == 200)
        let second = try loader(client: client)
        #expect(await fetch(second, "/app.js").responses.first?.statusCode == 200)
        #expect(client.calls(.artifactStat) == 2)
    }
}
