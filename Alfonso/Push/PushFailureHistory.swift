import Darwin
import Foundation

/// A bounded, content-free history that survives clearing delivered alerts.
struct PushFailureHistory: Sendable {
    let fileURL: URL
    static let capacity = 50
    private static let processLock = NSLock()

    static func shared(fileManager: FileManager = .default) -> Self? {
        guard let container = AppGroup.container(fileManager: fileManager) else { return nil }
        return Self(fileURL: container.appendingPathComponent("push-failures.json"))
    }

    /// Only fixed diagnostic labels and an eight-byte key fingerprint can enter
    /// this record. No payload dictionary, record identifiers or display text is kept.
    struct Entry: Codable, Equatable, Sendable {
        let time: Date
        let stage: String
        let kind: String?
        let key: String?

        init(time: Date = Date(), stage: String, kind: String? = nil,
             senderKeyID: Data? = nil, timedOut: Bool = false) {
            self.time = time
            let last = Self.stages.contains(stage) ? stage : PushExtensionStage.entered
            self.stage = timedOut ? "\(Self.timedOutPrefix) (\(last))" : last
            self.kind = kind.flatMap { Self.kinds.contains($0) ? $0 : nil }
            self.key = senderKeyID.flatMap { bytes in
                bytes.count == 8 ? bytes.map { String(format: "%02x", $0) }.joined() : nil
            }
        }

        /// Why the phone couldn't show what the notification said.
        var reason: String {
            if stage.hasPrefix(Self.timedOutPrefix) { return "Opening it took too long." }
            return switch stage {
            case PushExtensionStage.replay:
                "It came again, or after a newer one about the same thing."
            case PushExtensionStage.unknownSenderKey: "It came from a computer that this phone didn’t know yet."
            case PushExtensionStage.missingSecret: "This phone didn’t have the computer’s secret for it yet."
            case PushExtensionStage.decryptFailed:
                "It was locked for another key, or this phone hadn’t been unlocked since its restart."
            case PushExtensionStage.unsupportedVersion: "It needs a newer version of the app."
            case PushExtensionStage.unsignedRefused: "It didn’t prove which computer sent it."
            case PushExtensionStage.machineIDMismatch, PushExtensionStage.confirmationComputerMismatch:
                "It named another computer than the one that sent it."
            case PushExtensionStage.noSealedBlob, PushExtensionStage.noAskID, PushExtensionStage.noEventStamp,
                 PushExtensionStage.collapseIDMismatch, PushExtensionStage.notificationIDMismatch:
                "Its contents weren’t complete, or didn’t match."
            case PushExtensionStage.replayUnavailable, PushExtensionStage.replayBackgroundUnavailable:
                "This phone couldn’t check whether it was a repeat."
            default: "Opening it ended early."
            }
        }

        private static let timedOutPrefix = "timed-out"

        var line: String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "HH:mm"
            return "\(formatter.string(from: time)) · \(stage) · \(kind ?? "—") · \(key ?? "—")"
        }

        fileprivate static let openedStages: Set<String> = [
            PushExtensionStage.opened, PushExtensionStage.openedElicitation,
            PushExtensionStage.openedReview, PushExtensionStage.openedRoom,
            PushExtensionStage.openedNotice,
            PushExtensionStage.openedAgentMessage, PushExtensionStage.openedConfirmation,
        ]
        private static let stages = openedStages.union([
            PushExtensionStage.entered, PushExtensionStage.noSealedBlob,
            PushExtensionStage.unsignedRefused, PushExtensionStage.decryptFailed,
            PushExtensionStage.unsupportedVersion, PushExtensionStage.unknownSenderKey,
            PushExtensionStage.missingSecret,
            PushExtensionStage.machineIDMismatch, PushExtensionStage.noAskID,
            PushExtensionStage.noEventStamp, PushExtensionStage.replay,
            PushExtensionStage.replayUnavailable, PushExtensionStage.replayBackgroundUnavailable,
            PushExtensionStage.collapseIDMismatch, PushExtensionStage.notificationIDMismatch,
            PushExtensionStage.confirmationComputerMismatch,
        ])
        private static let kinds: Set<String> = [
            PushPayloadKeys.kindDelivery, PushPayloadKeys.kindRetraction,
            PushPayloadKeys.kindThreadUpdate, PushPayloadKeys.kindAskResolved,
            PushPayloadKeys.kindElicitation, PushPayloadKeys.kindReviewReply,
            PushPayloadKeys.kindRoomMention, PushPayloadKeys.kindNotice,
            PushPayloadKeys.kindNoticeSummary,
            PushPayloadKeys.kindAgentMessage, PushPayloadKeys.kindConfirmationWaiting,
        ]
    }

    /// Newest first. Atomic replacement lets readers see a complete snapshot
    /// without taking the writer's lock.
    func entries() -> [Entry] { Array(load().reversed()) }

    func append(_ entry: Entry) {
        withLock {
            let entries = Array((load() + [entry]).suffix(Self.capacity))
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
        }
    }

    func clear() {
        withLock { try JSONEncoder().encode([Entry]()).write(to: fileURL, options: .atomic) }
    }

    /// Deletes the file, under the lock that the notification extension takes
    /// too. The lock's own file stays: it is empty, and may be in use.
    func forgetAll() {
        withLock { try FileManager.default.removeItem(at: fileURL) }
    }

    private func load() -> [Entry] {
        // Bound even a damaged or externally replaced file before decoding it.
        guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 32_768, let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return Array(entries.suffix(Self.capacity))
    }

    /// Serialise deliveries within this process so a batch cannot lose entries
    /// to its own file lock. Another process may clear the file; wait at most
    /// 50 ms for it, then give up silently rather than delay notification delivery.
    private func withLock(_ body: () throws -> Void) {
        Self.processLock.lock()
        defer { Self.processLock.unlock() }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let descriptor = open(fileURL.path + ".lock", O_RDWR | O_CREAT, 0o600)
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }
            var acquired = false
            for attempt in 0...5 {
                if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { acquired = true; break }
                guard errno == EWOULDBLOCK, attempt < 5 else { return }
                usleep(10_000)
            }
            guard acquired else { return }
            defer { flock(descriptor, LOCK_UN) }
            try body()
        } catch {
            // Diagnostics must never prevent the fallback alert being delivered.
        }
    }
}

/// One delivery's progress, separate from mutable notification content so a
/// sender cannot forge diagnostics and expiry cannot append a second record.
final class PushFailureRecord: @unchecked Sendable {
    enum Completion {
        case alreadyDelivered
        case deliver(PushFailureHistory.Entry?)
    }

    private let lock = NSLock()
    private var stage = PushExtensionStage.entered
    private var kind: String?
    private var keyID: Data?
    private var timedOut = false
    private var finished = false

    func reached(_ stage: String) {
        lock.lock()
        defer { lock.unlock() }
        if !finished { self.stage = stage }
    }

    func readEnvelope(_ blob: Data) {
        // The header can name a key even when the rest of the envelope is damaged.
        let keyID = blob.first.map(SealedPushPayload.signedVersions.contains) == true
            && blob.count >= 1 + SealedPushPayload.keyIDCount
            ? Data(blob.dropFirst().prefix(SealedPushPayload.keyIDCount)) : nil
        lock.lock()
        defer { lock.unlock() }
        if !finished { self.keyID = keyID }
    }

    func readKind(inPlaintext plaintext: Data) {
        let fields = (try? JSONSerialization.jsonObject(with: plaintext)) as? [String: Any]
        let kind = fields.flatMap { fields in
            fields[PushPayloadKeys.kind] == nil
                ? PushPayloadKeys.kindDelivery : fields[PushPayloadKeys.kind] as? String
        }
        lock.lock()
        defer { lock.unlock() }
        if !finished { self.kind = kind }
    }

    /// A withdrawal that arrived after something newer about the same record.
    /// It shows nothing, and the newer one has said all there was to say, so
    /// nobody missed a notification.
    private var isLateWithdrawal: Bool {
        stage == PushExtensionStage.replay
            && (kind == PushPayloadKeys.kindRetraction || kind == PushPayloadKeys.kindAskResolved)
    }

    func timeOut() {
        lock.lock()
        defer { lock.unlock() }
        if !finished { timedOut = true }
    }

    func complete() -> Completion {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return .alreadyDelivered }
        finished = true
        guard timedOut || !(PushFailureHistory.Entry.openedStages.contains(stage) || isLateWithdrawal) else {
            return .deliver(nil)
        }
        return .deliver(.init(stage: stage, kind: kind, senderKeyID: keyID, timedOut: timedOut))
    }
}
