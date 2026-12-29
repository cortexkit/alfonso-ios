import Darwin
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct CatalogKeyPageTests {
    @Test func secureEditorDisablesCopySuggestionsAndUndo() {
        let field = CatalogKeyTextField("API key", secure: true)
        field.text = "invented"
        #expect(field.isSecureTextEntry)
        #expect(field.autocorrectionType == .no && field.spellCheckingType == .no && field.inlinePredictionType == .no)
        #expect(field.textContentType?.rawValue.isEmpty == true)
        #expect(field.restorationIdentifier == nil)
        #expect(!field.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil))
        #expect(!field.canPerformAction(#selector(UIResponderStandardEditActions.cut(_:)), withSender: nil))
        #expect(field.undoManager == nil)
    }

    @Test func aKeysPageOpensFromItsForm() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let address = "https://www.openai.example/keys?name=CortexKit"
        for (member, title) in [(#","key_url":"\#(address)""#, "Get a key on openai.example"), ("", nil)] as [(String, String?)] {
            let describe = Data(#"{"providers":{"openai":{"display_name":"OpenAI (API Key)","mode":"key","connected":false\#(member)}}}"#.utf8)
            let fixture = try await KeyUI.open(describe: describe)
            try await fixture.host { window, sheet, _ in
                let page = try await fixture.showFileForm(in: sheet) { _ in nil }
                var opened: [String] = []
                page.openURL = { opened.append($0.absoluteString) }
                let key = try KeyUI.field("API key", in: page)
                let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
                #expect(labels.contains { $0.hasPrefix("Get a key") } == (title != nil))
                guard let title else { return }
                let link = try KeyUI.control(title, in: page)
                #expect(link.bounds.height >= 44 && link.bounds.width >= 44)
                #expect(link.convert(link.bounds, to: page.view).minY >= key.convert(key.bounds, to: page.view).maxY)
                link.sendActions(for: .touchUpInside)
                #expect(opened == [address])
            }
        }
    }

    /// A vendor's rule about what it does with the data stands above the
    /// field, before a key is typed.
    @Test func theComputersNoteStandsAboveTheKey() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let note = "Without billing, Google may use what you send to improve its products, except in the EEA, Switzerland and the UK."
        let google = #""google":{"display_name":"Google AI Studio (API Key)","mode":"key","connected":false"#
        let fixture = try await KeyUI.open(describe: Data(#"{"providers":{"openai":{"display_name":"OpenAI (API Key)","mode":"key","connected":false,"note":"\#(note)"},\#(google)}}}"#.utf8))
        try await fixture.host { window, sheet, _ in
            let page = try await fixture.showFileForm(in: sheet) { _ in nil }
            let key = try KeyUI.field("API key", in: page)
            let shown = try #require(UIKitComparison.accessibility(in: window).first { $0.label == note })
            #expect(try #require(shown.frame).maxY <= key.convert(key.bounds, to: nil).minY)
        }
    }

    /// The phone's save never lets voice and media use the key, so the form says it before a key is typed.
    @Test func aKeyThatVoiceAndMediaWaitForSaysSoAboveTheField() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        for waits in [true, false] {
            let member = waits ? #","media_choice":true"# : ""
            let fixture = try await KeyUI.open(describe: Data(#"{"providers":{"openai":{"display_name":"OpenAI (API Key)","mode":"key","connected":false\#(member)}}}"#.utf8))
            try await fixture.host { window, sheet, _ in
                let page = try await fixture.showFileForm(in: sheet) { _ in nil }
                let key = try KeyUI.field("API key", in: page)
                let shown = UIKitComparison.accessibility(in: window).first { $0.label?.hasPrefix("Voice and media can’t use this key until you allow it on ") == true }
                #expect((shown != nil) == waits)
                guard let shown else { return }
                #expect(try #require(shown.frame).maxY <= key.convert(key.bounds, to: nil).minY)
            }
        }
    }

    @Test func pickerCancellationAndOlderReadDoNotChangeTheSelectedFile() async throws {
        let fixture = try await CatalogKeyUIKitFixture.open(fileForm: true)
        let first = CatalogKeyGate<String?>()
        let second = CatalogKeyGate<String?>()
        defer { Task { await first.finish(nil); await second.finish(nil) } }
        try await fixture.host { _, sheet, _ in
            let page = try await fixture.showFileForm(in: sheet) { url in
                await (url.lastPathComponent == "first" ? first : second).wait()
            }
            let save = try #require(fixture.model.keySave)
            let issuer = try CatalogKeyUIKitFixture.field("Issuer ID", in: page)
            let keyID = try CatalogKeyUIKitFixture.field("Key ID", in: page)
            let label = try CatalogKeyUIKitFixture.field("Label (optional)", in: page)
            for field in [issuer, keyID, label] {
                field.text = "invented"
                field.sendActions(for: .editingChanged)
            }
            let cancelled = try await picker(in: page)
            #expect(!cancelled.allowsMultipleSelection)
            page.documentPickerWasCancelled(cancelled)
            await dismiss(cancelled)
            #expect(try !CatalogKeyUIKitFixture.control("Verify it’s you to save", in: page).isEnabled)

            let older = try await picker(in: page)
            page.documentPicker(older, didPickDocumentsAt: [URL(fileURLWithPath: "/first")])
            let olderRead = try #require(page.pendingFileReadForTesting)
            await dismiss(older)
            try await readTestProgress("The first invented read did not start") { await first.didStart }
            let newer = try await picker(in: page)
            page.documentPicker(newer, didPickDocumentsAt: [URL(fileURLWithPath: "/second")])
            let newerRead = try #require(page.pendingFileReadForTesting)
            await dismiss(newer)
            try await readTestProgress("The second invented read did not start") { await second.didStart }

            await first.finish("invented obsolete content")
            await olderRead.value
            #expect(try !CatalogKeyUIKitFixture.control("Verify it’s you to save", in: page).isEnabled)
            #expect(!page.hasSelectedFileForTesting)
            #expect(!CatalogKeyUIKitFixture.text(in: page).contains("File selected"))
            await second.finish("invented selected content")
            await newerRead.value
            #expect(page.hasSelectedFileForTesting)
            #expect(CatalogKeyUIKitFixture.mountedControl("Change file…", in: page) != nil)
            #expect(try CatalogKeyUIKitFixture.control("Verify it’s you to save", in: page).isEnabled)
            #expect(CatalogKeyUIKitFixture.text(in: page).contains("File selected"))
            let replacement = try await picker(in: page, title: "Change file…")
            page.documentPickerWasCancelled(replacement)
            await dismiss(replacement)
            #expect(try CatalogKeyUIKitFixture.control("Verify it’s you to save", in: page).isEnabled)

            try CatalogKeyUIKitFixture.control("Cancel", in: page).sendActions(for: .touchUpInside)
            let editorsCleared = Self.editorsAreEmpty([issuer, keyID, label])
            #expect(editorsCleared)
            #expect(!page.hasSelectedFileForTesting && !save.hasInputForTesting)
            #expect(await fixture.client.count(.deposit) == 0)
        }
    }

    @Test(arguments: [false, true])
    func backgroundCoversThePageAndDropsAnOutstandingFileRead(disconnect: Bool) async throws {
        let fixture = try await CatalogKeyUIKitFixture.open(fileForm: true)
        let read = CatalogKeyGate<String?>()
        defer { Task { await read.finish(nil) } }
        try await fixture.host { window, sheet, _ in
            let page = try await fixture.showFileForm(in: sheet) { _ in await read.wait() }
            let issuer = try CatalogKeyUIKitFixture.field("Issuer ID", in: page)
            let keyID = try CatalogKeyUIKitFixture.field("Key ID", in: page)
            let label = try CatalogKeyUIKitFixture.field("Label (optional)", in: page)
            issuer.text = "invented"
            keyID.text = "invented"
            label.text = "invented"
            let picker = try await picker(in: page)
            page.documentPicker(picker, didPickDocumentsAt: [URL(fileURLWithPath: "/invented")])
            let pending = try #require(page.pendingFileReadForTesting)
            await dismiss(picker)
            try await readTestProgress("The invented read did not start") { await read.didStart }
            let scene = try #require(window.windowScene)
            let scroll = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
            let cover = try #require(page.view.subviews.last)
            #expect(cover.isHidden)
            NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
            let inputsStillPresent = [issuer, keyID, label].allSatisfy { !($0.text ?? "").isEmpty }
            #expect(inputsStillPresent)
            #expect(cover.isHidden)
            #expect(!scroll.accessibilityElementsHidden)
            let interruption = disconnect ? UIScene.didDisconnectNotification : UIScene.didEnterBackgroundNotification
            NotificationCenter.default.post(name: interruption, object: scene)
            #expect(!cover.isHidden && cover.isOpaque && cover.frame == page.view.bounds)
            #expect(scroll.accessibilityElementsHidden)
            let editorsCleared = Self.editorsAreEmpty([issuer, keyID, label])
            #expect(editorsCleared)
            let editorExposed = WindowAccessibilityTree.contains(label: "Issuer ID", in: window)
            #expect(!editorExposed)
            await read.finish("invented obsolete content")
            await pending.value
            #expect(!page.hasSelectedFileForTesting)
            NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
            try await readTestProgress("A backgrounded form should return without an editor") {
                CatalogKeyUIKitFixture.mountedControl("Back to review", in: page) != nil
            }
            #expect(CatalogKeyUIKitFixture.text(in: page).contains("The form closed. The key wasn’t sent."))
            #expect(!CatalogKeyUIKitFixture.text(in: page).contains("Go back to the review to check the save."))
            #expect(!CatalogKeyUIKitFixture.text(in: page).contains("File selected"))
            #expect(CatalogKeyUIKitFixture.mountedControl("Verify it’s you to save", in: page) == nil)
            #expect(cover.isHidden)
            #expect(await fixture.client.count(.deposit) == 0)
        }
    }

    @Test func anExpiredReviewRemovesTheMountedStatusButtonWithoutAnExtraLookup() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let now = LockedValue(100)
        let fixture = try await KeyUI.open(nowMilliseconds: { now.withLock { $0 } })
        await fixture.client.loseDepositReply()
        try await fixture.host { _, sheet, parent in
            let page = try await KeyUI.openChild(in: sheet, from: parent)
            Self.fill(try KeyUI.field("API key", in: page), with: "Invented key")
            try KeyUI.control("Verify it’s you to save", in: page).sendActions(for: .touchUpInside)
            try await readTestProgress("Missing retained key status") {
                KeyUI.mountedControl("Check status", in: page) != nil
            }
            let check = try KeyUI.control("Check status", in: page)
            let expiry = try #require(fixture.model.keySave?.binding.review.expiresAtMilliseconds)
            now.withLock { $0 = expiry }
            NotificationCenter.default.post(name: UIApplication.significantTimeChangeNotification, object: nil)
            try await readTestProgress("Expired review still offers a lookup") {
                KeyUI.mountedControl("Check status", in: page) == nil
            }
            #expect(KeyUI.mountedControl("Back to review", in: page) != nil)
            #expect(!KeyUI.text(in: page).contains("The form closed. The key wasn’t sent."))
            check.sendActions(for: .touchUpInside)
            #expect(await fixture.client.count(.lookup) == 0)
            #expect(await fixture.client.count(.deposit) == 1)
            #expect(await fixture.client.count(.install) == 0)
        }
    }

    @Test func sealingDropsTheEditorsAndFileBeforeTheDeviceCheck() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let check = CatalogKeyGate<Void>()
        defer { Task { await check.finish(()) } }
        let fixture = try await KeyUI.open(fileForm: true, authenticate: { await check.wait() })
        try await fixture.host { window, sheet, _ in
            let page = try await fixture.showFileForm(in: sheet) { _ in "invented file content" }
            let save = try #require(fixture.model.keySave)
            let fields = try ["Issuer ID", "Key ID", "Label (optional)"].map { try KeyUI.field($0, in: page) }
            fields.forEach { $0.text = "invented" }
            try await selectInventedFile(in: page)
            #expect(page.hasSelectedFileForTesting)
            try KeyUI.control("Verify it’s you to save", in: page).sendActions(for: .touchUpInside)
            #expect(save.hasInputForTesting)
            try await readTestProgress("The stand-in device check did not start") { await check.didStart }
            let editorsCleared = Self.editorsAreEmpty(fields)
            #expect(editorsCleared)
            #expect(!page.hasSelectedFileForTesting && !save.hasInputForTesting)
            #expect(await fixture.client.count(.deposit) == 0)
            let cover = try #require(page.view.subviews.last)
            let scene = try #require(window.windowScene)
            NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
            #expect(cover.isHidden && save.lease.isLive)
            NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
            try KeyUI.control("Cancel", in: page).sendActions(for: .touchUpInside)
            await check.finish(())
            #expect(!save.hasInputForTesting && !save.lease.isLive)
            #expect(await fixture.client.count(.deposit) == 0)
        }
    }

    @Test func cancellingBeforeSealingDropsTheRetainedForm() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let target = CatalogKeyGate<Void>()
        defer { Task { await target.finish(()) } }
        let fixture = try await KeyUI.open(beforeTarget: { await target.wait() })
        try await fixture.host { _, sheet, parent in
            let page = try await KeyUI.openChild(in: sheet, from: parent)
            let save = try #require(fixture.model.keySave)
            let fields = try ["API key", "Label (optional)"].map { try KeyUI.field($0, in: page) }
            fields.forEach { $0.text = "invented"; $0.sendActions(for: .editingChanged) }
            try KeyUI.control("Verify it’s you to save", in: page).sendActions(for: .touchUpInside)
            try await readTestProgress("The stand-in vault read did not start") { await target.didStart }
            #expect(save.hasInputForTesting)
            try KeyUI.control("Cancel", in: page).sendActions(for: .touchUpInside)
            let editorsCleared = Self.editorsAreEmpty(fields)
            #expect(editorsCleared)
            #expect(!save.hasInputForTesting && !save.lease.isLive)
            await target.finish(())
            #expect(fixture.deviceChecks == 0)
            #expect(await fixture.client.count(.deposit) == 0)
        }
    }

    @Test func anUnreachedComputerIsNamedAndNothingIsSaved() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open()
        try await fixture.host { _, sheet, parent in
            let page = try await KeyUI.openChild(in: sheet, from: parent)
            await fixture.client.dropVaultKeyReads()
            Self.fill(try KeyUI.field("API key", in: page), with: "Invented key")
            try KeyUI.control("Verify it’s you to save", in: page).sendActions(for: .touchUpInside)
            try await readTestProgress("The unreached computer was not explained") {
                KeyUI.text(in: page).contains("Couldn’t reach Studio (paired). Nothing was saved.")
            }
            #expect(!KeyUI.text(in: page).contains("Finish setting up this key on Studio (paired)."))
            #expect(KeyUI.mountedControl("Back to review", in: page) != nil)
            #expect(fixture.deviceChecks == 0)
            #expect(await fixture.client.count(.deposit) == 0)
        }
    }

    @Test func aChangedFormLeavesNoAddKeyOnTheReviewUntilAFreshReadOffersIt() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open()
        try await fixture.host { _, sheet, parent in
            let page = try await KeyUI.openChild(in: sheet, from: parent)
            await fixture.client.withdrawKeyForm()
            Self.fill(try KeyUI.field("API key", in: page), with: "Invented key")
            try KeyUI.control("Verify it’s you to save", in: page).sendActions(for: .touchUpInside)
            try await readTestProgress("The changed form was not explained") {
                KeyUI.text(in: page).contains("Finish setting up this key on Studio (paired).")
            }
            await fixture.client.holdDescriptions()
            try KeyUI.control("Back to review", in: page).sendActions(for: .touchUpInside)
            try await readTestProgress("The review did not return") {
                sheet.topViewController === parent && sheet.transitionCoordinator == nil && parent.viewIfLoaded?.window != nil
            }
            try await readTestProgress("The review did not start a fresh description read") {
                await fixture.client.descriptionIsHeld()
            }
            // The earlier description offered the form. Only the held read may offer it again.
            #expect(KeyUI.mountedControl("Add key", in: parent) == nil)
            await fixture.client.restoreKeyForm()
            await fixture.client.releaseDescriptions()
            try await readTestProgress("A fresh description did not offer the form again") {
                KeyUI.mountedControl("Add key", in: parent) != nil
            }
            #expect(await fixture.client.count(.deposit) == 0)
        }
    }

    @Test(arguments: [false, true])
    func providersSharingADisplayedNameShowTheirIDs(sameName: Bool) async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let other = sameName ? " OPENAI (api key) " : "Invented code host"
        let describe = Data(#"{"providers":{"openai":{"display_name":"OpenAI (API Key)","mode":"key","connected":false},"github":{"display_name":"\#(other)","mode":"browser","connected":false}}}"#.utf8)
        let fixture = try await KeyUI.open(twoFlows: true, describe: describe)
        try await fixture.host { _, sheet, parent in
            try await readTestProgress("The Add key action did not mount") { KeyUI.mountedControl("Add key", in: parent) != nil }
            let review = KeyUI.text(in: parent)
            #expect(review.contains("Provider ID: openai") == sameName)
            #expect(review.contains("Provider ID: github") == sameName)
            let page = try await KeyUI.openChild(in: sheet, from: parent)
            let form = KeyUI.text(in: page)
            #expect(form.contains("OpenAI (API Key)"))
            #expect(form.contains("Provider ID: openai") == sameName)
            #expect(!form.contains("Provider ID: github"))
        }
    }

    private static let labelRequirement = "Use up to 64 letters A–Z or a–z, digits, periods, hyphens or underscores."
    private static let unreadableFile = "Couldn’t read this file. Choose a key file up to 4 KB."
    private static let longestLabel = String(String(repeating: "Az9.-_", count: 11).prefix(64))

    @Test func onlyAReferenceTheVaultAcceptsOffersAKeySave() throws {
        let longest = String(repeating: "catalog:", count: 16)
        for reference in ["a", "catalog:Az9.-_", longest] {
            let review = try CatalogKeyUIKitFixture.review(connectRef: reference)
            #expect(!CatalogKeyBinding.Group.inReview(review).isEmpty, "\(reference.utf8.count) bytes")
        }
        for reference in ["catalog key", " catalog", "catalog/key", "catalogé", longest + "a"] {
            let review = try CatalogKeyUIKitFixture.review(connectRef: reference)
            #expect(CatalogKeyBinding.Group.inReview(review).isEmpty, "\(reference.debugDescription)")
        }
    }

    @Test func anInvalidLabelKeepsEveryInputAndNeverStartsTheSave() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open()
        try await fixture.host { _, sheet, parent in
            let page = try await KeyUI.openChild(in: sheet, from: parent)
            let save = try #require(fixture.model.keySave)
            let apiKey = try KeyUI.field("API key", in: page)
            let label = try KeyUI.field("Label (optional)", in: page)
            Self.fill(apiKey, with: "invented")
            for invalid in [" ", "\t", " Work", "Work label", "Work:1", "Work/1", "Wörk", Self.longestLabel + "a"] {
                Self.fill(label, with: invalid)
                // Typing only disables Save; the note waits for editing to end.
                #expect(try !KeyUI.control("Verify it’s you to save", in: page).isEnabled, "\(invalid.debugDescription)")
                #expect(!KeyUI.text(in: page).contains(Self.labelRequirement))
                label.sendActions(for: .editingDidEnd)
                try await Self.waitForLabelRequirement(true, on: page)
                // A disabled control still runs its actions when they are sent directly.
                try KeyUI.control("Verify it’s you to save", in: page).sendActions(for: .touchUpInside)
                #expect(apiKey.text == "invented" && label.text == invalid)
                #expect(!save.hasInputForTesting && save.lease.isLive)
                #expect(try !KeyUI.control("Verify it’s you to save", in: page).isEnabled)
                #expect(KeyUI.text(in: page).contains(Self.labelRequirement))
                Self.fill(label, with: "")
                label.sendActions(for: .editingDidEnd)
                try await Self.waitForLabelRequirement(false, on: page)
            }

            // A refused Save shows the requirement before the label's editing ends.
            Self.fill(label, with: "Work label")
            try KeyUI.control("Verify it’s you to save", in: page).sendActions(for: .touchUpInside)
            #expect(KeyUI.text(in: page).contains(Self.labelRequirement))
            #expect(apiKey.text == "invented" && label.text == "Work label")
            #expect(await fixture.client.count(.target) == 0)
            #expect(await fixture.client.count(.deposit) == 0)
            #expect(fixture.deviceChecks == 0)

            for valid in ["", "a", Self.longestLabel] {
                Self.fill(label, with: valid)
                #expect(try KeyUI.control("Verify it’s you to save", in: page).isEnabled, "\(valid.debugDescription)")
                label.sendActions(for: .editingDidEnd)
                try await Self.waitForLabelRequirement(false, on: page)
                #expect(try KeyUI.control("Verify it’s you to save", in: page).isEnabled)
            }
            try KeyUI.control("Verify it’s you to save", in: page).sendActions(for: .touchUpInside)
            try await readTestProgress("The longest valid label did not reach the stand-in vault") {
                await fixture.client.count(.deposit) == 1
            }
        }
    }

    /// The page updates the requirement one turn after editing ends, so a
    /// focus move between editors can finish before the content is rebuilt.
    private static func waitForLabelRequirement(_ shown: Bool, on page: CatalogKeyPage) async throws {
        try await readTestProgress(shown ? "The label requirement did not appear" : "The label requirement stayed") {
            CatalogKeyUIKitFixture.text(in: page).contains(Self.labelRequirement) == shown
        }
    }
    @Test func aFailedReplacementDropsTheEarlierFileAndExplainsTheFailure() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open(fileForm: true)
        let late = CatalogKeyGate<String?>()
        defer { Task { await late.finish(nil) } }
        let reads = LockedValue(0)
        try await fixture.host { window, sheet, _ in
            let page = try await fixture.showFileForm(in: sheet) { url in
                reads.withLock { $0 += 1 }
                switch url.lastPathComponent {
                case "chosen-good.p8": return "invented file content"
                case "chosen-late.p8": return await late.wait()
                default: return nil
                }
            }
            let save = try #require(fixture.model.keySave)
            let editors = try ["Issuer ID", "Key ID", "Label (optional)"].map { try KeyUI.field($0, in: page) }
            editors.forEach { Self.fill($0, with: "invented") }
            @MainActor func leaksSelection() -> Bool {
                KeyUI.text(in: page).contains { $0.contains("chosen-") || $0.contains("invented file") || $0.contains("invented late") }
            }

            try await selectFile("/chosen-good.p8", in: page)
            #expect(page.hasSelectedFileForTesting)
            #expect(try KeyUI.control("Verify it’s you to save", in: page).isEnabled)
            try await selectFile("/chosen-broken.p8", in: page, title: "Change file…")
            #expect(!page.hasSelectedFileForTesting)
            #expect(try !KeyUI.control("Verify it’s you to save", in: page).isEnabled)
            #expect(KeyUI.mountedControl("Choose file…", in: page) != nil)
            #expect(!KeyUI.text(in: page).contains("File selected"))
            #expect(KeyUI.text(in: page).contains(Self.unreadableFile))
            #expect(!leaksSelection())

            let readsBeforeSave = reads.withLock { $0 }
            // A disabled control still runs its actions when they are sent directly.
            try KeyUI.control("Verify it’s you to save", in: page).sendActions(for: .touchUpInside)
            let inputsKept = editors.allSatisfy { $0.text == "invented" }
            #expect(inputsKept)
            #expect(!save.hasInputForTesting && save.lease.isLive && !page.hasSelectedFileForTesting)
            #expect(KeyUI.text(in: page).contains(Self.unreadableFile))
            #expect(reads.withLock { $0 } == readsBeforeSave)
            #expect(await fixture.client.count(.target) == 0)
            #expect(await fixture.client.count(.deposit) == 0)
            #expect(fixture.deviceChecks == 0)

            try await selectFile("/chosen-good.p8", in: page)
            #expect(page.hasSelectedFileForTesting)
            #expect(!KeyUI.text(in: page).contains(Self.unreadableFile))
            #expect(try KeyUI.control("Verify it’s you to save", in: page).isEnabled)

            // A read that finishes after the form was cleared must not restore anything.
            try await selectFile("/chosen-broken.p8", in: page, title: "Change file…")
            #expect(KeyUI.text(in: page).contains(Self.unreadableFile))
            let picker = try await picker(in: page)
            page.documentPicker(picker, didPickDocumentsAt: [URL(fileURLWithPath: "/chosen-late.p8")])
            let pending = try #require(page.pendingFileReadForTesting)
            await dismiss(picker)
            try await readTestProgress("The late invented read did not start") { await late.didStart }
            let scene = try #require(window.windowScene)
            NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
            let editorsCleared = Self.editorsAreEmpty(editors)
            #expect(editorsCleared)
            await late.finish("invented late content")
            await pending.value
            #expect(!page.hasSelectedFileForTesting)
            NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
            try await readTestProgress("A backgrounded form should return without an editor") {
                KeyUI.mountedControl("Back to review", in: page) != nil
            }
            #expect(!KeyUI.text(in: page).contains(Self.unreadableFile))
            #expect(!KeyUI.text(in: page).contains("File selected"))
            #expect(!leaksSelection())
            #expect(await fixture.client.count(.target) == 0)
            #expect(await fixture.client.count(.deposit) == 0)
        }
    }

    private func selectFile(_ path: String, in page: CatalogKeyPage, title: String = "Choose file…") async throws {
        let picker = try await picker(in: page, title: title)
        page.documentPicker(picker, didPickDocumentsAt: [URL(fileURLWithPath: path)])
        let pending = try #require(page.pendingFileReadForTesting)
        await dismiss(picker)
        await pending.value
    }

    private static func editorsAreEmpty(_ editors: [CatalogKeyTextField]) -> Bool {
        editors.allSatisfy { ($0.text ?? "").isEmpty && $0.undoManager == nil && $0.markedTextRange == nil }
    }

    private func selectInventedFile(in page: CatalogKeyPage) async throws {
        let picker = try await picker(in: page)
        page.documentPicker(picker, didPickDocumentsAt: [URL(fileURLWithPath: "/invented")])
        let pending = try #require(page.pendingFileReadForTesting)
        await dismiss(picker)
        await pending.value
    }

    @Test func aCancelledInteractiveBackKeepsTheSameForm() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open()
        try await fixture.host { _, sheet, parent in
            let page = try await KeyUI.openChild(in: sheet, from: parent)
            let save = try #require(fixture.model.keySave)
            let field = try KeyUI.field("API key", in: page)
            field.text = "invented"
            field.sendActions(for: .editingChanged)

            let back = CatalogKeyInteractiveBack()
            sheet.delegate = back
            defer { sheet.delegate = sheet }
            defer { if back.interactionInFlight { back.cancel() } }
            sheet.popViewController(animated: true)
            try await readTestProgress("The interactive pop did not start") { back.interactionInFlight }
            back.update(0.25)
            back.cancel()
            try await readTestProgress("The cancelled pop did not return to the same form") {
                sheet.topViewController === page && sheet.transitionCoordinator == nil
            }
            let originalSaveIsLive = fixture.model.keySave === save && save.lease.isLive
            let inputStillPresent = !(field.text ?? "").isEmpty
            #expect(originalSaveIsLive)
            #expect(inputStillPresent)
            #expect(try KeyUI.control("Verify it’s you to save", in: page).isEnabled)
            #expect(await fixture.client.count(.deposit) == 0)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_SOFTWARE_KEYBOARD_TESTS"] == "1"))
    func keyboardKeepsTheEditorAndFooterReachable() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        for category: UIContentSizeCategory in [.large, .accessibilityExtraExtraExtraLarge] {
            let fixture = try await KeyUI.open()
            try await fixture.host(category: category) { _, sheet, parent in
                let page = try await KeyUI.openChild(in: sheet, from: parent)
                let scroll = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
                Self.fill(try KeyUI.field("API key", in: page), with: "invented")
                let label = try KeyUI.field("Label (optional)", in: page)
                try #require(label.becomeFirstResponder())
                defer { label.resignFirstResponder() }
                label.insertText("Demo")
                try await readTestProgress("The software keyboard did not show") {
                    page.view.keyboardLayoutGuide.layoutFrame.height >= 120
                }
                try await readTestProgress("The focused editor was not revealed above the keyboard") {
                    Self.isReachable(label, in: scroll, on: page)
                }
                let cancel = try KeyUI.control("Cancel", in: page)
                #expect(Self.isAboveKeyboard(cancel, on: page))

                // The keyboard can come in steps, first without its row of suggestions, so measure it once it stands still.
                var keyboardTop = CGFloat.nan, since = ContinuousClock.now
                try await readTestProgress("The software keyboard did not stand still") {
                    let top = page.view.keyboardLayoutGuide.layoutFrame.minY
                    if top != keyboardTop { (keyboardTop, since) = (top, .now) }
                    return since.duration(to: .now) >= .milliseconds(400)
                }
                // Use a short safe area over the real keyboard even on a tall device.
                page.additionalSafeAreaInsets.top = max(0, keyboardTop - page.view.safeAreaInsets.top - 147)
                page.view.layoutIfNeeded()
                try await readTestProgress("The short viewport did not keep the focused editor visible") {
                    cancel.isDescendant(of: scroll) && Self.isReachable(label, in: scroll, on: page)
                }
                for title in ["Verify it’s you to save", "Cancel"] {
                    let button = try KeyUI.control(title, in: page)
                    #expect(button.isEnabled)
                    let frame = button.convert(button.bounds, to: scroll)
                    // The largest button can be taller than a short viewport.
                    // When that happens, both ends must be scrollable and its
                    // activation point must still be a real hit target.
                    if frame.height > scroll.bounds.height {
                        for y in [frame.minY + 1, frame.maxY - 1] {
                            let edge = CGRect(x: frame.midX, y: y, width: 1, height: 1)
                            scroll.scrollRectToVisible(edge, animated: false)
                            #expect(scroll.bounds.insetBy(dx: -1, dy: -1).contains(edge), "\(title): \(edge) in \(scroll.bounds)")
                        }
                    } else {
                        scroll.scrollRectToVisible(frame, animated: false)
                        let buttonIsVisible = Self.isReachable(button, in: scroll, on: page)
                        #expect(buttonIsVisible, """
                        \(title) is not clear of the keyboard: \(frame) in \(scroll.bounds), keyboard from \(keyboardTop), \
                        now \(page.view.keyboardLayoutGuide.layoutFrame)
                        """)
                    }
                    let center = CGRect(x: frame.midX, y: frame.midY, width: 1, height: 1)
                    scroll.scrollRectToVisible(center, animated: false)
                    let point = scroll.convert(center.origin, to: page.view)
                    let hit = page.view.hitTest(point, with: nil)
                    let hitsButtonAboveKeyboard = point.y < page.view.keyboardLayoutGuide.layoutFrame.minY
                        && hit?.isDescendant(of: button) == true
                    #expect(hitsButtonAboveKeyboard, "\(title) is not hittable above the keyboard")
                    #expect(button.accessibilityTraits.contains(.button))
                }
                #expect(page.view.keyboardLayoutGuide.layoutFrame.height >= 120)
                #expect(cancel.accessibilityActivate())
                try await readTestProgress("Activating Cancel did not return to the review") {
                    sheet.topViewController === parent && sheet.transitionCoordinator == nil
                }
            }
        }
    }

    private static func isAboveKeyboard(_ view: UIView, on page: CatalogKeyPage) -> Bool {
        view.convert(view.bounds, to: page.view).maxY <= page.view.keyboardLayoutGuide.layoutFrame.minY + 1
    }

    private static func isReachable(_ view: UIView, in scroll: UIScrollView, on page: CatalogKeyPage) -> Bool {
        let frame = view.convert(view.bounds, to: scroll)
        return frame.height > 0 && scroll.bounds.insetBy(dx: -1, dy: -1).contains(frame)
            && isAboveKeyboard(view, on: page)
    }

    private enum Sample: String, CaseIterable {
        case single, link, media, multi, file, dark, saved, lost, changed, exists

        var usesFile: Bool { self == .multi || self == .file }

        var check: DeviceOwnerCheck {
            switch self {
            case .file: .touchID
            case .dark: .passcode
            default: .faceID
            }
        }

        var outcomeTitle: String? {
            switch self {
            case .saved: "Key saved"
            case .lost: "Couldn’t confirm the save"
            case .changed: "The review changed"
            case .exists: "A key is already saved"
            default: nil
            }
        }
    }

    @Test(.enabled(if: TestRenders.isEnabled), arguments: Sample.allCases)
    private func renderApprovedStates(_ sample: Sample) async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let output = try #require(try TestRenders.folder("slice-3b"))
        for category: UIContentSizeCategory in [.large, .accessibilityExtraExtraExtraLarge] {
            let linked = Data(#"{"providers":{"openai":{"display_name":"OpenAI (API Key)","mode":"key","connected":false,"key_url":"https://platform.openai.com/api-keys"}}}"#.utf8)
            let media = Data(#"{"providers":{"openai":{"display_name":"ElevenLabs","mode":"key","connected":false,"key_url":"https://elevenlabs.io/app/settings/api-keys","media_choice":true}}}"#.utf8)
            let describe = sample == .link ? linked : sample == .media ? media : nil
            let fixture = try await KeyUI.open(fileForm: sample.usesFile, twoFlows: !sample.usesFile, describe: describe)
            switch sample {
            case .lost: await fixture.client.loseDepositReply()
            case .changed: await fixture.client.changeReview()
            case .exists: await fixture.client.refuseExistingKey()
            default: break
            }
            try await fixture.host(category: category, style: sample == .dark ? .dark : .light, ownerCheck: sample.check) { window, sheet, parent in
                let page: CatalogKeyPage
                if sample.usesFile {
                    page = try await fixture.showFileForm(in: sheet, ownerCheck: sample.check) { _ in "Invented file fixture" }
                    Self.fill(try KeyUI.field("Issuer ID", in: page), with: "00000000-0000-4000-8000-000000000000")
                    Self.fill(try KeyUI.field("Key ID", in: page), with: "EXAMPLE123")
                    if sample == .multi { try await selectInventedFile(in: page) }
                } else {
                    page = try await KeyUI.openChild(in: sheet, from: parent)
                    Self.fill(try KeyUI.field("API key", in: page), with: "Invented key fixture")
                    Self.fill(try KeyUI.field("Label (optional)", in: page), with: "Demo")
                }
                let saveTitle = "Verify it’s you to save"
                if let title = sample.outcomeTitle {
                    try KeyUI.control(saveTitle, in: page).sendActions(for: .touchUpInside)
                    try await readTestProgress("The invented response did not appear") { KeyUI.text(in: page).contains(title) }
                } else {
                    #expect(try KeyUI.control(saveTitle, in: page).isEnabled == (sample != .file))
                }
                let backTitle = sample.outcomeTitle == nil ? "Cancel" : "Back to review"
                let focusOrder = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
                let destination = focusOrder.firstIndex { $0.hasPrefix("Save on:") }
                let origins = focusOrder.firstIndex { $0.hasPrefix("Requested by:") }
                let back = focusOrder.firstIndex(of: backTitle)
                let destinationAndOriginsPrecedeBack = if let destination, let origins, let back {
                    destination < origins && origins < back
                } else { false }
                let labelLeaksInput = focusOrder.contains { $0.contains("Invented key fixture") || $0.contains("Invented file fixture") }
                #expect(destinationAndOriginsPrecedeBack)
                #expect(!labelLeaksInput)
                #expect(try KeyUI.control(backTitle, in: page).accessibilityTraits.contains(.button))
                #expect(await fixture.client.count(.install) == 0)
                let device = window.traitCollection.userInterfaceIdiom == .pad ? "ipad" : "iphone"
                let size = category.isAccessibilityCategory ? "accessibility" : "normal"
                let name = "\(device)-\(size)-\(sample.rawValue)"
                try Self.capture(window, name: name, in: output)
                if category.isAccessibilityCategory, let scroll = page.view.subviews.compactMap({ $0 as? UIScrollView }).first,
                   scroll.contentSize.height > scroll.bounds.height {
                    scroll.contentOffset.y = scroll.contentSize.height - scroll.bounds.height
                    try Self.capture(window, name: "\(name)-end", in: output)
                }
            }
        }
    }

    private static func fill(_ field: CatalogKeyTextField, with text: String) {
        field.text = text
        field.sendActions(for: .editingChanged)
    }

    private static func capture(_ window: UIWindow, name: String, in output: URL) throws {
        window.layoutIfNeeded()
        var drewWindow = false
        let png = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
            drewWindow = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(drewWindow, "The invented comparison window could not be rendered")
        try png.write(to: output.appendingPathComponent("\(name).png"), options: .atomic)
    }

    @Test func openInPlaceAccessBalancesAndReadsNoMoreThanOneOverflowByte() async throws {
        try await Task.detached {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("invented.p8")
            for (bytes, isValid, consumed) in [
                (Data(repeating: 65, count: 4_096), true, 4_096),
                (Data(repeating: 65, count: 12_000), false, 4_097),
                (Data([0xff, 0xfe, 0xff]), false, 3),
            ] {
                try bytes.write(to: file)
                var starts = 0
                var stops = 0
                var total = 0
                var requestedPastLimit = false
                let result = CatalogKeyFile.readInPlace(file, start: { _ in starts += 1; return true },
                                                         stop: { _ in stops += 1 }, read: { fd, buffer in
                    requestedPastLimit = requestedPastLimit || total + buffer.count > 4_097
                    let length = Darwin.read(fd, buffer.baseAddress, min(257, buffer.count))
                    total += max(0, length)
                    return length
                })
                #expect((result != nil) == isValid)
                #expect(starts == 1 && stops == 1 && total == consumed && !requestedPastLimit)
            }
            var readDirectory = false
            let result = CatalogKeyFile.readInPlace(folder, start: { _ in false }, stop: { _ in
                Issue.record("Scope was not acquired")
            }, read: { _, _ in readDirectory = true; return 0 })
            let didReadDirectory = result != nil
            #expect(!didReadDirectory && !readDirectory)
        }.value
    }

    private func picker(in page: CatalogKeyPage, title: String = "Choose file…") async throws -> UIDocumentPickerViewController {
        try CatalogKeyUIKitFixture.control(title, in: page).sendActions(for: .touchUpInside)
        try await readTestProgress("The document picker was not presented") {
            guard let picker = page.presentedViewController as? UIDocumentPickerViewController else { return false }
            return !picker.isBeingPresented
        }
        return try #require(page.presentedViewController as? UIDocumentPickerViewController)
    }

    private func dismiss(_ picker: UIDocumentPickerViewController) async {
        await withCheckedContinuation { continuation in picker.dismiss(animated: false) { continuation.resume() } }
    }

}
