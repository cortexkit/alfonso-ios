import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Prefrontal's `page.bundle` samples, captured through prefrontal's real serving path
/// and published as prefrontal's `page-bundle-vectors-v1` tag, copied here
/// byte for byte. Each `bundle-*` and `refused-*` file holds the phone's
/// `request`, the `route` it arrived on, the provider frames prefrontal exchanged
/// with the agent's file reader, and prefrontal's `reply`: a `result` bundle, or a
/// top-level `{code, message, detail?}` refusal. Each `manifest-*` file holds
/// a sealed manifest artifact, and the two `bundle-remote-network-*` files
/// carry theirs as `manifest`. The folder's README.md defines them all.
enum PageBundleSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/page-bundle-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data("\(name).json")) as? [String: Any])
    }

    /// The sample files whose names start with `prefix`, without `.json`.
    static func names(prefix: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .map { String($0.dropLast(".json".count)) }
            .sorted()
    }

    // MARK: Markers

    /// The samples write values that differ between runs as markers such as
    /// `<bundle>` or `<artifact:ENTRY:PATH>`. These are the values the tests
    /// put in their place: a fixed time, a fixed agent and session, and for
    /// every other marker an artifact id derived from the marker, so one
    /// marker is the same id in a reply and in its manifest. The phone's
    /// decoders are never asked to accept a marker itself.
    static let servedAt = 1_792_915_235_000
    static let headAgent = "agent_head01"
    static let headSession = "ses_head01"

    static func realID(_ marker: String) -> String {
        "art_" + SHA256.hash(data: Data(marker.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func realized(_ value: Any) -> Any {
        switch value {
        case let text as String where text.hasPrefix("<") && text.hasSuffix(">"):
            switch text {
            case "<served-at>": return servedAt
            case "<head-agent-id>": return headAgent
            case "<head-session>": return headSession
            default: return realID(text)
            }
        case let object as [String: Any]:
            return object.mapValues(realized)
        case let array as [Any]:
            return array.map(realized)
        default:
            return value
        }
    }

    /// The sample's reply, markers replaced, exactly as the live client
    /// hands it to callers: the transport's body passed through
    /// `FedManagementClient.decodeReply`.
    static func replyData(_ name: String) throws -> Data {
        let reply = try #require(try sample(name)["reply"])
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: realized(reply)), method: FedOperation.pageBundle.rawValue)
    }

    static func reply(_ name: String) throws -> PageBundleReply {
        try PageBundleReply.decode(replyData(name))
    }

    /// The sealed manifest's bytes, markers replaced: the `manifest` of a
    /// `manifest-*` sample or of a `bundle-remote-network-*` sample.
    static func manifestData(_ name: String) throws -> Data {
        let manifest = try #require(try sample(name)["manifest"])
        return try JSONSerialization.data(withJSONObject: realized(manifest))
    }

    static func manifest(_ name: String) throws -> PageManifest {
        try PageManifest.decode(manifestData(name))
    }

    /// The `[{path, reason}]` a sample lists, as sent.
    static func omissions(_ value: Any?) throws -> [PageOmission] {
        let list = try #require(value as? [[String: String]])
        return try list.map { PageOmission(path: try #require($0["path"]), reason: .init(try #require($0["reason"]))) }
    }

    /// Each refusal sample and the refusal the phone must read it as.
    static let refusals: [(String, PageBundleRefusal)] = [
        ("refused-busy", .busy),
        ("refused-collect-mismatch", .collectMismatch),
        ("refused-entry-not-html", .entryNotHTML),
        ("refused-entry-too-large", .entryTooLarge),
        ("refused-entry-unreadable-denied", .entryUnreadable),
        ("refused-entry-unreadable-missing", .entryUnreadable),
        ("refused-invalid-request", .invalidRequest),
        ("refused-no-page-provider", .noPageProvider),
        ("refused-non-operator", .operatorCarrierRequired),
        ("refused-not-core", .pageCallerRefused),
        // A file read refused part way is reported by prefrontal as a mismatch
        // between what the reader listed and what it then served.
        ("refused-read-bad-range", .collectMismatch),
        ("refused-read-invalid-request", .collectMismatch),
        ("refused-read-not-in-snapshot", .collectMismatch),
        ("refused-read-snapshot-expired", .collectMismatch),
        ("refused-session-not-bound", .sessionNotBound),
        ("refused-session-route-ambiguous", .sessionRouteAmbiguous),
        ("refused-session-unknown", .sessionUnknown),
        ("refused-snapshot-unavailable", .snapshotUnavailable),
    ]
}

struct PageBundleVectorTests {
    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The pin

    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let sums = try PageBundleSamples.data("SHA256SUMS")
        #expect(Self.sha256(sums) == "8838b0dac3e53699787b5da652b34b373295a83b149c1d6db986ed8a7a462ae5",
                "page-bundle-v1's SHA256SUMS changed")
        #expect(Self.sha256(try PageBundleSamples.data("README.md"))
                == "4379bb6e13ca8199d6ee27dbf4be3e2d7e6ef35e3b2f3b9cce3b4431ca870277")
        var listed: Set<String> = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            listed.insert(String(parts[1]))
            #expect(Self.sha256(try PageBundleSamples.data(String(parts[1]))) == String(parts[0]),
                    "\(parts[1]) differs from SHA256SUMS")
        }
        #expect(listed.count == 25, "SHA256SUMS no longer lists the 25 samples")
        let held = Set(try FileManager.default.contentsOfDirectory(atPath: PageBundleSamples.folder.path))
        #expect(held == listed.union(["SHA256SUMS", "README.md"]), "the folder holds a file the tag doesn't")
    }

    // MARK: The request

    /// Prefrontal admits exactly `{harness, session, path}`. The phone's body for
    /// each sample's page is that recorded body, with none of this device's
    /// identity fields added on the way out.
    @Test func theRequestIsExactlyTheRecordedBody() async throws {
        let names = try PageBundleSamples.names(prefix: "bundle-") + PageBundleSamples.names(prefix: "refused-")
        #expect(names.count == 23)
        for name in names {
            let request = try #require(try PageBundleSamples.sample(name)["request"] as? [String: Any])
            #expect(request["method"] as? String == FedOperation.pageBundle.rawValue)
            let recorded = try #require(request["params"] as? [String: String])
            #expect(Set(recorded.keys) == ["harness", "session", "path"], "\(name): core's request has other fields")
            let harness = try #require(recorded["harness"])
            let session = try #require(recorded["session"])
            let path = try #require(recorded["path"])

            let sent = try FedManagementClient.wireParams(
                PageBundleReply.requestParams(harness: harness, session: session, path: path),
                harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient",
                method: FedOperation.pageBundle.rawValue).jsonData()
            #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == recorded as NSDictionary,
                    "\(name): the sent body differs from the recorded one")

            let client = PageArtifactClient()
            _ = try? await client.pageBundle(harness: harness, session: session, path: path)
            let call = try #require(client.calls.first)
            #expect(call.method == FedOperation.pageBundle.rawValue)
            #expect(call.params as NSDictionary == recorded as NSDictionary, "\(name): the typed call's body differs")
        }
    }

    // MARK: The reply

    /// What one bundle sample's reply must decode to.
    struct BundleCase: Sendable, CustomTestStringConvertible {
        let name: String
        /// The marker the sample writes for the bundle id.
        let bundle: String
        let entry: String
        let files: Int
        let bytes: Int
        let reused: Bool
        let omittedCount: Int
        var testDescription: String { name }
    }

    @Test(arguments: [
        BundleCase(name: "bundle-with-omitted", bundle: "<bundle>", entry: "index.html",
                   files: 7, bytes: 652, reused: false, omittedCount: 8),
        BundleCase(name: "bundle-reused", bundle: "<bundle>", entry: "index.html",
                   files: 7, bytes: 652, reused: true, omittedCount: 8),
        BundleCase(name: "bundle-over-limits", bundle: "<bundle:over-limits>", entry: "limits.html",
                   files: 2, bytes: 106, reused: false, omittedCount: 3),
        BundleCase(name: "bundle-remote-network-yes", bundle: "<bundle:bundle-remote-network-yes>",
                   entry: "index.html", files: 7, bytes: 652, reused: false, omittedCount: 8),
        BundleCase(name: "bundle-remote-network-no", bundle: "<bundle:bundle-remote-network-no>",
                   entry: "index.html", files: 7, bytes: 652, reused: false, omittedCount: 8),
    ])
    func everyBundleReplyDecodes(expected: BundleCase) throws {
        let name = expected.name
        let reply = try PageBundleSamples.reply(name)
        #expect(reply.bundle == PageBundleSamples.realID(expected.bundle))
        #expect(reply.entry == expected.entry)
        #expect(reply.files == expected.files)
        #expect(reply.bytes == expected.bytes)
        #expect(reply.reused == expected.reused)
        #expect(reply.omitted.count == expected.omittedCount)
        let raw = try #require(try PageBundleSamples.sample(name)["reply"] as? [String: Any])
        let result = try #require(raw["result"] as? [String: Any])
        #expect(reply.omitted == (try PageBundleSamples.omissions(result["omitted"])))
        #expect(reply.omitted.map(\.reason.code) == (result["omitted"] as? [[String: String]])?.map { $0["reason"] ?? "" })
    }

    /// The folder's bundle samples are exactly the ones the test above
    /// replays.
    @Test func everyBundleSampleIsReplayed() throws {
        #expect(try PageBundleSamples.names(prefix: "bundle-") == [
            "bundle-over-limits", "bundle-remote-network-no", "bundle-remote-network-yes", "bundle-reused",
            "bundle-with-omitted",
        ])
    }

    // MARK: The manifest

    @Test func theManifestWithOmittedFilesDecodes() throws {
        let sample = try PageBundleSamples.sample("manifest-with-omitted")
        #expect(sample["mime"] as? String == "application/vnd.alfonso.page-bundle+json")
        #expect(sample["artifact"] as? String == "<bundle>")
        let manifest = try PageBundleSamples.manifest("manifest-with-omitted")
        #expect(manifest.entry == "index.html")
        #expect(Set(manifest.paths) == [
            "index.html", "app.js", "css/site.css", "img/bg.png", "img/icon.png", "img/logo mark.png",
            "img/logo@2x.png",
        ])
        let page = try #require(manifest.file(atKey: "index.html"))
        #expect(page.artifact == PageBundleSamples.realID("<artifact:site/index.html:index.html>"))
        #expect(page.size == 533)
        #expect(page.sha256 == "10038b36f79397a819c3cc57a1caa99f89304cd9d4f8b1ab79c39919ca8e5d8e")
        #expect(page.mime == "text/html")
        let mark = try #require(manifest.file(atKey: "img/logo mark.png"))
        #expect(mark.artifact == PageBundleSamples.realID("<artifact:site/index.html:img/logo mark.png>"))
        #expect(mark.size == 9 && mark.mime == "image/png")
        #expect(manifest.network == "unknown")
        #expect(manifest.agent == PageBundleSamples.headAgent)
        #expect(manifest.session == PageSession(harness: "opencode", session: PageBundleSamples.headSession))
        #expect(manifest.createdAtMs == PageBundleSamples.servedAt)
        #expect(manifest.omitted.map(\.path) == [
            "https://cdn.example.com/x.css", "data:image/png;base64,AAAA", "//cdn.example.com/p.png",
            "http://example.com/h.png", "img/missing.png", "cache.db", "../../outside.png", "css/theme.css",
        ])
        #expect(manifest.omitted.map(\.reason.code) == [
            "remote", "not_relative", "remote", "remote", "missing", "denied", "denied", "depth_limit",
        ])
        try expectFilesMatchTheCollect(manifest, of: "bundle-with-omitted")
        try expectReply(PageBundleSamples.reply("bundle-with-omitted"), agreesWith: manifest)
    }

    @Test func theManifestOverTheLimitsDecodes() throws {
        let sample = try PageBundleSamples.sample("manifest-over-limits")
        #expect(sample["mime"] as? String == "application/vnd.alfonso.page-bundle+json")
        let manifest = try PageBundleSamples.manifest("manifest-over-limits")
        #expect(manifest.entry == "limits.html")
        #expect(Set(manifest.paths) == ["limits.html", "img/bg.png"])
        let page = try #require(manifest.file(atKey: "limits.html"))
        #expect(page.artifact == PageBundleSamples.realID("<artifact:site/limits.html:limits.html>"))
        #expect(page.size == 99)
        #expect(page.sha256 == "386cdc764cf3ddfeb937b101e8e135507872480214384095e23257a8c1366c36")
        #expect(manifest.network == "unknown")
        #expect(manifest.omitted == [
            PageOmission(path: "css/theme.css", reason: .depthLimit),
            PageOmission(path: "app.js", reason: .overFileLimit),
            PageOmission(path: "img/icon.png", reason: .overCountLimit),
        ])
        try expectFilesMatchTheCollect(manifest, of: "bundle-over-limits")
        try expectReply(PageBundleSamples.reply("bundle-over-limits"), agreesWith: manifest)
    }

    /// Every file key in the real manifests passes the page path rule, and a
    /// request URL built from it finds that file.
    @Test(arguments: ["manifest-with-omitted", "manifest-over-limits", "bundle-remote-network-yes", "bundle-remote-network-no"])
    func everyRealFileIsFoundByItsRequestPath(name: String) throws {
        let manifest = try PageBundleSamples.manifest(name)
        for key in manifest.paths {
            let path = try #require(PagePath(manifestKey: key), "\(key) refused")
            let requested = try #require(PagePath(percentEncodedPath: path.percentEncodedPath))
            #expect(manifest.file(at: requested) == manifest.file(atKey: key), "\(key) not found by its URL")
        }
    }

    /// The network samples were collected for two sessions whose plans differ
    /// in network reach, so their manifests' `network` differs. With `yes`, a remote
    /// reference loads from the web and isn't named as left out; with `no`,
    /// it is named as something the page can't reach.
    @Test func aRemoteOmissionIsNamedOnlyWithoutNetwork() throws {
        let yes = try PageBundleSamples.manifest("bundle-remote-network-yes")
        let no = try PageBundleSamples.manifest("bundle-remote-network-no")
        #expect(yes.network == "yes" && yes.allowsNetwork)
        #expect(no.network == "no" && !no.allowsNetwork)
        #expect(yes.omitted == no.omitted)
        #expect(yes.omitted.filter { $0.reason == .remote }.count == 3)
        #expect(yes.session == PageSession(harness: "broca", session: "ses-worker-network-yes"))
        #expect(no.session == PageSession(harness: "broca", session: "ses-worker-network-no"))

        #expect(yes.omissionsToShow.map(\.path) == [
            "data:image/png;base64,AAAA", "img/missing.png", "cache.db", "../../outside.png", "css/theme.css",
        ])
        #expect(no.omissionsToShow == no.omitted)
        #expect(no.omissionsToShow.filter { $0.reason == .remote }.map(\.reason.phrase)
                == Array(repeating: "on the web, which this page can't reach", count: 3))

        for name in ["bundle-remote-network-yes", "bundle-remote-network-no"] {
            try expectFilesMatchTheCollect(PageBundleSamples.manifest(name), of: name)
            try expectReply(PageBundleSamples.reply(name), agreesWith: PageBundleSamples.manifest(name))
        }
    }

    /// The same rule as the reader sees it: the line under the page, after
    /// the real reply and manifest went through the reader's own path.
    @MainActor
    @Test(arguments: [
        ("bundle-remote-network-yes",
         "5 files were left out: data:image/png;base64,AAAA (not a file in the page's folder), "
            + "img/missing.png (not found), cache.db (the Fonso isn't allowed to read it), and 2 more."),
        ("bundle-remote-network-no",
         "8 files were left out: https://cdn.example.com/x.css (on the web, which this page can't reach), "
            + "data:image/png;base64,AAAA (not a file in the page's folder), "
            + "//cdn.example.com/p.png (on the web, which this page can't reach), and 5 more."),
    ])
    func theLineUnderTheRealPageFollowsItsNetwork(name: String, line: String) async throws {
        let reply = try PageBundleSamples.reply(name)
        let client = PageArtifactClient(artifacts: [reply.bundle: try PageBundleSamples.manifestData(name)])
        let replyData = try PageBundleSamples.replyData(name)
        client.update { $0.pageBundleResult = .success(replyData) }
        let page = PageViewModel(
            path: "site/index.html", session: PageSession(harness: "broca", session: "ses"), client: client)
        page.showPage()
        #expect(await pageEventually { page.phase != .preparing })
        #expect(page.phase == .ready)
        #expect(page.omittedLine == line)
        page.close()
    }

    /// A reason the phone doesn't know is kept as sent and reads as "left
    /// out"; it never refuses the manifest, and it is named whatever the
    /// page's network.
    @Test(arguments: ["bundle-remote-network-yes", "bundle-remote-network-no"])
    func anUnknownOmissionReasonIsKeptAndShownAsLeftOut(name: String) throws {
        var object = try #require(
            try JSONSerialization.jsonObject(with: PageBundleSamples.manifestData(name)) as? [String: Any])
        var omitted = try #require(object["omitted"] as? [[String: Any]])
        omitted[1]["reason"] = "fetched_on_demand"
        object["omitted"] = omitted
        let manifest = try PageManifest.decode(try JSONSerialization.data(withJSONObject: object))
        let unknown = manifest.omitted[1]
        #expect(unknown == PageOmission(path: "data:image/png;base64,AAAA", reason: .other("fetched_on_demand")))
        #expect(unknown.reason.code == "fetched_on_demand")
        #expect(unknown.reason.phrase == "reason unknown")
        #expect(manifest.omissionsToShow.contains(unknown))
    }

    // MARK: Refusals

    /// Each refusal is read by its code alone, whether it arrives as a thrown
    /// error from the live client's reply decoding, as a thrown fed module
    /// error, or as a reply body with a top-level `code`.
    @Test func everyRefusalIsReadByItsCode() async throws {
        #expect(PageBundleSamples.refusals.map { $0.0 } == (try PageBundleSamples.names(prefix: "refused-")),
                "a refusal sample isn't in the table")
        for (name, expected) in PageBundleSamples.refusals {
            let reply = try #require(try PageBundleSamples.sample(name)["reply"] as? [String: Any])
            let code = try #require(reply["code"] as? String)
            let body = try JSONSerialization.data(withJSONObject: PageBundleSamples.realized(reply))

            // As the live client throws it.
            var thrown: (any Error)?
            do {
                _ = try FedManagementClient.decodeReply(body: body, method: FedOperation.pageBundle.rawValue)
            } catch {
                thrown = error
            }
            let decodeError = try #require(thrown, "\(name): the refusal decoded as a reply")
            #expect(decodeError.managementCode == code)
            let live = PageArtifactClient()
            live.update { $0.pageBundleResult = .failure(decodeError) }
            await #expect(throws: expected, "\(name)") {
                _ = try await live.pageBundle(harness: "h", session: "s", path: "p.html")
            }

            // As a fed module error, whose message says nothing of the code.
            let fed = PageArtifactClient()
            fed.update {
                $0.pageBundleResult = .failure(FedFailure.moduleError(code: code, message: "unrelated words", detail: nil))
            }
            await #expect(throws: expected, "\(name)") {
                _ = try await fed.pageBundle(harness: "h", session: "s", path: "p.html")
            }

            // As a reply body.
            let returned = PageArtifactClient()
            returned.update { $0.pageBundleResult = .success(body) }
            await #expect(throws: expected, "\(name)") {
                _ = try await returned.pageBundle(harness: "h", session: "s", path: "p.html")
            }
        }
    }

    /// A refusal is never chosen by its message: a busy refusal's message
    /// under another code reads as that code.
    @Test func aRefusalsMessageIsNeverRead() throws {
        var reply = try #require(try PageBundleSamples.sample("refused-busy")["reply"] as? [String: Any])
        reply["code"] = "session_unknown"
        #expect(throws: PageBundleRefusal.sessionUnknown) {
            try PageBundleReply.decode(try JSONSerialization.data(withJSONObject: reply))
        }
    }

    @Test func anUnknownRefusalCodeIsTheGenericRefusal() async throws {
        var reply = try #require(try PageBundleSamples.sample("refused-busy")["reply"] as? [String: Any])
        reply["code"] = "brand_new_refusal"
        let body = try JSONSerialization.data(withJSONObject: reply)
        #expect(throws: PageBundleRefusal.other(code: "brand_new_refusal")) {
            try PageBundleReply.decode(body)
        }
        var thrown: (any Error)?
        do { _ = try FedManagementClient.decodeReply(body: body, method: FedOperation.pageBundle.rawValue) } catch { thrown = error }
        let client = PageArtifactClient()
        let error = try #require(thrown)
        client.update { $0.pageBundleResult = .failure(error) }
        await #expect(throws: PageBundleRefusal.other(code: "brand_new_refusal")) {
            _ = try await client.pageBundle(harness: "h", session: "s", path: "p.html")
        }
        #expect(PageBundleRefusal.other(code: "brand_new_refusal").sentence(computer: nil) == "The computer couldn't prepare this page.")
    }

    // MARK: The hand-made values

    /// The hand-made reply and manifest other tests use carry every field
    /// the real ones do, nested the same way.
    @Test func theHandMadeValuesHaveTheRealShape() throws {
        let realReply = try #require(
            try JSONSerialization.jsonObject(with: PageBundleSamples.replyData("bundle-with-omitted")) as? [String: Any])
        let madeReply = try #require(try JSONSerialization.jsonObject(with: PageStandIn.replyJSON) as? [String: Any])
        #expect(Set(realReply.keys).isSubset(of: Set(madeReply.keys)))
        for reply in [realReply, madeReply] {
            let reused = try #require(reply["reused"] as? NSNumber)
            #expect(CFGetTypeID(reused) == CFBooleanGetTypeID(), "reused isn't a boolean")
        }

        let realManifest = try #require(
            try JSONSerialization.jsonObject(with: PageBundleSamples.manifestData("manifest-with-omitted")) as? [String: Any])
        let madeManifest = try #require(
            try JSONSerialization.jsonObject(with: PageStandIn.manifestJSON()) as? [String: Any])
        #expect(Set(realManifest.keys).isSubset(of: Set(madeManifest.keys)))
        let realSession = try #require(realManifest["session"] as? [String: Any])
        let madeSession = try #require(madeManifest["session"] as? [String: Any])
        #expect(Set(realSession.keys) == Set(madeSession.keys))
        let realFile = try #require((realManifest["files"] as? [String: [String: Any]])?["index.html"])
        let madeFile = try #require((madeManifest["files"] as? [String: [String: Any]])?["index.html"])
        #expect(Set(realFile.keys).isSubset(of: Set(madeFile.keys)))
    }

    // MARK: Helpers

    /// The manifest lists exactly the files the agent's file reader reported
    /// when it collected the page, and leaves out what the reader left out.
    private func expectFilesMatchTheCollect(_ manifest: PageManifest, of name: String) throws {
        let frames = try #require(try PageBundleSamples.sample(name)["provider_frames"] as? [[String: Any]])
        let collect = try #require(frames.first { ($0["request"] as? [String: Any])?["op"] as? String == "page.collect" })
        let body = try #require((collect["reply"] as? [String: Any])?["body"] as? [String: Any])
        let data = try #require(body["data"] as? [String: Any])
        #expect(manifest.entry == data["entry"] as? String)
        let files = try #require(data["files"] as? [[String: Any]])
        #expect(Set(manifest.paths) == Set(files.compactMap { $0["path"] as? String }))
        for file in files {
            let path = try #require(file["path"] as? String)
            let listed = try #require(manifest.file(atKey: path), "\(name): \(path) isn't listed")
            #expect(listed.size == file["size"] as? Int, "\(name): \(path)")
            #expect(listed.sha256 == file["sha256"] as? String, "\(name): \(path)")
            #expect(listed.mime == file["mime"] as? String, "\(name): \(path)")
        }
        #expect(manifest.omitted == (try PageBundleSamples.omissions(data["omitted"])))
    }

    /// The reply's summary matches the manifest it names.
    private func expectReply(_ reply: PageBundleReply, agreesWith manifest: PageManifest) {
        #expect(reply.entry == manifest.entry)
        #expect(reply.files == manifest.fileCount)
        #expect(reply.bytes == manifest.paths.compactMap { manifest.file(atKey: $0)?.size }.reduce(0, +))
        #expect(reply.omitted == manifest.omitted)
    }
}
