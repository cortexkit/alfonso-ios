import Foundation

/// The newest event stamp accepted from each paired computer for each ask and
/// consent card, so a captured version 2 push can't be delivered again.
///
/// HPKE Auth mode proves which computer sealed a push but not that the push is
/// new: anyone who captured one could hand it to APNs again. Prefrontal stamps every
/// push about one record with a strictly increasing `eventAtMs`, so a push is
/// accepted only when its stamp is strictly greater than the mark for its
/// computer and record. An equal stamp is the same push again.
///
/// Kept in the App Group container, because the notification extension accepts
/// alert pushes and the app accepts silent ones, and the two processes must
/// share one mark per record. Every check and update happens under an
/// exclusive file lock with the file written atomically, so two processes
/// accepting pushes at once can't both accept the same push or lose a mark.
struct PushReplayMarks: Sendable {
    /// Where the marks live, beside the lock file that serializes access.
    let fileURL: URL

    /// The most marks kept. Past it the lowest stamps are dropped, and each
    /// dropped mark raises its computer's floor to that stamp, so every push the
    /// dropped mark refused is still refused (see `State.floors`).
    let capacity: Int

    init(fileURL: URL, capacity: Int = 4000) {
        self.fileURL = fileURL
        self.capacity = capacity
    }

    /// The shared store, or nil when the App Group container is unavailable, as
    /// in a build signed without it.
    static func shared(fileManager: FileManager = .default) -> PushReplayMarks? {
        guard let container = AppGroup.container(fileManager: fileManager)
        else { return nil }
        return PushReplayMarks(fileURL: container.appendingPathComponent("push-replay-marks.json"))
    }

    enum Failure: Error, Equatable {
        /// The lock file couldn't be opened or locked, with the errno value.
        case lock(Int32)
        /// The marks couldn't be written. The push is refused rather than
        /// accepted unrecorded, which would let it be accepted again.
        case write
    }

    /// How a stamp is judged against the mark.
    enum Rule: Sendable {
        /// Accepted only above the mark. The app's silent-push handler uses this:
        /// a silent push reaches the app alone.
        case strictlyNewer
        /// Accepted only above the mark, and leaves a one-time hand-off for the
        /// app's foreground handler (`consumingHandOff`). The notification
        /// extension uses this. Refusing a stamp also withdraws a hand-off left
        /// for that same stamp, so a replay the extension refused can't then be
        /// accepted in the foreground on the strength of the original push.
        case handingOff
        /// The app's foreground handler, which sees an alert push after the
        /// extension has normally accepted it and raised the mark to its stamp.
        /// A stamp equal to the mark is accepted only by consuming the matching
        /// hand-off, which is removed. Otherwise the strict rule applies, which
        /// covers a push the extension never ran for: its stamp is still above
        /// the mark.
        case consumingHandOff
    }

    /// How long a hand-off stays usable. The foreground handler runs as soon as
    /// the extension delivers, and iOS gives the extension about 30 seconds, so
    /// an older hand-off belongs to a push shown while the app was not open.
    /// Left in place, it would let one replay that skips the extension (a push
    /// sent without mutable content) be accepted in the foreground.
    static let handOffLifetime: TimeInterval = 60

    /// Accepts `eventAtMs` for `subject` from every computer in `computerIDs`
    /// and raises their marks to it, or refuses it and changes no mark.
    ///
    /// A push whose sender key is stored under several computers (one restored
    /// from another's backup) is checked and marked against all of them, so it
    /// can't be accepted once per computer.
    func admit(
        _ eventAtMs: Int64, computerIDs: [String], subject: PushSubject,
        rule: Rule = .strictlyNewer, now: Date = Date()
    ) throws -> Bool {
        try withLock {
            var state = load()
            state.handOffs = state.handOffs.filter {
                now.timeIntervalSince($0.value.at) <= Self.handOffLifetime
            }
            let keys = computerIDs.map { Self.key($0, subject) }
            if case let .agentMessageRetraction(_, agentID) = subject,
               keys.contains(where: { state.agents[$0].map { $0 != agentID } ?? false }) {
                return false
            }
            var refused = false
            for (computerID, key) in zip(computerIDs, keys) {
                let mark = [state.marks[key], state.floors[computerID]].compactMap { $0 }.max()
                guard let mark, eventAtMs <= mark else { continue }
                if rule == .consumingHandOff, eventAtMs == mark, state.handOffs[key]?.stamp == eventAtMs {
                    continue
                }
                refused = true
            }
            if refused {
                if rule == .handingOff {
                    for key in keys where state.handOffs[key]?.stamp == eventAtMs {
                        state.handOffs[key] = nil
                    }
                    try save(state)
                }
                return false
            }
            for key in keys {
                state.marks[key] = max(state.marks[key] ?? eventAtMs, eventAtMs)
                switch subject {
                case let .agentMessage(_, agentID), let .agentMessageRetraction(_, agentID):
                    state.agents[key] = agentID
                default: break
                }
                // Removing it here is what spends a consumed hand-off, and it
                // drops an older one, which could no longer match the mark.
                state.handOffs[key] = nil
                if rule == .handingOff {
                    state.handOffs[key] = HandOff(stamp: eventAtMs, at: now)
                }
            }
            state.evict(down: capacity)
            try save(state)
            return true
        }
    }

    /// The mark for one computer and record, for tests and diagnostics.
    func mark(computerID: String, subject: PushSubject) -> Int64? {
        (try? withLock { load().marks[Self.key(computerID, subject)] }) ?? nil
    }

    /// How long, and how many, notification identifiers are remembered as
    /// having carried a decrypted waiting-confirmation push. A day outlasts
    /// any confirmation, which expires within minutes.
    static let confirmationLifetime: TimeInterval = 24 * 60 * 60
    static let confirmationCapacity = 200

    /// Remembers that the notification with `identifier` carried a push the
    /// extension decrypted as a waiting confirmation or its withdrawal, so the
    /// app's open-time sweep can remove whatever iOS still shows under it.
    func recordConfirmation(identifier: String, now: Date = Date()) throws {
        try withLock {
            var state = load()
            state.confirmations[identifier] = now
            state.confirmations = state.confirmations.filter {
                now.timeIntervalSince($0.value) <= Self.confirmationLifetime
            }
            if state.confirmations.count > Self.confirmationCapacity {
                let dropped = state.confirmations.sorted { $0.value < $1.value }
                    .prefix(state.confirmations.count - Self.confirmationCapacity)
                for (key, _) in dropped { state.confirmations[key] = nil }
            }
            try save(state)
        }
    }

    /// The identifiers recorded by `recordConfirmation` within its lifetime.
    func confirmationIdentifiers(now: Date = Date()) -> Set<String> {
        let recorded = (try? withLock { load().confirmations }) ?? [:]
        return Set(recorded.filter { now.timeIntervalSince($0.value) <= Self.confirmationLifetime }.keys)
    }

    /// A push the extension accepted, left for the app's foreground handler.
    struct HandOff: Codable, Equatable {
        let stamp: Int64
        /// When the extension accepted it (`handOffLifetime`).
        let at: Date
    }

    /// What the file holds.
    struct State: Codable, Equatable {
        /// The newest accepted stamp, by computer and record.
        var marks: [String: Int64] = [:]
        /// Per computer, the highest stamp whose mark was dropped for space. A
        /// record with no mark is judged against its computer's floor, so a
        /// dropped mark's record still refuses every stamp it refused before.
        var floors: [String: Int64] = [:]
        /// At most one per mark, by the mark's key.
        var handOffs: [String: HandOff] = [:]
        /// Which agent owns the latest banner at an agent-message collapse id.
        var agents: [String: String] = [:]
        /// Notification identifiers that carried a decrypted waiting
        /// confirmation, with when the extension saw them.
        var confirmations: [String: Date] = [:]

        init() {}

        /// Each field is optional on reading, so a file written before a field
        /// existed keeps its marks rather than starting again empty.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            marks = try container.decodeIfPresent([String: Int64].self, forKey: .marks) ?? [:]
            floors = try container.decodeIfPresent([String: Int64].self, forKey: .floors) ?? [:]
            handOffs = try container.decodeIfPresent([String: HandOff].self, forKey: .handOffs) ?? [:]
            agents = try container.decodeIfPresent([String: String].self, forKey: .agents) ?? [:]
            confirmations = try container.decodeIfPresent([String: Date].self, forKey: .confirmations) ?? [:]
        }

        mutating func evict(down capacity: Int) {
            guard marks.count > capacity else { return }
            let dropped = marks.sorted { $0.value < $1.value }.prefix(marks.count - capacity)
            for (key, stamp) in dropped {
                marks[key] = nil
                handOffs[key] = nil
                agents[key] = nil
                let computerID = PushReplayMarks.computerID(inKey: key)
                floors[computerID] = max(floors[computerID] ?? stamp, stamp)
            }
        }
    }

    /// One mark's key: the computer, the record type and the record's id. The
    /// type is part of it because different record types may share an id. A
    /// room mention is keyed by room and post, so one post's replay never
    /// blocks another post and each post keeps its own collapse id.
    private static func key(_ computerID: String, _ subject: PushSubject) -> String {
        switch subject {
        case let .ask(id): "\(computerID)\nask\n\(id)"
        case let .elicitation(id): "\(computerID)\nelicitation\n\(id)"
        case let .review(id): "\(computerID)\nreview\n\(id)"
        case let .room(roomID, postSeq): "\(computerID)\nroom\n\(roomID):\(postSeq)"
        case let .notice(id): "\(computerID)\nnotice\n\(id)"
        case .noticeSummary: "\(computerID)\nnotice-summary"
        case let .agentMessage(id, _), let .agentMessageRetraction(id, _): "\(computerID)\nagent-message\n\(id)"
        case let .confirmation(reference): "\(computerID)\nconfirmation\n\(reference)"
        }
    }

    fileprivate static func computerID(inKey key: String) -> String {
        String(key.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    /// An unreadable file starts again empty. That can only follow damage
    /// outside this code, since every write is atomic, and refusing every
    /// version 2 push from then on would hide all notifications for good.
    private func load() -> State {
        guard let data = try? Data(contentsOf: fileURL) else { return State() }
        return (try? JSONDecoder().decode(State.self, from: data)) ?? State()
    }

    private func save(_ state: State) throws {
        do {
            try JSONEncoder().encode(state).write(to: fileURL, options: .atomic)
        } catch {
            throw Failure.write
        }
    }

    /// Deletes the marks of a phone that leaves its account. The key those
    /// pushes were sealed to goes with it, so none of them can be opened again.
    func forgetAll() throws {
        try withLock {
            do { try FileManager.default.removeItem(at: fileURL) } catch CocoaError.fileNoSuchFile {}
        }
    }

    /// Runs `body` holding an exclusive lock on a file beside the marks. The
    /// lock is an advisory `flock`, shared by the app and the extension. Do
    /// not wait unboundedly for another process that may be suspended.
    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lockPath = fileURL.path + ".lock"
        let descriptor = open(lockPath, O_RDWR | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw Failure.lock(errno) }
        defer { close(descriptor) }
        let deadline = ContinuousClock.now + .milliseconds(250)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else { throw Failure.lock(code) }
            guard ContinuousClock.now < deadline else { throw Failure.lock(ETIMEDOUT) }
            usleep(5_000)
        }
        // The transaction performs only synchronous file work and never
        // yields control while holding the cross-process lock.
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
