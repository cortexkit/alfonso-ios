import Foundation

/// A file the agent's page referenced but prefrontal left out of the bundle, with
/// prefrontal's reason. These paths are kept to tell the reader what is missing and
/// are never used to find or fetch a file: they may be remote addresses or
/// paths outside the page's folder, which is often why they were left out.
struct PageOmission: Equatable, Sendable {
    let path: String
    let reason: Reason

    /// Prefrontal's reason, kept open: a reason this build doesn't know is kept as
    /// sent and reads as "left out".
    enum Reason: Equatable, Sendable {
        case denied
        case missing
        case notInAttachment
        case notRelative
        case overFileLimit
        case overTotalLimit
        case overCountLimit
        case depthLimit
        case deadline
        case remote
        /// A listed artifact's page (`page.bundle {artifact}`) was sealed
        /// alone because the file it was published from is unknown or can no
        /// longer be read.
        case sourceMissing
        /// That file no longer holds the bytes the artifact was published
        /// with.
        case sourceChanged
        /// The agent that owns the artifact has no live session, or nothing
        /// can read its files right now.
        case sourceUnavailable
        case other(String)

        init(_ code: String) {
            switch code {
            case "denied": self = .denied
            case "missing": self = .missing
            case "not_in_attachment": self = .notInAttachment
            case "not_relative": self = .notRelative
            case "over_file_limit": self = .overFileLimit
            case "over_total_limit": self = .overTotalLimit
            case "over_count_limit": self = .overCountLimit
            case "depth_limit": self = .depthLimit
            case "deadline": self = .deadline
            case "remote": self = .remote
            case "source_missing": self = .sourceMissing
            case "source_changed": self = .sourceChanged
            case "source_unavailable": self = .sourceUnavailable
            default: self = .other(code)
            }
        }

        /// The reason exactly as prefrontal sent it.
        var code: String {
            switch self {
            case .denied: "denied"
            case .missing: "missing"
            case .notInAttachment: "not_in_attachment"
            case .notRelative: "not_relative"
            case .overFileLimit: "over_file_limit"
            case .overTotalLimit: "over_total_limit"
            case .overCountLimit: "over_count_limit"
            case .depthLimit: "depth_limit"
            case .deadline: "deadline"
            case .remote: "remote"
            case .sourceMissing: "source_missing"
            case .sourceChanged: "source_changed"
            case .sourceUnavailable: "source_unavailable"
            case let .other(code): code
            }
        }

        /// A short phrase for the reader saying why the file is missing from
        /// the page. Never prefrontal's code. A remote file is named only on a page
        /// without network (`PageManifest.omissionsToShow`), so its phrase
        /// says the page can't reach it.
        var phrase: String {
            switch self {
            case .denied: String(localized: .Pages.leftDenied)
            case .missing: String(localized: .Pages.leftMissing)
            case .notInAttachment: String(localized: .Pages.leftNotAttached)
            case .notRelative: String(localized: .Pages.leftNotInFolder)
            case .overFileLimit: String(localized: .Pages.leftTooLarge)
            case .overTotalLimit: String(localized: .Pages.leftPageTooLarge)
            case .overCountLimit: String(localized: .Pages.leftTooMany)
            case .depthLimit: String(localized: .Pages.leftTooDeep)
            case .deadline: String(localized: .Pages.leftTooLong)
            case .remote: String(localized: .Pages.leftRemote)
            case .sourceMissing: String(localized: .Pages.leftSourceMissing)
            case .sourceChanged: String(localized: .Pages.leftSourceChanged)
            case .sourceUnavailable: String(localized: .Pages.leftSourceUnread)
            case .other: String(localized: .Pages.leftOther)
            }
        }
    }

    /// Decodes one `{path, reason}` entry, or nil when either is missing or
    /// not a string.
    init?(json: Any) {
        guard let object = json as? [String: Any],
              let path = object["path"] as? String,
              let reason = object["reason"] as? String
        else { return nil }
        self.path = path
        self.reason = Reason(reason)
    }

    init(path: String, reason: Reason) {
        self.path = path
        self.reason = reason
    }
}

/// The sealed list of files an agent's page may load, read from the manifest
/// artifact prefrontal wrote for `page.bundle`. The page's own files are served from
/// this alone: a request on the page's scheme for a path the manifest doesn't
/// list gets an empty 404. After `page.bundle` selects a file or question
/// attachment, the phone reads the page's files only as the artifacts the
/// manifest names, never by path.
///
/// Decoded strictly: unknown fields are ignored, but a known field of the wrong
/// type refuses the whole manifest. The phone's own caps are then enforced on
/// top of prefrontal's, and a manifest over any cap, or with any path the page path
/// rule refuses, is refused whole rather than trimmed.
struct PageManifest: Equatable, Sendable {
    struct File: Equatable, Sendable {
        let artifact: String
        let sha256: String
        let size: Int
        let mime: String
    }

    /// The manifest key of the page itself.
    let entry: String
    /// Every file the page may load, keyed by its path's exact UTF-8 bytes.
    ///
    /// Keyed by bytes rather than by `String` because Swift compares and
    /// hashes strings by canonical equivalence: a `String` key would let a
    /// decomposed spelling of a path (NFD) find the file listed under its
    /// composed spelling (NFC), which is Unicode normalization by the back
    /// door. The lookup must be an exact match.
    private let filesByPath: [Data: File]
    let omitted: [PageOmission]
    /// Prefrontal's report on whether the agent has network access, kept as sent.
    let network: String
    let agent: String
    /// The agent session whose file access read the page.
    let session: PageSession
    let createdAtMs: Int

    /// The file listed under exactly `key`, byte for byte.
    func file(atKey key: String) -> File? {
        filesByPath[Data(key.utf8)]
    }

    /// The file a parsed request path names.
    func file(at path: PagePath) -> File? {
        file(atKey: path.key)
    }

    var fileCount: Int { filesByPath.count }

    /// Every listed path, in no particular order.
    var paths: [String] {
        filesByPath.keys.map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: The phone's caps

    static let maximumFiles = 64
    static let maximumFileBytes = 8 * 1_048_576
    static let maximumTotalBytes = 20 * 1_048_576

    /// Whether the page may use the network. Prefrontal reports `yes`, `no` or
    /// `unknown` for the agent; the phone allows network for `yes` and
    /// `unknown`, the same rule it applies to the agent's other content, and
    /// treats every other value, including one this build doesn't know, as no
    /// network.
    var allowsNetwork: Bool { network == "yes" || network == "unknown" }

    /// The omissions to tell the reader about. A `remote` omission is an
    /// address on the web, which the bundle never holds: on a page allowed
    /// the network the web view loads it from the web, so it isn't missing
    /// and isn't named. On a page without network it is named, as a file the
    /// page can't reach.
    var omissionsToShow: [PageOmission] {
        guard allowsNetwork else { return omitted }
        return omitted.filter { $0.reason != .remote }
    }

    /// Why a manifest was refused. None of these is shown to the reader as
    /// is; the page simply can't be opened.
    enum Refusal: Error, Equatable, Sendable {
        case notJSON
        case missingField(String)
        case wrongType(String)
        case tooManyFiles(Int)
        case fileTooLarge(String)
        case totalTooLarge(Int)
        case entryNotListed
        case badPath(String)
        case badFile(String)
        /// The manifest names a different entry from the one `page.bundle`
        /// replied with.
        case entryMismatch
    }

    /// Decodes and checks a manifest's bytes.
    static func decode(_ data: Data) throws -> PageManifest {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Refusal.notJSON
        }
        let entry: String = try field(root, "entry")
        // Kept as an NSDictionary: bridging to a Swift dictionary keyed by
        // String would merge two keys that differ only in normalization.
        let rawFiles: NSDictionary = try field(root, "files")
        let rawOmitted: [Any] = try field(root, "omitted")
        let network: String = try field(root, "network")
        let agent: String = try field(root, "agent")
        // `session` is `{harness, session}`: the harness and the session id
        // of the agent session the page was read under.
        let rawSession: [String: Any] = try field(root, "session")
        let session = try PageSession(
            harness: field(rawSession, "harness", named: "session.harness"),
            session: field(rawSession, "session", named: "session.session"))
        let createdAtMs = try integer(root, "created_at_ms")

        guard rawFiles.count <= maximumFiles else { throw Refusal.tooManyFiles(rawFiles.count) }

        var files: [Data: File] = [:]
        var total = 0
        for (rawKey, value) in rawFiles {
            guard let key = rawKey as? String else { throw Refusal.wrongType("files") }
            guard PagePath(manifestKey: key) != nil else { throw Refusal.badPath(key) }
            guard let object = value as? [String: Any] else { throw Refusal.wrongType("files.\(key)") }
            let file = try File(
                artifact: field(object, "artifact"),
                sha256: field(object, "sha256"),
                size: integer(object, "size"),
                mime: field(object, "mime"))
            guard isArtifactID(file.artifact), isLowercaseSHA256(file.sha256), isHeaderSafe(file.mime),
                  file.size >= 0
            else { throw Refusal.badFile(key) }
            guard file.size <= maximumFileBytes else { throw Refusal.fileTooLarge(key) }
            total += file.size
            guard total <= maximumTotalBytes else { throw Refusal.totalTooLarge(total) }
            files[Data(key.utf8)] = file
        }
        guard files[Data(entry.utf8)] != nil else { throw Refusal.entryNotListed }

        let omitted = try rawOmitted.map { value in
            guard let omission = PageOmission(json: value) else { throw Refusal.wrongType("omitted") }
            return omission
        }
        return PageManifest(
            entry: entry, filesByPath: files, omitted: omitted, network: network,
            agent: agent, session: session, createdAtMs: createdAtMs)
    }

    /// Reads the manifest artifact `page.bundle` named, through the artifact
    /// range reads, which check the bytes against the artifact's sealed
    /// checksum, then decodes it and checks it names the same entry as the
    /// reply did.
    static func load(_ reply: PageBundleReply, client: any ManagementClient) async throws -> PageManifest {
        let file = try await ArtifactRangeReader.read(.artifact(reply.bundle), client: client)
        let manifest = try decode(file.data)
        guard manifest.entry == reply.entry else { throw Refusal.entryMismatch }
        return manifest
    }

    // MARK: Field readers

    /// The field `key` of `object`; `name` is how a refusal names it, for a
    /// field nested in another.
    private static func field<T>(_ object: [String: Any], _ key: String, named name: String? = nil) throws -> T {
        guard let value = object[key] else { throw Refusal.missingField(name ?? key) }
        guard let typed = value as? T else { throw Refusal.wrongType(name ?? key) }
        return typed
    }

    /// An integer field. JSONSerialization hands back NSNumber, which would
    /// also cast a boolean or a fraction to Int; both are refused here.
    private static func integer(_ object: [String: Any], _ name: String) throws -> Int {
        guard let value = object[name] else { throw Refusal.missingField(name) }
        guard let number = value as? NSNumber, !isBoolean(number),
              let integer = Int(exactly: number.doubleValue)
        else { throw Refusal.wrongType(name) }
        return integer
    }

    private static func isBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func isLowercaseSHA256(_ text: String) -> Bool {
        text.utf8.count == 64
            && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// An artifact id is sent back to prefrontal as an address, so it must be a
    /// plain, non-empty token.
    static func isArtifactID(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 256
            && text.unicodeScalars.allSatisfy { $0.isASCII && $0.properties.generalCategory != .control && $0 != " " }
    }

    /// The mime type becomes a response header, so it must be non-empty and
    /// free of control characters, which could split the header.
    static func isHeaderSafe(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 255
            && text.unicodeScalars.allSatisfy { $0.isASCII && $0.properties.generalCategory != .control }
    }
}
