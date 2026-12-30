import Foundation
import SignedKit

/// What the builds before the shared rules for sending have left unsent on this phone: messages to Fonsos, posts in rooms, and posts that the
/// share sheet may have sent. Each kept its own folder or file.
///
/// Every one goes to the new outbox once. Its old copy goes only after the new one is stored, and one that is brought twice is known there by
/// its id. What can't be read at the moment stays where it is, for the next start.
struct OutboxFromBefore {
    typealias Rules = SendingRules

    private struct Left {
        let brought: Rules.Brought
        var files: [WrittenStore.NewFile] = []
        /// Nil for a share, because all of them stand in one file.
        var folder: URL?
    }

    let messages: URL
    let posts: URL
    let shares: URL

    /// Hands everything over, oldest first. `chat` says whose a session is and which program runs it, which the old records don't always
    /// have. `putBack` stores the words and files of a message to nobody that is known in the draft of its chat.
    @MainActor
    func bring(to driver: OutboxDriver, chat: (_ session: String) -> (fonso: String, harness: String)?,
               putBack: (_ words: UnsentDraftStore.ComesBack, _ place: WrittenStore.Place) async -> Bool) async {
        let shares: [Share] = Self.read(self.shares, dates: .iso8601) ?? []
        var left = oldPosts() + shares.map { Left(brought: $0.brought) }
        for folder in (try? Self.contents(of: messages)) ?? [] {
            guard let message: Message = Self.read(folder.appending(path: "entry.json"), dates: .iso8601) else { continue }
            // What was taken, withdrawn or handed over has arrived or was settled by the person.
            guard ["pending", "dispatching", "held"].contains(message.phase) else { continue }
            guard let files = try? message.attachments.enumerated().map({ try $1.file(at: folder.appending(path: "\($0).bin")) }) else { continue }
            let known = chat(message.session), there = files.compactMap(\.self)
            guard let fonso = message.agentID ?? known?.fonso else {
                guard let computer = message.computer else { continue }
                let words = UnsentDraftStore.ComesBack(text: message.text, files: there.map(\.stage), hasLostFiles: there.count < files.count)
                if await putBack(words, .init(computer: computer, place: .chat, id: message.session)) { try? Self.remove(folder) }
                continue
            }
            let door = message.computer.flatMap { computer -> Rules.Door? in
                guard let known, known.fonso == fonso else { return nil }
                return .chat(.init(computer: computer, harness: known.harness, session: message.session))
            }
            let written = Self.milliseconds(message.writtenAt ?? message.createdAt)
            left.append(Left(
                brought: .init(id: message.clientMessageID ?? message.recordID, firstID: nil, to: .fonso(fonso: fonso, mode: .steer),
                               text: message.text, files: there.map(\.rules), written: written,
                               was: message.was(door: door, written: written, isWhole: there.count == files.count)),
                files: there.map(\.new), folder: folder))
        }
        var taken: Set<String> = []
        for one in left.sorted(by: { $0.brought.written < $1.brought.written }) {
            guard case .done = await driver.takeIn(one.brought, from: .init(files: one.files)) else { continue }
            taken.insert(one.brought.id)
            if let folder = one.folder { try? Self.remove(folder) }
        }
        let rest = shares.filter { !taken.contains($0.sendId) }
        if rest.isEmpty, !shares.isEmpty { try? Self.remove(self.shares) } else if rest.count < shares.count { try? Self.write(rest, to: self.shares) }
        // Only what can't be read holds a folder back.
        for folder in [messages, posts] {
            if let entries = try? Self.contents(of: folder), entries.allSatisfy(Self.isOver) { try? Self.remove(folder) }
        }
    }

    private func oldPosts() -> [Left] {
        ((try? Self.contents(of: posts)) ?? []).compactMap { folder in
            guard let post: Post = Self.read(folder.appending(path: "post.json"), dates: .deferredToDate) else { return nil }
            let request = post.request, room = Rules.Room(computer: request.destination.computer, room: request.destination.roomId)
            let written = Self.milliseconds(post.createdAt)
            let was: Rules.Was = if post.mayHaveArrived == true || post.phase == "sending" {
                .mayHaveLeft(door: .room(room), firstAt: written, given: [])
            } else if post.phase == "held" {
                Self.stopped(post.problem, since: written)
            } else {
                .neverLeft(home: room.computer, refused: nil)
            }
            return Left(brought: .init(id: request.sendId, firstID: nil, to: .room(room: room, urgent: request.urgent, answers: nil),
                                       text: request.text, files: [], written: written, was: was), folder: folder)
        }
    }

    private static func stopped(_ problem: Problem?, since: Int64) -> Rules.Was {
        // The person sends it again, or takes it back. The old build's reason isn't one of the shared rules', but its code is.
        .stopped(why: problem?.kind == "uncertain" ? .mayHaveArrived : .unknown, code: problem?.reason,
                 since: problem?.since ?? since, again: .newID(notBefore: nil), left: nil)
    }

    /// A folder with nothing in it that the person could miss.
    private static func isOver(_ folder: URL) -> Bool {
        guard let message: Message = read(folder.appending(path: "entry.json"), dates: .iso8601) else {
            return (try? contents(of: folder).isEmpty) ?? false
        }
        return ["accepted", "withdrawn", "consumed"].contains(message.phase)
    }

    // MARK: The old records, as far as they are needed

    private struct Message: Decodable {
        let recordID: String, session: String, text: String, phase: String
        let createdAt: Date
        let attachments: [Attachment]
        let writtenAt: Date?
        let clientMessageID: String?, agentID: String?, computer: String?
        let mayHaveArrived: Bool?
        let problem: Problem?

        /// Without one of its files it's another message, so it never goes by itself.
        func was(door: Rules.Door?, written: Int64, isWhole: Bool) -> Rules.Was {
            if phase == "dispatching" || mayHaveArrived == true || problem?.kind == "uncertain" {
                guard let door, isWhole else {
                    return .stopped(why: .mayHaveArrived, code: nil, since: problem?.since ?? written, again: .no, left: door)
                }
                return .mayHaveLeft(door: door, firstAt: written, given: [])
            }
            guard isWhole else { return .stopped(why: .file(.lost), code: nil, since: written, again: .no, left: nil) }
            return phase == "held" ? OutboxFromBefore.stopped(problem, since: written) : .neverLeft(home: computer, refused: nil)
        }
    }

    private struct Attachment: Decodable {
        let filename: String, mime: String
        let requestsPrompt: Bool?
        let byteCount: Int?, sha256: String?
        let libraryReference: SentPhotoLibraryReference?
        let libraryVideo: ChatLibraryVideo?

        /// Nil when it's gone or not what it was. Throws when it's there and can't be read now.
        func file(at url: URL) throws -> (rules: Rules.File, new: WrittenStore.NewFile, stage: StagedComposerAttachment)? {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let bytes = try ChatAttachmentFile.measure(url)
            guard byteCount.map({ $0 == bytes.byteCount }) ?? true, sha256.map({ $0 == bytes.sha256 }) ?? true else { return nil }
            let id = UUID().uuidString, stage = UUID()
            let about = WrittenStore.AttachmentAbout(stage: stage, requestsPrompt: requestsPrompt ?? false, libraryReference: libraryReference,
                                                     libraryVideo: libraryVideo, hasThumbnail: false)
            let new = WrittenStore.NewFile(id: id, bytes: .file(bytes), name: filename, mime: mime, size: bytes.byteCount, sha256: bytes.sha256,
                                           about: try? JSONEncoder().encode(about))
            var attachment = MessageAttachment(mime: mime, filename: filename, file: bytes, requestsPrompt: requestsPrompt ?? false)
            attachment.libraryReference = libraryReference
            attachment.libraryVideo = libraryVideo
            return (.init(id: id, storedAs: "", name: filename, mime: mime, size: UInt64(bytes.byteCount), sha256: bytes.sha256, longSide: nil), new,
                    StagedComposerAttachment(restoring: attachment, id: stage, thumbnail: nil))
        }
    }

    private struct Problem: Decodable {
        let kind: String
        let reason: String?
        let since: Int64

        private enum CodingKeys: CodingKey { case kind, reason, since }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            kind = try values.decode(String.self, forKey: .kind)
            reason = try values.decodeIfPresent(String.self, forKey: .reason)
            since = OutboxFromBefore.milliseconds(try values.decode(Date.self, forKey: .since))
        }
    }

    private struct Post: Decodable {
        struct Destination: Decodable { let computer: String, roomId: String }
        struct Request: Decodable { let destination: Destination, sendId: String, text: String, urgent: Bool }

        let request: Request
        let createdAt: Date
        let phase: String
        let problem: Problem?
        let mayHaveArrived: Bool?
    }

    private struct Share: Codable {
        let roomId: String, computer: String, text: String, sendId: String
        let sharedAt: Date

        var brought: Rules.Brought {
            let room = Rules.Room(computer: computer, room: roomId), written = OutboxFromBefore.milliseconds(sharedAt)
            return .init(id: sendId, firstID: nil, to: .room(room: room, urgent: false, answers: nil), text: text, files: [], written: written,
                         was: .mayHaveLeft(door: .room(room), firstAt: written, given: []))
        }
    }

    // MARK: The disk

    private static func milliseconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    /// A folder that isn't there has nothing in it. One that can't be read may have something.
    private static func contents(of folder: URL) throws -> [URL] { try WrittenStore.contents(of: folder) }

    private static func write(_ rest: [Share], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(rest).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func read<Record: Decodable>(_ url: URL, dates: JSONDecoder.DateDecodingStrategy) -> Record? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = dates
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(Record.self, from: $0) }
    }

    private static func remove(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
    }
}
