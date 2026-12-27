import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// The recorded answers of Usage Limits with their causes, copied from its repository byte for byte.
private enum QuotaCauseSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/quota-wire-v7")
    static let now = Date(timeIntervalSince1970: 1_768_489_200) // 2026-01-15 15:00 UTC, three hours after the readings.

    static func data(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name)) }

    static func entries() throws -> [QuotaEntry] {
        try JSONDecoder().decode(QuotaReading.self, from: QuotaPersonSamples.served(data("usage-get.json"))).entries
    }

    static func withoutCauses(_ entry: QuotaEntry) -> QuotaEntry {
        var entry = entry
        entry.causes = nil
        return entry
    }

    static func refusal(_ name: String, change: (inout [String: Any]) -> Void = { _ in }) throws -> FedFailure {
        struct Body: Decodable { let code: String, message: String, detail: FedJSONValue? }
        var object = try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        change(&object)
        let body = try JSONDecoder().decode(Body.self, from: JSONSerialization.data(withJSONObject: object))
        return FedFailure.moduleError(code: body.code, message: body.message, detail: body.detail)
    }

    static func says(_ answer: SavedResetAnswer) -> String? {
        QuotaAccountSheet.ResetResult(outcome: answer.outcome, computer: "studio", causes: answer.causes).trouble
            .map { CauseText().string($0.first.says) }
    }
}

@MainActor
struct QuotaTroubleTests {
    private func rowLabel(_ entry: QuotaEntry) throws -> String {
        let group = QuotasPresentation.ProviderGroup(provider: entry.provider, entries: [entry])
        let card = QuotaProviderCard.box(group, now: QuotaCauseSamples.now, width: 361, computers: ["studio"]) { _ in }.make()
        let row = try #require(views(UIButton.self, in: card).first)
        return row.accessibilityAttributedLabel?.string ?? row.accessibilityLabel ?? ""
    }

    private func sheetTexts(_ entry: QuotaEntry, openPlace: ((TroublePlace) -> Void)? = nil) -> [String] {
        let sheet = QuotaAccountSheet(entry: entry, computer: "studio", clock: MenuPageClock(now: { QuotaCauseSamples.now }))
        sheet.openPlace = openPlace
        return sheet.render(width: 361, category: .large).flatMap { views(UILabel.self, in: $0.make()) }
            .compactMap { $0.attributedText?.string ?? $0.text }
    }

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// Every row of the recorded answer says the same with the causes and without them, except for the reason itself.
    @Test func aRowOnlyChangesItsReason() throws {
        let entries = try QuotaCauseSamples.entries()
        #expect(entries.count == 6 && entries.count { $0.causes != nil } == 2)
        for entry in entries {
            let before = try rowLabel(QuotaCauseSamples.withoutCauses(entry)), now = try rowLabel(entry)
            #expect((before == now) == (entry.causes == nil), "\(entry.account ?? "")")
        }
        let unread = entries[2], stale = entries[3]
        #expect(try rowLabel(unread).hasSuffix("No reading yet · OpenAI doesn’t accept this key."))
        #expect(try rowLabel(QuotaCauseSamples.withoutCauses(unread)).hasSuffix("No reading. The provider refused the sign-in or key."))
        #expect(try rowLabel(stale).contains("Last reading 3 h ago · Claude has a problem at the moment."))
        #expect(try rowLabel(QuotaCauseSamples.withoutCauses(stale)).contains("Last reading 3 h ago · the provider isn't answering"))
        let figures = { (label: String) in label.components(separatedBy: ", ").filter { $0.contains("%") } }
        #expect(try figures(rowLabel(stale)) == figures(rowLabel(QuotaCauseSamples.withoutCauses(stale))))
    }

    @Test func causesThatAreNoListReadAsNone() throws {
        var row = try #require((try JSONSerialization.jsonObject(with: QuotaCauseSamples.data("usage-get.json")) as? [String: Any])?["result"] as? [[String: Any]])[2]
        func label() throws -> String { try rowLabel(JSONDecoder().decode(QuotaEntry.self, from: JSONSerialization.data(withJSONObject: row))) }
        row["causes"] = nil
        let without = try label()
        for unreadable in ["no list", [String](), ["code": "key_refused"], NSNull()] as [Any] {
            row["causes"] = unreadable
            #expect(try label() == without)
        }
    }

    @Test func theCardStandsInThePlaceOfTheTwoRowsAboutTheRefresh() throws {
        let stale = try QuotaCauseSamples.entries()[3]
        let now = sheetTexts(stale), before = sheetTexts(QuotaCauseSamples.withoutCauses(stale))
        #expect(before.contains("Refresh") && before.contains("Why"))
        #expect(!now.contains("Refresh") && !now.contains("Why"))
        // The provider's name in capitals and the account's name stand above the card, and the limits below it.
        let card = try #require(now.firstIndex(of: "Claude has a problem at the moment.")), limits = try #require(now.firstIndex(of: "LIMITS"))
        #expect(card < limits)
        #expect(Set(before).subtracting(now) == ["Refresh", "failing since 2 h ago", "Why", "the provider isn't answering"])
        #expect(Set(now).subtracting(before) == ["Claude has a problem at the moment."])
    }

    @Test func theSheetOpensTheSignInsForARefusedKey() throws {
        let unread = try QuotaCauseSamples.entries()[2]
        #expect(sheetTexts(unread, openPlace: { _ in }).contains("Open sign-ins"))
        #expect(!sheetTexts(unread).contains("Open sign-ins"))
    }

    @Test func theCopiedDetailsHaveTheServicesOwnMessage() throws {
        let trouble = try #require(try QuotaCauseSamples.entries()[2].trouble(on: "studio"))
        #expect(trouble.details.contains("Message: unauthorized: synthetic credential rejected"))
        #expect(trouble.details.contains("Computer: studio"))
    }

    /// The reason never decides anything: with it and without it a hold comes to the same, and the request stays open or not.
    @Test(arguments: ["error-kind_needed.json", "error-reset_answer_missing.json", "error-reset_not_on_plan.json",
                      "error-reset_refused.json"])
    func aReasonNeverChangesWhatAResetCameTo(_ name: String) throws {
        let with = try SavedResetAnswer(failure: QuotaCauseSamples.refusal(name))
        let without = try SavedResetAnswer(failure: QuotaCauseSamples.refusal(name) {
            var detail = $0["detail"] as? [String: Any]
            detail?["causes"] = nil
            $0["detail"] = detail
        })
        #expect(with.outcome == without.outcome)
        #expect(with.outcome.settlesRequest == without.outcome.settlesRequest)
        #expect(QuotaCauseSamples.says(without) == nil)
    }

    @Test func aRefusedResetSaysItsReason() throws {
        #expect(try QuotaCauseSamples.says(SavedResetAnswer(failure: QuotaCauseSamples.refusal("error-kind_needed.json")))
            == "This account has several kinds of saved resets.")
        let reply = try FedManagementClient.decodeReply(body: QuotaCauseSamples.data("nothing-to-reset.json"),
                                                       method: FedOperation.usageUseSavedReset.rawValue)
        let nothing = SavedResetAnswer(reply: reply, sentAt: nil, expectedPersonId: nil)
        #expect(nothing.outcome == .nothingToReset)
        #expect(QuotaCauseSamples.says(nothing) == "This Claude account has no saved reset left.")
        // Without the plan's name for it, the reason says as much as the app does.
        for (name, sentence) in [
            ("error-reset_refused.json", "Anthropic refused to use the reset."),
            ("error-reset_not_on_plan.json", "Anthropic doesn’t allow a saved reset with this account’s plan. Nothing was used."),
        ] {
            let plain = try SavedResetAnswer(failure: QuotaCauseSamples.refusal(name) {
                var detail = $0["detail"] as? [String: Any]
                detail?["reason"] = nil
                $0["detail"] = detail
            })
            #expect(QuotaCauseSamples.says(plain) == sentence)
        }
    }

    /// The app's own sentence stays where it says more: it names the plan, or it promises that the next hold can't use a second reset.
    @Test(arguments: ["error-reset_not_on_plan.json", "error-reset_answer_missing.json"])
    func theAppsOwnSentenceStaysWhereItSaysMore(_ name: String) throws {
        #expect(try QuotaCauseSamples.says(SavedResetAnswer(failure: QuotaCauseSamples.refusal(name))) == nil)
    }

    /// An answer that names another person isn't accepted, so its reason isn't about this account either.
    @Test func anAnswerAboutSomebodyElseGivesNoReason() throws {
        let reply = try FedManagementClient.decodeReply(body: QuotaCauseSamples.data("nothing-to-reset.json"),
                                                       method: FedOperation.usageUseSavedReset.rawValue)
        let answer = SavedResetAnswer(reply: reply, sentAt: nil, expectedPersonId: "somebody")
        #expect(answer.outcome == .unconfirmed)
        #expect(QuotaCauseSamples.says(answer) == nil)
    }
}

/// Draws where a reason stands on the Quotas page. A run with `TEST_RUNNER_MOCK_RENDER_DIR` keeps the pictures.
@MainActor @Suite(.serialized)
struct QuotaTroubleRenderTests {
    enum State: String, CaseIterable { case rows, sheet, unknownCode = "unknown-code", refusedReset = "refused-reset" }

    private actor Computer: ManagementClient {
        let body: Data
        init(_ body: Data) { self.body = body }
        func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.usageGet.rawValue }
        func call(method: String, params: [String: any Sendable]) async throws -> Data { body }
    }

    private static func controller(_ state: State) async throws -> UIViewController {
        let clock = MenuPageClock(now: { QuotaCauseSamples.now })
        var entry = try QuotaCauseSamples.entries()[3]
        switch state {
        case .rows:
            let answer = try #require(try JSONSerialization.jsonObject(with: QuotaCauseSamples.data("usage-get.json")) as? [String: Any])
            let rows = try #require(answer["result"] as? [[String: Any]])
            let body = try JSONSerialization.data(withJSONObject: ["result": [rows[3], rows[2]]])
            let model = QuotasModel(computers: [.init(id: "studio", name: "studio", client: Computer(try QuotaPersonSamples.served(body)))])
            await model.refresh()
            #expect(model.readings.first?.reading.entries.count == 2)
            return QuotasPage(model: model, sceneState: .foregroundInactive, clock: clock)
        case .sheet: entry.causes = TroubleSamples.causes(TroubleSamples.signInEnded)
        case .unknownCode: entry.causes = TroubleSamples.causes(TroubleSamples.unknown)
        case .refusedReset:
            let refused = try SavedResetAnswer(failure: QuotaCauseSamples.refusal("error-kind_needed.json"))
            let account = QuotaEntry(provider: "claude", account: "mila@harbour.example", email: "mila@harbour.example", plan: "max",
                                     fetchedAt: entry.fetchedAt, savedResets: .init(availableCount: 1, kinds: [.init(kind: "weekly", availableCount: 1)]))
            return QuotaAccountSheet(entry: account, computer: "studio", useClaudeSavedReset: { _ in .notSent }, canUseClaudeSavedReset: { _ in true },
                                     initialClaudeResetOutcomes: ["weekly": refused.outcome], initialResetCauses: refused.causes, clock: clock)
        }
        let sheet = QuotaAccountSheet(entry: entry, computer: "studio", clock: clock)
        sheet.openPlace = { _ in }
        return sheet
    }

    private static let sentences: [State: [String]] = [
        .rows: ["No reading yet · OpenAI doesn’t accept this key.", "Last reading 3 h ago · Claude has a problem at the moment."],
        .sheet: ["The sign-in for Claude has ended.", "Sign in again.", "Open sign-ins"],
        .unknownCode: ["An outside service didn’t do what Usage Limits asked for.", "plan_on_hold", "Copy details"],
        .refusedReset: ["This account has several kinds of saved resets.", "Choose which one to use."],
    ]

    @Test(arguments: State.allCases, [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func everyReasonIsDrawnInFull(_ state: State, category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("quota-trouble")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: category == .large ? 874 : 1_600)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(Self.controller(state), in: window)
            window.layoutIfNeeded()
            let drawn = UIKitComparison.visibleTexts(in: window)
            for sentence in try #require(Self.sentences[state]) { #expect(drawn.contains(sentence), "\(sentence) is missing in \(drawn)") }
            let cut = UIKitComparison.truncations(in: window)
            #expect(cut.isEmpty, "\(state.rawValue): \(cut.map(\.text))")
            if let folder {
                let name = "\(state.rawValue)-\(style == .dark ? "dark" : "light")-\(category == .large ? "normal" : "largest")"
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
            }
        }
    }
}
