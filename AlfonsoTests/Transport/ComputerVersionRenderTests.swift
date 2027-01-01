import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ComputerVersionRenderTests {
    @Test func drawsAllFourPagesInTheirLanguagesAndSizes() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("computer-versions")
        let date = Date(timeIntervalSince1970: 1_798_816_800)
        let clock = MenuPageClock(now: { date })
        let sizes: [UIContentSizeCategory] = [.large, .accessibilityExtraExtraExtraLarge]
        let styles: [UIUserInterfaceStyle] = [.light, .dark]
        for language in ["en", "de", "tr"] {
            for style in styles {
                for size in sizes {
                    let suffix = "\(language)-\(style == .light ? "light" : "dark")-\(size == .large ? "ordinary" : "largest")"
                    try await withTemporaryFolder { temporary in
                        let rig = try ComputerVersionRig(temporary, languages: [language])
                        let birch = ComputerVersionPeer(), oak = ComputerVersionPeer(), willow = ComputerVersionPeer()
                        let visit = UUID()
                        rig.add([(birch, "birch"), (oak, "oak-server"), (willow, "willow")], off: ["willow"])
                        let willowBytes = try ComputerVersionSamples.read("willow")
                        rig.disk.keep(willowBytes, for: "willow", account: "one", whileCurrent: { true })
                        await birch.serveReads(try ComputerVersionSamples.read("birch"))
                        await oak.serveReads(try ComputerVersionSamples.read("oak-server"))
                        rig.driver.appear(visit)
                        defer { rig.driver.leave(visit) }
                        try #require(await WatchTestSupport.eventually {
                            rig.driver.pages?.row != nil && rig.driver.pages?.computers.values.allSatisfy { $0.cortexkit != nil } == true
                        })

                        let window = UIWindow(windowScene: scene)
                        window.frame = scene.screen.bounds
                        window.overrideUserInterfaceStyle = style
                        window.traitOverrides.preferredContentSizeCategory = size
                        defer { window.isHidden = true; window.rootViewController = nil }
                        let model = ComputersModel(), attention = AttentionModel()
                        model.update([
                            .init(key: "birch", name: "Birch", state: .answering, agentCount: 6),
                            .init(key: "oak-server", name: "Oak server", state: .answering, agentCount: 2),
                            .init(key: "willow", name: "Willow", state: .notAnswering(lastAnswered: date.addingTimeInterval(-79_300)), agentCount: 0),
                        ])

                        @MainActor func host(_ page: UIViewController) async throws {
                            window.rootViewController = page
                            window.makeKeyAndVisible()
                            try #require(await WatchTestSupport.stands(window))
                            window.layoutIfNeeded()
                        }

                        @MainActor func capture(_ name: String) throws {
                            window.layoutIfNeeded()
                            let picture = try UIKitComparison.capture(window)
                            #expect(!picture.png.isEmpty)
                            guard let folder else { return }
                            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(picture.png, named: "\(name)-\(suffix)")
                            try picture.writeAccessibility(to: folder, named: "\(name)-\(suffix)")
                        }

                        try await host(ComputersController(model: model, attention: attention, addComputer: nil, versions: rig.driver, clock: clock))
                        try capture("1-computers")
                        try await host(ComputerScreen(computerKey: "oak-server", model: model, attention: attention,
                            snapshot: .init(isReady: true, connectedVia: .lanDirect), canRemove: { false }, clock: clock,
                            versions: rig.driver, appAttestSupported: false, showsAlerts: false))
                        try capture("2-computer")
                        try await host(ComputerVersionPartsPage(computerKey: "oak-server", versions: rig.driver, close: {}, clock: clock))
                        try capture("3-parts")
                        #expect(!UIKitComparison.visibleTexts(in: window).contains { $0.contains("Running normally") }, "only trouble is quoted")
                        let updates = ComputerUpdatesPage(versions: rig.driver, close: {}, clock: clock)
                        try await host(updates)
                        rig.driver.toggleNotes("core")
                        try #require(await WatchTestSupport.eventually { await oak.requests.contains(.notes(part: "core")) })
                        await oak.reply(.answer(ComputerVersionSamples.notes))
                        try #require(await WatchTestSupport.eventually { rig.driver.openNotes.contains("core") && rig.driver.loadingNotes.isEmpty })
                        updates.refresh()
                        try capture("4-updates")
                        if size.isAccessibilityCategory {
                            let scroll = updates.scroll
                            let position = max(0, scroll.contentSize.height - scroll.bounds.height)
                            scroll.setContentOffset(CGPoint(x: 0, y: position / 2), animated: false)
                            try capture("4-updates-notes")
                        }
                    }
                }
            }
        }
    }

    @Test func mountingAndRemovingTheMenuPageStartsAndStopsReading() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await withTemporaryFolder { folder in
            let rig = try ComputerVersionRig(folder), birch = ComputerVersionPeer()
            rig.add([(birch, "birch")])
            let parent = UIViewController(), window = UIWindow(windowScene: scene)
            window.rootViewController = parent
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            let child = ComputersController(model: ComputersModel(), attention: AttentionModel(), versions: rig.driver)
            parent.addChild(child)
            parent.view.addSubview(child.view)
            child.didMove(toParent: parent)
            try #require(await WatchTestSupport.eventually { await birch.requests == [.read] })
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
            #expect(await WatchTestSupport.eventually { await birch.cancellations == 1 })
            await birch.reply(.noAnswer)
        }
    }

    @Test func releaseNotesKeepFormattingButDoNotCreateLinksOrImages() throws {
        let core = try AllComputers()
        _ = try core.answer(id: "oak-server", body: String(decoding: ComputerVersionSamples.read("oak-server"), as: UTF8.self))
        _ = try core.notes(body: String(decoding: ComputerVersionSamples.notes, as: UTF8.self))
        let page = try core.pages(languages: ["en"], computers: [
            .init(id: "oak-server", name: "Oak server", main: false, reach: .connected),
        ], notesRefused: [:])
        let row = try #require(page.updates.parts.first { $0.id == "core" })
        let notes = try #require(row.notes)
        let layout = ComputerVersionLayout(width: 350, category: .large, words: .init(now: .now))
        let box = layout.releaseNotes(notes, row: row), view = box.make()
        view.frame = CGRect(origin: .zero, size: box.size)
        func texts(in view: UIView) -> [UITextView] {
            view.setNeedsLayout()
            view.layoutIfNeeded()
            return (view as? UITextView).map { [$0] } ?? view.subviews.flatMap { texts(in: $0) }
        }
        let prose = texts(in: view)
        let text = prose.compactMap(\.text).joined(separator: "\n")
        #expect(text.contains("Read the guide or run [demo](literal)."))
        #expect(text.contains("A diagram"))
        #expect(!text.contains("example.test"))
        #expect(prose.allSatisfy { $0.accessibilityLanguage == "en" && $0.dataDetectorTypes.isEmpty })
        for passage in prose {
            let value = try #require(passage.attributedText)
            value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attributes, _, _ in
                #expect(attributes[.link] == nil && attributes[.attachment] == nil)
            }
        }
    }
}
