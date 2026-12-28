import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The send effect's motion, checked against the reference recordings it
/// is drawn from: where it starts and lands, and that no frame moves further
/// than Messages' does in the same phase.
@Suite("send effect")
@MainActor
struct SendMorphTests {
    /// Our composer and a one-line sent row on an iPhone 17 Pro, in points,
    /// as the recording fixture lays them out with the keyboard up.
    private static let capsule = CGRect(x: 62, y: 485, width: 330, height: 44)
    private static let field = CGRect(x: 78, y: 497, width: 270, height: 21)
    private static let row = CGRect(x: 195, y: 429, width: 191, height: 44)

    private static func textPlan() -> SendMorph.Plan {
        SendMorph.Plan(
            source: SendMorph.Source(capsule: capsule, capsuleRadius: 22, field: field,
                                     wordsScaleToBubble: 16.0 / 17.0, hasAttachments: false),
            restingBubble: row)
    }

    private static func photoPlan() -> SendMorph.Plan {
        SendMorph.Plan(
            source: SendMorph.Source(capsule: CGRect(x: 62, y: 362, width: 330, height: 167), capsuleRadius: 24,
                                     field: CGRect(x: 78, y: 497, width: 270, height: 21),
                                     wordsScaleToBubble: 16.0 / 17.0, hasAttachments: true),
            restingBubble: CGRect(x: 278, y: 429, width: 108, height: 44))
    }

    @Test func motionsLeaveFromRestAndSettle() {
        for curve in [{ SendMorph.Reference.textRise($0) }, { SendMorph.Reference.textGrow($0) },
                      { SendMorph.Reference.photoRise($0) }, { SendMorph.Reference.photoGrow($0) },
                      { SendMorph.Reference.fieldShrink($0, from: 0.11) }] as [(Double) -> Double] {
            let start = curve(0)
            #expect(abs(curve(1.0 / 60) - start) < 0.02, "the first frame barely moves")
            #expect(abs(curve(3) - curve(2.9)) < 1e-4, "and it comes to rest")
        }
        #expect(SendMorph.Motion.ease(0.5, from: 0, to: 1) == 0.5)
        #expect(SendMorph.Motion.settle(1, from: 0, to: 1) == 1)
        #expect(abs(SendMorph.Reference.textRise(0.73 + 0.1) - 1.024) < 0.002,
                "the rise overshoots by 2.4 per cent, as the reference's 4 px on 168 px")
    }

    @Test func textSendStartsAsTheFieldAndEndsAsTheRow() throws {
        let plan = Self.textPlan()
        let first = try #require(plan.pose(at: 0, bubble: Self.row))
        #expect(first.fill == Self.capsule, "the bubble first fills the field behind its glass")
        #expect(first.words == Self.field, "the words start exactly where the field drew them")
        let last = try #require(plan.pose(at: plan.end, bubble: Self.row))
        #expect(abs(last.fill.minX - Self.row.minX) < 0.5 && abs(last.fill.minY - Self.row.minY) < 0.5)
        #expect(abs(last.fill.width - Self.row.width) < 0.5 && abs(last.fill.height - Self.row.height) < 0.5)
        #expect(abs(last.landing.width - Self.row.width) < 0.5, "the row's own words land at their size")
        #expect(last.tint == 1, "the bubble wears its own colour once it has landed")
    }

    @Test func textSendShrinksToAboutThreeQuartersAndOvershootsItsRow() {
        let plan = Self.textPlan()
        let sizes = stride(from: 0.0, through: plan.end, by: 1.0 / 60).compactMap { plan.pose(at: $0, bubble: Self.row)?.size }
        #expect(abs((sizes.min() ?? 0) - 0.771) < 0.01, "the reference narrows to 77 per cent")
        let growing = stride(from: plan.handoffTime, through: plan.end, by: 1.0 / 60)
            .compactMap { plan.pose(at: $0, bubble: Self.row)?.size }
        #expect((growing.max() ?? 0) > 1.0 && (growing.max() ?? 0) < 1.012, "it grows past its row by under one per cent")
        #expect(abs((plan.pose(at: plan.end, bubble: Self.row)?.size ?? 0) - 1) < 0.002, "and settles at its own size")
    }

    @Test func wordsRideInsideTheBubbleWhileItNarrows() {
        for plan in [Self.textPlan(), Self.photoPlan()] {
            for time in stride(from: 0.0, through: plan.handoffTime, by: 1.0 / 60) {
                guard let pose = plan.pose(at: time, bubble: plan.restingBubble) else { continue }
                #expect(pose.words.minX >= pose.fill.minX - 0.5,
                        "the bubble's left edge never passes the words, at \(time) s")
                #expect(pose.words.maxY <= pose.fill.maxY + 0.5, "the words stay above its bottom, at \(time) s")
            }
        }
    }

    /// Each motion's speed changes smoothly: between two display frames it
    /// never changes by more than a quarter of that motion's top speed.
    @Test func everyMotionChangesSpeedSmoothly() {
        for plan in [Self.textPlan(), Self.photoPlan()] {
            let bubble = plan.restingBubble
            let poses = stride(from: 0.0, through: plan.end, by: 1.0 / 60).compactMap { plan.pose(at: $0, bubble: bubble) }
            let tracks: [(String, (SendMorph.Pose) -> CGFloat)] = [
                ("left edge", { $0.fill.minX }), ("top", { $0.fill.minY }), ("width", { $0.fill.width }),
                ("height", { $0.fill.height }), ("words left", { $0.words.minX }), ("words top", { $0.words.minY }),
            ]
            for (name, value) in tracks {
                let speeds = zip(poses.dropFirst(), poses).map { value($0) - value($1) }
                let peak = speeds.map(abs).max() ?? 0
                for index in speeds.indices.dropFirst() {
                    #expect(abs(speeds[index] - speeds[index - 1]) <= 0.25 * peak + 0.01,
                            "\(name) changes speed by \(speeds[index] - speeds[index - 1]) pt per frame at frame \(index), peak \(peak)")
                }
            }
        }
    }

    @Test func photoSendShowsNoBubbleUntilTheStagedPhotoHasSunk() throws {
        let plan = Self.photoPlan()
        #expect(plan.pose(at: SendMorph.Reference.photoBandIn.start - 0.01, bubble: plan.restingBubble) == nil)
        let band = try #require(plan.pose(at: SendMorph.Reference.photoBandIn.start, bubble: plan.restingBubble))
        #expect(band.fill.minX <= band.words.minX, "the band appears around the words, not beside them")
        #expect(abs(band.fill.maxY - plan.source.capsule.maxY) < 0.01, "the band runs along the field's bottom")
        let last = try #require(plan.pose(at: plan.end, bubble: plan.restingBubble))
        #expect(abs(last.fill.minY - plan.restingBubble.minY) < 0.5)
        #expect(abs(last.fill.width - plan.restingBubble.width) < 0.5)
    }

    @Test func aLongerRiseTakesTheReferencesTime() {
        let near = Self.textPlan()
        let far = SendMorph.Plan(source: near.source, restingBubble: Self.row.offsetBy(dx: 0, dy: -112))
        #expect(near.end == far.end, "Messages' motion takes the same time whatever the distance")
        #expect(near.rise(at: 0.4) == far.rise(at: 0.4), "at the same fraction of the way at the same moment")
    }

    @Test(arguments: [0.5, 2.0])
    func changingDurationKeepsTheSamePosesInOrder(durationScale: Double) throws {
        let timeline = SendMorph.Timeline(landingTime: 1.5 * durationScale)
        let text = Self.textPlan()
        let photo = Self.photoPlan()
        func poses(_ plan: SendMorph.Plan, at times: [TimeInterval]) -> [SendMorph.Pose?] {
            times.map { plan.pose(at: $0, bubble: plan.restingBubble) }
        }
        let textTimes = [0.0, 0.18, 0.34, 0.67, 0.83, 1.45]
        let photoTimes = [0.0, 0.08, 0.14, 0.41, 0.89, 1.1]
        for (plan, times) in [(text, textTimes), (photo, photoTimes)] {
            let scaledTimes = times.map { $0 * durationScale }
            let scaledPoses = poses(plan, at: scaledTimes.map { timeline.referenceTime(at: $0) })
            #expect(scaledPoses == poses(plan, at: times))
            #expect(timeline.elapsedTime(for: plan.end) == scaledTimes.last)
        }

        let textPoses = poses(text, at: textTimes.map { timeline.referenceTime(at: $0 * durationScale) })
        let release = try #require(textPoses[0])
        let rise = try #require(textPoses[1])
        let narrowest = try #require(textPoses[2])
        let overshoot = try #require(textPoses[4])
        let settle = try #require(textPoses[5])
        #expect(release.fill == Self.capsule)
        #expect(rise.fill.minY < release.fill.minY)
        #expect(narrowest.size < rise.size)
        #expect(overshoot.fill.minY < Self.row.minY)
        #expect(abs(settle.fill.minY - Self.row.minY) < 0.5)
    }

    @Test func pressSwellsTheFieldByOnePercent() {
        let swell = SendMorph.pressSwell(for: CGSize(width: 330, height: 44))
        #expect(abs(swell.a - 1.01) < 1e-9 && abs(swell.d - 1.01) < 1e-9)
        #expect(SendMorph.pressSwell(for: .zero) == .identity)
    }

    @Test func fieldWordsPictureIsTheFieldsSizeAndEmptyWithoutWords() throws {
        let field = UITextView(frame: CGRect(x: 0, y: 0, width: 270, height: 21))
        field.textContainerInset = .zero
        field.textContainer.lineFragmentPadding = 0
        field.font = .systemFont(ofSize: 17)
        #expect(SendMorph.wordsPicture(of: field) == nil)
        field.text = "Testing the send effect"
        let picture = try #require(SendMorph.wordsPicture(of: field))
        #expect(picture.size == field.bounds.size)
        let lines = try #require(SendMorph.lines(of: field))
        #expect(lines.starts == [0] && lines.width > 100 && lines.width < 270)
    }
}
