import Combine
import Foundation
import SwiftUI
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized)
@MainActor
struct IPadKeyboardDropTests {
    private final class Pages: HomePageProviding {
        final class Board: UIViewController, HomeBoardPage { var isInView = false }
        final class Chat: UIViewController, HomeChatPage {
            var isInView = false
            var paintsFirstPageGradually = false
        }

        let boards: [String: Board]
        let chats: [String: Chat]

        init(ids: [String]) {
            boards = Dictionary(uniqueKeysWithValues: ids.map { ($0, Board()) })
            chats = Dictionary(uniqueKeysWithValues: ids.map { ($0, Chat()) })
        }

        func boardController(for agentID: String) -> UIViewController { boards[agentID]! }
        func chatController(for agentID: String) -> UIViewController { chats[agentID]! }
    }

    private final class HostedSheetState: ObservableObject {
        @Published var isPresented = false
        @Published var dismissDisabled = false
    }

    private struct HostedSheetFixture: View {
        @ObservedObject var state: HostedSheetState

        var body: some View {
            Color.clear.sheet(isPresented: $state.isPresented) {
                Text("Sheet")
                    .interactiveDismissDisabled(state.dismissDisabled)
            }
        }
    }

    private func dock(_ id: String) -> DockItem {
        DockItem(agentID: id, displayName: id.uppercased(), avatar: nil, waitingCount: 0, isBlocking: false)
    }

    private func command(
        _ input: String, modifiers: UIKeyModifierFlags = .command, in commands: [UIKeyCommand]?
    ) throws -> UIKeyCommand {
        try #require(commands?.first {
            $0.input == input && $0.modifierFlags == modifiers
        })
    }

    private func perform(_ command: UIKeyCommand, on target: HomeKeyboardCommandTarget) {
        _ = target.perform(command.action, with: command)
    }

    @Test func numberCommandsFollowPadRailOrderAndOpenTheGridAndBell() throws {
        let ids = (1...10).map { "agent-\($0)" }
        let pad = PadShellViewController(
            pageProvider: Pages(ids: ids), attention: AttentionModel(), openAsk: { _ in })
        pad.setFleet(ids.map(dock), focusedID: ids[0], mainAgentID: ids[0])
        pad.loadViewIfNeeded()
        defer { pad.releasePages() }
        #expect(pad.showsGrid)

        for number in 1...9 {
            let key = try command(String(number), in: pad.keyCommands)
            #expect(key.discoverabilityTitle == "Fonso \(number)")
            perform(key, on: pad.keyboardShortcuts)
            #expect(pad.focusedAgentID == ids[number - 1])
            #expect(!pad.showsGrid)
        }

        let grid = try command("0", in: pad.keyCommands)
        #expect(grid.discoverabilityTitle == "All Fonsos")
        _ = pad.keyboardShortcuts.perform(grid.action)
        #expect(pad.showsGrid)

        var bellOpens = 0
        pad.onBell = { bellOpens += 1 }
        let bell = try command("b", in: pad.keyCommands)
        #expect(bell.discoverabilityTitle == "Needs you")
        _ = pad.keyboardShortcuts.perform(bell.action)
        #expect(bellOpens == 1)
    }

    @Test func phoneCommandsUseTheSameDockOrder() throws {
        let ids = ["birch", "aster", "clover"]
        let phone = HomeViewController(pageProvider: Pages(ids: ids))
        phone.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        phone.loadViewIfNeeded()
        phone.setFleet(ids.map(dock), focusedID: ids[0], mainAgentID: ids[0])
        defer { phone.releasePages() }

        for number in 1...ids.count {
            let key = try command(String(number), in: phone.keyCommands)
            perform(key, on: phone.keyboardShortcuts)
            #expect(phone.focusedAgentID == ids[number - 1])
        }
        #expect(phone.keyCommands?.contains { $0.input == "0" } == false)
    }

    @Test func previousAndNextAgentStopAtBothEnds() throws {
        let ids = ["a", "b", "c"]
        let pad = PadShellViewController(
            pageProvider: Pages(ids: ids), attention: AttentionModel(), openAsk: { _ in })
        pad.setFleet(ids.map(dock), focusedID: ids[0], mainAgentID: ids[0])
        pad.loadViewIfNeeded()
        defer { pad.releasePages() }

        let previous = try command("[", in: pad.keyCommands)
        let next = try command("]", in: pad.keyCommands)
        #expect(previous.discoverabilityTitle == "Previous Fonso")
        #expect(next.discoverabilityTitle == "Next Fonso")
        perform(previous, on: pad.keyboardShortcuts)
        #expect(pad.focusedAgentID == "a")
        perform(next, on: pad.keyboardShortcuts)
        #expect(pad.focusedAgentID == "b")
        perform(next, on: pad.keyboardShortcuts)
        #expect(pad.focusedAgentID == "c")
        perform(next, on: pad.keyboardShortcuts)
        #expect(pad.focusedAgentID == "c")
        perform(previous, on: pad.keyboardShortcuts)
        #expect(pad.focusedAgentID == "b")
    }

    @Test func commandReturnSendsANonEmptyDraftButNotAnEmptyOne() async throws {
        let fixture = InstantSendTests()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rig = SendingRig()
        let screen = try await fixture.screen(
            session: UUID().uuidString,
            store: SentMessageStore(directory: directory), rig: rig)
        defer {
            fixture.finish(screen)
            try? FileManager.default.removeItem(at: directory)
        }
        let send = try command("\r", in: screen.controller.keyCommands)
        #expect(send.discoverabilityTitle == "Send")
        let search = try command("f", in: screen.controller.keyCommands)
        #expect(search.discoverabilityTitle == "Search chat")

        _ = screen.controller.perform(send.action)
        #expect(screen.controller.draft.isEmpty)
        #expect(screen.controller.sentMessages.last?.text == "Instant words")
        let entered = await fixture.eventually { rig.studio.asked(InstantSendTests.enqueue).count == 1 }
        try #require(entered)
        rig.studio.letGo()
        let finished = await fixture.eventually { !screen.controller.isSending }
        try #require(finished)

        let sentCount = screen.controller.sentMessages.count
        _ = screen.controller.perform(send.action)
        #expect(screen.controller.sentMessages.count == sentCount)
        #expect(rig.studio.asked(InstantSendTests.enqueue).count == 1)
    }

    @Test func droppedPhotoUsesThePickerPipelineAndItsLimitMessage() async throws {
        let fixture = InstantSendTests()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rig = SendingRig()
        let screen = try await fixture.screen(
            session: UUID().uuidString,
            store: SentMessageStore(directory: directory), rig: rig)
        defer {
            fixture.finish(screen)
            try? FileManager.default.removeItem(at: directory)
        }
        let provider = try photoProvider(in: directory)
        #expect(screen.controller.composerContainer.interactions.contains { $0 is UIDropInteraction })

        screen.controller.stageDroppedProviders([provider])
        let first = try #require(screen.controller.stagedAttachments.first)
        #expect(screen.controller.stagedAttachments.count == 1)
        #expect(first.isPhoto)
        let prepared = await fixture.eventually {
            screen.controller.stagedAttachments.first?.preparedAttachment != nil
        }
        try #require(prepared)
        #expect(screen.controller.stagedAttachments.first?.preparedAttachment?.mime == "image/png")

        for index in 1..<ChatAttachmentLimits.fallback.maxImages {
            screen.controller.stagedAttachments.append(StagedComposerAttachment(
                attachment: MessageAttachment(
                    mime: "image/png", filename: "existing-\(index).png", data: Data([0]))))
        }
        screen.controller.stageDroppedProviders([provider])
        #expect(screen.controller.stagedAttachments.count == ChatAttachmentLimits.fallback.maxImages)
        #expect(screen.controller.sendError
            == ChatAttachmentLimits.fallback.fullMessage(for: "image/selected"))
    }

    @Test func contentTypedFileDropUsesFilesPipelineAndOwnsItsBytes() async throws {
        let fixture = InstantSendTests()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rig = SendingRig()
        let screen = try await fixture.screen(
            session: UUID().uuidString,
            store: SentMessageStore(directory: directory), rig: rig)
        defer {
            fixture.finish(screen)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bytes = Data("%PDF-1.4\nDropped file contents\n%%EOF".utf8)
        let source = directory.appendingPathComponent("source.pdf")
        try bytes.write(to: source)
        let provider = NSItemProvider()
        provider.suggestedName = "Dropped document.pdf"
        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.pdf.identifier, fileOptions: [], visibility: .all
        ) { completion in
            completion(source, false, nil)
            return nil
        }
        #expect(provider.registeredTypeIdentifiers == [UTType.pdf.identifier])

        screen.controller.stageDroppedProviders([provider])
        let staged = await fixture.eventually {
            screen.controller.stagedAttachments.contains {
                $0.preparedAttachment?.mime == "application/pdf"
            }
        }
        try #require(staged)
        let attachment = try #require(screen.controller.stagedAttachments.first?.preparedAttachment)
        #expect(attachment.filename == "Dropped document.pdf")
        #expect(attachment.data == bytes)
        let ownedFile = try #require(attachment.file)
        #expect(ownedFile.url != source)
        try FileManager.default.removeItem(at: source)
        #expect(attachment.data == bytes)

        let text = NSItemProvider(
            item: "Dropped words" as NSString, typeIdentifier: UTType.plainText.identifier)
        screen.controller.stageDroppedProviders([text])
        #expect(screen.controller.stagedAttachments.count == 1)
    }

    @Test func escapeGoesBackFromAPushedPageAndClosesASheet() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let pushed = UIViewController()
        navigation.pushViewController(pushed, animated: false)
        HomeKeyboardEscape.close(in: window)
        let popped = await InstantSendTests().eventually { navigation.topViewController === root }
        try #require(popped)

        let sheet = UIViewController()
        root.present(sheet, animated: false)
        #expect(root.presentedViewController === sheet)
        HomeKeyboardEscape.close(in: window)
        let dismissed = await InstantSendTests().eventually { root.presentedViewController == nil }
        try #require(dismissed)

        let escape = try command(
            UIKeyCommand.inputEscape, modifiers: [], in: PushAppDelegate().keyCommands)
        #expect(escape.discoverabilityTitle == "Back")
    }

    @Test func escapeSettlesHostedSwiftUISheetBindingAndAllowsReopening() async throws {
        let state = HostedSheetState()
        let host = UIHostingController(rootView: HostedSheetFixture(state: state))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        state.isPresented = true
        var shown = await InstantSendTests().eventually { host.presentedViewController != nil }
        try #require(shown)
        HomeKeyboardEscape.close(in: window)
        let dismissed = await InstantSendTests().eventually {
            !state.isPresented && host.presentedViewController == nil
        }
        try #require(dismissed)

        state.isPresented = true
        shown = await InstantSendTests().eventually { host.presentedViewController != nil }
        try #require(shown)
    }

    @Test func escapeLeavesALockedPushedPageUntilItUnlocks() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let pushed = UIViewController()
        pushed.isModalInPresentation = true
        navigation.pushViewController(pushed, animated: false)
        HomeKeyboardEscape.close(in: window)
        try await Task.sleep(for: .milliseconds(400))
        try #require(navigation.topViewController === pushed)
        pushed.isModalInPresentation = false
        HomeKeyboardEscape.close(in: window)
        try #require(await InstantSendTests().eventually { navigation.topViewController === root })
    }

    @Test func escapeLeavesInteractiveDismissDisabledSheetOpen() async throws {
        let state = HostedSheetState()
        state.dismissDisabled = true
        let host = UIHostingController(rootView: HostedSheetFixture(state: state))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        state.isPresented = true
        let shown = await InstantSendTests().eventually { host.presentedViewController != nil }
        try #require(shown)
        HomeKeyboardEscape.close(in: window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(state.isPresented)
        #expect(host.presentedViewController != nil)
    }

    @Test func droppedPhotoRendersOnRealDeskInLightAndDarkAt1180Points() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pages = HomeFixturePages()
        let palette: [UIColor] = [
            .systemTeal, .systemIndigo, .systemOrange, .systemPink,
            .systemGreen, .systemBrown, .systemPurple, .systemCyan,
        ]
        let items = (0..<12).map { index in
            DockItem(
                agentID: "agent-\(index)", displayName: "Alfonso \(index)",
                avatar: fixtureFace(color: palette[index % palette.count]),
                waitingCount: index == 3 ? 1 : 0, isBlocking: index == 3)
        }
        pages.prepare(items: items)
        // The page provider reuses the chat it creates here when the desk opens it.
        withIsolatedChatStores { _ = pages.chatController(for: "agent-0") }
        let pad = PadShellViewController(
            pageProvider: pages, attention: pages.attention, openAsk: { _ in })
        pad.chrome.summaries = pages.summaries
        pad.setAttention(count: 2, showsBell: true)
        pad.setFleet(items, focusedID: "agent-0", mainAgentID: "agent-0")
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1_180, height: 820)
        window.rootViewController = pad
        window.makeKeyAndVisible()
        pad.loadViewIfNeeded()
        // Told in this way, the pages it holds appear with it, as on an iPad.
        pad.beginAppearanceTransition(true, animated: false)
        pad.endAppearanceTransition()
        defer {
            pad.beginAppearanceTransition(false, animated: false)
            pad.endAppearanceTransition()
            pad.releasePages()
            window.isHidden = true
            window.rootViewController = nil
            try? FileManager.default.removeItem(at: directory)
        }
        pad.openBoard("agent-0")
        let chat = try #require(pad.openChat("agent-0"))
        chat.draft = ""
        chat.updateComposer()
        let loaded = await InstantSendTests().eventually {
            chat.heldMessages.count == 4 && chat.isReadyForSubmitTesting
        }
        try #require(loaded, "\(chat.heldMessages.count) messages, \(chat.readState), \(chat.availability), in a window: \(chat.view.window != nil), appearing \(chat.chatIsAppearing)")
        chat.stageDroppedProviders([try photoProvider(in: directory)])
        let prepared = await InstantSendTests().eventually {
            chat.stagedAttachments.first?.preparedAttachment != nil
        }
        try #require(prepared)
        window.layoutIfNeeded()
        pad.view.layoutIfNeeded()
        #expect(pad.view.bounds.size == CGSize(width: 1_180, height: 820))
        #expect(chat.view.bounds.width > 0 && chat.view.bounds.width < pad.view.bounds.width)
        #expect(chat.collectionView.numberOfSections > 0)
        #expect(chat.collectionView.numberOfItems(inSection: 0) > 0)

        let output = try TestRenders.folder("ipad-keyboard-drop")
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            window.layoutIfNeeded()
            pad.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(bounds: pad.view.bounds, format: format).image { _ in
                pad.view.drawHierarchy(in: pad.view.bounds, afterScreenUpdates: true)
            }
            let name = "message-bar-\(style == .dark ? "dark" : "light").png"
            let data = try #require(image.pngData())
            if let output {
                let file = output.appendingPathComponent(name)
                try data.write(to: file)
                print("iPad desk render, 1180 pt: \(file.path)")
            }
        }
    }

    private func fixtureFace(color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: 44, height: 44), format: format).image { context in
            color.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 3, y: 3, width: 38, height: 38))
            UIColor.white.withAlphaComponent(0.8).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 14, y: 12, width: 5, height: 5))
            context.cgContext.fillEllipse(in: CGRect(x: 25, y: 12, width: 5, height: 5))
        }
    }

    private func photoProvider(in directory: URL) throws -> NSItemProvider {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 100), format: format).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 80, y: 0, width: 80, height: 100))
        }
        let file = directory.appendingPathComponent("drop.png")
        try #require(image.pngData()).write(to: file)
        return try #require(NSItemProvider(contentsOf: file))
    }
}
