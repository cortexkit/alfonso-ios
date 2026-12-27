import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct ChatLoadProblemTests {
    private let rawMessage = "transcript harness 'opencode' is unsupported; canonical worker harness is 'broca'"

    /// The words the chat's page says in place of its messages.
    private static func words(_ screen: ChatScreenSupport.Screen) -> [String] {
        ChatScreenSupport.words(in: screen.controller.emptyStateView)
    }

    @Test(arguments: [
        ("invalid_request", nil, "Couldn't read this conversation from the computer. It tries again by itself."),
        ("unsupported", nil, "This chat can't be read from the computer with this version of Alfonso."),
        ("provider_unavailable", "credentials_unavailable", "This chat is still unlocking after a restart. It tries again by itself."),
        ("provider_unavailable", nil, "The computer can't be reached right now, so this chat can't be read. It tries again by itself."),
    ])
    func aRefusedChatShowsPlainWordsInsteadOfTheComputersOwn(code: String, cause: String?, sentence: String) async throws {
        let computer = ChatListComputer()
        computer.refuse(code, message: rawMessage, detail: cause.map { .object(["cause": .string($0)]) })
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        #expect(await ChatScreenSupport.eventually { Self.words(screen).contains(sentence) },
                "\(Self.words(screen)), \(screen.controller.readState), refused: \(screen.controller.list.drawing.refused != nil)")
        let words = ChatScreenSupport.words(in: screen.window).joined(separator: "\n")
        #expect(!words.contains(rawMessage) && !words.contains(code))
    }

    /// The sentence promises that the chat tries again by itself.
    @Test func aChatThatCouldNotBeReachedComesByItself() async throws {
        let computer = ChatListComputer(lines: 1)
        computer.refuse("timeout")
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        try #require(await ChatScreenSupport.eventually {
            Self.words(screen).contains(ChatLoadProblem.notReachable.sentence(computerName: nil))
        })
        computer.refuse(nil)
        #expect(await ChatScreenSupport.eventually { ChatScreenSupport.rowTexts(in: screen.window).contains("line 1") })
        #expect(screen.controller.emptyStateView.isHidden)
    }

    @Test func aStoppedProgramIsNotAComputerOutOfReach() async throws {
        let computer = ChatListComputer(lines: 1)
        let away = FedJSONValue.object(["cause": .string("runner_away"), "runner": .string("thalamus-harness")])
        computer.refuse("provider_unavailable", message: rawMessage, detail: away)
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        #expect(await ChatScreenSupport.eventually {
            Self.words(screen).contains("Third-Party Harnesses isn't running right now. The chat goes on when it's back.")
        })
        #expect(ChatLoadProblem.programAway(runner: "broca").sentence(computerName: "Studio")
            == "Model Runner isn't running right now. The chat goes on when it's back.")
        #expect(ChatLoadProblem.programAway(runner: "new-runner").sentence(computerName: nil)
            == "The chat's program isn't running right now. The chat goes on when it's back.")
    }

    /// The causes and reasons as Chat Views announced them; its recordings aren't there yet.
    @Test func aChatThatIsntBackFromTheBackupSaysWhatItWaitsFor() throws {
        func words(_ fields: [String: String]) -> String? { ChatLoadProblem(named: fields)?.sentence(computerName: "Studio") }
        for (reason, sentence) in [
            (nil, "This chat is being brought back from the backup."),
            ("restoring", "This chat is being brought back from the backup."),
            ("needs_folder", "This chat comes back once its folder is chosen on Studio. It was /home/ada/garden."),
            ("still_used", "The computer that the backup is from still uses this chat. It comes back on Studio a few minutes after CortexKit stops there."),
            ("failing", "This chat couldn't be brought back from the backup yet. CortexKit keeps trying."),
        ] as [(String?, String)] {
            var fields = ["cause": "session_restoring", "path": "/home/ada/garden"]
            fields["reason"] = reason
            #expect(words(fields) == sentence)
            // A message meanwhile waits, and says the same.
            var refusal: [String: FedJSONValue] = [
                "runnerCode": .string("session_restoring"), "class": .string("transient"), "path": .string("/home/ada/garden"),
            ]
            if let reason { refusal["cause"] = .string(reason) }
            let error = FedFailure.moduleError(code: "runner_refused", message: "", detail: .object(FedJSONObject(refusal)))
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let waits = SendProblem.forError(error, phoneIsOnline: true, at: now, computerName: "Studio")
            #expect(waits.kind == .waiting && waits.title == "Waiting for this chat to come back")
            #expect(waits.explanation == sentence + " This message goes out when the chat is back and Alfonso is open.")
        }
        let gone = FedFailure.moduleError(code: "session_not_backed_up", message: "", detail: nil)
        #expect(ChatLoadProblem(gone).sentence(computerName: "Studio")
            == "This chat's messages are missing on Studio, and the backup doesn't hold them.")
        let final = FedFailure.moduleError(code: "runner_refused", message: "", detail: .object([
            "runnerCode": .string("session_not_backed_up"), "class": .string("permanent"),
        ]))
        #expect(SendProblem.forError(final, phoneIsOnline: true, at: Date(), computerName: "Studio").kind == .refused)
        #expect(words(["cause": "a_later_cause"]) == nil)
    }

    /// While a chat is open, a short restart passes without a word.
    @Test func anOpenChatSaysThatItsProgramIsAwayOnlyAfterAWhile() async throws {
        let computer = ChatListComputer(lines: 1)
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        try #require(await ChatScreenSupport.eventually { ChatScreenSupport.rowTexts(in: screen.window).contains("line 1") })
        let away: [String: Any] = ["trouble": "provider_unavailable", "troubleDetail": ["cause": "runner_away", "runner": "broca"]]
        func saysSo() -> Bool { ChatScreenSupport.words(in: screen.window).contains { $0.contains("Model Runner isn't running right now") } }

        computer.put(.chat(isWorking: false, away))
        try #require(await ChatScreenSupport.eventually { screen.controller.seenState?.trouble == .programAway(runner: "broca") })
        #expect(!saysSo())
        computer.put(.chat(isWorking: false))
        try #require(await ChatScreenSupport.eventually { screen.controller.seenState?.trouble == nil })

        screen.controller.troubleLasts = ConversationFreshnessOverrun(
            delay: .milliseconds(20), onVisibilityChange: { [weak controller = screen.controller] in if $0 { controller?.refreshScreen() } })
        computer.put(.chat(isWorking: false, away))
        #expect(await ChatScreenSupport.eventually { saysSo() && ChatScreenSupport.rowTexts(in: screen.window).contains("line 1") })
        computer.put(.chat(isWorking: false))
        #expect(await ChatScreenSupport.eventually { !saysSo() })
    }

    /// Chat Views' own recording: the program stops while the chat is open, the app opens it anew, and the program comes back.
    @Test func theRecordedStopNamesTheProgramAndKeepsTheMessageThatFailed() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/chat-list-runner-away-v1/runner-away.json")
        let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [[String: Any]]])
        func bodies(_ name: String) throws -> [Data] { try #require(raw[name]).map { try JSONSerialization.data(withJSONObject: $0) } }
        let chat = try ChatListFollower()
        var watch: UInt64 = 0, now: UInt64 = 1
        func handle(_ event: ChatListFollower.Event, _ body: Data = Data()) throws {
            for ask in try chat.handle(event, body: body, nowMs: now).asks where ask.isWatch { watch = ask.id }
        }
        try handle(.shows(.full, between: nil)); try handle(.connection(true)); try handle(.watch(true))
        try bodies("opened").forEach { try handle(.notice(watch), $0) }
        #expect(chat.state?.trouble == nil && chat.entries.count == 3)

        var named: [ChatLoadProblem?] = []
        for body in try bodies("runnerOff") { try handle(.notice(watch), body); named.append(chat.state?.trouble) }
        #expect(named == [nil, nil, .programAway(runner: "broca")], "the first word of it doesn't say why")
        #expect(chat.entries.last?.state == .waiting)

        // The app was away, and opens the chat with its own copy.
        try handle(.connection(false)); try handle(.connection(true))
        try bodies("openedAgain").forEach { try handle(.notice(watch), $0) }
        #expect(chat.entries.map(\.name) == ["m1", "m2#k0", "m3", "c-1"] && chat.entries.last?.state == .refused)
        let refusal = try #require(raw["thenRefused"]?.first)
        let trouble = ChatListFollower.Trouble.refused(
            code: try #require(refusal["code"] as? String), message: "",
            detail: .object(["cause": .string("runner_away"), "runner": .string("broca")]))
        #expect((refusal["detail"] as? [String: String]) == ["cause": "runner_away", "runner": "broca"])
        // The first refusal passes without a word: many are over by the next try.
        try handle(.ended(watch, trouble))
        #expect(chat.trouble == nil)
        now += 60_000
        try handle(.tick)
        try handle(.ended(watch, trouble))
        #expect(chat.trouble.map { ChatLoadProblem($0) } == .programAway(runner: "broca"))
        #expect(chat.entries.last?.state == .refused, "the message stays, with its way to send it again")

        // The next try gets the same answer before it's refused. The line above the messages doesn't go and come back for it.
        now += 60_000
        try handle(.tick)
        var again = try #require(raw["openedAgain"]?.first)
        again["after"] = again["asOf"]
        try handle(.notice(watch), JSONSerialization.data(withJSONObject: again))
        #expect(chat.trouble.map { ChatLoadProblem($0) } == .programAway(runner: "broca"))
        try handle(.ended(watch, trouble))
        now += 60_000
        try handle(.tick)
        try bodies("runnerBack").forEach { try handle(.notice(watch), $0) }
        #expect(chat.trouble == nil && chat.state?.trouble == nil)
    }

    /// However the way to the computer went away, the chat calls it by one name.
    @Test func aLostWayToTheComputerIsNotAProblemOfTheChat() {
        #expect(ChatLoadProblem(ChatListFollower.Trouble.routeDead) == .notReachable)
        #expect(ChatLoadProblem(ChatListFollower.Trouble(URLError(.cannotConnectToHost))) == .notReachable)
        #expect(ChatListFollower.Trouble(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)).map { ChatLoadProblem($0) }
            == .notReachable)
    }
}

extension ChatLoadProblemTests {
    static func readCauseSamples() throws -> [(file: String, operation: FedOperation, body: Data, expected: String)] {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-read-cause-v1")
        let samples: [(String, FedOperation, Bool)] = [
            ("01-page-key-unavailable.json", .sessionTranscriptPage, true),
            ("02-details-key-unavailable.json", .sessionDetails, true),
            ("03-page-credentials-unavailable.json", .sessionTranscriptPage, true),
            ("04-page-no-cause.json", .sessionTranscriptPage, false),
            ("05-page-cause-not-a-code.json", .sessionTranscriptPage, false),
        ]
        return try samples.map { file, operation, unlocking in
            let body = try Data(contentsOf: folder.appendingPathComponent(file))
            let expected = unlocking
                ? "This chat is still unlocking after a restart. It tries again by itself."
                : "Studio can't be reached right now, so this chat can't be read. It tries again by itself."
            return (file, operation, body, expected)
        }
    }

    @Test func pinnedReadRefusalsUseOnlyTheStructuredCause() throws {
        for (file, operation, body, expected) in try Self.readCauseSamples() {
            do {
                _ = try FedManagementClient.decodeReply(body: body, method: operation.rawValue)
                Issue.record("\(file) must decode as a refused read")
            } catch let refusal as ManagementCallError {
                #expect(ChatLoadProblem(refusal).sentence(computerName: "Studio") == expected, "\(file)")
            }
        }
    }

    @Test(arguments: [FedJSONValue.string("runner_warming_up"), .integer(1)])
    func anUnrecognisedCauseKeepsTheReachabilitySentence(cause: FedJSONValue) {
        let refusal = ManagementCallError(message: "key_unavailable", code: "provider_unavailable",
                                          detail: .object(["cause": cause]))
        #expect(ChatLoadProblem(refusal).sentence(computerName: "Studio") ==
            "Studio can't be reached right now, so this chat can't be read. It tries again by itself.")
    }

    @Test func aKnownCauseDoesNotChangeOtherRefusalCodes() {
        let refusal = ManagementCallError(message: "retry", code: "timeout",
                                          detail: .object(["cause": .string("key_unavailable")]))
        #expect(ChatLoadProblem(refusal) == .notReachable)
    }

    /// Above messages that the phone still has, "this chat can't be read" would be false.
    @Test func aChatWithMessagesSaysThatNewOnesComeLater() {
        #expect(ChatLoadProblem.notReachable.sentence(computerName: "Studio", hasMessages: true)
            == "Studio can’t be reached right now. New messages come when it answers again.")
        #expect(ChatLoadProblem.notReachable.sentence(computerName: nil, hasMessages: true)
            == "The computer can’t be reached right now. New messages come when it answers again.")
        #expect(ChatLoadProblem.chatNotReadable.sentence(computerName: "Studio", hasMessages: true)
            == ChatLoadProblem.chatNotReadable.sentence(computerName: "Studio"))
    }

    @Test func aConnectionFailureNamesTheComputerAndExplainsTheRetry() {
        let error = URLError(.cannotConnectToHost)
        #expect(ChatLoadProblem(error).sentence(computerName: "home-mac") ==
            "home-mac can't be reached right now, so this chat can't be read. It tries again by itself.")
        #expect(ChatLoadProblem(UndispatchedCallError(error)) == .notReachable)
        #expect(ChatLoadProblem(FedFailure.disconnected) == .notReachable)
    }

    @Test(arguments: ["session_unknown", "not_found", "unknown_session", "session_not_found"])
    func anUnavailableChatNamesTheComputer(code: String) {
        let error = ManagementCallError(message: rawMessage, code: code)
        #expect(ChatLoadProblem(error).sentence(computerName: "home-mac") ==
            "This chat isn't available on home-mac.")
    }

    @Test(arguments: ["unsupported", "unknown_harness", "unknown_runner", "identity_unsupported", "claim_unsupported"])
    func anUnsupportedChatNamesTheComputerWithoutReadingTheMessage(code: String) {
        let error = ManagementCallError(message: "unrelated diagnostic wording", code: code)
        #expect(ChatLoadProblem(error).sentence(computerName: "home-mac") ==
            "This chat can't be read from home-mac with this version of Alfonso.")
    }

    @Test(arguments: ["invalid_params", "invalid_request", "harness_mismatch"])
    func aMalformedRequestDoesNotClaimAVersionProblem(code: String) {
        let error = ManagementCallError(message: rawMessage, code: code)
        #expect(ChatLoadProblem(error) == .other)
        #expect(ChatLoadProblem(error).sentence(computerName: "home-mac") ==
            "Couldn't read this conversation from home-mac. It tries again by itself.")
    }

    @Test(arguments: ["not_permitted", "not_exposed", "forbidden", "unauthorized"])
    func aRefusedChatNamesTheComputerAndThePhone(code: String) {
        let error = ManagementCallError(message: rawMessage, code: code)
        #expect(ChatLoadProblem(error).sentence(computerName: "home-mac") ==
            "home-mac doesn't let this phone read this chat.")
    }

    @Test func anUnknownFailureNeverUsesTheMessageAsAClassifierOrAsCopy() {
        let error = ManagementCallError(message: rawMessage, code: "new_server_code")
        #expect(ChatLoadProblem(error).sentence(computerName: "home-mac") ==
            "Couldn't read this conversation from home-mac. It tries again by itself.")
        #expect(ChatLoadProblem(ManagementCallError(message: rawMessage)) == .other)
    }

    @Test func unnamedComputersUseNeutralComputerCopy() {
        #expect(ChatLoadProblem.notReachable.sentence(computerName: nil) ==
            "The computer can't be reached right now, so this chat can't be read. It tries again by itself.")
        #expect(ChatLoadProblem.unavailable.sentence(computerName: nil) ==
            "This chat isn't available on the computer.")
        #expect(ChatLoadProblem.unsupported.sentence(computerName: nil) ==
            "This chat can't be read from the computer with this version of Alfonso.")
        #expect(ChatLoadProblem.notAllowed.sentence(computerName: nil) ==
            "The computer doesn't let this phone read this chat.")
        #expect(ChatLoadProblem.other.sentence(computerName: nil) ==
            "Couldn't read this conversation from the computer. It tries again by itself.")
    }

    private func labels(in view: UIView) -> [UILabel] {
        (view as? UILabel).map { [$0] } ?? view.subviews.flatMap { labels(in: $0) }
    }

    @Test func theFailedEmptyStateAndBannerShowOnlyPlainWordsInBothAppearances() throws {
        let problem = ChatLoadProblem(ManagementCallError(message: rawMessage, code: "invalid_request"))
        let message = problem.sentence(computerName: "home-mac")
        #expect(message == "Couldn't read this conversation from home-mac. It tries again by itself.")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            window.overrideUserInterfaceStyle = style
            let controller = UIViewController()
            let emptyState = TranscriptEmptyStateView(frame: window.bounds)
            emptyState.backgroundColor = .systemBackground
            emptyState.configure(state: .failed(message), agentLabel: "Alfonso")
            controller.view = emptyState
            window.rootViewController = controller
            window.isHidden = false
            defer { window.isHidden = true }
            emptyState.layoutIfNeeded()
            let shownLabels = labels(in: emptyState)
            #expect(shownLabels.contains { $0.text == message })
            #expect(shownLabels.allSatisfy { !($0.text ?? "").contains(rawMessage) })
            let messageLabel = try #require(shownLabels.first { $0.text == message })
            #expect(messageLabel.bounds.height >= messageLabel.font.lineHeight * 2)

            let banner = TranscriptUnreadableBannerView(frame: CGRect(
                x: 0, y: 0, width: 393, height: TranscriptUnreadableBannerView.height(for: message, width: 393)))
            banner.overrideUserInterfaceStyle = style
            banner.render(message: message)
            #expect(labels(in: banner).contains { $0.attributedText?.string == "\u{FFFC} " + message })

            let renderer = UIGraphicsImageRenderer(bounds: emptyState.bounds)
            let png = renderer.pngData { _ in
                emptyState.drawHierarchy(in: emptyState.bounds, afterScreenUpdates: true)
            }
            #expect(!png.isEmpty)
            if let directory = try TestRenders.folder("chat-load-problem-renders") {
                try png.write(to: directory.appendingPathComponent("failed-\(appearance).png"))
            }
        }
    }
}
