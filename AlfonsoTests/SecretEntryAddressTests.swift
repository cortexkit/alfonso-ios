import Foundation
import Testing
@testable import Alfonso

/// The "Add a secret" form: what becomes of a pasted address, and which keys
/// it doesn't let through.
@MainActor
struct SecretEntryAddressTests {
    @Test(arguments: [
        ("https://API.example.com/v1/", "api.example.com", "/v1"), ("  https://api.example.com\n", "api.example.com", ""),
        ("api.example.com/v1/models", "api.example.com", "/v1/models"), ("Api.Example.com", "api.example.com", ""),
        ("HTTPS://api.example.com:443/", "api.example.com", ""), ("*.Example.com", "*.example.com", ""),
    ])
    func anAddressBecomesHostAndPath(_ typed: String, host: String, path: String) {
        let address = SecretTypedAddress(typed)
        #expect(address?.host == host && address?.path == path)
    }

    /// Saving only a part of these would save something else than what was
    /// pasted.
    @Test(arguments: [
        "http://api.example.com", "https://anna@api.example.com", "https://api.example.com/v1?key=1",
        "api.example.com /v1", "https://api.example.com/a//b", "https://api.example.com/../v1", "localhost:web", "", "https://",
    ])
    func whatCantBeKeptWholeStaysAsItIs(_ typed: String) {
        #expect(SecretTypedAddress(typed) == nil)
        let model = SecretEntryModel(session: SecretSessionFixture().session(), computerName: "Studio")
        model.host = typed
        model.tidyAddress()
        #expect(model.host == typed && model.pathPrefix.isEmpty)
    }

    @Test func aTypedPathIsNeverReplaced() throws {
        let model = SecretEntryModel(session: SecretSessionFixture().session(), computerName: "Studio")
        model.host = "https://api.example.com/v1"
        model.tidyAddress()
        #expect(model.host == "api.example.com" && model.pathPrefix == "/v1")
        model.host = "https://api.example.com/v2"
        model.tidyAddress()
        #expect(model.host == "https://api.example.com/v2" && model.pathPrefix == "/v1")
        model.additionalHosts = [.init(host: "https://Uploads.example.com/files/")]
        model.tidyAddress(of: try #require(model.additionalHosts.first?.id))
        #expect(model.additionalHosts.first?.host == "uploads.example.com" && model.additionalHosts.first?.pathPrefix == "/files")
    }

    /// Whoever saves without leaving the field first gets the same.
    @Test func savingTidiesTheAddress() throws {
        let model = SecretEntryModel(session: SecretSessionFixture().session(), computerName: "Studio")
        model.name = "maps"
        model.host = "https://api.example.com/v1/"
        model.apiKey = "0123456789abcdef"
        let draft = try #require(model.validate())
        #expect(draft.scope == .apiKey(host: "api.example.com", pathPrefix: "/v1", location: .authorizationBearer))
    }

    /// A Fonso couldn't use a shorter key. The person hears it before it's
    /// sealed, so nothing has to be typed again.
    @Test func aShortKeyIsRefusedBeforeItLeaves() async {
        let fixture = SecretSessionFixture()
        let model = SecretEntryModel(session: fixture.session(), computerName: "Studio")
        (model.name, model.host, model.apiKey) = ("maps", "api.example.com", "0123456789abcde")
        #expect(await !model.store())
        #expect(model.errors[.key] == "This key is too short. A Fonso can only use service keys with at least 16 characters.")
        #expect(model.apiKey == "0123456789abcde")
        #expect(await fixture.vault.calls(.secretDeposit).isEmpty)
        (model.locationChoice, model.locationValue) = (.basic, "git")
        #expect(model.validate() != nil, "a sign-in token may be shorter")
    }

    /// The first three as the vault recorded them, and one that this app doesn't know.
    @Test(arguments: [
        ("too_short", "This key is too short."), ("placeholder_text", "This isn't a real key."),
        ("unsendable_character", "This key has a character that can't be sent"), ("asleep", "A Fonso couldn't use this key."),
    ])
    func theVaultsReasonIsSaid(_ reason: String, words: String) async throws {
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/secret-key-unusable-v1/deposit.\(reason).json")
        var refusal = Data(#"{"error":{"code":"secret_key_unusable","class":"permanent","reason":"\#(reason)"}}"#.utf8)
        if reason != "asleep" {
            let recorded = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: sample)) as? [String: Any])
            refusal = try JSONSerialization.data(withJSONObject: #require((recorded["reply"] as? [String: Any])?["result"]))
        }
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretDeposit, .body(String(decoding: refusal, as: UTF8.self)))
        let session = fixture.session()
        _ = await session.prepare()
        let model = SecretEntryModel(session: session, computerName: "Studio")
        (model.name, model.host, model.apiKey) = ("maps", "api.example.com", "0123456789abcdef")
        #expect(await !model.store())
        guard case let .failed(line, canRetry) = model.phase else { Issue.record("expected a refusal"); return }
        #expect(line.text.hasPrefix(words) && !canRetry && !line.text.contains("secret_key_unusable"))
    }
}
