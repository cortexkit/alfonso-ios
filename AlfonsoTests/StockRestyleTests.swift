import AvatarKit
import Foundation
import SubcFed
import SwiftUI
import Testing
import UIKit

@testable import Alfonso

@MainActor
@Suite(.serialized)
struct StockRestyleTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
    private static let folder = ProcessInfo.processInfo.environment["STOCK_RESTYLE_RENDER_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    @Test func scopedSurfacesHaveNoStockListsOrDialogs() throws {
        let paths = [
            "Alfonso/Permissions/PermissionsScreen.swift",
            "Alfonso/Rooms/RoomMembersSheet.swift",
            "Alfonso/Flows/FlowViews.swift",
            "Alfonso/Enrollment/JoiningApprovalScreen.swift",
            "Alfonso/Chat/ComposerPhotoPreview.swift",
            "Alfonso/Shared/UIKit/PaperSheet.swift",
            "Alfonso/Secrets/SecretsScreen.swift",
            "Alfonso/Secrets/SecretStyle.swift",
        ] + AlfonChatSource.files.map { "Alfonso/Projects/\($0)" }
        let forbidden = try NSRegularExpression(
            pattern:
                #"\b(?:List|Form)\s*[({]|\.confirmationDialog\s*\(|\.alert\s*\(|\bUIAlertController\b|\.pickerStyle\s*\(\s*\.segmented"#
        )
        for path in paths {
            let source = try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
            #expect(
                forbidden.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) == nil,
                "\(path) has a stock surface")
        }
        let chat = try AlfonChatSource.read()
        #expect(!chat.contains("UIHostingController"))
        let rooms = try String(
            contentsOf: Self.root.appendingPathComponent("Alfonso/Rooms/RoomMembersSheet.swift"), encoding: .utf8)
        #expect(!rooms.contains(".searchable("))
        #expect(!rooms.contains(".swipeActions("))
        let permissions = try String(
            contentsOf: Self.root.appendingPathComponent("Alfonso/Permissions/PermissionsScreen.swift"), encoding: .utf8
        )
        #expect(!permissions.contains(".swipeActions("))
    }

    @Test func flowAndAccountConfirmationsKeepTheirQuestionsAndChoices() {
        let flow = FlowSheet.uninstallPrompt(title: "Morning briefing", computerName: "Studio")
        #expect(flow.title == "Uninstall “Morning briefing”?")
        #expect(flow.message == "It stops running on Studio. Its history stays.")
        #expect(flow.confirmTitle == "Uninstall")
        #expect(flow.cancelTitle == "Cancel")
        let global = FlowSheet.uninstallPrompt(title: "Morning briefing", computerName: "Studio", isGlobal: true)
        #expect(global.title == "Uninstall “Morning briefing”?")
        #expect(global.message == "It stops for every Fonso on Studio. Its history stays.")
        #expect(global.confirmTitle == "Uninstall")
        #expect(global.cancelTitle == "Cancel")
        let key = JoiningApprovalScreen.forgetKeyPrompt
        #expect(key.title == "Forget the recorded account key?")
        #expect(
            key.message
                == "Do this only if you know your account's signing key was changed. This phone then trusts the key the account sends next."
        )
        #expect(key.confirmTitle == "Forget the key")
        #expect(key.cancelTitle == "Keep it")
    }

    @Test func globalUninstallNamesTheFlowComputer() {
        let prompt = FlowSheet.uninstallPrompt(title: "Nightly cleanup", computerName: "Workshop", isGlobal: true)
        #expect(prompt.message == "It stops for every Fonso on Workshop. Its history stays.")
    }

    @Test func escapeOnTheFlowConfirmationNeverRunsUninstall() async throws {
        let presenter = UIViewController()
        let window = try window(presenter, style: .light)
        defer { window.isHidden = true; window.rootViewController = nil }
        var calls = 0
        let confirmation = PaperConfirmationController(FlowSheet.uninstallPrompt(title: "Morning briefing", computerName: "Studio")) {
            calls += 1
        }
        confirmation.present(from: presenter, animated: false)
        let escape = try #require(confirmation.keyCommands?.first { $0.input == UIKeyCommand.inputEscape })
        let action = try #require(escape.action)
        #expect(UIApplication.shared.sendAction(action, to: confirmation, from: escape, for: nil))
        #expect(await eventually { presenter.presentedViewController == nil })
        #expect(calls == 0)
    }

    @Test func uikitConfirmationDoesNothingUntilConfirmedAndCancellationDoesNothing() async throws {
        let presenter = UIViewController()
        let window = try window(presenter, style: .light)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        var confirmations = 0
        let prompt = PaperConfirmationContent.Prompt(title: "Stop the reply?", confirmTitle: "Stop")
        let cancelled = PaperConfirmationController(prompt) { confirmations += 1 }
        cancelled.present(from: presenter, animated: false)
        #expect(confirmations == 0)
        try await press("Cancel", in: cancelled, window: window)
        #expect(await eventually { presenter.presentedViewController == nil })
        #expect(confirmations == 0)
        let confirmed = PaperConfirmationController(prompt) { confirmations += 1 }
        confirmed.present(from: presenter, animated: false)
        try await press("Stop", in: confirmed, window: window)
        #expect(await eventually { confirmations == 1 })
        #expect(presenter.presentedViewController == nil)
    }

    private func press(_ title: String, in sheet: PaperConfirmationController, window: UIWindow) async throws {
        func button(in view: UIView) -> PaperButton? {
            if let matching = view as? PaperButton, matching.accessibilityLabel == title { return matching }
            return view.subviews.lazy.compactMap(button).first
        }
        try #require(await eventually { sheet.viewIfLoaded?.window === window && !sheet.isBeingPresented })
        window.layoutIfNeeded()
        let control = try #require(button(in: sheet.view))
        let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = window.hitTest(point, with: nil)
        try #require(hit === control || hit?.isDescendant(of: control) == true)
        control.sendActions(for: .touchUpInside)
    }

    @Test func markupFailureStaysInlineAndPreservesThePhotoAndEditing() async throws {
        let editor = try #require(ComposerPhotoMarkupViewController(data: photo()))
        let window = try window(editor, style: .light)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let before = try #require(await editor.flattenedImageData())
        var delivered = false
        editor.onDone = { _ in delivered = true }
        editor.doneButton.isEnabled = false
        editor.cancelButton.isEnabled = false
        editor.canvas.isEditable = false
        editor.finishSaving(nil)
        #expect(editor.presentedViewController == nil)
        #expect(!editor.saveNotice.isHidden)
        #expect(
            editor.saveNotice.accessibilityLabel == "Couldn't save the markup. Your photo hasn't changed. Try again.")
        #expect(editor.doneButton.isEnabled && editor.cancelButton.isEnabled)
        #expect(editor.canvas.isEditable)
        #expect(!delivered)
        #expect(await editor.flattenedImageData() == before)
    }

    @Test func longPermissionTitlesWrapAndGrowWithDynamicType() {
        func row(_ title: String) -> PermissionRowPresentation {
            let located = LocatedPermissionGrant(computerID: "fixture", computerName: "Studio", grant: PermissionGrant(
                id: "long-title", module: "cerebellum", agentID: "agent-alf", holderKind: "agent",
                holderAgentID: "agent-alf", holderScopeRef: nil, holderFlowID: nil, subjectLabel: title,
                scope: "app", scopeLabel: "the shared project calendar", group: nil,
                grantedAtMs: 0, expiresAtMs: nil, cardRef: nil, methods: nil))
            return PermissionRowPresentation(located: located, details: [located.grant.scopeLabel], stale: nil,
                                             canRevoke: true, revoking: false, revokeTitle: "Revoke")
        }
        func height(_ title: String, _ category: UIContentSizeCategory = .large) -> CGFloat {
            let row = row(title)
            return PermissionsLayout(width: 280, category: category).grant(row, revoke: {}).size.height
        }
        let longTitle = "Read the shared research calendar, upcoming project milestones, and the team's detailed planning notes for the next quarter"
        let shortHeight = height("Calendar")
        let longHeight = height(longTitle)
        #expect(longHeight > shortHeight + 30)
        #expect(height(longTitle, .accessibilityExtraLarge) > longHeight)
    }

    @Test func rendersPermissionsStatesAndRevoke() async throws {
        guard Self.folder != nil else { return }
        for state in [
            "full", "partial", "empty", "unreadable", "failed", "unavailable", "loading", "stale", "uncertain",
            "revoke", "long-title",
        ] {
            let client = RestylePermissionsClient(
                body: try permissionBody(state), fail: state == "failed", denyList: state == "unavailable")
            let model = PermissionsFleetViewModel(
                computers: [PermissionsComputer(id: "home", name: "home-computer", client: client)],
                resolveAgentNames: { _ in ["agent-alf": "Alf"] })
            if state != "loading" { await model.reload() }
            if state == "stale" {
                await client.setFail()
                await model.reload()
            }
            if state == "uncertain" {
                let grant = try #require(model.sections.first?.grants.first)
                await model.revoke(grant)
                #expect(await client.revokeCount == 1)
            }
            let grant = state == "revoke" ? model.sections.first?.grants.first : nil
            try await renderNative("permissions-\(state)", height: state == "full" ? 1_900 : 852) {
                let route = model.sections.first.map { PermissionsRoute.holder($0.holder) } ?? .holders
                let page = PermissionsScreen(model: model, route: route, pendingRevoke: grant, sceneState: .foregroundInactive)
                page.traitOverrides.preferredContentSizeCategory = state == "long-title" ? .accessibilityExtraLarge : .large
                return page
            }
        }
    }

    @Test func rendersMembersAndAddMemberStatesAndConfirmations() async throws {
        guard Self.folder != nil else { return }
        let model = try await roomModel()
        let removable = try #require(model.memberRows.first { $0.removableName == "Scout" })
        let candidate = try #require(model.inviteCandidates.first)
        for state in ["full", "empty", "failed", "remove"] {
            let shown = state == "empty" ? RoomsViewModel(client: RestyleRoomsClient(body: Data("{}".utf8))) : model
            try await renderRoomSheet("members-\(state)") {
                if state == "remove" {
                    return RoomMembersSheet.removalConfirmation(name: removable.removableName ?? "", room: shown.snapshot?.room.title ?? "this room")
                }
                return RoomMembersSheet(model: shown, failure: state == "failed"
                    ? RoomsViewModel.removeFailureText(ManagementCallError(message: "offline"), name: "Scout") : nil)
            }
        }
        for state in ["full", "empty", "failed", "no-match", "add"] {
            let shown = state == "empty" ? RoomsViewModel(client: RestyleRoomsClient(body: Data("{}".utf8))) : model
            try await renderRoomSheet("add-member-\(state)") {
                if state == "add" {
                    return RoomAddMemberList.confirmation(name: candidate.name, room: shown.snapshot?.room.title ?? "this room")
                }
                return RoomMembersSheet(model: shown, initialRoute: .invite, inviteSearch: state == "no-match" ? "not-found" : "",
                    inviteFailure: state == "failed" ? RoomsViewModel.inviteFailureText(
                        ManagementCallError(message: "offline"), name: candidate.name) : nil)
            }
        }
    }

    private func renderRoomSheet(_ name: String, make: () -> UIViewController) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let presenter = UIViewController()
            presenter.view.backgroundColor = AgentPagePalette.UIColors.paper
            let window = try window(presenter, style: style)
            defer { window.isHidden = true; window.rootViewController = nil }
            presenter.present(make(), animated: false)
            try await settleAndExport(window, name: name, style: style)
        }
    }

    @Test func rendersFlowAndAccountConfirmationsAndStopAndMarkup() async throws {
        guard Self.folder != nil else { return }
        let flow = FlowSummary(
            flowId: "morning", title: "Morning briefing", purpose: "Summarise the day's meetings.",
            trigger: "every morning")
        for state in ["details", "failed", "uninstall"] {
            try await renderNative("flow-\(state)", afterMount: { page in
                if state == "uninstall" {
                    PaperConfirmationController(FlowSheet.uninstallPrompt(title: flow.title, computerName: "Studio")) {}
                        .present(from: page, animated: false)
                }
            }) {
                FlowSheet(
                    flow: flow, audience: "Every Fonso", computerName: "Studio",
                    loadDetails: {
                        if state == "failed" { throw ManagementCallError(message: "offline") }
                        return FlowDetails(flow: flow)
                    }, uninstall: { .uninstalled }
                )
            }
        }
        try await renderNative("joining-forget-key", afterMount: { page in
            PaperConfirmationController(JoiningApprovalScreen.forgetKeyPrompt) {}.present(from: page, animated: false)
        }) {
            JoiningApprovalScreen(presentation: Self.keyMismatch)
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let presenter = UIViewController()
            presenter.view.backgroundColor = AgentPagePalette.UIColors.paper
            let window = try window(presenter, style: style)
            let sheet = PaperConfirmationController(.init(title: "Stop the reply?", confirmTitle: "Stop"), onConfirm: {})
            presenter.present(sheet, animated: false)
            try await settleAndExport(window, name: "chat-stop", style: style)
            presenter.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            let editor = try #require(ComposerPhotoMarkupViewController(data: photo()))
            let markupWindow = try self.window(editor, style: style)
            try await settleAndExport(markupWindow, name: "markup", style: style)
            editor.finishSaving(nil)
            try await settleAndExport(markupWindow, name: "markup-failed", style: style)
            markupWindow.isHidden = true
            markupWindow.rootViewController = nil
        }
        try await renderNative("confirmation-large-text", afterMount: { page in
            page.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            PaperConfirmationController(JoiningApprovalScreen.forgetKeyPrompt) {}.present(from: page, animated: false)
        }) {
            JoiningApprovalScreen(presentation: Self.keyMismatch)
        }
    }

    private static let keyMismatch = JoiningApprovalPresentation(
        title: "Can't finish adding this phone", waiting: true, symbol: "exclamationmark.shield",
        lead:
            "This phone was approved, but your account's signing key isn't the one this phone recorded when it last joined. If you know the account's key was changed, forget the recorded key to finish. Otherwise withdraw the request.",
        deviceName: "Phone", code: "123 456", codeNote: nil, deadline: nil, progress: nil, notice: nil,
        actions: [
            .init(button: .forgetAccountKey, title: "Forget the recorded account key"),
            .init(button: .withdraw, title: "Withdraw request"),
        ])

    @Test func rendersPermissionsAcrossComputersWithLeftoverAndMissingInventory() async throws {
        guard Self.folder != nil else { return }
        let full = try JSONSerialization.jsonObject(with: permissionBody("full")) as! [String: Any]
        func body(_ ids: Set<String>) throws -> Data {
            let modules = (full["modules"] as! [[String: Any]]).compactMap { module -> [String: Any]? in
                var module = module
                let rows = (module["grants"] as! [[String: Any]]).filter { ids.contains($0["id"] as! String) }
                guard !rows.isEmpty else { return nil }
                module["grants"] = rows
                return module
            }
            return try JSONSerialization.data(withJSONObject: ["version": "fleet-render", "modules": modules])
        }
        let first = RestylePermissionsClient(body: try body(["grt_01", "grt_06", "operator"]))
        let second = RestylePermissionsClient(body: try body(["grt_05"]))
        let missing = RestylePermissionsClient(body: try body([]), fail: true)
        let fleet = PermissionsFleetContext()
        let avatar = ResolvedAgentAvatar(
            agentId: "agent-alf", fingerprint: "permissions-render",
            genome: String(repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64),
            type: classicAvatarType, version: 2)
        // Use the dock's prepared raster unchanged. Classic art includes its
        // own background; the image's canvas must not be masked for the page.
        let request = AvatarRenderer.Request(
            avatar: avatar, size: CGSize(width: AlfonsoDockView.restingDiameter, height: AlfonsoDockView.restingDiameter), scale: 2)
        await AvatarRenderer.shared.prepare([request])
        let creature = try #require(AvatarRenderer.shared.cachedImage(request))
        fleet.publish(["agent-alf": .init(name: "Ada", computerID: "vm", creature: creature)])
        let model = PermissionsFleetViewModel(computers: [
            PermissionsComputer(id: "home", name: "home-computer", client: first),
            PermissionsComputer(id: "vm", name: "Test VM", client: second),
            PermissionsComputer(id: "away", name: "Travel computer", client: missing),
        ], resolveAgentNames: { _ in ["agent-alf": "Ada"] }, fleet: fleet)
        await model.reload()
        #expect(model.sections.count == 3)
        #expect(model.sections.flatMap(\.grants).compactMap { model.leftoverLine(for: $0) }.count == 1)
        #expect(model.computerNotices.count == 1)
        try await renderNative("permissions-fleet", height: 1_700) {
            PermissionsScreen(model: model, sceneState: .foregroundInactive)
        }
    }

    private func permissionBody(_ state: String) throws -> Data {
        let sample =
            try JSONSerialization.jsonObject(
                with: Data(
                    contentsOf: Self.root.appendingPathComponent(
                        "AlfonsoTests/Fixtures/permissions-v1/provider-list.json"))) as! [String: Any]
        let reply = sample["reply"] as! [String: Any]
        var grants = reply["grants"] as! [[String: Any]]
        if state != "full" {
            grants = grants.filter { ["grt_02", "grt_05"].contains($0["id"] as! String) }
        }
        if state == "long-title" {
            grants[0]["subject_label"] = "Read the shared research calendar, upcoming project milestones, and the team's detailed planning notes for the next quarter"
        }
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        for index in grants.indices {
            grants[index]["granted_at_ms"] = now - 120_000
            if grants[index]["expires_at_ms"] != nil { grants[index]["expires_at_ms"] = now + 2_400_000 }
        }
        if state == "full" {
            grants.append([
                "id": "operator", "module": "claustrum", "holder": ["kind": "operator"],
                "subject_label": "Calendar", "scope": "api_key", "scope_label": "the calendar API key",
                "granted_at_ms": now - 120_000,
            ])
        }
        var modules: [[String: Any]] = Dictionary(grouping: grants, by: { $0["module"] as! String })
            .sorted { $0.key < $1.key }.map { ["module": $0.key, "status": "ok", "grants": $0.value] }
        if state == "empty" {
            modules = [["module": "cerebellum", "status": "ok", "grants": []]]
        } else if state == "partial" {
            modules = [
                ["module": "cerebellum", "status": "ok", "grants": [grants[0], ["id": "bad-row"]]],
                ["module": "plexus", "status": "unreachable"],
                ["module": "z-hiring", "status": "unsupported"],
            ]
        } else if state == "unreadable" {
            modules = [
                ["module": "cerebellum", "status": "unreachable"],
                ["module": "plexus", "status": "unsupported"],
            ]
        }
        let envelope = try JSONSerialization.data(withJSONObject: [
            "result": ["version": "render-v1", "modules": modules]
        ])
        return try FedManagementClient.decodeReply(body: envelope, method: FedOperation.permissionsListAll.rawValue)
    }

    private func roomModel() async throws -> RoomsViewModel {
        var object =
            try JSONSerialization.jsonObject(
                with: Data(
                    contentsOf: Self.root.appendingPathComponent(
                        "AlfonsoTests/Fixtures/rooms-operator-v1/channel-read.json"))) as! [String: Any]
        var snapshot = object["snapshot"] as! [String: Any]
        let host = (snapshot["members"] as! [[String: Any]])[0]
        var members = [host]
        for (name, rsvp, harness, session) in [
            ("Scout", "accepted", "opencode", "scout"),
            ("Willow", "pending", "opencode", "willow"),
            ("Atlas", "declined", "opencode", "atlas"),
            ("Reader", "accepted", "ck-operator", "operator"),
        ] {
            var member = host
            member["displayName"] = name
            member["rsvp"] = rsvp
            member["role"] = "member"
            member["identity"] = ["harness": harness, "sessionId": session]
            members.append(member)
        }
        snapshot["members"] = members
        object["snapshot"] = snapshot
        let creatures = AgentCreatureDirectory()
        creatures.update(
            [
                ("Host", "ses_room_host"), ("Scout", "scout"), ("Willow", "willow"), ("Atlas", "atlas"),
                ("Mason", "mason"),
            ].map {
                .init(agentID: "agent-\($0.0)", name: $0.0, harness: "opencode", session: $0.1, creature: nil)
            })
        let model = RoomsViewModel(
            client: RestyleRoomsClient(body: try JSONSerialization.data(withJSONObject: object)), creatures: creatures)
        await model.openRoom("rm_operator_vector_channel")
        #expect(model.memberRows.count == 5)
        #expect(model.canInvite && model.canRemove)
        return model
    }

    private func render<Content: View>(_ name: String, height: CGFloat = 852, @ViewBuilder content: () -> Content)
        async throws
    {
        try await renderNative(name, height: height) { UIHostingController(rootView: content()) }
    }

    private func renderNative(_ name: String, height: CGFloat = 852, afterMount: (UIViewController) -> Void = { _ in },
                              make: () -> UIViewController) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let host = make()
            let window = try window(host, style: style, height: height)
            afterMount(host)
            try await settleAndExport(window, name: name, style: style)
            host.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    private func window(_ controller: UIViewController, style: UIUserInterfaceStyle, height: CGFloat = 852) throws
        -> UIWindow
    {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: height)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        return window
    }

    private func settleAndExport(_ window: UIWindow, name: String, style: UIUserInterfaceStyle) async throws {
        let folder = try #require(Self.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(700))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000, "\(name) drew almost nothing")
        let file = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
        try data.write(to: file, options: .atomic)
        print("stock restyle render: \(file.path)")
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func photo() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400), format: format).pngData { context in
            UIColor(red: 0.58, green: 0.71, blue: 0.75, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
            UIColor(red: 0.31, green: 0.43, blue: 0.31, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: -100, y: 240, width: 800, height: 300))
        }
    }
}

private actor RestylePermissionsClient: ManagementClient {
    let body: Data
    var fail: Bool
    let denyList: Bool
    private(set) var revokeCount = 0

    init(body: Data, fail: Bool = false, denyList: Bool = false) {
        self.body = body
        self.fail = fail
        self.denyList = denyList
    }

    func setFail() { fail = true }
    func isOperationAvailable(_ method: String) async -> Bool {
        !(denyList && method == FedOperation.permissionsListAll.rawValue)
    }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.permissionsRevoke.rawValue {
            revokeCount += 1
            throw FedFailure.disconnected
        }
        if fail { throw FedFailure.disconnected }
        return body
    }
}

private actor RestyleRoomsClient: ManagementClient {
    let body: Data
    init(body: Data) { self.body = body }
    func isOperationAvailable(_ method: String) async -> Bool { true }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        method == FedOperation.roomsReadForUser.rawValue ? body : Data("{}".utf8)
    }
}
