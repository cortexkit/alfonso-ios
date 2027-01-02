import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Draws the sheet that updates several computers, in each of its states, for review beside the approved picture.
@MainActor @Suite(.serialized)
struct UpdateSheetRenderTests {
    @Test(arguments: ["en", "tr"], [false, true]) func drawsTheTicksTheRoundAndItsQuestion(_ language: String, _ isLarge: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("update-sheet")
        try await withTemporaryFolder { temporary in
            let rig = try UpdateRoundRig(temporary.appendingPathComponent("several"), languages: [language])
            let round = try await rig.opened(), clock = rig.clock.sending
            let window = UIWindow(windowScene: scene)
            window.frame = scene.screen.bounds
            window.overrideUserInterfaceStyle = isLarge ? .dark : .light
            window.traitOverrides.preferredContentSizeCategory = isLarge ? .accessibilityExtraLarge : .large
            defer { window.isHidden = true; window.rootViewController = nil }
            let page = ComputerUpdatesPage(versions: rig.driver, close: {}, clock: MenuPageClock(now: { clock.real() }))
            window.rootViewController = page
            window.makeKeyAndVisible()
            try #require(await WatchTestSupport.stands(window))

            @MainActor func capture(_ name: String) async throws {
                try #require(await WatchTestSupport.stands(window))
                window.layoutIfNeeded()
                let picture = try UIKitComparison.capture(window)
                #expect(!picture.png.isEmpty)
                guard let folder else { return }
                let full = "\(name)-\(language)-\(isLarge ? "dark-large" : "light")"
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(picture.png, named: full)
                try picture.writeAccessibility(to: folder, named: full)
            }

            round.close()
            page.refresh()
            try await capture("1-button")
            round.open()
            let sheet = ComputerUpdateSheet(round: round, check: { .faceID }, now: { clock.real() })
            page.present(sheet, animated: false)
            try await capture("2-ticks")
            round.toggle(rig.oak.key)
            try await capture("3-one-tick")
            round.toggle(rig.oak.key)
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            try await capture("4-under-way")
            rig.report(off: [rig.birch.key])
            try #require(await rig.turns(by: 30_000) { if case .askToGoOn? = round.stand?.next { true } else { false } })
            try await capture("5-question")
            round.goOn(try #require(round.stand))
            try #require(await rig.turns { await rig.oak.starts == 1 })
            await rig.oak.finish()
            try #require(await rig.turns { round.stand?.lines.last?.state == .updated })
            try await capture("6-done-without-one")
            sheet.dismiss(animated: false)
            page.refresh()
            try await capture("7-round-on-the-page")

            // Most people have one computer.
            let alone = try UpdateRoundRig(temporary.appendingPathComponent("one"), languages: [language], onlyBirch: true)
            let only = try await alone.opened()
            only.close()
            let itsPage = ComputerUpdatesPage(versions: alone.driver, close: {}, clock: MenuPageClock(now: { alone.clock.sending.real() }))
            window.rootViewController = itsPage
            try await capture("8-one-computer")
            only.open()
            itsPage.present(ComputerUpdateSheet(round: only, check: { .faceID }, now: { alone.clock.sending.real() }), animated: false)
            try await capture("9-one-computer-ticked")

            // One of them asks its person first whether this phone may update it.
            let asking = try UpdateRoundRig(temporary.appendingPathComponent("asks"), languages: [language], counts: [UpdatableComputer.birch: .asksFirst])
            await asking.birch.asksFirst()
            let asked = try await asking.opened()
            try #require(await asking.turns { asked.window?.rows.first?.asksFirst != nil })
            let under = ComputerUpdatesPage(versions: asking.driver, close: {}, clock: MenuPageClock(now: { asking.clock.sending.real() }))
            window.rootViewController = under
            under.present(ComputerUpdateSheet(round: asked, check: { .faceID }, now: { asking.clock.sending.real() }), animated: false)
            try await capture("10-asks-first")
            asked.confirm(try #require(asked.window))
            try #require(await asking.turns { asked.stand?.lines.map(\.state) == [.allowThere, .working] })
            try await capture("11-allow-there")

            // The person lets only the one that is being updated finish.
            let stopping = try UpdateRoundRig(temporary.appendingPathComponent("stops"), languages: [language])
            let stopped = try await stopping.opened()
            let below = ComputerUpdatesPage(versions: stopping.driver, close: {}, clock: MenuPageClock(now: { stopping.clock.sending.real() }))
            window.rootViewController = below
            below.present(ComputerUpdateSheet(round: stopped, check: { .faceID }, now: { stopping.clock.sending.real() }), animated: false)
            stopped.confirm(try #require(stopped.window))
            try #require(await stopping.turns { stopped.stand?.stop != nil && stopped.stand?.lines.first?.state == .working })
            try await capture("12-can-stop")
            stopped.stopAfter(try #require(stopped.stand))
            try await capture("13-stops-after")
        }
    }
}
