import CryptoKit
import Foundation

// Reads of files and artifacts on the computer running a conversation (the
// paired computer whose agent the conversation belongs to), which links in
// agents' messages open. Files are read as the phone's user, not as an agent:
// the computer admits only the paired phone's own connection and refuses
// simulators. Artifacts, things agents saved such as reports, are read by id
// from any project.

/// What the computer's file status check (`operator.file_status`) reports
/// for one path.
enum ComputerFileStatus: Equatable, Sendable {
    case exists(size: Int, modifiedAtMs: Int64)
    case missing
    /// A directory, a device or another file that isn't a regular file.
    case notARegularFile
    /// The computer refused to report on the path, with a code:
    /// `path_denied` for a path it protects, such as keys and credentials,
    /// or `path_not_absolute` for a relative one.
    case refused(code: String)
    /// A status this version of the app doesn't recognise, kept as the
    /// computer sent it so it isn't mistaken for a known one.
    case unrecognised(String)
}

/// One reply from the computer's file read (`operator.file_read`), which
/// sends a file in pages of at most 32 KiB.
enum ComputerFilePage: Equatable, Sendable {
    /// Bytes from `offset`, where the next page starts, and whether this page
    /// reached the end. `sha256` and `size` describe the whole file, so every
    /// page of an unchanged file carries the same digest.
    case bytes(Data, offset: Int, nextOffset: Int, eof: Bool, size: Int, sha256: String)
    /// The file still has the digest the read named, so no bytes were sent.
    case unchanged(size: Int, sha256: String)
}

/// What the computer says about an artifact (`artifact.get`) before any of
/// its bytes are read: its title, kind, type and size.
struct ArtifactSummary: Equatable, Sendable {
    let id: String
    let title: String
    /// `file` for an artifact with bytes, `link` for one that only names a
    /// URL. Kept as the computer sent it rather than as an enum, so a kind a
    /// newer computer adds reads as one this app doesn't open instead of
    /// failing to decode.
    let kind: String
    let mime: String
    /// The size of a file artifact; a link has none.
    let byteCount: Int?
    /// Where a link artifact points.
    let url: URL?
    /// The question this artifact was opened from as that question's
    /// attachment, or nil when it wasn't. Not part of `artifact.get`'s reply:
    /// the phone sets it from where the reader opened it, and only an
    /// attachment opened from a question takes notes.
    var ask: String? = nil
    /// Nobody can change its bytes any more.
    var isSealed = false

    /// Whether the reader opens it on its page (`page.bundle {artifact}`). One that is still being written, or that is no HTML file, has none.
    var opensAsPage: Bool { isSealed && kind == "file" && PageViewModel.isHTML(mime: mime, title: title) }
}

/// One `artifact.read` page.
struct ArtifactPage: Equatable, Sendable {
    let content: Data
    let offset: Int
    let nextOffset: Int
    /// The whole artifact's size.
    let byteCount: Int
}

extension ManagementClient {
    /// The statuses of up to `fileStatusLimit` absolute paths, in the order
    /// asked. A refused path is reported in its place and doesn't stop the
    /// others. A path the phone may not ask about (`ComputerPath.mayBeRead`)
    /// reads as refused without being sent.
    func fileStatuses(paths: [String]) async throws -> [ComputerFileStatus] {
        let asked = paths.filter { ComputerPath($0).mayBeRead }
        guard asked.count == paths.count else {
            var statuses = (asked.isEmpty ? [] : try await fileStatuses(paths: asked)).makeIterator()
            return paths.map { path in
                (ComputerPath(path).mayBeRead ? statuses.next() : nil) ?? .refused(code: "path_denied")
            }
        }
        let data = try await call(method: FedOperation.operatorFileStatus.rawValue, params: ["paths": paths])
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["entries"] as? [[String: Any]], entries.count == paths.count
        else {
            throw ManagementCallError(message: "operator.file_status: the reply didn't list one entry per path")
        }
        return entries.map { entry in
            if let error = entry["error"] as? [String: Any] {
                return .refused(code: error["code"] as? String ?? "")
            }
            switch entry["status"] as? String {
            case "exists":
                return .exists(
                    size: (entry["size"] as? NSNumber)?.intValue ?? 0,
                    modifiedAtMs: (entry["mtimeMs"] as? NSNumber)?.int64Value ?? 0)
            case "missing": return .missing
            case "not_a_regular_file": return .notARegularFile
            case let other: return .unrecognised(other ?? "")
            }
        }
    }

    /// One page of a file, from `offset`. With `ifUnchangedSha256` the
    /// computer answers `unchanged`, without bytes, while the whole file
    /// still has that digest. A path the phone may not ask about
    /// (`ComputerPath.mayBeRead`) is refused without being sent.
    func fileReadPage(path: String, offset: Int, ifUnchangedSha256: String? = nil) async throws -> ComputerFilePage {
        guard ComputerPath(path).mayBeRead else {
            throw ManagementCallError(message: "operator.file_read: the phone doesn't ask for this path", code: "path_denied")
        }
        var params: [String: any Sendable] = ["path": path]
        if offset > 0 { params["offset"] = offset }
        if let ifUnchangedSha256 { params["ifUnchangedSha256"] = ifUnchangedSha256 }
        let data = try await call(method: FedOperation.operatorFileRead.rawValue, params: params)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let size = (object["size"] as? NSNumber)?.intValue,
              let sha256 = object["sha256"] as? String
        else {
            throw ManagementCallError(message: "operator.file_read: the reply had no size or digest")
        }
        if object["unchanged"] as? Bool == true {
            return .unchanged(size: size, sha256: sha256)
        }
        guard let encoded = object["bytesB64"] as? String, let bytes = Data(base64Encoded: encoded),
              let pageOffset = (object["offset"] as? NSNumber)?.intValue,
              let nextOffset = (object["nextOffset"] as? NSNumber)?.intValue,
              let eof = object["eof"] as? Bool
        else {
            throw ManagementCallError(message: "operator.file_read: the reply's page couldn't be read")
        }
        return .bytes(bytes, offset: pageOffset, nextOffset: nextOffset, eof: eof, size: size, sha256: sha256)
    }

    /// The raw bytes of part of a file that still has the digest `sha256`. A
    /// file that has another one by now is refused with `file_changed`.
    func fileReadRange(path: String, _ range: ArtifactByteRange, sha256: String) async throws -> Data {
        try await call(method: FedOperation.operatorFileReadRange.rawValue,
                       params: ["path": path, "offset": range.offset, "length": range.length, "sha256": sha256])
    }

    func artifactSummary(id: String) async throws -> ArtifactSummary {
        let data = try await call(method: FedOperation.artifactGet.rawValue, params: ["artifact_id": id])
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = object["kind"] as? String
        else {
            throw ManagementCallError(message: "artifact.get: the reply named no kind")
        }
        return ArtifactSummary(
            id: object["artifactId"] as? String ?? id,
            title: object["title"] as? String ?? id,
            kind: kind,
            mime: object["mime"] as? String ?? "",
            byteCount: (object["byteCount"] as? NSNumber)?.intValue,
            url: (object["url"] as? String).flatMap(URL.init(string:)),
            isSealed: object["sealed"] as? Bool == true)
    }

    func artifactReadPage(id: String, offset: Int) async throws -> ArtifactPage {
        let data = try await call(
            method: FedOperation.artifactRead.rawValue, params: ["artifact_id": id, "offset": offset])
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let encoded = object["contentB64"] as? String, let content = Data(base64Encoded: encoded),
              let pageOffset = (object["offset"] as? NSNumber)?.intValue,
              let nextOffset = (object["nextOffset"] as? NSNumber)?.intValue,
              let byteCount = (object["byteCount"] as? NSNumber)?.intValue
        else {
            throw ManagementCallError(message: "artifact.read: the reply's page couldn't be read")
        }
        return ArtifactPage(content: content, offset: pageOffset, nextOffset: nextOffset, byteCount: byteCount)
    }
}

/// Reads whole files and artifacts, page by page.
enum DocumentRead {
    /// How many paths one `operator.file_status` call may name.
    static let fileStatusLimit = 32
    /// The largest document the phone downloads to show. The computer serves
    /// files up to 64 MiB, but a phone reader has no use for more than this.
    static let largestShown = 8 * 1024 * 1024

    /// A file as last read: its bytes and the digest they had, so the next
    /// open can ask whether it changed instead of downloading it again.
    struct HeldFile: Equatable, Sendable {
        let data: Data
        let sha256: String
    }

    /// Why a whole read stopped without the document.
    enum Stop: Error, Equatable {
        /// Larger than `largestShown`.
        case tooLarge(size: Int)
        /// The file changed while its pages were being read, twice running.
        case keptChanging
        /// A page didn't move the read forward.
        case stalled
    }

    /// The whole file at `path`. With `held`, the first page asks whether the
    /// file still has the held digest and, when it does, returns `held`
    /// without downloading. What follows the first page comes in large pieces
    /// where the computer serves them, and page by page otherwise. All of it
    /// must have the first page's digest; a file that changes mid-read is read
    /// again from the start, once.
    static func file(
        at path: String, held: HeldFile?, client: any ManagementClient
    ) async throws -> HeldFile {
        for attempt in 0..<2 {
            let first = try await client.fileReadPage(
                path: path, offset: 0, ifUnchangedSha256: attempt == 0 ? held?.sha256 : nil)
            var data: Data
            var next: Int
            var done: Bool
            let sha256: String
            let wholeSize: Int
            switch first {
            case let .unchanged(_, digest):
                guard let held, held.sha256 == digest else {
                    throw ManagementCallError(message: "operator.file_read: unchanged against a digest the phone doesn't hold")
                }
                return held
            case let .bytes(bytes, _, nextOffset, eof, size, digest):
                guard size <= largestShown else { throw Stop.tooLarge(size: size) }
                data = bytes
                next = nextOffset
                done = eof
                sha256 = digest
                wholeSize = size
            }
            var changed = false
            if !done, next < wholeSize, await client.isOperationAvailable(FedOperation.operatorFileReadRange.rawValue) {
                do {
                    data += try await ArtifactRangeReader.bytes(in: next..<wholeSize) { range in
                        try await client.fileReadRange(path: path, range, sha256: sha256)
                    }
                    changed = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() != sha256
                } catch where error.managementCode == "file_changed" {
                    changed = true
                }
                done = true
            }
            while !done {
                let page = try await client.fileReadPage(path: path, offset: next)
                guard case let .bytes(bytes, offset, nextOffset, eof, _, digest) = page else {
                    throw ManagementCallError(message: "operator.file_read: a later page answered unchanged")
                }
                guard digest == sha256 else {
                    changed = true
                    break
                }
                guard offset == next, nextOffset > offset || eof else { throw Stop.stalled }
                data.append(bytes)
                next = nextOffset
                done = eof
            }
            if !changed { return HeldFile(data: data, sha256: sha256) }
        }
        throw Stop.keptChanging
    }

    /// Inline media can use the full attachment allowance on a ranged read.
    static func artifact(id: String, client: any ManagementClient) async throws -> Data {
        try await readArtifact(id: id, client: client, rangeLimit: AskListViewModel.maximumAttachmentBytes).data
    }

    /// The whole artifact's bytes, with the checksum the read checked them
    /// against when it checked one. The ranged read compares the bytes'
    /// SHA-256 with the one `artifact.stat` reported and fails on a mismatch,
    /// so its checksum is confirmed. The older paged read checks none, and
    /// gives nil.
    static func verifiedArtifact(id: String, client: any ManagementClient) async throws -> (data: Data, sha256: String?) {
        do {
            return try await readArtifact(id: id, client: client, rangeLimit: largestShown)
        } catch ArtifactReadError.tooLarge(let size) {
            throw Stop.tooLarge(size: size)
        }
    }

    private static func readArtifact(id: String, client: any ManagementClient,
                                     rangeLimit: Int) async throws -> (data: Data, sha256: String?) {
        if await client.isOperationAvailable(FedOperation.artifactReadRange.rawValue) {
            // A listing may omit the size. Check the computer's actual size
            // before scheduling any byte reads, just as on the paged path.
            let file = try await ArtifactRangeReader.read(.artifact(id), client: client, maximumBytes: rangeLimit)
            return (file.data, file.stat.sha256)
        }
        // Keep the paged reader for this computer when its prefrontal predates range
        // reads, even if another paired computer already offers them.
        var page = try await client.artifactReadPage(id: id, offset: 0)
        guard page.byteCount <= largestShown else { throw Stop.tooLarge(size: page.byteCount) }
        var data = page.content
        while page.nextOffset < page.byteCount {
            let offset = page.nextOffset
            page = try await client.artifactReadPage(id: id, offset: offset)
            guard page.offset == offset, page.nextOffset > offset else { throw Stop.stalled }
            data.append(page.content)
        }
        return (data, nil)
    }
}
