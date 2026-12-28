import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The manifest is decoded strictly and refused whole when it breaks any of
/// the phone's own rules.
struct PageManifestTests {
    private func file(_ path: String, size: Int = 10, artifact: String = "art_x", mime: String = "text/plain") -> String {
        #""\#(path)": {"artifact": "\#(artifact)", "sha256": "\#(String(repeating: "a", count: 64))", "size": \#(size), "mime": "\#(mime)"}"#
    }

    private func manifest(entry: String = "index.html", files: [String], extra: String = "") -> Data {
        Data(#"""
        {"entry": "\#(entry)", "files": {\#(files.joined(separator: ", "))}, "omitted": [],
         "network": "no", "agent": "a", "session": {"harness": "h", "session": "s"},
         "created_at_ms": 1, "version": 1\#(extra)}
        """#.utf8)
    }

    private func refusal(_ data: Data) -> PageManifest.Refusal? {
        do {
            _ = try PageManifest.decode(data)
            return nil
        } catch {
            return error as? PageManifest.Refusal
        }
    }

    @Test func theStandInManifestDecodesWithUnknownFieldsIgnored() throws {
        let manifest = try PageStandIn.manifest()
        #expect(manifest.entry == "index.html")
        #expect(manifest.fileCount == 3)
        #expect(Set(manifest.paths) == ["index.html", "app.js", "css/style.css"])
        let entry = try #require(manifest.file(atKey: "index.html"))
        #expect(entry.artifact == "art_entry01")
        #expect(entry.mime == "text/html")
        #expect(entry.size == PageStandIn.entryHTML.count)
        #expect(entry.sha256 == PageStandIn.sha256(PageStandIn.entryHTML))
        #expect(manifest.agent == "agent_alpha")
        #expect(manifest.session == PageSession(harness: "opencode", session: "ses_1"))
        #expect(manifest.createdAtMs == 1_767_225_600_000)
        #expect(manifest.omitted == [
            PageOmission(path: "../secret.txt", reason: .notRelative),
            PageOmission(path: "x", reason: .other("brand_new")),
        ])
    }

    @Test(arguments: [
        #""entry": 5"#,
        #""files": []"#,
        #""omitted": {}"#,
        #""network": true"#,
        #""agent": 1"#,
        #""session": "s""#,
        #""session": {"harness": "h", "session": 1}"#,
        #""session": {"harness": 1, "session": "s"}"#,
        #""created_at_ms": "1""#,
        #""created_at_ms": 1.5"#,
        #""created_at_ms": true"#,
    ])
    func aTopLevelFieldOfTheWrongTypeRefusesTheManifest(replacement: String) throws {
        var object = try #require(try JSONSerialization.jsonObject(with: manifest(files: [file("index.html")])) as? [String: Any])
        let pair = try #require(try JSONSerialization.jsonObject(with: Data("{\(replacement)}".utf8)) as? [String: Any])
        object.merge(pair) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(refusal(data) != nil)
    }

    @Test(arguments: [
        #""index.html": {"artifact": 1, "sha256": "\#(String(repeating: "a", count: 64))", "size": 1, "mime": "text/html"}"#,
        #""index.html": {"artifact": "art_x", "sha256": "\#(String(repeating: "a", count: 64))", "size": "1", "mime": "text/html"}"#,
        #""index.html": {"artifact": "art_x", "sha256": "\#(String(repeating: "a", count: 64))", "size": true, "mime": "text/html"}"#,
        #""index.html": {"artifact": "art_x", "sha256": "\#(String(repeating: "a", count: 64))", "size": 1.5, "mime": "text/html"}"#,
        #""index.html": {"artifact": "art_x", "sha256": "\#(String(repeating: "a", count: 64))", "size": -1, "mime": "text/html"}"#,
        #""index.html": {"artifact": "art_x", "sha256": "\#(String(repeating: "A", count: 64))", "size": 1, "mime": "text/html"}"#,
        #""index.html": {"artifact": "art_x", "sha256": "abc", "size": 1, "mime": "text/html"}"#,
        #""index.html": {"artifact": "art_x", "sha256": "\#(String(repeating: "a", count: 64))", "size": 1, "mime": "text/html\r\nX: y"}"#,
        #""index.html": {"artifact": "", "sha256": "\#(String(repeating: "a", count: 64))", "size": 1, "mime": "text/html"}"#,
        #""index.html": {"sha256": "\#(String(repeating: "a", count: 64))", "size": 1, "mime": "text/html"}"#,
        #""index.html": "art_x""#,
    ])
    func aMalformedFileEntryRefusesTheManifest(entry: String) {
        #expect(refusal(manifest(files: [entry])) != nil)
    }

    @Test(arguments: ["entry", "files", "omitted", "network", "agent", "session", "created_at_ms"])
    func aMissingFieldRefusesTheManifest(field: String) throws {
        var object = try #require(try JSONSerialization.jsonObject(with: manifest(files: [file("index.html")])) as? [String: Any])
        object[field] = nil
        #expect(refusal(try JSONSerialization.data(withJSONObject: object)) == .missingField(field))
    }

    @Test(arguments: ["harness", "session"])
    func aSessionWithoutItsHarnessOrIdRefusesTheManifest(field: String) throws {
        var object = try #require(try JSONSerialization.jsonObject(with: manifest(files: [file("index.html")])) as? [String: Any])
        var session = try #require(object["session"] as? [String: Any])
        session[field] = nil
        object["session"] = session
        #expect(refusal(try JSONSerialization.data(withJSONObject: object)) == .missingField("session.\(field)"))
    }

    @Test func sixtyFourFilesAreAllowedAndSixtyFiveAreRefused() {
        let sixtyFour = ["index.html"] + (1..<64).map { "f\($0).js" }
        #expect(refusal(manifest(files: sixtyFour.map { file($0) })) == nil)
        let sixtyFive = sixtyFour + ["f64.js"]
        #expect(refusal(manifest(files: sixtyFive.map { file($0) })) == .tooManyFiles(65))
    }

    @Test func eightMebibytesPerFileIsTheLimit() {
        let limit = 8 * 1_048_576
        #expect(refusal(manifest(files: [file("index.html", size: limit)])) == nil)
        #expect(refusal(manifest(files: [file("index.html", size: limit + 1)])) == .fileTooLarge("index.html"))
    }

    @Test func twentyMebibytesInAllIsTheLimit() {
        let mebibyte = 1_048_576
        let atLimit = [file("index.html", size: 8 * mebibyte), file("a.bin", size: 8 * mebibyte),
                       file("b.bin", size: 4 * mebibyte)]
        #expect(refusal(manifest(files: atLimit)) == nil)
        let over = [file("index.html", size: 8 * mebibyte), file("a.bin", size: 8 * mebibyte),
                    file("b.bin", size: 4 * mebibyte + 1)]
        #expect(refusal(manifest(files: over)) == .totalTooLarge(20 * mebibyte + 1))
    }

    @Test func theEntryMustBeListed() {
        #expect(refusal(manifest(entry: "missing.html", files: [file("index.html")])) == .entryNotListed)
    }

    /// One bad path anywhere refuses the whole manifest; the rest is never
    /// kept.
    @Test(arguments: [
        ("../x.js", "../x.js"), ("/abs.js", "/abs.js"), (".env", ".env"),
        ("a/.git/config", "a/.git/config"), ("a//b.js", "a//b.js"), ("C:/x.js", "C:/x.js"),
        (#"a\\b.js"#, "a\\b.js"), (#"a\u0000b.js"#, "a\u{0}b.js"), ("a/", "a/"),
    ])
    func aBadPathRefusesTheWholeManifest(json: String, path: String) {
        #expect(refusal(manifest(files: [file("index.html"), file(json)])) == .badPath(path))
    }

    /// Keys that differ only in Unicode normalization are two different
    /// files, and each is found only under its own spelling.
    @Test func keysAreMatchedByExactBytes() throws {
        let decoded = try PageManifest.decode(manifest(
            entry: "index.html",
            files: [file("index.html"), file(#"\u00e9.css"#, artifact: "art_nfc"), file(#"e\u0301.css"#, artifact: "art_nfd")]))
        #expect(decoded.fileCount == 3)
        #expect(decoded.file(atKey: "\u{E9}.css")?.artifact == "art_nfc")
        #expect(decoded.file(atKey: "e\u{301}.css")?.artifact == "art_nfd")

        let onlyComposed = try PageManifest.decode(manifest(files: [file("index.html"), file(#"\u00e9.css"#)]))
        #expect(onlyComposed.file(atKey: "\u{E9}.css") != nil)
        #expect(onlyComposed.file(atKey: "e\u{301}.css") == nil)
        #expect(onlyComposed.file(atKey: "INDEX.html") == nil)
    }

    @Test(arguments: [("yes", true), ("unknown", true), ("no", false), ("YES", false), ("maybe", false), ("", false)])
    func onlyYesAndUnknownAllowNetwork(network: String, allowed: Bool) throws {
        #expect(try PageStandIn.manifest(network: network).allowsNetwork == allowed)
    }

    @Test func omittedReasonsAreOpenAndAnUnknownOneReadsAsLeftOut() {
        let known = ["denied", "missing", "not_relative", "over_file_limit", "over_total_limit",
                     "over_count_limit", "depth_limit", "deadline", "remote"]
        for code in known {
            let reason = PageOmission.Reason(code)
            #expect(reason != .other(code), "\(code) wasn't recognized")
            #expect(reason.code == code)
            #expect(reason.phrase != "reason unknown")
            #expect(!reason.phrase.contains("_"))
        }
        #expect(PageOmission.Reason("brand_new") == .other("brand_new"))
        #expect(PageOmission.Reason("brand_new").code == "brand_new")
        #expect(PageOmission.Reason("brand_new").phrase == "reason unknown")
    }

    /// The manifest is read through the artifact range reads, which check
    /// its bytes against the artifact's sealed checksum.
    @Test func theManifestIsReadAndCheckedThroughTheArtifactRangeReads() async throws {
        let reply = try PageBundleReply.decode(PageStandIn.replyJSON)
        let client = PageArtifactClient(artifacts: ["art_manifest01": PageStandIn.manifestJSON()])
        let manifest = try await PageManifest.load(reply, client: client)
        #expect(manifest == (try PageStandIn.manifest()))
        #expect(client.calls(.artifactStat) == 1)
        #expect(client.calls(.artifactReadRange) == 1)

        client.update { $0.statDigestOverride["art_manifest01"] = String(repeating: "0", count: 64) }
        await #expect(throws: ArtifactReadError.digestMismatch) {
            _ = try await PageManifest.load(reply, client: client)
        }
    }

    @Test func aManifestNamingAnotherEntryThanTheReplyIsRefused() async throws {
        let reply = PageBundleReply(
            bundle: "art_manifest01", entry: "other.html", files: 3, bytes: 0, omitted: [], reused: false)
        let client = PageArtifactClient(artifacts: ["art_manifest01": PageStandIn.manifestJSON()])
        await #expect(throws: PageManifest.Refusal.entryMismatch) {
            _ = try await PageManifest.load(reply, client: client)
        }
    }
}
