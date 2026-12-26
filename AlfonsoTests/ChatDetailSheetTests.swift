import Observation
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ChatDetailSheetTests {
    @Test func anOpenFollowingSheetReadsTheProfileUntilTheShownLevelIsPicked() async throws {
        let fixture = try ChatDetailSheetFixture()
        defer { fixture.tearDown() }
        let sheet = try await fixture.open()
        if let popover = sheet.popoverPresentationController {
            let gearFrame = fixture.gear.convert(fixture.gear.bounds, to: fixture.window)
            #expect(popover.arrowDirection == .up)
            #expect(sheet.view.convert(sheet.view.bounds, to: fixture.window).minY >= gearFrame.maxY)
        }
        let conversation = try fixture.control("level.conversation", in: sheet)
        #expect(conversation.isSelected)
        fixture.profile.savviness = 2
        let activity = try fixture.control("level.activity", in: sheet)
        try await ChatDetailSheetFixture.wait("Activity selected by the profile") { activity.isSelected }
        try await fixture.tap("level.activity", in: sheet)
        fixture.profile.savviness = 3
        await Task.yield()
        #expect(activity.isSelected)
        let reopened = ChatLevelStore(defaults: fixture.defaults, table: fixture.table)
        #expect(reopened.level(for: fixture.agentID, computerSavviness: 3) == "activity")
        #expect(reopened.level(for: "other", computerSavviness: 3) == "everything")

        for level in fixture.table.levels {
            try await fixture.tap("level.\(level.id)", in: sheet)
            let sentence = level.sentence.replacingOccurrences(of: "{agent}", with: "CKIOS")
            #expect(fixture.labels(in: sheet).contains("\(level.name): \(sentence)"))
            #expect(fixture.levels.level(for: fixture.agentID, computerSavviness: nil) == level.id)
        }
        try await fixture.escape(sheet)
    }

    @Test func hidingStretchesDisablesOnlyGroupingAndKeepsTheSavedChoice() async throws {
        let fixture = try ChatDetailSheetFixture()
        defer { fixture.tearDown() }
        let sheet = try await fixture.open()
        try await fixture.tap("level.conversation", in: sheet)
        try await fixture.expand(sheet)
        try await fixture.tap("kind.thinking.show", in: sheet)
        let group = try #require(try fixture.control("kind.thinking.group", in: sheet) as? UISwitch)
        #expect(!group.isEnabled && !group.isOn)
        try await fixture.tap("kind.thinking.collapse", in: sheet)
        let saved = try #require(fixture.tuning.values(for: "conversation")?.kinds["thinking"])
        #expect(saved.group && !saved.short && saved.show)
        try await fixture.tap("stretch.open", in: sheet)
        #expect(group.isEnabled && group.isOn)
        try await fixture.tap("kind.thinking.group", in: sheet)
        try await fixture.tap("stretch.hidden", in: sheet)
        #expect(!group.isEnabled && !group.isOn)
        try await fixture.tap("stretch.open", in: sheet)
        #expect(group.isEnabled && !group.isOn)
    }

    @Test func advancedTapsChangeOnlyTheSelectedLevelsFoldValuesAndResetRemovesOnlyItsSet() async throws {
        let fixture = try ChatDetailSheetFixture()
        defer { fixture.tearDown() }
        let sheet = try await fixture.open()
        try await fixture.tap("level.activity", in: sheet)
        try await fixture.expand(sheet)
        try await fixture.tap("time", in: sheet)
        let changedActivity = try #require(fixture.tuning.values(for: "activity"))
        #expect(changedActivity.time)

        try await fixture.tap("level.work", in: sheet)
        let defaults = try #require(fixture.tuning.values(for: "work"))
        for kind in fixture.table.kinds {
            let before = try #require(defaults.kinds[kind.id])
            let prefix = "kind.\(kind.id)"
            try await fixture.tap("\(prefix).show", in: sheet)
            #expect(fixture.tuning.values(for: "work")?.kinds[kind.id]?.show == !before.show)
            if before.show { try await fixture.tap("\(prefix).show", in: sheet) }
            let group = fixture.find("\(prefix).group", in: sheet)
            let collapse = fixture.find("\(prefix).collapse", in: sheet)
            #expect((group != nil) == kind.canStandApart)
            #expect((collapse != nil) == (kind.shortForm != nil))
            if group != nil {
                try await fixture.tap("\(prefix).group", in: sheet)
                #expect(fixture.tuning.values(for: "work")?.kinds[kind.id]?.group == !before.group)
            }
            if collapse != nil {
                try await fixture.tap("\(prefix).collapse", in: sheet)
                #expect(fixture.tuning.values(for: "work")?.kinds[kind.id]?.short == !before.short)
            }
        }
        for stretch in fixture.table.stretches {
            try await fixture.tap("stretch.\(stretch.id)", in: sheet)
            #expect(fixture.tuning.values(for: "work")?.stretches == stretch.id)
        }
        let fields: [(String, KeyPath<ChatLevelsTable.Values, Bool>)] = [
            ("bubbles", \.bubbles), ("time", \.time), ("tokens", \.tokens), ("seal", \.seal), ("lines", \.lines),
        ]
        for (id, field) in fields {
            try await fixture.tap(id, in: sheet)
            #expect(fixture.tuning.values(for: "work")?[keyPath: field] == !defaults[keyPath: field])
        }

        #expect(fixture.labels(in: sheet).contains("Work: changed by you."))
        let saved = ChatLevelTuningStore(table: fixture.table, file: fixture.tuningFile)
        #expect(saved.values(for: "work") == fixture.tuning.values(for: "work"))
        #expect(saved.changed("work"))
        try await fixture.tap("reset", in: sheet)
        #expect(fixture.visibleControl("reset", in: sheet) == nil)
        let reset = ChatLevelTuningStore(table: fixture.table, file: fixture.tuningFile)
        #expect(reset.values(for: "work") == defaults)
        #expect(!reset.changed("work"))
        #expect(reset.values(for: "activity") == changedActivity)
        #expect(fixture.levels.level(for: fixture.agentID, computerSavviness: 3) == "work")
        try await fixture.collapse(sheet)
        try await fixture.escape(sheet)
    }

    /// The chosen stretch shows only its tick. Its row is a selected plain
    /// button, and iOS draws a tinted fill behind one of those unless the
    /// button sets its own background.
    @Test func theChosenStretchDrawsNoFillBehindItsRow() async throws {
        let fixture = try ChatDetailSheetFixture()
        defer { fixture.tearDown() }
        let sheet = try await fixture.open()
        try await fixture.expand(sheet)
        let id = try #require(fixture.table.stretches.first?.id)
        try await fixture.tap("stretch.\(id)", in: sheet)
        let button = try #require(fixture.control("stretch.\(id)", in: sheet) as? UIButton)
        #expect(button.isSelected)
        button.updateConfiguration()
        sheet.view.layoutIfNeeded()
        // Right of the words, where only a fill behind the row could draw.
        var pixel: [UInt8] = [0, 0, 0, 0]
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: -(button.bounds.width - 8), y: -button.bounds.midY)
        button.layer.render(in: context)
        #expect(pixel[3] == 0, "the selected row drew a fill: \(pixel)")
    }

    @Test func sheetWithoutWidthStartsAtMediumAndGrowsToLarge() async throws {
        let fixture = try ChatDetailSheetFixture(sizeClass: .compact)
        defer { fixture.tearDown() }
        let sheet = try await fixture.open()
        let controller = try #require(sheet.sheetPresentationController)
        #expect(controller.selectedDetentIdentifier == .medium)
        #expect(controller.prefersGrabberVisible)
        #expect(fixture.visibleControl("width.focused", in: sheet) == nil)
        let halfHeight = sheet.view.bounds.height
        try await fixture.expand(sheet)
        #expect(controller.selectedDetentIdentifier == .large)
        if fixture.window.traitCollection.verticalSizeClass == .regular {
            #expect(sheet.view.bounds.height > halfHeight)
        }
        try await fixture.collapse(sheet)
        #expect(controller.selectedDetentIdentifier == .medium)
        try await fixture.escape(sheet)
    }

    @Test func regularWidthIsOnlyOnIPadAndAllChoicesUseTheAgentStore() async throws {
        let fixture = try ChatDetailSheetFixture(sizeClass: .regular, navigationGear: true)
        defer { fixture.tearDown() }
        try await fixture.settle()
        let sheet = try await fixture.open()
        guard fixture.window.traitCollection.userInterfaceIdiom == .pad else {
            #expect(sheet.presentationController is UISheetPresentationController)
            #expect(fixture.visibleControl("width.focused", in: sheet) == nil)
            try await fixture.escape(sheet)
            return
        }
        let popover = try #require(sheet.popoverPresentationController)
        let frame = try #require(fixture.barGear.frame(in: fixture.window))
        #expect(!frame.isEmpty)
        #expect(popover.sourceRect == frame)
        #expect(popover.sourceView === fixture.window)
        #expect(popover.permittedArrowDirections == .up)
        #expect(sheet.preferredContentSize.width == 380)
        #expect(sheet.view.bounds.width == 380)
        #expect(popover.arrowDirection == .up)
        #expect(sheet.view.convert(sheet.view.bounds, to: fixture.window).minY >= frame.maxY)
        #expect(sheet.adaptivePresentationStyle(for: popover, traitCollection: .init(horizontalSizeClass: .compact)) == .pageSheet)
        for (id, points) in [("focused", "560 pt"), ("comfortable", "720 pt"), ("wide", "960 pt")] {
            try await fixture.tap("width.\(id)", in: sheet)
            let button = try fixture.control("width.\(id)", in: sheet)
            #expect(button.isSelected)
            #expect(button.accessibilityValue == points)
            #expect(fixture.levels.width(for: fixture.agentID) == id)
        }
        #expect(fixture.levels.width(for: "other") == "comfortable")
        #expect(fixture.levels.level(for: fixture.agentID, computerSavviness: 3) == "everything")
        try await fixture.escape(sheet)
    }

    // The test runner waits in the foreground so the simulator can deliver a real touch to UIKit's popover backdrop.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_CHAT_DETAIL_OUTSIDE_TAP"] == "1"))
    func iPadOutsideTapDismissesThePopover() async throws {
        let fixture = try ChatDetailSheetFixture(sizeClass: .regular)
        defer { fixture.tearDown() }
        try #require(fixture.window.traitCollection.userInterfaceIdiom == .pad)
        let sheet = try await fixture.open()
        let popover = try #require(sheet.popoverPresentationController)
        #expect(popover.sourceView === fixture.gear)
        try #require(sheet.presentingViewController != nil)
        print("Waiting for the simulator outside tap on the Chat detail popover")
        try await ChatDetailSheetFixture.wait("UIKit to dismiss after an outside tap", attempts: 1200) {
            sheet.presentingViewController == nil
        }
        try await Task.sleep(for: .seconds(2)) // Leave the dismissed fixture visible for accessibility inspection.
    }
}

@MainActor
final class ChatDetailSheetFixture {
    @Observable final class Profile {
        var savviness: Int?
    }

    let table: ChatLevelsTable
    let defaults: UserDefaults
    let levels: ChatLevelStore
    let tuning: ChatLevelTuningStore
    let tuningFile: URL
    let profile = Profile()
    let agentID = "chat-detail-fixture"
    let window: UIWindow
    let gear = UIButton(type: .system)
    let barGear = UIBarButtonItem(image: UIImage(systemName: "gearshape"), style: .plain, target: nil, action: nil)
    private let host = UIViewController()
    private let navigation: UINavigationController?
    private let previous: UIWindow?
    private let defaultsDomain = "ChatDetailSheetTests.\(UUID().uuidString)"

    init(sizeClass: UIUserInterfaceSizeClass? = nil, navigationGear: Bool = false,
         style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large) throws {
        table = try ChatLevelTestSupport.table()
        defaults = try #require(UserDefaults(suiteName: defaultsDomain))
        levels = ChatLevelStore(defaults: defaults, table: table)
        tuningFile = FileManager.default.temporaryDirectory.appendingPathComponent(defaultsDomain).appendingPathComponent("chat-levels.json")
        tuning = ChatLevelTuningStore(table: table, file: tuningFile)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        if let sizeClass { window.traitOverrides.horizontalSizeClass = sizeClass }
        navigation = navigationGear ? UINavigationController(rootViewController: host) : nil
        window.rootViewController = navigation ?? host
        host.view.backgroundColor = PaperPalette.paper
        if navigationGear {
            host.navigationItem.rightBarButtonItem = barGear
        } else {
            gear.setImage(UIImage(systemName: "gearshape"), for: .normal)
            gear.tintColor = PaperPalette.ink
            gear.accessibilityLabel = "Show chat detail"
            gear.translatesAutoresizingMaskIntoConstraints = false
            host.view.addSubview(gear)
            NSLayoutConstraint.activate([
                gear.topAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.topAnchor, constant: 8),
                gear.trailingAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
                gear.widthAnchor.constraint(equalToConstant: 44), gear.heightAnchor.constraint(equalToConstant: 44),
            ])
        }
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func open() async throws -> ChatDetailSheet {
        let sheet = ChatDetailSheet(levelKey: .agent(agentID), agentName: "CKIOS", table: table, levelStore: levels,
                                    tuningStore: tuning, computerSavviness: { [profile] in profile.savviness })
        if navigation != nil {
            sheet.present(from: host, anchoredTo: barGear, animated: false)
        } else {
            sheet.present(from: host, anchoredTo: gear, animated: false)
        }
        window.layoutIfNeeded()
        sheet.view.layoutIfNeeded()
        try await Self.wait("the presentation") { sheet.view.window === self.window && !sheet.isBeingPresented }
        try await settle()
        return sheet
    }

    func tearDown() {
        host.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
        defaults.removePersistentDomain(forName: defaultsDomain)
        try? FileManager.default.removeItem(at: tuningFile.deletingLastPathComponent())
    }

    func find(_ id: String, in sheet: ChatDetailSheet) -> UIControl? {
        descendants(of: UIControl.self, in: sheet.view).first { $0.accessibilityIdentifier == "chat-detail.\(id)" }
    }

    func visibleControl(_ id: String, in sheet: ChatDetailSheet) -> UIControl? {
        guard let view = find(id, in: sheet) else { return nil }
        var ancestor: UIView? = view
        while let candidate = ancestor {
            if candidate.isHidden { return nil }
            ancestor = candidate.superview
        }
        return view
    }

    func control(_ id: String, in sheet: ChatDetailSheet) throws -> UIControl {
        try #require(visibleControl(id, in: sheet), "\(id) should be visible")
    }

    func scroll(in sheet: ChatDetailSheet) throws -> UIScrollView {
        try #require(descendants(of: UIScrollView.self, in: sheet.view).first { $0.accessibilityIdentifier == "chat-detail.scroll" })
    }

    func labels(in sheet: ChatDetailSheet) -> [String] {
        descendants(of: UILabel.self, in: sheet.view).compactMap(\.text)
    }

    func tap(_ id: String, in sheet: ChatDetailSheet) async throws {
        let control = try control(id, in: sheet)
        let scroll = try scroll(in: sheet)
        try #require(control.isEnabled, "\(id) must be enabled to tap it")
        try await Self.wait("a hit on \(id)") {
            window.layoutIfNeeded()
            if control.isDescendant(of: scroll) {
                let rect = control.convert(control.bounds, to: scroll)
                if !scroll.bounds.insetBy(dx: 0, dy: 8).contains(CGPoint(x: rect.midX, y: rect.midY)) {
                    scroll.scrollRectToVisible(rect.insetBy(dx: 0, dy: -12), animated: false)
                    window.layoutIfNeeded()
                }
            }
            let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            let hit = window.hitTest(point, with: nil)
            return hit === control || hit?.isDescendant(of: control) == true
        }
        if let toggle = control as? UISwitch {
            toggle.setOn(!toggle.isOn, animated: false)
            toggle.sendActions(for: .valueChanged)
        } else {
            control.sendActions(for: .touchUpInside)
        }
    }

    func expand(_ sheet: ChatDetailSheet) async throws {
        try await tap("advanced", in: sheet)
        try await Self.wait("Advanced expanded") { self.visibleControl("bubbles", in: sheet) != nil }
        try await settle()
    }

    func collapse(_ sheet: ChatDetailSheet) async throws {
        try await tap("advanced", in: sheet)
        try await Self.wait("Advanced collapsed") { self.visibleControl("bubbles", in: sheet) == nil }
        try await settle()
    }

    func escape(_ sheet: ChatDetailSheet) async throws {
        try #require(sheet.presentingViewController != nil)
        try #require(sheet.accessibilityPerformEscape())
        try await Self.wait("the accessibility escape to dismiss the sheet") { sheet.presentingViewController == nil }
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()
    }

    /// Waits up to ten seconds. In a full run other suites share the main
    /// thread, so a chat's first draw can take several seconds.
    static func wait(_ description: String, attempts: Int = 200, until ready: () -> Bool) async throws {
        for _ in 0..<attempts {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(ready(), "Timed out waiting for \(description)")
    }

    private func descendants<T: UIView>(of type: T.Type, in view: UIView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(of: type, in: $0) }
    }
}
