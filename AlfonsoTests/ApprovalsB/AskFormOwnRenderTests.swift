import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct AskFormOwnRenderTests {
    private var folder: URL? {
        ProcessInfo.processInfo.environment["ASK_OWN_RENDER_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func image<Content: View>(style: UIUserInterfaceStyle, height: CGFloat = 650,
                                     content: Content, scroll: Bool = false) throws -> UIImage {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: height)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        if scroll, let scroller = firstScrollView(host.view) {
            // Scrolling the attachment metadata beneath the title reproduces
            // text visible through the title's translucent backing.
            scroller.setContentOffset(CGPoint(x: 0, y: 320), animated: false)
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    private func firstScrollView(_ view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { firstScrollView($0) }.first
    }

    private func save(_ image: UIImage, name: String, style: UIUserInterfaceStyle) throws {
        guard let folder else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bytes = try #require(image.pngData())
        #expect(bytes.count > 10_000)
        let file = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
        try bytes.write(to: file)
        print("Ask own render: \(file.path)")
    }

    @Test func ownAnswerCardsAndAnsweredRounds() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            for kind in ["single", "multi"] {
                let ask = try OwnAnswerVectors.open(kind)
                let client = FormTestClient(record: try JSONEncoder().encode(ask), replies: [])
                let model = AskListViewModel(client: client)
                model.syncFormDraft(with: ask)
                model.setFormValue(kind == "single" ? .own("Ship the web build alone this week")
                    : .choicesWithOwn(["a", "b"], "Only the internal beta group"), question: "pick", requestID: ask.requestID)
                let detail = AskDetailView(model: model, ask: ask)
                let view = VStack(alignment: .leading) {
                    AskSubviewFixture(detail.formSection(ask), owner: detail)
                    Spacer(minLength: 0)
                }.padding(18).background(Color(uiColor: PaperPalette.paper))
                try save(image(style: style, content: view), name: "\(kind)-own", style: style)
            }
            let answered = try OwnAnswerVectors.answered("multi")
            let answerView = VStack(alignment: .leading) {
                AskSubviewFixture(AskPageUI.block("Recorded answers", [AskFormAnswerList(rounds: answered.rounds ?? [])]))
                Spacer(minLength: 0)
            }.padding(18).background(Color(uiColor: PaperPalette.paper))
            try save(image(style: style, content: answerView), name: "answered-own", style: style)
        }
    }

    @Test func servedRefusalUnderTheQuestion() async throws {
        let ask = try OwnAnswerVectors.open("single")
        let client = FormTestClient(record: try JSONEncoder().encode(ask), replies: [
            .json(try OwnAnswerVectors.reply("refused-form-own-answer-extra-key")),
        ])
        let model = AskListViewModel(client: client)
        model.syncFormDraft(with: ask)
        model.setFormValue(.own("Ship the web build alone this week"), question: "pick", requestID: ask.requestID)
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let detail = AskDetailView(model: model, ask: ask, computerNames: ["Studio"])
            let view = VStack(alignment: .leading) {
                AskSubviewFixture(detail.formSection(ask), owner: detail)
                Spacer(minLength: 0)
            }.padding(18).background(Color(uiColor: PaperPalette.paper))
            try save(image(style: style, content: view),
                     name: "refusal-own", style: style)
        }
    }

    @Test func attachmentRowScrolledUnderTheHeader() throws {
        guard folder != nil else { return }
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(OwnAnswerVectors.open("single"))) as? [String: Any])
        raw["attachments"] = (0..<8).map { index in
            ["index": index, "title": "Release notes \(index + 1)", "mime": "text/markdown", "byteCount": 200_000] as [String: Any]
        }
        let data = try OwnAnswerVectors.canonical(raw)
        let ask = try JSONDecoder().decode(AskRequest.self, from: data)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let client = FormTestClient(record: data, replies: [])
            let environment = AppEnvironment(
                managementClient: client, transportDescription: "fixtures",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                pairingStateStore: InMemoryPairingStateStore(paired: true))
            let view = AskScreenFixture(AskRecordScreen(requestID: ask.requestID,
                engine: environment.projects.askEngine, initial: ask, environment: environment,
                activity: UserActivityMonitor(), sceneState: .foregroundActive))
            try save(image(style: style, content: view, scroll: true), name: "header-scrolled", style: style)
        }
    }

    /// Behind the title row the bar is opaque, so scrolled content can't
    /// change what shows there. Only the bar's foot, below the row, lets the
    /// page through.
    @Test func headerBackingHidesUnderlyingContent() throws {
        let rowBottom = Int(AskPageHeader(underSheetHandle: false, close: {}).contentHeight - AskPageHeader.footHeight)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let red = try image(style: style, height: 90, content: headerFixture(height: 90, base: .red))
            let blue = try image(style: style, height: 90, content: headerFixture(height: 90, base: .blue))
            for y in [6, 24, rowBottom - 2] {
                #expect(try pixel(red, x: 180, y: y) == pixel(blue, x: 180, y: y),
                        "The ask header lets scrolled content change its backing colour at y=\(y)")
            }
        }
    }

    /// The bar is the page's own ground, so nothing marks where it ends. A
    /// plain paper backing drew a lighter band with a hard bottom edge across
    /// the page, because the page is still washed with the asker's colour at
    /// that height.
    @Test func headerMatchesThePageGroundAroundIt() throws {
        let tint = CreatureTint(hue: 0.08, accentSaturation: 0.5)
        let height = AgentPageGround.washHeight + 80
        for style in [UIUserInterfaceStyle.light, .dark] {
            let page = try image(style: style, height: height, content: headerFixture(height: height, tint: tint, showHeader: false))
            let withBar = try image(style: style, height: height, content: headerFixture(height: height, tint: tint))
            try save(withBar, name: "header-over-ground", style: style)
            for y in stride(from: 0, to: 120, by: 2) {
                let alone = try pixel(page, x: 120, y: y), under = try pixel(withBar, x: 120, y: y)
                #expect(zip(alone, under).allSatisfy { abs(Int($0) - Int($1)) <= 2 },
                        "The ask header differs from the page ground at y=\(y): \(under) vs \(alone)")
            }
        }
    }

    private func headerFixture(height: CGFloat, tint: CreatureTint = .neutral, base: UIColor? = nil,
                               showHeader: Bool = true) -> some View {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 393, height: height))
        if let base { view.backgroundColor = base }
        else {
            let paper = AskPagePaper(frame: view.bounds)
            paper.tint = tint
            view.addSubview(paper)
        }
        if showHeader {
            let header = AskPageHeader(underSheetHandle: false, close: {})
            header.show(.init(title: "Asker", creature: nil, tint: tint))
            header.frame = CGRect(x: 0, y: 0, width: 393, height: header.contentHeight)
            view.addSubview(header)
        }
        return AskSubviewFixture(view).frame(width: 393, height: height)
    }

    private func pixel(_ image: UIImage, x: Int, y: Int) throws -> [UInt8] {
        let cg = try #require(image.cgImage)
        let cropped = try #require(cg.cropping(to: CGRect(x: CGFloat(x) * image.scale,
                                                        y: CGFloat(y) * image.scale, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }
}
