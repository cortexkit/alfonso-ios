import Testing
import UIKit
@testable import Alfonso

enum PhoneOperationsPictureFixture {
    static let computer = "home-mac"
    static let chatID = "chat"
    static let uploadsID = "uploads"

    static func answer() -> PhoneOperations {
        let chat = module(chatID, "Chat Views", "on", groups: [
            .init(id: "read", title: "Read chats", description: "Read conversations and their messages.", state: "on", operations: []),
            .init(id: "send", title: "Send messages", description: "Send messages in chats and reply to earlier messages.", state: "on", operations: []),
            .init(id: uploadsID, title: "Uploads", description: "Send and manage files attached to chats.", state: "mixed", operations: [
                operation("upload.begin", "Start an upload", "Open an upload for a file."),
                operation("upload.part", "Send a file part", "Send one part of a file being uploaded."),
                operation("upload.status", "Check an upload", "See which parts of an upload have arrived."),
                operation("upload.abort", "Cancel an upload", "Stop an upload before it finishes.", state: "off"),
                operation("upload.finish_batch", nil, "Finish a batch of uploads.", state: "off"),
                operation("voice.message", "Make a voice message", nil, state: "unavailable", reason: "requires_unavailable",
                          requires: [.init(module: "voice", surface: "tool", name: "message")]),
            ]),
        ], operations: [
            operation("chat.rename", "Rename a chat", "Change the name shown for a chat."),
            operation("chat.read", "Mark a chat as read", "Clear the unread marker for a chat.", state: "off"),
        ])
        return PhoneOperations(modules: [
            module("agent", "Agent Coordination", "mixed"), chat,
            module("context", "Context and Memory Manager", "mixed", viewOnly: true),
            module("voice", "Voice and Media", "on"), module("approvals", "Approvals", "on"),
            module("projects", "Fonsos and Projects", "mixed", viewOnly: true),
            module("vault", "Credential Vault", "mixed"), module("automation", "Automations", "off"),
        ])
    }

    static func module(_ id: String, _ displayName: String, _ state: String, viewOnly: Bool = false,
                       groups: [PhoneOperations.Group] = [], operations: [PhoneOperations.Operation] = []) -> PhoneOperations.Module {
        .init(id: id, displayName: displayName, state: state, viewOnly: viewOnly, groups: groups, operations: operations)
    }

    private static func operation(_ name: String, _ title: String?, _ description: String?, state: String = "on",
                                  reason: String? = nil, requires: [PhoneOperations.Requirement] = []) -> PhoneOperations.Operation {
        .init(name: name, surface: "tool", title: title, description: description, kind: "change", state: state,
              reason: reason, requires: requires)
    }
}

@MainActor @Suite(.serialized)
struct PhoneOperationsRenderingTests {
    @Test(arguments: [false, true])
    func aComputersPageSaysThatItsIdentityHasChanged(hasNewIdentity: Bool) throws {
        let model = ComputersModel()
        model.update([.init(key: "home", name: "Studio", state: .answering, agentCount: 4)])
        let page = ComputerScreen(computerKey: "home", model: model, attention: AttentionModel(), snapshot: .init(isReady: true, connectedVia: .lanDirect),
                                  canRemove: { true }, hasNewIdentity: { hasNewIdentity })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        let said = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        #expect(said.contains { $0.hasPrefix("The identity of Studio has changed since you paired it") } == hasNewIdentity)
        #expect(said.contains("Remove from this phone"))
    }

    @Test func rendersFourPagesInLightDarkAndLargestAccessibilitySize() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("phone-operation-list")
        let navigator = ScreenNavigator(open: { _ in }, close: {})
        let computer = PhoneOperationsPictureFixture.computer
        let answer = PhoneOperationsPictureFixture.answer()
        for (appearance, category, suffix) in [
            (UIUserInterfaceStyle.light, UIContentSizeCategory.large, "light"),
            (.dark, .large, "dark"), (.light, .accessibilityExtraExtraExtraLarge, "axxxl"),
        ] {
            let visit = PhoneOperationsVisit(computerName: computer, client: nil, answer: answer)
            let chat = PhoneOperationModuleRoute(visit: visit, moduleID: PhoneOperationsPictureFixture.chatID, title: "Chat Views")
            let uploads = PhoneOperationGroupRoute(visit: visit, moduleID: chat.moduleID,
                                                    groupID: PhoneOperationsPictureFixture.uploadsID, title: "Uploads")
            let model = ComputersModel()
            model.update([.init(key: "home", name: computer, state: .answering, agentCount: 4)])
            let detail = ComputerScreen(computerKey: "home", model: model, attention: AttentionModel(),
                                        snapshot: .init(isReady: true, connectedVia: .lanDirect), canRemove: { true }, operations: visit)
            var pages: [(String, MenuScrollPage, String)] = [
                ("computer-page", detail, computer),
                ("modules", PhoneOperationsPage(visit: visit, level: .modules, navigator: navigator),
                 "What this phone may use on home-mac"),
                ("module-chat-views", PhoneOperationsPage(visit: visit, level: .module(chat), navigator: navigator), "Chat Views"),
                ("group-uploads", PhoneOperationsPage(visit: visit, level: .group(uploads), navigator: navigator), "Uploads"),
            ]
            if appearance == .light, category == .large {
                let checked = try #require(Calendar.current.date(bySettingHour: 10, minute: 42, second: 0, of: Date()))
                let stale = PhoneOperationsVisit(computerName: computer, client: nil, answer: answer, checkedAt: checked, failed: true)
                pages.append(("modules-not-answering", PhoneOperationsPage(visit: stale, level: .modules, navigator: navigator),
                              "Not checked since \(checked.formatted(date: .omitted, time: .shortened))"))
            }
            for (name, page, title) in pages {
                let window = UIWindow(windowScene: scene)
                window.frame = scene.screen.bounds
                window.overrideUserInterfaceStyle = appearance
                window.traitOverrides.preferredContentSizeCategory = category
                window.rootViewController = page
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
                window.layoutIfNeeded()
                let capture = try UIKitComparison.capture(window)
                #expect(!capture.png.isEmpty)
                #expect(WindowAccessibilityTree.elements(in: window).contains { $0.accessibilityLabel == title })
                if category.isAccessibilityCategory {
                    try checkLargestSize(page, name: name)
                }
                if let folder {
                    let name = "\(name)-\(suffix)"
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
                    try capture.writeAccessibility(to: folder, named: name)
                }
            }
        }
    }

    private func checkLargestSize(_ page: MenuScrollPage, name: String) throws {
        if name == "modules" {
            let labels = descendants(page.view).compactMap { $0 as? UILabel }
            let heading = try #require(labels.first { $0.accessibilityLabel == "What this phone may use on home-mac" })
            #expect(heading.attributedText?.string.contains("home\u{2060}-\u{2060}mac") == true)
            let title = try #require(labels.first { ($0.attributedText?.string ?? $0.text) == "Agent Coordination" })
            let state = try #require(labels.first { ($0.attributedText?.string ?? $0.text) == "Some on" })
            #expect(title.convert(title.bounds, to: page.view).maxY <= state.convert(state.bounds, to: page.view).minY)
            #expect(title.lineBreakMode == .byWordWrapping)
            let word = ("Coordination" as NSString).size(withAttributes: [.font: title.font as Any]).width
            #expect(word <= title.bounds.width)
        }
        if name == "group-uploads" {
            let labels = descendants(page.view).compactMap { $0 as? UILabel }
            let code = try #require(labels.first { $0.accessibilityLabel == "upload.finish_batch" })
            let font = try #require(code.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            #expect(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
            #expect(("upload.finish_batch" as NSString).size(withAttributes: [.font: font]).width <= code.bounds.width)
        }
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap { descendants($0) } }

    @Test func catalogMetadataRendersInLightDarkAndLargestAccessibilitySize() async throws {
        let answer = try #require(PhoneOperationsCatalogFixture.read()[PhoneOperationsCatalogFixture.withMetadata])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("catalog-metadata")
        let navigator = ScreenNavigator(open: { _ in }, close: {})
        let visit = PhoneOperationsVisit(computerName: "home-mac", client: nil, answer: answer)
        let notes = PhoneOperationModuleRoute(visit: visit, moduleID: "remote", title: "Notes")
        let editing = PhoneOperationGroupRoute(visit: visit, moduleID: "remote", groupID: "editing", title: "Edit notes")
        let model = ComputersModel()
        model.update([.init(key: "home", name: visit.computerName, state: .answering, agentCount: 4)])
        let pages: [(String, PhoneOperationsPage.Level?, [String])] = [
            ("computer-page", nil, ["What this phone may use"]),
            ("modules", .modules, ["Media", "Notes"]),
            ("module-notes", .module(notes), [
                "Edit notes, Make changes to notes on this computer.",
                "ambiguous, Not available: needs shadow",
                "draft.open, Management operation: draft.open, On",
                "missing, Not available: needs unknown",
            ]),
            ("group-editing", .group(editing), [
                "Write notes, Management operation: write, On",
                "Write notes, Tool: write, On",
            ]),
        ]
        for (appearance, category, suffix) in [
            (UIUserInterfaceStyle.light, UIContentSizeCategory.large, "light"),
            (.dark, .large, "dark"), (.light, .accessibilityExtraExtraExtraLarge, "axxxl"),
        ] {
            for (name, level, rows) in pages {
                let page: MenuScrollPage
                if let level {
                    page = PhoneOperationsPage(visit: visit, level: level, navigator: navigator)
                } else {
                    page = ComputerScreen(computerKey: "home", model: model, attention: AttentionModel(),
                                          snapshot: .init(isReady: true, connectedVia: .lanDirect), canRemove: { true }, operations: visit)
                }
                let window = UIWindow(windowScene: scene)
                window.frame = scene.screen.bounds
                window.overrideUserInterfaceStyle = appearance
                window.traitOverrides.preferredContentSizeCategory = category
                window.rootViewController = page
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
                window.layoutIfNeeded()

                let elements = WindowAccessibilityTree.elements(in: window)
                #expect(elements.compactMap(\.accessibilityLabel).filter { rows.contains($0) } == rows)
                if case .module? = level {
                    let group = try #require(elements.first { $0.accessibilityLabel == rows[0] })
                    #expect(group.accessibilityTraits.contains(.button))
                    #expect(group.accessibilityValue == "All on")
                    try checkCatalogFallbackStyling(page)
                } else if level == nil {
                    let entry = try #require(elements.first { $0.accessibilityLabel == rows[0] })
                    #expect(entry.accessibilityTraits.contains(.button))
                    #expect(entry.accessibilityValue == "2 modules")
                }
                let capture = try UIKitComparison.capture(window)
                #expect(!capture.png.isEmpty)
                if let folder {
                    let name = "\(name)-\(suffix)"
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
                    try capture.writeAccessibility(to: folder, named: name)
                }
            }
        }
    }

    private func checkCatalogFallbackStyling(_ page: MenuScrollPage) throws {
        let labels = descendants(page.view).compactMap { $0 as? UILabel }
        let title = try #require(labels.first { $0.accessibilityLabel == "draft.open" })
        let font = try #require(title.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        let detail = try #require(labels.first { $0.accessibilityLabel == "Not available: needs shadow" })
        let color = try #require(detail.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
        #expect(color.resolvedColor(with: detail.traitCollection) == PaperPalette.inkSoft.resolvedColor(with: detail.traitCollection))
    }

    @Test func firstOpenWithFortyModules() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.traitOverrides.preferredContentSizeCategory = .large
        let answer = PhoneOperations(modules: (1...40).map {
            PhoneOperationsPictureFixture.module("module-\($0)", "Named module \($0)", "mixed")
        })
        let visit = PhoneOperationsVisit(computerName: "home-mac", client: nil, answer: answer)
        let navigator = ScreenNavigator(open: { _ in }, close: {})
        defer { window.isHidden = true; window.rootViewController = nil }
        let clock = ContinuousClock()
        let start = clock.now
        let page = PhoneOperationsPage(visit: visit, level: .modules, navigator: navigator)
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let elapsed = start.duration(to: clock.now)
        print("Phone operations first open (40 modules, main thread): \(elapsed)")
        #expect(page.scroll.contentSize.height > page.scroll.bounds.height)
        #expect(WindowAccessibilityTree.elements(in: window).contains { $0.accessibilityLabel == "Named module 1" })
    }
}
