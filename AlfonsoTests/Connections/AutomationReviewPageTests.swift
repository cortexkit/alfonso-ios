import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The choice about a computer's automations after it was brought back. A run with `TEST_RUNNER_MOCK_RENDER_DIR` keeps the pictures.
@MainActor @Suite(.serialized)
struct AutomationReviewPageTests {
    private static func review(changed: String? = nil, canGoOn: Int = 5, working: AutomationReviewRules.Choice? = nil,
                               detail: AutomationReview.Part? = nil) -> AutomationReview {
        func button(_ title: String, _ choice: AutomationReviewRules.Choice, isPrimary: Bool) -> AutomationReview.Button {
            .init(title: title, key: 1, choice: choice, isPrimary: isPrimary, isWorking: choice == working)
        }
        let pages: [AutomationReview.Part: AutomationReview.Detail] = [
            .canGoOn: .init(part: .canGoOn, lead: "Off since studio was brought back. They go on from now when you switch them back on.", count: canGoOn),
            .toCheck: .init(part: .toCheck, lead: "They were due before studio was brought back. They don't come again by themselves.", reminders: [
                .init(agentID: nil, title: "Reminder for Juniper · 24 Dec at 18:00", note: "Ask the printer whether the handout is ready.",
                      outcome: "The backup shows no start. The old computer may have sent it later."),
                .init(agentID: nil, title: "Reminder for Tally · 24 Dec at 09:00", note: nil,
                      outcome: "It started, but the backup has no result. You may already have received it."),
            ], incomplete: "This list isn't complete."),
        ]
        let card = AutomationReview.Card(heading: "studio was brought back",
            lead: "Its automations are off. Choose whether to switch them back on.",
            canGoOn: canGoOn == 0 ? nil : .init(title: "Automations that can go on", count: canGoOn, key: 1),
            toCheck: .init(title: "Reminders to check", count: 2, key: 1),
            buttons: canGoOn == 0 ? [button("Done", .keepAllOff, isPrimary: true)]
                : [button("Switch \(canGoOn) back on", .switchBackOn, isPrimary: true), button("Keep all off", .keepAllOff, isPrimary: false)],
            canPress: working == nil,
            footnote: "If you switch them back on, they resume from now. Missed runs aren't repeated. You can also switch them on one at a time later.",
            detail: detail.flatMap { pages[$0] })
        return AutomationReview(computerID: "studio", card: card,
                                notice: changed.map { .init(text: $0, isCaution: true, checkAgain: nil) })
    }

    private func model(_ reviews: AutomationReviews) async -> FlowsModel {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("tidy", title: "Tidy Juniper's board"),
                                                    FlowComputer.flow("broken", title: "The sign shop's issues")]))
        let model = FlowsModel(computers: [.init(id: "studio", name: "studio", client: computer)], reviews: reviews)
        await model.refresh()
        return model
    }

    private func all<V: UIView>(_ view: UIView) -> [V] { view.subviews.flatMap { (($0 as? V).map { [$0] } ?? []) + all($0) } }

    @Test(arguments: ["open", "changed", "reminders-only", "unsure", "recorded", "can-go-on", "to-check"], [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func everyMomentIsDrawnInFull(_ moment: String, category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("automation-review")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let review = switch moment {
        case "changed": Self.review(changed: "This has changed since you looked. Check it again.", canGoOn: 4)
        case "reminders-only": Self.review(canGoOn: 0)
        case "unsure": AutomationReview(computerID: "studio", card: Self.review(working: .switchBackOn).card,
                                        notice: .init(text: "Couldn't confirm which choice was recorded.", isCaution: true, checkAgain: "Check again"))
        case "recorded": AutomationReview(computerID: "studio", card: nil,
                                          notice: .init(text: "Choice recorded: Keep all off.", isCaution: false, checkAgain: nil))
        case "can-go-on": Self.review(detail: .canGoOn)
        case "to-check": Self.review(detail: .toCheck)
        default: Self.review()
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let reviews = AutomationReviews()
            reviews.show(review, held: ["tidy": .init(canGoOn: true, label: "Off since studio was brought back", reason: nil)], on: "studio")
            let model = await model(reviews)
            let page: MenuScrollPage
            switch moment {
            case "can-go-on", "to-check":
                let browser = FlowBrowserData(model: model, catalog: FlowCatalog(), zoneID: { "Europe/Madrid" }, agentName: { _ in nil },
                                              personaName: { $0 }, avatar: { _ in nil })
                page = AutomationReviewPage(moment == "to-check" ? .toCheck : .canGoOn, title: "Reminders to check", browser: browser, clock: MenuPageClock(),
                                            review: { reviews.open["studio"] }) {
                    browser.locatedFlows(unfiltered: true).filter { $0.held?.canGoOn == true }
                } notListed: { $0 < $1 ? "Only \($0) of \($1) can be shown here. The button switches all \($1) back on." : nil }
            default: page = FlowsPage(model: model, sceneState: .foregroundInactive)
            }
            let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(page, in: window)
            let labels = (all(page.scroll) as [UILabel]).filter { !$0.isHidden && $0.text?.isEmpty == false }
            // The bar's title gets smaller instead of being cut.
            for label in labels where !label.adjustsFontSizeToFitWidth {
                let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                #expect(needed.height <= label.bounds.height + 1, "\(moment): \(label.text ?? "")")
            }
            if moment == "can-go-on" {
                #expect(labels.contains { $0.text == "Tidy Juniper's board" } && !labels.contains { $0.text == "The sign shop's issues" })
                #expect(labels.last?.text == "Only 1 of 5 can be shown here. The button switches all 5 back on.")
            }
            if let folder {
                let name = "\(moment)-\(style == .light ? "light" : "dark")-\(category == .large ? "normal" : "largest")"
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
            }
        }
    }

    @Test func aPressSendsTheChoiceAndNoneCanBePressedWhileOneIsOnItsWay() async throws {
        let recorded = try RestoreSamples.receipt(1), computer = PretendRestoreComputer(PretendRestoreComputer.everything)
        await computer.answer(.flowRestoreStatus, .success(try RestoreSamples.data(recorded["pending"])))
        await computer.answer(.flowRestoreResume, .success(try RestoreSamples.data(recorded["receipt"])))
        await computer.hold(.answer(1))
        let source = FlowsModel.Computer(id: "studio", name: "studio", client: computer)
        let model = FlowsModel(computers: [source], reviews: AutomationReviews(computers: [source], languages: ["en"]))
        let page = FlowsPage(model: model, sceneState: .foregroundInactive)
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        model.setInView(true)
        await model.refresh()
        try #require(await WatchTestSupport.eventually { host.view(label: "Switch 1 back on") is PaperButton })
        try #require(await WatchTestSupport.eventually { (host.view(label: "Switch 1 back on") as? PaperButton)?.isEnabled == true })
        let before = try #require(host.view(label: "Switch 1 back on")?.superview?.convert(host.view(label: "Switch 1 back on")?.frame ?? .zero, to: nil))
        let button = try #require(host.view(label: "Switch 1 back on") as? UIControl)
        try host.hit(button)
        button.sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually { (host.view(label: "Switch 1 back on") as? PaperButton)?.isWorking == true })
        let sending = try #require(host.view(label: "Switch 1 back on") as? PaperButton)
        let other = try #require(host.view(label: "Keep all off") as? PaperButton)
        #expect(!sending.isUserInteractionEnabled && !other.isEnabled)
        #expect(sending.superview?.convert(sending.frame, to: nil) == before)
        #expect(await WatchTestSupport.eventually { await computer.changes.count == 1 })
        await computer.release(.answer(1))
        #expect(await WatchTestSupport.eventually { host.texts().contains("Choice recorded: Switch back on.") })
    }

    @Test func theCardStandsThereUnderASearchAndGoesWithItsReview() async throws {
        let reviews = AutomationReviews()
        reviews.show(Self.review(), on: "studio")
        let page = FlowsPage(model: await model(reviews), sceneState: .foregroundInactive)
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        let field = try #require((all(page.view) as [UITextField]).first)
        field.text = "nothing has this name"
        field.sendActions(for: .editingChanged)
        #expect(host.texts().contains("studio was brought back"))
        reviews.show(nil, on: "studio")
        #expect(!host.texts().contains("studio was brought back"))
    }
}
