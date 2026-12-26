import UIKit

extension SendMorph {
    /// The composer's side of the send effect.
    @MainActor
    protocol Stage: AnyObject {
        /// A plane under the composer's glass: what is drawn here, the glass bends.
        var behindGlass: UIView { get }
        func capsuleFrame(in view: UIView) -> CGRect
        /// Holds the capsule this much taller than its resting height, while
        /// the field shrinks to one line during the effect. `layout` lays the
        /// composer out at once, for a frame that places things against it.
        func setHeldHeight(_ extra: CGFloat, layout: Bool)
    }

    /// The transcript's side: the row the message lands in. The row is hidden
    /// while the effect draws it and shown again in the frame the effect ends.
    @MainActor
    struct Landing {
        /// The row's bubble where it is drawn now, in the screen's coordinates.
        /// It moves while the transcript slides up to make room.
        var bubble: () -> CGRect?
        /// Where the bubble rests once the transcript stops sliding.
        var restingBubble: CGRect?
        /// The row's own words, drawn over the bubble's bounds.
        var words: () -> UIImage?
        /// Where the row's lines start, and its widest line.
        var wordsLines: () -> (starts: [Int], width: CGFloat)?
        /// The row's words alone, drawn over its text's bounds, and where its
        /// text is drawn now.
        var text: () -> UIImage?
        var textFrame: () -> CGRect?
        /// The row's bubble view itself. Once the flying bubble is clear of the
        /// glass and growing, the row draws the rest of the flight, moved and
        /// scaled onto each pose, so it lands with its own rasterization and
        /// showing it at the end changes no pixel.
        var rowBubble: () -> UIView?
        /// Shows or hides the row while the effect draws it.
        var showRow: (Bool) -> Void
        /// The row's own attachments (photos and file lines), which rise into
        /// place and fade in under the glass themselves, so they need no
        /// hand-over at the end.
        var rowAttachments: () -> [UIView]
        var reveal: () -> Void
    }

    /// The pictures prepared before the send, so the tap itself draws nothing.
    struct Ink {
        /// The field's words, the field's size; nil for a draft longer than
        /// the field shows, which flies in the row's layout (`row`) instead.
        var words: UIImage?
        /// Where the field's lines start, and its widest line.
        var lines: (starts: [Int], width: CGFloat)?
        /// Whether the words are plain text in one colour, which the effect can
        /// redraw in the row's text colour.
        var oneColour = false
        /// The staged attachments without their remove buttons, and where they sat.
        var tray: (image: UIImage, frame: CGRect)?
        /// The words as the sent row will lay them out, predicted before the
        /// send: their picture, the text's size, and where its lines start.
        var row: RowWords?
    }

    /// The sent row's words, laid out as the row will lay them out.
    struct RowWords {
        var picture: UIImage
        var size: CGSize
        var lines: (starts: [Int], width: CGFloat)?
    }

    /// One send's effect, stepped on each display frame from the moment the
    /// finger lifted.
    @MainActor
    final class Flight: NSObject {
        private weak var page: UIView?
        private weak var stage: Stage?
        private var plan: Plan?
        private var source: Source
        private var landing: Landing?
        private let hasWords: Bool
        private let fieldLines: (starts: [Int], width: CGFloat)?
        /// Whether the row breaks its lines where the field did. Then the
        /// field's words are scaled to the row's exact width and hand over in
        /// one frame at the bubble's narrowest.
        private var wrapsMatch = false
        /// Whether the row breaks its lines elsewhere than the field. Then the
        /// words switch to the row's layout once, when the field fills with
        /// colour in the release frame, and fly in that layout with no hand-over.
        private var reflows = false
        private let heldExtra: CGFloat
        private let startedAt: CFTimeInterval
        private let oneLineTime: TimeInterval
        private var timeline: Timeline
        /// The effect's clock starts at its first drawn frame, so every
        /// motion leaves from rest rather than from wherever the time since the
        /// tap would put it.
        private var clockStart: CFTimeInterval?
        private var ticker: FrameTicker?
        private var completion: (() -> Void)?

        private let fill = UIView()
        /// The part of the bubble under the glass, clipped to the capsule's
        /// shape, in the bubble's own colour for the frame. The glass frosts
        /// it lighter, so the field never reads deeper than the colour chosen
        /// in Diagnostics. Drawn in ink, as it once was, it showed as a dark
        /// grey field under the glass of iOS 27, which frosts less than 26's.
        private let glassClip = UIView()
        private let glassFill = UIView()
        private let backWords = UIImageView()
        private let landingWords = UIImageView()
        private let sinkingTray = UIImageView()
        private var trayFrame: CGRect = .zero
        private var landingDrawn = false
        /// The row's own attachments while they rise into place.
        private var attachmentViews: [UIView] = []
        /// Whether the row is shown; for a send with attachments it shows as
        /// they arrive, with its bubble held back until the bubble lands.
        private var rowShown = false
        private weak var heldBackBubble: UIView?
        private var handoffStart: TimeInterval?
        /// When the row the effect lands on went missing, if it is missing now.
        private var rowMissingSince: TimeInterval?
        private var lastPose: Pose?
        private var settlingWithoutRow: (start: CFTimeInterval, fading: [(UIView, CGFloat)])?
        /// Ticks while the effect waits for the chat to draw its row.
        private var rowWait: FrameTicker?
        /// The row's bubble while it draws the flight's last part.
        private weak var rowView: UIView?
        private var usesRowForFlight = false
        private let deepColour: UIColor
        private let bubbleColour: UIColor

        #if DEBUG
        /// Every pose drawn, for tests and for the recordings' frame tables.
        private(set) var drawnForTesting: [(time: TimeInterval, pose: Pose?)] = []
        private var loggedResting = false
        /// The colour drawn under the glass, when any of the bubble is there,
        /// and the bubble's colour outside it.
        var coloursForTesting: (underGlass: UIColor?, bubble: UIColor?) {
            (glassClip.isHidden || glassClip.superview == nil ? nil : glassFill.backgroundColor,
             fill.isHidden ? nil : fill.backgroundColor)
        }
        /// Whether the flight draws the bubble itself now (its fill, outside
        /// or under the glass), rather than the row drawing it.
        var drawsBubbleForTesting: Bool {
            let drawn = { (view: UIView) in view.superview != nil && !view.isHidden && view.alpha > 0.01 }
            return drawn(fill) || drawn(glassClip)
        }
        func presentedFillFrameForTesting(in page: UIView) -> CGRect {
            SendMorph.presentedFrame(of: fill, in: page)
        }
        /// Whether the flight has shown the row.
        var rowShownForTesting: Bool { rowShown }
        var reflowsForTesting: Bool { reflows }
        #endif

        /// How far below their place the sent attachments start, in points.
        static let arriveDrop: CGFloat = 36

        /// How long a text send holds the field at its height before it
        /// shrinks to one line: the bubble is lifting out of it by then.
        static let textShrinkDelay: TimeInterval = 0.3

        /// The last frames draw the bubble exactly as the row draws it, at the
        /// row's pixel-aligned place, so showing the row changes no pixel.
        static let restingFrames: TimeInterval = 3.0 / 60
        /// The frames before those, over which the last fraction of a point
        /// is eased out.
        static let settlingFrames: TimeInterval = 12.0 / 60

        /// How long the effect waits for a missing row before it ends.
        static let rowMissingGrace: TimeInterval = 6.0 / 60

        /// How long the effect holds its first frame for a row the chat hasn't
        /// drawn yet (`awaitRow`): longer than working out a long chat's rows
        /// for its detail level takes, tens of milliseconds, and short enough
        /// that words held in the field don't look stuck. After that the words
        /// settle where they are.
        static let rowWaitLimit: TimeInterval = 0.5

        /// The effect's time of the frame drawn last.
        private var lastDrawnTime: TimeInterval?
        /// Whether a frame is being drawn now: a cell put on screen while the
        /// flight looks for its row is placed by that same drawing.
        private var isDrawing = false
        /// The run-loop observer that draws the last frame again just before
        /// the next frame goes to the screen; nil when none is scheduled.
        private var placement: CFRunLoopObserver?

        private var fieldShrinkStart: TimeInterval {
            source.hasAttachments ? Reference.photoFieldShrinkStart : Self.textShrinkDelay
        }

        init(page: UIView, stage: Stage, source: Source, ink: Ink, heldExtra: CGFloat,
             startedAt: CFTimeInterval, completion: @escaping () -> Void) {
            self.page = page
            self.stage = stage
            self.source = source
            self.heldExtra = heldExtra
            self.startedAt = startedAt
            self.completion = completion
            let oneLineTime = SendEffectSettings.shared.landingTime
            self.oneLineTime = oneLineTime
            timeline = Timeline(landingTime: oneLineTime)
            // A visible plain draft and the row share line breaks, so the
            // words fly in the field's layout. Markdown can change the breaks;
            // a scrolled draft also needs the row to supply the complete words.
            let rowLayout = ink.row.flatMap { row -> RowWords? in
                guard row.size.width > 0, row.size.height > 0, let rowLines = row.lines,
                      ink.words == nil || rowLines.starts != ink.lines?.starts else { return nil }
                return row
            }
            hasWords = ink.words != nil || rowLayout != nil
            fieldLines = ink.lines
            if let row = rowLayout {
                reflows = true
                // The row's layout at the field's size, made smaller if its
                // widest line would not fit the field's text width, or its
                // lines the field's height: a draft longer than the field
                // shows starts whole inside the field and grows with the
                // bubble as it rises.
                let scale = min(1,
                                source.field.width / row.size.width,
                                source.field.height / row.size.height)
                self.source.field = CGRect(origin: source.field.origin,
                                           size: CGSize(width: row.size.width * scale, height: row.size.height * scale))
                self.source.wordsScaleToBubble = 1 / scale
            }
            let traits = page.traitCollection
            bubbleColour = AgentPagePalette.UIColors.bubble.resolvedColor(with: traits)
            deepColour = SendMorph.colour == .deeperTint
                ? Self.mix(bubbleColour, AgentPagePalette.UIColors.ink.resolvedColor(with: traits),
                           SendMorph.deeperTintAmount(dark: traits.userInterfaceStyle == .dark))
                : bubbleColour
            super.init()
            glassClip.clipsToBounds = true
            glassClip.layer.cornerCurve = .continuous
            glassClip.addSubview(glassFill)
            glassFill.layer.cornerCurve = .continuous
            glassFill.backgroundColor = deepColour
            for view in [fill, glassClip, backWords, landingWords, sinkingTray] {
                view.isUserInteractionEnabled = false
                view.accessibilityElementsHidden = true
            }
            // The row's bubble rounds its corners circularly; so does the copy,
            // so the two match where the effect hands over.
            fill.layer.cornerCurve = .circular
            glassFill.layer.cornerCurve = .circular
            let flying = reflows ? ink.row?.picture : ink.words
            backWords.image = flying
            if !reflows, ink.oneColour, let words = ink.words {
                // The field's words in the row's text colour from the release
                // frame on, where everything changes anyway, so the hand-over
                // to the row's own words later changes no colour.
                let template = words.withRenderingMode(.alwaysTemplate)
                backWords.image = template
                backWords.tintColor = AgentPagePalette.UIColors.ink.resolvedColor(with: traits)
            }
            landingWords.alpha = 0
            sinkingTray.image = ink.tray?.image
            trayFrame = ink.tray?.frame ?? .zero
        }

        /// How long this send runs on the authored motion curves.
        private var referenceDuration: TimeInterval {
            var end = plan?.end ?? 0
            if heldExtra > 0 { end = max(end, fieldShrinkStart + Reference.fieldShrinkSettle) }
            if source.hasAttachments { end = max(end, Reference.photoEnd) }
            return end
        }

        /// Mounts the effect's first frame, the words and the fill where the
        /// field's words and glass are. Call inside the transaction that clears
        /// the field, so the copy and the cleared field show together, and
        /// before the composer lays out without the sent draft, so the glass
        /// keeps its height.
        func mount() {
            guard let stage else { return }
            let behind = stage.behindGlass
            if source.hasAttachments, sinkingTray.image != nil { behind.addSubview(sinkingTray) }
            if hasWords {
                behind.addSubview(fill)
                behind.addSubview(glassClip)
                behind.addSubview(backWords)
                behind.addSubview(landingWords)
            }
            // The send's own layout pass places the held glass.
            stage.setHeldHeight(heldExtra, layout: false)
            draw(at: 0)
        }

        /// Places the first frame again once the send's layout has moved the
        /// composer and the transcript, in the same turn, so the first frame
        /// drawn on screen is placed against them.
        func placeAfterLayout() {
            draw(at: 0)
        }

        /// Starts the motion toward the row once the transcript has laid it out.
        func land(on landing: Landing) {
            guard ticker == nil else { return }
            stopWaitingForRow()
            self.landing = landing
            let rowLines = hasWords ? landing.wordsLines() : nil
            if reflows {
                // The real row's picture of its words: the same layout as the
                // prediction, and the row's own rasterization for the landing.
                #if DEBUG
                SendMorph.debugNote("reflow: predicted lines \(fieldLines.map { "\($0.starts)" } ?? "-") row lines "
                    + "\(rowLines.map { "\($0.starts)" } ?? "-")")
                #endif
                if let text = landing.text() { backWords.image = text }
            }
            if hasWords, let resting = landing.restingBubble {
                var source = self.source
                if !reflows, let field = fieldLines, let row = rowLines, field.width > 0, row.width > 0,
                   field.starts == row.starts {
                    source.wordsScaleToBubble = row.width / field.width
                    wrapsMatch = true
                }
                plan = Plan(source: source, restingBubble: resting)
            }
            // Count the lines of the laid-out sent bubble, not the composer or
            // its prediction. Fit the complete effect to that duration by
            // changing the clock, without changing any of the motion curves.
            let authoredDuration = referenceDuration
            if authoredDuration > 0 {
                let duration = SendEffectSettings.landingTime(forLineCount: rowLines?.starts.count ?? 0,
                                                              oneLineTime: oneLineTime)
                timeline = Timeline(landingTime: duration, referenceDuration: authoredDuration)
            }
            #if DEBUG
            if let plan, let page, let stage {
                logPose(at: 0, plan.pose(at: 0, bubble: landing.bubble() ?? plan.restingBubble),
                        rim: stage.capsuleFrame(in: page).minY)
            }
            if let plan {
                SendMorph.debugNote("land capsule \(source.capsule) bubble \(plan.restingBubble) "
                    + "end \(plan.end) "
                    + "field lines \(fieldLines.map { "\($0.starts) \($0.width)" } ?? "-") "
                    + "row lines \(rowLines.map { "\($0.starts) \($0.width)" } ?? "-") match \(wrapsMatch) "
                    + "reflows \(reflows)")
            }
            #endif
            ticker = FrameTicker { [weak self] time in self?.step(at: time) }
        }


        /// Ends the effect at once and shows the real row.
        func finish(_ reason: String = "interrupted") {
            guard completion != nil else { return }
            #if DEBUG
            SendMorph.debugNote(String(format: "finish (%@) at %.3f s of %.3f s on the effect's clock, %.3f s after the tap",
                                        reason, FrameTicker.now - (clockStart ?? startedAt),
                                        timeline.elapsedTime(for: referenceDuration),
                                       CACurrentMediaTime() - startedAt))
            #endif
            ticker?.stop()
            ticker = nil
            stopWaitingForRow()
            cancelPlacement()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let rowView {
                rowView.transform = .identity
                rowView.backgroundColor = AgentPagePalette.UIColors.bubble
            }
            heldBackBubble?.alpha = 1
            for view in attachmentViews {
                view.transform = .identity
                view.alpha = 1
            }
            attachmentViews = []
            for view in [fill, glassClip, backWords, landingWords, sinkingTray] {
                view.removeFromSuperview()
            }
            stage?.setHeldHeight(0, layout: true)
            landing?.reveal()
            CATransaction.commit()
            let done = completion
            completion = nil
            done?()
        }

        private func step(at timestamp: CFTimeInterval) {
            if let settling = settlingWithoutRow {
                let progress = min(1, max(0, (timestamp - settling.start) / 0.1))
                for (view, alpha) in settling.fading { view.alpha = alpha * CGFloat(1 - progress) }
                if progress == 1 || page?.window == nil { finish("no row to land on") }
                return
            }
            if clockStart == nil { clockStart = timestamp - timeline.elapsedTime(for: 1.0 / 60) }
            let time = timeline.referenceTime(at: timestamp - (clockStart ?? startedAt))
            let end = referenceDuration
            guard time < end, page?.window != nil, !UIAccessibility.isReduceMotionEnabled else {
                finish(time < end ? "left the screen" : "ended")
                return
            }
            lastDrawnTime = time
            draw(at: time)
        }

        /// A rewrite can leave the sent row offscreen. Let the copy settle
        /// where it was drawn instead of following a cell out of the viewport.
        func settleWithoutLanding() {
            guard settlingWithoutRow == nil else { return }
            stopWaitingForRow()
            holdLastPoseWithoutRow()
            let copies = [fill, glassClip, backWords, landingWords, sinkingTray]
            settlingWithoutRow = (FrameTicker.now, copies.filter { !$0.isHidden }.map { ($0, $0.alpha) })
            if ticker == nil { ticker = FrameTicker { [weak self] time in self?.step(at: time) } }
        }

        /// Holds the first frame while the chat still has to draw the row, and
        /// calls `look` on every display frame to try landing again, until the
        /// flight lands, which ends the wait, or `rowWaitLimit` passes. A send
        /// the chat can't draw in the tap's frame gets its row a few frames
        /// later, once the chat's rows for its detail level have been worked
        /// out off the main thread.
        func awaitRow(_ look: @escaping () -> Void) {
            guard rowWait == nil, ticker == nil, completion != nil else { return }
            let start = FrameTicker.now
            rowWait = FrameTicker { [weak self] time in
                guard let self else { return }
                guard time - start < Self.rowWaitLimit else {
                    settleWithoutLanding()
                    return
                }
                look()
            }
        }

        private func stopWaitingForRow() {
            rowWait?.stop()
            rowWait = nil
        }

        private func holdLastPoseWithoutRow() {
            guard usesRowForFlight, let pose = lastPose, let page, let stage else { return }
            rowView?.transform = .identity
            rowView?.backgroundColor = AgentPagePalette.UIColors.bubble
            rowView = nil
            usesRowForFlight = false
            rowShown = false
            landing?.showRow(false)
            let behind = stage.behindGlass
            fill.isHidden = false
            fill.backgroundColor = bubbleColour
            fill.alpha = pose.fillAlpha
            fill.layer.cornerRadius = min(pose.radius, pose.fill.height / 2)
            place(fill, at: pose.fill, in: behind, page: page)
            backWords.isHidden = false
            backWords.alpha = 1
            place(backWords, at: pose.words, in: behind, page: page)
            landingWords.isHidden = false
            landingWords.alpha = 0
        }

        /// A cell has come on screen to draw the message, in place of the row
        /// the effect was drawing or as that row again. The frame drawn last
        /// is drawn again onto that cell before the frame goes to the screen,
        /// so the screen shows it placed and never without the bubble.
        func rowRedisplayed() {
            guard ticker != nil, plan != nil, !isDrawing, settlingWithoutRow == nil else { return }
            // The cell comes on screen in the middle of the transcript's
            // update, before the transcript has scrolled it to its place, so
            // the frame is drawn again once this turn's layout is done, just
            // before it goes to the screen.
            placeBeforeNextCommit()
        }

        /// Draws the frame drawn last once more, after this turn's layout
        /// and just before Core Animation sends the frame to the screen.
        private func placeBeforeNextCommit() {
            guard placement == nil else { return }
            // Core Animation commits at the same point of the run loop with
            // order 2,000,000; a lower order runs first.
            let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 1_999_000
            ) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.placeNow() }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            placement = observer
        }

        private func placeNow() {
            cancelPlacement()
            guard ticker != nil, !isDrawing, let time = lastDrawnTime else { return }
            isDrawing = true
            page?.layoutIfNeeded()
            isDrawing = false
            #if DEBUG
            SendMorph.debugNote(String(format: "frame %.3f s placed again before it was drawn (row bubble %@)", time,
                                       landing?.rowBubble() == nil ? "not found" : "found"))
            #endif
            draw(at: time, again: true)
        }

        private func cancelPlacement() {
            guard let placement else { return }
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), placement, .commonModes)
            self.placement = nil
        }

        private func draw(at time: TimeInterval, again: Bool = false) {
            guard let page, let stage else { return }
            isDrawing = true
            defer { isDrawing = false }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let behind = stage.behindGlass
            if heldExtra > 0 {
                // At rest in the last frames, so ending the effect moves nothing.
                let shrink = time >= referenceDuration - Self.restingFrames
                    ? 1 : CGFloat(Reference.fieldShrink(time, from: fieldShrinkStart))
                stage.setHeldHeight((1 - shrink) * heldExtra, layout: true)
            }
            if source.hasAttachments {
                drawSinkingTray(at: time, in: behind, page: page)
            }
            followReplacedRow()
            if source.hasAttachments {
                drawArrivingAttachments(at: time, in: behind, page: page)
            }
            guard hasWords else { return }
            guard let plan else {
                // Until the row is laid out, the words and the fill stay where
                // the field's words and glass were.
                place(backWords, at: source.field, in: behind, page: page)
                fill.isHidden = source.hasAttachments
                place(fill, at: source.capsule, in: behind, page: page)
                fill.layer.cornerRadius = source.capsuleRadius
                fill.backgroundColor = deepColour
                drawUnderGlass(source.hasAttachments ? nil : (source.capsule, source.capsuleRadius, 1),
                               colour: deepColour, in: behind, page: page, stage: stage)
                return
            }
            guard let bubble = landing?.bubble() else {
                // The row can be missing for a frame while the transcript puts
                // the user's own turn in its place; the effect holds its last
                // frame. A row gone for longer has left the transcript with
                // nothing in its place, so there is nowhere left to land: the
                // effect ends where it is rather than draw the bubble back in
                // the field. Drawn again for a cell the transcript is still
                // placing, the frame is simply left as it was.
                if again { return }
                let since = rowMissingSince ?? time
                #if DEBUG
                if rowMissingSince == nil { SendMorph.debugNote(String(format: "row missing at %.3f s", time)) }
                #endif
                if rowMissingSince == nil { holdLastPoseWithoutRow() }
                rowMissingSince = since
                // Waiting for a missing row is not animation time, so it lasts
                // the same number of real frames at every flight speed.
                if timeline.elapsedTime(for: time - since) >= Self.rowMissingGrace { settleWithoutLanding() }
                return
            }
            rowMissingSince = nil
            let resting = time >= plan.end - Self.restingFrames
            var pose = plan.pose(at: time, bubble: bubble)
            // A spring is a fraction of a point from rest when the effect
            // ends; that last fraction is eased out over a few frames rather
            // than dropped in one.
            let settleStart = plan.end - Self.restingFrames - Self.settlingFrames
            if !resting, time > settleStart, var moving = pose {
                let blend = CGFloat(Motion.ease(time, from: settleStart, to: plan.end - Self.restingFrames))
                moving.fill = CGRect(x: Plan.mix(moving.fill.minX, bubble.minX, blend),
                                     y: Plan.mix(moving.fill.minY, bubble.minY, blend),
                                     width: Plan.mix(moving.fill.width, bubble.width, blend),
                                     height: Plan.mix(moving.fill.height, bubble.height, blend))
                pose = moving
            }
            if resting, let moving = pose {
                // What `drawResting` draws, for the record.
                pose = Pose(fill: bubble, radius: min(UserMessageBubbleView.cornerRadius, bubble.height / 2),
                            fillAlpha: 1, size: 1, words: landing?.textFrame() ?? moving.words, landing: bubble,
                            tint: 1)
            }
            lastPose = pose
            #if DEBUG
            if again, !drawnForTesting.isEmpty {
                drawnForTesting[drawnForTesting.count - 1] = (time, pose)
            } else {
                drawnForTesting.append((time, pose))
                logPose(at: time, pose, rim: stage.capsuleFrame(in: page).minY)
            }
            #endif
            guard let pose else {
                fill.isHidden = true
                drawUnderGlass(nil, colour: deepColour, in: behind, page: page, stage: stage)
                place(backWords, at: source.field, in: behind, page: page)
                return
            }
            let capsule = stage.capsuleFrame(in: page)
            if rowView != nil || (time >= plan.handoffTime && pose.fill.maxY <= capsule.minY - 1),
               drawRow(pose, on: bubble, resting: resting) {
                return
            }
            if resting {
                drawResting(bubble: bubble, in: behind, page: page, stage: stage)
                return
            }
            fill.isHidden = false
            place(fill, at: pose.fill, in: behind, page: page)
            fill.layer.cornerRadius = min(pose.radius, pose.fill.height / 2)
            fill.alpha = pose.fillAlpha
            fill.backgroundColor = Self.mix(deepColour, bubbleColour, pose.tint)
            drawUnderGlass((pose.fill, min(pose.radius, pose.fill.height / 2), pose.fillAlpha),
                           colour: fill.backgroundColor ?? deepColour, in: behind, page: page, stage: stage)

            place(backWords, at: pose.words, in: behind, page: page)

            if handoffStart == nil, !reflows, time >= plan.handoffTime {
                handoffStart = time
            }
            if let handoffStart {
                if !landingDrawn {
                    landingDrawn = true
                    landingWords.image = landing?.words()
                }
                let steps = wrapsMatch ? 1.0 : 3.0
                let blend = landingWords.image == nil ? 0
                    : min(1, max(0, (time - handoffStart) * 60 / steps + 1 / steps))
                landingWords.alpha = blend
                backWords.alpha = 1 - blend
                place(landingWords, at: pose.landing, in: behind, page: page)
            }
        }

        /// Draws the pose with the row's own bubble, moved and scaled onto it,
        /// in the bubble's colour for the pose; at rest, with no transform and
        /// the bubble's own colour. The first time, it shows the row and hides
        /// the copies. Returns false when the row's bubble isn't available.
        private func drawRow(_ pose: Pose, on base: CGRect, resting: Bool) -> Bool {
            #if DEBUG
            if let rowView {
                let current = landing?.rowBubble()
                if current !== rowView || rowView.superview == nil || rowView.window == nil {
                    SendMorph.debugNote(String(format: "flying row changed under the flight at %.3f s: %@",
                                               FrameTicker.now - (clockStart ?? startedAt),
                                               current == nil ? "no row bubble" : current !== rowView
                                                   ? "a different bubble view" : "the bubble left the window"))
                }
            }
            #endif
            guard let row = rowView ?? landing?.rowBubble(), row.superview != nil else { return false }
            if rowView == nil {
                rowView = row
                usesRowForFlight = true
                #if DEBUG
                SendMorph.debugNote(String(format: "the row draws the bubble from %.3f s",
                                           FrameTicker.now - (clockStart ?? startedAt)))
                #endif
                for view in [fill, glassClip, backWords, landingWords] {
                    view.isHidden = true
                }
                heldBackBubble?.alpha = 1
                heldBackBubble = nil
                if !rowShown {
                    rowShown = true
                    landing?.showRow(true)
                }
            }
            if resting {
                row.transform = .identity
                row.backgroundColor = AgentPagePalette.UIColors.bubble
                return true
            }
            guard base.width > 0, base.height > 0 else { return true }
            // One scale on both axes, so the words keep their shape; the
            // bubble's top and right edge sit where the pose puts them.
            let scale = pose.fill.width / base.width
            row.transform = CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale,
                tx: pose.fill.midX - base.midX, ty: pose.fill.minY + scale * base.height / 2 - base.midY)
            row.backgroundColor = pose.tint >= 1
                ? AgentPagePalette.UIColors.bubble : Self.mix(deepColour, bubbleColour, pose.tint)
            return true
        }

        /// The bubble exactly as the row draws it: the row's frame, corner and
        /// colour, and the row's own picture of its words at the row's text
        /// frame, unscaled.
        private func drawResting(bubble: CGRect, in behind: UIView, page: UIView, stage: Stage) {
            fill.isHidden = false
            place(fill, at: bubble, in: behind, page: page)
            #if DEBUG
            if !loggedResting {
                loggedResting = true
                let window = fill.convert(fill.bounds, to: nil)
                SendMorph.debugNote(String(format: "resting bubble %.4f %.4f %.4f %.4f fill in window %.4f %.4f %.4f %.4f",
                                           bubble.minX, bubble.minY, bubble.width, bubble.height,
                                           window.minX, window.minY, window.width, window.height))
            }
            #endif
            fill.layer.cornerRadius = min(UserMessageBubbleView.cornerRadius, bubble.height / 2)
            fill.alpha = 1
            fill.backgroundColor = bubbleColour
            glassClip.isHidden = true
            if reflows {
                landingWords.alpha = 0
                backWords.alpha = 1
                if let text = landing?.textFrame() { place(backWords, at: text, in: behind, page: page) }
            } else {
                if !landingDrawn {
                    landingDrawn = true
                    landingWords.image = landing?.words()
                }
                backWords.alpha = 0
                landingWords.alpha = 1
                place(landingWords, at: bubble, in: behind, page: page)
            }
        }

        /// Draws the deeper part of the bubble that is under the glass: the
        /// bubble's shape, clipped to the capsule's.
        private func drawUnderGlass(_ shape: (frame: CGRect, radius: CGFloat, alpha: CGFloat)?, colour: UIColor,
                                    in behind: UIView, page: UIView, stage: Stage) {
            guard let shape else {
                glassClip.isHidden = true
                return
            }
            let capsule = stage.capsuleFrame(in: page)
            glassClip.isHidden = !capsule.intersects(shape.frame)
            guard !glassClip.isHidden else { return }
            place(glassClip, at: capsule, in: behind, page: page)
            glassClip.layer.cornerRadius = min(capsule.height / 2, ComposerMetrics.capsuleMaximumCornerRadius)
            glassFill.frame = glassClip.convert(shape.frame, from: page)
            glassFill.layer.cornerRadius = shape.radius
            glassFill.alpha = shape.alpha
            glassFill.backgroundColor = colour
        }

        /// Once the transcript reads the message back, the user's own turn
        /// takes the sent row's place, drawn by new views. The flight carries
        /// on with them: the old bubble and attachments are put back as they
        /// were, and the new ones take their part from this frame.
        private func followReplacedRow() {
            guard rowShown, let landing, let current = landing.rowBubble() else { return }
            if let rowView, rowView !== current {
                #if DEBUG
                SendMorph.debugNote(String(format: "the row was replaced under the flight at %.3f s",
                                           FrameTicker.now - (clockStart ?? startedAt)))
                #endif
                rowView.transform = .identity
                rowView.backgroundColor = AgentPagePalette.UIColors.bubble
                self.rowView = current
            }
            if let held = heldBackBubble, held !== current {
                held.alpha = 1
                current.alpha = 0
                heldBackBubble = current
            }
            if let first = attachmentViews.first {
                let fresh = landing.rowAttachments()
                if fresh.first !== first {
                    for view in attachmentViews {
                        view.transform = .identity
                        view.alpha = 1
                    }
                    attachmentViews = fresh
                }
            }
            // A row that has come on screen since is hidden until it is shown
            // here, in the frame the flight places it.
            landing.showRow(true)
        }

        private func drawSinkingTray(at time: TimeInterval, in behind: UIView, page: UIView) {
            guard sinkingTray.image != nil else { return }
            guard time < Reference.photoSink.end else {
                sinkingTray.isHidden = true
                return
            }
            let sink = CGFloat(Motion.ease(time, from: Reference.photoSink.start, to: Reference.photoSink.end))
            let scale = 1 - 0.15 * sink
            let frame = trayFrame.insetBy(dx: trayFrame.width * (1 - scale) / 2,
                                          dy: trayFrame.height * (1 - scale) / 2)
            place(sinkingTray, at: frame, in: behind, page: page)
            sinkingTray.alpha = 1 - sink
        }

        /// The row's own attachments rise from just below their place and fade
        /// in, under the glass where they cross it. The row shows from their
        /// first frame, its bubble held back until the flying bubble hands over
        /// to it, so the attachments need no hand-over at the end.
        private func drawArrivingAttachments(at time: TimeInterval, in behind: UIView, page: UIView) {
            guard time >= Reference.photoArriveFade.start else { return }
            if attachmentViews.isEmpty {
                attachmentViews = landing?.rowAttachments() ?? []
                guard !attachmentViews.isEmpty else { return }
                if !rowShown {
                    rowShown = true
                    if rowView == nil, let bubble = landing?.rowBubble() {
                        bubble.alpha = 0
                        heldBackBubble = bubble
                    }
                    landing?.showRow(true)
                }
            }
            let rise = CGFloat(Motion.ease(time, from: Reference.photoArriveRise.start,
                                           to: Reference.photoArriveRise.end))
            let alpha = CGFloat(Motion.ease(time, from: Reference.photoArriveFade.start,
                                            to: Reference.photoArriveFade.end))
            for view in attachmentViews {
                view.transform = CGAffineTransform(translationX: 0, y: (1 - rise) * Self.arriveDrop)
                view.alpha = alpha
            }
        }

        #if DEBUG
        /// Logs a drawn pose for the recordings' frame tables.
        private func logPose(at time: TimeInterval, _ pose: Pose?, rim: CGFloat) {
            guard let pose else { return }
            SendMorph.debugNote(String(
                format: "pose %.3f fill %.1f %.1f %.1f %.1f words %.1f %.1f %.1f size %.3f tint %.2f rim %.1f",
                time, pose.fill.minX, pose.fill.minY, pose.fill.width, pose.fill.height,
                pose.words.minX, pose.words.minY, pose.words.width, pose.size, pose.tint, rim))
        }
        #endif

        private func place(_ view: UIView, at frame: CGRect, in plane: UIView, page: UIView) {
            view.frame = plane.convert(frame, from: page)
        }

        static func mix(_ a: UIColor, _ b: UIColor, _ t: CGFloat) -> UIColor {
            var (ar, ag, ab, aa): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            var (br, bg, bb, ba): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
            b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
            return UIColor(red: ar + (br - ar) * t, green: ag + (bg - ag) * t,
                           blue: ab + (bb - ab) * t, alpha: aa + (ba - aa) * t)
        }
    }
}
