import UIKit

enum LoginMethod: CaseIterable, Hashable, Sendable {
    case apple, google, github, passkey, email

    var name: String {
        switch self {
        case .apple: "Apple"
        case .google: "Google"
        case .github: "GitHub"
        case .passkey: "Passkey"
        case .email: "Email"
        }
    }

    /// The name the account service uses. Nil for a way this app doesn't have.
    init?(serviceName: String) {
        switch serviceName {
        case "apple": self = .apple
        case "google": self = .google
        case "github": self = .github
        case "passkey": self = .passkey
        case "email": self = .email
        default: return nil
        }
    }

    /// How the way is named after "Sign in with".
    fileprivate var nameInSentence: String {
        switch self {
        case .apple, .google, .github: name
        case .passkey: "a passkey"
        case .email: "a code by email"
        }
    }
}

extension PhoneLogin {
    /// The person proved an address that an account already has, by a way that
    /// account doesn't know. The service opened no account and ended the
    /// sign-in, so its code or handle must not be sent again.
    struct AddressHasAccount: Error, Equatable {
        static let code = "address_has_account"
        /// The ways the account knows, in the service's order. Ways this app
        /// doesn't have are left out, so the list can be empty.
        let methods: [LoginMethod]

        init(reply: Data) {
            let body = try? JSONSerialization.jsonObject(with: reply) as? [String: Any]
            let names = body?["methods"] as? [String] ?? []
            methods = names.compactMap(LoginMethod.init(serviceName:)).reduce(into: []) { known, method in
                if !known.contains(method) { known.append(method) }
            }
        }

        var sentence: String {
            let account = "This address already has a CortexKit account."
            let names = methods.map(\.nameInSentence)
            guard let last = names.last else { return account }
            let ways = switch names.count {
            case 1: last
            case 2: "\(names[0]) or \(last)"
            default: names.dropLast().joined(separator: ", ") + ", or \(last)"
            }
            return "\(account) Sign in with \(ways), as you did before."
        }
    }
}

struct LoginAvailability: Equatable, Sendable {
    let methods: [LoginMethod]

    private init(methods: [LoginMethod]) { self.methods = methods }

    static let emailOnly = Self(methods: [.email])

    /// What the app offers people: every way in that the account service knows.
    /// A person who made the account on the computer needs the same one here.
    static let all = Self(methods: LoginMethod.allCases)
}

@MainActor
enum LoginProviderPrompt {
    case apple(any PhoneLoginPrompt<PhoneLogin.NonceStart<PhoneLogin.AppleProof>, PhoneLogin.AppleProof>)
    case google(any PhoneLoginPrompt<PhoneLogin.NonceStart<PhoneLogin.GoogleProof>, PhoneLogin.GoogleProof>)
    case github(any PhoneLoginPrompt<PhoneLogin.GitHubStart, URL>)
    case passkey(any PhoneLoginPrompt<PhoneLogin.PasskeyStart, PhoneLogin.PasskeyAssertion>)

    var method: LoginMethod {
        switch self {
        case .apple: .apple
        case .google: .google
        case .github: .github
        case .passkey: .passkey
        }
    }

    /// The system's own window for this way. Nil for a code by email, which has none.
    static func live(_ method: LoginMethod, from presenter: UIViewController, in window: UIWindow) -> Self? {
        switch method {
        case .apple: .apple(AppleLoginPrompt(anchor: window))
        case .google: .google(GoogleLoginPrompt(presenter: presenter))
        case .github: .github(GitHubLoginPrompt(anchor: window))
        case .passkey: .passkey(PasskeyLoginPrompt(anchor: window))
        case .email: nil
        }
    }
}
