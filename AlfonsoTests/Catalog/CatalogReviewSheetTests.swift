import CryptoKit
import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct CatalogReviewSheetTests {
    private typealias Peer = PretendCatalog
    typealias Rules = CatalogRules
    private typealias UI = CatalogKeyUIKitFixture

    enum Review: String, CaseIterable {
        case install, update, approve

        var change: Rules.InstallChange {
            switch self { case .install: .add; case .update: .update; case .approve: .approveHere }
        }

        var key: Rules.PackageKey { self == .approve ? .init(kind: "persona", name: "@example/persona-cto") : Peer.skill }
        var latest: String { self == .update ? "2.0.0" : "1.0.0" }

        func recorded() throws -> Data {
            switch self {
            case .install: try Peer.recording("phone-prepare-skill")
            case .update: try Peer.result("prepare-update", file: "catalog-review-v2/compare.json") { _ in }
            case .approve: try Peer.result("phone-prepare", file: "catalog-review-v2/approve-here.json") { _ in }
            }
        }

        func installed() throws -> Data {
            switch self {
            case .install: return Peer.emptyInstalled
            case .approve: return try Peer.installed(0, file: "approval-here.json")
            case .update:
                // Only a version that the computer itself offers can be reviewed as an update.
                let fixture = try Peer.installed(4, file: "update-check.json")
                var result = try #require(Peer.object(fixture)["result"] as? [String: Any])
                var packages = try #require(result["packages"] as? [[String: Any]])
                let offered = try #require(packages.firstIndex { $0["name"] as? String == "@cortexkit/maintained" })
                packages[offered]["name"] = key.name
                result["packages"] = packages
                return catalogData(["result": result])
            }
        }
    }

    private func started(_ key: Rules.PackageKey, _ listing: Data, reply: Data, installed: Data,
                         language: String = "en", requests: CatalogRequestStore? = nil,
                         supplement: @escaping @Sendable (Rules.Ask) async -> Rules.ReadEnd = { _ in .noAnswer },
                         script: (inout Peer.Script, Peer) -> Void = { _, _ in }) async throws -> (Peer, CatalogDriver) {
        let hands = try Peer(fetch: { _ in .answer(status: 200, body: listing) }, read: { ask, _ in
            switch ask.operation {
            case .installed: .answer(body: installed)
            case .reviewPrepare, .reviewGet: .answer(body: reply)
            default: await supplement(ask)
            }
        })
        hands.arrange { script(&$0, hands) }
        let driver = hands.driver(computers: [Peer.place(.init())], requests: requests, language: language)
        driver.know(.init(fonsos: [Peer.ada: "Ada, who looks after the mail for the whole team"]))
        driver.appears()
        driver.opens(key)
        func tap() -> Rules.Tap? {
            guard case let .page(page) = driver.package(key) else { return nil }
            // An approval stands with the computer that waits for it.
            guard case let .review(_, tap) = page.button else { return page.computers.lazy.compactMap(\.tap).first }
            return tap
        }
        try await readTestProgress("The package did not offer a review") { tap() != nil }
        driver.review(key, try #require(tap()))
        try await readTestProgress("The sheet did not receive the review") { driver.review != nil && driver.sheet?.reviewID != nil }
        hands.clock.turn(by: max(0, try #require(driver.sheet).yesReadyAt - driver.clockNow))
        return (hands, driver)
    }

    private func started(_ review: Review, language: String = "en", requests: CatalogRequestStore? = nil,
                         supplement: @escaping @Sendable (Rules.Ask) async -> Rules.ReadEnd = { _ in .noAnswer },
                         script: (inout Peer.Script, Peer) -> Void = { _, _ in }) async throws -> (Peer, CatalogDriver) {
        let row = catalogRow(kind: review.key.kind, name: review.key.name).merging(["latest_version": review.latest]) { $1 }
        return try await started(review.key, catalogPage(rows: [row]), reply: review.recorded(), installed: review.installed(),
                                 language: language, requests: requests, supplement: supplement, script: script)
    }

    @Test(arguments: Review.allCases, ["light", "dark", "large-tr"])
    func bothTabsOfEachReviewFitWithoutCutText(_ review: Review, _ appearance: String) async throws {
        let (_, driver) = try await started(review, language: appearance == "large-tr" ? "tr" : "en")
        defer { driver.stop() }
        #expect(driver.sheet?.change == review.change)
        if appearance == "large-tr" { #expect(driver.review?.tabs.map(\.language) == ["tr", "tr"]) }
        try await hosted(driver, appearance: appearance) { window, _, page in
            let tabs = try tabs(in: page)
            try #require(tabs.buttons.count == 2)
            for (index, tab) in tabs.buttons.enumerated() {
                tab.sendActions(for: .touchUpInside)
                window.layoutIfNeeded()
                #expect(tab.accessibilityTraits.contains(.selected))
                #expect(tabs.buttons[1 - index].accessibilityTraits.contains(.selected) == false)
                try checkAndCapture(window, "\(review.rawValue)-\(appearance)-tab-\(index + 1)")
            }
        }
    }

    @Test func theEndOfWhatTheTicksAllowOnlyCountsOnTheFirstTab() async throws {
        let (hands, driver) = try await started(Peer.mail, Peer.listing(Peer.mail, title: "Mail"), reply: Peer.mailReview(),
            installed: Peer.emptyInstalled, supplement: { ask in
                guard ask.operation == .reviewPickedGrants, let body = try? Peer.mailGrants(ask) else { return .noAnswer }
                return .answer(body: body)
            }, script: { script, hands in
                script.signingHere = .ready(signer: .init(key: hands.key.publicKey.x963Representation, pairing: nil, session: nil))
            })
        defer { driver.stop() }
        let option = try #require(driver.review?.choices.first?.options.first { $0.id == Peer.ada })
        try await hosted(driver, appearance: "large") { window, _, page in
            let tabs = try tabs(in: page)
            tabs.buttons[1].sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
            driver.choose(option.id, in: option.list, on: true, version: option.version)
            try await readTestProgress { hands.clock.isWaitedFor(within: 1_000) }
            hands.clock.turn(by: 1_000)
            try await readTestProgress("The permission rows were not issued") { driver.sheet?.rows != nil }
            let scroll = try scroll(in: page)
            scrollToBottom(scroll, in: window)
            #expect(driver.sheet?.rows?.wasRead == false)
            #expect(driver.sheet?.canSayYes == false)
            // The button's words can change a moment before the page draws them.
            try await readTestProgress("Yes can be pressed too early") {
                guard let sheet = driver.sheet, let yes = sheet.yes else { return false }
                return UI.mountedControl(yesLabel(yes, in: sheet), in: page)?.isEnabled == false
            }

            tabs.buttons[0].sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
            #expect(scroll.contentSize.height > scroll.bounds.height)
            try await readTestProgress("Yes can be pressed too early on the first tab") {
                guard let sheet = driver.sheet, let yes = sheet.yes else { return false }
                return UI.mountedControl(yesLabel(yes, in: sheet), in: page)?.isEnabled == false
            }
            #expect(driver.sheet?.rows?.wasRead == false)
            // On a slow machine the page can still be on its way in, or grow once more. Whoever reads goes on scrolling then.
            try await readTestProgress("The end of the permissions was not noticed") {
                let bottom = max(0, scroll.contentSize.height - scroll.bounds.height)
                for offset in stride(from: CGFloat(0), through: bottom, by: max(1, scroll.bounds.height / 3)) where driver.sheet?.rows?.wasRead == false {
                    scroll.setContentOffset(.init(x: 0, y: offset), animated: false)
                    window.layoutIfNeeded()
                }
                if driver.sheet?.rows?.wasRead == false { scrollToBottom(scroll, in: window) }
                return driver.sheet?.rows?.wasRead == true
            }
            // A button that only just came under the finger waits a moment.
            hands.clock.turn(by: max(0, try #require(driver.sheet).yesReadyAt - driver.clockNow))
            try await readTestProgress("The permission end did not wake up Yes") {
                guard let sheet = driver.sheet, let yes = sheet.yes else { return false }
                return UI.mountedControl(yesLabel(yes, in: sheet), in: page)?.isEnabled == true
            }
            #expect(driver.sheet?.rows?.wasRead == true)
            try checkAndCapture(window, "permission-end")
        }
    }

    @Test func aReviewButtonCannotDispatchFromBehindAnotherPage() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let requests = CatalogRequestStore(folder: folder)
        let (hands, driver) = try await started(.install, requests: requests)
        defer { driver.stop() }
        try await hosted(driver) { _, sheet, page in
            let button = try yes(driver, in: page)
            try #require(button.isEnabled)
            let cover = UIViewController()
            sheet.show(cover)
            try await readTestProgress { sheet.topViewController === cover && sheet.transitionCoordinator == nil }
            let before = driver.sheet
            button.sendActions(for: .touchUpInside)
            #expect(driver.sheet == before)
            #expect(try requests.found().isEmpty)
            #expect(hands.did.calls.isEmpty && hands.did.signatures.isEmpty)
        }
    }

    @Test func losingTheReviewDismissesItsSheetButAnInstallationAlreadySentGoesOn() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let end = CatalogKeyGate<Rules.CallEnd>()
        let returned = try Peer.recording("phone-status-by-review")
        let (hands, driver) = try await started(.install, requests: .init(folder: folder), supplement: { ask in
            ask.operation == .reviewStatus ? .answer(body: returned) : .noAnswer
        }, script: { script, _ in script.callAnswer = { _ in await end.wait() } })
        defer { driver.stop(); Task { await end.finish(.notKnown) } }
        try await hosted(driver) { _, sheet, page in
            try yes(driver, in: page).sendActions(for: .touchUpInside)
            try await readTestProgress("The apply did not leave") { await end.didStart }
            driver.closeReview()
            try await readTestProgress("The closed review still owns a presented sheet") { sheet.presentingViewController == nil }
            #expect(driver.underWay(Peer.skill).first?.isInstalling == true)
            await end.finish(.notKnown)
            try await readTestProgress("The request was not checked after the sheet closed") {
                hands.did.reads.contains { $0.ask.operation == .reviewStatus }
            }
            #expect(hands.did.calls.count == 1)
        }
    }

    @Test func programIncludesAllItsLinesAndBackReturnsToTheSamePlaceInTheReview() async throws {
        let key = Rules.PackageKey(kind: "flow", name: "@example/flow-board-tidy")
        let lines = (0..<450).map { "// private program \(String(format: "%03d", $0)) \(String(repeating: "x", count: 60))" }
        let program = lines.joined(separator: "\n"), bytes = Data(program.utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let reply = try Peer.result("phone-install-with-picks", file: "catalog-review-v2/sections.json") { body in
            var sources = try #require(body["sources"] as? [[String: Any]])
            sources[0]["bytes"] = bytes.count
            sources[0]["sha256"] = digest
            body["sources"] = sources
            var sections = try #require(body["sections"] as? [[String: Any]])
            var facts = try #require(sections[0]["facts"] as? [[String: Any]])
            var flow = try #require(facts[0]["flow"] as? [String: Any])
            var source = try #require(flow["source"] as? [String: Any])
            source["bytes"] = bytes.count
            source["sha256"] = digest
            flow["source"] = source
            facts[0]["flow"] = flow
            sections[0]["facts"] = facts
            body["sections"] = sections
        }
        let (hands, driver) = try await started(key, Peer.listing(key, title: "Board tidy"), reply: reply, installed: Peer.emptyInstalled,
            supplement: { ask in
                guard ask.operation == .reviewSource, let params = try? Peer.object(Data(ask.params.utf8)),
                      let offset = params["offset"] as? Int, bytes.indices.contains(offset) else { return .noAnswer }
                let part = bytes[offset..<min(offset + 16_384, bytes.count)]
                return .answer(body: catalogData(["result": ["bytes": part.base64EncodedString(), "expires_at_ms": 600100,
                    "language": "javascript", "offset": offset, "sha256": digest, "total": bytes.count]]))
            })
        defer { driver.stop() }
        let title = try #require(driver.review?.packages.first?.flow?.source)
        try await hosted(driver) { window, sheet, page in
            let (textPage, offset) = try await openText(title, over: page, in: sheet, window: window)
            try await readTestProgress("The program's last line did not reach the text view") {
                UI.descendants(textPage.view).compactMap { $0 as? UITextView }.contains { $0.text.contains(lines[449]) }
            }
            let drawn = try #require(UI.descendants(textPage.view).compactMap { $0 as? UITextView }.first)
            #expect(drawn.text.components(separatedBy: "\n") == lines)
            let reads = hands.did.reads.filter { $0.ask.operation == .reviewSource }
            #expect(try reads.map { try Peer.object(Data($0.ask.params.utf8))["offset"] as? Int } == [0, 16_384, 32_768])
            try checkAndCapture(window, "program")
            try await back(to: page, in: sheet, offset: offset)
            #expect(driver.sheet?.key == key && driver.sheet?.textID == nil)
        }
    }

    @Test func comparisonOpensOverAnUpdateAndBackKeepsItsTabAndScroll() async throws {
        let reply = try Peer.recording("compare", file: "catalog-review-v2/compare.json")
        let (hands, driver) = try await started(.update, supplement: { ask in
            ask.operation == .reviewCompare ? .answer(body: reply) : .noAnswer
        })
        defer { driver.stop() }
        let title = try #require(driver.review?.packages.first?.compare?.words)
        try await hosted(driver) { window, sheet, page in
            let (textPage, offset) = try await openText(title, over: page, in: sheet, window: window)
            // The path and the lines can be selected, so they aren't labels.
            @MainActor func selectable() -> [String] { UI.descendants(textPage.view).compactMap { ($0 as? UITextView)?.text } }
            try await readTestProgress("The comparison file did not arrive") { selectable().contains("ck.json") }
            #expect(selectable().contains { $0.contains("--- a/ck.json") && $0.contains("+++ b/ck.json") })
            #expect(hands.did.reads.filter { $0.ask.operation == .reviewCompare }.count == 1)
            try checkAndCapture(window, "comparison")
            try await back(to: page, in: sheet, offset: offset)
            #expect(driver.sheet?.change == .update && driver.sheet?.textID == nil)
        }
    }

    @Test func theMissingKeyNamesItsPackageAndOnlySavesToTheReviewsComputerAndReference() async throws {
        let description = Data(#"{"providers":{"openai":{"display_name":"Invented provider","mode":"key","connected":false},"github":{"display_name":"Invented provider","mode":"browser","connected":false}}}"#.utf8)
        let fixture = try await UI.open(twoFlows: true, describe: description)
        try await fixture.host { _, sheet, review in
            let facts = try #require(fixture.driver.needs())
            let need = try #require(facts.signIns.first { $0.provider == "openai" })
            let page = try await UI.openChild(in: sheet, from: review)
            let save = page.saveForTesting
            #expect(save.route.computerID == facts.computer)
            #expect(save.route.client as? UI.Computer === fixture.client)
            #expect(save.need.connectRef == need.reference)
            let drawn = UI.text(in: page)
            #expect(drawn.contains("Provider ID: openai"))
            #expect(!drawn.contains("Provider ID: github"))
            try #require(!save.origins.isEmpty)
            let text = CatalogText(layout: .init(width: 350, category: .large, scale: 3))
            let origins = need.packages.compactMap { key in fixture.driver.review?.packages.first { $0.key.name == key.name }.map { text.string($0.title) } }
            #expect(!origins.isEmpty && origins == save.origins)
            #expect(drawn.contains(origins.joined(separator: ", ")))
            let field = try UI.field("API key", in: page)
            field.text = "invented key"
            field.sendActions(for: .editingChanged)
            try UI.control("Save, then verify it’s you", in: page).sendActions(for: .touchUpInside)
            try await readTestProgress("The key did not reach the review's computer") { await fixture.client.count(.deposit) == 1 }
            #expect(await fixture.client.depositedReferences == [save.need.connectRef])
            #expect(await fixture.client.count(.install) == 0)
            fixture.driver.closeReview()
            try await readTestProgress("The key form outlived its review") { sheet.presentingViewController == nil && page.viewIfLoaded?.window == nil }
        }
    }

    private func openText(_ title: SharedSentence, over review: CatalogReviewPage, in sheet: CatalogReviewSheet, window: UIWindow) async throws
        -> (CatalogTextPage, CGFloat) {
        try tabs(in: review).buttons[1].sendActions(for: .touchUpInside)
        window.layoutIfNeeded()
        let body = try scroll(in: review)
        let label = CauseText().string(title)
        let button = try UI.control(label, in: review)
        let rect = button.convert(button.bounds, to: body)
        body.scrollRectToVisible(rect, animated: false)
        window.layoutIfNeeded()
        let offset = body.contentOffset.y
        button.sendActions(for: .touchUpInside)
        try await readTestProgress("The text page did not open over the review") {
            sheet.topViewController is CatalogTextPage && sheet.transitionCoordinator == nil
        }
        #expect(sheet.viewControllers.first === review)
        return (try #require(sheet.topViewController as? CatalogTextPage), offset)
    }

    private func back(to page: CatalogReviewPage, in sheet: CatalogReviewSheet, offset: CGFloat) async throws {
        try #require(sheet.topViewController?.accessibilityPerformEscape() == true)
        try await readTestProgress("The review did not return after Back") { sheet.topViewController === page && sheet.transitionCoordinator == nil }
        #expect(try tabs(in: page).buttons[1].accessibilityTraits.contains(.selected))
        #expect(try abs(scroll(in: page).contentOffset.y - offset) < 1)
    }

    private func hosted(_ driver: CatalogDriver, appearance: String = "light",
                        check: @MainActor (UIWindow, CatalogReviewSheet, CatalogReviewPage) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let category: UIContentSizeCategory = appearance.hasPrefix("large") ? .accessibilityExtraExtraExtraLarge : .large
        try await AppearanceProbe.withWindow(in: scene, style: appearance == "dark" ? .dark : .light, category: category,
                                             make: { UIViewController() }) { window, presenter in
            let sheet = CatalogReviewSheet(driver: driver, ownerCheck: { .faceID })
            await withCheckedContinuation { wait in presenter.present(sheet, animated: false) { wait.resume() } }
            let page = try #require(sheet.topViewController as? CatalogReviewPage)
            try await readTestProgress("The review sheet did not mount") {
                page.viewIfLoaded?.window === window && sheet.transitionCoordinator == nil && UI.descendants(page.view).contains { $0 is PaperTabs }
            }
            try await check(window, sheet, page)
        }
    }

    private func tabs(in page: UIViewController) throws -> PaperTabs {
        try #require(UI.descendants(page.view).compactMap { $0 as? PaperTabs }.first)
    }

    private func scroll(in page: UIViewController) throws -> UIScrollView {
        try #require(UI.descendants(page.view).compactMap { $0 as? UIScrollView }.first)
    }

    private func scrollToBottom(_ scroll: UIScrollView, in window: UIWindow) {
        let bottom = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        scroll.setContentOffset(.init(x: 0, y: bottom), animated: false)
        window.layoutIfNeeded()
    }

    private func yes(_ driver: CatalogDriver, in page: UIViewController) throws -> UIControl {
        let sheet = try #require(driver.sheet)
        return try UI.control(yesLabel(#require(sheet.yes), in: sheet), in: page)
    }

    private func yesLabel(_ yes: CatalogRules.Yes, in sheet: CatalogRules.Sheet) -> String {
        let title = CauseText().string(yes.button)
        return yes.isVerifying || sheet.rows == nil ? title : VerificationWords.after(title)
    }

    private func checkAndCapture(_ window: UIWindow, _ name: String) throws {
        let cuts = UIKitComparison.truncations(in: window)
        #expect(cuts.isEmpty, "\(name): \(cuts.map(\.description))")
        if let folder = try TestRenders.folder("catalog-576") {
            try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }
}
