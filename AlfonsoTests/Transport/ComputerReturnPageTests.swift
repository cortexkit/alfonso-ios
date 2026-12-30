import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A computer's page while the computer takes over from a lost one, and the list of what is left afterwards. A run with
/// `TEST_RUNNER_MOCK_RENDER_DIR` keeps the pictures.
@MainActor @Suite(.serialized)
struct ComputerReturnPageTests {
    enum Moment: String, CaseIterable, Sendable {
        case running, parts, stopped, afterwards

        var page: ComputerReturn {
            let parts: [ComputerReturn.Part] = [
                .init(id: "claustrum", name: "Credential Vault", state: "Back", isBack: true, detail: nil),
                .init(id: "entorhinal", name: "Fonsos and Projects", state: "Ready", isBack: false, detail: nil),
                .init(id: "prefrontal-core", name: "Agent Coordination", state: "Downloading", isBack: false, detail: "1.2 of 2.6 GB"),
                .init(id: "occipital", name: "Chat Views", state: "Waiting", isBack: false, detail: nil),
                .init(id: "later", name: "A part of a later version", state: nil, isBack: false, detail: nil),
            ]
            let tasks: [ComputerReturn.Task] = [
                .init(id: "todo_1", title: "Pair your phone with this computer", isDone: true, canTick: true, place: nil),
                .init(id: "todo_2", title: "Wake your 5 Fonsos", isDone: false, canTick: true, place: .fonsos),
                .init(id: "todo_3", title: "3 automations are off. Switch on those that you still need.", isDone: false, canTick: true,
                      place: .automations),
            ]
            switch self {
            case .running, .parts:
                return ComputerReturn(run: .init(heading: "Bringing back Fern Study",
                    lines: ["Downloading · 1.2 of 4.0 GB. It goes on by itself."], wayOn: nil, progress: 0.3, hasStopped: false,
                    partsLead: "You can't write in studio's chats until it's done.", parts: parts),
                    tasksTitle: "What's left to do", tasks: [], refusedTick: nil)
            case .stopped:
                return ComputerReturn(run: .init(heading: "Only part of the backup was restored",
                    lines: ["Automations needs a newer version of itself first. The rest is back.", "Fern Study has already left your account."],
                    wayOn: "You can go on with it in Alfonso on studio.", progress: nil, hasStopped: true, partsLead: nil, parts: parts),
                    tasksTitle: "What's left to do", tasks: [], refusedTick: nil)
            case .afterwards:
                return ComputerReturn(run: nil, tasksTitle: "What's left to do", tasks: tasks, refusedTick: nil)
            }
        }
    }

    private func screen(_ visit: ComputerReturnVisit, open: @escaping (TroublePlace) -> Void = { _ in }) -> ComputerScreen {
        let model = ComputersModel()
        model.update([.init(key: "studio", name: "studio", state: .answering, agentCount: 2)])
        return ComputerScreen(computerKey: "studio", model: model, attention: AttentionModel(), canRemove: { true },
                              appAttestSupported: false, comingBack: visit, openPlace: open)
    }

    private func all<V: UIView>(_ view: UIView) -> [V] { view.subviews.flatMap { (($0 as? V).map { [$0] } ?? []) + all($0) } }

    @Test(arguments: Moment.allCases, [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func everyMomentIsDrawnInFull(_ moment: Moment, category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("computer-return")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            defer { window.isHidden = true; previous?.makeKey() }
            let shown: UIViewController = if moment == .parts {
                ComputerPartsSheet(try #require(moment.page.run))
            } else {
                screen(ComputerReturnVisit(page: moment.page))
            }
            try await AppearanceProbe().show(shown, in: window)
            let labels = all(shown.view) as [UILabel]
            for label in labels where !label.isHidden && label.text?.isEmpty == false {
                let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                #expect(needed.height <= label.bounds.height + 1, "\(moment): \(label.text ?? "")")
            }
            if let folder {
                let name = "\(moment.rawValue)-\(style == .light ? "light" : "dark")-\(category == .large ? "normal" : "largest")"
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
            }
        }
    }

    @Test func aTapTicks() async throws {
        let computer = PretendRestoreComputer(.init(session: 1, reads: true, ticks: true)), page = NSObject()
        await computer.answer(.restoreRead, .success(try RestoreSamples.status("done")))
        await computer.answer(.restoreTodoSet, .success(Data("{}".utf8)))
        let visit = ComputerReturnVisit(computer: "studio", connection: computer, languages: ["en"])
        visit.appear(page)
        try #require(await WatchTestSupport.eventually { visit.page?.tasks.first?.canTick == true })
        let host = try ConnectionsPageHost(screen(visit))
        defer { host.close() }
        let title = try #require(visit.page?.tasks.first?.title)
        try host.tap(label: title)
        #expect(await WatchTestSupport.eventually { await computer.changes.map(\.params) == [#"{"done":true,"id":"todo_1"}"#] })
    }

    @Test func aTaskIsASwitchAndTheLinkOpensItsPage() throws {
        var opened: [TroublePlace] = []
        let host = try ConnectionsPageHost(screen(ComputerReturnVisit(page: Moment.afterwards.page)) { opened.append($0) })
        defer { host.close() }

        let open = try #require(host.view(label: "Wake your 5 Fonsos") as? UIControl)
        let done = try #require(host.view(label: "Pair your phone with this computer") as? UIControl)
        #expect(open.accessibilityValue == "0" && done.accessibilityValue == "1")
        #expect(open.bounds.height >= 44)

        try host.tap(label: "Open Automations")
        #expect(opened == [.automations])
        // The finished one needs no way there any more.
        #expect(host.texts().filter { $0.hasPrefix("Open ") }.allSatisfy { ["Open Fonsos", "Open Automations"].contains($0) })
    }

    @Test func theCardOpensItsPartsAndTheSheetGoesOnWithThem() async throws {
        let visit = ComputerReturnVisit(page: Moment.running.page)
        let page = screen(visit)
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        let card = try #require((host.descendants(page.view).compactMap { $0 as? UIControl })
            .first { $0.accessibilityLabel?.hasPrefix("Bringing back Fern Study") == true })
        #expect(card.accessibilityValue == "30%")
        try host.tap(label: try #require(card.accessibilityLabel))
        let sheet = try #require(page.presentedViewController as? ComputerPartsSheet)
        sheet.view.layoutIfNeeded()
        #expect((all(sheet.view) as [UILabel]).contains { $0.text == "A part of a later version" })

        visit.show(Moment.stopped.page)
        page.refresh()
        sheet.view.layoutIfNeeded()
        #expect((all(sheet.view) as [UILabel]).contains { $0.text == "Only part of the backup was restored" })
    }

    @Test func withoutAnythingToSayThePageIsAsBefore() throws {
        let with = try ConnectionsPageHost(screen(ComputerReturnVisit())), texts = with.texts()
        with.close()
        #expect(!texts.contains("What's left to do") && texts.contains { $0.hasPrefix("Connected") })
    }
}
