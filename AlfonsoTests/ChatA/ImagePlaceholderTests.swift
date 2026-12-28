import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Holding a picture's place before its pixels arrive.
///
/// The property that matters is that the row does not change height when the
/// picture lands, because the transcript computes every row's height before
/// insertion and forbids the cell to revise it — a placeholder that measures
/// differently from the image it stands in for would draw over its neighbours.
@MainActor
struct ImagePlaceholderTests {

    private func imageData(width: Int, height: Int) -> Data {
        let size = CGSize(width: width, height: height)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func turn(files: [AgentMessageFile]) -> AgentTranscriptMessage {
        AgentTranscriptMessage(
            ordinal: 7, role: "user", text: "", blockSummaries: [],
            files: files, createdAtMs: 1_770_000_000_000)
    }

    private func imageFile(width: Int?, height: Int?) -> AgentMessageFile {
        AgentMessageFile(
            mime: "image/png", filename: "shot.png", byteCount: 4096,
            partIndex: 0, width: width, height: height)
    }

    /// THE POINT OF THE CHANGE: the reserved row and the filled row measure the
    /// same. Anything else reintroduces the resize this removes.
    @Test func theRowKeepsItsHeightWhenThePictureArrives() {
        let width: CGFloat = 390
        let reserved = turn(files: [imageFile(width: 1200, height: 800)])

        var landed = reserved
        landed.files[0].thumbnail = imageData(width: 1200, height: 800)

        let before = TranscriptRowView.height(entry: .turn(reserved), width: width)
        let after = TranscriptRowView.height(entry: .turn(landed), width: width)

        #expect(before == after, "the row resizes at the moment the picture lands")
        // Non-vacuous: a reserved row must actually be tall enough to hold a
        // picture, or the two could agree at some trivial height.
        #expect(before > TranscriptRowView.fileLineHeight)
    }

    /// A held place is drawn INSTEAD of the file's name, never beside it.
    @Test func aReservedFileIsNotAlsoNamed() {
        let message = turn(files: [imageFile(width: 640, height: 480)])
        #expect(TranscriptRowView.showsDescriptions(for: message) == false)
        #expect(TranscriptRowView.previewSlots(for: message).count == 1)
    }

    /// Without dimensions, nothing changes: today's named-file row.
    @Test func aFileWithoutDimensionsKeepsItsName() {
        let message = turn(files: [imageFile(width: nil, height: nil)])
        #expect(TranscriptRowView.showsDescriptions(for: message))
        #expect(TranscriptRowView.previewSlots(for: message).isEmpty)
    }

    /// Zero and negative are outside the contract, which is exactly why they are
    /// refused: a producer fault must degrade to the named file rather than to a
    /// row of no height that swallows its own content.
    @Test func unusableDimensionsFallBackRatherThanReserving() {
        for (w, h) in [(0, 480), (640, 0), (-1, 480), (640, -1)] {
            let message = turn(files: [imageFile(width: w, height: h)])
            #expect(
                TranscriptRowView.previewSlots(for: message).isEmpty,
                "\(w)x\(h) reserved a place it cannot describe")
            #expect(TranscriptRowView.showsDescriptions(for: message))
        }
    }

    /// A reserved place keeps the picture's proportions, bounded the same way a
    /// landed picture is — taken from the shared layout rather than restated.
    @Test func aReservedPlaceKeepsTheImagesProportions() throws {
        let message = turn(files: [imageFile(width: 1200, height: 600)])
        let slots = TranscriptRowView.previewSlots(for: message)
        let layout = try #require(
            TranscriptRowView.previewLayout(for: slots.map(\.size), width: 358))
        let size = try #require(layout.itemSizes.first)

        #expect(size.width == TranscriptRowView.singlePreviewMaxSide)
        #expect(size.height == TranscriptRowView.singlePreviewMaxSide / 2)
    }

    /// Several pictures are square tiles, so their placeholders need no
    /// dimensions at all — the case that asks nothing of the producer.
    @Test func severalPicturesReserveTilesWithoutDimensions() throws {
        let message = turn(files: [
            imageFile(width: 4000, height: 3000),
            imageFile(width: 100, height: 900),
        ])
        let slots = TranscriptRowView.previewSlots(for: message)
        let layout = try #require(
            TranscriptRowView.previewLayout(for: slots.map(\.size), width: 358))

        #expect(layout.itemSizes.count == 2)
        #expect(layout.itemSizes.allSatisfy { $0.width == $0.height })
        #expect(layout.itemSizes[0] == layout.itemSizes[1])
    }

    /// A turn that has begun to be served shows its real pictures and NAMES the
    /// rest: a picture beside a placeholder of another shape reads as a broken
    /// layout, where a picture beside a named file reads as one still arriving.
    @Test func aPartlyServedTurnNamesTheFilesStillMissing() {
        var message = turn(files: [
            imageFile(width: 1200, height: 800),
            imageFile(width: 640, height: 480),
        ])
        message.files[0].thumbnail = imageData(width: 120, height: 80)

        #expect(TranscriptRowView.previewSlots(for: message).count == 1)
        #expect(TranscriptRowView.describedFiles(for: message).count == 1)
    }

    /// A held place says so out loud, because "image attachment" over an empty
    /// rectangle describes something the reader cannot reach yet.
    @Test func aHeldPlaceAnnouncesItself() {
        #expect(TranscriptRowView.previewLabel(index: 0, count: 1, loaded: false)
            .localizedCaseInsensitiveContains("loading"))
        #expect(TranscriptRowView.previewLabel(index: 0, count: 1, loaded: true)
            .localizedCaseInsensitiveContains("loading") == false)
        #expect(TranscriptRowView.previewLabel(index: 1, count: 3, loaded: false)
            .contains("2 of 3"))
    }
}
