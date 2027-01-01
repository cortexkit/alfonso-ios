import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Every Secrets screen and state, hosted in a window and drawn to PNG in
/// light and dark for review.
///
/// The PNGs are written only when `TEST_RUNNER_MOCK_RENDER_DIR` is set for the
/// run (the test process sees it as `MOCK_RENDER_DIR`), into that folder. The
/// screens are hosted either way, so a screen that can't be built still fails.
@MainActor
@Suite(.serialized)
struct SecretRenderTests {
    private static var writesReview: Bool { ProcessInfo.processInfo.environment["ALFONSO_SECRETS_CAPTURE"] == "after" }

    private static var renderDirectory: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"],
              !path.isEmpty
        else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    // MARK: The page

    @Test func aSecretCardWithANamedAgentGrant() async throws {
        let fixture = SecretSessionFixture()
        let body = try SecretListFlowVectors.body("api_key_agent_and_flow")
        await fixture.vault.always(.secretList, .body(String(decoding: body, as: UTF8.self)))
        let creature = UIImage(systemName: "hare.fill")
        let directory = SecretUseSamples.directory(creature: creature)
        let model = SecretsViewModel(home: .fixed(
            session: fixture.session(), memberID: fixture.vault.vaultMemberID ?? "", computerName: "Studio"))
        await model.reload()
        #expect(model.entries.first?.grants.first?.agentID == .named("agent-A"))
        for style in [UIUserInterfaceStyle.light, .dark] {
            try await draw(
                SecretsScreen.navigation(SecretsScreen(model: model, directory: directory, sceneState: .foregroundInactive)),
                name: "named-agent-grant-\(style == .dark ? "dark" : "light")",
                style: style, settle: 1.2)
        }
    }

    @Test func theListWithSecretsAndGrants() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(Self.listBody(now: Date())))
        try await renderPage("list", fixture: fixture, height: 1_500)
    }

    @Test func theEmptyList() async throws {
        try await renderPage("list-empty", fixture: SecretSessionFixture())
    }

    @Test func findingTheVault() async throws {
        let model = SecretsViewModel(home: SecretsHomeModel(computers: [], makeSession: { _ in
            preconditionFailure("The fixture never starts vault discovery")
        }))
        for style in [UIUserInterfaceStyle.light, .dark] {
            try await draw(SecretsScreen.navigation(SecretsScreen(model: model, sceneState: .foregroundInactive)),
                name: "finding-\(style == .dark ? "dark" : "light")", style: style, settle: 0.3)
        }
    }

    @Test func staleAndFilteredLists() async throws {
        let fixture = SecretSessionFixture()
        let body = Self.listBody(now: Date())
        await fixture.vault.always(.secretList, .body(body))
        try await renderPage("no-match", fixture: fixture, query: "not found")
        try await renderPage("stale", fixture: fixture) { model in
            await fixture.vault.always(.secretList, .lost)
            await model.refresh()
            #expect(model.isShowingStale)
            await fixture.vault.always(.secretList, .body(body))
        }
    }

    @Test func theLoadingPage() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretPhoneKeysRegister, .hang)
        try await renderPage("loading", fixture: fixture, load: false)
    }

    @Test func theFailedPage() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .lost)
        try await renderPage("failed", fixture: fixture)
    }

    @Test func theConflictPage() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretPhoneKeysRegister, .refusal("phone_key_conflict", "permanent"))
        try await renderPage("cannot-conflict", fixture: fixture)
    }

    @Test func theNoEnclavePage() async throws {
        let fixture = SecretSessionFixture()
        fixture.maker.refusal = .unavailableOnSimulator
        try await renderPage("cannot-no-enclave", fixture: fixture)
    }

    @Test func theDeleteConfirmation() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(Self.listBody(now: Date())))
        // The sheet shows once the vault has issued the statement for github.
        let statement = try SecretDeleteStatementReplies.v1(name: "github", incarnation: "0123456789abcdef0123456789abcdef")
        await fixture.vault.always(.secretDelete, .body(statement))
        try await renderPage("delete-confirmation", fixture: fixture, confirmDelete: "github", settle: 2.0)
    }

    @Test func theRevokeConfirmation() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(Self.listBody(now: Date())))
        try await renderPage("revoke-confirmation", fixture: fixture, confirmRevoke: true, settle: 2.0)
    }

    /// The page after one of github's grants was revoked: the notice says so
    /// and the fresh list no longer has the grant.
    @Test func theListAfterARevoke() async throws {
        let fixture = SecretSessionFixture()
        let now = Date()
        // Each appearance reads the full list first, then the list without
        // the revoked grant after the revoke.
        await fixture.vault.script(.secretList, .body(Self.listBody(now: now)), .body(Self.listBody(now: now)))
        await fixture.vault.always(.secretList, .body(Self.listBody(now: now, revokedMason: true)))
        await fixture.vault.always(.secretRevokeGrant, .body(#"{"outcome":"revoked"}"#))
        try await renderPage("list-after-revoke", fixture: fixture, height: 1_500) { model in
            let grant = try #require(model.entries.first { $0.name == "github" }?.grants.last)
            await model.revoke(grant, on: model.session)
            try #require(model.notice != nil, "setup: the revoke left no notice")
        }
    }

    // MARK: Where the secrets are

    /// The menu's page in each state of finding the home: one computer keeping
    /// the secrets (the page as it reads today), no vault at all, computers
    /// that disagree, a found home with another computer unanswered, and the
    /// home itself not answering.
    @Test(arguments: ["home-found", "home-found-with-dropout", "no-vault", "disagreement", "incomplete", "home-unreachable"])
    func thePageWhereTheSecretsAre(_ name: String) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let home = SecretFakeVault(memberID: "fed-computer:\(String(repeating: "3", count: 32))")
            let studio = SecretFakeVault(memberID: "fed-computer:\(String(repeating: "1", count: 32))")
            let mini = SecretFakeVault(memberID: "fed-computer:\(String(repeating: "2", count: 32))")
            let homeID = try #require(home.vaultMemberID)
            let studioID = studio.vaultMemberID
            func answer(_ vault: SecretFakeVault, home isHome: Bool, naming member: String?) async {
                let id = member.map { "\"\($0)\"" } ?? "null"
                await vault.always(.secretHome, .body("{\"home\":\(isHome),\"home_member_id\":\(id)}"))
            }
            switch name {
            case "home-found", "home-found-with-dropout":
                await answer(home, home: true, naming: homeID)
                if name == "home-found-with-dropout" {
                    await studio.always(.secretHome, .lost)
                } else {
                    await answer(studio, home: false, naming: homeID)
                }
                await answer(mini, home: false, naming: homeID)
                await home.always(.secretList, .body(Self.listBody(now: Date())))
            case "no-vault":
                await studio.setOffered(false)
                await mini.setOffered(false)
                await home.setOffered(false)
            case "disagreement":
                await answer(home, home: true, naming: homeID)
                await answer(studio, home: false, naming: studioID)
                await answer(mini, home: false, naming: homeID)
            case "incomplete":
                await home.always(.secretHome, .lost)
                await answer(mini, home: false, naming: homeID)
                await answer(studio, home: false, naming: homeID)
            default:
                // The first check finds the home while every computer answers:
                // the home answers once, then goes silent, so the check after
                // it reads as the home not answering rather than as nothing
                // known.
                await home.script(
                    .secretHome, .body("{\"home\":true,\"home_member_id\":\"\(homeID)\"}"))
                await home.always(.secretHome, .lost)
                await answer(mini, home: false, naming: homeID)
                await answer(studio, home: false, naming: homeID)
            }
            let fixture = SecretSessionFixture()
            let model = SecretsHomeModel(
                computers: [
                    SecretHomeComputer(key: String(repeating: "a", count: 64), name: "home-mac", client: home),
                    SecretHomeComputer(key: String(repeating: "b", count: 64), name: "studio", client: studio),
                    SecretHomeComputer(key: String(repeating: "c", count: 64), name: "mini", client: mini),
                ],
                makeSession: { _ in fixture.session(over: home) })
            if name == "home-unreachable" {
                // The home the page knew before this check is the one that
                // stopped answering: once a check has found it, its own query
                // is lost.
                let previous = try #require(await model.check())
                #expect(previous.memberID == homeID)
                await home.always(.secretHome, .lost)
            }
            let page = SecretsViewModel(home: model)
            await page.reload()
            if name == "home-unreachable" {
                guard case .homeUnreachable = model.phase else {
                    Issue.record("Expected the previously found vault to be unreachable")
                    return
                }
            }
            if name == "home-found-with-dropout" {
                #expect(page.canChange)
                #expect(model.unaskedLine == "studio couldn't be asked just now.")
            }
            try await draw(
                SecretsScreen.navigation(SecretsScreen(model: page, sceneState: .foregroundInactive)),
                name: "\(name)-\(style == .dark ? "dark" : "light")", style: style, settle: 1.2)
        }
    }

    // MARK: The entry screen

    @Test(arguments: SecretEntryModel.LocationChoice.allCases)
    func theAPIKeyEntry(choice: SecretEntryModel.LocationChoice) async throws {
        try await renderEntry("entry-api-key-\(choice.rawValue)") { model in
            model.name = "github"
            model.host = "api.github.com"
            model.pathPrefix = "/repos/cortexkit"
            model.locationChoice = choice
            switch choice {
            case .bearer: break
            case .basic: model.locationValue = "git"
            case .header: model.locationValue = "X-Api-Key"
            case .query: model.locationValue = "api_key"
            case .jsonPointer: model.locationValue = "/auth/token"
            }
            model.apiKey = "ghp_not_a_real_key"
        }
    }

    @Test func theSiteLoginEntry() async throws {
        try await renderEntry("entry-site-login") { model in
            model.kind = .siteLogin
            model.name = "example-login"
            model.origin = "https://example.com"
            model.username = "alice"
            model.password = "correct horse"
        }
    }

    @Test func additionalDestinationsAndSudoEntry() async throws {
        try await renderEntry("entry-multi-host") { model in
            model.additionalHosts.append(.init(host: "api.example.org", pathPrefix: "/v2"))
        }
        try await renderEntry("entry-multi-site") { model in
            model.kind = .siteLogin
            model.additionalSites.append(.init(origin: "https://example.org"))
        }
        try await renderEntry("entry-sudo") { model in
            model.kind = .sudoPassword
            model.password = "example only"
        }
    }

    @Test func theVaultHoldNote() async throws {
        let hold = try #require(RemotePairingVaultHold(refusal: SecretRefusal(code: "fed_not_exposed"),
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "3", count: 64), name: "Studio", confirmedOn: "Vault")))
        for style in [UIUserInterfaceStyle.light, .dark] {
            try await draw(VaultHoldReferencePage(hold: hold, fingerprint: SecretSessionFixture.phoneFingerprint),
                name: "vault-hold-\(style == .dark ? "dark" : "light")",
                style: style, settle: 0.3)
        }
    }

    @Test func theAPIKeyEntryWithErrors() async throws {
        try await renderEntry("entry-api-key-errors") { model in
            model.name = "github key"
            model.host = "api_github.com"
            model.pathPrefix = "/v1/"
            model.locationChoice = .header
            model.locationValue = "Authorization"
            _ = model.validate()
        }
    }

    @Test func theSiteLoginEntryWithErrors() async throws {
        try await renderEntry("entry-site-login-errors") { model in
            model.kind = .siteLogin
            model.name = "example"
            model.origin = "http://example.com/login"
            model.username = "alice"
            model.otpauth = "otpauth://hotp/x:alice?secret=JBSWY3DP"
            _ = model.validate()
        }
    }

    @Test func theEntryAfterALostAnswer() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretDeposit, .lost)
        try await renderEntry("entry-unanswered", fixture: fixture) { model in
            model.name = "openai"
            model.host = "api.openai.com"
            model.apiKey = "sk-not-a-real-key"
            await model.store()
        }
    }

    @Test func theEntryWhenTheNameIsTaken() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretDeposit, .refusal("name_exists", "permanent"))
        try await renderEntry("entry-name-exists", fixture: fixture) { model in
            model.name = "openai"
            model.host = "api.openai.com"
            model.apiKey = "sk-not-a-real-key"
            await model.store()
        }
    }

    /// The form as the app switcher's snapshot shows it: blurred.
    @Test func theBlurredEntry() async throws {
        try await renderEntry("entry-blurred", shield: .always) { model in
            model.name = "github"
            model.host = "api.github.com"
            model.apiKey = "ghp_not_a_real_key"
        }
    }

    // MARK: Hosting

    /// The page over one computer, as an approval card opens it: the grants it
    /// already read from that computer's vault.
    private func renderPage(
        _ name: String, fixture: SecretSessionFixture,
        load: Bool = true, confirmDelete: String? = nil, confirmRevoke: Bool = false, settle: Double = 1.2,
        height: CGFloat? = nil, query: String = "", act: (SecretsViewModel) async throws -> Void = { _ in }
    ) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let model = SecretsViewModel(home: .fixed(
                session: fixture.session(), memberID: fixture.vault.vaultMemberID ?? "", computerName: "Studio"))
            if load { await model.reload() }
            try await act(model)
            let entry = confirmDelete.flatMap { wanted in model.entries.first { $0.name == wanted } }
            if confirmDelete != nil { try #require(entry != nil, "setup: no secret to delete") }
            let grant = confirmRevoke ? model.entries.first?.grants.first : nil
            if confirmRevoke { try #require(grant != nil, "setup: no grant to revoke") }
            try await draw(
                SecretsScreen.navigation(SecretsScreen(model: model, confirmingDelete: entry, confirmingRevoke: grant,
                    query: query, sceneState: .foregroundInactive)),
                name: "\(name)-\(style == .dark ? "dark" : "light")", style: style, settle: settle,
                height: height)
        }
    }

    private func renderEntry(
        _ name: String, fixture: SecretSessionFixture = SecretSessionFixture(),
        shield: SecretEntryScreen.Shield = .never,
        setUp: (SecretEntryModel) async -> Void
    ) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let session = fixture.session()
            _ = await session.prepare()
            let model = SecretEntryModel(session: session, computerName: "Studio", existingNames: ["github"])
            await setUp(model)
            // Taller than the screen, so the whole form shows in one image.
            // Unblurred unless asked: the test window is never the active
            // app's, so following the app would draw every form blurred.
            try await draw(
                SecretEntryScreen(model: model, shield: shield), name: "\(name)-\(style == .dark ? "dark" : "light")",
                style: style, settle: 1.2, height: 1_300, betweenCategories: { model.wipeSecret() })
        }
    }

    private func draw(
        _ create: @autoclosure () -> UIViewController, name: String, style: UIUserInterfaceStyle, settle: Double,
        height: CGFloat? = nil, betweenCategories: () -> Void = {}
    ) async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let root = TestFolders.repository
        let fixtures = root.appendingPathComponent("AlfonsoTests/Fixtures/uikit-port/secrets", isDirectory: true)
        let artifacts = root.appendingPathComponent(".cortexkit/internal-docs/uikit-port/secrets", isDirectory: true)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry), "Unexpected capture geometry: \(geometry)")
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
            window.traitOverrides.preferredContentSizeCategory = category
            let controller = create()
            window.rootViewController = controller
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(name.contains("-confirmation-") ? 750 : 250))
            if name.contains("-confirmation-") {
                // The page presents the sheet from its viewDidAppear, animated.
                // Its buttons take touches only once the presentation has
                // finished, which a busy machine can delay past the wait above.
                try #require(await ChatScreenSupport.eventually(seconds: 10) {
                    guard let sheet = controller.presentedViewController else { return false }
                    return !sheet.isBeingPresented && sheet.transitionCoordinator == nil
                }, "The confirmation never finished appearing")
            }
            let capture = try UIKitComparison.capture(window)
            let fixture = "\(name)-\(geometry)\(category == .large ? "" : "-axl")"
            let review = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("diff"),
                referencePNGFolder: artifacts.appendingPathComponent("before"))
            if Self.writesReview {
                let after = artifacts.appendingPathComponent("after")
                try UIKitComparison.ReviewArtifacts(folder: after).writeReferencePNG(capture.png, named: fixture)
                try capture.writeAccessibility(to: after, named: fixture)
            }
            let confirmation = name.contains("-confirmation-")
            let modalReference = confirmation && geometry != "402x874"
            let differences = try UIKitComparison.compare(window, referenceIn: fixtures, named: fixture, review: review,
                capture: capture, allowTruncationOf: name.hasPrefix("entry-") && geometry == "402x874" && category == .accessibilityExtraLarge
                    ? ["Password for sudo on Studio"] : [], adjustReference: { elements in
                    if modalReference {
                        return elements.suffix(5).enumerated().map { index, value in
                            var element = value
                            element.readingOrder = index
                            return element
                        }
                    }
                    guard name.hasPrefix("entry-blurred-") else { return elements }
                    // An opaque privacy cover leaves only the non-sensitive bar accessible.
                    return elements.filter { $0.readingOrder < 2 }
                })
            #expect(differences.isEmpty, "\(fixture): \(differences.prefix(8).joined(separator: "; ")) (\(differences.count) differences)")
            if confirmation {
                let sheet = try #require(controller.presentedViewController, "The confirmation never appeared")
                if modalReference { #expect(capture.accessibility.count == 5, "Only the modal sheet is accessible on iPad") }
                checkSecretTaps(in: sheet.view, window: window)
                await withCheckedContinuation { continuation in sheet.dismiss(animated: false) { continuation.resume() } }
                let theme = style == .dark ? "dark" : "light"
                let underlying = "list-\(theme)-\(geometry)\(category == .large ? "" : "-axl")"
                let listDifferences = try UIKitComparison.compare(window, referenceIn: fixtures, named: underlying,
                    review: UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("dismissed")))
                #expect(listDifferences.isEmpty, "\(underlying) after dismissing \(fixture): \(listDifferences)")
            } else if !name.hasPrefix("entry-blurred-") {
                checkSecretTaps(in: controller.view, window: window)
            }
            window.rootViewController = nil
            if category == .large { betweenCategories() }
        }
        guard let directory = Self.renderDirectory else { return }
        var frame = CGRect(origin: .zero, size: size)
        if let height { frame.size.height = height }
        window.frame = frame
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = create()
        window.makeKeyAndVisible()
        try await Task.sleep(for: .seconds(settle))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000, "\(name) drew almost nothing")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(name).png")
        try data.write(to: url, options: .atomic)
        print("secrets render: \(url.path)")
    }

    /// A list with an API key held by two grants, a login held by a worker for
    /// an hour, and a secret the computer can't read, timed around `now`.
    /// `revokedMason` leaves out the API key's day-long grant to agent-mason,
    /// as the list reads once that grant is revoked.
    private static func listBody(now: Date, revokedMason: Bool = false) -> String {
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let mason = revokedMason ? "" : #",{"grant_id":"01HF7YB0000000000000000003","scope":{"owner":"reserved:prefrontal","kind":"head","ref":"agent-mason"},"coverage":"scope","duration":"session","expires_at_ms":"#
            + "\(ms + 50_000_000)}"
        return """
        {"secrets":[
        {"name":"github","kind":"agent_api_key","incarnation":"0123456789abcdef0123456789abcdef","state":"active","host":"api.github.com","path_prefix":"/repos/cortexkit","location":"header:X-Api-Key","grants":[
          {"grant_id":"01HF7YB0000000000000000001","scope":{"owner":"reserved:prefrontal","kind":"head","ref":"H"},"coverage":"agent_and_workers","duration":"permanent","last_use_ms":\(ms - 7_200_000)}\(mason)]},
        {"name":"example-login","kind":"site_login","incarnation":"fedcba9876543210fedcba9876543210","state":"active","origin":"https://example.com","grants":[
          {"grant_id":"01HF7YB0000000000000000002","scope":{"owner":"reserved:prefrontal","kind":"worker","ref":"W"},"coverage":"scope","duration":"hour","expires_at_ms":\(ms + 2_400_000),"last_use_ms":\(ms - 300_000)}]},
        {"name":"openai","kind":"agent_api_key","incarnation":"00000000000000000000000000000149","state":"corrupt","host":"api.openai.com","location":"authorization_bearer","grants":[]}
        ]}
        """
    }
}

@MainActor
private func checkSecretTaps(in view: UIView, window: UIWindow) {
    guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
    if let control = view as? UIControl, control.isEnabled, !control.bounds.isEmpty {
        let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        var clips = false
        var ancestor = control.superview
        while let parent = ancestor {
            if parent.clipsToBounds, !parent.bounds.contains(parent.convert(center, from: window)) { clips = true; break }
            ancestor = parent.superview
        }
        if !clips, window.bounds.contains(center) {
            let hit = window.hitTest(center, with: nil)
            #expect(hit?.isDescendant(of: control) == true,
                "\(control.accessibilityLabel ?? (control as? UITextField)?.placeholder ?? NSStringFromClass(type(of: control))) is drawn but not tappable at \(center)")
        }
    }
    for child in view.subviews { checkSecretTaps(in: child, window: window) }
}

@MainActor
@Suite(.serialized)
struct SecretNativeScreenTests {
    @Test func reopeningSecretsReusesTextMeasurementsWithoutChangingListHeight() throws {
        func open(width: CGFloat, category: UIContentSizeCategory) throws -> (height: CGFloat, measurements: Int) {
            let page = SecretsScreen(model: SecretsLaunchFixture.model(), sceneState: .foregroundInactive,
                                     clock: MenuPageClock(now: { SecretsLaunchFixture.clock }), observesScene: false)
            page.traitOverrides.preferredContentSizeCategory = category
            page.view.frame = CGRect(x: 0, y: 0, width: width, height: 800)
            var measurements = 0
            MenuBox.didMeasureText = { measurements += 1 }
            defer { MenuBox.didMeasureText = nil }
            page.viewDidLayoutSubviews()
            try #require(page.scroll.contentSize.height > 8_000)
            return (page.scroll.contentSize.height, measurements)
        }

        func sendMemoryWarning() {
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        }

        sendMemoryWarning()
        let cold = try open(width: 402, category: .large)
        try #require(cold.measurements >= 100)

        let reopened = try open(width: 402, category: .large)
        #expect(reopened.measurements == 0)
        #expect(reopened.height == cold.height)

        let narrow = try open(width: 280, category: .large)
        #expect(narrow.measurements > 0)
        let largerText = try open(width: 402, category: .accessibilityExtraLarge)
        #expect(largerText.measurements > 0)
        #expect(largerText.height > cold.height)

        sendMemoryWarning()
        let afterMemoryWarning = try open(width: 402, category: .large)
        #expect(afterMemoryWarning.measurements == cold.measurements)
        #expect(afterMemoryWarning.height == cold.height)
    }

    /// Nobody has allowed this phone to Studio's vault yet, so no computer offers the question where secrets are.
    @Test func aVaultThatWaitsForAWordIsNeverCalledEmpty() async throws {
        let pair = SecretHomePair()
        await pair.studio.withhold(.secretHome)
        await pair.home.setOffered(false)
        await pair.studio.always(.ownProofRead, .body(String(decoding: try OwnProofTestsHelpers.sampleReplyData("iphone_vault_held"), as: UTF8.self)))
        let model = pair.page()
        let page = SecretsScreen(model: model, observesScene: false)
        let (window, previous) = try makeWindow()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.rootViewController = page
        window.makeKeyAndVisible()
        var phases: [SecretsHomeModel.Phase] = []
        try #require(await ChatScreenSupport.eventually {
            phases.append(model.home.phase)
            if case .vaultHeld = model.home.phase { return true }
            return false
        })
        #expect(!phases.contains(.noVault), "the page said for a moment that no computer keeps secrets")
        guard case let .vaultHeld(holds, _) = model.home.phase else { return }
        #expect(holds == [RemotePairingVaultHold(computer: "studio")])
        try await settle(window)
        let words = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        #expect(words.contains { $0.contains("On studio, open Computers and allow vault use") }, "\(words)")
        #expect(!words.contains(SecretHome.noVaultLine))
        // Somebody allows it there.
        await pair.studio.withhold(.secretHome, false)
        await pair.studioClaimsHome()
        await pair.studio.always(.secretList, .body(SecretsHomeModelTestsHelpers.listWithOneGrant))
        await model.reload()
        #expect(model.home.home?.computerKey == pair.studioKey)
    }

    @Test func anotherReaderFindingTheVaultStartsOneReadOnTheVisiblePage() async throws {
        let pair = SecretHomePair()
        await pair.studio.setOffered(false)
        await pair.home.setOffered(false)
        let model = pair.page()
        let page = SecretsScreen(model: model, observesScene: false)
        let (window, previous) = try makeWindow()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.rootViewController = page
        window.makeKeyAndVisible()
        try #require(await ChatScreenSupport.eventually { model.home.phase == .noVault })
        await pair.home.setOffered(true)
        await pair.homeClaimsHome()
        await pair.home.always(.secretList, .body(SecretsHomeModelTestsHelpers.listWithOneGrant))
        // Another feature checks the same resolver without calling page.reload().
        _ = await model.home.check()
        try #require(model.home.home?.computerKey == pair.homeKey)
        #expect(await ChatScreenSupport.eventually { model.canChange && model.entries.first?.name == "github" })
        try await settle(window)
        #expect(await pair.home.calls(.secretList).count == 1)
        #expect(await pair.studio.calls(.secretList).isEmpty)
    }

    @Test func shownScreensRelayoutAndUnchangedDataDoesNotReconfigure() async throws {
        let model = SecretsLaunchFixture.model()
        #expect(model.entries.count == 100)
        let page = SecretsScreen(model: model, sceneState: .foregroundInactive, clock: MenuPageClock(now: { SecretsLaunchFixture.clock }))
        let entry = SecretEntryModel(session: try #require(model.session), computerName: "Studio")
        let deposit = SecretEntryScreen(model: entry, shield: .never)
        let (window, previous) = try makeWindow()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        for (controller, counts, body) in [
            (page as UIViewController, { (page.snapshotsApplied, page.viewsConfigured) }, SecretPresentation.introduction(computer: "Studio")),
            (deposit, { (deposit.snapshotsApplied, deposit.viewsConfigured) }, "Add a secret")
        ] {
            window.traitOverrides.preferredContentSizeCategory = .large
            window.rootViewController = controller
            window.makeKeyAndVisible()
            try await settle(window)
            let initial = counts()
            try #require(initial.0 > 0 && initial.1 > 0)
            let before = try #require(frame(of: body, in: window))
            for _ in 0..<3 {
                page.refresh()
                controller.view.setNeedsLayout()
                window.layoutIfNeeded()
            }
            #expect(counts() == initial)
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            try await settle(window)
            let after = try #require(frame(of: body, in: window))
            #expect(window.rootViewController === controller)
            #expect(after.height > before.height)
            #expect(counts().0 == initial.0 + 1)
        }
    }

    @Test func longListDrawsToBottomSafeAreaAndSearchKeepsFocus() async throws {
        let (window, previous) = try makeWindow()
        let page = SecretsScreen(model: SecretsLaunchFixture.model(), sceneState: .foregroundInactive)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await settle(window)
        #expect(page.scroll.contentSize.height > page.view.bounds.height * 10)
        #expect(page.scroll.frame.maxY == page.view.bounds.maxY)
        #expect(page.scroll.contentInset.bottom == page.view.safeAreaInsets.bottom)
        let card = try #require(descendants(of: page.scroll).compactMap { $0 as? PaperSurface }.first { $0.style.radius == 22 })
        #expect(card.layer.borderWidth == 0.75)
        #expect(card.layer.shadowRadius == 10)
        #expect(card.layer.shadowOffset == CGSize(width: 0, height: 3))
        #expect(card.layer.shadowOpacity == 0.045)
        let field = try #require(findField(in: page.view, prompt: "Search secrets"))
        let parent = field.superview
        try #require(field.becomeFirstResponder())
        for char in "Secret 00" {
            field.insertText(String(char))
            try await settle(window)
            #expect(field.isFirstResponder && field.superview === parent)
        }
        #expect(field.text == "Secret 00")
        #expect(WindowAccessibilityTree.contains(label: "Secret 001", in: window))
        #expect(!WindowAccessibilityTree.contains(label: "Secret 010", in: window))
        field.resignFirstResponder()
    }

    @Test func activationShieldCoversDraftButDoesNotRemoveTheFocusedField() async throws {
        let (window, previous) = try makeWindow()
        let model = SecretEntryModel(session: SecretSessionFixture().session(), computerName: "Studio")
        model.kind = .siteLogin
        model.name = "example draft name"
        model.origin = "https://example.org"
        model.username = "example draft user"
        model.password = "example-draft-secret"
        let controller = SecretEntryScreen(model: model)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let center = NotificationCenter.default
        let scene = try #require(window.windowScene)
        center.post(name: UIScene.didActivateNotification, object: scene)
        try await settle(window)
        let input = try #require(findField(in: controller.view, prompt: "Username"))
        let parent = input.superview
        try #require(input.becomeFirstResponder())
        for char in " types here" {
            input.insertText(String(char))
            try await settle(window)
            #expect(input.isFirstResponder && input.superview === parent)
        }
        let before = Set(WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityValue))
        #expect(before.contains(model.name) && before.contains(model.origin) && before.contains(model.username))
        #expect(!before.contains(model.password), "A password is masked even before shielding")
        center.post(name: UIScene.willDeactivateNotification, object: nil)
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        #expect(Set(WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityValue)) == before)
        center.post(name: UIScene.willDeactivateNotification, object: scene)
        let covered = try UIKitComparison.capture(window)
        #expect(covered.accessibility.compactMap(\.label) == ["Cancel", "Store"])
        #expect(covered.accessibility.compactMap(\.value).isEmpty)
        for prompt in ["Name, such as github", "https://example.com", "Username", "Password"] {
            let field = try #require(findField(in: controller.view, prompt: prompt))
            let rect = field.convert(field.bounds, to: window).intersection(window.bounds).insetBy(dx: 2, dy: 2)
            try #require(rect.width > 0 && rect.height > 0)
            #expect(try isSolidPaper(covered.png, area: rect), "The shield must cover the full \(prompt) row")
        }
        #expect(input.isFirstResponder && input.superview === parent)
        center.post(name: UIScene.didActivateNotification, object: nil)
        #expect(WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityValue).isEmpty)
        center.post(name: UIScene.didActivateNotification, object: scene)
        #expect(input.isFirstResponder && input.superview === parent)
        #expect(input.text == model.username)
        #expect(model.password == "example-draft-secret")
        input.resignFirstResponder()
    }

    @Test func secureFieldHasStockAccessibilityValueWhenFilled() async throws {
        let (window, previous) = try makeWindow()
        let controller = UIViewController()
        let stock = UITextField(frame: CGRect(x: 20, y: 120, width: 250, height: 44))
        stock.isSecureTextEntry = true
        let port = SecretTextField(prompt: "Password", secure: true, form: true)
        port.frame = CGRect(x: 20, y: 180, width: 250, height: 44)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        controller.view.addSubview(stock)
        controller.view.addSubview(port)
        for value in ["test", "different test value"] {
            stock.text = value
            port.text = value
            try await settle(window)
            #expect(stock.accessibilityValue != value)
            #expect(port.accessibilityValue == stock.accessibilityValue)
        }
    }

    @Test func profileKeyStoreCanSignInSoftwareWithoutUsingItsKeychain() async throws {
        let store = SecretsLaunchFixture.offlineKeyStore
        let key = try store.maker.makeKey()
        #expect(store.derivePublicKey(key.keyData) == key.publicKey)
        let bytes = Data("offline fixture".utf8)
        let signature = try await store.maker.signer(keyData: key.keyData, publicKey: key.publicKey).sign(bytes, reason: "")
        #expect(SecretSignature.isValid(signature, for: bytes, publicKey: key.publicKey))
    }

    enum EntryExit: String, CaseIterable { case cancel, sheetDismissal, stored }

    @Test(arguments: EntryExit.allCases)
    func exitingEntryWipesModelAndMountedSecureControls(_ exit: EntryExit) async throws {
        let (window, previous) = try makeWindow()
        let presenter = UIViewController()
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let fixture = SecretSessionFixture()
        let session = fixture.session()
        _ = await session.prepare()
        let model = SecretEntryModel(session: session, computerName: "Studio")
        model.name = "example-key"
        model.host = "api.example.com"
        model.apiKey = "demo-api-key-0001"
        model.password = "example-password"
        model.otpauth = "example-otp-link"
        if exit != .stored { model.kind = .siteLogin }
        var stored = 0
        let sheet = SecretEntryScreen(model: model, shield: .never, onStored: { stored += 1 })
        await withCheckedContinuation { continuation in presenter.present(sheet, animated: false) { continuation.resume() } }
        try await settle(window)
        let secure = descendants(of: sheet.view).compactMap { $0 as? UITextField }.filter(\.isSecureTextEntry)
        try #require(secure.count == (exit == .stored ? 1 : 2))
        try #require(secure.allSatisfy { $0.text?.isEmpty == false })
        switch exit {
        case .cancel, .stored:
            let name = exit == .cancel ? "Cancel" : "Store"
            let action = try #require(descendants(of: sheet.view).compactMap { $0 as? SecretActionButton }
                .first { $0.accessibilityLabel == name })
            try #require(action.accessibilityActivate())
            guard exit == .cancel else { break }
            // Typed words are only given up after a question.
            for _ in 0..<120 where sheet.presentedViewController?.viewIfLoaded?.window == nil || sheet.presentedViewController?.isBeingPresented == true {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(!model.apiKey.isEmpty && !model.password.isEmpty)
            let question = try #require(sheet.presentedViewController as? PaperConfirmationController)
            let discard = try #require(descendants(of: question.view).compactMap { $0 as? PaperButton }.first { $0.accessibilityLabel == "Discard" })
            discard.sendActions(for: .touchUpInside)
        case .sheetDismissal:
            let presentation = try #require(sheet.presentationController)
            #expect(sheet.presentationControllerShouldDismiss(presentation))
            // Exercise the sheet disappearance callback used by both
            // UIKit's drag-to-dismiss and a programmatic dismissal.
            await withCheckedContinuation { continuation in sheet.dismiss(animated: false) { continuation.resume() } }
        }
        for _ in 0..<120 where sheet.view.window != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(sheet.view.window == nil)
        #expect(model.apiKey.isEmpty && model.password.isEmpty && model.otpauth.isEmpty)
        #expect(secure.allSatisfy { $0.text?.isEmpty != false })
        #expect(stored == (exit == .stored ? 1 : 0))
        #expect(await fixture.vault.calls(.secretDeposit).count == (exit == .stored ? 1 : 0))
    }

    private func makeWindow() throws -> (UIWindow, UIWindow?) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.traitOverrides.preferredContentSizeCategory = .large
        return (window, previous)
    }

    private func settle(_ window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(45))
        window.layoutIfNeeded()
    }

    private func frame(of label: String, in window: UIWindow) -> CGRect? {
        WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == label }?.accessibilityFrame
    }

    private func findField(in view: UIView, prompt: String) -> UITextField? {
        if let field = view as? UITextField, field.placeholder == prompt { return field }
        return view.subviews.lazy.compactMap { findField(in: $0, prompt: prompt) }.first
    }

    private func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    private func isSolidPaper(_ data: Data, area: CGRect) throws -> Bool {
        let source = try #require(UIImage(data: data)?.cgImage)
        let rect = area.applying(CGAffineTransform(scaleX: UIKitComparison.renderScale, y: UIKitComparison.renderScale)).integral
        let image = try #require(source.cropping(to: rect))
        let pixels = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pointer = try #require(pixels.data).assumingMemoryBound(to: UInt32.self)
        return (0..<(image.width * image.height)).allSatisfy { pointer[$0] == pointer[0] }
    }
}
