import Foundation
import Testing
import UIKit
@testable import Alfonso

/// As the home screen slides from an agent's board to its chat, a copy of
/// the agent's creature flies from the dock into the message bar's leading
/// button. Meanwhile the button draws nothing of its own, so one creature is
/// on screen at every instant, and its glass fades in with the page, so the
/// creature lands in a button that is already there.
@MainActor
struct ComposerIdentityArrivalTests {
    private static func creature(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            color.setFill()
            context.fill(CGRect(x: 8, y: 8, width: 24, height: 24))
        }
    }

    private func container(avatar: UIImage?) -> ScreenComposerContainer {
        let container = ScreenComposerContainer(field: ComposerTextField())
        container.frame = CGRect(x: 0, y: 0, width: 402, height: 80)
        if let avatar { container.setLeadingAvatar(avatar) }
        container.layoutIfNeeded()
        return container
    }

    @Test func twoMountsOfTheSameCreatureFitItOnce() throws {
        let creature = Self.creature(.systemBlue)
        var fits = 0
        let cache = ComposerCreatureFits { fits += 1 }

        let firstFit = try {
            let first = ScreenComposerContainer(field: ComposerTextField(), creatureFits: cache)
            first.setLeadingAvatar(creature)
            return try #require(first.drawnLeadingImage)
        }()
        let second = ScreenComposerContainer(field: ComposerTextField(), creatureFits: cache)
        second.setLeadingAvatar(creature)

        #expect(fits == 1, "remounting with the same source raster fitted it again")
        #expect(second.drawnLeadingImage === firstFit)
    }

    /// Whether `image` has any pixel that isn't fully clear.
    private func drawsSomething(_ image: UIImage?) -> Bool {
        guard let cgImage = image?.cgImage else { return false }
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 0 }
    }

    @Test func theGlassFadesInWithThePageWhileTheCreatureFlies() throws {
        let container = container(avatar: Self.creature(.systemBlue))
        let resting = try #require(container.drawnLeadingImage)
        #expect(drawsSomething(resting) && container.leadingControlAlpha == 1)

        for progress: CGFloat in [0, 0.25, 0.6, 1] {
            container.setLeadingControlArrival(progress)
            // A layer keeps its opacity in single precision.
            #expect(abs(container.leadingControlAlpha - progress) < 0.001,
                    "the glass isn't at the page's progress \(progress)")
            let drawn = try #require(container.drawnLeadingImage, "the button lost its shape at \(progress)")
            #expect(!drawsSomething(drawn), "a second creature shows at \(progress)")
            #expect(drawn.size == resting.size, "the button changed size at \(progress)")
        }

        container.setLeadingControlArrival(nil)
        #expect(container.drawnLeadingImage === resting, "the creature didn't come back once it landed")
        #expect(container.leadingControlAlpha == 1)
    }

    /// Without a creature the button holds the paperclip, and the paperclip
    /// comes back too: the button drew nothing at all once a page with no
    /// creature had slid in.
    @Test func thePaperclipComesBackAfterTheSlide() throws {
        let container = container(avatar: nil)
        let paperclip = try #require(container.drawnLeadingImage)
        container.setLeadingControlArrival(0.5)
        #expect(!drawsSomething(container.drawnLeadingImage))
        container.setLeadingControlArrival(nil)
        #expect(container.drawnLeadingImage === paperclip, "the paperclip didn't come back")
    }

    /// A creature that changes mid-flight waits for the landing too, and the
    /// new one is what shows after it.
    @Test func aNewCreatureDuringTheFlightWaitsForTheLanding() throws {
        let container = container(avatar: Self.creature(.systemBlue))
        let first = try #require(container.drawnLeadingImage)
        container.setLeadingControlArrival(0.5)
        container.setLeadingAvatar(Self.creature(.systemRed))
        #expect(!drawsSomething(container.drawnLeadingImage), "the new creature showed before the landing")
        container.setLeadingControlArrival(nil)
        #expect(drawsSomething(container.drawnLeadingImage))
        #expect(container.drawnLeadingImage !== first, "the old creature came back")
    }

    /// A chat page built before its agent's creature was drawn gets the
    /// creature once a poll has drawn it, so the flying creature doesn't turn
    /// into a paperclip as it lands. The poll needs live computers to run, so
    /// this is checked in its source: it runs after the creatures are drawn,
    /// and skips the bar if its creature image is unchanged.
    @Test func aChatBuiltBeforeItsCreatureGetsItAfterTheNextPoll() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Home/HomeShellLiveHost.swift"),
            encoding: .utf8)
        let prepared = try #require(source.range(of: "await avatarRenderer.prepare("))
        let filled = try #require(source.range(of: "        refreshComposerFaces()\n"),
                                  "the poll no longer fills missing creatures")
        #expect(prepared.upperBound < filled.lowerBound, "creatures are filled before they're drawn")
        #expect(source.contains("chat.composerIdentityAvatar !== face"),
                "the poll replaces creatures that haven't changed")
    }

    /// The home screen drives the arrival from the pager's offset and ends it
    /// once the chat page rests. Its scroll callback needs a real chat page
    /// and dock picture to run, so the wiring is checked in its source.
    @Test func theHomeScreenPassesThePagesProgress() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Home/HomeViewController.swift"),
            encoding: .utf8)
        #expect(source.contains("?.setComposerIdentityArrival(progress)"),
                "the button no longer fades in with the page")
        #expect(source.contains("?.setComposerIdentityArrival(nil)"),
                "the creature isn't handed back to the button once it lands")
    }
}
