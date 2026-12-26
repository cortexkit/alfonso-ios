import Foundation
import Testing
import UIKit

@testable import Alfonso

@Suite("send effect settings", .serialized)
@MainActor
struct SendEffectSettingsTests {
    /// Runs `body` with the shared settings as given, putting back what was
    /// there before, so the app's own defaults are left as they were.
    static func withSharedSettings<T>(
        isOn: Bool, colour: SendEffectSettings.Colour = .deeperTint,
        landingTime: TimeInterval = SendMorph.Timeline.defaultLandingTime,
        _ body: () async throws -> T
    ) async rethrows -> T {
        let settings = SendEffectSettings.shared
        let saved = (settings.isOn, settings.colour, settings.landingTime)
        settings.isOn = isOn
        settings.colour = colour
        settings.landingTime = landingTime
        defer {
            settings.isOn = saved.0
            settings.colour = saved.1
            settings.landingTime = saved.2
        }
        return try await body()
    }

    @Test func theEffectIsOffWithOurGreyAndHalfASecondUntilChosen() throws {
        let suite = "send-effect-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SendEffectSettings(defaults: defaults)
        #expect(!settings.isOn)
        #expect(!settings.runs)
        #expect(settings.colour == .ours)
        #expect(settings.landingTime == 0.5)

        var changes = 0
        let observer = NotificationCenter.default.addObserver(
            forName: SendEffectSettings.didChange, object: settings, queue: nil) { _ in changes += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        settings.isOn = true
        settings.colour = .clearGlass
        settings.landingTime = 0.8
        #expect(changes == 3)

        let reread = SendEffectSettings(defaults: defaults)
        #expect(reread.isOn && reread.colour == .clearGlass && reread.landingTime == 0.8)
        #expect(reread.runs == !UIAccessibility.isReduceMotionEnabled)
    }

    @Test func landingTimeStoresRoundedTenthsBetweenHalfASecondAndTwoSeconds() throws {
        let suite = "send-effect-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SendEffectSettings(defaults: defaults)
        let samples: [(TimeInterval, TimeInterval)] = [(0.01, 0.5), (0.44, 0.5), (0.46, 0.5),
                                                        (1.14, 1.1), (1.15, 1.2), (1.96, 2), (2.9, 2)]
        for (chosen, expected) in samples {
            settings.landingTime = chosen
            #expect(SendEffectSettings(defaults: defaults).landingTime == expected, "\(chosen) seconds")
        }
    }

    @Test func eachExtraWrappedLineAddsATenthUpToTwoSeconds() {
        let samples: [(Int, TimeInterval, TimeInterval)] = [
            (0, 0.5, 0.5), (1, 0.5, 0.5), (3, 0.5, 0.7), (15, 0.5, 1.9),
            (16, 0.5, 2), (30, 0.5, 2), (3, 0.8, 1.0), (3, 1.9, 2),
        ]
        for (lines, oneLineTime, expected) in samples {
            let actual = SendEffectSettings.landingTime(forLineCount: lines, oneLineTime: oneLineTime)
            #expect(abs(actual - expected) < 0.0001, "\(lines) lines at \(oneLineTime) seconds")
        }
    }

    @Test func theComposerKeepsTodaysGlassUnlessTheEffectRunsAndClearGlassIsChosen() {
        let regular = SendMorph.capsuleGlass(sendEffect: false, colour: .clearGlass)
        #expect(regular.isInteractive)
        let effect = SendMorph.capsuleGlass(sendEffect: true, colour: .deeperTint)
        #expect(!effect.isInteractive)
    }

    // MARK: The Experiments section

    private static let colourTitles = SendEffectDiagnosticsSection.colourChoices.map(\.1)

    private func withExperimentSettings(isOn: Bool, colour: SendEffectSettings.Colour = .deeperTint,
                                        landingTime: TimeInterval = 0.5,
                                        _ body: (SendEffectSettings) async throws -> Void) async throws {
        let suite = "send-effect-controls-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SendEffectSettings(defaults: defaults, visibility: DiagnosticsVisibility(build: .debug))
        settings.isOn = isOn
        settings.colour = colour
        settings.landingTime = landingTime
        try await body(settings)
    }

    private func experiments(in window: UIWindow, settings: SendEffectSettings) -> ExperimentsPage {
        let page = ExperimentsPage(navigator: .init(open: { _ in }, close: {}), sendEffect: settings)
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return page
    }

    /// The control with `label` (not a section header), scrolled into view.
    private func control(_ label: String, in window: UIWindow, page: ExperimentsPage) async throws -> UIView {
        let scroll = page.scroll
        for _ in 0..<60 {
            window.layoutIfNeeded()
            let viewport = scroll.convert(scroll.bounds, to: window)
            if let view = Self.views(in: window).first(where: { view in
                view.isAccessibilityElement && view.accessibilityLabel == label
                    && (view.accessibilityTraits.contains(.button) || view.accessibilityTraits.contains(.adjustable))
                    && viewport.contains(view.convert(view.bounds, to: window).insetBy(dx: 1, dy: 1))
            }) { return view }
            let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            // Down the page, then from the top again for a row above the view.
            let next = scroll.contentOffset.y >= bottom - 0.5 ? 0 : min(bottom, scroll.contentOffset.y + scroll.bounds.height * 0.4)
            scroll.setContentOffset(CGPoint(x: 0, y: next), animated: false)
            try await Task.sleep(for: .milliseconds(30))
        }
        throw ManagementCallError(message: "Experiments did not show \(label)")
    }

    private static func views(in root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { views(in: $0) }
    }

    @Test func eachRowOfTheSectionChangesItsSettingAndTheChoicesWaitForTheSwitch() async throws {
        try await withExperimentSettings(isOn: false) { settings in
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            let oldKey = scene.keyWindow
            defer { window.isHidden = true; oldKey?.makeKey() }
            let page = experiments(in: window, settings: settings)

            // Off: every choice is shown and disabled, and pressing one changes nothing.
            for title in Self.colourTitles {
                let row = try await control(title, in: window, page: page)
                #expect(row.accessibilityTraits.contains(.notEnabled), "\(title) must wait for the switch")
                (row as? UIControl)?.sendActions(for: .touchUpInside)
            }
            #expect(settings.colour == .deeperTint)
            let selected = try await control("A deeper grey that fades to ours", in: window, page: page)
            #expect(selected.accessibilityTraits.contains(.selected))

            // The switch's own action turns the effect on.
            let toggle = try await control(SendEffectDiagnosticsSection.switchTitle, in: window, page: page)
            #expect(toggle.accessibilityValue == "0")
            #expect(toggle.accessibilityActivate())
            #expect(settings.isOn)

            // Each choice's own action chooses it, and the page shows it chosen.
            for (colour, title) in SendEffectDiagnosticsSection.colourChoices {
                let row = try await control(title, in: window, page: page)
                #expect(!row.accessibilityTraits.contains(.notEnabled))
                try #require(row as? UIControl).sendActions(for: .touchUpInside)
                #expect(settings.colour == colour, "\(title)")
                #expect(try await control(title, in: window, page: page).accessibilityTraits.contains(.selected))
            }

            // And off again.
            #expect(try await control(SendEffectDiagnosticsSection.switchTitle, in: window, page: page)
                .accessibilityActivate())
            #expect(!settings.isOn)
            #expect(try await control(Self.colourTitles[0], in: window, page: page)
                .accessibilityTraits.contains(.notEnabled))
        }
    }

    @Test func landingTimeOnlyAdjustsWhenTheEffectIsOn() async throws {
        try await withExperimentSettings(isOn: false, landingTime: 1.1) { settings in
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            let oldKey = scene.keyWindow
            defer { window.isHidden = true; oldKey?.makeKey() }
            let page = experiments(in: window, settings: settings)
            let title = SendEffectDiagnosticsSection.landingTimeTitle

            let disabled = try await control(title, in: window, page: page)
            #expect(disabled.accessibilityTraits.contains(.notEnabled))
            #expect(disabled.accessibilityValue == "1.1 seconds")
            let disabledStepper = try #require(Self.views(in: disabled).compactMap { $0 as? UIStepper }.first)
            #expect(!disabledStepper.isEnabled)
            disabled.accessibilityIncrement()
            #expect(settings.landingTime == 1.1)

            #expect(try await control(SendEffectDiagnosticsSection.switchTitle, in: window, page: page)
                .accessibilityActivate())
            let enabled = try await control(title, in: window, page: page)
            #expect(enabled.accessibilityTraits.contains(.adjustable))
            #expect(!enabled.accessibilityTraits.contains(.notEnabled))
            let stepper = try #require(Self.views(in: enabled).compactMap { $0 as? UIStepper }.first)
            #expect(stepper.isEnabled)
            stepper.value += stepper.stepValue
            stepper.sendActions(for: .valueChanged)
            #expect(enabled.accessibilityValue == "1.2 seconds")
            #expect(settings.landingTime == 1.2)
            enabled.accessibilityIncrement()
            #expect(enabled.accessibilityValue == "1.3 seconds")
            enabled.accessibilityDecrement()
            #expect(settings.landingTime == 1.2)
        }
    }

    @Test func theSectionKeepsEveryWordAtTheLargestTextSizeAndRendersOnPhoneAndIPad() async throws {
        try await withExperimentSettings(isOn: true, colour: .ours) { settings in
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let folder = try TestRenders.folder("send-effect-experiments")
            let titles = [SendEffectDiagnosticsSection.switchTitle] + Self.colourTitles
                + [SendEffectDiagnosticsSection.landingTimeTitle]
            let devices: [(String, CGSize)] = [("phone", CGSize(width: 402, height: 874)),
                                               ("ipad", CGSize(width: 1_032, height: 1_376))]
            for (device, size) in devices {
                for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
                    for (textSize, category) in [("default", UIContentSizeCategory.large),
                                                 ("largest", .accessibilityExtraExtraExtraLarge)] {
                        let window = UIWindow(windowScene: scene)
                        window.frame = CGRect(origin: .zero, size: size)
                        window.overrideUserInterfaceStyle = style
                        window.traitOverrides.preferredContentSizeCategory = category
                        let oldKey = scene.keyWindow
                        defer { window.isHidden = true; oldKey?.makeKey() }
                        let page = experiments(in: window, settings: settings)
                        var frames: [CGRect] = []
                        for title in titles {
                            let row = try await control(title, in: window, page: page)
                            let frame = row.convert(row.bounds, to: page.scroll)
                            frames.append(frame)
                            #expect(frame.minX >= 0 && frame.maxX <= window.bounds.width,
                                    "\(title) must stay on screen (\(device), \(textSize))")
                            // Every label in the row shows all of its words.
                            for label in Self.views(in: row).compactMap({ $0 as? UILabel }) {
                                let needed = label.sizeThatFits(
                                    CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                                #expect(needed.height <= label.bounds.height + 1,
                                        "\(label.text ?? "") is cut (\(device), \(textSize))")
                            }
                        }
                        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.maxY <= $1.minY + 0.5 })
                        if let folder {
                            let lastRow = try #require(frames.last)
                            let capture = try await captureSection(through: lastRow, in: window, page: page)
                            try capture.png.write(to: folder.appendingPathComponent(
                                "send-effect-\(device)-\(appearance)-\(textSize).png"))
                        }
                    }
                }
            }
        }
    }

    private func captureSection(
        through lastRow: CGRect, in window: UIWindow, page: ExperimentsPage
    ) async throws -> UIKitComparison.Capture {
        _ = try await control(SendEffectDiagnosticsSection.switchTitle, in: window, page: page)
        let scroll = page.scroll
        let header = try #require(Self.views(in: scroll).compactMap { $0 as? PaperSectionHeader }.first {
            $0.text == SendEffectDiagnosticsSection.title
        })
        let top = header.convert(header.bounds, to: scroll).minY
        let visibleHeight = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
        // Keep the tested width, but give a long section enough vertical room for one picture.
        window.frame.size.height += ceil(max(0, lastRow.maxY - top + 36 - visibleHeight))
        window.layoutIfNeeded()
        let insets = scroll.adjustedContentInset
        let bottomOffset = scroll.contentSize.height - scroll.bounds.height + insets.bottom
        scroll.setContentOffset(CGPoint(x: 0, y: min(top - insets.top - 12, bottomOffset)), animated: false)
        window.layoutIfNeeded()
        #expect(scroll.bounds.contains(CGPoint(x: lastRow.midX, y: top)))
        #expect(scroll.bounds.contains(lastRow))
        return try UIKitComparison.capture(window)
    }
}

extension InstantSendTests {
    /// With the switch off a send runs exactly today's path: no effect, no
    /// views or pictures of it, and the composer's own interactive glass. With
    /// it on, the same send runs the effect, so the check can tell them apart.
    @Test func aSendWithTheEffectSwitchedOffLeavesNothingOfTheEffect() async throws {
        for isOn in [false, true] {
            try await SendEffectSettingsTests.withSharedSettings(isOn: isOn) {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let session = "send-effect-\(UUID().uuidString)"
                let sender = Sender()
                let screen = try await screen(session: session, store: SentMessageStore(directory: directory),
                                              sender: sender, rows: 12)
                defer { finish(screen) }
                let composer = try #require(descendant(ScreenComposerContainer.self, in: screen.controller.composerSearchRoot))
                #expect(composer.offersSendEffect)
                #expect(composer.holdsSendEffectState == (isOn && !UIAccessibility.isReduceMotionEnabled))
                let button = try #require(sendButton(in: screen.controller))
                button.sendActions(for: .touchDown)
                button.sendActions(for: .touchUpInside)
                try #require(await eventually { bubble(in: screen) != nil })
                if isOn && !UIAccessibility.isReduceMotionEnabled {
                    #expect(screen.controller.sendMorphFlight != nil, "the check must see the effect when it runs")
                    #expect(composer.holdsSendEffectState)
                    screen.controller.sendMorphFlight?.finish()
                } else {
                    #expect(screen.controller.sendMorphFlight == nil)
                    #expect(!composer.holdsSendEffectState)
                    let placeholder = try #require(screen.field.subviews.compactMap { $0 as? UILabel }.first {
                        $0.text == screen.field.placeholder
                    })
                    #expect(!placeholder.isHidden && placeholder.alpha == 1, "without a flight the placeholder returns immediately")
                }
                await sender.finish(.delivered)
            }
        }
    }
}
