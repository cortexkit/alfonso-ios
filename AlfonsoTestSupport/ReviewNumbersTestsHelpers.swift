import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ReviewNumbersTestsHelpers {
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
}
