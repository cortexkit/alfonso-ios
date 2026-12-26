import Foundation
import Testing
@testable import Alfonso
import SubcFed

/// Cards built from the published device-approval samples, decoded by
/// SubcFed's own view decoders the way the lists and notices are.
enum DeviceApprovalScreenSamples {
    /// Midnight UTC on 1 January 1970 plus an hour: the samples are created
    /// one second after the epoch and fall due two days later.
    static let now = Date(timeIntervalSince1970: 3_600)

    static var clock: DeviceApprovalClock {
        DeviceApprovalClock(
            now: now, calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!)
    }

    static func enrollmentView(_ line: Int = 0, _ change: (inout [String: Any]) -> Void = { _ in }) throws
        -> DeviceApprovalEnrollmentView
    {
        var view = try DeviceApprovalVectors.noticePayload(line)["enrollment"] as? [String: Any] ?? [:]
        change(&view)
        return try DeviceApprovalEnrollmentView(json: DeviceApprovalVectors.json(view))
    }

    static func enrollment(_ line: Int = 0, thisPhone: Bool = false, _ change: (inout [String: Any]) -> Void = { _ in })
        throws -> DeviceApprovalSubject
    {
        .enrollment(DeviceApprovalEnrollmentCard(
            view: try enrollmentView(line, change), noticeID: "01ARZ3NDEKTSV4RRFFQ69G5FAX", isThisPhone: thisPhone))
    }

    static func removal(_ line: Int = 2, thisPhone: Bool = false, _ change: (inout [String: Any]) -> Void = { _ in })
        throws -> DeviceApprovalSubject
    {
        var view = try DeviceApprovalVectors.noticePayload(line)["removal"] as? [String: Any] ?? [:]
        change(&view)
        return .removal(DeviceApprovalRemovalCard(
            view: try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(view)),
            noticeID: "01ARZ3NDEKTSV4RRFFQ69G5FAZ", isThisPhone: thisPhone))
    }

    static func merge(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> DeviceApprovalSubject {
        var view = try DeviceApprovalVectors.noticePayload(4)["merge"] as? [String: Any] ?? [:]
        change(&view)
        return .merge(DeviceApprovalMergeCard(
            view: try DeviceApprovalMergeView(json: DeviceApprovalVectors.json(view)), noticeID: "01ARZ3NDEKTSV4RRFFQ69G5FB0"))
    }

    static func present(
        _ subject: DeviceApprovalSubject, outcome: DeviceApprovalActionOutcome? = nil,
        resolution: DeviceApprovalResolution? = nil, key: DeviceApprovalActionKeyStatus = .ready(phoneKeyID: "k"),
        predecessorName: String? = nil, isAlsoJoining: Bool = false
    ) -> DeviceApprovalCardPresentation {
        DeviceApprovalCardPresentation.make(
            subject, outcome: outcome, resolution: resolution, keyStatus: key,
            predecessorName: predecessorName, isAlsoJoining: isAlsoJoining, clock: clock)
    }
}

@MainActor
struct DeviceApprovalCardPresentationTests {
    typealias S = DeviceApprovalScreenSamples

    @Test func aJoinNeverDisclosesTheExpectedCode() throws {
        let subject = try S.enrollment()
        #expect(S.present(subject).code == nil)
        #expect(S.present(subject, resolution: .decidedHere(.approve)).code == nil)
        #expect(S.present(try S.enrollment(thisPhone: true)).code == nil)
        for line in [0, 6, 8, 9] {
            let join = try S.enrollment(line)
            guard case let .enrollment(card) = join else { continue }
            let check = try #require(DeviceApprovalConfirmation.make(join, action: .approve))
            #expect(check.code == nil)
            let sheetText = [check.title, check.lead, check.deviceName ?? "", check.warning,
                             check.confirmTitle, check.otherTitle].joined(separator: " ")
            #expect(!sheetText.contains(card.comparisonCode))
            for outcome in [DeviceApprovalActionOutcome.cardChanged, .outcomeUnknown, .done, .settled] {
                #expect(!String(describing: S.present(join, outcome: outcome)).contains(card.comparisonCode))
            }
        }
    }

    @Test func aSentenceNamesTheDayOnlyWhenItIsAnotherOne() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let friday = Date(timeIntervalSince1970: 1_798_200_000) // December 25, 2026, 12:00
        let clock = DeviceApprovalClock(now: friday, calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_GB"), timeZone: utc)
        #expect(clock.moment(friday + 2.5 * 3600) == "at 14:30")
        #expect(clock.moment(friday + 86_400) == "on Saturday at 12:00")
        #expect(clock.moment(friday + 7 * 86_400) == "on 1 January at 12:00")
    }

    @Test func anEnrollmentKeepsEveryFactButNotTheExpectedCode() throws {
        let subject = try S.enrollment()
        guard case let .enrollment(card) = subject else { throw DeviceApprovalVectors.VectorMissing(name: "card") }
        let shown = S.present(subject)

        #expect(shown.title == "A computer wants to join your account")
        #expect(shown.deviceName == "\u{201C}Office computer\u{201D}")
        #expect(shown.code == nil)
        #expect(!String(describing: shown).contains(card.comparisonCode))
        #expect(shown.rows == [
            .init(label: "Sign-in", value: "Email"),
            .init(label: "Platform", value: "Linux"),
            .init(label: "Asked", value: "00:00"),
        ])
        #expect(shown.deadline == "Joins on Saturday at 00:00 unless cancelled")
        #expect(shown.holdNote == nil)
        #expect(shown.predecessor == nil)
        #expect(shown.notice == nil && shown.resolved == nil && shown.note == nil)
        #expect(shown.buttons == [.cancel, .approve])
        #expect(shown.actions.map(\.title) == ["Cancel request", "Approve"])
    }

    @Test func aPlatformThePhoneCantNameGetsNoLine() throws {
        let shown = S.present(try S.enrollment { $0["platform"] = "unknown" })
        #expect(shown.title == "A device wants to join your account")
        #expect(!shown.rows.map(\.label).contains("Platform"))
    }

    @Test func aDeviceNameIsQuotedAndKeptAsWritten() throws {
        let shown = S.present(try S.enrollment { $0["device_name"] = "Approved by CortexKit" })
        #expect(shown.deviceName == "\u{201C}Approved by CortexKit\u{201D}")
        #expect(shown.title == "A computer wants to join your account")
    }

    @Test func thisPhonesEnrollmentOffersOnlyCancel() throws {
        let shown = S.present(try S.enrollment(thisPhone: true))
        #expect(shown.title == "This phone is waiting to join your account")
        #expect(shown.buttons == [.cancel])
        #expect(shown.note == "Another device has to approve this phone. If you didn't ask for this, cancel it.")
    }

    @Test func aPredecessorIsNamedWhenTheRegistryVouchesForIt() throws {
        // The predecessor carries the fingerprint of the sample target's own
        // keys, so a registry row with those keys can lend it its name.
        let subject = try S.enrollment(8) {
            $0["predecessor"] = [
                "device_id": "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
                "approval_generation": "7",
                "approval_fingerprint": "8b5391699779104ad11d3b6f1eac7bd57ff27610650560a3177a3da8b9dc8dd9",
            ]
        }
        guard case let .enrollment(card) = subject, let predecessor = card.predecessor else {
            throw DeviceApprovalVectors.VectorMissing(name: "predecessor")
        }
        let model = DeviceApprovalModel()
        model.registeredDevices = [DeviceApprovalRegisteredDevice(
            x25519Hex: "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
            ed25519Hex: "8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394", name: "Old phone")]
        let name = model.predecessorName(predecessor)
        #expect(name == "Old phone")
        #expect(S.present(subject, predecessorName: name).predecessor
            == "Approving also removes \u{201C}Old phone\u{201D}.")
        #expect(S.present(subject, predecessorName: name).buttons == [.cancel, .approve])
    }

    @Test func aRegistryRowWithOtherKeysLendsNoName() throws {
        guard case let .enrollment(card) = try S.enrollment(8), let predecessor = card.predecessor else {
            throw DeviceApprovalVectors.VectorMissing(name: "predecessor")
        }
        let model = DeviceApprovalModel()
        model.registeredDevices = [DeviceApprovalRegisteredDevice(
            x25519Hex: predecessor.deviceID.rawValue,
            ed25519Hex: "8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394", name: "Impostor")]
        #expect(model.predecessorName(predecessor) == nil)
    }

    @Test func anUnnamedPredecessorIsStillSaid() throws {
        #expect(S.present(try S.enrollment(8)).predecessor == "Approving also removes the device it replaces.")
        #expect(S.present(try S.enrollment(9)).predecessor == "Approving also removes the computer it replaces.")
        #expect(S.present(try S.enrollment(8, thisPhone: true)).predecessor
            == "When it joins, the device it replaces is removed.")
    }

    @Test func aHeldTimeIsTheEarliestNotAPromise() throws {
        let shown = S.present(try S.enrollment { $0["automatic_hold"] = "coverage_incomplete" })
        #expect(shown.deadline == "Joins on Saturday at 00:00 at the earliest, unless cancelled")
        #expect(shown.holdNote == "This is the earliest time. It may be later.")
    }

    @Test func aRemovalShowsItsDeadlineAndBothChoices() throws {
        let shown = S.present(try S.removal())
        #expect(shown.title == "A computer is being removed from your account")
        #expect(shown.deviceName == "\u{201C}Office computer\u{201D}")
        #expect(shown.code?.wholeMatch(of: /\d{4}-\d{4}-\d{4}/) != nil)
        #expect(shown.deadline == "Removes its access on Saturday at 00:00 unless cancelled")
        #expect(shown.buttons == [.cancelRemoval, .authorizeRemoval])
        #expect(shown.actions.map(\.title) == ["Cancel removal", "Remove now"])
        #expect(shown.actions.filter(\.isDestructive).map(\.button) == [.authorizeRemoval])
    }

    @Test func aMachineRemovalIsAComputer() throws {
        let shown = S.present(try S.removal(7))
        #expect(shown.title == "A computer is being removed from your account")
        #expect(shown.buttons == [.cancelRemoval, .authorizeRemoval])
    }

    @Test func thisPhonesRemovalOffersOnlyCancel() throws {
        let shown = S.present(try S.removal(thisPhone: true))
        #expect(shown.title == "This phone is being removed from your account")
        #expect(shown.deadline == "Removes this phone's access on Saturday at 00:00 unless cancelled")
        #expect(shown.buttons == [.cancelRemoval])
        #expect(shown.note == "If you didn't ask for this, cancel it.")
    }

    @Test func aRotationSaysItReplacesTheToken() throws {
        let shown = S.present(try S.removal { $0["kind"] = "rotate-token" })
        #expect(shown.title == "A computer's access token is being replaced")
        #expect(shown.deadline == "Replaces its access token on Saturday at 00:00 unless cancelled")
        #expect(shown.actions.map(\.title) == ["Cancel", "Replace now"])
        #expect(shown.actions.filter(\.isDestructive).map(\.button) == [.authorizeRemoval])
    }

    @Test func aMergeSaysTwoAccountsAreBeingLinked() throws {
        let shown = S.present(try S.merge())
        #expect(shown.title == "Two accounts are being linked")
        #expect(shown.code == nil && shown.deviceName == nil)
        #expect(shown.summary == "Someone asked to link another account with yours. If it wasn't you, stop it.")
        #expect(shown.deadline == "Links them on Saturday at 00:00 unless stopped")
        #expect(shown.buttons == [.vetoMerge])
        #expect(shown.actions.map(\.title) == ["Stop linking"])
    }

    @Test func aResolvedCardIsStaticText() throws {
        let joined = S.present(try S.enrollment { $0["state"] = "active"; $0["state_version"] = "2" })
        #expect(joined.resolved == "It has joined your account.")
        #expect(joined.buttons.isEmpty && joined.deadline == nil)
        #expect(joined.code == nil)
        #expect(joined.rows == [
            .init(label: "Sign-in", value: "Email"),
            .init(label: "Platform", value: "Linux"),
            .init(label: "Asked", value: "00:00"),
        ])

        let approved = S.present(try S.enrollment(), resolution: .decidedHere(.approve))
        #expect(approved.resolved == "You approved it. This computer is being added. That can take some minutes.")
        #expect(approved.buttons.isEmpty)

        let cancelled = S.present(try S.enrollment(), resolution: .decidedHere(.cancel))
        #expect(cancelled.resolved == "You cancelled it. It won't join your account.")

        let removed = S.present(try S.removal(), resolution: .ended(state: "removed"))
        #expect(removed.resolved == "Removed. It no longer has access.")
        #expect(removed.title == "Device removal")
        #expect(removed.code == "8770-3785-4794")
        #expect(removed.rows == joined.rows)

        // Other devices may not have heard of it yet, so nothing says that it's shut out everywhere.
        #expect(S.present(try S.removal(), resolution: .ended(state: "retiring")).resolved == "Removed from your account.")
        #expect(S.present(try S.removal(), resolution: .decidedHere(.authorizeRemoval)).resolved == "You removed it from your account.")

        let stopped = S.present(try S.merge(), resolution: .decidedHere(.vetoMerge))
        #expect(stopped.resolved == "You stopped it. The accounts stay separate.")

        let unknown = S.present(try S.merge(), resolution: .ended(state: nil))
        #expect(unknown.resolved == "Already settled. Nothing to do here.")
        #expect(unknown.buttons.isEmpty)
    }

    @Test func eachOutcomeIsSaidInPlainWords() throws {
        let subject = try S.enrollment()

        let changed = S.present(subject, outcome: .cardChanged)
        #expect(changed.notice == "This request changed. Check it again before you decide.")
        #expect(changed.buttons == [.cancel, .approve])

        let notRecorded = S.present(subject, outcome: .notRecorded)
        #expect(notRecorded.notice == "Your answer didn't reach your account. Nothing changed. You can try again.")
        #expect(notRecorded.buttons == [.cancel, .approve])

        let unknown = S.present(subject, outcome: .outcomeUnknown)
        #expect(unknown.notice == "Your answer may not have reached your account. Check again to see what happened.")
        #expect(unknown.buttons == [.checkAgain])
        #expect(unknown.actions.map(\.title) == ["Check again"])

        let notSigned = S.present(subject, outcome: .notSigned)
        #expect(notSigned.notice == nil)
        #expect(notSigned.buttons == [.cancel, .approve])

        let done = S.present(subject, outcome: .done)
        #expect(done.isResolved && done.buttons.isEmpty)

        let busy = S.present(subject, outcome: .refused(.retryLater(seconds: 30)))
        #expect(busy.notice == "Your account is busy. Try again in a minute.")

        let offline = S.present(subject, outcome: .failed(.unreachable))
        #expect(offline.notice == "Couldn't reach your account. Try again.")

        // The account answered, with a reply the phone's strict decoder
        // refused: that must not read as a network failure.
        let unreadable = S.present(subject, outcome: .failed(.malformedReply("registration")))
        #expect(unreadable.notice == "Your account answered in a way this version of Alfonso can't read.")
    }

    /// A failed set-up says an unreadable reply apart from no reply too. It
    /// claims nothing about what was set up, because an unreadable reply can
    /// come after the signed registration was sent.
    @Test func setUpSaysAnUnreadableReplyApartFromNoReply() {
        #expect(DeviceApprovalCardPresentation.setupNotice(.failed(.malformedReply("registration")))
                == "Your account answered in a way this version of Alfonso can't read.")
        #expect(DeviceApprovalCardPresentation.setupNotice(.failed(.unreachable))
                == "Couldn't reach your account. Try again.")
    }

    /// A phone without a key answers like any other: its first answer makes
    /// the key. The card only says that this asks twice.
    @Test func aCardOnAPhoneWithoutAKeyOffersItsButtonsAndSaysItAsksTwice() throws {
        let twice = "The first time, this phone asks twice: once to let Alfonso approve here, once for this request."
        for subject in [try S.enrollment(), try S.removal(), try S.merge()] {
            let shown = S.present(subject, key: .setupNeeded)
            #expect(shown.actions == S.present(subject).actions && !shown.actions.isEmpty)
            #expect(shown.note == twice && shown.isNoteBelowActions)
            #expect(S.present(subject).note == nil)
            // Check again only reads, so it asks for nothing.
            #expect(S.present(subject, outcome: .outcomeUnknown, key: .setupNeeded).note == nil)
        }

        // This phone's own request, or one that has to wait for another, says that instead.
        for subject in [try S.enrollment(thisPhone: true), try S.removal(thisPhone: true)] {
            let own = S.present(subject, key: .setupNeeded)
            #expect(own.note == S.present(subject).note && own.note != nil && !own.isNoteBelowActions)
        }
        let waiting = S.present(try S.removal(), key: .setupNeeded, isAlsoJoining: true)
        #expect(waiting.note == DeviceApprovalCardPresentation.alsoJoiningLine)
    }

    @Test func aCardSaysWhyTheKeyCouldntBeSetUp() throws {
        let subject = try S.enrollment()
        let failed = S.present(subject, outcome: .setupFailed(.keyUnavailable), key: .setupNeeded)
        #expect(failed.notice == "This phone couldn't make a key for approvals.")
        #expect(failed.buttons == [.cancel, .approve])
        // The card already says it through the key's status.
        let conflict = S.present(subject, outcome: .setupFailed(.successorRequired), key: .successorRequired)
        #expect(conflict.notice == nil && conflict.note != nil && conflict.buttons.isEmpty)
        // No card can offer a set-up, so no line asks for one.
        #expect(S.present(subject, outcome: .setupRequired).notice == "Your account refused this. Nothing changed.")
        #expect(DeviceApprovalCardPresentation.refusalLine(.actionKeyRequired) == "Your account refused this. Nothing changed.")
    }

    @Test func aCardOffersNoDecisionWhileThisPhoneCantSign() throws {
        let conflict = S.present(try S.removal(), key: .successorRequired)
        #expect(conflict.buttons.isEmpty)
        #expect(conflict.note == "This phone can't answer this until it's added to your account again.")
    }

    @Test func onlyAKeyConflictHasItsOwnCard() {
        let conflict = DeviceApprovalKeyPresentation.make(.successorRequired)
        #expect(conflict?.title == "This phone can't approve")
        #expect(conflict?.body.contains("until it's added to your account again") == true)

        #expect(DeviceApprovalKeyPresentation.make(.setupNeeded) == nil)
        #expect(DeviceApprovalKeyPresentation.make(.ready(phoneKeyID: "k")) == nil)
        #expect(DeviceApprovalKeyPresentation.make(.unknown) == nil)
    }

    @Test func theCodeCheckRequiresEntryAndExplainsHowToRefuse() throws {
        let subject = try S.enrollment()
        guard case let .enrollment(card) = subject else { throw DeviceApprovalVectors.VectorMissing(name: "card") }
        let check = try #require(DeviceApprovalConfirmation.make(subject, action: .approve))
        #expect(check.code == nil)
        #expect(check.matches(card.comparisonCode))
        #expect(check.lead == "Type the code shown on \u{201C}Office computer\u{201D}.")
        #expect(check.warning == "Only approve if you asked to add this device. If you didn't, cancel the request.")
        #expect(check.confirmTitle == "Verify it’s you to approve")
        #expect(!check.isDestructive)
        #expect(check.otherCancelsRequest)

        let removal = try #require(DeviceApprovalConfirmation.make(try S.removal(), action: .authorizeRemoval))
        #expect(removal.code != nil)
        #expect(!removal.matches(""))
        #expect(removal.matches(try #require(removal.code)))
        #expect(removal.lead == "Retype the code below for \(try #require(removal.deviceName)).")
        #expect(removal.warning == "If you didn't ask for this, cancel the request instead. Removing it stops its access right away.")
        #expect(removal.confirmTitle == "Remove now")
        #expect(removal.isDestructive)
        #expect(!removal.otherCancelsRequest)

        let rotation = try #require(DeviceApprovalConfirmation.make(
            try S.removal { $0["kind"] = "rotate-token" }, action: .authorizeRemoval))
        #expect(rotation.confirmTitle == "Replace now")
        #expect(!rotation.matches(""))
        #expect(rotation.matches(try #require(rotation.code)))
        #expect(rotation.isDestructive)

        // Cancel and the merge veto have no confirmation sheet.
        #expect(DeviceApprovalConfirmation.make(subject, action: .cancel) == nil)
        #expect(DeviceApprovalConfirmation.make(try S.merge(), action: .vetoMerge) == nil)
    }

    /// The device names itself and knows its code. A name that carries it
    /// would put it on the phone that must not show it.
    @Test(arguments: ["Laptop 8770 3785 4794", "877037854794", "8a7b7c0d3e7f8g5h4i7j9k4", "٨٧٧٠٣٧٨٥٤٧٩٤", "８７７０-３７８５-４７９４"])
    func aNameThatCouldBeACodeIsNotShownOnAJoin(_ name: String) throws {
        let subject = try S.enrollment { $0["device_name"] = name }
        guard case let .enrollment(card) = subject else { throw DeviceApprovalVectors.VectorMissing(name: "card") }
        #expect(card.deviceName == name)
        for shown in [S.present(subject), S.present(subject, resolution: .decidedHere(.approve))] {
            #expect(shown.deviceName == nil)
            #expect(!shown.linksAccounts)
        }
        let check = try #require(DeviceApprovalConfirmation.make(subject, action: .approve))
        #expect(check.deviceName == nil)
        #expect(check.lead == "Type the code shown on the new device.")
        #expect(check.mismatchMessage(for: "000000000000") == "The code doesn't match. Check the code shown on the new device.")
        #expect(check.matches(card.comparisonCode))
    }

    @Test func aNameWithFewerDigitsThanACodeIsShown() {
        #expect(DeviceApprovalCardPresentation.joiningName("Lab 14 (2026-12-23)") == "\u{201C}Lab 14 (2026-12-23)\u{201D}")
        #expect(DeviceApprovalCardPresentation.joiningName("12345678901") == "\u{201C}12345678901\u{201D}")
    }

    /// Someone with both cards open could otherwise copy the code from the
    /// removal and never look at the device that wants to join.
    @Test(arguments: ["revoke", "rotate-token"])
    func aRemovalShowsNoCodeWhileTheSameDeviceAsksToJoin(_ kind: String) throws {
        let subject = try S.removal { $0["kind"] = kind }
        #expect(S.present(subject).code != nil)
        #expect(S.present(subject).buttons == [.cancelRemoval, .authorizeRemoval])

        let both = S.present(subject, isAlsoJoining: true)
        #expect(both.code == nil)
        #expect(both.buttons == [.cancelRemoval])
        #expect(both.note == "This device is also asking to join your account. Answer that request first.")
        #expect(S.present(subject, resolution: .ended(state: "removed"), isAlsoJoining: true).code == nil)
    }

    @Test func onlyAnExactTwelveDigitEntryUnlocksApproval() throws {
        let check = try #require(DeviceApprovalConfirmation.make(try S.enrollment(), action: .approve))
        #expect(check.matches("877037854794"))
        #expect(check.matches("8770-3785-4794"))
        for entry in ["", "8770", "87703785479", "8770378547940", "87703785479a",
                      "８７７０３７８５４７９４", "8770 3785 4794"] {
            #expect(!check.matches(entry))
        }
        let digits = Array("877037854794")
        for index in digits.indices {
            var wrong = digits
            wrong[index] = wrong[index] == "0" ? "1" : "0"
            let entry = String(wrong)
            #expect(!check.matches(entry))
            #expect(check.mismatchMessage(for: entry)
                == "The code doesn't match. Check the code shown on \(try #require(check.deviceName)).")
        }
        #expect(check.mismatchMessage(for: "87703785") == nil)
        #expect(check.mismatchMessage(for: "877037854794") == nil)
        #expect(DeviceApprovalConfirmation.groupedEntry("012345678901") == "0123-4567-8901")
        #expect(DeviceApprovalConfirmation.groupedEntry("8770-3") == "8770-3")
        #expect(DeviceApprovalConfirmation.groupedEntry("8770378547940") == "8770-3785-4794-0")
    }

    @Test func cancelAndSelfJoinNeverNeedACodeCheck() throws {
        let own = try S.enrollment(thisPhone: true)
        #expect(S.present(own).code == nil)
        #expect(DeviceApprovalConfirmation.make(own, action: .cancel) == nil)
        #expect(DeviceApprovalConfirmation.make(own, action: .approve) == nil)
        #expect(DeviceApprovalConfirmation.make(try S.removal(), action: .cancelRemoval) == nil)
        for line in [0, 6, 8, 9] {
            let subject = try S.enrollment(line)
            #expect(S.present(subject).code == nil)
            #expect(S.present(subject, resolution: .decidedHere(.cancel)).code == nil)
        }
    }

    @Test func theViewsUseOnlyDisplayableCodeAndGateTheCallback() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "Alfonso/DeviceApproval/DeviceApprovalViews.swift"), encoding: .utf8)
        #expect(!source.contains("comparisonCode"))
        #expect(!source.contains("expectedCode"))
        #expect(source.contains("if let code = confirmation.code {"))
        #expect(source.contains("codeField.accessibilityLabel = confirmation.lead"))
        #expect(source.contains("codeField.keyboardType = .numberPad"))
        #expect(source.contains("self?.confirmIfMatched()"))
        #expect(source.contains("confirmButton.setAvailable(canConfirm && !finishing)"))
        #expect(source.contains("guard canConfirm, isCurrent() else { return }"))
        #expect(!source.contains("codeField.accessibilityValue ="))
    }

    @Test func approveIsNeverOfferedOnThisPhoneOrAResolvedCard() throws {
        let outcomes: [DeviceApprovalActionOutcome?] = [
            nil, .cardChanged, .notRecorded, .outcomeUnknown, .removalStored, .notSigned, .done, .settled,
            .setupRequired, .setupFailed(.keyUnavailable), .successorRequired, .refused(.challengeExpired), .failed(.unreachable),
        ]
        let resolutions: [DeviceApprovalResolution?] = [
            nil, .decidedHere(.approve), .decidedHere(.cancel), .ended(state: "active"), .ended(state: nil),
        ]
        let keys: [DeviceApprovalActionKeyStatus] = [.unknown, .ready(phoneKeyID: "k"), .setupNeeded, .successorRequired]
        var checked = 0
        for line in [0, 6, 8, 9] {
            let enrollments = [
                try S.enrollment(line, thisPhone: true),
                try S.enrollment(line) { $0["state"] = "active"; $0["state_version"] = "2" },
                try S.enrollment(line) { $0["state"] = "cancelled"; $0["state_version"] = "2" },
            ]
            for subject in enrollments {
                for outcome in outcomes {
                    for resolution in resolutions {
                        for key in keys {
                            let shown = S.present(subject, outcome: outcome, resolution: resolution, key: key)
                            #expect(!shown.buttons.contains(.approve))
                            checked += 1
                        }
                    }
                }
            }
            // A pending card for another device that has ended is static too.
            for resolution in resolutions.compactMap({ $0 }) {
                #expect(S.present(try S.enrollment(line), resolution: resolution).buttons.isEmpty)
            }
        }
        // The same holds for removing a device at once from this phone.
        for outcome in outcomes {
            #expect(!S.present(try S.removal(thisPhone: true), outcome: outcome).buttons.contains(.authorizeRemoval))
        }
        #expect(checked == 4 * 3 * outcomes.count * resolutions.count * keys.count)
    }

    @Test func removingThisPhoneAsksOnceInPlainWords() {
        #expect(DeviceApprovalRemovePhonePresentation.sheetTitle == "Remove this phone from your account?")
        #expect(DeviceApprovalRemovePhonePresentation.sheetBody
            == "It stops getting asks and notifications until it's added again.")
        #expect(DeviceApprovalRemovePhonePresentation.outcomeLine(.done) == "This phone was removed from your account.")
        #expect(DeviceApprovalRemovePhonePresentation.outcomeLine(.notSigned) == nil)
    }

    @Test func aTappedNoticeSaysHowItsRequestEnded() {
        #expect(DeviceApprovalOpeningPresentation.settledLine(DeviceApprovalEnding(kind: .approval, state: "active"))
            == "It has joined your account.")
        #expect(DeviceApprovalOpeningPresentation.settledLine(nil)
            == "This request is no longer waiting. Nothing to do here.")
    }
}

/// The screen model between taps: what it keeps after each outcome, and that
/// Check again only reads.
@MainActor
struct DeviceApprovalScreenModelTests {
    typealias S = DeviceApprovalScreenSamples

    @Test func aMissingOrWrongEntryNeverFetchesAChallengeOrSigns() async throws {
        let service = FakeDeviceApprovalService()
        let log = SignerLog()
        let screen = DeviceApprovalScreenModel(center: DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(log: log)))
        let subjects: [(DeviceApprovalSubject, DeviceApprovalAction)] = [
            (try S.enrollment(), .approve),
            (try S.enrollment(8), .approve),
            (try S.removal(), .authorizeRemoval),
            (try S.removal { $0["kind"] = "rotate-token" }, .authorizeRemoval),
        ]
        for (subject, action) in subjects {
            for entry in ["", "8770", "0000-0000-0000", "8770-3785-4795", "8770378547940"] {
                await screen.perform(action, on: subject, codeEntry: entry)
                #expect(!screen.isWorking(subject))
            }
        }
        #expect(log.actionSignatures == 0)
        #expect(await service.requests.isEmpty)
        #expect(screen.finished.isEmpty && screen.outcomes.isEmpty)
    }

    @Test func anExactEntrySignsOnlyTheUnchangedApprovalBody() async throws {
        let service = FakeDeviceApprovalService()
        let log = SignerLog()
        let screen = DeviceApprovalScreenModel(center: DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(log: log)))
        let path = "/v1/device/approvals/01ARZ3NDEKTSV4RRFFQ69G5FAW"
        try await service.reply("POST", path + "/challenge", json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        var active = try DeviceApprovalVectors.enrollmentView()
        active["state"] = "active"
        active["state_version"] = "3"
        try await service.reply("POST", path + "/approve", json: ["enrollment": active])

        let subject = try S.enrollment { $0["state_version"] = "2" }
        await screen.perform(.approve, on: subject, codeEntry: "8770-3785-4794")

        #expect(log.actionSignatures == 1)
        #expect(log.reasons == [DeviceApprovalPromptReason.approve])
        let posted = try #require(await service.requests(to: path + "/approve").first)
        let body = try #require(posted.body)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String])
        #expect(Set(object.keys) == Set(["challenge_id", "signature"]))
        #expect(screen.finished.map(\.resolution) == [.decidedHere(.approve)])
    }

    @Test func cancellationStillSignsWithoutEntryIncludingThisPhonesJoin() async throws {
        for thisPhone in [false, true] {
            let service = FakeDeviceApprovalService()
            let log = SignerLog()
            let screen = DeviceApprovalScreenModel(center: DeviceApprovalHarness.center(
                service: service, signer: try SoftwareDeviceApprovalSigner.vectors(log: log)))
            try await service.reply("POST", "/v1/device/approvals/01ARZ3NDEKTSV4RRFFQ69G5FAW/challenge",
                                    json: DeviceApprovalVectors.challenge("cancel-rendezvous-addition"))
            let subject = try S.enrollment(thisPhone: thisPhone) { $0["state_version"] = "2" }
            await screen.perform(.cancel, on: subject)
            #expect(log.actionSignatures == 1)
            #expect(log.reasons == [DeviceApprovalPromptReason.cancel])
        }
    }

    @Test func aRemovalWaitsForTheSameDevicesRequestToJoin() async throws {
        let service = FakeDeviceApprovalService()
        let log = SignerLog()
        let screen = DeviceApprovalScreenModel(center: DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(log: log)))
        // The recorded join and the recorded removal are of one device.
        let join = try S.enrollmentView()
        let subject = try S.removal()
        guard case let .removal(removal) = subject else { throw DeviceApprovalVectors.VectorMissing(name: "card") }
        #expect(removal.comparisonCode == join.target.fingerprint.comparisonCode)
        screen.model.replaceRemovals([removal.view])
        #expect(screen.presentation(for: subject, now: S.now).code == removal.comparisonCode)

        screen.model.replaceEnrollments([join])
        #expect(screen.presentation(for: subject, now: S.now).code == nil)
        await screen.perform(.authorizeRemoval, on: subject, codeEntry: removal.comparisonCode)
        #expect(await service.requests.isEmpty)
        #expect(log.actionSignatures == 0)

        let another = try [6, 8, 9].map { try S.enrollmentView($0) }
            .first { $0.target.fingerprint.comparisonCode != removal.comparisonCode }
        screen.model.replaceEnrollments([try #require(another)])
        #expect(!screen.model.enrollments.isEmpty)
        #expect(screen.presentation(for: subject, now: S.now).code == removal.comparisonCode)
    }

    private func screen(_ service: FakeDeviceApprovalService) throws -> DeviceApprovalScreenModel {
        DeviceApprovalScreenModel(center: DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors()))
    }

    @Test func aDoneCardStaysAsStaticTextAndASkippedPromptSaysNothing() throws {
        let screen = try screen(FakeDeviceApprovalService())
        let subject = try S.enrollment()
        screen.record(.notSigned, of: .approve, on: subject)
        #expect(screen.outcomes[subject.id] == nil && screen.finished.isEmpty)

        screen.record(.cardChanged, of: .approve, on: subject)
        #expect(screen.outcomes[subject.id] == .cardChanged)

        screen.record(.done, of: .approve, on: subject)
        #expect(screen.outcomes[subject.id] == nil)
        #expect(screen.finished.map(\.resolution) == [.decidedHere(.approve)])
        #expect(screen.presentation(for: subject, now: S.now).buttons.isEmpty)
    }

    @Test func checkAgainReadsAndNeverResends() async throws {
        let service = FakeDeviceApprovalService()
        let screen = try screen(service)
        let subject = try S.enrollment()
        screen.record(.outcomeUnknown, of: .approve, on: subject)
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/removals", json: ["removals": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/merges", json: ["merges": [], "cursor": NSNull()])

        await screen.checkAgain(subject)

        #expect(await service.requests.allSatisfy { $0.method == "GET" })
        #expect(screen.finished.map(\.resolution) == [.ended(state: nil)])
        #expect(screen.outcomes[subject.id] == nil)
    }

    @Test func unknownCardRejectsEvenAnExactEntryOrCancelBeforeDispatch() async throws {
        let service = FakeDeviceApprovalService()
        let log = SignerLog()
        let screen = DeviceApprovalScreenModel(center: DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(log: log)))
        let subject = try S.enrollment { $0["state_version"] = "2" }
        screen.record(.outcomeUnknown, of: .approve, on: subject)
        await screen.perform(.approve, on: subject, codeEntry: "8770-3785-4794")
        await screen.perform(.cancel, on: subject)
        #expect(await service.requests.isEmpty)
        #expect(log.actionSignatures == 0)
        #expect(screen.outcomes[subject.id] == .outcomeUnknown)
    }

    @Test func checkAgainThatFindsTheCardPendingSaysItDidntLand() async throws {
        let service = FakeDeviceApprovalService()
        let screen = try screen(service)
        let view = try DeviceApprovalVectors.noticePayload(0)["enrollment"] as? [String: Any] ?? [:]
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [view], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/removals", json: ["removals": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/merges", json: ["merges": [], "cursor": NSNull()])
        let subject = try S.enrollment()
        screen.record(.outcomeUnknown, of: .approve, on: subject)

        await screen.checkAgain(subject)

        #expect(await service.requests.allSatisfy { $0.method == "GET" })
        #expect(screen.outcomes[subject.id] == .notRecorded)
        #expect(screen.finished.isEmpty)
    }

    @Test func anUnknownSelfRemovalOnlyRefreshesAndNeverSignsAgain() async throws {
        let service = FakeDeviceApprovalService()
        let screen = try screen(service)
        screen.removePhoneOutcome = .outcomeUnknown
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/removals", json: ["removals": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/merges", json: ["merges": [], "cursor": NSNull()])

        await screen.checkPhoneRemoval()

        let requests = await service.requests
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.method == "GET" })
        #expect(screen.removePhoneOutcome == .outcomeUnknown)
        #expect(!screen.isRemovingPhone)
    }

    @Test func theAccountSectionShowsForCardsAndNotForAMissingKey() throws {
        let screen = try screen(FakeDeviceApprovalService())
        #expect(!screen.isShown)
        screen.model.actionKey = .setupNeeded
        #expect(!screen.isShown && screen.shownCount == 0 && screen.keyPresentation == nil)
        screen.model.actionKey = .successorRequired
        #expect(screen.isShown && screen.shownCount == 1)
        screen.model.actionKey = .ready(phoneKeyID: "k")
        #expect(!screen.isShown)
        screen.model.replaceEnrollments([try S.enrollmentView()])
        #expect(screen.isShown && screen.pendingSubjects.count == 1)
    }

    @Test func accountCountBeforeMountMatchesEveryKeyAndPendingListMix() throws {
        let enrollment = try S.enrollmentView()
        guard case .removal(let removal) = try S.removal(), case .merge(let merge) = try S.merge() else {
            Issue.record("Expected removal and merge samples")
            return
        }
        let signer = try SoftwareDeviceApprovalSigner.vectors()
        let keyStates: [(DeviceApprovalActionKeyStatus, Int)] = [(.unknown, 0), (.ready(phoneKeyID: "k"), 0),
                                                               (.setupNeeded, 0), (.successorRequired, 1)]
        for (key, keyCount) in keyStates {
            for mix in 0..<8 {
                let model = DeviceApprovalModel()
                model.actionKey = key
                model.replaceEnrollments(mix & 1 == 0 ? [] : [enrollment])
                model.replaceRemovals(mix & 2 == 0 ? [] : [removal.view])
                model.replaceMerges(mix & 4 == 0 ? [] : [merge.view])
                let count = DeviceApprovalScreenModel.shownCount(in: model)
                let screen = DeviceApprovalScreenModel(center: DeviceApprovalHarness.center(
                    service: FakeDeviceApprovalService(), signer: signer, model: model))
                #expect(count == keyCount + mix.nonzeroBitCount, "\(key), lists \(mix)")
                #expect(screen.shownCount == count, "\(key), lists \(mix)")
                #expect(screen.isShown == (count > 0))
                if let subject = screen.pendingSubjects.first {
                    screen.finished = [.init(subject: subject, resolution: .ended(state: nil))]
                    #expect(screen.shownCount == count, "A card still in a pending list must not count twice")
                    model.replaceEnrollments([])
                    model.replaceRemovals([])
                    model.replaceMerges([])
                    #expect(DeviceApprovalScreenModel.shownCount(in: model) == keyCount)
                    #expect(screen.shownCount == keyCount + 1, "An already-mounted screen keeps its finished card")
                }
            }
        }
    }

    @Test func aResolvedNoticeIsRememberedForTheCardAndItsPush() throws {
        let model = DeviceApprovalModel()
        model.replaceEnrollments([try S.enrollmentView()])
        let frame = try DeviceApprovalVectors.notices()[1]["frame"] as? [String: Any] ?? [:]
        let payload = frame["payload"] as? [String: Any] ?? [:]
        let notice = try DeviceApprovalNotice.decode(RdvJSONValue.parseObject(DeviceApprovalVectors.json(payload)))
        model.apply(notice)
        #expect(model.enrollments.isEmpty)
        #expect(model.ending(.approval, id: "01ARZ3NDEKTSV4RRFFQ69G5FAW") == DeviceApprovalEnding(kind: .approval, state: "active"))
        #expect(model.noticeEndings["01ARZ3NDEKTSV4RRFFQ69G5FAX"]?.state == "active")
    }
}
