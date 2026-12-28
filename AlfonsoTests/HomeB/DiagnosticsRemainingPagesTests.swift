import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct DiagnosticsRemainingPagesTests {
    @Test func denialOffersSettingsWithoutImplyingDelivery() async throws {
        let sceneNotifications = NotificationCenter()
        var permission = AppPermissionStatus.notAllowed
        var openCount = 0
        let session = Pages(notifications: {
            .init(permission: permission, registration: .status(.notChecked), currentlyListed: [],
                  unreadable: .entries([]), withdrawn: [])
        }, permissions: .init(read: {
            Issue.record("Unexpected permissions read")
            return [:]
        }, request: { _ in Issue.record("Unexpected permission request") }, openSettings: {
            openCount += 1
            permission = .allowed
        }), sceneNotifications: sceneNotifications)
        let page = try session.page(.notifications)
        let window = try host(page)
        defer { window.isHidden = true }

        try await waitFor { self.button("Open iOS Settings", in: page) != nil }
        #expect(openCount == 0)
        #expect(text(in: page).contains("Notifications are off"))
        #expect(spoken(in: page).contains("Registration, Not checked"))
        #expect(spoken(in: page).contains("Registration time, Not recorded"))
        #expect(button("Recently delivered", in: page)?.accessibilityValue == "0")
        let settings = try #require(button("Open iOS Settings", in: page))
        settings.sendActions(for: .touchUpInside)
        #expect(openCount == 1)

        let scene = try #require(window.windowScene)
        sceneNotifications.post(name: UIScene.didActivateNotification, object: scene)
        try await waitFor { self.text(in: page).contains("Allowed") }
        #expect(button("Open iOS Settings", in: page) == nil)
        #expect(button("Recently delivered", in: page)?.accessibilityValue == "0")
    }

    @Test func permissionExplanationPrecedesASingleExplicitRequest() async throws {
        var requests: [AppPermission] = []
        let session = Pages(notifications: {
            .init(permission: requests.isEmpty ? .notAsked : .allowed,
                  registration: requests.isEmpty ? .status(.notChecked) : .registered, currentlyListed: [],
                  unreadable: .unavailable, withdrawn: [])
        }, permissions: .init(read: { [:] }, request: { requests.append($0) }, openSettings: {
            Issue.record("Undetermined permission should not open settings")
        }))
        let page = try session.page(.notifications)
        let window = try host(page)
        defer { window.isHidden = true }
        try await waitFor { self.button("Allow notifications", in: page) != nil }

        #expect(requests.isEmpty)
        #expect(text(in: page).contains("Allow notifications to get alerts while Alfonso is closed."))
        #expect(button("Open iOS Settings", in: page) == nil)
        let allow = try #require(button("Allow notifications", in: page))
        allow.sendActions(for: .touchUpInside)
        allow.sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: page).contains("Allowed") }
        #expect(requests == [.notifications])
        #expect(spoken(in: page).contains("Registration, Registered with iOS"))
        #expect(button("Recently delivered", in: page)?.accessibilityValue == "0")
        #expect(button("Unreadable notifications", in: page)?.accessibilityValue == "Not recorded")
    }

    @Test func notificationLinksOpenTheMatchingTimeAndCountSnapshots() async throws {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let withdrawals: [DiagnosticsNotificationFacts.Withdrawal] = [.init(time: time, count: 3)]
        let unreadable: [DiagnosticsNotificationFacts.Unreadable] = [
            .init(time: time, reason: "It came too late."), .init(time: time.addingTimeInterval(-86_400), reason: "It was a repeat."),
        ]
        var routes: [DiagnosticsRoute] = []
        let session = Pages(notifications: {
            .init(permission: .quiet, registration: .status(.couldntCheck), currentlyListed: [time],
                  unreadable: .entries(unreadable), withdrawn: withdrawals)
        })
        let page = try session.page(.notifications, navigate: { routes.append($0) })
        let window = try host(page)
        defer { window.isHidden = true }
        try await waitFor { self.button("Withdrawn notifications", in: page) != nil }

        for (label, count) in [("Recently delivered", "1"), ("Unreadable notifications", "2"), ("Withdrawn notifications", "3")] {
            let link = try #require(button(label, in: page))
            #expect(link.accessibilityValue == count)
            link.sendActions(for: .touchUpInside)
        }
        #expect(spoken(in: page).contains("Registration, Couldn't check"))
        #expect(routes == [.notificationHistory(.delivered([time])),
            .notificationHistory(.unreadable(unreadable)),
            .notificationHistory(.withdrawn(withdrawals))])
        let sent = try #require(routes.first)
        let delivered = try session.page(sent)
        try await AppearanceProbe().show(delivered, in: window)
        #expect(spoken(in: delivered).contains("Delivered, \(DiagnosticsMenu.date(time))"))
        let refused = try session.page(.notificationHistory(.unreadable(unreadable)))
        try await AppearanceProbe().show(refused, in: window)
        #expect(spoken(in: refused).contains("\(DiagnosticsMenu.date(time)). It came too late."))
        for (history, expected) in [(DiagnosticsNotificationHistory.delivered([]), "No notifications currently listed"),
                                    (.unreadable(nil), "Not recorded"), (.unreadable([]), "No failures recorded"),
                                    (.withdrawn([]), "No withdrawals recorded")] {
            let empty = try session.page(.notificationHistory(history))
            try await AppearanceProbe().show(empty, in: window)
            #expect(text(in: empty).contains(expected))
        }
        let withdrawn = try session.page(.notificationHistory(.withdrawn(withdrawals)))
        try await AppearanceProbe().show(withdrawn, in: window)
        #expect(spoken(in: withdrawn).contains("\(DiagnosticsMenu.date(time)), 3"))
    }

    @Test func messagesDisplaysOnlyTheLocalSnapshotAndBuckets() async throws {
        var reads = 0
        var interval = Duration.seconds(5)
        let send = SendBubbleDiagnostics()
        send.begin(id: "private-message-id")
        send.bubbleBecameVisible(id: "private-message-id", milliseconds: 18)
        send.recordStoreSize(id: "private-message-id", bytes: 136_000)
        let session = Pages(messages: {
            reads += 1
            return .init(timeToAppearMilliseconds: .init(send.latest?.milliseconds), sendHistoryBytes: .init(send.latest?.storeBytes),
                refreshInterval: .recorded(interval), attachmentRefusals: [
                    .init(kind: .photo, reason: .tooLarge, count: 2),
                    .init(kind: .file, reason: .wrongType, count: 1),
                    .init(kind: .video, reason: .tooLarge, count: 1),
                ])
        })
        let page = try session.page(.messagesAndFiles)
        let window = try host(page)
        defer { window.isHidden = true }
        try await waitFor { self.spoken(in: page).contains("Refresh interval, 5 seconds") }
        #expect(spoken(in: page).contains("Time to appear, 18 ms"))
        #expect(spoken(in: page).contains("Send history size, 136 KB"))
        #expect(spoken(in: page).contains("Photo too large, 2"))
        #expect(spoken(in: page).contains("Unsupported file type, 1"))
        #expect(spoken(in: page).contains("Video too large, 1"))
        #expect(!(text(in: page) + spoken(in: page)).joined().contains("private-message-id"))
        interval = .seconds(30)
        (page as? DiagnosticsMenuPage)?.refresh()
        #expect(reads == 1)
        #expect(spoken(in: page).contains("Refresh interval, 5 seconds"))
    }

    @Test func absentMessageMeasurementsAndLongTextRemainReadable() async throws {
        let page = try Pages().page(.messagesAndFiles)
        let window = try host(page, size: CGSize(width: 320, height: 1_600), category: .accessibilityExtraExtraExtraLarge)
        defer { window.isHidden = true }
        try await waitFor { self.text(in: page).contains("No failures recorded") }
        #expect(spoken(in: page).contains("Time to appear, Not recorded"))
        #expect(spoken(in: page).contains("Send history size, Not recorded"))
        #expect(spoken(in: page).contains("Refresh interval, Not recorded"))
        let explanation = try #require(views(in: page.view).compactMap { $0 as? UILabel }.first {
            $0.text?.hasPrefix("This measures how soon") == true
        })
        #expect(explanation.numberOfLines == 0)
        #expect(explanation.bounds.height > explanation.font.lineHeight * 3)
        #expect(explanation.bounds.width <= page.view.bounds.width - 32)
        #expect(explanation.traitCollection.userInterfaceStyle == .dark)
    }

    @Test func avatarFailuresShowTheirTimesAndNoOtherControls() async throws {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let session = Pages(avatars: { [time] })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        defer { window.isHidden = true }
        let avatars = try session.page(.avatars)
        try await AppearanceProbe().show(avatars, in: window)
        try await waitFor { self.text(in: avatars).contains("Avatar couldn’t be shown") }
        #expect(spoken(in: avatars).contains("Avatar couldn’t be shown, \(DiagnosticsMenu.date(time))"))
        #expect(button("Clear", in: avatars) == nil)
        #expect(button("3D robots", in: avatars) == nil)
    }

    @Test(arguments: [
        (ConnectionReport.empty, "No connections logged in the last 30 minutes"),
        (.nothingRecognizable(omittedCount: 7), "No recognizable entries"),
        (.failed, "Couldn’t prepare the connection log"),
    ])
    func unusableReportsDoNotExposePreviewOrShare(report: ConnectionReport, title: String) async throws {
        let session = Pages(log: .init(build: { report }, prepareShare: { _ in
            Issue.record("An unusable report reached file preparation")
            return nil
        }, present: { _, _ in Issue.record("Unexpected share sheet") }))
        let page = try session.page(.connectionLog)
        let window = try host(page)
        defer { window.isHidden = true }
        try await waitFor { self.text(in: page).contains(title) }
        if case .nothingRecognizable = report { #expect(spoken(in: page).contains("No recognizable entries, 7 entries omitted")) }
        #expect(button("Preview file", in: page) == nil)
        #expect(button("Share connection log", in: page) == nil)
        #expect(button("Refresh", in: page)?.isEnabled == true)
    }

    @Test func previewAndShareUseTheSameInMemoryReportUntilRefresh() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let initial = Data("{\"omittedCount\":1}\n{\"event\":\"launch\"}\n".utf8)
        let changed = Data("{\"omittedCount\":0}\n{\"event\":\"phase\"}\n".utf8)
        var source = ConnectionReport.report(bytes: initial, omittedCount: 1)
        var buildCount = 0
        var urls: [URL] = []
        var sheets: [ShareSheetStandIn] = []
        var routes: [DiagnosticsRoute] = []
        let session = Pages(log: .init(build: { buildCount += 1; return source }, prepareShare: { report in
            let file = try await report.prepareShare(in: scratch)
            if let file { urls.append(file.url) }
            return file
        }, makeSheet: ShareSheetStandIn.init, present: { presenter, sheet in
            if presenter.traitCollection.userInterfaceIdiom == .pad {
                #expect(sheet.modalPresentationStyle == .popover)
                #expect(sheet.popoverPresentationController?.sourceView === presenter.view)
                #expect(sheet.popoverPresentationController?.sourceRect.isEmpty == false)
            } else {
                #expect(sheet.popoverPresentationController?.sourceView == nil)
                #expect(sheet.popoverPresentationController?.barButtonItem == nil)
            }
            if let sheet = sheet as? ShareSheetStandIn { sheets.append(sheet) }
        }))
        let nav = UINavigationController(rootViewController: UIViewController())
        nav.setNavigationBarHidden(true, animated: false)
        let page = try session.page(.connectionLog, navigate: { routes.append($0) })
        let window = try host(nav)
        defer { window.isHidden = true }
        nav.pushViewController(page, animated: false)
        window.layoutIfNeeded()
        try await waitFor { self.button("Preview file", in: page) != nil }
        #expect(buildCount == 1)
        #expect(text(in: page).contains("1 entry omitted"))
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
        #expect(sheets.isEmpty)

        source = .report(bytes: changed, omittedCount: 0)
        let previewButton = try #require(button("Preview file", in: page))
        previewButton.sendActions(for: .touchUpInside)
        let route = try #require(routes.first)
        #expect(route == .connectionLogPreview(initial))
        let preview = try session.page(route, back: { _ = nav.popViewController(animated: false) })
        nav.pushViewController(preview, animated: false)
        window.layoutIfNeeded()
        let previewText = views(in: preview.view).compactMap { ($0 as? UITextView)?.text }.joined(separator: "\n")
        #expect(Data(previewText.utf8) == initial)
        #expect(urls.isEmpty)
        #expect(sheets.isEmpty)
        #expect(buildCount == 1)
        let back = try #require(button("Back", in: preview))
        back.sendActions(for: .touchUpInside)
        #expect(nav.topViewController === page)
        window.layoutIfNeeded()
        try await waitFor { page.view.window === window }

        for index in 0..<2 {
            let share = try #require(button("Share connection log", in: page))
            share.sendActions(for: .touchUpInside)
            share.sendActions(for: .touchUpInside)
            try await waitFor { sheets.count == index + 1 }
            let url = try #require(urls.last)
            #expect(try Data(contentsOf: url) == Data(previewText.utf8))
            #expect(urls.count == index + 1)
            #expect(sheets[index].url == url)
            sheets[index].finish(false)
            try await waitFor {
                !FileManager.default.fileExists(atPath: url.path) && self.button("Share connection log", in: page)?.isEnabled == true
            }
            let exports = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            #expect(exports.isEmpty)
        }
        #expect(buildCount == 1)
        let refresh = try #require(button("Refresh", in: page))
        refresh.sendActions(for: .touchUpInside)
        try await waitFor { buildCount == 2 && self.button("Preview file", in: page)?.isEnabled == true }
        let updatedPreview = try #require(button("Preview file", in: page))
        updatedPreview.sendActions(for: .touchUpInside)
        #expect(routes.last == .connectionLogPreview(changed))
        #expect(urls.count == 2)
        #expect(sheets.count == 2)
    }

    @Test func leavingDuringSharePreparationDeletesTheUnpresentedFile() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let blocked = AsyncStream<Void>.makeStream()
        defer { blocked.continuation.finish() }
        var started = false
        var created: URL?
        let report = ConnectionReport.report(bytes: Data("{\"omittedCount\":0}\n".utf8), omittedCount: 0)
        let session = Pages(log: .init(build: { report }, prepareShare: { report in
            started = true
            var iterator = blocked.stream.makeAsyncIterator()
            _ = await iterator.next()
            let file = try await report.prepareShare(in: scratch)
            created = file?.url
            return file
        }, present: { _, _ in Issue.record("A page that was popped presented a share sheet") }))
        let nav = UINavigationController(rootViewController: UIViewController())
        nav.setNavigationBarHidden(true, animated: false)
        let page = try session.page(.connectionLog, back: { _ = nav.popViewController(animated: false) })
        let window = try host(nav)
        defer { window.isHidden = true }
        nav.pushViewController(page, animated: false)
        window.layoutIfNeeded()
        try await waitFor { self.button("Share connection log", in: page) != nil }
        let share = try #require(button("Share connection log", in: page))
        share.sendActions(for: .touchUpInside)
        try await waitFor { started }
        let back = try #require(button("Back", in: page))
        back.sendActions(for: .touchUpInside)
        blocked.continuation.yield()
        #expect(nav.topViewController !== page)
        try await waitFor {
            guard let created else { return false }
            return !FileManager.default.fileExists(atPath: created.path)
        }
    }

    @Test func reportActionsFromBeforeRefreshOrBackDoNotRun() async throws {
        let initial = Data("{\"omittedCount\":0}\n{\"event\":\"launch\"}\n".utf8)
        let updated = Data("{\"omittedCount\":1}\n{\"event\":\"phase\"}\n".utf8)
        var source = ConnectionReport.report(bytes: initial, omittedCount: 0)
        var prepareCount = 0
        var presentCount = 0
        var routes: [DiagnosticsRoute] = []
        let session = Pages(log: .init(build: { source }, prepareShare: { _ in
            prepareCount += 1
            Issue.record("A retired Share action prepared a file")
            return nil
        }, present: { _, _ in presentCount += 1 }))
        let nav = UINavigationController(rootViewController: UIViewController())
        nav.setNavigationBarHidden(true, animated: false)
        let page = try session.page(.connectionLog, navigate: { routes.append($0) },
                                    back: { _ = nav.popViewController(animated: false) })
        let window = try host(nav)
        defer { window.isHidden = true }
        nav.pushViewController(page, animated: false)
        window.layoutIfNeeded()
        try await waitFor { self.button("Preview file", in: page) != nil }
        let oldPreview = try #require(button("Preview file", in: page))
        let oldShare = try #require(button("Share connection log", in: page))

        source = .report(bytes: updated, omittedCount: 1)
        let refresh = try #require(button("Refresh", in: page))
        refresh.sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: page).contains("1 entry omitted") }
        let currentPreview = try #require(button("Preview file", in: page))
        let currentShare = try #require(button("Share connection log", in: page))
        oldPreview.sendActions(for: .touchUpInside)
        oldShare.sendActions(for: .touchUpInside)
        #expect(routes.isEmpty)
        #expect(button("Share connection log", in: page)?.isEnabled == true)
        currentPreview.sendActions(for: .touchUpInside)
        #expect(routes == [.connectionLogPreview(updated)])

        let back = try #require(button("Back", in: page))
        back.sendActions(for: .touchUpInside)
        #expect(nav.topViewController !== page)
        currentPreview.sendActions(for: .touchUpInside)
        currentShare.sendActions(for: .touchUpInside)
        #expect(routes == [.connectionLogPreview(updated)])
        #expect(prepareCount == 0)
        #expect(presentCount == 0)
    }

    @Test func aDroppedActivityControllerDeletesItsFileAndRestoresControls() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let report = ConnectionReport.report(bytes: Data("{\"omittedCount\":0}\n".utf8), omittedCount: 0)
        var urls: [URL] = []
        var sheet: ShareSheetStandIn?
        let session = Pages(log: .init(build: { report }, prepareShare: { report in
            let file = try await report.prepareShare(in: scratch)
            if let file { urls.append(file.url) }
            return file
        }, makeSheet: ShareSheetStandIn.init, present: { sheet = $1 as? ShareSheetStandIn }))
        let page = try session.page(.connectionLog)
        let window = try host(page)
        defer { window.isHidden = true }
        try await waitFor { self.button("Share connection log", in: page)?.isEnabled == true }
        let share = try #require(button("Share connection log", in: page))
        share.sendActions(for: .touchUpInside)
        try await waitFor { sheet != nil }
        let first = try #require(urls.first)
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(button("Refresh", in: page)?.isEnabled == false)

        sheet = nil
        try await waitFor { !FileManager.default.fileExists(atPath: first.path) }
        try await waitFor { self.button("Share connection log", in: page)?.isEnabled == true }
        #expect(button("Preview file", in: page)?.isEnabled == true)
        #expect(button("Refresh", in: page)?.isEnabled == true)
        let shareAgain = try #require(button("Share connection log", in: page))
        shareAgain.sendActions(for: .touchUpInside)
        try await waitFor { sheet != nil && urls.count == 2 }
        let second = try #require(urls.last)
        #expect(second != first)
        #expect(FileManager.default.fileExists(atPath: second.path))
        sheet?.finish(true)
        sheet = nil
        try await waitFor { !FileManager.default.fileExists(atPath: second.path)
            && self.button("Share connection log", in: page)?.isEnabled == true }
        #expect(text(in: page).contains("Couldn’t prepare the file for sharing."))
    }

    @Test func presentsAndDismissesTheActivityControllerInItsOwnWindow() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let report = ConnectionReport.report(bytes: Data("{\"omittedCount\":0}\n".utf8), omittedCount: 0)
        var exportURL: URL?
        let session = Pages(log: .init(build: { report }, prepareShare: { report in
            let file = try await report.prepareShare(in: scratch)
            exportURL = file?.url
            return file
        }, makeSheet: ShareSheetStandIn.init))
        let page = try session.page(.connectionLog)
        // A phone-width window on a tablet would test a compact sheet instead of a popover.
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = try host(page, size: scene.effectiveGeometry.coordinateSpace.bounds.size)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        try await waitFor { self.button("Share connection log", in: page)?.isEnabled == true }
        #expect(page.presentedViewController == nil)
        #expect(exportURL == nil)

        let share = try #require(button("Share connection log", in: page))
        let anchor = share.convert(share.bounds, to: page.view)
        try #require(page.view.bounds.intersects(anchor))
        share.sendActions(for: .touchUpInside)
        try await waitFor {
            guard let activity = page.presentedViewController as? ShareSheetStandIn else { return false }
            return !activity.isBeingPresented && activity.viewIfLoaded?.window === window
        }
        let url = try #require(exportURL)
        #expect(FileManager.default.fileExists(atPath: url.path))
        if page.traitCollection.userInterfaceIdiom == .pad {
            let popover = try #require(page.presentedViewController?.popoverPresentationController)
            #expect(popover.sourceView === page.view)
            #expect(popover.sourceRect == anchor.intersection(page.view.bounds))
        }

        await withCheckedContinuation { done in page.dismiss(animated: false) { done.resume() } }
        #expect(page.presentedViewController == nil)
        try await waitFor { !FileManager.default.fileExists(atPath: url.path) }
        try await waitFor { self.button("Share connection log", in: page)?.isEnabled == true }
    }

    private func host(_ page: UIViewController, size: CGSize = CGSize(width: 402, height: 1_100),
                      category: UIContentSizeCategory = .large) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.preferredContentSizeCategory = category
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func button(_ label: String, in page: UIViewController) -> UIButton? {
        views(in: page.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == label }
    }

    private func text(in page: UIViewController) -> [String] {
        views(in: page.view).compactMap { ($0 as? UILabel)?.text }
    }

    private func spoken(in page: UIViewController) -> [String] {
        views(in: page.view).flatMap { [$0.accessibilityLabel, $0.accessibilityValue].compactMap { $0 } }
    }

    private func views(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views(in:)) }

    private func waitFor(source: SourceLocation = #_sourceLocation, _ predicate: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while !predicate(), clock.now < deadline { await Task.yield() }
        try #require(predicate(), "The hosted page did not update", sourceLocation: source)
    }
}

/// Stands in for the system's share sheet, and lets go of the file as it does.
private final class ShareSheetStandIn: UIViewController {
    let url: URL
    let finish: @Sendable (Bool) -> Void

    init(_ url: URL, _ finish: @escaping @Sendable (Bool) -> Void) {
        self.url = url
        self.finish = finish
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }
}

@MainActor
private struct Pages {
    let factory: DiagnosticsPageFactory

    init(notifications: @escaping () async -> DiagnosticsNotificationFacts = {
        .init(permission: nil, registration: .status(.notChecked), currentlyListed: [], unreadable: .unavailable, withdrawn: [])
    }, permissions: AppPermissionAccess = .init(read: { [:] }, request: { _ in
        Issue.record("Unexpected permission request")
    }, openSettings: { Issue.record("Unexpected settings open") }),
         sceneNotifications: NotificationCenter = NotificationCenter(),
         messages: @escaping () async -> DiagnosticsMessageFacts = {
             .init(timeToAppearMilliseconds: .notRecorded, sendHistoryBytes: .notRecorded, refreshInterval: .notRecorded,
                   attachmentRefusals: [])
         }, avatars: @escaping () async -> [Date] = { [] },
         log: DiagnosticsConnectionLogAccess = .init(build: { Issue.record("Unexpected report build"); return .failed },
             prepareShare: { _ in Issue.record("Unexpected report export"); return nil })) {
        let generation = UUID()
        let computers = DiagnosticsComputerStore(computers: ComputersModel(), sources: { .init(account: generation, computers: []) })
        let checks = DiagnosticsCheckStore(renewalState: { nil }, internetRead: { _ in
            Issue.record("Unexpected internet check")
            return .init(https: .failed, webSocket: .notChecked)
        }, membershipRead: { _ in Issue.record("Unexpected membership check"); return .unconfirmed })
        let local = DiagnosticsLocalFacts(approval: { .status(.notChecked) }, messages: messages,
            avatarFailures: avatars, notifications: notifications)
        factory = DiagnosticsPageFactory(computers: computers, checks: checks, localFacts: local, permissions: permissions,
            sceneNotifications: sceneNotifications, connectionReport: log)
    }

    func page(_ route: DiagnosticsRoute, navigate: @escaping (DiagnosticsRoute) -> Void = { _ in },
              back: @escaping () -> Void = {}) throws -> UIViewController {
        try #require(factory.makePage(for: route, onNavigate: navigate, onBack: back))
    }
}
