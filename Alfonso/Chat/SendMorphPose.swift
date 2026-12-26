import UIKit

extension SendMorph {
    /// Where the send effect starts, read on the frame the finger lifts, in
    /// the screen's own coordinates.
    struct Source: Equatable {
        /// The composer's glass capsule.
        var capsule: CGRect
        var capsuleRadius: CGFloat
        /// The text field. Its words' picture is the field's size, and the
        /// field has no text insets, so the words start at its origin.
        var field: CGRect
        /// The sent bubble's point size over the field's, so the field's words
        /// shrink to the bubble's own size as they land.
        var wordsScaleToBubble: CGFloat
        var hasAttachments: Bool
    }

    /// One frame of the send effect.
    struct Pose: Equatable {
        /// The bubble's fill, behind the glass.
        var fill: CGRect
        var radius: CGFloat
        var fillAlpha: CGFloat
        /// The bubble's size against its size at rest.
        var size: CGFloat
        /// Where the field's words are drawn.
        var words: CGRect
        /// Where the row's own words, drawn at the bubble's size at rest, are
        /// drawn: the bubble's frame at `size`.
        var landing: CGRect
        /// 0 while the bubble wears its deeper tint, 1 once it is the bubble's
        /// own colour.
        var tint: CGFloat
    }

    /// The send effect's motion over our geometry: the reference's motions
    /// laid between the field and the row's bubble, on the reference's own
    /// clock. Messages' motion takes the same time whatever the distance, so a
    /// longer way in our layout is covered at a proportionally higher speed.
    @MainActor
    struct Plan {
        let source: Source
        let restingBubble: CGRect
        let end: TimeInterval
        /// The text row inside the field: the band the photo send's bubble
        /// first shows as.
        let textRowHeight: CGFloat

        init(source: Source, restingBubble: CGRect) {
            self.source = source
            self.restingBubble = restingBubble
            textRowHeight = min(source.capsule.height,
                                source.field.height + 2 * ComposerMetrics.capsuleVerticalInset)
            end = source.hasAttachments ? Reference.photoEnd : Reference.textEnd
        }

        /// When the words hand over from the field's drawing to the row's own:
        /// at the bubble's narrowest, where the words are smallest and moving
        /// slowest sideways, so a change of line breaks shows least.
        var handoffTime: TimeInterval {
            source.hasAttachments ? Reference.photoNarrow.end : Reference.textNarrow.end
        }

        /// The pose `time` seconds into the effect, with the row's bubble where
        /// it is drawn now (the transcript may still be sliding), or nil before
        /// the bubble appears.
        func pose(at time: TimeInterval, bubble: CGRect) -> Pose? {
            source.hasAttachments ? photoPose(at: time, bubble: bubble) : textPose(at: time, bubble: bubble)
        }

        /// How far the bubble has risen from the field toward its row.
        func rise(at time: TimeInterval) -> CGFloat {
            CGFloat(source.hasAttachments ? Reference.photoRise(time) : Reference.textRise(time))
        }

        private func textPose(at time: TimeInterval, bubble: CGRect) -> Pose {
            let capsule = source.capsule
            let narrowest = CGFloat(Reference.textNarrowest)
            let narrowing = time < Reference.textNarrow.end
            let u = CGFloat(Motion.ease(time, from: Reference.textNarrow.start, to: Reference.textNarrow.end))
            let grow = CGFloat(Reference.textGrow(time))
            let rise = self.rise(at: time)
            let shape = Shape(
                start: capsule, startRadius: source.capsuleRadius, narrowing: narrowing, settle: u,
                narrowest: narrowest, grow: grow,
                right: Self.mix(capsule.maxX, bubble.maxX, rise),
                top: Self.mix(capsule.minY, bubble.minY, rise))
            return pose(shape, alpha: 1, bubble: bubble, rise: rise)
        }

        private func photoPose(at time: TimeInterval, bubble: CGRect) -> Pose? {
            guard time >= Reference.photoBandIn.start else { return nil }
            let capsule = source.capsule
            let rise = self.rise(at: time)
            // The band runs along the field's bottom, the field's full width,
            // so the words start inside it.
            let band = CGRect(x: capsule.minX, y: capsule.maxY - textRowHeight,
                              width: capsule.width, height: textRowHeight)
            let narrowing = time < Reference.photoNarrow.end
            let u = CGFloat(Motion.ease(time, from: Reference.photoNarrow.start, to: Reference.photoNarrow.end))
            // The band is already about the bubble's height, so its height
            // makes one move to the bubble's rather than shrinking and growing.
            let height = Self.mix(band.height, bubble.height,
                                  CGFloat(Motion.settle(time, from: Reference.photoNarrow.start, to: 1.06)))
            let shape = Shape(
                start: band, startRadius: min(source.capsuleRadius, textRowHeight / 2), narrowing: narrowing,
                settle: u, narrowest: CGFloat(Reference.photoNarrowest), grow: CGFloat(Reference.photoGrow(time)),
                right: Self.mix(band.maxX, bubble.maxX, rise),
                top: Self.mix(band.minY, bubble.minY, rise), height: height)
            let alpha = CGFloat(Motion.ease(time, from: Reference.photoBandIn.start, to: Reference.photoBandIn.end))
            return pose(shape, alpha: alpha, bubble: bubble, rise: rise)
        }

        /// The bubble's shape at one moment: while it narrows it goes from
        /// `start` to its narrowest (`settle` 0 → 1); then it grows (`grow`,
        /// a fraction of its size at rest). Its right edge and top are placed
        /// by the rise.
        private struct Shape {
            var start: CGRect
            var startRadius: CGFloat
            var narrowing: Bool
            var settle: CGFloat
            var narrowest: CGFloat
            var grow: CGFloat
            var right: CGFloat
            var top: CGFloat
            /// The bubble's height when it doesn't follow its size.
            var height: CGFloat?
        }

        /// The words ride inside the bubble: while it narrows they move from
        /// where the field drew them toward the bubble's text position at its
        /// narrowest, on the same ease as the edge, so the edge never passes
        /// them; then they keep the bubble's text position. They shrink and
        /// grow with the bubble.
        private func pose(_ shape: Shape, alpha: CGFloat, bubble: CGRect, rise: CGFloat) -> Pose {
            let fieldSize = 1 / source.wordsScaleToBubble
            let u = shape.settle
            let size = shape.narrowing ? Self.mix(fieldSize, shape.narrowest, u) : shape.grow
            let width = shape.narrowing
                ? Self.mix(shape.start.width, shape.narrowest * bubble.width, u) : shape.grow * bubble.width
            let height = shape.height ?? (shape.narrowing
                ? Self.mix(shape.start.height, shape.narrowest * bubble.height, u) : shape.grow * bubble.height)
            let fill = CGRect(x: shape.right - width, y: shape.top, width: width, height: height)
            let radius = shape.narrowing
                ? Self.mix(shape.startRadius, UserMessageBubbleView.cornerRadius * shape.narrowest, u)
                : UserMessageBubbleView.cornerRadius * shape.grow
            let padding = UserMessageBubbleView.padding * size
            let origin: CGPoint
            if shape.narrowing {
                let narrowestPadding = UserMessageBubbleView.padding * shape.narrowest
                let settledX = shape.right - shape.narrowest * bubble.width + narrowestPadding
                origin = CGPoint(x: Self.mix(source.field.minX, settledX, u),
                                 y: Self.mix(source.field.minY, fill.minY + padding, u))
            } else {
                origin = CGPoint(x: fill.minX + padding, y: fill.minY + padding)
            }
            let scale = size / fieldSize
            let words = CGRect(origin: origin, size: CGSize(width: source.field.width * scale,
                                                            height: source.field.height * scale))
            let landing = CGRect(x: fill.minX, y: fill.minY,
                                 width: bubble.width * size, height: bubble.height * size)
            let tint = CGFloat(Motion.ease(Double(rise), from: 0.4, to: 0.95))
            return Pose(fill: fill, radius: max(0, min(radius, height / 2)), fillAlpha: alpha, size: size,
                        words: words, landing: landing, tint: tint)
        }

        static func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    }
}
