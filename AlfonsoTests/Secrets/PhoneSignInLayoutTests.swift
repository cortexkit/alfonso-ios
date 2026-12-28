import AuthenticationServices
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct PhoneSignInLayoutTests {
    private static let methods = ["Sign in with Apple", "Sign in with Google", "Sign in with GitHub", "Use a passkey", "Sign in with email"]
    private static let email = "Sign in with email"
    private static let linkedAccount = "Use the CortexKit account already linked to this phone."
    private static let firstUseInstructions = "Sign in the same way you did on the computer. Another method can create a separate account."
    private static let firstUseFootnote = "New to CortexKit? Your first sign-in creates an account."
    private static let legalLinks = ["Privacy policy", "Terms"]

    @Test(arguments: [false, true], [false, true])
    func methodArtworkOrderAndWrapping(_ dark: Bool, _ largest: Bool) async throws {
        let rig = try ReturningSignInRig(availability: .all)
        let style: UIUserInterfaceStyle = dark ? .dark : .light
        let category: UIContentSizeCategory = largest ? .accessibilityExtraExtraExtraLarge : .large
        let settings = settingsBytes(rig)

        try await withFirstUse(rig, style: style, category: category) { navigation, window in
            let page = try #require(navigation.topViewController as? PhoneSignInPage)
            let expected = ["Sign in to CortexKit", Self.firstUseInstructions, "This phone: Test iPhone"] + Self.methods
                + [Self.firstUseFootnote + " Use a passkey if you already have one."] + Self.legalLinks
            #expect(labels(window) == expected)
            try checkMethods(page, window: window, dark: dark, largest: largest)
            try reviewScroll(page, in: window, named: "choices")
        }

        try await rig.withDiagnostics { navigation, _, window in
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            try await rig.openChoices(in: navigation)
            let page = try #require(navigation.topViewController as? ReturningSignInController)
            #expect(labels(window) == ["Back", "Sign in again", Self.linkedAccount] + Self.methods)
            try checkMethods(page, window: window, dark: dark, largest: largest)
            try reviewScroll(page, in: window, named: "returning-choices")
        }

        #expect(settingsBytes(rig) == settings)
        #expect(rig.fixture.sent.isEmpty)
        #expect(rig.fixture.events.isEmpty)
    }

    @Test func emailOnlyCopyInReadingOrder() async throws {
        let rig = try ReturningSignInRig()
        let settings = settingsBytes(rig)

        try await withFirstUse(rig, style: .light, category: .large) { navigation, window in
            #expect(labels(window) == ["Sign in to CortexKit", "This phone: Test iPhone", Self.email, Self.firstUseFootnote] + Self.legalLinks)
            try await checkEmailPage(in: navigation, window: window, rig: rig, named: "first-use-email-only")
        }
        try await rig.withDiagnostics { navigation, _, window in
            try await rig.openChoices(in: navigation)
            #expect(labels(window) == ["Back", "Sign in again", Self.linkedAccount, Self.email])
            try await checkEmailPage(in: navigation, window: window, rig: rig, named: "returning-email-only")
        }

        #expect(settingsBytes(rig) == settings)
        #expect(rig.fixture.sent.isEmpty)
        #expect(rig.fixture.events.isEmpty)
    }

    @Test func keyboardPrimaryActionsReachTheMatchingMethod() async throws {
        let rig = try ReturningSignInRig(availability: .all)
        var prompted: [LoginMethod] = []
        try await rig.withDiagnostics(makePrompt: { method in
            prompted.append(method)
            // Return a different method so the tap stops at the injected prompt boundary.
            if method == .apple {
                return .google(ClosurePhoneLoginPrompt { _ in throw CancellationError() })
            }
            return .apple(ClosurePhoneLoginPrompt { _ in throw CancellationError() })
        }) { navigation, _, window in
            try await rig.openChoices(in: navigation)
            let page = try #require(navigation.topViewController as? PhoneSignInPage)
            let methods = methodControls(page)
            try #require(methods.count == 5)
            for button in methods {
                #expect(button.canBecomeFocused)
                #expect(button.window === window)
                button.sendActions(for: .primaryActionTriggered)
            }
            try #require(prompted == [.apple, .google, .github, .passkey])
            try await rig.waitFor(Self.email, in: navigation)
            #expect(rig.login.step == .email)
            #expect(rig.fixture.sent.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func recoveredEmailCanBeResentAtLargestText(_ afterPreparing: Bool) async throws {
        let rig = try ReturningSignInRig()
        let fixture = rig.fixture
        let settings = settingsBytes(rig)
        let credential = fixture.store.snapshot.credential
        let failure = fixture.pending.replying(with: Data(#"{"error":"enrollment_refused"}"#.utf8), status: 409)
        let preparing = afterPreparing ? [fixture.challenge, try EnrollFlowSamples.case("preparing: enroll")] : []
        let replies = [.emailStart, rig.verification] + preparing + [fixture.challenge, failure]
        fixture.script(replies)

        try await rig.withDiagnostics { navigation, diagnostics, window in
            // Reach and consume the real code before making the recovered page large.
            try await rig.openChoices(in: navigation)
            try await rig.sendCode(in: navigation)
            try await rig.verify(in: navigation)
            if afterPreparing {
                try await rig.waitForApproval(in: navigation)
                rig.clock.advance(seconds: 901)
                await rig.login.retryPreparedEnrollment()
            }
            try await rig.waitFor(Self.email, in: navigation)
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            try await readTestProgress("The recovered email page did not lay out its notice") {
                labels(window).contains("Couldn’t finish adding this phone.")
                    && navigation.topViewController?.traitCollection.preferredContentSizeCategory == .accessibilityExtraExtraExtraLarge
            }
            let page = try #require(navigation.topViewController as? PhoneSignInPage)
            #expect(navigation.viewControllers.map(\.navigationItem.title) == ReturningSignInRig.choicesStack + [Self.email])
            #expect(navigation.viewControllers[1] === diagnostics)
            #expect(try rig.field(in: navigation).text == rig.address)
            #expect(rig.login.code.isEmpty)
            #expect(fixture.sent.map(\.path) == replies.map(\.path))
            try reviewScroll(page, in: window, named: afterPreparing ? "email-recovery-after-wait" : "email-recovery")
            let resend = try #require(PairingReferenceTestsHelpers.controls(in: page.view).first { $0.accessibilityLabel == "Email me a code" })
            try reveal(resend, on: page, in: window)
            fixture.script([.emailStart])
            resend.sendActions(for: .touchUpInside)
            try await rig.waitFor("Check your email", in: navigation)
            #expect(fixture.sent.map(\.path) == replies.map(\.path) + [EnrollFlowSamples.Case.emailStart.path])
            #expect(fixture.sent.last?.bodyObject["email"] as? String == rig.address)
        }

        rig.expectNoLeftoverRequests()
        #expect(settingsBytes(rig) == settings)
        #expect(fixture.store.snapshot.credential == credential)
        #expect(fixture.storage.load() == nil)
    }

    private func withFirstUse(_ rig: ReturningSignInRig, style: UIUserInterfaceStyle, category: UIContentSizeCategory,
                              _ body: @MainActor (UINavigationController, UIWindow) async throws -> Void) async throws {
        rig.login.useMethodChooserForFirstUse()
        let model = PairingFlowModel(enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                                     localNetworkWarmer: rig.warmer, stateStore: InMemoryPairingStateStore(), deviceName: "Test iPhone")
        model.continueFromWelcome()
        let page = PairingSignInController(model: model, login: rig.login)
        let navigation = RootNavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil })
        try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: { navigation }) { window, _ in
            try await rig.waitFor("Sign in to CortexKit", in: navigation)
            try await body(navigation, window)
        }
    }

    private func checkEmailPage(in navigation: UINavigationController, window: UIWindow, rig: ReturningSignInRig,
                                named name: String) async throws {
        let choices = try #require(navigation.topViewController as? PhoneSignInPage)
        let button = try #require(methodControls(choices).first)
        #expect(button.accessibilityLabel == Self.email)
        try reviewScroll(choices, in: window, named: "\(name)-choices")
        button.sendActions(for: .touchUpInside)
        try await rig.waitFor(Self.email, in: navigation)
        let page = try #require(navigation.topViewController as? PhoneSignInPage)
        let field = try rig.field(in: navigation)
        #expect(field.placeholder == "you@example.com")
        #expect(field.keyboardType == .emailAddress)
        let elements = WindowAccessibilityTree.elements(in: window)
        #expect(elements.map { $0 === field ? "[address field]" : ($0.accessibilityLabel ?? "[unlabelled]") } ==
                ["Back", Self.email, "Enter the address you use for email sign-in.", "[address field]", "Email me a code"])
        let header = try #require(elements.first { $0.accessibilityLabel == Self.email })
        #expect(header.accessibilityTraits.contains(.header))
        #expect(navigation.viewControllers.dropLast().last === choices)
        try reviewScroll(page, in: window, named: name)
    }

    private func labels(_ window: UIWindow) -> [String] {
        UIKitComparison.accessibility(in: window).compactMap(\.label)
    }

    private func settingsBytes(_ rig: ReturningSignInRig) -> Data? {
        rig.fixture.client.preferences.store(forKey: FedSettings.defaultsKey).data(forKey: FedSettings.defaultsKey)
    }

    private func methodControls(_ page: PhoneSignInPage) -> [UIControl] {
        PairingReferenceTestsHelpers.controls(in: page.view).filter { Self.methods.contains($0.accessibilityLabel ?? "") }
    }

    private func checkMethods(_ page: PhoneSignInPage, window: UIWindow, dark: Bool, largest: Bool) throws {
        let methods = methodControls(page)
        try #require(methods.compactMap(\.accessibilityLabel) == Self.methods)
        #expect(page.traitCollection.userInterfaceStyle == (dark ? .dark : .light))
        let compact = window.traitCollection.userInterfaceIdiom == .phone
        #expect(page.traitCollection.horizontalSizeClass == (compact ? .compact : .regular))
        let frames = methods.map { $0.convert($0.bounds, to: page.scroll) }
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.maxY < $1.minY })
        for control in methods {
            #expect(control.canBecomeFocused && control.isEnabled && control.isAccessibilityElement)
            #expect(control.accessibilityTraits.contains(.button))
            #expect(!control.accessibilityTraits.contains(.notEnabled))
            #expect(control.bounds.width >= 44 && control.bounds.height >= 44)
            try reveal(control, on: page, in: window)
        }

        #expect(methods[0] is ASAuthorizationAppleIDButton)
        #expect(methods[0].bounds.height == 44)
        let google = try #require(methods[1] as? UIButton)
        let art = try #require(google.image(for: .normal))
        let imageView = try #require(google.imageView)
        let original = try #require(UIImage(named: dark ? "PhoneSignInGoogleDark" : "PhoneSignInGoogleLight"))
        #expect(google.bounds.height == 44)
        #expect(imageView.bounds.size == art.size)
        let mark = try #require(saturatedInkSize(art))
        let approvedMark = try #require(saturatedInkSize(original))
        #expect(abs(mark.width - approvedMark.width) <= 1)
        #expect(abs(mark.height - approvedMark.height) <= 1)

        let gitHub = try #require(UIImage(named: dark ? "PhoneSignInGitHubWhite" : "PhoneSignInGitHubBlack"))
        // Compare both marks at the drawing size, before rounding to device pixels.
        let gitHubSize = CGSize(width: 20, height: 20 * gitHub.size.height / gitHub.size.width)
        let gitHubGlyph = UIGraphicsImageRenderer(size: gitHubSize).image { _ in
            gitHub.draw(in: CGRect(origin: .zero, size: gitHubSize))
        }
        let symbols = UIImage.SymbolConfiguration(pointSize: 18)
        let passkey = try #require(UIImage(systemName: "person.badge.key.fill", withConfiguration: symbols))
        let email = try #require(UIImage(systemName: "envelope.fill", withConfiguration: symbols))
        for (index, approved) in [gitHubGlyph, passkey, email].enumerated() {
            let button = try #require(methods[index + 2] as? UIButton)
            let title = try #require(button.titleLabel)
            let image = try #require(button.configuration?.image)
            #expect(title.text == Self.methods[index + 2])
            #expect(title.numberOfLines != 1)
            #expect(button.configuration?.titleLineBreakMode == .byWordWrapping)
            #expect(glyphPNG(image) == glyphPNG(approved), "Wrong glyph for \(Self.methods[index + 2])")
            if largest && compact && index != 1 {
                #expect(title.bounds.height > title.font.lineHeight * 1.5)
            }
        }
    }

    private func reveal(_ control: UIControl, on page: PhoneSignInPage, in window: UIWindow) throws {
        PairingReferenceTestsHelpers.reveal(control)
        window.layoutIfNeeded()
        let frame = control.convert(control.bounds, to: window)
        let viewport = page.scroll.convert(page.scroll.bounds, to: window)
        #expect(viewport.insetBy(dx: -1, dy: -1).contains(frame), "Unreachable: \(control.accessibilityLabel ?? "?")")
        let hit = window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
        #expect(hit === control || hit?.isDescendant(of: control) == true)
        #expect(control.isEnabled)
    }

    private func glyphPNG(_ image: UIImage) -> Data {
        let size = image.size
        return UIGraphicsImageRenderer(size: size).pngData { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // The part of the Google artwork that isn’t gray is the colored mark.
    // Comparing its ink in points catches stretching along either axis.
    private func saturatedInkSize(_ image: UIImage) -> CGSize? {
        guard let raster = image.cgImage else { return nil }
        let width = raster.width, height = raster.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let painted = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(raster, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard painted else { return nil }
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
                if max(r, g, b) - min(r, g, b) > 80 {
                    left = min(left, x); right = max(right, x)
                    top = min(top, y); bottom = max(bottom, y)
                }
            }
        }
        guard left <= right, top <= bottom else { return nil }
        return CGSize(width: CGFloat(right - left + 1) / image.scale, height: CGFloat(bottom - top + 1) / image.scale)
    }

    private func reviewScroll(_ page: PhoneSignInPage, in window: UIWindow, named name: String) throws {
        let scroll = page.scroll
        window.layoutIfNeeded()
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height)
        let step = max(1, scroll.bounds.height * 0.8)
        for offset in Array(stride(from: 0.0, to: bottom, by: step)) + [bottom] {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            window.layoutIfNeeded()
            let cuts = UIKitComparison.truncations(in: window)
            #expect(cuts.isEmpty, "\(name): \(cuts.map(\.description))")
            if offset == 0 || offset == bottom {
                try writeReview(window, named: name + (offset == 0 ? "" : "-bottom"))
            }
        }
        scroll.setContentOffset(.zero, animated: false)
        window.layoutIfNeeded()
    }

    private func writeReview(_ window: UIWindow, named name: String) throws {
        guard let folder = try TestRenders.folder("s8b") else { return }
        let traits = window.traitCollection
        let device = traits.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let style = traits.userInterfaceStyle == .dark ? "dark" : "light"
        let size = traits.preferredContentSizeCategory.isAccessibilityCategory ? "axxxl" : "large"
        let stem = "\(name)-\(device)-\(style)-\(size)"
        let capture = try UIKitComparison.capture(window)
        try capture.writeAccessibility(to: folder, named: stem)
        try capture.png.write(to: folder.appendingPathComponent("\(stem).png"), options: .atomic)
    }
}
