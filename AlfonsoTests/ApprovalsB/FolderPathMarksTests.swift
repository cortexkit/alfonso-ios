import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A space at the start or end of a folder name is easy to miss, so every
/// shown copy of a folder path marks each such space with ␠ and VoiceOver
/// reads the mark as the word "space". The path that is matched, stored and
/// sent keeps its spaces.
@MainActor
struct FolderPathMarksTests {
    private static let mark = "\u{2420}"
    /// A space at both edges of one folder name and at the end of the last.
    private static let edge = "/fixture/ notes /drafts "
    private static let shown = "/fixture/␠notes␠/drafts␠"
    private static let spoken = "/fixture/ space notes space /drafts space"

    // MARK: The rule

    @Test func leadingTrailingAndBothEdgeSpacesShowAsMarks() {
        #expect(VisibleCodes.folderPath("/fixture/ notes") == "/fixture/␠notes")
        #expect(VisibleCodes.folderPath("/fixture/notes ") == "/fixture/notes␠")
        #expect(VisibleCodes.folderPath("/fixture/  notes  ") == "/fixture/␠␠notes␠␠")
        #expect(VisibleCodes.folderPath(" /fixture") == "␠/fixture")
        // A folder name made only of spaces marks every space.
        #expect(VisibleCodes.folderPath("/fixture/   /end") == "/fixture/␠␠␠/end")
    }

    @Test func aFolderInTheMiddleOfThePathIsMarkedToo() {
        #expect(VisibleCodes.folderPath("/fixture/ middle /end") == "/fixture/␠middle␠/end")
        #expect(VisibleCodes.folderPath(Self.edge) == Self.shown)
    }

    @Test func innerSpacesAndSeparatorsStayAsTheyAre() {
        for path in ["/fixture/field notes", "/fixture/a  b/c d", "//fixture//", #"C:\Field Notes\x"#, "/fixture/東京-é", ""] {
            #expect(VisibleCodes.folderPath(path) == path)
            #expect(VisibleCodes.spokenFolderPath(path) == path)
        }
        #expect(VisibleCodes.folderPath("/fixture/ field notes ") == "/fixture/␠field notes␠")
    }

    @Test func aMarkAlreadyInANameShowsAsACode() {
        #expect(VisibleCodes.folderPath("/fixture/a\u{2420}b") == #"/fixture/a\u{2420}b"#)
        #expect(VisibleCodes.folderPath("/fixture/\u{2420} ") == #"/fixture/\u{2420}"# + Self.mark)
        #expect(VisibleCodes.spokenFolderPath("/fixture/a\u{2420}b") == #"/fixture/a\u{2420}b"#)
        // Outside folder paths the character is ordinary text.
        #expect(VisibleCodes.display("a\u{2420}b") == "a\u{2420}b")
    }

    @Test func hiddenCharactersStillShowAsCodes() {
        #expect(VisibleCodes.folderPath("/fixture/a\u{202E}b ") == #"/fixture/a\u{202E}b"# + Self.mark)
    }

    @Test func aBackslashRunBeforeAMarkOrACodeIsDoubled() {
        #expect(VisibleCodes.folderPath("/fixture/a\\ /b") == #"/fixture/a\\"# + Self.mark + "/b")
        #expect(VisibleCodes.folderPath("/fixture/\\\\ ") == #"/fixture/\\\\"# + Self.mark)
        #expect(VisibleCodes.folderPath("/fixture/a\\\u{2420}") == #"/fixture/a\\\u{2420}"#)
        #expect(VisibleCodes.folderPath(#"/fixture/a\u{41} "#) == #"/fixture/a\\u{41}"# + Self.mark)
        // Elsewhere a backslash stays as it is: before an inner space, before
        // a separator, or at the end.
        #expect(VisibleCodes.folderPath(#"/fixture/a\ b\/c\"#) == #"/fixture/a\ b\/c\"#)
    }

    @Test func voiceOverReadsEachMarkAsTheWordSpace() {
        #expect(VisibleCodes.spokenFolderPath("/fixture/ notes") == "/fixture/ space notes")
        #expect(VisibleCodes.spokenFolderPath("/fixture/notes  ") == "/fixture/notes space space")
        #expect(VisibleCodes.spokenFolderPath("/fixture/ middle /end") == "/fixture/ space middle space /end")
        #expect(VisibleCodes.spokenFolderPath(" ") == "space")
        #expect(VisibleCodes.spokenFolderPath(Self.edge) == Self.spoken)
    }

    // MARK: Folder approval rows

    private func texts(_ box: MenuBox) -> [String] {
        UIKitComparison.visibleTexts(in: box.make())
    }

    private func controls(_ view: UIView) -> [UIControl] {
        ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap(controls)
    }

    @Test func listRowsShowMarksInTheTitleAndPathAndSpeakTheWordSpace() {
        let layout = FolderApprovalLayout(width: 390, category: .large)
        let unnamed = FolderApprovalRow(kind: .project, displayName: nil, displayPath: Self.edge, target: nil, status: .unverified)
        let named = FolderApprovalRow(kind: .workspace, displayName: "Notes", displayPath: Self.edge, target: nil, status: .unverified)
        let cases: [(FolderApprovalRow, FolderApprovalLayout.Placement, String)] = [
            (unnamed, .trailing, "Project folder, Studio, \(Self.spoken)"),
            (named, .trailing, "Workspace folder, Studio, Notes, \(Self.spoken)"),
            (named, .belowPath, "Workspace folder, Studio, \(Self.spoken)"),
        ]
        for (row, placement, label) in cases {
            let entry = FolderApprovalLayout.Entry(row: row, action: .blocked, approve: nil)
            let words = texts(layout.group([entry], computer: "Studio", placement: placement))
            #expect(words.contains(Self.shown))
            #expect(words.contains(label))
            #expect(!words.contains { $0.contains(Self.edge) })
        }
    }

    @Test func theApproveButtonSpeaksTheMarkedPath() throws {
        let layout = FolderApprovalLayout(width: 390, category: .large)
        let target = FolderApprovalTarget.workspace(workspaceID: "wk-one", fileID: "unix:1:1", root: Self.edge)
        let row = FolderApprovalRow(kind: .workspace, displayName: "Notes", displayPath: Self.edge, target: target, status: .unapproved)
        let entry = FolderApprovalLayout.Entry(row: row, action: .approve(target), approve: {})
        let view = layout.group([entry], computer: "Studio").make()
        let approve = try #require(controls(view).first { $0.accessibilityLabel == FolderApprovalLayout.approveLabel })
        #expect(approve.accessibilityValue == "Workspace folder, Studio, Notes, \(Self.spoken)")
    }

    @Test func statusRowsAndKeptResultsShowMarks() throws {
        let phases: [FolderApprovalCoordinator.Phase] = [
            .unresolved, .waiting, .settled(.approved), .settled(.notSent), .settled(.refused("No.")),
        ]
        for phase in phases { try showsMarks(phase) }
    }

    private func showsMarks(_ phase: FolderApprovalCoordinator.Phase) throws {
        let layout = FolderApprovalLayout(width: 390, category: .large)
        let path = try #require(FolderApprovalPath(Self.edge))
        let target = FolderApprovalTarget.workspace(workspaceID: "wk-one", fileID: "unix:1:1", root: Self.edge)
        let status = FolderApprovalCoordinator.Status(id: UUID(), path: path, target: target, phase: phase)
        let view = layout.statuses([status], computer: "Studio") { _ in }.make()
        let words = UIKitComparison.visibleTexts(in: view)
        let label = "Workspace folder, Studio, \(Self.spoken)"
        #expect(words.contains(Self.shown))
        #expect(words.contains(label))
        #expect(!words.contains { $0.contains(Self.edge) })
        if phase == .unresolved {
            let check = try #require(controls(view).first { $0.accessibilityLabel == FolderApprovalLayout.checkStatus })
            #expect(check.accessibilityValue == label)
        }
        #expect(status.path.value == Self.edge)
    }

    @Test func rowDisplayCopiesMarkThePathButKeepItsValue() {
        let row = FolderApprovalRow(kind: .project, displayName: nil, displayPath: Self.edge, target: nil, status: .unverified)
        #expect(row.displayTitle == Self.shown)
        #expect(row.accessibilityDescription == "Project folder, \(Self.spoken), \(FolderApprovalRow.unverifiedMessage)")
        #expect(row.displayPath == Self.edge)
    }

    // MARK: Project page

    @Test func theProjectPageFolderRowsShowMarks() throws {
        let visit = try ProjectFolderVisit()
        let page = visit.projectPage(roots: [Self.edge])
        defer { page.stop() }
        page.loadViewIfNeeded()
        let words = page.render(width: 350, category: .large).flatMap { UIKitComparison.visibleTexts(in: $0.make()) }
        #expect(words.contains(Self.shown))
        #expect(words.contains { $0.hasPrefix("Project folder, Studio, \(Self.spoken)") })
        #expect(!words.contains { $0.contains(Self.edge) })
    }

    // MARK: Request bytes

    @Test func approvingAnEdgeSpaceFolderSendsItsExactBytes() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project(root: Self.edge))
        let page = try fixture.visit()
        await page.refresh()
        let row = try #require(page.rows.first)
        #expect(row.displayPath == Self.edge)

        let layout = FolderApprovalLayout(width: 390, category: .large)
        let presentation = FolderApprovalLayout.Presentation(model: page, rows: page.rows)
        let words = texts(layout.group(presentation.entries(page.rows), computer: "Studio"))
        #expect(words.contains(Self.shown))

        let choice = try S.pick(page)
        await page.approve(choice)
        let frames = await fixture.client.frames
        #expect(frames.map(\.method) == ["approve_root_confirmed"])
        #expect(frames.map { $0.params["root"] } == [Data(Self.edge.utf8)])
    }
}
