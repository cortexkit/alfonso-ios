import GoogleSignIn
import UIKit

@MainActor
final class GoogleLoginPrompt: PhoneLoginPrompt {
    @MainActor
    struct SDK {
        let supportsCallbackScheme: @MainActor (String) -> Bool
        let signIn: @MainActor (String, UIViewController, String) async throws -> String?
        let handle: @MainActor (URL) -> Bool
        let clearSignIn: @MainActor () -> Void

        static let live = SDK(
            supportsCallbackScheme: { scheme in
                let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
                return types.contains {
                    ($0["CFBundleURLSchemes"] as? [String])?.contains { $0.lowercased() == scheme } == true
                }
            },
            signIn: { clientID, presenter, nonce in
                let sdk = GIDSignIn.sharedInstance
                sdk.configuration = GIDConfiguration(clientID: clientID)
                do {
                    let result = try await sdk.signIn(withPresenting: presenter, hint: nil, additionalScopes: nil, nonce: nonce)
                    return result.user.idToken?.tokenString
                } catch let error as GIDSignInError where error.code == .canceled {
                    throw CancellationError()
                } catch {
                    throw PhoneLogin.Failure.refused
                }
            },
            handle: { GIDSignIn.sharedInstance.handle($0) },
            clearSignIn: {
                let sdk = GIDSignIn.sharedInstance
                sdk.signOut()
                sdk.configuration = nil
            })
    }

    static var registeredClientID: String? {
        Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String
    }

    private let iOSClientID: String?
    private let sdk: SDK
    private weak var presenter: UIViewController?
    private var activeSession: SystemLoginSession<PhoneLogin.GoogleProof>?
    private var acceptedReturn = false

    // The SDK exposes one process-wide authorization flow and no public cancel API.
    // After task cancellation, keep that slot until the SDK returns and is signed out.
    private static var sdkInUse = false

    init(presenter: UIViewController, iOSClientID: String? = GoogleLoginPrompt.registeredClientID, sdk: SDK = .live) {
        self.presenter = presenter
        self.iOSClientID = iOSClientID
        self.sdk = sdk
    }

    func run(_ start: PhoneLogin.NonceStart<PhoneLogin.GoogleProof>) async throws -> PhoneLogin.GoogleProof {
        try Task.checkCancellation()
        guard !Self.sdkInUse, let iOSClientID, let callbackScheme, sdk.supportsCallbackScheme(callbackScheme),
              let presenter, let scene = presenter.viewIfLoaded?.window?.windowScene,
              let owner = scene.delegate as? AlfonsoSceneDelegate, owner.beginGooglePrompt(self, in: scene) else {
            throw PhoneLogin.Failure.refused
        }
        defer { owner.endGooglePrompt(self) }

        let session = SystemLoginSession<PhoneLogin.GoogleProof>()
        let proof = try await session.run(start: {
            Self.sdkInUse = true
            activeSession = session
            acceptedReturn = false
            Task {
                defer { Self.sdkInUse = false }
                guard activeSession === session else { return }
                defer { sdk.clearSignIn() }
                let result: Result<PhoneLogin.GoogleProof, any Error>
                do {
                    let token = try await sdk.signIn(iOSClientID, presenter, start.nonce)
                    result = if let token, !token.isEmpty {
                        .success(PhoneLogin.GoogleProof(idToken: token))
                    } else {
                        .failure(PhoneLogin.Failure.invalidProof)
                    }
                } catch {
                    result = .failure(error)
                }
                if activeSession === session {
                    activeSession = nil
                    session.finish(result)
                }
            }
            return true
        }, cancel: {
            if self.activeSession === session { self.activeSession = nil }
        })

        guard presenter.viewIfLoaded?.window?.windowScene === scene, scene.delegate === owner else {
            throw PhoneLogin.Failure.refused
        }
        return proof
    }

    func cancel() {
        activeSession?.finish(.failure(CancellationError()))
        activeSession = nil
    }

    func handleReturn(_ url: URL, in scene: UIWindowScene) -> Bool {
        guard activeSession != nil, !acceptedReturn, presenter?.viewIfLoaded?.window?.windowScene === scene,
              let callbackScheme, url.scheme?.lowercased() == callbackScheme, url.host == nil,
              url.path(percentEncoded: true) == "/oauth2callback", url.fragment == nil else { return false }
        // The SDK checks the OAuth state against its active authorization request.
        acceptedReturn = sdk.handle(url)
        return acceptedReturn
    }

    private var callbackScheme: String? {
        guard let iOSClientID, iOSClientID.hasSuffix(".apps.googleusercontent.com"),
              iOSClientID.count > ".apps.googleusercontent.com".count else { return nil }
        return iOSClientID.components(separatedBy: ".").reversed().joined(separator: ".").lowercased()
    }
}
