#if DEBUG
import UIKit

@MainActor
final class ReviewsLaunchFixture: UIViewController {
    static let argument = "-reviews-profile-fixture"
    static let heading = "Harbour survey"
    private let sampleCount: Int
    private var started = false

    init(arguments: [String]) {
        sampleCount = arguments.contains("-reviews-profile-first-open") ? 1
            : arguments.contains("-reviews-profile-repeat-opens") ? 6 : 5
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await measure(in: window) }
    }

    private func measure(in window: UIWindow) async {
        let output = URL.documentsDirectory.appendingPathComponent("reviews-profile.txt")
        var lines: [String] = []
        func writeReport() {
            let report = lines.joined(separator: "\n")
            do {
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try report.write(to: output, atomically: true, encoding: .utf8)
            } catch {
                print("Couldn't write the review profile: \(error)")
            }
        }
        do {
            for index in 1...sampleCount {
                let model = try Self.model()
                let result = try await ScreenOpenProbe.measure(in: window, contentLabel: "100 open notes") {
                    let reader = ReviewReaderSurface(model: model, source: false)
                    reader.modalPresentationStyle = .fullScreen
                    present(reader, animated: false)
                }
                lines.append("reviews open \(index): content \(result.contentShows * 1_000) ms; longest iteration \(result.longestIteration * 1_000) ms")
                writeReport()
                await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
                    dismiss(animated: false) { finished.resume() }
                }
            }
        } catch {
            lines.append("\(error)\nVisible labels: \(WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(12))")
            writeReport()
        }
    }

    static func model() throws -> ReviewReaderModel {
        try fixture(automaticallyReadsReview: true).model
    }

    static func fixture(automaticallyReadsReview: Bool) throws -> (model: ReviewReaderModel, review: DocumentReview) {
        let lead = "# \(heading)\n\n"
        let text = lead + String((1...800).map { "Harbour survey section \($0). The lights and the charts must agree.\n\n" }.joined().prefix(60_000 - lead.utf8.count))
            .padding(toLength: 60_000 - lead.utf8.count, withPad: " ", startingAt: 0)
        let path = "/fixture/harbour.md"
        let sha = String(repeating: "a", count: 64)
        let subject = ReviewSubject.file(path: path, sha256: sha)
        let author = ReviewAuthor(kind: "user", id: nil)
        let rounds = (1...20).map { index in
            ReviewRound(number: index, version: String(format: "%064d", index), sender: author,
                createdAtMs: .milliseconds(1_793_400_000_000 + Int64(index) * 60_000),
                sendId: "round-\(index)", hasSnapshot: false, delivery: nil)
        }
        let time = ReviewTime.milliseconds(1_793_400_000_000)
        let notes = try (1...100).map { index in
            let passage = "Harbour survey section \(index)."
            guard let range = text.range(of: passage) else { throw MarkdownAnchorError.invalidByteRange }
            let offset = text[..<range.lowerBound].utf8.count
            let anchor = try ReviewAnchor(file: MarkdownAnchor.make(file: text, byteRange: offset..<(offset + passage.utf8.count)))
            return ReviewNote(id: "note-\(index)", clientNoteId: nil, round: (index - 1) / 5 + 1,
                author: author, kind: .comment, anchor: anchor, text: "Confirm section \(index).",
                replacement: nil, severity: nil, attachments: [], state: .open, createdAtMs: time, replies: [])
        }
        let review = DocumentReview(id: "rv_fixture", agentId: "ada", askId: nil, subject: subject,
            openedBy: author, createdAtMs: time, updatedAtMs: time, rounds: rounds, notes: notes)
        let summary = ReviewSummary(id: review.id, agentId: review.agentId, askId: nil, subject: subject,
            createdAtMs: time, updatedAtMs: time, rounds: rounds.count, notes: notes.count, openNotes: notes.count)
        let client = try ReviewsFixtureComputer(review: automaticallyReadsReview ? review : nil, summary: summary)
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let services = ReviewServices(drafts: try ReviewDraftStore(url: folder.appendingPathComponent("drafts.json")),
            reads: try ReviewReadStore(url: folder.appendingPathComponent("reads.json")))
        let model = ReviewReaderModel(path: path, file: text, sha256: sha, computerID: "reviews-fixture",
             target: ReviewTarget(agentID: "ada", agentName: "Ada"), client: client, computerName: "Studio", services: services)
        return (model, review)
    }
}

private struct ReviewsFixtureComputer: ManagementClient {
    let computerID: String? = "reviews-fixture"
    let get: Data?
    let list: Data
    let watch: Data

    init(review: DocumentReview?, summary: ReviewSummary) throws {
        get = try review.map { try JSONEncoder().encode($0) }
        list = try JSONEncoder().encode(["reviews": [summary]])
        watch = try JSONEncoder().encode(ReviewWatchPage(review: summary.id, cursor: "fixture", events: [], more: false))
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.reviewGet.rawValue:
            guard let get else { throw CancellationError() }
            return get
        case FedOperation.reviewList.rawValue: return list
        case FedOperation.reviewWatch.rawValue: return watch
        default: throw URLError(.unsupportedURL)
        }
    }
}
#endif
