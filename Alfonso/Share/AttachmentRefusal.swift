enum ChatAttachmentFileLimit {
    static let maximumBytes = 2 * 1_024 * 1_024 * 1_024
}

enum AttachmentRefusal: Equatable, Sendable {
    case notSupported
    case wrongType(String)
    case tooLarge(limitBytes: Int)
    case tooMany(limit: Int)
    case allowanceFull(String)

    /// A byte count in the unit that keeps it meaningful.
    ///
    /// Whole megabytes read as "0 MB" for anything under a million bytes, which is a
    /// limit no file can satisfy and a sentence no reader can act on.
    static func describe(bytes: Int) -> String {
        bytes >= 1_000_000
            ? "\(bytes / 1_000_000) MB"
            : "\(max(1, bytes / 1_000)) KB"
    }

    var message: String {
        switch self {
        case .notSupported:
            return "This Fonso cannot receive files right now."
        case let .wrongType(mime):
            return "This Fonso cannot read \(mime) files."
        case let .tooLarge(limit):
            return "That file is too large to send. The limit is about "
                + "\(Self.describe(bytes: limit)) once encoded."
        case let .tooMany(limit):
            return "A message can carry \(limit) files. Remove one to add another."
        case let .allowanceFull(message):
            return message
        }
    }
}
