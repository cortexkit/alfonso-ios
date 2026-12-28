import Foundation
import Observation
import Testing
import XCTest
@testable import Alfonso

/// Two vaults, one of which keeps the account's agent secrets.
///
/// Every vault here states its own member id (`SecretFakeVault.vaultMemberID`),
/// because the vault's samples name made-up ids that no real key hashes to.
/// `secret.home` answers whatever each vault was told to say, and `secret.list`
/// counts its calls, so a test can prove nothing was sent to a vault a refusal
/// had turned the page away from.
@MainActor
enum SecretHomes {
    static func member(_ digit: Character) -> String {
        "fed-computer:\(String(repeating: String(digit), count: 32))"
    }

    /// A `secret.home` reply naming `memberID`, or none.
    static func homeBody(home: Bool, memberID: String?) -> String {
        let id = memberID.map { "\"\($0)\"" } ?? "null"
        return "{\"home\":\(home),\"home_member_id\":\(id)}"
    }
}

/// A home computer keeping the secrets, and a studio that doesn't.
@MainActor
struct SecretHomePair {
    let homeKey = String(repeating: "a", count: 64)
    let studioKey = String(repeating: "b", count: 64)
    let home = SecretFakeVault(memberID: SecretHomes.member("3"))
    let studio = SecretFakeVault(memberID: SecretHomes.member("1"))
    let fixture = SecretSessionFixture()

    var computers: [SecretHomeComputer] {
        [
            SecretHomeComputer(key: studioKey, name: "studio", client: studio),
            SecretHomeComputer(key: homeKey, name: "home-mac", client: home),
        ]
    }

    /// The page's home model, whose home's sessions all go through one fake
    /// vault's answers: the pair gives both vaults the same script when a test
    /// wants a session over the one it names.
    func page() -> SecretsViewModel {
        SecretsViewModel(home: homeModel())
    }

    func homeModel() -> SecretsHomeModel {
        let fixture = fixture
        return SecretsHomeModel(computers: computers, makeSession: { client in
            fixture.session(over: client as? SecretFakeVault)
        })
    }

    /// studio is the home, and home-mac points at it: what the phone resolves
    /// before a list read turns out to be refused.
    func studioClaimsHome() async {
        await studio.always(.secretHome, .body(SecretHomes.homeBody(home: true, memberID: studio.vaultMemberID)))
        await home.always(.secretHome, .body(SecretHomes.homeBody(home: false, memberID: studio.vaultMemberID)))
    }

    /// home-mac is the home, and studio points at it.
    func homeClaimsHome() async {
        await home.always(.secretHome, .body(SecretHomes.homeBody(home: true, memberID: home.vaultMemberID)))
        await studio.always(.secretHome, .body(SecretHomes.homeBody(home: false, memberID: home.vaultMemberID)))
    }
}
