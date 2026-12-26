/// A notice from one of the prefrontal service's list watches: pending asks
/// (`ask.watch_pending_for_user`), board versions (`board.versions_watch`),
/// the Rooms list (`rooms.watch_for_user`) and an open room's posts
/// (`rooms.posts_watch`).
///
/// A `changes` notice carries the rows that changed. A `resync` notice says the
/// watch couldn't resume, so the whole list has to be read; a watch opened
/// without a cursor starts with one. The board versions watch instead starts
/// with a `changes` notice listing every board. The phone treats any of them
/// as a hint and reads again, never applying the rows a notice carries, so
/// only the kind is decoded.
struct CoreListWatchNotice: Decodable, Equatable {
    static let changes = "changes"
    static let resync = "resync"

    let kind: String

    /// Whether the phone knows this kind. A notice of any other kind closes
    /// the watch, and its reader polls until the watch's next retry.
    var isKnown: Bool { kind == Self.changes || kind == Self.resync }
}
