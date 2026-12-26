import Foundation

/// A thumbnail address carried by a transcript page.
enum TranscriptAttachmentThumbnailReference: Hashable, Sendable {
    case mediaDigest(String)
    case spokenArtifact(artifact: String, messageID: String)
}

/// Thumbnail bytes returned by the host, with their decoded image geometry.
struct TranscriptAttachmentThumbnail: Equatable, Sendable {
    let bytes: Data
    let mime: String
    let width: Int
    let height: Int
    var video: TranscriptVideoFacts? = nil
}

/// Why a descriptor cannot currently be represented by a thumbnail.
enum TranscriptAttachmentThumbnailUnavailable: String, Equatable, Sendable {
    case gone
    case noThumbnail = "no_thumbnail"
}

/// Thumbnail bytes or an explicit unavailable answer from the media reader.
enum TranscriptAttachmentThumbnailReply: Equatable, Sendable {
    case available(TranscriptAttachmentThumbnail)
    case videoWithoutFrame(TranscriptVideoFacts)
    case unavailable(reason: TranscriptAttachmentThumbnailUnavailable, detail: String?)
}

/// Full image bytes returned by the host, bounded to a size safe for one viewer.
struct TranscriptAttachmentFullImage: Equatable, Sendable {
    let bytes: Data
    let mime: String
    let width: Int
    let height: Int
}

/// A daemon-provided reason that the original image cannot be viewed.
struct TranscriptAttachmentFullUnavailableReason: RawRepresentable, Equatable, Sendable {
    let rawValue: String

    init?(rawValue: String) {
        guard rawValue.isEmpty == false else { return nil }
        self.rawValue = rawValue
    }
}

/// The two terminal reply shapes of `session.attachment_full`.
enum TranscriptAttachmentFullReply: Equatable, Sendable {
    case available(TranscriptAttachmentFullImage)
    case unavailable(reason: TranscriptAttachmentFullUnavailableReason, detail: String?)
}

extension ManagementClient {
    var readsOccipitalTranscript: Bool {
        if let routed = self as? ModuleRoutedClient {
            return routed.module == ModuleRoutedClient.sessionReaderModule
                && routed.operations.contains(Self.transcriptPageOperation)
        }
        if let routed = self as? SessionRouteClient { return routed.base?.readsOccipitalTranscript == true }
        return false
    }

    func agentAttachmentThumbnail(
        harness: String, session: String, reference: TranscriptAttachmentThumbnailReference
    ) async throws -> TranscriptAttachmentThumbnailReply {
        switch reference {
        case let .mediaDigest(digest):
            return try await OccipitalMedia.thumbnail(client: self, harness: harness, session: session, sha256: digest)
        case let .spokenArtifact(artifact, messageID):
            return try await OccipitalMedia.spokenThumbnail(client: self, session: session, artifact: artifact, messageID: messageID)
        }
    }

    func agentAttachmentFull(
        harness: String, session: String, reference: TranscriptAttachmentThumbnailReference
    ) async throws -> TranscriptAttachmentFullReply {
        switch reference {
        case let .mediaDigest(digest):
            return try await OccipitalMedia.full(client: self, harness: harness, session: session, sha256: digest)
        case .spokenArtifact:
            return .unavailable(reason: .init(rawValue: "unsupported")!, detail: nil)
        }
    }

    /// The operation name, which is also how availability is probed.
    ///
    /// Kept in one place because the app asks the daemon's catalog whether this
    /// exists before offering the transcript reader, and a spelling that drifted
    /// between the probe and the call would present as "supported but always fails".
    static var transcriptPageOperation: String {
        FedOperation.sessionTranscriptPage.rawValue
    }

    /// One stored message with everything its calls were given and answered.
    func wholeTranscriptMessage(harness: String, session: String, ordinal: Int64) async throws -> AgentTranscriptPage {
        let data = try await call(method: Self.transcriptPageOperation,
                                  params: ["harness": harness, "session": session, "messageOrdinal": ordinal])
        guard let object = TranscriptJSONNormalizer.camelize(try JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ManagementCallError(message: "Unreadable transcript reply")
        }
        return AgentTranscriptDecoder.decode(object)
    }
}

/// Screen-scoped terminal thumbnail answers keyed by stable wire reference.
///
/// Successful and explicitly unavailable replies stay cached. A thrown fetch leaves
/// no entry, so a row that is realised again can retry a transient transport failure.
@MainActor
final class TranscriptAttachmentThumbnailCache {
    private var replies: [
        TranscriptAttachmentThumbnailReference: TranscriptAttachmentThumbnailReply
    ] = [:]
    private var inFlight = Set<TranscriptAttachmentThumbnailReference>()
    /// References the daemon has already answered about with an error.
    ///
    /// Held apart from `replies` because these are not wire answers about the
    /// attachment; they are the daemon reporting that it could not produce one.
    /// They still have to be remembered, because a row that scrolls away and back
    /// asks again, and re-asking a question that was already answered spends host
    /// work to reach the same failure — measured at 1.1 to 4.9 seconds per attempt.
    ///
    /// Screen-scoped by construction: this cache dies with the conversation view, so
    /// leaving and returning retries. That is the recovery path for a host that was
    /// briefly unwell, and it costs one attempt rather than one per scroll.
    private var refused = Set<TranscriptAttachmentThumbnailReference>()
    private(set) var revision = 0
    /// What each message said about its files when it was last applied.
    private var fileFacts: [String: Int] = [:]

    /// A refused picture is asked for again only when its own message has changed. The chat hands over one message at a time,
    /// so what comes next says nothing about the one before.
    private func noteFiles(of message: AgentTranscriptMessage) {
        var hash = Hasher()
        hash.combine(message.text)
        for file in message.files {
            hash.combine(file.sha256)
            hash.combine(file.width)
            hash.combine(file.height)
            hash.combine(file.video)
        }
        let facts = hash.finalize()
        guard let known = fileFacts.updateValue(facts, forKey: message.messageID ?? "\(message.id)"), known != facts else { return }
        for reference in message.files.indices.compactMap(message.thumbnailReference(forFileAt:)) {
            if case .unavailable = replies[reference] { replies[reference] = nil }
            refused.remove(reference)
        }
    }

    func reply(
        for reference: TranscriptAttachmentThumbnailReference
    ) -> TranscriptAttachmentThumbnailReply? {
        replies[reference]
    }

    /// Applies terminal answers without fetching. A refused image returns to its
    /// file chip, but a video with page facts keeps the tile it already drew.
    func applying(to messages: [AgentTranscriptMessage]) -> [AgentTranscriptMessage] {
        messages.map { message in
            if !message.files.isEmpty { noteFiles(of: message) }
            var hydrated = message
            for index in hydrated.files.indices {
                guard let reference = hydrated.thumbnailReference(forFileAt: index) else { continue }
                if case .mediaDigest = reference, case .unavailable = replies[reference] {
                    if hydrated.files[index].video == nil, hydrated.files[index].thumbnail == nil {
                        hydrated.files[index].mediaUnavailable = true
                    }
                    continue
                }
                guard case .available(let thumbnail) = replies[reference] else { continue }
                if thumbnail.video != nil, hydrated.files[index].video == nil { continue }
                if case .mediaDigest = reference, hydrated.files[index].localPhotoKey != nil { continue }
                hydrated.files[index].thumbnail = thumbnail.bytes
                hydrated.files[index].thumbnailWidth = thumbnail.width
                hydrated.files[index].thumbnailHeight = thumbnail.height
            }
            for part in hydrated.spokenMessages.indices {
                hydrated.spokenMessages[part] = applying(to: hydrated.spokenMessages[part], of: message.messageID)
            }
            return hydrated
        }
    }

    /// What a Fonso sent, with the first pictures of its videos as far as they are here.
    func applying(to spoken: TranscriptSpokenMessage, of messageID: String?) -> TranscriptSpokenMessage {
        var hydrated = spoken
        for index in hydrated.media.indices {
            guard let reference = hydrated.media[index].thumbnailReference(messageID: messageID),
                  case .available(let thumbnail) = replies[reference] else { continue }
            hydrated.media[index].thumbnail = thumbnail.bytes
        }
        return hydrated
    }

    /// Stores a thumbnail this phone made from its own copy of a photo it sent,
    /// as if the computer had answered with it. Returns true only when it was
    /// newly stored.
    @discardableResult
    func storeKept(
        _ thumbnail: TranscriptAttachmentThumbnail,
        for reference: TranscriptAttachmentThumbnailReference
    ) -> Bool {
        guard replies[reference] == nil else { return false }
        replies[reference] = .available(thumbnail)
        revision &+= 1
        return true
    }

    /// Returns true only when a terminal answer was newly stored.
    @discardableResult
    func fetch(
        _ reference: TranscriptAttachmentThumbnailReference,
        harness: String,
        session: String,
        client: any ManagementClient
    ) async -> Bool {
        guard replies[reference] == nil,
              refused.contains(reference) == false,
              inFlight.contains(reference) == false
        else {
            return false
        }
        inFlight.insert(reference)
        defer { inFlight.remove(reference) }

        do {
            let fetched = try await client.agentAttachmentThumbnail(
                harness: harness, session: session, reference: reference)
            replies[reference] = fetched
            revision &+= 1
            return true
        } catch {
            // A daemon that answered with a coded error has ANSWERED: asking again
            // reaches the same answer. A failure carrying no code never got a reply
            // at all, and that one is worth retrying, since the next attempt may
            // find the connection restored.
            //
            // Treating an answer as a delivery failure is what makes a hopeless
            // request repeat, and this cache had that exact inversion: the
            // distinction it turns on is the one this app relies on everywhere else.
            if (error as? ManagementCallError)?.code != nil {
                refused.insert(reference)
            }
            return false
        }
    }
}
