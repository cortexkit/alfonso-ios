import CryptoKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct RecoveryPasskeyPhoneCardTests {
    private typealias F = RecoveryPhoneSamples
    private static let computer = "home-mac"

    @Test func rendersNeedsYouRowAndReadyCardInLightDarkAndLargestText() async throws {
        let record = try F.record()
        let statement = try #require(record.recoveryPasskeyPhone)
        let now = Date(timeIntervalSince1970: Double(statement.issuedAtMillis) / 1_000 + 60)
        let members = SecretVaultMembers(memberIDs: [statement.computer])
        let items = AgentPagePresentation.attentionApprovals(consents: [record], unreadable: [], members: members,
                                                            computerNames: [Self.computer])
        #expect(items.first?.byline == "From home-mac")
        #expect(items.first?.question == "Make a recovery passkey file")
        #expect(items.first?.approvalExpiry == statement.expiresAtMillis)
        let domain = "recovery-card-tests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = AttentionModel(defaults: defaults)
        model.tab = .approvals
        model.approvals = items
        let list = AttentionListController(model: model, clock: .init(now: { now }, sleep: { try await Task.sleep(for: $0) }),
                                           open: { _ in }, openAgent: { _ in })
        try await withPage(list) { host in
            let labels = host.labels
            #expect(labels.contains { $0.contains("Make a recovery passkey file") && $0.contains("Expires in 9 min") })
            try host.render("01-approvals-row-light")
        }
        for (name, style, text) in [
            ("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large),
            ("dark", .dark, .large), ("axxxl", .light, .accessibilityExtraExtraExtraLarge),
        ] {
            let dependencies = try Dependencies(record)
            let page = dependencies.page(now: now)
            try await withPage(page, style: style, text: text) { host in
                let expected = ["Approval needed", "Vault on home-mac", "Expires in 9 min", "Make a recovery passkey file",
                                "Computer · home-mac", "Recovery key · 98eb 7541", "Approve, then verify it’s you", "Decline",
                                "You verify it’s you twice: once for the passkey, once to approve."]
                #expect(host.labels.filter { expected.contains($0) } == expected)
                try host.render("02-card-page-\(name)")
            }
        }
    }

    @Test func sealingThenCancelAndSaveUseOneSealedFile() async throws {
        let dependencies = try Dependencies(F.record())
        let gate = SecretTestGate()
        dependencies.sealing = gate
        let page = dependencies.page()
        try await withPage(page) { host in
            let operation = try #require(page.card.approve())
            await gate.waitUntilEntered()
            defer { Task { await gate.release() } }
            try host.render("03-sealing-light")
            #expect(host.labels.contains("Passkey"))
            #expect(host.labels.contains("Approval"))
            #expect(host.labels.contains("Sealing the file on home-mac"))
            #expect(!host.labels.contains("Save the file"))
            await gate.release()
            await operation.value

            page.card.save()
            let cancel = try #require(dependencies.finishExport)
            cancel(false)
            #expect(host.labels.contains("Not saved yet. The file is only on this screen until you save it."))
            #expect(page.isModalInPresentation)
            try host.render("04-not-saved-light")

            page.card.save()
            let save = try #require(dependencies.finishExport)
            save(true)
            #expect(host.labels.contains("Saved. Keep it with your important files."))
            #expect(host.labels.contains("home-mac shows that your phone made the file."))
            #expect(host.labels.contains("This file holds your recovery key, not your vault. If you lose every computer, you'll also need a vault backup. Until the desktop can restore it, keep a password file or the 24 words on paper too."))
            #expect(!page.isModalInPresentation)
            #expect(dependencies.exported.count == 2)
            #expect(dependencies.exported.first == dependencies.exported.last)
            #expect(dependencies.sealCalls == 1)
            #expect(dependencies.signCalls == 1)
            #expect(dependencies.attempts.available(dependencies.statement, now: dependencies.statement.issuedAtMillis + 1) == false)
            try host.render("05-saved-light")
        }
    }

    @Test func passkeyWithoutPRFDeclinesAndNeverSigns() async throws {
        let dependencies = try Dependencies(F.record())
        dependencies.passkey.output = nil
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            #expect(host.labels.contains("This passkey can't lock a recovery file. home-mac offers a password file instead."))
            #expect(host.labels.contains("Done"))
            #expect(dependencies.declines == 1)
            #expect(dependencies.signCalls == 0)
            #expect(dependencies.sealCalls == 0)
            try host.render("06-no-prf-light")
        }
    }

    @Test func closeDuringSealingKeepsThePageUntilTheFileArrives() async throws {
        let dependencies = try Dependencies(F.record())
        let gate = SecretTestGate()
        dependencies.sealing = gate
        let page = dependencies.page()
        try await withPage(page) { host in
            let operation = try #require(page.card.approve())
            await gate.waitUntilEntered()
            #expect(page.isModalInPresentation)
            #expect(page.closeButton.accessibilityActivate())
            #expect(dependencies.closeCalls == 0)
            #expect(!operation.isCancelled)
            #expect(host.labels.contains("Sealing the file on home-mac"))
            await gate.release()
            await operation.value
            #expect(host.labels.contains("Save the file"))
            #expect(page.isModalInPresentation, "Keep the lock until the file is saved or the person confirms leaving")
        }
    }

    @Test func aSealProvedNotSentShowsTheFailureAndOffersApprovalAgain() async throws {
        let dependencies = try Dependencies(F.record())
        let success = dependencies.reply
        dependencies.reply = .notSent
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            #expect(host.labels.contains("Couldn't make the file"))
            #expect(!host.labels.contains("Details"))
            #expect(host.labels.contains("Approve, then verify it’s you"))
            #expect(!page.isModalInPresentation)
            dependencies.reply = success
            await (try #require(page.card.approve())).value
            #expect(dependencies.signCalls == 2)
            #expect(dependencies.sealCalls == 2)
            #expect(host.labels.contains("Save the file"))
            #expect(!host.labels.contains("Couldn't make the file"))
        }
    }

    @Test func anUnreadableSealReplyHasNoDetailOrSecondApproval() async throws {
        let dependencies = try Dependencies(F.record())
        dependencies.reply = .malformedReply
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            #expect(Array(host.labels.suffix(2)) == ["Couldn't make the file", "Done"])
            #expect(!host.labels.contains("Approve, then verify it’s you"))
            #expect(!page.isModalInPresentation)
        }
    }

    @Test func tryAgainReusesTheSignedBytesAndAssertsOnlyTheFileCredential() async throws {
        let dependencies = try Dependencies(F.record())
        let success = dependencies.reply
        dependencies.reply = .ambiguous
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            #expect(host.labels.contains("Couldn't make the file"))
            #expect(host.labels.contains("Try again"))
            #expect(!host.labels.contains("Approve, then verify it’s you"))
            dependencies.reply = success
            await (try #require(page.card.retry())).value
            #expect(dependencies.requests.count == 2)
            #expect(dependencies.requests.first == dependencies.requests.last)
            #expect(dependencies.signCalls == 1)
            #expect(dependencies.passkey.assertedIDs == [dependencies.passkey.id])
            #expect(host.labels.contains("Save the file"))
        }
    }

    @Test func aFileReceivedAfterTaskCancellationIsStillVerifiedAndOffered() async throws {
        let dependencies = try Dependencies(F.record())
        let gate = SecretTestGate()
        dependencies.sealing = gate
        let page = dependencies.page()
        try await withPage(page) { host in
            let operation = try #require(page.card.approve())
            await gate.waitUntilEntered()
            operation.cancel()
            await gate.release()
            await operation.value
            #expect(host.labels.contains("Save the file"))
            #expect(dependencies.passkey.assertedIDs.isEmpty)
        }
    }

    @Test func aFileThatDoesNotOpenWithThePasskeyIsNeverOfferedForSave() async throws {
        let dependencies = try Dependencies(F.record())
        dependencies.passkey.output = SymmetricKey(data: Data(repeating: 0xff, count: 32))
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            #expect(Array(host.labels.suffix(2)) == ["Couldn't make the file", "Done"])
            #expect(!host.labels.contains("Save the file"))
            #expect(dependencies.requests.count == 1)
            #expect(dependencies.verifiedCalls == 0)
        }
    }

    @Test func aDefiniteFirstAdmissionRefusalOffersApprovalButAPostClaimRefusalDoesNot() async throws {
        let dependencies = try Dependencies(F.record())
        let page = dependencies.page()
        dependencies.reply = .refused(.init(code: "approval_invalid"))
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            #expect(host.labels.contains("Couldn't make the file"))
            #expect(!host.labels.contains { $0.contains("approval_invalid") })
            #expect(host.labels.contains("Approve, then verify it’s you"))
            dependencies.reply = .refused(.init(code: "transport_invalid"))
            await (try #require(page.card.approve())).value
            #expect(Array(host.labels.suffix(2)) == ["Couldn't make the file", "Done"])
            #expect(!host.labels.contains { $0.contains("transport_invalid") })
            #expect(!host.labels.contains("Approve, then verify it’s you"))
            #expect(!host.labels.contains("Try again"))
        }
    }

    @Test func noPasskeyIsRequestedWithoutAnApprovalKeyAndFingerprint() async throws {
        let dependencies = try Dependencies(F.record())
        dependencies.preflightFails = true
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            #expect(dependencies.passkey.calls == 0)
            #expect(dependencies.signCalls == 0)
            #expect(host.labels.contains("Couldn't make the file"))
        }
    }

    @Test func anUnconfirmedDeclineStaysOpenAndCanBeTriedAgain() async throws {
        let dependencies = try Dependencies(F.record())
        dependencies.declineReply = .unconfirmed
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.decline())).value
            #expect(dependencies.closeCalls == 0)
            #expect(host.labels.contains("The request wasn't answered. Try again."))
            #expect(host.labels.contains("Decline"))
            dependencies.declineReply = .settled(.notFound)
            await (try #require(page.card.decline())).value
            #expect(dependencies.declines == 2)
            #expect(dependencies.closeCalls == 1)
        }
    }

    @Test func cancelledPasskeyReturnsToReadyButExpiredCardCannotApprove() async throws {
        let dependencies = try Dependencies(F.record())
        dependencies.passkey.cancelled = true
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            #expect(host.labels.contains("Approve, then verify it’s you"))
            #expect(host.labels.contains("Decline"))
            #expect(!host.labels.contains("No file was made, but your passkey may have been saved."))
            #expect(dependencies.declines == 0)
            #expect(dependencies.signCalls == 0)
        }
        let expiredPage = dependencies.page(now: Date(timeIntervalSince1970: Double(dependencies.statement.expiresAtMillis) / 1_000))
        try await withPage(expiredPage) { host in
            #expect(host.labels.contains("This request expired. Ask again on home-mac."))
            #expect(expiredPage.card.approve() == nil)
            #expect(dependencies.signCalls == 0)
        }
    }

    /// The vault checks the signed time against the computer's clock, and
    /// signing refuses a time outside the request's ten minutes. With this
    /// phone's clock ten minutes off, the card counts down and signs with the
    /// computer's time, so the passkey isn't made for an approval that fails.
    @Test(arguments: [600.0, -600.0])
    func aPhoneClockTenMinutesOffStillMakesTheFile(offBy seconds: Double) async throws {
        let dependencies = try Dependencies(F.record())
        let served = dependencies.statement.issuedAtMillis + 60_000
        let steady = ContinuousClock.now
        let client = ScriptedConsentClient()
        // Any card of the computer sets its clock.
        var other = ConsentFixture.record()
        other["servedAtMs"] = served
        await client.setList(ConsentFixture.list([other]))
        let phone = Date(timeIntervalSince1970: Double(served) / 1_000 + seconds)
        let store = ElicitationStore(clients: [client], now: { phone }, dispatchNow: { steady })
        await store.refresh()
        let page = dependencies.page(clock: { store.time(on: 0) })
        try await withPage(page) { host in
            #expect(host.labels.contains("Expires in 9 min"))
            await (try #require(page.card.approve())).value
            #expect(host.labels.contains("Save the file"))
        }
        let request = try #require(dependencies.requests.first)
        let envelope = try #require(JSONSerialization.jsonObject(with: request.envelope) as? [String: Any])
        #expect((envelope["issued_at_ms"] as? NSNumber)?.int64Value == 1_800_000_060_000)
    }

    /// What the passkey is asked with is made from the computer that the
    /// request names. A paired computer that somebody took over could name
    /// another one, and would get what opens that one's recovery file. So the
    /// passkey is asked only when the name is that of the computer whose
    /// connection brought the card.
    @Test(arguments: [0, 1])
    func aCardThatNamesAnotherComputerNeverReachesThePasskey(brings: Int) async throws {
        let statement = try F.statement()
        let ids = [statement.computer, SecretFakeVault.memberID]
        let clients = ids.enumerated().map { SecretFakeVault(computerID: "computer-\($0)", memberID: $1) }
        let now = Date(timeIntervalSince1970: Double(statement.issuedAtMillis) / 1_000 + 60)
        let store = ElicitationStore(clients: clients, now: { now })
        // A simulator makes no passkeys, so its list leaves such a card out.
        var record = try F.record()
        record.computer = brings
        #expect(store.canApproveRecoveryPasskey(record) == (brings == 0))
        #expect(store.canDeclineRecoveryPasskey(record))
        guard brings == 1 else { return }

        let passkey = try FakePasskey()
        let own = store.recoveryPasskeyFlow(for: record)
        let flow = RecoveryPasskeyPhoneFlow(passkey: passkey, prepare: own.prepare, sign: own.sign, seal: own.seal, decline: own.decline)
        let time = statement.issuedAtMillis + 60_000
        let attempt = try #require(RecoveryPasskeyPhoneAttempts().begin(statement, record: record, now: time))
        let outcome = await flow.run(attempt, anchor: UIWindow(), now: { time }, canContinue: { true }, progress: { _ in })
        guard case .cannotMakeFile = outcome else {
            Issue.record("Expected no file, got \(outcome)")
            return
        }
        #expect(passkey.calls == 0)
    }

    /// Cancelling the second Face ID prompt leaves the passkey the first one
    /// made, so the card says so above Approve, which would make another.
    @Test func aCancelledApprovalAfterThePasskeySaysAPasskeyMayRemain() async throws {
        let dependencies = try Dependencies(F.record())
        dependencies.approvalRefused = true
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            #expect(dependencies.signCalls == 1)
            #expect(dependencies.sealCalls == 0)
            let labels = host.labels
            let warning = try #require(labels.firstIndex(of: "No file was made, but your passkey may have been saved."))
            let approve = try #require(labels.firstIndex(of: "Approve, then verify it’s you"))
            #expect(warning < approve)
        }
    }

    @Test func refusalShowsTheSentenceWithoutItsCode() async throws {
        let dependencies = try Dependencies(F.record())
        dependencies.reply = try .init(body: F.body("seal.secret_home_elsewhere"), statement: dependencies.statement,
                                       credentialID: F.vector("credential_id"))
        let page = dependencies.page()
        try await withPage(page) { host in
            await (try #require(page.card.approve())).value
            let labels = host.labels
            #expect(labels.contains("Couldn't make the file"))
            #expect(!labels.contains("Details"))
            #expect(!labels.contains { $0.contains("secret_home_elsewhere") })
            #expect(labels.contains("Approve, then verify it’s you"))
        }
    }

    @Test func exportCopyHasAVaultShapedNameAndIsDeleted() throws {
        let dependencies = try Dependencies(F.record())
        guard case .file(let exported) = dependencies.reply else { Issue.record("Expected the fixture file"); return }
        let root = FileManager.default.temporaryDirectory
        let temp = try RecoveryPasskeyExportPicker.TempFile(exported, root: root)
        #expect(temp.url.deletingLastPathComponent().standardizedFileURL.path == temp.directory.standardizedFileURL.path)
        #expect(temp.url.lastPathComponent == exported.name)
        #expect(try Data(contentsOf: temp.url) == exported.bytes)
        temp.remove()
        #expect(!FileManager.default.fileExists(atPath: temp.directory.path))
    }

    private func withPage(_ page: UIViewController, style: UIUserInterfaceStyle = .light, text: UIContentSizeCategory = .large,
                          body: @MainActor (RecoveryPhoneTestSheet) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: text.isAccessibilityCategory ? 2_060 : 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = text
        let host = RecoveryPhoneTestSheet(page, window: window)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.layoutIfNeeded()
        try await body(host)
    }

    private final class FakePasskey: RecoveryPasskeyPhoneAuthorizing {
        let id: Data
        var output: SymmetricKey?
        var cancelled = false
        var calls = 0
        var assertedIDs: [Data] = []

        init() throws {
            id = try F.vector("credential_id")
            output = try SymmetricKey(data: F.vector("prf_output"))
        }

        func authorize(_ statement: RecoveryPasskeyPhoneStatement, anchor: UIWindow,
                       beforeRegistration: () throws -> Void) async throws -> RecoveryPasskeyPhoneCredential {
            calls += 1
            if cancelled { throw CancellationError() }
            return .init(id: id, output: output)
        }

        func assert(_ statement: RecoveryPasskeyPhoneStatement, credentialID: Data,
                    anchor: UIWindow) async throws -> RecoveryPasskeyPhoneCredential {
            assertedIDs.append(credentialID)
            return .init(id: id, output: output)
        }
    }

    @MainActor private final class Dependencies {
        let record: ElicitationRecord
        let statement: RecoveryPasskeyPhoneStatement
        let passkey: FakePasskey
        let signer: SecretSoftwareSigner
        let attempts = RecoveryPasskeyPhoneAttempts()
        var reply: RecoveryPasskeySealReply
        var sealing: SecretTestGate?
        var declines = 0
        var closeCalls = 0
        var signCalls = 0
        var sealCalls = 0
        var verifiedCalls = 0
        var preflightFails = false
        var approvalRefused = false
        var requests: [RecoveryPasskeyPhoneSeal.Request] = []
        var declineReply: RecoveryPasskeyPhoneCard.Answer = .settled(.notFound)
        var finishExport: ((Bool) -> Void)?
        var exported: [RecoveryPasskeyExport] = []

        init(_ record: ElicitationRecord) throws {
            self.record = record
            statement = try #require(record.recoveryPasskeyPhone)
            passkey = try FakePasskey()
            signer = try SecretSoftwareSigner(seed: Data(repeating: 7, count: 32))
            reply = try .init(body: F.body("seal.success"), statement: statement, credentialID: F.vector("credential_id"))
        }

        func page(now: Date? = nil, clock: (() -> Date)? = nil) -> RecoveryPhoneTestPage {
            let fixed = now ?? Date(timeIntervalSince1970: Double(statement.issuedAtMillis) / 1_000 + 60)
            let clock = clock ?? { fixed }
            return RecoveryPhoneTestPage { [weak self] page in
                guard let self else { preconditionFailure("Keep the test dependencies alive until the page closes") }
                return RecoveryPasskeyPhoneCardView(record: record, computerName: { _ in RecoveryPasskeyPhoneCardTests.computer }, ownerCheck: .faceID,
                    attempts: attempts, clock: clock, authorize: { _ in true }, canDecline: { _ in true }, flow: { [self] _ in
                        RecoveryPasskeyPhoneFlow(passkey: passkey, prepare: { [self] in
                            if preflightFails { throw SecretFault.signingKeyUnavailable(.notCreatedYet) }
                        }, sign: { [self] statement, payload, time in
                            signCalls += 1
                            if approvalRefused { throw SecretFault.signingKeyUnavailable(.authenticationRefused) }
                            return try await RecoveryPasskeyPhoneSeal.sign(statement: statement, payload: payload,
                                fingerprint: F.fingerprint, issuedAtMillis: time, signer: signer, reason: "Test recovery approval")
                        }, seal: { [self] request, _, _ in
                            sealCalls += 1
                            requests.append(request)
                            if let sealing { await sealing.wait() }
                            return reply
                        }, verified: { [self] in verifiedCalls += 1 }, decline: { [self] in declines += 1; return declineReply })
                    }, presenter: { [weak page] in page }, close: { [self] in closeCalls += 1 }, exporter: { [self] file, _, finish in
                        exported.append(file)
                        finishExport = finish
                        return nil
                    })
            }
        }
    }
}

@MainActor private final class RecoveryPhoneTestPage: UIViewController {
    private let makeCard: (RecoveryPhoneTestPage) -> RecoveryPasskeyPhoneCardView
    private let paper = AskPagePaper()
    private lazy var header = AskPageHeader(underSheetHandle: true) { [weak self] in self?.card.requestClose() }
    private(set) lazy var card = makeCard(self)
    var closeButton: AskPageButton { header.closeButton }

    init(_ makeCard: @escaping (RecoveryPhoneTestPage) -> RecoveryPasskeyPhoneCardView) {
        self.makeCard = makeCard
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(paper)
        view.addSubview(card)
        view.addSubview(header)
        header.show(.init(title: "Approval needed", creature: nil, tint: .neutral))
        view.accessibilityElements = [header, card]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safeTop = view.safeAreaInsets.top
        let top = safeTop + header.contentHeight
        paper.frame = view.bounds
        header.safeTop = safeTop
        header.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: top)
        card.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: view.bounds.height - top)
        card.contentInset.bottom = view.safeAreaInsets.bottom
    }
}

@MainActor private final class RecoveryPhoneTestSheet: UIViewController {
    private let page: UIViewController
    private weak var window: UIWindow?
    private let handle = UIView()

    init(_ page: UIViewController, window: UIWindow) {
        self.page = page
        self.window = window
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor { traits in
            UIColor(white: traits.userInterfaceStyle == .dark ? 0.06 : 0.76, alpha: 1)
        }
        addChild(page)
        view.addSubview(page.view)
        page.view.clipsToBounds = true
        page.view.layer.cornerRadius = 42
        page.view.layer.cornerCurve = .continuous
        handle.layer.cornerRadius = 2.5
        handle.backgroundColor = .tertiaryLabel
        handle.isUserInteractionEnabled = false
        view.addSubview(handle)
        page.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        page.view.frame = CGRect(x: 0, y: 62, width: view.bounds.width, height: view.bounds.height - 62)
        handle.frame = CGRect(x: (view.bounds.width - 36) / 2, y: 67, width: 36, height: 5)
        page.view.layoutIfNeeded()
    }

    var labels: [String] {
        window?.layoutIfNeeded()
        return window.map { WindowAccessibilityTree.elements(in: $0).compactMap(\.accessibilityLabel) } ?? []
    }

    func render(_ name: String) throws {
        guard let directory = try TestRenders.folder("built-card") else { return }
        let window = try #require(window)
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(png.count > 10_000)
        try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }
}
