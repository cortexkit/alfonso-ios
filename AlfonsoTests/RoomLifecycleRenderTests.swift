import AvatarKit
import Testing
import SubcFed
import UIKit
@testable import Alfonso

@Suite(.serialized) @MainActor
struct RoomLifecycleRenderTests {
    private func model(lifecycleActions: RoomLifecycleActions? = nil) async throws -> RoomsViewModel {
        let renderer = AvatarRenderer()
        let directory = AgentCreatureDirectory()
        let names = ["ALF", "Scout", "Hazel"]
        let genomes = ["9874ac90a64ce488cbf0ac1a21a3ce95", "abcdef01234567899876543210fedcba", "123456789abcdef00fedcba987654321"]
        var agents: [AgentCreatureDirectory.Agent] = []
        for index in names.indices {
            let avatar = ResolvedAgentAvatar(agentId: names[index], fingerprint: "room-render-\(index)",
                genome: String(repeating: genomes[index], count: 64), type: classicAvatarType, version: 2)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 2)
            await renderer.prepare([request])
            let creature = try #require(renderer.image(request))
            agents.append(.init(agentID: names[index], name: names[index],
                harness: index == 1 ? "opencode" : "test",
                session: index == 1 ? "ses_vector_scout" : "s\(index)", creature: creature))
        }
        directory.update(agents)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/rooms-operator-v1/lifecycle/read.json")
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root)) as? [String: Any])
        let reply = try JSONSerialization.data(withJSONObject: try #require(sample["reply"]))
        let model = RoomsViewModel(clients: [LifecycleRenderClient(reply: reply)], computerKeys: ["render-computer"],
            creatures: directory, lifecycleActions: lifecycleActions)
        await model.openRoom("<room-id>")
        return model
    }

    @Test func exportsTheRoomLifecycleAtPhoneWidthInBothAppearances() async throws {
        let model = try await model()
        let filled = NewRoomDraft(title: "A place for the next idea", joinPolicy: "open",
                                  invitees: ["ALF", "Scout", "Hazel"].map { .init(agentID: $0, name: $0) })
        let pendingActions = RoomLifecycleActions()
        do {
            _ = try await pendingActions.perform(.init(kind: .create, draft: filled),
                computer: "render-computer", client: LifecycleLostReplyClient())
        } catch {}
        let pendingModel = try await self.model(lifecycleActions: pendingActions)
        #expect(pendingModel.pendingCreation(computer: 0) == filled)
        let cases: [(String, () -> UIViewController)] = [
            ("new-room-empty", { NewRoomSheet(model: model) }),
            ("new-room-filled", { NewRoomSheet(model: model, draft: filled) }),
            ("title-refusal", { NewRoomSheet(model: model, validatesTitle: true) }),
            ("room-actions", { RoomMembersSheet(model: model) }),
            ("leave-confirmation", { RoomLifecycleControls.confirmation(kind: .leave, title: "Fleet") }),
            ("adjourn-confirmation", { RoomLifecycleControls.confirmation(kind: .adjourn, title: "Fleet") }),
            ("pending-create", { NewRoomSheet(model: pendingModel) }),
        ]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("room-create-renders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        print("room lifecycle render directory: \(folder.path)")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            for (name, make) in cases {
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
                window.overrideUserInterfaceStyle = style
                let host = UIViewController()
                host.view.backgroundColor = AgentPagePalette.UIColors.paper
                window.rootViewController = host
                window.makeKeyAndVisible()
                host.present(make(), animated: false)
                host.view.frame = window.bounds
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                try await Task.sleep(for: .milliseconds(400))
                host.view.layoutIfNeeded()
                if name == "pending-create" {
                    let inputs = Self.inputTexts(in: window)
                    #expect(inputs.contains("A place for the next idea"), "the pending title wasn't prefilled: \(inputs)")
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                format.preferredRange = .standard
                let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let data = try #require(image.pngData())
                #expect(image.size == CGSize(width: 390, height: 844))
                #expect(data.count > 8_000, "\(name) rendered too little content")
                let appearance = style == .light ? "light" : "dark"
                try data.write(to: folder.appendingPathComponent("\(name)-\(appearance).png"))
                window.isHidden = true
            }
        }
    }

    private static func inputTexts(in view: UIView) -> [String] {
        let text: String?
        if let input = view as? UITextField { text = input.text }
        else if let input = view as? UITextView { text = input.text }
        else { text = nil }
        return (text.map { [$0] } ?? []) + view.subviews.flatMap { inputTexts(in: $0) }
    }

    @Test func roomsOwnsItsTitleRowPlus() throws {
        let pages = LifecyclePages()
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        home.show(.rooms)
        #expect(home.sectionAddButton.isHidden)
        var creations = 0
        home.setSectionAddAction { creations += 1 }
        #expect(!home.sectionAddButton.isHidden)
        #expect(home.sectionAddButton.accessibilityLabel == "New room")
        home.sectionAddButton.sendActions(for: .touchUpInside)
        #expect(creations == 1)
        home.show(.computers)
        #expect(home.sectionAddButton.isHidden)
    }

    /// After the computer refuses a create because its hub link isn't ready,
    /// New room shows one line, keeps the action disabled until the refusal's
    /// delay passes without sending anything, and a tap after it resends the
    /// same request.
    @Test func aHubNotReadyCreateKeepsTheActionDisabledUntilItsDelayPasses() async throws {
        let gate = RoomCreateSleepGate()
        let actions = RoomLifecycleActions(sleep: { await gate.sleep($0) })
        let client = try HubNotReadyClient()
        let model = RoomsViewModel(clients: [client], computerNames: ["Studio"], computerKeys: ["render-computer"], lifecycleActions: actions)
        let sheet = NewRoomSheet(model: model, draft: NewRoomDraft(title: "Channel before the hub"), candidates: { _ in [] })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = sheet
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        func action() -> PaperButton? {
            Self.views(in: sheet.view).compactMap { $0 as? PaperButton }
                .first { ["Create room", "Try again", SharedRoomWording.creating].contains($0.title) }
        }
        func lines() -> [String] {
            window.layoutIfNeeded()
            return Self.views(in: sheet.view).compactMap { ($0 as? UILabel)?.text }
        }
        let sentence = "Shared rooms aren't ready on Studio yet. Try again in a moment."

        try #require(action()?.isEnabled == true)
        action()?.sendActions(for: .touchUpInside)
        await RoomCreateSleepGate.until { client.requests.count == 1 && action()?.title == "Try again" }
        await gate.untilAsked()
        #expect(gate.requested == [.seconds(1)])
        #expect(action()?.title == "Try again")
        #expect(action()?.isEnabled == false, "Create was enabled before the delay passed")
        #expect(lines().filter { $0 == sentence }.count == 1)
        #expect(!lines().contains { $0.contains("isn't confirmed yet") }, "New room showed a second line: \(lines())")
        // A disabled control ignores taps; a direct send must not resend either.
        action()?.sendActions(for: .touchUpInside)
        #expect(client.requests.count == 1)

        gate.release()
        await RoomCreateSleepGate.until { action()?.isEnabled == true }
        #expect(action()?.isEnabled == true, "Create stayed disabled after the delay passed")
        #expect(client.requests.count == 1, "the create was resent without a tap")
        #expect(lines().filter { $0 == sentence }.count == 1)

        // The gate stays released after the first wait, which would let the
        // second refusal's delay pass at once; hold it so that wait can be seen.
        gate.hold()
        action()?.sendActions(for: .touchUpInside)
        await RoomCreateSleepGate.until {
            client.requests.count == 2 && gate.requested.count == 2 && action()?.title == "Try again"
        }
        #expect(client.requests.count == 2)
        #expect(client.requests.first == client.requests.last, "the retry changed the request or its sendId")
        #expect(gate.requested == [.seconds(1), .seconds(1)])
        #expect(action()?.title == "Try again")
        #expect(action()?.isEnabled == false, "the second refusal starts a new wait")
        gate.release()
    }

    private static func views(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    private static let hubSentence = "Shared rooms aren't ready on Studio yet. Try again in a moment."

    private static func host(_ sheet: NewRoomSheet) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = sheet
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private static func createAction(in sheet: NewRoomSheet) -> PaperButton? {
        views(in: sheet.view).compactMap { $0 as? PaperButton }
            .first { ["Create room", "Try again", SharedRoomWording.creating].contains($0.title) }
    }

    private static func lines(in sheet: NewRoomSheet) -> [String] {
        sheet.view.window?.layoutIfNeeded()
        return views(in: sheet.view).compactMap { ($0 as? UILabel)?.text }
    }

    /// New room opened again during the wait has not seen the refusal itself,
    /// yet still shows only the hub sentence, with Create disabled until the
    /// wait passes.
    @Test func newRoomReopenedDuringTheWaitShowsTheHubSentenceWithCreateDisabled() async throws {
        let gate = RoomCreateSleepGate()
        let actions = RoomLifecycleActions(sleep: { await gate.sleep($0) })
        let client = try HubNotReadyClient()
        let model = RoomsViewModel(clients: [client], computerNames: ["Studio"], computerKeys: ["render-computer"], lifecycleActions: actions)
        let draft = NewRoomDraft(title: "Channel before the hub")
        _ = try? await model.createRoom(draft, computer: 0)
        try #require(model.isCreateWaiting(draft, computer: 0))

        let sheet = NewRoomSheet(model: model, candidates: { _ in [] })
        let window = try Self.host(sheet)
        defer { window.isHidden = true; window.rootViewController = nil }
        #expect(Self.inputTexts(in: sheet.view).contains("Channel before the hub"))
        #expect(Self.createAction(in: sheet)?.title == "Try again")
        #expect(Self.createAction(in: sheet)?.isEnabled == false, "Create was enabled before the delay passed")
        #expect(Self.lines(in: sheet).filter { $0 == Self.hubSentence }.count == 1)
        #expect(!Self.lines(in: sheet).contains { $0.contains("isn't confirmed yet") },
            "the refused create was shown as unconfirmed: \(Self.lines(in: sheet))")

        await gate.untilAsked()
        gate.release()
        await RoomCreateSleepGate.until { Self.createAction(in: sheet)?.isEnabled == true }
        #expect(Self.createAction(in: sheet)?.isEnabled == true, "Create stayed disabled after the delay passed")
        #expect(Self.lines(in: sheet).filter { $0 == Self.hubSentence }.count == 1)
        #expect(!Self.lines(in: sheet).contains { $0.contains("isn't confirmed yet") })
        #expect(client.requests.count == 1, "the create was resent without a tap")
    }

    /// After a relaunch the saved refusal still reads as not created, and
    /// Create is enabled because the delay is long over.
    @Test func newRoomAfterARelaunchShowsTheHubSentenceWithCreateEnabled() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = folder.appendingPathComponent("pending.json")
        let gate = RoomCreateSleepGate()
        let client = try HubNotReadyClient()
        let before = RoomsViewModel(clients: [client], computerKeys: ["render-computer"],
            lifecycleActions: RoomLifecycleActions(storageURL: journal, sleep: { await gate.sleep($0) }))
        let draft = NewRoomDraft(title: "Channel before the hub")
        _ = try? await before.createRoom(draft, computer: 0)
        try #require(before.isCreateHubNotReady(draft, computer: 0))
        gate.release()

        let model = RoomsViewModel(clients: [client], computerNames: ["Studio"], computerKeys: ["render-computer"],
            lifecycleActions: RoomLifecycleActions(storageURL: journal))
        let sheet = NewRoomSheet(model: model, candidates: { _ in [] })
        let window = try Self.host(sheet)
        defer { window.isHidden = true; window.rootViewController = nil }
        #expect(Self.inputTexts(in: sheet.view).contains("Channel before the hub"))
        #expect(Self.createAction(in: sheet)?.title == "Try again")
        #expect(Self.createAction(in: sheet)?.isEnabled == true, "Create stayed disabled after a relaunch")
        #expect(Self.lines(in: sheet).filter { $0 == Self.hubSentence }.count == 1)
        #expect(!Self.lines(in: sheet).contains { $0.contains("isn't confirmed yet") },
            "the refused create was shown as unconfirmed: \(Self.lines(in: sheet))")
    }

    @Test func choosingAComputerKeepsTheTypedRoomAndClearsOnlyItsInvitedFonsos() throws {
        let client = LifecycleLostReplyClient()
        let model = RoomsViewModel(clients: [client, client], computerNames: ["Home", "Studio"],
                                   computerKeys: ["home", "studio"], lifecycleActions: RoomLifecycleActions())
        let sheet = NewRoomSheet(model: model, draft: NewRoomDraft(invitees: [.init(agentID: "scout", name: "Scout")]),
                                 candidates: { _ in [] })
        let window = try Self.host(sheet)
        defer { window.isHidden = true; window.rootViewController = nil }
        try Self.type("Canary week", in: sheet)
        try Self.tap("Open", in: sheet)

        try Self.tap("Home", in: sheet)
        #expect(Self.inputTexts(in: sheet.view).contains("Canary week"))
        #expect(Self.lines(in: sheet).contains("Any of your Fonsos can join."))
        #expect(Self.lines(in: sheet).contains("1 selected"), "a tap on the selected computer changed the invitations")

        try Self.tap("Studio", in: sheet)
        #expect(Self.inputTexts(in: sheet.view).contains("Canary week"))
        #expect(Self.lines(in: sheet).contains("Any of your Fonsos can join."))
        #expect(Self.lines(in: sheet).contains("0 selected"), "a Fonso from the other computer stayed invited")
    }

    @Test func aPendingCreationFillsTheFormOnItsComputerWithoutReplacingWhatWasTyped() async throws {
        let client = LifecycleLostReplyClient()
        let actions = RoomLifecycleActions()
        let model = RoomsViewModel(clients: [client, client], computerNames: ["Home", "Studio"],
                                   computerKeys: ["home", "studio"], lifecycleActions: actions)
        let sheet = NewRoomSheet(model: model, candidates: { _ in [] })
        let window = try Self.host(sheet)
        defer { window.isHidden = true; window.rootViewController = nil }
        try Self.type("Canary week", in: sheet)
        let pending = NewRoomDraft(title: "Fleet", joinPolicy: "open")
        _ = try? await model.createRoom(pending, computer: 1)
        try #require(model.pendingCreation(computer: 1) == pending)

        try Self.tap("Studio", in: sheet)
        #expect(Self.inputTexts(in: sheet.view).contains("Fleet"))
        #expect(Self.lines(in: sheet).contains("Any of your Fonsos can join."))

        try Self.tap("Home", in: sheet)
        #expect(Self.inputTexts(in: sheet.view).contains("Canary week"))
        #expect(Self.lines(in: sheet).contains("Only invited members can join."))
    }

    private static func type(_ title: String, in sheet: NewRoomSheet) throws {
        let input = try #require(views(in: sheet.view).compactMap { $0 as? UITextView }
            .first { $0.accessibilityLabel == "Room title" })
        input.text = title
        sheet.textViewDidChange(input)
    }

    private static func tap(_ title: String, in sheet: NewRoomSheet) throws {
        try #require(views(in: sheet.view).compactMap { $0 as? PaperButton }.first { $0.title == title })
            .sendActions(for: .touchUpInside)
    }
}

private final class LifecycleRenderClient: ManagementClient, @unchecked Sendable {
    let reply: Data
    init(reply: Data) { self.reply = reply }
    func call(method: String, params: [String: any Sendable]) async throws -> Data { reply }
}

private struct LifecycleLostReplyClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw ManagementCallError(message: "lost reply")
    }
}

/// Refuses every create with the recorded hub-not-ready refusal and records
/// each create request's wire bytes.
@MainActor private final class HubNotReadyClient: ManagementClient {
    private let refusal: Data
    private(set) var requests: [Data] = []
    init() throws {
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/rooms-operator-v1/lifecycle/refused-create-hub-not-ready.json")
        let recorded = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sample)) as? [String: Any])
        refusal = try JSONSerialization.data(withJSONObject: ["error": try #require(recorded["error"])])
    }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.roomsCreate.rawValue else { return Data(#"{"rooms":[]}"#.utf8) }
        let wire = try FedManagementClient.wireParams(params, harness: "ck-app", sessionID: "ambient",
            callerDirectory: "/ambient", method: method).jsonData()
        requests.append(try JSONSerialization.data(withJSONObject: try JSONSerialization.jsonObject(with: wire),
            options: [.sortedKeys]))
        return try FedManagementClient.decodeReply(body: refusal, method: method)
    }
}

@MainActor private final class LifecyclePages: HomePageProviding {
    func boardController(for agentID: String) -> UIViewController { UIViewController() }
    func chatController(for agentID: String) -> UIViewController { UIViewController() }
}
