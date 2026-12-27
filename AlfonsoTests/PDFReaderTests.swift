import CryptoKit
import PDFKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// PDFs in the attachment pager and the document reader: which files reach
/// PDFKit, how the pages fit, zoom and page sideways, what a broken or locked
/// PDF says, and that nothing in a PDF can leave the reader.
@MainActor
@Suite(.serialized)
struct PDFReaderTests {
    // MARK: Which files are PDFs

    @Test func aPDFIsChosenByItsDeclaredTypeOrAnUntypedName() throws {
        typealias Reading = DocumentReading
        let pdf = Self.pdf(pages: 2)
        for mime in ["application/pdf", "Application/PDF", "application/pdf; charset=binary", " APPLICATION/PDF ;x=y"] {
            #expect(Reading.of(mime: mime, title: "scan", data: pdf, digest: "d") == .pdf(pdf), "\(mime)")
        }
        for (mime, title) in [("", "Report.PDF"), ("application/octet-stream", "report.pdf"),
                              ("Application/Octet-Stream; q=1", "report.pdf")] {
            #expect(Reading.of(mime: mime, title: title, data: pdf, digest: "d") == .pdf(pdf), "\(mime) \(title)")
        }
        // Another declared type keeps its own reader, whatever the name says.
        let textWithHeader = Data("%PDF-1.4 is the first line".utf8)
        #expect(Reading.of(mime: "text/plain", title: "a.pdf", data: textWithHeader, digest: "d")
                == .plain("%PDF-1.4 is the first line"))
        #expect(Reading.of(mime: "image/png", title: "a.pdf", data: pdf, digest: "d") != .pdf(pdf))
        #expect(Reading.of(mime: "application/zip", title: "a.pdf", data: pdf, digest: "d") == .unknown(digest: "d"))
        // An untyped file without a .pdf name is not looked at as a PDF.
        #expect(Reading.of(mime: "application/octet-stream", title: "scan", data: pdf, digest: "d") != .pdf(pdf))
    }

    @Test func onlyBytesThatStartLikeAPDFReachPDFKit() throws {
        typealias Reading = DocumentReading
        let webP = try #require(Data(base64Encoded: "UklGRhwAAABXRUJQVlA4TBAAAAAvA4AAAAfQ0v5H/wMR0f8A"))
        #expect(Reading.of(mime: "application/pdf", title: "dock.webp", data: webP, digest: "d") == .unknown(digest: "d"))
        #expect(Reading.of(mime: "application/octet-stream", title: "notes.pdf", data: Data("plain words".utf8), digest: "d")
                == .plain("plain words"))
        #expect(Reading.of(mime: "application/pdf", title: "a.pdf", data: nil, digest: "d") == .undecodablePDF)
        #expect(Reading.of(mime: "application/pdf", title: "a.pdf", data: Data(), digest: "d") == .undecodablePDF)
        let malformed = Data("%PDF-1.7\nthis is not a PDF body".utf8)
        #expect(Reading.of(mime: "application/pdf", title: "a.pdf", data: malformed, digest: "d") == .pdf(malformed))
        var late = Data(repeating: 0x20, count: 900)
        late.append(Data("%PDF-1.4".utf8))
        #expect(PDFReading.hasSignature(late))
        var tooLate = Data(repeating: 0x20, count: 1_020)
        tooLate.append(Data("%PDF-1.4".utf8))
        #expect(!PDFReading.hasSignature(tooLate))
        #expect(Reading.pdf(Self.pdf(pages: 1)).attachmentReviewText == nil, "a PDF must never take notes")
    }

    @Test func aLinkedFileIsAPDFByItsPathAndBytes() {
        typealias Model = ChatDocumentReaderModel
        let pdf = Self.pdf(pages: 1)
        #expect(Model.reading(ofFileAt: "/w/Permissions side by side.PDF", data: pdf, line: nil, digest: "d") == .pdf(pdf))
        #expect(Model.reading(ofFileAt: "/w/a.pdf", data: pdf, line: 4, digest: "d") == .pdf(pdf))
        #expect(Model.reading(ofFileAt: "/w/a.pdf", data: Data(), line: nil, digest: "d") == .undecodablePDF)
        #expect(Model.reading(ofFileAt: "/w/a.pdf", data: Data("hello".utf8), line: nil, digest: "d") == .source("hello", line: nil))
        #expect(Model.reading(ofFileAt: "/w/a.bin", data: pdf, line: nil, digest: "d") != .pdf(pdf))
    }

    // MARK: Opening

    @Test func openingSaysWhenAPDFIsBrokenOrLocked() async throws {
        #expect(await Self.outcome(Self.pdf(pages: 3)) == "document 3")
        #expect(await Self.outcome(Data("%PDF-1.7\nthis is not a PDF body".utf8)) == "unreadable")
        #expect(await Self.outcome(Data()) == "unreadable")
        #expect(await Self.outcome(Self.emptyPDF) == "unreadable")
        #expect(await Self.outcome(Self.pdf(pages: 1, password: "harbour")) == "locked")
        // A task cancelled before its turn never starts the parse.
        let pdf = Self.pdf(pages: 1)
        let cancelled = await Task { () -> PDFReading.Opening? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await PDFOpener.shared.open(pdf)
        }.value
        #expect(cancelled == nil)
    }

    /// Taken out of the window before its PDF opens, the reader drops that
    /// open, shows nothing off screen, and opens the PDF again on return; an
    /// open PDF is kept through a later trip out of the window.
    @Test func detachingBeforeThePDFOpensCancelsTheOpenAndReattachingOpensAgain() async throws {
        let opener = SuspendedOpener()
        let surface = PDFReaderSurface(data: Self.pdf(pages: 2), opener: opener)
        let controller = UIViewController()
        controller.view.addSubview(surface)
        surface.frame = CGRect(x: 0, y: 0, width: 402, height: 700)
        let window = try mount(controller)
        defer { finish(window) }
        try await waitUntil(await opener.started == 1)
        let first = try #require(surface.opening)

        surface.removeFromSuperview()
        #expect(surface.opening == nil)
        await opener.finishAll()
        await first.value
        #expect(await opener.cancelledOnResume == [true], "the detached open was not cancelled")
        #expect(surface.phase == .opening)
        #expect(surface.pdfView == nil, "a PDF was mounted in a reader out of the window")

        controller.view.addSubview(surface)
        try await waitUntil(await opener.started == 2)
        let second = try #require(surface.opening)
        await opener.finishAll()
        await second.value
        #expect(await opener.cancelledOnResume == [true, false])
        #expect(surface.phase == .shown)
        let pdfView = try #require(surface.pdfView)
        let document = try #require(pdfView.document)

        surface.removeFromSuperview()
        controller.view.addSubview(surface)
        #expect(surface.pdfView === pdfView)
        #expect(pdfView.document === document, "an open PDF was dropped while out of the window")
        #expect(surface.opening == nil)
        #expect(await opener.started == 2, "an open PDF was opened again")
    }

    @Test func brokenAndLockedPDFsSayWhyInTheDocumentReader() async throws {
        let cases: [(DocumentReading, String)] = [
            (.pdf(Data("%PDF-1.7\nnot a body".utf8)), "This PDF couldn't be opened."),
            (.pdf(Self.pdf(pages: 1, password: "harbour")), "This PDF needs a password."),
            (.undecodablePDF, "This PDF couldn't be opened."),
        ]
        for (reading, title) in cases {
            let page = DocumentReaderPage(title: "Permissions.pdf", mime: "application/pdf", digest: "application/pdf • 2 KB",
                                          noun: "document", reading: reading)
            let window = try mount(page)
            defer { finish(window) }
            try await waitUntil { UIKitComparison.visibleTexts(in: page.view).contains(title) }
            #expect(descendants(PDFView.self, in: page.view).isEmpty)
            #expect(!UIKitComparison.visibleTexts(in: page.view).contains("Try again"), "a broken PDF can't be fetched better")
        }
    }

    @Test func aLockedPDFInThePagerSaysItNeedsAPassword() async throws {
        let client = PDFAttachmentClient(files: [
            ("Locked.pdf", "application/pdf", Self.pdf(pages: 1, password: "harbour")),
            ("Broken.pdf", "application/pdf", Data("%PDF-1.7\nnot a body".utf8)),
        ])
        let host = AskAttachmentReaderController(reader: client.reader(opening: 0))
        let window = try mount(host)
        defer { finish(window) }
        try await waitUntil { UIKitComparison.visibleTexts(in: host.view).contains("This PDF needs a password.") }
        let pager = try #require(findController(AttachmentPagerController.self, in: host))
        pager.move(to: 1, animated: false)
        try await waitUntil { UIKitComparison.visibleTexts(in: host.view).contains("This PDF couldn't be opened.") }
    }

    // MARK: The fixture in the real pager

    @Test func theFixtureOpensItsPDFFittedInTheRealPagerAsTheFirstOfTwoFiles() async throws {
        let host = AskAttachmentLaunchFixture.pdfReader()
        let window = try mount(host)
        defer { finish(window) }
        let surface = try await shownSurface(in: host)
        let pdfView = try #require(surface.pdfView)
        let document = try #require(pdfView.document)
        let pager = try #require(findController(AttachmentPagerController.self, in: host))
        // The reader's own labels, leaving out the text PDFKit reads out of the pages.
        let labels = descendants(UILabel.self, in: host.view).filter { !$0.isDescendant(of: pdfView) }.compactMap(\.text)
        #expect(labels.contains(AskAttachmentLaunchFixture.pdfTitle))
        #expect(labels.contains("1 of 2"), "the position counts files, not pages")
        #expect(!labels.contains { $0.contains("of \(AskAttachmentLaunchFixture.pdfPageCount)") || $0.contains("Page") },
                "no page counter is drawn over the PDF")
        #expect(document.pageCount == AskAttachmentLaunchFixture.pdfPageCount)
        #expect(pdfView.displayMode == .singlePageContinuous)
        #expect(pdfView.displayDirection == .vertical)
        #expect(!pdfView.autoScales)
        #expect(pdfView.isDescendant(of: pager.scrollView))
        #expect(pdfView.backgroundColor.resolvedColor(with: pdfView.traitCollection)
                == AgentPagePalette.UIColors.paper.resolvedColor(with: pdfView.traitCollection))
        #expect(pdfView.currentPage == document.page(at: 0))
        #expect(surface.isFitted)
        let pageWidth = try #require(document.page(at: 0)).bounds(for: pdfView.displayBox).width
        #expect(abs(pageWidth * pdfView.scaleFactor - pdfView.bounds.width) < 24, "the first page fills the width")
        // At the fitted scale the PDF's own scroll view has nothing to scroll
        // sideways, so a sideways swipe belongs to the pager.
        let inner = try #require(descendants(UIScrollView.self, in: pdfView).first)
        #expect(inner.contentSize.width <= inner.bounds.width + 0.5)
        #expect(inner.contentSize.height > inner.bounds.height * 3, "pages continue downwards")
        #expect(pager.scrollView.isPagingEnabled)

        pager.move(to: 1, animated: false)
        await settle()
        #expect(UIKitComparison.visibleTexts(in: host.view).contains("2 of 2"))
        #expect(UIKitComparison.visibleTexts(in: host.view).contains(AskAttachmentLaunchFixture.noteTitle))
        let neighbour = try #require(pager.pages[0])
        let mounted = descendants(PDFReaderSurface.self, in: neighbour)
        #expect(mounted.count == 1)
        #expect(mounted.first === surface, "the neighbouring PDF keeps its reader")
        #expect(mounted.first?.pdfView === pdfView)
        #expect(pdfView.document === document)
    }

    @Test func zoomPansSidewaysAndLeavingThePDFReturnsItToTheFittedScale() async throws {
        let host = AskAttachmentLaunchFixture.pdfReader()
        let window = try mount(host)
        defer { finish(window) }
        let surface = try await shownSurface(in: host)
        let pdfView = try #require(surface.pdfView)
        let pager = try #require(findController(AttachmentPagerController.self, in: host))
        let fitted = surface.fittedScale
        pdfView.scaleFactor = fitted * 2.5
        pdfView.layoutIfNeeded()
        #expect(!surface.isFitted)
        let inner = try #require(descendants(UIScrollView.self, in: pdfView).first)
        #expect(inner.contentSize.width > inner.bounds.width * 2, "a zoomed page pans sideways inside the PDF")
        #expect(pdfView.scaleFactor <= pdfView.maxScaleFactor)
        pdfView.scaleFactor = fitted / 4
        #expect(abs(pdfView.scaleFactor - fitted) < 0.001, "pages can't shrink below the width")
        pdfView.scaleFactor = fitted * 2.5

        let origin = pager.scrollView.contentOffset
        inner.setContentOffset(CGPoint(x: 120, y: inner.contentOffset.y), animated: false)
        #expect(pager.scrollView.contentOffset == origin)

        pager.move(to: 1, animated: false)
        await settle()
        let away = try #require(pager.pages[0].flatMap { descendants(PDFReaderSurface.self, in: $0).first })
        #expect(away === surface, "the page left behind keeps its reader")
        #expect(away.pdfView === pdfView)
        #expect(away.isFitted, "leaving a page must discard its zoom")
        #expect(abs(pdfView.scaleFactor - fitted) < 0.001)
        pager.move(to: 0, animated: false)
        await settle()
        let back = try #require(pager.pages[0].flatMap { descendants(PDFReaderSurface.self, in: $0).first })
        #expect(back === surface)
        #expect(back.pdfView === pdfView)
        #expect(back.isFitted)
        #expect(abs(pdfView.scaleFactor - fitted) < 0.001)
    }

    @Test func relayoutKeepsScaleAndPlaceAndANewWidthFitsAgain() async throws {
        let surface = PDFReaderSurface(data: AskAttachmentLaunchFixture.permissionsPDF())
        let controller = UIViewController()
        controller.view.addSubview(surface)
        surface.frame = CGRect(x: 0, y: 0, width: 402, height: 700)
        let window = try mount(controller)
        defer { finish(window) }
        try await waitUntil { surface.phase == .shown }
        surface.layoutIfNeeded()
        let pdfView = try #require(surface.pdfView)
        let document = try #require(pdfView.document)
        let third = try #require(document.page(at: 2))
        pdfView.go(to: third)
        let fitted = surface.fittedScale
        pdfView.scaleFactor = fitted * 2
        pdfView.go(to: third)

        surface.frame.size.height = 560
        surface.layoutIfNeeded()
        #expect(abs(pdfView.scaleFactor - fitted * 2) < 0.001, "a shorter reader keeps the zoom")
        #expect(pdfView.currentPage == third, "a shorter reader keeps the place")
        surface.setNeedsLayout()
        surface.layoutIfNeeded()
        #expect(abs(pdfView.scaleFactor - fitted * 2) < 0.001)

        surface.frame.size.width = 820
        surface.layoutIfNeeded()
        #expect(surface.fittedScale > fitted * 1.8, "a wider reader fits the pages to the new width")
        #expect(abs(pdfView.scaleFactor / surface.fittedScale - 2) < 0.01, "the zoom stays the same multiple of the fit")
        #expect(pdfView.currentPage == third)
        surface.returnToFit()
        #expect(surface.isFitted)
        #expect(pdfView.currentPage == third)
    }

    /// The first fit, at a width wider or narrower than the page, opens on the
    /// actual top of the first page, not on its middle.
    @Test func theFirstFitShowsTheTopOfTheFirstPage() async throws {
        for size in [CGSize(width: 820, height: 1_030), CGSize(width: 402, height: 760)] {
            let surface = PDFReaderSurface(data: AskAttachmentLaunchFixture.permissionsPDF())
            let controller = UIViewController()
            controller.view.addSubview(surface)
            surface.frame = CGRect(origin: .zero, size: size)
            let window = try mount(controller)
            defer { finish(window) }
            try await waitUntil { surface.phase == .shown }
            surface.layoutIfNeeded()
            let pdfView = try #require(surface.pdfView)
            let first = try #require(pdfView.document?.page(at: 0))
            let top = pdfView.convert(CGPoint(x: 0, y: first.bounds(for: pdfView.displayBox).maxY), from: first)
            #expect(top.y >= -0.5 && top.y < 24, "at \(size.width) points wide the page's top is at \(top.y)")
            #expect(surface.isFitted)
        }
    }

    /// Turning a reader that shows the top of the PDF to a wider width keeps
    /// the top of the first page, and its heading, in view.
    @Test func aWiderReaderAtTheTopOfThePDFStillShowsTheTopOfTheFirstPage() async throws {
        let surface = PDFReaderSurface(data: AskAttachmentLaunchFixture.permissionsPDF())
        let controller = UIViewController()
        controller.view.addSubview(surface)
        surface.frame = CGRect(x: 0, y: 0, width: 820, height: 1_030)
        let window = try mount(controller)
        defer { finish(window) }
        try await waitUntil { surface.phase == .shown }
        surface.layoutIfNeeded()
        let pdfView = try #require(surface.pdfView)
        let first = try #require(pdfView.document?.page(at: 0))
        func top() -> CGFloat {
            pdfView.convert(CGPoint(x: 0, y: first.bounds(for: pdfView.displayBox).maxY), from: first).y
        }
        let before = top()
        try #require(before >= -0.5 && before < 24, "the first fit didn't open on the top: \(before)")
        let fitted = surface.fittedScale

        surface.frame = CGRect(x: 0, y: 0, width: 1_180, height: 760)
        surface.layoutIfNeeded()
        #expect(surface.fittedScale > fitted * 1.3, "the wider reader wasn't fitted again")
        #expect(surface.isFitted)
        let after = top()
        #expect(after >= -0.5 && after < 24, "the top of the first page moved to \(after)")
        #expect(pdfView.currentPage == first)
    }

    /// A container can pass through a zero height on its way to a new width;
    /// the width it settles on must still be fitted.
    @Test func aNewWidthFirstLaidOutWithNoHeightIsFittedOnceItHasOne() async throws {
        let surface = PDFReaderSurface(data: AskAttachmentLaunchFixture.permissionsPDF())
        let controller = UIViewController()
        controller.view.addSubview(surface)
        surface.frame = CGRect(x: 0, y: 0, width: 402, height: 700)
        let window = try mount(controller)
        defer { finish(window) }
        try await waitUntil { surface.phase == .shown }
        surface.layoutIfNeeded()
        let pdfView = try #require(surface.pdfView)
        let third = try #require(pdfView.document?.page(at: 2))
        let fitted = surface.fittedScale
        pdfView.go(to: third)
        pdfView.scaleFactor = fitted * 2
        pdfView.go(to: third)

        surface.frame = CGRect(x: 0, y: 0, width: 820, height: 0)
        surface.layoutIfNeeded()
        #expect(abs(surface.fittedScale - fitted) < 0.001, "no fit is taken from a reader with no height")
        surface.frame = CGRect(x: 0, y: 0, width: 820, height: 700)
        surface.layoutIfNeeded()
        #expect(surface.fittedScale > fitted * 1.8, "the new width was never fitted")
        #expect(abs(pdfView.scaleFactor / surface.fittedScale - 2) < 0.01, "the zoom stays the same multiple of the fit")
        #expect(pdfView.currentPage == third, "the re-fit keeps the place")
    }

    // MARK: Covering and leaving readers

    @Test func coveringTheAttachmentReaderKeepsItsFittedScaleAndZoom() async throws {
        let root = UIViewController()
        let host = AskAttachmentLaunchFixture.pdfReader()
        host.modalPresentationStyle = .fullScreen
        let window = try mount(root)
        defer { finish(window) }
        await present(host, over: root)
        let surface = try await shownSurface(in: host)
        let view = try #require(surface.pdfView)
        let document = try #require(view.document)
        let fitted = surface.fittedScale
        try #require(fitted > 0)
        view.scaleFactor = fitted * 2
        let zoom = view.scaleFactor
        try #require(zoom > fitted)

        let cover = UIViewController()
        cover.modalPresentationStyle = .fullScreen
        await present(cover, over: host)
        #expect(surface.window == nil, "a full-screen cover takes the reader out of the window")
        await withCheckedContinuation { done in cover.dismiss(animated: false) { done.resume() } }

        #expect(surface.window === window)
        #expect(surface.pdfView === view)
        #expect(view.document === document)
        #expect(abs(surface.fittedScale - fitted) < 0.001)
        #expect(abs(view.scaleFactor - zoom) < 0.001)
    }

    /// A screen over the reader is not the reader closing: the read in flight
    /// carries on, is not made again, and the PDF keeps its reader and zoom.
    @Test func coveringTheDocumentReaderKeepsItsReadAndItsPDF() async throws {
        let pdf = Self.pdf(pages: 3)
        let path = "/w/Covered.pdf"
        let client = GatedClient(inner: LinkComputer(contents: [path: pdf]))
        let model = ChatDocumentReaderModel(document: .file(path: path, line: nil, size: pdf.count),
                                            scope: ChatLinkScope(client: client, links: ChatLinks()))
        let root = UIViewController()
        let window = try mount(root)
        defer { finish(window) }
        let reader = ChatDocumentReaderController(content: .document(model))
        await present(reader, over: root)
        let page = try #require(reader.children.first as? DocumentReaderPage)
        try await waitUntil(await client.calls == 1)

        await cover(reader)
        await client.release()
        try await waitUntil { model.reading == .pdf(pdf) }
        #expect(await client.cancelledCalls == 0, "covering the reader cancelled its read")
        let surface = try #require(page.bodyView as? PDFReaderSurface)
        try await waitUntil { surface.phase == .shown }
        page.view.layoutIfNeeded()
        try #require(surface.fittedScale > 0, "the PDF was never fitted")
        let pdfView = try #require(surface.pdfView)
        let document = try #require(pdfView.document)
        pdfView.scaleFactor = surface.fittedScale * 2
        let zoom = pdfView.scaleFactor

        await cover(reader)
        await settle()
        #expect(page.bodyView === surface, "returning replaced the reader's content")
        #expect(surface.pdfView === pdfView)
        #expect(pdfView.document === document, "a cover must not drop the loaded PDF")
        #expect(abs(pdfView.scaleFactor - zoom) < 0.001, "returning lost the zoom")
        #expect(model.reading == .pdf(pdf))
        #expect(await client.calls == 1, "the file was read again")
    }

    @Test func dismissingOrPoppingTheDocumentReaderEndsItsRead() async throws {
        let pdf = Self.pdf(pages: 1)
        let path = "/w/Left.pdf"
        for popped in [false, true] {
            let client = GatedClient(inner: LinkComputer(contents: [path: pdf]))
            let model = ChatDocumentReaderModel(document: .file(path: path, line: nil, size: pdf.count),
                                                scope: ChatLinkScope(client: client, links: ChatLinks()))
            let page = DocumentReaderPage(model: model, close: {})
            let root = UIViewController()
            let navigation = popped ? UINavigationController(rootViewController: root) : nil
            let window = try mount(navigation ?? root)
            defer { finish(window) }
            if let navigation {
                navigation.pushViewController(page, animated: false)
            } else {
                await present(page, over: root)
            }
            try await waitUntil(await client.calls == 1)
            if let navigation {
                navigation.popViewController(animated: false)
            } else {
                await withCheckedContinuation { done in root.dismiss(animated: false) { done.resume() } }
            }
            await settle()
            await client.release()
            try await waitUntil(await client.cancelledCalls == 1)
            #expect(model.reading != .pdf(pdf), popped ? "popping" : "dismissing")
        }
    }

    // MARK: Releasing

    @Test func evictionDetachesTheDocumentFromARetainedPDFView() async throws {
        let pdf = Self.pdf(pages: 2)
        let analysis = PDFPageAnalysisBlocker()
        defer { analysis.stop() }
        let client = PDFAttachmentClient(files: (1...3).map { ("Scan \($0).pdf", "application/pdf", pdf) })
        let host = AskAttachmentReaderController(reader: client.reader(opening: 0))
        let window = try mount(host)
        defer { finish(window) }
        let pager = try #require(findController(AttachmentPagerController.self, in: host))
        let first = try #require(pager.pages[0])
        try await waitUntil { descendants(PDFReaderSurface.self, in: first).first?.phase == .shown }
        weak var reader: PDFReaderSurface?
        weak var document: PDFDocument?
        let pdfView: PDFView
        do {
            let surface = try #require(descendants(PDFReaderSurface.self, in: first).first)
            reader = surface
            pdfView = try #require(surface.pdfView)
            document = pdfView.document
            try #require(document != nil)
            pager.move(to: 1, animated: false)
            #expect(pdfView.document != nil, "a PDF still in the neighbourhood stays open")
            pager.move(to: 2, animated: false)
            withExtendedLifetime(surface) {
                #expect(pdfView.document == nil, "eviction must detach the PDF before the reader is released")
            }
        }
        let start = ContinuousClock.now
        await poll(for: .seconds(15)) { reader == nil && document == nil }
        print("PDF release with PDFKit's view retained: reader \(reader == nil ? "released" : "alive"), document \(document == nil ? "released" : "alive") after \(ContinuousClock.now - start)")
        #expect(reader == nil)
        withExtendedLifetime(pdfView) {
            #expect(document == nil, "retaining PDFKit's view must not retain an evicted document")
        }
    }

    @Test func anEvictedPDFReleasesItsDocumentAndALateParseIsDropped() async throws {
        let pdf = Self.pdf(pages: 2)
        let analysis = PDFPageAnalysisBlocker()
        defer { analysis.stop() }
        let client = PDFAttachmentClient(files: (1...3).map { ("Scan \($0).pdf", "application/pdf", pdf) })
        let host = AskAttachmentReaderController(reader: client.reader(opening: 0))
        let window = try mount(host)
        defer { finish(window) }
        let pager = try #require(findController(AttachmentPagerController.self, in: host))
        weak var document: PDFDocument?
        weak var surface: PDFReaderSurface?
        weak var pdfView: PDFView?
        do {
            let first = try #require(pager.pages[0])
            try await waitUntil { descendants(PDFReaderSurface.self, in: first).first?.phase == .shown }
            surface = descendants(PDFReaderSurface.self, in: first).first
            pdfView = surface?.pdfView
            document = surface?.pdfView?.document
        }
        try #require(document != nil)
        pager.move(to: 1, animated: false)
        pager.move(to: 2, animated: false)
        // Let any queued PDFKit rendering finish before checking deallocation.
        let start = ContinuousClock.now
        await poll(for: .seconds(15)) { surface == nil && document == nil }
        let waited = ContinuousClock.now - start
        print("PDF release after eviction: reader \(surface == nil ? "released" : "alive"), document \(document == nil ? "released" : "alive"), PDFKit's view \(pdfView == nil ? "released" : "alive") after \(waited)")
        #expect(Set(pager.pages.keys) == [1, 2])
        #expect(surface == nil, "a reader outside the neighbourhood must be released")
        #expect(document == nil, "a PDF outside the neighbourhood must be released (PDFKit's view \(pdfView == nil ? "was" : "wasn't") released after \(waited))")

        weak var dropped: PDFReaderSurface?
        do {
            let late = PDFReaderSurface(data: Self.pdf(pages: 40))
            dropped = late
            window.addSubview(late)
            late.removeFromSuperview()
        }
        await settle()
        #expect(dropped == nil, "a parse still running must not keep its reader alive")

        let offscreen = PDFReaderSurface(data: pdf)
        await settle()
        #expect(offscreen.phase == .opening, "a reader never put on screen doesn't parse")
    }

    // MARK: Nothing leaves the reader

    @Test func linksThatLeaveThePDFAndFormFieldsAreDisarmed() async throws {
        let source = try #require(PDFDocument(data: Self.pdf(pages: 2)))
        let first = try #require(source.page(at: 0))
        let second = try #require(source.page(at: 1))
        let web = PDFAnnotation(bounds: CGRect(x: 40, y: 40, width: 100, height: 20), forType: .link, withProperties: nil)
        web.action = PDFActionURL(url: try #require(URL(string: "https://example.com/permissions")))
        let inside = PDFAnnotation(bounds: CGRect(x: 40, y: 80, width: 100, height: 20), forType: .link, withProperties: nil)
        inside.action = PDFActionGoTo(destination: PDFDestination(page: second, at: CGPoint(x: 0, y: 700)))
        let elsewhere = PDFAnnotation(bounds: CGRect(x: 40, y: 120, width: 100, height: 20), forType: .link, withProperties: nil)
        elsewhere.action = PDFActionRemoteGoTo(pageIndex: 0, at: .zero, fileURL: URL(fileURLWithPath: "/w/other.pdf"))
        let field = PDFAnnotation(bounds: CGRect(x: 40, y: 160, width: 200, height: 24), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "approver"
        for annotation in [web, inside, elsewhere, field] { first.addAnnotation(annotation) }
        let bytes = try #require(source.dataRepresentation())

        let page = DocumentReaderPage(title: "Form.pdf", mime: "application/pdf", digest: "", noun: "document",
                                      reading: .pdf(bytes))
        let window = try mount(page)
        defer { finish(window) }
        let surface = try #require(descendants(PDFReaderSurface.self, in: page.view).first)
        try await waitUntil { surface.phase == .shown }
        surface.layoutIfNeeded()
        let pdfView = try #require(surface.pdfView)
        let annotations = try #require(pdfView.document?.page(at: 0)).annotations
        let links = annotations.filter { $0.type == "Link" }
        try #require(links.count == 3)
        #expect(links.allSatisfy { $0.url == nil })
        #expect(links.filter { $0.action is PDFActionGoTo }.count == 1, "a link inside the PDF still moves the reader")
        #expect(!links.contains { $0.action is PDFActionURL || $0.action is PDFActionRemoteGoTo })
        let widgets = annotations.filter { $0.type == "Widget" }
        try #require(widgets.count == 1)
        #expect(widgets.allSatisfy { $0.isReadOnly }, "a form field can't be filled in")

        let delegate = try #require(pdfView.delegate)
        #expect(delegate.responds(to: #selector(PDFViewDelegate.pdfViewWillClick(onLink:with:))),
                "without the delegate method PDFKit opens a tapped web link itself")
        #expect(delegate.responds(to: #selector(PDFViewDelegate.pdfViewOpenPDF(_:forRemoteGoToAction:))))
        for name in ["_share:", "_define:", "_lookup:", "_translate:", "_searchWeb:", "paste:", "cut:", "delete:"] {
            #expect(!pdfView.canPerformAction(NSSelectorFromString(name), withSender: nil), "\(name)")
        }
    }

    @Test func aNamedPDFActionCanTurnThePageButCannotRequestPrinting() throws {
        func link(_ name: PDFActionNamedName) -> PDFAnnotation {
            let link = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 40, height: 20), forType: .link, withProperties: nil)
            link.action = PDFActionNamed(name: name)
            return link
        }
        let next = link(.nextPage)
        let printLink = link(.print)
        try #require((printLink.action as? PDFActionNamed)?.name == .print)
        PDFReaderSurface.disarm(next)
        PDFReaderSurface.disarm(printLink)
        #expect((next.action as? PDFActionNamed)?.name == .nextPage)
        #expect(printLink.action == nil)
    }

    @Test func theSurfaceAsksForNoPrivilegesAndOpensNoAddresses() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Pages/PDFReaderSurface.swift"), encoding: .utf8)
        for forbidden in ["UIApplication", "openURL", ".open(url", "WKWebView", "WebKit", "temporaryDirectory",
                          "FileManager", "write(to", "UIActivityViewController", "unlock(withPassword"] {
            #expect(!source.contains(forbidden), "\(forbidden)")
        }
    }

    // MARK: Routes

    @Test func aLinkedPDFFileOpensInThePDFReader() async throws {
        let pdf = Self.pdf(pages: 2)
        let path = "/w/Permissions side by side.pdf"
        let computer = LinkComputer(contents: [path: pdf])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        scope.reviewTarget = AttachmentVectors.target
        let model = ChatDocumentReaderModel(document: .file(path: path, line: nil, size: pdf.count), scope: scope)
        // Mounted cold: the reader page starts the read itself.
        let page = DocumentReaderPage(model: model, close: {})
        let window = try mount(page)
        defer { finish(window) }
        try await waitUntil { model.reading == .pdf(pdf) }
        #expect(model.mime == "application/pdf")
        #expect(model.review == nil)
        #expect(model.page == nil)
        #expect(await computer.readRequests.count == 1)
        try await waitUntil { page.bodyView is PDFReaderSurface }
        let surface = try #require(page.bodyView as? PDFReaderSurface)
        #expect(surface.isDescendant(of: page.view))
        try await waitUntil { surface.phase == .shown }
        #expect(surface.pdfView?.document?.pageCount == 2)
        #expect(UIKitComparison.visibleTexts(in: page.view).contains("Permissions side by side.pdf"))
    }

    @Test func aVerifiedPDFArtifactOpensWithoutNotes() async throws {
        let pdf = Self.pdf(pages: 2)
        let checksum = SHA256.hash(data: pdf).map { String(format: "%02x", $0) }.joined()
        for (mime, title) in [("application/pdf; charset=binary", "Permissions.pdf"), ("", "Permissions.pdf"),
                              ("application/octet-stream", "Permissions.PDF")] {
            let stat = try JSONSerialization.data(withJSONObject: [
                "size": pdf.count, "sealed": true, "sha256": checksum, "mime": mime, "title": title,
            ])
            let client = ReviewTestClient([.data(stat), .data(pdf)])
            let scope = ChatLinkScope(client: client, links: ChatLinks())
            scope.reviewTarget = AttachmentVectors.target
            let summary = ArtifactSummary(id: "art_permissions", title: title, kind: "file", mime: mime,
                                          byteCount: pdf.count, url: nil, ask: "ask_permissions")
            let model = ChatDocumentReaderModel(document: .artifact(summary), scope: scope)
            await model.load()
            #expect(model.reading == .pdf(pdf), "\(mime)")
            #expect(model.review == nil, "a PDF must not take notes")
            #expect(model.page == nil)
        }
    }

    @Test func aVerifiedPDFAttachmentInTheAskPagerTakesNoNotes() async throws {
        let pdf = Self.pdf(pages: 2)
        let checksum = SHA256.hash(data: pdf).map { String(format: "%02x", $0) }.joined()
        let stat = try JSONSerialization.data(withJSONObject: [
            "size": pdf.count, "sealed": true, "sha256": checksum, "mime": "application/pdf", "title": "Permissions.pdf",
        ])
        let client = ReviewTestClient([.data(stat), .data(pdf)])
        let model = AskListViewModel(client: client)
        let ref = AskAttachmentRef.artifact("art_permissions")
        let item = OpenAskAttachment(ref: ref, title: "Permissions.pdf", mime: "application/pdf", digest: "application/pdf")
        let reader = AskAttachmentReaderState(model: model, requestID: "ask_permissions", items: [item], opening: ref,
                                              reviewTarget: AttachmentVectors.target)
        defer { reader.close() }
        await reader.fetch(0)
        let state = model.attachmentFetchState(requestID: "ask_permissions", ref: ref)
        guard case let .loaded(payload) = state else {
            Issue.record("the ranged read did not load: \(String(describing: state))")
            return
        }
        #expect(payload.sha256 == checksum)
        #expect(DocumentReading.of(state) == .pdf(pdf))
        #expect(reader.page(at: 0).review(for: state, target: AttachmentVectors.target, cache: model.attachmentCache) == nil)
        #expect(ReviewReaderModel.forAttachment(payload, ref: ref, requestID: "ask_permissions",
                                                target: AttachmentVectors.target, client: client) == nil)
    }

    // MARK: Helpers

    /// A PDF with `pages` numbered pages, locked when `password` is given.
    static func pdf(pages: Int, password: String? = nil) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        if let password {
            format.documentInfo = [kCGPDFContextUserPassword as String: password, kCGPDFContextOwnerPassword as String: password]
        }
        return UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792), format: format).pdfData { context in
            for number in 0..<pages {
                context.beginPage()
                ("Page \(number + 1)" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 40)])
            }
        }
    }

    /// A well-formed PDF whose page tree has no pages.
    static let emptyPDF = Data("""
        %PDF-1.4
        1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        2 0 obj << /Type /Pages /Kids [] /Count 0 >> endobj
        trailer << /Root 1 0 R /Size 3 >>
        %%EOF
        """.utf8)

    private static func outcome(_ data: Data) async -> String {
        switch await PDFOpener.shared.open(data) {
        case .document(let handle): "document \(handle.document.pageCount)"
        case .unreadable: "unreadable"
        case .locked: "locked"
        case nil: "cancelled"
        }
    }

    private func shownSurface(in host: UIViewController) async throws -> PDFReaderSurface {
        try await waitUntil { descendants(PDFReaderSurface.self, in: host.view).contains { $0.phase == .shown } }
        let surface = try #require(descendants(PDFReaderSurface.self, in: host.view).first { $0.phase == .shown })
        surface.window?.layoutIfNeeded()
        return surface
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        await poll(condition)
        try #require(condition())
    }

    private func waitUntil(_ condition: @autoclosure () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while await !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try #require(await condition())
    }

    private func present(_ controller: UIViewController, over presenter: UIViewController) async {
        await withCheckedContinuation { done in presenter.present(controller, animated: false) { done.resume() } }
    }

    /// Covers `controller` with a full-screen screen, which takes its view out
    /// of the window, then takes the cover away again.
    private func cover(_ controller: UIViewController) async {
        let cover = UIViewController()
        cover.modalPresentationStyle = .fullScreen
        await present(cover, over: controller)
        await settle()
        await withCheckedContinuation { done in cover.dismiss(animated: false) { done.resume() } }
    }

    private func poll(for limit: Duration = .seconds(5), _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + limit
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func mount(_ controller: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func finish(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(250)) }

    private func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func findController<T: UIViewController>(_ type: T.Type, in controller: UIViewController) -> T? {
        if let match = controller as? T { return match }
        return controller.children.compactMap { findController(type, in: $0) }.first
    }
}

/// Stops PDFKit analysing pages in PDF readers mounted while it is active, so
/// a release test measures only what the app keeps.
///
/// `PDFView` observes its own `.PDFViewVisiblePagesChanged` notification, and on
/// each one looks for text and form fields in every visible page on a background
/// queue. Until that ends PDFKit keeps the document, and the queued work keeps
/// the view, whatever the app has let go of. In the simulator that lasts seconds,
/// and on a busy Mac it can outlast these tests' limit with nothing leaked.
/// The app leaves the analysis on: it makes the text in scanned PDFs selectable
/// and readable by VoiceOver.
///
/// `PDFView` posts `.PDFViewDocumentChanged` while its document is being set,
/// before it looks for visible pages, so removing its observer then comes before
/// the first analysis. This order and the observer are PDFKit's own and were
/// checked on iOS 26.5. If a release test starts taking seconds or fails on a
/// later iOS, first check whether PDFKit still starts its analysis this way.
@MainActor
private final class PDFPageAnalysisBlocker: NSObject {
    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(documentChanged),
                                               name: .PDFViewDocumentChanged, object: nil)
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func documentChanged(_ notification: Notification) {
        guard let view = notification.object as? ReadOnlyPDFView else { return }
        // Only PDFKit's own observer goes; the reader's, which disarms links
        // and form fields, is registered separately and stays.
        NotificationCenter.default.removeObserver(view, name: .PDFViewVisiblePagesChanged, object: view)
    }
}

/// Holds each open until the test finishes it, then opens the bytes, noting
/// whether the reader had cancelled the open by then.
private actor SuspendedOpener: PDFDocumentOpening {
    private(set) var started = 0
    private(set) var cancelledOnResume: [Bool] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func open(_ data: Data) async -> PDFReading.Opening? {
        started += 1
        await withCheckedContinuation { waiting.append($0) }
        cancelledOnResume.append(Task.isCancelled)
        guard let document = PDFDocument(data: data) else { return .unreadable }
        return .document(PDFReading.DocumentHandle(document: document))
    }

    func finishAll() {
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

/// Holds every call until released, then answers it from `inner`, noting
/// whether the caller had been cancelled by then.
private actor GatedClient: ManagementClient {
    let inner: LinkComputer
    private(set) var calls = 0
    private(set) var cancelledCalls = 0
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(inner: LinkComputer) { self.inner = inner }

    func release() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }

    func isOperationAvailable(_ method: String) async -> Bool { await inner.isOperationAvailable(method) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls += 1
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        if Task.isCancelled {
            cancelledCalls += 1
            throw CancellationError()
        }
        return try await inner.call(method: method, params: params)
    }
}

/// Serves an ask's files from memory through `ask.attachment_content`.
private actor PDFAttachmentClient: ManagementClient {
    nonisolated let files: [(title: String, mime: String, data: Data)]

    init(files: [(String, String, Data)]) {
        self.files = files.map { (title: $0.0, mime: $0.1, data: $0.2) }
    }

    @MainActor
    func reader(opening index: Int) -> AskAttachmentReaderState {
        let items = files.enumerated().map { offset, file in
            OpenAskAttachment(ref: .inline(offset), title: file.title, mime: file.mime, digest: file.mime)
        }
        return AskAttachmentReaderState(model: AskListViewModel(client: self), requestID: "ask_pdf",
                                        items: items, opening: items[index].ref)
    }

    func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.askAttachmentContent.rawValue }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.askAttachmentContent.rawValue, let index = params["index"] as? Int,
              files.indices.contains(index) else { throw ManagementCallError(message: "not served: \(method)") }
        let file = files[index]
        return try JSONSerialization.data(withJSONObject: [
            "requestID": "ask_pdf", "index": index, "title": file.title, "mime": file.mime,
            "byteCount": file.data.count, "contentB64": file.data.base64EncodedString(),
        ])
    }
}
