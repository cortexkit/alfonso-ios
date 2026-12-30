import CryptoKit
import Foundation
import LocalAuthentication
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct PresenceReviewSheetTests {
    private typealias Fixture = PresenceReviewFixture
    private static let hint = "Scroll to the end to approve."

    @Test func aShortReviewIsImmediatelyAnswerableAndSignsTheRecordedStatement() async throws {
        try await withRig { rig in
            let page = try await rig.show(Fixture.object("any_approve", "notice"))
            let approve = try #require(button(VerificationWords.approve, in: page))
            #expect(approve.isEnabled)
            #expect(approve.isDescendant(of: try #require(footer(in: page))))
            #expect(!texts(in: page).contains(Self.hint))
            #expect(texts(in: page).contains("Example Module on Studio asks:"))
            #expect(texts(in: page).contains("Expires in 4:50."))

            let labels = descendants(page.scroll).compactMap { $0 as? UILabel }
            for heading in [VerificationWords.title, "Enable example settings", "Example settings"] {
                #expect(labels.first { $0.text == heading }?.accessibilityTraits.contains(.header) == true)
            }
            let entry = try #require(descendants(page.scroll).first { $0.accessibilityLabel == "Sample setting, Example only" })
            #expect(entry.isAccessibilityElement)
            let code = try #require(labels.first { $0.text == "Check code D40-B2D" }?.accessibilityAttributedLabel)
            #expect(code.attribute(.accessibilitySpeechSpellOut, at: "Check code ".utf16.count, effectiveRange: nil) as? Bool == true)

            approve.sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { await rig.computer.writes.count == 1 })
            let wire = try #require(await rig.computer.writes.first)
            let expected = try Fixture.answer(Fixture.object("any_approve"))
            #expect(wire.method == FedOperation.presenceAnswer.rawValue)
            #expect(wire.keys == ["request_id", "signature", "statement"])
            #expect(wire.text["request_id"] == expected["request_id"])
            let statement = Data(try #require(wire.text["statement"]).utf8)
            #expect(statement == Data(try #require(expected["statement"]).utf8))
            let key = try rig.signer.publicKeyX963()
            #expect(try SecretSignature.isValid(Fixture.signature(wire.text), for: statement, publicKey: key))
            try #require(await WatchTestSupport.eventually { rig.root.presentedViewController == nil })
            let context = try await contextUsed(by: rig.signer)
            #expect(context.localizedReason == VerificationWords.title)
            #expect(!context.wasInvalidated)
        }
    }

    @Test(arguments: [16, 17, 18, 19, 20])
    func daemonServiceSamplesUseTheRecordedAskerAndDeadline(_ number: Int) async throws {
        let samples = try DaemonReviewFixture.ServiceSamples.load()
        #expect(samples.service_reviews.map(\.number) + samples.reserved_module_names.map(\.number) == [16, 17, 18, 19, 20])
        var notice = try Fixture.object("any_approve", "notice")
        notice["computer_name"] = samples.computer_name
        notice["expires_at_ms"] = samples.expires_at_ms
        let expires = Date(timeIntervalSince1970: Double(samples.expires_at_ms) / 1_000)
        notice["remaining_ms"] = Int64(expires.timeIntervalSince(Fixture.receipt.wall) * 1_000)

        if let sample = samples.service_reviews.first(where: { $0.number == number }) {
            notice["request_id"] = sample.request_id
            notice["summary"] = sample.summary
            notice["review_digest"] = sample.review_digest
            notice["review"] = sample.review
            notice["asked_by"] = "CortexKit"
            notice["opened_by"] = samples.opened_by
            try await replayServiceSample(notice, asker: "CortexKit", expires: expires, number: number)
        } else {
            let sample = try #require(samples.reserved_module_names.first { $0.number == number })
            let displayName = sample.catalog.display_name
            // These samples record the daemon's catalog projection, not canonical bytes.
            // The daemon uses that same projected name for both fields in the review header.
            notice["asked_by"] = displayName
            notice["opened_by"] = displayName
            notice = try documentNotice(basedOn: notice, title: sample.summary,
                sections: [["heading": "What will happen", "entries": [["label": sample.summary]]]])
            try await replayServiceSample(notice, asker: displayName, expires: expires, number: number)

            // The original manifest name cannot replace the bound asker in the carrier.
            notice["asked_by"] = sample.manifest.display_name
            try await replayServiceSample(notice, asker: nil, expires: expires, number: number)
        }
    }

    private func replayServiceSample(_ notice: Fixture.Object, asker: String?, expires: Date, number: Int) async throws {
        try await withRig { rig in
            let page = try await rig.show(notice)
            let deadline = page.prompt.lifetime.deadline
            let countdown = try #require(deadline.countdown)
            #expect(deadline.wall == nil)
            let remaining = try #require(notice["remaining_ms"] as? Int64)
            #expect(countdown == page.prompt.now().monotonic + .milliseconds(remaining))
            if let asker {
                let request = try #require(page.prompt.request.review, "Service sample \(number) was refused")
                #expect(request.askedBy == asker)
                #expect(request.openedBy == notice["opened_by"] as? String)
                #expect(texts(in: page).contains("\(asker) on Studio asks:"))
                scrollToEnd(page, in: rig.window)
                try await readyAtEnd(page, in: rig.window)
                // The phone's date hasn't reached the end yet; the countdown has.
                let atExpiry = OperatorPresenceMoment(monotonic: countdown, wall: expires.addingTimeInterval(-60))
                #expect(request.statement(for: .approve, at: atExpiry) == nil)
                #expect(request.statement(for: .decline, at: atExpiry) == nil)
                #expect(request.unsignedDeclineParameters(matching: request.facts, at: atExpiry) == nil)
            } else {
                #expect(page.prompt.request.unavailable != nil, "Service sample \(number) accepted a mismatched asker")
                #expect(!texts(in: page).contains { $0.hasSuffix(" asks:") })
                #expect(button(VerificationWords.approve, in: page) == nil)
            }
            #expect(button("Decline", in: page)?.isEnabled == true)
            rig.clock.advance(wallTo: expires)
            try await readTestProgress("Service sample \(number) did not expire") {
                rig.window.layoutIfNeeded()
                return page.prompt.pastDeadline && button("Decline", in: page)?.isEnabled != true
            }
            #expect(button(VerificationWords.approve, in: page)?.isEnabled != true)
            #expect(button("Close without answering", in: page)?.isEnabled == true)
            #expect(await rig.computer.attempts == 0)
        }
    }

    @Test func reachingTheLastEntryUnlocksOnceAndAChangedReviewStartsOver() async throws {
        let boundary = try daemonBoundary()
        try await withRig { rig in
            let page = try await rig.show(boundary)
            let approve = try #require(button(VerificationWords.approve, in: page))
            #expect(!approve.isEnabled)
            #expect(texts(in: page).contains(Self.hint))
            approve.sendActions(for: .touchUpInside)
            #expect(await rig.computer.writes.isEmpty)
            #expect(await rig.signer.signed.isEmpty)

            page.scroll.contentOffset.y = page.scroll.bounds.height / 2
            rig.window.layoutIfNeeded()
            #expect(button(VerificationWords.approve, in: page)?.isEnabled == false)
            scrollToEnd(page, in: rig.window)
            try await readTestProgress("The last entry did not unlock the pinned approval") {
                rig.window.layoutIfNeeded()
                return button(VerificationWords.approve, in: page)?.isEnabled == true
            }
            #expect(!texts(in: page).contains(Self.hint))
            page.scroll.contentOffset.y = 0
            rig.window.layoutIfNeeded()
            #expect(button(VerificationWords.approve, in: page)?.isEnabled == true)

            let replacement = try maximumRows(replacing: boundary)
            let next = try await rig.show(replacement, replacing: page)
            #expect(next.prompt.request.id == page.prompt.request.id)
            #expect(next.prompt.request.review?.digest != page.prompt.request.review?.digest)
            #expect(next.scroll.contentOffset.y == 0)
            #expect(button(VerificationWords.approve, in: next)?.isEnabled == false)
            #expect(texts(in: next).contains(Self.hint))
            #expect(await rig.computer.writes.isEmpty)
        }
    }

    @Test func accessibilitySizesPutTheAnswersAfterTheReviewWithoutAHint() async throws {
        try await withRig(category: .accessibilityExtraExtraExtraLarge) { rig in
            let page = try await rig.show(Fixture.object("any_approve", "notice"))
            #expect(footer(in: page) == nil)
            #expect(!texts(in: page).contains(Self.hint))
            let entry = try #require(descendants(page.scroll).first { $0.accessibilityLabel == "Sample setting, Example only" })
            let approve = try #require(button(VerificationWords.approve, in: page))
            let decline = try #require(button("Decline", in: page))
            let close = try #require(button("Close without answering", in: page))
            #expect(approve.isDescendant(of: page.scroll) && approve.isEnabled)
            #expect(entry.convert(entry.bounds, to: page.scroll).maxY <= approve.convert(approve.bounds, to: page.scroll).minY)
            #expect(approve.convert(approve.bounds, to: page.scroll).maxY <= decline.convert(decline.bounds, to: page.scroll).minY)
            #expect(decline.convert(decline.bounds, to: page.scroll).maxY <= close.convert(close.bounds, to: page.scroll).minY)
            scrollToEnd(page, in: rig.window)
            #expect(!texts(in: page).contains(Self.hint))
            #expect(approve.convert(approve.bounds, to: page.view).maxY > 0)
        }
    }

    @Test func unavailableReviewsUseOnlySafeOuterFieldsForDisplayAndDecline() async throws {
        try await withRig { rig in
            var notice = try Fixture.object("any_approve", "notice")
            notice["asked_by"] = "Different Module"
            let mismatch = try await rig.show(notice)
            #expect(!texts(in: mismatch).contains { $0.hasSuffix(" asks:") })
            #expect(button(VerificationWords.approve, in: mismatch) == nil)
            #expect(button("Decline", in: mismatch)?.isEnabled == true)

            notice["asked_by"] = "Example Module"
            notice["review_digest"] = String(repeating: "0", count: 64)
            let badDigest = try await rig.show(notice, replacing: mismatch)
            #expect(texts(in: badDigest).contains("This phone can't show this request. Approve it on Studio."))
            #expect(texts(in: badDigest).contains("Example Module on Studio asks:"))
            #expect(!texts(in: badDigest).contains { $0.contains("Example Computer") || $0.hasPrefix("Check code ") })
            #expect(button("Close without answering", in: badDigest)?.isEnabled == true)
            #expect(button(VerificationWords.approve, in: badDigest) == nil)

            var mispaired = try Fixture.object("any_approve", "other_device", "notice")
            mispaired["review_digest"] = notice["review_digest"]
            let noDecline = try await rig.show(mispaired, replacing: badDigest)
            #expect(button("Decline", in: noDecline) == nil)
            #expect(button("Close without answering", in: noDecline)?.isEnabled == true)
            #expect(await rig.computer.writes.isEmpty)

            let fallback = try await rig.show(notice, replacing: noDecline)
            try #require(button("Decline", in: fallback)).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { await rig.computer.writes.count == 1 })
            #expect(await rig.computer.writes.first?.keys == ["answer", "request_id"])
            #expect(await rig.signer.signed.isEmpty)
        }
    }

    @Test func declineUsesTheRecordedUnsignedRequestWithoutUnlocking() async throws {
        try await withRig { rig in
            let page = try await rig.show(Fixture.object("unsigned_decline", "notice"))
            try #require(button("Decline", in: page)).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { await rig.computer.writes.count == 1 })
            let answer = try #require(await rig.computer.writes.first)
            #expect(answer.method == FedOperation.presenceAnswer.rawValue)
            #expect(answer.keys == ["answer", "request_id"])
            #expect(try answer.text == Fixture.answer(Fixture.object("unsigned_decline")))
            #expect(await rig.signer.signed.isEmpty)
        }
    }

    @Test func theDeadlineClosesTheAnswerGateWhileSigningIsStillPending() async throws {
        let signer = try RecordingPresenceSigner(hold: true)
        defer { Task { await signer.release() } }
        try await withRig(signer: signer) { rig in
            let page = try await rig.show(Fixture.object("expired", "notice"))
            try #require(button(VerificationWords.approve, in: page)).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { await signer.signingIsHeld })
            let context = try await contextUsed(by: signer)
            #expect(!context.wasInvalidated)
            let deadline = try #require(page.prompt.lifetime.deadline.countdown)
            rig.clock.advance(to: deadline)
            try await readTestProgress("The review did not acknowledge the deadline while the signer was held") {
                rig.window.layoutIfNeeded()
                return page.prompt.pastDeadline && button(VerificationWords.approve, in: page)?.isEnabled == false
            }
            #expect(context.wasInvalidated)
            rig.watch.send(.notice(try Fixture.bytes(Fixture.object("expired", "ended"))))
            await signer.release()
            try #require(await WatchTestSupport.eventually { await signer.finishedCancelled })
            #expect(texts(in: page).contains("Expires in 0:00."))
            #expect(button("Decline", in: page)?.isEnabled == false)
            #expect(button("Close without answering", in: page)?.isEnabled == true)
            #expect(await rig.computer.writes.isEmpty)
        }
    }

    @Test func aWaitingKeyClosesAnOpenOwnerCheckWithoutAnswering() async throws {
        let signer = try RecordingPresenceSigner(hold: true)
        defer { Task { await signer.release() } }
        let owner = ApprovalStandingOwner()
        let counts = try ApprovalStandingSamples.reply("counts")
        let waits = try ApprovalStandingSamples.reply("waits")
        var body = counts
        var reads = 0
        owner.use(.init(session: { 1 }, call: { method, params, session, mayLeave in
            #expect(method == .approvalKeyStanding && params.isEmpty && session == 1 && mayLeave())
            reads += 1
            return body
        }, register: { _, _, _ in
            Issue.record("A presence sheet should not register the approval key")
            return .refused
        }))
        owner.sessionIs(try ApprovalStandingSamples.session())
        try await withRig(signer: signer, standingOwner: owner) { rig in
            let page = try await rig.show(Fixture.object("any_approve", "notice"))
            try #require(await WatchTestSupport.eventually { owner.standing == .counts })
            try #require(button(VerificationWords.approve, in: page)).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { await signer.signingIsHeld })
            let context = try await contextUsed(by: signer)
            body = waits
            owner.frontIs(nil)
            owner.frontIs(.verify(request: page.prompt.request.id))
            try await readTestProgress("The new standing did not close the check") {
                rig.window.layoutIfNeeded()
                return context.wasInvalidated && button(VerificationWords.approve, in: page) == nil
                    && button("Close", in: page)?.isEnabled == true
            }
            #expect(button("Decline", in: page) == nil)
            #expect(reads == 2)
            await signer.release()
            try #require(await WatchTestSupport.eventually { await signer.finishedCancelled })
            #expect(await rig.computer.attempts == 0)
        }
    }

    @Test func theTurkishVerificationNoteFitsAtTheLargestTextSize() async throws {
        let category = UIContentSizeCategory.accessibilityExtraExtraExtraLarge
        try await withRig(category: category) { rig in
            let page = try await rig.show(Fixture.object("any_approve", "notice"))
            let words = try ApprovalStanding.verify(.waits, words: .onThisDevice(computer: "Studio", languages: ["tr"]))
            let heading = try #require(words.words)
            page.prompt.keyStanding = words
            page.refresh()
            rig.window.layoutIfNeeded()
            scrollToEnd(page, in: rig.window)
            #expect(heading.title.language == "tr")
            let visible = descendants(page.scroll).compactMap { ($0 as? UILabel)?.text }
            let sentence = CauseText(now: .now)
            #expect(visible.contains(sentence.string(heading.title)))
            let note = [heading.title, heading.line].compactMap { $0 }.map(sentence.string)
            #expect(!UIKitComparison.truncations(in: rig.window).contains { note.contains($0.text) })
            #expect(button(VerificationWords.approve, in: page) == nil)
        }
    }

    enum SigningCancellation: CaseIterable { case replacement, withdrawal, sessionEnd, background }

    @Test(arguments: SigningCancellation.allCases)
    func cancellingAnOpenReviewInvalidatesItsSigningContext(_ cancellation: SigningCancellation) async throws {
        let signer = try RecordingPresenceSigner(hold: true)
        defer { Task { await signer.release() } }
        try await withRig(signer: signer) { rig in
            let notice = try Fixture.object("any_approve", "notice")
            let page = try await rig.show(notice)
            try #require(button(VerificationWords.approve, in: page)).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { await signer.signingIsHeld })
            let context = try await contextUsed(by: signer)
            #expect(!context.wasInvalidated)

            switch cancellation {
            case .replacement:
                let changed = try documentNotice(basedOn: notice, title: "Change different settings",
                    sections: [["heading": "Example settings", "entries": [["label": "Other setting"]]]])
                let replacement = try await rig.show(changed, replacing: page)
                #expect(replacement.prompt.request.id == page.prompt.request.id)
            case .withdrawal:
                rig.watch.send(WatchTestSupport.notice(["request_id": page.prompt.request.id, "ended": "withdrawn"]))
            case .sessionEnd:
                rig.watch.send(WatchTestSupport.ended(ManagementWatchEnd.sessionLost))
            case .background:
                rig.presentation.updateState(.background)
            }
            #expect(await WatchTestSupport.eventually { context.wasInvalidated })
            await signer.release()
            try #require(await WatchTestSupport.eventually { await signer.finishedCancelled })
            await WatchTestSupport.settle()
            #expect(await rig.computer.attempts == 0)
        }
    }

    private func contextUsed(by signer: RecordingPresenceSigner) async throws -> ReviewAuthenticationProbe {
        let context = await signer.reviewContext
        return try #require(context?.value as? ReviewAuthenticationProbe)
    }

    @Test func boundaryRowsHaveTheirFinalHeightBeforeViewsAreMounted() async throws {
        let boundary = try daemonBoundary()
        for notice in [boundary, try maximumRows(replacing: boundary)] {
            try await withRig { rig in
                let page = try await rig.show(notice)
                let request = try #require(page.prompt.request.review)
                let entries = request.review.sections.flatMap(\.entries)
                let measuredHeight = page.scroll.contentSize.height
                let initiallyMounted = page.scroll.viewsConfigured
                #expect(entries.count > 32)
                #expect(initiallyMounted < entries.count)
                #expect(measuredHeight > CGFloat(entries.count) * 17)
                #expect(descendants(page.view).compactMap { $0 as? UIScrollView } == [page.scroll])
                let first = try #require(entries.first)
                let drawn = try #require(descendants(page.scroll).compactMap { $0 as? UILabel }.first { $0.text == first.label })
                let needed = drawn.sizeThatFits(CGSize(width: drawn.bounds.width, height: .greatestFiniteMagnitude)).height
                #expect(drawn.bounds.height == ceil(needed))
                scrollToEnd(page, in: rig.window)
                try await readTestProgress("The premeasured end did not mount") {
                    rig.window.layoutIfNeeded()
                    return button(VerificationWords.approve, in: page)?.isEnabled == true
                }
                #expect(page.scroll.contentSize.height == measuredHeight)
                #expect(page.scroll.viewsConfigured > initiallyMounted)
                #expect(texts(in: page).contains(try #require(entries.last).label))
            }
        }
    }

    @Test func noShippedSourceOptsTheWatchInToReviews() throws {
        // Reviews stay off until the switch-on change wires the session's hello
        // features (presence-review-v1) into the live watch; until then it keeps
        // its existing parameters.
        let root = TestFolders.repository
        let helper = try NSRegularExpression(pattern: #"\bOperatorPresenceSubscription\s*\.\s*parameters\s*\("#)
        for target in ["Alfonso", "AlfonsoShare", "AlfonsoNotificationService"] {
            let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(target),
                                                                     includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(helper.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) == nil,
                        "Review watch opt-in used by \(file.lastPathComponent)")
            }
        }
    }

    @Test func captureReviewSheetReferences() async throws {
        guard let folder = try TestRenders.folder("phone-review-confirmation") else { return }
        let full = try referenceNotice()
        let device = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        if device.traitCollection.userInterfaceIdiom == .pad {
            try await withRig { rig in
                rig.root.view.backgroundColor = PaperPalette.paper
                let page = try await rig.show(full)
                let frame = page.view.convert(page.view.bounds, to: rig.window)
                #expect(frame.width == 620)
                #expect(abs(frame.midX - rig.window.bounds.midX) < 1)
                #expect(frame.minY > 0 && frame.maxY < rig.window.bounds.maxY)
                #expect(button(VerificationWords.approve, in: page)?.isEnabled == true)
                try capture("06-ipad", page, in: rig.window, folder: folder)
            }
            return
        }
        try await withRig { rig in
            let page = try await rig.show(full)
            try capture("01-iphone-top", page, in: rig.window, folder: folder)
            scrollToEnd(page, in: rig.window)
            try await readyAtEnd(page, in: rig.window)
            try capture("02-iphone-light-end", page, in: rig.window, folder: folder)
        }
        try await withRig(style: .dark) { rig in
            let page = try await rig.show(full)
            scrollToEnd(page, in: rig.window)
            try await readyAtEnd(page, in: rig.window)
            try capture("03-iphone-dark-end", page, in: rig.window, folder: folder)
        }
        try await withRig(category: .accessibilityExtraExtraExtraLarge) { rig in
            let page = try await rig.show(full)
            try capture("04a-iphone-largest-text-top", page, in: rig.window, folder: folder)
            scrollToEnd(page, in: rig.window)
            try capture("04b-iphone-largest-text-end", page, in: rig.window, folder: folder)
        }
        var unavailable = full
        unavailable["review_digest"] = String(repeating: "0", count: 64)
        try await withRig { rig in
            let page = try await rig.show(unavailable)
            try capture("05-iphone-cant-show", page, in: rig.window, folder: folder)
        }
        try await withRig { rig in
            let page = try await rig.show(referenceNotice(short: true))
            try capture("07-iphone-short", page, in: rig.window, folder: folder)
        }
    }

    private func readyAtEnd(_ page: OperatorPresenceSheet, in window: UIWindow) async throws {
        try await readTestProgress("The review did not unlock at the end") {
            window.layoutIfNeeded()
            return button(VerificationWords.approve, in: page)?.isEnabled == true
        }
    }

    private func capture(_ name: String, _ page: OperatorPresenceSheet, in window: UIWindow, folder: URL) throws {
        page.view.layoutIfNeeded()
        let reference = try UIKitComparison.capture(window)
        try reference.png.write(to: folder.appendingPathComponent("\(name).png"))
        try reference.writeAccessibility(to: folder, named: name)
    }

    private func referenceNotice(short: Bool = false) throws -> Fixture.Object {
        var notice = try Fixture.object("any_approve", "notice")
        notice["asked_by"] = "Browser and Computer Use"
        let calendar: [[String: String]] = [
            ["label": "Work", "detail": "iCloud · ada@example.com"], ["label": "Family"],
            ["label": "Research", "detail": "iCloud · ada@example.com"],
            ["label": "Conferences", "detail": "Subscribed calendar"],
        ]
        let messages: [[String: String]] = [
            ["label": "Chats with Ayşe"], ["label": "Chats with Ben", "detail": "+1 202 555 0142"],
            ["label": "Chats with Celia", "detail": "celia@example.com"], ["label": "Chats with Devi"],
            ["label": "Chats with Hana", "detail": "+1 202 555 0176"], ["label": "Chats with Jules"],
        ]
        var sections: [Fixture.Object] = [
            ["heading": "Calendar · read and change", "entries": short ? Array(calendar.prefix(2)) : calendar],
            ["heading": "Messages · read", "entries": short ? Array(messages.prefix(1)) : messages],
        ]
        if !short {
            sections.append(["heading": "Reminders · read", "entries": [["label": "Today"], ["label": "Paper revisions"],
                ["label": "Lab supplies", "detail": "Shared with the research team"], ["label": "Fieldwork"]]])
        }
        return try documentNotice(basedOn: notice, title: "Turn on \(short ? 2 : 3) abilities for Research Fonso", sections: sections)
    }

    @MainActor private struct Rig {
        let window: UIWindow
        let root: UIViewController
        let computer: PresenceTestComputer
        let watch: ScriptedWatch
        let clock: ReviewClock
        let signer: RecordingPresenceSigner
        let presentation: OperatorPresencePresentation

        func show(_ notice: Fixture.Object, replacing previous: OperatorPresenceSheet? = nil) async throws -> OperatorPresenceSheet {
            watch.send(.notice(try Fixture.bytes(notice)))
            try await readTestProgress("The live watch did not open the review sheet") {
                guard let page = root.presentedViewController as? OperatorPresenceSheet, page !== previous,
                      page.transitionCoordinator == nil, page.viewIfLoaded?.window === window,
                      page.prompt.setup != .checking else { return false }
                window.layoutIfNeeded()
                return page.scroll.contentSize.height > 0
            }
            let page = try #require(root.presentedViewController as? OperatorPresenceSheet)
            window.layoutIfNeeded()
            return page
        }
    }

    private func withRig(style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large,
                         signer: RecordingPresenceSigner? = nil, standingOwner: ApprovalStandingOwner? = nil,
                         run: (Rig) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let signer = try signer ?? RecordingPresenceSigner()
        let suite = "presence-review.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: { UIViewController() }) { window, _ in
            let root = try #require(window.rootViewController)
            let computer = PresenceTestComputer()
            let clock = ReviewClock()
            let facts = PresenceWireFixture.facts
            let approval = ConfigConsentKeyRegistry.Registration(facts: facts, keyFingerprint: "test", session: 1)
            let approvals = OperatorPresenceService.Approvals(current: { _ in approval }, facts: { _, _ in facts },
                signer: { _ in signer }, setUp: { _ in }, makeReviewContext: { ReviewAuthenticationProbe() })
            let standings = standingOwner.map { ApprovalStandings(owners: [computer.computer().id: $0]) }
            let presentation = OperatorPresencePresentation(root: root, approvals: approvals, closedDefaults: defaults,
                timing: clock.timing, machineIDs: { [:] }, standings: standings, computers: { [computer.computer()] })
            defer { presentation.stop() }
            presentation.updateState(.foregroundActive)
            try #require(await WatchTestSupport.eventually { await computer.watches.first != nil })
            let watch = try #require(await computer.watches.first)
            try await run(Rig(window: window, root: root, computer: computer, watch: watch, clock: clock, signer: signer,
                              presentation: presentation))
        }
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func texts(in page: OperatorPresenceSheet) -> [String] {
        descendants(page.view).compactMap { ($0 as? UILabel)?.text }
    }

    private func footer(in page: OperatorPresenceSheet) -> UIView? {
        page.view.subviews.first { $0.accessibilityIdentifier == "presence.review.footer" }
    }

    private func button(_ title: String, in page: OperatorPresenceSheet) -> PaperButton? {
        descendants(page.view).compactMap { $0 as? PaperButton }.first { $0.title == title }
    }

    private func scrollToEnd(_ page: OperatorPresenceSheet, in window: UIWindow) {
        let scroll = page.scroll
        scroll.contentOffset.y = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        window.layoutIfNeeded()
    }

    private func daemonBoundary() throws -> Fixture.Object {
        let sample = try #require(DaemonReviewFixture.cases("canonical-size-boundary").first { $0.name == "at-limit" })
        let recorded = try #require(sample.canonicalization())
        #expect(recorded["canonical_bytes"] as? Int == 65_536)
        var notice = try Fixture.object("any_approve", "notice")
        let fields = try #require(recorded["fields"] as? Fixture.Object)
        notice.merge(fields) { _, value in value }
        notice["summary"] = try sample.canonicalDocument()["summary"]
        notice["review"] = recorded["canonical"]
        notice["review_digest"] = recorded["review_digest"]
        return notice
    }

    private func maximumRows(replacing notice: Fixture.Object) throws -> Fixture.Object {
        let sections: [Fixture.Object] = (0..<5).map { index in
            ["heading": "Settings \(index + 1)", "entries": Array(repeating: ["label": "x"], count: index < 4 ? 1_000 : 96)]
        }
        return try documentNotice(basedOn: notice, title: "Apply settings", sections: sections)
    }

    private func documentNotice(basedOn notice: Fixture.Object, title: String, sections: [Fixture.Object]) throws -> Fixture.Object {
        var header = notice.filter { ["request_id", "expires_at_ms", "computer_name", "opened_by", "asked_by"].contains($0.key) }
        header["format"] = "operator-review-canonical/v1"
        header["summary"] = title
        header["review"] = ["format": "operator-review/v1", "title": title, "sections": sections] as Fixture.Object
        let canonical = try #require(SecretCanonicalJSON.encode(header))
        var frame = notice
        frame["summary"] = title
        frame["review"] = canonical.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        frame["review_digest"] = Hex.lowercase(Data(SHA256.hash(data: canonical)))
        return frame
    }
}

private final class ReviewAuthenticationProbe: LAContext {
    private let invalidated = LockedValue(false)
    var wasInvalidated: Bool { invalidated.withLock { $0 } }

    override func invalidate() {
        invalidated.withLock { $0 = true }
        super.invalidate()
    }
}

private final class ReviewClock: Sendable {
    private let time = LockedValue(PresenceReviewFixture.receipt)

    func advance(to monotonic: ContinuousClock.Instant) {
        time.withLock { $0 = .init(monotonic: monotonic, wall: $0.wall) }
    }

    func advance(wallTo wall: Date) {
        time.withLock { $0 = .init(monotonic: $0.monotonic + .seconds(wall.timeIntervalSince($0.wall)), wall: wall) }
    }

    var timing: OperatorPresenceService.Timing {
        .init(now: { self.time.withLock { $0.wall } }, monotonicNow: { self.time.withLock { $0.monotonic } },
              sleepUntilCountdown: { deadline in
                  while self.time.withLock({ $0.monotonic }) < deadline { try await Task.sleep(for: .milliseconds(5)) }
              })
    }
}
