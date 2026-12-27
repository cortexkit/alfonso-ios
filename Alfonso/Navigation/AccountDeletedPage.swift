import UIKit

/// Where the app stands after its account was deleted, and where a phone that
/// was removed from its account stays only if it couldn't leave it.
@MainActor
final class AccountDeletedPage: SettingsMenuSurfacePage {
    struct Words {
        let title: String
        var detail: String?
        let button: String

        static let deleted = Words(title: String(localized: .Navigation.refusalDeleted),
                                   detail: String(localized: .Navigation.accountDeletedNext),
                                   button: String(localized: .Navigation.accountDeletedSignIn))
        static let removed = Words(title: RemovedPhonePresentation.failureTitle, button: RemovedPhonePresentation.failureButton)
        static let newPhone = Words(title: String(localized: .Navigation.phoneIsNew), button: RemovedPhonePresentation.failureButton)
    }

    private let words: Words
    private let signIn: () async throws -> Void
    private var isSigningIn = false

    init(words: Words = .deleted, signIn: @escaping () async throws -> Void) {
        self.words = words
        self.signIn = signIn
        super.init(title: "")
        navigationItem.title = nil
    }

    required init?(coder: NSCoder) { nil }

    override var topPadding: CGFloat { 44 }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(isSigningIn) }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let heading = PaperText.font(.largeTitle, category: category, weight: .semibold, design: .rounded)
        let body = PaperText.font(.body, category: category)
        let title = MenuBox.text(words.title, heading, PaperPalette.ink, width: width, header: true)
        let detail = words.detail.map { MenuBox.text($0, body, PaperPalette.inkSoft, width: width).inset(top: 14) }
        let style = PaperButton.Style(kind: .primary)
        let label = words.button
        let height = max(44, PaperButton.size(for: label, width: width, category: category, style: style).height)
        let button = MenuBox(size: .init(width: width, height: height)) { [weak self] in
            let button = PaperButton(label, style: style) { [weak self] in self?.beginSignIn() }
            button.isEnabled = self?.isSigningIn == false
            return button
        }
        return [title] + (detail.map { [$0] } ?? []) + [button.inset(top: 24)]
    }

    private func beginSignIn() {
        guard !isSigningIn else { return }
        isSigningIn = true
        refresh()
        Task {
            do { try await signIn() }
            catch {
                isSigningIn = false
                refresh()
            }
        }
    }
}
