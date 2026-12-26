import Foundation

/// What one watch of `flow.overview_watch` has sent, applied frame by frame.
///
/// The first frame is a `snapshot` with the whole list. Later ones can be
/// `changes`: the rows that are new or differ, in full, the ids that are
/// `gone`, and `base`, the digest of the frame they build on. Every frame
/// names its own `digest`. The phone compares digests but never computes one.
/// A list too large to send comes as a `hint`, and is read instead.
///
/// It knows neither the connection nor the time.
struct FlowWatchState: Equatable, Sendable {
    /// What a frame asks for.
    enum Step: Equatable, Sendable {
        /// The list as it stands now, and the rows that the frame itself named.
        case show(FlowOverview, named: [FlowSummary])
        /// Something changed, but the frame doesn't say what: read the list.
        case readList
        /// A frame is missing, so the rest can't be applied. What is shown stays
        /// until the snapshot of a new watch.
        case openAnew
    }

    private struct Held: Equatable {
        let digest: String
        let overview: FlowOverview
    }

    /// Nil until a snapshot has come, and after a hint, because the list that
    /// the phone then reads has no digest that changes could build on.
    private var held: Held?

    /// Applies one frame. Throws for a frame that can't be read.
    mutating func receive(_ body: Data) throws -> Step {
        let decoder = JSONDecoder()
        let frame = try decoder.decode(Frame.self, from: body)
        switch frame.kind {
        case "snapshot":
            let snapshot = try decoder.decode(Snapshot.self, from: body)
            held = Held(digest: frame.digest, overview: snapshot.body)
            return .show(snapshot.body, named: snapshot.body.flows)
        case "changes":
            let changes = try decoder.decode(Changes.self, from: body)
            guard let before = held, before.digest == changes.base else {
                held = nil
                return .openAnew
            }
            // The frame's members are those of a list, so the changed rows read like one.
            let changed = try decoder.decode(FlowOverview.self, from: body)
            let overview = before.overview.applying(changed, gone: changes.gone)
            held = Held(digest: frame.digest, overview: overview)
            return .show(overview, named: changed.flows)
        case "hint":
            held = nil
            return .readList
        default:
            throw UnknownFrame(kind: frame.kind)
        }
    }

    struct UnknownFrame: Error { let kind: String }

    private struct Frame: Decodable {
        let kind: String
        let digest: String

        enum CodingKeys: String, CodingKey { case kind = "frame", digest }
    }

    private struct Snapshot: Decodable { let body: FlowOverview }

    private struct Changes: Decodable {
        let base: String
        let gone: [String]
    }
}
