import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The media spending card drawn on its approval page from Cingulate's served
/// cards, in light and dark, at the default, smallest and largest text
/// sizes. Pictures are written only when a render folder is set.
@MainActor @Suite(.serialized)
struct SpendingMediaCardRenderTests {
    typealias Sample = SpendingMediaCardTestsHelpers.Sample

    enum Variant: String, CaseIterable, Sendable {
        case recorded
        /// Made from the recorded card with `requirePresence: true` added.
        case syntheticPresence = "synthetic-presence"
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
        Picture(name: "card-unreadable-decline-only", sample: .defaultAsk, variant: .unreadable, size: .large),
        Picture(name: "card-unreadable-no-decline", sample: .defaultAsk, variant: .unanswerable, size: .large),
    ]

    @Test(arguments: pictures)
    func cardDrawsWholeWithItsTypedFacts(_ picture: Picture) async throws {
        var served = try SpendingMediaCardTestsHelpers.served(picture.sample)
        if picture.variant == .syntheticPresence { served["requirePresence"] = true }
        if picture.variant == .unreadable {
            var scope = try #require(served["scope"] as? [String: Any])
            var media = try #require(scope["media"] as? [String: Any])
            media["note"] = "extra"
            scope["media"] = media
            served["scope"] = scope
        }
        if picture.variant == .unanswerable {
            served = try SpendingMediaCardTestsHelpers.damaged(picture.sample, id: "el-media-none", deny: false)
        }
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTestsHelpers.filedAt })
        store.budgetNames = SpendingMediaCardTestsHelpers.names()
        let card = try await SpendingMediaCardTestsHelpers.pending(SpendingMediaCardTestsHelpers.listReply(served), client: client, store: store)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.preferredContentSizeCategory = picture.size
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let output = try TestRenders.folder("media-cards")
        let unreadable = picture.variant == .unreadable || picture.variant == .unanswerable

        for style in [UIUserInterfaceStyle.light, .dark] {
            let name = "\(picture.name)-\(style == .light ? "light" : "dark")"
            let phone = try ApprovalPageTestsHelpers.Phone(try #require(card.served?.json), at: 10_000,
                                                   fonsos: ["example-agent": "CMO"], projects: ["example-project": "spring-launch"])
            let view = try #require(phone.view)
            let words = phone.words?.media
            let textOf = ApprovalText(now: phone.now).plain
            #expect((words == nil) == (unreadable || card.spendingMedia == nil))
            let asker = AskAsker.resolve(card, in: AgentCreatureDirectory())
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = ApprovalCardTestHost(view, asker: asker)
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            // A card taller than the screen is drawn whole on a taller window,
            // so every row and both choices can be checked and seen.
            let tallerThanScreen = view.contentSize.height > view.bounds.height
            if tallerThanScreen {
                // The normal phone viewport must render successfully before expanding the window.
                _ = try UIKitComparison.capture(window)
                window.frame.size.height += view.contentSize.height - view.bounds.height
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
            var expected = ["Spending Tracker asks"]
            if let words {
                expected += [textOf(words.kind), textOf(words.model.value), textOf(words.cost.value), textOf(words.askedBy.value)]
                if let project = words.project { expected.append(textOf(project.value)) }
                if let onlyThis = words.onlyThisOne { expected.append(textOf(onlyThis)) }
                if let caution = words.mayCostMore {
                    let warning = textOf(caution)
                    expected.append(warning)
                    let notice = try #require(capture.accessibility.first { $0.label == warning }?.frame)
                    let approve = try #require(capture.accessibility.first { $0.label?.hasPrefix("Approve once") == true && $0.traits & UIAccessibilityTraits.button.rawValue != 0 }?.frame)
                    #expect(notice.maxY <= approve.minY, "The price warning must appear before the choice")
                } else {
                    #expect(!text.contains { $0.contains("charge more") })
                }
                if let line = words.crossedTitle { expected.append(textOf(line)) }
                #expect(!text.contains(card.prompt), "\(name): the served prompt is shown")
                // The amount to reserve is never drawn as a cap.
                for phrase in ["at most", "up to", "estimate only"] {
                    #expect(!text.contains { $0.contains(phrase) }, "\(name): shows \(phrase)")
                }
            } else if picture.variant == .unanswerable {
                expected.append(card.prompt)
                #expect(!text.contains { $0.uppercased() == "YOUR ANSWER" }, "\(name): draws an empty answer group")
            } else {
                expected.append(card.prompt)
            }
            for line in expected { #expect(text.contains(line), "\(name): missing \(line)") }
            for id in ["reserved:astrocyte", "example-agent", "example-project", "example-workspace", "agent-videos"] {
                #expect(!text.contains { $0.contains(id) }, "\(name): shows \(id)")
            }
            let rows = capture.accessibility.map(\.label)
            for row in words?.crossed ?? [] {
                #expect(rows.contains { $0?.contains(textOf(row.title)) == true && $0?.contains(textOf(row.amounts)) == true },
                        "\(name): missing crossed row \(textOf(row.title))")
            }

            let page = try #require(phone.page), spoken = try #require(phone.words)
            let labels = zip(page.options, spoken.options).map { option, words in words.title.map(textOf) ?? option.label.text }
            #expect(labels.count == (picture.variant == .unanswerable ? 0 : (unreadable ? 1 : 2)))
            for label in labels {
                let button = try #require(capture.accessibility.first { $0.label?.hasPrefix(label) == true }, "\(name): missing \(label)")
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
    /// and cost; the unreadable ones show nothing that the computer wrote.
    @Test func bellRowsShowTheTypedTitleAndCost() async throws {
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "example-agent", name: "CMO", harness: "claude", session: "s1", creature: nil)])
        var fixed = try SpendingMediaCardTestsHelpers.served(.limitOnly)
        fixed["elicitationId"] = "el-media-fixed"
        let records = try [
            ElicitationRecord(wire: SpendingMediaCardTestsHelpers.served(.defaultAsk)),
            ElicitationRecord(wire: fixed),
            ElicitationRecord(wire: SpendingMediaCardTestsHelpers.damaged(.defaultAsk, id: "el-media-decline", deny: true)),
            ElicitationRecord(wire: SpendingMediaCardTestsHelpers.damaged(.defaultAsk, id: "el-media-none", deny: false)),
        ]
        let items = AgentPagePresentation.attentionApprovals(consents: records, unreadable: [], directory: directory)
        let headlines = ["Estimate: $1.12 · To reserve: $1.68 · CMO: “one 10-second video”",
                         "Cost: $1.12 · CMO: “one 10-second video”"]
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
            let now = SpendingMediaCardTestsHelpers.filedAt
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
            let served = [records[0].prompt, records[0].title ?? records[0].prompt]
            #expect(!labels.contains { label in served.contains { label.contains($0) } })
            #expect(labels.filter { $0.contains("This version of Alfonso can’t read this request.") }.count == 2)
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
