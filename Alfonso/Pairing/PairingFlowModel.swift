import Foundation
import Observation
import UIKit

/// Drives the first-run flow (the screens described in the Pairing section
/// of `docs/push-and-enrollment.md`): enroll this phone on the account, then
/// pair its first computer.
///
/// `PairComputerController` offers Scan or Paste and confirmation on another
/// computer. Either flow saves the computer, then calls `computerPaired()`.
@MainActor
@Observable
final class PairingFlowModel {
    /// The screens of the first-run flow. The container view switches on this.
    enum State: Equatable {
        /// Explains what the flow does before anything happens: enroll this
        /// phone on the account, then pair its first computer.
        case welcome
        /// Collects the device name and enrolls it, surfacing any refusal as
        /// user-facing copy. Signing in to an existing account is not offered
        /// here yet, so this step assumes the account already exists.
        case signIn
        /// Says where the person's words go, and asks for their yes.
        case whereWordsGo
        /// Pairs the first computer.
        case pairComputer
        /// A computer is saved; the app moves on to the home screen.
        case paired
        /// This device was removed elsewhere (the 4001 state); re-add to continue.
        case revoked
    }

    private(set) var state: State = .welcome
    private(set) var pairedComputerName: String?

    /// The friendly device name, pre-filled from the device. Editable before
    /// enrolling; it shows in the "device joined" notice other devices receive.
    var deviceName: String
    /// Human-readable enrollment failure copy. Never a raw wire code.
    private(set) var enrollmentMessage: String?
    private(set) var isEnrolling = false

    private let enrollmentService: any EnrollmentService
    private let localNetworkWarmer: any LocalNetworkPermissionWarmer
    private let stateStore: any PairingStateStore
    /// Nil where nothing the person writes leaves the phone.
    private let consent: ProviderConsent?

    init(
        enrollmentService: any EnrollmentService,
        localNetworkWarmer: any LocalNetworkPermissionWarmer,
        stateStore: any PairingStateStore,
        consent: ProviderConsent? = nil,
        deviceName: String = UIDevice.current.name
    ) {
        self.enrollmentService = enrollmentService
        self.localNetworkWarmer = localNetworkWarmer
        self.stateStore = stateStore
        self.consent = consent
        self.deviceName = deviceName
    }

    // MARK: welcome → signIn

    func continueFromWelcome() {
        enrollmentMessage = nil
        state = .signIn
    }

    // MARK: signIn (enrollment)

    /// Attempts enrollment with the current device name. On success the Local
    /// Network prompt is warmed and the pairing step shows; on refusal the
    /// screen stays put with human-readable copy (never a raw code).
    func signInContinue() async {
        guard state == .signIn, !isEnrolling else { return }
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            enrollmentMessage = Self.deviceNameRequiredMessage
            return
        }
        isEnrolling = true
        enrollmentMessage = nil
        defer { isEnrolling = false }

        let result = (try? await enrollmentService.enroll(deviceName: name))
            ?? .failed(rawCode: "ENROLL_UNKNOWN")
        switch result {
        case .enrolled:
            // iOS asks for Local Network permission the first time the app
            // looks on the local network. Asking now, before the pairing
            // step, keeps that prompt from holding up the first dial to the
            // computer.
            await localNetworkWarmer.warm()
            state = consent?.isGiven(.words) == false ? .whereWordsGo : .pairComputer
        case .notPersonalAccount:
            // The account service refuses to enroll a phone against anything
            // other than a personal account. Say what that means for the person
            // holding it, rather than passing the service's code through.
            enrollmentMessage = Self.notPersonalAccountMessage
        case .failed:
            enrollmentMessage = Self.genericEnrollmentFailureMessage
        }
    }

    // MARK: whereWordsGo → pairComputer

    func agreeWhereWordsGo() {
        guard state == .whereWordsGo else { return }
        consent?.give(.words)
        state = .pairComputer
    }

    /// Back to the page before. The phone stays on the account and connects to
    /// no computer; going on from there asks again.
    func declineWhereWordsGo() {
        guard state == .whereWordsGo else { return }
        state = .signIn
    }

    // MARK: pairComputer → paired

    /// A first computer was saved to the paired list.
    func computerPaired(name: String? = nil) async {
        guard state == .pairComputer else { return }
        pairedComputerName = name
        state = .paired
        await stateStore.setPaired(true)
    }

    // MARK: Revocation

    /// The 4001 state: this device was removed elsewhere. Reachable from anywhere
    /// once transport exists; the only way forward is to re-add (re-enroll).
    func markRevoked() {
        state = .revoked
    }

    /// From the revoked screen, re-add starts the whole flow over at welcome.
    func restartFromRevoked() {
        enrollmentMessage = nil
        state = .welcome
    }

    // MARK: Copy

    #if DEBUG
    func setFixtureState(_ state: State, name: String? = nil) {
        self.state = state
        pairedComputerName = name
    }
    #endif


    /// The welcome screen's one-line statement of the in-person-once design.
    static let welcomeTagline = String(localized: .Pairing.welcomeTagline)
    /// The two steps, as the person will meet them.
    static let deviceNameRequiredMessage = String(localized: .Pairing.nameRequired)
    /// Shown when the account service refuses enrollment because the account is
    /// not a personal one. It is the only refusal a healthy account can hit, so
    /// it earns wording of its own rather than the generic failure message.
    static let notPersonalAccountMessage =
        String(localized: .Pairing.notPersonal)
    static let genericEnrollmentFailureMessage = String(localized: .Pairing.enrollFailed)
    static let revokedMessage = String(localized: .Pairing.phoneRemovedReadd)
}
