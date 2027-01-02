import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An imported chat whose program can't use its model: the button on its card, and the list of models that starts it, against Agent
/// Coordination's recorded answers.
@MainActor
struct ImportedChatTests {
    private static let chat = ImportedChat(importId: "import-04040404040404040404040404040404", rowId: "row-02020202020202020202020202020202")

    private static func sample(_ name: String) throws -> (request: [String: Any], reply: [String: Any]) {
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: TestFolders.fixtures.appendingPathComponent("import-run-app-v1/\(name).json")))
        let sample = try #require(file as? [String: Any])
        return (try #require(sample["request"] as? [String: Any]), try #require((sample["replies"] as? [[String: Any]])?.first))
    }

    private static func status(state: String = "failed", code: String = "import_model_not_usable") throws -> AgentChatStartStatus {
        try JSONDecoder().decode(AgentChatStartStatus.self, from: JSONSerialization.data(withJSONObject: [
            "state": state, "code": "invalid_params", "text": "The chat's program can't use the chat's model here.",
            "causes": [["code": code, "group": "limit", "values": ["model": ["id": "claude"]]]],
            "import": ["importId": chat.importId, "rowId": chat.rowId],
        ]))
    }

    @Test func onlyAModelThatCantBeUsedHasTheButton() throws {
        let computer = ChatStartWords.Computer(name: "Studio", key: "studio-key"), status = try Self.status()
        let words = ChatStartWords(status, on: computer)
        #expect(words.title == "Its chat didn't start")
        #expect(words.way == .init(place: .importedChat(computerKey: "studio-key", Self.chat), title: "Choose a model…"))
        #expect(ChatStartWords(status).way == nil, "without its computer there's nobody to ask")
        #expect(ChatStartWords(try Self.status(code: "import_not_enough_space"), on: computer).way == nil)
        #expect(ChatStartWords(try Self.status(state: "waiting"), on: computer).way == nil, "it's being started again")
        // The list of Fonsos is kept on the phone, and its card has the same button after a start of the app.
        let kept = try JSONDecoder().decode(AgentChatStartStatus.self, from: JSONEncoder().encode(status))
        #expect(kept == status && kept.needsAnotherModel == Self.chat)
    }

    @Test func theRecordedImportSaysWhichProgramAndWhichModel() async throws {
        let computer = try ImportComputer()
        let standing = try #require(try await Self.chat.standing(over: computer))
        #expect(standing == .init(harness: "pi", model: .init(provider: "anthropic", model: "claude", variant: "fast"), takesAnotherModel: true))
        #expect(try await ImportedChat(importId: Self.chat.importId, rowId: "row-gone").standing(over: computer) == nil)
        await computer.moveOn()
        #expect(try await Self.chat.standing(over: computer)?.takesAnotherModel == false)
    }

    /// Exactly the recorded request goes out, and the sheet leaves once the computer has taken it.
    @Test func aTapOnALevelStartsTheChatWithIt() async throws {
        let computer = try ImportComputer(), shown = try await Shown(computer, chat: Self.chat)
        defer { shown.close() }
        let chip = try #require(shown.row("gpt-5")?.variantChips.first { $0.accessibilityLabel?.contains("low") == true })
        chip.sendActions(for: .touchUpInside)
        #expect(await shown.eventually { shown.isGone })
        let recorded = try Self.sample("retry-model-accepted").request
        let sent = await computer.sent
        #expect(sent.count == 1)
        #expect(NSDictionary(dictionary: try #require(sent.first)) == NSDictionary(dictionary: try #require(recorded["params"] as? [String: Any])))
        #expect(shown.starts == 1)
    }

    /// A key that came back makes the same model work again, so it isn't named as another one.
    @Test func theSameModelGoesWithoutItsName() async throws {
        let computer = try ImportComputer(), shown = try await Shown(computer, chat: Self.chat)
        defer { shown.close() }
        #expect(shown.sheet.picker.current?.model == "claude", "the list stands on the model that the chat came with")
        try #require(shown.row("claude")).sendActions(for: .touchUpInside)
        #expect(await shown.eventually { shown.isGone })
        #expect(await computer.sent.map { Set($0.keys) } == [["importId", "rowId"]])
    }

    @Test func aRefusalIsSaidAndTheListCanBeUsedAgain() async throws {
        let computer = try ImportComputer(), shown = try await Shown(computer, chat: Self.chat)
        defer { shown.close() }
        await computer.answer(with: .refused("invalid_params"))
        try #require(shown.row("gpt-5")).sendActions(for: .touchUpInside)
        #expect(await shown.eventually { shown.sheet.line.text == "The computer didn't change the model." })
        #expect(shown.sheet.picker.isUserInteractionEnabled && !shown.sheet.isModalInPresentation && !shown.isGone)
        await computer.answer(with: .taken)
        try #require(shown.row("gpt-5")).sendActions(for: .touchUpInside)
        #expect(await shown.eventually { shown.isGone })
        #expect(await computer.sent.count == 2)
    }

    /// Nobody sends it a second time: what the computer says about the chat decides whether it was taken.
    @Test(arguments: [true, false])
    func afterALostAnswerTheComputerIsAsked(itArrived: Bool) async throws {
        let computer = try ImportComputer(), shown = try await Shown(computer, chat: Self.chat)
        defer { shown.close() }
        await computer.answer(with: .lost(arrives: itArrived))
        try #require(shown.row("gpt-5")).sendActions(for: .touchUpInside)
        if itArrived {
            #expect(await shown.eventually { shown.isGone })
        } else {
            #expect(await shown.eventually { shown.sheet.line.text == "The connection dropped, so it's not known whether the model changed." })
            #expect(!shown.isGone)
        }
        #expect(await computer.sent.count == 1)
    }

    /// The card can be older than the chat.
    @Test func aChatThatHasStartedMeanwhileNeedsNoModel() async throws {
        let computer = try ImportComputer()
        await computer.moveOn()
        let shown = try await Shown(computer, chat: Self.chat, waitsForModels: false)
        defer { shown.close() }
        #expect(await shown.eventually { shown.isGone })
        #expect(await computer.sent.isEmpty)
    }

    /// With `MOCK_RENDER_DIR` set, the card and its list are saved as pictures.
    @Test(.enabled(if: TestRenders.isEnabled)) func pictures() async throws {
        let folder = try #require(try TestRenders.folder("imported-chat"))
        for (suffix, style) in [("", UIUserInterfaceStyle.light), ("-dark", .dark)] {
            let shown = try await Shown(try ImportComputer(), chat: Self.chat, style: style)
            defer { shown.close() }
            shown.pane.content = .start(ChatStartWords(try Self.status(), on: .init(name: "Studio", key: "studio-key")))
            func save(_ name: String) throws {
                shown.window.layoutIfNeeded()
                try UIGraphicsImageRenderer(bounds: shown.window.bounds).pngData { _ in
                    shown.window.drawHierarchy(in: shown.window.bounds, afterScreenUpdates: true)
                }.write(to: folder.appendingPathComponent("\(name)\(suffix).png"))
            }
            try save("2-list")
            shown.sheet.dismiss(animated: false)
            #expect(await shown.eventually { shown.pane.presentedViewController == nil })
            try save("1-card")
        }
    }

    /// The sheet over the page of a Fonso that has no chat.
    @MainActor private final class Shown {
        let pane = EmptyChatPane(levelWiring: .fixture(level: nil)), window: UIWindow, sheet: ImportedChatModelSheet
        private let count: Count
        var starts: Int { count.value }
        private final class Count { var value = 0 }

        init(_ computer: ImportComputer, chat: ImportedChat, waitsForModels: Bool = true, style: UIUserInterfaceStyle = .light) async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), count = Count()
            self.count = count
            window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = pane
            window.makeKeyAndVisible()
            sheet = ImportedChatModelSheet(chat, client: computer, computer: "Studio") { count.value += 1 }
            pane.present(sheet, animated: false)
            guard waitsForModels else { return }
            try #require(await eventually { self.sheet.picker.rows.count == 2 && self.sheet.viewIfLoaded?.window != nil })
        }

        var isGone: Bool { pane.presentedViewController == nil }
        func row(_ model: String) -> HeadModelRowView? { sheet.picker.rows.first { $0.choice.model == model } }
        func close() { window.isHidden = true }

        func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
            await WatchTestSupport.eventually {
                self.window.layoutIfNeeded()
                return await condition()
            }
        }
    }
}

/// A computer with the recorded import. It starts the chat again when it's asked to.
private actor ImportComputer: ManagementClient {
    enum Answer: Sendable {
        case taken, refused(String)
        /// The answer doesn't come back, and nobody can look it up.
        case lost(arrives: Bool)
    }

    nonisolated let computerID: String? = nil
    private(set) var sent: [[String: any Sendable]] = []
    private var answer = Answer.taken
    private var hasMovedOn = false
    private let stopped: Data
    private let running: Data

    init() throws {
        func reply(_ name: String) throws -> [String: Any] {
            let file = try JSONSerialization.jsonObject(with: Data(contentsOf: TestFolders.fixtures.appendingPathComponent("import-run-app-v1/\(name).json")))
            return try #require(((file as? [String: Any])?["replies"] as? [[String: Any]])?.first)
        }
        stopped = try JSONSerialization.data(withJSONObject: reply("status-model-not-usable"))
        running = try JSONSerialization.data(withJSONObject: ["import": ["rows": [reply("retry-model-accepted")["row"]]]])
    }

    func answer(with answer: Answer) { self.answer = answer }
    func moveOn() { hasMovedOn = true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .importStatus: return hasMovedOn ? running : stopped
        case .routeHeadChoices:
            #expect(params["harness"] as? String == "pi")
            return Data(#"{"catalog_version":"1","runner_module":"thalamus-pi","models":[{"provider":"anthropic","model":"claude","variants":["fast"],"service_tiers":["standard"]},{"provider":"openai","model":"gpt-5","variants":["low","high"],"default_variant":"high","service_tiers":["standard","fast"]}]}"#.utf8)
        case .displayModelNames: return Data(#"{"models":{}}"#.utf8)
        default: throw ManagementCallError(message: "no reply for \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        #expect(method == FedOperation.importRetry.rawValue)
        sent.append(params)
        switch answer {
        case .taken:
            hasMovedOn = true
            return ManagementTrackedReply(body: running, effect: "effect")
        case let .refused(code):
            throw ManagementTrackedCallError(effect: "effect", underlying: ManagementCallError(message: "its own words", code: code))
        case let .lost(arrives):
            hasMovedOn = arrives
            throw ManagementTrackedCallError(effect: "effect", underlying: FedFailure.disconnected)
        }
    }
}
