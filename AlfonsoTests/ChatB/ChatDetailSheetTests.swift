import Observation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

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
            let sentence = level.sentence.replacingOccurrences(of: "{agent}", with: "CORAL")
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
