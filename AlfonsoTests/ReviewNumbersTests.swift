import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Where a note's number stands, what its thread says first, and how the list
/// groups notes, each checked on the drawn page.
@MainActor @Suite(.serialized)
struct ReviewNumbersTests {
    private static let rail = "The rail is on the harbour side"
    private static let masts = "The stone lookout looks back over the masts"

    /// A reader's model over notes the computer already has.
    static func model(_ notes: [ReviewNote], drafts: [ReviewNoteDraft] = [], file: String = HarbourWalk.text,
                      name: String = "handout.md") async throws -> ReviewReaderModel {
        let path = "/srv/harbour-walk/\(name)"
        let review = HarbourWalk.review(notes, subject: .file(path: path, sha256: HarbourWalk.sha(file)))
        let computer = NotesComputer(reviews: [review])
        let services = try NotesPhone().start(computer)
        try services.reads?.save(review: review, cursor: "c", at: ReviewLocation(computer: HarbourWalk.computer, review: review.id))
        let model = ReviewReaderModel(path: path, file: file, sha256: HarbourWalk.sha(file), computerID: HarbourWalk.computer,
                                      target: HarbourWalk.agent, client: computer, services: services)
        await model.open()
        for draft in drafts { try model.save(draft) }
        return model
    }

    /// The notes' surface inside a document's page.
    static func reader(in page: UIViewController) -> ReviewReaderSurface? {
        page as? ReviewReaderSurface ?? page.children.lazy.compactMap(reader).first
    }

    static func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }

    private func reader(_ notes: [ReviewNote], file: String = HarbourWalk.text, source: Bool = false,
                        _ check: @MainActor (UIWindow, ReviewReaderSurface, [ReviewNoteDot]) async throws -> Void) async throws {
        let model = try await Self.model(notes, file: file)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let reader = ReviewReaderSurface(model: model, source: source)
        try await AppearanceProbe.withWindow(in: scene, make: { reader }) { window, _ in
            var dots: [ReviewNoteDot] = []
            try await ReviewVectors.waitUntil {
                window.layoutIfNeeded()
                dots = Self.views(reader.view).compactMap { $0 as? ReviewNoteDot }
                return dots.count == notes.count && model.phase == .ready
            }
            dots.sort { ($0.accessibilityLabel ?? "") < ($1.accessibilityLabel ?? "") }
            try await check(window, reader, dots)
        }
    }

    /// The line `words` begin on, in the window, as the system would draw a
    /// selection over them.
    private func line(of words: String, in reader: UIView, window: UIWindow) throws -> CGRect {
        let text = try #require(Self.views(reader).compactMap { $0 as? ReviewSelectionTextView }.first { $0.text.contains(words) })
        let range = (text.text as NSString).range(of: words)
        let start = try #require(text.position(from: text.beginningOfDocument, offset: range.location))
        let end = try #require(text.position(from: start, offset: range.length))
        let selection = try #require(text.textRange(from: start, to: end))
        let first = try #require(text.selectionRects(for: selection).map(\.rect).filter { $0.width > 0 }.min { $0.minY < $1.minY })
        return text.convert(first, to: window)
    }

    private func middle(_ dot: UIView, in window: UIWindow) -> CGPoint {
        dot.convert(CGPoint(x: dot.bounds.midX, y: dot.bounds.midY), to: window)
    }

    @Test func aNumberStandsBesideTheLineItsPassageBeginsOn() async throws {
        let notes = try [HarbourWalk.note("n1", on: "The upper path follows", "Has it steps?"),
                         HarbourWalk.note("n2", on: Self.rail, "Is it on the right side?"),
                         HarbourWalk.note("n3", on: "from April to October", "Also in March?")]
        try await reader(notes) { window, reader, dots in
            for (dot, words) in zip(dots, ["The upper path follows", Self.rail, "from April to October"]) {
                let line = try line(of: words, in: reader.view, window: window)
                #expect(abs(middle(dot, in: window).y - line.midY) < 4, "\(words) is at \(line), its number at \(middle(dot, in: window))")
                #expect(dot.bounds.size == CGSize(width: 16, height: 16))
            }
        }
    }

    /// The second of two numbers on a paragraph's last line reaches below the
    /// paragraph, and still opens its note.
    @Test func twoNumbersOnOneLineStackAndBothTakeATap() async throws {
        let notes = try [HarbourWalk.note("n1", on: Self.rail, "Is it on the right side?"),
                         HarbourWalk.note("n2", on: "rail is on the harbour side", "Which side is that?")]
        try await reader(notes) { window, reader, dots in
            try #require(dots.count == 2)
            #expect(middle(dots[1], in: window).y - middle(dots[0], in: window).y == 20)
            for dot in dots {
                let hit = window.hitTest(middle(dot, in: window), with: nil)
                #expect(hit === dot, "\(dot.accessibilityLabel ?? "") is covered by \(String(describing: hit))")
            }
            dots[1].sendActions(for: .touchUpInside)
            let thread = try #require(reader.presentedViewController as? ReviewNoteThread)
            try await ReviewVectors.waitUntil { thread.view.window != nil && thread.transitionCoordinator == nil }
            #expect(Self.words(in: thread.view).contains("Which side is that?"))
        }
    }

    /// The words a view draws, in the order they stand on it.
    static func words(in view: UIView) -> [String] {
        views(view).compactMap { item -> (String, CGFloat)? in
            let text = (item as? UILabel)?.text ?? (item as? UITextView).flatMap { $0.isEditable ? nil : $0.text }
            return text.map { ($0, item.convert(item.bounds, to: view).minY) }
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private func laidOut(_ sheet: UIViewController) -> [String] {
        sheet.loadViewIfNeeded()
        sheet.view.frame = CGRect(x: 0, y: 0, width: 402, height: 2_000)
        sheet.view.layoutIfNeeded()
        return Self.words(in: sheet.view)
    }

    @Test func aThreadSaysItsStateOnceAboveTheFirstWords() async throws {
        let juniper = ReviewAuthor(kind: "agent", id: HarbourWalk.agent.agentID)
        let answered = try HarbourWalk.note("n1", on: Self.rail, "Is the rail on the right side?",
                                            replies: [(juniper, "Walking down, it is on your left.")])
        let done = try HarbourWalk.note("n2", on: Self.masts, "Name what you can see.", state: .done)
        let model = try await Self.model([answered, done])

        let hint = "Answers and marks go with the next “Send to Juniper”."
        let open = laidOut(ReviewNoteThread(model: model, noteID: "n1", close: {}))
        #expect(open.filter { [Self.rail, "Open · 1 answer", answered.text, "Walking down, it is on your left.", hint].contains($0) }
                == [Self.rail, "Open · 1 answer", answered.text, "Walking down, it is on your left.", hint])
        #expect(open.filter { $0.hasPrefix("Open") }.count == 1)
        #expect(laidOut(ReviewNoteThread(model: model, noteID: "n2", close: {})).contains("Done"))

        model.setState(of: answered, to: .done)
        model.goesWithAnswer = true
        let waiting = laidOut(ReviewNoteThread(model: model, noteID: "n1", close: {}))
        let state = try #require(waiting.firstIndex(of: "Done · not sent"))
        #expect(state < (try #require(waiting.firstIndex(of: answered.text))))
        #expect(waiting.contains("Undo") && !waiting.contains { $0.hasPrefix("Open") })
        #expect(waiting.last == "Answers and marks go with your answer or “Send to Juniper”.")
    }

    @Test func notesOnATextThatIsGoneStandInAGroupAtTheEnd() async throws {
        let earlier = HarbourWalk.text + "\n\n" + HarbourWalk.removed
        let notes = try [HarbourWalk.note("n1", on: HarbourWalk.removed, in: earlier, "Can people cycle through here?"),
                         HarbourWalk.note("n2", on: Self.rail, "Is it on the right side?")]
        let new = ReviewNoteDraft(kind: .comment, anchor: try HarbourWalk.anchor("The upper path"), text: "Say it has no steps.")
        let list = ReviewNotesList(model: try await Self.model(notes, drafts: [new]), openMark: { _ in }, close: {})
        let words = laidOut(list)
        let order = ["Say it has no steps.", "Is it on the right side?", "Not in this version", "Can people cycle through here?"]
        #expect(words.compactMap { word in order.first { $0.caseInsensitiveCompare(word) == .orderedSame } } == order, "\(words)")
        #expect(!words.contains { $0.contains("passage changed") })
    }

    @Test func aTapOnANumberInAPagesSourceOpensTheNote() async throws {
        let words = "The upper path has no steps"
        let note = try HarbourWalk.note("n1", on: words, in: HarbourWalk.page, "It has three.")
        // A line much wider than the screen, so the text moves sideways.
        let wide = HarbourWalk.page + "\n<!-- " + String(repeating: "tide ", count: 80) + "-->\n"
        for file in [HarbourWalk.page, wide] {
            try await reader([note], file: file, source: true) { window, reader, dots in
                let dot = try #require(dots.first)
                let line = try line(of: words, in: reader.view, window: window)
                #expect(abs(middle(dot, in: window).y - line.midY) < 3)
                #expect(dot.convert(dot.bounds, to: window).minX == 2, "the number isn't at the screen's edge")
                #expect(window.hitTest(middle(dot, in: window), with: nil) === dot)
                dot.sendActions(for: .touchUpInside)
                let thread = try #require(reader.presentedViewController as? ReviewNoteThread)
                try await ReviewVectors.waitUntil { thread.view.window != nil && thread.transitionCoordinator == nil }
                #expect(Self.words(in: thread.view).contains("It has three."))
            }
        }
    }
}
