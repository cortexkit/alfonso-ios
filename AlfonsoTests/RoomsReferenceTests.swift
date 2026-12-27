import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct RoomsReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/rooms")
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "rooms").folder
    private static let longRoomTitle = "A longer room title to read when the room card takes more than one line"

    private enum State: String, CaseIterable {
        case list, loading, waiting, empty, unavailable, ended, unfolded
        case newRoom, filled, invalid, createFailure, pendingCreate
        case members, noMembers, memberNotice, memberFailure, invite, inviteNoMatch, inviteFailure
        case addConfirmation, removeConfirmation, leaveConfirmation, adjournConfirmation
        case urgentEveryone, urgentMembers, urgentOn, share, shares

        var inline: Bool {
            [.list, .loading, .waiting, .empty, .unavailable, .ended, .unfolded,
             .urgentEveryone, .urgentMembers, .urgentOn, .share, .shares].contains(self)
        }
        var dynamic: Bool {
            [.newRoom, .members, .invite, .urgentMembers, .share, .empty, .leaveConfirmation].contains(self)
        }
        var confirmation: Bool { [.addConfirmation, .removeConfirmation, .leaveConfirmation, .adjournConfirmation].contains(self) }
        var hasMemberRows: Bool { [.members, .memberNotice, .memberFailure].contains(self) }
        var hasAgentRows: Bool { [.newRoom, .filled, .invalid, .createFailure, .pendingCreate, .invite, .inviteFailure, .inviteNoMatch].contains(self) }
        var hasScrollableRows: Bool { hasMemberRows || hasAgentRows }

        func isScrollableRow(_ label: String?) -> Bool {
            if hasMemberRows { return label?.hasPrefix("Member ") == true }
            if hasAgentRows { return label?.range(of: #"^Agent \d\d$"#, options: .regularExpression) != nil }
            return false
        }

        func isCollectionContent(_ label: String?) -> Bool {
            isScrollableRow(label) || hasAgentRows && (label?.hasPrefix("Up to ") == true || label == "The connection dropped." || label?.hasPrefix("Creating “") == true)
                || hasMemberRows && ["ROOM ACTIONS", "Leave room", "Adjourn room"].contains(label ?? "")
        }
    }

    @Test func roomsAccessibilityAndRenderMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)

        let key = try #require(scene.keyWindow)
        let native = scene.effectiveGeometry.coordinateSpace.bounds.size
        let nativeGeometry = "\(Int(native.width))x\(Int(native.height))"
        let geometries = ProcessInfo.processInfo.environment["ALFONSO_ROOMS_REFERENCE_GEOMETRIES"]?
            .split(separator: ",").map(String.init) ?? [nativeGeometry]
        let sizes = ["402x874": CGSize(width: 402, height: 874), "820x1180": CGSize(width: 820, height: 1180),
                     "1180x820": CGSize(width: 1180, height: 820)]
        let requested = ProcessInfo.processInfo.environment["ALFONSO_ROOMS_REFERENCE_STATES"]?
            .split(separator: ",").map(String.init) ?? []
        let states = State.allCases.filter { requested.isEmpty || requested.contains($0.rawValue) }
        try #require(requested.isEmpty || states.count == Set(requested).count, "Unknown reference state in \(requested)")
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            key.makeKey()
        }
        for geometry in geometries {
            let size = try #require(sizes[geometry], "Unsupported rooms geometry: \(geometry)")
            window.frame = CGRect(origin: .zero, size: size)
            for style in [UIUserInterfaceStyle.light, .dark] {
                let theme = style == .light ? "light" : "dark"
                window.overrideUserInterfaceStyle = style
                window.traitOverrides.preferredContentSizeCategory = .large
                for state in states {
                    try await capture(state, name: "rooms-\(state.rawValue)-\(geometry)-\(theme)", in: window)
                }
                window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
                for state in states where state.dynamic {
                    try await capture(state, name: "rooms-\(state.rawValue)-\(geometry)-\(theme)-axl", in: window)
                }
            }
        }
    }

    @Test func unchangedListAndSheetsDoNotApplyOrReconfigure() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let model = await RoomsLaunchFixture.model()
        #expect(model.rooms.count == 60)
        #expect(model.memberRows.count == 40)
        let list = RoomsListController(model: model, isTabVisible: false, now: { .distantPast })
        let members = RoomMembersSheet(model: model)
        let creation = NewRoomSheet(model: model)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        for (controller, counts) in [(list as UIViewController, { (list.snapshotsApplied, list.viewsConfigured) }),
                                     (members, { (members.snapshotsApplied, members.viewsConfigured) }),
                                     (creation, { (creation.snapshotsApplied, creation.viewsConfigured) })] {
            window.rootViewController = controller
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(125))
            window.layoutIfNeeded()
            let before = counts()
            try #require(before.0 > 0 && before.1 > 0, "The fixture did not lay out visible rows")
            for _ in 0..<3 {
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
            }
            #expect(counts() == before)
        }
    }

    @Test func newRoomCloseGlyphScalesInPlaceWhileItsHitTargetStaysFixed() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let model = await RoomsLaunchFixture.model(roomCount: 0, memberCount: 0)
        let sheet = NewRoomSheet(model: model)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(sheet, in: window)

        let close = try #require(descendants(of: sheet.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Close" })
        for (category, expectedWidth) in [(UIContentSizeCategory.large, 13.0), (.accessibilityExtraLarge, 31.0)] {
            window.traitOverrides.preferredContentSizeCategory = category
            sheet.view.setNeedsLayout()
            window.layoutIfNeeded()
            let drawnWidth = try UIKitComparison.darkInkWidth(of: close, in: window)
            #expect(abs(drawnWidth - expectedWidth) <= 1, "\(category.rawValue): the Close glyph follows body text")
            #expect(close.bounds.size == CGSize(width: 44, height: 44))
            let center = close.convert(CGPoint(x: close.bounds.midX, y: close.bounds.midY), to: window)
            #expect(window.hitTest(center, with: nil)?.isDescendant(of: close) == true)
        }
    }

    @Test func roomSheetCardsHaveAHairlineAndNoShadow() throws {
        let member = RoomMemberCard(.init(id: "member", author: .init(name: "Member", creature: nil,
            tint: .neutral, isSelf: false), detail: "Chair", canRemove: false), onRemove: {})
        let memberSurface = try #require(descendants(of: member).compactMap { $0 as? PaperSurface }.first)
        let noticeSurface = try #require(RoomSheetCard.text("An agent was added.", font: .systemFont(ofSize: 15),
            color: .label) as? PaperSurface)
        for surface in [memberSurface, noticeSurface, RoomSheetCard.wrap(RoomMemberEmpty())] {
            #expect(surface.layer.borderWidth == 0.75)
            #expect(surface.layer.shadowOpacity == 0)
        }
    }

    @Test func fittedConfirmationOwnsTheLightShadowAndKeepsEscapeAsCancel() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let presenter = UIViewController()
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let fits = window.bounds.width >= RoomLifecycleControls.confirmationForm.width
        var confirmations = 0
        let confirmation = RoomLifecycleControls.confirmation(kind: .leave, title: "Fleet") { confirmations += 1 }
        await withCheckedContinuation { continuation in
            confirmation.present(from: presenter, animated: false) { continuation.resume() }
        }
        window.layoutIfNeeded()
        if fits {
            #expect(confirmation.modalPresentationStyle == .custom)
            #expect(confirmation.view.layer.shadowOpacity > 0 && confirmation.view.layer.shadowOpacity < 0.15)
            let grip = try #require(WindowAccessibilityTree.elements(in: window)
                .first { $0.accessibilityLabel == "Sheet Grabber" })
            let frame = window.screen.coordinateSpace.convert(grip.accessibilityFrame, to: window)
            let hit = window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
            #expect(hit?.isDescendant(of: confirmation.view) == true)
            #expect(grip.accessibilityPerformEscape())
        } else {
            #expect(confirmation.modalPresentationStyle == .pageSheet)
            let content = try #require(descendants(of: confirmation.view).compactMap { $0 as? PaperConfirmationContent }.first)
            #expect(content.accessibilityPerformEscape())
        }
        let deadline = ContinuousClock.now + .seconds(30)
        while presenter.presentedViewController != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(presenter.presentedViewController == nil)
        #expect(confirmations == 0)
    }

    @Test func fittedConfirmationDragCanCancelThenDismissWithoutConfirming() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let presenter = UIViewController()
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        guard window.bounds.width >= RoomLifecycleControls.confirmationForm.width else { return }
        var confirmations = 0
        let confirmation = RoomLifecycleControls.confirmation(kind: .leave, title: "Fleet") { confirmations += 1 }
        await withCheckedContinuation { continuation in
            confirmation.present(from: presenter, animated: false) { continuation.resume() }
        }
        let form = try #require(confirmation.presentationController as? PaperConfirmationFormPresentation)
        let restingFrame = confirmation.view.frame

        func drag(finish: Bool) async throws -> Bool {
            try #require(form.beginDragDismissal())
            let coordinator = try #require(confirmation.transitionCoordinator)
            #expect(coordinator.isInteractive)
            return await withCheckedContinuation { continuation in
                let observesCompletion = coordinator.animate(alongsideTransition: nil) { context in
                    continuation.resume(returning: context.isCancelled)
                }
                form.updateDragDismissal(finish ? 0.64 : 0.14)
                form.endDragDismissal(finish: finish)
                if !observesCompletion { continuation.resume(returning: finish) }
            }
        }

        #expect(try await drag(finish: false))
        #expect(presenter.presentedViewController === confirmation)
        #expect(confirmation.view.frame == restingFrame)
        #expect(try await !drag(finish: true))
        #expect(presenter.presentedViewController == nil)
        #expect(confirmations == 0)
    }

    @Test func roomSheetListsExtendPastTheBottomSafeAreaButKeepTheirFinalRowClear() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let presenter = UIViewController()
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let model = await RoomsLaunchFixture.model()
        let sheet = RoomMembersSheet(model: model)
        await withCheckedContinuation { continuation in
            presenter.present(sheet, animated: false) { continuation.resume() }
        }
        for route in [RoomMembersSheet.Route.members, .invite] {
            sheet.open(route, animated: false)
            window.layoutIfNeeded()
            let page = try #require(sheet.navigation.topViewController)
            page.view.layoutIfNeeded()
            let list = try #require(descendants(of: page.view).compactMap { $0 as? UICollectionView }.first)
            let bottom = page.view.safeAreaInsets.bottom
            if scene.traitCollection.userInterfaceIdiom == .phone { try #require(bottom > 0) }
            #expect(abs(list.convert(list.bounds, to: page.view).maxY - page.view.bounds.maxY) < 0.01,
                "\(route) should draw to the sheet's bottom edge")
            #expect(list.adjustedContentInset.bottom == bottom, "\(route) should keep its last row above the bottom safe area")
        }
        await withCheckedContinuation { continuation in
            presenter.dismiss(animated: false) { continuation.resume() }
        }
        let creation = NewRoomSheet(model: model)
        await withCheckedContinuation { continuation in
            presenter.present(creation, animated: false) { continuation.resume() }
        }
        window.layoutIfNeeded()
        let content = descendants(of: creation.view)
        let list = try #require(content.compactMap { $0 as? UICollectionView }.first)
        let action = try #require(content.compactMap { $0 as? PaperButton }.first { $0.accessibilityLabel == "Create room" })
        #expect(list.convert(list.bounds, to: creation.view).maxY < action.convert(action.bounds, to: creation.view).minY)
    }

    @Test func voiceOverCanAdvanceFromTheLastVisibleMember() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let sheet = RoomMembersSheet(model: await RoomsLaunchFixture.model())
        window.rootViewController = sheet
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(200))
        let collection = try #require(descendants(of: sheet.view).compactMap { $0 as? UICollectionView }.first)
        func visibleMembers() -> [String] {
            let viewport = collection.convert(collection.bounds, to: window)
            return Self.visible(UIKitComparison.accessibility(in: window), in: window.bounds, collection: viewport, state: .members)
                .compactMap(\.label).filter { State.members.isScrollableRow($0) }
        }
        let last = try #require(visibleMembers().last)
        let number = try #require(Int(last.dropFirst("Member ".count)))
        let next = "Member \(String(format: "%02d", number + 1))"
        #expect(!visibleMembers().contains(next))
        #expect(collection.accessibilityScroll(.next))
        try await Task.sleep(for: .milliseconds(450))
        #expect(visibleMembers().contains(next), "Accessibility scrolling skipped the next row: \(next)")
    }

    @Test func theRoomControlsKeepTheirOriginalIdentifiers() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let cases: [(State, String, String?, String)] = [
            (.members, "Invite", nil, "room-add-member"),
            (.urgentEveryone, "Urgent", "0", "room-urgent-toggle"),
            (.share, "Edit", nil, "room-share-edit"),
            (.share, "Delete", nil, "room-share-delete"),
            (.createFailure, "The connection dropped.", nil, "room-create-failure"),
        ]
        for (state, label, value, id) in cases {
            let host = try await controller(state)
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(150))
            if state == .createFailure {
                let collection = try #require(descendants(of: host.view).compactMap { $0 as? UICollectionView }.first)
                collection.setContentOffset(CGPoint(x: 0, y: collection.contentSize.height - collection.bounds.height), animated: false)
                collection.layoutIfNeeded()
            }
            let control = try #require(UIKitComparison.accessibility(in: window).first { $0.label == label && $0.value == value })
            #expect(control.accessibilityIdentifier == id)
        }
    }

    private func capture(_ state: State, name: String, in window: UIWindow) async throws {
        let host = try await controller(state)
        if state.inline {
            window.rootViewController = host
            window.makeKeyAndVisible()
        } else {
            let surface = UIViewController()
            surface.view.backgroundColor = AgentPagePalette.UIColors.paper
            window.rootViewController = surface
            window.makeKeyAndVisible()
            // The references were captured with the New room sheet presented
            // straight from the fixture, without the SwiftUI sheet that adds a
            // grabber in the app, so this capture hides the grabber too.
            if host is NewRoomSheet { host.sheetPresentationController?.prefersGrabberVisible = false }
            let presenter: UIViewController
            if state.confirmation {
                let sheet = UIViewController()
                sheet.view.backgroundColor = AgentPagePalette.UIColors.paper
                sheet.modalPresentationStyle = .pageSheet
                await withCheckedContinuation { continuation in
                    surface.present(sheet, animated: false) { continuation.resume() }
                }
                let deadline = ContinuousClock.now + .seconds(30)
                while sheet.viewIfLoaded?.window == nil && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                try #require(sheet.viewIfLoaded?.window != nil, "Confirmation presenter did not attach to a window")
                presenter = sheet
            } else { presenter = surface }
            await withCheckedContinuation { continuation in
                if let confirmation = host as? PaperConfirmationController {
                    confirmation.present(from: presenter, animated: false) { continuation.resume() }
                } else {
                    presenter.present(host, animated: false) { continuation.resume() }
                }
            }
        }
        try await Task.sleep(for: .milliseconds(state == .waiting ? 720 : state.confirmation ? 420 : 185))
        let capture = try UIKitComparison.capture(window)
        if state != .loading && state != .waiting {
            try #require(!capture.accessibility.isEmpty, "No accessibility elements for \(name)")
        }
        let writesReview = ProcessInfo.processInfo.environment["ALFONSO_WRITE_ROOMS_REVIEW"] == "1"
        if writesReview {
            let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
            try capture.writeAccessibility(to: after.folder, named: name)
            try after.writeReferencePNG(capture.png, named: name)
        }
        let review = writesReview ? UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
            referencePNGFolder: Self.artifacts.appendingPathComponent("before")) : nil
        let collection = descendants(of: host.view).compactMap { $0 as? UICollectionView }.first
        let viewport = collection.map { $0.convert($0.bounds, to: window) }
        let reference = try UIKitComparison.readAccessibility(from: Self.references, named: name)
        let uncapturedIdentifiers = Set(reference.compactMap { element in
            element.accessibilityIdentifier == nil ? Self.originalIdentifier(for: element, state: state) : nil
        })
        let differences = try UIKitComparison.compare(window, referenceIn: Self.references, named: name, review: review,
            capture: capture, allowTruncationOf: Self.originalTruncations(state, captureName: name), select: { elements in
            Self.visible(elements, in: window.bounds, collection: viewport, state: state)
                .map { element in
                    var element = element
                    if let id = Self.originalIdentifier(for: element, state: state),
                       uncapturedIdentifiers.contains(id), element.accessibilityIdentifier == id {
                        element.accessibilityIdentifier = nil
                    }
                    return element
                }
        })
        #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
        if name.contains("-402x874-"), state == .list || state == .unfolded {
            let title = try #require(descendants(of: host.view).compactMap { $0 as? UILabel }
                .first { $0.text == Self.longRoomTitle })
            // At 258 points wide, "when" begins the second line, as in the SwiftUI render.
            #expect(abs(title.bounds.width - 258) < 0.001, "\(name): the title no longer uses the original wrap width")
        }
        verifyHitTesting(in: host.view, window: window, name: name)
        if let collection, state.hasScrollableRows {
            try await verifyScrolling(collection, window: window, host: host, state: state, name: name)
        }
        if !state.inline {
            await withCheckedContinuation { continuation in
                window.rootViewController?.dismiss(animated: false) { continuation.resume() }
            }
        }
    }

    private static func originalTruncations(_ state: State, captureName: String) -> Set<String> {
        guard captureName.contains("-402x874-") else { return [] }
        if state == .list || state == .unfolded {
            return [longRoomTitle]
        }
        if state == .share && captureName.hasSuffix("-axl") {
            return ["Check the release notes before sending the next update. The final review is ready."]
        }
        if state == .newRoom && captureName.hasSuffix("-axl") {
            return ["What brings everyone together?"]
        }
        return []
    }

    private static func originalIdentifier(for element: UIKitComparison.Element, state: State) -> String? {
        switch (element.label, element.value) {
        case ("Invite", _): "room-add-member"
        case ("Urgent", "0"), ("Urgent", "1"): "room-urgent-toggle"
        case ("Edit", _): "room-share-edit"
        case ("Delete", _): "room-share-delete"
        case ("The connection dropped.", _) where state == .createFailure: "room-create-failure"
        default: nil
        }
    }

    private static func visible(_ elements: [UIKitComparison.Element], in window: CGRect, collection: CGRect?, state: State) -> [UIKitComparison.Element] {
        elements.filter { element in
            guard let frame = element.frame else { return true }
            let point = CGPoint(x: frame.midX, y: frame.midY)
            if state.isCollectionContent(element.label), let collection { return collection.contains(point) }
            return window.contains(point)
        }.enumerated().map { index, element in
            var element = element
            element.readingOrder = index
            return element
        }
    }

    private func descendants(of root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { descendants(of: $0) }
    }

    private struct RowAX: Equatable {
        let label: String?
        let value: String?
        let traits: UInt64
        init(_ element: UIKitComparison.Element) {
            label = element.label
            value = element.value
            traits = element.traits
        }
    }

    private func verifyScrolling(_ collection: UICollectionView, window: UIWindow, host: UIViewController, state: State, name: String) async throws {
        let reference = try UIKitComparison.readAccessibility(from: Self.references, named: name)
        let referenceRows = reference.filter { state.isScrollableRow($0.label) }
        // The old lazy grid parks unrealized rows at the same Y coordinate.
        // Compare those rows in the roster order the old grid iterated, not
        // the order in which its prefetch cache vended the accessibility nodes.
        let expected = (state.hasAgentRows ? referenceRows.sorted {
            ($0.label ?? "").localizedStandardCompare($1.label ?? "") == .orderedAscending
        } : referenceRows).map(RowAX.init)
        var collected: [RowAX] = []
        var labels = Set<String>()
        let stop = max(0, collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
        let stride = max(1, collection.bounds.height * 0.65)
        var offset: CGFloat = 0
        while true {
            collection.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            collection.layoutIfNeeded()
            let visible = UIKitComparison.accessibility(in: window)
            for row in visible where state.isScrollableRow(row.label) {
                if let label = row.label, labels.insert(label).inserted { collected.append(RowAX(row)) }
            }
            verifyHitTesting(in: host.view, window: window, name: "\(name) at \(offset)")
            if offset >= stop { break }
            offset = min(offset + stride, stop)
        }
        let expectedLabels = Set(expected.compactMap(\.label))
        #expect(collected.filter { $0.label.map(expectedLabels.contains) == true } == expected, "\(name): scrollable AX rows changed")
        let total = state == .inviteNoMatch ? 0 : 40
        #expect(collected.count == total, "\(name): did not reach all \(total) rows")
        if state.hasAgentRows {
            #expect(collected.compactMap(\.label) == (0..<total).map { "Agent \(String(format: "%02d", $0 + 1))" })
        }
    }

    private func controller(_ state: State) async throws -> UIViewController {
        let isList = [.list, .loading, .waiting, .empty, .unavailable, .ended, .unfolded].contains(state)
        let model = await RoomsLaunchFixture.model(roomCount: state == .list ? 5 : [.ended, .unfolded].contains(state) ? 3 : 0,
            memberCount: isList || state == .noMembers ? 0 : 40, listFailure: state == .unavailable,
            readList: state != .loading && state != .waiting, endedOnly: [.ended, .unfolded].contains(state))
        let filled = NewRoomDraft(title: "A place for the next idea", joinPolicy: "open",
            invitees: [.init(agentID: "candidate-1", name: "Agent 01")])
        switch state {
        case .list, .loading, .waiting, .empty, .unavailable, .ended, .unfolded:
            return RoomsListController(model: model, isTabVisible: false, showsEnded: state == .unfolded)
        case .newRoom, .filled, .invalid, .createFailure:
            return NewRoomSheet(model: model, draft: state == .filled ? filled : nil,
                failure: state == .createFailure ? "The connection dropped." : nil, validatesTitle: state == .invalid)
        case .pendingCreate:
            let pending = RoomLifecycleActions()
            do {
                _ = try await pending.perform(.init(kind: .create, draft: filled), computer: "rooms-fixture", client: LostReply())
            } catch {}
            let pendingModel = await RoomsLaunchFixture.model(roomCount: 0, memberCount: 0, lifecycle: pending)
            return NewRoomSheet(model: pendingModel)
        case .members, .noMembers, .memberNotice, .memberFailure:
            return RoomMembersSheet(model: model,
                notice: state == .memberNotice ? "Agent 01 was added." : nil,
                failure: state == .memberFailure ? "The connection dropped." : nil)
        case .invite, .inviteNoMatch, .inviteFailure:
            let page = RoomAddMemberList(model: model, search: state == .inviteNoMatch ? "No match" : "",
                failure: state == .inviteFailure ? "The connection dropped." : nil, onAdded: { _ in })
            let navigation = UINavigationController(rootViewController: page)
            navigation.modalPresentationStyle = .pageSheet
            return navigation
        case .addConfirmation:
            return RoomAddMemberList.confirmation(name: "Agent 01", room: "ROOM 01")
        case .removeConfirmation:
            return RoomMembersSheet.removalConfirmation(name: "Member 02", room: "ROOM 01")
        case .leaveConfirmation, .adjournConfirmation:
            return RoomLifecycleControls.confirmation(kind: state == .leaveConfirmation ? .leave : .adjourn, title: "Fleet")
        case .urgentEveryone, .urgentMembers, .urgentOn:
            let card = RoomUrgencyCard(urgent: state == .urgentOn, addressing: state == .urgentMembers ? .members : .everyone, onChange: { _ in })
            return RoomCardReferenceHost(card: card, height: card.height)
        case .share, .shares:
            let card = RoomShareCard(text: "Check the release notes before sending the next update. The final review is ready.",
                more: state == .shares ? 2 : 0, onEdit: {}, onDelete: {})
            return RoomCardReferenceHost(card: card, height: card.height)
        }
    }

    private func verifyHitTesting(in root: UIView, window: UIWindow, name: String) {
        func visit(_ element: UIView, clip: CGRect) {
            guard !element.isHidden, element.alpha > 0.01, element.isUserInteractionEnabled else { return }
            let frame = element.convert(element.bounds, to: window)
            let centre = CGPoint(x: frame.midX, y: frame.midY)
            let isControl = (element as? UIControl)?.isEnabled == true && element.accessibilityTraits.contains(.button)
            let isField = (element as? UITextView)?.isEditable == true || (element as? UITextField)?.isEnabled == true
            if (isControl || isField), clip.contains(centre), !frame.isEmpty {
                let hit = window.hitTest(centre, with: nil)
                #expect(hit === element || hit?.isDescendant(of: element) == true,
                    "\(name): \(element.accessibilityLabel ?? String(describing: type(of: element))) is covered at \(centre)")
            }
            let childClip = element.clipsToBounds ? clip.intersection(frame) : clip
            for child in element.subviews { visit(child, clip: childClip) }
        }
        visit(root, clip: window.bounds)
    }

    private final class RoomCardReferenceHost: UIViewController {
        let card: UIView
        let height: (CGFloat, UIContentSizeCategory) -> CGFloat
        init(card: UIView, height: @escaping (CGFloat, UIContentSizeCategory) -> CGFloat) {
            self.card = card
            self.height = height
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = AgentPagePalette.UIColors.paper
            view.addSubview(card)
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let safe = view.safeAreaLayoutGuide.layoutFrame
            let width = safe.width - 24
            let h = height(width, traitCollection.preferredContentSizeCategory)
            card.frame = CGRect(x: safe.minX + 12, y: safe.maxY - 12 - h, width: width, height: h)
        }
    }

    private struct LostReply: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            throw ManagementCallError(message: "lost reply")
        }
    }
}
