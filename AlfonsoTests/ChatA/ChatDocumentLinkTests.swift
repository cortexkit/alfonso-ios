import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// File and artifact links in a conversation. Each opens only once the
/// conversation's `ChatLinkScope` has checked it through the conversation's
/// client and the computer confirmed a regular file or an artifact that can
/// be shown, so a tap never ends at nothing; until then, and when the answer
/// is no, the link reads as plain text. `LinkComputer` stands in for the
/// computer.
@MainActor
@Suite(.serialized)
struct ChatDocumentLinkTests: AsyncPredicateTestWaits {

    /// Waits for the checks a `ChatLinkScope` starts on the main actor's next
    /// turn, and the test computer's replies to them, to finish.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(30))
    }

    private func file(_ path: String, line: Int? = nil) -> ChatLinkTarget {
        .file(path: path, line: line)
    }

    // MARK: Checking

    /// Every path passed to `check` before the scope's next main-actor turn
    /// is sent in `operator.file_status` calls of up to 32 paths, each path
    /// once, in the order the paths were passed.
    @Test func aConversationsFilesAreCheckedThirtyTwoAtATime() async {
        let paths = (0..<40).map { "/work/file\($0).swift" }
        let computer = LinkComputer(files: Dictionary(uniqueKeysWithValues: paths.map { ($0, .exists(size: 1, modifiedAtMs: 0)) }))
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        scope.check(paths.map { file($0) } + [file(paths[0], line: 9)])
        #expect(await eventually { await computer.statusCalls.count == 2 })
        await settle()
        let calls = await computer.statusCalls
        #expect(calls.map(\.count) == [32, 8])
        #expect(calls.flatMap { $0 } == paths, "a path was asked twice, or out of order")
        #expect(paths.allSatisfy { scope.opens(file($0)) })
    }

    @Test func onlyARegularFileThatExistsOpens() async {
        let computer = LinkComputer(files: [
            "/w/here.swift": .exists(size: 3, modifiedAtMs: 0), "/w/gone.swift": .missing,
            "/w": .notARegularFile, "/w/.ssh/id": .refused(code: "path_denied"),
        ])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        scope.check(["/w/here.swift", "/w/gone.swift", "/w", "/w/.ssh/id"].map { file($0) })
        await settle()
        #expect(scope.opens(file("/w/here.swift")))
        #expect(scope.opens(file("/w/here.swift", line: 40)), "a link to another line of the file didn't open")
        for plain in ["/w/gone.swift", "/w", "/w/.ssh/id"] {
            #expect(!scope.opens(file(plain)), "\(plain) opened")
        }
    }

    /// A computer whose catalog doesn't offer `operator.file_status` or
    /// `artifact.get` to this phone is never asked, and its file and artifact
    /// links stay plain.
    @Test func aComputerThatDoesntOfferChecksIsntAsked() async {
        let computer = LinkComputer(files: ["/w/a.swift": .exists(size: 1, modifiedAtMs: 0)], available: [])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        scope.check([file("/w/a.swift"), .artifact(id: "art_0000000000000001")])
        await settle()
        #expect(await computer.statusCalls.isEmpty)
        #expect(await computer.artifactCalls.isEmpty)
        #expect(!scope.opens(file("/w/a.swift")))
    }

    /// A link the computer said no to is asked about again once
    /// `recheckAfter` has passed, since an agent may write the file later.
    @Test func aPlainLinkIsCheckedAgainLater() async {
        let clock = LinkClock()
        let computer = LinkComputer(files: ["/w/later.swift": .missing])
        let scope = ChatLinkScope(client: computer, links: ChatLinks(), now: { clock.now })
        scope.check([file("/w/later.swift")])
        await settle()
        #expect(await computer.statusCalls.count == 1)

        clock.now += ChatLinkScope.recheckAfter - 1
        scope.check([file("/w/later.swift")])
        await settle()
        #expect(await computer.statusCalls.count == 1, "the link was asked about again too soon")

        await computer.set("/w/later.swift", .exists(size: 2, modifiedAtMs: 0))
        clock.now += 2
        scope.check([file("/w/later.swift")])
        await settle()
        #expect(await computer.statusCalls.count == 2)
        #expect(scope.opens(file("/w/later.swift")))
    }

    /// A check whose call failed before the computer answered (here, a
    /// dropped connection) is tried again after `retryAfter`, sooner than a
    /// check the computer answered with no.
    @Test func aFailedCheckIsTriedAgainSooner() async {
        let clock = LinkClock()
        let computer = LinkComputer(files: ["/w/a.swift": .exists(size: 1, modifiedAtMs: 0)])
        await computer.failNextCheck()
        let scope = ChatLinkScope(client: computer, links: ChatLinks(), now: { clock.now })
        scope.check([file("/w/a.swift")])
        await settle()
        #expect(!scope.opens(file("/w/a.swift")))

        clock.now += ChatLinkScope.retryAfter + 1
        scope.check([file("/w/a.swift")])
        await settle()
        #expect(scope.opens(file("/w/a.swift")))
        #expect(ChatLinkScope.retryAfter < ChatLinkScope.recheckAfter)
    }

    /// A check the computer refuses with a code, as one whose running
    /// version doesn't serve the operation yet does, is an answer: its links
    /// wait `recheckAfter` before they are checked again, like any other no,
    /// not the shorter wait after a failed call.
    @Test func aRefusedCheckWaitsLikeAnyOtherNo() async {
        let clock = LinkClock()
        let computer = LinkComputer(files: ["/w/a.swift": .exists(size: 1, modifiedAtMs: 0)])
        await computer.refuseNextCheck(code: "unknown_operation")
        let scope = ChatLinkScope(client: computer, links: ChatLinks(), now: { clock.now })
        scope.check([file("/w/a.swift")])
        await settle()
        #expect(!scope.opens(file("/w/a.swift")))

        clock.now += ChatLinkScope.retryAfter + 1
        scope.check([file("/w/a.swift")])
        await settle()
        #expect(await computer.statusCalls.count == 1, "a refused check was asked again as soon as a failed one")

        clock.now += ChatLinkScope.recheckAfter
        scope.check([file("/w/a.swift")])
        await settle()
        #expect(scope.opens(file("/w/a.swift")))
    }

    /// A file artifact opens in the reader, a link artifact to a web page
    /// opens the page, and any other link artifact or an unknown one stays
    /// plain.
    @Test func artifactsOpenByWhatTheyAre() async throws {
        let page = try #require(URL(string: "https://example.com/report"))
        let computer = LinkComputer(artifacts: [
            "art_00000000000000f1": Self.summary("art_00000000000000f1", kind: "file"),
            "art_00000000000000a1": Self.summary("art_00000000000000a1", kind: "link", url: page),
            "art_00000000000000a2": Self.summary("art_00000000000000a2", kind: "link", url: URL(string: "vscode://open")),
        ])
        let links = ChatLinks()
        var opened: [String] = []
        links.openWeb = { opened.append("web:\($0.absoluteString)") }
        let scope = ChatLinkScope(client: computer, links: links)
        scope.openDocument = { document, _ in opened.append("reader:\(document.title)") }
        let ids = ["art_00000000000000f1", "art_00000000000000a1", "art_00000000000000a2", "art_00000000000000ff"]
        scope.check(ids.map { .artifact(id: $0) })
        await settle()
        #expect(ids.map { links.opens(.artifact(id: $0), scope: scope) } == [true, true, false, false])

        for id in ids { links.open(.artifact(id: id), words: "here", scope: scope) }
        #expect(opened == ["reader:art_00000000000000f1.txt", "web:https://example.com/report"])
    }

    /// A tap on a file link opens the reader at the line the link names, with
    /// the size the computer reported.
    @Test func aFileOpensAtTheLinksLine() async {
        let computer = LinkComputer(files: ["/w/a.swift": .exists(size: 3, modifiedAtMs: 0)])
        let links = ChatLinks()
        let scope = ChatLinkScope(client: computer, links: links)
        var opened: [ChatDocument] = []
        scope.openDocument = { document, _ in opened.append(document) }
        scope.check([file("/w/a.swift", line: 12)])
        await settle()
        links.open(file("/w/a.swift", line: 12), words: "here", scope: scope)
        links.open(file("/w/a.swift"), words: "here", scope: nil)
        #expect(opened == [.file(path: "/w/a.swift", line: 12, size: 3)],
                "a file link opened outside its conversation, or at the wrong line")
    }

    // MARK: Chips in a message's text view

    /// A file link reads as plain text until its computer confirms the file,
    /// then is drawn as a card chip, not as an amber ask chip.
    @Test func aConfirmedFileBecomesACardChip() async {
        let computer = LinkComputer(files: ["/w/a.swift": .exists(size: 3, modifiedAtMs: 0)])
        let links = ChatLinks()
        let scope = ChatLinkScope(client: computer, links: links)
        let view = SelectableMarkdownTextView(links: links)
        view.linkScope = scope
        view.setMarkdown("See [a.swift](/w/a.swift:3) now.", pointSize: 16, lineSpacing: 4, blockSpacing: 8)
        #expect(view.documentChipRanges.isEmpty, "the chip was drawn before the computer confirmed the file")

        #expect(await eventually { !view.documentChipRanges.isEmpty })
        let chipped = view.documentChipRanges.map { (view.attributedText.string as NSString).substring(with: $0) }
        #expect(chipped == ["a.swift"])
        #expect(view.chipRanges.isEmpty, "a file was drawn as a waiting ask")
    }

    /// A view without a conversation never asks about its links.
    @Test func aViewOutsideAConversationAsksNothing() async {
        let links = ChatLinks()
        let view = SelectableMarkdownTextView(links: links)
        view.setMarkdown("See [a.swift](/w/a.swift:3).", pointSize: 16, lineSpacing: 4, blockSpacing: 8)
        await settle()
        #expect(view.documentChipRanges.isEmpty)
    }

    /// A conversation's rows hand its scope to every prose segment of an
    /// agent's reply, so the reply's links are checked on its computer.
    @Test func aRowHandsItsConversationToTheReply() throws {
        let scope = ChatLinkScope(client: LinkComputer(), links: ChatLinks())
        let message = AgentTranscriptMessage(
            ordinal: 3, role: "assistant",
            text: "First [a.swift](/w/a.swift).\n\n```\ncode\n```\n\nThen [b.swift](/w/b.swift).",
            blockSummaries: [], createdAtMs: Int64(Date().timeIntervalSince1970 * 1_000))
        let cell = TranscriptRowCell(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
        cell.render(entry: .turn(message), linkScope: scope) { _ in }
        let prose = Self.views(of: SelectableMarkdownTextView.self, in: cell)
        #expect(prose.count == 2)
        #expect(prose.allSatisfy { $0.linkScope === scope }, "a prose segment wasn't given the conversation")
    }

    // MARK: The reader

    @Test func aTextFileReadsAsSourceAtTheLinksLine() async {
        let computer = LinkComputer(contents: ["/w/a.swift": Data("one\ntwo\nthree".utf8)])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        let model = ChatDocumentReaderModel(document: .file(path: "/w/a.swift", line: 2, size: 13), scope: scope)
        await model.load()
        #expect(model.reading == .source("one\ntwo\nthree", line: 2))
    }

    @Test func aFoundLineMovesToTheNearestEqualText() {
        let moved = SourceWindow.locate(in: "zero\r\nnew\r\nmore\r\n  matched \t\r\n", line: 1, foundText: "  matched")
        #expect(moved.line == 4 && !moved.changed && moved.count == 4)
        let tie = SourceWindow.locate(in: "start\nsame\nnew\nsame\nend", line: 3, foundText: "same")
        #expect(tie.line == 2 && !tie.changed)
        let gone = SourceWindow.locate(in: "one\n  match\nthree", line: 2, foundText: "match")
        #expect(gone.line == 2 && gone.changed, "leading whitespace must still match")
        let shorter = SourceWindow.locate(in: "one\ntwo\n", line: 8, foundText: "gone")
        #expect(shorter.line == 2 && shorter.changed)
        let notComparable = SourceWindow.locate(in: "one\ntwo\n", line: 8, foundText: nil)
        #expect(notComparable.line == 2 && !notComparable.changed)
        let far = String(repeating: "older\n", count: 201) + "match"
        #expect(SourceWindow.locate(in: far, line: 1, foundText: "match").changed)
        #expect(SourceWindow.locate(in: far, line: 2, foundText: "match").line == 202)
    }

    @Test func toolFileChecksTheRawPathAndReportsMissingOrUnanswered() async throws {
        let path = "/sample/shared/field note # %:copy.txt"
        let found = ToolPageFile(path: path, machineID: "recorded", line: 2)
        let computer = LinkComputer()
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        let model = ChatDocumentReaderModel(document: .toolFile(found), scope: scope)
        await model.load()
        let page = DocumentReaderPage(model: model, close: {})
        #expect(UIKitComparison.visibleTexts(in: page.view).contains(String(localized: .Chat.documentMissing)))
        await computer.failNextCheck()
        await model.load()
        try await readTestProgress("reader shows the failed status check") {
            UIKitComparison.visibleTexts(in: page.view).contains("Couldn't fetch this file.")
        }
        #expect(await computer.statusCalls == [[path], [path]])
        #expect(await computer.readRequests.isEmpty)
    }

    @Test func toolFileUsesDecodedTextAndDrawsTheChangedNoticeOnlyForComparableLines() async {
        let path = "/sample/file.txt"
        let bytes = Data([0xff]) + Data("one\r\ntwo\n".utf8)
        let computer = LinkComputer(files: [path: .exists(size: bytes.count, modifiedAtMs: 0)], contents: [path: bytes])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        let found = ToolPageFile(path: path, machineID: "recorded", line: 1)
        let unchanged = ChatDocumentReaderModel(document: .toolFile(found.at(1, text: "�one")), scope: scope)
        await unchanged.load()
        #expect(unchanged.reading == .source("�one\r\ntwo\n", line: 1))
        #expect(!unchanged.fileChanged)

        for expected in ["removed", nil] as [String?] {
            let model = ChatDocumentReaderModel(document: .toolFile(found.at(5, text: expected)), scope: scope)
            await model.load()
            #expect(model.reading == .source("�one\r\ntwo\n", line: 2))
            #expect(model.fileChanged == (expected != nil))
            let page = DocumentReaderPage(model: model, close: {})
            #expect(UIKitComparison.visibleTexts(in: page.view).contains("This file has changed since.") == (expected != nil))
        }
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func toolFileReaderShowsTheMarkedLineAndChangedNotice(_ style: UIUserInterfaceStyle) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let path = "/sample/crates/harbor/src/gauge.rs"
        let text = (1...214).map { "let station = \($0);" }.joined(separator: "\n")
        let bytes = Data(text.utf8)
        let client = LinkComputer(files: [path: .exists(size: bytes.count, modifiedAtMs: 0)], contents: [path: bytes])
        let scope = ChatLinkScope(client: client, links: ChatLinks())
        let found = ToolPageFile(path: path, machineID: "recorded", line: 88, foundText: "fn tide_level() {")
        let model = ChatDocumentReaderModel(document: .toolFile(found), scope: scope)
        try await AppearanceProbe.withWindow(in: scene, style: style, make: { DocumentReaderPage(model: model, close: {}) }) { window, controller in
            try await readTestProgress("the reader did not draw the source around line 88") {
                controller.view.layoutIfNeeded()
                return (controller as? DocumentReaderPage)?.bodyView is AskAttachmentLiteralScroll
            }
            let scroll = try #require((controller as? DocumentReaderPage)?.bodyView as? AskAttachmentLiteralScroll)
            let source = try #require(Self.views(of: AskAttachmentTextView.self, in: scroll).first)
            let expected = 87 * UIFont.monospacedSystemFont(ofSize: 13, weight: .regular).lineHeight
            let offset = source.frame.minY + expected - scroll.contentOffset.y
            let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset).height
            #expect(abs(offset - viewport / 3) < 2)
            #expect(UIKitComparison.visibleTexts(in: controller.view).contains("This file has changed since."))
            if let folder = try TestRenders.folder("open-a-file") {
                let capture = try UIKitComparison.capture(window)
                let name = style == .light ? "reader-changed-light" : "reader-changed-dark"
                try capture.png.write(to: folder.appendingPathComponent("\(name).png"))
                try capture.writeAccessibility(to: folder, named: name)
            }
        }
    }

    /// A file opened a second time sends the digest of the first read with
    /// its first request; the computer answers that the file is unchanged,
    /// without bytes, and the reader shows the first read's copy.
    @Test func aFileOpenedAgainIsntDownloadedAgain() async {
        let computer = LinkComputer(contents: ["/w/a.md": Data("# Notes".utf8)])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        let document = ChatDocument.file(path: "/w/a.md", line: nil, size: 7)
        await ChatDocumentReaderModel(document: document, scope: scope).load()
        let again = ChatDocumentReaderModel(document: document, scope: scope)
        await again.load()
        #expect(again.reading == .markdown("# Notes"))
        let reads = await computer.readRequests
        #expect(reads.count == 2)
        #expect(reads.last?["ifUnchangedSha256"] as? String != nil, "the second open didn't ask whether the file changed")
        #expect(await computer.bytesServed == 7, "the unchanged file was downloaded again")
    }

    @Test func aFileTooLargeIsNotFetched() async {
        let computer = LinkComputer()
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        let model = ChatDocumentReaderModel(
            document: .file(path: "/w/big.log", line: nil, size: DocumentRead.largestShown + 1), scope: scope)
        await model.load()
        guard case .refused = model.reading else {
            Issue.record("a file too large to show was \(model.reading)")
            return
        }
        #expect(await computer.readRequests.isEmpty)
    }

    @Test func aRefusedReadSaysWhy() async {
        let computer = LinkComputer(refusals: ["/w/.ssh/id": "path_denied"])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        let model = ChatDocumentReaderModel(document: .file(path: "/w/.ssh/id", line: nil, size: 10), scope: scope)
        await model.load()
        #expect(model.reading == .refused("The computer doesn't let the phone open this file."))
    }

    @Test func anUnknownReadRefusalShowsTheTitleWithoutTheComputersWords() async {
        let code = "unrecognized_file_refusal"
        let words = "COMPUTER WORDS"
        let errors: [any Error] = [
            ManagementCallError(message: words, code: code),
            UndispatchedCallError(ManagementCallError(message: words, code: code)),
        ]
        for error in errors {
            let client = ReaderFailureClient(error: error)
            let scope = ChatLinkScope(client: client, links: ChatLinks())
            let model = ChatDocumentReaderModel(document: .file(path: "/w/a.swift", line: nil, size: 10), scope: scope)
            await model.load()

            let page = DocumentReaderPage(model: model, close: {})
            let texts = UIKitComparison.visibleTexts(in: page.view)
            #expect(texts.contains("Couldn't fetch this file."))
            #expect(!texts.contains { $0.contains(words) || $0.contains(code) })
        }
    }

    @Test func eachKindOfFileIsDrawnItsOwnWay() throws {
        let png = try #require(UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        } as Data?)
        typealias Model = ChatDocumentReaderModel
        #expect(Model.reading(ofFileAt: "/w/shot.png", data: png, line: nil, digest: "d") == .image(png))
        #expect(Model.reading(ofFileAt: "/w/notes.md", data: Data("# A".utf8), line: nil, digest: "d") == .markdown("# A"))
        #expect(Model.reading(ofFileAt: "/w/notes.md", data: Data("# A".utf8), line: 1, digest: "d") == .source("# A", line: 1),
                "a markdown link to a line was rendered instead of opened at the line")
        #expect(Model.reading(ofFileAt: "/w/app", data: Data([0x7F, 0x45, 0x00, 0x01]), line: nil, digest: "d") == .unknown(digest: "d"))
        #expect(Model.folder(of: "/Users/robin/Work/alfonso/a.swift") == "~/Work/alfonso")
        #expect(Model.folder(of: "/home/robin/x/y.txt") == "~/x")
        #expect(Model.folder(of: "/etc/hosts") == "/etc")
    }

    // MARK: Source windows

    @Test func aShortFileIsShownWholeWithItsLineMarked() {
        let window = SourceWindow(text: (1...12).map { "line \($0)" }.joined(separator: "\n"), line: 10)
        #expect(window.firstLine == 1)
        #expect(window.lines.count == 12)
        #expect(window.markedIndex == 9)
        #expect(window.note == nil)
        #expect(window.numbers.split(separator: "\n").first == " 1", "line numbers aren't right-aligned")
    }

    @Test func aLongFileShowsAWindowAroundItsLine() {
        let text = (1...10_000).map { "line \($0)" }.joined(separator: "\n")
        let around = SourceWindow(text: text, line: 5_000, limit: 4_000)
        #expect(around.firstLine == 4_000)
        #expect(around.lines.count == 4_000)
        #expect(around.lines[around.markedIndex ?? 0] == "line 5000")
        #expect(around.note == "Lines \(Self.count(4_000))–\(Self.count(7_999)) of \(Self.count(10_000))")

        let atEnd = SourceWindow(text: text, line: 9_990, limit: 4_000)
        #expect(atEnd.firstLine == 6_001)
        #expect(atEnd.lines.last == "line 10000")

        let unmarked = SourceWindow(text: text, line: nil, limit: 4_000)
        #expect(unmarked.firstLine == 1)
        #expect(unmarked.markedIndex == nil)
        #expect(unmarked.note == "Lines 1–\(Self.count(4_000)) of \(Self.count(10_000))")
    }

    // MARK: Helpers

    private static func summary(_ id: String, kind: String, url: URL? = nil) -> ArtifactSummary {
        ArtifactSummary(id: id, title: "\(id).txt", kind: kind, mime: "text/plain", byteCount: kind == "file" ? 3 : nil, url: url)
    }

    private static func views<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        root.subviews.flatMap { child -> [T] in
            let below = views(of: type, in: child)
            return (child as? T).map { [$0] + below } ?? below
        }
    }

    /// A count as the reader writes it, in the device's number format.
    private static func count(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

@MainActor
private final class LinkClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}
