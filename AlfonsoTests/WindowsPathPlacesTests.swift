import CryptoKit
import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// Every place that shows or decides something by a path of the computer,
/// given a Windows path. The cards are recorded samples with a Windows path
/// put in.
@MainActor
struct WindowsPathPlacesTests {
    private nonisolated static let file = #"C:\Users\zoe\My Work\report.txt"#
    private nonisolated static let shared = #"\\server\share\folder\a.txt"#

    private static func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }

    // MARK: Permission cards

    @Test(arguments: [file, shared])
    func aFilePermissionCardShowsTheWholePath(_ path: String) throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-ordinary-cards-v1/tool-permission.json")
        let story = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let steps = try #require(story["steps"] as? [[String: Any]])
        let step = try #require(steps.first {
            $0["route"] as? String == "phone" && ($0["request"] as? [String: Any])?["method"] as? String == "consent.get"
        })
        var card = try #require((step["reply"] as? [String: Any])?["result"] as? [String: Any])
        let recorded = try #require((card["paths"] as? [String])?.first)
        card["paths"] = [path]
        card["pattern"] = path
        card["prompt"] = try #require(card["prompt"] as? String).replacingOccurrences(of: recorded, with: path)
        card["facts"] = try #require(card["facts"] as? [[String: Any]]).map { fact in
            fact.merging(["value": fact["value"] as? String == recorded ? path : fact["value"] as Any]) { _, new in new }
        }
        let record = try ElicitationRecord(wire: card)
        #expect(record.options.count { $0.effect.isGrant } == 2)
        let view = ElicitationCardView(store: ElicitationStore(clients: [LinkComputer()]), record: record, factsExpanded: true)
        // The question gets its form when it knows its width.
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 1_200)
        view.refreshContent()
        view.layoutIfNeeded()
        let words = UIKitComparison.visibleTexts(in: view)
        #expect(words.contains(path))
        #expect(words.contains { $0.contains("wants to read 1 path: \(path)") })
    }

    /// The cards of a Windows computer as Approvals recorded them for a phone.
    @Test(arguments: ["tool-read", "tool-write", "tool-exec", "sandbox-escape"])
    func aRecordedWindowsCardShowsItsPathsWhole(file: String) throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/windows-paths-v1/\(file).json")
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let phone = try #require(sample["phone"] as? [String: Any])
        let reply = try Self.json(#require((phone["get"] as? [String: Any])?["reply"]))
        let wire = try #require(JSONSerialization.jsonObject(
            with: FedManagementClient.decodeReply(body: reply, method: FedOperation.consentGet.rawValue)) as? [String: Any])
        let record = try ElicitationRecord(wire: wire)
        #expect(record.options.count { $0.effect.isGrant } == 2)
        let answered = try #require((phone["answer"] as? [String: Any])?["params"] as? [String: Any])
        #expect(record.options.contains { $0.id == answered["choiceId"] as? String })

        guard file == "sandbox-escape" else {
            let view = ElicitationCardView(store: ElicitationStore(clients: [LinkComputer()]), record: record, factsExpanded: true)
            view.refreshContent()
            let words = UIKitComparison.visibleTexts(in: view)
            for path in try #require(wire["paths"] as? [String]) {
                #expect(words.contains { $0.contains(path) }, "\(path) isn't on the card")
            }
            return
        }
        let request = try #require(record.sandboxEscape)
        let recorded = try #require(wire["sandboxEscape"] as? [String: Any])
        #expect(request.isFaithful && request.alwaysPrograms?.refusalNote == nil)
        #expect(request.codeFolder.string == recorded["cwd"] as? String)
        #expect(request.codeShell.string == recorded["shell"] as? String)
        #expect(SandboxEscapeCard.choices(record, nowMs: 10_000) == [.runOnce, .alwaysPrograms, .decline])
    }

    @Test func aSandboxCardWithWindowsPathsIsReadableAndOffersBothChoices() throws {
        for project in [#"C:\Users\zoe\orchard"#, #"\\server\share\orchard"#] {
            let record = try Self.sandboxCard(project: project, programs: [#"C:\Program Files\Git\bin\git.exe"#, "D:/tools/gh.exe"],
                                              worktrees: [project + "-review"])
            let request = try #require(record.sandboxEscape)
            #expect(request.isFaithful)
            #expect(request.codeFolder.string == project)
            #expect(request.codeShell.string == #"C:\Program Files\Git\bin\bash.exe"#)
            #expect(request.alwaysPrograms?.refusalNote == nil)
            #expect(SandboxEscapeCard.choices(record, nowMs: SandboxEscapeSamples.nowMs) == [.runOnce, .alwaysPrograms, .decline])
        }
    }

    @Test(arguments: [#"C:\"#, #"\\server\share"#, #"C:\work\"#, #"C:\work\\app"#, #"C:\work\..\app"#, #"C:\work\.\app"#,
                      #"\\server\share\..\app"#, #"C:work"#, #"work\app"#, #"\\?\C:\work"#, #"\\server"#])
    func aWindowsPathThatIsntPlainCantAlwaysBeAllowed(_ project: String) throws {
        let record = try Self.sandboxCard(project: project, programs: [#"C:\bin\git.exe"#], worktrees: [#"C:\other"#])
        #expect(record.sandboxEscape?.alwaysPrograms?.refusalNote == SandboxEscapeCard.notPlainAlwaysPaths)
        #expect(!SandboxEscapeCard.choices(record, nowMs: SandboxEscapeSamples.nowMs).contains(.alwaysPrograms))
    }

    @Test func aHiddenCharacterInAWindowsPathIsRefusedAsBefore() throws {
        let record = try Self.sandboxCard(project: "C:\\work\\\u{202E}app", programs: [#"C:\bin\git.exe"#], worktrees: [#"C:\other"#])
        #expect(record.sandboxEscape?.isFaithful == false)
        #expect(record.sandboxEscape?.alwaysPrograms?.refusalNote == SandboxEscapeCard.cannotShowAlwaysPrograms)
    }

    private static func sandboxCard(project: String, programs: [String], worktrees: [String]) throws -> ElicitationRecord {
        var wire = try SandboxEscapeSamples.pendingAlways()
        var body = try #require(wire["sandboxEscape"] as? [String: Any])
        body["cwd"] = project
        body["shell"] = #"C:\Program Files\Git\bin\bash.exe"#
        body["always_programs"] = ["project_root": project, "programs": programs, "worktrees": worktrees]
        wire["sandboxEscape"] = body
        return try ElicitationRecord(wire: wire)
    }

    @Test(arguments: [0, 2], [#"C:\Users\zoe\My Work"#, "C:/Users/zoe", #"\\server\share\folder"#])
    func aCardForASavedLoginIsReadAndNamesTheWholeFolder(_ index: Int, _ folder: String) throws {
        var statement = try SecretLocalVectors.statement(index)
        statement["workdir"] = folder
        let record = try SecretLocalVectors.record(bytes: SecretLocalVectors.canonical(statement),
                                                   requestID: #require(statement["request_id"] as? String))
        let item = try #require(SecretUseCard.items(record, members: SecretLocalVectors.members).first?.readable)
        #expect(SecretUseCard.useLines(item.statement).contains("Folder: \(folder)"))
    }

    @Test(arguments: ["C:work", #"work\app"#, #"\work"#, #"\\server"#, #"\\?\C:\work"#])
    func aSavedLoginsFolderMustStillBeAbsolute(_ folder: String) throws {
        var statement = try SecretLocalVectors.statement(0)
        statement["workdir"] = folder
        #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(statement)) }
    }

    @Test func gitOverSSHIsRecognizedByAWindowsProgramsName() throws {
        func isGit(_ program: String) throws -> Bool {
            var statement = try SecretLocalVectors.statement(2)
            statement["command"] = "'\(program)' git@example.test git-receive-pack repo"
            return try #require(SecretUseStatement(bytes: SecretLocalVectors.canonical(statement)).localUse).isGitOverSSH
        }
        #expect(try isGit(#"C:\Windows\System32\OpenSSH\ssh.exe"#))
        #expect(try isGit("C:/Program Files/Git/usr/bin/SSH.EXE"))
        #expect(try isGit("/usr/bin/ssh"))
        #expect(try !isGit(#"C:\tools\notssh.exe"#))
        #expect(try !isGit(#"/tools/C:\ssh"#))
    }

    @Test func aProjectsAccessCardNamesTheWholeFolder() throws {
        let card = try #require(ElicitationRecord(wire: Self.projectAccess(root: "/work/demo")).permissionCard)
        #expect(card.rows.last?.holder.id == "/work/demo" && card.rows.last?.holder.shownName == "/work/demo")
    }

    @Test func aProjectOnWindowsIsNamedByItsWholeFolder() throws {
        for root in [#"C:\Users\zoe\demo"#, #"\\server\share\demo"#] {
            let card = try #require(ElicitationRecord(wire: Self.projectAccess(root: root)).permissionCard, "\(root)")
            #expect(card.rows.last?.holder.id == root && card.rows.last?.holder.shownName == root)
        }
    }

    /// The shared grammar for permissions takes a folder on Windows only with backslashes.
    @Test func aProjectsAccessCardStillNeedsAnAbsoluteFolder() throws {
        for root in ["C:/demo", "C:demo", #"work\demo"#, #"\\server"#] {
            #expect(try ElicitationRecord(wire: Self.projectAccess(root: root)).permissionCard == nil, "\(root)")
        }
    }

    /// The served card of a recorded permission whose folder is `root`.
    private static func projectAccess(root: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/grant-payload-v1/valid.json")
        let samples = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let recorded = try #require((samples["cases"] as? [[String: Any]])?.first {
            ($0["payload_utf8"] as? String)?.contains(#""project_root":"/work/demo""#) == true
        })
        let text = try #require(recorded["payload_utf8"] as? String)
            .replacingOccurrences(of: "/work/demo", with: root.replacingOccurrences(of: #"\"#, with: #"\\"#))
        var payload = try BatchFixtures.object(Data(text.utf8))
        payload["issuer"] = "plexus"
        payload["expires_at_ms"] = NSNull()
        return try BatchFixtures().wire(BatchFixtures.signed(payload), issuer: "plexus")
    }

    @Test func aHiringProposalShowsAWindowsStartFolder() throws {
        func startFolder(_ folder: String) throws -> String? {
            let sample = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
            let body = String(decoding: sample, as: UTF8.self)
                .replacingOccurrences(of: "\\/work\\/hire-persona\\/project", with: folder.replacingOccurrences(of: #"\"#, with: #"\\"#))
            let read = try JSONDecoder().decode(HireDecisionRead.self, from: Data(body.utf8))
            let decision = try #require(read.decision)
            #expect(decision.undisplayedChangeCount == (decision.startFolder == nil ? 1 : 0))
            return decision.startFolder
        }
        #expect(try startFolder(#"C:\Users\zoe\project"#) == #"C:\Users\zoe\project"#)
        #expect(try startFolder(Self.shared) == Self.shared)
        #expect(try startFolder(#"work\project"#) == nil)
    }

    @Test func aSettingsCardNamesAProjectByItsWindowsFolder() {
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "a", name: "a", harness: "h", session: "a", creature: nil),
                          .init(agentID: "b", name: "b", harness: "h", session: "b", creature: nil)], projects: [
            "a": ProjectInformation(id: "folder", roots: [#"C:\Work\api-server"#]),
            "b": ProjectInformation(id: "drive", roots: [#"C:\"#]),
        ])
        #expect(ConfigPlanCard.projectName("folder", directory: directory) == "api-server")
        #expect(ConfigPlanCard.projectName("drive", directory: directory) == "drive")
    }

    @Test func aSettingsCardKeepsAWindowsRootInOnePiece() {
        let joiner = "\u{2060}"
        for (sentence, drawn) in [
            (#"Changes a.jsonc in C:\Users\zoe"#, #"Changes a.jsonc in C\#(joiner):\#(joiner)\\#(joiner)Users\zoe"#),
            (#"Changes a.jsonc in \\server\share"#, #"Changes a.jsonc in \\#(joiner)\\#(joiner)server\share"#),
            ("Changes a.jsonc in /home/zoe", "Changes a.jsonc in /\(joiner)home/zoe"),
        ] {
            #expect(ConfigPlanSectionRow.keepingRoots(sentence) == drawn)
            #expect(drawn.replacingOccurrences(of: joiner, with: "") == sentence)
        }
    }

    // MARK: Folders

    @Test func aFolderPathMarksEdgeSpacesAndKeepsItsBackslashes() {
        #expect(VisibleCodes.folderPath(#"C:\ notes \drafts "#) == #"C:\␠notes␠\drafts␠"#)
        #expect(VisibleCodes.folderPath(#"\\server\share\ a"#) == #"\\server\share\␠a"#)
        #expect(VisibleCodes.spokenFolderPath(#"C:\ notes"#) == #"C:\ space notes"#)
        // A hidden character shows as a code such as \u{202E}. A folder whose name
        // spells that same code gets a second backslash, so the two differ.
        #expect(VisibleCodes.folderPath("C:\\a\u{202E}b") == #"C:\a\u{202E}b"#)
        #expect(VisibleCodes.folderPath(#"C:\a\u{202E}b"#) == #"C:\a\\u{202E}b"#)
    }

    @Test func aLongFolderPathBreaksAfterItsBackslashes() {
        func pieces(_ path: String) -> [String] {
            VisibleCodes.breakingAtSlashes(path).replacingOccurrences(of: "\u{2060}", with: "").components(separatedBy: "\u{200B}")
        }
        #expect(pieces(#"C:\Users\zoe"#) == [#"C:\"#, #"Users\"#, "zoe"])
        #expect(pieces(Self.shared) == [#"\\server\"#, #"share\"#, #"folder\"#, "a.txt"])
        #expect(pieces(#"/a\b/c"#) == ["/", #"a\b/"#, "c"])
    }

    @Test func theFolderListShowsAWholeWindowsPath() {
        let path = #"C:\Users\zoe\a folder with a long name\another folder with a long name\orchard"#
        let row = FolderApprovalRow(kind: .project, displayName: nil, displayPath: path, target: nil, status: .unverified)
        let layout = FolderApprovalLayout(width: 320, category: .large)
        let view = layout.group([.init(row: row, action: .blocked, approve: nil)], computer: "Studio", placement: .belowPath).make()
        let words = UIKitComparison.visibleTexts(in: view).map {
            $0.replacingOccurrences(of: "\u{2060}", with: "").replacingOccurrences(of: "\u{200B}", with: "")
        }
        #expect(words.contains(path))
    }

    // MARK: Projects

    private func fleetRow(root: String) throws -> AgentFleetRow {
        try JSONDecoder().decode(AgentFleetRow.self, from: Self.json([
            "agentId": "a", "displayName": "Ada", "residence": ["harness": "h", "state": "active", "session": "s"],
            "project": ["id": "p", "canonicalRoot": root],
        ]))
    }

    @Test func aProjectWithoutANameTakesItsWindowsFoldersName() throws {
        for (root, name) in [(#"C:\Work\orchard"#, "orchard"), (#"\\server\share\orchard\"#, "orchard"),
                             (#"/work/or\chard"#, #"or\chard"#), (#"C:\"#, nil)] {
            let row = try fleetRow(root: root)
            #expect(AgentPagePresentation.projectName(for: row) == name)
            let assembly = HomeFleetAssembler.assemble(rows: [row], pendingAsks: [], activeID: nil, filter: FleetFilter(), face: { _ in nil })
            #expect(assembly.filterRows.first?.project == name)
        }
    }

    // MARK: Tool rows and changed files

    @Test func aFileToolsRowShowsTheNameThenTheWholeWindowsFolder() {
        for (path, name, folder) in [(Self.file, "report.txt", #"C:\Users\zoe\My Work"#), (Self.shared, "a.txt", #"\\server\share\folder"#),
                                     (#"C:\a.txt"#, "a.txt", #"C:\"#), (#"C:\"#, #"C:\"#, ""), (#"/work/a\b.txt"#, #"a\b.txt"#, "/work")] {
            let row = ChatToolKinds.rowText(tool: "read", input: ["path": path])
            #expect(row.title == name)
            #expect(row.subtitle == folder)
        }
    }

    @Test func aPatchOfWindowsFilesNamesTheFolderTheyShare() {
        let cases: [([String], String?)] = [
            ([#"C:\w\src\a\X.rs"#, #"C:\w\src\b\Y.rs"#], #"C:\w\src"#),
            ([#"C:\w\ab\X.rs"#, #"C:\w\abc\Y.rs"#], #"C:\w"#),
            ([#"C:\X.rs"#, #"C:\w\Y.rs"#], #"C:\"#),
            ([#"C:\w\X.rs"#, #"D:\w\Y.rs"#], nil),
            ([#"C:\w\X.rs"#, "/w/Y.rs"], nil),
            ([#"\\server\share\a\X.rs"#, #"\\server\share\a\Y.rs"#], #"\\server\share\a"#),
            // Nothing beside these says that they came from Windows.
            ([#"src\X.rs"#, #"src\Y.rs"#], nil),
        ]
        for (files, folder) in cases {
            let input = ["patchText": files.map { "*** Update File: \($0)" }.joined(separator: "\n")]
            #expect(ToolPageFileTitle.resolve(tool: "patch", input: input, truncated: []) == .init(name: "2 files", folder: folder), "\(files)")
            let row = ChatToolKinds.rowText(tool: "patch", input: input)
            #expect(row.title == "2 files" && row.subtitle == folder ?? "", "\(files)")
        }
    }

    @Test func aToolPagesTitleSplitsAWindowsPath() {
        func title(_ path: String) -> ToolPageFileTitle? {
            ToolPageFileTitle.resolve(tool: "edit", input: ["filePath": path], truncated: [])
        }
        #expect(title(Self.file) == .init(name: "report.txt", folder: #"C:\Users\zoe\My Work"#))
        #expect(title(Self.shared) == .init(name: "a.txt", folder: #"\\server\share\folder"#))
        #expect(title(#"C:\a.txt"#) == .init(name: "a.txt", folder: #"C:\"#))
        #expect(title(#"/work/a\b.txt"#) == .init(name: #"a\b.txt"#, folder: "/work"))
        #expect(title(#"C:\work\"#) == nil)
        #expect(title(#"\\server\share"#) == nil)
    }

    @Test func aChangedFilesHeadShowsItsNameAndWindowsFolder() throws {
        let head = ToolDiffHeadView(path: Self.file, diff: ToolDiff(parsedHunks: []))
        let words = UIKitComparison.visibleTexts(in: head)
        #expect(words.contains("report.txt") && words.contains(#"C:\Users\zoe\My Work"#))

        let text = String(decoding: try Self.json([Self.file, #"src\b.rs"#].map { ["record": ["path": $0, "hunks": [Any]()]] }), as: UTF8.self)
        var plan = ToolPageBlock.Plan(width: 320)
        plan.files(try #require(RichJSON.parse(text)?.array))
        let shown = plan.parts.compactMap { part -> String? in
            if case let .text(spec) = part.element { spec.text } else { nil }
        }
        for line in ["report.txt", #"C:\Users\zoe\My Work"#, "b.rs", "src"] { #expect(shown.contains(line), "\(line)") }
    }

    // MARK: Files

    @Test func aFileOpensAsItsWindowsNameSays() throws {
        #expect(ChatDocument.file(path: Self.file, line: nil, size: 1).title == "report.txt")
        #expect(ChatDocumentReaderModel.folder(of: Self.file) == #"C:\Users\zoe\My Work"#)
        let markdown = ChatDocumentReaderModel.reading(ofFileAt: #"C:\w\a.md"#, data: Data("# A".utf8), line: nil, digest: "")
        #expect(markdown == .markdown("# A"))
        // Only the name's own dot starts an extension, not one in a folder's name.
        let plain = ChatDocumentReaderModel.reading(ofFileAt: #"C:\w.md\a"#, data: Data("# A".utf8), line: nil, digest: "")
        #expect(plain == .source("# A", line: nil))
        #expect(PDFReading.isNamed(#"C:\w\a.PDF"#) && !PDFReading.isNamed(#"C:\w.pdf\a"#))
        #expect(PageViewModel.isHTML(path: #"C:\w\a.html"#) && !PageViewModel.isHTML(path: #"C:\w.html\a"#))
        #expect(ToolFileContent(path: #"C:\w\a.rs"#, text: "x").kind == .code)
        #expect(AgentArtifactKind.ofFile(named: #"C:\w\a.png"#) == .image)
    }

    @Test func aReviewWithoutATitleIsNamedByItsWindowsFile() {
        let file = AgentArtifactMerge.row(for: ArtifactRows.review("r", path: Self.file), artifact: nil, lastOpenedAtMs: nil)
        #expect(file.title == "report.txt")
    }

    @Test func anAttachedFileIsNamedByItsWindowsName() {
        #expect(AgentMessageFile(filename: Self.file).displayName == "report.txt")
        #expect(AgentMessageFile(filename: Self.shared).displayName == "a.txt")
        #expect(AgentMessageFile(filename: #"/home/zoe/a\b.txt"#).displayName == #"a\b.txt"#)
        #expect(AgentMessageFile(filename: #"a\b.txt"#).displayName == #"a\b.txt"#)
    }

    private func notice(_ path: String, title: String? = nil) throws -> NoticeAttachmentPresentation {
        var fields = ["path": path]
        fields["title"] = title
        return NoticeAttachmentPresentation(attachment: try JSONDecoder().decode(UserNotice.Attachment.self, from: Self.json(fields)))
    }

    @Test func aNoticesFileIsNamedByItsWindowsName() throws {
        #expect(try notice(Self.file).title == "report.txt")
        #expect(try notice(Self.file, title: #"C:\Users\zoe"#).title == "report.txt")
        #expect(try notice(Self.file, title: "The report").title == "The report")
        #expect(try notice(#"C:\"#).title == "Attachment")
        let bare = try JSONDecoder().decode(UserNotice.Attachment.self, from: JSONEncoder().encode(Self.file))
        #expect(bare.kind == .path && bare.value == Self.file)
    }

    // MARK: Links in a chat

    /// Where a link written in Markdown leads, through the chat's own text.
    private func target(ofLinkTo destination: String) -> ChatLinkTarget? {
        let text = MarkdownAttributedText.make(from: "See [the file](\(destination)).", pointSize: 16, lineSpacing: 4)
        var found: ChatLinkTarget?
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let url = value as? URL { found = ChatLinkTarget(url) }
        }
        return found
    }

    @Test func aLinkToAFileOnADriveOrInWindowsOwnLinuxOpensAsAFile() {
        let links: [(String, String, Int?)] = [
            (#"C:\Users\zoe\report.txt"#, #"C:\Users\zoe\report.txt"#, nil),
            (#"C:\Users\zoe\report.txt:12"#, #"C:\Users\zoe\report.txt"#, 12),
            ("c:/Users/zoe/report.txt:12:4", "c:/Users/zoe/report.txt", 12),
            (#"<C:\Users\zoe\My Notes.md>"#, #"C:\Users\zoe\My Notes.md"#, nil),
            // Markdown takes the first of two backslashes for an escape.
            (#"\\wsl$\Ubuntu\home\zoe\a.md"#, #"\\wsl$\Ubuntu\home\zoe\a.md"#, nil),
            (#"\\\\wsl$\Ubuntu\home\zoe\a.md"#, #"\\wsl$\Ubuntu\home\zoe\a.md"#, nil),
            (#"\\WSL.localhost\Ubuntu\a.md"#, #"\\WSL.localhost\Ubuntu\a.md"#, nil),
        ]
        for (link, path, line) in links { #expect(target(ofLinkTo: link) == .file(path: path, line: line), "\(link)") }
        #expect(target(ofLinkTo: "C:/") == .other)
    }

    @Test func aLinkToAnotherServerIsPlainText() throws {
        for path in ComputerPathTests.serverPaths {
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove("\\")
            let encoded = try #require(path.addingPercentEncoding(withAllowedCharacters: allowed))
            // Some aren't an address at all, so nothing can open them.
            guard let url = URL(string: encoded) else { continue }
            #expect(ChatLinkTarget(url) == .other, "\(path)")
        }
        #expect(target(ofLinkTo: #"\\\\server\share\a.txt"#) == .other)
        #expect(target(ofLinkTo: #"\\server\share\a.txt"#) == .other)
    }

    @Test func aDrivesFileIsAskedForUnchangedAndAServersNever() async throws {
        let computer = LinkComputer(files: [Self.file: .exists(size: 2, modifiedAtMs: 0)], contents: [Self.file: Data("ok".utf8)])
        let statuses = try await computer.fileStatuses(paths: [Self.shared, Self.file, #"C:\gone"#])
        #expect(statuses == [.refused(code: "path_denied"), .exists(size: 2, modifiedAtMs: 0), .missing])
        #expect(await computer.statusCalls == [[Self.file, #"C:\gone"#]])
        #expect(try await DocumentRead.file(at: Self.file, held: nil, client: computer).data == Data("ok".utf8))
        let requests = await computer.readRequests
        #expect(requests.map { $0["path"] as? String } == [Self.file])
    }

    /// Every way a path reaches a check or a read, with no call sent.
    @Test(arguments: ComputerPathTests.serverPaths)
    func noCallGoesOutForAServersFile(_ path: String) async throws {
        let computer = LinkComputer(files: [path: .exists(size: 2, modifiedAtMs: 0)])
        #expect(try await computer.fileStatuses(paths: [path]) == [.refused(code: "path_denied")])
        await #expect(throws: ManagementCallError.self) { try await DocumentRead.file(at: path, held: nil, client: computer) }
        await #expect(throws: PageBundleRefusal.entryUnreadable) {
            try await computer.pageBundle(harness: "h", session: "s", path: path)
        }

        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        var opened = false
        scope.openDocument = { _, _ in opened = true }
        let target = ChatLinkTarget.file(path: path, line: nil)
        #expect(await !scope.confirmAndOpen(target, from: nil))
        #expect(await !(try notice(path).confirmAndOpen(in: scope)))
        #expect(!scope.opens(target) && !opened)

        let reader = ChatDocumentReaderModel(document: .file(path: path, line: nil, size: 2), scope: scope)
        await reader.load()
        #expect(reader.reading == .refused("The computer doesn't let the phone open this file."))
        #expect(await computer.statusCalls.isEmpty)
        #expect(await computer.readRequests.isEmpty)
    }
}
