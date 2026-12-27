enum ChatAttachmentFileLimit {
    static let maximumBytes = 2 * 1_024 * 1_024 * 1_024
}

enum AttachmentRefusal: Equatable, Sendable {
    case notSupported
    case wrongType(String)
    case tooLarge(limitBytes: Int)
    case tooMany(limit: Int)
    case allowanceFull(String)
}
