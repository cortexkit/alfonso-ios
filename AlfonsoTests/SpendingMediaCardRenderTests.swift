import Foundation
import Testing
import UIKit
@testable import Alfonso

/// The media spending card drawn on its approval page from Cingulate's served
/// cards, in light and dark, at the default, smallest and largest text
/// sizes. Pictures are written only when a render folder is set.
@MainActor @Suite(.serialized)
struct SpendingMediaCardRenderTests {
    typealias Sample = SpendingMediaCardTests.Sample

    enum Variant: String, CaseIterable, Sendable {
        case recorded
        /// Made from the recorded card with `requirePresence: true` added.
        case syntheticPresence = "synthetic-presence"
        case armed
        /// The recorded card with an unknown media field: decline only.
        case unreadable
        /// The recorded card with served warnings and its decline under
        /// another id: nothing can be answered here.
        case unanswerable
    }

    struct Picture: CustomTestStringConvertible, Sendable {
        let name: String
        let sample: Sample
        let variant: Variant
        let size: UIContentSizeCategory
        var testDescription: String { name }
    }

    nonisolated static let pictures: [Picture] = [
        Picture(name: "03-card-video", sample: .defaultAsk, variant: .recorded, size: .large),
        Picture(name: "04-card-face-id-synthetic-presence", sample: .defaultAsk, variant: .syntheticPresence, size: .large),
        Picture(name: "07-card-video-largest-text", sample: .defaultAsk, variant: .recorded, size: .accessibilityExtraExtraExtraLarge),
        Picture(name: "07-card-video-smallest-text", sample: .defaultAsk, variant: .recorded, size: .extraSmall),
        Picture(name: "08-card-at-limit", sample: .allowance, variant: .recorded, size: .large),
        Picture(name: "08-card-at-limit-largest-text", sample: .allowance, variant: .recorded, size: .accessibilityExtraExtraExtraLarge),
        Picture(name: "card-rule-ask", sample: .ruleAsk, variant: .recorded, size: .large),
        Picture(name: "card-ordinary-limit-only", sample: .limitOnly, variant: .recorded, size: .large),
        Picture(name: "card-project-limit", sample: .scopedLimit, variant: .recorded, size: .large),
        Picture(name: "card-armed", sample: .defaultAsk, variant: .armed, size: .large),
        Picture(name: "card-unreadable-decline-only", sample: .defaultAsk, variant: .unreadable, size: .large),
        Picture(name: "card-unreadable-no-decline", sample: .defaultAsk, variant: .unanswerable, size: .large),
    ]

    @Test(arguments: pictures)
    func cardDrawsWholeWithItsTypedFacts(_ picture: Picture) async throws {
        var served = try SpendingMediaCardTests.served(picture.sample)
        if picture.variant == .syntheticPresence { served["requirePresence"] = true }
        if picture.variant == .unreadable {
            var scope = try #require(served["scope"] as? [String: Any])
            var media = try #require(scope["media"] as? [String: Any])
            media["note"] = "extra"
            scope["media"] = media
            served["scope"] = scope
        }
        if picture.variant == .unanswerable {
            served = try SpendingMediaCardTests.damaged(picture.sample, id: "el-media-none", deny: false)
        }
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        store.budgetNames = SpendingMediaCardTests.names()
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.listReply(served), client: client, store: store)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.preferredContentSizeCategory = picture.size
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let output = try TestRenders.folder("media-cards")
        let words = card.spendingMedia.map {
            SpendingMediaCardWords(card: $0, names: SpendingMediaCardTests.names(), directory: AgentCreatureDirectory())
        }
        let unreadable = picture.variant == .unreadable || picture.variant == .unanswerable
        #expect((words == nil) == unreadable)

        for style in [UIUserInterfaceStyle.light, .dark] {
            let name = "\(picture.name)-\(style == .light ? "light" : "dark")"
            let view = ElicitationCardView(store: store, record: card, clock: { SpendingMediaCardTests.filedAt })
            let asker = AskAsker.resolve(card, in: AgentCreatureDirectory())
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = ApprovalCardTestHost(view, asker: asker)
            window.makeKeyAndVisible()
            // Leaving a card disarms it, so each picture arms the card once it
            // is shown; a press on a card already armed would send the answer.
            if picture.variant == .armed, !store.isArmed(choiceID: "allow_once", cardKey: card.id) {
                await store.tap(try #require(card.option(id: "allow_once")), on: card)
                try #require(store.isArmed(choiceID: "allow_once", cardKey: card.id))
            }
            view.refreshContent()
            window.layoutIfNeeded()
            // A card taller than the screen is drawn whole on a taller window,
            // so every row and both choices can be checked and seen.
            let tallerThanScreen = view.contentSize.height > view.bounds.height
            if tallerThanScreen {
                // The normal phone viewport must render successfully before expanding the window.
                _ = try UIKitComparison.capture(window)
                window.frame.size.height += view.contentSize.height - view.bounds.height
                window.layoutIfNeeded()
                view.refreshContent()
                window.layoutIfNeeded()
            }
            #expect(view.contentSize.height <= view.bounds.height + 1, "\(name): card extends past its viewport")

            let capture: UIKitComparison.Capture
            do {
                capture = try UIKitComparison.capture(window)
            } catch UIKitComparison.Failure.incompleteRender where tallerThanScreen && picture.size.isAccessibilityCategory {
                // A card this tall can't be drawn as one screen; draw its layers instead.
                let format = UIGraphicsImageRendererFormat()
                format.scale = UIKitComparison.renderScale
                format.preferredRange = .standard
                format.opaque = true
                let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { context in
                    window.layer.render(in: context.cgContext)
                }
                capture = UIKitComparison.Capture(png: png, accessibility: UIKitComparison.accessibility(in: window))
            }
            let text = UIKitComparison.visibleTexts(in: window)
            var expected = ["Spending Tracker asks", "Expires in 24 h"]
            if let words {
                expected += [words.title, SpendingMediaCardWords.footnote, "If you don't answer: Deny"]
                if let warning = words.priceWarning {
                    expected.append(warning)
                    let notice = try #require(capture.accessibility.first { $0.label == warning }?.frame)
                    let approve = try #require(capture.accessibility.first { $0.label?.hasPrefix("Approve once") == true && $0.traits & UIAccessibilityTraits.button.rawValue != 0 }?.frame)
                    #expect(notice.maxY <= approve.minY, "The price warning must appear before the choice")
                } else {
                    #expect(!text.contains { $0.contains("charge more") })
                }
                expected += words.facts.flatMap { [$0.label, $0.value] }
                if let line = words.crossedLine { expected.append(line) }
                #expect(!text.contains(card.prompt), "\(name): the served prompt is shown")
                // The amount to reserve is never drawn as a cap.
                for phrase in ["at most", "up to", "estimate only"] {
                    #expect(!text.contains { $0.contains(phrase) }, "\(name): shows \(phrase)")
                }
            } else if picture.variant == .unanswerable {
                expected += [card.prompt, SpendingMediaCardWords.unanswerable]
                #expect(!text.contains(ConfigPlanCard.unreadable), "\(name): offers a decline it doesn't have")
                #expect(!text.contains { $0.uppercased() == "YOUR ANSWER" }, "\(name): draws an empty answer group")
            } else {
                expected += [card.prompt, ConfigPlanCard.unreadable]
            }
            for line in expected { #expect(text.contains(line), "\(name): missing \(line)") }
            for id in ["reserved:astrocyte", "example-agent", "example-project", "example-workspace", "agent-videos"] {
                #expect(!text.contains { $0.contains(id) }, "\(name): shows \(id)")
            }
            let rows = capture.accessibility.map(\.label)
            for row in words?.crossed ?? [] {
                #expect(rows.contains { $0?.contains(row.name) == true && $0?.contains(row.detail) == true },
                        "\(name): missing crossed row \(row.name)")
            }

            let approve = switch picture.variant {
            case .syntheticPresence: "Approve once, then verify it’s you"
            case .armed: "Approve once, Tap again to allow"
            case .recorded: picture.sample.recordedCheck ? "Approve once, then verify it’s you" : "Approve once"
            case .unreadable, .unanswerable: ""
            }
            let labels: [String] = switch picture.variant {
            case .unreadable: ["Don't allow"]
            case .unanswerable: [String]()
            default: [approve, "Deny"]
            }
            for label in labels {
                let button = try #require(capture.accessibility.first { $0.label == label }, "\(name): missing \(label)")
                #expect(button.traits & UIAccessibilityTraits.button.rawValue != 0)
                #expect(button.traits & UIAccessibilityTraits.notEnabled.rawValue == 0)
                let frame = try #require(button.frame)
                #expect(window.bounds.contains(frame) && !frame.isEmpty, "\(name): \(label) is off screen")
            }
            if unreadable {
                #expect(!capture.accessibility.contains { element in
                    element.traits & UIAccessibilityTraits.button.rawValue != 0
                        && (element.label?.hasPrefix("Allow") == true || element.label?.hasPrefix("Approve") == true)
                })
            }
            if picture.variant == .unanswerable {
                #expect(!capture.accessibility.contains { $0.label == "Don't allow" || $0.label == "Deny" })
            }
            let cuts = UIKitComparison.truncations(in: window)
            #expect(cuts.isEmpty, "\(name): \(cuts.map(\.description))")
            if let output {
                try capture.png.write(to: output.appendingPathComponent("\(name).png"))
                try capture.writeAccessibility(to: output, named: name)
            }
        }
        #expect(await client.answers.isEmpty)
    }

    /// The bell's Approvals tab with a media card that reserves more than its
    /// estimate, one with a fixed cost, one that can only be declined and one
    /// with nothing to offer. The readable rows show the card's typed title
    /// and cost; the unreadable ones keep their served prompts.
    @Test func bellRowsShowTheTypedTitleAndCost() async throws {
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "example-agent", name: "CMO", harness: "claude", session: "s1", creature: nil)])
        var fixed = try SpendingMediaCardTests.served(.limitOnly)
        fixed["elicitationId"] = "el-media-fixed"
        let records = try [
            ElicitationRecord(wire: SpendingMediaCardTests.served(.defaultAsk)),
            ElicitationRecord(wire: fixed),
            ElicitationRecord(wire: SpendingMediaCardTests.damaged(.defaultAsk, id: "el-media-decline", deny: true)),
            ElicitationRecord(wire: SpendingMediaCardTests.damaged(.defaultAsk, id: "el-media-none", deny: false)),
        ]
        let items = AgentPagePresentation.attentionApprovals(consents: records, unreadable: [], directory: directory)
        let headlines = ["Estimate: $1.12 · To reserve: $1.68 · CMO: one 10-second video",
                         "Cost: $1.12 · CMO: one 10-second video"]
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let output = try TestRenders.folder("media-cards")
        for style in [UIUserInterfaceStyle.light, .dark] {
            let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "media-bell.\(UUID())")))
            model.tab = .approvals
            model.approvals = items
            let now = SpendingMediaCardTests.filedAt
            window.overrideUserInterfaceStyle = style
            window.rootViewController = AttentionListController(model: model, clock: .init(now: { now }, sleep: { try await Task.sleep(for: $0) }),
                                                                open: { _ in }, openAgent: { _ in })
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            let capture = try UIKitComparison.capture(window)
            let labels = capture.accessibility.compactMap(\.label)
            for headline in headlines {
                #expect(labels.contains { $0.contains(headline) }, "missing \(headline)")
            }
            // Only the two cards that can't be read show the served words.
            let served = [records[0].prompt, records[0].title ?? records[0].prompt]
            #expect(labels.filter { label in served.contains { label.contains($0) } }.count == 2)
            #expect(!labels.contains { $0.contains("at most") })
            let cuts = UIKitComparison.truncations(in: window)
            #expect(cuts.isEmpty, "\(cuts.map(\.description))")
            if let output {
                let name = "bell-approvals-\(style == .light ? "light" : "dark")"
                try capture.png.write(to: output.appendingPathComponent("\(name).png"))
                try capture.writeAccessibility(to: output, named: name)
            }
        }
    }
}
