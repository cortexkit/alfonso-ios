import Foundation
import os
import Security
import SubcFed

// A phone joining an account that requires approval for new devices gets
// no device token from `POST /v1/device/enroll`. It gets a pending request
// and an enrollment token instead, waits until another of the account's
// devices approves it (or the account's wait runs out), then collects its
// device token. This file holds what the phone keeps while it waits: the
// request in a small file, and the enrollment token, which is a bearer, in
// the Keychain only.

/// Which success reply `POST /v1/device/enroll` sent, read from its `status`
/// member. Today's reply has no `status`; an account that requires approval
/// sends `active` for its first device and `pending` for every other.
enum EnrollReplyKind: Equatable {
    case enrolled
    case pending

    init(_ body: Data) throws {
        // A body that isn't a JSON object is left to the enrolled decode,
        // which fails on it exactly as it did before.
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let status = object["status"]
        else {
            self = .enrolled
            return
        }
        switch status as? String {
        case "active": self = .enrolled
        case "pending": self = .pending
        default: throw EnrollmentError.server("enrollment reply has an unknown status")
        }
    }
}

/// The pending reply: `{status: "pending", enrollment, enrollment_token,
/// retry_after_s}`.
///
/// SubcFed has no decoder for this whole reply, so it is decoded here, closed:
/// exactly these four members, or it is refused. The enrollment view inside is
/// decoded by SubcFed's own closed decoder (`DeviceApprovalEnrollmentView`),
/// which keeps every number that travels as text as text. `retry_after_s` is
/// a JSON number on the wire and must be a whole number of seconds.
struct PendingEnrollmentReply {
    let view: DeviceApprovalEnrollmentView
    /// The view's JSON object, kept so the saved request can be decoded by
    /// SubcFed again after a relaunch.
    let viewJSON: Data
    let enrollmentToken: String
    let retryAfterSeconds: UInt64

    static func decode(_ body: Data) throws -> Self {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw Self.malformed("body")
        }
        let members: Set<String> = ["status", "enrollment", "enrollment_token", "retry_after_s"]
        guard Set(object.keys) == members else { throw Self.malformed("members") }
        guard object["status"] as? String == "pending" else { throw Self.malformed("status") }
        guard let token = object["enrollment_token"] as? String, !token.isEmpty else {
            throw Self.malformed("enrollment_token")
        }
        guard let retry = PendingEnrollmentJSON.wholeSeconds(object["retry_after_s"]) else {
            throw Self.malformed("retry_after_s")
        }
        guard let viewJSON = PendingEnrollmentJSON.objectData(object["enrollment"]) else {
            throw Self.malformed("enrollment")
        }
        let view: DeviceApprovalEnrollmentView
        do {
            view = try DeviceApprovalEnrollmentView(json: viewJSON)
        } catch {
            throw Self.malformed("enrollment")
        }
        return Self(view: view, viewJSON: viewJSON, enrollmentToken: token, retryAfterSeconds: retry)
    }

    private static func malformed(_ field: String) -> EnrollmentError {
        .server("pending enrollment reply is not the documented shape (\(field))")
    }
}

enum PendingEnrollmentJSON {
    /// A whole JSON number. A boolean, fraction or text is not a delay.
    /// Whole numbers outside the supported retry-delay range use the fallback.
    static func wholeSeconds(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue
        else { return nil }
        return EnrollmentRetryDelay.bounded(UInt64(exactly: number.doubleValue))
    }

    /// A member that is a JSON object, written back out as JSON.
    static func objectData(_ value: Any?) -> Data? {
        guard let object = value as? [String: Any] else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// The `enrollment` object of a status reply, for saving with the request.
    static func enrollmentObject(in body: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        return objectData(object["enrollment"])
    }
}

enum EnrollmentRetryDelay {
    static let fallback: UInt64 = 30
    static let maximum: UInt64 = 86_400

    static func bounded(_ seconds: UInt64?) -> UInt64 {
        guard let seconds, seconds <= maximum else { return fallback }
        return seconds
    }

    static func deadlineMS(after seconds: UInt64, from now: Date) -> Int64 {
        let current = PendingEnrollment.milliseconds(now)
        let delay = Int64(bounded(seconds)) * 1_000
        let (deadline, overflow) = current.addingReportingOverflow(delay)
        return overflow ? current : deadline
    }
}

/// A request to join the account that another device has to approve, as this
/// phone saves it while it waits. Holds no bearer: the enrollment token is in
/// the Keychain (`EnrollmentTokenStore`).
struct PendingEnrollment: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var enrollmentID: String
    /// The enrollment view as the account last sent it, as JSON text.
    var viewJSON: String
    /// The account's last `retry_after_s`. Polls are never closer together.
    var retryAfterSeconds: UInt64
    /// When the next poll is due, in milliseconds since 1970.
    var nextPollAtMS: Int64
    /// When the enrollment token stops being accepted for reads, as the
    /// decimal text the account wrote it in, or nil when it isn't known. Read
    /// from the token's own claims and from each refresh reply, and used only
    /// to refresh in time: the account, not this value, decides.
    var tokenExpiresAtMS: String?
    /// This phone's public keys the request was made with. The code the
    /// approver compares is computed from them.
    var ed25519PublicKeyHex: String
    var x25519PublicKeyHex: String
    /// The notification key the request registered, recorded as enrolled once
    /// the phone joins.
    var pushSealPublicKeyHex: String?
    /// The account confirmed at sign-in, absent from older v1 files.
    var expectedAccountID: String?

    /// Builds the record for a pending reply, checking that the request the
    /// account holds is for the keys this phone enrolled with.
    init(reply: PendingEnrollmentReply, keys: AccountClient.EnrollingKeys, now: Date,
         expectedAccountID: String? = nil) throws {
        let target = reply.view.target
        guard target.roster == .rendezvous,
              target.ed25519PublicKey.rawValue == keys.ed25519PublicHex,
              target.x25519PublicKey?.rawValue == keys.x25519PublicHex
        else {
            throw EnrollmentError.server("the account's pending request names a different device")
        }
        if let expectedAccountID {
            guard Self.matchesAccount(reply.view, expected: expectedAccountID) else {
                throw EnrollmentError.accountUnverifiable
            }
        }
        version = Self.currentVersion
        enrollmentID = reply.view.enrollmentID.rawValue
        viewJSON = String(decoding: reply.viewJSON, as: UTF8.self)
        retryAfterSeconds = reply.retryAfterSeconds
        nextPollAtMS = EnrollmentRetryDelay.deadlineMS(after: reply.retryAfterSeconds, from: now)
        tokenExpiresAtMS = EnrollmentTokenClaims.expiresAtMS(reply.enrollmentToken)
        ed25519PublicKeyHex = keys.ed25519PublicHex
        x25519PublicKeyHex = keys.x25519PublicHex
        pushSealPublicKeyHex = keys.pushSealPublicHex
        self.expectedAccountID = expectedAccountID
    }

    /// The saved view, decoded by SubcFed's closed decoder.
    func view() throws -> DeviceApprovalEnrollmentView {
        try DeviceApprovalEnrollmentView(json: Data(viewJSON.utf8))
    }

    func matchesRequest(_ view: DeviceApprovalEnrollmentView) -> Bool {
        view.enrollmentID.rawValue == enrollmentID && view.target.roster == .rendezvous &&
            view.target.ed25519PublicKey.rawValue == ed25519PublicKeyHex &&
            view.target.x25519PublicKey?.rawValue == x25519PublicKeyHex &&
            expectedAccountID.map { Self.matchesAccount(view, expected: $0) } != false
    }

    private static func matchesAccount(_ view: DeviceApprovalEnrollmentView, expected: String) -> Bool {
        let account = view.account.rawValue
        return CrockfordULID.isCanonical(account) && CrockfordULID.isCanonical(expected) && account == expected
    }

    /// Checks the request identity without treating a changed poll time or state version as replacement.
    func isSameRequest(as saved: PendingEnrollment, account: String) -> Bool {
        guard let savedView = try? saved.view() else { return false }
        return matchesRequest(savedView) && savedView.account.rawValue == account &&
            saved.expectedAccountID == expectedAccountID && saved.pushSealPublicKeyHex == pushSealPublicKeyHex
    }

    /// The twelve-digit code the approving device shows, computed from this
    /// phone's own keys the way that device computes it from the request.
    func comparisonCode() throws -> String {
        try DeviceApprovalFingerprint(
            roster: .rendezvous, ed25519Hex: ed25519PublicKeyHex, x25519Hex: x25519PublicKeyHex
        ).comparisonCode
    }

    var nextPollAt: Date { Date(timeIntervalSince1970: TimeInterval(nextPollAtMS) / 1_000) }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64(exactly: (date.timeIntervalSince1970 * 1_000).rounded(.down)) ?? 0
    }
}

/// The expiry an enrollment token carries in its claims.
///
/// The token is `rdv-enrollment-v1.<base64url JSON claims>.<MAC>`. These
/// claims are read unverified and only to time a refresh; the account checks
/// the MAC.
enum EnrollmentTokenClaims {
    static func expiresAtMS(_ token: String) -> String? {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3, segments[0] == "rdv-enrollment-v1" else { return nil }
        var text = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let expiry = claims["expires_at_ms"] as? String,
              !expiry.isEmpty, expiry.allSatisfy(\.isASCIIDigit), expiry.count <= 16
        else { return nil }
        return expiry
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

// MARK: - Storage

enum PendingEnrollmentHalf<Value> {
    case absent
    case unusable
    case temporary
    case readable(Value)

    var value: Value? {
        guard case let .readable(value) = self else { return nil }
        return value
    }
}

/// The pending request's file in Application Support. Kept out of backups:
/// the request belongs to this phone's keys, and a restored copy on another
/// phone could do nothing with it.
struct PendingEnrollmentFile: Sendable {
    struct Access: Sendable {
        let read: @Sendable (URL) throws -> Data
        let write: @Sendable (URL, Data) throws -> Void
        let remove: @Sendable (URL) throws -> Void

        static let live = Self(
            read: { try Data(contentsOf: $0) },
            write: { url, data in
                let folder = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                var file = url
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? file.setResourceValues(values)
            },
            remove: { try FileManager.default.removeItem(at: $0) })
    }

    let url: URL
    var access: Access = .live

    static var live: PendingEnrollmentFile {
        PendingEnrollmentFile(url: AppStores.current.places.pendingEnrollment)
    }

    func load() -> PendingEnrollment? {
        observe().value
    }

    func observe() -> PendingEnrollmentHalf<PendingEnrollment> {
        let data: Data
        do {
            data = try access.read(url)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return .absent
        } catch {
            return .temporary
        }
        guard let record = try? JSONDecoder().decode(PendingEnrollment.self, from: data),
              record.version == PendingEnrollment.currentVersion,
              let view = try? record.view(), record.matchesRequest(view)
        else { return .unusable }
        return .readable(record)
    }

    func save(_ record: PendingEnrollment) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try access.write(url, encoder.encode(record))
    }

    func delete() throws {
        do {
            try access.remove(url)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }
}

/// Keychain custody for the enrollment token. It is a bearer, so it is kept
/// nowhere else: never in the request's file, UserDefaults or a log.
/// ThisDeviceOnly, like the device token, and like it kept in the app-only
/// keychain group (`AppPrivateKeychain`), out of the share extension's reach.
struct EnrollmentTokenStore: Sendable {
    /// The Keychain item's account name. Tests use their own.
    let account: String
    var keychain: AppPrivateKeychain = .device

    static var live: EnrollmentTokenStore { EnrollmentTokenStore(account: "rdv-enrollment-token") }

    /// Earlier versions kept the token under `legacyBearerService` in the
    /// default group; `PrivateKeychainMigration` moves that copy.
    var item: PrivateKeychainItem {
        PrivateKeychainItem(
            service: AppPrivateKeychain.bearerService, legacyService: AppPrivateKeychain.legacyBearerService,
            account: account, accessibility: .afterFirstUnlock, check: AppPrivateKeychain.checkText)
    }

    /// Stores the token, updating in place when one exists, and reads it back
    /// before reporting success.
    func store(_ token: String) throws {
        do {
            try keychain.store(Data(token.utf8), item)
        } catch let .keychain(status) {
            throw DeviceTokenStoreError.writeFailed(status)
        } catch {
            throw DeviceTokenStoreError.readbackFailed
        }
    }

    func load() -> String? {
        observe().value
    }

    func observe() -> PendingEnrollmentHalf<String> {
        let item = self.item
        do {
            guard let data = try keychain.load(item) else { return .absent }
            guard item.check(data) == .valid, let token = String(data: data, encoding: .utf8), !token.isEmpty
            else { return .unusable }
            return .readable(token)
        } catch {
            return .temporary
        }
    }

    func delete() throws {
        do {
            try keychain.delete(item)
        } catch let .keychain(status) {
            throw DeviceTokenStoreError.writeFailed(status)
        } catch {
            throw DeviceTokenStoreError.readbackFailed
        }
    }
}

/// The pending request and its enrollment token, saved and removed together.
struct PendingEnrollmentStorage: Sendable {
    enum State {
        case noRequest
        case notResumable
        case gated
        case resumable(record: PendingEnrollment, token: String)
    }

    struct Observation {
        let file: PendingEnrollmentHalf<PendingEnrollment>
        let token: PendingEnrollmentHalf<String>

        var state: State {
            switch (file, token) {
            case (.readable(let record), .readable(let token)): .resumable(record: record, token: token)
            case (.absent, .absent): .noRequest
            case (.absent, _), (_, .absent), (.unusable, _), (_, .unusable): .notResumable
            case (.temporary, _), (_, .temporary): .gated
            }
        }

        var hasTemporaryHalf: Bool {
            if case .temporary = file { return true }
            if case .temporary = token { return true }
            return false
        }

        func isCompletedPredecessor(_ enrollmentID: String?) -> Bool {
            guard let enrollmentID, !hasTemporaryHalf else { return false }
            switch file {
            case .readable(let record): return record.enrollmentID == enrollmentID
            case .absent: return true
            case .unusable, .temporary: return false
            }
        }
    }

    enum SaveRefusal: Error, Equatable {
        case temporarilyUnreadable
        case resumableRequest
    }

    let file: PendingEnrollmentFile
    let tokens: EnrollmentTokenStore
    var readsTokenFirst = false

    static var live: PendingEnrollmentStorage {
        PendingEnrollmentStorage(file: .live, tokens: .live)
    }

    /// Admits only a new request. An existing wait is not a predecessor to
    /// replace, and a temporary read can't prove one doesn't exist.
    func save(_ record: PendingEnrollment, token: String) throws {
        try save(record, token: token, replacing: observe())
    }

    /// Uses the observation just made by the caller in the same synchronous turn.
    func save(_ record: PendingEnrollment, token: String, replacing previous: Observation,
              completedEnrollmentID: String? = nil) throws {
        guard !previous.hasTemporaryHalf else { throw SaveRefusal.temporarilyUnreadable }
        if case .resumable = previous.state, !previous.isCompletedPredecessor(completedEnrollmentID) {
            throw SaveRefusal.resumableRequest
        }
        // Remove the predecessor file before changing the token slot. If a
        // write fails from here on, restore cannot pair that file with a new token.
        switch previous.file {
        case .absent: break
        default: try file.delete()
        }
        try tokens.store(token)
        try file.save(record)
    }

    /// Saves a request whose token is unchanged, such as a new poll time.
    func update(_ record: PendingEnrollment) throws {
        try file.save(record)
    }

    /// A read-only projection of the saved request and token.
    func load() -> (record: PendingEnrollment, token: String)? {
        guard case let .resumable(record, token) = observe().state else { return nil }
        return (record, token)
    }

    /// Reads both halves before classifying. A definitive failure can outrank
    /// a temporary read without making the uncertain half safe to delete.
    func observe() -> Observation {
        if readsTokenFirst {
            let token = tokens.observe()
            return Observation(file: file.observe(), token: token)
        }
        return Observation(file: file.observe(), token: tokens.observe())
    }

    func restore() -> State {
        let saved = observe()
        do {
            try clearUnusable(saved)
        } catch {
            Self.log.error("could not remove the unusable enrollment request")
        }
        return saved.state
    }

    func clearUnusable(_ saved: Observation) throws {
        if case .notResumable = saved.state, !saved.hasTemporaryHalf { try clear() }
    }

    /// Retries retirement only when both reads allow it. Never delete an
    /// unreadable file or a different request for a previously completed wait.
    func clearCompleted(_ enrollmentID: String, observed saved: Observation) throws {
        guard !saved.hasTemporaryHalf else { throw SaveRefusal.temporarilyUnreadable }
        guard saved.isCompletedPredecessor(enrollmentID) else { return }
        if case .readable = saved.file { try file.delete() }
        if case .absent = saved.token { return }
        try tokens.delete()
    }

    /// Removes the file first, for the same reason `save` writes the token
    /// first.
    func clear() throws {
        try file.delete()
        try tokens.delete()
    }

    static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "joining-enrollment")
}
