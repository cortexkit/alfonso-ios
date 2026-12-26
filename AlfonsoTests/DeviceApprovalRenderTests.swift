import Foundation
import Testing
import UIKit
@testable import Alfonso
import SubcFed

/// Compares the native device approval states with the original screens.
@MainActor
@Suite(.serialized)
struct DeviceApprovalRenderTests {

    @Test func theSheetOnlyConfirmsAnExactEntry() throws {
        let check = try #require(DeviceApprovalConfirmation.make(try DeviceApprovalScreenSamples.enrollment(), action: .approve))
        for (entry, enabled) in [("", false), ("8770-3", false),
                                  ("8770-3785-4795", false), ("8770-3785-4794", true)] {
            var confirmed: [String] = []
            let sheet = DeviceApprovalCodeCheckSheet(
                confirmation: check, confirm: { confirmed.append($0) }, other: {}, close: {}, codeEntry: entry)
            #expect(sheet.canConfirm == enabled)
            sheet.confirmIfMatched()
            #expect(confirmed == (enabled ? [entry] : []))
        }
    }

    @Test func typingRetainsTheSameFocusedFieldAndRejectsAnExtraDigit() async throws {
        let check = try #require(DeviceApprovalConfirmation.make(try DeviceApprovalScreenSamples.enrollment(), action: .approve))
        var confirmed: [String] = []
        let sheet = DeviceApprovalCodeCheckSheet(confirmation: check, confirm: { confirmed.append($0) }, other: {})
        try await withApprovalWindow(sheet) { window in
            let parent = try #require(sheet.codeField.superview)
            #expect(sheet.codeField.becomeFirstResponder())
            defer { sheet.codeField.resignFirstResponder() }
            for digit in "8770378547940" {
                sheet.codeField.insertText(String(digit))
                await Task.yield()
                window.layoutIfNeeded()
                #expect(sheet.codeField.isFirstResponder && sheet.codeField.superview === parent && sheet.codeField.window === window)
            }
            #expect(sheet.codeEntry == "8770-3785-4794-0")
            #expect(!sheet.canConfirm)
            sheet.confirmIfMatched()
            #expect(confirmed.isEmpty)
            sheet.codeField.deleteBackward()
            #expect(sheet.canConfirm)
            sheet.confirmIfMatched()
            #expect(confirmed == ["8770-3785-4794"])
        }
    }

    @Test func nameAndWarningPrecedeTheNativeField() async throws {
        let check = try #require(DeviceApprovalConfirmation.make(try DeviceApprovalScreenSamples.enrollment(), action: .approve))
        let sheet = DeviceApprovalCodeCheckSheet(confirmation: check, confirm: { _ in Issue.record("Unexpected confirmation") },
                                                 other: {}, codeEntry: "8770-3")
        try await withApprovalWindow(sheet) { window in
            let elements = UIKitComparison.accessibility(in: window)
            let field = try #require(elements.firstIndex { $0.label == check.lead && $0.value == "8770-3" })
            let warning = try #require(elements.firstIndex { $0.label == check.warning })
            let name = try #require(elements.firstIndex { $0.label == "Calls itself \(check.deviceName ?? "")" })
            let approve = try #require(elements.firstIndex { $0.label == check.confirmTitle })
            #expect(name < warning && warning < field && field < approve)
        }
    }

    @Test func closingWithoutConfirmationClearsTheTypedEntry() async throws {
        let check = try #require(DeviceApprovalConfirmation.make(try DeviceApprovalScreenSamples.enrollment(), action: .approve))
        let sheet = DeviceApprovalCodeCheckSheet(confirmation: check, confirm: { _ in Issue.record("Unexpected confirmation") },
                                                 other: {}, codeEntry: "8770-3")
        try await withApprovalWindow(sheet) { _ in
            #expect(sheet.accessibilityPerformEscape())
            #expect(sheet.codeEntry.isEmpty)
            #expect(sheet.codeField.text?.isEmpty != false)
        }
    }

    @Test func heldDeviceNameUsesTwoLinesOfTheFontAndReadsTheFullName() throws {
        let name = String(repeating: "A long example device name ", count: 12)
        for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
            let font = PaperText.font(.body, category: category)
            let box = DeviceApprovalDrawing.named(name, font: font, width: 260)
            let label = try #require(box.make() as? UILabel)
            let visible = try #require(label.attributedText?.string)
            #expect(visible.hasSuffix("…"))
            #expect(visible.count < "Calls itself \(name)".count)
            #expect(PaperText.size(visible, font: font, width: 260).height > font.lineHeight * 1.5)
            #expect(box.size.height <= ceil(font.lineHeight * 2) + 1)
            #expect(label.accessibilityLabel == "Calls itself \(name)")
        }
    }

    @Test func firstBellObservationTracksAWorkingAndUncertainCardWithoutCountChanges() async throws {
        let service = FakeDeviceApprovalService()
        let screen = try Self.screen(service: service)
        let subject = try DeviceApprovalScreenSamples.enrollment { $0["state_version"] = "2" }
        guard case let .enrollment(card) = subject else { Issue.record("Missing enrollment fixture"); return }
        screen.model.replaceEnrollments([card.view])
        let path = "/v1/device/approvals/\(card.id)"
        try await service.reply("POST", path + "/challenge", json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        await service.reply("POST", path + "/approve", .failure(.outcomeUnknown))
        let gate = SecretTestGate()
        await service.holdNextReply("POST", path + "/approve", on: gate)
        let bell = AttentionListController(model: AttentionModel(), account: .init(count: { screen.shownCount }, makeScreen: { screen }),
                                           clock: Self.fixedClock(.first), open: { _ in }, openAgent: { _ in })
        try await withApprovalWindow(bell) { window in
            #expect(WindowAccessibilityTree.contains(label: "Approve", in: window))
            let attempt = Task { await screen.perform(.approve, on: subject, codeEntry: "8770-3785-4794") }
            for _ in 0..<20 {
                if !(await service.requests(to: path + "/approve").isEmpty) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let approve = WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                .first { $0.accessibilityLabel == "Approve" }
            #expect(screen.isWorking(subject))
            #expect(approve?.isEnabled == false)
            await gate.release()
            await attempt.value
            try await Task.sleep(for: .milliseconds(100))
            #expect(screen.outcomes[subject.id] == .outcomeUnknown)
            #expect(screen.shownCount == 1)
            #expect(WindowAccessibilityTree.contains(label: "Check again", in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Approve", in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Cancel request", in: window))
        }
    }

    @Test func aNoticeWithACollidingOperationIDShowsOnlyItsVerifiedFamily() async throws {
        let screen = try Self.screen()
        let enrollment = try Self.enrollmentView(now: Self.fixtureNow(.first)) { _ in }
        guard case let .removal(removal) = try Self.removal({ $0["removal_id"] = enrollment.enrollmentID.rawValue }) else {
            Issue.record("Missing removal fixture"); return
        }
        screen.model.replaceEnrollments([enrollment])
        screen.model.replaceRemovals([removal.view])
        let notice = DeviceApprovalOpeningSheet(screen: screen, clock: Self.fixedClock(.first), close: {})
        let verified = DeviceApprovalCardID(family: .approval, operationID: enrollment.enrollmentID.rawValue)
        screen.model.pushOpening = .init(kind: "untrusted-kind", noticeID: "fixture", phase: .verified(cardID: verified))
        try await withApprovalWindow(notice) { window in
            #expect(WindowAccessibilityTree.contains(label: "Approve", in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Remove now", in: window))
            screen.model.pushOpening?.phase = .verified(cardID: nil)
            notice.refresh()
            #expect(WindowAccessibilityTree.contains(label: DeviceApprovalOpeningPresentation.unavailable, in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Approve", in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Remove now", in: window))
        }
    }

    @Test func codeCheckFollowsOnlyTheRequestAndNoticeItOpenedFor() async throws {
        for change in ["removed", "resolved", "new version", "another notice"] {
            let screen = try Self.screen()
            let enrollment = try Self.enrollmentView(now: Self.fixtureNow(.first)) { _ in }
            screen.model.replaceEnrollments([enrollment])
            let subject = try #require(screen.pendingSubjects.first)
            let verified = DeviceApprovalCardID(family: .approval, operationID: subject.operationID)
            screen.model.pushOpening = .init(kind: "fixture", noticeID: "first", phase: .verified(cardID: verified))
            let owner: UIViewController
            if change == "another notice" {
                owner = DeviceApprovalOpeningSheet(screen: screen, clock: Self.fixedClock(.first), close: {})
            } else {
                owner = AttentionListController(model: AttentionModel(), account: .init(count: { screen.shownCount }, makeScreen: { screen }),
                                                clock: Self.fixedClock(.first), open: { _ in }, openAgent: { _ in })
            }
            try await withApprovalWindow(owner) { window in
                try Self.tap("Approve", in: window)
                try await readTestProgress("The code check did not finish appearing") {
                    guard let check = owner.presentedViewController as? DeviceApprovalCodeCheckSheet else { return false }
                    return check.viewIfLoaded?.window === window && !check.isBeingPresented && check.transitionCoordinator == nil
                }
                let check = try #require(owner.presentedViewController as? DeviceApprovalCodeCheckSheet)
                switch change {
                case "removed": screen.model.replaceEnrollments([])
                case "resolved": screen.record(.done, of: .approve, on: subject)
                case "new version":
                    let new = try Self.enrollmentView(now: Self.fixtureNow(.first)) { $0["state_version"] = "81" }
                    screen.model.replaceEnrollments([new])
                default:
                    screen.model.pushOpening = .init(kind: "fixture", noticeID: "second", phase: .verified(cardID: verified))
                }
                try await readTestProgress("The code check did not dismiss after \(change)") {
                    check.presentingViewController == nil
                }
                #expect(check.presentingViewController == nil, "Still presented after \(change)")
            }
        }
    }

    @Test func validApprovalTapPresentsAboveAnExistingController() async throws {
        let screen = try Self.screen()
        screen.model.replaceEnrollments([try Self.enrollmentView(now: Self.fixtureNow(.first)) { _ in }])
        let bell = AttentionListController(model: AttentionModel(), account: .init(count: { screen.shownCount }, makeScreen: { screen }),
                                           clock: Self.fixedClock(.first), open: { _ in }, openAgent: { _ in })
        try await withApprovalWindow(bell) { window in
            let approve = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                .first { $0.accessibilityLabel == "Approve" })
            let cover = UIViewController()
            cover.modalPresentationStyle = .overFullScreen
            bell.present(cover, animated: false)
            try await readTestProgress("The cover did not appear over the bell") {
                cover.viewIfLoaded?.window === window && !cover.isBeingPresented && cover.transitionCoordinator == nil
            }
            approve.sendActions(for: .touchUpInside)
            try await readTestProgress("The code check did not finish appearing above the cover") {
                guard let check = cover.presentedViewController as? DeviceApprovalCodeCheckSheet else { return false }
                return check.viewIfLoaded?.window === window && !check.isBeingPresented && check.transitionCoordinator == nil
            }
            #expect(cover.presentedViewController is DeviceApprovalCodeCheckSheet)
        }
    }

    private func withApprovalWindow(_ controller: UIViewController, action: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { controller }) { window, _ in
            try await action(window)
        }
    }

    @Test func unchangedInputDoesNotReconfigureApprovalViews() async throws {
        let screen = try Self.screen()
        let subject = try Self.enrollmentView(now: Self.fixtureNow(.first)) { _ in }
        screen.model.replaceEnrollments([subject])
        screen.model.pushOpening = .init(kind: "device-approval-v1", noticeID: "only-a-pointer", phase: .verifying)
        let notice = DeviceApprovalOpeningSheet(screen: screen, clock: Self.fixedClock(.first), close: {})
        let bell = AttentionListController(model: AttentionModel(), account: .init(count: { screen.shownCount }, makeScreen: { screen }),
                                           clock: Self.fixedClock(.first), open: { _ in }, openAgent: { _ in })
        try await withApprovalWindow(bell) { _ in
            let snapshots = bell.snapshotsApplied
            let cards = bell.accountViewsReconfigured
            #expect(snapshots > 0 && cards > 0)
            screen.model.replaceEnrollments([subject])
            bell.refresh()
            bell.updateClock()
            #expect(bell.snapshotsApplied == snapshots && bell.accountViewsReconfigured == cards)
        }

        try await withApprovalWindow(notice) { window in
            let checking = UIKitComparison.accessibility(in: window).compactMap(\.label)
            #expect(checking.contains(DeviceApprovalOpeningPresentation.checking))
            #expect(!checking.contains("Approve"))
            screen.model.pushOpening?.phase = .verified(cardID: .init(family: .approval, operationID: subject.enrollmentID.rawValue))
            notice.refresh()
            let count = notice.viewsReconfigured
            #expect(count > 1)
            #expect(UIKitComparison.accessibility(in: window).contains { $0.label == "Approve" })
            screen.model.replaceEnrollments([subject])
            notice.updateClock()
            #expect(notice.viewsReconfigured == count)
        }

        let removal = RemoveThisPhoneRow(screen: screen)
        _ = removal.measure(width: 338, category: .large)
        let removalCount = removal.viewsReconfigured
        #expect(removalCount > 0)
        _ = removal.measure(width: 338, category: .large)
        #expect(removal.viewsReconfigured == removalCount)

        let joining = JoiningApprovalScreen(presentation: .preparing(retryAt: nil, clock: .init(now: Self.fixtureNow(.first))))
        try await withApprovalWindow(joining) { _ in
            let joiningCount = joining.viewsReconfigured
            #expect(joiningCount > 0)
            joining.updateClock()
            joining.refresh()
            #expect(joining.viewsReconfigured == joiningCount)
        }
    }

    @Test func longAccountSectionScrollsToAHittableLastCard() async throws {
        let screen = try Self.screen()
        let views = try (0..<12).map { index in
            try Self.enrollmentView(now: Self.fixtureNow(.first)) { view in
                view["enrollment_id"] = "01ARZ3NDEKTSV4RRFFQ69G5F\(String(format: "%02d", index))"
                view["device_name"] = "Test device \(index)"
            }
        }
        screen.model.replaceEnrollments(views)
        let bell = AttentionListController(model: AttentionModel(), account: .init(count: { screen.shownCount }, makeScreen: { screen }),
                                           clock: Self.fixedClock(.first), open: { _ in }, openAgent: { _ in })
        try await withApprovalWindow(bell) { window in
            let scroll = try #require(bell.view.subviews.compactMap { $0 as? UIScrollView }.first { $0.contentSize.height > $0.bounds.height })
            #expect(abs(scroll.frame.maxY - bell.view.bounds.maxY) <= 0.5)
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
            window.layoutIfNeeded()
            let buttons = WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                .filter { $0.accessibilityLabel == "Approve" }
            let button = try #require(buttons.last)
            let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
            #expect(window.hitTest(center, with: nil) === button)
        }
    }

    // MARK: Cards

    @Test func enrollmentWithPredecessor() async throws {
        let screen = try Self.screen()
        screen.model.registeredDevices = [DeviceApprovalRegisteredDevice(
            x25519Hex: "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
            ed25519Hex: "8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394", name: "Old phone")]
        let subject = try Self.enrollment { view in
            view["device_name"] = "Kate's MacBook Pro"
            view["platform"] = "macos"
            view["predecessor"] = Self.namedPredecessor
        }
        try await render("01-enrollment-with-predecessor") { width, presenter in Self.card(subject, screen).box(width: width, presenter: presenter) }
    }

    @Test func enrollmentHeld() async throws {
        let screen = try Self.screen()
        let subject = try Self.enrollment { view in
            view["automatic_hold"] = "coverage_incomplete"
            view["device_name"] = "A very long device name that someone typed to look official, Approved by CortexKit Security Team"
            view["platform"] = "unknown"
        }
        try await render("02-enrollment-held-long-name") { width, presenter in Self.card(subject, screen).box(width: width, presenter: presenter) }
    }

    @Test func enrollmentOfThisPhone() async throws {
        let screen = try Self.screen()
        let subject = try Self.enrollment(thisPhone: true) { view in
            view["device_name"] = "Kate's iPhone"
            view["platform"] = "ios"
        }
        try await render("03-enrollment-this-phone") { width, presenter in Self.card(subject, screen).box(width: width, presenter: presenter) }
    }

    @Test func codeComparisonSheet() async throws {
        let subject = try Self.enrollment { view in
            view["device_name"] = "Kate's MacBook Pro"
            view["platform"] = "macos"
        }
        let check = try #require(DeviceApprovalConfirmation.make(subject, action: .approve))
        for (name, entry) in [("empty", ""), ("partial", "8770-3"),
                              ("mismatch", "8770-3785-4795"), ("matched", "8770-3785-4794")] {
            try await renderController("04-join-\(name)") {
                DeviceApprovalCodeCheckSheet(confirmation: check, confirm: { _ in }, other: {}, close: {}, codeEntry: entry)
            }
        }
    }

    @Test func removal() async throws {
        let screen = try Self.screen()
        let subject = try Self.removal()
        try await render("05-removal") { width, presenter in Self.card(subject, screen).box(width: width, presenter: presenter) }
    }

    @Test func removalConfirmationSheet() async throws {
        let check = try #require(DeviceApprovalConfirmation.make(try Self.removal(), action: .authorizeRemoval))
        for (name, entry) in [("empty", ""), ("partial", "8770-3"),
                              ("mismatch", "8770-3785-4795"), ("matched", "8770-3785-4794")] {
            try await renderController("06-removal-\(name)") {
                DeviceApprovalCodeCheckSheet(confirmation: check, confirm: { _ in }, other: {}, close: {}, codeEntry: entry)
            }
        }
    }

    @Test func removalOfThisPhone() async throws {
        let screen = try Self.screen()
        let subject = try Self.removal(thisPhone: true, now: Self.fixtureNow(.later)) { $0["device_name"] = "Kate's iPhone" }
        try await render("07-removal-this-phone") { width, presenter in Self.card(subject, screen).box(width: width, presenter: presenter) }
    }

    @Test func rotation() async throws {
        let screen = try Self.screen()
        let subject = try Self.removal(now: Self.fixtureNow(.later)) { $0["kind"] = "rotate-token" }
        try await render("08-token-rotation") { width, presenter in Self.card(subject, screen).box(width: width, presenter: presenter) }
    }

    @Test func merge() async throws {
        let screen = try Self.screen()
        let subject = try Self.merge()
        try await render("09-merge") { width, presenter in Self.card(subject, screen).box(width: width, presenter: presenter) }
    }

    @Test func resolved() async throws {
        let screen = try Self.screen()
        let approved = try Self.enrollment(now: Self.fixtureNow(.later))
        screen.record(.done, of: .approve, on: approved)
        let removed = try Self.removal(now: Self.fixtureNow(.later))
        let removedPresentation = DeviceApprovalCardPresentation.make(
            removed, resolution: .ended(state: "removed"), keyStatus: .ready(phoneKeyID: "k"),
            clock: DeviceApprovalClock(now: Self.fixtureNow(.later)))
        try await render("10-resolved") { width, presenter in
            .column([Self.card(approved, screen).box(width: width, presenter: presenter),
                     DeviceApprovalCardContent(presentation: removedPresentation).box(width: width)], gap: 10, width: width)
        }
    }

    /// The bell of a phone without an approval key: nothing for the key
    /// itself, and a request with its buttons and the sentence below them.
    @Test func aPhoneWithoutAKeyShowsARequestLikeAnyOther() async throws {
        let screen = try Self.screen()
        screen.model.actionKey = .setupNeeded
        screen.model.replaceEnrollments([try Self.enrollmentView(now: Self.fixtureNow(.first)) { _ in }])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let line = DeviceApprovalCardPresentation.firstAnswerLine
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            try await AppearanceProbe.withWindow(in: scene, category: category, make: {
                AttentionListController(model: AttentionModel(), account: .init(count: { screen.shownCount }, makeScreen: { screen }),
                                        clock: Self.fixedClock(.first), open: { _ in }, openAgent: { _ in })
            }) { window, _ in
                let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
                let approve = try #require(labels.firstIndex(of: "Approve"))
                let sentence = try #require(labels.firstIndex(of: line))
                #expect(approve < sentence)
                #expect(!labels.contains("Set up approvals"))
                #expect(!UIKitComparison.truncations(in: window).contains { $0.text == line })
            }
        }
    }

    @Test func keyConflict() async throws {
        let screen = try Self.screen()
        screen.model.actionKey = .successorRequired
        let subject = try Self.enrollment(now: Self.fixtureNow(.conflict))
        let conflict = try #require(DeviceApprovalKeyPresentation.make(.successorRequired))
        try await render("12-key-conflict") { width, presenter in
            .column([DeviceApprovalKeyCard(presentation: conflict).box(width: width),
                     Self.card(subject, screen).box(width: width, presenter: presenter)], gap: 10, width: width)
        }
    }

    @Test func outcomeUnknown() async throws {
        let screen = try Self.screen()
        let subject = try Self.enrollment(now: Self.fixtureNow(.last))
        screen.outcomes[subject.id] = .outcomeUnknown
        let changed = try Self.removal(now: Self.fixtureNow(.last))
        screen.outcomes[changed.id] = .cardChanged
        try await render("13-outcomes-unknown-and-changed") { width, presenter in
            .column([Self.card(subject, screen).box(width: width, presenter: presenter),
                     Self.card(changed, screen).box(width: width, presenter: presenter)], gap: 10, width: width)
        }
    }

    @Test func checkingAfterANotificationTap() async throws {
        let screen = try Self.screen()
        screen.model.pushOpening = DeviceApprovalPushOpening(
            kind: "device-approval-v1", noticeID: "01ARZ3NDEKTSV4RRFFQ69G5FAX", phase: .verifying)
        try await renderController("14-notification-checking") {
            DeviceApprovalOpeningSheet(screen: screen, clock: Self.fixedClock(.last), close: {})
        }
        screen.model.replaceEnrollments([try Self.enrollmentView(now: Self.fixtureNow(.last)) { _ in }])
        screen.model.pushOpening?.phase = .verified(cardID: .init(family: .approval, operationID: "01ARZ3NDEKTSV4RRFFQ69G5FAW"))
        try await renderController("15-notification-verified-card") {
            DeviceApprovalOpeningSheet(screen: screen, clock: Self.fixedClock(.last), close: {})
        }
        screen.model.replaceEnrollments([])
        try await renderController("20-notification-settled") {
            DeviceApprovalOpeningSheet(screen: screen, clock: Self.fixedClock(.last), close: {})
        }
        screen.model.pushOpening?.phase = .unavailable
        try await renderController("21-notification-unavailable") {
            DeviceApprovalOpeningSheet(screen: screen, clock: Self.fixedClock(.last), close: {})
        }
    }

    // MARK: Where they are mounted

    @Test func accountSectionInTheBellList() async throws {
        let screen = try Self.screen()
        screen.model.registeredDevices = [DeviceApprovalRegisteredDevice(
            x25519Hex: "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
            ed25519Hex: "8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394", name: "Old phone")]
        screen.model.replaceEnrollments([try Self.enrollmentView(now: Self.fixtureNow(.last)) { view in
            view["device_name"] = "Kate's MacBook Pro"
            view["platform"] = "macos"
            view["predecessor"] = Self.namedPredecessor
        }])
        let defaults = try #require(UserDefaults(suiteName: "device-approval-render-\(UUID().uuidString)"))
        let attention = AttentionModel(defaults: defaults)
        attention.otherAsks = [AgentPagePresentation.NeedsYouItem(
            source: .ask(requestID: "ask_render"), question: "Ship the release notes as drafted?", options: [],
            isBlocking: false, isHardToUndo: false,
            raisedAtMs: Int64(Self.fixtureNow(.last).addingTimeInterval(-1_800).timeIntervalSince1970 * 1_000))]
        try await renderController("16-bell-list-account-section") {
            ApprovalFixtureChildController {
                AttentionListController(model: attention, account: .init(count: { screen.shownCount }, makeScreen: { screen }),
                                        clock: Self.fixedClock(.last), open: { _ in }, openAgent: { _ in })
            }
        }
    }

    @Test func removeThisPhoneInSettings() async throws {
        let screen = try Self.screen()
        let content = SettingsPage.Content(email: "reader@example.com", phoneName: "Reader's phone", build: "Alfonso 1.1 (47)")
        for unknown in [false, true] {
            screen.removePhoneOutcome = unknown ? .outcomeUnknown : nil
            let labels = unknown ? ["Check again", "The removal may not have reached your account. It hasn't been confirmed."]
                : [DeviceApprovalRemovePhonePresentation.rowTitle]
            try await renderController("settings-removal-\(unknown ? "unknown" : "ready")", removalLabels: labels) {
                SettingsPage(content: content, phoneRemoval: RemoveThisPhoneRow(screen: screen, style: .settingsCard))
            }
        }
        try await renderController("18-remove-this-phone-sheet") { RemoveThisPhoneSheet(confirm: {}, keep: {}) }
    }

    @Test func settingsCardTapsOpenConfirmationOrReadAnUncertainRemoval() async throws {
        let service = FakeDeviceApprovalService()
        let screen = try Self.screen(service: service)
        let content = SettingsPage.Content(email: "reader@example.com", phoneName: "Reader's phone", build: "Alfonso 1.1 (47)")
        let page = SettingsPage(content: content, phoneRemoval: RemoveThisPhoneRow(screen: screen, style: .settingsCard))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, category: .accessibilityExtraLarge, make: { page }) { window, _ in
            @MainActor func scrollToRemoval() {
                let scroll = page.scroll
                scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height
                                                           + scroll.adjustedContentInset.bottom)), animated: false)
                window.layoutIfNeeded()
            }
            scrollToRemoval()
            #expect(!UIKitComparison.truncations(in: window).contains { $0.text == DeviceApprovalRemovePhonePresentation.rowTitle })
            try Self.tap(DeviceApprovalRemovePhonePresentation.rowTitle, in: window)
            try await readTestProgress("The removal sheet did not finish appearing") {
                guard let sheet = page.presentedViewController as? RemoveThisPhoneSheet else { return false }
                return sheet.viewIfLoaded?.window === window && !sheet.isBeingPresented && sheet.transitionCoordinator == nil
            }
            #expect(page.presentedViewController is RemoveThisPhoneSheet)
            #expect(await service.requests.isEmpty)
            try Self.tap(DeviceApprovalRemovePhonePresentation.keepTitle, in: window)
            try await readTestProgress("The removal sheet did not close") { page.presentedViewController == nil }
            #expect(await service.requests.isEmpty)

            screen.removePhoneOutcome = .outcomeUnknown
            try await readTestProgress("The removal row did not offer to check again") {
                window.layoutIfNeeded()
                scrollToRemoval()
                return WindowAccessibilityTree.contains(label: "Check again", in: window)
            }
            try Self.tap("Check again", in: window)
            try await readTestProgress("The removal read did not finish") {
                let requests = await service.requests
                return !requests.isEmpty && !screen.isRemovingPhone
            }
            let requests = await service.requests
            #expect(requests.contains { $0.path == "/v1/device/approvals" })
            #expect(requests.allSatisfy { $0.method == "GET" })
            #expect(page.presentedViewController == nil)
            #expect(screen.removePhoneOutcome == .outcomeUnknown)
        }
    }

    private static func tap(_ label: String, in window: UIWindow) throws {
        let button = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == label })
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
        let hit = window.hitTest(center, with: nil)
        try #require(hit === button || hit?.isDescendant(of: button) == true, "\(label) misses its center")
        button.sendActions(for: .touchUpInside)
    }

    // MARK: Samples

    /// A predecessor carrying the fingerprint of the samples' own target keys,
    /// so the registry row below can name it.
    private static let namedPredecessor: [String: Any] = [
        "device_id": "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
        "approval_generation": "7",
        "approval_fingerprint": "8b5391699779104ad11d3b6f1eac7bd57ff27610650560a3177a3da8b9dc8dd9",
    ]

    private static func screen(service: FakeDeviceApprovalService = FakeDeviceApprovalService()) throws -> DeviceApprovalScreenModel {
        let center = DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors())
        center.model.actionKey = .ready(phoneKeyID: DeviceApprovalVectors.approverKeyID)
        return DeviceApprovalScreenModel(center: center)
    }

    /// Re-times a sample view so it was asked twelve minutes ago and falls
    /// due in two days, as a fresh request would.
    private static func retime(_ view: inout [String: Any], deadlineKey: String, now clock: Date) {
        let now = Int64(clock.timeIntervalSince1970 * 1_000)
        view["created_at_ms"] = String(now - 12 * 60_000)
        view[deadlineKey] = String(now + 47 * 3_600_000)
    }

    private static func enrollmentView(now: Date, _ change: (inout [String: Any]) -> Void) throws -> DeviceApprovalEnrollmentView {
        var view = try DeviceApprovalVectors.noticePayload(0)["enrollment"] as? [String: Any] ?? [:]
        retime(&view, deadlineKey: "activate_after_ms", now: now)
        change(&view)
        return try DeviceApprovalEnrollmentView(json: DeviceApprovalVectors.json(view))
    }

    private static func enrollment(thisPhone: Bool = false, now: Date = fixtureNow(.first), _ change: (inout [String: Any]) -> Void = { _ in }) throws
        -> DeviceApprovalSubject
    {
        .enrollment(DeviceApprovalEnrollmentCard(view: try enrollmentView(now: now, change), noticeID: nil, isThisPhone: thisPhone))
    }

    private static func removal(thisPhone: Bool = false, now: Date = fixtureNow(.first), _ change: (inout [String: Any]) -> Void = { _ in }) throws
        -> DeviceApprovalSubject
    {
        var view = try DeviceApprovalVectors.noticePayload(2)["removal"] as? [String: Any] ?? [:]
        retime(&view, deadlineKey: "execute_after_ms", now: now)
        change(&view)
        return .removal(DeviceApprovalRemovalCard(
            view: try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(view)), noticeID: nil,
            isThisPhone: thisPhone))
    }

    private static func merge() throws -> DeviceApprovalSubject {
        var view = try DeviceApprovalVectors.noticePayload(4)["merge"] as? [String: Any] ?? [:]
        retime(&view, deadlineKey: "execute_after_ms", now: fixtureNow(.later))
        return .merge(DeviceApprovalMergeCard(
            view: try DeviceApprovalMergeView(json: DeviceApprovalVectors.json(view)), noticeID: nil))
    }

    private static func card(_ subject: DeviceApprovalSubject, _ screen: DeviceApprovalScreenModel) -> DeviceApprovalCardView {
        DeviceApprovalCardView(subject: subject, screen: screen, now: subject.fixtureCreatedAt.addingTimeInterval(12 * 60))
    }

    private enum CaptureStage { case first, later, conflict, last }

    // Freeze the dates from the hosted screen captures so replaying the
    // states later does not change their deadline and creation labels.
    private static func fixtureNow(_ stage: CaptureStage) -> Date {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let width = scene?.effectiveGeometry.coordinateSpace.bounds.width
        let minute: Int = switch width {
        case 820: stage == .first ? 43 : 44
        case 1180: stage == .first || stage == .later ? 46 : 47
        default: stage == .last ? 36 : 35
        }
        let start = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 4))!
        return start.addingTimeInterval(Double(minute * 60))
    }

    private static func fixedClock(_ stage: CaptureStage) -> AttentionClock {
        let now = fixtureNow(stage)
        return AttentionClock(now: { now }, sleep: { try await Task.sleep(for: $0) })
    }

    // MARK: Drawing

    private func render(_ name: String, _ content: @escaping (CGFloat, UIViewController) -> MenuBox) async throws {
        try await renderController(name) { ApprovalFixtureBoxController(content) }
    }

    private func renderController(_ name: String, removalLabels: [String]? = nil, make: @MainActor () -> UIViewController) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await DeviceApprovalReferenceCapture.compare("device-\(name)", scene: scene, removalLabels: removalLabels, make: make)
    }
}

private extension DeviceApprovalSubject {
    var fixtureCreatedAt: Date {
        switch self {
        case let .enrollment(card): card.createdAt
        case let .removal(card): card.createdAt
        case let .merge(card): card.createdAt
        }
    }
}

@MainActor
enum DeviceApprovalReferenceCapture {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/device-approval", isDirectory: true)
    static let artifacts = UIKitComparison.ReviewArtifacts(area: "device-approval").folder

    static func compare(_ name: String, scene: UIWindowScene, removalLabels: [String]? = nil,
                        make: @MainActor () -> UIViewController) async throws {
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry))
        let before = artifacts.appendingPathComponent("before", isDirectory: true)
        let after = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("after", isDirectory: true))
        let review = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("diff", isDirectory: true), referencePNGFolder: before)
        for style in [UIUserInterfaceStyle.light, .dark] {
            for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
                try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: make) { window, controller in
                    let capture = try UIKitComparison.capture(window)
                    let key = "\(name)-\(geometry)-\(style == .dark ? "dark" : "light")\(category == .large ? "" : "-axl")"
                    if FileManager.default.fileExists(atPath: before.path) {
                        try after.writeReferencePNG(capture.png, named: key)
                        try capture.writeAccessibility(to: after.folder, named: key)
                    }
                    checkTaps(in: controller.view, window: window, name: key)
                    if let removalLabels {
                        checkRemovalRowLayout(capture.accessibility, labels: removalLabels, in: controller)
                        let cut = UIKitComparison.truncations(in: window)
                        #expect(cut.isEmpty, "\(key): \(cut.map(\.description))")
                        return
                    }
                    let differences = try UIKitComparison.compare(window, referenceIn: fixtures, named: key, review: review, capture: capture,
                        adjustReference: { reference in
                            if name.hasPrefix("device-04-") || name.hasPrefix("device-06-") {
                                return codeSheetReadingOrder(reference)
                            }
                            return reference
                        })
                    #expect(differences.isEmpty, "\(key): \(differences.joined(separator: "; "))")
                }
            }
        }
    }

    private static func codeSheetReadingOrder(_ recorded: [UIKitComparison.Element]) -> [UIKitComparison.Element] {
        guard let fieldIndex = recorded.firstIndex(where: { $0.value != nil }),
              let warningIndex = recorded.firstIndex(where: { $0.label?.hasPrefix("Only approve if") == true ||
                  $0.label?.hasPrefix("If you didn't ask for this, cancel the request instead.") == true }) else { return recorded }
        var elements = recorded
        let field = elements.remove(at: fieldIndex)
        let warning = warningIndex - (fieldIndex < warningIndex ? 1 : 0)
        elements.insert(field, at: warning + 1)
        if let mismatch = elements.firstIndex(where: { $0.label?.hasPrefix("The code doesn't match.") == true }) {
            let element = elements.remove(at: mismatch)
            let currentField = elements.firstIndex(where: { $0.value != nil })!
            elements.insert(element, at: currentField + 1)
        }
        return elements.enumerated().map { index, element in
            var element = element
            element.readingOrder = index
            return element
        }
    }

    private static func checkRemovalRowLayout(_ elements: [UIKitComparison.Element], labels: [String], in controller: UIViewController) {
        let removal = elements.filter {
            $0.label == DeviceApprovalRemovePhonePresentation.rowTitle || $0.label == "Check again"
                || $0.label == "The removal may not have reached your account. It hasn't been confirmed."
        }
        #expect(removal.compactMap(\.label) == labels, "Only the current removal state should be in the accessibility tree")
        #expect(removal.first?.traits == UIAccessibilityTraits.button.rawValue)
        let anchors = ["Storage"] + labels + ["Alfonso 1.1 (47)"]
        let frames = anchors.compactMap { label in elements.first(where: { $0.label == label })?.frame }
        guard frames.count == anchors.count, let settings = controller as? SettingsPage else {
            Issue.record("The removal card or an adjacent Settings row lost its frame")
            return
        }
        for (first, second) in zip(frames, frames.dropFirst()) {
            // The extra Vault recovery row shifts the touching edges, which
            // can leave their converted coordinates one floating-point step apart.
            #expect(first.maxY <= second.minY.nextUp, "\(first) overlaps \(second) by \(first.maxY - second.minY) pt")
        }
        let scroll = settings.scroll
        let content = CGRect(origin: .zero, size: scroll.contentSize)
        for frame in frames {
            let local = UIAccessibility.convertToScreenCoordinates(.zero, in: scroll).origin
            let scrollFrame = frame.offsetBy(dx: -local.x, dy: -local.y)
            #expect(content.contains(scrollFrame))
        }
    }

    static func checkTaps(in view: UIView, window: UIWindow, name: String) {
        if let control = view as? UIControl, control.isEnabled, control.isUserInteractionEnabled,
           control.accessibilityLabel != nil {
            let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            var visible = window.bounds.contains(point)
            var ancestor: UIView? = control
            while let candidate = ancestor, visible {
                visible = !candidate.isHidden && candidate.alpha > 0.01 &&
                    (!candidate.clipsToBounds || candidate.bounds.contains(candidate.convert(point, from: window)))
                ancestor = candidate.superview
            }
            if visible {
                let hit = window.hitTest(point, with: nil)
                #expect(hit === control || hit?.isDescendant(of: control) == true, "\(name): \(control.accessibilityLabel ?? "control") misses its center")
            }
        }
        view.subviews.forEach { checkTaps(in: $0, window: window, name: name) }
    }
}

private final class ApprovalFixtureBoxController: UIViewController {
    private let make: (CGFloat, UIViewController) -> MenuBox

    init(_ make: @escaping (CGFloat, UIViewController) -> MenuBox) {
        self.make = make
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.backgroundColor = PaperPalette.paper
        let safe = view.safeAreaLayoutGuide.layoutFrame
        view.subviews.forEach { $0.removeFromSuperview() }
        let box = make(max(1, safe.width - 32), self)
        let row = box.make()
        row.frame = CGRect(origin: CGPoint(x: safe.minX + 16, y: safe.minY + 16), size: box.size)
        view.addSubview(row)
        view.accessibilityElements = [row]
    }
}

private final class ApprovalFixtureChildController: UIViewController {
    let child: UIViewController

    init(_ make: () -> UIViewController) {
        child = make()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        addChild(child)
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        child.view.frame = view.safeAreaLayoutGuide.layoutFrame
    }
}
