import Foundation
import Observation
import SignedKit
import SubcChatAskSupport

/// What a Fonso did with the documents of its question since the person last looked at them here: it answered their notes, or replaced a
/// document. The question's row in every list, the document's own row and the question's page say so.
///
/// The shared rules decide it (`ReviewNews`). This phone adds what only it knows: the version of each document that it opened last, and the
/// newest answer that each review has shown here (`ReviewViewedStore`).
@MainActor @Observable
final class AskReviewNews {
    struct Lines: Equatable {
        /// Answered notes on a document that the question doesn't have any more.
        struct Gone: Equatable {
            let review: String
            /// Whether the review can be opened with the document it is on.
            let opens: Bool
            let line: PermissionText
        }

        static let none = Lines()
        var row: PermissionText?
        /// By the artifact that stands in the question now.
        var documents: [String: PermissionText] = [:]
        var gone: Gone?
    }

    private static let openedKey = "asks.documentsOpenedAtMs"
    /// Of one computer. The oldest go first, and an old question at most says once more that its document was changed.
    private static let documentsKept = 300

    @ObservationIgnored private let viewed: ReviewViewedStore
    @ObservationIgnored private let settings: UserDefaults
    /// The computer that each question is on.
    @ObservationIgnored private var computers: [String: String] = [:]
    @ObservationIgnored private var said: [String: (question: ReviewNews.Question, lines: Lines)] = [:]
    /// Goes up when a document was opened, so that whatever shows a line asks again.
    private var openings = 0

    init(viewed: ReviewViewedStore, settings: UserDefaults) {
        self.viewed = viewed
        self.settings = settings
    }

    /// Takes the questions that wait now, with the computer that each one is on.
    func place(_ computers: [String: String]) {
        self.computers.merge(computers) { _, new in new }
        said = said.filter { computers[$0.key] != nil }
    }

    /// `computer` is the one that the question is on, or nil for the one that `place` has named.
    func lines(for ask: AskRequest, on computer: String? = nil, in directory: AgentCreatureDirectory = .shared,
               languages: [String] = Bundle.main.preferredLocalizations) -> Lines {
        _ = openings
        _ = viewed.answersShown
        let files = (ask.attachments ?? []).filter { $0.kind != AskAttachment.linkKind }
        let reviews = ask.reviews ?? []
        guard !reviews.isEmpty || files.contains(where: { !$0.earlierArtifactIDs.isEmpty }),
              let computer = computer ?? computers[ask.requestID] else { return .none }
        let opened = openedTimes(on: computer)
        let question = ReviewNews.Question(
            languages: languages, fonso: AskAsker.fonsoName(ask, in: directory) ?? "",
            files: files.compactMap { file in
                file.artifactID.map { artifact in
                    let last = ([artifact] + file.earlierArtifactIDs).filter { opened[$0] != nil }.max { opened[$0]! < opened[$1]! }
                    return .init(artifact: artifact, earlier: file.earlierArtifactIDs, lastOpened: last)
                }
            },
            reviews: reviews.map {
                .init(id: $0.id, file: $0.artifact, answeredAt: $0.lastAgentReplyAtMs,
                      seen: viewed.lastOpenedAtMs(computer: computer, review: $0.id))
            })
        if let held = said[ask.requestID], held.question == question { return held.lines }
        let lines = Self.lines(question)
        said[ask.requestID] = (question, lines)
        return lines
    }

    private static func lines(_ question: ReviewNews.Question) -> Lines {
        guard let read = ReviewNews.lines(question) else { return .none }
        let says = PermissionSays(now: Date())
        return Lines(
            row: read.card.map { says($0) },
            documents: Dictionary(read.files.map { ($0.artifact, says($0.line)) }, uniquingKeysWith: { first, _ in first }),
            gone: read.gone.map { .init(review: $0.review, opens: $0.opens, line: says($0.line)) })
    }

    /// The person has this version of a document in front of them.
    func opened(artifact: String, on computer: String, at date: Date = Date()) {
        var all = settings.dictionary(forKey: Self.openedKey) as? [String: [String: Any]] ?? [:]
        var times = openedTimes(on: computer)
        if let held = times[artifact], held == times.values.max() { return }
        times[artifact] = Int64(date.timeIntervalSince1970 * 1_000)
        if times.count > Self.documentsKept {
            times = Dictionary(uniqueKeysWithValues: times.sorted { $0.value > $1.value }.prefix(Self.documentsKept).map { ($0.key, $0.value) })
        }
        all[computer] = times.mapValues { NSNumber(value: $0) }
        settings.set(all, forKey: Self.openedKey)
        openings += 1
    }

    /// The person had the question open, which is all they can do for a review that doesn't name its document.
    func leftQuestion(_ ask: AskRequest, on computer: String) {
        for review in ask.reviews ?? [] where review.artifact == nil {
            if let answered = review.lastAgentReplyAtMs { viewed.markOpened(computer: computer, review: review.id, atMs: answered) }
        }
    }

    private func openedTimes(on computer: String) -> [String: Int64] {
        let all = settings.dictionary(forKey: Self.openedKey) as? [String: [String: Any]]
        return (all?[computer] ?? [:]).compactMapValues { ($0 as? NSNumber)?.int64Value }
    }
}
