import CryptoKit
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// The samples the creature panel and its model picker read: routing's
/// `route.head_choices` replies (striatum tag `route-head-choices-vectors-v1.4`)
/// and prefrontal's `agent.details` read-back of the head's model with the
/// `runner_head.set_model` samples (prefrontal tag
/// `runner-head-set-model-vectors-v1.4`). Both folders are copied byte for
/// byte, pinned in project.yml, and read from their source paths.
enum HeadModelSamples {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
    static let choicesFolder = fixtures.appendingPathComponent("route-head-choices-v1")
    static let runnerHeadFolder = fixtures.appendingPathComponent("runner-head-set-model-v1")
    static let defaultEffortFolder = fixtures.appendingPathComponent("phone-session-default-effort-v1")

    static func sessionReply(_ name: String, method: FedOperation) throws -> Data {
        let body = try Data(contentsOf: defaultEffortFolder.appendingPathComponent("\(name).json"))
        return try FedManagementClient.decodeReply(body: body, method: method.rawValue)
    }

    /// The digest of each folder's `SHA256SUMS`, so a file added to a folder
    /// and to its sums together is still caught.
    static let choicesSumsDigest = "09721ffc5b8185735b11d6b377e8b1340404e52d6f686599f309023bba0cf583"
    static let runnerHeadSumsDigest = "d9fed723b80c770d3655fe54dc2a8b167e1ddccda0715dc9dc74b52eb0b73e28"

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func object(_ url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// A choices pair's `result`, as the transport hands it over.
    static func choices(_ name: String) throws -> HeadChoicesReply {
        let pair = try object(choicesFolder.appendingPathComponent("\(name).json"))
        let reply = try #require(pair["reply"] as? [String: Any])
        return try HeadChoicesReply.decode(JSONSerialization.data(withJSONObject: #require(reply["result"])))
    }

    /// An `agent.details` sample's reply body.
    static func detailsReply(_ name: String) throws -> Data {
        let pair = try object(runnerHeadFolder.appendingPathComponent("\(name).json"))
        return try JSONSerialization.data(withJSONObject: #require(pair["reply"]))
    }
}

@MainActor
@Suite struct CreaturePanelTests {
    // MARK: - Samples

    /// A chat whose computer says of it what a `session.details` reply says.
    private static func computer(of details: Data) throws -> ChatListComputer {
        let state = try #require(try JSONSerialization.jsonObject(with: details) as? [String: Any])
        return ChatListComputer([.person("Hello", message: 1), .chat(isWorking: false, state)])
    }

    @Test func theChatsDefaultEffortReachesThePanel() async throws {
        let chat = try Self.computer(of: HeadModelSamples.sessionReply("01-details-default-effort", method: .sessionDetails))
        let (controller, mounted) = try await Self.chat(client: ChatListHost(chat: chat, other: DefaultEffortClient()), isRead: true)
        defer { mounted.close() }
        try #require(await ChatScreenSupport.eventually { controller.list.hasAnswered })

        let model = try #require(controller.creaturePanelModel)
        await model.readDetails()
        let button = try #require(Self.button(in: controller.view, id: "message-composer-attach"))
        button.sendActions(for: .touchUpInside)
        let panel = try #require(controller.creaturePanel?.panel)
        #expect(panel.shownModelLine == "Claude Opus 5.5 · xhigh")
    }

    @Test(arguments: [
        ("01-details-default-effort", nil as String?, "xhigh" as String?, "Claude Opus 5.5 · xhigh"),
        ("03-details-chosen-effort", "high" as String?, nil as String?, "Claude Opus 5.5 · high"),
    ])
    func theSessionDetailsSamplesKeepChosenAndDefaultEffortSeparate(
        _ name: String, _ variant: String?, _ defaultVariant: String?, _ line: String
    ) throws {
        let data = try HeadModelSamples.sessionReply(name, method: .sessionDetails)
        let model = try #require(try WorkSessionDetails.decode(data).model)
        #expect(model.variant == variant)
        #expect(model.defaultVariant == defaultVariant)
        let panel = CreaturePanelView()
        panel.configure(CreaturePanelContent(
            topRow: .switchable(HeadModelPick(provider: model.provider ?? "", model: model.model, variant: model.variant)),
            pendingChange: false, context: .unmanaged, defaultVariant: model.defaultVariant))
        #expect(panel.shownModelLine == line)
    }

    @Test func thePickerDoesNotSendTheDisplayedDefault() async throws {
        let client = DefaultEffortClient()
        let chat = try Self.computer(of: HeadModelSamples.sessionReply("01-details-default-effort", method: .sessionDetails))
        let (controller, mounted) = try await Self.chat(client: ChatListHost(chat: chat, other: client), isRead: true)
        defer { mounted.close() }
        try #require(await ChatScreenSupport.eventually { controller.list.hasAnswered })
        let model = try #require(controller.creaturePanelModel)
        await model.panelOpened()
        let button = try #require(Self.button(in: controller.view, id: "message-composer-attach"))
        button.sendActions(for: .touchUpInside)
        let presenter = try #require(controller.creaturePanel)
        #expect(presenter.panel.shownModelLine == "Claude Opus 5.5 · xhigh")
        presenter.openPicker(animated: false)
        #expect(await client.pickedModels.isEmpty)

        let row = try Self.visibleRow("anthropic/claude-opus-5-5", in: presenter.picker)
        row.sendActions(for: .touchUpInside)
        for _ in 0..<200 where await client.pickedModels.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        let barePick = ["provider": "anthropic", "model": "claude-opus-5-5", "service_tier": "standard"]
        #expect(await client.pickedModels == [barePick])

        presenter.openPicker(animated: false)
        let current = try Self.visibleRow("anthropic/claude-opus-5-5", in: presenter.picker)
        let high = try #require(current.variantChips.first { $0.title == "high" })
        high.sendActions(for: .touchUpInside)
        for _ in 0..<200 where await client.pickedModels.count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        var explicitPick = barePick
        explicitPick["variant"] = "high"
        #expect(await client.pickedModels == [barePick, explicitPick])
    }

    @Test(arguments: [
        (HeadModelSamples.choicesFolder, HeadModelSamples.choicesSumsDigest, 11),
        (HeadModelSamples.runnerHeadFolder, HeadModelSamples.runnerHeadSumsDigest, 16),
    ])
    func theHeldSamplesMatchTheirPublishedSums(folder: URL, digest: String, count: Int) throws {
        let sums = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        #expect(HeadModelSamples.sha256(sums) == digest)
        var listed: Set<String> = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            try #require(fields.count == 2)
            listed.insert(String(fields[1]))
            let held = try Data(contentsOf: folder.appendingPathComponent(String(fields[1])))
            #expect(HeadModelSamples.sha256(held) == String(fields[0]), "\(fields[1])")
        }
        #expect(listed.count == count)
        let held = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(held) == listed.union(["README.md", "SHA256SUMS"]))
    }

    /// Every reply routing recorded decodes through the reply's decoder.
    @Test func everyChoicesReplyDecodes() throws {
        let replies = ["with-tiers", "without-tiers", "policy-excluded", "pin-only", "pin-only-pay-per-token",
                       "unknown-runner", "non-starting-runner", "harness-narrowed", "harness-runner-wide"]
        for name in replies {
            let reply = try HeadModelSamples.choices(name)
            #expect(reply.catalogVersion == "41", "\(name)")
        }
        // Broca's real picker reply, from the live catalog.
        let broca = try HeadModelSamples.choices("broca-live-catalog")
        #expect(broca.runnerModule == "broca")
        #expect(broca.catalogVersion == "1794680117849")
        #expect(broca.models.count == 25)
        #expect(Set(broca.models.map(\.provider)) == [
            "anthropic", "deepseek", "google", "kimi-code-plan-global", "openai", "opencode", "xai"])
        #expect(broca.models.first { $0.modelID == "openai/gpt-6.1-sol" }
            == HeadModelChoice(provider: "openai", model: "gpt-6.1-sol", pinOnly: false, billing: "subscription",
                               variants: ["high", "low", "max", "medium", "xhigh"], defaultVariant: "xhigh",
                               serviceTiers: ["fast", "standard", "ultrafast"]))
        #expect(broca.models.contains { $0.billing == "per_token" && $0.pinOnly })
        let withTiers = try HeadModelSamples.choices("with-tiers")
        #expect(withTiers.runnerModule == "thalamus-harness")
        #expect(withTiers.models == [
            HeadModelChoice(provider: "openai", model: "a-head", pinOnly: false, billing: "subscription",
                            variants: ["high", "low", "medium", "xhigh"], defaultVariant: "high",
                            serviceTiers: ["fast", "standard"]),
            HeadModelChoice(provider: "openai", model: "pinned", pinOnly: true, billing: "subscription",
                            variants: ["high", "low", "medium", "xhigh"], defaultVariant: nil,
                            serviceTiers: ["fast", "standard"]),
        ])
        #expect(try HeadModelSamples.choices("pin-only-pay-per-token").models.first?.billing == "per_token")
        #expect(try HeadModelSamples.choices("unknown-runner").models.isEmpty)
        #expect(try HeadModelSamples.choices("harness-narrowed").models.map(\.modelID) == ["anthropic/claude"])
    }

    @Test func theRunnerHeadReadBackDecodes() throws {
        let data = try HeadModelSamples.detailsReply("details-runner-head")
        let details = try RunnerHeadDetails.decode(data)
        #expect(details.runnerHeadModel == RunnerHeadModel(
            provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast"))
        #expect(details.runnerModule == "thalamus-harness")
        #expect(details.runnerHarness == "opencode2")
        #expect(details.pendingPlanChanges == 1)
        #expect(details.pendingPlanChangesSince == 3)
        #expect(details.canSwitchModel)
        #expect(details.hasPendingChange)
        // The details page's own decoder still reads the same reply.
        #expect(try JSONDecoder().decode(AgentDetailsPage.self, from: data).project?.id == "project-runner")
        #expect(HeadModelPresentation.topRow(details, fallback: nil)
            == .switchable(HeadModelPick(provider: "anthropic", model: "claude-opus-5-5",
                                         variant: "medium", serviceTier: "fast")))
    }

    /// A head on prefrontal's OpenCode plugin has no `runnerHeadModel`, so its
    /// model is shown and nothing opens.
    @Test func aHeadWithoutRunnerHeadModelIsReadOnly() throws {
        let details = try RunnerHeadDetails.decode(HeadModelSamples.detailsReply("details-plugin-head"))
        #expect(details.runnerHeadModel == nil)
        #expect(!details.canSwitchModel)
        #expect(!details.hasPendingChange)
        let lastRun = HeadModelPick(provider: "anthropic", model: "claude-sonnet-4-5")
        #expect(HeadModelPresentation.topRow(details, fallback: lastRun) == .readOnly(lastRun))

        let (content, choices) = try CreaturePanelMock.content(for: .plugin)
        let panel = CreaturePanelView()
        panel.configure(content)
        #expect(!panel.opensPicker)
        #expect(panel.chevron.isHidden)
        #expect(panel.shownModelLine == "Claude Sonnet 4.5 (latest)", "the catalog's name, from the recorded answer")

        let (page, composer) = Self.page()
        let presenter = CreaturePanelPresenter(page: page, composer: composer, content: content, choices: choices)
        presenter.open(animated: false)
        presenter.openPicker(animated: false)
        #expect(presenter.state == .panel, "the picker never opens for a head that can't switch")
        presenter.close(animated: false)
    }

    /// The mock's copies of the samples, bundled into the Debug app, are the
    /// pinned bytes.
    @Test func theMockCarriesThePinnedBytes() throws {
        for sample in CreaturePanelMock.Sample.allCases {
            let held = try Data(contentsOf: HeadModelSamples.fixtures.appendingPathComponent(sample.fixturePath))
            #expect(try sample.data() == held, "\(sample.fixturePath)")
        }
    }

    @Test func everyMockHeadDecodesThroughTheProductionDecoders() throws {
        for head in CreaturePanelMock.Head.allCases {
            let (content, choices) = try CreaturePanelMock.content(for: head)
            #expect(choices.count == 25, "Broca's recorded list")
            guard case .managed = content.context else {
                Issue.record("\(head): the context isn't Magic Context's measured breakdown")
                continue
            }
            switch head {
            case .runner: #expect(!content.pendingChange)
            case .pending: #expect(content.pendingChange)
            case .plugin, .nologo, .pertoken: #expect(!content.pendingChange)
            }
        }
    }

    // MARK: - Picker

    @Test func searchFiltersOnProviderAndModelNames() throws {
        let choices = try HeadModelSamples.choices("harness-runner-wide").models
        func ids(_ query: String, _ answers: [String: ModelNameAnswer] = [:]) -> [String] {
            HeadModelPresentation.filter(choices, query: query, answers: answers).map(\.modelID)
        }
        #expect(ids("") == ["anthropic/claude", "openai/a-head", "openai/pinned"])
        #expect(ids("  ") == ids(""))
        #expect(ids("pin") == ["openai/pinned"])
        #expect(ids("OPENAI") == ["openai/a-head", "openai/pinned"], "the provider's name, any case")
        #expect(ids("anthropic") == ["anthropic/claude"])
        #expect(ids("a head") == ["openai/a-head"], "this phone's words for the id")
        #expect(ids("zzz").isEmpty)
        // The catalog's names are searched once the computer has given them.
        let answers = ["anthropic/claude": ModelNameAnswer(name: "Claude Opus 5.5", provider: "Anthropic", variant: nil)]
        #expect(ids("opus", answers) == ["anthropic/claude"])
        #expect(ids("opus").isEmpty)

        let picker = HeadModelPickerView(frame: CGRect(x: 0, y: 0, width: 380, height: 500))
        picker.configure(choices: choices, current: nil, names: [:])
        picker.searchField.text = "pin"
        picker.applyFilter()
        picker.layoutIfNeeded()
        #expect(picker.rows.map(\.choice.modelID) == ["openai/pinned"])
        #expect(picker.emptyLabel.isHidden)
        picker.searchField.text = "zzz"
        picker.applyFilter()
        picker.layoutIfNeeded()
        #expect(picker.rows.isEmpty)
        #expect(!picker.emptyLabel.isHidden)
    }

    /// The picker's "Model" title belongs to its back button, so a tap on
    /// the word goes back as a tap on the chevron does.
    @Test func tappingThePickersTitleGoesBack() throws {
        let picker = HeadModelPickerView(frame: CGRect(x: 0, y: 0, width: 380, height: 500))
        picker.layoutIfNeeded()
        var backs = 0
        picker.onBack = { backs += 1 }
        let title = try #require(picker.backButton.titleLabel)
        #expect(title.text == "Model")
        let point = title.convert(CGPoint(x: title.bounds.midX, y: title.bounds.midY), to: picker)
        let hit = picker.hitTest(point, with: nil)
        #expect(hit === picker.backButton || hit?.isDescendant(of: picker.backButton) == true)
        picker.backButton.sendActions(for: .touchUpInside)
        #expect(backs == 1)
    }

    /// Routing lists only the speeds the person's accounts can use, so the
    /// picker shows exactly those, in order, and nothing else. A model that
    /// runs only at standard speed shows no speed row at all.
    @Test func speedChipsAppearOnlyForListedTiers() throws {
        let withTiers = try #require(try HeadModelSamples.choices("with-tiers").models.first)
        let without = try #require(try HeadModelSamples.choices("without-tiers").models.first)
        #expect(HeadModelPresentation.tierChips(withTiers) == [.standard, .fast])
        #expect(HeadModelPresentation.listedTiers(without) == [.standard])
        #expect(HeadModelPresentation.tierChips(without).isEmpty, "standard alone is no choice")
        let ultra = HeadModelChoice(provider: "openai", model: "x", serviceTiers: ["ultrafast", "standard"])
        #expect(HeadModelPresentation.tierChips(ultra) == [.standard, .ultrafast])
        #expect(HeadModelPresentation.tierChips(HeadModelChoice(provider: "p", model: "m", serviceTiers: [])).isEmpty)

        #expect(HeadModelRowView(choice: withTiers, current: nil, answer: nil).shownTiers == ["Standard", "Fast"])
        #expect(HeadModelRowView(choice: without, current: nil, answer: nil).shownTiers.isEmpty)
        #expect(HeadModelRowView(choice: ultra, current: nil, answer: nil).shownTiers == ["Standard", "Ultrafast"])
        // A pick on a standard-only model still names its one speed.
        #expect(HeadModelPresentation.pick(without, current: nil).serviceTier == "standard")
    }

    @Test func theCurrentPickAndTheDefaultAreMarked() throws {
        let choice = try #require(try HeadModelSamples.choices("with-tiers").models.first)
        let current = HeadModelPick(provider: "openai", model: "a-head", variant: "medium", serviceTier: "fast")
        let row = HeadModelRowView(choice: choice, current: current, answer: nil)
        #expect(row.isCurrent)
        #expect(row.variantChips.map(\.title) == ["low", "medium", "high", "xhigh"])
        #expect(row.variantChips.filter(\.isSelectedChip).map(\.title) == ["medium"])
        #expect(row.variantChips.filter(\.isDefault).map(\.title) == ["high"])
        #expect(row.tierChips.filter(\.isSelectedChip).map(\.title) == ["Fast"])
        let other = HeadModelRowView(choice: choice, current: nil, answer: nil)
        #expect(other.variantChips.allSatisfy { !$0.isSelectedChip })
    }

    @Test func aPickKeepsWhatTheTapDidNotName() throws {
        let choices = try HeadModelSamples.choices("with-tiers").models
        let aHead = choices[0], pinned = choices[1]
        let current = HeadModelPick(provider: "openai", model: "a-head", variant: "medium", serviceTier: "fast")
        #expect(HeadModelPresentation.pick(aHead, variant: "xhigh", current: current)
            == HeadModelPick(provider: "openai", model: "a-head", variant: "xhigh", serviceTier: "fast"))
        #expect(HeadModelPresentation.pick(aHead, tier: "standard", current: current)
            == HeadModelPick(provider: "openai", model: "a-head", variant: "medium", serviceTier: "standard"))
        // Another model starts from its own default level and standard speed;
        // a model with no default level gets none invented.
        #expect(HeadModelPresentation.pick(pinned, current: current)
            == HeadModelPick(provider: "openai", model: "pinned", variant: nil, serviceTier: "standard"))
    }

    /// The picker opens scrolled to the current model, whose row is far down
    /// Broca's 25-model list, so it is in view near the top.
    @Test func thePickerOpensAtTheCurrentModel() throws {
        let (content, choices) = try CreaturePanelMock.content(for: .runner)
        let (page, composer) = Self.page()
        let presenter = CreaturePanelPresenter(page: page, composer: composer, content: content, choices: choices)
        presenter.open(animated: false)
        presenter.openPicker(animated: false)
        page.layoutIfNeeded()
        let scroll = presenter.picker.scrollView
        let rows = presenter.picker.rows
        let index = try #require(presenter.picker.currentIndex)
        let currentRow = try #require(rows.first { $0.isCurrent })
        #expect(currentRow.choice.modelID == "openai/gpt-6.1-sol")
        #expect(index > 10, "the current model starts below the fold")
        let row = currentRow.convert(currentRow.bounds, to: scroll)
        let visible = scroll.bounds.inset(by: scroll.adjustedContentInset)
        #expect(scroll.contentOffset.y > 0)
        #expect(visible.contains(row), "current row \(row) isn't in view \(visible)")
        #expect(row.minY - visible.minY < 40, "current row \(row) isn't near the top of \(visible)")
        presenter.close(animated: false)
    }

    @Test func pickingUpdatesTheTopRow() throws {
        let (content, choices) = try CreaturePanelMock.content(for: .runner)
        let (page, composer) = Self.page()
        let presenter = CreaturePanelPresenter(page: page, composer: composer, content: content, choices: choices)
        #expect(presenter.panel.shownModelLine == "GPT-6.1 Sol · xhigh · Fast")
        presenter.open(animated: false)
        presenter.openPicker(animated: false)
        #expect(presenter.state == .picker)
        // The current model's row shows its level and its speed selected.
        let sol = try #require(presenter.picker.rows.first { $0.choice.modelID == "openai/gpt-6.1-sol" })
        #expect(sol.isCurrent)
        #expect(sol.shownTiers == ["Standard", "Fast", "Ultrafast"])
        #expect(sol.tierChips.filter(\.isSelectedChip).map(\.title) == ["Fast"])
        #expect(sol.variantChips.filter(\.isSelectedChip).map(\.title) == ["xhigh"])
        // A level on the current model keeps its speed.
        let low = try #require(sol.variantChips.first { $0.title == "low" })
        low.sendActions(for: .touchUpInside)
        #expect(presenter.panel.shownModelLine == "GPT-6.1 Sol · low · Fast")
        // Another model starts at standard speed, which Broca lists alone for
        // it, so its row has no speed row.
        let opus = try Self.visibleRow("anthropic/claude-opus-5-5", in: presenter.picker)
        #expect(opus.tierChips.isEmpty, "standard alone shows no speed row")
        let high = try #require(opus.variantChips.first { $0.title == "high" })
        high.sendActions(for: .touchUpInside)
        #expect(presenter.panel.shownModelLine == "Claude Opus 5.5 · high")
        #expect(presenter.state == .picker, "a chip keeps the picker open")
        presenter.close(animated: false)
        #expect(presenter.state == .closed)
    }

    /// Prefrontal can report a speed the current list doesn't offer for the head's
    /// model, as when the accounts changed after the pick. The top row still
    /// says what prefrontal reports, and the picker shows that row's speeds as
    /// listed, with none of them selected.
    @Test func aSpeedTheListDoesNotOfferIsShownButNotSelected() throws {
        let broca = try HeadModelSamples.choices("broca-live-catalog").models
        let details = try RunnerHeadDetails.decode(HeadModelSamples.detailsReply("details-runner-head"))
        let current = try #require(details.runnerHeadModel)
        #expect(current.serviceTier == "fast")
        let opus = try #require(broca.first { $0.modelID == "anthropic/claude-opus-5-5" })
        #expect(!opus.serviceTiers.contains("fast"), "core's sample runs at a speed Broca doesn't list")

        let panel = CreaturePanelView()
        panel.configure(CreaturePanelContent(
            topRow: HeadModelPresentation.topRow(details, fallback: nil), pendingChange: false, context: .unmanaged))
        #expect(panel.shownModelLine == "Claude Opus 5.5 · medium · Fast", "the truth core reports")

        let row = HeadModelRowView(choice: opus, current: HeadModelPick(current), answer: nil)
        #expect(row.isCurrent)
        #expect(row.tierChips.isEmpty, "Broca lists standard alone, so no speed row")
        #expect(row.variantChips.filter(\.isSelectedChip).map(\.title) == ["medium"])

        // A listed choice of several speeds that leaves out the current one.
        let narrowed = HeadModelChoice(
            provider: "anthropic", model: "claude-opus-5-5", variants: ["medium"], serviceTiers: ["standard", "ultrafast"])
        let narrowedRow = HeadModelRowView(choice: narrowed, current: HeadModelPick(current), answer: nil)
        #expect(narrowedRow.shownTiers == ["Standard", "Ultrafast"], "as listed")
        #expect(narrowedRow.tierChips.allSatisfy { !$0.isSelectedChip }, "nothing selected in the speed row")
    }

    // MARK: - Captions

    /// Names the list shows twice get their provider, and per-token choices
    /// say so; a unique subscription model has no caption.
    @Test func captionsTellNamesakesAndPerTokenChoicesApart() throws {
        let broca = try HeadModelSamples.choices("broca-live-catalog").models
        func caption(_ id: String, _ answers: [String: ModelNameAnswer] = [:]) throws -> String? {
            let choice = try #require(broca.first { $0.modelID == id })
            return HeadModelPresentation.caption(for: choice, among: broca, answers: answers)
        }
        // The same name from two providers.
        #expect(try caption("openai/gpt-6.1-sol") == "OpenAI")
        #expect(try caption("opencode/gpt-6.1-sol") == "OpenCode · Pay per token")
        #expect(try caption("xai/grok-4.7") == "xAI")
        #expect(try caption("opencode/grok-4.7") == "OpenCode · Pay per token")
        // The computer's catalog name comes first, when it gives one.
        let named = ["openai/gpt-6.1-sol": ModelNameAnswer(name: "GPT-6.1 Sol", provider: "OpenAI Platform", variant: nil)]
        #expect(try caption("openai/gpt-6.1-sol", named) == "OpenAI Platform")
        // Per token, with a name of its own.
        #expect(try caption("deepseek/deepseek-flash") == "Pay per token")
        #expect(try caption("google/gemini-4-carbon") == "Pay per token")
        // Unique and on a subscription.
        #expect(try caption("anthropic/claude-opus-5-5") == nil)
        #expect(try caption("openai/gpt-6-luna") == nil)
    }

    /// Without a name from the computer, a provider reads as models.dev names
    /// it, from the table bundled with the logos at the same commit, and
    /// only a provider models.dev doesn't know falls back to its id.
    @Test func providerNamesFallBackToModelsDevThenTheID() {
        #expect(ProviderNames.sourceCommit == ProviderLogo.sourceCommit)
        #expect(HeadModelPresentation.captionProviderName("openai", answer: nil) == "OpenAI")
        #expect(HeadModelPresentation.captionProviderName("xai", answer: nil) == "xAI")
        #expect(HeadModelPresentation.captionProviderName("opencode", answer: nil) == "OpenCode")
        #expect(HeadModelPresentation.captionProviderName("deepseek", answer: nil) == "DeepSeek")
        let occipital = ModelNameAnswer(name: nil, provider: "OpenAI (work)", variant: nil)
        #expect(HeadModelPresentation.captionProviderName("openai", answer: occipital) == "OpenAI (work)")
        #expect(ProviderNames.byID["anthropic-platform"] == nil)
        #expect(HeadModelPresentation.captionProviderName("anthropic-platform", answer: nil) == "Anthropic-platform")
        // Search finds a provider by the name its caption shows.
        let choices = [HeadModelChoice(provider: "xai", model: "grok-4.7"), HeadModelChoice(provider: "openai", model: "x")]
        #expect(HeadModelPresentation.filter(choices, query: "xAI").map(\.provider) == ["xai"])
    }

    /// A row's height comes from its own content, with a fixed height for
    /// each caption state; a catalog name arriving later never changes it.
    @Test func rowHeightsAreFixedPerCaptionState() throws {
        let broca = try HeadModelSamples.choices("broca-live-catalog").models
        let sol = try #require(broca.first { $0.modelID == "opencode/gpt-6.1-sol" })
        func height(_ row: HeadModelRowView) -> CGFloat {
            row.systemLayoutSizeFitting(
                CGSize(width: 368, height: 0), withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel).height
        }
        let bare = height(HeadModelRowView(choice: sol, current: nil, answer: nil))
        let captioned = HeadModelRowView(choice: sol, current: nil, answer: nil, caption: "OpenCode · Pay per token")
        #expect(captioned.captionLabel.text == "OpenCode · Pay per token")
        #expect(abs(height(captioned) - (bare + CreaturePanelView.captionHeight + 1)) < 0.5)
        let longName = ModelNameAnswer(
            name: "GPT-6.1 Sol with a catalog name long enough to run past the row", provider: "OpenCode", variant: nil)
        #expect(height(HeadModelRowView(choice: sol, current: nil, answer: longName)) == bare,
                "the name stays one line")

        let picker = HeadModelPickerView(frame: CGRect(x: 0, y: 0, width: 382, height: 600))
        picker.configure(choices: broca, current: nil, names: [:])
        #expect(try Self.visibleRow("opencode/gpt-6.1-sol", in: picker).caption == "OpenCode · Pay per token")
        #expect(try Self.visibleRow("openai/gpt-6.1-sol", in: picker).caption == "OpenAI")
        #expect(try Self.visibleRow("anthropic/claude-opus-5-5", in: picker).caption == nil)
        // A search narrowing the list doesn't take the provider away.
        picker.searchField.text = "sol"
        picker.applyFilter()
        picker.scrollView.setContentOffset(.zero, animated: false)
        picker.layoutIfNeeded()
        #expect(picker.rows.map(\.caption) == ["OpenAI", "OpenCode · Pay per token"])
    }

    /// The panel's top row uses the same rule, as a second quiet line, only
    /// when the current choice needs it.
    @Test func theTopRowCaptionsOnlyWhenItMustAndKeepsItsRoom() throws {
        let panel = CreaturePanelView()
        panel.configure(try CreaturePanelMock.content(for: .pertoken).0)
        #expect(panel.shownModelLine == "GPT-6.1 Sol · high")
        #expect(panel.captionLabel.text == "OpenCode · Pay per token")
        #expect(panel.modelButton.accessibilityLabel == "GPT-6.1 Sol · high, OpenCode · Pay per token")

        // The model line never moves with the caption, and the card keeps
        // its height: the caption fits beside the creature.
        var content = try CreaturePanelMock.content(for: .runner).0
        func layout(_ caption: HeadModelPresentation.TopCaption) -> (line: CGRect, height: CGFloat, captioned: Bool) {
            content.modelCaption = caption
            let panel = CreaturePanelView(frame: CGRect(x: 0, y: 0, width: 382, height: 300))
            panel.configure(content)
            let height = panel.systemLayoutSizeFitting(
                CGSize(width: 382, height: 0), withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel).height
            panel.frame.size.height = height
            panel.layoutIfNeeded()
            return (panel.modelLabel.convert(panel.modelLabel.bounds, to: panel), height,
                    !panel.captionLabel.isHidden && panel.captionLabel.superview?.isHidden == false)
        }
        let none = layout(.none), pending = layout(.pending), text = layout(.text("OpenCode · Pay per token"))
        #expect(none.line == pending.line && pending.line == text.line, "the model line stays put")
        #expect(none.height == pending.height && pending.height == text.height)
        #expect(!none.captioned && pending.captioned && text.captioned)
        let unique = HeadModelPick(provider: "anthropic", model: "claude-opus-5-5", variant: "high")
        let broca = try HeadModelSamples.choices("broca-live-catalog").models
        #expect(HeadModelPresentation.topCaption(for: unique, choices: broca, answers: [:]) == .none)
        #expect(HeadModelPresentation.topCaption(for: unique, choices: nil, answers: [:]) == .pending)
    }

    // MARK: - Panel

    /// Magic Context's recorded long session (`token-breakdown-long.json`)
    /// replays through the transport and the read's decoder into the compact
    /// header and into Details' card, which say the same.
    @Test func theLongSessionReadsTheSameInTheHeaderAndChatDetails() async throws {
        let reply = try MagicContextReads.tokenBreakdown(
            MagicContextV10Samples.reply("token-breakdown-long.json", method: .sessionDataRead))
        let row = try #require(reply.row)
        #expect(row.isManaged)
        #expect(row.total == .init(tokens: 597_917, source: "provider"))
        #expect(row.contextWindow == .init(tokens: 872_000, source: "usage"))
        #expect(row.parts.count == 13)
        #expect(row.parts.filter(\.estimate).map(\.part) == ["tool_definitions", "tool_calls_results"])
        #expect(row.unattributed == 14_787)

        let summary = ContextHeaderSummary(row)
        #expect(summary.total == SessionDiagnosticsPresentation.tokens(597_917))
        #expect(summary.trailing == "of \(SessionDiagnosticsPresentation.tokens(872_000)) usable tokens")
        #expect(summary.percent == SessionDiagnosticsPresentation.percent(597_917.0 / 872_000.0))
        #expect(summary.notes.contains("≈ marks Context and Memory Manager's estimates"))
        #expect(summary.notes.contains("As of \(SessionDiagnosticsPresentation.time(ms: 1_794_677_676_708))"))
        #expect(summary.segments.filter { $0.tokens > 0 }.count == 11, "ten counted parts and the unattributed share")

        // The compact header, as the creature panel draws it.
        let header = CompactContextHeaderView()
        header.configure(.managed(row))
        #expect(header.summary == summary)
        #expect([header.totalLabel.text, header.trailingLabel.text, header.percentLabel.text, header.notesLabel.text]
            == [summary.total, summary.trailing, summary.percent, summary.notes])

        // Details' card, on screen, says the same words.
        let host = ChatSideCardTestHost(SessionContextCard(breakdown: .managed(row), providerTotal: nil))
        let mounted = try await MountedWindow(host, width: 390, height: 1_200)
        defer { mounted.close() }
        let window = mounted.window
        try #require(await WatchTestSupport.eventually {
            Self.accessibleText(in: window).contains(summary.trailing)
        })
        let text = Self.accessibleText(in: window)
        for words in [summary.total, summary.trailing, try #require(summary.percent), summary.notes] {
            #expect(text.contains(words), "Details doesn't say \(words): \(text)")
        }
    }

    private static func accessibleText(in view: UIView) -> String {
        view.layoutIfNeeded()
        func labels(_ element: NSObject) -> [String] {
            if let view = element as? UIView, view.isHidden || view.alpha < 0.01 { return [] }
            var result = element.accessibilityLabel.map { [$0] } ?? []
            if let view = element as? UIView { result += view.subviews.flatMap(labels) }
            let count = element.accessibilityElementCount()
            if count > 0 && count < 1_000 {
                for index in 0..<count {
                    if let child = element.accessibilityElement(at: index) as? NSObject { result += labels(child) }
                }
            }
            return result
        }
        return labels(view).joined(separator: "\n")
    }

    @Test func theModelLineWordsTheVariantAndANonStandardSpeed() {
        let pick = HeadModelPick(provider: "anthropic", model: "claude-opus-5-5", variant: "high", serviceTier: "standard")
        #expect(HeadModelPresentation.modelLine(pick, answer: nil) == "Claude Opus 5.5 · high")
        var fast = pick
        fast.serviceTier = "ultrafast"
        #expect(HeadModelPresentation.modelLine(fast, answer: nil) == "Claude Opus 5.5 · high · Ultrafast")
        let named = ModelNameAnswer(name: "Claude Opus 5.5 (latest)", provider: "Anthropic", variant: nil)
        #expect(HeadModelPresentation.modelLine(fast, answer: named) == "Claude Opus 5.5 (latest) · high · Ultrafast")
    }

    /// A model the catalog can't name shows its exact id, not words formed
    /// from it: with no answer yet the panel forms words so the line never
    /// waits empty, but an answer with no name is the catalog saying it has
    /// no name, and the phone doesn't guess one the desktop doesn't make.
    @Test func anAnswerWithNoNameShowsTheExactID() {
        let pick = HeadModelPick(provider: "anthropic", model: "claude-opus-5-5", variant: "high", serviceTier: "standard")
        let empty = ModelNameAnswer(name: nil, provider: nil, variant: nil)
        #expect(HeadModelPresentation.modelName(provider: pick.provider, model: pick.model, answer: nil) == "Claude Opus 5.5")
        #expect(HeadModelPresentation.modelName(provider: pick.provider, model: pick.model, answer: empty)
            == "anthropic/claude-opus-5-5")
        #expect(HeadModelPresentation.modelLine(pick, answer: empty) == "anthropic/claude-opus-5-5 · high")
        let panel = CreaturePanelView()
        panel.configure(CreaturePanelContent(
            topRow: .switchable(pick), pendingChange: false, context: .unmanaged, names: [pick.modelID: empty]))
        #expect(panel.shownModelLine == "anthropic/claude-opus-5-5 · high")
    }

    @Test func modelNamesBeforeTheCatalogAnswersUseTheLastIDPart() {
        #expect(HeadModelPresentation.modelName(
            provider: "cloudflare", model: "@cf/meta/llama-3.1-8b-instruct", answer: nil
        ) == "Llama 3.1 8b Instruct")
        #expect(HeadModelPresentation.modelName(
            provider: "fireworks", model: "accounts/fireworks/models/deepseek-v3", answer: nil
        ) == "Deepseek V3")
    }

    /// The open panel has no send button: sending stays on the message bar.
    /// The four tiles share the card's width evenly, inset alike on both
    /// sides; a tile the chat can't use is
    /// left out and the rest share the width.
    @Test func theTilesShareThePanelsFullWidth() throws {
        #expect(CreaturePanelTile.allCases.map(\.title) == ["Photo", "Camera", "File", "Draw"])
        for tiles: [CreaturePanelTile] in [[.photo, .camera, .file, .draw], [.photo, .file, .draw]] {
            let panel = CreaturePanelView(frame: CGRect(x: 0, y: 0, width: 382, height: 260))
            var content = try CreaturePanelMock.content(for: .runner).0
            content.tiles = tiles
            panel.configure(content)
            panel.layoutIfNeeded()
            #expect(Self.button(in: panel, id: "creature-panel-send") == nil)
            #expect(!Self.subviews(of: panel).contains { $0.accessibilityLabel == "Send message" })
            let frames = tiles.compactMap { panel.tileButtons[$0] }
                .map { $0.convert($0.bounds, to: panel) }
            #expect(frames.count == tiles.count)
            #expect(CreaturePanelTile.allCases.filter { !tiles.contains($0) }
                .allSatisfy { panel.tileButtons[$0]?.superview == nil })
            let widths = Set(frames.map { ($0.width * 2).rounded() / 2 })
            #expect(widths.count == 1, "equal tiles: \(frames)")
            let inset = CreaturePanelView.cornerInset
            #expect(abs((frames.first?.minX ?? 0) - inset) < 0.5)
            #expect(abs((frames.last?.maxX ?? 0) - (382 - inset)) < 0.5, "the last tile reaches the card's edge")
        }
    }

    /// On a phone without a camera the Camera tile isn't in the panel at
    /// all, so VoiceOver can't reach it; offered again, it returns in place.
    @Test func aTileTheChatCannotUseIsNotInTheViewHierarchy() throws {
        let panel = CreaturePanelView(frame: CGRect(x: 0, y: 0, width: 382, height: 260))
        var content = try CreaturePanelMock.content(for: .runner).0
        content.tiles = [.photo, .file]
        panel.configure(content)
        panel.layoutIfNeeded()
        let labels = Self.subviews(of: panel).filter { $0.isAccessibilityElement }.compactMap(\.accessibilityLabel)
        #expect(!labels.contains("Camera"), "\(labels)")
        #expect(labels.contains("Photo") && labels.contains("File"))
        #expect(panel.tileButtons[.camera]?.superview == nil)

        content.tiles = CreaturePanelTile.allCases
        panel.configure(content)
        panel.layoutIfNeeded()
        let order = Self.subviews(of: panel).compactMap { $0 as? CreaturePanelTileControl }.map(\.tile)
        #expect(order == [.photo, .camera, .file, .draw])
    }

    /// Without a breakdown Magic Context measured, the context section is
    /// left out and the panel is shorter.
    @Test func thePanelWithoutContextShrinksToFit() throws {
        var content = try CreaturePanelMock.content(for: .runner).0
        func height(_ content: CreaturePanelContent) -> CGFloat {
            let panel = CreaturePanelView()
            panel.configure(content)
            return panel.systemLayoutSizeFitting(
                CGSize(width: 382, height: 0), withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel).height
        }
        let measured = height(content)
        for breakdown: SessionContextReads.Breakdown in [.unmanaged, .loading, .failed, .unavailable(code: nil)] {
            content.context = breakdown
            let panel = CreaturePanelView()
            panel.configure(content)
            #expect(panel.contextHeader.isHidden, "\(breakdown)")
            #expect(height(content) < measured - 40, "\(breakdown): the panel keeps the context's room")
        }
    }

    private static func subviews(of view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap(subviews(of:))
    }

    @Test func theBadgeOpensContextAndClearsWithTheChatHead() async throws {
        let url = HeadModelSamples.fixtures.appendingPathComponent("phone-reader-fallback-round-v2/02-details-idle-round.json")
        let reply = try FedManagementClient.decodeReply(body: Data(contentsOf: url), method: FedOperation.sessionDetails.rawValue)
        let (chat, mounted) = try await Self.chat(client: ChatListHost(chat: Self.computer(of: reply), other: DefaultEffortClient()), isRead: true)
        defer { mounted.close() }
        let window = mounted.window
        var opened = 0
        chat.openAgentContext = { opened += 1 }
        try #require(await ChatScreenSupport.eventually { chat.fallbackBadge != nil })
        let badge = try #require(chat.fallbackBadge)
        window.layoutIfNeeded()
        #expect(badge.accessibilityLabel == "Claude Opus 4.8, Fallback")
        #expect(badge.accessibilityTraits.contains(.button))
        let frame = badge.convert(badge.bounds, to: window)
        #expect(window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil) === badge)
        #expect(badge.point(inside: CGPoint(x: badge.bounds.midX, y: badge.bounds.midY + 21), with: nil))
        let hint = try #require(chat.collectionController.timeReveal.makeHint?())
        hint.show(progress: 1, armed: true)
        window.layoutIfNeeded()
        #expect(hint.frame.minY >= badge.frame.maxY)
        let topWithBadge = hint.frame.minY
        badge.sendActions(for: .touchUpInside)
        #expect(opened == 1)
        #expect(badge.accessibilityActivate())
        #expect(opened == 2)
        let state = try #require(chat.routeLifetime?.readPresentation)
        state.acceptHead(nil)
        try #require(await WatchTestSupport.eventually { chat.fallbackBadge == nil })
        #expect(badge.superview == nil && !badge.accessibilityActivate())
        window.layoutIfNeeded()
        #expect(hint.frame.minY < topWithBadge)
        #expect(opened == 2)
    }

    @Test func aTemporaryAnswerKeepsThePickerAndPendingChange() throws {
        let panel = CreaturePanelView()
        var content = try CreaturePanelMock.content(for: .pending).0
        panel.configure(content)
        let picked = try #require(panel.modelLabel.text)
        content.fallbackLine = "Claude Opus 4.8 is answering for now"
        panel.configure(content)
        #expect(panel.modelLabel.text == picked)
        #expect(panel.fallbackLabel.text == content.fallbackLine && !panel.fallbackLabel.isHidden)
        #expect(panel.modelButton.accessibilityLabel?.contains("Claude Opus 4.8 is answering for now") == true)
        #expect(panel.pendingLabel.text == "Applies from the next message" && !panel.pendingLabel.isHidden)
        let width: CGFloat = 306
        let size = panel.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                                verticalFittingPriority: .fittingSizeLevel)
        panel.frame = CGRect(origin: .zero, size: size)
        panel.layoutIfNeeded()
        #expect(panel.fallbackLabel.convert(panel.fallbackLabel.bounds, to: panel).maxY <= panel.pendingLabel.frame.minY)
        content.fallbackLine = nil
        panel.configure(content)
        #expect(panel.fallbackLabel.isHidden)
        #expect(panel.modelButton.accessibilityLabel?.contains("answering for now") == false)
    }

    @Test(arguments: [false, true])
    func aNewPlanDoesNotCoverTheTemporaryModelOrPendingNote(pending: Bool) throws {
        let panel = CreaturePanelView()
        var content = try CreaturePanelMock.content(for: .runner).0
        content.pendingChange = pending
        content.note = nil
        content.fallbackLine = "Claude Opus 4.8 is answering for now because Claude Opus 5.5 could not answer."
        content.nextPlan = "Waiting"
        panel.configure(content)
        let size = panel.systemLayoutSizeFitting(CGSize(width: 300, height: 0), withHorizontalFittingPriority: .required,
                                                verticalFittingPriority: .fittingSizeLevel)
        panel.frame = CGRect(origin: .zero, size: size)
        panel.layoutIfNeeded()
        let fallback = panel.fallbackLabel.convert(panel.fallbackLabel.bounds, to: panel)
        let row = panel.nextPlanRow
        try #require(!row.isHidden && !panel.fallbackLabel.isHidden)
        #expect(fallback.height > panel.fallbackLabel.font.lineHeight)
        #expect(panel.pendingLabel.isHidden == !pending)
        #expect(row.frame.minY >= fallback.maxY)
        if pending { #expect(row.frame.minY >= panel.pendingLabel.frame.maxY) }
        #expect(panel.bounds.contains(row.frame) && row.bounds.height == 44)
    }

    @Test func aPendingChangeShowsTheQuietLine() throws {
        let panel = CreaturePanelView()
        panel.configure(try CreaturePanelMock.content(for: .pending).0)
        #expect(!panel.pendingLabel.isHidden)
        #expect(panel.pendingLabel.text == "Applies from the next message")
        panel.configure(try CreaturePanelMock.content(for: .runner).0)
        #expect(panel.pendingLabel.isHidden)
    }

    @Test func logoLookupFallsBackToTheLetterMark() {
        guard case .logo = ProviderLogo.lookup("anthropic") else {
            Issue.record("anthropic's logo isn't bundled")
            return
        }
        guard case let .logo(image) = ProviderLogo.lookup("openai") else {
            Issue.record("openai's logo isn't bundled")
            return
        }
        #expect(image.renderingMode == .alwaysTemplate, "drawn in the text colour")
        // models.dev has no logo for sakana at the commit the logos were
        // copied from (`ProviderLogo.sourceCommit`); the API-key account ids
        // draw their vendor's logo (see `ProviderLogoTests`).
        #expect(ProviderLogo.lookup("sakana") == .letter("S"))
        #expect(ProviderLogo.lookup("") == .letter("?"))
        #expect(ProviderLogo.lookup("-1x") == .letter("1"))

        let view = ProviderLogoView(side: 16)
        view.show(provider: "upstage")
        #expect(view.shown == .letter("U"))
    }

    /// The compact header and the Details card say and split the same
    /// breakdown the same way: both draw `ContextHeaderSummary`.
    @Test func theCompactHeaderAndTheCardShareOneSummary() throws {
        let row = try #require(try MagicContextReads.tokenBreakdown(
            MagicContextV10Samples.reply("token-breakdown.json", method: .sessionDataRead)).row)
        let context = SessionContextReads.Breakdown.managed(row)
        let summary = ContextHeaderSummary(row)
        #expect(summary.total == "80")
        #expect(summary.trailing == "of 99k usable tokens")
        #expect(summary.notes.hasPrefix("As of "))
        #expect(summary.segments.last?.part == nil, "the unattributed share closes the bar")
        #expect(summary.segments.dropLast().map(\.part) == row.parts.filter { ($0.tokens ?? 0) > 0 }.map(\.part))

        let header = CompactContextHeaderView()
        header.configure(context)
        #expect(header.summary == summary)
        #expect(header.totalLabel.text == summary.total)
        #expect(header.trailingLabel.text == summary.trailing)
        #expect(header.percentLabel.text == summary.percent)
        #expect(header.notesLabel.text == summary.notes)
        #expect(header.bar.segments == summary.segments)

        // The card's own helpers come from the same place.
        let window = SessionDiagnosticsPresentation.window(row)
        #expect(SessionContextCard.notes(row, window: window, estimate: false) == summary.notes)
        for segment in summary.segments {
            if let part = segment.part {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let traits = UITraitCollection(userInterfaceStyle: style)
                    #expect(SessionContextCard.color(for: part).resolvedColor(with: traits) == segment.tone.uiColor.resolvedColor(with: traits))
                }
            }
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            #expect(SessionContextCard.unattributedColor.resolvedColor(with: traits) == ContextTone.unattributed.uiColor.resolvedColor(with: traits))
        }

        // The bar's stretches are each segment's share of the width, less the gap.
        let frames = ContextBarView.frames(for: summary.segments, in: CGRect(x: 0, y: 0, width: 300, height: 8))
        for (frame, segment) in zip(frames, summary.segments) {
            #expect(abs(frame.width - max(0, CGFloat(segment.fraction) * 300 - ContextBarView.gap)) < 0.001)
        }

        header.configure(.unmanaged)
        #expect(header.summary == nil)
        #expect(header.notesLabel.text == ContextHeaderSummary.unmanagedLine)
        #expect(header.bar.isHidden)
    }

    // MARK: - Message bar

    /// With the panel offered, a tap on the creature opens it instead of the
    /// Photos and Files menu; without, the menu stays.
    @Test func theCreatureOpensThePanelInsteadOfTheMenu() throws {
        let field = ComposerTextField()
        let bar = ScreenComposerContainer(field: field)
        bar.setLeadingAvatar(UIImage(systemName: "circle.fill"))
        bar.setChrome(attachOffered: true, attachEnabled: true, attachmentSources: .photosAndFiles,
                      hasSendControl: true, isSending: false, attachments: [])
        let button = try #require(Self.button(in: bar, id: "message-composer-attach"))
        #expect(button.showsMenuAsPrimaryAction, "the menu, while no panel is offered")
        var taps = 0
        bar.onCreatureTap = { taps += 1 }
        #expect(!button.showsMenuAsPrimaryAction)
        #expect(button.menu == nil)
        button.sendActions(for: .touchUpInside)
        #expect(taps == 1)
        bar.onCreatureTap = nil
        #expect(button.showsMenuAsPrimaryAction)
    }

    @Test func openingAndClosingRestoresTheBar() async throws {
        let (content, choices) = try CreaturePanelMock.content(for: .runner)
        let (page, composer) = Self.page()
        let presenter = CreaturePanelPresenter(page: page, composer: composer, content: content, choices: choices)
        presenter.open(animated: false)
        #expect(presenter.state == .panel)
        #expect(composer.alpha == 0)
        #expect(presenter.shell.superview === page)
        page.layoutIfNeeded()
        // The card stands on the bar's capsule bottom.
        let capsule = composer.capsuleFrame(in: page)
        #expect(abs(presenter.shell.frame.maxY - capsule.maxY) < 0.5)
        presenter.catcher.sendActions(for: .touchUpInside)
        #expect(presenter.state == .closed)
        // The tap outside closes with the reverse animation.
        try await Task.sleep(for: .seconds(CreaturePanelPresenter.duration + 0.4))
        #expect(composer.alpha == 1)
        #expect(presenter.shell.superview == nil)
    }

    /// The panel closes as quickly as it opens: the card lands
    /// and the bar is back within a quarter second.
    @Test func closingTakesAsLongAsOpeningLooks() throws {
        let (content, choices) = try CreaturePanelMock.content(for: .runner)
        let (page, composer) = Self.page()
        let presenter = CreaturePanelPresenter(page: page, composer: composer, content: content, choices: choices)
        presenter.open(animated: false)
        page.layoutIfNeeded()
        presenter.close(animated: true)
        let now = CACurrentMediaTime()
        let animations = [presenter.shell.layer, composer.layer].flatMap { layer in
            (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) }
        }
        try #require(!animations.isEmpty)
        for animation in animations {
            let start = animation.beginTime > 0 ? animation.beginTime - now : 0
            #expect(start + animation.duration <= 0.25 + 0.02,
                    "an animation ends \(start + animation.duration) s after the tap")
        }
    }

    @Test func closingCardLandsOnTheCapsuleWithoutCoveringTheCreature() throws {
        let (content, choices) = try CreaturePanelMock.content(for: .runner)
        let (page, composer) = Self.page()
        let presenter = CreaturePanelPresenter(page: page, composer: composer, content: content, choices: choices)
        presenter.open(animated: false)
        let capsule = composer.capsuleFrame(in: page)
        let creature = composer.leadingControlFrame(in: page)
        #expect(!capsule.isEmpty && !creature.isEmpty)

        presenter.close(animated: true)

        // UIKit has set the final layout, but the card remains installed while it moves.
        #expect(presenter.shell.superview === page)
        #expect(presenter.shell.frame == capsule)
        #expect(!presenter.shell.frame.intersects(creature))
    }

    /// A chat's first creature panel lays its card out with the context
    /// section the chat's opening read found, so the creature flies straight
    /// to its corner. Before, the card opened without the section, the
    /// creature landed short, and the panel's own read moved the corner up
    /// under it once per agent.
    @Test func theFirstOpeningLandsTheCreatureWhereItStays() async throws {
        let client = ContextGateClient(breakdown: try MagicContextV10Samples.reply(
            "token-breakdown-long.json", method: .sessionDataRead))
        client.open()
        let (controller, mounted) = try await Self.chat(client: client)
        defer { mounted.close() }
        for _ in 0..<500 where controller.searchAvailability.managed == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.searchAvailability.managed == true, "the chat's opening read answered")
        let page = try #require(controller.view)
        let button = try #require(Self.button(in: page, id: "message-composer-attach"))
        button.sendActions(for: .touchUpInside)
        let flying = try #require(Self.view(in: page, id: "creature-panel-flying-creature"))
        let landing = flying.frame
        // The panel's own read answers and the opening finishes.
        try await Task.sleep(for: .seconds(CreaturePanelPresenter.duration + 0.4))
        page.layoutIfNeeded()
        let context = try #require(Self.view(in: page, id: "creature-panel-context"))
        #expect(!context.isHidden, "the card shows the context section")
        let slot = try #require(Self.view(in: page, id: "creature-panel-creature"))
        let corner = slot.convert(slot.bounds, to: page)
        #expect(abs(corner.minY - landing.minY) < 0.5 && abs(corner.minX - landing.minX) < 0.5,
                "the creature flew to \(landing) but its corner is at \(corner)")
    }

    /// A tap on the context section closes the panel and opens Details.
    /// VoiceOver reads the section as a button.
    @Test func theContextSectionOpensChatDetails() async throws {
        let page = try await Self.openPanelWithContext(opensDetails: true)
        defer { page.close() }
        let context = try #require(Self.view(in: page.view, id: "creature-panel-context"))
        #expect(context.accessibilityTraits.contains(.button))
        let label = context.accessibilityLabel ?? ""
        #expect(label.contains("k of ") && label.contains("usable tokens"), "the total reads as one phrase: \(label)")
        #expect(context.accessibilityActivate())
        #expect(page.opened == 1)
        #expect(page.controller.creaturePanel?.state == .closed)
    }

    /// A chat with nowhere to show its details leaves the section a picture.
    @Test func withoutChatDetailsTheContextSectionStaysPlain() async throws {
        let page = try await Self.openPanelWithContext(opensDetails: false)
        defer { page.close() }
        let context = try #require(Self.view(in: page.view, id: "creature-panel-context"))
        #expect(!context.accessibilityTraits.contains(.button))
        #expect(!context.accessibilityActivate())
        #expect(page.controller.creaturePanel?.state == .panel)
    }

    /// A context section that arrives while the creature is still flying
    /// grows the card, and the creature is sent on to the corner's new place
    /// rather than landing short.
    @Test func aContextArrivingMidFlightSendsTheCreatureOnToItsCorner() async throws {
        let client = ContextGateClient(breakdown: try MagicContextV10Samples.reply(
            "token-breakdown-long.json", method: .sessionDataRead))
        let (controller, mounted) = try await Self.chat(client: client)
        defer { mounted.close() }
        let page = try #require(controller.view)
        let button = try #require(Self.button(in: page, id: "message-composer-attach"))
        button.sendActions(for: .touchUpInside)
        let flying = try #require(Self.view(in: page, id: "creature-panel-flying-creature"))
        let short = flying.frame
        let context = try #require(Self.view(in: page, id: "creature-panel-context"))
        #expect(context.isHidden, "no context is known when the card opens")
        client.open()
        for _ in 0..<500 where context.isHidden {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(!context.isHidden)
        page.layoutIfNeeded()
        let slot = try #require(Self.view(in: page, id: "creature-panel-creature"))
        let corner = slot.convert(slot.bounds, to: page)
        #expect(corner.minY < short.minY - 1, "the section raised the creature's corner")
        #expect(flying.superview != nil, "still flying when the section arrived")
        #expect(abs(flying.frame.minY - corner.minY) < 0.5, "the flight goes on to \(corner), not \(flying.frame)")
    }

    // MARK: - Helpers

    @MainActor private final class OpenPanel {
        let controller: AlfonChatViewController
        let mounted: MountedWindow
        var opened = 0
        var view: UIView { controller.view }
        init(controller: AlfonChatViewController, mounted: MountedWindow) {
            self.controller = controller
            self.mounted = mounted
        }
        func close() {
            mounted.close()
        }
    }

    /// A chat whose creature panel is open with its context section shown,
    /// with Details counted as opened when `opensDetails`.
    private static func openPanelWithContext(opensDetails: Bool) async throws -> OpenPanel {
        let client = ContextGateClient(breakdown: try MagicContextV10Samples.reply(
            "token-breakdown-long.json", method: .sessionDataRead))
        client.open()
        let (controller, mounted) = try await chat(client: client)
        let page = OpenPanel(controller: controller, mounted: mounted)
        do {
            if opensDetails { controller.openAgentContext = { [weak page] in page?.opened += 1 } }
            let button = try #require(Self.button(in: page.view, id: "message-composer-attach"))
            button.sendActions(for: .touchUpInside)
            let context = try #require(Self.view(in: page.view, id: "creature-panel-context"))
            for _ in 0..<500 where context.isHidden || controller.creaturePanel?.state != .panel {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!context.isHidden && controller.creaturePanel?.state == .panel)
            return page
        } catch {
            page.close()
            throw error
        }
    }

    /// A chat page with its creature panel offered, in a window. Its messages
    /// are only read with `isRead`.
    private static func chat(client: any ManagementClient, isRead: Bool = false) async throws -> (AlfonChatViewController, MountedWindow) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("creature-panel-\(UUID().uuidString)")
        let controller = AlfonChatViewController(
            agentLabel: "Alfonso", session: "creature-panel-\(UUID().uuidString)", sender: ReadOnlyChatSender(),
            client: client, harness: "opencode2", levelWiring: .fixture(),
            store: SentMessageStore(directory: directory.appendingPathComponent("sent")),
            outbox: MessageOutbox(retryInterval: .seconds(3_600)),
            copies: ChatListCopies(directory: directory.appendingPathComponent("conversation")),
            isForeground: { isRead }, sessionRunner: "pi")
        controller.loadViewIfNeeded()
        controller.composerIdentityAvatar = UIImage(systemName: "circle.fill")
        controller.creaturePanelAgentID = "creature-panel-agent"
        let mounted = try await MountedWindow(controller, width: 402, height: 874)
        return (controller, mounted)
    }

    @MainActor private final class MountedWindow {
        let window: UIWindow
        private weak var previous: UIWindow?

        init(_ root: UIViewController, width: CGFloat, height: CGFloat) async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.keyWindow
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            do {
                try await AppearanceProbe().show(root, in: window)
            } catch {
                close()
                throw error
            }
        }

        func close() {
            window.isHidden = true
            previous?.makeKey()
        }
    }

    private static func view(in view: UIView, id: String) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for subview in view.subviews {
            if let found = self.view(in: subview, id: id) { return found }
        }
        return nil
    }

    private static func visibleRow(_ id: String, in picker: HeadModelPickerView) throws -> HeadModelRowView {
        picker.layoutIfNeeded()
        let index = try #require(picker.shownChoices.firstIndex { $0.modelID == id })
        picker.scrollView.scrollToItem(at: IndexPath(item: index, section: 0), at: .top, animated: false)
        picker.scrollView.layoutIfNeeded()
        return try #require(picker.rows.first { $0.choice.modelID == id })
    }

    private static func page() -> (UIView, ScreenComposerContainer) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        let page = controller.view!
        let composer = ScreenComposerContainer(field: ComposerTextField())
        composer.setLeadingAvatar(UIImage(systemName: "circle.fill"))
        composer.setChrome(attachOffered: true, attachEnabled: true, attachmentSources: .photosAndFiles,
                           hasSendControl: true, isSending: false, attachments: [])
        _ = ComposerPagePlacement.install(composer, in: page, height: composer.requiredHeight)
        page.layoutIfNeeded()
        retained.append(window)
        return (page, composer)
    }

    private static var retained: [UIWindow] = []

    private static func button(in view: UIView, id: String) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityIdentifier == id { return button }
        for subview in view.subviews {
            if let found = button(in: subview, id: id) { return found }
        }
        return nil
    }
}

private actor DefaultEffortClient: ManagementClient {
    let details = Data("""
        {"runnerModule":"broca","runnerHeadModel":{"provider":"anthropic","model":"claude-opus-5-5"}}
        """.utf8)
    private(set) var pickedModels: [[String: String]] = []

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentDetails.rawValue: return details
        case FedOperation.routeHeadChoices.rawValue:
            // The offered model's routing row names no default. A plain tap
            // must not borrow xhigh from the panel's display label.
            return Data("""
                {"catalog_version":"1","runner_module":"broca","models":[
                    {"provider":"anthropic","model":"claude-opus-5-5","billing":"subscription",
                     "variants":["high","xhigh"],"service_tiers":["standard"]}
                ]}
                """.utf8)
        case FedOperation.runnerHeadSetModel.rawValue:
            let model = try #require(params["model"] as? [String: String])
            pickedModels.append(model)
            return Data("""
                {"agent_id":"creature-panel-agent","changed":false,
                 "model":{"provider":"anthropic","model":"claude-opus-5-5"}}
                """.utf8)
        default: throw ManagementCallError(message: "\(method) is not part of this test")
        }
    }
}

/// Answers Magic Context's breakdown read once the test opens its gate, and
/// refuses every other read at once.
private final class ContextGateClient: ManagementClient, @unchecked Sendable {
    private let breakdown: Data
    private let lock = NSLock()
    private var isOpen = false

    init(breakdown: Data) { self.breakdown = breakdown }

    func open() { lock.withLock { isOpen = true } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.sessionDataRead.rawValue else {
            throw ManagementCallError(message: "\(method) is not part of this test")
        }
        while !lock.withLock({ isOpen }) { try await Task.sleep(for: .milliseconds(2)) }
        return breakdown
    }
}
