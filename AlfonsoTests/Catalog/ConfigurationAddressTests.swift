import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// The ability "Mail to one address", whose one choice is typed. The computer's answers are Browser and Computer Use's own recordings.
@MainActor
@Suite(.serialized)
struct ConfigurationAddressTests {
    private typealias S = ConfigurationSamples
    private static let ability = "@cortexkit/ability-mail-address"
    nonisolated private static let address = "mira.billing@example.com"

    private static func reply(_ name: String) throws -> Data { try S.data("mail-address-v1/\(name).reply.json") }

    private static func choices(_ name: String) throws -> ConfigurationWire.Choices {
        try ConfigurationClient.decode(FedManagementClient.decodeReply(body: reply(name), method: FedOperation.abilityAccessChoices.rawValue))
    }

    private static func refusal(_ name: String) throws -> any Error {
        do {
            _ = try FedManagementClient.decodeReply(body: reply(name), method: FedOperation.abilityAccessGrant.rawValue)
        } catch { return error }
        throw ManagementCallError(message: "\(name) isn't a refusal")
    }

    /// The model of a Fonso that has the ability on, or hasn't, with the choices opened.
    private static func opened(_ choices: String, on: Bool = true, others: [String: String] = ["fonso-lin": "Lin"]) async throws
        -> (model: ConfigurationModel, host: ConfigurationTestHost, item: ConfigurationWire.Ability) {
        let host = ConfigurationTestHost()
        var list = try S.dictionary("mail-address-v1/list.reply.json")
        if !on {
            var result = try #require(list["result"] as? [String: Any])
            result["abilities"] = try #require(result["abilities"] as? [[String: Any]]).map { $0.merging(["state": "none"]) { $1 } }
            list["result"] = result
        }
        await host.serveAbilityList(try S.reply(list, .abilityAccessList))
        await host.serveAbilityRefusal(try reply(choices), for: .abilityAccessChoices)
        let model = ConfigurationModel(client: .init(management: host),
            agent: .init(id: "agent_00000002", name: "CORAL", persona: "SWE head", computer: "Studio", elsewhere: false, others: others))
        await model.refresh()
        let item = try #require(model.abilities?.first { $0.ability == ability })
        if on { model.openChoices(item) } else { model.switchAbility(item) }
        try await readTestProgress("The choices don't come") { model.abilityEdits[ability] != nil && model.choicesLoading == nil }
        return (model, host, item)
    }

    @Test func aTypedAddressIsSentAsTheComputerRecordedIt() throws {
        let choices = try Self.choices("choices.no-address")
        var edit = ConfigurationAbilityEdit(choices: choices, picks: [:], newGrant: true)
        #expect(edit.incomplete == "Enter an email address first.")
        edit.enter("  \(Self.address) ", in: "address")
        #expect(edit.incomplete == nil)
        let params = try #require(try S.dictionary("mail-address-v1/grant.request.json")["params"] as? [String: Any])
        #expect(edit.change == .turnOn(reachDigest: try #require(params["reach_digest"] as? String),
                                       picks: try #require(params["picks"] as? [String: [String]])))
        edit.enter(" ", in: "address")
        #expect(edit.incomplete == "Enter an email address first.")
    }

    @Test func aSavedAddressStandsInTheFieldAndIsNoChange() async throws {
        let (model, _, _) = try await Self.opened("choices.saved")
        let section = try #require(model.abilityEdits[Self.ability]?.choices.sections.first)
        #expect(model.abilityEdits[Self.ability]?.picks == ["address": [Self.address]])
        model.enter("other@example.com", section: section, ability: Self.ability)
        #expect(model.draft.abilities[Self.ability] != nil)
        model.enter(Self.address + " ", section: section, ability: Self.ability)
        #expect(model.draft.abilities[Self.ability] == nil)
    }

    @Test(arguments: [
        ("address-taken", "Lin already gets the mail for this address."),
        ("address-invalid", "Enter one email address, such as billing@example.com."),
    ])
    func aRefusedAddressSaysWhyAtTheFieldAndStaysThere(name: String, says: String) async throws {
        let (model, host, _) = try await Self.opened("choices.no-address", on: false)
        let section = try #require(model.abilityEdits[Self.ability]?.choices.sections.first)
        model.enter("orders@example.com", section: section, ability: Self.ability)
        await host.serveAbilityRefusal(try Self.reply(name), for: .abilityAccessGrant)
        await model.save()
        #expect(model.textProblem(Self.ability) == says)
        #expect(model.abilityEdits[Self.ability]?.picks == ["address": ["orders@example.com"]] && model.showsChoices(Self.ability))
        model.enter("orders@example.co", section: section, ability: Self.ability)
        #expect(model.textProblem(Self.ability) == nil && model.abilityErrors.isEmpty)
    }

    @Test func aRefusalInASaveOfSeveralNamesTheAbilityAndTheFonso() throws {
        let error = try Self.refusal("address-taken.items")
        #expect(ConfigurationWire.AbilityGrantBatch.refused(error, requested: ["@cortexkit/ability-calendar", Self.ability]) == [Self.ability])
        #expect(ConfigurationWords.addressRefusal(error, computer: "Studio", others: ["fonso-lin": "Lin"])
            == "Lin already gets the mail for this address.")
        #expect(ConfigurationWords.addressRefusal(error, computer: "Studio", others: [:])
            == "Another Fonso on Studio already gets the mail for this address.")
    }

    /// A newer kind of text needs a newer app. What is saved stays as it is.
    @Test func aKindOfTextThatThisAppDoesNotKnowHasNoField() async throws {
        let text = String(decoding: try Self.reply("choices.saved"), as: UTF8.self).replacingOccurrences(of: #""kind":"email""#, with: #""kind":"phone_number""#)
        let choices: ConfigurationWire.Choices = try ConfigurationClient.decode(
            FedManagementClient.decodeReply(body: Data(text.utf8), method: FedOperation.abilityAccessChoices.rawValue))
        let edit = ConfigurationAbilityEdit(choices: choices, picks: choices.picks ?? [:])
        #expect(edit.incomplete == nil && edit.picks == ["address": [Self.address]])
        #expect(ConfigurationAbilityEdit(choices: choices, picks: [:]).incomplete == "Update Alfonso on this phone to change this.")
    }

    @Test func theFieldKeepsTheKeyboardWhileThePageRedraws() async throws {
        let (model, _, _) = try await Self.opened("choices.no-address", on: false)
        let page = ConfigurationPage(model: model, startRead: false)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try ConfigurationModelTestsHelpers.tapTab("Abilities", in: page)
        let field = try #require(page.abilityFields.values.first)
        #expect(field.field.text == "" && field.field.keyboardType == .emailAddress)
        try #require(field.field.becomeFirstResponder())
        for text in ["o", "orders@example.com", "orders@example.com "] {
            field.field.text = text
            field.field.sendActions(for: .editingChanged)
            #expect(page.abilityFields.values.first === field && field.field.isFirstResponder && field.field.text == text)
        }
        #expect(model.draft.abilities[Self.ability]?.on == true)
    }

    @Test(arguments: [
        ("choices.no-address", false, nil as String?, ["Email address", "The Fonso gets mail to this address when it arrives in Mail."]),
        ("choices.not-running", true, nil, ["Reads: \(address)", "Mail isn’t open on Studio. New mail arrives once it is."]),
        ("choices.not-permitted", true, nil, ["Alfonso isn’t allowed to control Mail on Studio. Allow it there in the system settings."]),
        ("choices.no-address", false, "address-taken", ["Lin already gets the mail for this address."]),
    ])
    func thePageShowsTheField(choices: String, on: Bool, refused: String?, says: [String]) async throws {
        for category in TroubleDrawing.sizes {
            try await TroubleDrawing.check("mail-address-\(refused ?? choices)", category, shows: says) {
                let (model, host, _) = try await Self.opened(choices, on: on)
                if let refused {
                    let section = try #require(model.abilityEdits[Self.ability]?.choices.sections.first)
                    model.enter("orders@example.com", section: section, ability: Self.ability)
                    await host.serveAbilityRefusal(try Self.reply(refused), for: .abilityAccessGrant)
                    await model.save()
                }
                return ConfigurationPage(model: model, startRead: false, initialTab: .abilities)
            }
        }
    }
}
