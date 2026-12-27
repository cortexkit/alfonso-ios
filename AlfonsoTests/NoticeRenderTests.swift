import AvatarKit
import Testing
import UIKit
@testable import Alfonso

@Suite(.serialized) @MainActor struct NoticeRenderTests {
    @Test func sayNoticeDrawsBodyOnceAndNotifyKeepsHeading() async throws {
        let reply = try SayNoticeTestData.listReply()
        let rows = try #require(reply["notices"] as? [[String: Any]])
        let sayFields = try #require(rows.first { $0["id"] as? Int == 2 })
        let sayPage = try JSONDecoder().decode(NoticePage.self, from: SayNoticeTestData.decodeList(reply))
        let say = try #require(sayPage.notices.first { $0.id == 2 })
        let body = try #require(say.body)
        var notifyFields = sayFields
        notifyFields.removeValue(forKey: "message")
        notifyFields["title"] = "Release status"
        let notify = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(notifyFields))

        var reported = sayFields
        let reportedBody = """
            Correction to my wrap-up steps: typing `/ctx-wrapup` finds nothing in the desktop's command list. `ctx-wrapup` is the name the command has in OpenCode. The desktop lists Magic Context's command as "Summarize history".

            In QTA's chat:
            1. Type `/summ` (no space).
            2. Pick "Summarize history" with Return.
            3. Set "messages to keep" to `0`, check the preview, and press Run.
            """
        reported["senderId"] = "ckdesk"
        reported["senderName"] = "CKDESK"
        reported["body"] = reportedBody
        let pushText = reportedBody.replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        reported["title"] = String(pushText.prefix(200))
        let longSay = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(reported))

        if let folder = try TestRenders.folder("light") {
            for (name, fields) in [("producer", sayFields), ("reported", reported)] {
                try await renderSayNotice(name: name, fields: fields, reply: reply, folder: folder)
            }
        }

        let model = AttentionModel()
        func layout(_ notice: UserNotice, expanded: Bool) -> NoticeRowLayout {
            let row = LocatedNotice(id: NoticeKey(computer: "fixture", noticeID: notice.id), notice: notice)
            let card = NoticeCard(row: row, model: model, now: .now, expanded: expanded, unread: true)
            return NoticeRowLayout(content: card, width: 358, disabled: false, actions: nil)
        }
        func prose(_ layout: NoticeRowLayout) throws -> [UIView] {
            let surface = try #require(layout.makeView(attachments: nil, open: nil, mute: {}) as? PaperSurface)
            return surface.content.subviews.filter { $0 is BellProseLabel || $0 is BellProseView }
        }
        for expanded in [false, true] {
            let sayCard = layout(say, expanded: expanded)
            let notifyCard = layout(notify, expanded: expanded)
            #expect(try prose(sayCard).compactMap(\.accessibilityLabel) == [body])
            #expect(try prose(notifyCard).compactMap(\.accessibilityLabel) == ["Release status", body])
            #expect(sayCard.height < notifyCard.height)
        }
        let compact = layout(longSay, expanded: false)
        let open = layout(longSay, expanded: true)
        let compactParts = try prose(compact)
        let openParts = try prose(open)
        #expect(compactParts.count == 1)
        #expect(openParts.count == 1)
        #expect(compact.height < open.height)
        let preview = try #require(compactParts.first as? BellProseLabel)
        #expect(preview.font == .systemFont(ofSize: 17, weight: .semibold))
        #expect(preview.numberOfLines == 3)
        #expect(preview.lineBreakMode == .byTruncatingTail)
        #expect(preview.accessibilityLabel?.hasSuffix("press Run.") == true)
        #expect(preview.accessibilityLabel?.contains("\n") == false)
        #expect(preview.bounds.height <= 3 * BellDrawing.line(preview.font))
        let full = try #require(openParts.last as? BellProseView)
        #expect(full.textContainer.maximumNumberOfLines == 0)
        #expect(full.accessibilityLabel?.contains("\n") == true)
        #expect(full.accessibilityLabel?.contains("press Run.") == true)
    }

    private func renderSayNotice(name: String, fields: [String: Any], reply: [String: Any], folder: URL) async throws {
        var result = reply
        result["notices"] = [fields]
        let client = NoticeTestClient(page: try SayNoticeTestData.decodeList(result))
        let store = NoticeStore(computers: [.init(id: "render", client: client)])
        await store.refresh()
        let row = try #require(store.notices.first)
        let model = AttentionModel()
        model.tab = .notices
        model.notices = store
        model.unreadNoticeCount = store.unread.count
        let environment = AppEnvironment(managementClient: client, transportDescription: "Render fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        for expanded in [false, true] {
            store.opened = expanded ? row.id : nil
            try await render(AttentionSheetController(model: model, environment: environment,
                activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: false,
                name: "\(name)-\(expanded ? "expanded" : "collapsed")", folder: folder)
        }
    }

    @Test func moduleAndAgentNoticesAt390Points() async throws {
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "module-notice-renders.\(UUID())")))
        let face = try #require(try await faces()["ada"])
        model.noticeFaces = ["ada": face, "reserved:callosum": face]
        model.noticeNames = ["ada": "Ada", "reserved:callosum": "Not an agent"]
        let module = try #require(ModuleNoticeTestData.page().notices.first)
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(module)) as? [String: Any])
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        fields["createdAt"] = now - 60_000
        fields["updatedAt"] = now - 60_000
        let freshModule = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(fields))
        let agent = try NoticeTestData.row(id: 2, updated: now - 120_000, title: "Release checks are ready")
        let client = NoticeTestClient(page: try NoticeTestData.page([freshModule, agent]))
        let store = NoticeStore(computers: [.init(id: "render", client: client)])
        await store.refresh()
        model.notices = store
        model.unreadNoticeCount = 2
        model.tab = .notices
        let environment = AppEnvironment(managementClient: client, transportDescription: "Render fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        let folder = URL(fileURLWithPath: "/private/tmp/module-notice", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for dark in [false, true] {
            try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark,
                name: "module-notices", folder: folder)
        }
        print("Module notice render directory: \(folder.path)")
    }

    @Test func flowAndAgentNoticesShareTheirCreatureAt390Points() async throws {
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "flow-notice-renders.\(UUID())")))
        let face = try #require(try await faces()["ada"])
        model.noticeFaces = ["ag_test": face]
        model.noticeNames = ["ag_test": "TEST"]
        let flow = try #require(FlowNoticeTestData.page().notices.first)
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(flow)) as? [String: Any])
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        fields["createdAt"] = now - 60_000
        fields["updatedAt"] = now - 60_000
        let freshFlow = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(fields))
        fields["id"] = 2
        fields["senderKind"] = "agent"
        fields["senderId"] = "ag_test"
        fields["senderName"] = "TEST"
        fields.removeValue(forKey: "subjectAgentId")
        fields["title"] = "Release checks are ready"
        fields["body"] = "The release checks finished. The results are ready to review."
        let agent = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(fields))
        let client = NoticeTestClient(page: try NoticeTestData.page([agent, freshFlow]))
        let store = NoticeStore(computers: [.init(id: "render", client: client)])
        await store.refresh()
        model.notices = store
        model.unreadNoticeCount = 2
        model.tab = .notices
        let environment = AppEnvironment(managementClient: client, transportDescription: "Render fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("flow-notice-renders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for dark in [false, true] {
            try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark,
                name: "notices", folder: folder)
        }
        print("Flow notice render directory: \(folder.path)")
    }

    @Test func bellTabsAndNoticeManagementAt390Points() async throws {
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "notice-renders.\(UUID())")))
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        model.approvals = [.init(source: .consent(cardKey: "access"), question: "Allow access to the release repository?",
                                 options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: now - 240_000,
                                 byline: "Ada · GitHub")]
        model.askGroups = [.init(agentID: "ada", name: "Ada", items: [.init(source: .ask(requestID: "release"),
            question: "Ship the release today, or wait for the last review?", options: [], isBlocking: true,
            isHardToUndo: false, raisedAtMs: now - 720_000)])]
        model.otherAsks = [.init(source: .ask(requestID: "summary"), question: "Where should I send the weekly summary?",
                                 options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: now - 1_500_000,
                                 byline: "Scout asks")]
        model.faces = try await faces()
        model.noticeFaces = model.faces
        model.noticeNames = ["ada": "Ada", "scout": "Scout"]
        var urgent = try NoticeTestData.row(id: 1, updated: now - 120_000)
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(urgent)) as? [String: Any])
        raw["severity"] = "urgent"
        raw["createdAt"] = now - 120_000; raw["updatedAt"] = now - 60_000
        raw["body"] = "Two checkout tests failed on staging. The release has not been published.\n\nI’ve traced the failures to the new payment retry. I’m checking the fix against the last successful run and will send an update when it’s clear."
        raw["attachments"] = [["url": "https://builds.example.test/release-validation/284"]]
        urgent = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(raw))
        let system = try NoticeTestData.row(id: 2, updated: now - 480_000, system: true,
                                            title: "Nightly backup failed")
        var scoutRaw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            NoticeTestData.row(id: 3, updated: now - 1_440_000, title: "Review notes are ready"))) as? [String: Any])
        scoutRaw["senderId"] = "scout"; scoutRaw["senderName"] = "Scout"
        let scout = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(scoutRaw))
        let read = try NoticeTestData.row(id: 4, updated: now - 7_200_000, state: "read", title: "Research is ready")
        var resolvedRaw = raw
        resolvedRaw["id"] = 5; resolvedRaw["state"] = "resolved"; resolvedRaw["title"] = "Smoke test failed"
        resolvedRaw["body"] = NSNull(); resolvedRaw["attachments"] = NSNull()
        resolvedRaw["resolution"] = "Ada fixed the test"; resolvedRaw["updatedAt"] = now - 3_600_000
        let resolved = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(resolvedRaw))
        let mute = NoticeMute(muteId: 1, senderKind: "agent", senderId: "ada", senderName: "Ada", prefix: "release", until: nil)
        let client = NoticeTestClient(page: try NoticeTestData.page([urgent, system, scout, resolved, read], mutes: [mute]))
        let store = NoticeStore(computers: [.init(id: "render", client: client)])
        await store.refresh()
        model.notices = store
        model.unreadNoticeCount = 3
        let environment = AppEnvironment(managementClient: client, transportDescription: "Render fixture",
                                         enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                                         localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
                                         pairingStateStore: InMemoryPairingStateStore(paired: true))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bell-notices-renders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var count = 0
        for dark in [false, true] {
            for tab in AttentionTab.allCases {
                model.tab = tab; model.showsMutedNotices = false; store.opened = nil
                try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark,
                                 name: tab.rawValue, folder: folder)
                count += 1
            }
            model.tab = .notices
            store.opened = NoticeKey(computer: "render", noticeID: 1)
            try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark, name: "opened", folder: folder)
            store.opened = nil
            try await render(NoticeMuteSheet(row: LocatedNotice(id: NoticeKey(computer: "render", noticeID: 1), notice: urgent),
                                            senderName: "Ada", store: store), dark: dark, name: "mute", folder: folder,
                             contentSized: true)
            model.showsMutedNotices = true
            try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark, name: "muted", folder: folder)
            model.showsMutedNotices = false
            let empty = AttentionModel(defaults: try #require(UserDefaults(suiteName: "notice-empty.\(UUID())")))
            empty.tab = .notices
            try await render(AttentionSheetController(model: empty, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark, name: "empty", folder: folder)
            count += 4
        }
        #expect(count == 16)
        print("Bell notices render directory: \(folder.path)")
    }

    @Test func readableNoticeLabelsAt393Points() async throws {
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "notice-label-renders.\(UUID())")))
        let fixture = try NoticeTestData.labeledSystemNotice()
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture)) as? [String: Any])
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        raw["title"] = "A task needs attention"
        raw["body"] = "A task has stopped making progress. I’m checking what it needs before it can continue."
        raw["createdAt"] = now - 180_000; raw["updatedAt"] = now - 60_000
        let notice = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(raw))
        let agent = try NoticeTestData.row(id: 24, updated: now, title: "Release validation failed")
        let mutes: [NoticeMute] = [
            .init(muteId: 1, senderKind: "system", senderId: "system", senderName: "system", prefix: "exec", until: nil),
            .init(muteId: 2, senderKind: "agent", senderId: "ada", senderName: "Ada", prefix: "release", until: nil),
            .init(muteId: 3, senderKind: "agent", senderId: "scout", senderName: "Scout", prefix: nil, until: nil)
        ]
        let client = NoticeTestClient(page: try NoticeTestData.page([notice, agent], mutes: mutes))
        let store = NoticeStore(computers: [.init(id: "render", client: client)])
        await store.refresh()
        model.notices = store; model.tab = .notices
        let environment = AppEnvironment(managementClient: client, transportDescription: "Render fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        let folder = URL(fileURLWithPath: "/private/tmp/notice-label-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for dark in [false, true] {
            model.showsMutedNotices = false
            store.opened = NoticeKey(computer: "render", noticeID: notice.id)
            try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark,
                             name: "opened", folder: folder, width: 393)
            store.opened = nil; model.showsMutedNotices = true
            try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark,
                             name: "muted", folder: folder, width: 393)
        }
        print("Notice label render directory: \(folder.path)")
    }

    @Test func notice32AndFailedReadsStayVisibleInBothAppearances() async throws {
        let client = NoticeTestClient(page: NoticeAttachmentTestData.page32())
        let store = NoticeStore(computers: [.init(id: "key-home", name: "home-mac", client: client)])
        await store.refresh()
        await client.enqueue(.noticeList, .error(.moduleError(code: "internal_error")))
        await store.refresh()
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "notice-attachments-render.\(UUID())")))
        model.tab = .notices
        model.notices = store
        model.unreadNoticeCount = 1
        let environment = AppEnvironment(managementClient: client, transportDescription: "Render fixture",
                                         enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                                         localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
                                         pairingStateStore: InMemoryPairingStateStore(paired: true))
        let configured = ProcessInfo.processInfo.environment["NOTICE_ATTACHMENTS_RENDER_DIR"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_NOTICE_ATTACHMENTS_RENDER_DIR"]
        let folder = configured.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("notice-attachments-renders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let failure = "Couldn't read notices from home-mac. Trying again."
        #expect(store.notices.map(\.notice.id) == [32])
        #expect(store.readFailureSentences == [failure])
        #expect(!store.showsEmptyNotices)
        for dark in [false, true] {
            try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark,
                             name: "notice32-failed-read", folder: folder)
        }

        let emptyClient = NoticeTestClient(page: Data("[]".utf8))
        let emptyStore = NoticeStore(computers: [.init(id: "key-home", name: "home-mac", client: emptyClient)])
        await emptyStore.refresh()
        #expect(emptyStore.notices.isEmpty)
        #expect(emptyStore.readFailureSentences == [failure])
        #expect(!emptyStore.showsEmptyNotices)
        model.notices = emptyStore
        for dark in [false, true] {
            try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark,
                             name: "first-failed-read", folder: folder)
        }
        print("Notice attachments render directory: \(folder.path)")
    }

    @Test func openedNoticeShowsThreeDescribedArtifactsInBothAppearances() async throws {
        let artifacts = [
            ("art_0000000000000005", "sprouts-2d-fable52-agents.webp"),
            ("art_0000000000000002", "sprouts-2d-fable52-variety.webp"),
            ("art_0000000000000001", "dock.webp"),
        ]
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        let fixture = try NoticeTestData.row(updated: now - 120_000, title: "Sprout image previews are ready")
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture)) as? [String: Any])
        fields["senderId"] = "ava"
        fields["senderName"] = "AVA"
        fields["body"] = "The two sprout sets and the dock preview are ready to review."
        fields["attachments"] = artifacts.map { ["artifact_id": $0.0] }
        let notice = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(fields))
        let client = NoticeTestClient(page: try NoticeTestData.page([notice]))
        let store = NoticeStore(computers: [.init(id: "render", client: client)])
        await store.refresh()
        store.opened = NoticeKey(computer: "render", noticeID: notice.id)
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "notice-artifacts-render.\(UUID())")))
        model.tab = .notices
        model.notices = store
        model.noticeFaces["ava"] = try await faces()["ada"]
        let environment = AppEnvironment(managementClient: client, transportDescription: "Render fixture",
                                         enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                                         localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
                                         pairingStateStore: InMemoryPairingStateStore(paired: true))
        let configured = ProcessInfo.processInfo.environment["NOTICE_ARTIFACTS_RENDER_DIR"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_NOTICE_ARTIFACTS_RENDER_DIR"]
        let folder = configured.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("notice-artifacts-renders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for dark in [false, true] {
            for (id, title) in artifacts {
                await client.enqueue(.artifactGet, .body(try NoticeAttachmentTestData.artifactDescription(id: id, title: title)))
            }
            try await render(AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive), dark: dark,
                             name: "opened-notice-artifacts", folder: folder)
        }
        let requests = await client.calls.filter { $0.0 == FedOperation.artifactGet.rawValue }
        #expect(requests.compactMap { $0.1["artifact_id"] as? String } == artifacts.map(\.0) + artifacts.map(\.0))
        print("Opened notice artifact render directory: \(folder.path)")
    }

    private func render(_ content: UIViewController, dark: Bool, name: String, folder: URL, contentSized: Bool = false,
                                 width: CGFloat = 390) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 844)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let host = UIViewController()
        host.view.backgroundColor = UIColor.gray.withAlphaComponent(0.25)
        window.traitOverrides.preferredContentSizeCategory = .large
        if !contentSized { content.sheetPresentationController?.detents = [.large()] }
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.present(content, animated: false)
        host.view.frame = window.bounds
        try await Task.sleep(for: .milliseconds(650))
        host.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let png = try #require(image.pngData())
        #expect(image.size.width == width)
        #expect(png.count > 10_000)
        try png.write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        if name == "notices" || name == "opened" {
            let height: CGFloat = name == "notices" ? 180 : 280
            let rect = CGRect(x: 0, y: 50, width: width, height: height)
                .applying(CGAffineTransform(scaleX: image.scale, y: image.scale))
            let crop = try #require(image.cgImage?.cropping(to: rect))
            let detail = UIImage(cgImage: crop, scale: image.scale, orientation: .up)
            let data = try #require(detail.pngData())
            let suffix = name == "notices" ? "header" : "back"
            try data.write(to: folder.appendingPathComponent("\(name)-\(suffix)-\(dark ? "dark" : "light").png"))
        }
        window.isHidden = true
        window.rootViewController = nil
    }

    private func faces() async throws -> [String: UIImage] {
        let renderer = AvatarRenderer()
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/avatarkit-wild-v1")
        var images: [String: UIImage] = [:]
        for (id, file) in [("ada", "wild-port-0007.hex"), ("scout", "wild-port-0005.hex")] {
            let genome = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            let avatar = ResolvedAgentAvatar(agentId: id, fingerprint: "notice-render-\(id)",
                                             genome: genome.trimmingCharacters(in: .whitespacesAndNewlines), type: wildAvatarType, version: 1)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
            await renderer.prepare([request])
            images[id] = try #require(renderer.image(request))
        }
        return images
    }
}
