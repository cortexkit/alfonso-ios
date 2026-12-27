import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct SandboxEscapeCardRenderTests {
    typealias F = SandboxEscapeSamples

    @Test func codeUsesALeftToRightOverrideAndUnderlinesNonASCII() throws {
        let raw = "א > ב https://exаmple.test ‘x’"
        let source = SandboxEscapeCodeText.attributed(.init(raw))
        #expect(source.string == raw)
        let paragraph = try #require(source.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.baseWritingDirection == .leftToRight)
        let writing = try #require(source.attribute(.writingDirection, at: 0, effectiveRange: nil) as? [NSNumber])
        #expect(writing == [NSNumber(value: NSWritingDirectionFormatType.override.rawValue)])
        for scalar in ["א", "ב", "а", "‘", "’"] {
            let index = (raw as NSString).range(of: scalar).location
            #expect(source.attribute(.underlineStyle, at: index, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        }
    }

    @Test func aNonfiniteWidthNeverReachesNativeLayout() {
        for width in [CGFloat.infinity, .nan] {
            #expect(SandboxEscapeCodeText.proposedSize(width: width) { _ in
                Issue.record("A non-finite width reached native measurement")
                return 0
            } == nil)
        }
    }

    @Test func theCardStylesDeclineAsPrimaryAndExplainsAnUnreadableBody() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Elicitations/SandboxEscapeCardView.swift"), encoding: .utf8)
        #expect(source.contains("kind: choice == .decline ? .primary : .secondary"))
        #expect(source.contains("The phone can't read this request."))
    }

    @Test func servedCardDrawsTheSandboxLevelInLowercase() async throws {
        let client = ScriptedConsentClient()
        await client.setGet(try F.reply("phone-get"))
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let warning = "Runs outside the standard sandbox, with full access to your logins and files."
        #expect(record.prompt == warning)

        let (window, _, restore) = try await present(store: store, record: record)
        defer { restore() }
        #expect(UIKitComparison.accessibility(in: window).contains { $0.label == warning })
    }

    /// Code Tools couldn't read the whole command. The computer's sentence about it stands between the command and its folder.
    @Test func aPartlyReadCommandSaysSoRightUnderIt() async throws {
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/sandbox-escape-v1.4-pretag/partly-read.json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sample)) as? [String: [String: Any]])
        let client = ScriptedConsentClient()
        await client.setGet(try F.decode(#require(cases["phone-get"])))
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let (window, _, restore) = try await present(store: store, record: record)
        defer { restore() }
        let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
        let note = try #require(labels.firstIndex(of: "AFT couldn't read every part of this command, so it may use files that aren't shown here."))
        let command = try #require(labels.firstIndex { $0.hasPrefix("2: ") })
        let folder = try #require(labels.firstIndex { $0.hasPrefix(SandboxEscapeCard.folderLabel) })
        #expect(command < note && note < folder)
        #expect(record.sandboxEscape?.isFaithful == true)
    }

    @Test func voiceOverReadsFolderAndShellBeforeRunOnce() async throws {
        for marked in [false, true] {
            var wire = try F.pending()
            if marked {
                var body = try #require(wire["sandboxEscape"] as? [String: Any])
                body["cwd"] = "/example/orchard\u{202E}"
                body["shell"] = "/example/bin/\u{200B}sh"
                wire["sandboxEscape"] = body
            }
            let client = ScriptedConsentClient()
            await client.setGet(ConsentFixture.data(wire))
            let store = ElicitationStore(clients: [client], now: { F.now })
            let record = try #require(await store.loadRecord(id: "el_1"))
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.rootViewController = ElicitationScreen(elicitationID: record.id, store: store, clock: { F.now })
            window.makeKeyAndVisible()
            defer { window.isHidden = true; previous?.makeKey() }
            try await Task.sleep(for: .milliseconds(150))
            window.layoutIfNeeded()

            let values = textViews(in: window).suffix(2)
            #expect(values.count == 2 && values.allSatisfy(\.isAccessibilityElement))
            let elements = UIKitComparison.accessibility(in: window)
            let folder = try #require(elements.firstIndex { $0.label == "Folder" })
            let shell = try #require(elements.firstIndex { $0.label == "Shell" })
            try #require(folder + 1 < shell && shell + 1 < elements.count)
            #expect(elements[folder + 1].value == (marked ? "/example/orchard⟨U+202E⟩" : "/example/orchard"))
            #expect(elements[shell + 1].value == (marked ? "/example/bin/⟨U+200B⟩sh" : "/example/bin/sh"))
            if !marked {
                let run = try #require(elements.firstIndex { $0.label == runOnceLabel })
                #expect(shell + 1 < run)
            }
        }
    }

    @Test func wrapAtARealSpaceDoesNotLoseItsColumn() async throws {
        let width = SandboxEscapeCodeText.columnWidth * 4 + 0.01
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 200)
        let controller = UIViewController()
        var y: CGFloat = 0
        for (raw, rowWidth, allowsTab) in [("abc de", width, false), ("abcd e", width, false), ("x\\ ", width, false),
             ("abc\tz", width * 4, true), ("abc\u{FE0F}z", SandboxEscapeCodeText.columnWidth * 10 + 0.01, false)] {
            let view = SandboxEscapeCodeText(text: .init(raw, allowsTab: allowsTab))
            let size = view.sizeThatFits(CGSize(width: rowWidth, height: .greatestFiniteMagnitude))
            view.frame = CGRect(origin: CGPoint(x: 0, y: y), size: size)
            controller.view.addSubview(view)
            y += size.height
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))
        window.layoutIfNeeded()
        let views = textViews(in: window)
        #expect(views.map(\.text) == ["abc·\nde", "abcd\n·e", "x\\·", "abc→    z", "abc\n⟨U+FE0F⟩z"])
        let first = try #require(views.first)
        #expect(first.bounds.height >= SandboxEscapeCodeText.font.lineHeight * 2)
    }

    @Test func cardStatesAt402PointsInLightAndDark() async throws {
        for name in ["normal", "worker-background", "decline-only", "expired", "stored-order", "lookalikes", "whitespace", "variation-selector"] {
            var wire = try name == "normal" ? F.pending(in: "development", name: "desktop-get") : F.pending()
            var request = try #require(wire["sandboxEscape"] as? [String: Any])
            switch name {
            case "normal":
                request["command"] = "printf '%s\\n' 'Garden inventory'"
                request["background"] = false
            case "worker-background":
                request["command"] = "  printf '%s\\n' 'Garden inventory: "
                    + "apples-pears-plums-apricots-cherries-peaches-quinces-figs-mulberries-persimmons'  "
                    + "\n\tprintf '%s\\n' 'Totals for the example folder'\n\n\tprintf '%s\\n' 'End of example'  "
            case "decline-only":
                request["command"] = F.command.replacingOccurrences(of: "Garden inventory", with: "Garden\u{200B} inventory")
                request["cwd"] = "/example/orchard\u{202E}"
                request["reason"] = "Show the inventory\u{2028}report in the example folder."
            case "expired":
                wire["state"] = "expired"
                request["background"] = false
            case "stored-order":
                request["command"] = "printf '%s\\n' 'שלום > עולם (א)'"
                request["background"] = false
            case "lookalikes":
                request["command"] = "printf '%s\\n' ‘https://exаmple.test’"
                request["background"] = false
            case "whitespace":
                let codeWidth = 402 - 2 * 18 - 2 * 14 - ceil(SandboxEscapeCodeText.columnWidth) - 12
                let wrapColumn = Int(codeWidth / SandboxEscapeCodeText.columnWidth)
                request["command"] = "printf 'example' \\ \n\tprintf 'tabbed'\n"
                    + String(repeating: "x", count: wrapColumn - 1) + " at the wrap edge"
                request["background"] = false
            case "variation-selector":
                request["command"] = "printf '%s\\n' 'Garden\u{FE0F} inventory'"
                request["background"] = false
            default: break
            }
            wire["sandboxEscape"] = request
            let record = try ElicitationRecord(wire: wire)
            let client = ScriptedConsentClient()
            await client.setGet(ConsentFixture.data(wire))
            let now = name == "expired" ? F.now.addingTimeInterval(600) : F.now
            let store = ElicitationStore(clients: [client], now: { now })
            _ = await store.loadRecord(id: record.id)
            let directory = AgentCreatureDirectory()
            directory.update([.init(agentID: "agent-lark", name: "Lark", harness: "sample", session: "sample",
                                    creature: UIImage(systemName: "bird.fill"))])
            for style in [UIUserInterfaceStyle.light, .dark] {
                let screen = ElicitationScreen(elicitationID: record.id, store: store, directory: directory, clock: { now })
                try await draw(screen, name: name, style: style, record: record)
            }
        }
    }

    @Test func unverifiedRunOnceFailureAt402PointsInLightAndDark() async throws {
        let client = try F.unverifiedRunOnceClient()
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        await store.answerSandboxEscape(.runOnce, on: record) { _ in true }
        let reloaded = try #require(store.records[record.id])

        for canProve in [true, false] {
            let name = canProve ? "proof-available" : "proof-unavailable"
            for style in [UIUserInterfaceStyle.light, .dark] {
                let card = SandboxEscapeCardView(store: store, record: reloaded, clock: { F.now }, computerName: "Orchard",
                    appAttestSupported: canProve, loadPhoneFingerprint: { F.proofExampleFingerprint })
                let controller = ApprovalCardTestHost(card, asker: AskAsker(
                    title: SandboxEscapeCard.headerAgentLine(reloaded.subject), creature: nil, tint: .neutral))
                try await draw(controller, name: name, style: style, record: reloaded, height: 1_000)
            }
        }
    }

    /// Full-screen light pictures of the card at each answer stage, on the
    /// simulator's own screen size, for drawing another app's copy of the card
    /// beside them. Files are written only when MOCK_RENDER_DIR names a folder.
    /// The test also checks that each stage shows the card's own wording.
    @Test func phonePicturesOfEachAnswerStage() async throws {
        let client = try F.unverifiedRunOnceClient()
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let pending = try #require(record.sandboxEscape)

        let rest = try await picture("1-at-rest", store: store, record: record)
        #expect(rest.contains("Lark asks") && rest.contains("A worker asked."))
        #expect(rest.contains(SandboxEscapeCard.title) && rest.contains(pending.warning))
        #expect(rest.contains(runOnceLabel) && rest.contains("Don't run"))
        #expect(!rest.contains(SandboxEscapeCard.lookalikeWarning))

        // A Cyrillic "а" in the second line is drawn underlined, so the
        // lookalike warning shows. The zero-width space in the first line is
        // drawn as a marker, which leaves the card unable to show the command
        // faithfully, so only the decline choice is offered.
        var marked = try F.pending()
        var request = try #require(marked["sandboxEscape"] as? [String: Any])
        request["command"] = "printf '%s\\n' 'Garden\u{200B} inventory'\nprintf '%s\\n' 'https://ex\u{0430}mple.test/orchard'"
        marked["sandboxEscape"] = request
        let markedClient = ScriptedConsentClient()
        await markedClient.setGet(ConsentFixture.data(marked))
        let markedStore = ElicitationStore(clients: [markedClient], now: { F.now })
        let markedRecord = try #require(await markedStore.loadRecord(id: "el_1"))
        let warned = try await picture("2-lookalike-warning", store: markedStore, record: markedRecord)
        #expect(warned.contains(SandboxEscapeCard.lookalikeWarning) && warned.contains(SandboxEscapeCard.cannotShow))
        #expect(warned.contains("Don't run") && !warned.contains(runOnceLabel))
        // With Run once gone, the note doesn't ask the person to check the
        // characters before tapping it.
        #expect(warned.contains("Underlined characters can look like other characters."))
        #expect(!warned.contains { $0.contains("Check them before you tap Run once") })

        // The same Cyrillic "а" without the zero-width space leaves the command
        // readable, so Run once stays and the note keeps its second sentence.
        var readable = try F.pending()
        var readableRequest = try #require(readable["sandboxEscape"] as? [String: Any])
        readableRequest["command"] = "printf '%s\\n' 'https://ex\u{0430}mple.test/orchard'"
        readable["sandboxEscape"] = readableRequest
        let readableClient = ScriptedConsentClient()
        await readableClient.setGet(ConsentFixture.data(readable))
        let readableStore = ElicitationStore(clients: [readableClient], now: { F.now })
        let readableRecord = try #require(await readableStore.loadRecord(id: "el_1"))
        let offered = try await picture("2b-lookalike-with-run-once", store: readableStore, record: readableRecord)
        #expect(offered.contains(runOnceLabel) && offered.contains("Don't run"))
        #expect(offered.contains(SandboxEscapeCard.lookalikeNote(runOnceOffered: true)))
        #expect(SandboxEscapeCard.lookalikeNote(runOnceOffered: true)
            == "Underlined characters can look like other characters. Check them before you tap Run once.")

        // The person has set that a tap is enough: a second one confirms, without Face ID.
        var everyday = try F.pending()
        everyday["requirePresence"] = false
        let everydayClient = ScriptedConsentClient()
        await everydayClient.setGet(ConsentFixture.data(everyday))
        let everydayStore = ElicitationStore(clients: [everydayClient], now: { F.now })
        let everydayRecord = try #require(await everydayStore.loadRecord(id: "el_1"))
        everydayStore.armSandboxEscapeRunOnce(on: everydayRecord)
        let armed = try await picture("2c-tap-again", store: everydayStore, record: everydayRecord)
        #expect(armed.contains(SandboxEscapeCard.runOnceHint) && armed.contains("Don't run"))

        // Run once, with the owner check passed and the card's second read
        // held open, so the card shows its own unlocking row.
        let gate = SecretTestGate()
        await client.holdGet(on: gate)
        let unlocking = Task { await store.answerSandboxEscape(.runOnce, on: record) { _ in true } }
        await gate.waitUntilEntered()
        #expect(store.unlockingSandboxEscapeID == record.id)
        let reading = try await picture("3b-reading-again-after-unlock", store: store, record: record)
        #expect(reading.contains("Waiting for you to verify it’s you…") && !reading.contains(runOnceLabel))
        await gate.release()
        await unlocking.value

        // The same Run once came back peer_build_not_production. The simulator
        // has no App Attest, so the card shows the plain refusal line.
        let failure = try #require(store.failure)
        #expect(failure.requiresProductionPhone && failure.text == SandboxEscapeCard.cannotProveApp)
        let refused = try await picture("4-cannot-prove-app", store: store, record: try #require(store.records[record.id]))
        #expect(refused.contains(SandboxEscapeCard.cannotProveApp))
        #expect(refused.contains(runOnceLabel) && refused.contains("Don't run"))
    }

    /// The system's Face ID prompt over the card after a real Run once tap. It
    /// needs a script outside the test that can screenshot the simulator: with
    /// Face ID enrolled there, the test writes `prompt-ready` into
    /// MOCK_RENDER_DIR once the prompt is up and waits for a matching face.
    /// After the answer settles it writes `answered-ready` and waits for
    /// `answered-shot`. Runs only with SANDBOX_CARD_FACE_ID_PROMPT=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SANDBOX_CARD_FACE_ID_PROMPT"] == "1"))
    func phonePictureOfTheFaceIDPrompt() async throws {
        let folder = try #require(Self.pictureFolder)
        let client = try F.unverifiedRunOnceClient()
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let (_, screen, restore) = try await present(store: store, record: record)
        defer { restore() }
        let run = try #require(views(in: screen.view, of: AskPageButton.self).first { $0.accessibilityLabel == runOnceLabel })
        #expect(run.accessibilityActivate())
        try await Task.sleep(for: .seconds(2))
        #expect(store.unlockingSandboxEscapeID == record.id, "The Face ID prompt is not waiting")
        try Data().write(to: folder.appendingPathComponent("prompt-ready"))
        let deadline = Date().addingTimeInterval(180)
        while store.failure == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(store.failure?.text == SandboxEscapeCard.cannotProveApp)
        try await Task.sleep(for: .milliseconds(600))
        try Data().write(to: folder.appendingPathComponent("answered-ready"))
        let shot = folder.appendingPathComponent("answered-shot")
        let shotDeadline = Date().addingTimeInterval(60)
        while !FileManager.default.fileExists(atPath: shot.path), Date() < shotDeadline {
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    @Test func alwaysProgramsStaysHiddenWithoutTheClientFeature() async throws {
        let client = ScriptedConsentClient()
        await client.setGet(try F.reply("get-with-feature", in: "always"))
        let store = ElicitationStore(clients: [client], now: { F.now }, supportsSandboxEscapeAlways: false)
        let record = try #require(await store.loadRecord(id: "el_1"))
        let (window, screen, restore) = try await present(store: store, record: record)
        defer { restore() }
        #expect(views(in: screen.view, of: AskPageButton.self).compactMap(\.accessibilityLabel).filter {
            [runOnceLabel, alwaysProgramsLabel, "Don't run"].contains($0)
        } == [runOnceLabel, "Don't run"])
        #expect(!UIKitComparison.accessibility(in: window).contains { $0.label == "Programs" })
    }

    @Test func tickingAndUntickingWorktreesBothDisarmAlwaysAllow() async throws {
        let client = ScriptedConsentClient()
        await client.setGet(try F.reply("get-with-feature", in: "always"))
        let store = ElicitationStore(clients: [client], now: { F.now }, supportsSandboxEscapeAlways: true)
        let record = try #require(await store.loadRecord(id: "el_1"))
        let (_, screen, restore) = try await present(store: store, record: record)
        defer { restore() }
        func button(_ label: String) throws -> AskPageButton {
            try #require(views(in: screen.view, of: AskPageButton.self).first { $0.accessibilityLabel == label })
        }
        let grant = alwaysProgramsLabel
        let checkbox = "Also in this project's other worktrees"
        #expect(!(try button(checkbox)).accessibilityTraits.contains(.selected))
        for checked in [true, false] {
            #expect(try button(grant).accessibilityActivate())
            #expect(try button(grant).accessibilityHint == "Tap again to allow this much broader access")
            // The clock hasn't moved, so another tap must not disable the checkbox.
            #expect(try button(grant).accessibilityActivate())
            #expect(try button(grant).accessibilityHint == "Tap again to allow this much broader access")
            #expect(try button(checkbox).accessibilityActivate())
            #expect(try button(checkbox).accessibilityTraits.contains(.selected) == checked)
            #expect(try button(grant).accessibilityHint == nil)
            #expect(!store.isArmed(choiceID: "always_programs", cardKey: record.id))
        }
        #expect(await client.answerCount() == 0)
    }

    @Test(arguments: [false, true])
    func lastingGrantShowsItsPathsAndTheApplicableSafetyNote(_ hasMarkers: Bool) async throws {
        var wire = try F.pendingAlways()
        var body = try #require(wire["sandboxEscape"] as? [String: Any])
        var always = try #require(body["always_programs"] as? [String: Any])
        always["worktrees"] = [hasMarkers ? "/example/orchard-\u{200B}а" : "/example/orchard-а"]
        body["always_programs"] = always
        wire["sandboxEscape"] = body
        let client = ScriptedConsentClient()
        await client.setGet(ConsentFixture.data(wire))
        let store = ElicitationStore(clients: [client], now: { F.now }, supportsSandboxEscapeAlways: true)
        let record = try #require(await store.loadRecord(id: "el_1"))
        let (_, screen, restore) = try await present(store: store, record: record)
        defer { restore() }
        let card = try #require(views(in: screen.view, of: SandboxEscapeCardView.self).first)
        let buttons = views(in: card, of: AskPageButton.self).compactMap(\.accessibilityLabel)
        let notes = views(in: card, of: UILabel.self).compactMap(\.text)
        let paths = textViews(in: card).compactMap(\.accessibilityValue)
        if hasMarkers {
            #expect(buttons == [runOnceLabel, "Don't run"])
            #expect(notes.contains("These programs or folders have characters the phone can't show, so they can't be allowed from here."))
            #expect(paths.contains("/example/orchard-⟨U+200B⟩а"))
            #expect(notes.contains("Underlined characters can look like other characters. Check them before you tap Run once."))
        } else {
            #expect(buttons == [runOnceLabel, alwaysProgramsLabel, "Also in this project's other worktrees", "Don't run"])
            #expect(paths.contains("/example/orchard-а"))
            #expect(notes.contains("Underlined characters can look like other characters. Check them before you tap Run once or Always allow."))
        }
    }

    @Test func nonPlainPathsAreDrawnButCannotBeGranted() async throws {
        let invalid = ["/example//orchard", "/example/orchard/../review", "/example/orchard/"]
        let wire = try F.pendingWithAlwaysPrograms(worktrees: invalid)
        let client = ScriptedConsentClient()
        await client.setGet(ConsentFixture.data(wire))
        let store = ElicitationStore(clients: [client], now: { F.now }, supportsSandboxEscapeAlways: true)
        let record = try #require(await store.loadRecord(id: "el_1"))
        let (_, screen, restore) = try await present(store: store, record: record)
        defer { restore() }
        let card = try #require(views(in: screen.view, of: SandboxEscapeCardView.self).first)
        #expect(views(in: card, of: AskPageButton.self).compactMap(\.accessibilityLabel) == [runOnceLabel, "Don't run"])
        let paths = textViews(in: card).compactMap(\.accessibilityValue)
        #expect(paths.suffix(invalid.count).elementsEqual(invalid))
        let notes = views(in: card, of: UILabel.self).compactMap(\.text)
        #expect(notes.contains("These programs or folders aren't written as plain paths, so they can't be allowed from here."))
        #expect(!notes.contains(SandboxEscapeCard.cannotShowAlwaysPrograms))
    }

    @Test func grantPathsIndentContinuationRowsButFolderAndShellDoNot() async throws {
        let long = "/example/" + String(repeating: "a", count: 60)
        var wire = try F.pendingWithAlwaysPrograms(worktrees: [long + "-worktree", "/example/short-worktree"])
        var body = try #require(wire["sandboxEscape"] as? [String: Any])
        let folder = long + "-folder"
        let shell = long + "-shell"
        body["cwd"] = folder
        body["shell"] = shell
        body["always_programs"] = ["project_root": long, "programs": [long + "-tool", "/example/short-tool"],
                                   "worktrees": [long + "-worktree", "/example/short-worktree"]]
        wire["sandboxEscape"] = body
        let client = ScriptedConsentClient()
        await client.setGet(ConsentFixture.data(wire))
        let store = ElicitationStore(clients: [client], now: { F.now }, supportsSandboxEscapeAlways: true)
        let record = try #require(await store.loadRecord(id: "el_1"))
        let (_, screen, restore) = try await present(store: store, record: record)
        defer { restore() }
        let card = try #require(views(in: screen.view, of: SandboxEscapeCardView.self).first)
        let paths = textViews(in: card).filter(\.isAccessibilityElement)
        #expect(paths.compactMap(\.accessibilityValue) == [folder, shell, long, long + "-tool", "/example/short-tool",
                                                          long + "-worktree", "/example/short-worktree"])
        for path in paths {
            let raw = try #require(path.accessibilityValue)
            let rows = path.text.split(separator: "\n")
            #expect(rows.joined() == raw)
            #expect((rows.count > 1) == !raw.hasPrefix("/example/short-"))
            let font = try #require(path.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            let column = (" " as NSString).size(withAttributes: [.font: font]).width
            var offset = 0
            for (index, row) in rows.enumerated() {
                let expectedIndent = index == 0 || raw == folder || raw == shell ? 0 : 2 * column
                let paragraph = try #require(path.attributedText.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)
                #expect(abs(paragraph.firstLineHeadIndent - expectedIndent) < 0.01)
                #expect(CGFloat(row.count) * column + expectedIndent <= path.bounds.width + 0.01)
                offset += row.utf16.count + 1
            }
        }
    }

    @Test(arguments: [true, false], [true, false])
    func answeredAlwaysCardShowsOnlyItsRecordedGrant(answeredHere: Bool, includeWorktrees: Bool) async throws {
        var wire = try F.answeredAlways()
        wire["includeWorktrees"] = includeWorktrees
        let answered = ConsentFixture.data(wire)
        let receipt = ConsentFixture.data(["ok": true, "alreadyAnswered": false, "elicitation": wire])
        let pending = ConsentFixture.data(try F.pendingAlways())
        let client = SandboxEscapeClient(wire: answeredHere ? pending : answered, answer: receipt, wireAfterAnswer: answered)
        let clock = SandboxEscapeTestClock()
        let store = ElicitationStore(clients: [client], now: clock.now, supportsSandboxEscapeAlways: true)
        let initial = try #require(await store.loadRecord(id: "el_1"))
        if answeredHere {
            store.armSandboxEscapeAlways(on: initial, includeWorktrees: includeWorktrees)
            clock.advance(0.5)
            await store.answerSandboxEscape(.alwaysPrograms, on: initial, includeWorktrees: includeWorktrees) { _ in true }
        }
        let record = try #require(store.record(id: initial.id))
        let (window, screen, restore) = try await present(store: store, record: record)
        defer { restore() }
        let card = try #require(views(in: screen.view, of: SandboxEscapeCardView.self).first)
        let notes = views(in: card, of: UILabel.self).compactMap(\.text)
        #expect(notes.contains("Project") && notes.contains("Programs"))
        #expect(notes.contains("Also in this project's other worktrees") == includeWorktrees)
        let prefix = answeredHere ? "You chose" : "Answered on another device"
        #expect(notes.contains("\(prefix): Always allow these programs for this project"))
        #expect(views(in: card, of: AskPageButton.self).isEmpty)
        let paths = Array(textViews(in: card).dropFirst(4)).compactMap(\.accessibilityValue)
        #expect(paths == ["/example/orchard", "/example/bin/inventory", "/example/bin/report"]
            + (includeWorktrees ? ["/example/orchard-spring", "/example/orchard-autumn"] : []))
        if let folder = Self.pictureFolder?.appendingPathComponent("always-programs"), answeredHere && includeWorktrees {
            #expect(window.bounds.width == 402)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let end = max(-card.adjustedContentInset.top, card.contentSize.height + card.adjustedContentInset.bottom - card.bounds.height)
            card.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            try await Task.sleep(for: .milliseconds(200))
            try fullSize(window).png.write(to: folder.appendingPathComponent("8-answered-worktrees.png"), options: .atomic)
        }
    }

    @Test func alwaysProgramsPhonePictures() async throws {
        let folder = Self.pictureFolder?.appendingPathComponent("always-programs", isDirectory: true)
        for (index, name) in ["at-rest", "worktrees", "worktrees-ticked", "armed", "long-paths", "dark", "accessibility"].enumerated() {
            let worktrees = ["worktrees", "worktrees-ticked", "dark", "accessibility"].contains(name) ? F.otherWorktrees : nil
            let largeText = name == "accessibility"
            let wire = try F.pendingWithAlwaysPrograms(worktrees: worktrees, longPaths: name == "long-paths")
            let client = ScriptedConsentClient()
            await client.setGet(ConsentFixture.data(wire))
            let store = ElicitationStore(clients: [client], now: { F.now }, supportsSandboxEscapeAlways: true)
            let record = try #require(await store.loadRecord(id: "el_1"))
            let (window, screen, restore) = try await present(store: store, record: record,
                style: name == "dark" ? .dark : .light, textSize: largeText ? .accessibilityExtraExtraExtraLarge : .large,
                sandboxOwnerCheck: .faceID)
            defer { restore() }
            let card = try #require(views(in: screen.view, of: SandboxEscapeCardView.self).first)
            let grant = "Always allow these programs for this project, then verify it’s you"
            let worktreesLabel = "Also in this project's other worktrees"
            let warning = "The Fonso can make these programs run any code, through their options or the project's build files, with your full access."
            let hint = "Tap again to allow this much broader access"
            func buttons() -> [AskPageButton] { views(in: card, of: AskPageButton.self) }
            #expect(buttons().compactMap(\.accessibilityLabel) == ["Run once, then verify it’s you", grant]
                + (worktrees == nil ? [] : [worktreesLabel]) + ["Don't run"])
            let project = try #require(views(in: card, of: UILabel.self).first { $0.text == "Project" })
            let paths = textViews(in: card)
            let newPaths = Array(paths.dropFirst(4))
            let expectedPaths = ["/example/orchard", "/example/bin/gh", "/example/bin/git"]
                + (name == "long-paths" ? [F.longProgram] : []) + (worktrees ?? [])
            #expect(newPaths.compactMap(\.accessibilityValue) == expectedPaths)
            #expect(newPaths.map { $0.text.replacingOccurrences(of: "\n", with: "") } == expectedPaths)
            #expect(views(in: card, of: UILabel.self).contains { $0.text == warning })
            if name == "long-paths" {
                let wrapped = try #require(newPaths.last)
                #expect(wrapped.text.contains("\n"))
                #expect(wrapped.bounds.height > SandboxEscapeCodeText.font.lineHeight * 2)
            }
            if let box = buttons().first(where: { $0.accessibilityLabel == worktreesLabel }) {
                #expect(!box.accessibilityTraits.contains(.selected))
                if name == "worktrees-ticked" {
                    #expect(box.accessibilityActivate())
                    let ticked = try #require(buttons().first { $0.accessibilityLabel == worktreesLabel })
                    #expect(ticked.accessibilityTraits.contains(.selected))
                }
            }
            if name == "armed" {
                let button = try #require(buttons().first { $0.accessibilityLabel == grant })
                #expect(button.accessibilityHint == nil)
                #expect(UIKitComparison.visibleTexts(in: button).contains("Verify it’s you"))
                #expect(button.accessibilityActivate())
                let armed = try #require(buttons().first { $0.accessibilityLabel == grant })
                #expect(armed.accessibilityHint == hint)
                #expect(UIKitComparison.visibleTexts(in: armed).contains("Verify it’s you"))
                #expect(views(in: card, of: UILabel.self).contains { $0.text == hint })
            }
            #expect(await client.answerCount() == 0)
            let decline = try #require(buttons().last)
            if largeText {
                #expect(project.traitCollection.preferredContentSizeCategory == .accessibilityExtraExtraExtraLarge)
                let button = try #require(buttons().first { $0.accessibilityLabel == grant })
                let surface = try #require(views(in: button, of: AskPageCard.self).first)
                let icon = try #require(views(in: surface, of: UIImageView.self).first)
                let frame = icon.convert(icon.bounds, to: surface)
                let outline = UIBezierPath(roundedRect: surface.bounds, cornerRadius: surface.layer.cornerRadius)
                #expect(outline.contains(CGPoint(x: frame.minX, y: frame.midY)))
                #expect(outline.contains(CGPoint(x: frame.midX, y: frame.minY)))
            }
            guard let folder else { continue }
            #expect(window.bounds.width == 402)
            try await writeAlwaysProgramsPictures("\(index + 1)-\(name)", window: window, card: card, folder: folder,
                                                   startAt: largeText ? project : nil, endAfter: largeText ? decline : nil)
        }
    }

    private func writeAlwaysProgramsPictures(_ name: String, window: UIWindow, card: UIScrollView, folder: URL,
                                             startAt row: UIView?, endAfter lastRow: UIView?) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        window.layoutIfNeeded()
        let top = -card.adjustedContentInset.top
        let bottom = lastRow.map { $0.convert($0.bounds, to: card).maxY + 8 }
            ?? card.contentSize.height + card.adjustedContentInset.bottom
        let end = max(top, bottom - card.bounds.height)
        var offset = row.map { min(end, max(top, $0.convert($0.bounds, to: card).minY - 18)) } ?? top
        var part = 0
        while true {
            card.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            try await Task.sleep(for: .milliseconds(200))
            let suffix = part == 0 ? "" : part == 1 ? "-scrolled" : "-scrolled-\(part)"
            try fullSize(window).png.write(to: folder.appendingPathComponent("\(name)\(suffix).png"), options: .atomic)
            guard end - offset > 1 else { break }
            // Keep each pair of full-screen pictures overlapping.
            offset = min(end, offset + max(1, card.bounds.height * 0.7))
            part += 1
        }
    }

    private var runOnceLabel: String { "Run once, then verify it’s you" }
    private var alwaysProgramsLabel: String { "Always allow these programs for this project, then verify it’s you" }

    private static var pictureFolder: URL? {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Shows the card's screen in the app's own key window, as the app pushes it.
    private func present(store: ElicitationStore, record: ElicitationRecord, style: UIUserInterfaceStyle = .light,
                         textSize: UIContentSizeCategory = .large, sandboxOwnerCheck: DeviceOwnerCheck? = nil) async throws
        -> (UIWindow, ElicitationScreen, () -> Void) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.keyWindow)
        let previous = window.rootViewController
        let previousStyle = window.overrideUserInterfaceStyle
        window.overrideUserInterfaceStyle = style
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "agent-lark", name: "Lark", harness: "sample", session: "sample",
                                creature: UIImage(systemName: "bird.fill"))])
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"],
                                       directory: directory, clock: { F.now }, sandboxOwnerCheck: sandboxOwnerCheck)
        screen.traitOverrides.preferredContentSizeCategory = textSize
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        navigation.pushViewController(screen, animated: false)
        try await Task.sleep(for: .milliseconds(450))
        window.layoutIfNeeded()
        return (window, screen, {
            window.rootViewController = previous
            window.overrideUserInterfaceStyle = previousStyle
        })
    }

    /// Writes the visible screen, plus a copy scrolled to the end when the card
    /// is taller than the screen, and returns every accessibility label shown.
    private func picture(_ name: String, store: ElicitationStore, record: ElicitationRecord) async throws -> [String] {
        let (window, screen, restore) = try await present(store: store, record: record)
        defer { restore() }
        var captures = [(name, try fullSize(window))]
        if let scroll = views(in: screen.view, of: UIScrollView.self).first(where: { !($0 is UITextView) }) {
            let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            if end > -scroll.adjustedContentInset.top + 1 {
                scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
                try await Task.sleep(for: .milliseconds(200))
                captures.append(("\(name)-scrolled", try fullSize(window)))
            }
        }
        if let folder = Self.pictureFolder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (file, capture) in captures {
                try capture.png.write(to: folder.appendingPathComponent("\(file).png"), options: .atomic)
            }
        }
        return captures.flatMap { $0.1.labels }
    }

    /// Draws the window at the screen's own scale, so the file has the
    /// phone's full pixel size, and lists the accessibility labels shown.
    private func fullSize(_ window: UIWindow) throws -> (png: Data, labels: [String]) {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        format.opaque = true
        var drawn = false
        let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(drawn)
        return (png, UIKitComparison.accessibility(in: window).compactMap(\.label))
    }

    private func views<T: UIView>(in root: UIView, of type: T.Type) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(in: $0, of: type) }
    }

    private func draw(_ view: UIViewController, name: String, style: UIUserInterfaceStyle, record: ElicitationRecord,
                      height: CGFloat? = nil) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let tall = ["worker-background", "decline-only", "stored-order", "lookalikes", "whitespace", "variation-selector"]
        window.frame = CGRect(x: 0, y: 0, width: 402, height: height ?? (tall.contains(name) ? 1_000 : 874))
        window.overrideUserInterfaceStyle = style
        window.rootViewController = view
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(400))
        window.layoutIfNeeded()
        let nativeLines = textViews(in: window)
        let request = try #require(record.sandboxEscape)
        let shown = nativeLines.map { $0.attributedText.string.replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "·", with: " ").replacingOccurrences(of: "→       ", with: "\t") }
        let first = try #require(nativeLines.first)
        if name == "decline-only" {
            #expect(shown == ["  printf '%s\\n' 'Garden⟨U+200B⟩ inventory'",
                              "\tprintf '%s\\n' 'End of example'  ", "/example/orchard⟨U+202E⟩", "/example/bin/sh"])
            let folder = try #require(nativeLines.dropFirst(2).first)
            try expectDangerMarker("⟨U+200B⟩", in: first.attributedText, traits: window.traitCollection)
            try expectDangerMarker("⟨U+202E⟩", in: folder.attributedText, traits: window.traitCollection)
        } else if name == "variation-selector" {
            #expect(shown.first == "printf '%s\\n' 'Garden⟨U+FE0F⟩ inventory'")
            try expectDangerMarker("⟨U+FE0F⟩", in: first.attributedText, traits: window.traitCollection)
        } else {
            #expect(shown == request.commandLines + [request.cwd, request.shell])
        }
        #expect(first.textContainer.lineBreakMode == .byClipping)
        if name == "worker-background" {
            #expect(first.bounds.height > SandboxEscapeCodeText.font.lineHeight * 2)
        }
        if name == "whitespace" {
            #expect(first.attributedText.string.hasSuffix("\\·"))
            let edge = try #require(nativeLines.dropFirst(2).first)
            #expect(edge.attributedText.string.contains("·\n"))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(png.count > 10_000)
        let env = ProcessInfo.processInfo.environment
        if let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("sandbox-escape-\(name)-\(style == .dark ? "dark" : "light").png")
            try png.write(to: file, options: .atomic)
            print("sandbox escape render: \(file.path)")
        }
    }

    private func expectDangerMarker(_ marker: String, in text: NSAttributedString, traits: UITraitCollection) throws {
        let range = (text.string as NSString).range(of: marker)
        try #require(range.location != NSNotFound)
        let color = try #require(text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? UIColor)
        #expect(color.resolvedColor(with: traits) == AgentPagePalette.UIColors.brick.resolvedColor(with: traits))
    }

    private func textViews(in view: UIView) -> [UITextView] {
        if let text = view as? SandboxEscapeCodeText { return [text] }
        return view.subviews.flatMap { textViews(in: $0) }
    }
}
