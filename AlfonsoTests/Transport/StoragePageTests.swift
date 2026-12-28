import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct StoragePageTests: AsyncPredicateTestWaits {
    private nonisolated static let mockSizes: [StorageRow: Int64] = [
        .chats: 96_000_000, .sentPhotos: 248_000_000, .previews: 41_000_000,
        .roomsAndBoards: 6_000_000, .creatures: 2_000_000, .waiting: 18_000_000, .logs: 1_000_000,
    ]

    @Test func rowsShowCountingAndFinishIndependently() async throws {
        let (ready, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let usage = StorageUsage(bytes: { row in
            if row == .chats {
                var iterator = ready.makeAsyncIterator()
                _ = await iterator.next()
            }
            return Self.mockSizes[row] ?? 0
        }, clear: { _ in })
        let app = try Harness(usage: usage)
        defer { app.tearDown() }
        try app.tap(app.menuRow)
        try #require(await eventually {
            Set(["248 MB", "41 MB", "6 MB", "2 MB", "18 MB", "1 MB"]).isSubset(of: app.labels)
        })
        #expect(app.labels.count(where: { $0 == "Counting…" }) == 2) // Chats and the total.
        #expect(app.labels.contains("Kept on this phone"))
        #expect(!app.labels.contains("412 MB"))
        release.finish()
        try #require(await eventually { app.labels.contains("412 MB") })
        #expect(app.labels.contains("96 MB"))
        #expect(!app.labels.contains("Counting…"))
        let labels = try app.inspectThroughoutPage()
        for label in ["Saved chats", "Photos you sent", "Picture previews", "Rooms and boards", "Creatures",
                      "Waiting to send", "Logs", "Clear all"] {
            #expect(labels.contains(label))
        }
        #expect(labels.filter { $0.hasPrefix("Clear ") }.count == 7) // Six rows and Clear all.
        #expect(!labels.contains("Clear Waiting to send"))
    }

    @Test func clearAllConfirmsOnceAndNeverTouchesWaitingFiles() async throws {
        let root = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let stores = StorageStores(
            chats: .init(directory: root.appendingPathComponent("chats")),
            toolDesigns: .init(file: root.appendingPathComponent("tool-designs.json")),
            sentPhotos: .init(directory: root.appendingPathComponent("sent-photos")),
            previews: .init(directory: root.appendingPathComponent("previews")),
            rooms: .init(directory: root.appendingPathComponent("rooms")),
            boards: .init(directory: root.appendingPathComponent("boards")),
            creatures: .init(directory: root.appendingPathComponent("creatures")),
            logs: .init(process: .app, container: { root }),
            waitingLocations: ["outbox", "uploads", "voice", "share"].map { root.appendingPathComponent($0) })
        let waiting = Data(repeating: 7, count: 1_000_000)
        let waitingFiles = try stores.waitingLocations.map { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("unsent")
            try waiting.write(to: file)
            return file
        }
        let linkedFile = stores.waitingLocations[0].appendingPathComponent("linked-share")
        try FileManager.default.linkItem(at: waitingFiles[3], to: linkedFile)
        await stores.chats.write(Data("hello".utf8), for: .init(computer: nil, harness: "broca", session: "chat"))
        // Saved chats are counted and cleared together with what their tools look like.
        stores.toolDesigns.keep(ToolDisplayCache(templates: ["template": "{}"]))
        try #require(await eventually { stores.toolDesigns.storedBytes() > 0 })
        await stores.sentPhotos.keep(Data([42]), attachmentID: "photo")
        await stores.previews.keep(.init(bytes: Data([42]), mime: "image/jpeg", width: 1, height: 1),
                                  sha256: String(repeating: "a", count: 64))
        stores.rooms.saveList(.init(rows: []))
        stores.boards.save(Data(#"{"blocks":[]}"#.utf8), agentID: "agent")
        await stores.boards.settle()
        stores.creatures.save(.init(genome: "beef", type: "wild", version: nil), fingerprint: "0123456789abcdef")
        stores.logs.flush()
        for row in StorageRow.allCases where row.canClear {
            try #require(await stores.bytes(for: row) > 0)
        }

        let usage = StorageUsage(bytes: { await stores.bytes(for: $0) }, clear: { await stores.clear($0) })
        let app = try Harness(usage: usage)
        defer { app.tearDown() }
        try app.tap(app.menuRow)
        app.scroll(toBottom: true)
        try app.tap(label: "Clear all")
        try #require(await eventually { app.labels.contains("Clear all saved data?") })
        #expect(await stores.bytes(for: .sentPhotos) > 0)
        try app.tap(label: "Cancel", in: app.page.presentedViewController?.view)
        try #require(await eventually { app.page.presentedViewController == nil })
        #expect(await stores.bytes(for: .sentPhotos) > 0)
        try app.tap(label: "Clear all")
        try #require(await eventually { app.labels.contains("Clear all saved data?") })
        try app.tap(label: "Clear all", in: app.page.presentedViewController?.view)
        try #require(await eventually { await stores.bytes(for: .sentPhotos) == 0 })
        for row in StorageRow.allCases where row.canClear {
            try #require(await eventually { await stores.bytes(for: row) == 0 })
        }
        #expect(await stores.bytes(for: .waiting) == 4_000_000)
        for file in waitingFiles + [linkedFile] { #expect(try Data(contentsOf: file) == waiting) }
        try #require(await eventually { app.page.presentedViewController == nil })
        app.scroll(toBottom: false)
        try #require(await eventually { app.labels.contains("4 MB") && !app.labels.contains("Counting…") })
    }

    @Test func rendersLightDarkAndLargestTextWithoutNarrowColumns() async throws {
        let usage = StorageUsage(bytes: { Self.mockSizes[$0] ?? 0 }, clear: { _ in })
        for (name, style, category) in [
            ("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large),
            ("dark", .dark, .large),
            ("largest-text", .light, .accessibilityExtraExtraExtraLarge),
        ] {
            let app = try Harness(usage: usage, style: style, category: category)
            defer { app.tearDown() }
            try app.tap(app.menuRow)
            try #require(await eventually { app.labels.contains("412 MB") })
            let folder = try TestRenders.folder("storage")
            let labels = try app.inspectThroughoutPage { index in
                let capture = try UIKitComparison.capture(app.window)
                #expect(!capture.png.isEmpty)
                if let folder {
                    let file = "\(name)-\(index)"
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: file)
                    try capture.writeAccessibility(to: folder, named: file)
                }
            }
            #expect(labels.contains("Waiting to send"))
            #expect(labels.contains("Clear all"))
        }
    }

    @Test func firstOpenMainThreadTiming() async throws {
        let app = try Harness(usage: .live)
        defer { app.tearDown() }
        let point = try app.hitPoint(app.menuRow)
        let result = try await ScreenOpenProbe.measure(in: app.window, contentLabel: "Saved chats") {
            _ = app.window.hitTest(point, with: nil)
            app.menuRow.sendActions(for: .touchUpInside)
        }
        let totalMS = result.iterationDurations.reduce(0, +) * 1_000
        let longestMS = result.longestIteration * 1_000
        print("Storage first open: \(totalMS) ms main-thread work, \(longestMS) ms longest iteration, \(result.contentShows * 1_000) ms to content")
        #expect(app.navigation.topViewController is StoragePage)
    }

    @MainActor private final class Harness {
        let window: UIWindow
        let navigation = RootNavigationController()
        let menuRow = UIButton(type: .system)
        private weak var previousKey: UIWindow?
        private let animationsWereEnabled: Bool

        init(usage: StorageUsage, style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previousKey = scene.windows.first(where: \.isKeyWindow)
            animationsWereEnabled = UIView.areAnimationsEnabled
            UIView.setAnimationsEnabled(false)
            window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            let menu = UIViewController()
            menu.view.backgroundColor = PaperPalette.paper
            menuRow.setTitle("Storage", for: .normal)
            menuRow.frame = CGRect(x: 16, y: 120, width: 140, height: 48)
            menuRow.addAction(UIAction { [weak navigation] _ in
                navigation?.pushViewController(StoragePage(usage: usage) { [weak navigation] in
                    navigation?.popViewController(animated: false)
                }, animated: false)
            }, for: .touchUpInside)
            menu.view.addSubview(menuRow)
            navigation.setViewControllers([menu], animated: false)
            navigation.setNavigationBarHidden(true, animated: false)
            window.rootViewController = navigation
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }

        var page: StoragePage { navigation.topViewController as! StoragePage }
        var labels: [String] { WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel) }

        func tearDown() {
            UIView.setAnimationsEnabled(animationsWereEnabled)
            window.isHidden = true
            window.rootViewController = nil
            previousKey?.makeKey()
        }

        func hitPoint(_ control: UIControl) throws -> CGPoint {
            let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            let hit = try #require(window.hitTest(point, with: nil))
            try #require(hit === control || hit.isDescendant(of: control), "\(control.accessibilityLabel ?? "") is covered")
            return point
        }

        func tap(_ control: UIControl) throws {
            _ = try hitPoint(control)
            control.sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
        }

        func tap(label: String, in view: UIView? = nil) throws {
            let scope = view ?? page.view!
            let matches = WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                .filter { $0.accessibilityLabel == label && $0.isDescendant(of: scope) }
            try tap(try #require(matches.first, "No \(label) control"))
        }

        func scroll(toBottom: Bool) {
            page.scroll.contentOffset.y = toBottom ? bottomOffset : 0
            page.scroll.layoutIfNeeded()
        }

        private var bottomOffset: CGFloat {
            let scroll = page.scroll
            return max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        }

        func inspectThroughoutPage(capture: (Int) throws -> Void = { _ in }) throws -> Set<String> {
            var result: Set<String> = []
            let scroll = page.scroll
            let stride = max(1, scroll.bounds.height * 0.7)
            let end = bottomOffset
            let pages = Int(ceil(end / stride))
            for index in 0...pages {
                scroll.contentOffset.y = min(CGFloat(index) * stride, end)
                scroll.layoutIfNeeded()
                result.formUnion(labels)
                for label in WindowAccessibilityTree.elements(in: window).compactMap({ $0 as? UILabel })
                    where label.isDescendant(of: scroll) {
                    let words = (label.text ?? "").split(whereSeparator: \.isWhitespace)
                    for word in words {
                        let width = (word as NSString).size(withAttributes: [.font: label.font!]).width
                        #expect(width <= label.bounds.width + 1, "\(word) cannot fit on one line")
                    }
                }
                try capture(index)
            }
            return result
        }
    }
}
