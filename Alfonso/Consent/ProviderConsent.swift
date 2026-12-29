import Foundation

/// What the person has agreed to about an AI provider getting their words or
/// their voice.
///
/// Each answer is kept with the number of the text that was shown. When a text
/// promises something else than before (another kind of data, or somebody new
/// who gets it), its number goes up, and the person is asked again. The answers
/// go with the account, like the app's other settings.
@MainActor
struct ProviderConsent {
    enum Question: String, CaseIterable {
        /// Before the phone connects to its first computer.
        case words
        /// Before the first call on this phone, whose sound goes to the
        /// provider without passing a computer of the person's.
        case calls

        var text: Int { 1 }
        fileprivate var key: String { "consent.provider.\(rawValue).text" }
        fileprivate var dateKey: String { "consent.provider.\(rawValue).date" }
    }

    static var current: ProviderConsent { ProviderConsent(settings: AppStores.current.settings) }

    let settings: UserDefaults

    func isGiven(_ question: Question) -> Bool { settings.integer(forKey: question.key) >= question.text }

    func give(_ question: Question, at date: Date = .now) {
        settings.set(date.timeIntervalSince1970, forKey: question.dateKey)
        settings.set(question.text, forKey: question.key)
    }
}

extension ProviderConsent {
    /// Asked once on each phone, before its first call.
    static var callQuestion: PaperConfirmationContent.Prompt {
        .init(title: String(localized: .Consent.callGoesTitle),
              message: String(localized: .Consent.callGoesText) + "\n\n" + String(localized: .Consent.callGoesBack),
              confirmTitle: String(localized: .Consent.callGoesAgree), cancelTitle: String(localized: .Consent.notNow), kind: .primary)
    }
}
