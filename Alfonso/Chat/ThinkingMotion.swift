import UIKit

/// Owns every animated piece in the composer's glass container. Geometry is
/// sampled into animation tracks once, never recomputed on display ticks, so
/// the render server can finish the shot even while transcript layout is busy.
/// A glass piece's size changes through UIKit keyframes, never through Core
/// Animation tracks on its layer alone: the glass is drawn by views inside the
/// effect view, and a track on the outer layer leaves them at the final size,
/// so a piece that shrinks vanishes at once and one that grows pops in whole.
/// A glass piece is also never faded: an effect view whose resting alpha is 0
/// draws no glass at all while it animates, so a hidden moment is a piece
/// shrunk to a tenth of a point instead (`hiddenSide`).
@MainActor
final class ThinkingMotion {
    static let clearance: CGFloat = 62
    static let glassOverhang: CGFloat = 130
    private static let landing = 0.41
    /// How long the shot's disc takes from the send control to the creature.
    static var shotDuration: TimeInterval { landing }
    /// The cloud, dots and halo flowing back into the creature, end to end.
    static let foldDuration = 0.3
    private static let lobeShapes: [(CGPoint, CGFloat)] = [
        (CGPoint(x: -17, y: 3), 7.6), (CGPoint(x: -7, y: -4), 9.8),
        (CGPoint(x: 6, y: -5), 9.4), (CGPoint(x: 17, y: 1), 8), (CGPoint(x: 0, y: 5), 8.5),
    ]
    private static let lobeOrder = [4, 1, 2, 0, 3]
    private let halo = ThinkingMotion.glass("halo")
    private let bridge = ThinkingMotion.glass("bridge")
    private let stretch = ThinkingMotion.glass("stretch")
    private let dot1 = ThinkingMotion.glass("dot-1")
    private let dot2 = ThinkingMotion.glass("dot-2")
    private let lobes = (0..<5).map { ThinkingMotion.glass("lobe-\($0)") }
    private let lens = CAShapeLayer()
    private let arrow = UIImageView()
    private weak var space: UIView?
    private var creature = CGRect.zero
    private var capsule = CGRect.zero
    private var send = CGRect.zero
    private var draftGrowth: CGFloat = 0
    private(set) var shotAt: TimeInterval?
    private var expected = 0.6
    private var roomTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var foldTask: Task<Void, Never>?
    var waitForFold: @MainActor () async throws -> Void = {
        try await Task.sleep(for: .seconds(ThinkingMotion.foldDuration))
    }
    private let observer = ThinkingMotionObserver()
    /// Bumped whenever a piece gets new keyframes, so an older track that ends
    /// late cannot hide a piece a newer one is still drawing.
    private var trackGenerations: [ObjectIdentifier: Int] = [:]
    private(set) var state = ThinkingState()
    var onRoomChange: ((CGFloat, Bool) -> Void)?
    /// The cloud has folded away.
    var onFolded: (() -> Void)?
    private var pieces: [UIView] { [halo, bridge, stretch, dot1, dot2] + lobes }
    private var center: CGPoint { CGPoint(x: creature.midX, y: creature.midY) }
    private var haloRect: CGRect {
        CGRect(x: creature.minX - 0.5, y: creature.minY - 5.5,
               width: creature.width + 1, height: creature.height + 6)
    }
    private var haloCenter: CGPoint { CGPoint(x: haloRect.midX, y: haloRect.midY) }
    private var haloRadius: CGFloat { haloRect.height / 2 }
    // The creature stays by the last line. Spread the extra distance over
    // both dots and tuck the larger dot clear of the capsule’s straight edge.
    private var firstDotCenter: CGPoint {
        var dot = along(haloRadius + 7.5 + 3.8)
        dot.y -= draftGrowth / 3
        return dot
    }
    private var secondDotCenter: CGPoint {
        CGPoint(x: center.x + 21.9 - min(7, draftGrowth / 6), y: center.y - 47.7 - 2 * draftGrowth / 3)
    }
    private var cloudCenter: CGPoint { CGPoint(x: center.x + 57.3, y: center.y - 66.4 - draftGrowth) }

    init(space: UIView, below creatureView: UIView) {
        self.space = space
        for piece in pieces { space.insertSubview(piece, belowSubview: creatureView) }
        lens.fillColor = AgentPagePalette.UIColors.ink.resolvedColor(with: space.traitCollection).cgColor
        lens.opacity = 0
        space.layer.addSublayer(lens)
        arrow.image = UIImage(systemName: "arrow.up", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))?.withRenderingMode(.alwaysTemplate)
        arrow.tintColor = AgentPagePalette.UIColors.paper
        arrow.contentMode = .center
        arrow.isUserInteractionEnabled = false
        arrow.alpha = 0
        space.addSubview(arrow)
        state.receive(.reduceMotion(UIAccessibility.isReduceMotionEnabled))
        observer.token = NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.receive(.reduceMotion(UIAccessibility.isReduceMotionEnabled)) }
        }
    }

    deinit {
        roomTask?.cancel()
        timeoutTask?.cancel()
        foldTask?.cancel()
    }

    #if DEBUG
    /// The bar the pieces are drawn for, for tests.
    var capsuleForTesting: CGRect { capsule }
    #endif

    func setGeometry(creature: CGRect, capsule: CGRect, send: CGRect, draftGrowth: CGFloat) {
        let moved = !self.creature.isEmpty && (self.creature != creature || self.draftGrowth != draftGrowth)
        self.creature = creature
        self.capsule = capsule
        self.send = send
        self.draftGrowth = draftGrowth
        guard moved else { return }
        switch state.presentation {
        case .formed: showFormed()
        case .glow: place(halo, haloRect)
        default: break
        }
    }

    func receive(_ event: ThinkingState.Event, expected: Double = 0.6) {
        let before = state
        state.receive(event)
        guard state != before else { return }
        if case .send = event { self.expected = expected }
        if state.phase == .accepted, before.phase != .accepted, let id = state.messageID {
            timeoutTask?.cancel()
            timeoutTask = Task { [weak self] in
                let now = SendMorph.FrameTicker.now
                let remaining = max(0, (self?.state.acceptedAt ?? now) + 120 - now)
                do { try await SendMorph.sleep(seconds: remaining) } catch { return }
                guard let self, self.state.messageID == id else { return }
                self.receive(.timeout(at: SendMorph.FrameTicker.now))
            }
        }
        if state.phase == .folding, before.phase != .folding {
            roomTask?.cancel()
            timeoutTask?.cancel()
            onRoomChange?(0, state.visible)
            if state.visible, !state.away { fold() } else { resetPieces() }
            let id = state.messageID!
            foldTask?.cancel()
            let waitForFold = waitForFold
            foldTask = Task { [weak self] in
                do { try await waitForFold() } catch { return }
                guard let self else { return }
                self.receive(.folded(id: id))
                self.onFolded?()
            }
            return
        }
        guard state.presentation != before.presentation else { return }
        switch state.presentation {
        case .hidden:
            roomTask?.cancel()
            if case .away(true) = event {
                // The reader scrolled away from the newest message. The cloud
                // tucks into the creature, but the run goes on, so its room
                // stays under the last message for when they come back.
                if before.presentation == .formed { fold() } else { resetPieces() }
            } else {
                resetPieces()
                onRoomChange?(0, false)
            }
        case .shotAndBud:
            playShotAndBud()
        case .formed:
            if before.presentation == .shotAndBud { accept() }
            else if case .resume = event { growResumedBud() }
            else if case .away = event { growResumedBud() }
            else { showFormed() }
        case .glow:
            roomTask?.cancel()
            resetPieces()
            onRoomChange?(0, true)
            place(halo, haloRect)
            halo.backgroundColor = AgentPagePalette.UIColors.ink.withAlphaComponent(0.08)
            breathe(halo.layer, keyPath: "opacity", period: 2.4, amplitude: 0.18, base: 0.7)
        case .fold: break
        }
    }

    private static func glass(_ name: String) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIGlassEffect())
        view.cornerConfiguration = .capsule()
        view.isUserInteractionEnabled = false
        view.accessibilityIdentifier = "thinking-\(name)"
        view.alpha = 0
        return view
    }

    private func resetPieces() {
        for view in pieces + [arrow] {
            stopAnimations(view)
            view.layer.transform = CATransform3DIdentity
            view.alpha = 0
        }
        halo.backgroundColor = .clear
        lens.removeAllAnimations()
        lens.opacity = 0
        shotAt = nil
    }

    private func along(_ distance: CGFloat) -> CGPoint {
        CGPoint(x: haloCenter.x + 0.361 * distance, y: haloCenter.y - 0.930 * distance)
    }

    private func circle(_ center: CGPoint, _ radius: CGFloat) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }

    private func place(_ view: UIView, _ rect: CGRect, alpha: CGFloat = 1) {
        view.bounds = CGRect(origin: .zero, size: rect.size)
        view.center = CGPoint(x: rect.midX, y: rect.midY)
        view.alpha = alpha
    }

    /// All tracks share a render-server clock, including delayed budding. No
    /// main-thread callback is needed between the arrow, lens and glass bridge.
    private func playShotAndBud() {
        resetPieces()
        let now = SendMorph.FrameTicker.now
        shotAt = now
        #if DEBUG
        SendMorph.debugNote(String(format: "thinking shot from %.3f", now))
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let space {
            lens.fillColor = AgentPagePalette.UIColors.ink.resolvedColor(with: space.traitCollection).cgColor
        }
        track(lens, "path", duration: Self.landing, at: now) { t in
            UIBezierPath(ovalIn: self.shotRect(t)).cgPath
        }
        track(lens, "opacity", duration: Self.landing, at: now) { t in
            t < Self.landing ? 1.0 : 0.0
        }
        lens.opacity = 0
        place(arrow, send, alpha: 0)
        track(arrow.layer, "position", duration: Self.landing, at: now) { t in
            let rect = self.shotRect(t)
            return NSValue(cgPoint: CGPoint(x: rect.midX, y: rect.midY))
        }
        track(arrow.layer, "transform", duration: Self.landing, at: now) { t in
            let u = max(0, (t - 0.11) / 0.3)
            let turn = -.pi / 2 * thinkingEaseInOut(min(1, t / 0.11))
            let scale = max(0.2, pow(1 - u, 1.5))
            return NSValue(caTransform3D: CATransform3DScale(
                CATransform3DMakeRotation(turn, 0, 0, 1), scale, 1, 1))
        }
        track(arrow.layer, "opacity", duration: Self.landing, at: now) { t in
            max(0, 1 - max(0, (t - 0.11) / 0.3) * 2.2)
        }
        // The glass pieces below animate through UIKit, which builds its
        // animations from layer actions, so they must sit outside the
        // transaction above that turns actions off.
        CATransaction.commit()
        frames(stretch, duration: 0.7, at: now, finalAlpha: 0) { t in
            let bulge = self.stretchAmount(t)
            let h = self.capsule.height * (1 - 0.1 * bulge / 7)
            return (CGRect(x: self.capsule.maxX - self.capsule.height,
                           y: self.capsule.midY - h / 2, width: self.capsule.height + bulge, height: h),
                    bulge > 0.3 ? 1 : 0)
        }
        frames(bridge, duration: 0.56, at: now, finalAlpha: 0) { t in
            let h = self.bridgeHeight(t)
            return (CGRect(x: self.center.x, y: (self.center.y + self.capsule.midY - h) / 2,
                           width: self.capsule.minX + 16 - self.center.x, height: max(0.01, h)), h > 0.5 ? 1 : 0)
        }
        frames(halo, duration: 0.6, at: now) { t in
            var rect = self.haloRect
            let rise = 5 * thinkingEaseOut(thinkingClamp((t - 0.3) / 0.3))
            rect.origin.y += 5 - rise
            rect.size.height -= 5 - rise
            return (rect, thinkingClamp((t - 0.27) / 0.07))
        }
        let pace = max(0.25, min(3, expected - Self.landing))
        frames(dot1, duration: pace, at: now + Self.landing) { t in
            (self.bud(thinkingEaseInOut(thinkingClamp(t / pace))).0, t > 0 ? 1 : 0)
        }
        // Pending acceptance, the bud remains attached and breathes at the neck.
        let budAtRest = bud(1).0
        let neckTravel = (haloRadius + 1.5 - haloRadius * 0.55) * 0.05 / 0.85
        breathe(dot1.layer, keyPath: "position.x", period: 1.6, amplitude: 0.361 * neckTravel,
                base: budAtRest.midX, at: now + Self.landing + pace)
        breathe(dot1.layer, keyPath: "position.y", period: 1.6, amplitude: -0.930 * neckTravel,
                base: budAtRest.midY, at: now + Self.landing + pace)
        breathe(dot1.layer, keyPath: "transform.scale", period: 1.6, amplitude: (2.6 * 0.05 / 0.85) / 4.6,
                base: 1, at: now + Self.landing + pace)
        roomTask = Task { [weak self] in
            do { try await SendMorph.sleep(seconds: Self.landing) } catch { return }
            guard let self, self.state.presentation == .shotAndBud || self.state.presentation == .formed else { return }
            self.onRoomChange?(Self.clearance, true)
        }
    }

    /// The side of a shown glass piece's square while it is hidden: a tenth
    /// of a point, which draws nothing. Not zero: a glass piece of zero size
    /// that starts to grow can make the composer's glass container draw, for
    /// one frame, a pale square with sharp edges over the area around the
    /// thinking cloud.
    static let hiddenSide: CGFloat = 0.1

    /// Where a piece is drawn for a sample of its track: the sample's rect,
    /// or, when the sample hides it, a `hiddenSide` square at its centre.
    static func shownRect(_ rect: CGRect, alpha: CGFloat) -> CGRect {
        guard alpha <= 0.01 || rect.width < hiddenSide || rect.height < hiddenSide else { return rect }
        return CGRect(x: rect.midX - hiddenSide / 2, y: rect.midY - hiddenSide / 2, width: hiddenSide, height: hiddenSide)
    }

    private func stretchAmount(_ t: Double) -> CGFloat {
        if t < 0.12 { return 7 * thinkingEaseOut(t / 0.12) }
        return 7 * exp(-(t - 0.12) * 10) * cos((t - 0.12) * 14)
    }

    private func bridgeHeight(_ t: Double) -> CGFloat {
        22 * thinkingEaseOut(thinkingClamp((t - 0.27) / 0.07))
            * (1 - pow(thinkingClamp((t - 0.43) / 0.13), 2))
    }

    private func shotRect(_ t: Double) -> CGRect {
        guard t >= 0.11 else { return send }
        let u = thinkingClamp((t - 0.11) / 0.3)
        let left = send.minX - (send.minX - center.x) * u * u
        let right = min(send.maxX - (send.maxX - center.x) * pow(u, 3.2),
                        capsule.maxX + max(0, stretchAmount(t)) - 4)
        var h = max(1.5, send.height * pow(1 - u, 1.5))
        if left < capsule.minX + 10 { h = min(h, max(1.5, bridgeHeight(t) - 8)) }
        let y = send.midY + (center.y - send.midY) * u
        return CGRect(x: left, y: y - h / 2, width: max(0.01, right - left), height: h)
    }

    private func bud(_ progress: Double) -> (CGRect, CGFloat) {
        let distance = haloRadius * 0.55 + (haloRadius + 1.5 - haloRadius * 0.55) * progress
        return (circle(along(distance), 2 + 2.6 * progress), 1)
    }

    private func growResumedBud() {
        resetPieces()
        place(halo, haloRect)
        accept(from: bud(0).0)
        onRoomChange?(Self.clearance, true)
    }

    private func accept(from origin: CGRect? = nil) {
        let now = SendMorph.FrameTicker.now
        let delay = max(0, Self.landing - (now - (shotAt ?? now - Self.landing)))
        let at = now + delay
        #if DEBUG
        SendMorph.debugNote(String(format: "thinking accept at %.3f, delay %.3f, shot at %.3f", now, delay, shotAt ?? -1))
        #endif
        let from = origin ?? (delay > 0 ? bud(0).0 : visibleRect(dot1))
        stopAnimations(dot1)
        frames(dot1, duration: 0.18, at: at) { t in
            (thinkingLerp(from, self.circle(self.firstDotCenter, 3.8), thinkingEaseOut(t / 0.18)), delay > 0 && t == 0 ? 0 : 1)
        }
        frames(dot2, duration: 0.22, at: at + 0.08) { t in
            let p = thinkingClamp(t / 0.22)
            let c = thinkingLerp(self.firstDotCenter, self.secondDotCenter, thinkingEaseOut(p))
            return (self.circle(c, max(0.01, 5.6 * thinkingSpring(p))), p > 0 ? 1 : 0)
        }
        for (slot, index) in Self.lobeOrder.enumerated() {
            let (offset, radius) = Self.lobeShapes[index]
            frames(lobes[index], duration: 0.2, at: at + 0.16 + Double(slot) * 0.04) { t in
                let p = thinkingClamp(t / 0.2)
                let c = CGPoint(x: self.cloudCenter.x + offset.x * thinkingEaseOut(p),
                                y: self.cloudCenter.y + offset.y * thinkingEaseOut(p))
                return (self.circle(c, max(0.01, radius * thinkingSpring(p))), p > 0 ? 1 : 0)
            }
        }
        startBreathing(at: at + 0.6)
    }

    private func showFormed() {
        resetPieces()
        place(halo, haloRect)
        place(dot1, circle(firstDotCenter, 3.8))
        place(dot2, circle(secondDotCenter, 5.6))
        for (index, shape) in Self.lobeShapes.enumerated() {
            place(lobes[index], circle(CGPoint(x: cloudCenter.x + shape.0.x,
                                              y: cloudCenter.y + shape.0.y), shape.1))
        }
        startBreathing(at: SendMorph.FrameTicker.now)
        onRoomChange?(Self.clearance, true)
    }

    private func startBreathing(at: TimeInterval) {
        breathe(halo.layer, keyPath: "position.y", period: 2.4, amplitude: -0.4, base: haloRect.midY, at: at)
        for (index, view) in ([dot1, dot2] + lobes).enumerated() {
            let delay = index == 0 ? 0.0 : index == 1 ? 0.18 : 0.36
            track(view.layer, "transform.scale", duration: 1.8, at: at, repeats: true, name: "pulse") { t in
                let phase = t - delay
                let amplitude = index == 0 ? 0.18 : index == 1 ? 0.15 : 0.05
                return 1 + amplitude * exp(-pow(phase / 0.12, 2))
            }
        }
        for (index, view) in lobes.enumerated() {
            let phase = Double(index) * 1.3
            // Each lobe breathes around its resting place in the cloud. That
            // is where its last frame leaves it, so this matches the view's
            // centre once its growth has been set, even when that growth
            // starts later (as it does in a slowed or stepped recording).
            let x = cloudCenter.x + Self.lobeShapes[index].0.x
            let y = cloudCenter.y + Self.lobeShapes[index].0.y
            breathe(view.layer, keyPath: "position.x", period: 3.1, amplitude: 0.8, base: x, phase: phase, at: at)
            breathe(view.layer, keyPath: "position.y", period: 3.4, amplitude: 1, base: y, at: at)
            track(view.layer, "position.y", duration: 2.9, at: at, repeats: true,
                  name: "drift", additive: true) { t in 0.8 * cos(2 * .pi * t / 2.9 + phase) }
            // Additive scale lets the slow breath and traveling pulse coexist.
            track(view.layer, "transform.scale", duration: 2.6, at: at, repeats: true,
                  name: "breath", additive: true) { t in 0.06 * sin(2 * .pi * t / 2.6 + phase) }
        }
    }

    private func fold() {
        let now = SendMorph.FrameTicker.now
        lens.removeAllAnimations()
        lens.opacity = 0
        arrow.layer.removeAllAnimations()
        arrow.alpha = 0
        // The bubble flows back the way it came: the cloud gathers into the
        // second dot, the second dot into the first, the first into the halo,
        // and the halo settles onto the creature. Each piece starts moving as
        // the one before it arrives, so the container merges them on the way.
        // Glass ignores a gradual fade, so pieces shrink at full strength and
        // are hidden on their last frame.
        let creatureCircle = circle(center, creature.width / 2)
        for view in pieces {
            let from = visibleRect(view)
            let alpha = CGFloat(view.layer.presentation()?.opacity ?? view.layer.opacity)
            stopAnimations(view)
            view.layer.transform = CATransform3DIdentity
            let isCloud = lobes.contains { $0 === view }
            let (delay, duration, target): (Double, Double, CGRect) =
                isCloud ? (0, 0.14, circle(secondDotCenter, 0.01))
                : view === dot2 ? (0.07, 0.13, circle(firstDotCenter, 0.01))
                : view === dot1 ? (0.14, 0.1, circle(along(haloRadius * 0.4), 0.01))
                : view === halo ? (0.2, 0.1, creatureCircle)
                : (0, 0.1, circle(CGPoint(x: from.midX, y: from.midY), 0.01))
            frames(view, duration: delay + duration, at: now, finalAlpha: 0) { t in
                let p = thinkingEaseInOut(thinkingClamp((t - delay) / duration))
                let rect = self.state.reducesMotion ? from : thinkingLerp(from, target, p)
                return (rect, alpha)
            }
        }
    }

    private func visibleRect(_ view: UIView) -> CGRect {
        guard let layer = view.layer.presentation() else { return view.frame }
        return CGRect(x: layer.position.x - layer.bounds.width / 2,
                      y: layer.position.y - layer.bounds.height / 2,
                      width: layer.bounds.width, height: layer.bounds.height)
    }

    /// Moves and sizes a glass piece through UIKit keyframes, so the views
    /// that draw its glass follow every step and the container can merge it
    /// with its neighbours along the way. The piece holds its first frame until
    /// `at`. A sample whose alpha is 0 becomes a piece shrunk to `hiddenSide`
    /// at the same centre, and a `finalAlpha` of 0 hides the piece once the
    /// track ends.
    private func frames(_ view: UIView, duration: Double, at: TimeInterval, finalAlpha: CGFloat = 1,
                        sample: (Double) -> (CGRect, CGFloat)) {
        func shown(_ value: (CGRect, CGFloat)) -> CGRect { Self.shownRect(value.0, alpha: value.1) }
        let generation = (trackGenerations[ObjectIdentifier(view)] ?? 0) + 1
        trackGenerations[ObjectIdentifier(view)] = generation
        UIView.performWithoutAnimation {
            place(view, shown(sample(0)))
            view.layoutIfNeeded()
        }
        let steps = max(2, Int(ceil(duration * 60)))
        let rects = (1...steps).map { shown(sample(duration * Double($0) / Double(steps))) }
        let begin = { [weak self, weak view] in
            guard let self, let view, self.trackGenerations[ObjectIdentifier(view)] == generation else { return }
            self.animate(view, through: rects, duration: duration, at: at, finalAlpha: finalAlpha, generation: generation)
        }
        // Each UIKit keyframe costs the main thread tens of microseconds to
        // build, so the bud, which grows for as long as the reply is expected
        // (up to 180 steps), would add milliseconds to the tap that sends. A
        // track that starts at least `laterTrackLead` from now, as the bud does
        // once the shot lands, is built on the main queue's next turn instead;
        // UIKit's delay still starts it on the render server's clock, on time.
        if at - SendMorph.FrameTicker.now > Self.laterTrackLead {
            DispatchQueue.main.async(execute: begin)
        } else {
            begin()
        }
    }

    /// How far ahead a track must start to be built on the next turn.
    private static let laterTrackLead: TimeInterval = 0.05

    private func animate(_ view: UIView, through rects: [CGRect], duration: Double, at: TimeInterval,
                         finalAlpha: CGFloat, generation: Int) {
        let steps = rects.count
        SendMorph.afterDelay(max(0, at - SendMorph.FrameTicker.now)) { [weak self, weak view] delay in
            guard let self, let view, self.trackGenerations[ObjectIdentifier(view)] == generation else { return }
            UIView.animateKeyframes(
                withDuration: duration, delay: delay,
                options: [.calculationModeLinear, .allowUserInteraction]
            ) {
                for (index, rect) in rects.enumerated() {
                    UIView.addKeyframe(
                        withRelativeStartTime: Double(index) / Double(steps),
                        relativeDuration: 1 / Double(steps)
                    ) {
                        self.place(view, rect)
                        view.layoutIfNeeded()
                    }
                }
            } completion: { [weak self, weak view] _ in
                guard let self, let view, finalAlpha < 0.01,
                      self.trackGenerations[ObjectIdentifier(view)] == generation else { return }
                view.alpha = 0
            }
        }
    }

    /// Removes running animations from a piece and every layer inside it,
    /// where UIKit keyframes also leave tracks. A track still waiting to be
    /// built for the piece is dropped too.
    private func stopAnimations(_ view: UIView) {
        trackGenerations[ObjectIdentifier(view)] = (trackGenerations[ObjectIdentifier(view)] ?? 0) + 1
        func clear(_ layer: CALayer) {
            layer.removeAllAnimations()
            layer.sublayers?.forEach(clear)
        }
        clear(view.layer)
    }

    private func breathe(_ layer: CALayer, keyPath: String, period: Double, amplitude: Double,
                         base: Double, phase: Double = 0, at: TimeInterval = SendMorph.FrameTicker.now) {
        track(layer, keyPath, duration: period, at: at, repeats: true, name: "breath") { t in
            base + amplitude * sin(2 * .pi * t / period + phase)
        }
    }

    private func track(_ layer: CALayer, _ keyPath: String, duration: Double, at: TimeInterval,
                       repeats: Bool = false, name: String = "geometry", additive: Bool = false,
                       sample: (Double) -> Any) {
        let count = max(2, Int(ceil(duration * 120)))
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.preferredFrameRateRange = AppFrameRate.standard
        animation.values = (0...count).map { sample(duration * Double($0) / Double(count)) }
        animation.duration = duration
        animation.beginTime = SendMorph.layerTime(at, in: layer)
        animation.isAdditive = additive
        if repeats {
            animation.repeatCount = .infinity
        } else {
            animation.fillMode = .both
        }
        layer.add(animation, forKey: "thinking.\(name).\(keyPath)")
    }
}

private final class ThinkingMotionObserver: @unchecked Sendable {
    var token: NSObjectProtocol?
    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

private func thinkingClamp(_ x: Double) -> Double { min(1, max(0, x)) }
private func thinkingEaseOut(_ x: Double) -> Double { 1 - pow(1 - thinkingClamp(x), 2) }
private func thinkingEaseInOut(_ x: Double) -> Double {
    x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2
}
private func thinkingSpring(_ x: Double) -> Double { x <= 0 ? 0 : 1 - exp(-6 * x) * cos(9 * x) }
private func thinkingLerp(_ a: CGPoint, _ b: CGPoint, _ f: Double) -> CGPoint {
    CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
}
private func thinkingLerp(_ a: CGRect, _ b: CGRect, _ f: Double) -> CGRect {
    CGRect(x: a.minX + (b.minX - a.minX) * f, y: a.minY + (b.minY - a.minY) * f,
           width: a.width + (b.width - a.width) * f, height: a.height + (b.height - a.height) * f)
}
