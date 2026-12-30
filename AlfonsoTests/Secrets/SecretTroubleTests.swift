import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The vault's reasons on the page of a Fonso's secrets, from its recorded answers (`vault-causes-v1-pretag2`).
@MainActor @Suite(.serialized)
struct SecretTroubleTests {
    private static let unreadable = #"{"code":"store_unreadable","group":"disk"}"#

    /// The vault's own body for a key that it can't use.
    private static func deposit(_ reason: String, _ version: String = "next") throws -> String {
        let sample = try CausesBesideTestsHelpers.object("vault-causes-v1-pretag2/\(version)/vectors/secret-key-unusable-v1/deposit.\(reason).json")
        let result = try #require((sample["reply"] as? [String: Any])?["result"])
        return String(decoding: try CausesBesideTestsHelpers.data(result), as: UTF8.self)
    }

    private static func refusal(_ code: String, _ causes: String...) throws -> String {
        let list = try #require(try JSONSerialization.jsonObject(with: Data("[\(causes.joined(separator: ","))]".utf8)) as? [Any])
        var error: [String: Any] = ["code": code, "class": "permanent"]
        if !list.isEmpty { error["detail"] = ["causes": list] }
        return String(decoding: try CausesBesideTestsHelpers.data(["error": error]), as: UTF8.self)
    }

    private static func entry(_ answer: String) async -> SecretEntryModel {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretDeposit, .body(answer))
        let model = SecretEntryModel(session: fixture.session(), computerName: "Studio")
        model.name = "weather-key"
        model.host = "api.example.com"
        model.apiKey = "fixture-key-000001"
        #expect(await model.store() == false)
        return model
    }

    private static func failure(_ model: SecretEntryModel) throws -> (note: TroubleNote, canRetry: Bool) {
        guard case let .failed(note, canRetry) = model.phase else { throw Missing.failure }
        return (note, canRetry)
    }

    private enum Missing: Error { case failure }

    @Test(arguments: [("placeholder_text", "This looks like example text rather than a key."), ("too_short", "This key is too short."),
                      ("unsendable_character", "The key contains a character that can’t be sent to the service.")])
    func aRefusedKeySaysWhy(_ reason: String, _ sentence: String) async throws {
        let model = await Self.entry(try Self.deposit(reason)), older = await Self.entry(try Self.deposit(reason, "0.7.0"))
        let now = try Self.failure(model), before = try Self.failure(older)
        #expect(now.note.reasonSaid == sentence)
        // Only the app knows that the key is gone from the page.
        #expect(now.note.reason?.tail == "The secret was cleared from this screen, so type it again to store it.")
        #expect(before.note.reason == nil && now.note.text == before.note.text)
        #expect(now.canRetry == before.canRetry && model.apiKey == older.apiKey)
        #expect(model.pending == nil && older.pending == nil)
    }

    /// The name stands in the app's own sentence and below its field, so no reason takes its place.
    @Test func aNameThatIsTakenKeepsTheAppsSentence() async throws {
        let model = await Self.entry(try Self.refusal("name_exists", Self.unreadable))
        #expect(try Self.failure(model).note.reason == nil)
        #expect(model.error(for: .name) != nil)
    }

    private static func page(_ fixture: SecretSessionFixture) -> SecretsViewModel {
        SecretsViewModel(home: .fixed(session: fixture.session(), memberID: fixture.vault.vaultMemberID ?? "", computerName: "Studio"))
    }

    @Test func aListThatCouldNotBeReadSaysWhy() async throws {
        func phase(_ causes: String...) async throws -> TroubleNote {
            let fixture = SecretSessionFixture()
            await fixture.vault.always(.secretList, .body(try causes.isEmpty ? Self.refusal("store_error") : Self.refusal("store_error", causes[0])))
            let page = Self.page(fixture)
            await page.reload()
            guard case let .failed(note) = page.phase else { throw Missing.failure }
            return note
        }
        let now = try await phase(Self.unreadable), before = try await phase(), unknown = try await phase(RefusedReasons.unknown)
        #expect(now.short == "The vault can’t read its data." && now.text == before.text && before.reason == nil)
        #expect(unknown.trouble(languages: ["en"])?.unknownCode == "moon_too_close")
    }

    @Test func aRevokeThatWasRefusedKeepsItsOutcomeBeforeTheReason() async throws {
        func notice(_ answer: String) async throws -> TroubleNote {
            let fixture = SecretSessionFixture()
            await fixture.vault.always(.secretList, .body(SecretGolden.listResult))
            await fixture.vault.always(.secretRevokeGrant, .body(answer))
            let page = Self.page(fixture)
            await page.reload()
            await page.revoke(try #require(page.entries.first?.grants.first), on: page.session)
            return try #require(page.notice)
        }
        let code = "pairing_unavailable"
        let now = try await notice(try Self.refusal(code, Self.unreadable)), before = try await notice(try Self.refusal(code))
        #expect(now.short == "Not revoked. The vault can’t read its data.")
        #expect(before.reason == nil && now.text == before.text)
        // After `store_error` the permission may have ended all the same, so no reason may follow that sounds as if it hadn't.
        let unsure = try await notice(try Self.refusal("store_error", Self.unreadable))
        #expect(unsure.reason == nil && unsure.text == "It isn't known whether this was revoked. Pull down to check.")
    }

    @Test func aDeletionThatWasRefusedKeepsItsOutcomeBeforeTheReason() async throws {
        func notice(_ answer: String) async throws -> TroubleNote {
            let fixture = SecretSessionFixture()
            await fixture.vault.always(.secretList, .body(SecretGolden.listResult))
            await fixture.vault.always(.secretDelete, .body(answer))
            let page = Self.page(fixture)
            await page.reload()
            let entry = try #require(page.entries.first)
            let review = await page.reviewDelete(entry, on: page.session)
            #expect(review == nil)
            return try #require(page.notice)
        }
        let now = try await notice(try Self.refusal("store_error", Self.unreadable)), before = try await notice(try Self.refusal("store_error"))
        #expect(now.short == "Studio didn't delete key. The vault can’t read its data.")
        #expect(before.reason == nil && now.text == before.text)
    }

    /// Where the page lists what each computer said about the place of the secrets, the computer's name leads.
    @Test func aComputerThatCouldNotSayWhereTheSecretsAreSaysWhy() throws {
        func lines(_ code: String, _ causes: Trouble.Causes?) throws -> [SecretHome.Line] {
            let key = String(repeating: "a", count: 64)
            let report = SecretHome.Report(computerKey: key, computerName: "Studio", memberID: nil, result: .refused(.init(code: code, causes: causes)))
            guard case let .disagreement(lines) = SecretHome.resolve(reports: [report], dropouts: [], unoffered: [],
                pairedMemberIDs: SecretVaultMembers(memberIDs: []), previous: nil) else { throw Missing.failure }
            return lines
        }
        let causes = TroubleSamples.causes(Self.unreadable)
        let now = try lines("store_error", causes), before = try lines("store_error", nil)
        #expect(now.map(\.note.short) == ["Studio: The vault can’t read its data."])
        #expect(now.map(\.text) == before.map(\.text) && before.map(\.note.reason) == [nil])
        #expect(try lines("remote_setup_incomplete", causes) == lines("remote_setup_incomplete", nil))
    }

    enum State: String, CaseIterable { case key, olderVault = "older-vault", unknownCode = "unknown-code", list }

    @Test(arguments: State.allCases, TroubleDrawing.sizes)
    func everyReasonIsDrawnInFull(_ state: State, _ category: UIContentSizeCategory) async throws {
        let sentences = switch state {
        case .key: ["This key is too short.", "Paste the complete key from the service.", "type it again to store it."]
        case .olderVault: [SecretCode.secretKeyUnusable.sentence(reason: "too_short"), "type it again to store it."]
        case .unknownCode: ["The disk may be full.", "moon_too_close", "Copy details", "type it again to store it."]
        case .list: ["The vault can’t read its data.", "Check that the disk isn’t full"]
        }
        try await TroubleDrawing.check("secrets-\(state.rawValue)", category, shows: sentences) {
            switch state {
            case .key: return SecretEntryScreen(model: await Self.entry(try Self.deposit("too_short")), shield: .never)
            case .olderVault: return SecretEntryScreen(model: await Self.entry(try Self.deposit("too_short", "0.7.0")), shield: .never)
            case .unknownCode:
                // A refusal that is final: after one that may pass, the phone sends the same again.
                return SecretEntryScreen(model: await Self.entry(try Self.refusal("invalid_params", RefusedReasons.unknown)), shield: .never)
            case .list:
                let fixture = SecretSessionFixture()
                await fixture.vault.always(.secretList, .body(try Self.refusal("store_error", Self.unreadable)))
                let page = Self.page(fixture)
                await page.reload()
                return SecretsScreen(model: page, sceneState: .foregroundInactive, observesScene: false)
            }
        }
    }
}
