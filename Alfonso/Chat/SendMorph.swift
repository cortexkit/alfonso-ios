import UIKit

/// The send effect: the message forms behind the composer's glass, lifts out
/// of it and settles into its row, after Messages on iOS 26.
///
/// The bubble and its words are ordinary views under the composer's glass, so
/// the glass lies over the words while they are still in the field and bends
/// them as they pass the rim. Nothing of the message is drawn over the glass.
enum SendMorph {
    /// Converts the selected landing time to a speed on the authored motion curves.
    struct Timeline {
        /// The nominal duration of the authored curves, before fitting a flight
        /// to the endpoint for its text, attachments and composer height.
        static let defaultLandingTime: TimeInterval = 1.5

        private let durationScale: Double
        private let speed: Double

        init(landingTime: TimeInterval, referenceDuration: TimeInterval = Timeline.defaultLandingTime) {
            durationScale = landingTime / referenceDuration
            speed = referenceDuration / landingTime
        }

        func elapsedTime(for referenceTime: TimeInterval) -> TimeInterval { referenceTime * durationScale }
        func referenceTime(at elapsedTime: TimeInterval) -> TimeInterval { elapsedTime * speed }
    }

    @MainActor
    static var timeline: Timeline { Timeline(landingTime: SendEffectSettings.shared.landingTime) }

    /// The colour treatment chosen in Diagnostics.
    @MainActor
    static var colour: SendEffectSettings.Colour { SendEffectSettings.shared.colour }

    /// The composer capsule's glass. Without the effect it is the system's
    /// interactive glass, which swells the whole field by about five per cent
    /// under any touch. With it, the field swells by about one per cent only
    /// while send is pressed, as Messages' does, and the clearer glass style
    /// is used when that colour treatment is chosen.
    static func capsuleGlass(sendEffect: Bool, colour: SendEffectSettings.Colour) -> UIGlassEffect {
        let glass = UIGlassEffect(style: sendEffect && colour == .clearGlass ? .clear : .regular)
        glass.isInteractive = !sendEffect
        return glass
    }

    /// How far toward ink the deeper tint mixes the bubble colour, outside
    /// the glass. Chosen so the bubble reads about as deep outside the glass
    /// as its part under the glass does: by day the glass frosts even ink
    /// behind it to a light grey, so the outside part is only a little deeper
    /// than our bubble; by night the glass darkens what is behind it less, and
    /// the outside part can be deeper.
    static func deeperTintAmount(dark: Bool) -> CGFloat {
        dark ? 0.3 : 0.15
    }

    /// The older rows start moving the frame after the finger lifts, and are
    /// within a point of rest after three quarters of this time. The curve is
    /// that of Messages, whose rows take 0.78 seconds; ours are faster, as the
    /// bubble is. It stays the same however fast the bubble lands.
    @MainActor
    static let transcriptSlideDuration: TimeInterval = 0.5
    static var transcriptSlideTiming: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.31, 0.86, 0.30, 0.99)
    }

    #if DEBUG
    /// The last send's main-thread time in `submit`, for recordings.
    @MainActor static var lastSubmitDuration: CFTimeInterval = 0
    /// The part of it the effect itself took: mounting, then landing.
    @MainActor static var lastEffectDurations: (mount: CFTimeInterval, ink: CFTimeInterval, land: CFTimeInterval)
        = (0, 0, 0)

    /// Notes on what the effect drew, for recordings to write out.
    @MainActor static var debugNotes: [String] = []
    @MainActor static func debugNote(_ note: String) {
        debugNotes.append(note)
    }

    /// For tests: keeps the effect from landing on its row until the test
    /// calls `heldLandingForTesting`, so the test can act before the landing,
    /// such as having the transcript read the message back.
    @MainActor static var holdsLandingForTesting = false
    @MainActor static var heldLandingForTesting: (() -> Void)?
    #endif

    /// `text` as a sent row `width` points wide lays it out, drawn by a
    /// bubble view laid out off screen in `page`, so it inherits the page's
    /// appearance.
    @MainActor
    static func predictRowWords(text: String, width: CGFloat, in page: UIView) -> RowWords? {
        guard !text.isEmpty, width > 0 else { return nil }
        let probe = UserMessageBubbleView()
        probe.isHidden = true
        page.addSubview(probe)
        defer { probe.removeFromSuperview() }
        probe.render(text: text)
        probe.frame = CGRect(x: 0, y: 0, width: width, height: UserMessageBubbleView.height(for: text, width: width))
        probe.setNeedsLayout()
        probe.layoutIfNeeded()
        let words = probe.sendMorphText()
        guard !words.frame.isEmpty else { return nil }
        return RowWords(picture: words.picture, size: words.frame.size, lines: probe.sendMorphLines())
    }

    /// `view`'s frame in `page`'s coordinates as it is drawn now, including
    /// any animation still moving it, such as the transcript's slide. A view
    /// put on screen in this frame has not been drawn yet: it is placed within
    /// the nearest ancestor that has, as that ancestor is drawn now.
    @MainActor
    static func presentedFrame(of view: UIView, in page: UIView) -> CGRect {
        guard let pageLayer = page.layer.presentation() else { return view.convert(view.bounds, to: page) }
        var drawn: UIView? = view
        while let current = drawn, current.layer.presentation() == nil { drawn = current.superview }
        guard let drawn, let drawnLayer = drawn.layer.presentation() else { return view.convert(view.bounds, to: page) }
        if drawn === view { return drawnLayer.convert(drawnLayer.bounds, to: pageLayer) }
        return drawnLayer.convert(view.convert(view.bounds, to: drawn), to: pageLayer)
    }

    /// The laid-out frame in `page`'s coordinates, leaving out the view's own
    /// transform so the flight can find its destination even while it moves it.
    @MainActor
    static func untransformedFrame(of view: UIView, in page: UIView) -> CGRect {
        guard let parent = view.superview else { return view.convert(view.bounds, to: page) }
        let origin = parent.convert(parent.bounds, to: page).origin
        return CGRect(x: origin.x + view.center.x - view.bounds.width / 2,
                      y: origin.y + view.center.y - view.bounds.height / 2,
                      width: view.bounds.width, height: view.bounds.height)
    }

    /// A picture of `view` as it is drawn.
    @MainActor
    static func picture(of view: UIView) -> UIImage {
        let format = UIGraphicsImageRendererFormat(for: view.traitCollection)
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { context in
            view.layer.render(in: context.cgContext)
        }
    }

    /// Where each line of a text view starts, and its widest line, as its
    /// own layout placed them.
    @MainActor
    static func lines(of textView: UITextView) -> (starts: [Int], width: CGFloat)? {
        var starts: [Int] = []
        var width: CGFloat = 0
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager else {
            // A view on TextKit 1: the same reading from its layout manager.
            let manager = textView.layoutManager
            manager.ensureLayout(for: textView.textContainer)
            manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) {
                _, used, _, glyphs, _ in
                starts.append(manager.characterIndexForGlyph(at: glyphs.location))
                width = max(width, used.width)
            }
            return (starts, width)
        }
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            let base = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            for line in fragment.textLineFragments {
                starts.append(base + line.characterRange.location)
                width = max(width, line.typographicBounds.width)
            }
            return true
        }
        return (starts, width)
    }

    /// The field's words as the field draws them, without its caret, on a
    /// clear picture the field's size; nil for an empty field or one scrolled
    /// past its first line, whose words a picture of its bounds would cut.
    @MainActor
    static func wordsPicture(of field: UITextView) -> UIImage? {
        guard field.hasText, field.contentOffset.y <= 0.5,
              field.contentSize.height <= field.bounds.height + 1 else { return nil }
        let text = field.attributedText ?? NSAttributedString()
        var hasAttachment = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { hasAttachment = true; stop.pointee = true }
        }
        let format = UIGraphicsImageRendererFormat(for: field.traitCollection)
        return UIGraphicsImageRenderer(bounds: field.bounds, format: format).image { context in
            field.traitCollection.performAsCurrent {
                // Drawn from the field's own layout, so every line breaks and
                // sits exactly where the field drew it. A chip is a view the
                // layout can't draw, so a draft with one is drawn from the
                // field's layer, caret and all.
                if !hasAttachment, let layout = field.textLayoutManager {
                    layout.enumerateTextLayoutFragments(
                        from: layout.documentRange.location, options: [.ensuresLayout]
                    ) { fragment in
                        fragment.draw(at: fragment.layoutFragmentFrame.origin, in: context.cgContext)
                        return true
                    }
                } else {
                    field.layer.render(in: context.cgContext)
                }
            }
        }
    }

    // MARK: The press

    /// Messages' field grows by about one per cent while send is held: 5 px a
    /// side on a 921 px field in the reference recording.
    static let pressSwellFraction: CGFloat = 0.01
    /// The swell starts two display frames after the finger lands, as in the
    /// reference, and reaches its size in about a fifth of a second.
    static let pressSwellDelay: TimeInterval = 2.0 / 60
    static let pressSwellDuration: TimeInterval = 0.22
    static let pressRelaxDuration: TimeInterval = 0.18

    /// The glass container's blend spacing while send is held. A one per cent
    /// swell closes the 8 pt gap to the leading control by under 2 pt, which
    /// leaves it wider than the resting 7 pt spacing, so the two shapes would
    /// not join. Raising the spacing for the press lets the swell draw the
    /// liquid neck the reference shows, and only while pressed: at 30 pt the
    /// neck is about 58% of the field's height, against 55–71% in the reference.
    static let pressBlendSpacing: CGFloat = 30

    /// A scale about the capsule's centre that grows it by the swell fraction
    /// of its width on both axes, so the words inside grow with it.
    static func pressSwell(for size: CGSize) -> CGAffineTransform {
        guard size.width > 0, size.height > 0 else { return .identity }
        let scale = 1 + pressSwellFraction
        return CGAffineTransform(scaleX: scale, y: scale)
    }

    /// How long the blend spacing takes to return to rest after release. The
    /// reference's neck is gone by the frame where the bubble fills the field.
    static let pressSpacingReleaseDuration: TimeInterval = 0.08

    /// Moves a glass container's blend spacing frame by frame. Setting a new
    /// container effect inside an animation block takes effect at once, which
    /// pops the neck in whole, so the spacing is stepped on each display frame.
    @MainActor
    final class SpacingRamp {
        private var ticker: FrameTicker?
        private var from: CGFloat = 0
        private var to: CGFloat = 0
        private var start: CFTimeInterval = 0
        private var duration: TimeInterval = 0
        private(set) var current: CGFloat
        private let apply: (CGFloat) -> Void

        init(resting: CGFloat, apply: @escaping (CGFloat) -> Void) {
            current = resting
            self.apply = apply
        }

        func run(to target: CGFloat, delay: TimeInterval, duration: TimeInterval) {
            from = current
            to = target
            start = FrameTicker.now + delay
            self.duration = max(duration, 1.0 / 120)
            if ticker == nil {
                ticker = FrameTicker { [weak self] time in self?.step(at: time) }
            }
        }

        /// Sets the spacing at once, stopping any ramp.
        func jump(to value: CGFloat) {
            ticker?.stop()
            ticker = nil
            current = value
            apply(value)
        }

        private func step(at time: CFTimeInterval) {
            let t = min(max((time - start) / duration, 0), 1)
            let eased = t * t * (3 - 2 * t)
            current = from + (to - from) * eased
            apply(current)
            if t >= 1 {
                ticker?.stop()
                ticker = nil
            }
        }
    }

    /// The begin time, in `layer`'s own time, of an animation that starts at
    /// `time` on the `FrameTicker` clock.
    @MainActor
    static func layerTime(_ time: CFTimeInterval, in layer: CALayer) -> CFTimeInterval {
        #if DEBUG
        if recordingClock != nil {
            return layer.convertTime(CACurrentMediaTime(), from: nil) + (time - FrameTicker.now)
        }
        #endif
        return layer.convertTime(time, from: nil)
    }

    /// Makes a UIKit animation call that starts after `delay`: `animate` is
    /// given the delay to pass to UIKit. Outside a recording the delay goes to
    /// UIKit unchanged. UIKit counts a delay in real time, not in the window's
    /// layer time, so under a recording clock that freezes or slows the
    /// window's layer time the call is made, with no delay, once `delay` has
    /// passed on the effect's clock.
    @MainActor
    static func afterDelay(_ delay: TimeInterval, _ animate: @escaping (TimeInterval) -> Void) {
        #if DEBUG
        if recordingClock != nil, delay > 0 {
            let due = FrameTicker.now + delay
            var ticker: FrameTicker?
            ticker = FrameTicker { time in
                guard time >= due - 0.001 else { return }
                ticker?.stop()
                ticker = nil
                animate(0)
            }
            return
        }
        #endif
        animate(delay)
    }

    /// Waits `seconds` on the `FrameTicker` clock.
    @MainActor
    static func sleep(seconds: TimeInterval) async throws {
        #if DEBUG
        if recordingClock != nil {
            let end = FrameTicker.now + seconds
            while FrameTicker.now < end { try await Task.sleep(for: .milliseconds(5)) }
            return
        }
        #endif
        try await Task.sleep(for: .seconds(seconds))
    }

    /// Whether the field's words are one colour with nothing drawn but text,
    /// so the send effect can draw them in the row's text colour.
    @MainActor
    static func wordsAreOneColour(_ field: UITextView) -> Bool {
        let text = field.attributedText ?? NSAttributedString()
        var plain = true
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { plain = false; stop.pointee = true }
        }
        return plain && !text.string.unicodeScalars.contains { $0.properties.isEmojiPresentation }
    }

    /// Calls `tick` once per display frame with the time that frame will be
    /// shown, from a display link, or from a recording's clock while one runs.
    @MainActor
    final class FrameTicker: NSObject {
        private var link: CADisplayLink?
        private let once: Bool
        private let tick: (CFTimeInterval) -> Void

        init(once: Bool = false, _ tick: @escaping (CFTimeInterval) -> Void) {
            self.once = once
            self.tick = tick
            super.init()
            #if DEBUG
            if recordingClock?.adopt(self) == true { return }
            #endif
            let link = CADisplayLink(target: self, selector: #selector(fire(_:)))
            link.preferredFrameRateRange = AppFrameRate.standard
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        /// The current time on the same clock the ticks report: the media
        /// clock, unless a recording's clock is in place.
        static var now: CFTimeInterval {
            #if DEBUG
            if let clock = recordingClock { return clock.now }
            #endif
            return CACurrentMediaTime()
        }

        func stop() {
            link?.invalidate()
            link = nil
            #if DEBUG
            recordingClock?.release(self)
            #endif
        }

        @objc private func fire(_ link: CADisplayLink) {
            #if DEBUG
            if let clock = recordingClock {
                deliver(at: clock.time(atDisplayTime: link.targetTimestamp))
                return
            }
            #endif
            deliver(at: link.targetTimestamp)
        }

        private func deliver(at timestamp: CFTimeInterval) {
            if once { stop() }
            tick(timestamp)
        }

        #if DEBUG
        /// A tick delivered by a recording's clock instead of the display link.
        func fire(at time: CFTimeInterval) { deliver(at: time) }
        #endif
    }

    #if DEBUG
    /// A clock a recording puts in place of the display's, so the effect, the
    /// thinking bubble and the transcript's slides follow time the recording
    /// controls: frozen and stepped one frame at a time, or slowed.
    @MainActor
    protocol RecordingClock: AnyObject {
        var now: CFTimeInterval { get }
        /// Takes over a ticker's ticks; false leaves them to the display link.
        func adopt(_ ticker: FrameTicker) -> Bool
        func release(_ ticker: FrameTicker)
        /// A display link's target time, on this clock.
        func time(atDisplayTime time: CFTimeInterval) -> CFTimeInterval
    }

    /// The recording clock in place, if any. Only recording fixtures set it.
    @MainActor static var recordingClock: RecordingClock?
    #endif
}
