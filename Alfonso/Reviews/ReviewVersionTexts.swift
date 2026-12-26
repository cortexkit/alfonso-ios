import CryptoKit
import Foundation

/// Why an earlier version of a reviewed document can't be shown.
enum ReviewVersionTextError: Error, Equatable, Sendable {
    /// Prefrontal kept no readable copy of it: too large, unavailable, or a record
    /// this app can't read.
    case noCopy(ReviewSnapshotCopy)
    /// The copy isn't this version: its record names other bytes, or the bytes
    /// read don't have the size or checksum the record gives.
    case mismatch
    /// The copy isn't UTF-8 text.
    case notText
    /// The computer didn't answer.
    case unreachable
    /// The computer refused the read, with this code.
    case refused(code: String)
    /// The copy couldn't be read or checked: the read failed, stopped partway,
    /// or the computer described a copy that isn't finished.
    case interrupted

    /// The reason in the reader's words. None names a code from the computer.
    var sentence: String {
        sentence(computerName: nil)
    }

    /// Whether the page offers Try again: for `unreachable` and `interrupted`,
    /// which can come out differently next time (a copy described as
    /// unfinished may finish). The others, no usable copy, bytes that aren't
    /// this version's text and a refusal by code, describe the copy or the
    /// computer's decision, so no retry is offered.
    var canRetry: Bool {
        switch self {
        case .unreachable, .interrupted: true
        case .noCopy, .mismatch, .notText, .refused: false
        }
    }

    func sentence(computerName: String?) -> String {
        switch self {
        case let .noCopy(copy): Self.sentence(for: copy)
        case .mismatch: "The copy kept of this version doesn't match it, so it isn't shown."
        case .notText: "This version isn't text, so it can't be shown."
        case .unreachable: "\(computerName ?? "The computer") isn't answering."
        case let .refused(code):
            switch code {
            case "artifact_unknown": "\(computerName ?? "The computer") doesn't have the copy of this version anymore."
            case "artifact_foreign_project", "artifact_unauthorized", "unauthorized", "forbidden":
                "\(computerName ?? "The computer") doesn't share this version with the phone."
            default: "\(computerName ?? "The computer") refused to send this version."
            }
        case .interrupted: "This version didn't finish loading. Try again."
        }
    }

    static func sentence(for copy: ReviewSnapshotCopy) -> String {
        switch copy {
        case .stored: "This version can be shown."
        case .tooLarge: "This version was too large for a copy to be kept, so it can't be shown."
        case .unavailable(.fileUnreadable):
            "The file couldn't be read when this version was reviewed, so no copy was kept."
        case .unavailable(.remoteComputer):
            "The file is on a different computer from the one keeping this review, so no copy of this version was kept."
        case .unavailable(.versionMismatch):
            "The file had already changed when this version was reviewed, so no copy of it was kept."
        case .unavailable(.notCaptured): "This version was reviewed before copies were kept, so it can't be shown."
        case .unavailable(.other): "No copy of this version is available."
        case .none: "There's no copy of this version to show."
        }
    }
}

/// The text of earlier versions of one reader's document, read from the
/// copies prefrontal kept and held in memory while the reader is open.
///
/// A version is shown only when its copy is exactly that version: the record
/// must name the version's own checksum, and the bytes read must have the
/// record's size and that SHA-256. The bytes must also be valid UTF-8; text
/// is kept byte for byte, NUL characters and CRLF line endings included, so a
/// note's stored offsets still point into it.
@MainActor
final class ReviewVersionTexts {
    private struct Key: Hashable {
        let computer: String
        let artifact: String
    }

    let computer: String
    private let client: any ManagementClient
    /// Text already read, by computer and artifact, with the checksum it was
    /// checked against. A question's attachment is its own copy, and an
    /// attachment that grew keeps its id with new bytes, so a cached text is
    /// used only for a version with the same checksum.
    private var texts: [Key: (sha256: String, text: String)] = [:]
    /// Reads in progress, so two requests for one version share one read.
    private var reading: [Key: (sha256: String, task: Task<String, any Error>)] = [:]

    init(computer: String, client: any ManagementClient) {
        self.computer = computer
        self.client = client
    }

    /// The version's text, read once while this object lives.
    func text(of version: ReviewHistory.Version) async throws -> String {
        guard case let .stored(artifact, sha256, size) = version.snapshot else {
            throw ReviewVersionTextError.noCopy(version.snapshot)
        }
        guard sha256 == version.sha256 else { throw ReviewVersionTextError.mismatch }
        let key = Key(computer: computer, artifact: artifact)
        if let cached = texts[key], cached.sha256 == sha256 { return cached.text }
        if let pending = reading[key], pending.sha256 == sha256 { return try await pending.task.value }
        let client = client
        let task = Task<String, any Error> {
            try await Self.read(artifact: artifact, sha256: sha256, size: size, client: client)
        }
        reading[key] = (sha256, task)
        defer { if reading[key]?.sha256 == sha256 { reading[key] = nil } }
        let text = try await task.value
        texts[key] = (sha256, text)
        return text
    }

    /// Reads and checks one copy. Every failure other than cancellation is a
    /// `ReviewVersionTextError`.
    nonisolated static func read(artifact: String, sha256: String, size: Int,
                                 client: any ManagementClient) async throws -> String {
        let file: ArtifactRangeReader.File
        do {
            file = try await ArtifactRangeReader.read(.artifact(artifact), client: client)
        } catch let error as ArtifactReadError {
            switch error {
            case let .refused(code, _): throw ReviewVersionTextError.refused(code: code)
            // Over the phone's size limit, which is prefrontal's own cap for a copy,
            // so these bytes can't be the version the record describes.
            case .tooLarge: throw ReviewVersionTextError.mismatch
            default: throw ReviewVersionTextError.interrupted
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch is UndispatchedCallError {
            throw ReviewVersionTextError.unreachable
        } catch {
            throw ReviewVersionTextError.interrupted
        }
        let digest = SHA256.hash(data: file.data).map { String(format: "%02x", $0) }.joined()
        guard file.data.count == size, file.stat.size == size, digest == sha256 else {
            throw ReviewVersionTextError.mismatch
        }
        return try text(file.data)
    }

    /// `data` as text when it's valid UTF-8, byte for byte. Decoding with
    /// replacement and comparing the bytes again refuses any invalid sequence
    /// rather than showing replacement characters, and keeps a NUL or a byte
    /// order mark as the characters they are.
    nonisolated static func text(_ data: Data) throws -> String {
        let text = String(decoding: data, as: UTF8.self)
        guard text.utf8.elementsEqual(data) else { throw ReviewVersionTextError.notText }
        return text
    }
}
