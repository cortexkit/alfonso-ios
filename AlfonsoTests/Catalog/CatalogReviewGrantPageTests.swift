import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The page of a review whose ticks need a signature, as the person sees and presses it.
@MainActor @Suite(.serialized)
struct CatalogReviewGrantPageTests: AsyncPredicateTestWaits {
    private typealias S = ReviewSamples
    private typealias Host = PermissionSigningPageTestsHelpers.Host

    private static let plain = "Install, then verify it’s you"
    private static let signs = "Install with Face ID"
    private static let onceMore = "studio then asks once more, because not all of this comes from CortexKit."
    private static let changed = "This changed in the meantime."
    private static let onlyAda = [S.first: [S.ada], S.second: [String]()]
    private static let guest = "agent_00000000000000ff"

    private func host(_ phone: ReviewPhone, knows names: [String: String] = S.names, style: UIUserInterfaceStyle = .light,
                      size: UIContentSizeCategory = .large, height: CGFloat = 1_800) async throws -> (host: Host, sheet: CatalogReviewSheet) {
        let sheet = CatalogReviewSheet(model: phone.model, names: { [names = phone.names] in names },
                                       directory: ChoicePhone.directory(names), ownerCheck: { .faceID })
        let host = try Host(sheet, style: style, size: size, height: height)
        try #require(await eventually { host.texts.contains(Self.plain) || host.texts.contains(Self.signs) }, "\(host.texts)")
        // A press before that signs nothing.
        try #require(await eventually { (sheet.topViewController as? CatalogReviewPage)?.appeared == true })
        return (host, sheet)
    }

    private func script(_ phone: ReviewPhone, _ selections: [String: [String]]) async throws {
        await phone.client.script(.catalogReviewPickedGrants, try S.framed(S.picked(selections)))
    }

    private func isEnabled(_ label: String, on host: Host) -> Bool { host.control(label)?.isEnabled == true }

    /// From the tick to the call that goes out, all by the page's own buttons. The person takes twenty seconds for the check.
    @Test func thePageSignsWhatItShows() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        let (host, _) = try await host(phone)
        defer { host.close() }
        #expect(isEnabled(Self.plain, on: host) && host.control(Self.signs) == nil && !host.texts.contains("What you allow"))

        try await script(phone, Self.onlyAda)
        try host.tap("Ada")
        try #require(await eventually { isEnabled(Self.signs, on: host) }, "\(host.texts)")
        let texts = host.texts
        #expect(texts.contains("What you allow") && texts.contains("Ada may read mail with Mail."))
        #expect(texts.contains("On studio and home-pc") && texts.contains("Until you revoke it"))
        #expect(!texts.contains { $0.hasPrefix("Grace may ") || $0.hasPrefix("Only on ") } && host.control(Self.plain) == nil)
        #expect(!texts.contains(Self.onceMore))

        await phone.client.script(.catalogReviewApplyChecked, .body(try S.recorded("apply", "one-container").reply))
        phone.takes(20)
        try host.tap(Self.signs)
        try #require(await eventually { if case .outcome = phone.model.state { true } else { false } }, "\(phone.model.state)")
        let sent = await phone.applied()
        #expect(sent.count == 1 && phone.signatures == 1)
        #expect((sent[0]["grant_containers"] as? [S.Object])?.compactMap { $0["section"] as? String } == [S.first])

        // Without a tick everything is as before.
        let other = try ReviewPhone()
        try await other.open()
        try await other.tick(Self.onlyAda)
        let (page, _) = try await self.host(other)
        defer { page.close() }
        try page.tap("Ada")
        #expect(await eventually { isEnabled(Self.plain, on: page) && !page.texts.contains("What you allow") })
    }

    /// The button is pale while the computer hasn't answered, and asking again is possible.
    @Test func theQuestionAboutTheTicksShowsHowFarItIs() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        let (host, _) = try await host(phone)
        defer { host.close() }
        await phone.client.script(.catalogReviewPickedGrants, .lost)
        try host.tap("Ada")
        try #require(await eventually { host.texts.contains("Couldn't read what this allows.") }, "\(host.texts)")
        #expect(host.control(Self.signs)?.isEnabled == false)
        // The answer is for other ticks, so it can't be signed.
        try await script(phone, [S.first: [S.ada, S.grace], S.second: []])
        #expect(try #require(host.control("Try again")).accessibilityActivate())
        try #require(await eventually { host.texts.contains("This can't be read whole. Update Alfonso.") }, "\(host.texts)")
        #expect(host.control(Self.signs)?.isEnabled == false && phone.signatures == 0)
    }

    /// The button is pinned below the page and what it signs is the page's end. On a long page it waits until that was in sight, and
    /// other ticks have to be looked at anew.
    @Test func aLongPageSignsOnlyWhatWasInSight() async throws {
        let hint = "Scroll to the end to see what you allow."
        let phone = try ReviewPhone()
        try await phone.open()
        try await phone.tick(Self.onlyAda)
        let (host, sheet) = try await host(phone, height: 620)
        defer { host.close() }
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let scroll = try #require(page.bodyView.superview as? UIScrollView)
        func scrollToEnd() { scroll.contentOffset.y = scroll.contentSize.height - scroll.bounds.height }

        try #require(await eventually { host.texts.contains(hint) }, "\(host.texts)")
        #expect(scroll.contentSize.height > scroll.bounds.height + 40 && host.texts.contains("Ada may read mail with Mail."))
        #expect(phone.model.canApprove && !isEnabled(Self.signs, on: host))
        let tabs = try #require(CatalogReviewPageTestsHelpers.descendants(page.view).compactMap { $0 as? PaperTabs }.first)
        let footer = try #require(host.control(Self.signs))
        let frame = footer.convert(footer.bounds, to: page.view)
        scroll.contentOffset.y = 25
        tabs.buttons[1].sendActions(for: .touchUpInside)
        page.view.layoutIfNeeded()
        #expect(tabs.buttons[1].accessibilityTraits.contains(.selected))
        #expect(host.control(Self.signs) === footer && footer.convert(footer.bounds, to: page.view) == frame)
        #expect(!host.texts.contains("Ada may read mail with Mail."))
        scrollToEnd()
        let detailsEnd = scroll.contentOffset.y
        #expect(!isEnabled(Self.signs, on: host))
        tabs.buttons[0].sendActions(for: .touchUpInside)
        page.view.layoutIfNeeded()
        #expect(scroll.contentOffset.y == 25 && phone.model.selections == Self.onlyAda)
        tabs.buttons[1].sendActions(for: .touchUpInside)
        page.view.layoutIfNeeded()
        #expect(scroll.contentOffset.y == detailsEnd)
        tabs.buttons[0].sendActions(for: .touchUpInside)
        page.view.layoutIfNeeded()
        try #require(host.control(Self.signs)).sendActions(for: .touchUpInside)
        scroll.contentOffset.y = (scroll.contentSize.height - scroll.bounds.height) / 2
        #expect(!isEnabled(Self.signs, on: host) && !phone.model.signing.isVerifying)

        scrollToEnd()
        #expect(isEnabled(Self.signs, on: host) && !host.texts.contains(hint))
        scroll.contentOffset.y = 0
        #expect(isEnabled(Self.signs, on: host) && !host.texts.contains(hint))
        let earlier = try #require(host.control(Self.signs))

        try await phone.tick([S.first: [S.ada, S.grace]])
        try #require(await eventually { host.texts.contains("Grace may read mail with Mail.") && host.texts.contains(hint) }, "\(host.texts)")
        #expect(phone.model.canApprove && !isEnabled(Self.signs, on: host))
        earlier.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(50))
        #expect(phone.signatures == 0)
        scrollToEnd()
        #expect(isEnabled(Self.signs, on: host) && !host.texts.contains(hint))
    }

    @Test func aFonsoWithoutAPromiseCountsOnTheOneComputer() async throws {
        let phone = try ReviewPhone()
        try await phone.open(S.review { review in
            try S.changePicks(of: &review) { sections in
                sections[0]["options"] = try #require(sections[0]["options"] as? [S.Object]) + [["id": Self.guest, "label": "Guest"]]
                sections[0]["max"] = 3
            }
        })
        let (host, _) = try await host(phone)
        defer { host.close() }
        #expect(!host.texts.contains("Only on studio"))
        try host.tap("Guest")
        #expect(await eventually { host.texts.contains("Only on studio") })
        #expect(host.control("Guest, Only on studio") != nil)
        #expect(isEnabled(Self.plain, on: host) && host.control(Self.signs) == nil)

        // A phone that knows a single computer doesn't say that the permission counts on that one alone.
        let only = CatalogReviewSheet(model: phone.model, names: { CatalogUseNames(computers: [ReviewPhone.studio: "studio"]) }, ownerCheck: { .faceID })
        let single = try Host(only, height: 1_800)
        defer { single.close() }
        #expect(await eventually { single.control("Guest") != nil })
        #expect(!single.texts.contains("Only on studio"))
    }

    @Test func aFonsoThatThePhoneCanNotTellHasTheIdBesideIt() async throws {
        let known = [S.ada: "Ada", S.grace: "Grace", S.sam: "Sam"]
        let twins = known.merging(["agent_00000000000000aa": "Ada"]) { $1 }
        for (names, hasID) in [(known, false), ([S.grace: "Grace"], true), (twins, true)] {
            let phone = try ReviewPhone()
            try await phone.open()
            try await phone.tick(Self.onlyAda)
            let (host, _) = try await host(phone, knows: names)
            defer { host.close() }
            #expect(host.texts.contains("Ada may read mail with Mail."))
            #expect(host.texts.contains("Ada ‹\(S.ada)›") == hasID, "\(names): \(host.texts)")
        }
    }

    /// Said before the press, and only where a signature is needed and something isn't certified as CortexKit's own.
    @Test func thePageSaysThatTheComputerAsksOnceMore() async throws {
        let phone = try ReviewPhone()
        try await phone.open(S.review { review in
            var packages = try #require(review["packages"] as? [S.Object])
            packages[1]["publisher"] = try #require(packages[1]["publisher"] as? S.Object).merging(["first_party": false]) { $1 }
            review["packages"] = packages
        })
        let (host, _) = try await host(phone)
        defer { host.close() }
        #expect(!host.texts.contains(Self.onceMore))
        try await script(phone, Self.onlyAda)
        try host.tap("Ada")
        #expect(await eventually { isEnabled(Self.signs, on: host) && host.texts.contains(Self.onceMore) }, "\(host.texts)")
    }

    @Test func tooManyTicksAreSaidBelowTheButton() async throws {
        let phone = try ReviewPhone()
        try await phone.open(S.review(fonsos: ChoiceGrants.mostPicked + 1))
        let picks = try #require(phone.ready?.review.picks)
        phone.model.setSelections(Dictionary(uniqueKeysWithValues: picks.map { ($0.key, $0.options.map(\.id)) }), displayed: phone.model.displayID)
        let (host, _) = try await host(phone, height: 3_600)
        defer { host.close() }
        #expect(host.texts.contains("Too many at once. Untick some, then allow the rest on the plugin's page."))
        #expect(host.control(Self.signs)?.isEnabled == false && !host.texts.contains("What you allow"))
    }

    // MARK: The press

    @Test func aCancelledCheckLeavesThePageAsItWas() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        try await phone.tick(Self.onlyAda)
        let (host, _) = try await host(phone)
        defer { host.close() }
        phone.phone.approvalMaker.signingRefusal = .authenticationRefused
        try #require(await eventually { isEnabled(Self.signs, on: host) }, "\(host.texts)")
        try host.tap(Self.signs)
        #expect(await eventually { host.texts.contains("Verifying it’s you didn’t complete.") }, "\(host.texts)")
        #expect(host.texts.contains("Ada may read mail with Mail.") && isEnabled(Self.signs, on: host))
        #expect(await phone.applied().isEmpty && phone.pending == nil)
    }

    /// A press on a page that has something over it signs nothing, and neither does a button of an earlier page.
    @Test func onlyThePageInFrontTakesAPress() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        try await phone.tick(Self.onlyAda)
        let (host, sheet) = try await host(phone)
        defer { host.close() }
        let earlier = try #require(host.control(Self.signs))
        sheet.present(UIViewController(), animated: false)
        try #require(sheet.presentedViewController != nil)
        earlier.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(50))
        #expect(phone.signatures == 0 && !phone.model.signing.isVerifying)
        await withCheckedContinuation { done in sheet.dismiss(animated: false) { done.resume() } }

        try await phone.tick([S.first: [S.ada, S.grace]])
        try #require(await eventually { isEnabled(Self.signs, on: host) && host.texts.contains("Grace may read mail with Mail.") })
        earlier.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(50))
        #expect(phone.signatures == 0)
        #expect(await phone.applied().isEmpty)
    }

    /// The person takes so long that the permissions are over. Nothing goes out, and the page says why.
    @Test func aCheckThatEndsTooLateSaysSoOnThePage() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        try await phone.tick(Self.onlyAda)
        let (host, _) = try await host(phone)
        defer { host.close() }
        phone.takes(95)
        try #require(await eventually { isEnabled(Self.signs, on: host) }, "\(host.texts)")
        try host.tap(Self.signs)
        #expect(await eventually { host.texts.contains(Self.changed) && host.texts.contains("The delivery deadline has passed.") }, "\(host.texts)")
        #expect(host.control(Self.signs)?.isEnabled == false && phone.signatures == 1)
        #expect(await phone.applied().isEmpty && phone.pending == nil)
    }

    // MARK: Pictures

    nonisolated private static let looks = ["light", "dark", "largest"]

    /// One Fonso who counts everywhere, one who counts on one computer, and a plugin from somebody else.
    @Test(arguments: looks) func thePageIsDrawn(_ look: String) async throws {
        let phone = try ReviewPhone()
        try await phone.open(S.review { review in
            var packages = try #require(review["packages"] as? [S.Object])
            packages[1]["publisher"] = try #require(packages[1]["publisher"] as? S.Object).merging(["first_party": false]) { $1 }
            review["packages"] = packages
            try S.changePicks(of: &review) { sections in
                sections[0]["options"] = try #require(sections[0]["options"] as? [S.Object]) + [["id": Self.guest, "label": "Guest"]]
                sections[0]["max"] = 3
            }
        })
        // The computer answers with permissions for Ada and Sam. The review has none for the guest.
        try await phone.tick([S.first: [S.ada, Self.guest], S.second: [S.sam]])
        let isLargest = look == "largest"
        let (host, _) = try await host(phone, style: look == "dark" ? .dark : .light,
                                       size: isLargest ? .accessibilityExtraExtraExtraLarge : .large, height: isLargest ? 5_400 : 1_800)
        defer { host.close() }
        let texts = host.texts
        for line in ["What you allow", "Ada may read mail with Mail.", "Sam may read mail with Mail.", "Only on studio", Self.signs, Self.onceMore] {
            #expect(texts.contains(line), "\(line) in \(texts)")
        }
        try await Task.sleep(for: .milliseconds(100))
        // The system can't draw a window as tall as the page at the largest size, so its layers are drawn instead.
        let png = isLargest ? layers(of: host.window) : try UIKitComparison.capture(host.window).png
        #expect(png.count > 10_000)
        guard let folder = try TestRenders.folder("review-grants") else { return }
        try png.write(to: folder.appendingPathComponent("review-\(look).png"), options: .atomic)
    }

    private func layers(of window: UIWindow) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { window.layer.render(in: $0.cgContext) }
    }
}
