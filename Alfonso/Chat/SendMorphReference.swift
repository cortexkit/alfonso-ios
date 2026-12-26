import UIKit

extension SendMorph {
    /// Smooth motions for the send effect. Each one leaves at zero speed, and
    /// its speed rises once and falls once, with a spring's single overshoot
    /// where the reference shows one.
    enum Motion {
        /// 0 → 1 between `start` and `end`, with zero speed and zero
        /// acceleration at both ends (smootherstep).
        static func ease(_ time: Double, from start: Double, to end: Double) -> Double {
            let t = min(max((time - start) / (end - start), 0), 1)
            return t * t * t * (t * (t * 6 - 15) + 10)
        }

        /// 0 → 1 between `start` and `end`, leaving at zero speed and slowing
        /// for longer than it speeds up, with no overshoot: its speed follows
        /// a Beta(2, 4) curve, fastest a quarter of the way through.
        static func settle(_ time: Double, from start: Double, to end: Double) -> Double {
            let t = min(max((time - start) / (end - start), 0), 1)
            let rest = 1 - t
            return 1 - rest * rest * rest * rest * (1 + 4 * t)
        }

        /// A damped spring let go at `start`: 0 → 1 from rest, overshooting
        /// once when `damping` is under 1.
        static func spring(_ time: Double, from start: Double, damping: Double, frequency: Double) -> Double {
            let t = time - start
            guard t > 0 else { return 0 }
            let damped = frequency * (1 - damping * damping).squareRoot()
            let decay = damping * frequency
            return 1 - exp(-decay * t) * (cos(damped * t) + decay / damped * sin(damped * t))
        }

        /// The spring averaged over the last `window` seconds. A spring let go
        /// from rest gains speed at once; averaged, it gathers speed over the
        /// window instead, so its first frames don't lurch.
        static func smoothedSpring(_ time: Double, from start: Double, damping: Double, frequency: Double,
                                   window: Double) -> Double {
            let samples = 9
            var sum = 0.0
            for index in 0..<samples {
                sum += spring(time - window * Double(index) / Double(samples - 1), from: start,
                              damping: damping, frequency: frequency)
            }
            return sum / Double(samples)
        }
    }

    /// The send effect's timing, fitted to frame-by-frame measurements of two
    /// 30 fps recordings of Messages on iOS 26: one sending a line of text,
    /// one sending a photo with words. Times count from the effect's first
    /// drawn frame, which comes about 60 ms after the finger lifts, once the
    /// transcript has laid out the sent row; until then the first frame holds,
    /// as the reference holds its first two frames.
    enum Reference {
        // MARK: Text only

        /// The bubble's left edge sweeps right until the bubble is at its
        /// narrowest. In the reference: 921 → 465 px over 400 ms after release.
        static let textNarrow = (start: 0.0, end: 0.34)
        /// The narrowest size, as a fraction of the size at rest (465 / 603 px).
        static let textNarrowest = 0.771
        /// It grows back to full size and past it, by under one per cent of
        /// its width, settling in the reference by 1.43 s after release.
        static func textGrow(_ time: Double) -> Double {
            textNarrowest + (1 - textNarrowest)
                * Motion.spring(time, from: textNarrow.end, damping: 0.745, frequency: 6.3)
        }
        /// The rise from the field's top to the row: it starts about 170 ms
        /// after release, is past halfway by 400 ms, overshoots by 2.4%
        /// (4 px on 168 px) at about 830 ms, and settles.
        static func textRise(_ time: Double) -> Double {
            Motion.spring(time, from: 0.1, damping: 0.765, frequency: 6.68)
        }
        static let textEnd = 1.45

        // MARK: One photo with words

        /// The staged photo sinks under the glass and fades, gone 167 ms after
        /// release in the reference.
        static let photoSink = (start: 0.0, end: 0.11)
        /// The bubble appears as a band along the field's bottom as the
        /// photo goes, and fades in.
        static let photoBandIn = (start: 0.11, end: 0.24)
        /// The band narrows from the left to below its width at rest, by
        /// 467 ms after release in the reference.
        static let photoNarrow = (start: 0.17, end: 0.41)
        static let photoNarrowest = 0.875
        /// It springs back to its width at rest, with no overshoot.
        static func photoGrow(_ time: Double) -> Double {
            photoNarrowest + (1 - photoNarrowest) * Motion.settle(time, from: photoNarrow.end, to: 1.06)
        }
        /// The rise to the row, from 200 ms to 933 ms after release in the
        /// reference, slowing smoothly with no overshoot.
        static func photoRise(_ time: Double) -> Double {
            Motion.settle(time, from: 0.14, to: 0.89)
        }
        /// The field shrinks from the photo's height to one line, dipping
        /// about 1% of the way past it (5 px in the reference, deepest about
        /// 0.8 s after release) and springing back.
        static func fieldShrink(_ time: Double, from start: Double) -> Double {
            Motion.smoothedSpring(time, from: start, damping: 0.83, frequency: 8.5, window: 0.12)
        }
        /// How long the field's spring takes to come within a few hundredths
        /// of a point of rest.
        static let fieldShrinkSettle = 1.2
        static let photoFieldShrinkStart = 0.11
        /// The sent photo fades in at its place from the band's appearance,
        /// opaque about 0.3 s after release, rising from just below its place.
        static let photoArriveFade = (start: 0.11, end: 0.28)
        static let photoArriveRise = (start: 0.11, end: 0.41)
        static let photoEnd = 1.1
    }
}
