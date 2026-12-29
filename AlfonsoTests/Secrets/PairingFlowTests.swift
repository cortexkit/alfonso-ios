import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

// State-machine coverage of the first-run flow: enroll, then pair a first
// computer. QRPairingTests and RemotePairingTests cover pairing itself; this
// flow only moves on once a computer is saved.

@Suite @MainActor struct PairingFlowTests {

    /// Wires a model to fresh fixtures and returns the seams the assertions
    /// inspect alongside it.
    private func makeModel(
        enrollment: FixtureEnrollmentService = FixtureEnrollmentService(scenario: .enrolled),
        warmer: FixtureLocalNetworkPermissionWarmer = FixtureLocalNetworkPermissionWarmer(),
        store: InMemoryPairingStateStore = InMemoryPairingStateStore()
    ) -> (model: PairingFlowModel, warmer: FixtureLocalNetworkPermissionWarmer, store: InMemoryPairingStateStore) {
        let model = PairingFlowModel(
            enrollmentService: enrollment,
            localNetworkWarmer: warmer,
            stateStore: store,
            deviceName: "Test iPhone")
        return (model, warmer, store)
    }

    @Test func enrollingThenSavingAComputerReachesPaired() async throws {
        let (model, _, store) = makeModel()
        #expect(model.state == .welcome)

        model.continueFromWelcome()
        #expect(model.state == .signIn)
        await model.signInContinue()
        #expect(model.state == .pairComputer)
        #expect(await store.isPaired() == false, "the phone counted as paired before a computer was saved")

        await model.computerPaired(name: "home-server")
        #expect(model.state == .paired)
        #expect(model.pairedComputerName == "home-server")
        // The model also tells the pairing state store, which `RootView`
        // reads at launch to choose between this flow and the home screen.
        #expect(await store.isPaired())
    }

    /// Only the pairing step can finish the flow: a report from anywhere else
    /// is ignored, so nothing skips enrollment.
    @Test func aComputerReportedOutsideThePairingStepChangesNothing() async throws {
        let (model, _, store) = makeModel()
        await model.computerPaired()
        #expect(model.state == .welcome)
        model.continueFromWelcome()
        await model.computerPaired()
        #expect(model.state == .signIn)
        #expect(await store.isPaired() == false)
    }

    @Test func localNetworkPermissionIsWarmedBeforeThePairingStep() async throws {
        let warmer = FixtureLocalNetworkPermissionWarmer()
        let (model, _, _) = makeModel(warmer: warmer)

        model.continueFromWelcome()
        #expect(await warmer.warmCallCount == 0)

        // A successful enrollment enters the pairing step, which must warm
        // the Local Network prompt before any dial.
        await model.signInContinue()
        #expect(model.state == .pairComputer)
        #expect(await warmer.warmCallCount == 1)
    }

    @Test func repeatedSignInContinuesOnlyOneEnrollment() async throws {
        let (model, warmer, _) = makeModel()
        model.continueFromWelcome()
        let first = Task { await model.signInContinue() }
        while !model.isEnrolling && model.state == .signIn { await Task.yield() }
        try #require(model.isEnrolling)
        await model.signInContinue()
        await first.value
        #expect(await warmer.warmCallCount == 1)
        #expect(model.state == .pairComputer)
    }

    @Test func enrollmentClassRefusalShowsHumanMessageNotCode() async throws {
        let (model, _, _) = makeModel(enrollment: FixtureEnrollmentService(scenario: .notPersonalAccount))

        model.continueFromWelcome()
        await model.signInContinue()

        // Still on sign-in, with a human-readable refusal…
        #expect(model.state == .signIn)
        let message = try #require(model.enrollmentMessage)
        #expect(message.contains("isn't a personal account"))

        // …and never the raw wire code the fixture returned.
        #expect(!message.contains("ENROLL_CLASS_NOT_HUMAN"))
    }

    @Test func aNamelessPhoneIsNotEnrolled() async throws {
        let (model, _, _) = makeModel()
        model.deviceName = "   "
        model.continueFromWelcome()
        await model.signInContinue()
        #expect(model.state == .signIn)
        #expect(model.enrollmentMessage == PairingFlowModel.deviceNameRequiredMessage)
    }

    @Test func aRevokedPhoneStartsOverAtWelcome() async throws {
        let (model, _, _) = makeModel()
        model.continueFromWelcome()
        await model.signInContinue()
        model.markRevoked()
        #expect(model.state == .revoked)
        model.restartFromRevoked()
        #expect(model.state == .welcome)
    }

    @Test(.serialized, arguments: [false, true])
    func anAlreadyPairedPhoneOpensHomeWithoutChangingItsSavedTrust(_ hasTestProviders: Bool) async throws {
        let suite = "upgraded-pairing-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = SharedPreferences(shared: nil, legacy: defaults)
        let computers = [PairedComputer(peerPublicKeyHex: String(repeating: "ab", count: 32), name: "Studio")]
        defaults.set(try JSONEncoder().encode(computers), forKey: PairedComputerList.defaultsKey)
        var settings = FedSettings()
        settings.accountULID = "01K00000000000000000000E04"
        settings.accountKeyId = "recorded-key"
        settings.accountSigningPubkeyHex = String(repeating: "cd", count: 32)
        settings.stateStoreNamespace = "recorded-namespace"
        settings.save(preferences: preferences)
        let store = EnrollmentHandoverStore()
        let gate = AccountDeletionGate(defaults: defaults)
        var client = AccountClient(preferences: preferences)
        client.deletionGate = gate
        client.session = EnrollFlowStub.session()
        client.accountBaseURL = URL(string: "https://\(EnrollFlowStub.newHost())")!
        let availability = hasTestProviders ? .all : AppEnvironment.makeLiveSignIn().0.availability
        let login = LoginModel(client: client, pendingStorage: store.storage, pushSealingKey: store.keys,
                               availability: availability)
        let consent = ProviderConsent(settings: defaults)
        let warmer = FixtureLocalNetworkPermissionWarmer()
        let environment = AppEnvironment(managementClient: ProjectsFixtureClient(), transportDescription: "Fixture",
            enrollmentService: LiveEnrollmentService { login.step == .done }, localNetworkWarmer: warmer,
            pairingStateStore: DevProvisionedPairingStateStore(), loginModel: login, deletionGate: gate)
        let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundInactive,
                                      pushReport: PushRegistrationReport(), consent: consent)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil })
        try await SharedPreferences.$injected.withValue(preferences) {
            try await AppearanceProbe.withWindow(in: scene, make: { root }) { _, _ in
                // A phone that was paired before the app asked where the words go sees that page first, and home whatever the answer is.
                try await readTestProgress("the page about the words did not appear") { root.children.contains { $0 is WhereWordsGoPage } }
                #expect(root.router.home == nil)
                let page = try #require(root.children.compactMap { $0 as? WhereWordsGoPage }.first)
                page.view.layoutIfNeeded()
                try #require(control(hasTestProviders ? "Agree and continue" : "Not now", in: page.view)).sendActions(for: .touchUpInside)
                #expect(consent.isGiven(.words) == hasTestProviders)
                try await readTestProgress { root.router.home != nil }
                #expect(root.pairingModel == nil)
                #expect(login.step == .methods, "A paired launch must leave sign-in untouched")
                #expect(PairedComputerList.load(preferences: preferences) == computers)
                #expect(FedSettings.load(preferences: preferences) == settings)
                #expect(store.snapshot.events.isEmpty)
            }
        }
    }

    private func control(_ label: String, in view: UIView) -> UIControl? {
        if let control = view as? UIControl, control.accessibilityLabel == label { return control }
        return view.subviews.lazy.compactMap { self.control(label, in: $0) }.first
    }

    /// The pairing step saves a computer through the environment, which
    /// stores it and reconnects, before it finishes the flow. No test here
    /// can drive the SwiftUI view, so this reads the view's source. The
    /// matcher is tried first on two samples: one in the right order, which
    /// must pass, and one in the wrong order, which must fail.
    @Test func thePairingStepSavesTheComputerBeforeFinishing() throws {
        func flat(_ source: String) -> String {
            source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        func savesThenFinishes(_ source: String) -> Bool {
            let text = flat(source)
            guard let save = text.range(of: "await environment.addPairedComputer(computer)"),
                  let finish = text.range(of: "await flow.computerPaired(name: computer.name)")
            else { return false }
            return save.upperBound <= finish.lowerBound
        }
        let sample = """
            await environment.addPairedComputer(computer)
            await flow.computerPaired(name: computer.name)
            """
        #expect(savesThenFinishes(sample))
        #expect(!savesThenFinishes("""
            await flow.computerPaired(name: computer.name)
            await environment.addPairedComputer(computer)
            """), "the check passes a flow that finishes before the computer is saved")

        let source = try String(
            contentsOf: TestFolders.repository
                .appendingPathComponent("Alfonso/Pairing/PairComputerView.swift"),
            encoding: .utf8)
        #expect(source.contains("final class PairComputerController"), "the scan didn't reach the pairing step")
        #expect(savesThenFinishes(source), "the pairing step finishes without saving the computer first")
        #expect(source.contains("FedManagementClient.accountDevices(account: FedSettings.load(), link: link)"),
                "the pairing step doesn't check codes against the account's computers")
    }
}
