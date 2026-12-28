import AuthenticationServices
import CryptoKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct VaultRecoveryPageTests: AsyncPredicateTestWaits {
    @Test func opensTheProducerFileAndDoneDropsTheNumberedWords() async throws {
        let vectors = try RecoveryPasskeyVectors.load()
        let expected = try RecoveryKeyVectors.load().outputs.words.split(separator: " ")
            .enumerated().map { "\($0.offset + 1), \($0.element)" }
        let passkey = FakeRecoveryPasskey(.success(try vectors.prfOutput()))
        let recovery = VaultRecoveryPage(passkey: passkey, close: {})
        let navigation = UINavigationController(rootViewController: recovery)
        navigation.setNavigationBarHidden(true, animated: false)
        let mounted = try RecoveryTestWindow(navigation)
        defer { mounted.close() }

        let file = try RecoveryPasskeyFile(recoveryHex(vectors.outputs.fileHex))
        await recovery.open(.success(file))?.value
        let page = try #require(navigation.topViewController as? RecoveryWordsPage)
        try #require(await eventually { mounted.numberedWords == expected })
        #expect(passkey.calls.count == 1)
        #expect(passkey.calls.first?.credentialID == (try recoveryHex(vectors.inputs.credentialIDHex)))
        #expect(passkey.calls.first?.input == (try recoveryHex(vectors.inputs.prfInputHex)))
        #expect(mounted.labels.contains("Recovery key 98eb 7541"))
        #expect(!recoveryDescendants(page.scroll).contains { $0 is UITextView || $0 is UITextField })

        let done = try #require(recoveryDescendants(page.view).compactMap { $0 as? PaperButton }.first { $0.title == "Done" })
        done.sendActions(for: .touchUpInside)
        try #require(await eventually { navigation.topViewController === recovery && navigation.transitionCoordinator == nil })
        #expect(!recoveryDescendants(page.scroll).compactMap(\.accessibilityLabel).contains(where: isNumberedRecoveryWord),
                "A retained page must release the word labels")
        #expect(mounted.numberedWords.isEmpty)
    }

    @Test func invalidFileBadPasskeyMissingPRFAndCancellation() async throws {
        let vectors = try RecoveryPasskeyVectors.load()
        let passkey = FakeRecoveryPasskey(.success(nil))
        let page = VaultRecoveryPage(passkey: passkey, close: {})
        let mounted = try RecoveryTestWindow(page)
        defer { mounted.close() }

        let invalidFile = "This isn't a recovery file."
        let invalidInput = "This file doesn't open with your passkeys."
        let file = try RecoveryPasskeyFile(recoveryHex(vectors.outputs.fileHex))
        page.open(.failure(.invalidFile))
        #expect(mounted.labels.contains(invalidFile))
        #expect(passkey.calls.isEmpty)

        await page.open(.success(file))?.value
        #expect(mounted.labels.contains(invalidInput))
        #expect(!mounted.labels.contains(invalidFile))

        passkey.result = .success(SymmetricKey(data: Data(repeating: 0x55, count: 32)))
        await page.open(.success(file))?.value
        #expect(mounted.labels.contains(invalidInput))
        #expect(mounted.numberedWords.isEmpty)

        passkey.result = .failure(CancellationError())
        await page.open(.success(file))?.value
        #expect(passkey.calls.count == 3)
        #expect(!mounted.labels.contains(invalidInput))
        #expect(!mounted.labels.contains(invalidFile))
        #expect(mounted.labels.contains("Open a recovery file"))
    }

    @Test func screenshotBannerCaptureHidingAndInactiveCover() async throws {
        let notifications = NotificationCenter()
        let page = RecoveryWordsPage(words: Self.pictureWords, keyID: Data(count: 16), notifications: notifications)
        let mounted = try RecoveryTestWindow(page)
        defer { mounted.close() }
        try #require(await eventually { mounted.numberedWords.count == 24 })
        let screenshot = "A screenshot now holds your recovery words. Delete it from Photos."
        let hidden = "Hidden while the screen is recorded or shared."
        let warning = "Anyone with these words can open your vault. Don't take a screenshot."
        #expect(!mounted.labels.contains(screenshot))
        notifications.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
        #expect(mounted.labels.contains(screenshot))
        #expect(mounted.numberedWords.count == 24)

        mounted.window.traitOverrides.sceneCaptureState = .active
        try #require(await eventually { mounted.labels.contains(hidden) })
        #expect(mounted.numberedWords.isEmpty)
        #expect(mounted.labels.contains(warning))
        let visibleText = recoveryDescendants(page.scroll).compactMap { ($0 as? UILabel)?.text }
        #expect(!visibleText.contains("alder"))
        mounted.window.traitOverrides.sceneCaptureState = .inactive
        try #require(await eventually { mounted.numberedWords.count == 24 })

        notifications.post(name: UIScene.willDeactivateNotification, object: mounted.scene)
        #expect(mounted.numberedWords.isEmpty)
        #expect(page.scroll.accessibilityElementsHidden)
        let cover = try #require(page.view.subviews.last)
        #expect(cover !== page.scroll && cover.isOpaque && !cover.isHidden && cover.frame == page.view.bounds)
        notifications.post(name: UIScene.didActivateNotification, object: mounted.scene)
        #expect(mounted.numberedWords.count == 24)
        #expect(cover.isHidden)
    }

    @Test func leavingViaTheNavigationStackAlsoDropsTheWords() async throws {
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.setNavigationBarHidden(true, animated: false)
        let page = RecoveryWordsPage(words: Self.pictureWords, keyID: Data(count: 16))
        navigation.pushViewController(page, animated: false)
        let mounted = try RecoveryTestWindow(navigation)
        defer { mounted.close() }
        try #require(await eventually { mounted.numberedWords.count == 24 })
        navigation.popViewController(animated: false)
        try #require(await eventually { page.view.window == nil && navigation.transitionCoordinator == nil })
        #expect(!recoveryDescendants(page.scroll).compactMap(\.accessibilityLabel).contains(where: isNumberedRecoveryWord))
        #expect(mounted.numberedWords.isEmpty)
    }

    /// A back swipe covers the words as soon as it starts. When the person
    /// lets go before the page pops, the page appears again and so do the words.
    @Test func aCancelledBackSwipeShowsTheWordsAgain() async throws {
        let page = RecoveryWordsPage(words: Self.pictureWords, keyID: Data(count: 16))
        let mounted = try RecoveryTestWindow(page)
        defer { mounted.close() }
        try #require(await eventually { mounted.numberedWords.count == 24 })
        page.beginAppearanceTransition(false, animated: true)
        #expect(mounted.numberedWords.isEmpty)
        page.beginAppearanceTransition(true, animated: true)
        page.endAppearanceTransition()
        #expect(await eventually { mounted.numberedWords.count == 24 })
    }

    /// The request names only the file's credential on the recovery relying
    /// party and requires the person to prove who they are.
    @Test func thePasskeyRequestRequiresVerificationForTheFilesCredential() {
        let credential = Data([1, 2, 3])
        let request = SystemRecoveryPasskeyAuthorizer.request(credentialID: credential,
                                                              input: Data(repeating: 7, count: 32),
                                                              challenge: Data(count: 32))
        #expect(request.relyingPartyIdentifier == "recovery.cortexkit.io")
        #expect(request.allowedCredentials.map(\.credentialID) == [credential])
        #expect(request.userVerificationPreference == .required)
    }

    @Test func settingsPutsVaultRecoveryImmediatelyAfterStorage() throws {
        let mounted = try RecoveryTestWindow(Self.settingsPage())
        defer { mounted.close() }
        let labels = mounted.labels
        let index = try #require(labels.firstIndex(of: "Storage"))
        #expect(labels.dropFirst(index + 1).first == "Vault recovery")
    }

    @Test func rendersRecoveryScreens() async throws {
        guard let folder = try TestRenders.folder("built") else { return }
        let scene = try RecoveryTestWindow.activeScene()
        try #require(scene.effectiveGeometry.coordinateSpace.bounds.size == CGSize(width: 402, height: 874))
        let keyID = try recoveryHex("3f9ca1d2000000000000000000000000")
        func wordsPage(_ notifications: NotificationCenter = .default) -> RecoveryWordsPage {
            RecoveryWordsPage(words: Self.pictureWords, keyID: keyID, notifications: notifications)
        }
        try await save("07-settings-light", Self.settingsPage(), to: folder)
        try await save("08-vault-recovery-light", VaultRecoveryPage(close: {}), to: folder)
        try await save("09-words-light", wordsPage(), to: folder)
        try await save("09-words-dark", wordsPage(), to: folder, style: .dark)
        try await save("09-words-axxxl", wordsPage(), to: folder, category: .accessibilityExtraExtraExtraLarge)

        let notifications = NotificationCenter()
        try await save("10-screenshot-banner-light", wordsPage(notifications), to: folder) { _ in
            notifications.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
        }
        try await save("11-recording-hidden-light", wordsPage(), to: folder) { window in
            window.traitOverrides.sceneCaptureState = .active
        }
    }

    private func save(_ name: String, _ page: SettingsMenuSurfacePage, to folder: URL,
                      style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large,
                      prepare: (UIWindow) -> Void = { _ in }) async throws {
        let mounted = try RecoveryTestWindow(page, style: style, category: category)
        defer { mounted.close() }
        let window = mounted.window
        try await Task.sleep(for: .milliseconds(90))
        window.layoutIfNeeded()
        var viewportChrome: (image: UIImage, height: CGFloat)?
        if category.isAccessibilityCategory {
            let top = page.scroll.convert(page.scroll.bounds, to: window).minY
            let viewport = try UIKitComparison.capture(window).png
            viewportChrome = (try #require(UIImage(data: viewport, scale: UIKitComparison.renderScale)), top)
            window.frame.size.height = max(874, ceil(top + page.scroll.contentSize.height + 34))
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(90))
            window.layoutIfNeeded()
            try #require(page.scroll.contentSize.height <= page.scroll.bounds.height, "\(name) must show all rows")
        }

        prepare(window)
        window.layoutIfNeeded()
        let png: Data
        do {
            png = try UIKitComparison.capture(window).png
        } catch UIKitComparison.Failure.incompleteRender where category.isAccessibilityCategory {
            // Draw the tall content through its layers, keeping the glass controls from the phone viewport.
            let chrome = try #require(viewportChrome)
            let format = UIGraphicsImageRendererFormat()
            format.scale = UIKitComparison.renderScale
            format.preferredRange = .standard
            format.opaque = true
            png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { context in
                window.layer.render(in: context.cgContext)
                context.cgContext.clip(to: CGRect(x: 0, y: 0, width: window.bounds.width, height: chrome.height))
                chrome.image.draw(at: .zero)
            }
        }
        try #require(png.count > 10_000)
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(png, named: name)
    }

    private static let pictureWords = [
        "alder", "wren", "thimble", "maple", "pebble", "willow", "harbor", "moth", "acorn", "cinder", "clover", "dune",
        "flint", "ribbon", "lichen", "birch", "starling", "quartz", "meadow", "bluebell", "tulip", "dovetail", "fern", "lilac",
    ]

    private static func settingsPage() throws -> SettingsPage {
        let center = DeviceApprovalHarness.center(service: FakeDeviceApprovalService(),
                                                   signer: try SoftwareDeviceApprovalSigner.vectors())
        center.model.actionKey = .ready(phoneKeyID: DeviceApprovalVectors.approverKeyID)
        let removal = DeviceApprovalScreenModel(center: center)
        return SettingsPage(content: .init(email: "robin@example.com", phoneName: "Robin's iPhone",
                                           build: "Alfonso 1.1 (47)", storageTotal: "412 MB"),
                            phoneRemoval: RemoveThisPhoneRow(screen: removal, style: .settingsCard))
    }
}

@MainActor
private final class FakeRecoveryPasskey: RecoveryPasskeyAuthorizing {
    var result: Result<SymmetricKey?, any Error>
    private(set) var calls: [(credentialID: Data, input: Data)] = []

    init(_ result: Result<SymmetricKey?, any Error>) { self.result = result }

    func output(credentialID: Data, input: Data, anchor: UIWindow) async throws -> SymmetricKey? {
        calls.append((credentialID, input))
        return try result.get()
    }
}

@MainActor
private struct RecoveryTestWindow {
    let scene: UIWindowScene
    let window: UIWindow
    private let previous: UIWindow?

    static func activeScene() throws -> UIWindowScene {
        try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
    }

    init(_ page: UIViewController, style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large) throws {
        scene = try Self.activeScene()
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
    }

    var labels: [String] {
        window.layoutIfNeeded()
        return WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
    }

    var numberedWords: [String] { labels.filter(isNumberedRecoveryWord) }
}

private func isNumberedRecoveryWord(_ label: String) -> Bool {
    label.first?.isNumber == true && label.contains(", ")
}

@MainActor
private func recoveryDescendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(recoveryDescendants) }
