#if DEBUG
import UIKit

extension SendMorph {
    /// Slow motion for live recordings of the send effect: the window's layer
    /// time runs at `layer.speed` (a tenth, say), which slows the render
    /// server's own glass animations too, and the effect's clock follows the
    /// window's layer time. Recorded live at 60 frames a second, every tenth
    /// frame is then one display frame of the effect.
    @MainActor
    final class SlowMotionClock: RecordingClock {
        private weak var window: UIWindow?

        init(slowing window: UIWindow, factor: Float) {
            self.window = window
            window.layer.speed = 1 / factor
        }

        var now: CFTimeInterval { time(atDisplayTime: CACurrentMediaTime()) }

        /// Ticks keep coming from the display link, converted to layer time.
        func adopt(_ ticker: FrameTicker) -> Bool { false }
        func release(_ ticker: FrameTicker) {}

        func time(atDisplayTime time: CFTimeInterval) -> CFTimeInterval {
            window?.layer.convertTime(time, from: nil) ?? time
        }
    }

    /// Time that moves only when told to, for recording the send effect frame
    /// by frame: the simulator's screen recorder composites the glass late and
    /// drops frames, so a recording shows stutter the app never draws.
    ///
    /// The window's layer time is frozen and advanced by exactly one display
    /// frame per step, together with every `FrameTicker`, so Core Animation's
    /// animations (the swell, the field's spring, the transcript's slide) and
    /// the effect's own drawing move in step. The glass material's own
    /// animations don't follow a frozen layer time, so the thinking bubble is
    /// recorded in slow motion instead (`SlowMotionClock`).
    @MainActor
    final class SteppedClock: RecordingClock {
        static let frame: CFTimeInterval = 1.0 / 60

        private(set) var now: CFTimeInterval
        private var tickers: [FrameTicker] = []
        private weak var window: UIWindow?

        init(freezing window: UIWindow) {
            self.window = window
            let layer = window.layer
            now = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.timeOffset = now
            layer.speed = 0
        }

        func adopt(_ ticker: FrameTicker) -> Bool {
            tickers.append(ticker)
            return true
        }

        func release(_ ticker: FrameTicker) { tickers.removeAll { $0 === ticker } }

        func time(atDisplayTime time: CFTimeInterval) -> CFTimeInterval { now }

        /// Moves time on by one display frame and draws that frame.
        func advance() {
            now += Self.frame
            window?.layer.timeOffset = now
            for ticker in tickers { ticker.fire(at: now) }
            window?.layoutIfNeeded()
            CATransaction.flush()
        }
    }
}
#endif
