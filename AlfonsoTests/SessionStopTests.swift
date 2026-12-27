import CoreHaptics
import CryptoKit
import Foundation
import Network
import SubcFed
import Testing
import UIKit
@testable import Alfonso

private enum StopSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-stop-v1")
    static func data(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name)) }
    static func body(_ name: String) throws -> Data {
        try FedManagementClient.decodeReply(body: data(name), method: FedOperation.sessionDetails.rawValue)
    }
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static let session = "ses_e82d035a7ffeFAtBg5sNRs6C7C"
    static let run = "run_9fdc4eab27776d24a0532f07"
    static let request = "78241690-be71-4428-90d0-6f54f8de6719"
}

private enum HeldStopSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-stop-held-v1")
    static func data(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name)) }
    static func body(_ name: String, method: String = FedOperation.sessionDetails.rawValue) throws -> Data {
        try FedManagementClient.decodeReply(body: data(name), method: method)
    }
    static let session = "ses_126dd595aa34447d9216fba52636420d"
    static let run = "run-sid-MkGtR25mxPC4FNIhc2qW63"
    static let nextRun = "run-sid-FSEDpVm9AFU6biTZgctpS4"
    static let request = "occi-stop-striatum-held-1112"
}

@MainActor
struct SessionStopTests {
    @Test func composerSwitchesBetweenStopAndSendWithoutChangingHeightAndRendersBothThemes() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let client = StopClient(details: try StopSamples.body("52-stop-details-running.json"), refusal: "unsupported")
            let controller = AlfonChatViewController(agentLabel: "Alfonso", session: UUID().uuidString,
                sender: StopScreenSender(), client: client, harness: "opencode", levelWiring: .fixture(), isForeground: { false },
                sessionRoute: .occipital)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 640)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { controller.invalidateSessionRoute(); window.isHidden = true; window.rootViewController = nil }
            controller.view.layoutIfNeeded()
            let container = try #require(descendants(controller.view).compactMap { $0 as? ScreenComposerContainer }.first)
            let button = try #require(descendants(container).compactMap { $0 as? UIButton }
                .first { $0.accessibilityIdentifier == "message-composer-send" })
            let field = try #require(descendants(container).compactMap { $0 as? ComposerTextField }.first)
            await wait { button.accessibilityLabel == "Stop" && !button.isHidden }
            controller.view.layoutIfNeeded()
            let height = container.requiredHeight
            #expect(button.isEnabled)
            let stopFrame = button.frame
            let restingCapsule = container.capsuleFrame(in: container)
            let restingButton = button.convert(button.bounds, to: container)
            let capsuleContent = try #require(button.superview)
            try #require(!field.isFirstResponder)

            // A non-empty draft keeps its writing width even without focus so
            // the sent words keep their lines. The button travels with the capsule.
            field.text = "Steer the turn"
            controller.textViewDidChange(field)
            controller.view.layoutIfNeeded()
            #expect(button.accessibilityLabel == "Send message")
            #expect(container.requiredHeight == height)
            let writingCapsule = container.capsuleFrame(in: container)
            let writingButton = button.convert(button.bounds, to: container)
            let travel = writingCapsule.maxX - restingCapsule.maxX
            #expect(travel == ComposerMetrics.restingSideMargin - ComposerMetrics.editingSideMargin)
            #expect(writingButton.offsetBy(dx: -travel, dy: 0) == restingButton)
            #expect(field.bounds.width == controller.view.bounds.width - 133)
            let trailingInset = restingCapsule.maxX - restingButton.maxX
            let sawCapsuleTravel = await WatchTestSupport.eventually {
                let edge = SendMorph.presentedFrame(of: capsuleContent, in: container).maxX
                guard edge > restingCapsule.maxX + 0.5, edge < writingCapsule.maxX - 0.5 else { return false }
                let drawnButton = SendMorph.presentedFrame(of: button, in: container)
                #expect(abs(edge - drawnButton.maxX - trailingInset) <= 0.5)
                return true
            }
            #expect(sawCapsuleTravel, "The unfocused composer should animate to its writing width")
            field.text = ""
            controller.textViewDidChange(field)
            controller.view.layoutIfNeeded()
            #expect(button.accessibilityLabel == "Stop")

            try #require(field.becomeFirstResponder())
            controller.view.layoutIfNeeded()
            await wait {
                abs(SendMorph.presentedFrame(of: capsuleContent, in: container).maxX - writingCapsule.maxX) <= 0.5
            }
            #expect(button.accessibilityLabel == "Stop")
            let focusedStop = button.convert(button.bounds, to: container)
            #expect(focusedStop == writingButton)
            field.text = "Steer the turn"
            controller.textViewDidChange(field)
            controller.view.layoutIfNeeded()
            #expect(button.accessibilityLabel == "Send message")
            #expect(button.convert(button.bounds, to: container) == focusedStop)
            #expect(container.requiredHeight == height)
            field.text = ""
            controller.textViewDidChange(field)
            controller.view.layoutIfNeeded()
            #expect(button.accessibilityLabel == "Stop")
            #expect(button.convert(button.bounds, to: container) == focusedStop)
            try #require(field.resignFirstResponder())
            controller.view.layoutIfNeeded()
            await wait {
                abs(SendMorph.presentedFrame(of: capsuleContent, in: container).maxX - restingCapsule.maxX) <= 0.5
            }
            try render(window, name: "\(style == .light ? "light" : "dark")-stop")
            #expect(button.accessibilityActivate())
            let confirmation = try #require(controller.presentedViewController as? PaperConfirmationController)
            #expect(await client.stops.isEmpty)
            await wait { !confirmation.isBeingPresented }
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
            #expect(["Stop the reply?", "Stop", "Cancel"].allSatisfy(labels.contains))
            try render(window, name: "\(style == .light ? "light" : "dark")-stop-confirmation")
            let cancel = try #require(descendants(confirmation.view).compactMap { $0 as? PaperButton }
                .first { $0.accessibilityLabel == "Cancel" })
            let cancelCentre = cancel.convert(CGPoint(x: cancel.bounds.midX, y: cancel.bounds.midY), to: window)
            let hit = window.hitTest(cancelCentre, with: nil)
            try #require(hit === cancel || hit?.isDescendant(of: cancel) == true)
            cancel.sendActions(for: .touchUpInside)
            await wait { controller.presentedViewController == nil }
            button.sendActions(for: .touchUpInside)
            #expect(await client.stops.isEmpty)
            let hint = try #require(descendants(controller.view).compactMap { $0 as? UILabel }
                .first { $0.text == "Hold to stop" })
            #expect(hint.textColor.resolvedColor(with: hint.traitCollection)
                == AgentPagePalette.UIColors.inkSoft.resolvedColor(with: hint.traitCollection))
            try render(window, name: "\(style == .light ? "light" : "dark")-hold-hint")
            await wait { hint.text != "Hold to stop" }
            let plainStop = snapshot(window)
            container.beginStopHold()
            let adornment = try #require(descendants(container).first { $0.accessibilityIdentifier == "message-composer-stop-hold" })
            let ring = try #require(adornment.layer.sublayers?.compactMap { $0 as? CAShapeLayer }
                .first { $0.name == "stop-hold-ring" })
            let track = try #require(adornment.layer.sublayers?.compactMap { $0 as? CAShapeLayer }
                .first { $0.name == "stop-hold-track" })
            #expect(ring.animation(forKey: "hold")?.duration == HoldToConfirm.stopDuration)
            #expect(ring.lineWidth == 3 && track.lineWidth == 3)
            #expect(track.strokeEnd == 1)
            #expect(adornment.frame == button.convert(button.bounds, to: container).insetBy(dx: -6, dy: -6))
            #expect(container.bounds.contains(adornment.frame))
            container.setStopHoldProgressForTesting(0.5)
            #expect(ring.strokeEnd == 0.5)
            #expect(ring.animation(forKey: "hold") == nil)
            #expect(container.requiredHeight == height)
            #expect(button.frame == stopFrame)
            let halfHold = snapshot(window)
            try assertStopRingPixels(plain: plainStop, holding: halfHold,
                buttonFrame: button.convert(button.bounds, to: window), traits: window.traitCollection,
                theme: style == .light ? "light" : "dark")
            try render(window, name: "\(style == .light ? "light" : "dark")-mid-hold", image: halfHold)
            container.updateStopHold(.began)
            #expect(!button.isEnabled)
            #expect(descendants(button).compactMap { $0 as? UIActivityIndicatorView }.contains { $0.isAnimating })
            #expect(container.requiredHeight == height)
            try render(window, name: "\(style == .light ? "light" : "dark")-stopping")
            await wait { button.isHidden }
            controller.view.layoutIfNeeded()
            let notice = try #require(descendants(controller.view).compactMap { $0 as? UILabel }
                .first { $0.text == SessionStop.unavailableMessage })
            #expect(notice.textColor.resolvedColor(with: notice.traitCollection)
                == AgentPagePalette.UIColors.inkSoft.resolvedColor(with: notice.traitCollection))
            #expect(container.requiredHeight == height)
            try render(window, name: "\(style == .light ? "light" : "dark")-unavailable")
        }
    }

    private func stopComposer() throws -> (ScreenComposerContainer, UIButton) {
        let container = ScreenComposerContainer(field: ComposerTextField())
        container.setChrome(attachOffered: false, attachEnabled: false, attachmentSources: .none,
            hasSendControl: true, isSending: false, attachments: [], showsStop: true, stopRunID: "run")
        container.setLayout(editing: false, stacked: false, hasSendControl: true, attachmentRow: .none)
        container.frame = CGRect(x: 0, y: 0, width: 393, height: container.requiredHeight)
        container.layoutIfNeeded()
        let button = try #require(descendants(container).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "message-composer-send" })
        return (container, button)
    }

    @Test func stopHoldUsesTheQuotaRulesAndRecognitionSendsExactlyOnce() throws {
        #expect(HoldToConfirm.duration == 1.5)
        #expect(HoldToConfirm.stopDuration == 1.5)
        #expect(HoldToConfirm.allowedMovement == 40)
        #expect(try Haptics.HoldRamp.pattern(duration: HoldToConfirm.duration).duration == 2)
        #expect(SavedResetControl.holdSeconds == HoldToConfirm.duration)
        let quotaSource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Shared/UIKit/PaperHoldButton.swift")
        #expect(try String(contentsOf: quotaSource, encoding: .utf8)
            .contains("hypot(location.x - start.x, location.y - start.y) <= HoldToConfirm.allowedMovement"))
        #expect(SavedResetControl.button(width: 320, action: {}).make() is PaperHoldButton)
        let (container, button) = try stopComposer()
        let gesture = try #require(button.gestureRecognizers?.compactMap { $0 as? UILongPressGestureRecognizer }.first)
        // Stop, the saved reset and commands all hold for 1.5 s, as on the desktop.
        #expect(gesture.minimumPressDuration == HoldToConfirm.stopDuration)
        #expect(gesture.allowableMovement == 40)
        var stops = 0
        container.onStop = { stops += 1 }
        container.beginStopHold()
        #expect(stops == 0)
        container.updateStopHold(.began)
        container.updateStopHold(.began)
        container.updateStopHold(.ended)
        #expect(stops == 1)
    }

    @Test(arguments: [UIGestureRecognizer.State.ended, .cancelled, .failed])
    func releasingOrCancellingBeforeRecognitionNeverStops(_ state: UIGestureRecognizer.State) throws {
        let (container, _) = try stopComposer()
        var stops = 0
        container.onStop = { stops += 1 }
        container.beginStopHold()
        container.updateStopHold(state)
        container.updateStopHold(.began)
        #expect(stops == 0)
    }

    @Test func movingOffTheButtonOrChangingTheDraftCancelsTheHold() throws {
        let (container, button) = try stopComposer()
        var stops = 0
        var sends = 0
        container.onStop = { stops += 1 }
        container.onSend = { sends += 1 }
        let gesture = try #require(button.gestureRecognizers?.compactMap { $0 as? ComposerStopHoldRecognizer }.first)
        container.beginStopHold()
        gesture.cancelIfOutside(CGPoint(x: -1, y: 0))
        container.updateStopHold(.began)
        #expect(stops == 0)
        container.beginStopHold()
        container.setChrome(attachOffered: false, attachEnabled: false, attachmentSources: .none,
            hasSendControl: true, isSending: false, attachments: [])
        container.updateStopHold(.began)
        #expect(stops == 0)
        button.sendActions(for: .touchUpInside)
        #expect(sends == 1)
    }

    @Test func voiceOverActivationRequiresExplicitConfirmationAndCannotStopAnotherRun() throws {
        let (container, button) = try stopComposer()
        var confirm: (() -> Void)?
        var stops = 0
        container.onStop = { stops += 1 }
        container.onConfirmStop = { confirm = $0 }
        #expect(button.accessibilityCustomActions?.map(\.name) == ["Stop the reply"])
        #expect(button.accessibilityActivate())
        #expect(stops == 0)
        confirm = nil
        #expect(stops == 0)
        #expect(button.accessibilityActivate())
        confirm?()
        confirm?()
        #expect(stops == 1)
        #expect(button.accessibilityActivate())
        container.setChrome(attachOffered: false, attachEnabled: false, attachmentSources: .none,
            hasSendControl: true, isSending: false, attachments: [], showsStop: true, stopRunID: "next")
        confirm?()
        #expect(stops == 1)
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private func snapshot(_ window: UIWindow) -> UIImage {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            #expect(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
    }

    private func render(_ window: UIWindow, name: String, image: UIImage? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["ALFONSO_STOP_RENDER_DIRECTORY"] else { return }
        if let names = ProcessInfo.processInfo.environment["ALFONSO_STOP_RENDER_NAMES"],
           !names.split(separator: ",").contains(Substring(name)) { return }
        let folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try #require((image ?? snapshot(window)).pngData())
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }

    private func assertStopRingPixels(
        plain: UIImage, holding: UIImage, buttonFrame: CGRect, traits: UITraitCollection, theme: String
    ) throws {
        let baselineData = try #require(plain.pngData())
        let holdingData = try #require(holding.pngData())
        let baselineImage = try #require(UIImage(data: baselineData)?.cgImage)
        let holdingImage = try #require(UIImage(data: holdingData)?.cgImage)
        let baseline = ComponentSnapshots.pixels(baselineImage)
        let pixels = ComponentSnapshots.pixels(holdingImage)
        let scale = CGFloat(holdingImage.width) / holding.size.width
        let center = CGPoint(x: buttonFrame.midX, y: buttonFrame.midY)
        func rgb(_ bytes: [UInt8], radius: CGFloat, angle: CGFloat = 0) -> [Int] {
            let x = Int(((center.x + cos(angle) * radius) * scale).rounded())
            let y = Int(((center.y + sin(angle) * radius) * scale).rounded())
            let offset = (y * holdingImage.width + x) * 4
            return (0..<3).map { Int(bytes[offset + $0]) }
        }
        func difference(_ a: [Int], _ b: [Int]) -> Int { zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        AgentPagePalette.UIColors.ink.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let ink = [red, green, blue].map { Int(($0 * 255).rounded()) }
        // Expected radii come from the requested 3-point gap and 3-point stroke,
        // independently of the implementation's metrics and layer frames.
        let radius = buttonFrame.width / 2 + 3 + 1.5
        let progress = rgb(pixels, radius: radius)
        let progressBase = rgb(baseline, radius: radius)
        let track = rgb(pixels, radius: radius, angle: .pi)
        let trackBase = rgb(baseline, radius: radius, angle: .pi)
        let progressDelta = difference(progress, progressBase)
        let trackDelta = difference(track, trackBase)
        #expect(difference(progress, ink) < 60)
        #expect(progressDelta > 150)
        #expect(trackDelta > 12 && trackDelta < progressDelta / 2)
        var progressSamples = 0, trackSamples = 0, clearGapSamples = 0, clearOutsideSamples = 0
        for degrees in stride(from: -60, through: 60, by: 30) {
            let angle = CGFloat(degrees) * .pi / 180
            for offset in [CGFloat(-1), 0, 1] {
                let arc = rgb(pixels, radius: radius + offset, angle: angle)
                if difference(arc, ink) < 60 { progressSamples += 1 }
                let faint = difference(rgb(pixels, radius: radius + offset, angle: angle + .pi),
                                       rgb(baseline, radius: radius + offset, angle: angle + .pi))
                if faint > 6 && faint < progressDelta / 2 { trackSamples += 1 }
                let gapRadius = buttonFrame.width / 2 + 1.5 + offset / 2
                if difference(rgb(pixels, radius: gapRadius, angle: angle),
                              rgb(baseline, radius: gapRadius, angle: angle)) < 12 { clearGapSamples += 1 }
                if difference(rgb(pixels, radius: radius + 3.5 + offset / 2, angle: angle),
                              rgb(baseline, radius: radius + 3.5 + offset / 2, angle: angle)) < 12 { clearOutsideSamples += 1 }
            }
        }
        #expect(progressSamples >= 12)
        #expect(trackSamples >= 12)
        #expect(clearGapSamples == 15)
        #expect(clearOutsideSamples == 15)
        let evidence: [String: Any] = [
            "theme": theme, "buttonFrame": [buttonFrame.minX, buttonFrame.minY, buttonFrame.width, buttonFrame.height], "scale": scale,
            "strokeCenterRadiusPoints": radius, "inkRGB": ink,
            "progressRGB": progress, "progressBaselineRGB": progressBase, "progressDelta": progressDelta,
            "trackRGB": track, "trackBaselineRGB": trackBase, "trackDelta": trackDelta,
            "progressInkSamples": progressSamples, "trackVisibleSamples": trackSamples,
            "clearGapSamples": clearGapSamples, "clearOutsideSamples": clearOutsideSamples,
            "samplesPerRegion": 15,
        ]
        print("STOP_RING_PIXELS " + String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: .sortedKeys), as: UTF8.self))
    }

    @Test func recordedStopAndRepeatTraverseTheRealConnectionWithoutIdentity() async throws {
        let peer = StopWirePeer()
        let profile = try FedPeerProfile(
            peerIdentity: "stop-test", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(profile: profile,
            keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: StopDialFactory(peer: peer))
        try await session.connect()
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "stop-test"),
            account: FedSettings(), dialOverride: { session })
        let routed = try #require(ModuleRoutedClient.sessionSender(over: manager))
        let stop = SessionStop(client: routed, route: .occipital, session: StopSamples.session, harness: "opencode",
                               makeRequestID: { StopSamples.request })
        stop.open()
        await wait { stop.offered }
        for prefix in ["53-stop", "54-stop-repeat"] {
            await peer.answerStop(try StopSamples.data(prefix + ".json"))
            if prefix == "53-stop" {
                stop.stop()
                await wait { !stop.isStopping }
                #expect(!stop.offered)
            } else {
                let request = try #require(JSONSerialization.jsonObject(with: StopSamples.data(prefix + ".request.json")) as? [String: String])
                _ = try await routed.call(method: FedOperation.sessionStop.rawValue, params: request)
            }
            let call = try #require(await peer.stops.last)
            #expect(call.module == "occipital")
            #expect(call.method == FedOperation.sessionStop.rawValue)
            #expect(call.params == (try StopSamples.data(prefix + ".request.json")))
            #expect(call.wireBody.range(of: try StopSamples.data(prefix + ".request.json")) != nil)
        }
        #expect(await peer.stops.count == 2)
        for prefix in ["55-stop-unknown-run", "56-stop-broca"] {
            let request = try #require(JSONSerialization.jsonObject(with: StopSamples.data(prefix + ".request.json")) as? [String: String])
            await peer.answerStop(try StopSamples.data(prefix == "56-stop-broca" ? prefix + ".refusal.json" : prefix + ".json"))
            do {
                let data = try await routed.call(method: FedOperation.sessionStop.rawValue, params: request)
                #expect(prefix == "55-stop-unknown-run")
                let answer = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
                #expect(answer["state"] == "not_active")
            } catch {
                #expect(prefix == "56-stop-broca")
                #expect(error.managementCode == "unsupported")
            }
            #expect(await peer.stops.last?.params == (try StopSamples.data(prefix + ".request.json")))
        }
        await session.disconnect()
    }

    private func coordinator(_ client: any ManagementClient, route: SessionRoute? = .occipital) -> SessionStop {
        SessionStop(client: client, route: route, session: StopSamples.session, harness: "opencode")
    }

    private func wait(_ condition: () async -> Bool) async {
        for _ in 0..<300 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Stop state did not settle")
    }

    @Test func producerFilesArePinned() throws {
        let sums = try StopSamples.data("SHA256SUMS")
        #expect(StopSamples.digest(sums) == "d221042284f86d0d8af4d061f3a815503d38b81c08d14c96191d33800867993b")
        #expect(StopSamples.digest(try StopSamples.data("README.md")) == "86c12ee646c8a73cfd4c02cd6e611012eb48d503a76f834ab437a1e6341a0c90")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 28)
        for line in lines {
            let parts = line.split(separator: " ")
            #expect(StopSamples.digest(try StopSamples.data(String(parts[1]))) == String(parts[0]))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: StopSamples.folder.path).count == 30)
    }

    @Test func heldProducerFilesArePinned() throws {
        let sums = try HeldStopSamples.data("SHA256SUMS")
        #expect(StopSamples.digest(sums) == "cc09954073706aa913664f9b0f863504238dcb3838cd4ae20c690c0b89455aa4")
        #expect(StopSamples.digest(try HeldStopSamples.data("README.md")) == "c5ba1d5f7103b75173c899e8ac96fbd6639d17cdfe0fabcc4642dd261df4ef43")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 6)
        for line in lines {
            let parts = line.split(separator: " ")
            #expect(StopSamples.digest(try HeldStopSamples.data(String(parts[1]))) == String(parts[0]))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: HeldStopSamples.folder.path).count == 8)
    }

    @Test func recordedHeldRunCanBeStoppedAndTheNextRunOffersStop() async throws {
        let client = StopClient(details: try HeldStopSamples.body("60-held-details.json"),
            stopReply: try HeldStopSamples.body("61-held-stop.json", method: FedOperation.sessionStop.rawValue))
        let stop = SessionStop(client: client, route: .occipital, session: HeldStopSamples.session, harness: "broca",
            makeRequestID: { HeldStopSamples.request })
        stop.open()
        await wait { stop.lastRun?.runID == HeldStopSamples.run }
        #expect(stop.lastRun?.state == "paused")
        #expect(stop.lastRun?.reason == "tool_held")
        try #require(stop.offered)
        stop.stop()
        await wait { !stop.isStopping }
        let request = try #require(JSONSerialization.jsonObject(with: HeldStopSamples.data("61-held-stop.request.json")) as? [String: String])
        #expect(await client.stops == [request])
        #expect(request["harness"] == "broca")
        #expect(!stop.offered)
        #expect(stop.lastRun?.state == "paused")
        await client.setDetails(try HeldStopSamples.body("62-held-details-after.json"))
        stop.refreshDetails()
        await wait { stop.lastRun?.runID == HeldStopSamples.nextRun }
        #expect(stop.lastRun?.state == "active")
        #expect(stop.offered)
        stop.cancel()
    }

    /// A reply that waits for a sign-in or at a limit keeps its model, so someone who wants another one has to stop it.
    @Test(arguments: ["run-awaits-v3/05-details-auth-required", "run-awaits-v3/02-details-account-limit",
                      "capacity-wait-v1/01-paused", "spend-limit-v1/02-last-run-paused-no-card"])
    func aReplyThatWaitsForAccountOrMoneyCanBeStopped(_ sample: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-\(sample).json"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = object["result"] as? [String: Any]
        let run = try #require(AgentTranscriptDecoder.lastRun(from: result?["lastRun"] ?? object["lastRun"]))
        #expect(run.state == "paused" && run.runID != nil)
        #expect(SessionStop.canStop(run))
    }

    @Test(arguments: ["quota_wait", "restart_pause", "future_unknown_reason", ""])
    func otherPausedReasonsDoNotOfferStop(_ reason: String) async throws {
        // Derived from the held-run sample: only the pause reason changes.
        var details = try #require(JSONSerialization.jsonObject(with: HeldStopSamples.body("60-held-details.json")) as? [String: Any])
        var run = try #require(details["lastRun"] as? [String: Any])
        run["reason"] = reason
        details["lastRun"] = run
        let client = StopClient(details: try JSONSerialization.data(withJSONObject: details))
        let stop = SessionStop(client: client, route: .occipital, session: HeldStopSamples.session, harness: "broca")
        stop.open()
        await wait { stop.lastRun?.runID == HeldStopSamples.run }
        #expect(stop.lastRun?.reason == reason)
        #expect(!stop.offered)
        stop.stop()
        #expect(await client.stops.isEmpty)
        stop.cancel()
    }

    @Test(arguments: ["stopped", "not_active"])
    func heldAcknowledgementsSurvivePausedAndActiveReads(_ answer: String) async throws {
        let client = StopClient(details: try HeldStopSamples.body("60-held-details.json"), answer: answer)
        let stop = SessionStop(client: client, route: .occipital, session: HeldStopSamples.session, harness: "broca")
        stop.open()
        await wait { stop.lastRun?.runID == HeldStopSamples.run }
        try #require(stop.offered)
        stop.stop()
        await wait { !stop.isStopping }
        for state in ["paused", "active", "paused"] {
            stop.observe(TranscriptLastRun(runID: HeldStopSamples.run, state: state, reason: "tool_held"))
            #expect(!stop.offered)
            stop.stop()
        }
        #expect(await client.stops.count == 1)
        stop.cancel()
    }

    @Test func stopNeedsInterruptAndAReadableRoute() async throws {
        let client = StopClient(details: try StopSamples.body("52-stop-details-running.json"))
        let stop = coordinator(client)
        #expect(!stop.offered)
        stop.open()
        await wait { stop.offered }
        #expect(stop.lastRun?.runID == StopSamples.run)
        for state in ["completed", "error", "cancelled", "interrupted"] {
            stop.observe(TranscriptLastRun(runID: StopSamples.run, state: state))
            #expect(!stop.offered)
        }
        let core = coordinator(client, route: nil)
        core.open()
        core.observe(TranscriptLastRun(runID: "core", state: "active"))
        #expect(!core.offered)
        let noGrantClient = StopClient(details: Data("{\"lastRun\":{\"runId\":\"r\",\"state\":\"active\"}}".utf8))
        let noGrant = coordinator(noGrantClient)
        noGrant.open()
        await wait { await noGrantClient.detailsCalls == 1 }
        #expect(!noGrant.offered)
    }

    @Test func detailsAreReadOnceOnOpenAndOncePerNewActiveTurn() async throws {
        let client = StopClient(details: try StopSamples.body("50-stop-details.json"))
        let stop = coordinator(client)
        stop.open()
        await wait { stop.lastRun?.state == "completed" }
        for _ in 0..<20 { stop.open(); stop.observe(TranscriptLastRun(runID: "old", state: "completed")) }
        #expect(await client.detailsCalls == 1)
        await client.setDetails(try StopSamples.body("52-stop-details-running.json"))
        stop.observe(TranscriptLastRun(runID: StopSamples.run, state: "active"))
        await wait { await client.detailsCalls == 2 && stop.offered }
        for _ in 0..<20 { stop.observe(TranscriptLastRun(runID: StopSamples.run, state: "active")) }
        #expect(await client.detailsCalls == 2)
    }

    @Test func pushedReadOnlyChatOpensStopStateWithoutShowingTheComposer() async throws {
        let client = StopClient(details: try StopSamples.body("52-stop-details-running.json"))
        let screen = ConversationScreenController(label: "Worker", session: "read-only-\(UUID())",
            sender: StopScreenSender(), client: client, harness: "broca", readOnly: true,
            levelWiring: ChatLevelWiring(agentID: nil, profile: UserProfileStore(computers: { [] })))
        // Outside a window the chat itself isn't read, whose running reply would
        // ask for the details once more.
        screen.loadViewIfNeeded()
        try #require(await WatchTestSupport.eventually { screen.chat.sessionStop.offered })
        #expect(await client.detailsCalls == 1)
        #expect(!screen.chat.showsStop)
    }

    @Test func lostReplyRetriesSameTapAtMostTwiceAndFencesRepeatedTaps() async throws {
        let client = StopClient(details: try StopSamples.body("52-stop-details-running.json"), failures: 3)
        let stop = coordinator(client)
        stop.open()
        await wait { stop.offered }
        stop.stop()
        #expect(stop.isStopping)
        stop.stop()
        await wait { !stop.isStopping }
        let calls = await client.stops
        #expect(calls.count == 3)
        #expect(Set(calls.compactMap { $0["clientRequestId"] }).count == 1)
        #expect(Set(calls.compactMap { $0["runId"] }) == [StopSamples.run])
        #expect(stop.offered)
        stop.stop()
        await wait { !stop.isStopping }
        #expect(await client.stops.last?["clientRequestId"] != calls.first?["clientRequestId"])
    }

    @Test(arguments: ["unsupported", "enqueue_not_authorized"])
    func refusalsUseCodesAndHideUntilTheNextDetailsRead(_ code: String) async throws {
        let client = StopClient(details: try StopSamples.body("52-stop-details-running.json"), refusal: code)
        let stop = coordinator(client)
        stop.open()
        await wait { stop.offered }
        stop.stop()
        await wait { !stop.isStopping }
        #expect(!stop.offered)
        #expect(stop.message == "This Fonso can't be stopped from the phone.")
        #expect(await client.stops.count == 1)
        await client.setDetails(Data("{\"sender\":{\"interrupt\":true},\"lastRun\":{\"runId\":\"next\",\"state\":\"active\"}}".utf8))
        stop.observe(TranscriptLastRun(runID: "next", state: "active"))
        await wait { stop.offered && stop.message == nil }
    }

    @Test(arguments: ["stopped", "not_active"])
    func acknowledgedRunCannotBeStoppedAgainUntilANewOrEndedRunIsRead(_ state: String) async throws {
        let client = StopClient(details: try StopSamples.body("52-stop-details-running.json"), answer: state)
        var minted = 0
        let stop = SessionStop(client: client, route: .occipital, session: StopSamples.session, harness: "opencode",
            makeRequestID: { minted += 1; return "tap-\(minted)" })
        stop.open()
        await wait { stop.offered }
        stop.stop()
        await wait { !stop.isStopping }
        #expect(!stop.offered)
        stop.observe(TranscriptLastRun(runID: StopSamples.run, state: "active"))
        #expect(!stop.offered)
        stop.stop()
        await wait { !stop.isStopping }
        #expect(minted == 1)
        #expect(await client.stops.count == 1)
        stop.observe(TranscriptLastRun(runID: "next", state: "active"))
        #expect(stop.offered)
        for ended in ["completed", "error", "cancelled", "interrupted"] {
            stop.stop()
            await wait { !stop.isStopping }
            #expect(!stop.offered)
            stop.observe(TranscriptLastRun(runID: "next", state: ended))
            #expect(!stop.offered)
            stop.observe(TranscriptLastRun(runID: "next", state: "active"))
            #expect(stop.offered)
        }
    }

    @Test(arguments: ["stopped", "not_active"])
    func acknowledgementsDoNotInventAnOutcome(_ state: String) async throws {
        let client = StopClient(details: try StopSamples.body("52-stop-details-running.json"), answer: state)
        let stop = coordinator(client)
        stop.open()
        await wait { stop.offered }
        stop.stop()
        await wait { !stop.isStopping }
        #expect(stop.lastRun?.state == "active")
        #expect(!stop.offered)
        #expect(stop.message == nil)
        let raw = try JSONSerialization.jsonObject(with: StopSamples.body("57-stop-newest-page-after.json"))
        let page = try #require(raw as? [String: Any])
        let run = AgentTranscriptDecoder.lastRun(from: page["lastRun"])
        stop.observe(run)
        #expect(!stop.offered)
        #expect(run?.state == "cancelled")
        #expect(run?.reportingText == "The reply was stopped before it finished.")
        #expect(AgentTranscriptDecoder.decode(page).messages.contains { $0.ordinal == 45 && !$0.text.isEmpty })
    }

    @Test func runnerHintForStopForcesRouteLookup() async throws {
        let client = StopClient(details: Data(), refusal: "not_found", routeHint: .runner(nil))
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: .occipital)
        var lookups = 0
        let routed = SessionRouteClient(base: client, lifetime: binding.lifetime, computerID: nil,
            allowedSessionOperations: [FedOperation.sessionStop.rawValue], recheckRoute: { lookups += 1 })
        do {
            _ = try await routed.call(method: FedOperation.sessionStop.rawValue, params: [:])
            Issue.record("Expected route recovery")
        } catch is CancellationError { } catch { Issue.record("Unexpected error: \(error)") }
        #expect(lookups == 1)
        #expect(await client.stops.count == 1)
    }
}

private actor StopClient: ManagementClient {
    var details: Data
    var failures: Int
    var refusal: String?
    var routeHint: ManagementRouteHint?
    let answer: String
    let stopReply: Data?
    var stops: [[String: String]] = []
    var detailsCalls = 0
    init(details: Data, failures: Int = 0, refusal: String? = nil, routeHint: ManagementRouteHint? = nil, answer: String = "stopped", stopReply: Data? = nil) {
        self.details = details; self.failures = failures; self.refusal = refusal; self.routeHint = routeHint; self.answer = answer
        self.stopReply = stopReply
    }
    func setDetails(_ data: Data) { details = data }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.sessionDetails.rawValue { detailsCalls += 1; return details }
        if method != FedOperation.sessionStop.rawValue {
            return Data("{\"messages\":[],\"lastRun\":{\"runId\":\"\(StopSamples.run)\",\"state\":\"active\"}}".utf8)
        }
        stops.append(params.compactMapValues { $0 as? String })
        if let refusal {
            throw ManagementCallError(message: "Unrelated producer wording", code: refusal, routeHint: routeHint)
        }
        if failures > 0 { failures -= 1; throw URLError(.networkConnectionLost) }
        return stopReply ?? Data("{\"state\":\"\(answer)\",\"runId\":\"\(StopSamples.run)\"}".utf8)
    }
}

private struct StopScreenSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        .delivered
    }
}

private struct StopDialFactory: FedCandidateDialFactory {
    let peer: StopWirePeer
    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}

private actor StopWirePeer: FedSessionByteTransport {
    struct Call: Sendable { let method: String; let module: String?; let params: Data; let wireBody: Data }
    let wire = FedLoopbackByteTransport()
    var helloAnswered = false
    var stops: [Call] = []
    var stopAnswer = Data()
    func answerStop(_ data: Data) { stopAnswer = data }
    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }
    func send(_ data: Data) async throws {
        try await wire.send(data)
        let features: Set<String> = ["mgmt-v1", "effects-v1"]
        let request = try FedFrameCodec.decode(data, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        let reply: FedFrame
        switch request.knownType {
        case .hello:
            helloAnswered = true
            reply = FedHelloCodec.buildLocalHello(policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa", ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
        case .catalog:
            reply = FedFrame(type: "catalog", fields: ["generation": .integer(1)], body:
                try JSONSerialization.data(withJSONObject: ["modules": [[
                    "module_id": "occipital", "management": ["operations": [
                        ["name": "session.details", "kind": "query"], ["name": "session.stop", "kind": "mutate"],
                    ]],
                ]]]))
        case .call:
            let head = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            let method = try #require(head["method"] as? String)
            let params = try #require(head["params"] as? [String: Any])
            let body: Data
            if method == FedOperation.sessionStop.rawValue {
                let module: String?
                if case let .string(value) = request.header["module"] { module = value } else { module = nil }
                stops.append(Call(method: method, module: module,
                    params: try JSONSerialization.data(withJSONObject: params, options: [.sortedKeys, .withoutEscapingSlashes]),
                    wireBody: request.body))
                body = stopAnswer
            } else {
                body = try StopSamples.data("52-stop-details-running.json")
            }
            reply = FedFrame(type: "call_frame", fields: [
                "effect": try #require(request.header["effect"]), "k": .string("response"),
                "binary": .boolean(false), "last": .boolean(true),
            ], body: body)
        default: return
        }
        await wire.enqueueInbound(try FedFrameCodec.encode(reply, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features))
    }
}
