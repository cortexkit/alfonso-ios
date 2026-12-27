import Foundation
import os
import Testing
import UIKit
@testable import Alfonso

/// What a person sees of the history, at the usual and at the largest text size.
@MainActor @Suite(.serialized)
struct AnswerHistoryPageTests: AsyncPredicateTestWaits {
    private typealias Computer = AnswerHistoryComputer
    private static let sizes: [(String, UIContentSizeCategory)] = [("default", .large), ("largest", .accessibilityExtraExtraExtraLarge)]
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let nowMs: Int64 = 1_800_000_000_000
    private static let command = "Run a command outside the sandbox"

    private final class Opened { var routes: [ScreenRoute] = [] }

    /// One page in a window of its own.
    private struct Stage {
        let window: UIWindow
        let history: AnswerHistoryModel
        let page: PermissionsScreen
        let opened: Opened

        @MainActor func buttons() -> [UIButton] { views(of: UIButton.self) }
        @MainActor func labels() -> [UILabel] { views(of: UILabel.self) }
        @MainActor func button(_ words: String) -> UIButton? { 
            buttons().first { ($0.accessibilityLabel ?? $0.title(for: .normal))?.contains(words) == true }
        }
        @MainActor func shows(_ text: String) -> Bool { labels().contains { $0.text == text } }
        @MainActor func views<V: UIView>(of type: V.Type) -> [V] { AnswerHistoryPageTests.views(of: type, in: window) }
    }

    private static func views<V: UIView>(of type: V.Type, in view: UIView) -> [V] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(of: type, in: $0) }
    }

    private static func window(_ category: UIContentSizeCategory, style: UIUserInterfaceStyle = .light) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        return window
    }

    private static func stage(_ computers: [(String, Computer)], category: UIContentSizeCategory = .large, style: UIUserInterfaceStyle = .light,
                              patience: AnswerHistoryPatience = .init()) throws -> Stage {
        let sources = computers.map { PermissionsComputer(id: $0.1.computerID ?? "", name: $0.0, client: $0.1) }
        let fleet = PermissionsFleetContext()
        fleet.publish(["cedar": .init(name: "Cedar", computerID: nil, creature: UIImage(systemName: "hare")),
                       "marble": .init(name: "Marble", computerID: nil, creature: nil)])
        let model = PermissionsFleetViewModel(computers: sources, resolveAgentNames: { _ in [:] }, fleet: fleet)
        let history = AnswerHistoryModel(computers: sources, fleet: fleet, ownKind: "iPhone", sleep: { _ in try await patience.wait() },
                                         readFingerprint: { "own" })
        let opened = Opened()
        let page = PermissionsScreen(
            model: model, sceneState: .foregroundInactive, navigator: ScreenNavigator(open: { opened.routes.append($0) }, close: {}),
            clock: MenuPageClock(now: { now }, sleep: { _ in try await Task.sleep(for: .seconds(600)) }), history: history)
        let window = try window(category, style: style)
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return Stage(window: window, history: history, page: page, opened: opened)
    }

    private static func close(_ window: UIWindow) {
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
    }

    private static func render(_ window: UIWindow, _ name: String) throws {
        guard let folder = try TestRenders.folder("answer-history") else { return }
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
    }

    /// The picture's list: a one-time answer, a lasting one, a removed one and a refusal, and one from the day before.
    private static func studio() -> Computer {
        let phone: [String: any Sendable] = ["answeredBy": ["kind": "person", "surface": "phone", "device": "own"] as [String: any Sendable]]
        let hour: Int64 = 60_000
        return Computer("studio", [
            Computer.entry("1", at: nowMs, title: command, extra: phone),
            Computer.entry("2", at: nowMs - hour, title: "Use “openai-key” for api.openai.com", answer: "Always allowed"),
            Computer.entry("3", at: nowMs - 2 * hour, title: "Always email anna@example.com", answer: "Removed", extra: phone),
            Computer.entry("4", at: nowMs - 3 * hour, title: "Install the plugin Gmail", agent: "marble", answer: "Not allowed", effect: "decline"),
            Computer.entry("5", at: nowMs - 86_400_000, title: "Let Gmail work with mail", agent: "marble", answer: "Allowed in part", extra: phone),
        ])
    }

    @Test func theListReadsAsInThePicture() async throws {
        for (size, category) in Self.sizes {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let stage = try Self.stage([("Studio", Self.studio())], category: category, style: style)
                defer { Self.close(stage.window) }
                #expect(await eventually { stage.button("History") != nil }, "\(size)")
                #expect(stage.views(of: UITextField.self).first?.placeholder == "Search permissions", "today's page stands below the segment")
                #expect(stage.button("More") == nil)
                stage.button("History")?.sendActions(for: .touchUpInside)
                #expect(await eventually { stage.button(Self.command) != nil },
                        "\(size): \(stage.labels().compactMap(\.text)) \(stage.history.answers.count) \(stage.history.isLoading) \(stage.history.absences)")
                stage.window.layoutIfNeeded()
                #expect(stage.views(of: UITextField.self).isEmpty && stage.button("More") != nil)
                #expect(stage.button("History")?.accessibilityTraits.contains(.selected) == true)
                #expect(stage.button("Answered by")?.accessibilityValue == "You" && stage.button("Fonso")?.accessibilityValue == "All Fonsos")
                #expect(stage.shows("Today") && stage.shows("Yesterday"))
                let spoken = try #require(stage.button(Self.command)?.accessibilityLabel)
                let time = AnswerHistoryWords.time(Self.now)
                #expect(spoken == "\(Self.command), Cedar, Allowed once, This iPhone, Today, \(time)")
                #expect(stage.button("Use “openai-key”")?.accessibilityLabel?.contains("Always allowed, Alfonso on Studio") == true)
                let answers = stage.labels().compactMap(\.attributedText).filter { $0.string.contains(" · ") }
                #expect(answers.map(\.string).contains("Not allowed · Alfonso on Studio"))
                for answer in answers {
                    let color = answer.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
                    #expect((color == PaperPalette.brick) == answer.string.hasPrefix("Not allowed"), "\(answer.string)")
                }
                // The time has its place beside the title, and under it at the largest sizes.
                let row = try #require(stage.button(Self.command))
                let title = try #require(Self.views(of: UILabel.self, in: row).first { $0.text == Self.command })
                let clock = try #require(Self.views(of: UILabel.self, in: row).first { $0.text == time })
                let titleFrame = title.convert(title.bounds, to: row), clockFrame = clock.convert(clock.bounds, to: row)
                #expect(category.isAccessibilityCategory ? clockFrame.minY >= titleFrame.maxY
                    : clockFrame.minX >= titleFrame.maxX && clockFrame.minY < titleFrame.midY, "\(size)")
                #expect(row.bounds.contains(titleFrame) && row.bounds.contains(clockFrame))
                // The segments shrink their words at the largest sizes, as on every page that has them.
                let cuts = UIKitComparison.truncations(in: stage.window).filter { cut in !PermissionsScreen.Part.allCases.contains { $0.title == cut.text } }
                #expect(cuts.isEmpty, "\(size): \(cuts.map(\.text))")
                try Self.render(stage.window, "list-\(size)-\(style == .dark ? "dark" : "light")")
            }
        }
    }

    @Test func noComputerThatKeepsAHistoryMeansNoSegment() async throws {
        let stage = try Self.stage([("Old", Computer("old", [], offers: false))])
        defer { Self.close(stage.window) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(stage.button("History") == nil && stage.views(of: UITextField.self).count == 1)
    }

    @Test func anEmptyHistorySaysWhy() async throws {
        let stage = try Self.stage([("Studio", Computer("studio", []))])
        defer { Self.close(stage.window) }
        stage.page.choose(.history)
        #expect(await eventually { stage.shows("Nothing here yet. When you answer a request, it appears here.") })
        await stage.history.choose(.fonsos)
        #expect(await eventually { stage.shows("Nothing here with this filter.") })
        #expect(stage.button("Answered by")?.accessibilityValue == "Your Fonsos")
        await stage.history.choose(fonsoID: "marble")
        #expect(await eventually { stage.button("Fonso")?.accessibilityValue == "Marble" })
    }

    @Test func aRowOpensItsAnswerWithoutReadingAgain() async throws {
        let studio = Self.studio()
        let stage = try Self.stage([("Studio", studio)])
        defer { Self.close(stage.window) }
        stage.page.choose(.history)
        #expect(await eventually { stage.button(Self.command) != nil })
        stage.button(Self.command)?.sendActions(for: .touchUpInside)
        guard case let .answeredRequest(route)? = stage.opened.routes.first else { Issue.record("nothing opened"); return }
        #expect(route.answer.id == .init(computerID: "studio", entryID: "1") && route.names.agents["cedar"] == "Cedar")
        let questions = await studio.questions.count
        stage.page.beginAppearanceTransition(false, animated: false)
        stage.page.endAppearanceTransition()
        stage.page.beginAppearanceTransition(true, animated: false)
        stage.page.endAppearanceTransition()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await studio.questions.count == questions, "coming back to the list reads nothing")
    }

    /// A late computer's rows go in above, and the row being read stays where it is.
    @Test func lateRowsDontMoveWhatIsRead() async throws {
        let gate = SecretTestGate(), patience = AnswerHistoryPatience()
        let home = Computer("home", (0..<40).map { Computer.entry("h\($0)", at: Self.nowMs - Int64($0) * 1_000, title: "Home \($0).") })
        let studio = Computer("studio", (0..<5).map { Computer.entry("s\($0)", at: Self.nowMs - Int64($0) * 1_000 - 500, title: "Studio \($0).") })
        await studio.hold(on: gate)
        let stage = try Self.stage([("Home", home), ("Studio", studio)], patience: patience)
        defer { Self.close(stage.window) }
        stage.page.choose(.history)
        await gate.waitUntilEntered()
        #expect(await eventually { await home.questions.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        await patience.end()
        #expect(await eventually { stage.button("Home 0.") != nil })
        #expect(stage.shows("Studio doesn’t answer. Its history isn’t in this list."))
        stage.page.scroll.contentOffset.y = 900
        stage.window.layoutIfNeeded()
        let read = try #require(stage.buttons().filter { $0.accessibilityLabel?.hasPrefix("Home ") == true }
            .first { $0.convert($0.bounds, to: stage.page.view).minY > 250 })
        let words = try #require(read.accessibilityLabel)
        let top = read.convert(read.bounds, to: stage.window).minY
        await gate.release()
        #expect(await eventually { stage.history.answers.count == 45 && stage.page.scroll.contentOffset.y != 900 })
        stage.window.layoutIfNeeded()
        let after = try #require(stage.button(words))
        #expect(abs(after.convert(after.bounds, to: stage.window).minY - top) < 1)
        #expect(!stage.shows("Studio doesn’t answer. Its history isn’t in this list."))
    }

    @Test func theMenuNamesEachComputerThatCanDeleteItsHistory() async throws {
        for (computers, titles) in [([("Studio", Self.studio())], ["Delete history…"]),
                                    ([("Studio", Self.studio()), ("Home", Computer("home", [])), ("Old", Computer("old", [], offers: false))],
                                     ["Delete history on Studio…", "Delete history on Home…"])] {
            let stage = try Self.stage(computers)
            defer { Self.close(stage.window) }
            stage.page.choose(.history)
            #expect(await eventually { stage.button("More")?.menu?.children.map(\.title) == titles })
            let more = try #require(stage.button("More"))
            let frame = more.convert(more.bounds, to: stage.window)
            #expect(stage.window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)?.isDescendant(of: more) == true)
            stage.page.choose(.allowedNow)
            #expect(await eventually { stage.button("More") == nil })
        }
    }

    // MARK: An opened answer

    private static func route(_ choice: AnswerHistoryEntry.Choice, refused: [AnswerHistoryEntry.Fact] = [], shortened: Bool = false,
                              by answerer: AnswerHistoryEntry.Answerer? = nil) -> AnsweredRequestRoute {
        let entry = AnswerHistoryEntry(
            id: "1", answeredAtMs: nowMs, kind: "secret_use", summary: "Use “openai-key”", title: "Use “openai-key” for api.openai.com",
            prompt: "May Cedar use the saved secret “openai-key” to make requests to api.openai.com?",
            subject: .init(agentID: "cedar", headAgentID: "cedar", label: "Cedar"),
            facts: [.init(label: "Saved secret", value: "openai-key"),
                    .init(label: "Command", value: String(repeating: "/Users/zoe/garden/a-long-folder", count: 6) + " --flag\nsecond line")],
            details: [.init(label: "Sent only to", value: "api.openai.com")], refused: refused, choice: choice,
            answeredBy: answerer ?? .init(kind: .person, surface: "operator_app", verified: true), shortened: shortened)
        return AnsweredRequestRoute(answer: .init(computerID: "studio", entry: entry),
                                    names: .init(computers: ["studio": "Studio"], agents: ["cedar": "Cedar"]))
    }

    private static let always = AnswerHistoryEntry.Choice(id: "x", label: "Always allow", answer: "Always allowed", effect: "grant", standing: true)
    private static let once = AnswerHistoryEntry.Choice(id: "always", label: "Allow once", answer: "Allowed once", effect: "grant")

    private static func show(_ route: AnsweredRequestRoute, category: UIContentSizeCategory, opened: Opened = Opened(),
                             faces: CatalogPluginFaces = CatalogPluginFaces(read: nil, file: nil, now: { ContinuousClock.now }),
                             logos: CatalogLogoStore = CatalogLogoStore(source: nil, directory: nil)) throws -> UIWindow {
        let window = try window(category)
        window.rootViewController = AnsweredRequestPage(route: route, navigator: ScreenNavigator(open: { opened.routes.append($0) }, close: {}),
                                                        creature: { _ in UIImage(systemName: "hare") }, faces: faces, logos: logos)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    @Test func anOpenedAnswerShowsTheRequestAsItWas() throws {
        for (size, category) in Self.sizes {
            let opened = Opened()
            let route = Self.route(Self.always)
            let window = try Self.show(route, category: category, opened: opened)
            defer { Self.close(window) }
            let labels = Set(Self.views(of: UILabel.self, in: window).compactMap(\.text))
            #expect(labels.isSuperset(of: ["Answered request", "Use “openai-key” for api.openai.com", "Cedar. Asked on Studio", "Your answer",
                                           "Answer", "When", "From", "Verify it’s you", "Saved secret", "Sent only to"]), "\(size)")
            #expect(!labels.contains("Allowed") && !labels.contains("Not allowed"))
            // Every value is whole, and can be selected.
            let values = Self.views(of: UITextView.self, in: window)
            #expect(Set(values.compactMap(\.text)).isSuperset(of: route.answer.entry.facts.map(\.value)
                + ["Always allowed", AnswerHistoryWords.fullTime(Self.now), "Alfonso on Studio", "Confirmed"]))
            for value in values {
                #expect(value.isSelectable && !value.isEditable)
                #expect(value.sizeThatFits(CGSize(width: value.bounds.width, height: .greatestFiniteMagnitude)).height <= value.bounds.height + 1,
                        "\(size): \(value.text ?? "")")
            }
            #expect(UIKitComparison.truncations(in: window).isEmpty)
            try Self.render(window, "answer-\(size)")
            let button = try #require(Self.views(of: UIButton.self, in: window).first { $0.accessibilityLabel == "Cedar’s permissions" })
            button.sendActions(for: .touchUpInside)
            #expect(opened.routes == [.permissions(.holder(.agent("cedar")))])
        }
    }

    /// The button follows what the computer says, never the choice's id or words.
    @Test func onlyAStandingAnswerLeadsToThePermissions() throws {
        let fonso = AnswerHistoryEntry.Answerer(kind: .fonso, agentID: "cedar")
        let route = Self.route(Self.once, refused: [.init(label: "Camera", value: "See through it")], shortened: true, by: fonso)
        let window = try Self.show(route, category: .large)
        defer { Self.close(window) }
        #expect(!Self.views(of: UIButton.self, in: window).contains { $0.accessibilityLabel == "Cedar’s permissions" })
        let labels = Self.views(of: UILabel.self, in: window).compactMap(\.text)
        #expect(Set(labels).isSuperset(of: ["Allowed", "Not allowed", "Camera", AnsweredRequestPage.shortened, "Cedar’s answer"]))
        #expect(!labels.contains("From") && !labels.contains("Verify it’s you"))
    }

    // MARK: Newer answer-history members

    private static func samplePage(_ file: String, story: String) throws -> AnswerHistoryPage {
        let step = try #require(try AnswerHistorySamples.steps(file).first { $0.story == story })
        return try AnswerHistoryReader.page(from: FedManagementClient.decodeReply(body: step.body, method: step.method))
    }

    private static func route(_ entry: AnswerHistoryEntry, names: [String: String] = [:]) -> AnsweredRequestRoute {
        AnsweredRequestRoute(answer: .init(computerID: "studio", entry: entry),
                             names: .init(computers: ["studio": "Studio"], agents: names, ownKind: "iPhone"))
    }

    private static func labels(in window: UIWindow) -> [UILabel] { views(of: UILabel.self, in: window) }

    /// Commands marked `code: true` in facts and details use approval cards' monospaced
    /// command font, selectable and wrapped as any other value. Plain values stay plain.
    @Test func codeValuesAreMonospacedSelectableAndWrapped() throws {
        let pages = try Self.samplePage("pages", story: "first page")
        let more = try Self.samplePage("pages", story: "next page")
        let longCommand = Array(repeating: "water-beds --bed 4 --dry-run --verbose", count: 10).joined(separator: " ") + "\nwater-beds --bed 5"
        let longRow: [String: Any] = [
            "id": "long", "answeredAtMs": 5, "kind": "tool_permission", "summary": "Run", "title": "Run",
            "facts": [["label": "Command", "value": longCommand, "code": true]],
        ]
        let longEntry = try #require(AnswerHistoryReader.entry(longRow))
        let quick = try #require(pages.entries.first { $0.summary == "Run: rm -r old-plans" })
        let worker = try #require(more.entries.first { $0.summary == "Run a command outside the sandbox" })

        for (size, category) in Self.sizes {
            let mono = UIFont.monospacedSystemFont(ofSize: PaperText.font(.subheadline, category: category).pointSize, weight: .regular)
            let plain = PaperText.font(.subheadline, category: category, weight: .medium)
            let cases: [(AnswerHistoryEntry, [String], [String])] = [
                (quick, ["rm -r old-plans"], ["/Users/zoe/garden"]),
                (worker, ["water-beds --bed 4"], ["/Users/zoe/garden"]),
                (longEntry, [longCommand], []),
            ]
            for (entry, monoValues, plainValues) in cases {
                let window = try Self.show(Self.route(entry), category: category)
                defer { Self.close(window) }
                let values = Self.views(of: UITextView.self, in: window)
                for text in monoValues {
                    let view = try #require(values.first { $0.text == text }, "\(size): \(text)")
                    let font = view.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
                    #expect(font == mono, "\(size): \(String(describing: font?.fontName))")
                    #expect(view.isSelectable && !view.isEditable)
                    #expect(view.textContainer.lineBreakMode == .byWordWrapping && view.textContainer.maximumNumberOfLines == 0)
                }
                for text in plainValues {
                    let view = try #require(values.first { $0.text == text }, "\(size): \(text)")
                    let font = view.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
                    #expect(font == plain && font != mono, "\(size)")
                }
                #expect(UIKitComparison.truncations(in: window).isEmpty, "\(size)")
            }
        }
    }

    @Test func pickedAndShortenedRenderOnTheEntryPage() throws {
        let page = try Self.samplePage("members", story: "rarer members")
        let install = try #require(page.entries.first { $0.picked == ["Garden beds", "Garden Club"] })
        for (size, category) in Self.sizes {
            let controller = AnsweredRequestPage(route: Self.route(install, names: page.names), navigator: nil, creature: { _ in nil })
            controller.loadViewIfNeeded()
            // Rendered boxes hold every row whether or not it would sit inside a window's viewport.
            let made = controller.render(width: 362, category: category).map { $0.make() }
            func hasLabel(_ view: UIView, _ text: String) -> Bool {
                (view as? UILabel)?.text == text || view.subviews.contains { hasLabel($0, text) }
            }
            func hasText(_ view: UIView, _ text: String) -> Bool {
                hasLabel(view, text) || (view as? UITextView)?.text == text || view.subviews.contains { hasText($0, text) }
            }
            let facts = try #require(made.first { hasLabel($0, "Picked") })
            #expect(Self.views(of: UILabel.self, in: facts).filter { $0.text == "Picked" }.count == 1, "\(size)")
            let picked = try #require(Self.views(of: UITextView.self, in: facts).first { $0.text == "Garden beds\nGarden Club" })
            let mode = picked.textContainer.lineBreakMode
            #expect(picked.isSelectable && mode == NSLineBreakMode.byWordWrapping)
            #expect(made.contains { hasText($0, install.prompt ?? "") })
        }

        let publish = try #require(page.entries.first { $0.shortened })
        #expect(AnsweredRequestPage.shortened == "Long texts are shortened in the history.")
        for (size, category) in Self.sizes {
            let controller = AnsweredRequestPage(route: Self.route(publish, names: page.names), navigator: nil, creature: { _ in nil })
            controller.loadViewIfNeeded()
            let boxes = controller.render(width: 362, category: category)
            let made = boxes.map { $0.make() }
            func hasLabel(_ view: UIView, _ text: String) -> Bool {
                (view as? UILabel)?.text == text || view.subviews.contains { hasLabel($0, text) }
            }
            let factsIndex = made.firstIndex { hasLabel($0, "Bed 12") }
            let noteIndex = made.firstIndex { hasLabel($0, "Long texts are shortened in the history.") }
            let answerIndex = made.firstIndex { hasLabel($0, "Your answer") }
            #expect(factsIndex != nil && noteIndex != nil && answerIndex != nil, "\(size)")
            if let factsIndex, let noteIndex, let answerIndex {
                #expect(factsIndex < noteIndex && noteIndex < answerIndex, "under the facts, above the answer: \(size)")
            }
            if let noteIndex {
                let note = try #require(Self.views(of: UILabel.self, in: made[noteIndex]).first { $0.text == AnsweredRequestPage.shortened })
                #expect(note.textColor == PaperPalette.inkSoft)
            }
        }
    }

    @Test func quickSessionAndFederatedPagesNameThemAndShowNoFonsoPicture() throws {
        let page = try Self.samplePage("pages", story: "first page")
        let quick = try #require(page.entries.first { $0.subject?.quickSession == true })
        let federated = try #require(page.entries.first { $0.subject?.federated == true })
        for entry in [quick, federated] {
            let spy = PictureRequests()
            let window = try Self.window(.large)
            let route = Self.route(entry, names: page.names)
            let controller = AnsweredRequestPage(route: route, navigator: nil,
                                                 creature: { id in spy.ids.append(id); return UIImage(systemName: "hare") })
            window.rootViewController = controller
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            defer { Self.close(window) }
            #expect(spy.ids.isEmpty)
            #expect(Self.labels(in: window).contains { $0.text == "\(entry.subject?.label ?? ""). Asked on Studio" })
            // Positive control: an ordinary Fonso's entry asks for its picture.
            let marble = try #require(page.entries.first { $0.summary == "Change /Users/zoe/garden/plan.md" })
            let spy2 = PictureRequests()
            let controlWindow = try Self.window(.large)
            let control = AnsweredRequestPage(route: Self.route(marble, names: page.names), navigator: nil,
                                              creature: { id in spy2.ids.append(id); return UIImage(systemName: "hare") })
            controlWindow.rootViewController = control
            controlWindow.makeKeyAndVisible()
            controlWindow.layoutIfNeeded()
            #expect(spy2.ids.isEmpty == false && Set(spy2.ids) == ["agent-marble"])
            Self.close(controlWindow)
        }
    }

    /// Neither a quick session nor a Fonso on another computer gets a button to
    /// one of our Fonsos' permissions, even if the choice left something standing.
    @Test func standingPermissionsButtonOnlyForOurOwnFonso() throws {
        for subject in [["label": "Quick session", "quickSession": true] as [String: Any],
                        ["label": "Laptop · Marble", "agentId": "agent-cedar", "federated": ["peer_name": "Laptop"]] as [String: Any]] {
            let row: [String: Any] = [
                "id": "s", "answeredAtMs": 1, "kind": "tool_permission", "summary": "s", "title": "t", "subject": subject,
                "choice": ["label": "Allow", "answer": "Allowed for this task", "effect": "grant", "standing": true],
            ]
            let entry = try #require(AnswerHistoryReader.entry(row))
            let window = try Self.show(Self.route(entry, names: ["agent-cedar": "Cedar"]), category: .large)
            defer { Self.close(window) }
            let buttons = Self.views(of: UIButton.self, in: window)
            #expect(!buttons.contains { ($0.accessibilityLabel ?? "").contains("permissions") })
        }
        // Keep what the page already says when our own Fonso's standing permission is left.
        let firstPage = try Self.samplePage("pages", story: "first page")
        let own = try #require(firstPage.entries.first { $0.choice?.standing == true && $0.subject?.agentID != nil })
        let window = try Self.show(Self.route(own, names: firstPage.names), category: .large)
        defer { Self.close(window) }
        #expect(Self.views(of: UIButton.self, in: window).contains { $0.accessibilityLabel == "Marble’s permissions" })
    }

    @Test func permissionRemovedRowsAreNeutralAndTheirPagesShowDetails() async throws {
        let step = try #require(try AnswerHistorySamples.steps("removed").first { $0.story == "the removals" })
        let client = RecordedHistoryPages([step])
        let model = AnswerHistoryModel(computers: [PermissionsComputer(id: "studio", name: "Studio", client: client)],
                                       fleet: PermissionsFleetContext(), ownKind: "iPhone",
                                       sleep: { _ in try await Task.sleep(for: .seconds(60)) }, readFingerprint: { "own" })
        await model.refresh()
        #expect(model.answers.count == 3)
        let list = AnswerHistoryList(model, now: Self.now, creature: { _ in UIImage(systemName: "hare") })
        let rows = list.days.flatMap(\.rows)
        #expect(rows.count == 3)

        // Allowed (ink), refused (brick) and neutral (inkSoft) answers render in three distinct colours.
        let layout = AnswerHistoryLayout(width: 362, category: .large)
        func answerColor(_ row: AnswerHistoryList.Row) -> UIColor? {
            let view = layout.row(row, divider: false, open: {}).make()
            let line = [row.answer, row.place].compactMap { $0 }.joined(separator: " · ")
            let label = Self.views(of: UILabel.self, in: view).first { $0.attributedText?.string == line }
            return label?.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
        }
        #expect(answerColor(try #require(rows.first)) == PaperPalette.inkSoft)
        let allowed = AnswerHistoryList.Row(answer: "Allowed once", tone: .grant, title: "t", asker: nil, place: "iPhone", time: "14:02",
                                            creature: nil, day: "Today", opens: true, located: rows[0].located)
        let refused = AnswerHistoryList.Row(answer: "Not allowed", tone: .refusal, title: "t", asker: nil, place: "iPhone", time: "14:02",
                                            creature: nil, day: "Today", opens: true, located: rows[0].located)
        #expect(answerColor(allowed) == PaperPalette.ink)
        #expect(answerColor(refused) == PaperPalette.brick)
        #expect(PaperPalette.ink != PaperPalette.inkSoft && PaperPalette.brick != PaperPalette.inkSoft)

        #expect(rows.map(\.answer) == ["Removed", "Revoked", "Revoked"])
        #expect(rows.allSatisfy { $0.title == $0.located.entry.summary && $0.tone == .neutral })
        #expect(rows[1].creature != nil, "a removal about Cedar can still show Cedar")
        let firstEntry = try #require(rows.first?.located.entry)
        #expect(rows.first?.creature == nil, "a removal naming only a served label has no Fonso picture")
        let window = try Self.show(Self.route(firstEntry, names: model.names.agents), category: .large)
        defer { Self.close(window) }
        let texts = Set(Self.labels(in: window).compactMap(\.text))
        #expect(texts.contains(firstEntry.summary) && firstEntry.title == firstEntry.summary)
        #expect(texts.isSuperset(of: firstEntry.details.map(\.label)))
        #expect(texts.contains("Answer"))
        let values = Self.views(of: UITextView.self, in: window).compactMap(\.text)
        #expect(Set(values).isSuperset(of: firstEntry.details.map(\.value) + ["Removed"]))
    }

    @Test func historyDeletedIsOnePlainRowWithTimeAndPhoneThatOpensNothing() async throws {
        let step = try #require(try AnswerHistorySamples.steps("deleted").first { $0.story == "the list after deleting" })
        let client = RecordedHistoryPages([step])
        let sources = [PermissionsComputer(id: "studio", name: "Studio", client: client)]
        let fleet = PermissionsFleetContext()
        let history = AnswerHistoryModel(computers: sources, fleet: fleet, ownKind: "iPhone",
                                         sleep: { _ in try await Task.sleep(for: .seconds(60)) }, readFingerprint: { "own" })
        await history.refresh()
        #expect(history.answers.count == 1)

        let model = PermissionsFleetViewModel(computers: sources, resolveAgentNames: { _ in [:] }, fleet: fleet)
        let opened = Opened()
        let page = PermissionsScreen(
            model: model, sceneState: .foregroundInactive, navigator: ScreenNavigator(open: { opened.routes.append($0) }, close: {}),
            clock: MenuPageClock(now: { Self.now }, sleep: { _ in try await Task.sleep(for: .seconds(600)) }), history: history)
        let window = try Self.window(.large)
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { Self.close(window) }
        page.choose(.history)
        page.refresh()
        window.layoutIfNeeded()

        let entry = try #require(history.answers.first?.entry)
        #expect(await eventually { Self.labels(in: window).contains { $0.text == "History deleted" } })
        let buttons = Self.views(of: UIButton.self, in: window)
        #expect(!buttons.contains { $0.accessibilityLabel?.contains("History deleted") == true })
        let labels = Self.labels(in: window).compactMap(\.text)
        #expect(labels.contains(AnswerHistoryWords.time(entry.answeredAt)))
        #expect(Self.labels(in: window).contains { $0.attributedText?.string == "Deleted · Zoe's phone" })
        #expect(opened.routes.isEmpty)

        // The row box itself is static text, not a control.
        let row = try #require(AnswerHistoryList(history, now: Self.now, creature: { _ in UIImage(systemName: "hare") }).days.first?.rows.first)
        #expect(row.asker == nil && row.creature == nil && !row.opens && row.place == "Zoe's phone")
        let box = AnswerHistoryLayout(width: 362, category: .large).row(row, divider: false, open: { opened.routes.append(.permissions(.holders)) })
        let view = box.make()
        #expect(!(view is UIControl))
        #expect(view.accessibilityLabel == row.spoken && view.accessibilityTraits.contains(.staticText))
        #expect(view.gestureRecognizers?.isEmpty != false)
        #expect(opened.routes.isEmpty)
    }

    @Test func catalogPackagePictureLoadsOnlyForCatalogPackageTargets() async throws {
        let iconData = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/catalog-browse-icon-v1/icon.png"))
        let hashText = "f68d581ed440b1aae9ecccd7e7696c3d3157c81fae0e39e9eccd073af648c73e"
        var row = catalogRow(kind: "plugin", name: "@example/plugin-mail", title: "Mail")
        row["icon"] = ["sha256": hashText, "url": "https://catalog.cortexkit.io/v1/connectors/icons/\(hashText)"]
        let packages = try CatalogBrowseDecoder.decode(catalogPage(rows: [row])).packages
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let faces = CatalogPluginFaces(read: {
            reads.withLock { $0 += 1 }
            return CatalogBrowseResult(packages: packages, state: .complete, isStale: false)
        }, file: nil, now: { ContinuousClock.now })
        await faces.refresh()?.value
        #expect(faces["@example/plugin-mail"]?.logoHash?.text == hashText)

        let source = LogoBytesSource(iconData)
        let logoStore = CatalogLogoStore(source: source, directory: nil)
        let members = try Self.samplePage("members", story: "rarer members")
        let mail = try #require(members.entries.first { $0.catalogPackageID == "@example/plugin-mail" })
        let window = try Self.show(Self.route(mail, names: members.names), category: .large, faces: faces, logos: logoStore)
        defer { Self.close(window) }
        #expect(await eventually {
            let marks = Self.views(of: CatalogLogoView.self, in: window)
            return marks.count == 1 && marks.allSatisfy { $0.image != nil && $0.image?.isSymbolImage == false }
        })
        let requested = await source.requests
        #expect(requested.map(\.text) == [hashText])
        #expect(Self.labels(in: window).contains { $0.text == mail.title })
        // No extra Catalog browse beyond the one explicit refresh above.
        #expect(reads.withLock { $0 } == 1)

        // A target id that isn't a Catalog package (`@…`) gets no logo picture.
        let nonCatalog = AnswerHistoryReader.entry([
            "id": "p", "answeredAtMs": 1, "kind": "consent", "summary": "Pack", "title": "Pack",
            "target": ["id": "garden-planner", "kind": "pack"],
        ])
        let nonCatalogEntry = try #require(nonCatalog)
        let nonWindow = try Self.show(Self.route(nonCatalogEntry), category: .large, faces: faces, logos: logoStore)
        defer { Self.close(nonWindow) }
        #expect(Self.views(of: CatalogLogoView.self, in: nonWindow).isEmpty)

        // A package the Catalog's faces don't know yet has no picture to show.
        let unknown = AnswerHistoryReader.entry([
            "id": "u", "answeredAtMs": 1, "kind": "consent", "summary": "Other", "title": "Other",
            "target": ["id": "@example/not-recorded", "kind": "app"],
        ])
        let unknownEntry = try #require(unknown)
        let unknownWindow = try Self.show(Self.route(unknownEntry), category: .large, faces: faces, logos: logoStore)
        defer { Self.close(unknownWindow) }
        #expect(Self.views(of: CatalogLogoView.self, in: unknownWindow).isEmpty)
        #expect(reads.withLock { $0 } == 1, "the entry's page adds no Catalog read of its own")
    }

    // MARK: Deleting

    @Test func theSheetAsksChecksAndSaysWhatBecameOfIt() async throws {
        for (size, category) in Self.sizes {
            let studio = Self.studio()
            await studio.deletes(.refused, leaving: Computer.entry("gone", at: Self.nowMs, title: "History deleted", answer: "Deleted"))
            let stage = try Self.stage([("Studio", studio)], category: category)
            defer { Self.close(stage.window) }
            stage.page.choose(.history)
            #expect(await eventually { stage.button(Self.command) != nil })
            var confirmed = false
            let sheet = DeleteHistorySheet(history: stage.history, computer: stage.history.computers[0], ownerCheck: .faceID,
                                           confirmOwner: { _ in confirmed })
            UIView.performWithoutAnimation { sheet.present(from: stage.page) }
            #expect(await eventually { sheet.view.window != nil && !sheet.isBeingPresented })
            func shown() -> Set<String> { Set(Self.views(of: UILabel.self, in: sheet.view).compactMap(\.text)) }
            func press(_ title: String) {
                Self.views(of: UIButton.self, in: sheet.view).first { $0.accessibilityLabel == title }?.sendActions(for: .touchUpInside)
            }
            #expect(shown().isSuperset(of: ["Delete the history on Studio?", "Delete with Face ID", "Cancel",
                                            "Deletes the list of your answers that Studio keeps. Your permissions stay as they are."]))
            try Self.render(stage.window, "delete-\(size)")
            press("Delete with Face ID")
            #expect(await eventually { shown().contains("Not deleted. \(VerificationWords.incomplete)") })
            #expect(await studio.deletions == 0, "nothing is sent without the check")
            confirmed = true
            press("Delete with Face ID")
            #expect(await eventually { shown().contains("Not deleted. Studio refused it.") })
            #expect(!sheet.isModalInPresentation)
            await studio.deletes(.done, leaving: Computer.entry("gone", at: Self.nowMs, title: "History deleted", answer: "Deleted"))
            press("Delete with Face ID")
            #expect(await eventually { stage.page.presentedViewController == nil })
            #expect(await eventually { stage.button("History deleted") != nil && stage.button(Self.command) == nil })
            #expect(await studio.deletions == 2)
        }
    }
}

private final class PictureRequests {
    var ids: [String] = []
}

private actor LogoBytesSource: CatalogLogoSource {
    let data: Data
    private(set) var requests: [CatalogLogoHash] = []

    init(_ data: Data) { self.data = data }

    func download(_ hash: CatalogLogoHash) async -> CatalogLogoDownload {
        requests.append(hash)
        return .received(data)
    }
}
