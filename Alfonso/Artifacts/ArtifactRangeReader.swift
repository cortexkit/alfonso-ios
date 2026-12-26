import CryptoKit
import Foundation
import SubcFed

/// Inline evidence stays addressed through its ask so prefrontal can apply the ask's
/// access check. Artifact IDs are already stable addresses on the computer.
enum ArtifactAddress: Equatable, Sendable {
    case artifact(String)
    case ask(requestID: String, index: Int)

    var params: [String: any Sendable] {
        switch self {
        case let .artifact(id): return ["artifactId": id]
        case let .ask(requestID, index): return ["requestID": requestID, "index": index]
        }
    }
}

struct ArtifactStat: Decodable, Equatable, Sendable {
    let size: Int
    let sealed: Bool
    let sha256: String?
    let mime: String
    let title: String

    func requireSealed() throws {
        guard size >= 0 else { throw ArtifactReadError.invalidStat }
        guard sealed else { throw ArtifactReadError.stillBeingWritten }
        guard let sha256, sha256.utf8.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw ArtifactReadError.invalidStat }
    }
}

extension ArtifactStat {
    private enum CodingKeys: String, CodingKey {
        case size, sealed, sha256, mime, title
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        size = try values.decode(Int.self, forKey: .size)
        sealed = try values.decode(Bool.self, forKey: .sealed)
        sha256 = try values.decodeIfPresent(String.self, forKey: .sha256)
        mime = try values.decode(String.self, forKey: .mime)
        // Untitled files carry null; also accept a missing title for compatibility.
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
    }
}

enum ArtifactReadError: Error, Equatable, LocalizedError, Sendable {
    case tooLarge(size: Int)
    case stillBeingWritten
    case invalidStat
    case shortRange(offset: Int, expected: Int, actual: Int)
    case sizeMismatch(expected: Int, actual: Int)
    case digestMismatch
    case refused(code: String, maxLength: Int?)
    case invalidRange

    var isPermanent: Bool {
        switch self {
        case .tooLarge: return true
        case let .refused(code, _):
            return Self.permanentCodes.contains(code)
        default: return false
        }
    }

    static let permanentCodes: Set<String> = [
        "range_too_large", "artifact_range_invalid", "artifact_not_byte_backed",
        "artifact_id_invalid", "artifact_unknown", "artifact_foreign_project",
        "artifact_unauthorized", "artifact_identity_required", "artifact_identity_ambiguous",
        "artifact_scope_unresolved", "invalid_request", "unauthorized", "forbidden", "unknown_member",
    ]

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "This attachment is too large to open on the phone."
        case .stillBeingWritten: return "This file is still being written. Try again once it has finished."
        case .digestMismatch: return "The file changed on the way to the phone. Try again."
        case let .refused(code, _): return Self.refusalSentence(code)
        default: return "The file didn't finish loading. Try again."
        }
    }

    /// A refusal in the reader's words, never the computer's code.
    static func refusalSentence(_ code: String, computerName: String? = nil) -> String {
        switch code {
        case "artifact_unknown": "\(computerName ?? "The computer") doesn't have it anymore."
        case "artifact_foreign_project", "artifact_unauthorized", "unauthorized", "forbidden":
            "\(computerName ?? "The computer") doesn't share it with the phone."
        case "artifact_not_byte_backed": "It's a link, with no file to show."
        default: "\(computerName ?? "The computer") refused to send this file."
        }
    }
}

extension ManagementClient {
    func artifactStat(_ address: ArtifactAddress) async throws -> ArtifactStat {
        do {
            let data = try await call(method: FedOperation.artifactStat.rawValue, params: address.params)
            return try JSONDecoder().decode(ArtifactStat.self, from: data)
        } catch { throw ArtifactRangeReader.classify(error) }
    }

    /// The transport has already thrown error frames; successful bodies are
    /// opaque bytes and may legitimately be empty at EOF.
    func artifactReadRange(_ address: ArtifactAddress, offset: Int, length: Int) async throws -> Data {
        var params = address.params
        params["offset"] = offset
        params["length"] = length
        do {
            return try await call(method: FedOperation.artifactReadRange.rawValue, params: params)
        } catch { throw ArtifactRangeReader.classify(error) }
    }
}

struct ArtifactByteRange: Equatable, Sendable {
    let offset: Int
    let length: Int
}

enum ArtifactRangeReader {
    static let maximumRangeLength = 1_048_576
    static let concurrentReads = 6

    struct File: Equatable, Sendable {
        let stat: ArtifactStat
        let data: Data
    }

    static func classify(_ error: Error) -> Error {
        if error.storeBusyRetryDelay != nil { return error }
        guard let code = error.managementCode else { return error }
        var maxLength: Int?
        if case let .object(detail) = error.managementDetail,
           case let .integer(value) = detail["maxLength"] {
            maxLength = Int(exactly: value)
        }
        return ArtifactReadError.refused(code: code, maxLength: maxLength)
    }

    static func read(_ address: ArtifactAddress, client: any ManagementClient,
                     maximumBytes: Int = AskListViewModel.maximumAttachmentBytes) async throws -> File {
        let stat = try await client.artifactStat(address)
        guard stat.size <= min(maximumBytes, AskListViewModel.maximumAttachmentBytes) else {
            throw ArtifactReadError.tooLarge(size: stat.size)
        }
        try stat.requireSealed()
        let data = try await bytes(in: 0..<stat.size) { range in
            try await client.artifactReadRange(address, offset: range.offset, length: range.length)
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == stat.sha256 else { throw ArtifactReadError.digestMismatch }
        try Task.checkCancellation()
        return File(stat: stat, data: data)
    }

    /// The bytes of `span`, read in the largest pieces the computer serves and
    /// several at a time.
    static func bytes(in span: Range<Int>, read: @escaping @Sendable (ArtifactByteRange) async throws -> Data) async throws -> Data {
        let ranges = stride(from: span.lowerBound, to: span.upperBound, by: maximumRangeLength).map {
            ArtifactByteRange(offset: $0, length: min(maximumRangeLength, span.upperBound - $0))
        }
        let pages = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var next = 0
            func enqueue(_ index: Int) {
                let range = ranges[index]
                group.addTask {
                    try Task.checkCancellation()
                    let data = try await read(range)
                    guard index == ranges.count - 1 || data.count == range.length else {
                        throw ArtifactReadError.shortRange(
                            offset: range.offset, expected: range.length, actual: data.count)
                    }
                    return (index, data)
                }
            }
            while next < min(concurrentReads, ranges.count) {
                enqueue(next)
                next += 1
            }
            var pages: [Int: Data] = [:]
            while let (index, data) = try await group.next() {
                pages[index] = data
                if next < ranges.count {
                    enqueue(next)
                    next += 1
                }
            }
            return pages
        }
        var data = Data(capacity: span.count)
        for index in ranges.indices {
            guard let page = pages[index] else {
                throw ArtifactReadError.sizeMismatch(expected: span.count, actual: data.count)
            }
            data.append(page)
        }
        guard data.count == span.count else {
            throw ArtifactReadError.sizeMismatch(expected: span.count, actual: data.count)
        }
        return data
    }
}
