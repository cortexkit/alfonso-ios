import Foundation
import OSLog
import SubcFed

/// IDs are local to a computer. A notice never loses its return address when
/// several computers' pages are merged on the phone.
struct NoticeKey: Hashable, Sendable, Identifiable {
    let computer: String
    let noticeID: Int64
    var id: Self { self }
}

struct UserNotice: Codable, Equatable, Sendable, Identifiable {
    struct Attachment: Codable, Equatable, Sendable {
        enum Kind: String, Sendable { case url, path, artifactID = "artifact_id" }
        let kind: Kind
        let value: String
        let title: String?
        let mime: String?

        private enum CodingKeys: String, CodingKey {
            case url, path, artifactID = "artifact_id", camelArtifactID = "artifactId", title, mime
        }

        init(from decoder: any Decoder) throws {
            func destination(_ value: String) throws -> String {
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                        debugDescription: "An attachment destination must not be empty"))
                }
                return value
            }
            if let string = try? decoder.singleValueContainer().decode(String.self) {
                let url = URL(string: string)
                kind = ["http", "https"].contains(url?.scheme?.lowercased() ?? "") && url?.host != nil
                    ? .url : string.hasPrefix("art_") ? .artifactID : .path
                value = try destination(string)
                title = nil
                mime = nil
                return
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            // FedManagementClient changes reply keys to artifactId. Also accept
            // artifact_id when decoding raw stored rows.
            let targets = [CodingKeys.url, .path, .artifactID, .camelArtifactID].filter { fields.contains($0) }
            guard targets.count == 1, let target = targets.first else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "An attachment needs exactly one destination"))
            }
            kind = target == .url ? .url : target == .path ? .path : .artifactID
            value = try destination(fields.decode(String.self, forKey: target))
            title = try fields.decodeIfPresent(String.self, forKey: .title)
            mime = try fields.decodeIfPresent(String.self, forKey: .mime)
        }

        func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            let key: CodingKeys = kind == .url ? .url : kind == .path ? .path : .artifactID
            try fields.encode(value, forKey: key)
            try fields.encodeIfPresent(title, forKey: .title)
            try fields.encodeIfPresent(mime, forKey: .mime)
        }
    }
    let id: Int64
    let senderKind: String
    let senderId: String
    let senderName: String
    let subjectAgentId: String?
    let key: String?
    var prefixLabel: String?
    var title: String
    var body: String?
    /// ``title`` and ``body`` as sentences with their values, from which they can be said in another language.
    var words: FedJSONValue?
    let attachments: [Attachment]?
    let requestedSeverity: String
    let severity: String
    let rateLimited: String
    var state: String
    var resolution: String?
    let muted: Bool
    let createdAt: Int64
    let updatedAt: Int64
    var readAt: Int64?
    let resolvedAt: Int64?
    private(set) var hasMessage = false

    private enum CodingKeys: String, CodingKey {
        case id, senderKind, senderId, senderName, subjectAgentId, key, prefixLabel, title, body, words, attachments
        case requestedSeverity, severity, rateLimited, state, resolution, muted, createdAt, updatedAt, readAt, resolvedAt
    }

    private enum MessageKey: String, CodingKey { case message }

    var isUnread: Bool { state == "unread" }
    var attributedAgentID: String? {
        switch senderKind {
        case "agent": senderId
        case "flow": subjectAgentId
        default: nil
        }
    }
    var prefix: String? { key.map { String($0.prefix { $0 != ":" }) } }
    var muteScopes: [NoticeMuteScope] {
        (prefix == nil ? [] : [.prefix]) + (["agent", "module"].contains(senderKind) ? [.sender] : [])
    }
}

extension UserNotice {
    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        // A message key marks a say notice. Its locator is not needed to display the row.
        let message = try decoder.container(keyedBy: MessageKey.self)
        hasMessage = try message.contains(.message) && !message.decodeNil(forKey: .message)
        id = try fields.decode(Int64.self, forKey: .id)
        senderKind = try fields.decode(String.self, forKey: .senderKind)
        senderId = try fields.decode(String.self, forKey: .senderId)
        senderName = try fields.decode(String.self, forKey: .senderName)
        subjectAgentId = try fields.decodeIfPresent(String.self, forKey: .subjectAgentId)
        key = try fields.decodeIfPresent(String.self, forKey: .key)
        prefixLabel = try fields.decodeIfPresent(String.self, forKey: .prefixLabel)
        title = try fields.decode(String.self, forKey: .title)
        body = try fields.decodeIfPresent(String.self, forKey: .body)
        // Without them the notice stays in the English that it came with.
        words = try? fields.decodeIfPresent(FedJSONValue.self, forKey: .words)
        attachments = try fields.decodeIfPresent([NoticeEntry<Attachment>].self, forKey: .attachments)?.compactMap(\.value)
        requestedSeverity = try fields.decode(String.self, forKey: .requestedSeverity)
        severity = try fields.decode(String.self, forKey: .severity)
        rateLimited = try fields.decode(String.self, forKey: .rateLimited)
        state = try fields.decode(String.self, forKey: .state)
        resolution = try fields.decodeIfPresent(String.self, forKey: .resolution)
        muted = try fields.decode(Bool.self, forKey: .muted)
        createdAt = try fields.decode(Int64.self, forKey: .createdAt)
        updatedAt = try fields.decode(Int64.self, forKey: .updatedAt)
        readAt = try fields.decodeIfPresent(Int64.self, forKey: .readAt)
        resolvedAt = try fields.decodeIfPresent(Int64.self, forKey: .resolvedAt)
    }
}

extension UserNotice {
    /// The notice in the app's language, with this phone's name for the computer that sent it (``NoticeText``).
    func said(by computer: String?, languages: [String] = Bundle.main.preferredLocalizations) -> UserNotice {
        struct Filed: Encodable { let title: String, body: String?, resolution: String?, words: FedJSONValue }
        guard let words, let filed = try? JSONEncoder().encode(Filed(title: title, body: body, resolution: resolution, words: words)),
              let text = NoticeText(filed, senderKind: senderKind, senderID: senderId, computer: computer, languages: languages) else { return self }
        var copy = self
        copy.title = text.title ?? title
        copy.body = text.body ?? body
        copy.resolution = text.resolution ?? resolution
        return copy
    }
}

// Each wrapper owns one array element, so a failed decode cannot consume the
// next row or attachment. Only the surrounding page's shape remains strict.
private struct NoticeEntry<Value: Decodable>: Decodable {
    let value: Value?
    private enum IDKey: String, CodingKey { case id }
    private static var log: Logger { Logger(subsystem: "Alfonso", category: "Notices") }

    init(from decoder: any Decoder) throws {
        do { value = try Value(from: decoder) }
        catch {
            value = nil
            if Value.self == UserNotice.self {
                if let fields = try? decoder.container(keyedBy: IDKey.self),
                   let id = try? fields.decode(Int64.self, forKey: .id) {
                    Self.log.debug("Skipping undecodable notice \(id).")
                } else {
                    Self.log.debug("Skipping an undecodable notice row.")
                }
            } else {
                Self.log.debug("Skipping an unrecognized notice attachment.")
            }
        }
    }
}

enum NoticeMuteScope: String, CaseIterable, Sendable { case prefix, sender }
enum NoticeMuteDuration: String, CaseIterable, Sendable {
    case day = "1d", week = "7d", forever
    var title: String {
        switch self { case .day: String(localized: .Notices.muteDay); case .week: String(localized: .Notices.muteWeek); case .forever: String(localized: .Notices.muteForever) }
    }
}

struct NoticeMute: Codable, Equatable, Sendable {
    let muteId: Int64
    let senderKind: String
    let senderId: String
    let senderName: String
    let prefix: String?
    let until: Int64?
    var prefixLabel: String? = nil
}

struct NoticePage: Codable, Equatable, Sendable {
    let notices: [UserNotice]
    let mutes: [NoticeMute]
    let nextCursor: String?
}

extension NoticePage {
    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        notices = try fields.decode([NoticeEntry<UserNotice>].self, forKey: .notices).compactMap(\.value)
        mutes = try fields.decode([NoticeMute].self, forKey: .mutes)
        nextCursor = try fields.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}

struct LocatedNotice: Identifiable, Equatable, Sendable {
    let id: NoticeKey
    var notice: UserNotice
}

struct LocatedNoticeMute: Identifiable, Equatable, Sendable {
    let computer: String
    let mute: NoticeMute
    var id: NoticeKey { NoticeKey(computer: computer, noticeID: mute.muteId) }
}

enum NoticeRequest: Sendable {
    case list(limit: Int? = nil, cursor: String? = nil)
    case read(Int64), dismiss(Int64)
    /// Every notice that last changed at this moment or before.
    case readAll(throughMs: Int64)
    case mute(Int64, NoticeMuteScope, NoticeMuteDuration)
    case unmute(Int64)
    case watch

    var operation: FedOperation {
        switch self {
        case .list: .noticeList
        case .read, .readAll: .noticeRead
        case .dismiss: .noticeDismiss
        case .mute: .noticeMute
        case .unmute: .noticeUnmute
        case .watch: .noticeWatch
        }
    }
    var params: [String: any Sendable] {
        switch self {
        case let .list(limit, cursor):
            var params: [String: any Sendable] = [:]
            if let limit { params["limit"] = limit }
            if let cursor { params["cursor"] = cursor }
            return params
        case let .read(id), let .dismiss(id): return ["noticeId": id]
        case let .readAll(moment): return ["throughMs": moment]
        case let .mute(id, scope, duration): return ["noticeId": id, "scope": scope.rawValue, "duration": duration.rawValue]
        case let .unmute(id): return ["muteId": id]
        case .watch: return [:]
        }
    }
}

/// The watch row is decoded to validate the contract, but never applied. It
/// has no ordering relationship to an in-flight list read.
struct UserNoticeWatchHint: Decodable {
    struct Change: Decodable { let row: NoticePage; let version: Int64? }
    let kind: String
    let changed: [Change]?
    var isValid: Bool { kind == "resync" || kind == "changes" }
}
