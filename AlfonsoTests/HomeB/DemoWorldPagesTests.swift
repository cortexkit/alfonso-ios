import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The pages of the app in the demo that ships with it. They're the real ones,
/// from the root down, over the same session that "Look around first" starts.
@MainActor
@Suite(.serialized)
struct DemoWorldPagesTests {
    // MARK: What a page mustn't say

    /// How the app's pages begin to say that something didn't work.
    private static let trouble = [
        "couldn.?t", "can.?t be (read|reached|opened|loaded|shown)", "can.?t (load|read|reach|open|show|check)", "isn.?t answering",
        "not answering", "doesn.?t (share|offer|serve|support|let)", "don.?t (share|offer)", "needs an update", "update cortexkit",
        "try(ing)? again", "retry", "not set up", "unavailable", "went wrong", "failed", "no longer", "hasn.?t confirmed", "not permitted",
        "didn.?t", "unreachable", "unreadable", "error",
    ].joined(separator: "|")

    /// Words of the world itself that would match, and those of a computer's alert switch.
    private static let ownWords = ["This is only a demo, so I can't build it.", "In the demo we can't do more than nod.",
                                   "Alert me when it isn't answering", "When this is off, the bell never lists Studio"]

    private static func labels(in window: UIWindow) -> [String] {
        window.layoutIfNeeded()
        return WindowAccessibilityTree.elements(in: window).flatMap { [$0.accessibilityLabel, $0.accessibilityValue].compactMap(\.self) }
    }

    private static func complaints(in window: UIWindow) -> [String] {
        labels(in: window).filter { label in
            !ownWords.contains { label.contains($0) }
                && label.range(of: trouble, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    // MARK: Hosting

    @MainActor
    private final class Hosted {
        let window: UIWindow
        let root: RootViewController
        private let previous: UIWindow?
        private let demo: DemoSession

        init() throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive })
            demo = DemoSession(world: try DemoWorld.load(from: #require(DemoSession.shippedWorld)))
            previous = scene.keyWindow
            root = RootViewController(
                environment: demo.environment, activity: UserActivityMonitor(), sceneState: .foregroundActive, pushReport: demo.pushReport)
            window = UIWindow(windowScene: scene)
            window.rootViewController = root
            window.makeKeyAndVisible()
        }

        func close() {
            root.dismantle()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            demo.end()
        }

        /// Home, once it knows the three Fonsos.
        func home() async throws -> (router: RootRouter, shell: any HomeShell) {
            try await shows(["Juniper"], on: "Home")
            let router = try #require(root.router)
            return (router, try #require(router.home?.shell))
        }

        /// Waits for what the page has to show, gives slower parts of it a
        /// moment more, and names every sentence that speaks of trouble.
        func shows(_ words: [String], on page: String, when isThere: () -> Bool = { true },
                   sourceLocation: SourceLocation = #_sourceLocation) async throws {
            var missing = words
            var arrived = false
            // A page is there within a second here. GitHub's machines have needed more than fifteen.
            let deadline = ContinuousClock.now + .seconds(60)
            repeat {
                try await Task.sleep(for: .milliseconds(50))
                let labels = labels(in: window)
                missing = words.filter { word in !labels.contains { $0.localizedCaseInsensitiveContains(word) } }
                arrived = isThere() && missing.isEmpty
            } while !arrived && ContinuousClock.now < deadline
            if !arrived {
                Issue.record("\(page) doesn't show \(missing). It shows \(labels(in: window).prefix(60))", sourceLocation: sourceLocation)
            }
            try await Task.sleep(for: .milliseconds(1_200))
            // While something is still on its way, a page can say so. It only mustn't stay.
            while !complaints(in: window).isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
            for complaint in complaints(in: window) {
                Issue.record("\(page) says: \(complaint)", sourceLocation: sourceLocation)
            }
        }
    }

    private static func hosted(_ test: (Hosted) async throws -> Void) async throws {
        try await withOwnStoresInUse {
            let hosted = try Hosted()
            defer { hosted.close() }
            try await test(hosted)
        }
    }

    // MARK: Pages

    @Test func homeAndTheFonsos() async throws {
        try await Self.hosted { hosted in
            // The demo's own settings, which are gone with it.
            let settings = AppStores.current.settings
            let (_, shell) = try await hosted.home()
            let boards = [
                "Juniper": ["Two hotels fit.", "A weekend in Porto", "Shall I keep the later train on Sunday?"],
                "Cedar": ["Putting today's breads", "The bakery's new website"],
                "Maple": ["The email to Rosa is ready to go.", "Letters", "Reminders"],
            ]
            for fonso in try StudioWorld.fonsos() {
                shell.openBoard(fonso.id)
                try await hosted.shows([fonso.name] + (boards[fonso.name] ?? []), on: "\(fonso.name)'s board")
            }
            settings.set(AgentPageTab.artifacts.rawValue, forKey: AgentPageTab.storageKey)
            for fonso in try StudioWorld.fonsos().reversed() {
                shell.openBoard(fonso.id)
                try await hosted.shows(fonso.name == "Cedar" ? ["The new front page"] : [fonso.name], on: "\(fonso.name)'s artifacts")
            }
            for fonso in try StudioWorld.fonsos() {
                shell.openDetails(fonso.id)
                try await hosted.shows([fonso.name], on: "\(fonso.name)'s details")
            }
        }
    }

    @Test(arguments: ["Juniper", "Cedar", "Maple"]) func theChat(_ name: String) async throws {
        try await Self.hosted { hosted in
            let (_, shell) = try await hosted.home()
            let fonso = try StudioWorld.fonso(name)
            let chat = try #require(shell.openChat(fonso.id))
            let last = ["Juniper": "Two fit, and both have a free room", "Cedar": "You write them on a list the evening before",
                        "Maple": "it waits for your yes"][name] ?? ""
            try await hosted.shows([], on: "\(name)'s chat") {
                chat.sessionRoute == .occipital && chat.heldMessages.contains { $0.text.contains(last) }
            }
            #expect(chat.heldMessages.contains { $0.text.contains(last) }, "\(name)'s chat")
            #expect(chat.readProblem == nil)
            #expect(chat.readState == .empty || !chat.heldMessages.isEmpty)
            #expect(!chat.offersVoiceCall && !chat.voiceRecordingOffered && !chat.attachOffered && chat.creaturePanelTiles.isEmpty)
            // Every step opens to what it was given and what it gave back.
            for call in chat.heldMessages.flatMap(\.toolCalls) where call.messageOrdinal != nil {
                let whole = await chat.wholeCall(for: call)
                #expect(whole?.output?.isEmpty == false, "\(name)'s step \(call.name)")
            }
        }
    }

    @Test func theMenusSections() async throws {
        try await Self.hosted { hosted in
            let (router, shell) = try await hosted.home()
            let sections: [(HomeSection, String, [String])] = [
                (.rooms, "Rooms", ["Opening weekend"]), (.computers, "Computers", ["Studio"]),
                (.flows, "Automations", ["Morning note"]), (.quotas, "Quotas", ["you@example.com"]),
            ]
            for (section, name, words) in sections {
                shell.show(section)
                try await hosted.shows(words, on: name) { shell.section == section }
            }
            shell.show(.alfonsos)
            let key = try #require(try StudioWorld.world().computers.first?.key)
            let room = try StudioWorld.onlyThing(of: FedOperation.roomsPost.rawValue)
            let juniper = try StudioWorld.fonso("Juniper")
            let routes: [(RootRoute, String, [String])] = [
                (.room(RoomRoute(roomID: room)), "The room", ["Then I'll ask the neighbour to keep the key until noon."]),
                (.computer(.computer(computerKey: key)), "The computer's page", ["Studio"]),
                (.budgets(BudgetsRoute()), "Spending", []),
                (.permissions(.holders), "Permissions", ["Maple"]),
                (.signIns(.overview()), "Sign-ins & keys", ["Calendar", "Mail"]),
                (.settings(.settings), "Settings", []),
                (.lookAndFeel, "Look & Feel", []),
                (.details(DetailsRoute(computerKey: key, harness: "broca", session: juniper.session, runner: "broca",
                                       agentName: juniper.name, tint: .neutral, agentID: juniper.id)), "Juniper's chat details", []),
            ]
            for (route, name, words) in routes {
                router.open(route)
                try await hosted.shows(words, on: name) {
                    router.navigation.viewControllers.count == 2 && router.navigation.transitionCoordinator == nil
                }
                if let signIns = router.navigation.topViewController as? SignInsHome {
                    #expect(!AppStores.current.canUsePhoneKeys)
                    #expect(!signIns.view.subviews.contains { $0 is PaperTabs })
                    signIns.select(.secrets)
                    #expect(signIns.selected == .signIns && signIns.secrets == nil)
                }
                router.navigation.popToRootViewController(animated: false)
            }
        }
    }

    @Test func theBellTheQuestionAndTheApproval() async throws {
        try await Self.hosted { hosted in
            let (router, _) = try await hosted.home()
            router.attentionList.tab = .all
            router.attentionList.isPresented = true
            try await hosted.shows(["Shall I keep the later train on Sunday?", "Send this email?", "The photos load twice as fast now."],
                                   on: "The bell") { hosted.root.currentCover == .bell }
            router.attentionList.isPresented = false
            try await hosted.shows([], on: "Home after the bell") { hosted.root.currentCover == nil }

            let routes: [(RootRoute, String, [String])] = [
                (.ask(AskRoute(requestID: try StudioWorld.onlyThing(of: FedOperation.askPersistAnswer.rawValue))), "The question",
                 ["Shall I keep the later train on Sunday?", "It decides whether you have Sunday afternoon in Porto.",
                  "Keep the later train", "Take the earlier one"]),
                (.elicitation(ElicitationRoute(elicitationID: try StudioWorld.onlyThing(of: FedOperation.consentAnswer.rawValue))),
                 "The approval", ["Send this email?", "rosa@example.com", "Dear Rosa,", "Send", "Don't send"]),
            ]
            for (route, name, words) in routes {
                router.open(route)
                try await hosted.shows(words, on: name) {
                    router.navigation.viewControllers.count == 2 && router.navigation.transitionCoordinator == nil
                }
                router.navigation.popToRootViewController(animated: false)
            }
        }
    }
}
