import Observation
import UIKit

/// Sign-in and Diagnostics share one renderer and one set of LoginModel actions.
@MainActor
@Observable
final class PairingLoginSection {
    struct State: Equatable {
        let step: LoginModel.Step
        let isBusy: Bool
        let canChooseMethod: Bool
        let sentence: String?
        let failure: EnrollmentFailureNotice?
        let warning: EnrollmentFailureNotice?
        let codeFieldVersion: Int?
    }

    let login: LoginModel
    let recovery: EnrollmentFailureNotice.AccountRecovery
    private let deviceName: () -> String
    private let showWait: () -> Void
    /// The last press and the attempt that was there before it.
    @ObservationIgnored private var started: (task: Task<Void, Never>, before: Int)?
    /// A press hasn't reached the model yet, so another one in the same moment doesn't count. From then on the model decides, also while
    /// the task of an attempt that has ended still winds down.
    private var isStarting: Bool { started?.before == login.signInGeneration }

    init(login: LoginModel, recovery: EnrollmentFailureNotice.AccountRecovery, deviceName: @escaping () -> String,
         showWait: @escaping () -> Void = {}) {
        self.login = login
        self.recovery = recovery
        self.deviceName = deviceName
        self.showWait = showWait
    }

    static func firstUse(login: LoginModel?, deviceName: @escaping () -> String) -> PairingLoginSection? {
        login.map { PairingLoginSection(login: $0, recovery: .gear, deviceName: deviceName) }
    }

    var state: State {
        let status: String?
        let failure: EnrollmentFailureNotice?
        switch login.message {
        case let .status(text): (status, failure) = (text, nil)
        case let .failure(notice): (status, failure) = (nil, notice)
        case nil: (status, failure) = (nil, nil)
        }
        let codeFieldVersion: Int? = if case .code = login.step { login.codeFieldVersion } else { nil }
        return State(step: login.step, isBusy: login.isBusy, canChooseMethod: login.canChooseMethod,
                     sentence: status, failure: failure,
                     warning: login.pushRouteWarning, codeFieldVersion: codeFieldVersion)
    }

    func cancelSignIn() {
        guard login.cancelSignIn() else { return }
        cancelTask()
    }

    func closeReturningSignIn(presentation: UUID) {
        if login.closeReturningSignIn(presentation: presentation) { cancelTask() }
    }

    func handleNavigation(_ event: LoginModel.NavigationEvent) {
        if login.handleNavigation(event) { cancelTask() }
    }

    private func cancelTask() {
        started?.task.cancel()
        started = nil
    }

    /// The button supplies its presenter, not a window found in another scene.
    /// The presenter may lie below another sign-in page, whose removal begins
    /// with the attempt. Its own view has no window then, but its stack has.
    func startProvider(_ method: LoginMethod, from presenter: UIViewController, secondAccount: Bool = false,
                       makePrompt: ((LoginMethod) -> LoginProviderPrompt)? = nil,
                       isOwner: @escaping @MainActor () -> Bool) {
        guard !isStarting, login.canChooseMethod, login.availability.methods.contains(method), isOwner(),
              let window = presenter.viewIfLoaded?.window ?? presenter.navigationController?.viewIfLoaded?.window,
              let scene = window.windowScene,
              scene.activationState == .foregroundActive else { return }
        let prompt: LoginProviderPrompt
        if let makePrompt {
            prompt = makePrompt(method)
            guard prompt.method == method else { return }
        } else {
            guard let live = LoginProviderPrompt.live(method, from: presenter, in: window) else { return }
            prompt = live
        }
        login.deviceName = deviceName()
        startSignIn { login in
            await login.signIn(with: prompt, secondAccount: secondAccount) { [weak window, weak scene] in
                guard let window, let scene else { return false }
                return window.windowScene === scene && isOwner()
            }
        }
    }

    func sendCode(secondAccount: Bool = false) {
        startSignIn { await $0.sendCode(secondAccount: secondAccount) }
    }

    func verifyCode(deviceName: String) {
        guard !isStarting else { return }
        login.deviceName = deviceName
        startSignIn { await $0.verifyCode() }
    }

    func phoneNoticeRows(_ menu: PairingPaperMenu) -> [MenuBox] {
        var rows: [MenuBox] = []
        if let sentence = state.sentence {
            rows.append(menu.row(menu.meta(sentence.replacingOccurrences(of: "'", with: "’"))))
        }
        if let failure = state.failure {
            rows += noticeRows(failure, menu: menu, warning: false, sentence: failure.firstUseSentence)
        }
        return rows
    }

    func notificationWarningRows(_ menu: PairingPaperMenu) -> [MenuBox] {
        guard let warning = state.warning else { return [] }
        return noticeRows(warning, menu: menu, warning: true, sentence: warning.firstUseSentence) + [
            menu.row(menu.button(String(localized: .Pairing.retryNotifications), .quiet, width: menu.inner, enabled: !state.isBusy) { [weak login] in
                Task { await login?.retryPushRoute() }
            }),
        ]
    }

    private func startSignIn(_ action: @escaping (LoginModel) async -> Void) {
        guard !isStarting else { return }
        let before = login.signInGeneration
        started = (Task { [weak self, login] in
            guard !Task.isCancelled else { return }
            await action(login)
            if !Task.isCancelled, self?.started?.before == before { self?.started = nil }
        }, before)
    }

    func rows(_ menu: PairingPaperMenu) -> [MenuBox] {
        let state = state
        var rows: [MenuBox]
        switch state.step {
        case .methods, .addressHasAccount:
            rows = [menu.row(menu.button(String(localized: .Pairing.signInWithEmail), .quiet, width: menu.inner,
                                         enabled: state.canChooseMethod) { [weak login] in login?.chooseEmail() })]
        case .email:
            rows = [field(.email, in: menu, enabled: !state.isBusy) { [weak login] in login?.editEmail($0) },
                    menu.row(menu.button(String(localized: .Pairing.emailCode), .quiet, width: menu.inner, enabled: !state.isBusy) { [weak self] in
                        self?.startSignIn { await $0.sendCode() }
                    })]
        case let .code(email):
            rows = [menu.row(menu.meta(email)),
                    field(.code, in: menu, version: state.codeFieldVersion ?? 0) { [weak login] in login?.code = $0 },
                    menu.row(menu.button(String(localized: .Pairing.verifyAndEnroll), .quiet, width: menu.inner, enabled: !state.isBusy) { [weak self] in
                        guard let self else { return }
                        login.deviceName = deviceName()
                        startSignIn { await $0.verifyCode() }
                     })]
        case let .provider(method):
            rows = [menu.row(menu.working(method.signingIn))]
        case .enrolling:
            rows = [menu.row(menu.working(String(localized: .Pairing.enrollingDevice)))]
        case .accountPreparing, .waitingForApproval:
            rows = [menu.row(menu.button(String(localized: .Pairing.showRequest), .quiet,
                                         width: menu.inner, action: showWait))]
        case .done:
            rows = [menu.status(String(localized: .Pairing.signedIn), symbol: "checkmark.circle.fill", color: PaperPalette.moss,
                                textColor: PaperPalette.ink)]
            if let warning = state.warning {
                rows += noticeRows(warning, menu: menu, warning: true)
                rows.append(menu.row(menu.button(String(localized: .Pairing.retryNotifications), .quiet, width: menu.inner, enabled: !state.isBusy) { [weak login] in
                    Task { await login?.retryPushRoute() }
                }))
            }
        }
        if let sentence = state.sentence { rows.append(menu.row(menu.meta(sentence))) }
        if let failure = state.failure { rows += noticeRows(failure, menu: menu, warning: false) }
        return rows
    }

    private func field(_ kind: PairingTextEntry.Kind, in menu: PairingPaperMenu, enabled: Bool = true,
                       version: Int = 0, changed: @escaping (String) -> Void) -> MenuBox {
        PairingTextEntry.box(kind, menu: menu, enabled: enabled, version: version, value: { [weak login] in
            (kind == .email ? login?.email : login?.code) ?? ""
        }, changed: changed)
    }

    private func noticeRows(_ notice: EnrollmentFailureNotice, menu: PairingPaperMenu, warning: Bool,
                            sentence: String? = nil) -> [MenuBox] {
        [menu.status(sentence ?? notice.sentence(accountRecovery: recovery), symbol: "exclamationmark.triangle",
                     color: warning ? PaperPalette.warning : PaperPalette.brick)]
    }
}

@MainActor
final class PairingTextEntry: UIView {
    private struct Identity: Hashable {
        let kind: Kind
        let enabled: Bool
        let version: Int
    }

    enum Kind: Hashable {
        case deviceName, email, code
        var placeholder: String {
            switch self {
            case .deviceName: String(localized: .Pairing.nameExample)
            case .email: "you@example.com"
            case .code: String(localized: .Pairing.codePlaceholder)
            }
        }
        var keyboard: UIKeyboardType {
            switch self {
            case .deviceName: .default
            case .email: .emailAddress
            case .code: .numberPad
            }
        }
    }

    let input: PaperSecretField
    let kind: Kind

    init(_ kind: Kind, value: String, changed: @escaping (String) -> Void) {
        self.kind = kind
        input = PaperSecretField(placeholder: kind.placeholder, secure: false)
        super.init(frame: .zero)
        input.field.text = value
        input.field.keyboardType = kind.keyboard
        if kind == .email {
            input.field.autocapitalizationType = .none
            input.field.autocorrectionType = .no
        } else if kind == .deviceName {
            input.field.autocapitalizationType = .words
        }
        input.field.addAction(UIAction { [weak input] _ in changed(input?.field.text ?? "") }, for: .editingChanged)
        addSubview(input)
    }

    required init?(coder: NSCoder) { nil }

    static func box(_ kind: Kind, menu: PairingPaperMenu, enabled: Bool = true, version: Int = 0,
                    value: @escaping () -> String,
                    changed: @escaping (String) -> Void) -> MenuBox {
        let inset = PaperSecretField.insets
        let height = kind == .code ? PaperText.lineHeight(codeFont(menu.category)) + inset.top + inset.bottom
                                   : PaperSecretField.height(category: menu.category)
        return MenuBox(size: CGSize(width: menu.width, height: height)) {
            let entry = PairingTextEntry(kind, value: value(), changed: changed)
            entry.input.field.isEnabled = enabled
            return entry
        }.retainingView(for: Identity(kind: kind, enabled: enabled, version: version))
    }

    private static func codeFont(_ category: UIContentSizeCategory) -> UIFont {
        UIFontMetrics(forTextStyle: .title3).scaledFont(for: .monospacedSystemFont(ofSize: 20, weight: .regular),
                                                       compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        input.frame = bounds
        input.layoutIfNeeded()
        if kind == .code { input.field.font = Self.codeFont(traitCollection.preferredContentSizeCategory) }
        input.field.attributedPlaceholder = NSAttributedString(string: kind.placeholder, attributes: [
            .font: input.field.font ?? UIFont.preferredFont(forTextStyle: .body), .foregroundColor: PaperPalette.inkFaint,
        ])
    }
}

extension LoginMethod {
    /// Said while the sign-in runs. “Passkey” and “Email” are words of ours and not
    /// names, so each has a sentence of its own.
    var signingIn: String {
        switch self {
        case .apple, .google, .github: String(localized: .Pairing.signingInWith(company: name))
        case .passkey: String(localized: .Pairing.signingInWithPasskey)
        case .email: String(localized: .Pairing.signingInWithEmail)
        }
    }
}
