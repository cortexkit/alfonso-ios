import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The sheet that installs a program and the line under a sign-in, hosted in a window. With `MOCK_RENDER_DIR`
/// set, each page is also saved as a picture under `program-install/`.
@MainActor
@Suite(.serialized) struct ProgramInstallScreenTests {
    private static let canvas = CGSize(width: 393, height: 852)
    private static let looks: [(name: String, style: UIUserInterfaceStyle, category: UIContentSizeCategory)] = [
        ("light", .light, .large), ("dark", .dark, .large), ("largest-text", .light, .accessibilityExtraExtraExtraLarge),
    ]

    // MARK: The sheet

    private struct Plate {
        let name: String
        let kind: ProgramPage.Kind
        var row: [String: any Sendable] = [:]
        var refusal: String? = nil
        let title: String
        let buttons: [String]
    }

    private static let plates = [
        Plate(name: "1-asks", kind: .asks, title: "Install Claude Code on studio?", buttons: ["Install", "Not now"]),
        Plate(name: "2-runs", kind: .runs, row: ["state": "installing", "received_bytes": 84_000_000, "total_bytes": 231_000_000],
              title: "Installing Claude Code on studio…", buttons: ["Close"]),
        Plate(name: "3-ready", kind: .ready, row: ["state": "ready", "version": "2.1.401", "source": "thalamus"],
              title: "Claude Code is ready on studio", buttons: ["Done"]),
        Plate(name: "4-failed", kind: .failed, row: [
            "state": "failed", "reason_code": "checksum_mismatch", "reason": "downloaded artifact SHA-256 does not match the list"],
              title: "Claude Code couldn’t be installed on studio", buttons: ["Try again", "Close"]),
        Plate(name: "5-cant-start", kind: .cantStart, refusal: "update_required",
              title: "Claude Code couldn’t be installed on studio", buttons: ["Close"]),
        Plate(name: "6-asks-again-after-a-no", kind: .asks, refusal: "operator_declined",
              title: "Install Claude Code on studio?", buttons: ["Install", "Not now"]),
    ]

    @Test func everyPageFitsAndItsButtonsCanBeTapped() async throws {
        let output = try TestRenders.folder("program-install")
        for look in Self.looks {
            for plate in Self.plates {
                let name = "\(plate.name)-\(look.name)"
                let computer = ProgramComputer(), seconds = SecondHand()
                await computer.set(plate.row)
                let programs = ComputerPrograms(client: computer) { _ in try await seconds.sleep() }
                if let refusal = plate.refusal {
                    await programs.read()
                    await computer.answer(with: .refused(refusal))
                    await programs.install(.claudeCode)?.value
                }
                try await present(programs, look.style, look.category) { sheet, window in
                    try await readTestProgress("\(name) didn't appear") { sheet.page?.kind == plate.kind && !sheet.isBeingPresented }
                    window.layoutIfNeeded()
                    let views = Self.tree(sheet.view)
                    let texts = views.compactMap { ($0 as? UILabel)?.text }
                    #expect(texts.contains(plate.title), "\(name)")
                    for label in views.compactMap({ $0 as? UILabel }) where label.bounds.width > 0 {
                        let fit = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                        #expect(fit.height <= label.bounds.height + 2, "\(name): text doesn't fit: \(label.text ?? "")")
                    }
                    let buttons = views.compactMap { $0 as? PaperButton }
                    #expect(buttons.map(\.title) == plate.buttons, "\(name)")
                    #expect(buttons.allSatisfy { $0.bounds.height >= 44 }, "\(name)")
                    if let output { try Self.write(window, named: name, output: output) }
                    let last = try #require(buttons.last)
                    if !window.bounds.contains(last.convert(last.bounds, to: window)) {
                        sheet.scroll.scrollRectToVisible(last.convert(last.bounds, to: sheet.scroll), animated: false)
                        window.layoutIfNeeded()
                        if let output { try Self.write(window, named: "\(name)-end", output: output) }
                    }
                    let middle = last.convert(CGPoint(x: last.bounds.midX, y: last.bounds.midY), to: window)
                    #expect(window.hitTest(middle, with: nil)?.isDescendant(of: last) == true, "\(name): \(last.title) can't be reached")
                }
                #expect(programs.troubles.isEmpty, "\(name): the closed page takes its refusal along")
                #expect(await computer.installs.count == (plate.refusal == nil ? 0 : 1), "\(name): opening installs nothing")
            }
        }
    }

    @Test func thePagesFollowOnePress() async throws {
        let computer = ProgramComputer(), seconds = SecondHand()
        let programs = ComputerPrograms(client: computer) { _ in try await seconds.sleep() }
        let gate = ConnectionLatch()
        await computer.holdInstalls(gate)
        try await present(programs) { sheet, _ in
            try await readTestProgress { sheet.page?.kind == .asks }
            sheet.perform(.install)
            sheet.perform(.install)
            try await readTestProgress { Self.progress(on: sheet)?.accessibilityValue == "Waiting for studio…" }
            #expect(sheet.page?.kind == .runs)
            await gate.release()
            try await readTestProgress { Self.progress(on: sheet)?.accessibilityValue == "Starting…" && seconds.isWaiting }

            let bar = try #require(Self.progress(on: sheet))
            await computer.set(["received_bytes": 84_000_000, "total_bytes": 168_000_000])
            seconds.tick()
            try await readTestProgress { Self.progress(on: sheet)?.accessibilityValue == "84 of 168 MB" }
            #expect(Self.progress(on: sheet)?.share == 0.5)
            #expect(bar.isAccessibilityElement && bar.accessibilityTraits.contains(.updatesFrequently))
            #expect(bar.accessibilityLabel == "Installing Claude Code on studio…")

            // The size of the download gives the page a new line. The old one shows the number, too, until it's replaced.
            try await readTestProgress { Self.progress(on: sheet).map { $0 !== bar } == true }
            let counting = try #require(Self.progress(on: sheet))
            try await readTestProgress { seconds.isWaiting }
            await computer.set(["received_bytes": 126_000_000])
            seconds.tick()
            try await readTestProgress { counting.accessibilityValue == "126 of 168 MB" }
            #expect(Self.progress(on: sheet) === counting, "it counts in place, so VoiceOver keeps its place")

            try await readTestProgress { seconds.isWaiting }
            await computer.set(["received_bytes": 168_000_000])
            seconds.tick()
            try await readTestProgress { counting.accessibilityValue == "Checking…" }
            #expect(sheet.page?.kind == .runs, "not ready before the computer says so")
            try await readTestProgress { seconds.isWaiting }
            await computer.set(["state": "ready"])
            seconds.tick()
            try await readTestProgress { sheet.page?.kind == .ready }
        }
        #expect(await computer.installs == ["claude-code"])
        #expect(!seconds.isWaiting)
    }

    @Test func aClosedSheetReadsNothingMore() async throws {
        let computer = ProgramComputer(), seconds = SecondHand()
        await computer.set(["state": "installing"])
        let programs = ComputerPrograms(client: computer) { _ in try await seconds.sleep() }
        try await present(programs) { _, _ in try await readTestProgress { seconds.isWaiting } }
        try await readTestProgress { !seconds.isWaiting }
        let reads = await computer.statusReads
        for _ in 0..<50 { await Task.yield() }
        #expect(await computer.statusReads == reads)
    }

    @Test func anUnreachableComputerCanBeAskedAgain() async throws {
        let computer = ProgramComputer()
        await computer.go(away: true)
        try await present(ComputerPrograms(client: computer)) { sheet, _ in
            try await readTestProgress { sheet.page?.kind == .unreachable }
            await computer.go(away: false)
            sheet.perform(.readAgain)
            try await readTestProgress { sheet.page?.kind == .asks }
        }
        #expect(await computer.installs.isEmpty)
    }

    @Test func theTermsOpenOutsideTheApp() async throws {
        var opened: [URL] = []
        let programs = ComputerPrograms(client: ProgramComputer())
        try await present(programs, openURL: { opened.append($0) }) { sheet, _ in
            try await readTestProgress { sheet.page?.kind == .asks }
            let text = try #require(Self.tree(sheet.view).compactMap { $0 as? UITextView }.first)
            #expect(text.text.hasSuffix("Only CortexKit uses it. Anthropic’s terms apply."))
            let range = (text.text as NSString).range(of: "Anthropic’s terms")
            let link = text.attributedText.attribute(.link, at: range.location, effectiveRange: nil) as? URL
            #expect(link == ProgramWords.terms(.claudeCode)?.url)
            let action = try #require(text.accessibilityCustomActions?.first)
            #expect(action.name == "Anthropic’s terms" && action.actionHandler?(action) == true)
        }
        #expect(opened.map(\.absoluteString) == ["https://code.claude.com/docs/en/legal-and-compliance"])
    }

    // MARK: The line under a sign-in

    private func signInsPage(_ computers: [(name: String, client: ProgramComputer)], rows: [[String: Any]]) async throws -> UnifiedSignInsPage {
        let list = try JSONSerialization.data(withJSONObject: ["rows": rows])
        var sources: [UnifiedSignInsModel.Source] = []
        for (index, computer) in computers.enumerated() {
            await computer.client.serve(.connectorsList, list)
            await computer.client.serve(.connectionsOverview, Data(#"{"connections":[]}"#.utf8))
            let key = String(repeating: "0\(index + 1)", count: 32)
            sources.append(.init(computer: SignInsComputer(key: key, name: computer.name), client: computer.client))
        }
        let scope = UnifiedSignInsModel.Scope(account: "fixture-account", accountVisit: ObjectIdentifier(computers[0].client), sources: sources)
        return UnifiedSignInsPage(model: UnifiedSignInsModel { scope }, navigator: ScreenNavigator(open: { _ in }, close: {}))
    }

    private static func signIn(_ id: String, _ name: String, _ provider: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "incarnation": "one", "kind": "account", "name": name, "label": "ada@example.com", "category": "ai_models",
         "fusiform_provider_id": provider, "status": ["state": "ok"]].merging(more) { $1 }
    }

    private static let threeSignIns = [
        signIn("oauth:anthropic", "Claude", "anthropic", ["plan": ["name": "Max"]]),
        signIn("antigravity:google", "Google", "google"),
        signIn("apikey:opencode-zen", "OpenCode Zen", "opencode-zen", ["kind": "api_key", "label": "home"]),
        signIn("apikey:openai", "OpenAI", "openai", ["kind": "api_key", "label": "work"]),
    ]

    @Test func eachSignInSaysWhatItNeeds() async throws {
        let output = try TestRenders.folder("program-install")
        for look in Self.looks {
            let computer = ProgramComputer(computerID: UUID().uuidString)
            await computer.set(.antigravity, ["state": "installing", "received_bytes": 84_000_000, "total_bytes": 162_000_000])
            await computer.set(.openCode, ["state": "failed", "reason_code": "download_failed"])
            let page = try await signInsPage([("studio", computer)], rows: Self.threeSignIns)
            try await host(page, look.style, look.category) { window in
                try await readTestProgress("\(look.name): the lines didn't appear") {
                    Self.words(page).contains("Needs Claude Code, which isn’t on studio.")
                        && Self.words(page).contains("Installing Antigravity, 84 of 162 MB")
                        && Self.words(page).contains("OpenCode 2 couldn’t be installed.")
                }
                window.layoutIfNeeded()
                for label in Self.tree(page.view).compactMap({ $0 as? UILabel }) where label.bounds.width > 0 && label.numberOfLines == 0 {
                    let fit = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                    #expect(fit.height <= label.bounds.height + 2, "\(look.name): text doesn't fit: \(label.text ?? "")")
                }
                let buttons = Self.tree(page.view).compactMap { $0 as? UIButton }.filter { ["Install…", "Try again…"].contains($0.accessibilityLabel) }
                #expect(buttons.count == 2 && buttons.allSatisfy { $0.bounds.height >= 44 }, "\(look.name)")
                #expect(Self.words(page).filter { $0.contains("Needs ") }.count == 1, "a key that needs no program says nothing")
                if let output { try Self.write(window, named: "row-\(look.name)", output: output) }
            }
        }
    }

    @Test func theLineOpensTheSheetAndCountsInPlace() async throws {
        let computer = ProgramComputer(computerID: UUID().uuidString)
        let page = try await signInsPage([("studio", computer)], rows: Self.threeSignIns)
        try await host(page) { _ in
            try await readTestProgress { Self.words(page).contains("Needs Claude Code, which isn’t on studio.") }
            let button = try #require(Self.tree(page.view).compactMap { $0 as? UIButton }.first {
                $0.accessibilityLabel == "Install…" && $0.accessibilityValue?.contains("Claude Code") == true
            })
            button.sendActions(for: .touchUpInside)
            button.sendActions(for: .touchUpInside)
            let sheet = try #require(page.presentedViewController as? ProgramInstallSheet)
            #expect(await computer.installs.isEmpty, "the row's button only opens the question")
            try await readTestProgress { sheet.page?.kind == .asks && !sheet.isBeingPresented }
            sheet.perform(.install)
            try await readTestProgress { Self.words(page).contains("Installing Claude Code…") }
            await withCheckedContinuation { done in sheet.dismiss(animated: false) { done.resume() } }

            await computer.set(["received_bytes": 84_000_000, "total_bytes": 231_000_000])
            try await readTestProgress { Self.words(page).contains("Installing Claude Code, 84 of 231 MB") }
            // The sheet that just left draws the page once more.
            await WatchTestSupport.settle()
            let label = try #require(Self.tree(page.view).compactMap { $0 as? ProgramInstallingLabel }.first)
            await computer.set(["received_bytes": 100_000_000])
            try await readTestProgress { label.text == "Installing Claude Code, 100 of 231 MB" }
            #expect(label.window != nil, "the page isn't drawn again for each second")
            await computer.set(["state": "ready"])
            try await readTestProgress { !Self.words(page).contains { $0.contains("Claude Code") } }
        }
        #expect(await computer.installs == ["claude-code"])
    }

    @Test func aLineOutOfSightIsntReadEachSecond() async throws {
        let computer = ProgramComputer(computerID: UUID().uuidString)
        await computer.set(["state": "installing"])
        let others = (0..<30).map { Self.signIn("apikey:other-\($0)", "Key \($0)", "openai") }
        let page = try await signInsPage([("studio", computer)], rows: Self.threeSignIns + others)
        try await host(page) { window in
            let watch: () -> ProgramWatch? = { page.programWatches.values.first }
            try await readTestProgress { watch()?.watched == [.claudeCode] }
            page.scroll.setContentOffset(CGPoint(x: 0, y: page.scroll.contentSize.height - page.scroll.bounds.height), animated: false)
            window.layoutIfNeeded()
            #expect(watch()?.watched == [])
            page.scroll.setContentOffset(.zero, animated: false)
            window.layoutIfNeeded()
            #expect(watch()?.watched == [.claudeCode])
            let atRest = watch()
            page.viewWillDisappear(false)
            #expect(atRest?.isChecked == false, "a page that leaves the screen stops")
            page.viewWillAppear(false)
        }
    }

    @Test func eachComputerHasItsOwnLine() async throws {
        let studio = ProgramComputer(computerID: UUID().uuidString), attic = ProgramComputer(computerID: UUID().uuidString)
        await attic.set(["state": "failed", "reason_code": "disk_full"])
        let shared: [String: Any] = ["kind": "api_key", "sync": ["items": [["item_id": "one", "version": 1]]]]
        let page = try await signInsPage([("studio", studio), ("attic", attic)], rows: [Self.signIn("oauth:anthropic", "Claude", "anthropic", shared)])
        try await host(page) { _ in
            try await readTestProgress {
                Self.words(page).contains("Needs Claude Code, which isn’t on studio.")
                    && Self.words(page).contains("Claude Code couldn’t be installed on attic.")
            }
        }
    }

    @Test func aComputerThatOffersNothingHasNoLine() async throws {
        let forbidding = ProgramComputer(computerID: UUID().uuidString)
        await forbidding.refuseStatus("caller_forbidden")
        for computer in [forbidding, ProgramComputer(computerID: UUID().uuidString, offered: [])] {
            let page = try await signInsPage([("studio", computer)], rows: Self.threeSignIns)
            try await host(page) { _ in
                try await readTestProgress { Self.words(page).contains("Claude") && page.programWatches.values.first?.isChecked == true }
                #expect(!Self.words(page).contains { $0.contains("Claude Code") || $0.contains("Install") })
            }
        }
    }

    // MARK: Helpers

    private func host(_ page: UIViewController, _ style: UIUserInterfaceStyle = .light, _ category: UIContentSizeCategory = .large,
                      _ check: @MainActor (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.canvas)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        try await AppearanceProbe().show(page, in: window)
        try await check(window)
    }

    /// Presents the sheet, runs `check`, and closes it.
    private func present(_ programs: ComputerPrograms, _ style: UIUserInterfaceStyle = .light, _ category: UIContentSizeCategory = .large,
                         openURL: @escaping @MainActor (URL) -> Void = { _ in },
                         _ check: @MainActor (ProgramInstallSheet, UIWindow) async throws -> Void) async throws {
        let behind = UIViewController()
        behind.view.backgroundColor = PaperPalette.sunken
        try await host(behind, style, category) { window in
            let sheet = ProgramInstallSheet(.claudeCode, of: programs, on: "studio", openURL: openURL)
            await withCheckedContinuation { done in behind.present(sheet, animated: false) { done.resume() } }
            try await check(sheet, window)
            await withCheckedContinuation { done in sheet.dismiss(animated: false) { done.resume() } }
        }
    }

    private static func tree(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(tree) }

    private static func progress(on sheet: ProgramInstallSheet) -> ProgramProgressView? {
        tree(sheet.view).compactMap { $0 as? ProgramProgressView }.first
    }

    private static func words(_ page: UIViewController) -> [String] {
        tree(page.view).compactMap { ($0 as? UILabel)?.text }
    }

    private static func write(_ window: UIWindow, named name: String, output: URL) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try data.write(to: output.appendingPathComponent("\(name).png"), options: .atomic)
    }
}
